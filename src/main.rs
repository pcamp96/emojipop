#![cfg_attr(not(test), windows_subsystem = "windows")]
//! EmojiPop: type `:name` anywhere on Windows and pick an emoji, snippet or image from a popup.
//!
//! `EmojiPop.exe` starts it, or opens Settings if it's already running.
//! `EmojiPop.exe --background` starts it without opening anything (used at sign-in).
//! `EmojiPop.exe --quit` closes a running copy and waits for it to exit (used by the installer).

mod browser;
mod caret;
mod clipboard;
mod context;
mod data;
mod emojidraw;
mod engine;
mod hook;
mod image;
mod popup;
mod settings;
mod settings_ui;
mod shortcuts_ui;
mod tray;
mod update;

use std::sync::OnceLock;
use std::sync::atomic::Ordering;
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

pub fn db() -> &'static [data::Emoji] {
    static DB: OnceLock<Vec<data::Emoji>> = OnceLock::new();
    DB.get_or_init(data::load)
}

/// Talks to the copy that's already running.
fn signal_running(quit: bool) {
    unsafe {
        let Ok(tray) = FindWindowW(tray::CLASS, None) else { return };
        if quit {
            let mut pid = 0;
            GetWindowThreadProcessId(tray, Some(&mut pid));
            let process = OpenProcess(PROCESS_SYNCHRONIZE, false, pid).ok();
            let _ = PostMessageW(Some(tray), WM_CLOSE, WPARAM(0), LPARAM(0));
            if let Some(p) = process {
                let _ = WaitForSingleObject(p, 5000);
                let _ = CloseHandle(p);
            }
        } else {
            let mut pid = 0;
            GetWindowThreadProcessId(tray, Some(&mut pid));
            let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(pid);
            let _ = PostMessageW(Some(tray), tray::WM_APP_SHOW_SETTINGS, WPARAM(0), LPARAM(0));
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).map(|a| a.to_lowercase()).collect();
    let quit = args.iter().any(|a| a == "--quit");
    let background = args.iter().any(|a| a == "--background");
    unsafe {
        let instance = CreateMutexW(None, true, w!("Local\\EmojiPop.SingleInstance"));
        if GetLastError() == ERROR_ALREADY_EXISTS || quit {
            if let Ok(h) = instance {
                let _ = CloseHandle(h);
            }
            signal_running(quit);
            return;
        }
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        db();
        hook::ENABLED.store(settings::get().lock().unwrap().enabled, Ordering::Relaxed);

        let hinst = HINSTANCE(GetModuleHandleW(None).expect("module handle").0);
        let popup = popup::create(hinst);
        hook::UI_HWND.store(popup.0 as isize, Ordering::SeqCst);
        let first_run = tray::create(hinst);
        context::spawn();
        hook::spawn();
        if !background && !first_run {
            settings_ui::show();
        }

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let windows = [shortcuts_ui::dialog_hwnd(), shortcuts_ui::list_hwnd(), settings_ui::hwnd(), browser::hwnd()];
            if windows.into_iter().flatten().any(|w| IsDialogMessageW(w, &msg).as_bool()) {
                continue;
            }
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        hook::stop();
    }
}
