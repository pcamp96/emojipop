//! Finds the text caret of the focused app in screen pixels. Classic Win32 apps
//! report it through GetGUIThreadInfo; Chromium and Electron through MSAA;
//! modern apps (WinUI, Windows Terminal) through UI Automation.

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Ole::*;
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::Interface;

fn plausible(r: &RECT) -> bool {
    let h = r.bottom - r.top;
    let w = r.right - r.left;
    if !(4..=400).contains(&h) || !(0..=200).contains(&w) {
        return false;
    }
    unsafe { !MonitorFromPoint(POINT { x: r.left, y: r.top }, MONITOR_DEFAULTTONULL).is_invalid() }
}

fn from_thread_info(gui: &GUITHREADINFO) -> Option<RECT> {
    if gui.hwndCaret.is_invalid() {
        return None;
    }
    let c = gui.rcCaret;
    let mut tl = POINT { x: c.left, y: c.top };
    let mut br = POINT { x: c.right, y: c.bottom };
    unsafe {
        if !ClientToScreen(gui.hwndCaret, &mut tl).as_bool() || !ClientToScreen(gui.hwndCaret, &mut br).as_bool() {
            return None;
        }
    }
    let r = RECT { left: tl.x, top: tl.y, right: br.x, bottom: br.y };
    plausible(&r).then_some(r)
}

fn from_msaa(hwnd: HWND) -> Option<RECT> {
    unsafe {
        let mut p = std::ptr::null_mut();
        AccessibleObjectFromWindow(hwnd, OBJID_CARET.0 as u32, &IAccessible::IID, &mut p).ok()?;
        let acc = IAccessible::from_raw(p);
        let (mut l, mut t, mut w, mut h) = (0, 0, 0, 0);
        acc.accLocation(&mut l, &mut t, &mut w, &mut h, &VARIANT::from(0i32)).ok()?;
        let r = RECT { left: l, top: t, right: l + w.max(1), bottom: t + h };
        (plausible(&r) && (l, t) != (0, 0)).then_some(r)
    }
}

fn range_rect(range: &IUIAutomationTextRange, right_edge: bool) -> Option<RECT> {
    unsafe {
        let psa = range.GetBoundingRectangles().ok()?;
        if psa.is_null() {
            return None;
        }
        let mut out = None;
        let lb = SafeArrayGetLBound(psa, 1).unwrap_or(0);
        let ub = SafeArrayGetUBound(psa, 1).unwrap_or(-1);
        let n = (ub - lb + 1).max(0) as usize;
        let mut data = std::ptr::null_mut();
        if n >= 4 && SafeArrayAccessData(psa, &mut data).is_ok() {
            let v = std::slice::from_raw_parts(data as *const f64, n);
            // Several rectangles if the range wraps; the caret is at the last one.
            let i = (n / 4 - 1) * 4;
            let (l, t, w, h) = (v[i] as i32, v[i + 1] as i32, v[i + 2] as i32, v[i + 3] as i32);
            let x = if right_edge { l + w } else { l };
            out = Some(RECT { left: x, top: t, right: x + 1, bottom: t + h });
            let _ = SafeArrayUnaccessData(psa);
        }
        let _ = SafeArrayDestroy(psa);
        out.filter(plausible)
    }
}

fn from_uia() -> Option<RECT> {
    unsafe {
        let auto: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
        let el = auto.GetFocusedElement().ok()?;
        let tp: IUIAutomationTextPattern2 = el.GetCurrentPatternAs(UIA_TextPattern2Id).ok()?;
        let mut active = windows::core::BOOL(0);
        let caret = tp.GetCaretRange(&mut active).ok()?;
        // The caret range is empty: measure the character before it, else the one after.
        let before = caret.Clone().ok()?;
        if before.MoveEndpointByUnit(TextPatternRangeEndpoint_Start, TextUnit_Character, -1).unwrap_or(0) != 0 {
            if let Some(r) = range_rect(&before, true) {
                return Some(r);
            }
        }
        let after = caret.Clone().ok()?;
        after.ExpandToEnclosingUnit(TextUnit_Character).ok()?;
        range_rect(&after, false).or_else(|| range_rect(&caret, false))
    }
}

/// Caret rectangle of the foreground app, if any method finds one. Call on a
/// thread with COM initialized; UI Automation calls can block on slow apps.
pub fn find() -> Option<RECT> {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.is_invalid() {
            return None;
        }
        let tid = GetWindowThreadProcessId(fg, None);
        let mut gui = GUITHREADINFO { cbSize: std::mem::size_of::<GUITHREADINFO>() as u32, ..Default::default() };
        let have_gui = GetGUIThreadInfo(tid, &mut gui).is_ok();
        if have_gui {
            if let Some(r) = from_thread_info(&gui) {
                return Some(r);
            }
        }
        let focus = if have_gui && !gui.hwndFocus.is_invalid() { gui.hwndFocus } else { fg };
        from_msaa(focus).or_else(from_uia)
    }
}
