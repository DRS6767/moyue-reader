//! 禁漫（JM）条带反混淆的 Rust 实现。
//!
//! 禁漫把每张图按横条带切成 `num` 段并倒序存放；恢复顺序与 jmcomic
//! 的 `decode_image` 一致：
//!   move = h / num; over = h % num
//!   i == 0: ySrc = h - move - over, yDst = 0,        m = move + over
//!   i > 0 : ySrc = h - move*(i+1) - over, yDst = move*i + over, m = move
//!
//! 导出 C ABI：`han_jm_descramble_rgba`，输入 Flutter 解码得到的 RGBA8888
//! 原始像素，输出重排后的 RGBA8888（长度相同）。成功返回堆指针（调用方用
//! `han_free` 释放），参数非法返回 null。

use std::alloc::Layout;

/// 纯 Rust 重排：`src` 至少 `w*h*4` 字节。返回同样大小的新 Vec。
/// 与 Dart `rearrangeJmRgba` 逐字节一致。`num <= 1` 或 `move == 0` 视为无效。
pub fn descramble_rgba(src: &[u8], w: usize, h: usize, num: usize) -> Option<Vec<u8>> {
    if w == 0 || h == 0 || num <= 1 {
        return None;
    }
    let need = w.checked_mul(h)?.checked_mul(4)?;
    if src.len() < need {
        return None;
    }
    let move_n = h / num;
    if move_n == 0 {
        return None;
    }
    let over = h % num;
    let stride = w * 4;
    let mut out = vec![0u8; need];
    for i in 0..num {
        let (y_dst, m) = if i == 0 {
            (0usize, move_n + over)
        } else {
            (move_n * i + over, move_n)
        };
        let y_src = h - move_n * (i + 1) - over;
        if y_src + m > h || y_dst + m > h {
            continue;
        }
        let (s0, s1) = (y_src * stride, (y_src + m) * stride);
        let (d0, d1) = (y_dst * stride, (y_dst + m) * stride);
        out[d0..d1].copy_from_slice(&src[s0..s1]);
    }
    Some(out)
}

/// 禁漫接口 `data` 解密（对齐 `JmApi.decryptData`）：
/// base64 → key = md5_hex("{ts}185Hcomic3PAPP7R") 的 32 字节 ASCII → AES-256-ECB
/// → 宽松 PKCS#7 去填充。返回明文字节（UTF-8 由 Dart 侧按 allowMalformed 解码）；
/// base64 非法 / 密文长度非 16 倍数返回 None（调用方回落 Dart 以保留原异常）。
pub fn decrypt_jm_data(b64: &[u8], ts: i64) -> Option<Vec<u8>> {
    let ct = crate::codec::decode_b64(b64)?;
    if ct.len() % 16 != 0 {
        return None;
    }
    let input = format!("{}{}", ts, "185Hcomic3PAPP7R");
    let digest = crate::fanqie::md5(input.as_bytes());
    let mut key = [0u8; 32];
    const HEX: &[u8; 16] = b"0123456789abcdef";
    for i in 0..16 {
        key[i * 2] = HEX[(digest[i] >> 4) as usize];
        key[i * 2 + 1] = HEX[(digest[i] & 0x0f) as usize];
    }
    crate::aes::ecb_decrypt_loose(&ct, &key)
}

/// # Safety
/// `data_ptr`/`data_len` 描述可读字节（为空时可为 null）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_jm_decrypt(
    data_ptr: *const u8,
    data_len: usize,
    ts: i64,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if data_ptr.is_null() && data_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if data_len == 0 {
        &[][..]
    } else {
        std::slice::from_raw_parts(data_ptr, data_len)
    };
    let out = match decrypt_jm_data(input, ts) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let cap = if out.is_empty() { 1 } else { out.len() };
    let ptr = crate::han_alloc(cap);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    if !out.is_empty() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
    }
    *out_len = out.len();
    ptr
}

#[no_mangle]
pub unsafe extern "C" fn han_jm_descramble_rgba(
    src_ptr: *const u8,
    src_len: usize,
    w: usize,
    h: usize,
    num: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let need = match w.checked_mul(h).and_then(|v| v.checked_mul(4)) {
        Some(n) => n,
        None => return std::ptr::null_mut(),
    };
    if src_ptr.is_null() || src_len < need {
        return std::ptr::null_mut();
    }
    let src = std::slice::from_raw_parts(src_ptr, need);
    let out = match descramble_rgba(src, w, h, num) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let len = out.len();
    let layout = match Layout::from_size_align(len, 1) {
        Ok(l) => l,
        Err(_) => return std::ptr::null_mut(),
    };
    let ptr = std::alloc::alloc(layout);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, len);
    if !out_len.is_null() {
        *out_len = len;
    }
    ptr
}

/// 去掉文件名末尾 `\.[A-Za-z0-9]+$`（对齐 Dart `_kFileExtRe`）。
fn strip_file_ext(name: &[u8]) -> &[u8] {
    let mut i = name.len();
    while i > 0 && name[i - 1].is_ascii_alphanumeric() {
        i -= 1;
    }
    if i < name.len() && i > 0 && name[i - 1] == b'.' {
        &name[..i - 1]
    } else {
        name
    }
}

/// 单张图片条带数（对齐 Dart `jmScrambleNum`）。注意 `h.codeUnitAt` 取的是
/// 十六进制字符的 ASCII 码再 `% x`，不是半字节数值。
fn scramble_num(aid: i64, scramble_id: i64, filename: &[u8]) -> u8 {
    if aid < scramble_id {
        return 0;
    }
    if aid < 268850 {
        return 10;
    }
    let x: u8 = if aid < 421926 { 10 } else { 8 };
    let stem = strip_file_ext(filename);
    let mut buf = Vec::with_capacity(24 + stem.len());
    buf.extend_from_slice(aid.to_string().as_bytes());
    buf.extend_from_slice(stem);
    let d = crate::fanqie::md5(&buf);
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let code = HEX[(d[15] & 0x0f) as usize];
    (code % x) * 2 + 2
}

/// 批量计算禁漫章节所有图片的条带数。
///
/// `blob` 为 `count` 条 `[u32 LE 长度][UTF-8 文件名]` 顺序拼接；格式不合法时返回 None。
pub fn scramble_nums(aid: i64, scramble_id: i64, blob: &[u8], count: usize) -> Option<Vec<u8>> {
    if count == 0 || count > 100_000 {
        return None;
    }
    let mut out = Vec::with_capacity(count);
    let mut off = 0usize;
    for _ in 0..count {
        if off + 4 > blob.len() {
            return None;
        }
        let n = u32::from_le_bytes([
            blob[off],
            blob[off + 1],
            blob[off + 2],
            blob[off + 3],
        ]) as usize;
        off += 4;
        if n > blob.len().saturating_sub(off) {
            return None;
        }
        out.push(scramble_num(aid, scramble_id, &blob[off..off + n]));
        off += n;
    }
    if off != blob.len() {
        return None;
    }
    Some(out)
}

/// # Safety
/// `blob_ptr`/`blob_len` 描述可读字节（为空时可为 null）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_jm_scramble_nums(
    aid: i64,
    scramble_id: i64,
    blob_ptr: *const u8,
    blob_len: usize,
    count: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if blob_ptr.is_null() && blob_len != 0 {
        return std::ptr::null_mut();
    }
    let blob = if blob_len == 0 {
        &[][..]
    } else {
        std::slice::from_raw_parts(blob_ptr, blob_len)
    };
    let out = match scramble_nums(aid, scramble_id, blob, count) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let ptr = crate::han_alloc(out.len());
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
    *out_len = out.len();
    ptr
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scramble_nums_edge_cases() {
        let blob = b"\x03\x00\x00\x00a.j\x03\x00\x00\x00b.p";
        // aid < scramble_id → 0
        assert_eq!(scramble_nums(100, 200, blob, 2).unwrap(), vec![0, 0]);
        // 220980 <= aid < 268850 → 10
        assert_eq!(scramble_nums(250000, 220980, blob, 2).unwrap(), vec![10, 10]);
        // 非法 blob → None
        assert!(scramble_nums(500000, 220980, b"\x05\x00\x00\x00ab", 1).is_none());
        assert!(scramble_nums(500000, 220980, blob, 3).is_none());
    }

    #[test]
    fn strips_last_extension_like_dart() {
        assert_eq!(strip_file_ext(b"00001.jpg"), b"00001");
        assert_eq!(strip_file_ext(b"a.b.webp"), b"a.b");
        assert_eq!(strip_file_ext(b"noext"), b"noext");
        assert_eq!(strip_file_ext(b"trail."), b"trail.");
        assert_eq!(strip_file_ext(b"x.j-pg"), b"x.j-pg");
    }

    /// 构造每行像素值唯一（行号）的小图，验证条带顺序与 Dart 一致。
    #[test]
    fn reorders_bands_like_dart() {
        let (w, h, num) = (1usize, 10usize, 3usize); // move=3, over=1
        let mut src = vec![0u8; w * h * 4];
        for y in 0..h {
            src[y * 4] = y as u8;
        }
        let out = descramble_rgba(&src, w, h, num).unwrap();
        let rows: Vec<u8> = (0..h).map(|y| out[y * 4]).collect();
        // 输入按 [底部7行(含over) | 中3行 | 顶3行] 倒序存放，恢复后顺序为：
        // i=0 -> dst 0..4 取 src 6..10 ; i=1 -> dst 4..7 取 src 3..6 ; i=2 -> dst 7..10 取 src 0..3
        let mut expect = Vec::new();
        expect.extend_from_slice(&[6, 7, 8, 9]);
        expect.extend_from_slice(&[3, 4, 5]);
        expect.extend_from_slice(&[0, 1, 2]);
        assert_eq!(rows, expect);
    }

    fn unhex(s: &str) -> Vec<u8> {
        s.as_bytes()
            .chunks(2)
            .map(|p| {
                let v = |c: u8| if c <= b'9' { c - b'0' } else { c - b'a' + 10 };
                (v(p[0]) << 4) | v(p[1])
            })
            .collect()
    }

    #[test]
    fn decrypts_jm_aes256_ecb() {
        // 空密文（空 base64）→ Some(空)
        assert_eq!(decrypt_jm_data(b"", 1).unwrap(), Vec::<u8>::new());
        // 非法 base64 / 长度非 16 倍数 → None
        assert!(decrypt_jm_data(b"!!!", 1).is_none());
        assert!(decrypt_jm_data(b"AAAA", 1).is_none());
        // NIST SP 800-38A F.1.5 AES-256 首块：CBC 示例的 IV=0 等价于单块 ECB。
        // 该密文解出的明文是 6bc1…172a（末字节 0x2a=42 > 16，不触发宽松去填充）；
        // ae2d8a…8e51 是第二块明文，不是这块密文的明文。
        let key = unhex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4");
        let ct = unhex("f3eed1bdb5d2a03c064b5a7e3db181f8");
        let expect = unhex("6bc1bee22e409f96e93d7e117393172a");
        assert_eq!(crate::aes::ecb_decrypt_loose(&ct, &key).unwrap(), expect);
    }

    #[test]
    fn rejects_invalid() {
        assert!(descramble_rgba(&[], 10, 10, 1).is_none());
        assert!(descramble_rgba(&vec![0u8; 400], 10, 10, 20).is_none());
        assert!(descramble_rgba(&vec![0u8; 10], 10, 10, 3).is_none());
    }
}
