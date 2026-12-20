//! The hook thread: owns the low-level keyboard/mouse hooks and the engine, and
//! types the replacement with SendInput. It tells the UI thread what to show.

use crate::engine::{Commit, Ctx, Engine, Hit, Insert, Key, Verdict};
use crate::settings::{self, Content, Custom};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, Ordering};
use std::sync::Mutex;
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;

/// UI -> hook thread: the user clicked row `wparam`.
pub const WM_APP_PICK: u32 = WM_APP + 1;
const WM_APP_COMMIT: u32 = WM_APP + 2;
/// Hook thread -> UI: SNAPSHOT changed.
pub const WM_APP_UPDATE: u32 = WM_APP + 10;
/// Hook thread -> UI: names were pushed to USED.
pub const WM_APP_USED: u32 = WM_APP + 11;

/// Marks input we inject so our own hook ignores it.
pub const MAGIC: usize = 0x454D_4F4A;

/// What the popup draws for one row; `label` is the shortcode without colons.
#[derive(Clone, Debug, PartialEq)]
pub enum Row {
    Emoji { glyph: String, label: String },
    Text { label: String, preview: String },
    Image { label: String, path: PathBuf },
}

impl Row {
    pub fn label(&self) -> &str {
        match self {
            Row::Emoji { label, .. } | Row::Text { label, .. } | Row::Image { label, .. } => label,
        }
    }
}

#[derive(Clone, Default, PartialEq)]
pub struct Snapshot {
    pub visible: bool,
    pub rows: Vec<Row>,
    pub sel: usize,
    pub token: u64,
    pub query: String,
}

pub static SNAPSHOT: Mutex<Snapshot> =
    Mutex::new(Snapshot { visible: false, rows: Vec::new(), sel: 0, token: 0, query: String::new() });
pub static USED: Mutex<Vec<String>> = Mutex::new(Vec::new());
pub static ENABLED: AtomicBool = AtomicBool::new(true);
pub static HOOK_TID: AtomicU32 = AtomicU32::new(0);
pub static UI_HWND: AtomicIsize = AtomicIsize::new(0);
/// Screen rect of the popup while it's shown, so clicks on it don't cancel.
pub static POPUP_RECT: Mutex<Option<RECT>> = Mutex::new(None);

thread_local! {
    static ENGINE: RefCell<Engine> = RefCell::new(Engine::default());
    static PENDING: RefCell<Vec<Commit>> = const { RefCell::new(Vec::new()) };
    static SWALLOW_UP: Cell<Option<u32>> = const { Cell::new(None) };
    /// The user's shortcuts that can be offered, rebuilt when settings change.
    static CUSTOM: RefCell<(u64, Vec<Custom>)> = const { RefCell::new((u64::MAX, Vec::new())) };
}

/// Valid entries only, and image entries only while their file exists.
fn usable_custom(all: &[Custom]) -> Vec<Custom> {
    let dir = settings::images_dir();
    all.iter()
        .filter(|c| match c.content() {
            Some(Content::Image(f)) => dir.as_ref().is_some_and(|d| d.join(f).is_file()),
            Some(_) => true,
            None => false,
        })
        .cloned()
        .collect()
}

fn refresh_custom(s: &settings::Settings) {
    let generation = settings::GENERATION.load(Ordering::SeqCst);
    CUSTOM.with_borrow_mut(|c| {
        if c.0 != generation {
            *c = (generation, usable_custom(&s.custom));
        }
    });
}

fn row_for(hit: Hit, ctx: &Ctx, query: &str) -> Row {
    match hit {
        Hit::Emoji(i) => {
            let e = &ctx.db[i];
            // Show the alias that matched what was typed.
            let alias = e.aliases.iter().find(|a| a.contains(query)).unwrap_or(&e.aliases[0]);
            Row::Emoji { glyph: crate::data::with_skin_tone(e, ctx.skin_tone), label: alias.clone() }
        }
        Hit::Custom(i) => {
            let c = &ctx.custom[i];
            let label = c.name.clone();
            match c.content() {
                Some(Content::Emoji(e)) => Row::Emoji { glyph: e.to_owned(), label },
                Some(Content::Text(t)) => Row::Text { label, preview: t.lines().next().unwrap_or("").trim().to_owned() },
                Some(Content::Image(f)) => {
                    Row::Image { label, path: settings::images_dir().unwrap_or_default().join(f) }
                }
                None => Row::Text { label, preview: String::new() },
            }
        }
    }
}

fn ui_hwnd() -> HWND {
    HWND(UI_HWND.load(Ordering::Relaxed) as *mut _)
}

fn publish(e: &Engine, ctx: &Ctx) {
    let rows = if e.visible() { e.matches.iter().map(|&h| row_for(h, ctx, e.query())).collect() } else { Vec::new() };
    let snap = Snapshot {
        visible: e.visible(),
        rows,
        sel: e.sel,
        token: e.token,
        query: e.query().to_owned(),
    };
    let mut cur = SNAPSHOT.lock().unwrap();
    // Only bother the UI when something it draws changed.
    let changed = cur.visible != snap.visible
        || (snap.visible && (cur.rows != snap.rows || cur.sel != snap.sel || cur.token != snap.token || cur.query != snap.query));
    *cur = snap;
    drop(cur);
    if changed {
        unsafe {
            let _ = PostMessageW(Some(ui_hwnd()), WM_APP_UPDATE, WPARAM(0), LPARAM(0));
        }
    }
}

fn with_engine<R>(f: impl FnOnce(&mut Engine, &Ctx) -> R) -> R {
    let s = settings::get().lock().unwrap();
    refresh_custom(&s);
    CUSTOM.with_borrow(|(_, custom)| {
        let ctx = Ctx {
            db: crate::db(),
            usage: &s.usage,
            skin_tone: s.skin_tone,
            min_query: s.min_chars.clamp(1, 3) as usize,
            custom,
            // In a skipped app or site only the user's own shortcuts are offered.
            builtin: !crate::context::BLOCKED.load(Ordering::Relaxed),
            hidden: &s.hidden,
            preferred: &s.preferred,
            trigger: s.trigger_char(),
        };
        ENGINE.with_borrow_mut(|e| {
            let r = f(e, &ctx);
            publish(e, &ctx);
            r
        })
    })
}

pub fn reset() {
    let visible = ENGINE.with_borrow(|e| e.visible());
    ENGINE.with_borrow_mut(|e| e.reset());
    if visible {
        with_engine(|_, _| ());
    }
}

/// Whether to keep watching keys in a skipped app or site: only for the user's own shortcuts.
fn custom_in_skipped() -> bool {
    let s = settings::get().lock().unwrap();
    s.custom_in_skipped && !s.custom.is_empty()
}

fn is_down(vk: VIRTUAL_KEY) -> bool {
    unsafe { GetAsyncKeyState(vk.0 as i32) < 0 }
}

fn translate(vk: u32, scan: u32, altgr: bool) -> Option<char> {
    let mut state = [0u8; 256];
    if is_down(VK_SHIFT) {
        state[VK_SHIFT.0 as usize] = 0x80;
    }
    if altgr {
        state[VK_CONTROL.0 as usize] = 0x80;
        state[VK_MENU.0 as usize] = 0x80;
    }
    unsafe {
        let fg = GetForegroundWindow();
        let tid = GetWindowThreadProcessId(fg, None);
        let hkl = GetKeyboardLayout(tid);
        let mut buf = [0u16; 8];
        // Flag 0x4: don't disturb the keyboard state (dead keys) of the app being typed in.
        let n = ToUnicodeEx(vk, scan, &state, &mut buf, 0x4, Some(hkl));
        if n < 1 {
            return None;
        }
        let c = char::decode_utf16(buf[..n as usize].iter().copied()).next()?.ok()?;
        (c >= ' ' && c != '\u{7f}').then_some(c)
    }
}

fn classify(vk: u32, scan: u32) -> Key {
    let ctrl = is_down(VK_CONTROL);
    let alt = is_down(VK_MENU);
    let win = is_down(VK_LWIN) || is_down(VK_RWIN);
    if win || (ctrl != alt) {
        return Key::Shortcut;
    }
    match VIRTUAL_KEY(vk as u16) {
        VK_BACK => Key::Backspace,
        VK_UP => Key::Up,
        VK_DOWN => Key::Down,
        VK_TAB | VK_RETURN => Key::Accept,
        VK_ESCAPE => Key::Escape,
        _ => translate(vk, scan, ctrl && alt).map(Key::Char).unwrap_or(Key::Other),
    }
}

fn is_modifier(vk: u32) -> bool {
    matches!(
        VIRTUAL_KEY(vk as u16),
        VK_SHIFT | VK_LSHIFT | VK_RSHIFT | VK_CONTROL | VK_LCONTROL | VK_RCONTROL | VK_MENU | VK_LMENU
            | VK_RMENU | VK_LWIN | VK_RWIN | VK_CAPITAL | VK_NUMLOCK | VK_SCROLL
    )
}

fn queue_commit(c: Commit) {
    PENDING.with_borrow_mut(|p| p.push(c));
    unsafe {
        let _ = PostThreadMessageW(GetCurrentThreadId(), WM_APP_COMMIT, WPARAM(0), LPARAM(0));
    }
}

/// Returns true to swallow the event.
fn on_key(kb: &KBDLLHOOKSTRUCT, down: bool) -> bool {
    let vk = kb.vkCode;
    if !down {
        if SWALLOW_UP.get() == Some(vk) {
            SWALLOW_UP.set(None);
            return true;
        }
        return false;
    }
    if is_modifier(vk) {
        return false;
    }
    let key = classify(vk, kb.scanCode);
    let (verdict, commit) = with_engine(|e, ctx| e.key(key, ctx));
    if let Some(c) = commit {
        queue_commit(c);
    }
    if verdict == Verdict::Swallow {
        SWALLOW_UP.set(Some(vk));
        return true;
    }
    false
}

unsafe extern "system" fn keyboard_proc(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32
        && ENABLED.load(Ordering::Relaxed)
        && crate::context::BLOCKED.load(Ordering::Relaxed)
        && !custom_in_skipped()
    {
        reset();
    } else if code == HC_ACTION as i32 && ENABLED.load(Ordering::Relaxed) {
        let kb = unsafe { &*(lp.0 as *const KBDLLHOOKSTRUCT) };
        if kb.dwExtraInfo != MAGIC {
            let msg = wp.0 as u32;
            let down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
            if on_key(kb, down) {
                return LRESULT(1);
            }
        }
    }
    unsafe { CallNextHookEx(None, code, wp, lp) }
}

unsafe extern "system" fn mouse_proc(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let msg = wp.0 as u32;
        if matches!(msg, WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN) {
            let m = unsafe { &*(lp.0 as *const MSLLHOOKSTRUCT) };
            let on_popup = POPUP_RECT.lock().unwrap().is_some_and(|r| {
                m.pt.x >= r.left && m.pt.x < r.right && m.pt.y >= r.top && m.pt.y < r.bottom
            });
            if !on_popup {
                reset();
            }
        }
    }
    unsafe { CallNextHookEx(None, code, wp, lp) }
}

unsafe extern "system" fn foreground_proc(_: HWINEVENTHOOK, _: u32, _: HWND, _: i32, _: i32, _: u32, _: u32) {
    reset();
}

pub fn key_input(vk: VIRTUAL_KEY, scan: u16, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT { wVk: vk, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: MAGIC },
        },
    }
}

pub fn backspaces(n: usize) -> Vec<INPUT> {
    let mut inputs = Vec::with_capacity(n * 2);
    for _ in 0..n {
        inputs.push(key_input(VK_BACK, 0, KEYBD_EVENT_FLAGS(0)));
        inputs.push(key_input(VK_BACK, 0, KEYEVENTF_KEYUP));
    }
    inputs
}

fn send(c: &Commit) {
    match &c.insert {
        Insert::Type(text) => {
            let mut inputs = backspaces(c.backspaces);
            for unit in text.encode_utf16() {
                inputs.push(key_input(VIRTUAL_KEY(0), unit, KEYEVENTF_UNICODE));
                inputs.push(key_input(VIRTUAL_KEY(0), unit, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
            }
            unsafe {
                SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
            }
        }
        Insert::Paste(text) => crate::clipboard::paste(c.backspaces, crate::clipboard::Payload::Text(text.clone())),
        Insert::Image(file) => {
            let path = settings::images_dir().unwrap_or_default().join(file);
            crate::clipboard::paste(c.backspaces, crate::clipboard::Payload::Image(path));
        }
    }
    USED.lock().unwrap().push(c.name.clone());
    unsafe {
        let _ = PostMessageW(Some(ui_hwnd()), WM_APP_USED, WPARAM(0), LPARAM(0));
    }
}

/// Starts the hook thread and returns once the hooks are installed.
pub fn spawn() {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name("emojipop-hook".into())
        .spawn(move || unsafe {
            let _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
            let mut msg = MSG::default();
            // Create this thread's message queue before anyone posts to it.
            let _ = PeekMessageW(&mut msg, None, WM_USER, WM_USER, PM_NOREMOVE);
            let module = GetModuleHandleW(None).ok().map(|h| HINSTANCE(h.0));
            let kb = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard_proc), module, 0);
            let ms = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_proc), module, 0);
            let fg = SetWinEventHook(
                EVENT_SYSTEM_FOREGROUND,
                EVENT_SYSTEM_FOREGROUND,
                None,
                Some(foreground_proc),
                0,
                0,
                WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS,
            );
            HOOK_TID.store(GetCurrentThreadId(), Ordering::SeqCst);
            let _ = tx.send(kb.is_ok());
            while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                match msg.message {
                    WM_APP_COMMIT => {
                        let pending = PENDING.with_borrow_mut(std::mem::take);
                        for c in &pending {
                            send(c);
                        }
                    }
                    WM_APP_PICK => {
                        if let Some(c) = with_engine(|e, ctx| e.pick(msg.wParam.0, ctx)) {
                            send(&c);
                        }
                    }
                    _ => {
                        let _ = TranslateMessage(&msg);
                        DispatchMessageW(&msg);
                    }
                }
            }
            if let Ok(h) = kb {
                let _ = UnhookWindowsHookEx(h);
            }
            if let Ok(h) = ms {
                let _ = UnhookWindowsHookEx(h);
            }
            let _ = UnhookWinEvent(fg);
        })
        .expect("spawn hook thread");
    let _ = rx.recv();
}

pub fn stop() {
    unsafe {
        let _ = PostThreadMessageW(HOOK_TID.load(Ordering::SeqCst), WM_QUIT, WPARAM(0), LPARAM(0));
    }
}
