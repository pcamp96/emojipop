//! Reading the user's PNG, JPG and GIF files with WIC: animated thumbnails for the popup, and the
//! first frame at full size (plus a PNG encoding of it) for the clipboard.

use std::path::Path;
use windows::Win32::Foundation::{GENERIC_READ, HGLOBAL};
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::StructuredStorage::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Memory::*;
use windows::Win32::System::Variant::*;
use windows::core::*;

/// Frames of an image, premultiplied BGRA, all the same size.
pub struct Frames {
    pub w: u32,
    pub h: u32,
    /// Pixels and how long each frame shows, in milliseconds.
    pub frames: Vec<(Vec<u8>, u32)>,
}

impl Frames {
    pub fn total_ms(&self) -> u32 {
        self.frames.iter().map(|f| f.1).sum()
    }

    /// The frame showing `ms` milliseconds into the animation (looping).
    pub fn at(&self, ms: u64) -> &[u8] {
        let total = self.total_ms() as u64;
        if self.frames.len() < 2 || total == 0 {
            return &self.frames[0].0;
        }
        let mut t = ms % total;
        for (px, d) in &self.frames {
            if t < *d as u64 {
                return px;
            }
            t -= *d as u64;
        }
        &self.frames[0].0
    }
}

/// Straight (not premultiplied) BGRA pixels.
pub struct Bitmap {
    pub w: u32,
    pub h: u32,
    pub px: Vec<u8>,
}

const MAX_FRAMES: usize = 200;

fn factory() -> Result<IWICImagingFactory> {
    unsafe { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER) }
}

fn meta_u16(r: &IWICMetadataQueryReader, name: &str) -> Option<u32> {
    unsafe {
        let mut pv = PROPVARIANT::default();
        r.GetMetadataByName(&HSTRING::from(name), &mut pv).ok()?;
        let inner = &pv.Anonymous.Anonymous;
        let v = match inner.vt {
            VT_UI2 => Some(inner.Anonymous.uiVal as u32),
            VT_UI1 => Some(inner.Anonymous.bVal as u32),
            VT_UI4 => Some(inner.Anonymous.ulVal),
            _ => None,
        };
        let _ = PropVariantClear(&mut pv);
        v
    }
}

fn pixels(f: &IWICImagingFactory, src: &IWICBitmapSource, format: &GUID) -> Result<Bitmap> {
    unsafe {
        let conv = f.CreateFormatConverter()?;
        conv.Initialize(src, format, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeMedianCut)?;
        let (mut w, mut h) = (0, 0);
        conv.GetSize(&mut w, &mut h)?;
        let mut px = vec![0u8; (w * h * 4) as usize];
        conv.CopyPixels(std::ptr::null(), w * 4, &mut px)?;
        Ok(Bitmap { w, h, px })
    }
}

/// Every frame at the image's full size, straight BGRA, with GIF frames composited as a browser
/// would show them.
fn decode(path: &Path, first_only: bool) -> Result<(u32, u32, Vec<(Vec<u8>, u32)>)> {
    unsafe {
        let f = factory()?;
        let dec = f.CreateDecoderFromFilename(
            &HSTRING::from(path.as_os_str()),
            None,
            GENERIC_READ,
            WICDecodeMetadataCacheOnDemand,
        )?;
        let count = dec.GetFrameCount()?.max(1) as usize;
        let gif = dec.GetContainerFormat()? == GUID_ContainerFormatGif;
        if !gif {
            let b = pixels(&f, &dec.GetFrame(0)?.cast()?, &GUID_WICPixelFormat32bppBGRA)?;
            return Ok((b.w, b.h, vec![(b.px, 0)]));
        }
        let first = dec.GetFrame(0)?;
        let (mut fw, mut fh) = (0, 0);
        first.GetSize(&mut fw, &mut fh)?;
        let meta = dec.GetMetadataQueryReader().ok();
        let w = meta.as_ref().and_then(|m| meta_u16(m, "/logscrw")).filter(|&v| v > 0).unwrap_or(fw);
        let h = meta.as_ref().and_then(|m| meta_u16(m, "/logscrh")).filter(|&v| v > 0).unwrap_or(fh);
        let mut canvas = vec![0u8; (w * h * 4) as usize];
        let mut out = Vec::new();
        for i in 0..count.min(if first_only { 1 } else { MAX_FRAMES }) {
            let frame = dec.GetFrame(i as u32)?;
            let m = frame.GetMetadataQueryReader().ok();
            let get = |n: &str| m.as_ref().and_then(|m| meta_u16(m, n));
            let (left, top) = (get("/imgdesc/Left").unwrap_or(0), get("/imgdesc/Top").unwrap_or(0));
            let delay = get("/grctlext/Delay").unwrap_or(0) * 10;
            let disposal = get("/grctlext/Disposal").unwrap_or(0);
            let b = pixels(&f, &frame.cast()?, &GUID_WICPixelFormat32bppBGRA)?;
            let saved = (disposal == 3).then(|| canvas.clone());
            for y in 0..b.h {
                let cy = top + y;
                if cy >= h {
                    break;
                }
                for x in 0..b.w {
                    let cx = left + x;
                    if cx >= w {
                        break;
                    }
                    let s = ((y * b.w + x) * 4) as usize;
                    if b.px[s + 3] != 0 {
                        let d = ((cy * w + cx) * 4) as usize;
                        canvas[d..d + 4].copy_from_slice(&b.px[s..s + 4]);
                    }
                }
            }
            // Browsers show 0 and 10 ms frames for 100 ms.
            out.push((canvas.clone(), if delay < 20 { 100 } else { delay }));
            match disposal {
                2 => {
                    for y in top..(top + b.h).min(h) {
                        for x in left..(left + b.w).min(w) {
                            let d = ((y * w + x) * 4) as usize;
                            canvas[d..d + 4].fill(0);
                        }
                    }
                }
                3 => canvas = saved.unwrap(),
                _ => {}
            }
        }
        Ok((w, h, out))
    }
}

fn premultiply(px: &mut [u8]) {
    for p in px.chunks_exact_mut(4) {
        let a = p[3] as u32;
        if a < 255 {
            for c in &mut p[..3] {
                *c = ((*c as u32 * a + 127) / 255) as u8;
            }
        }
    }
}

/// Fits `w`x`h` inside a `max` square, keeping the aspect ratio.
pub fn fit(w: u32, h: u32, max: u32) -> (u32, u32) {
    if w <= max && h <= max {
        return (w.max(1), h.max(1));
    }
    if w >= h {
        (max, ((h as u64 * max as u64) / w as u64).max(1) as u32)
    } else {
        (((w as u64 * max as u64) / h as u64).max(1) as u32, max)
    }
}

fn scale(f: &IWICImagingFactory, w: u32, h: u32, px: &[u8], format: &GUID, tw: u32, th: u32) -> Result<Vec<u8>> {
    if (tw, th) == (w, h) {
        return Ok(px.to_vec());
    }
    unsafe {
        let src = f.CreateBitmapFromMemory(w, h, format, w * 4, px)?;
        let sc = f.CreateBitmapScaler()?;
        sc.Initialize(&src, tw, th, WICBitmapInterpolationModeFant)?;
        let mut out = vec![0u8; (tw * th * 4) as usize];
        sc.CopyPixels(std::ptr::null(), tw * 4, &mut out)?;
        Ok(out)
    }
}

/// Thumbnail frames that fit in a `max` pixel square, premultiplied for Direct2D.
pub fn thumbnail(path: &Path, max: u32) -> Option<Frames> {
    let (w, h, frames) = decode(path, false).ok()?;
    let f = factory().ok()?;
    let (tw, th) = fit(w, h, max);
    let mut out = Vec::with_capacity(frames.len());
    for (mut px, delay) in frames {
        premultiply(&mut px);
        out.push((scale(&f, w, h, &px, &GUID_WICPixelFormat32bppPBGRA, tw, th).ok()?, delay));
    }
    (!out.is_empty()).then_some(Frames { w: tw, h: th, frames: out })
}

/// The first frame, at most `max` pixels on its longer side, straight BGRA.
pub fn first_frame(path: &Path, max: u32) -> Option<Bitmap> {
    let (w, h, mut frames) = decode(path, true).ok()?;
    let px = frames.pop()?.0;
    let (tw, th) = fit(w, h, max);
    let f = factory().ok()?;
    let px = scale(&f, w, h, &px, &GUID_WICPixelFormat32bppBGRA, tw, th).ok()?;
    Some(Bitmap { w: tw, h: th, px })
}

/// PNG file bytes for a straight BGRA bitmap.
pub fn encode_png(b: &Bitmap) -> Option<Vec<u8>> {
    unsafe {
        let f = factory().ok()?;
        let stream = CreateStreamOnHGlobal(HGLOBAL::default(), true).ok()?;
        let enc = f.CreateEncoder(&GUID_ContainerFormatPng, std::ptr::null()).ok()?;
        enc.Initialize(&stream, WICBitmapEncoderNoCache).ok()?;
        let mut frame = None;
        enc.CreateNewFrame(&mut frame, std::ptr::null_mut()).ok()?;
        let frame = frame?;
        frame.Initialize(None).ok()?;
        frame.SetSize(b.w, b.h).ok()?;
        let mut fmt = GUID_WICPixelFormat32bppBGRA;
        frame.SetPixelFormat(&mut fmt).ok()?;
        if fmt != GUID_WICPixelFormat32bppBGRA {
            return None;
        }
        frame.WritePixels(b.h, b.w * 4, &b.px).ok()?;
        frame.Commit().ok()?;
        enc.Commit().ok()?;
        let hg = GetHGlobalFromStream(&stream).ok()?;
        let mut stat = STATSTG::default();
        stream.Stat(&mut stat, STATFLAG_NONAME).ok()?;
        let len = stat.cbSize as usize;
        let p = GlobalLock(hg) as *const u8;
        if p.is_null() {
            return None;
        }
        let bytes = std::slice::from_raw_parts(p, len).to_vec();
        let _ = GlobalUnlock(hg);
        Some(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fits() {
        assert_eq!(fit(100, 50, 48), (48, 24));
        assert_eq!(fit(50, 100, 48), (24, 48));
        assert_eq!(fit(20, 10, 48), (20, 10));
        assert_eq!(fit(1000, 1, 48), (48, 1));
    }

    #[test]
    fn premultiplies() {
        let mut px = [200, 100, 50, 128, 10, 20, 30, 255, 9, 9, 9, 0];
        premultiply(&mut px);
        assert_eq!(px, [100, 50, 25, 128, 10, 20, 30, 255, 0, 0, 0, 0]);
    }

    #[test]
    fn png_round_trip() {
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        }
        let b = Bitmap { w: 3, h: 2, px: [0, 0, 255, 255].repeat(6) };
        let png = encode_png(&b).unwrap();
        assert_eq!(&png[1..4], b"PNG");
        let path = std::env::temp_dir().join(format!("emojipop-img-{}.png", std::process::id()));
        std::fs::write(&path, &png).unwrap();
        let back = first_frame(&path, 2048).unwrap();
        assert_eq!((back.w, back.h), (3, 2));
        assert_eq!(&back.px[..4], &[0, 0, 255, 255]);
        let t = thumbnail(&path, 2).unwrap();
        assert_eq!((t.w, t.h, t.frames.len()), (2, 1, 1));
        let _ = std::fs::remove_file(&path);
    }
}
