//! "Your shortcuts": the list of the user's own names for emoji, text snippets and images, and
//! the Add/Edit dialog. Opened from Settings and owned by it.

use crate::data::{self, Resolved};
use crate::settings::{self, Content, Custom};
use crate::settings_ui::{control, s, send, wide};
use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::Controls::Dialogs::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, SetFocus};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

// The list window.
const ID_LIST: i32 = 201;
const ID_ADD: i32 = 202;
const ID_EDIT: i32 = 203;
const ID_REMOVE: i32 = 204;
const ID_SKIPPED: i32 = 205;
const ID_CLOSE: i32 = 206;
const LW: i32 = 540;
const LH: i32 = 440;

// The Add/Edit dialog. Save and Cancel are IDOK and IDCANCEL so Enter and Esc work.
const ID_SAVE: i32 = 1;
const ID_CANCEL: i32 = 2;
const ID_NAME: i32 = 301;
const ID_KIND_EMOJI: i32 = 302;
const ID_KIND_TEXT: i32 = 303;
const ID_KIND_IMAGE: i32 = 304;
const ID_EMOJI: i32 = 305;
const ID_RESOLVED: i32 = 306;
const ID_TEXT: i32 = 307;
const ID_CHOOSE: i32 = 308;
const ID_FILE: i32 = 309;
const ID_PREVIEW: i32 = 310;
const ID_STATUS: i32 = 311;
const ID_HINT: i32 = 312;
const ID_EXPAND: i32 = 313;
const ID_EXPAND_HINT: i32 = 314;
const DW: i32 = 460;
const DH: i32 = 456;

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Emoji,
    Text,
    Image,
}

#[derive(Default)]
struct Dialog {
    /// Index in `custom` of the entry being edited; `None` when adding.
    editing: Option<usize>,
    /// A newly picked file, copied into the images folder on Save.
    picked: Option<PathBuf>,
    /// The entry's current image file, kept unless a new one is picked.
    existing_image: Option<String>,
}

thread_local! {
    static LIST_HWND: Cell<isize> = const { Cell::new(0) };
    static DLG_HWND: Cell<isize> = const { Cell::new(0) };
    static DLG: RefCell<Dialog> = RefCell::new(Dialog::default());
    static BIG_FONT: Cell<isize> = const { Cell::new(0) };
    static PREVIEW_BMP: Cell<isize> = const { Cell::new(0) };
}

fn handle(c: &'static std::thread::LocalKey<Cell<isize>>) -> Option<HWND> {
    let h = c.get();
    (h != 0).then_some(HWND(h as *mut _))
}

pub fn list_hwnd() -> Option<HWND> {
    handle(&LIST_HWND)
}

pub fn dialog_hwnd() -> Option<HWND> {
    handle(&DLG_HWND)
}

fn litem(id: i32) -> HWND {
    unsafe { GetDlgItem(list_hwnd(), id).unwrap_or_default() }
}

fn ditem(id: i32) -> HWND {
    unsafe { GetDlgItem(dialog_hwnd(), id).unwrap_or_default() }
}

fn text_of(h: HWND) -> String {
    unsafe {
        let n = GetWindowTextLengthW(h);
        let mut buf = vec![0u16; n as usize + 1];
        let got = GetWindowTextW(h, &mut buf);
        String::from_utf16_lossy(&buf[..got as usize])
    }
}

fn set_text(h: HWND, t: &str) {
    unsafe {
        let _ = SetWindowTextW(h, &HSTRING::from(t));
    }
}

fn checked(h: HWND) -> bool {
    send(h, BM_GETCHECK, 0, 0) == 1
}

fn first_line(t: &str) -> String {
    t.lines().next().unwrap_or("").trim().to_owned()
}

fn expands(c: &Custom) -> &'static str {
    if c.expand { "   (expands)" } else { "" }
}

/// What an entry inserts, for the list.
fn describe(c: &Custom) -> String {
    match c.content() {
        Some(Content::Emoji(e)) => format!("Emoji   {e}{}", expands(c)),
        Some(Content::Text(t)) => {
            let line = first_line(t);
            let more = if t.trim_end().contains('\n') { " …" } else { "" };
            format!("Text   {line}{more}{}", expands(c))
        }
        Some(Content::Image(f)) => {
            let missing = settings::images_dir().is_none_or(|d| !d.join(f).is_file());
            if missing { format!("Image   {f} (file missing)") } else { format!("Image   {f}{}", expands(c)) }
        }
        None => "Not valid".into(),
    }
}

fn register(class: PCWSTR, proc: WNDPROC) {
    unsafe {
        let hinst = HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap().0);
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: proc,
            hInstance: hinst,
            hIcon: LoadIconW(Some(hinst), PCWSTR(1 as _)).unwrap_or_default(),
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            hbrBackground: GetSysColorBrush(COLOR_WINDOW),
            lpszClassName: class,
            ..Default::default()
        };
        RegisterClassExW(&wc);
    }
}

/// Creates a window of `w`x`h` DIPs centered over `owner`.
fn open_window(class: PCWSTR, title: &str, owner: HWND, w: i32, h: i32) -> Option<HWND> {
    unsafe {
        let style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU;
        let dpi = windows::Win32::UI::HiDpi::GetDpiForWindow(owner).max(96);
        let mut r = RECT { left: 0, top: 0, right: s(w), bottom: s(h) };
        let _ = windows::Win32::UI::HiDpi::AdjustWindowRectExForDpi(&mut r, style, false, WINDOW_EX_STYLE(0), dpi);
        let (ww, wh) = (r.right - r.left, r.bottom - r.top);
        let mut o = RECT::default();
        let _ = GetWindowRect(owner, &mut o);
        let x = o.left + (o.right - o.left - ww) / 2;
        let y = (o.top + (o.bottom - o.top - wh) / 2).max(0);
        let hinst = HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap().0);
        CreateWindowExW(
            WS_EX_CONTROLPARENT,
            class,
            &HSTRING::from(title),
            style,
            x,
            y,
            ww,
            wh,
            Some(owner),
            None,
            Some(hinst),
            None,
        )
        .ok()
    }
}

fn ctl_color(wp: WPARAM) -> LRESULT {
    let dc = HDC(wp.0 as *mut _);
    unsafe {
        SetBkMode(dc, TRANSPARENT);
        LRESULT(GetSysColorBrush(COLOR_WINDOW).0 as isize)
    }
}

// ---------------------------------------------------------------- the list window

/// Opens "Your shortcuts" over the Settings window, or brings it forward.
pub fn show(owner: HWND) {
    unsafe {
        if let Some(h) = list_hwnd() {
            let _ = ShowWindow(h, SW_RESTORE);
            let _ = SetForegroundWindow(h);
            return;
        }
        static REGISTERED: std::sync::Once = std::sync::Once::new();
        REGISTERED.call_once(|| {
            let icc = INITCOMMONCONTROLSEX {
                dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
                dwICC: ICC_LISTVIEW_CLASSES,
            };
            let _ = InitCommonControlsEx(&icc);
            register(w!("EmojiPopShortcuts"), Some(list_proc));
            register(w!("EmojiPopShortcutEdit"), Some(dialog_proc));
        });
        if let Some(h) = open_window(w!("EmojiPopShortcuts"), "Your shortcuts", owner, LW, LH) {
            let _ = ShowWindow(h, SW_SHOW);
            let _ = SetForegroundWindow(h);
            let _ = SetFocus(Some(litem(ID_LIST)));
        }
    }
}

fn build_list(hwnd: HWND) {
    let push = WINDOW_STYLE(BS_PUSHBUTTON as u32) | WS_TABSTOP;
    let none = WINDOW_EX_STYLE(0);
    control(
        hwnd,
        w!("STATIC"),
        "Type these after a colon in any app. They come before the built-in emoji, and the built-in names keep working.",
        WINDOW_STYLE(0),
        none,
        -1,
        16,
        14,
        LW - 32,
        40,
    );
    let list = control(
        hwnd,
        w!("SysListView32"),
        "",
        WINDOW_STYLE((LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS) as u32) | WS_TABSTOP,
        WS_EX_CLIENTEDGE,
        ID_LIST,
        16,
        60,
        LW - 32 - 116,
        300,
    );
    send(
        list,
        LVM_SETEXTENDEDLISTVIEWSTYLE,
        0,
        (LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER) as isize,
    );
    for (i, (title, width)) in [("Shortcode", 140), ("Inserts", LW - 32 - 116 - 140 - 24)].iter().enumerate() {
        let t = wide(title);
        let col = LVCOLUMNW {
            mask: LVCF_TEXT | LVCF_WIDTH,
            cx: s(*width),
            pszText: PWSTR(t.as_ptr() as *mut _),
            ..Default::default()
        };
        send(list, LVM_INSERTCOLUMNW, i, &col as *const _ as isize);
    }
    let bx = LW - 16 - 104;
    control(hwnd, w!("BUTTON"), "Add…", push, none, ID_ADD, bx, 60, 104, 28);
    control(hwnd, w!("BUTTON"), "Edit…", push, none, ID_EDIT, bx, 94, 104, 28);
    control(hwnd, w!("BUTTON"), "Remove", push, none, ID_REMOVE, bx, 128, 104, 28);
    control(
        hwnd,
        w!("BUTTON"),
        "Use my shortcuts in skipped apps and sites",
        WINDOW_STYLE(BS_AUTOCHECKBOX as u32) | WS_TABSTOP,
        none,
        ID_SKIPPED,
        16,
        372,
        LW - 32 - 120,
        22,
    );
    control(
        hwnd,
        w!("BUTTON"),
        "Close",
        WINDOW_STYLE(BS_DEFPUSHBUTTON as u32) | WS_TABSTOP,
        none,
        ID_CLOSE,
        LW - 16 - 104,
        396,
        104,
        28,
    );
    fill_list(None);
}

fn selected() -> Option<usize> {
    let i = send(litem(ID_LIST), LVM_GETNEXTITEM, usize::MAX, LVNI_SELECTED as isize);
    (i >= 0).then_some(i as usize)
}

fn fill_list(select: Option<usize>) {
    let list = litem(ID_LIST);
    let st = settings::get().lock().unwrap().clone();
    send(list, LVM_DELETEALLITEMS, 0, 0);
    for (i, c) in st.custom.iter().enumerate() {
        let name = wide(&format!("{t}{}{t}", c.name, t = st.trigger_char()));
        let mut it = LVITEMW {
            mask: LVIF_TEXT,
            iItem: i as i32,
            pszText: PWSTR(name.as_ptr() as *mut _),
            ..Default::default()
        };
        send(list, LVM_INSERTITEMW, 0, &it as *const _ as isize);
        let what = wide(&describe(c));
        it.iSubItem = 1;
        it.pszText = PWSTR(what.as_ptr() as *mut _);
        send(list, LVM_SETITEMTEXTW, i, &it as *const _ as isize);
    }
    if let Some(i) = select.filter(|&i| i < st.custom.len()) {
        let state = LVITEMW {
            stateMask: LIST_VIEW_ITEM_STATE_FLAGS(LVIS_SELECTED.0 | LVIS_FOCUSED.0),
            state: LIST_VIEW_ITEM_STATE_FLAGS(LVIS_SELECTED.0 | LVIS_FOCUSED.0),
            ..Default::default()
        };
        send(list, LVM_SETITEMSTATE, i, &state as *const _ as isize);
        send(list, LVM_ENSUREVISIBLE, i, 0);
    }
    send(litem(ID_SKIPPED), BM_SETCHECK, if st.custom_in_skipped { 1 } else { 0 }, 0);
    update_list_buttons();
}

fn update_list_buttons() {
    let has = selected().is_some();
    unsafe {
        let _ = EnableWindow(litem(ID_EDIT), has);
        let _ = EnableWindow(litem(ID_REMOVE), has);
    }
}

fn changed() {
    settings::save();
    crate::settings_ui::notify_changed();
}

fn remove_selected() {
    let Some(i) = selected() else { return };
    let name = settings::get().lock().unwrap().custom.get(i).map(|c| c.name.clone());
    let Some(name) = name else { return };
    let ask = HSTRING::from(format!("Remove :{name}:?"));
    if unsafe { MessageBoxW(list_hwnd(), &ask, w!("EmojiPop"), MB_OKCANCEL | MB_ICONQUESTION) } != IDOK {
        return;
    }
    let removed_image = {
        let mut st = settings::get().lock().unwrap();
        if i >= st.custom.len() {
            return;
        }
        let gone = st.custom.remove(i);
        let still = st.custom.clone();
        gone.image.map(|f| (f, still))
    };
    if let Some((f, still)) = removed_image {
        settings::remove_image_if_unused(&f, &still);
    }
    changed();
    let n = settings::get().lock().unwrap().custom.len();
    fill_list((n > 0).then(|| i.min(n - 1)));
}

unsafe extern "system" fn list_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_CREATE => {
            LIST_HWND.set(hwnd.0 as isize);
            build_list(hwnd);
            LRESULT(0)
        }
        WM_COMMAND => {
            let (id, code) = ((wp.0 & 0xFFFF) as i32, ((wp.0 >> 16) & 0xFFFF) as u32);
            match id {
                ID_ADD => open_dialog(None),
                ID_EDIT => {
                    if let Some(i) = selected() {
                        open_dialog(Some(i));
                    }
                }
                ID_REMOVE => remove_selected(),
                ID_SKIPPED if code == BN_CLICKED => {
                    settings::get().lock().unwrap().custom_in_skipped = checked(litem(ID_SKIPPED));
                    changed();
                }
                // Enter edits the selected entry when the list has focus.
                1 if unsafe { windows::Win32::UI::Input::KeyboardAndMouse::GetFocus() } == litem(ID_LIST) => {
                    if let Some(i) = selected() {
                        open_dialog(Some(i));
                    }
                }
                ID_CLOSE | 1 | 2 => unsafe {
                    let _ = DestroyWindow(hwnd);
                },
                _ => {}
            }
            LRESULT(0)
        }
        WM_NOTIFY => {
            let hdr = unsafe { &*(lp.0 as *const NMHDR) };
            if hdr.idFrom == ID_LIST as usize {
                match hdr.code {
                    LVN_ITEMCHANGED => update_list_buttons(),
                    NM_DBLCLK => {
                        if let Some(i) = selected() {
                            open_dialog(Some(i));
                        }
                    }
                    LVN_KEYDOWN => {
                        let k = unsafe { &*(lp.0 as *const NMLVKEYDOWN) };
                        if k.wVKey == 0x2E {
                            remove_selected();
                        }
                    }
                    _ => {}
                }
            }
            LRESULT(0)
        }
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN => ctl_color(wp),
        crate::settings_ui::WM_APP_SYNC => {
            fill_list(selected());
            LRESULT(0)
        }
        WM_DESTROY => {
            LIST_HWND.set(0);
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

// ---------------------------------------------------------------- the Add/Edit dialog

/// "Add a name…" from the emoji browser: the shortcuts window over `owner`, with the Add dialog open
/// and `emoji` filled in.
pub fn add_emoji(owner: HWND, emoji: &str) {
    show(owner);
    open_dialog(None);
    if dialog_hwnd().is_some() && checked_kind_is_new() {
        set_text(ditem(ID_EMOJI), emoji);
        set_kind(Kind::Emoji);
        validate();
    }
}

fn checked_kind_is_new() -> bool {
    DLG.with_borrow(|d| d.editing.is_none())
}

fn open_dialog(editing: Option<usize>) {
    let Some(owner) = list_hwnd() else { return };
    if let Some(d) = dialog_hwnd() {
        unsafe {
            let _ = SetForegroundWindow(d);
        }
        return;
    }
    let entry = editing.and_then(|i| settings::get().lock().unwrap().custom.get(i).cloned());
    DLG.with_borrow_mut(|d| {
        *d = Dialog { editing, picked: None, existing_image: entry.as_ref().and_then(|c| c.image.clone()) }
    });
    let title = if entry.is_some() { "Edit shortcut" } else { "Add a shortcut" };
    if let Some(h) = open_window(w!("EmojiPopShortcutEdit"), title, owner, DW, DH) {
        if let Some(c) = &entry {
            set_text(ditem(ID_NAME), &c.name);
            send(ditem(ID_EXPAND), BM_SETCHECK, c.expand as usize, 0);
            match c.content() {
                Some(Content::Emoji(e)) => {
                    set_text(ditem(ID_EMOJI), e);
                    set_kind(Kind::Emoji);
                }
                Some(Content::Text(t)) => {
                    set_text(ditem(ID_TEXT), &t.replace("\r\n", "\n").replace('\n', "\r\n"));
                    set_kind(Kind::Text);
                }
                Some(Content::Image(_)) => set_kind(Kind::Image),
                None => {}
            }
        }
        update_preview();
        validate();
        unsafe {
            let _ = EnableWindow(owner, false);
            let _ = ShowWindow(h, SW_SHOW);
            let _ = SetForegroundWindow(h);
            let _ = SetFocus(Some(ditem(ID_NAME)));
        }
    }
}

fn kind() -> Kind {
    if checked(ditem(ID_KIND_TEXT)) {
        Kind::Text
    } else if checked(ditem(ID_KIND_IMAGE)) {
        Kind::Image
    } else {
        Kind::Emoji
    }
}

fn set_kind(k: Kind) {
    for (id, this) in [(ID_KIND_EMOJI, Kind::Emoji), (ID_KIND_TEXT, Kind::Text), (ID_KIND_IMAGE, Kind::Image)] {
        send(ditem(id), BM_SETCHECK, (k == this) as usize, 0);
    }
    show_panel(k);
}

fn show_panel(k: Kind) {
    let vis = |ids: &[i32], on: bool| {
        for &id in ids {
            unsafe {
                let _ = ShowWindow(ditem(id), if on { SW_SHOW } else { SW_HIDE });
            }
        }
    };
    vis(&[ID_EMOJI, ID_RESOLVED], k == Kind::Emoji);
    vis(&[ID_TEXT], k == Kind::Text);
    vis(&[ID_CHOOSE, ID_FILE, ID_PREVIEW], k == Kind::Image);
    let hint = match k {
        Kind::Emoji => "Paste an emoji (Windows key + period opens the emoji panel) or type the name of one, like joy.",
        Kind::Text => "One short line is typed for you. Longer text, or text with line breaks, is pasted.",
        Kind::Image => "PNG, JPG or GIF, up to 10 MB. It's pasted, so it works wherever you can paste a picture.",
    };
    set_text(ditem(ID_HINT), hint);
    // The hint sits right under whichever panel is showing.
    let y = if k == Kind::Emoji { 136 } else { 262 };
    unsafe {
        let _ = SetWindowPos(ditem(ID_HINT), None, s(120), s(y), 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        let _ = InvalidateRect(dialog_hwnd(), None, true);
    }
}

fn build_dialog(hwnd: HWND) {
    let none = WINDOW_EX_STYLE(0);
    let push = WINDOW_STYLE(BS_PUSHBUTTON as u32) | WS_TABSTOP;
    let radio = WINDOW_STYLE(BS_AUTORADIOBUTTON as u32);
    let label = WINDOW_STYLE(0);
    let edit_style = WINDOW_STYLE(ES_AUTOHSCROLL as u32) | WS_TABSTOP;

    control(hwnd, w!("STATIC"), "Shortcode", label, none, -1, 20, 22, 100, 20);
    let name = control(hwnd, w!("EDIT"), "", edit_style, WS_EX_CLIENTEDGE, ID_NAME, 120, 18, DW - 140, 26);
    let cue = wide("lol");
    send(name, EM_SETCUEBANNER, 1, cue.as_ptr() as isize);
    send(name, EM_SETLIMITTEXT, 44, 0);

    control(hwnd, w!("STATIC"), "Inserts", label, none, -1, 20, 60, 100, 20);
    control(hwnd, w!("BUTTON"), "Emoji", radio | WS_GROUP | WS_TABSTOP, none, ID_KIND_EMOJI, 120, 58, 90, 22);
    control(hwnd, w!("BUTTON"), "Text", radio, none, ID_KIND_TEXT, 214, 58, 90, 22);
    control(hwnd, w!("BUTTON"), "Image", radio, none, ID_KIND_IMAGE, 308, 58, 90, 22);

    // Emoji panel
    let emoji = control(hwnd, w!("EDIT"), "", edit_style | WS_GROUP, WS_EX_CLIENTEDGE, ID_EMOJI, 120, 98, 180, 26);
    let cue = wide("😂 or joy");
    send(emoji, EM_SETCUEBANNER, 1, cue.as_ptr() as isize);
    let resolved = control(hwnd, w!("STATIC"), "", label, none, ID_RESOLVED, 314, 92, DW - 334, 40);
    send(resolved, WM_SETFONT, BIG_FONT.get() as usize, 1);

    // Text panel
    control(
        hwnd,
        w!("EDIT"),
        "",
        WINDOW_STYLE((ES_MULTILINE | ES_WANTRETURN | ES_AUTOVSCROLL) as u32) | WS_VSCROLL | WS_TABSTOP | WS_GROUP,
        WS_EX_CLIENTEDGE,
        ID_TEXT,
        120,
        98,
        DW - 140,
        150,
    );

    // Image panel
    control(hwnd, w!("BUTTON"), "Choose image…", push | WS_GROUP, none, ID_CHOOSE, 120, 98, 130, 28);
    control(
        hwnd,
        w!("STATIC"),
        "",
        WINDOW_STYLE(0x4000), // SS_ENDELLIPSIS
        none,
        ID_FILE,
        262,
        103,
        DW - 282,
        20,
    );
    control(
        hwnd,
        w!("STATIC"),
        "",
        WINDOW_STYLE(0x0E | 0x200), // SS_BITMAP | SS_CENTERIMAGE
        none,
        ID_PREVIEW,
        120,
        136,
        112,
        112,
    );

    control(hwnd, w!("STATIC"), "", label, none, ID_HINT, 120, 262, DW - 140, 40);
    let t = settings::get().lock().unwrap().trigger_char();
    control(
        hwnd,
        w!("BUTTON"),
        &format!("Expand as soon as I type the name (no {t} needed)"),
        WINDOW_STYLE(BS_AUTOCHECKBOX as u32) | WS_TABSTOP | WS_GROUP,
        none,
        ID_EXPAND,
        20,
        314,
        DW - 40,
        22,
    );
    control(
        hwnd,
        w!("STATIC"),
        "Like a text expander. Pick a name you'd never type by accident, like kkem.",
        label,
        none,
        ID_EXPAND_HINT,
        38,
        338,
        DW - 58,
        20,
    );
    control(hwnd, w!("STATIC"), "", label, none, ID_STATUS, 20, 372, DW - 40, 20);
    control(
        hwnd,
        w!("BUTTON"),
        "Save",
        WINDOW_STYLE(BS_DEFPUSHBUTTON as u32) | WS_TABSTOP | WS_GROUP,
        none,
        ID_SAVE,
        DW - 20 - 96 - 8 - 96,
        408,
        96,
        28,
    );
    control(hwnd, w!("BUTTON"), "Cancel", push, none, ID_CANCEL, DW - 20 - 96, 408, 96, 28);
    set_kind(Kind::Emoji);
}

/// The other entries' names, for the duplicate check.
fn other_names() -> Vec<String> {
    let editing = DLG.with_borrow(|d| d.editing);
    let st = settings::get().lock().unwrap();
    st.custom.iter().enumerate().filter(|(i, _)| Some(*i) != editing).map(|(_, c)| c.name.clone()).collect()
}

/// The entry the dialog describes, or why it can't be saved yet.
fn current() -> std::result::Result<Custom, String> {
    let raw = text_of(ditem(ID_NAME));
    let others = other_names();
    let refs: Vec<&str> = others.iter().map(String::as_str).collect();
    if let Some(p) = settings::name_problem(&raw, &refs) {
        return Err(p);
    }
    let name = settings::normalize_name(&raw).unwrap_or_default();
    let mut c = Custom { name, expand: checked(ditem(ID_EXPAND)), ..Default::default() };
    match kind() {
        Kind::Emoji => match data::resolve_emoji(crate::db(), &text_of(ditem(ID_EMOJI))) {
            Resolved::Emoji(e) => c.emoji = Some(e),
            Resolved::Empty => return Err("Enter an emoji or the name of one.".into()),
            Resolved::UnknownName(n) => return Err(format!("No emoji is called {t}{n}{t}.", t = settings::get().lock().unwrap().trigger_char())),
            Resolved::Invalid => return Err("That isn't an emoji or an emoji name.".into()),
        },
        Kind::Text => {
            let t = text_of(ditem(ID_TEXT)).replace("\r\n", "\n");
            if t.trim().is_empty() {
                return Err("Enter the text to insert.".into());
            }
            c.text = Some(t);
        }
        Kind::Image => {
            let (picked, existing) = DLG.with_borrow(|d| (d.picked.clone(), d.existing_image.clone()));
            if let Some(p) = picked {
                // Stands in until Save copies the file.
                c.image = p.file_name().map(|f| f.to_string_lossy().into_owned());
            } else if let Some(f) = existing {
                c.image = Some(f);
            } else {
                return Err("Choose an image.".into());
            }
        }
    }
    Ok(c)
}

fn validate() {
    let r = current();
    let resolved = match data::resolve_emoji(crate::db(), &text_of(ditem(ID_EMOJI))) {
        Resolved::Emoji(e) => e,
        _ => String::new(),
    };
    set_text(ditem(ID_RESOLVED), &resolved);
    // Only complain about the shortcode once something is typed in it.
    let status = match &r {
        Ok(_) => String::new(),
        Err(e) if text_of(ditem(ID_NAME)).trim().is_empty() => {
            if e == "Enter a shortcode." { String::new() } else { e.clone() }
        }
        Err(e) => e.clone(),
    };
    set_text(ditem(ID_STATUS), &status);
    unsafe {
        let _ = EnableWindow(ditem(ID_SAVE), r.is_ok());
    }
}

fn choose_image() {
    let mut buf = [0u16; 1024];
    let filter = wide("Images (PNG, JPG, GIF)\0*.png;*.jpg;*.jpeg;*.gif\0");
    let mut ofn = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: dialog_hwnd().unwrap_or_default(),
        lpstrFilter: PCWSTR(filter.as_ptr()),
        lpstrFile: PWSTR(buf.as_mut_ptr()),
        nMaxFile: buf.len() as u32,
        Flags: OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY | OFN_NOCHANGEDIR,
        ..Default::default()
    };
    if !unsafe { GetOpenFileNameW(&mut ofn) }.as_bool() {
        return;
    }
    let len = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
    let path = PathBuf::from(String::from_utf16_lossy(&buf[..len]));
    if settings::image_ext(&path).is_none() {
        set_text(ditem(ID_STATUS), "Choose a PNG, JPG or GIF file.");
        return;
    }
    if std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0) > settings::MAX_IMAGE_BYTES {
        set_text(ditem(ID_STATUS), "That image is over 10 MB. Choose a smaller one.");
        return;
    }
    // An empty shortcode gets the file's name as a suggestion.
    if text_of(ditem(ID_NAME)).trim().is_empty()
        && let Some(stem) = path.file_stem().and_then(|s| settings::normalize_name(&s.to_string_lossy()))
    {
        set_text(ditem(ID_NAME), &stem);
    }
    DLG.with_borrow_mut(|d| d.picked = Some(path));
    update_preview();
    validate();
}

fn image_path() -> Option<PathBuf> {
    DLG.with_borrow(|d| {
        d.picked.clone().or_else(|| d.existing_image.as_ref().and_then(|f| settings::images_dir().map(|dir| dir.join(f))))
    })
}

/// Shows the image's first frame in the preview box, on the window's background.
fn update_preview() {
    let path = image_path();
    set_text(
        ditem(ID_FILE),
        &path.as_ref().and_then(|p| p.file_name()).map(|f| f.to_string_lossy().into_owned()).unwrap_or_default(),
    );
    let bmp = path.and_then(|p| crate::image::first_frame(&p, s(104) as u32)).and_then(|b| unsafe {
        let bg = GetSysColor(COLOR_WINDOW);
        let (br, bgc, bb) = (bg & 0xFF, (bg >> 8) & 0xFF, (bg >> 16) & 0xFF);
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: b.w as i32,
                biHeight: -(b.h as i32),
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits = std::ptr::null_mut();
        let h = CreateDIBSection(None, &info, DIB_RGB_COLORS, &mut bits, None, 0).ok()?;
        let out = std::slice::from_raw_parts_mut(bits as *mut u8, b.px.len());
        for (o, p) in out.chunks_exact_mut(4).zip(b.px.chunks_exact(4)) {
            let a = p[3] as u32;
            let mix = |c: u8, bgc: u32| ((c as u32 * a + bgc * (255 - a) + 127) / 255) as u8;
            o[0] = mix(p[0], bb);
            o[1] = mix(p[1], bgc);
            o[2] = mix(p[2], br);
            o[3] = 255;
        }
        Some(h)
    });
    let new = bmp.map(|h| h.0 as isize).unwrap_or(0);
    send(ditem(ID_PREVIEW), STM_SETIMAGE, IMAGE_BITMAP.0 as usize, new);
    let old = PREVIEW_BMP.replace(new);
    if old != 0 {
        unsafe {
            let _ = DeleteObject(HGDIOBJ(old as *mut _));
        }
    }
}

fn save_dialog() {
    let Ok(mut c) = current() else { return };
    let (editing, picked, existing) = DLG.with_borrow(|d| (d.editing, d.picked.clone(), d.existing_image.clone()));
    if kind() == Kind::Image
        && let Some(p) = picked
    {
        match settings::import_image(&p, &c.name) {
            Ok(f) => c.image = Some(f),
            Err(e) => {
                set_text(ditem(ID_STATUS), &e);
                return;
            }
        }
    }
    let index = {
        let mut st = settings::get().lock().unwrap();
        match editing.filter(|&i| i < st.custom.len()) {
            Some(i) => {
                st.custom[i] = c.clone();
                i
            }
            None => {
                st.custom.push(c.clone());
                st.custom.len() - 1
            }
        }
    };
    // A replaced or dropped image file goes once nothing uses it.
    if let Some(old) = existing
        && c.image.as_deref() != Some(old.as_str())
    {
        let all = settings::get().lock().unwrap().custom.clone();
        settings::remove_image_if_unused(&old, &all);
    }
    changed();
    close_dialog();
    fill_list(Some(index));
}

fn close_dialog() {
    if let Some(d) = dialog_hwnd() {
        unsafe {
            if let Some(owner) = list_hwnd() {
                let _ = EnableWindow(owner, true);
                let _ = SetForegroundWindow(owner);
            }
            let _ = DestroyWindow(d);
        }
    }
}

unsafe extern "system" fn dialog_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_CREATE => {
            DLG_HWND.set(hwnd.0 as isize);
            unsafe {
                let mut lf = LOGFONTW { lfHeight: -s(26), lfCharSet: DEFAULT_CHARSET, ..Default::default() };
                for (d, c) in lf.lfFaceName.iter_mut().zip("Segoe UI Emoji".encode_utf16()) {
                    *d = c;
                }
                BIG_FONT.set(CreateFontIndirectW(&lf).0 as isize);
            }
            build_dialog(hwnd);
            LRESULT(0)
        }
        WM_COMMAND => {
            let (id, code) = ((wp.0 & 0xFFFF) as i32, ((wp.0 >> 16) & 0xFFFF) as u32);
            match id {
                ID_SAVE => save_dialog(),
                ID_CANCEL => close_dialog(),
                ID_KIND_EMOJI | ID_KIND_TEXT | ID_KIND_IMAGE if code == BN_CLICKED => {
                    show_panel(kind());
                    validate();
                }
                ID_NAME | ID_EMOJI | ID_TEXT if code == EN_CHANGE => validate(),
                ID_CHOOSE => choose_image(),
                _ => {}
            }
            LRESULT(0)
        }
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN => ctl_color(wp),
        WM_CLOSE => {
            close_dialog();
            LRESULT(0)
        }
        WM_DESTROY => {
            DLG_HWND.set(0);
            if let Some(owner) = list_hwnd() {
                unsafe {
                    let _ = EnableWindow(owner, true);
                }
            }
            unsafe {
                let _ = DeleteObject(HGDIOBJ(BIG_FONT.replace(0) as *mut _));
                let _ = DeleteObject(HGDIOBJ(PREVIEW_BMP.replace(0) as *mut _));
            }
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}
