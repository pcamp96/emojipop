//! Opt-in update check (spec: design/update-check.md). Once a day, and only after the user said yes,
//! EmojiPop fetches https://emojipop.campanale.me/version.json and nothing else. Installing an update
//! downloads the signed installer from the GitHub release and runs it.

use crate::settings;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};
use windows::Win32::Foundation::*;
use windows::Win32::Networking::WinHttp::*;
use windows::Win32::Security::Cryptography::*;
use windows::Win32::Security::WinTrust::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const FEED_HOST: &str = "emojipop.campanale.me";
const FEED_PATH: &str = "/version.json";
const MAX_FEED: usize = 4096;
const MAX_INSTALLER: usize = 64 << 20;
const DAY: u64 = 24 * 60 * 60;
const SIGNER: &str = "Patrick Campanale";

/// Newer version found by the last check, for the tray menu.
pub static AVAILABLE: Mutex<Option<String>> = Mutex::new(None);
static BUSY: AtomicBool = AtomicBool::new(false);
/// A check by hand is running or its answer is on screen.
static MANUAL: AtomicBool = AtomicBool::new(false);

/// A check by hand is waiting or showing its answer, which then announces any new version itself.
pub fn manual_running() -> bool {
    MANUAL.load(Ordering::SeqCst)
}

/// What a check by hand found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Manual {
    Found,
    Latest,
    Failed,
}

/// The answer for the version the feed named (`None` when the request or the file failed).
pub fn manual_result(feed: Option<&str>) -> Manual {
    match feed.and_then(parse_version) {
        None => Manual::Failed,
        Some(v) if v > running() => Manual::Found,
        Some(_) => Manual::Latest,
    }
}

pub type Version = (u32, u32, u32);

/// `1.2.3` only: three numbers of 1 to 4 digits.
pub fn parse_version(s: &str) -> Option<Version> {
    let parts: Vec<&str> = s.split('.').collect();
    if parts.len() != 3 || parts.iter().any(|p| p.is_empty() || p.len() > 4 || !p.bytes().all(|b| b.is_ascii_digit())) {
        return None;
    }
    Some((parts[0].parse().ok()?, parts[1].parse().ok()?, parts[2].parse().ok()?))
}

/// The `version` from the feed, if it's valid.
pub fn parse_feed(body: &[u8]) -> Option<String> {
    if body.len() > MAX_FEED {
        return None;
    }
    let v: serde_json::Value = serde_json::from_slice(body).ok()?;
    let ver = v.get("version")?.as_str()?;
    parse_version(ver).map(|_| ver.to_owned())
}

pub fn running() -> Version {
    parse_version(env!("CARGO_PKG_VERSION")).unwrap_or((0, 0, 0))
}

/// Debug builds can point the check at a test server.
fn debug_override(var: &str) -> Option<String> {
    if cfg!(debug_assertions) { std::env::var(var).ok() } else { None }
}

fn feed_url() -> String {
    debug_override("EMOJIPOP_FEED_URL").unwrap_or_else(|| format!("https://{FEED_HOST}{FEED_PATH}"))
}

pub fn installer_url(v: &str) -> String {
    if let Some(u) = debug_override("EMOJIPOP_INSTALLER_URL") {
        return u;
    }
    format!("https://github.com/pcamp96/emojipop/releases/download/v{v}/EmojiPop-Setup.exe")
}

pub fn release_page(v: &str) -> String {
    format!("https://github.com/pcamp96/emojipop/releases/tag/v{v}")
}

/// A day has passed since `last`, or the clock was set back past it.
fn due(last: u64, now: u64) -> bool {
    last > now || now - last >= DAY
}

/// At launch: a version already announced and still newer keeps its menu item without a request.
pub fn restore_available() {
    let v = settings::get().lock().unwrap().notified_version.clone();
    if parse_version(&v).is_some_and(|p| p > running()) {
        *AVAILABLE.lock().unwrap() = Some(v);
    }
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

fn w(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// HTTPS GET, following redirects (never to plain HTTP), at most `max` bytes. No cookies, no cache.
fn get(url: &str, max: usize, timeout_ms: i32) -> Option<Vec<u8>> {
    // Plain HTTP only in debug builds, for testing against a local server.
    let (rest, secure) = match url.strip_prefix("https://") {
        Some(r) => (r, true),
        None if cfg!(debug_assertions) => (url.strip_prefix("http://")?, false),
        None => return None,
    };
    let (hostport, path) = rest.split_once('/').map(|(h, p)| (h, format!("/{p}"))).unwrap_or((rest, "/".into()));
    let (host, port) = match hostport.rsplit_once(':') {
        Some((h, p)) => (h, p.parse().ok()?),
        None => (hostport, if secure { 443 } else { 80 }),
    };
    unsafe {
        let agent = w("EmojiPop");
        let session = WinHttpOpen(PCWSTR(agent.as_ptr()), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0);
        if session.is_null() {
            return None;
        }
        let close = |h: *mut core::ffi::c_void| {
            if !h.is_null() {
                let _ = WinHttpCloseHandle(h);
            }
        };
        let _ = WinHttpSetTimeouts(session, timeout_ms, timeout_ms, timeout_ms, timeout_ms);
        let host_w = w(host);
        let conn = WinHttpConnect(session, PCWSTR(host_w.as_ptr()), port, 0);
        let path_w = w(&path);
        let get_w = w("GET");
        let req = if conn.is_null() {
            std::ptr::null_mut()
        } else {
            WinHttpOpenRequest(
                conn,
                PCWSTR(get_w.as_ptr()),
                PCWSTR(path_w.as_ptr()),
                PCWSTR::null(),
                PCWSTR::null(),
                std::ptr::null(),
                if secure { WINHTTP_FLAG_SECURE | WINHTTP_FLAG_REFRESH } else { WINHTTP_FLAG_REFRESH },
            )
        };
        let mut out = None;
        if !req.is_null() {
            let off = WINHTTP_DISABLE_COOKIES.to_le_bytes();
            let _ = WinHttpSetOption(Some(req), WINHTTP_OPTION_DISABLE_FEATURE, Some(&off));
            if WinHttpSendRequest(req, None, None, 0, 0, 0).is_ok() && WinHttpReceiveResponse(req, std::ptr::null_mut()).is_ok() {
                let mut status = 0u32;
                let mut len = 4u32;
                let ok = WinHttpQueryHeaders(
                    req,
                    WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                    PCWSTR::null(),
                    Some(&mut status as *mut u32 as *mut _),
                    &mut len,
                    std::ptr::null_mut(),
                )
                .is_ok();
                if ok && status == 200 {
                    let mut body = Vec::new();
                    let mut buf = vec![0u8; 64 * 1024];
                    loop {
                        let mut n = 0u32;
                        if WinHttpReadData(req, buf.as_mut_ptr() as *mut _, buf.len() as u32, &mut n).is_err() {
                            body.clear();
                            break;
                        }
                        if n == 0 {
                            out = Some(std::mem::take(&mut body));
                            break;
                        }
                        body.extend_from_slice(&buf[..n as usize]);
                        if body.len() > max {
                            break;
                        }
                    }
                }
            }
        }
        close(req);
        close(conn);
        close(session);
        out
    }
}

/// Checks now if the user opted in and a day has passed (or `force`). Runs in the background and
/// posts `msg` to `notify` when a newer version is found.
pub fn check(notify: HWND, msg: u32, force: bool) {
    {
        let mut s = settings::get().lock().unwrap();
        if s.update_check != Some(true) || (!force && !due(s.last_update_check, now())) {
            return;
        }
        // Recorded before the request, so a failing network is tried at most once a day.
        s.last_update_check = now();
    }
    settings::save();
    if BUSY.swap(true, Ordering::SeqCst) {
        return;
    }
    let hwnd = notify.0 as isize;
    std::thread::spawn(move || {
        let found = get(&feed_url(), MAX_FEED, 15_000)
            .and_then(|b| parse_feed(&b))
            .filter(|v| parse_version(v).is_some_and(|p| p > running()));
        BUSY.store(false, Ordering::SeqCst);
        if let Some(v) = found {
            *AVAILABLE.lock().unwrap() = Some(v);
            unsafe {
                let _ = PostMessageW(Some(HWND(hwnd as *mut _)), msg, WPARAM(0), LPARAM(0));
            }
        }
    });
}

/// A check the user asked for (menu or Settings). It's permission for this one request whatever
/// `update_check` says, counts as the day's check when that's on, and always answers in a dialog.
/// Posts `install_msg` to `notify` if the user chooses Update now.
pub fn check_now(notify: HWND, install_msg: u32) {
    if MANUAL.swap(true, Ordering::SeqCst) {
        return;
    }
    let opted_in = {
        let mut s = settings::get().lock().unwrap();
        if s.update_check == Some(true) {
            s.last_update_check = now();
        }
        s.update_check == Some(true)
    };
    if opted_in {
        settings::save();
    }
    let hwnd = notify.0 as isize;
    std::thread::spawn(move || {
        // Wait for an automatic check (or a download) already running, up to 20 s.
        let mut acquired = false;
        for _ in 0..100 {
            if !BUSY.swap(true, Ordering::SeqCst) {
                acquired = true;
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(200));
        }
        let feed = get(&feed_url(), MAX_FEED, 15_000).and_then(|b| parse_feed(&b));
        if acquired {
            BUSY.store(false, Ordering::SeqCst);
        }
        let result = manual_result(feed.as_deref());
        if result == Manual::Found {
            let v = feed.unwrap_or_default();
            *AVAILABLE.lock().unwrap() = Some(v.clone());
            // The dialog is the announcement: no notification for this version afterwards.
            settings::get().lock().unwrap().notified_version = v.clone();
            settings::save();
            if unsafe { answer_dialog(result, &v) } {
                unsafe {
                    let _ = PostMessageW(Some(HWND(hwnd as *mut _)), install_msg, WPARAM(0), LPARAM(0));
                }
            }
        } else {
            unsafe { answer_dialog(result, "") };
        }
        MANUAL.store(false, Ordering::SeqCst);
    });
}

/// Shows the answer to a check by hand. Returns true if the user chose Update now.
unsafe fn answer_dialog(result: Manual, version: &str) -> bool {
    let running = env!("CARGO_PKG_VERSION");
    let (main, content) = match result {
        Manual::Found => (format!("EmojiPop {version} is available"), format!("You have {running}.")),
        Manual::Latest => ("You're up to date".to_owned(), format!("EmojiPop {running} is the latest version.")),
        Manual::Failed => ("Couldn't check for updates".to_owned(), "Check your internet connection and try again.".to_owned()),
    };
    let (title, main, content) = (w("EmojiPop"), w(&main), w(&content));
    let update = w("Update now");
    let later = w("Later");
    let buttons = [
        TASKDIALOG_BUTTON { nButtonID: ID_YES, pszButtonText: PCWSTR(update.as_ptr()) },
        TASKDIALOG_BUTTON { nButtonID: ID_NO, pszButtonText: PCWSTR(later.as_ptr()) },
    ];
    let hinst = unsafe { HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap_or_default().0) };
    let mut cfg = TASKDIALOGCONFIG {
        cbSize: std::mem::size_of::<TASKDIALOGCONFIG>() as u32,
        hInstance: hinst,
        dwFlags: TDF_ALLOW_DIALOG_CANCELLATION,
        pszWindowTitle: PCWSTR(title.as_ptr()),
        pszMainInstruction: PCWSTR(main.as_ptr()),
        pszContent: PCWSTR(content.as_ptr()),
        ..Default::default()
    };
    if result == Manual::Found {
        cfg.cButtons = buttons.len() as u32;
        cfg.pButtons = buttons.as_ptr();
        cfg.nDefaultButton = ID_YES;
    } else {
        cfg.dwCommonButtons = TDCBF_OK_BUTTON;
    }
    cfg.Anonymous1.pszMainIcon = PCWSTR(1 as _);
    cfg.pfCallback = Some(bring_to_front);
    let mut pressed = 0;
    unsafe { TaskDialogIndirect(&cfg, Some(&mut pressed), None, None) }.is_ok() && pressed == ID_YES
}

/// Whether `file` carries a valid Authenticode signature from Patrick Campanale.
pub fn signed_by_us(file: &Path) -> bool {
    unsafe {
        let path = w(&file.to_string_lossy());
        let mut info = WINTRUST_FILE_INFO {
            cbStruct: std::mem::size_of::<WINTRUST_FILE_INFO>() as u32,
            pcwszFilePath: PCWSTR(path.as_ptr()),
            ..Default::default()
        };
        let mut data = WINTRUST_DATA {
            cbStruct: std::mem::size_of::<WINTRUST_DATA>() as u32,
            dwUIChoice: WTD_UI_NONE,
            fdwRevocationChecks: WTD_REVOKE_NONE,
            dwUnionChoice: WTD_CHOICE_FILE,
            Anonymous: WINTRUST_DATA_0 { pFile: &mut info },
            dwStateAction: WTD_STATEACTION_VERIFY,
            ..Default::default()
        };
        let mut action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
        let valid = WinVerifyTrust(HWND::default(), &mut action, &mut data as *mut _ as *mut _) == 0;
        let mut name_ok = false;
        if valid {
            let prov = WTHelperProvDataFromStateData(data.hWVTStateData);
            let signer = if prov.is_null() { std::ptr::null_mut() } else { WTHelperGetProvSignerFromChain(prov, 0, false, 0) };
            if !signer.is_null() && (*signer).csCertChain > 0 && !(*signer).pasCertChain.is_null() {
                let cert = (*(*signer).pasCertChain).pCert;
                let mut buf = [0u16; 256];
                let n = CertGetNameStringW(cert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, None, Some(&mut buf));
                let name = String::from_utf16_lossy(&buf[..(n as usize).saturating_sub(1)]);
                name_ok = name == SIGNER;
            }
        }
        data.dwStateAction = WTD_STATEACTION_CLOSE;
        WinVerifyTrust(HWND::default(), &mut action, &mut data as *mut _ as *mut _);
        valid && name_ok
    }
}

/// Removes installers left in %TEMP% by an earlier update (the installer can't delete itself).
pub fn cleanup() {
    std::thread::spawn(|| {
        if let Ok(dir) = std::fs::read_dir(std::env::temp_dir()) {
            for e in dir.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if name.starts_with("EmojiPop-Setup-") && name.ends_with(".exe") {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
    });
}

fn open_url(url: &str) {
    unsafe {
        ShellExecuteW(None, w!("open"), &HSTRING::from(url), None, None, SW_SHOWNORMAL);
    }
}

/// Downloads, verifies and runs the installer for `version`; the installer closes this copy and
/// starts the new one. Falls back to the release page if anything goes wrong.
pub fn install(version: String, start_with_windows: bool) {
    if BUSY.swap(true, Ordering::SeqCst) || parse_version(&version).is_none() {
        return;
    }
    std::thread::spawn(move || {
        let file: PathBuf = std::env::temp_dir().join(format!("EmojiPop-Setup-{version}.exe"));
        let ok = get(&installer_url(&version), MAX_INSTALLER, 60_000)
            .filter(|b| b.len() > 1024 && b.starts_with(b"MZ"))
            .is_some_and(|b| std::fs::write(&file, b).is_ok())
            && signed_by_us(&file);
        BUSY.store(false, Ordering::SeqCst);
        if !ok {
            let _ = std::fs::remove_file(&file);
            open_url(&release_page(&version));
            return;
        }
        let tasks = if start_with_windows { "startup" } else { "" };
        let args = format!("/SILENT /SUPPRESSMSGBOXES /NORESTART /TASKS=\"{tasks}\"");
        unsafe {
            let r = ShellExecuteW(None, w!("open"), &HSTRING::from(file.as_os_str()), &HSTRING::from(args), None, SW_SHOWNORMAL);
            if r.0 as isize <= 32 {
                open_url(&release_page(&version));
            }
        }
    });
}

unsafe extern "system" fn bring_to_front(hwnd: HWND, msg: TASKDIALOG_NOTIFICATIONS, _: WPARAM, _: LPARAM, _: isize) -> HRESULT {
    if msg == TDN_CREATED {
        unsafe {
            let _ = SetForegroundWindow(hwnd);
        }
    }
    S_OK
}

const ID_YES: i32 = 100;
const ID_NO: i32 = 101;

/// Asks once whether to check for updates. Runs on its own thread; posts `msg` to `notify` with
/// wparam 1 for yes and 0 for no once answered.
pub fn ask(notify: HWND, msg: u32) {
    let hwnd = notify.0 as isize;
    std::thread::spawn(move || unsafe {
        let yes = w("Check once a day");
        let no = w("No thanks");
        let buttons = [
            TASKDIALOG_BUTTON { nButtonID: ID_YES, pszButtonText: PCWSTR(yes.as_ptr()) },
            TASKDIALOG_BUTTON { nButtonID: ID_NO, pszButtonText: PCWSTR(no.as_ptr()) },
        ];
        let title = w("EmojiPop");
        let main = w("Get told about updates?");
        let content = w(
            "EmojiPop can check emojipop.campanale.me once a day for a new version. Only that one small file is \
             fetched. Nothing about you or what you type is sent. You can change this any time in Settings.",
        );
        let hinst = HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap_or_default().0);
        let mut cfg = TASKDIALOGCONFIG {
            cbSize: std::mem::size_of::<TASKDIALOGCONFIG>() as u32,
            hInstance: hinst,
            dwFlags: TDF_ALLOW_DIALOG_CANCELLATION,
            pszWindowTitle: PCWSTR(title.as_ptr()),
            pszMainInstruction: PCWSTR(main.as_ptr()),
            pszContent: PCWSTR(content.as_ptr()),
            cButtons: buttons.len() as u32,
            pButtons: buttons.as_ptr(),
            nDefaultButton: ID_YES,
            ..Default::default()
        };
        cfg.Anonymous1.pszMainIcon = PCWSTR(1 as _);
        cfg.pfCallback = Some(bring_to_front);
        let mut pressed = 0;
        let yes = TaskDialogIndirect(&cfg, Some(&mut pressed), None, None).is_ok() && pressed == ID_YES;
        let _ = PostMessageW(Some(HWND(hwnd as *mut _)), msg, WPARAM(yes as usize), LPARAM(0));
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert_eq!(parse_version("0.4.1"), Some((0, 4, 1)));
        assert_eq!(parse_version("10.0.12"), Some((10, 0, 12)));
        for bad in ["v0.4.1", "0.4", "0.4.1-beta", "1.2.3.4", "00000.1.1", "", "1..2", " 1.2.3", "1.2.x"] {
            assert_eq!(parse_version(bad), None, "{bad}");
        }
        assert!(parse_version("0.10.0") > parse_version("0.9.9"));
        assert!(parse_version("1.0.0") > parse_version("0.99.99"));
        assert!(parse_version(env!("CARGO_PKG_VERSION")).is_some());
    }

    #[test]
    fn feed() {
        assert_eq!(parse_feed(br#"{"version":"0.4.2","notes":"x"}"#).as_deref(), Some("0.4.2"));
        assert_eq!(parse_feed(br#"{"version":"v0.4.2"}"#), None);
        assert_eq!(parse_feed(br#"{"ver":"0.4.2"}"#), None);
        assert_eq!(parse_feed(br#"{"version":4}"#), None);
        assert_eq!(parse_feed(b"not json"), None);
        let mut big = br#"{"version":"0.4.2","pad":""#.to_vec();
        big.extend(std::iter::repeat_n(b'x', 5000));
        big.extend(br#""}"#);
        assert_eq!(parse_feed(&big), None);
    }

    #[test]
    fn daily() {
        assert!(due(0, 1_000_000));
        assert!(!due(1_000_000, 1_000_000 + DAY - 1));
        assert!(due(1_000_000, 1_000_000 + DAY));
        assert!(due(2_000_000, 1_000_000)); // clock set back
    }

    #[test]
    fn urls() {
        assert_eq!(installer_url("0.4.2"), "https://github.com/pcamp96/emojipop/releases/download/v0.4.2/EmojiPop-Setup.exe");
        assert_eq!(release_page("0.4.2"), "https://github.com/pcamp96/emojipop/releases/tag/v0.4.2");
    }

    #[test]
    fn manual_answers() {
        let (a, b, c) = running();
        assert_eq!(manual_result(Some(&format!("{}.{}.{}", a, b, c + 1))), Manual::Found);
        assert_eq!(manual_result(Some(&format!("{}.0.0", a + 1))), Manual::Found);
        assert_eq!(manual_result(Some(env!("CARGO_PKG_VERSION"))), Manual::Latest);
        assert_eq!(manual_result(Some("0.0.1")), Manual::Latest); // a dev build newer than the release
        assert_eq!(manual_result(None), Manual::Failed);
        assert_eq!(manual_result(Some("v9.9.9")), Manual::Failed);
    }

    #[test]
    fn signature_check() {
        // An unsigned file fails; so does a file signed by someone else (Windows' own notepad).
        assert!(!signed_by_us(Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml").as_path()));
        let notepad = Path::new(r"C:\Windows\System32\notepad.exe");
        if notepad.exists() {
            assert!(!signed_by_us(notepad));
        }
        // The signed release build, when present.
        let ours = Path::new(env!("CARGO_MANIFEST_DIR")).join("dist").join("EmojiPop-Setup.exe");
        if ours.exists() {
            assert!(signed_by_us(&ours));
        }
    }
}
