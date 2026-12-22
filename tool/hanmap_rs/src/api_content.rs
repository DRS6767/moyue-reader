//! 站点 API 正文解密/清洗原生实现：七猫、刺猬猫、菠萝包 App 通道。
//!
//! 复用已有 `aes::cbc_decrypt`（与 Dart `FqBytes.aesCbcDecrypt` 宽松去填充
//! 语义一致）和 `codec::decode_b64`（与 Dart `base64Decode` 严格对齐）。
//! 任何格式异常/非法 UTF-8/无法保证逐字等价的情形都返回 null，由 Dart 走高阶
//! 原实现并保留原本的异常类型与文案。
//!
//! 导出：
//!   - `han_qm_decrypt`：七猫正文 base64 → AES-128-CBC → 文本清洗 → 分段；
//!   - `han_cwm_envelope`：刺猬猫外层响应 base64 → AES-256-CBC(固定 appKey) → UTF-8；
//!   - `han_cwm_content`：刺猬猫正文 base64 → AES-256-CBC(SHA256(command)) → UTF-8；
//!   - `han_sf_set_dict` / `han_sf_decode_lines`：菠萝包字典单字替换 + 分段。

use std::slice;
use std::sync::{OnceLock, RwLock};

use crate::aes::cbc_decrypt;
use crate::codec::decode_b64;

const CWM_APP_KEY: &str = "zG2nSeEfSHfvTCHy5LCcqtBbQehKNLXn";
const ZERO_IV: [u8; 16] = [0u8; 16];

fn alloc_out(out: &[u8], out_len: *mut usize) -> *mut u8 {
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

fn read_slice<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if ptr.is_null() {
        if len == 0 {
            return Some(&[]);
        }
        return None;
    }
    // SAFETY: caller guarantees ptr/len describe readable memory.
    Some(unsafe { slice::from_raw_parts(ptr, len) })
}

/// Dart `String.trim` 的空白判定集合（含 BOM U+FEFF）。
fn is_dart_ws_u32(u: u32) -> bool {
    u == 0x20
        || (0x09..=0x0D).contains(&u)
        || u == 0x85
        || u == 0xA0
        || u == 0x1680
        || (0x2000..=0x200A).contains(&u)
        || u == 0x2028
        || u == 0x2029
        || u == 0x202F
        || u == 0x205F
        || u == 0x3000
        || u == 0xFEFF
}

fn trim_dart_str(s: &str) -> &str {
    s.trim_matches(|c: char| is_dart_ws_u32(c as u32))
}

fn utf16_contains(hay: &[u16], needle: &[u16], from: usize) -> Option<usize> {
    let n = needle.len();
    if n == 0 || hay.len() < n || from > hay.len() - n {
        return None;
    }
    let first = needle[0];
    let mut i = from;
    while i + n <= hay.len() {
        if hay[i] == first && &hay[i..i + n] == needle {
            return Some(i);
        }
        i += 1;
    }
    None
}

/// 顺序替换所有匹配（与 Dart `replaceAll` 相同，不递归处理替换串）。
fn replace_u16(buf: &mut Vec<u16>, needle: &[u16], repl: &[u16]) {
    if utf16_contains(buf, needle, 0).is_none() {
        return;
    }
    let mut out = Vec::with_capacity(buf.len());
    let mut i = 0;
    while i < buf.len() {
        if i + needle.len() <= buf.len() && &buf[i..i + needle.len()] == needle {
            out.extend_from_slice(repl);
            i += needle.len();
        } else {
            out.push(buf[i]);
            i += 1;
        }
    }
    *buf = out;
}

fn ascii_u16(s: &str) -> Vec<u16> {
    s.encode_utf16().collect()
}

/// 七猫 `replaceAll(_kQmTagRe, '')`：全局删除 `<[^>]{1,40}>`。
///
/// 按 UTF-16 code unit 计长度（与 Dart RegExp 一致）：从每个 `<` 起向后最多
/// 找 40 个非 `>` code unit 并要求紧跟 `>`；失败则前进一个 code unit 再试。
fn strip_qm_tags(buf: &mut Vec<u16>) {
    const LT: u16 = b'<' as u16;
    const GT: u16 = b'>' as u16;
    let mut out = Vec::with_capacity(buf.len());
    let mut i = 0;
    while i < buf.len() {
        if buf[i] == LT {
            let max_end = i.saturating_add(41);
            let mut j = i + 1;
            while j < buf.len() && j <= max_end && buf[j] != GT {
                j += 1;
            }
            if j < buf.len() && j <= max_end && buf[j] == GT && j >= i + 2 {
                i = j + 1;
                continue;
            }
        }
        out.push(buf[i]);
        i += 1;
    }
    *buf = out;
}

/// 把 UTF-16 文本按换行切成非空行（Dart trim 口径）；`allow_cr` 时把
/// `\r\n` / `\r` / `\n` 都当分隔符，否则只按 `\n`。`nbsp_to_space` 先把
/// 每个 U+00A0 替换成普通空格（与 Cwm/SF 逐行处理一致）。
fn split_lines(
    buf: &[u16],
    allow_cr: bool,
    nbsp_to_space: bool,
) -> Option<Vec<String>> {
    let mut lines: Vec<String> = Vec::new();
    let mut start = 0usize;
    let mut i = 0usize;
    let push_segment = |seg: &[u16], lines: &mut Vec<String>| -> Option<()> {
        let mut a = 0usize;
        let mut b = seg.len();
        while a < b && is_dart_ws_u32(seg[a] as u32) {
            a += 1;
        }
        while b > a && is_dart_ws_u32(seg[b - 1] as u32) {
            b -= 1;
        }
        if a >= b {
            return Some(());
        }
        let slice = &seg[a..b];
        let owned: Vec<u16>;
        let final_slice = if nbsp_to_space && slice.contains(&0x00A0) {
            owned = slice
                .iter()
                .map(|&u| if u == 0x00A0 { 0x20 } else { u })
                .collect();
            &owned[..]
        } else {
            slice
        };
        let s = String::from_utf16(final_slice).ok()?;
        lines.push(s);
        Some(())
    };
    while i < buf.len() {
        let u = buf[i];
        if u == 0x0A {
            push_segment(&buf[start..i], &mut lines)?;
            i += 1;
            start = i;
            continue;
        }
        if allow_cr && u == 0x0D {
            push_segment(&buf[start..i], &mut lines)?;
            i += if i + 1 < buf.len() && buf[i + 1] == 0x0A {
                2
            } else {
                1
            };
            start = i;
            continue;
        }
        i += 1;
    }
    if start <= buf.len() {
        push_segment(&buf[start..], &mut lines)?;
    }
    Some(lines)
}

fn encode_lines(lines: &[String]) -> Vec<u8> {
    if lines.is_empty() {
        return Vec::new();
    }
    let mut out = String::new();
    for (i, line) in lines.iter().enumerate() {
        if i > 0 {
            out.push('\n');
        }
        out.push_str(line);
    }
    out.into_bytes()
}

fn sha256_digest(data: &[u8]) -> [u8; 32] {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
        0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
        0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
        0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c,
        0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut msg = Vec::with_capacity(data.len() + 72);
    msg.extend_from_slice(data);
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            let o = i * 4;
            w[i] = u32::from_be_bytes([chunk[o], chunk[o + 1], chunk[o + 2], chunk[o + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let mut a = h[0];
        let mut b = h[1];
        let mut c = h[2];
        let mut d = h[3];
        let mut e = h[4];
        let mut f = h[5];
        let mut g = h[6];
        let mut hh = h[7];
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }
    let mut out = [0u8; 32];
    for (i, v) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&v.to_be_bytes());
    }
    out
}

fn cwm_key() -> &'static [u8; 32] {
    static KEY: OnceLock<[u8; 32]> = OnceLock::new();
    KEY.get_or_init(|| sha256_digest(CWM_APP_KEY.as_bytes()))
}

const SF_NONE: u32 = u32::MAX;

/// 直接按 UTF-16 code unit 索引的映射表（65536 项），避免逐字 SipHash。
fn sf_dict() -> &'static RwLock<Vec<u32>> {
    static DICT: OnceLock<RwLock<Vec<u32>>> = OnceLock::new();
    DICT.get_or_init(|| RwLock::new(Vec::new()))
}

/// 七猫正文解密 + 清洗（与 `QimaoClient.decryptContent` 逐行一致）。
///
/// # Safety
/// `raw_ptr`/`raw_len`、`key_ptr`/`key_len` 描述可读字节；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_qm_decrypt(
    raw_ptr: *const u8,
    raw_len: usize,
    key_ptr: *const u8,
    key_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let raw = match read_slice(raw_ptr, raw_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let key = match read_slice(key_ptr, key_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let bytes = match decode_b64(raw) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    if bytes.len() <= 16 || (bytes.len() - 16) % 16 != 0 {
        return std::ptr::null_mut();
    }
    let ct = &bytes[16..];
    let iv = &bytes[..16];
    let plain = match cbc_decrypt(ct, key, iv) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let text = match String::from_utf8(plain) {
        Ok(v) => v,
        Err(_) => return std::ptr::null_mut(),
    };
    let mut buf: Vec<u16> = text.encode_utf16().collect();
    replace_u16(&mut buf, &ascii_u16("\r\n"), &ascii_u16("\n"));
    replace_u16(&mut buf, &ascii_u16("<br>"), &ascii_u16("\n"));
    replace_u16(&mut buf, &ascii_u16("<br/>"), &ascii_u16("\n"));
    replace_u16(&mut buf, &ascii_u16("<br />"), &ascii_u16("\n"));
    replace_u16(&mut buf, &ascii_u16("&nbsp;"), &ascii_u16(" "));
    strip_qm_tags(&mut buf);
    let lines = match split_lines(&buf, false, false) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let out = encode_lines(&lines);
    alloc_out(&out, out_len)
}

/// 刺猬猫外层响应解密：base64 → AES-CBC(SHA256(固定 appKey), IV=0) → UTF-8。
///
/// # Safety
/// `body_ptr`/`body_len` 描述可读 UTF-8 字节；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_cwm_envelope(
    body_ptr: *const u8,
    body_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let body = match read_slice(body_ptr, body_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let s = match std::str::from_utf8(body) {
        Ok(v) => v,
        Err(_) => return std::ptr::null_mut(),
    };
    let trimmed = trim_dart_str(s);
    let raw = match decode_b64(trimmed.as_bytes()) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let plain = match cbc_decrypt(&raw, cwm_key(), &ZERO_IV) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    if std::str::from_utf8(&plain).is_err() {
        return std::ptr::null_mut();
    }
    alloc_out(&plain, out_len)
}

/// 刺猬猫正文解密：base64 → AES-CBC(SHA256(command), IV=0) → UTF-8。
///
/// # Safety
/// `body_ptr`/`body_len`、`cmd_ptr`/`cmd_len` 描述可读字节；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_cwm_content(
    body_ptr: *const u8,
    body_len: usize,
    cmd_ptr: *const u8,
    cmd_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let body = match read_slice(body_ptr, body_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let cmd = match read_slice(cmd_ptr, cmd_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let s = match std::str::from_utf8(body) {
        Ok(v) => v,
        Err(_) => return std::ptr::null_mut(),
    };
    let trimmed = trim_dart_str(s);
    let raw = match decode_b64(trimmed.as_bytes()) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let key = sha256_digest(cmd);
    let plain = match cbc_decrypt(&raw, &key, &ZERO_IV) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    if std::str::from_utf8(&plain).is_err() {
        return std::ptr::null_mut();
    }
    alloc_out(&plain, out_len)
}

/// 装载菠萝包单字字典：`pairs_ptr` 是若干小端 `(u32 src, u32 dst)`，返回 1 成功。
///
/// # Safety
/// `pairs_ptr`/`pairs_len` 描述可读字节。
#[no_mangle]
pub unsafe extern "C" fn han_sf_set_dict(pairs_ptr: *const u8, pairs_len: usize) -> i32 {
    if pairs_len == 0 || pairs_len % 8 != 0 {
        return 0;
    }
    let bytes = match read_slice(pairs_ptr, pairs_len) {
        Some(v) => v,
        None => return 0,
    };
    let mut table = vec![SF_NONE; 65536];
    let mut count = 0usize;
    for chunk in bytes.chunks_exact(8) {
        let k = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        let v = u32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]);
        if k > 0xFFFF || v > 0xFFFF {
            return 0;
        }
        table[k as usize] = v;
        count += 1;
    }
    if count == 0 {
        return 0;
    }
    match sf_dict().write() {
        Ok(mut guard) => {
            *guard = table;
            1
        }
        Err(_) => 0,
    }
}

/// 菠萝包字典解码 + 分段（`SfContentDictionary.decode` + `_splitParagraphs`）。
///
/// # Safety
/// `text_ptr`/`text_len` 描述可读 UTF-8 字节；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_sf_decode_lines(
    text_ptr: *const u8,
    text_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes = match read_slice(text_ptr, text_len) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let text = match std::str::from_utf8(bytes) {
        Ok(v) => v,
        Err(_) => return std::ptr::null_mut(),
    };
    let guard = match sf_dict().read() {
        Ok(g) => g,
        Err(_) => return std::ptr::null_mut(),
    };
    if guard.len() != 65536 {
        return std::ptr::null_mut();
    }
    let mut mapped: Vec<u16> = Vec::with_capacity(text.len());
    for u in text.encode_utf16() {
        let v = guard[u as usize];
        mapped.push(if v == SF_NONE { u } else { v as u16 });
    }
    drop(guard);
    let lines = match split_lines(&mapped, true, true) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let out = encode_lines(&lines);
    alloc_out(&out, out_len)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{:02x}", b)).collect()
    }

    #[test]
    fn sha256_vectors() {
        assert_eq!(
            hex(&sha256_digest(b"")),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            hex(&sha256_digest(b"abc")),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn qm_tag_strip_matches_utf16_len() {
        let mut v: Vec<u16> = "<a>1</a><12345678901234567890123456789012345678901>"
            .encode_utf16()
            .collect();
        strip_qm_tags(&mut v);
        assert_eq!(
            String::from_utf16(&v).unwrap(),
            "1<12345678901234567890123456789012345678901>"
        );
        let mut v2: Vec<u16> = "<abcd<ef>".encode_utf16().collect();
        strip_qm_tags(&mut v2);
        assert_eq!(String::from_utf16(&v2).unwrap(), "");
    }
}