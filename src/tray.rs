//! Notification-area icon and its menu.

use crate::{hook, settings};
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, Ordering};
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleFileNameW;
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const WM_APP_TRAY: u32 = WM_APP + 30;
/// Sent by a second launch of EmojiPop (from the Start menu, say) to open Settings.
pub const WM_APP_SHOW_SETTINGS: u32 = WM_APP + 31;
pub const CLASS: PCWSTR = w!("EmojiPopTray");
const ID_ENABLED: usize = 1;
const ID_SETTINGS: usize = 2;
const ID_QUIT: usize = 3;
const ID_UPDATE: usize = 4;
const ID_BROWSE: usize = 5;
const ID_CHECK: usize = 6;
/// The update check found a newer version (posted by `update::check`).
const WM_APP_UPDATE_FOUND: u32 = WM_APP + 32;
/// The answer to the ask-once dialog: wparam 1 = yes.
const WM_APP_UPDATE_ANSWER: u32 = WM_APP + 33;
/// Update now, from the answer to a check by hand.
const WM_APP_UPDATE_INSTALL: u32 = WM_APP + 34;
const NIN_BALLOONUSERCLICK: u32 = WM_USER + 5;
const TIMER_ASK: usize = 1;
const TIMER_CHECK: usize = 2;
const RUN_KEY: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const RUN_VALUE: PCWSTR = w!("EmojiPop");

static TASKBAR_CREATED: AtomicU32 = AtomicU32::new(0);
static TRAY: AtomicIsize = AtomicIsize::new(0);
/// The balloon on screen is the update one, so clicking it installs.
static UPDATE_BALLOON: AtomicBool = AtomicBool::new(false);

fn copy_wide(dst: &mut [u16], s: &str) {
    let max = dst.len() - 1;
    for (d, c) in dst.iter_mut().take(max).zip(s.encode_utf16().chain(std::iter::once(0))) {
        *d = c;
    }
}

fn icon_data(hwnd: HWND) -> NOTIFYICONDATAW {
    NOTIFYICONDATAW {
        cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        ..Default::default()
    }
}

fn add_icon(hwnd: HWND) {
    unsafe {
        let hinst = HINSTANCE(GetWindowLongPtrW(hwnd, GWLP_HINSTANCE) as *mut _);
        let cx = GetSystemMetrics(SM_CXSMICON);
        let icon = LoadImageW(Some(hinst), PCWSTR(1 as _), IMAGE_ICON, cx, cx, LR_DEFAULTCOLOR)
            .map(|h| HICON(h.0))
            .unwrap_or_default();
        let mut nid = icon_data(hwnd);
        nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
        nid.uCallbackMessage = WM_APP_TRAY;
        nid.hIcon = icon;
        copy_wide(&mut nid.szTip, "EmojiPop: click for settings");
        let _ = Shell_NotifyIconW(NIM_ADD, &nid);
    }
}

fn welcome(hwnd: HWND) {
    UPDATE_BALLOON.store(false, Ordering::Relaxed);
    let mut nid = icon_data(hwnd);
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_INFO;
    copy_wide(&mut nid.szInfoTitle, "EmojiPop is running");
    copy_wide(
        &mut nid.szInfo,
        "Type a colon and a few letters anywhere, like :fire, then press Enter or Tab. Click this icon for settings.",
    );
    unsafe {
        let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
    }
}

fn update_balloon(hwnd: HWND, version: &str) {
    UPDATE_BALLOON.store(true, Ordering::Relaxed);
    let mut nid = icon_data(hwnd);
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_INFO;
    copy_wide(&mut nid.szInfoTitle, "EmojiPop update");
    copy_wide(&mut nid.szInfo, &format!("EmojiPop {version} is available. Click to update."));
    unsafe {
        let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
    }
}

fn tray_hwnd() -> HWND {
    HWND(TRAY.load(Ordering::Relaxed) as *mut _)
}

/// The Settings checkbox. Turning it on checks right away if a day has passed.
pub fn set_update_check(on: bool) {
    settings::get().lock().unwrap().update_check = Some(on);
    settings::save();
    if on {
        crate::update::check(tray_hwnd(), WM_APP_UPDATE_FOUND, false);
    }
}

/// Check for updates… in the menu, and Check now in Settings.
pub fn check_now() {
    crate::update::check_now(tray_hwnd(), WM_APP_UPDATE_INSTALL);
}

fn install_update() {
    if let Some(v) = crate::update::AVAILABLE.lock().unwrap().clone() {
        crate::update::install(v, startup_enabled());
    }
}

pub fn remove(hwnd: HWND) {
    unsafe {
        let _ = Shell_NotifyIconW(NIM_DELETE, &icon_data(hwnd));
    }
}

pub fn startup_enabled() -> bool {
    unsafe { RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, RRF_RT_REG_SZ, None, None, None) == ERROR_SUCCESS }
}

pub fn set_startup(on: bool) {
    unsafe {
        if on {
            let mut buf = [0u16; 1024];
            let n = GetModuleFileNameW(None, &mut buf) as usize;
            let cmd = format!("\"{}\" --background", String::from_utf16_lossy(&buf[..n]));
            let wide: Vec<u16> = cmd.encode_utf16().chain(std::iter::once(0)).collect();
            let _ = RegSetKeyValueW(
                HKEY_CURRENT_USER,
                RUN_KEY,
                RUN_VALUE,
                REG_SZ.0,
                Some(wide.as_ptr() as *const _),
                (wide.len() * 2) as u32,
            );
        } else {
            let _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE);
        }
    }
}

fn checked(on: bool) -> MENU_ITEM_FLAGS {
    if on { MF_STRING | MF_CHECKED } else { MF_STRING }
}

fn show_menu(hwnd: HWND) {
    unsafe {
        let enabled = settings::get().lock().unwrap().enabled;
        let menu = CreatePopupMenu().unwrap();
        if let Some(v) = crate::update::AVAILABLE.lock().unwrap().clone() {
            let _ = AppendMenuW(menu, MF_STRING, ID_UPDATE, &HSTRING::from(format!("Update to {v}…")));
            let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
        }
        let _ = AppendMenuW(menu, MF_STRING, ID_SETTINGS, w!("Settings…"));
        let _ = SetMenuDefaultItem(menu, ID_SETTINGS as u32, 0);
        let _ = AppendMenuW(menu, MF_STRING, ID_BROWSE, w!("Browse emoji…"));
        let _ = AppendMenuW(menu, checked(enabled), ID_ENABLED, w!("Enabled"));
        let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
        let _ = AppendMenuW(menu, MF_STRING, ID_CHECK, w!("Check for updates…"));
        let _ = AppendMenuW(menu, MF_STRING, ID_QUIT, w!("Quit EmojiPop"));

        let mut pt = POINT::default();
        let _ = GetCursorPos(&mut pt);
        // Required so the menu closes when the user clicks elsewhere.
        let _ = SetForegroundWindow(hwnd);
        let cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y, None, hwnd, None).0
            as usize;
        let _ = PostMessageW(Some(hwnd), WM_NULL, WPARAM(0), LPARAM(0));
        let _ = DestroyMenu(menu);

        match cmd {
            ID_SETTINGS => crate::settings_ui::show(),
            ID_ENABLED => {
                settings::get().lock().unwrap().enabled = !enabled;
                hook::ENABLED.store(!enabled, Ordering::Relaxed);
                settings::save();
                crate::settings_ui::notify_changed();
            }
            ID_UPDATE => install_update(),
            ID_BROWSE => crate::browser::show(),
            ID_CHECK => check_now(),
            ID_QUIT => {
                let _ = DestroyWindow(hwnd);
            }
            _ => {}
        }
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_APP_TRAY => {
            let event = (lp.0 & 0xFFFF) as u32;
            if event == WM_RBUTTONUP {
                show_menu(hwnd);
            } else if event == WM_LBUTTONUP {
                crate::settings_ui::show();
            } else if event == NIN_BALLOONUSERCLICK && UPDATE_BALLOON.swap(false, Ordering::Relaxed) {
                install_update();
            }
            LRESULT(0)
        }
        WM_APP_UPDATE_FOUND => {
            let found = crate::update::AVAILABLE.lock().unwrap().clone();
            if let Some(v) = found {
                let new = {
                    let mut s = settings::get().lock().unwrap();
                    let new = s.notified_version != v;
                    s.notified_version = v.clone();
                    new
                };
                if new {
                    settings::save();
                    // A check by hand waiting on this one answers in its own dialog instead.
                    if !crate::update::manual_running() {
                        update_balloon(hwnd, &v);
                    }
                }
            }
            LRESULT(0)
        }
        WM_APP_UPDATE_INSTALL => {
            install_update();
            LRESULT(0)
        }
        WM_APP_UPDATE_ANSWER => {
            set_update_check(wp.0 == 1);
            crate::settings_ui::notify_changed();
            LRESULT(0)
        }
        WM_TIMER => {
            if wp.0 == TIMER_ASK {
                let _ = unsafe { KillTimer(Some(hwnd), TIMER_ASK) };
                if settings::get().lock().unwrap().update_check.is_none() {
                    crate::update::ask(hwnd, WM_APP_UPDATE_ANSWER);
                }
            } else if wp.0 == TIMER_CHECK {
                // First tick a minute after launch, then every three hours; at most one request a day.
                unsafe { SetTimer(Some(hwnd), TIMER_CHECK, 3 * 60 * 60 * 1000, None) };
                crate::update::check(hwnd, WM_APP_UPDATE_FOUND, false);
            }
            LRESULT(0)
        }
        WM_APP_SHOW_SETTINGS => {
            crate::settings_ui::show();
            LRESULT(0)
        }
        WM_DESTROY => {
            if let Some(h) = crate::settings_ui::hwnd() {
                let _ = unsafe { DestroyWindow(h) };
            }
            remove(hwnd);
            unsafe { PostQuitMessage(0) };
            LRESULT(0)
        }
        m if m != 0 && m == TASKBAR_CREATED.load(Ordering::Relaxed) => {
            add_icon(hwnd);
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

/// Creates the tray icon. Returns true on the very first run.
pub fn create(hinst: HINSTANCE) -> bool {
    unsafe {
        TASKBAR_CREATED.store(RegisterWindowMessageW(w!("TaskbarCreated")), Ordering::Relaxed);
        let class = CLASS;
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(wndproc),
            hInstance: hinst,
            lpszClassName: class,
            ..Default::default()
        };
        RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            class,
            w!("EmojiPop"),
            WS_OVERLAPPED,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(hinst),
            None,
        )
        .expect("create tray window");
        TRAY.store(hwnd.0 as isize, Ordering::Relaxed);
        add_icon(hwnd);
        if settings::get().lock().unwrap().update_check.is_none() {
            SetTimer(Some(hwnd), TIMER_ASK, 8_000, None);
        }
        SetTimer(Some(hwnd), TIMER_CHECK, 60_000, None);
        crate::update::cleanup();
        crate::update::restore_available();
        let first_run = {
            let mut s = settings::get().lock().unwrap();
            let first = !s.welcomed;
            s.welcomed = true;
            first
        };
        if first_run {
            welcome(hwnd);
            settings::save();
        }
        first_run
    }
}
