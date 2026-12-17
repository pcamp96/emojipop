//! Watches the foreground window and decides whether EmojiPop should stay out of
//! it: excluded apps by process name, excluded websites by the browser's address bar.

use crate::settings::{self, Rule};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Threading::*;
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::PWSTR;

/// True while the foreground app or site is excluded.
pub static BLOCKED: AtomicBool = AtomicBool::new(false);
/// Set when the exclusion list changes, to re-check the current window.
pub static DIRTY: AtomicBool = AtomicBool::new(false);

const BROWSERS: &[&str] = &[
    "chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "vivaldi.exe", "opera.exe", "arc.exe", "zen.exe",
    "librewolf.exe", "waterfox.exe", "floorp.exe", "thorium.exe", "chromium.exe",
];

pub fn process_name_of_pid(pid: u32) -> Option<String> {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(h, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).is_ok();
        let _ = CloseHandle(h);
        if !ok {
            return None;
        }
        let path = String::from_utf16_lossy(&buf[..len as usize]);
        path.rsplit('\\').next().map(|s| s.to_lowercase())
    }
}

pub fn window_pid(hwnd: HWND) -> u32 {
    let mut pid = 0;
    unsafe {
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
    }
    pid
}

/// Process behind a window; for UWP apps hosted in ApplicationFrameHost, the app itself.
fn process_of(hwnd: HWND) -> Option<String> {
    let pid = window_pid(hwnd);
    let name = process_name_of_pid(pid)?;
    if name != "applicationframehost.exe" {
        return Some(name);
    }
    struct Find {
        host: u32,
        found: u32,
    }
    unsafe extern "system" fn child(h: HWND, lp: LPARAM) -> windows::core::BOOL {
        let f = unsafe { &mut *(lp.0 as *mut Find) };
        let pid = window_pid(h);
        if pid != f.host {
            f.found = pid;
            return false.into();
        }
        true.into()
    }
    let mut f = Find { host: pid, found: 0 };
    unsafe {
        let _ = EnumChildWindows(Some(hwnd), Some(child), LPARAM(&mut f as *mut Find as isize));
    }
    if f.found != 0 { process_name_of_pid(f.found) } else { Some(name) }
}

/// Reads the address bar of a Chromium or Firefox window through UI Automation.
fn browser_host(hwnd: HWND) -> Option<String> {
    unsafe {
        let auto: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
        let root = auto.ElementFromHandle(hwnd).ok()?;
        let cond = auto
            .CreatePropertyCondition(UIA_ControlTypePropertyId, &VARIANT::from(UIA_EditControlTypeId.0))
            .ok()?;
        let edit = root.FindFirst(TreeScope_Descendants, &cond).ok()?;
        let vp: IUIAutomationValuePattern = edit.GetCurrentPatternAs(UIA_ValuePatternId).ok()?;
        let value = vp.CurrentValue().ok()?.to_string();
        settings::host_of(&value).filter(|h| h.contains('.') || h == "localhost")
    }
}

fn title_of(hwnd: HWND) -> String {
    let mut buf = [0u16; 512];
    // InternalGetWindowText never sends a message, so a hung app can't block us.
    let n = unsafe { InternalGetWindowText(hwnd, &mut buf) };
    String::from_utf16_lossy(&buf[..n.max(0) as usize])
}

/// With EMOJIPOP_LOG set, decisions go to %TEMP%\emojipop.log for troubleshooting.
fn log(line: &str) {
    if std::env::var_os("EMOJIPOP_LOG").is_none() {
        return;
    }
    if let Some(dir) = std::env::var_os("TEMP") {
        use std::io::Write;
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(std::path::Path::new(&dir).join("emojipop.log")) {
            let _ = writeln!(f, "{line}");
        }
    }
}

fn is_blocked(hwnd: HWND, title: &str) -> bool {
    if hwnd.is_invalid() || window_pid(hwnd) == std::process::id() {
        return true;
    }
    let rules: Vec<Rule> = settings::get().lock().unwrap().excluded.iter().filter_map(|e| settings::parse_rule(e)).collect();
    if rules.is_empty() {
        return false;
    }
    let Some(process) = process_of(hwnd) else { return false };
    if rules.iter().any(|r| matches!(r, Rule::Process(p) if *p == process)) {
        log(&format!("{process} blocked=true (app)"));
        return true;
    }
    let sites: Vec<&str> = rules.iter().filter_map(|r| if let Rule::Site(s) = r { Some(s.as_str()) } else { None }).collect();
    if sites.is_empty() || !BROWSERS.contains(&process.as_str()) {
        return false;
    }
    if let Some(host) = browser_host(hwnd) {
        let blocked = sites.iter().any(|s| settings::site_matches(&host, s));
        log(&format!("{process} site={host} blocked={blocked}"));
        return blocked;
    }
    // Address bar unreadable: X's tab titles end in " / X".
    let blocked = sites.iter().any(|s| *s == "x.com" || *s == "twitter.com") && title.contains(" / X");
    log(&format!("{process} site=? title-check blocked={blocked}"));
    blocked
}

pub fn spawn() {
    std::thread::Builder::new()
        .name("emojipop-context".into())
        .spawn(|| unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            let mut last = (HWND::default(), String::new());
            loop {
                let fg = GetForegroundWindow();
                let title = title_of(fg);
                let dirty = DIRTY.swap(false, Ordering::SeqCst);
                if dirty || fg != last.0 || title != last.1 {
                    BLOCKED.store(is_blocked(fg, &title), Ordering::SeqCst);
                    last = (fg, title);
                }
                std::thread::sleep(Duration::from_millis(150));
            }
        })
        .expect("spawn context thread");
}
