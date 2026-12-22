//! 文档 / 网页标签剥离：单遍扫描替代 Dart 侧
//! `_stripHtml` 的 4 条正则（script/style、br、块级闭合、任意标签）
//! + 7 次实体 replaceAll + 空行折叠。
//!
//! 供 AI 附件读取（TXT/HTML/XML/EPUB 章节/DOCX `document.xml`）使用：
//! 一本 EPUB 几百个 xhtml，原来每个文件都要跑 11 趟 Dart 字符串替换，
//! 现在一次 FFI 里扫完，且不会为大文件产生多份中间副本。
//!
//! 语义尽量对齐旧实现：
//!   * `<script>...</script>` / `<style>...</style>` 整块丢弃（大小写不敏感）
//!   * `<br>` / `<br/>` 及 DOCX 的 `<w:br ...>` 变行
//!   * `</p> </div> </h1..6> </li> </tr> </w:p>` 变行
//!   * 其余 `<...>` 标签剥掉（注释 / `<!DOCTYPE>` / `<?xml?>` 一并跳过）
//!   * `&nbsp; &amp; &lt; &gt; &quot; &#39; &apos;` 单遍解码
//!     （比旧实现逐条 replaceAll 更符合 HTML 语义：`&amp;lt;` 只解一层）
//!   * 三个以上连续 `\n` 压成两个
//!
//! 归一化失败（非法 UTF-8 / OOM）返回 null，调用方回落 Dart 旧实现。

use std::slice;

const ENTITIES: [(&str, &str); 7] = [
    ("&nbsp;", " "),
    ("&amp;", "&"),
    ("&lt;", "<"),
    ("&gt;", ">"),
    ("&quot;", "\""),
    ("&#39;", "'"),
    ("&apos;", "'"),
];

#[inline]
fn is_ascii_space(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0c)
}

#[inline]
fn is_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b':' | b'-' | b'_')
}

fn find_byte(b: &[u8], from: usize, target: u8) -> Option<usize> {
    if from >= b.len() {
        return None;
    }
    b[from..].iter().position(|&c| c == target).map(|p| from + p)
}

fn find_seq(b: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    let m = needle.len();
    if m == 0 || from + m > b.len() {
        return None;
    }
    for i in from..=b.len() - m {
        if &b[i..i + m] == needle {
            return Some(i);
        }
    }
    None
}

fn find_ci(b: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    let m = needle.len();
    if m == 0 || from + m > b.len() {
        return None;
    }
    for i in from..=b.len() - m {
        if b[i..i + m].eq_ignore_ascii_case(needle) {
            return Some(i);
        }
    }
    None
}

fn is_block_close(name: &[u8]) -> bool {
    if name.eq_ignore_ascii_case(b"p")
        || name.eq_ignore_ascii_case(b"div")
        || name.eq_ignore_ascii_case(b"li")
        || name.eq_ignore_ascii_case(b"tr")
        || name.eq_ignore_ascii_case(b"w:p")
    {
        return true;
    }
    if name.len() == 2 && (name[0].eq_ignore_ascii_case(&b'h')) {
        return matches!(name[1], b'1'..=b'6');
    }
    false
}

/// 解析从 `b[i] == b'<'` 开始的标签。
/// 返回 `(下一个扫描位置, 需要输出的替换文本)`；找不到完整标签时返回 None（`<` 按原文保留）。
fn parse_tag(b: &[u8], i: usize) -> Option<(usize, Option<&'static str>)> {
    let n = b.len();
    if i + 1 >= n {
        return None;
    }
    match b[i + 1] {
        b'!' => {
            // 注释 `<!-- ... -->`：整段跳过，避免注释里的 `>` 把内容提前截断。
            if i + 3 < n && b[i + 2] == b'-' && b[i + 3] == b'-' {
                let end = find_seq(b, i + 4, b"-->")?;
                return Some((end + 3, None));
            }
            let end = find_byte(b, i + 2, b'>')?;
            return Some((end + 1, None));
        }
        b'?' => {
            let end = find_byte(b, i + 2, b'>')?;
            return Some((end + 1, None));
        }
        b'/' => {
            let mut j = i + 2;
            while j < n && is_ascii_space(b[j]) {
                j += 1;
            }
            let start = j;
            while j < n && is_name_byte(b[j]) {
                j += 1;
            }
            if j == start {
                return None;
            }
            let name = &b[start..j];
            let end = find_byte(b, j, b'>')?;
            let rep = if is_block_close(name) { Some("\n") } else { None };
            return Some((end + 1, rep));
        }
        _ => {}
    }

    let mut j = i + 1;
    while j < n && is_ascii_space(b[j]) {
        j += 1;
    }
    let start = j;
    while j < n && is_name_byte(b[j]) {
        j += 1;
    }
    if j == start {
        return None;
    }
    let name = &b[start..j];
    let end = find_byte(b, j, b'>')?;
    let after = end + 1;

    if name.eq_ignore_ascii_case(b"script") || name.eq_ignore_ascii_case(b"style") {
        let close_needle: &[u8] = if name.eq_ignore_ascii_case(b"script") {
            b"</script"
        } else {
            b"</style"
        };
        if let Some(close_pos) = find_ci(b, after, close_needle) {
            if let Some(gt) = find_byte(b, close_pos + close_needle.len(), b'>') {
                return Some((gt + 1, None));
            }
            return Some((n, None));
        }
        // 没闭合的 script/style：整段丢弃，避免把脚本代码当正文喂给模型。
        return Some((n, None));
    }
    if name.eq_ignore_ascii_case(b"br") || name.eq_ignore_ascii_case(b"w:br") {
        return Some((after, Some("\n")));
    }
    Some((after, None))
}

fn decode_entity(rest: &[u8]) -> Option<(usize, &'static str)> {
    for (ent, rep) in ENTITIES {
        let eb = ent.as_bytes();
        if rest.len() >= eb.len() && &rest[..eb.len()] == eb {
            return Some((eb.len(), rep));
        }
    }
    None
}

fn collapse_newlines(s: String) -> String {
    let b = s.as_bytes();
    let mut run = 0usize;
    let mut need = false;
    for &c in b {
        if c == b'\n' {
            run += 1;
            if run >= 3 {
                need = true;
                break;
            }
        } else {
            run = 0;
        }
    }
    if !need {
        return s;
    }
    let mut out = String::with_capacity(s.len());
    let mut last = 0usize;
    let mut count = 0usize;
    for (i, &c) in b.iter().enumerate() {
        if c == b'\n' {
            count += 1;
        } else {
            count = 0;
        }
        if count > 2 {
            out.push_str(&s[last..i]);
            last = i + 1;
            count = 2;
        }
    }
    out.push_str(&s[last..]);
    out
}

/// 纯 Rust 入口：剥离标签 / 解常见实体 / 折叠空行。
pub fn strip_markup_impl(input: &str) -> String {
    let bytes = input.as_bytes();
    let n = bytes.len();
    let mut out = String::with_capacity(n);
    let mut i = 0usize;
    let mut last = 0usize;

    while i < n {
        match bytes[i] {
            b'<' => {
                if let Some((next_i, rep)) = parse_tag(bytes, i) {
                    if last < i {
                        out.push_str(&input[last..i]);
                    }
                    if let Some(r) = rep {
                        out.push_str(r);
                    }
                    i = next_i;
                    last = i;
                } else {
                    i += 1;
                }
            }
            b'&' => {
                if let Some((used, rep)) = decode_entity(&bytes[i..]) {
                    if last < i {
                        out.push_str(&input[last..i]);
                    }
                    out.push_str(rep);
                    i += used;
                    last = i;
                } else {
                    i += 1;
                }
            }
            _ => i += 1,
        }
    }
    if last < n {
        out.push_str(&input[last..]);
    }
    collapse_newlines(out)
}

/// 标签剥离。`out_len` 写回 UTF-8 输出字节数（可能为 0）；失败返回 null。
///
/// # Safety
/// `ptr`/`len` 描述一段可读 UTF-8 字节；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_markup_text(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() && len != 0 {
        return std::ptr::null_mut();
    }
    let input = if len == 0 {
        &[][..]
    } else {
        slice::from_raw_parts(ptr, len)
    };
    let text = match std::str::from_utf8(input) {
        Ok(t) => t,
        Err(_) => return std::ptr::null_mut(),
    };
    let out = strip_markup_impl(text);
    let n = out.len();
    // 空输出也要返回非空指针（out_len=0），让宿主区分「成功但为空」与「失败回落」。
    let cap = if n == 0 { 1 } else { n };
    let dst = crate::han_alloc(cap);
    if dst.is_null() {
        return std::ptr::null_mut();
    }
    if n > 0 {
        std::ptr::copy_nonoverlapping(out.as_ptr(), dst, n);
    }
    *out_len = n;
    dst
}