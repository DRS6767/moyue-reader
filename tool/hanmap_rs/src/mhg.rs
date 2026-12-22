//! 漫画柜（manhuagui）章节页 packer 展开的 Rust 实现。
//!
//! 章节页图数据用 Dean Edwards packer 压缩：`}('payload', radix, count, 'dict')`。
//! Dart `expandPacker` 对 payload 跑 `RegExp(r'\b[0-9A-Za-z]+\b')`，把每个
//! base-`radix` token 按字典还原；`_radixParse` 每个 token 都 `split('')` 建
//! List、再逐字符 `alphabet.indexOf` + `substring`，8000 token / 40KB 实测 7.7ms。
//!
//! 这里纯字节扫描（token 全是 ASCII）：`\b` 按 ECMAScript ASCII `\w`
//! （`[A-Za-z0-9_]`）处理 —— 被 `_` 贴住的字母数字串不匹配（保持原样），
//! 其余独立 token 用查找表转 radix、越界/空词/非法字符原样保留；任何溢出或
//! 非法 UTF-8 返回 `None` 交回 Dart 原实现逐字等价处理。
//!
//! 导出 `han_mhg_expand(payload_ptr, payload_len, dict_ptr, dict_len, radix, out_len)`。

#[inline]
fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[inline]
fn alpha_val(b: u8) -> usize {
    match b {
        b'0'..=b'9' => (b - b'0') as usize,
        b'a'..=b'z' => (b - b'a') as usize + 10,
        b'A'..=b'Z' => (b - b'A') as usize + 36,
        _ => 64,
    }
}

/// 与 Dart `expandPacker` 逐字等价：token 数值按 Dart VM 的 64 位有符号回绕
/// 计算（负数/越界原样保留）；`radix <= 0` 或输入非法 UTF-8 返回 None。
pub fn expand_packer_str(payload: &str, dict: &str, radix: i64) -> Option<String> {
    if radix <= 0 || radix > 0x7fff_ffff {
        return None;
    }
    let radix = radix;
    let words: Vec<&str> = dict.split('|').collect();
    let wlen = words.len() as u64;
    let pb = payload.as_bytes();
    let mut out = String::with_capacity(payload.len() + payload.len() / 4);
    let mut i = 0usize;
    while i < pb.len() {
        let b = pb[i];
        if b.is_ascii_alphanumeric() {
            let start = i;
            let mut j = i + 1;
            while j < pb.len() && pb[j].is_ascii_alphanumeric() {
                j += 1;
            }
            let prev_word = start > 0 && is_word_byte(pb[start - 1]);
            let next_word = j < pb.len() && is_word_byte(pb[j]);
            if !prev_word && !next_word {
                let mut val: i64 = 0;
                let mut valid = true;
                for &c in &pb[start..j] {
                    let d = alpha_val(c);
                    if d >= radix as usize {
                        valid = false;
                        break;
                    }
                    // Dart VM 的 int 是 64 位有符号回绕；照抄才能保证超长 token 也逐字一致
                    val = val.wrapping_mul(radix).wrapping_add(d as i64);
                }
                if valid && val >= 0 && (val as u64) < wlen && !words[val as usize].is_empty() {
                    out.push_str(words[val as usize]);
                } else {
                    out.push_str(&payload[start..j]);
                }
            } else {
                out.push_str(&payload[start..j]);
            }
            i = j;
        } else {
            // 保留 UTF-8 原字符（非 ASCII 字节直接按码点推进，避免切断多字节）
            let ch = payload[i..].chars().next()?;
            out.push(ch);
            i += ch.len_utf8();
        }
    }
    Some(out)
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// C ABI：UTF-8 的 payload / dict 进，展开后的 UTF-8 出；失败返回 null。
///
/// # Safety
/// `(payload_ptr,payload_len)` 与 `(dict_ptr,dict_len)` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_mhg_expand(
    payload_ptr: *const u8,
    payload_len: usize,
    dict_ptr: *const u8,
    dict_len: usize,
    radix: i32,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if payload_len == 0 || payload_ptr.is_null() || dict_len == 0 || dict_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let pbytes = std::slice::from_raw_parts(payload_ptr, payload_len);
    let dbytes = std::slice::from_raw_parts(dict_ptr, dict_len);
    let Ok(payload) = std::str::from_utf8(pbytes) else {
        return std::ptr::null_mut();
    };
    let Ok(dict) = std::str::from_utf8(dbytes) else {
        return std::ptr::null_mut();
    };
    let Some(expanded) = expand_packer_str(payload, dict, radix as i64) else {
        return std::ptr::null_mut();
    };
    let total = expanded.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        std::ptr::copy_nonoverlapping(expanded.as_ptr(), out, total);
    }
    *out_len = total;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_tokens_and_preserves_boundaries() {
        let words = "{|\"|files|:|[|f|]";
        let payload = "'0' '1' '2' '1' '3' '4' '1' '5' '1' '6'";
        let exp = "'{' '\"' 'files' '\"' ':' '[' '\"' 'f' '\"' ']'";
        assert_eq!(expand_packer_str(payload, words, 36).as_deref(), Some(exp));
        assert_eq!(
            expand_packer_str("'0' 'z'", words, 36).as_deref(),
            Some("'{' 'z'")
        );
        // `_` 是 ECMAScript 单词字符：贴住 `_` 的 token 不展开
        assert_eq!(
            expand_packer_str("_0 0_ 0", words, 36).as_deref(),
            Some("_0 0_ '{'")
        );
        // 中文/非 ASCII 保留
        assert_eq!(
            expand_packer_str("第0话", words, 36).as_deref(),
            Some("第{话")
        );
        assert_eq!(expand_packer_str("0", "", 36).as_deref(), Some("0"));
        assert_eq!(expand_packer_str("0", words, 0), None);
    }
}