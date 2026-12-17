//! Pasting snippets and images: save the clipboard, put our content on it, send Ctrl+V, then put
//! the saved clipboard back. Runs on its own thread so the keyboard hook never waits.

use crate::hook::{backspaces, key_input};
use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::{BI_RGB, BITMAPINFOHEADER};
use windows::Win32::System::Com::*;
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::*;
use windows::Win32::System::Ole::*;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::DROPFILES;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

pub enum Payload {
    Text(String),
    Image(PathBuf),
}

const WM_APP_JOB: u32 = WM_APP + 30;
/// How long the pasted content stays on the clipboard before the old content comes back.
const HOLD: Duration = Duration::from_millis(500);
/// Bitmap formats are made at most this big; the file itself is pasted as-is.
const MAX_BITMAP: u32 = 2048;

static JOBS: Mutex<VecDeque<(usize, Payload)>> = Mutex::new(VecDeque::new());
static TID: AtomicU32 = AtomicU32::new(0);

/// Deletes `backspaces` characters, then pastes `payload`.
pub fn paste(backspaces: usize, payload: Payload) {
    JOBS.lock().unwrap().push_back((backspaces, payload));
    if TID.load(Ordering::SeqCst) == 0 {
        start();
    }
    unsafe {
        let _ = PostThreadMessageW(TID.load(Ordering::SeqCst), WM_APP_JOB, WPARAM(0), LPARAM(0));
    }
}

fn start() {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name("emojipop-paste".into())
        .spawn(move || unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            let mut msg = MSG::default();
            let _ = PeekMessageW(&mut msg, None, WM_USER, WM_USER, PM_NOREMOVE);
            // A message-only window to own the clipboard while our content is on it.
            let owner = CreateWindowExW(
                WINDOW_EX_STYLE(0),
                w!("STATIC"),
                w!("EmojiPop clipboard"),
                WINDOW_STYLE(0),
                0,
                0,
                0,
                0,
                Some(HWND_MESSAGE),
                None,
                None,
                None,
            )
            .unwrap_or_default();
            TID.store(GetCurrentThreadId(), Ordering::SeqCst);
            let _ = tx.send(());
            while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                if msg.message == WM_APP_JOB {
                    loop {
                        let job = JOBS.lock().unwrap().pop_front();
                        let Some((n, payload)) = job else { break };
                        run(owner, n, &payload);
                    }
                } else {
                    let _ = TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
        })
        .expect("spawn paste thread");
    let _ = rx.recv();
}

/// Keeps the thread responsive (clipboard messages) while waiting.
fn pump_for(d: Duration) {
    let end = Instant::now() + d;
    unsafe {
        loop {
            let left = end.saturating_duration_since(Instant::now());
            if left.is_zero() {
                break;
            }
            MsgWaitForMultipleObjects(None, false, left.as_millis() as u32, QS_ALLINPUT);
            let mut msg = MSG::default();
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                // New jobs wait in JOBS; the main loop picks them up next.
                if msg.message != WM_APP_JOB {
                    let _ = TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
        }
    }
}

fn open(owner: HWND) -> bool {
    for _ in 0..20 {
        if unsafe { OpenClipboard(Some(owner)) }.is_ok() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
    false
}

fn register(name: &str) -> u32 {
    unsafe { RegisterClipboardFormatW(&HSTRING::from(name)) }
}

/// Formats whose handle isn't plain memory (bitmaps, metafiles, palettes, private handles).
fn is_handle_format(f: u32) -> bool {
    matches!(f, 2 | 3 | 9 | 14 | 0x80 | 0x82 | 0x83 | 0x8E) || (0x200..=0x3FF).contains(&f)
}

fn save(owner: HWND) -> Option<Vec<(u32, Vec<u8>)>> {
    if !open(owner) {
        return None;
    }
    let mut saved = Vec::new();
    unsafe {
        let mut f = 0;
        loop {
            f = EnumClipboardFormats(f);
            if f == 0 {
                break;
            }
            if is_handle_format(f) {
                continue;
            }
            let Ok(h) = GetClipboardData(f) else { continue };
            let g = HGLOBAL(h.0);
            let len = GlobalSize(g);
            if len == 0 || len > 256 << 20 {
                continue;
            }
            let p = GlobalLock(g) as *const u8;
            if p.is_null() {
                continue;
            }
            saved.push((f, std::slice::from_raw_parts(p, len).to_vec()));
            let _ = GlobalUnlock(g);
        }
        let _ = CloseClipboard();
    }
    Some(saved)
}

/// Replaces the clipboard with `formats`; returns the clipboard's sequence number afterwards.
fn set(owner: HWND, formats: &[(u32, Vec<u8>)]) -> Option<u32> {
    if !open(owner) {
        return None;
    }
    unsafe {
        let _ = EmptyClipboard();
        // Keep our content and the restore out of clipboard history and cloud sync.
        let no = 0u32.to_le_bytes().to_vec();
        let extra = [
            (register("ExcludeClipboardContentFromMonitorProcessing"), no.clone()),
            (register("CanIncludeInClipboardHistory"), no.clone()),
            (register("CanUploadToCloudClipboard"), no),
        ];
        for (f, bytes) in formats.iter().chain(extra.iter()) {
            let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1)) else { continue };
            let p = GlobalLock(g) as *mut u8;
            if p.is_null() {
                let _ = GlobalFree(Some(g));
                continue;
            }
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len());
            let _ = GlobalUnlock(g);
            if SetClipboardData(*f, Some(HANDLE(g.0))).is_err() {
                let _ = GlobalFree(Some(g));
            }
        }
        let _ = CloseClipboard();
        Some(GetClipboardSequenceNumber())
    }
}

fn utf16z(s: &str) -> Vec<u8> {
    s.encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect()
}

fn text_formats(t: &str) -> Vec<(u32, Vec<u8>)> {
    let crlf = t.replace("\r\n", "\n").replace('\n', "\r\n");
    vec![(CF_UNICODETEXT.0 as u32, utf16z(&crlf))]
}

fn dib(b: &crate::image::Bitmap) -> Vec<u8> {
    let header = BITMAPINFOHEADER {
        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: b.w as i32,
        biHeight: b.h as i32,
        biPlanes: 1,
        biBitCount: 32,
        biCompression: BI_RGB.0,
        biSizeImage: b.w * b.h * 4,
        ..Default::default()
    };
    let mut out = Vec::with_capacity(40 + b.px.len());
    out.extend_from_slice(unsafe {
        std::slice::from_raw_parts(&header as *const _ as *const u8, std::mem::size_of::<BITMAPINFOHEADER>())
    });
    // Bottom-up rows, composited on white: plenty of apps ignore alpha in a DIB.
    for y in (0..b.h).rev() {
        let row = &b.px[(y * b.w * 4) as usize..((y + 1) * b.w * 4) as usize];
        for p in row.chunks_exact(4) {
            let a = p[3] as u32;
            for c in &p[..3] {
                out.push(((*c as u32 * a + 255 * (255 - a) + 127) / 255) as u8);
            }
            out.push(255);
        }
    }
    out
}

fn image_formats(path: &PathBuf) -> Vec<(u32, Vec<u8>)> {
    let mut out = Vec::new();
    // The file itself: apps that take files (Teams, Outlook, Discord, Slack, browsers) keep GIFs animated.
    let wpath: Vec<u8> = path.as_os_str().to_string_lossy().encode_utf16().chain([0, 0]).flat_map(u16::to_le_bytes).collect();
    let df = DROPFILES { pFiles: std::mem::size_of::<DROPFILES>() as u32, fWide: true.into(), ..Default::default() };
    let mut drop = unsafe {
        std::slice::from_raw_parts(&df as *const _ as *const u8, std::mem::size_of::<DROPFILES>()).to_vec()
    };
    drop.extend_from_slice(&wpath);
    out.push((CF_HDROP.0 as u32, drop));
    out.push((register("Preferred DropEffect"), (DROPEFFECT_COPY.0).to_le_bytes().to_vec()));

    let raw = std::fs::read(path).unwrap_or_default();
    let ext = crate::settings::image_ext(path);
    // Pictures for apps that only take a bitmap (Word, OneNote, many web editors).
    if let Some(b) = crate::image::first_frame(path, MAX_BITMAP) {
        let small_png = ext == Some("png") && raw.len() > 8;
        let png = if small_png { Some(raw.clone()) } else { crate::image::encode_png(&b) };
        if let Some(png) = png {
            out.push((register("PNG"), png));
        }
        out.push((CF_DIB.0 as u32, dib(&b)));
    }
    if ext == Some("gif") && !raw.is_empty() {
        out.push((register("GIF"), raw));
    }
    out
}

fn release_shift() -> Vec<INPUT> {
    // Shift is often still down from typing the closing colon; Ctrl+Shift+V pastes plain text.
    let mut v = Vec::new();
    for k in [VK_LSHIFT, VK_RSHIFT] {
        if unsafe { GetAsyncKeyState(k.0 as i32) } < 0 {
            v.push(key_input(k, 0, KEYEVENTF_KEYUP));
        }
    }
    v
}

fn run(owner: HWND, n: usize, payload: &Payload) {
    let formats = match payload {
        Payload::Text(t) => text_formats(t),
        Payload::Image(p) => image_formats(p),
    };
    let saved = save(owner);
    let Some(seq) = set(owner, &formats) else { return };
    let mut inputs = backspaces(n);
    inputs.extend(release_shift());
    inputs.push(key_input(VK_CONTROL, 0, KEYBD_EVENT_FLAGS(0)));
    inputs.push(key_input(VK_V, 0, KEYBD_EVENT_FLAGS(0)));
    inputs.push(key_input(VK_V, 0, KEYEVENTF_KEYUP));
    inputs.push(key_input(VK_CONTROL, 0, KEYEVENTF_KEYUP));
    unsafe {
        SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
    pump_for(HOLD);
    // Put the old clipboard back, unless something else was copied meanwhile.
    if let Some(saved) = saved
        && unsafe { GetClipboardSequenceNumber() } == seq
    {
        if saved.is_empty() {
            if open(owner) {
                unsafe {
                    let _ = EmptyClipboard();
                    let _ = CloseClipboard();
                }
            }
        } else {
            set(owner, &saved);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_uses_crlf() {
        let f = text_formats("a\nb\r\nc");
        let units: Vec<u16> = f[0].1.chunks(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        assert_eq!(String::from_utf16_lossy(&units), "a\r\nb\r\nc\0");
    }

    #[test]
    fn dib_is_bottom_up_on_white() {
        let b = crate::image::Bitmap { w: 1, h: 2, px: vec![0, 0, 0, 0, 10, 20, 30, 255] };
        let d = dib(&b);
        assert_eq!(d.len(), 40 + 8);
        assert_eq!(&d[40..], &[10, 20, 30, 255, 255, 255, 255, 255]);
    }
}
