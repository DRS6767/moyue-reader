//! PNG 编码 —— 逐字节对齐 `lib/manga/upscale.dart` 的 `encodePngRgba`。
//!
//! 【为什么值得】超分之后紧接着要 PNG 编码。实测 2160×3000 一张：
//! 整条编码 **434ms**，其中「只用 store 不压缩」的版本就要 **401ms** ——
//! 说明瓶颈不是 zlib（仅约 33ms），而是**逐字节 Paeth 滤波**。纯 Dart 的
//! 逐行 `for` 循环 + `Uint8List` 索引在这一步耗掉了 400ms，全卡在主线程。
//! Rust 把滤波 + deflate + chunk 拼装一次做完，没有跨语言逐行往返。
//!
//! 【产物必须标准】8 bit、`alpha ? 颜色类型 6(RGBA) : 2(RGB)`、逐行 Paeth、
//! IDAT 用 zlib 流（miniz_oxide 的 `compress_to_vec_zlib` 自带 adler32）。
//! 解出来的像素与原 Dart 版完全一致（Paeth 是整数可逆变换，逐字节相同）。

use miniz_oxide::deflate::compress_to_vec_zlib;
use std::alloc::Layout;

/// CRC32（IEEE 802.3，PNG chunk 用），多项式 0xEDB88320。
fn crc32(data: &[u8]) -> u32 {
    // 首次调用现建表，之后复用（表很小，256×4 字节）。
    static TABLE: std::sync::OnceLock<[u32; 256]> = std::sync::OnceLock::new();
    let table = TABLE.get_or_init(|| {
        let mut t = [0u32; 256];
        for n in 0..256u32 {
            let mut c = n;
            for _ in 0..8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
            }
            t[n as usize] = c;
        }
        t
    });
    let mut crc = 0xFFFF_FFFFu32;
    for &b in data {
        crc = table[((crc ^ b as u32) & 0xFF) as usize] ^ (crc >> 8);
    }
    crc ^ 0xFFFF_FFFF
}

#[inline]
fn paeth(a: u8, b: u8, c: u8) -> u8 {
    let p = a as i32 + b as i32 - c as i32;
    let pa = (p - a as i32).abs();
    let pb = (p - b as i32).abs();
    let pc = (p - c as i32).abs();
    if pa <= pb && pa <= pc {
        a
    } else if pb <= pc {
        b
    } else {
        c
    }
}

/// Paeth 逐行滤波，返回 `(rowBytes+1)*height` 的 raw。与 Dart `_filterPngRows` 同序。
fn filter_rows(rgba: &[u8], width: usize, height: usize, alpha: bool, channels: usize) -> Vec<u8> {
    let row_bytes = width * channels;
    let mut raw = vec![0u8; (row_bytes + 1) * height];
    let mut prev = vec![0u8; row_bytes];
    let mut cur = vec![0u8; row_bytes];
    for y in 0..height {
        let src_base = y * width * 4;
        if alpha {
            cur[..row_bytes].copy_from_slice(&rgba[src_base..src_base + row_bytes]);
        } else {
            for x in 0..width {
                let s = src_base + x * 4;
                let d = x * 3;
                cur[d] = rgba[s];
                cur[d + 1] = rgba[s + 1];
                cur[d + 2] = rgba[s + 2];
            }
        }
        let row_off = y * (row_bytes + 1);
        raw[row_off] = 4; // filter: Paeth
        for i in 0..row_bytes {
            let a = if i >= channels { cur[i - channels] } else { 0 };
            let b = prev[i];
            let c = if i >= channels { prev[i - channels] } else { 0 };
            raw[row_off + 1 + i] = cur[i].wrapping_sub(paeth(a, b, c));
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    raw
}

fn write_chunk(out: &mut Vec<u8>, ty: &[u8; 4], data: &[u8]) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(ty);
    out.extend_from_slice(data);
    let mut crc_input = Vec::with_capacity(4 + data.len());
    crc_input.extend_from_slice(ty);
    crc_input.extend_from_slice(data);
    out.extend_from_slice(&crc32(&crc_input).to_be_bytes());
}

/// 主编码：返回完整 PNG 字节。
pub fn encode_png_rgba(
    rgba: &[u8],
    width: usize,
    height: usize,
    alpha: bool,
    level: u8,
) -> Vec<u8> {
    let channels = if alpha { 4 } else { 3 };
    let raw = filter_rows(rgba, width, height, alpha, channels);
    let idat = compress_to_vec_zlib(&raw, level);

    // IHDR
    let mut ihdr = [0u8; 13];
    ihdr[0..4].copy_from_slice(&(width as u32).to_be_bytes());
    ihdr[4..8].copy_from_slice(&(height as u32).to_be_bytes());
    ihdr[8] = 8; // bit depth
    ihdr[9] = if alpha { 6 } else { 2 }; // color type
    // 10/11/12 = 0（compression/filter/interlace）

    let mut out = Vec::with_capacity(idat.len() + 128);
    out.extend_from_slice(&[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    write_chunk(&mut out, b"IHDR", &ihdr);
    write_chunk(&mut out, b"IDAT", &idat);
    write_chunk(&mut out, b"IEND", &[]);
    out
}

unsafe fn return_bytes(buf: Vec<u8>, out_len: *mut usize) -> *mut u8 {
    let len = buf.len();
    if len == 0 {
        if !out_len.is_null() {
            *out_len = 0;
        }
        return std::ptr::null_mut();
    }
    let ptr = match Layout::from_size_align(len, 1) {
        Ok(layout) => std::alloc::alloc(layout),
        Err(_) => return std::ptr::null_mut(),
    };
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, len);
    if !out_len.is_null() {
        *out_len = len;
    }
    ptr
}

/// PNG 编码。`alpha` 非 0 表示 RGBA（颜色类型 6），否则 RGB（类型 2，
/// 只取 RGB 三通道）。`level` 是 zlib 档位（0..=10）。成功返回堆指针 + 长度。
#[no_mangle]
pub unsafe extern "C" fn han_png_encode_rgba(
    rgba_ptr: *const u8,
    rgba_len: usize,
    width: usize,
    height: usize,
    alpha: i32,
    level: i32,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let alpha = alpha != 0;
    let need = width * height * if alpha { 4 } else { 4 }; // 输入永远是 RGBA 布局
    if rgba_ptr.is_null() || width == 0 || height == 0 || rgba_len < need {
        return std::ptr::null_mut();
    }
    let rgba = std::slice::from_raw_parts(rgba_ptr, need);
    let lvl = level.clamp(0, 10) as u8;
    let png = encode_png_rgba(rgba, width, height, alpha, lvl);
    return_bytes(png, out_len)
}
