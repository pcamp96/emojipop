//! The Settings window: general options, the user's own shortcuts, and the list of apps and
//! websites to stay out of.

use crate::{context, hook, settings, tray};
use std::cell::Cell;
use std::sync::atomic::Ordering;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, GetFocus, SetFocus};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const ID_ENABLED: i32 = 101;
const ID_STARTUP: i32 = 102;
const ID_MIN: i32 = 104;
const ID_LIST: i32 = 105;
const ID_EDIT: i32 = 106;
const ID_ADD: i32 = 107;
const ID_REMOVE: i32 = 108;
const ID_ADDAPP: i32 = 109;
const ID_CLEAR: i32 = 110;
const ID_CLOSE: i32 = 111;
const ID_LINK: i32 = 112;
const ID_RESTORE: i32 = 113;
const ID_SHORTCUTS: i32 = 114;
const ID_SHORTCUTS_SUMMARY: i32 = 115;
const ID_UPDATES: i32 = 116;
const ID_CHECK_NOW: i32 = 126;
const ID_TRIGGER: i32 = 117;
const ID_BROWSE: i32 = 118;
const ID_TAGLINE: i32 = 119;
/// The six skin tone swatches: ID_SWATCH + tone (0-5).
const ID_SWATCH: i32 = 120;
const ID_APP_MENU: usize = 1000;

/// Posted to the settings window when something outside it changed a setting.
pub const WM_APP_SYNC: u32 = WM_APP + 40;

const TONES: [&str; 6] = [
    "Default skin tone (yellow)",
    "Light skin tone",
    "Medium-light skin tone",
    "Medium skin tone",
    "Medium-dark skin tone",
    "Dark skin tone",
];
const SWATCH_EMOJI: [&str; 6] = ["👋", "👋🏻", "👋🏼", "👋🏽", "👋🏾", "👋🏿"];
const MINS: [&str; 3] = ["1 letter", "2 letters", "3 letters"];
const W: i32 = 460;
const H: i32 = 676;
/// How far "Your shortcuts" moved down to make room for the skin tone swatches and the trigger menu.
const GY: i32 = 40;
/// How far the exclusions and footer moved down to make room for "Your shortcuts" and the above.
const DY: i32 = 76 + GY;

thread_local! {
    static HWND_CELL: Cell<isize> = const { Cell::new(0) };
    static FONT: Cell<isize> = const { Cell::new(0) };
    static TITLE_FONT: Cell<isize> = const { Cell::new(0) };
    static DPI: Cell<u32> = const { Cell::new(96) };
}

pub fn hwnd() -> Option<HWND> {
    let h = HWND_CELL.get();
    (h != 0).then_some(HWND(h as *mut _))
}

pub(crate) fn s(v: i32) -> i32 {
    v * DPI.get() as i32 / 96
}

fn item(id: i32) -> HWND {
    unsafe { GetDlgItem(hwnd(), id).unwrap_or_default() }
}

pub(crate) fn send(h: HWND, msg: u32, wp: usize, lp: isize) -> isize {
    unsafe { SendMessageW(h, msg, Some(WPARAM(wp)), Some(LPARAM(lp))).0 }
}

pub(crate) fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

pub(crate) fn control(parent: HWND, class: PCWSTR, text: &str, style: WINDOW_STYLE, ex: WINDOW_EX_STYLE, id: i32, x: i32, y: i32, w: i32, h: i32) -> HWND {
    unsafe {
        let t = HSTRING::from(text);
        let c = CreateWindowExW(
            ex,
            class,
            &t,
            WS_CHILD | WS_VISIBLE | style,
            s(x),
            s(y),
            s(w),
            s(h),
            Some(parent),
            Some(HMENU(id as isize as *mut _)),
            None,
            None,
        )
        .unwrap_or_default();
        let font = if id == -2 { TITLE_FONT.get() } else { FONT.get() };
        send(c, WM_SETFONT, font as usize, 1);
        c
    }
}

fn make_fonts(dpi: u32) {
    unsafe {
        let mut ncm = NONCLIENTMETRICSW { cbSize: std::mem::size_of::<NONCLIENTMETRICSW>() as u32, ..Default::default() };
        let _ = SystemParametersInfoForDpi(
            SPI_GETNONCLIENTMETRICS.0,
            ncm.cbSize,
            Some(&mut ncm as *mut _ as *mut _),
            0,
            dpi,
        );
        let mut lf = ncm.lfMessageFont;
        FONT.set(CreateFontIndirectW(&lf).0 as isize);
        lf.lfHeight = lf.lfHeight * 3 / 2;
        lf.lfWeight = 600;
        TITLE_FONT.set(CreateFontIndirectW(&lf).0 as isize);
    }
}

/// Marks `tone` selected: only the selected swatch is a tab stop (radio group), and all redraw.
fn set_swatches(tone: u8) {
    for i in 0..6u8 {
        let h = item(ID_SWATCH + i as i32);
        unsafe {
            let style = GetWindowLongW(h, GWL_STYLE) as u32;
            let style = if i == tone { style | WS_TABSTOP.0 } else { style & !WS_TABSTOP.0 };
            SetWindowLongW(h, GWL_STYLE, style as i32);
            let _ = InvalidateRect(Some(h), None, true);
        }
    }
}

/// One skin tone swatch: the waving hand in color, a ring when selected, a focus ring when focused.
pub(crate) fn draw_swatch(di: &DRAWITEMSTRUCT, glyph: &str, selected: bool) {
    use crate::emojidraw::{color, rect};
    use windows::Win32::Graphics::Direct2D::D2D1_ROUNDED_RECT;
    let r = di.rcItem;
    let focused = (di.itemState.0 & ODS_FOCUS.0) != 0 && (di.itemState.0 & ODS_NOFOCUSRECT.0) == 0;
    let (l, t, rr, b) = (r.left as f32, r.top as f32, r.right as f32, r.bottom as f32);
    let px = (b - t).min(rr - l);
    unsafe {
        let bg = GetSysColor(COLOR_WINDOW);
        let hi = GetSysColor(COLOR_HIGHLIGHT);
        let ink = GetSysColor(COLOR_WINDOWTEXT);
        crate::emojidraw::paint(di.hDC, r, |c| {
            if let Some(fill) = c.brush(color(bg, 1.0)) {
                c.t.FillRectangle(&rect(l, t, rr, b), &fill);
            }
            let inset = px * 0.06;
            let rounded = |d: f32| D2D1_ROUNDED_RECT { rect: rect(l + d, t + d, rr - d, b - d), radiusX: px * 0.22, radiusY: px * 0.22 };
            if selected {
                if let Some(fill) = c.brush(color(hi, 0.14)) {
                    c.t.FillRoundedRectangle(&rounded(inset), &fill);
                }
                if let Some(ring) = c.brush(color(hi, 1.0)) {
                    c.t.DrawRoundedRectangle(&rounded(inset + 1.0), &ring, (px * 0.06).max(2.0), None);
                }
            }
            if focused {
                if let Some(f) = c.brush(color(ink, 0.9)) {
                    c.t.DrawRoundedRectangle(&rounded(0.5), &f, 1.0, None);
                }
            }
            c.emoji(glyph, rect(l, t, rr, b), px * 0.56);
        });
    }
}

fn fill_list() {
    let list = item(ID_LIST);
    send(list, LB_RESETCONTENT, 0, 0);
    for e in &settings::get().lock().unwrap().excluded {
        let w = wide(e);
        send(list, LB_ADDSTRING, 0, w.as_ptr() as isize);
    }
    update_buttons();
}

fn sync() {
    let st = settings::get().lock().unwrap().clone();
    send(item(ID_ENABLED), BM_SETCHECK, if st.enabled { 1 } else { 0 }, 0);
    send(item(ID_STARTUP), BM_SETCHECK, if tray::startup_enabled() { 1 } else { 0 }, 0);
    send(item(ID_UPDATES), BM_SETCHECK, if st.update_check == Some(true) { 1 } else { 0 }, 0);
    set_swatches(st.skin_tone.min(5));
    let t = settings::TRIGGERS.iter().position(|(c, _)| *c == st.trigger_char()).unwrap_or(0);
    send(item(ID_TRIGGER), CB_SETCURSEL, t, 0);
    send(item(ID_MIN), CB_SETCURSEL, (st.min_chars.clamp(1, 3) - 1) as usize, 0);
    let summary = if st.custom.is_empty() {
        "Give an emoji your own name, or add text snippets and images.".to_owned()
    } else {
        let t = st.trigger_char();
        st.custom.iter().map(|c| format!("{t}{}{t}", c.name)).collect::<Vec<_>>().join("  ")
    };
    unsafe {
        let _ = SetWindowTextW(item(ID_SHORTCUTS_SUMMARY), &HSTRING::from(summary));
        let tag = format!("Version {}. Type {} and a few letters in any app.", env!("CARGO_PKG_VERSION"), st.trigger_char());
        let _ = SetWindowTextW(item(ID_TAGLINE), &HSTRING::from(tag));
    }
    fill_list();
}

fn update_buttons() {
    unsafe {
        let has_sel = send(item(ID_LIST), LB_GETCURSEL, 0, 0) >= 0;
        let _ = EnableWindow(item(ID_REMOVE), has_sel);
        let has_text = GetWindowTextLengthW(item(ID_EDIT)) > 0;
        let _ = EnableWindow(item(ID_ADD), has_text);
    }
}

fn changed_exclusions() {
    settings::save();
    context::DIRTY.store(true, Ordering::SeqCst);
    fill_list();
}

fn add_entry(text: &str) -> bool {
    let Some(rule) = settings::parse_rule(text) else {
        unsafe {
            MessageBoxW(
                hwnd(),
                w!("Enter an app like slack.exe or a website like example.com."),
                w!("EmojiPop"),
                MB_OK | MB_ICONINFORMATION,
            );
        }
        return false;
    };
    let entry = match rule {
        settings::Rule::Process(p) => p,
        settings::Rule::Site(h) => h,
    };
    {
        let mut st = settings::get().lock().unwrap();
        if !st.excluded.contains(&entry) {
            st.excluded.push(entry);
        }
    }
    changed_exclusions();
    true
}

fn add_from_edit() {
    unsafe {
        let mut buf = [0u16; 512];
        let n = GetWindowTextW(item(ID_EDIT), &mut buf);
        let text = String::from_utf16_lossy(&buf[..n as usize]);
        if add_entry(&text) {
            let _ = SetWindowTextW(item(ID_EDIT), w!(""));
            update_buttons();
        }
    }
}

fn remove_selected() {
    let i = send(item(ID_LIST), LB_GETCURSEL, 0, 0);
    if i < 0 {
        return;
    }
    {
        let mut st = settings::get().lock().unwrap();
        if (i as usize) < st.excluded.len() {
            st.excluded.remove(i as usize);
        }
    }
    changed_exclusions();
    let count = send(item(ID_LIST), LB_GETCOUNT, 0, 0);
    if count > 0 {
        send(item(ID_LIST), LB_SETCURSEL, (i.min(count - 1)) as usize, 0);
    }
    update_buttons();
}

/// Process names of apps with visible windows, for "Add running app".
fn running_apps() -> Vec<String> {
    unsafe extern "system" fn each(h: HWND, lp: LPARAM) -> BOOL {
        let names = unsafe { &mut *(lp.0 as *mut Vec<String>) };
        unsafe {
            let ex = WINDOW_EX_STYLE(GetWindowLongW(h, GWL_EXSTYLE) as u32);
            if IsWindowVisible(h).as_bool() && GetWindowTextLengthW(h) > 0 && !ex.contains(WS_EX_TOOLWINDOW) {
                let pid = context::window_pid(h);
                if pid != std::process::id() {
                    if let Some(n) = context::process_name_of_pid(pid) {
                        if !matches!(n.as_str(), "explorer.exe" | "applicationframehost.exe" | "textinputhost.exe" | "searchhost.exe" | "shellexperiencehost.exe" | "startmenuexperiencehost.exe") && !names.contains(&n) {
                            names.push(n);
                        }
                    }
                }
            }
        }
        true.into()
    }
    let mut names: Vec<String> = Vec::new();
    unsafe {
        let _ = EnumWindows(Some(each), LPARAM(&mut names as *mut _ as isize));
    }
    names.sort();
    names
}

fn show_app_menu() {
    unsafe {
        let apps = running_apps();
        let menu = CreatePopupMenu().unwrap();
        if apps.is_empty() {
            let _ = AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, w!("No other apps are open"));
        }
        for (i, a) in apps.iter().enumerate() {
            let t = HSTRING::from(a.as_str());
            let _ = AppendMenuW(menu, MF_STRING, ID_APP_MENU + i, &t);
        }
        let mut r = RECT::default();
        let _ = GetWindowRect(item(ID_ADDAPP), &mut r);
        let cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_LEFTALIGN | TPM_TOPALIGN, r.left, r.bottom, None, hwnd().unwrap(), None).0 as usize;
        let _ = DestroyMenu(menu);
        if cmd >= ID_APP_MENU {
            if let Some(a) = apps.get(cmd - ID_APP_MENU) {
                add_entry(a);
            }
        }
    }
}

fn build(hwnd: HWND) {
    let bs = WINDOW_STYLE(BS_AUTOCHECKBOX as u32) | WS_TABSTOP;
    let push = WINDOW_STYLE(BS_PUSHBUTTON as u32) | WS_TABSTOP;
    let group = WINDOW_STYLE(BS_GROUPBOX as u32);
    let none = WINDOW_EX_STYLE(0);
    let combo = WINDOW_STYLE(CBS_DROPDOWNLIST as u32) | WS_VSCROLL | WS_TABSTOP;
    unsafe {
        // Header
        let icon = control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0x3), none, -1, 20, 18, 32, 32);
        let hinst = HINSTANCE(GetWindowLongPtrW(hwnd, GWLP_HINSTANCE) as *mut _);
        if let Ok(h) = LoadImageW(Some(hinst), PCWSTR(1 as _), IMAGE_ICON, s(32), s(32), LR_DEFAULTCOLOR) {
            send(icon, STM_SETICON, h.0 as usize, 0);
        }
        control(hwnd, w!("STATIC"), "EmojiPop", WINDOW_STYLE(0), none, -2, 64, 14, 300, 26);
        control(
            hwnd,
            w!("STATIC"),
            &format!("Version {}. Type : and a few letters in any app.", env!("CARGO_PKG_VERSION")),
            WINDOW_STYLE(0),
            none,
            ID_TAGLINE,
            64,
            40,
            370,
            20,
        );

        // General
        control(hwnd, w!("BUTTON"), "General", group, none, -1, 16, 72, W - 32, 150 + GY);
        control(hwnd, w!("BUTTON"), "Enabled", bs | WS_GROUP, none, ID_ENABLED, 32, 96, 170, 22);
        control(hwnd, w!("BUTTON"), "Start with Windows", bs, none, ID_STARTUP, 32, 122, 170, 22);
        control(hwnd, w!("BUTTON"), "Check for updates once a day", bs, none, ID_UPDATES, 210, 96, 220, 22);
        control(hwnd, w!("BUTTON"), "Check now", push, none, ID_CHECK_NOW, 210, 120, 90, 24);
        control(hwnd, w!("STATIC"), "Skin tone", WINDOW_STYLE(0), none, -1, 32, 161, 160, 20);
        // A radio group of owner-drawn swatches; arrows move (and select) within it.
        for (i, name) in TONES.iter().enumerate() {
            let first = if i == 0 { WS_GROUP } else { WINDOW_STYLE(0) };
            let style = WINDOW_STYLE((BS_OWNERDRAW | BS_NOTIFY) as u32) | first;
            control(hwnd, w!("BUTTON"), name, style, none, ID_SWATCH + i as i32, 210 + i as i32 * 37, 153, 34, 34);
        }
        control(hwnd, w!("STATIC"), "Show suggestions after", WINDOW_STYLE(0) | WS_GROUP, none, -1, 32, 200, 170, 20);
        let min = control(hwnd, w!("COMBOBOX"), "", combo, none, ID_MIN, 210, 196, 220, 200);
        for t in MINS {
            let w = wide(t);
            send(min, CB_ADDSTRING, 0, w.as_ptr() as isize);
        }
        control(hwnd, w!("STATIC"), "Start suggestions with", WINDOW_STYLE(0), none, -1, 32, 234, 170, 20);
        let trig = control(hwnd, w!("COMBOBOX"), "", combo, none, ID_TRIGGER, 210, 230, 220, 200);
        for (c, name) in settings::TRIGGERS {
            let w = wide(&format!("{c}  {name}"));
            send(trig, CB_ADDSTRING, 0, w.as_ptr() as isize);
        }

        // Your shortcuts
        control(hwnd, w!("BUTTON"), "Your shortcuts", group, none, -1, 16, 234 + GY, W - 32, 64);
        control(
            hwnd,
            w!("STATIC"),
            "",
            WINDOW_STYLE(0x4000), // SS_ENDELLIPSIS
            none,
            ID_SHORTCUTS_SUMMARY,
            32,
            262 + GY,
            168,
            20,
        );
        control(hwnd, w!("BUTTON"), "Browse emoji…", push, none, ID_BROWSE, 210, 257 + GY, 104, 28);
        control(hwnd, w!("BUTTON"), "Edit shortcuts…", push, none, ID_SHORTCUTS, 322, 257 + GY, 108, 28);

        // Exclusions
        control(hwnd, w!("BUTTON"), "Turned off in these apps and websites", group, none, -1, 16, 234 + DY, W - 32, 266);
        control(
            hwnd,
            w!("STATIC"),
            "For apps and sites that already have their own :emoji: picker.",
            WINDOW_STYLE(0),
            none,
            -1,
            32,
            258 + DY,
            400,
            20,
        );
        control(
            hwnd,
            w!("LISTBOX"),
            "",
            WINDOW_STYLE((LBS_NOTIFY | LBS_NOINTEGRALHEIGHT) as u32) | WS_VSCROLL | WS_TABSTOP,
            WS_EX_CLIENTEDGE,
            ID_LIST,
            32,
            284 + DY,
            280,
            164,
        );
        control(hwnd, w!("BUTTON"), "Add open app…", push, none, ID_ADDAPP, 322, 284 + DY, 108, 28);
        control(hwnd, w!("BUTTON"), "Remove", push, none, ID_REMOVE, 322, 318 + DY, 108, 28);
        control(hwnd, w!("BUTTON"), "Restore defaults", push, none, ID_RESTORE, 322, 420 + DY, 108, 28);
        let edit = control(
            hwnd,
            w!("EDIT"),
            "",
            WINDOW_STYLE(ES_AUTOHSCROLL as u32) | WS_TABSTOP,
            WS_EX_CLIENTEDGE,
            ID_EDIT,
            32,
            458 + DY,
            280,
            26,
        );
        let cue = wide("App (slack.exe) or website (example.com)");
        send(edit, EM_SETCUEBANNER, 1, cue.as_ptr() as isize);
        control(hwnd, w!("BUTTON"), "Add", push, none, ID_ADD, 322, 457 + DY, 108, 28);

        // Footer
        control(hwnd, w!("BUTTON"), "Clear usage history", push, none, ID_CLEAR, 16, 514 + DY, 150, 28);
        control(
            hwnd,
            w!("SysLink"),
            "<a href=\"https://github.com/pcamp96/emojipop\">GitHub</a>  ·  <a href=\"https://emojipop.campanale.me\">Website</a>",
            WS_TABSTOP,
            none,
            ID_LINK,
            182,
            520 + DY,
            160,
            22,
        );
        control(hwnd, w!("BUTTON"), "Close", WINDOW_STYLE(BS_DEFPUSHBUTTON as u32) | WS_TABSTOP, none, ID_CLOSE, W - 16 - 96, 514 + DY, 96, 28);
    }
    sync();
}

fn on_command(id: i32, code: u32) {
    match id {
        ID_ENABLED if code == BN_CLICKED => {
            let on = send(item(ID_ENABLED), BM_GETCHECK, 0, 0) == 1;
            settings::get().lock().unwrap().enabled = on;
            hook::ENABLED.store(on, Ordering::Relaxed);
            settings::save();
        }
        ID_STARTUP if code == BN_CLICKED => {
            tray::set_startup(send(item(ID_STARTUP), BM_GETCHECK, 0, 0) == 1);
        }
        ID_CHECK_NOW => tray::check_now(),
        ID_UPDATES if code == BN_CLICKED => {
            tray::set_update_check(send(item(ID_UPDATES), BM_GETCHECK, 0, 0) == 1);
        }
        id if (ID_SWATCH..ID_SWATCH + 6).contains(&id) && (code == BN_CLICKED || code == BN_SETFOCUS) => {
            let tone = (id - ID_SWATCH) as u8;
            let changed = {
                let mut s = settings::get().lock().unwrap();
                let changed = s.skin_tone != tone;
                s.skin_tone = tone;
                changed
            };
            if changed {
                settings::save();
                set_swatches(tone);
                crate::browser::notify_changed();
            }
        }
        ID_TRIGGER if code == CBN_SELCHANGE => {
            let i = send(item(ID_TRIGGER), CB_GETCURSEL, 0, 0);
            if let Some((c, _)) = settings::TRIGGERS.get(i.max(0) as usize) {
                settings::get().lock().unwrap().trigger = c.to_string();
                settings::save();
                sync();
                crate::browser::notify_changed();
            }
        }
        ID_BROWSE => crate::browser::show(),
        ID_MIN if code == CBN_SELCHANGE => {
            let i = send(item(ID_MIN), CB_GETCURSEL, 0, 0);
            if i >= 0 {
                settings::get().lock().unwrap().min_chars = i as u8 + 1;
                settings::save();
            }
        }
        ID_LIST if code == LBN_SELCHANGE => update_buttons(),
        ID_EDIT if code == EN_CHANGE => update_buttons(),
        ID_ADD => add_from_edit(),
        ID_REMOVE => remove_selected(),
        ID_ADDAPP => show_app_menu(),
        ID_SHORTCUTS => {
            if let Some(h) = hwnd() {
                crate::shortcuts_ui::show(h);
            }
        }
        ID_RESTORE => {
            settings::get().lock().unwrap().excluded =
                settings::DEFAULT_EXCLUDED.iter().map(|s| s.to_string()).collect();
            changed_exclusions();
        }
        ID_CLEAR => unsafe {
            if MessageBoxW(
                hwnd(),
                w!("Forget which emoji you use most? Suggestions go back to the default order."),
                w!("EmojiPop"),
                MB_OKCANCEL | MB_ICONQUESTION,
            ) == IDOK
            {
                settings::get().lock().unwrap().usage.clear();
                settings::save();
            }
        },
        // Enter: add the typed entry if the box has focus, else close.
        1 => unsafe {
            if GetFocus() == item(ID_EDIT) {
                add_from_edit();
            } else if let Some(h) = hwnd() {
                let _ = DestroyWindow(h);
            }
        },
        ID_CLOSE | 2 => unsafe {
            if let Some(h) = hwnd() {
                let _ = DestroyWindow(h);
            }
        },
        _ => {}
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_CREATE => {
            HWND_CELL.set(hwnd.0 as isize);
            build(hwnd);
            LRESULT(0)
        }
        WM_COMMAND => {
            on_command((wp.0 & 0xFFFF) as i32, ((wp.0 >> 16) & 0xFFFF) as u32);
            LRESULT(0)
        }
        WM_NOTIFY => {
            let hdr = unsafe { &*(lp.0 as *const NMHDR) };
            if hdr.idFrom == ID_LINK as usize && (hdr.code == NM_CLICK || hdr.code == NM_RETURN) {
                let link = unsafe { &*(lp.0 as *const NMLINK) };
                let url = String::from_utf16_lossy(&link.item.szUrl).trim_end_matches('\0').to_owned();
                let url = HSTRING::from(url);
                unsafe {
                    ShellExecuteW(Some(hwnd), w!("open"), &url, None, None, SW_SHOWNORMAL);
                }
            }
            LRESULT(0)
        }
        WM_DRAWITEM => {
            let di = unsafe { &*(lp.0 as *const DRAWITEMSTRUCT) };
            let i = di.CtlID as i32 - ID_SWATCH;
            if (0..6).contains(&i) {
                let tone = settings::get().lock().unwrap().skin_tone.min(5) as i32;
                draw_swatch(di, SWATCH_EMOJI[i as usize], i == tone);
            }
            LRESULT(1)
        }
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN => {
            let dc = HDC(wp.0 as *mut _);
            unsafe {
                SetBkMode(dc, TRANSPARENT);
                LRESULT(GetSysColorBrush(COLOR_WINDOW).0 as isize)
            }
        }
        WM_APP_SYNC => {
            sync();
            LRESULT(0)
        }
        WM_DESTROY => {
            HWND_CELL.set(0);
            unsafe {
                let _ = DeleteObject(HGDIOBJ(FONT.get() as *mut _));
                let _ = DeleteObject(HGDIOBJ(TITLE_FONT.get() as *mut _));
            }
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

pub fn notify_changed() {
    for h in [hwnd(), crate::shortcuts_ui::list_hwnd()].into_iter().flatten() {
        unsafe {
            let _ = PostMessageW(Some(h), WM_APP_SYNC, WPARAM(0), LPARAM(0));
        }
    }
}

/// Opens the Settings window, or brings it forward if it's already open.
pub fn show() {
    unsafe {
        if let Some(h) = hwnd() {
            let _ = ShowWindow(h, SW_RESTORE);
            let _ = SetForegroundWindow(h);
            return;
        }
        let hinst = HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap().0);
        let class = w!("EmojiPopSettings");
        static REGISTERED: std::sync::Once = std::sync::Once::new();
        REGISTERED.call_once(|| {
            let icc = INITCOMMONCONTROLSEX {
                dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
                dwICC: ICC_LINK_CLASS | ICC_STANDARD_CLASSES,
            };
            let _ = InitCommonControlsEx(&icc);
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(wndproc),
                hInstance: hinst,
                hIcon: LoadIconW(Some(hinst), PCWSTR(1 as _)).unwrap_or_default(),
                hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
                hbrBackground: GetSysColorBrush(COLOR_WINDOW),
                lpszClassName: class,
                ..Default::default()
            };
            RegisterClassExW(&wc);
        });

        // Size for the monitor under the mouse, centered on it.
        let mut pt = POINT::default();
        let _ = GetCursorPos(&mut pt);
        let mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
        let (mut dx, mut dy) = (96u32, 96u32);
        let _ = GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
        DPI.set(dx);
        make_fonts(dx);
        let style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
        let mut r = RECT { left: 0, top: 0, right: s(W), bottom: s(H) };
        let _ = AdjustWindowRectExForDpi(&mut r, style, false, WINDOW_EX_STYLE(0), dx);
        let (w, h) = (r.right - r.left, r.bottom - r.top);
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(mon, &mut mi);
        let work = mi.rcWork;
        let x = work.left + (work.right - work.left - w) / 2;
        let y = work.top + (work.bottom - work.top - h) / 2;
        if let Ok(h) = CreateWindowExW(
            WS_EX_CONTROLPARENT,
            class,
            w!("EmojiPop Settings"),
            style,
            x,
            y,
            w,
            h,
            None,
            None,
            Some(hinst),
            None,
        ) {
            let _ = ShowWindow(h, SW_SHOW);
            let _ = SetForegroundWindow(h);
            let _ = SetFocus(Some(item(ID_CLOSE)));
        }
    }
}
