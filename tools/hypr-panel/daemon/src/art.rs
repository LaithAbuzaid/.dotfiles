//! In-process pure-Rust album-art decoder: center-crops to 1:1 and resizes to exact 82x82 RGBA8.
//! Eliminates gdk-pixbuf / glycin / bwrap sandboxes and prevents high-res covers from stretching GTK4 cards.

use crate::mpd;
use image::imageops::FilterType;
use std::fs;
use std::process::Command;

pub const ART_PX: u32 = 82;

pub struct DecodedRgba {
    pub width: i32,
    pub height: i32,
    pub stride: usize,
    pub rgba: Vec<u8>,
}

pub fn decode_rgba_82x82(raw: &[u8]) -> Option<DecodedRgba> {
    if raw.is_empty() {
        return None;
    }
    let img = image::load_from_memory(raw).ok()?;
    let w = img.width();
    let h = img.height();
    if w == 0 || h == 0 {
        return None;
    }
    let side = w.min(h);
    let x = (w - side) / 2;
    let y = (h - side) / 2;
    let square = if w == h {
        img
    } else {
        img.crop_imm(x, y, side, side)
    };
    let resized = if square.width() == ART_PX && square.height() == ART_PX {
        square
    } else {
        square.resize_exact(ART_PX, ART_PX, FilterType::Lanczos3)
    };
    let rgba = resized.into_rgba8().into_raw();
    Some(DecodedRgba {
        width: ART_PX as i32,
        height: ART_PX as i32,
        stride: (ART_PX as usize) * 4,
        rgba,
    })
}

pub fn fetch_and_decode(art_url: &str) -> Option<DecodedRgba> {
    if let Some(rel_file) = art_url.strip_prefix("mpd://") {
        let raw = mpd::fetch_mpd_cover_bytes(rel_file)?;
        return decode_rgba_82x82(&raw);
    }
    if let Some(path_raw) = art_url.strip_prefix("file://") {
        let decoded = percent_decode(path_raw);
        let raw = fs::read(decoded).ok()?;
        return decode_rgba_82x82(&raw);
    }
    if art_url.starts_with("http://") || art_url.starts_with("https://") {
        let out = Command::new("curl")
            .args([
                "-fsSL",
                "--max-time",
                "6",
                "-A",
                "hypr-panel/1.0",
                art_url,
            ])
            .output()
            .ok()?;
        if out.status.success() {
            return decode_rgba_82x82(&out.stdout);
        }
    }
    None
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let h1 = (bytes[i + 1] as char).to_digit(16);
            let h2 = (bytes[i + 2] as char).to_digit(16);
            if let (Some(a), Some(b)) = (h1, h2) {
                out.push(((a << 4) | b) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{ImageFormat, Rgba, RgbaImage};
    use std::io::Cursor;

    fn encode_png(w: u32, h: u32) -> Vec<u8> {
        let mut img = RgbaImage::new(w, h);
        for p in img.pixels_mut() {
            *p = Rgba([200, 16, 24, 255]);
        }
        let mut out = Vec::new();
        img.write_to(&mut Cursor::new(&mut out), ImageFormat::Png)
            .expect("encode png");
        out
    }

    #[test]
    fn high_res_non_square_and_low_res_all_produce_exact_82x82() {
        for (w, h) in [(1000, 1000), (1920, 1080), (32, 32)] {
            let raw = encode_png(w, h);
            let decoded = decode_rgba_82x82(&raw).expect("decode");
            assert_eq!(decoded.width, 82);
            assert_eq!(decoded.height, 82);
            assert_eq!(decoded.stride, 82 * 4);
            assert_eq!(decoded.rgba.len(), 82 * 82 * 4);
        }
        assert!(decode_rgba_82x82(b"not an image").is_none());
    }
}
