//! 漫蛙（manwa）章节参数提取与 JS 字符串还原的 Rust 实现。
//!
//! 批 115：与 Dart `extractManwaParams` + `manwaUnescapeJsString` +
//! `replaceAll(RegExp(r'\s+'), '')` 等价，把 20KB 级章节参数页从
//! Dart 正则/逐字符处理收敛到一次原生调用；AES 解密与 JSON 仍在 Dart。
//!
//! 语义要点：
//! - `var\s+params\s*=\s*(['"])(.*?)\1`（dotAll，ECMAScript `\s`）：
//!   `var` 后至少一个 JS 空白 → `params` → 可选空白 → `=` → 可选空白 →
//!   单/双引号 → 到下一个同引号（不处理反斜杠转义，与 Dart 正则一致）；
//! - 还原 JS 字符串转义：`\/` → `/`、合法 `\uXXXX` / `\xXX` → 对应字符、
//!   其余 `\x` 写 x 并跳过反斜杠；尾随孤立 `\` 保留；非法十六进制/代理项
//!   等边角情况整次返回 null 交给 Dart 原实现回落，保证行为完全一致；
//! - 去掉还原后的 ECMAScript `\s` 空白（含 `\u3000` 等）。
//!
//! 导出 `han_manwa_params(html_ptr, html_len, out_len)`：返回清理后的 Base64
//! UTF-8 字节；未找到 `var params`、捕获为空、非法转义/UTF-8 或分配失败返回 null，
//! 调用方回落到 Dart 实现。

use std::slice;

fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F
            | 0x3000 | 0xFEFF
    )
}

fn skip_js_ws(s: &str, mut p: usize) -> usize {
    while p < s.len() {
        let Some(ch) = s[p..].chars().next() else {
            break;
        };
        if is_js_space(ch) {
            p += ch.len_utf8();
        } else {
            break;
        }
    }
    p
}

/// 查找 `var\s+params\s*=\s*(['"])(.*?)\1` 的捕获组 2。
fn find_params_capture(html: &str) -> Option<&str> {
    let b = html.as_bytes();
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("var") {
        let i = search + rel;
        let after_var = i + 3;
        let mut p = skip_js_ws(html, after_var);
        if p == after_var {
            search = i + 1;
            continue;
        }
        if !html[p..].starts_with("params") {
            search = i + 1;
            continue;
        }
        p += 6;
        p = skip_js_ws(html, p);
        if p >= b.len() || b[p] != b'=' {
            search = i + 1;
            continue;
        }
        p += 1;
        p = skip_js_ws(html, p);
        if p >= b.len() || (b[p] != b'\'' && b[p] != b'"') {
            search = i + 1;
            continue;
        }
        let quote = b[p];
        let start = p + 1;
        let mut q = start;
        while q < b.len() && b[q] != quote {
            q += 1;
        }
        if q < b.len() {
            return Some(&html[start..q]);
        }
        search = i + 1;
    }
    None
}

#[inline]
fn hex_val(c: u8) -> Option<u32> {
    match c {
        b'0'..=b'9' => Some((c - b'0') as u32),
        b'a'..=b'f' => Some((c - b'a' + 10) as u32),
        b'A'..=b'F' => Some((c - b'A' + 10) as u32),
        _ => None,
    }
}

fn parse_hex(bytes: &[u8]) -> Option<u32> {
    let mut v = 0u32;
    for &c in bytes {
        v = (v << 4) | hex_val(c)?;
    }
    Some(v)
}

/// 还原 Dart `manwaUnescapeJsString` 能确定等价的部分；边角/非法序列返回 None 回落。
fn unescape_js(raw: &str) -> Option<Vec<u8>> {
    let b = raw.as_bytes();
    if !b.contains(&b'\\') {
        return Some(b.to_vec());
    }
    let mut out: Vec<u8> = Vec::with_capacity(b.len());
    let mut i = 0usize;
    while i < b.len() {
        if b[i] != b'\\' {
            out.push(b[i]);
            i += 1;
            continue;
        }
        if i + 1 >= b.len() {
            out.push(b'\\');
            i += 1;
            continue;
        }
        let n = b[i + 1];
        if n == b'/' {
            out.push(b'/');
            i += 2;
        } else if n == b'u' && i + 5 < b.len() {
            let v = parse_hex(&b[i + 2..i + 6])?;
            let ch = char::from_u32(v)?;
            let mut buf = [0u8; 4];
            out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
            i += 6;
        } else if n == b'x' && i + 3 < b.len() {
            let v = parse_hex(&b[i + 2..i + 4])?;
            let ch = char::from_u32(v)?;
            let mut buf = [0u8; 4];
            out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
            i += 4;
        } else {
            let ch = raw[i + 1..].chars().next()?;
            let mut buf = [0u8; 4];
            out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
            i += 1 + ch.len_utf8();
        }
    }
    Some(out)
}

/// 去 ECMAScript `\s` 空白后的 Base64 UTF-8 字节。
pub fn clean_params(raw: &str) -> Option<Vec<u8>> {
    let un = unescape_js(raw)?;
    let s = std::str::from_utf8(&un).ok()?;
    let mut out: Vec<u8> = Vec::with_capacity(un.len());
    for ch in s.chars() {
        if !is_js_space(ch) {
            let mut buf = [0u8; 4];
            out.extend_from_slice(ch.encode_utf8(&mut buf).as_bytes());
        }
    }
    Some(out)
}

fn alloc_out(bytes: &[u8], out_len: *mut usize) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    unsafe {
        *out_len = 0;
    }
    let cap = if bytes.is_empty() { 1 } else { bytes.len() };
    let ptr = crate::han_alloc(cap);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    if !bytes.is_empty() {
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
        }
    }
    unsafe {
        *out_len = bytes.len();
    }
    ptr
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_manwa_params(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let html_bytes: &[u8] = if html_len == 0 {
        &[]
    } else if html_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(html_ptr, html_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(raw) = find_params_capture(html) else {
        return std::ptr::null_mut();
    };
    // 空捕获按 Dart `raw.isEmpty` 分支处理：返回 null 让 Dart 抛原文案。
    if raw.is_empty() {
        return std::ptr::null_mut();
    }
    let Some(bytes) = clean_params(raw) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}