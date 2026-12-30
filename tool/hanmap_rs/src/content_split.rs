//! 人人书库正文切段（与 Dart `RenrenApi.splitContent` 逐字对齐）+ C ABI。
//!
//! 为什么值得单独搬到 Rust：人人书库每章正文都走这一条管道，长章节
//! （2K–4K 字）上要跑两遍全局正则替换（水印、网址）+ 逐行空白清理。
//! Dart 侧 `String.replaceAll`/`split`/`trim` 全靠临时 String 堆出来，
//! 每章几十上百个小对象；Rust 侧一次扫描、复用预编译正则，只分配最终段落。
//!
//! 语义对照（均按 Dart VM / ECMAScript 口径）：
//!   · `raw.trim().isEmpty` → Dart String.trim 空白集（含 U+0085、U+FEFF）；
//!   · `\r\n`→`\n` 再 `\r`→`\n`（`\r\r\n` 两遍后是两行，顺序不能反）；
//!   · `_kWatermark`：`[\w.\-]{0,32}小说网更新`，Dart 的 `\w` 是 ASCII；
//!   · `_kSiteUrl`：`(?:https?://|www\.)\S{2,40}` 忽略大小写；Dart 非 unicode
//!     正则按 UTF-16 码元计数，`\S` 是 ECMAScript 空白补集（含 U+FEFF、
//!     不含 U+0085）——因此网址长度用 UTF-16 码元手数，不能直接
//!     `[^\s]{2,40}`（Rust 的 `\s` 与 Rust 字符计数都不同）；
//!   · 每行 `\u00a0`→空格、`\u3000`→**删除**、Dart trim、丢空行。

use regex::Regex;
use std::sync::OnceLock;

/// Dart `String.trim()` 认定的空白（Unicode White_Space + U+FEFF，含 U+0085）。
#[inline]
fn is_dart_trim_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

/// ECMAScript(= Dart 非 unicode 正则) `\s` 的空白集。
///
/// 与 String.trim 的差别：正则在 UTF-16 码元上判断，**不含 U+0085**。
/// 与 htmltext.rs 的 WS 口径一致。
#[inline]
fn is_regex_space(c: char) -> bool {
    matches!(
        c as u32,
        0x09..=0x0D | 0x20 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F
            | 0x3000 | 0xFEFF
    )
}

/// 等价 Dart `String.trim()`：剥掉首尾 [is_dart_trim_space]。
fn dart_trim(s: &str) -> &str {
    let mut start: Option<usize> = None;
    let mut end = 0usize;
    for (i, c) in s.char_indices() {
        if is_dart_trim_space(c) {
            continue;
        }
        if start.is_none() {
            start = Some(i);
        }
        end = i + c.len_utf8();
    }
    match start {
        Some(a) => &s[a..end],
        None => "",
    }
}

/// 盗版站水印。Dart `\w` 是 ASCII（`[A-Za-z0-9_]`），不能直接写 Rust `\w`
/// （Unicode 词字符会把中文也吃进前缀）。
fn watermark_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"[0-9A-Za-z_.\-]{0,32}小说网更新").expect("水印正则"))
}

/// 网址前缀（忽略大小写）。后续字符数需按 Dart 的 UTF-16 `\S{2,40}` 口径手数，
/// 所以这里只锚前缀，由 [remove_site_urls] 决定消费到哪里。
fn site_prefix_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(?i:https?://|www\.)").expect("网址前缀正则"))
}

/// 等价 Dart `replaceAll(_kSiteUrl, '')`，按 ECMAScript 非 unicode 正则的
/// UTF-16 码元语义精确消费 2–40 个非空白码元（含代理对按 2 个算）。
fn remove_site_urls(text: &str) -> String {
    let re = site_prefix_re();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0usize; // 已原样拷进 out 的字节位置
    let mut search = 0usize; // 下一次找前缀的字节位置
    while let Some(m) = re.find_at(text, search) {
        let start = m.start();
        let after = m.end();
        let mut units = 0usize;
        let mut end = after;
        for (i, c) in text[after..].char_indices() {
            if is_regex_space(c) {
                break;
            }
            let u = c.len_utf16();
            if units + u > 40 {
                break;
            }
            units += u;
            end = after + i + c.len_utf8();
        }
        if units >= 2 {
            out.push_str(&text[copied..start]);
            copied = end;
            search = end;
        } else {
            // 前缀后不足 2 个非空白码元：整条不匹配，像 Dart 引擎一样从下一个
            // 字符位置继续找（"wwww." 里第二个 w 起的 "www." 仍然算候选）。
            search = start + text[start..].chars().next().map_or(1, |c| c.len_utf8());
        }
    }
    out.push_str(&text[copied..]);
    out
}

/// 与 Dart `RenrenApi.splitContent` 同语义：返回非空、已 trim 的段落列表。
pub fn split_content(raw: &str) -> Vec<String> {
    if dart_trim(raw).is_empty() {
        return Vec::new();
    }
    let text = raw.replace("\r\n", "\n").replace('\r', "\n");
    let text = watermark_re().replace_all(&text, "");
    let text = remove_site_urls(&text);
    let mut out: Vec<String> = Vec::new();
    for line in text.split('\n') {
        let s = line.replace('\u{00a0}', " ").replace('\u{3000}', "");
        let s = dart_trim(&s);
        if !s.is_empty() {
            out.push(s.to_owned());
        }
    }
    out
}

/// 分配输出缓冲：`len==0` 也返回**非空**指针（空结果 ≠ 失败）。
fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// C ABI：段落切分。输入是一段 UTF-8 正文；输出是各段以 `\n` 连接的 UTF-8。
///
/// 返回 `null` = 输入非法/无法保证与 Dart 一致（宿主走 Dart 兜底）；
/// 返回非空指针 + `*out_len == 0` = 确实没有正文（宿主返回空列表并
/// `han_free(ptr, 1)`）；否则宿主读 `out_len` 字节并 `han_free(ptr, out_len)`。
///
/// # Safety
/// `(ptr,len)` 必须描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_split_content(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let text = match std::str::from_utf8(bytes) {
        Ok(t) => t,
        Err(_) => return std::ptr::null_mut(),
    };
    let lines = split_content(text);
    let mut joined = lines.join("\n");
    let out = alloc_out(joined.len());
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if !joined.is_empty() {
        unsafe {
            std::ptr::copy_nonoverlapping(joined.as_ptr(), out, joined.len());
        }
    }
    *out_len = joined.len();
    // 提前释放 String 的堆（joined 只在上面拷贝用）
    joined.clear();
    joined.shrink_to_fit();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_cr_cr_lf_and_trims() {
        let raw = "第一段。\r\r\n\u{3000}　　第二段\u{00a0}尾巴 \r\n\r\n第三段";
        let got = split_content(raw);
        assert_eq!(
            got,
            vec!["第一段。", "第二段 尾巴", "第三段"],
            "CR 两遍语义、全角空格删除、NBSP 转空格、trim"
        );
    }

    #[test]
    fn empty_and_whitespace() {
        assert!(split_content("").is_empty());
        assert!(split_content(" \u{3000}\u{00a0}\u{feff}\r\n ").is_empty());
    }

    #[test]
    fn watermark_keeps_chinese_punctuation() {
        let got = split_content("朝下落去。16kbook小说网更新\r\r\n下一句");
        assert_eq!(got, vec!["朝下落去。", "下一句"]);
        // 前缀限定 ASCII 词字符/点/横线：句号前的中文不能被吞
        let got2 = split_content("朝下落去。abc小说网更新");
        assert_eq!(got2, vec!["朝下落去。"]);
    }

    #[test]
    fn site_url_case_and_length() {
        // 网址删掉后两侧原有空格保留、同一行内不重新分词，与 Dart replaceAll 一致。
        let got = split_content("看 https://Example.COM/a?b=1 和 WWW.test.cn/x 完");
        assert_eq!(got, vec!["看  和  完"]);

        // 前缀后只有 1 个非空白：不匹配
        let got = split_content("www.a 后面");
        assert_eq!(got, vec!["www.a 后面"]);

        // 按 UTF-16 码元数：21 个 emoji = 42 码元，只吃前 40 码元（20 个），剩 1 个
        let url = format!("www.{}Z", "😀".repeat(21));
        let got = split_content(&url);
        assert_eq!(got, vec![format!("😀Z")]);

        // Dart String.trim 含 U+0085，但正则 \s 不含（0085 算 URL 非空白字符）
        let got = split_content("www.a\u{0085}b");
        // Dart 非 Unicode 模式的 \S 不把 U+0085 当空白，整个 token 落在被删除的 URL 内。
        assert!(got.is_empty());
    }
}
