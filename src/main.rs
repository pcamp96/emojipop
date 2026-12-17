#![cfg_attr(not(test), windows_subsystem = "windows")]
//! EmojiPop: type `:name` anywhere on Windows and pick an emoji from a popup.

mod caret;
mod data;
mod engine;
mod hook;
mod popup;
mod settings;
mod tray;

use std::sync::OnceLock;
use std::sync::atomic::Ordering;
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::w;

pub fn db() -> &'static [data::Emoji] {
    static DB: OnceLock<Vec<data::Emoji>> = OnceLock::new();
    DB.get_or_init(data::load)
}

fn main() {
    unsafe {
        let _instance = CreateMutexW(None, true, w!("Local\\EmojiPop.SingleInstance"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            return;
        }
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        db();
        hook::ENABLED.store(settings::get().lock().unwrap().enabled, Ordering::Relaxed);

        let hinst = HINSTANCE(GetModuleHandleW(None).expect("module handle").0);
        let popup = popup::create(hinst);
        hook::UI_HWND.store(popup.0 as isize, Ordering::SeqCst);
        tray::create(hinst);
        hook::spawn();

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        hook::stop();
    }
}
