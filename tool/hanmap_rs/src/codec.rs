//! 通用编解码原生实现：
//!   - `han_b64_decode`：严格对齐 Dart `base64Decode`（标准/URL 两种字母表、
//!     必须 4 字节对齐且 padding / 末尾未用位规范；空串成功返回 0 字节）。
//!   - `han_gzip_decompress`：单 member gzip 解压（miniz_oxide 裸 deflate +
//!     gzip 头解析 + CRC32/ISIZE 校验）；不合法/多 member/超大返回 null，
//!     调用方回落 `dart:io` gzip.decode。

use std::slice;

const MAX_GZIP_OUT: usize = 128 * 1024 * 1024;

#[inline]
fn b64val(c: u8) -> Option<u8> {
    match c {
        b'A'..=b'Z' => Some(c - b'A'),
        b'a'..=b'z' => Some(c - b'a' + 26),
        b'0'..=b'9' => Some(c - b'0' + 52),
        b'+' | b'-' => Some(62),
        b'/' | b'_' => Some(63),
        _ => None,
    }
}

pub(crate) fn decode_b64(input: &[u8]) -> Option<Vec<u8>> {
    if input.is_empty() {
        return Some(Vec::new());
    }
    if input.len() % 4 != 0 {
        return None;
    }
    let chunks = input.len() / 4;
    let mut out = Vec::with_capacity(chunks * 3);
    for (ci, chunk) in input.chunks_exact(4).enumerate() {
        let is_last = ci + 1 == chunks;
        let c0 = b64val(chunk[0])?;
        let c1 = b64val(chunk[1])?;
        if chunk[2] == b'=' {
            if !is_last || chunk[3] != b'=' {
                return None;
            }
            // 校验末尾未使用的 4 位必须为 0（与 Dart 一样拒绝非规范编码）。
            if (c1 & 0x0f) != 0 {
                return None;
            }
            out.push((c0 << 2) | (c1 >> 4));
            continue;
        }
        let c2 = b64val(chunk[2])?;
        if chunk[3] == b'=' {
            if !is_last {
                return None;
            }
            if (c2 & 0x03) != 0 {
                return None;
            }
            out.push((c0 << 2) | (c1 >> 4));
            out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
            continue;
        }
        let c3 = b64val(chunk[3])?;
        out.push((c0 << 2) | (c1 >> 4));
        out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
        out.push(((c2 & 0x03) << 6) | c3);
    }
    Some(out)
}

fn alloc_return(out: &[u8], out_len: *mut usize) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    let cap = if out.is_empty() { 1 } else { out.len() };
    let ptr = crate::han_alloc(cap);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    if !out.is_empty() {
        // SAFETY: ptr is valid for out.len() bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
        }
    }
    unsafe {
        *out_len = out.len();
    }
    ptr
}

/// 严格 Base64 解码；非法输入返回 null（调用方回落 Dart 并保留原异常）。
///
/// # Safety
/// `input_ptr`/`input_len` 描述可读字节（为空时可为 null）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_b64_decode(
    input_ptr: *const u8,
    input_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    if input_ptr.is_null() && input_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if input_len == 0 {
        &[][..]
    } else {
        slice::from_raw_parts(input_ptr, input_len)
    };
    match decode_b64(input) {
        Some(v) => alloc_return(&v, out_len),
        None => std::ptr::null_mut(),
    }
}

fn rd_u16(b: &[u8], off: usize) -> Option<u16> {
    if off + 2 > b.len() {
        return None;
    }
    Some(u16::from_le_bytes([b[off], b[off + 1]]))
}

fn rd_u32(b: &[u8], off: usize) -> Option<u32> {
    if off + 4 > b.len() {
        return None;
    }
    Some(u32::from_le_bytes([
        b[off],
        b[off + 1],
        b[off + 2],
        b[off + 3],
    ]))
}

/// 解析 gzip 头并返回 deflate 数据起点；不合法返回 None。
fn gzip_header_end(b: &[u8]) -> Option<usize> {
    if b.len() < 18 || b[0] != 0x1f || b[1] != 0x8b || b[2] != 8 {
        return None;
    }
    let flags = b[3];
    if (flags & 0xe0) != 0 {
        return None;
    }
    let mut p = 10usize;
    if flags & 4 != 0 {
        let xlen = rd_u16(b, p)? as usize;
        p += 2 + xlen;
    }
    if flags & 8 != 0 {
        while p < b.len() && b[p] != 0 {
            p += 1;
        }
        if p >= b.len() {
            return None;
        }
        p += 1;
    }
    if flags & 16 != 0 {
        while p < b.len() && b[p] != 0 {
            p += 1;
        }
        if p >= b.len() {
            return None;
        }
        p += 1;
    }
    if flags & 2 != 0 {
        p += 2;
    }
    if p + 8 > b.len() {
        return None;
    }
    Some(p)
}

fn gunzip(data: &[u8]) -> Option<Vec<u8>> {
    let start = gzip_header_end(data)?;
    let trailer = data.len() - 8;
    if start >= trailer {
        return None;
    }
    let body = &data[start..trailer];
    let out = miniz_oxide::inflate::decompress_to_vec_with_limit(body, MAX_GZIP_OUT).ok()?;
    let crc = rd_u32(data, trailer)?;
    let isize = rd_u32(data, trailer + 4)?;
    if (out.len() as u32) != isize {
        return None;
    }
    if crate::zip::crc32(&out) != crc {
        return None;
    }
    Some(out)
}

/// Gzip 单 member 解压；失败返回 null（调用方回落 `dart:io` gzip.decode）。
///
/// # Safety
/// `input_ptr`/`input_len` 描述可读字节；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_gzip_decompress(
    input_ptr: *const u8,
    input_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    if input_ptr.is_null() && input_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if input_len == 0 {
        &[][..]
    } else {
        slice::from_raw_parts(input_ptr, input_len)
    };
    match gunzip(input) {
        Some(v) => alloc_return(&v, out_len),
        None => std::ptr::null_mut(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_vectors_match_dart() {
        assert_eq!(decode_b64(b"").unwrap(), b"");
        assert_eq!(decode_b64(b"YQ==").unwrap(), b"a");
        assert_eq!(decode_b64(b"YWI=").unwrap(), b"ab");
        assert_eq!(decode_b64(b"YWJj").unwrap(), b"abc");
        assert_eq!(decode_b64(b"-_8=").unwrap(), vec![0xfb, 0xff]);
        assert_eq!(decode_b64(b"+/8=").unwrap(), vec![0xfb, 0xff]);
        assert!(decode_b64(b"YQ").is_none());
        assert!(decode_b64(b"YQ===").is_none());
        assert!(decode_b64(b"YR==").is_none());
        assert!(decode_b64(b"AAB=").is_none());
        assert!(decode_b64(b"==== ").is_none());
        assert!(decode_b64(b"Y Q==").is_none());
    }

    #[test]
    fn gzip_rejects_garbage() {
        assert!(gunzip(b"").is_none());
        assert!(gunzip(b"\x1f\x8b\x08\x00").is_none());
        let mut bad = vec![0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3];
        bad.extend_from_slice(&[1, 2, 3, 4, 5, 6, 7, 8]);
        assert!(gunzip(&bad).is_none());
    }
}