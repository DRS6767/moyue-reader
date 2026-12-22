//! 封面缩略图：Rust 解码 → 盒式降采样 → JPEG 重编码。
//!
//! 为什么：书架/探索一屏几十张封面，原图多是 600~1600px 的 JPEG，
//! Flutter 引擎解码 + GPU 上传都在争主线程资源；把「解码 + 缩小 + 重编码」
//! 整体挪到后台 isolate 里的 Rust，只交回一张 <=512px 的小图，
//! 首帧解码和图片缓存压力都大幅下降。返回 null 时 Dart 回落到原图。
use image_webp::WebPDecoder;
use jpeg_decoder::{Decoder as JpegDecoder, PixelFormat};
use std::io::Cursor;

fn to_rgb(buf: Vec<u8>, w: usize, h: usize, fmt: PixelFormat) -> Option<Vec<u8>> {
    match fmt {
        PixelFormat::RGB24 => Some(buf),
        PixelFormat::L8 => {
            let mut o = Vec::with_capacity(w * h * 3);
            for &v in &buf {
                o.extend_from_slice(&[v, v, v]);
            }
            Some(o)
        }
        PixelFormat::L16 => {
            let mut o = Vec::with_capacity(w * h * 3);
            for p in buf.chunks_exact(2) {
                let v = p[1];
                o.extend_from_slice(&[v, v, v]);
            }
            Some(o)
        }
        PixelFormat::CMYK32 => {
            let mut o = Vec::with_capacity(w * h * 3);
            for p in buf.chunks_exact(4) {
                let c = p[0] as u32;
                let m = p[1] as u32;
                let y = p[2] as u32;
                let k = p[3] as u32;
                let r = 255u32.saturating_sub(c + k) as u8;
                let g = 255u32.saturating_sub(m + k) as u8;
                let b = 255u32.saturating_sub(y + k) as u8;
                o.extend_from_slice(&[r, g, b]);
            }
            Some(o)
        }
    }
}

fn decode_jpeg(src: &[u8]) -> Option<(Vec<u8>, usize, usize)> {
    let mut d = JpegDecoder::new(Cursor::new(src));
    let buf = d.decode().ok()?;
    let info = d.info()?;
    let w = info.width as usize;
    let h = info.height as usize;
    if w == 0 || h == 0 {
        return None;
    }
    let rgb = to_rgb(buf, w, h, info.pixel_format)?;
    if rgb.len() != w * h * 3 {
        return None;
    }
    Some((rgb, w, h))
}

fn decode_png(src: &[u8]) -> Option<(Vec<u8>, usize, usize)> {
    if src.len() < 33 || &src[..8] != b"\x89PNG\r\n\x1a\n" {
        return None;
    }
    let mut pos = 8usize;
    let mut w = 0usize;
    let mut h = 0usize;
    let mut depth = 0u8;
    let mut ctype = 0u8;
    let mut interlace = 0u8;
    let mut idat: Vec<u8> = Vec::new();
    let mut pal: Vec<[u8; 3]> = Vec::new();
    while pos + 8 <= src.len() {
        let len = u32::from_be_bytes([src[pos], src[pos + 1], src[pos + 2], src[pos + 3]]) as usize;
        let ty = &src[pos + 4..pos + 8];
        let data_start = pos + 8;
        let data_end = data_start.checked_add(len)?;
        if data_end + 4 > src.len() {
            return None;
        }
        let data = &src[data_start..data_end];
        match ty {
            b"IHDR" if len >= 13 => {
                w = u32::from_be_bytes([data[0], data[1], data[2], data[3]]) as usize;
                h = u32::from_be_bytes([data[4], data[5], data[6], data[7]]) as usize;
                depth = data[8];
                ctype = data[9];
                if data[10] != 0 || data[11] != 0 {
                    return None;
                }
                interlace = data[12];
            }
            b"PLTE" => {
                for ch in data.chunks_exact(3) {
                    pal.push([ch[0], ch[1], ch[2]]);
                }
            }
            b"IDAT" => idat.extend_from_slice(data),
            b"IEND" => break,
            _ => {}
        }
        pos = data_end + 4;
    }
    if w == 0 || h == 0 || interlace != 0 || (depth != 8 && depth != 16) {
        return None;
    }
    let channels = match ctype {
        0 => 1usize,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        _ => return None,
    };
    let bpp = channels * if depth == 16 { 2 } else { 1 };
    let row_bytes = w.checked_mul(bpp)?;
    let raw = miniz_oxide::inflate::decompress_to_vec_zlib(&idat).ok()?;
    if raw.len() < (row_bytes + 1) * h {
        return None;
    }
    let mut prev = vec![0u8; row_bytes];
    let mut cur = vec![0u8; row_bytes];
    let mut out = vec![0u8; w * h * 3];
    for y in 0..h {
        let f = raw[y * (row_bytes + 1)];
        let line = &raw[y * (row_bytes + 1) + 1..y * (row_bytes + 1) + 1 + row_bytes];
        for i in 0..row_bytes {
            let x = line[i];
            let a = if i >= bpp { cur[i - bpp] } else { 0 };
            let bb = prev[i];
            let cc = if i >= bpp { prev[i - bpp] } else { 0 };
            cur[i] = match f {
                0 => x,
                1 => x.wrapping_add(a),
                2 => x.wrapping_add(bb),
                3 => x.wrapping_add(((a as u16 + bb as u16) / 2) as u8),
                4 => {
                    let pa = (bb as i16 - cc as i16).abs();
                    let pb = (a as i16 - cc as i16).abs();
                    let pc = (a as i16 + bb as i16 - 2 * cc as i16).abs();
                    let pr = if pa <= pb && pa <= pc { a } else if pb <= pc { bb } else { cc };
                    x.wrapping_add(pr)
                }
                _ => return None,
            };
        }
        let step = if depth == 16 { 2 } else { 1 };
        let o = y * w * 3;
        match ctype {
            0 => {
                for x in 0..w {
                    let v = cur[x * step];
                    out[o + x * 3] = v;
                    out[o + x * 3 + 1] = v;
                    out[o + x * 3 + 2] = v;
                }
            }
            2 => {
                for x in 0..w {
                    let i = x * 3 * step;
                    out[o + x * 3] = cur[i];
                    out[o + x * 3 + 1] = cur[i + step];
                    out[o + x * 3 + 2] = cur[i + 2 * step];
                }
            }
            3 => {
                for x in 0..w {
                    let idx = cur[x * step] as usize;
                    let c = *pal.get(idx)?;
                    out[o + x * 3] = c[0];
                    out[o + x * 3 + 1] = c[1];
                    out[o + x * 3 + 2] = c[2];
                }
            }
            4 => {
                for x in 0..w {
                    let v = cur[x * 2 * step];
                    out[o + x * 3] = v;
                    out[o + x * 3 + 1] = v;
                    out[o + x * 3 + 2] = v;
                }
            }
            _ => {
                for x in 0..w {
                    let i = x * 4 * step;
                    out[o + x * 3] = cur[i];
                    out[o + x * 3 + 1] = cur[i + step];
                    out[o + x * 3 + 2] = cur[i + 2 * step];
                }
            }
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    Some((out, w, h))
}

fn decode_webp(src: &[u8]) -> Option<(Vec<u8>, usize, usize)> {
    let mut d = WebPDecoder::new(Cursor::new(src)).ok()?;
    let (wu, hu) = d.dimensions();
    let cap = d.output_buffer_size()?;
    let mut buf = vec![0u8; cap];
    d.read_image(&mut buf).ok()?;
    let (w, h) = (wu as usize, hu as usize);
    if w == 0 || h == 0 {
        return None;
    }
    let rgb = match buf.len() {
        n if n == w * h * 3 => buf,
        n if n == w * h * 4 => {
            let mut o = Vec::with_capacity(w * h * 3);
            for p in buf.chunks_exact(4) {
                o.extend_from_slice(&p[..3]);
            }
            o
        }
        _ => return None,
    };
    Some((rgb, w, h))
}

/// 盒式（区域平均）缩小：缩小时最稳的算法，不会像最近邻那样锯齿。
fn box_downscale(src: &[u8], sw: usize, sh: usize, dw: usize, dh: usize) -> Vec<u8> {
    if dw >= sw && dh >= sh {
        return src.to_vec();
    }
    let mut out = vec![0u8; dw * dh * 3];
    let sx_step = sw as f32 / dw as f32;
    let sy_step = sh as f32 / dh as f32;
    for y in 0..dh {
        let y0 = (y as f32 * sy_step).floor() as usize;
        let y1 = (((y + 1) as f32 * sy_step).ceil() as usize).min(sh).max(y0 + 1);
        for x in 0..dw {
            let x0 = (x as f32 * sx_step).floor() as usize;
            let x1 = (((x + 1) as f32 * sx_step).ceil() as usize).min(sw).max(x0 + 1);
            let mut sum = [0u32; 3];
            let mut n = 0u32;
            for yy in y0..y1 {
                let row = yy * sw * 3;
                for xx in x0..x1 {
                    let i = row + xx * 3;
                    sum[0] += src[i] as u32;
                    sum[1] += src[i + 1] as u32;
                    sum[2] += src[i + 2] as u32;
                    n += 1;
                }
            }
            let o = (y * dw + x) * 3;
            if n == 0 {
                continue;
            }
            out[o] = (sum[0] / n) as u8;
            out[o + 1] = (sum[1] / n) as u8;
            out[o + 2] = (sum[2] / n) as u8;
        }
    }
    out
}

fn make_thumb(src: &[u8], max_w: usize, max_h: usize, quality: u8) -> Option<Vec<u8>> {
    let (rgb, sw, sh) = if src.len() >= 3 && src[0] == 0xFF && src[1] == 0xD8 {
        decode_jpeg(src)?
    } else if src.len() >= 8 && &src[..4] == b"\x89PNG" {
        decode_png(src)?
    } else if src.len() >= 12 && &src[..4] == b"RIFF" && &src[8..12] == b"WEBP" {
        decode_webp(src)?
    } else {
        return None;
    };
    if sw <= max_w && sh <= max_h {
        return None;
    }
    let scale = (max_w as f32 / sw as f32)
        .min(max_h as f32 / sh as f32)
        .min(1.0);
    let dw = ((sw as f32 * scale).round() as usize).max(1);
    let dh = ((sh as f32 * scale).round() as usize).max(1);
    let small = box_downscale(&rgb, sw, sh, dw, dh);
    let mut out = Vec::new();
    let enc = jpeg_encoder::Encoder::new(&mut out, quality.clamp(30, 95));
    enc.encode(&small, dw as u16, dh as u16, jpeg_encoder::ColorType::Rgb).ok()?;
    Some(out)
}

unsafe fn return_bytes(buf: Vec<u8>, out_len: *mut usize) -> *mut u8 {
    let len = buf.len();
    if len == 0 {
        if !out_len.is_null() {
            *out_len = 0;
        }
        return std::ptr::null_mut();
    }
    let ptr = crate::han_alloc(len);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, len);
    if !out_len.is_null() {
        *out_len = len;
    }
    ptr
}

/// 生成封面缩略图（JPEG）。返回 null 表示无需/无法处理，调用方用原图。
/// # Safety
/// src_ptr/src_len 描述一段有效图片字节，out_len 非空。
#[no_mangle]
pub unsafe extern "C" fn han_cover_thumb(
    src_ptr: *const u8,
    src_len: usize,
    max_w: usize,
    max_h: usize,
    quality: i32,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    if src_ptr.is_null() || src_len == 0 || max_w == 0 || max_h == 0 {
        return std::ptr::null_mut();
    }
    let src = std::slice::from_raw_parts(src_ptr, src_len);
    match make_thumb(src, max_w, max_h, quality.clamp(30, 95) as u8) {
        Some(b) => return_bytes(b, out_len),
        None => std::ptr::null_mut(),
    }
}
