//! Color emoji in ordinary GDI windows (the skin tone swatches, the emoji browser): Direct2D draws
//! into the window's DC, since GDI only draws emoji in black and white.

use std::cell::RefCell;
use std::collections::HashMap;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Gdi::HDC;
use windows::core::*;

struct Draw {
    dw: IDWriteFactory,
    target: ID2D1DCRenderTarget,
    formats: HashMap<(u32, bool), IDWriteTextFormat>,
}

thread_local! {
    static DRAW: RefCell<Option<Draw>> = const { RefCell::new(None) };
}

pub fn color(c: u32, a: f32) -> D2D1_COLOR_F {
    // A COLORREF (0x00BBGGRR).
    D2D1_COLOR_F {
        r: (c & 0xFF) as f32 / 255.0,
        g: ((c >> 8) & 0xFF) as f32 / 255.0,
        b: ((c >> 16) & 0xFF) as f32 / 255.0,
        a,
    }
}

pub fn rect(l: f32, t: f32, r: f32, b: f32) -> D2D_RECT_F {
    D2D_RECT_F { left: l, top: t, right: r, bottom: b }
}

/// What a paint callback gets: the target (units are device pixels) and text helpers.
pub struct Canvas<'a> {
    pub t: &'a ID2D1DCRenderTarget,
    dw: &'a IDWriteFactory,
    formats: &'a mut HashMap<(u32, bool), IDWriteTextFormat>,
}

impl Canvas<'_> {
    fn format(&mut self, px: f32, emoji: bool) -> IDWriteTextFormat {
        let key = ((px * 4.0) as u32, emoji);
        self.formats
            .entry(key)
            .or_insert_with(|| unsafe {
                let family = if emoji { w!("Segoe UI Emoji") } else { w!("Segoe UI") };
                let f = self
                    .dw
                    .CreateTextFormat(
                        family,
                        None,
                        DWRITE_FONT_WEIGHT_NORMAL,
                        DWRITE_FONT_STYLE_NORMAL,
                        DWRITE_FONT_STRETCH_NORMAL,
                        px,
                        w!("en-us"),
                    )
                    .expect("text format");
                let _ = f.SetTextAlignment(if emoji { DWRITE_TEXT_ALIGNMENT_CENTER } else { DWRITE_TEXT_ALIGNMENT_LEADING });
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                f
            })
            .clone()
    }

    pub fn brush(&self, c: D2D1_COLOR_F) -> Option<ID2D1SolidColorBrush> {
        unsafe { self.t.CreateSolidColorBrush(&c, None).ok() }
    }

    /// An emoji in color, centered in `r`, `px` tall.
    pub fn emoji(&mut self, s: &str, r: D2D_RECT_F, px: f32) {
        let f = self.format(px, true);
        let wide: Vec<u16> = s.encode_utf16().collect();
        if let Some(b) = self.brush(color(0, 1.0)) {
            unsafe {
                self.t.DrawText(
                    &wide,
                    &f,
                    &r,
                    &b,
                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT | D2D1_DRAW_TEXT_OPTIONS_CLIP,
                    DWRITE_MEASURING_MODE_NATURAL,
                );
            }
        }
    }

    /// Plain text, left-aligned and vertically centered in `r`.
    pub fn text(&mut self, s: &str, r: D2D_RECT_F, px: f32, c: D2D1_COLOR_F) {
        let f = self.format(px, false);
        let wide: Vec<u16> = s.encode_utf16().collect();
        if let Some(b) = self.brush(c) {
            unsafe {
                self.t.DrawText(&wide, &f, &r, &b, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
            }
        }
    }
}

/// Draws into `hdc` over `area` (client pixels). Recreates the target if the device was lost.
pub fn paint(hdc: HDC, area: RECT, f: impl FnOnce(&mut Canvas)) {
    DRAW.with_borrow_mut(|slot| unsafe {
        if slot.is_none() {
            let Ok(d2d) = D2D1CreateFactory::<ID2D1Factory>(D2D1_FACTORY_TYPE_SINGLE_THREADED, None) else { return };
            let Ok(dw) = DWriteCreateFactory::<IDWriteFactory>(DWRITE_FACTORY_TYPE_SHARED) else { return };
            let props = D2D1_RENDER_TARGET_PROPERTIES {
                r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
                pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE },
                // 96 so that one unit is one device pixel; callers scale for DPI themselves.
                dpiX: 96.0,
                dpiY: 96.0,
                ..Default::default()
            };
            let Ok(target) = d2d.CreateDCRenderTarget(&props) else { return };
            let _ = target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            *slot = Some(Draw { dw, target, formats: HashMap::new() });
        }
        let d = slot.as_mut().unwrap();
        if d.target.BindDC(hdc, &area).is_err() {
            return;
        }
        d.target.BeginDraw();
        d.target.SetTransform(&windows_numerics::Matrix3x2::translation(-area.left as f32, -area.top as f32));
        let mut c = Canvas { t: &d.target, dw: &d.dw, formats: &mut d.formats };
        f(&mut c);
        if d.target.EndDraw(None, None).is_err() {
            *slot = None;
        }
    });
}
