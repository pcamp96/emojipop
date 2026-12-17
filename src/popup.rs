//! The suggestion popup: a topmost window that never takes focus, drawn with
//! Direct2D so emoji render in color.

use crate::hook::{self, Row, Snapshot};
use crate::image::Frames;
use crate::settings;
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use std::time::{Instant, SystemTime};
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Registry::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const WM_APP_CARET: u32 = WM_APP + 20;
/// A thumbnail finished loading.
const WM_APP_THUMB: u32 = WM_APP + 21;
const ANIM_TIMER: usize = 1;
/// Image thumbnails sit in a square this big, in DIPs.
const THUMB: f32 = 24.0;

type ThumbKey = (PathBuf, Option<SystemTime>, u32);

/// Loaded thumbnails; `None` while loading or when the file can't be read.
static THUMBS: Mutex<Option<HashMap<ThumbKey, Option<Arc<Frames>>>>> = Mutex::new(None);

/// The thumbnail for `path` at `px` pixels, starting a load in the background if needed.
fn thumb(hwnd: HWND, path: &Path, px: u32) -> Option<Arc<Frames>> {
    let mtime = std::fs::metadata(path).and_then(|m| m.modified()).ok();
    let key = (path.to_path_buf(), mtime, px);
    let mut cache = THUMBS.lock().unwrap();
    let cache = cache.get_or_insert_with(HashMap::new);
    if let Some(t) = cache.get(&key) {
        return t.clone();
    }
    cache.insert(key.clone(), None);
    let hwnd = hwnd.0 as isize;
    std::thread::spawn(move || unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let t = crate::image::thumbnail(&key.0, key.2).map(Arc::new);
        if let Some(c) = THUMBS.lock().unwrap().as_mut() {
            c.insert(key, t);
        }
        let _ = PostMessageW(Some(HWND(hwnd as *mut _)), WM_APP_THUMB, WPARAM(0), LPARAM(0));
        CoUninitialize();
    });
    None
}

// Layout, in DIPs.
const WIDTH: f32 = 300.0;
const ROW: f32 = 34.0;
const PAD: f32 = 5.0;

struct Theme {
    bg: D2D1_COLOR_F,
    text: D2D1_COLOR_F,
    dim: D2D1_COLOR_F,
    sel: D2D1_COLOR_F,
    accent: D2D1_COLOR_F,
    dark: bool,
}

fn rgba(r: u8, g: u8, b: u8, a: f32) -> D2D1_COLOR_F {
    D2D1_COLOR_F { r: r as f32 / 255.0, g: g as f32 / 255.0, b: b as f32 / 255.0, a }
}

fn reg_dword(path: PCWSTR, name: PCWSTR) -> Option<u32> {
    let mut v = 0u32;
    let mut size = 4u32;
    let err = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            path,
            name,
            RRF_RT_REG_DWORD,
            None,
            Some(&mut v as *mut u32 as *mut _),
            Some(&mut size),
        )
    };
    (err == ERROR_SUCCESS).then_some(v)
}

fn theme() -> Theme {
    let light = reg_dword(
        w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
        w!("AppsUseLightTheme"),
    )
    .unwrap_or(1)
        != 0;
    // AccentColor is 0xAABBGGRR.
    let accent = reg_dword(w!("Software\\Microsoft\\Windows\\DWM"), w!("AccentColor"))
        .map(|c| rgba(c as u8, (c >> 8) as u8, (c >> 16) as u8, 1.0))
        .unwrap_or(rgba(0x00, 0x78, 0xD4, 1.0));
    if light {
        Theme {
            bg: rgba(0xF9, 0xF9, 0xF9, 1.0),
            text: rgba(0x1B, 0x1B, 0x1B, 1.0),
            dim: rgba(0x6B, 0x6B, 0x6B, 1.0),
            sel: rgba(0, 0, 0, 0.06),
            accent,
            dark: false,
        }
    } else {
        Theme {
            bg: rgba(0x2C, 0x2C, 0x2C, 1.0),
            text: rgba(0xFF, 0xFF, 0xFF, 1.0),
            dim: rgba(0xA8, 0xA8, 0xA8, 1.0),
            sel: rgba(255, 255, 255, 0.08),
            accent,
            dark: true,
        }
    }
}

struct Ui {
    hwnd: HWND,
    d2d: ID2D1Factory,
    dw: IDWriteFactory,
    emoji_fmt: IDWriteTextFormat,
    label_fmt: IDWriteTextFormat,
    target: Option<ID2D1HwndRenderTarget>,
    snap: Snapshot,
    anchor: Option<RECT>,
    anchor_token: u64,
    asked_token: u64,
    dpi: u32,
    size: (u32, u32),
    theme: Theme,
    shown: bool,
    /// When the popup appeared, for GIF timing.
    shown_at: Instant,
    animating: bool,
}

thread_local! {
    static UI: RefCell<Option<Ui>> = const { RefCell::new(None) };
}

fn text_format(dw: &IDWriteFactory, family: PCWSTR, size: f32, weight: DWRITE_FONT_WEIGHT) -> IDWriteTextFormat {
    unsafe {
        let f = dw
            .CreateTextFormat(family, None, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, w!("en-us"))
            .expect("text format");
        let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        f
    }
}

pub fn create(hinst: HINSTANCE) -> HWND {
    unsafe {
        let class = w!("EmojiPopPopup");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(wndproc),
            hInstance: hinst,
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            lpszClassName: class,
            ..Default::default()
        };
        RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            class,
            w!("EmojiPop"),
            WS_POPUP,
            0,
            0,
            1,
            1,
            None,
            None,
            Some(hinst),
            None,
        )
        .expect("create popup window");
        let corner = DWMWCP_ROUND;
        let _ = DwmSetWindowAttribute(
            hwnd,
            DWMWA_WINDOW_CORNER_PREFERENCE,
            &corner as *const _ as *const _,
            std::mem::size_of_val(&corner) as u32,
        );
        let d2d: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None).expect("d2d factory");
        let dw: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED).expect("dwrite factory");
        let emoji_fmt = text_format(&dw, w!("Segoe UI Emoji"), 19.0, DWRITE_FONT_WEIGHT_NORMAL);
        let label_fmt = text_format(&dw, w!("Segoe UI Variable Text"), 14.0, DWRITE_FONT_WEIGHT_NORMAL);
        UI.with_borrow_mut(|ui| {
            *ui = Some(Ui {
                hwnd,
                d2d,
                dw,
                emoji_fmt,
                label_fmt,
                target: None,
                snap: Snapshot::default(),
                anchor: None,
                anchor_token: 0,
                asked_token: 0,
                dpi: 96,
                size: (0, 0),
                theme: theme(),
                shown: false,
                shown_at: Instant::now(),
                animating: false,
            })
        });
        hwnd
    }
}

fn hide(ui: &mut Ui) {
    if ui.shown {
        unsafe {
            let _ = ShowWindow(ui.hwnd, SW_HIDE);
        }
        ui.shown = false;
    }
    if ui.animating {
        unsafe {
            let _ = KillTimer(Some(ui.hwnd), ANIM_TIMER);
        }
        ui.animating = false;
    }
    *hook::POPUP_RECT.lock().unwrap() = None;
}

fn ask_caret(hwnd: HWND, token: u64) {
    let hwnd = hwnd.0 as isize;
    std::thread::spawn(move || unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let r = crate::caret::find();
        let boxed = Box::into_raw(Box::new(r));
        if PostMessageW(Some(HWND(hwnd as *mut _)), WM_APP_CARET, WPARAM(token as usize), LPARAM(boxed as isize)).is_err() {
            drop(Box::from_raw(boxed));
        }
        CoUninitialize();
    });
}

fn on_update(ui: &mut Ui) {
    ui.snap = hook::SNAPSHOT.lock().unwrap().clone();
    if !ui.snap.visible {
        hide(ui);
        return;
    }
    if ui.anchor_token != ui.snap.token {
        if ui.asked_token != ui.snap.token {
            ui.asked_token = ui.snap.token;
            ui.theme = theme();
            ask_caret(ui.hwnd, ui.snap.token);
        }
        return;
    }
    show(ui);
}

fn show(ui: &mut Ui) {
    let anchor = ui.anchor.unwrap_or_else(|| {
        let mut p = POINT::default();
        unsafe {
            let _ = GetCursorPos(&mut p);
        }
        RECT { left: p.x, top: p.y, right: p.x + 1, bottom: p.y + 20 }
    });
    unsafe {
        let mon = MonitorFromPoint(POINT { x: anchor.left, y: anchor.bottom }, MONITOR_DEFAULTTONEAREST);
        let (mut dx, mut dy) = (96u32, 96u32);
        let _ = GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(mon, &mut mi);
        let work = mi.rcWork;
        let scale = dx as f32 / 96.0;
        let rows = ui.snap.rows.len() as f32;
        let w = (WIDTH * scale).round() as i32;
        let h = ((rows * ROW + PAD * 2.0) * scale).round() as i32;
        let gap = (6.0 * scale) as i32;
        let mut x = anchor.left - (8.0 * scale) as i32;
        let mut y = anchor.bottom + gap;
        if y + h > work.bottom {
            y = anchor.top - gap - h;
        }
        x = x.clamp(work.left, (work.right - w).max(work.left));
        y = y.clamp(work.top, (work.bottom - h).max(work.top));

        let _ = SetWindowPos(ui.hwnd, Some(HWND_TOPMOST), x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
        if !ui.shown {
            ui.shown_at = Instant::now();
        }
        ui.shown = true;
        *hook::POPUP_RECT.lock().unwrap() = Some(RECT { left: x, top: y, right: x + w, bottom: y + h });

        if ui.dpi != dx {
            ui.dpi = dx;
            ui.target = None;
        }
        if ui.theme.dark {
            let on = BOOL(1);
            let _ = DwmSetWindowAttribute(
                ui.hwnd,
                DWMWA_USE_IMMERSIVE_DARK_MODE,
                &on as *const _ as *const _,
                std::mem::size_of_val(&on) as u32,
            );
        }
        ui.size = (w as u32, h as u32);
        render(ui);
        let _ = ValidateRect(Some(ui.hwnd), None);
    }
}

fn render(ui: &mut Ui) {
    let trigger = crate::settings::get().lock().unwrap().trigger_char();
    unsafe {
        if ui.target.is_none() {
            let props = D2D1_RENDER_TARGET_PROPERTIES::default();
            let hprops = D2D1_HWND_RENDER_TARGET_PROPERTIES {
                hwnd: ui.hwnd,
                pixelSize: D2D_SIZE_U { width: ui.size.0, height: ui.size.1 },
                presentOptions: D2D1_PRESENT_OPTIONS_NONE,
            };
            match ui.d2d.CreateHwndRenderTarget(&props, &hprops) {
                Ok(t) => {
                    t.SetDpi(ui.dpi as f32, ui.dpi as f32);
                    t.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
                    ui.target = Some(t);
                }
                Err(_) => return,
            }
        }
        let t = ui.target.clone().unwrap();
        let _ = t.Resize(&D2D_SIZE_U { width: ui.size.0, height: ui.size.1 });
        let th = &ui.theme;
        t.BeginDraw();
        t.Clear(Some(&th.bg));
        let text = t.CreateSolidColorBrush(&th.text, None).unwrap();
        let dim = t.CreateSolidColorBrush(&th.dim, None).unwrap();
        let sel = t.CreateSolidColorBrush(&th.sel, None).unwrap();
        let accent = t.CreateSolidColorBrush(&th.accent, None).unwrap();
        let elapsed = ui.shown_at.elapsed().as_millis() as u64;
        let mut animated = false;
        for (i, row) in ui.snap.rows.iter().enumerate() {
            let top = PAD + i as f32 * ROW;
            if i == ui.snap.sel {
                let r = D2D1_ROUNDED_RECT {
                    rect: D2D_RECT_F { left: PAD, top, right: WIDTH - PAD, bottom: top + ROW },
                    radiusX: 5.0,
                    radiusY: 5.0,
                };
                t.FillRoundedRectangle(&r, &sel);
                let pill = D2D1_ROUNDED_RECT {
                    rect: D2D_RECT_F { left: PAD, top: top + 9.0, right: PAD + 3.0, bottom: top + ROW - 9.0 },
                    radiusX: 1.5,
                    radiusY: 1.5,
                };
                t.FillRoundedRectangle(&pill, &accent);
            }
            let glyph_rect = D2D_RECT_F { left: PAD + 12.0, top, right: PAD + 44.0, bottom: top + ROW };
            match row {
                Row::Emoji { .. } | Row::Text { .. } => {
                    let (s, brush) = match row {
                        Row::Emoji { glyph, .. } => (glyph.as_str(), &text),
                        _ => ("\u{00B6}", &dim),
                    };
                    let w: Vec<u16> = s.encode_utf16().collect();
                    t.DrawText(
                        &w,
                        &ui.emoji_fmt,
                        &glyph_rect,
                        brush,
                        D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT,
                        DWRITE_MEASURING_MODE_NATURAL,
                    );
                }
                Row::Image { path, .. } => {
                    let px = (THUMB * ui.dpi as f32 / 96.0).round() as u32;
                    let (bx, by) = (PAD + 10.0, top + (ROW - THUMB) / 2.0);
                    match thumb(ui.hwnd, path, px) {
                        Some(f) => {
                            animated |= f.frames.len() > 1;
                            let props = D2D1_BITMAP_PROPERTIES {
                                pixelFormat: D2D1_PIXEL_FORMAT {
                                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                                    alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
                                },
                                dpiX: 96.0,
                                dpiY: 96.0,
                            };
                            let px_data = f.at(elapsed);
                            if let Ok(bmp) = t.CreateBitmap(
                                D2D_SIZE_U { width: f.w, height: f.h },
                                Some(px_data.as_ptr() as *const _),
                                f.w * 4,
                                &props,
                            ) {
                                let (dw, dh) = (f.w as f32 * 96.0 / ui.dpi as f32, f.h as f32 * 96.0 / ui.dpi as f32);
                                let (dx, dy) = (bx + (THUMB - dw) / 2.0, by + (THUMB - dh) / 2.0);
                                let dest = D2D_RECT_F { left: dx, top: dy, right: dx + dw, bottom: dy + dh };
                                t.DrawBitmap(&bmp, Some(&dest), 1.0, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
                            }
                        }
                        None => {
                            let r = D2D1_ROUNDED_RECT {
                                rect: D2D_RECT_F { left: bx, top: by, right: bx + THUMB, bottom: by + THUMB },
                                radiusX: 4.0,
                                radiusY: 4.0,
                            };
                            t.FillRoundedRectangle(&r, &sel);
                        }
                    }
                }
            }
            // The shortcode, with the typed part emphasized.
            let q = ui.snap.query.as_str();
            let label = format!("{t}{}{t}", row.label(), t = trigger);
            let wide: Vec<u16> = label.encode_utf16().collect();
            let left = PAD + 48.0;
            if let Ok(layout) = ui.dw.CreateTextLayout(&wide, &ui.label_fmt, WIDTH - left - PAD - 8.0, ROW) {
                let trim = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
                let sign = ui.dw.CreateEllipsisTrimmingSign(&ui.label_fmt).ok();
                let _ = layout.SetTrimming(&trim, sign.as_ref());
                let _ = layout.SetDrawingEffect(&dim, DWRITE_TEXT_RANGE { startPosition: 0, length: wide.len() as u32 });
                if let Some(pos) = label.find(q).filter(|_| !q.is_empty()) {
                    let range = DWRITE_TEXT_RANGE { startPosition: pos as u32, length: q.len() as u32 };
                    let _ = layout.SetDrawingEffect(&text, range);
                    let _ = layout.SetFontWeight(DWRITE_FONT_WEIGHT_SEMI_BOLD, range);
                }
                t.DrawTextLayout(windows_numerics::Vector2 { X: left, Y: top }, &layout, &text, D2D1_DRAW_TEXT_OPTIONS_NONE);
                // A snippet's first line, muted, after its shortcode.
                if let Row::Text { preview, .. } = row {
                    let mut m = DWRITE_TEXT_METRICS::default();
                    let _ = layout.GetMetrics(&mut m);
                    let pl = left + m.width + 10.0;
                    let room = WIDTH - pl - PAD - 8.0;
                    let pw: Vec<u16> = preview.encode_utf16().collect();
                    if room > 24.0 && !pw.is_empty() {
                        if let Ok(pv) = ui.dw.CreateTextLayout(&pw, &ui.label_fmt, room, ROW) {
                            let _ = pv.SetTrimming(&trim, sign.as_ref());
                            t.DrawTextLayout(windows_numerics::Vector2 { X: pl, Y: top }, &pv, &dim, D2D1_DRAW_TEXT_OPTIONS_NONE);
                        }
                    }
                }
            }
        }
        if t.EndDraw(None, None).is_err() {
            ui.target = None;
        }
        // GIFs keep moving while the popup is open.
        if animated != ui.animating {
            if animated {
                let _ = SetTimer(Some(ui.hwnd), ANIM_TIMER, 30, None);
            } else {
                let _ = KillTimer(Some(ui.hwnd), ANIM_TIMER);
            }
            ui.animating = animated;
        }
    }
}

fn row_at(ui: &Ui, y_px: i32) -> Option<usize> {
    let y = y_px as f32 * 96.0 / ui.dpi as f32 - PAD;
    if y < 0.0 {
        return None;
    }
    let row = (y / ROW) as usize;
    (row < ui.snap.rows.len()).then_some(row)
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_MOUSEACTIVATE => return LRESULT(MA_NOACTIVATE as isize),
        WM_ERASEBKGND => return LRESULT(1),
        WM_LBUTTONDOWN => {
            let y = ((lp.0 >> 16) & 0xFFFF) as i16 as i32;
            if let Some(row) = UI.with_borrow(|ui| ui.as_ref().and_then(|ui| row_at(ui, y))) {
                unsafe {
                    let _ = PostThreadMessageW(hook::HOOK_TID.load(Ordering::SeqCst), hook::WM_APP_PICK, WPARAM(row), LPARAM(0));
                }
            }
            return LRESULT(0);
        }
        WM_PAINT => {
            UI.with_borrow_mut(|ui| {
                if let Some(ui) = ui.as_mut() {
                    render(ui);
                }
            });
            unsafe {
                let _ = ValidateRect(Some(hwnd), None);
            }
            return LRESULT(0);
        }
        WM_TIMER | WM_APP_THUMB => {
            UI.with_borrow_mut(|ui| {
                if let Some(ui) = ui.as_mut()
                    && ui.shown
                {
                    render(ui);
                }
            });
            return LRESULT(0);
        }
        WM_DISPLAYCHANGE => {
            UI.with_borrow_mut(|ui| {
                if let Some(ui) = ui.as_mut() {
                    ui.target = None;
                }
            });
        }
        hook::WM_APP_UPDATE => {
            UI.with_borrow_mut(|ui| {
                if let Some(ui) = ui.as_mut() {
                    on_update(ui);
                }
            });
            return LRESULT(0);
        }
        WM_APP_CARET => {
            let r = unsafe { *Box::from_raw(lp.0 as *mut Option<RECT>) };
            UI.with_borrow_mut(|ui| {
                if let Some(ui) = ui.as_mut() {
                    if wp.0 as u64 == ui.asked_token {
                        ui.anchor = r;
                        ui.anchor_token = wp.0 as u64;
                        on_update(ui);
                    }
                }
            });
            return LRESULT(0);
        }
        hook::WM_APP_USED => {
            let names = std::mem::take(&mut *hook::USED.lock().unwrap());
            if !names.is_empty() {
                {
                    let mut s = settings::get().lock().unwrap();
                    for n in names {
                        *s.usage.entry(n).or_insert(0) += 1;
                    }
                }
                settings::save();
            }
            return LRESULT(0);
        }
        _ => {}
    }
    unsafe { DefWindowProcW(hwnd, msg, wp, lp) }
}
