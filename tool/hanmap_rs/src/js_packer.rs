//! 动漫之家系（dm5 / 1kkk）`chapterfun.ashx` 的 Dean Edwards packer 还原。
//!
//! `JsPacker.unpack` 旧实现按 `i = c-1 ..= 0` 逐 token 做
//! `p.replaceAllMapped(RegExp('\\b' + token + '\\b'), ...)`：
//! 每轮都要现编一条正则并扫描整份模板，c 个 token 就是 c 次全量扫描 +
//! c 次正则编译；6KB 模板 / 300 token 桌面 Dart 实测 37.8ms。
//!
//! 这里把同样的逐轮替换搬到 Rust：按字节扫描 ECMAScript ASCII `\b`
//! （`[A-Za-z0-9_]`）边界，`word == token` 的轮次直接跳过，其余逐字等价；
//! 仅支持 Dart `_enc` 能正常工作的 `2 <= a <= 36`，其他情况返回 null 交回 Dart。
//!
//! 导出 `han_js_packer_expand(tpl_ptr,tpl_len,a,c,dict_ptr,dict_len,out_len)`。

const ALPHA: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyz";

#[inline]
fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[inline]
fn digit_byte(d: usize, base62: bool) -> u8 {
    if base62 && d >= 36 {
        b'A' + (d - 36) as u8
    } else {
        ALPHA[d]
    }
}

fn enc_token(mut v: usize, a: usize, base62: bool) -> String {
    if v < a {
        return String::from(digit_byte(v, base62) as char);
    }
    let mut buf = Vec::with_capacity(8);
    while v > 0 {
        buf.push(digit_byte(v % a, base62));
        v /= a;
    }
    buf.reverse();
    String::from_utf8(buf).unwrap()
}

/// 把一段 ASCII 单词串（不含 `_`/大写；base62 时允许大写 A-Z）按 base-`a`
/// 解析成 token 下标；只接受规范编码（无前导零）且 `idx < limit`。
#[inline]
fn token_index(run: &[u8], a: usize, limit: usize, base62: bool) -> Option<usize> {
    if run.is_empty() || (run.len() > 1 && run[0] == b'0') {
        return None;
    }
    let mut val = 0usize;
    for &b in run {
        let d = match b {
            b'0'..=b'9' => (b - b'0') as usize,
            b'a'..=b'z' => (b - b'a') as usize + 10,
            b'A'..=b'Z' if base62 => (b - b'A') as usize + 36,
            _ => return None,
        };
        if d >= a {
            return None;
        }
        val = val.checked_mul(a)?.checked_add(d)?;
        if val >= limit {
            return None;
        }
    }
    Some(val)
}

/// 对字符串做「只展开下标 `< limit` 的 token」单遍扫描，替换成已算好的 E(idx)。
fn expand_with_limit(
    s: &str,
    limit: usize,
    table: &[String],
    a: usize,
    base62: bool,
) -> String {
    let b = s.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(s.len());
    let mut i = 0usize;
    while i < b.len() {
        if is_word_byte(b[i]) {
            let start = i;
            let mut j = i + 1;
            while j < b.len() && is_word_byte(b[j]) {
                j += 1;
            }
            let run = &b[start..j];
            if let Some(idx) = token_index(run, a, limit, base62) {
                out.extend_from_slice(table[idx].as_bytes());
            } else {
                out.extend_from_slice(run);
            }
            i = j;
        } else {
            // 非 ASCII 字节（含 UTF-8 多字节）原样逐字节复制，结果仍是合法 UTF-8
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap()
}

/// 与 Dart `JsPacker.unpack` / `ManhuarenComicSource.unpackPacker` 的逐轮替换
/// 逐字等价，但按「从低到高预计算每个 token 的最终展开」实现 O(模板+字典)
/// 单遍扫描（旧实现是 c 次全量扫描）。
///
/// 逐轮语义：i 从 c-1 到 0，把当前文本里整词 token(i) 换成 w[i]；换入的
/// w[i] 之后只会被更小下标 `< i` 的规则继续展开（更大下标的轮次已过去）。
/// 因此 E(i) = expand(w[i], 只展开下标 < i)，按 i 升序即可无环求出；
/// 最终模板只展开下标 `< c` 的整词 token。
///
/// `base62=true` 时字母表为 `0-9a-zA-Z`（36..61 映射 ASCII `A`..`Z`，漫画人
/// 的自定义 base62）；否则字母表 36 个字符且只允许 `2 <= a <= 36`。
fn expand_impl(
    template: &str,
    dict: &str,
    a: i64,
    c: i64,
    base62: bool,
) -> Option<String> {
    let max_a = if base62 { 62 } else { 36 };
    if !(2..=max_a).contains(&a) || c <= 0 || c > 4096 {
        return None;
    }
    let a = a as usize;
    let c = c as usize;
    let k: Vec<&str> = dict.split('|').collect();
    let mut table: Vec<String> = Vec::with_capacity(c);
    for i in 0..c {
        let token = enc_token(i, a, base62);
        let word = if i < k.len() && !k[i].is_empty() {
            k[i]
        } else {
            token.as_str()
        };
        if word == token {
            table.push(token);
        } else {
            let expanded = expand_with_limit(word, i, &table, a, base62);
            table.push(expanded);
        }
    }
    Some(expand_with_limit(template, c, &table, a, base62))
}

pub fn expand_js_packer(template: &str, dict: &str, a: i64, c: i64) -> Option<String> {
    expand_impl(template, dict, a, c, false)
}

/// 漫画人（manhuaren）base62 变体（a=62 时 36..61 编码为大写 A..Z）。
pub fn expand_manhuaren_packer(template: &str, dict: &str, a: i64, c: i64) -> Option<String> {
    expand_impl(template, dict, a, c, true)
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

unsafe fn expand_export(
    template_ptr: *const u8,
    template_len: usize,
    a: i32,
    c: i32,
    dict_ptr: *const u8,
    dict_len: usize,
    out_len: *mut usize,
    base62: bool,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if template_len == 0
        || template_ptr.is_null()
        || dict_len == 0
        || dict_ptr.is_null()
    {
        return std::ptr::null_mut();
    }
    let tbytes = std::slice::from_raw_parts(template_ptr, template_len);
    let dbytes = std::slice::from_raw_parts(dict_ptr, dict_len);
    let Ok(template) = std::str::from_utf8(tbytes) else {
        return std::ptr::null_mut();
    };
    let Ok(dict) = std::str::from_utf8(dbytes) else {
        return std::ptr::null_mut();
    };
    let Some(expanded) = expand_impl(template, dict, a as i64, c as i64, base62) else {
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

/// C ABI：UTF-8 的模板与字典（`|` 分隔）进，展开后的 UTF-8 出；失败返回 null。
///
/// # Safety
/// `(template_ptr,template_len)` 与 `(dict_ptr,dict_len)` 描述有效 UTF-8；
/// `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_js_packer_expand(
    template_ptr: *const u8,
    template_len: usize,
    a: i32,
    c: i32,
    dict_ptr: *const u8,
    dict_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    expand_export(
        template_ptr,
        template_len,
        a,
        c,
        dict_ptr,
        dict_len,
        out_len,
        false,
    )
}

/// 漫画人 base62 变体，签名与 `han_js_packer_expand` 相同。
///
/// # Safety
/// 同 `han_js_packer_expand`。
#[no_mangle]
pub unsafe extern "C" fn han_manhuaren_expand(
    template_ptr: *const u8,
    template_len: usize,
    a: i32,
    c: i32,
    dict_ptr: *const u8,
    dict_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    expand_export(
        template_ptr,
        template_len,
        a,
        c,
        dict_ptr,
        dict_len,
        out_len,
        true,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_and_keeps_word_boundaries() {
        // 与 mhg 风格一致的小字典：0->'{', 1->'"', 2->'files'
        let dict = "{|\"|files";
        let tpl = r#"'0' '1' '2' _0 0_ 0"#;
        let exp = r#"'{' '"' 'files' _0 0_ {"#;
        assert_eq!(
            expand_js_packer(tpl, dict, 36, 3).as_deref(),
            Some(exp)
        );
        assert_eq!(expand_js_packer("0", "", 36, 3).as_deref(), Some("0"));
        assert_eq!(expand_js_packer("0", dict, 1, 3), None);
        assert_eq!(expand_js_packer("0", dict, 37, 3), None);
    }
}