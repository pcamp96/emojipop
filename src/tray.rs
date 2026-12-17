//! Notification-area icon and its menu.

use crate::{hook, settings};
use std::sync::atomic::{AtomicU32, Ordering};
use windows::Win32::Foundation::*;
use windows::Win32::System::LibraryLoader::GetModuleFileNameW;
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const WM_APP_TRAY: u32 = WM_APP + 30;
const ID_ENABLED: usize = 1;
const ID_STARTUP: usize = 2;
const ID_QUIT: usize = 3;
const ID_TONE: usize = 10; // 10..=15
const RUN_KEY: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const RUN_VALUE: PCWSTR = w!("EmojiPop");
const TONES: [&str; 6] = ["Default (yellow)", "Light", "Medium-light", "Medium", "Medium-dark", "Dark"];

static TASKBAR_CREATED: AtomicU32 = AtomicU32::new(0);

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
        copy_wide(&mut nid.szTip, "EmojiPop: type :name to insert an emoji");
        let _ = Shell_NotifyIconW(NIM_ADD, &nid);
    }
}

fn welcome(hwnd: HWND) {
    let mut nid = icon_data(hwnd);
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_INFO;
    copy_wide(&mut nid.szInfoTitle, "EmojiPop is running");
    copy_wide(
        &mut nid.szInfo,
        "Type a colon and a few letters anywhere, like :fire, then press Enter or Tab. Right-click this icon for options.",
    );
    unsafe {
        let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
    }
}

pub fn remove(hwnd: HWND) {
    unsafe {
        let _ = Shell_NotifyIconW(NIM_DELETE, &icon_data(hwnd));
    }
}

fn startup_enabled() -> bool {
    unsafe { RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, RRF_RT_REG_SZ, None, None, None) == ERROR_SUCCESS }
}

fn set_startup(on: bool) {
    unsafe {
        if on {
            let mut buf = [0u16; 1024];
            let n = GetModuleFileNameW(None, &mut buf) as usize;
            let cmd = format!("\"{}\"", String::from_utf16_lossy(&buf[..n]));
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
        let (enabled, tone) = {
            let s = settings::get().lock().unwrap();
            (s.enabled, s.skin_tone)
        };
        let menu = CreatePopupMenu().unwrap();
        let tones = CreatePopupMenu().unwrap();
        for (i, name) in TONES.iter().enumerate() {
            let flags = if i as u8 == tone { MF_STRING | MF_CHECKED } else { MF_STRING };
            let wide = HSTRING::from(*name);
            let _ = AppendMenuW(tones, flags, ID_TONE + i, &wide);
        }
        let _ = AppendMenuW(menu, checked(enabled), ID_ENABLED, w!("Enabled"));
        let _ = AppendMenuW(menu, MF_POPUP, tones.0 as usize, w!("Skin tone"));
        let _ = AppendMenuW(menu, checked(startup_enabled()), ID_STARTUP, w!("Start with Windows"));
        let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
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
            ID_ENABLED => {
                settings::get().lock().unwrap().enabled = !enabled;
                hook::ENABLED.store(!enabled, Ordering::Relaxed);
                settings::save();
            }
            ID_STARTUP => set_startup(!startup_enabled()),
            ID_QUIT => {
                let _ = DestroyWindow(hwnd);
            }
            c if (ID_TONE..ID_TONE + TONES.len()).contains(&c) => {
                settings::get().lock().unwrap().skin_tone = (c - ID_TONE) as u8;
                settings::save();
            }
            _ => {}
        }
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_APP_TRAY => {
            let event = (lp.0 & 0xFFFF) as u32;
            if event == WM_RBUTTONUP || event == WM_LBUTTONUP {
                show_menu(hwnd);
            }
            LRESULT(0)
        }
        WM_DESTROY => {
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

pub fn create(hinst: HINSTANCE) -> HWND {
    unsafe {
        TASKBAR_CREATED.store(RegisterWindowMessageW(w!("TaskbarCreated")), Ordering::Relaxed);
        let class = w!("EmojiPopTray");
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
        add_icon(hwnd);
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
        hwnd
    }
}
