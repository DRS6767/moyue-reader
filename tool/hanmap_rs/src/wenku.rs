//! 轻小说文库（wenku8）章节正文解析的 Rust 实现。
//!
//! 与 Dart `WenkuParser.parseChapter` 逐行等价：
//!   1. `<div id="title">…</div>`（dotAll）取标题并 `clean`（去标签→反转义→折叠空白→trim）；
//!   2. 用字符串定位 `<div id="content">` 到 `<div id="footlink"`（找不到终点就取到末尾）；
//!   3. 先剔除 `ul#contentdp` 水印，再把每个 `<img ...>` 换成哨兵行并收集规范化后的图片地址
//!      （`data:` 内联图与空地址丢弃；`http://` 升 `https://`、协议相对补 `https:`、站内相对补图床域名）；
//!   4. `<br>` / `</p>` 转换行、去全部标签、实体反转义（顺序与 Dart 的 `_entities` 完全一致，
//!      最后再解数字实体）、全角空格 → 两个半角空格；
//!   5. 哨兵 → `image://img:<序号>`，逐行 trim 后压缩 3+ 连续换行、trim，再收图片行两侧空行、trim。
//!
//! 空白口径沿用 `go_clean.rs`：正则 `\s` 按 ECMAScript 集合（`is_js_space`，不含 U+0085），
//! Dart `String.trim()` 按 `is_dart_space`（含 U+0085 / U+FEFF）。`<br>` 匹配改为
//! 大小写不敏感（修复 `<BR>` 被当普通标签吃掉、不换行的 bug）。
//!
//! 导出 `han_wenku_chapter(html_ptr, html_len, out_len)`：UTF-8 进、UTF-8 NUL 分隔字段出：
//! `title`, `text`, `image_count`, `image_0`, ...；失败（非法 UTF-8 / 输出含 NUL / 分配失败）
//! 返回 null，调用方整条回落 Dart 实现。

use std::slice;
use std::sync::OnceLock;

use regex::{Captures, Regex};

#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

#[inline]
fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F
            | 0x3000 | 0xFEFF
    )
}

/// ECMAScript `\s` 字符类（用于 regex crate 代替 `\s`）。
const JS_WS: &str = r"[\t\n\x0B\x0C\r \x{00A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]";

fn re_cell(slot: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    slot.get_or_init(|| Regex::new(pattern).expect("wenku regex"))
}

fn re_title() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r#"(?s)<div id="title">(.*?)</div>"#)
}

fn re_watermark() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r#"(?s)<ul[^>]*id="contentdp"[^>]*>.*?</ul>"#)
}

fn re_img() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(
        &RE,
        r#"(?i)<img(?-u:\b)[^>]*?(?-u:\b)(?:data-)?src[\t\n\x0B\x0C\r \x{00A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]*=[\t\n\x0B\x0C\r \x{00A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]*(?:"([^"]*)"|'([^']*)')[^>]*>"#,
    )
}

fn re_br() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, &format!(r"(?i)<br{JS_WS}*/?>"))
}

fn re_p_end() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r"(?i)</p>")
}

fn re_any_tag() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r"<[^>]+>")
}

fn re_multi_nl() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r"\n{3,}")
}

fn re_image_gap() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(
        &RE,
        r"([ \t]*\n)*[ \t]*(image://img:[0-9]+)[ \t]*(\n[ \t]*)*",
    )
}

fn re_num_entity() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    re_cell(&RE, r"&#([0-9]+);")
}

fn skip_js_ws(s: &str, mut pos: usize) -> usize {
    while pos < s.len() {
        let Some(ch) = s[pos..].chars().next() else {
            break;
        };
        if is_js_space(ch) {
            pos += ch.len_utf8();
        } else {
            break;
        }
    }
    pos
}

fn trim_end_js_ws(s: &str, start: usize, mut end: usize) -> usize {
    while end > start {
        let Some(ch) = s[..end].chars().next_back() else {
            break;
        };
        if is_js_space(ch) {
            end -= ch.len_utf8();
        } else {
            break;
        }
    }
    end
}

/// 手工复刻 `<a[^>]+href="([^"]+)"[^>]*>([^<]+?)</a>`（dotAll）：
/// 返回 `(href, text)`。逐条对齐贪婪/回溯语义，避免每章 3 次 Regex 调用开销。
fn first_toc_link(content: &str) -> Option<(&str, &str)> {
    let mut search = 0usize;
    while let Some(rel) = content[search..].find("<a") {
        let a = search + rel;
        let Some(gt_rel) = content[a + 2..].find('>') else {
            break;
        };
        let gt = a + 2 + gt_rel;
        let tag_area = &content[a + 2..gt];
        // `[^>]+` 至少吃 1 个字符，再匹配 `href="`；贪婪失败时向左回溯。
        let mut limit = tag_area.len();
        while limit > 0 {
            let Some(h_rel) = tag_area[..limit].rfind("href=\"") else {
                break;
            };
            limit = h_rel;
            if h_rel == 0 {
                continue;
            }
            let h = a + 2 + h_rel + 6;
            let Some(q_rel) = content[h..].find('"') else {
                continue;
            };
            if q_rel == 0 {
                continue; // `([^"]+)` 至少一个字符
            }
            let q = h + q_rel;
            let Some(gt2_rel) = content[q + 1..].find('>') else {
                continue;
            };
            let text_start = q + 1 + gt2_rel + 1;
            let Some(lt_rel) = content[text_start..].find('<') else {
                continue;
            };
            let lt = text_start + lt_rel;
            if lt > text_start && content[lt..].starts_with("</a>") {
                return Some((&content[h..q], &content[text_start..lt]));
            }
        }
        search = a + 2;
    }
    None
}

fn chapter_id_from_href(href: &str) -> Option<i64> {
    let stem = href.strip_suffix(".htm")?;
    let bytes = stem.as_bytes();
    let mut start = bytes.len();
    while start > 0 && bytes[start - 1].is_ascii_digit() {
        start -= 1;
    }
    if start == bytes.len() {
        return None;
    }
    stem[start..].parse::<i64>().ok()
}

fn trim_dart(s: &str) -> &str {
    s.trim_matches(is_dart_space)
}

/// 与 `WenkuParser.unescape` 同序：先短实体（`&amp;` 最后），再解 `&#digits;`。
///
/// 数字实体只在合法 Unicode 标量值（0..=0x10FFFF 且非代理区）时解码；
/// 非法/越界/代理项保留原实体文本（Dart 侧同步修复 `String.fromCharCode`
/// 对越界值抛 RangeError、对代理项产出孤立代理的 bug）。
fn unescape(s: &str) -> String {
    let mut out = s.to_string();
    for (k, v) in [
        ("&nbsp;", " "),
        ("&lt;", "<"),
        ("&gt;", ">"),
        ("&quot;", "\""),
        ("&#39;", "'"),
        ("&apos;", "'"),
        ("&amp;", "&"),
    ] {
        if out.contains(k) {
            out = out.replace(k, v);
        }
    }
    if out.contains("&#") {
        out = re_num_entity()
            .replace_all(&out, |caps: &Captures| {
                let raw = caps.get(1).map(|m| m.as_str()).unwrap_or("");
                match raw.parse::<u32>() {
                    Ok(code) => match char::from_u32(code) {
                        Some(ch) => ch.to_string(),
                        None => caps.get(0).map(|m| m.as_str()).unwrap_or("").to_string(),
                    },
                    Err(_) => caps.get(0).map(|m| m.as_str()).unwrap_or("").to_string(),
                }
            })
            .into_owned();
    }
    out
}

fn strip_tags(s: &str) -> String {
    re_any_tag().replace_all(s, "").into_owned()
}

/// `clean`：去标签 → 反转义 → ECMAScript `\s+` 折叠成单空格 → Dart trim。
pub fn clean(s: &str) -> String {
    let stripped = strip_tags(s);
    let un = unescape(&stripped);
    let trimmed = trim_dart(&un);
    let mut out = String::with_capacity(trimmed.len());
    let mut in_space = false;
    for ch in trimmed.chars() {
        if is_js_space(ch) {
            if !in_space {
                out.push(' ');
                in_space = true;
            }
        } else {
            out.push(ch);
            in_space = false;
        }
    }
    out
}

/// `WenkuRules.normalizeImage`（imageBase = https://img.wenku8.com）。
fn normalize_image(raw: &str) -> String {
    let u = trim_dart(raw);
    if u.is_empty() {
        return String::new();
    }
    if let Some(rest) = u.strip_prefix("//") {
        return format!("https://{rest}");
    }
    if u.starts_with('/') {
        return format!("https://img.wenku8.com{u}");
    }
    if u.contains(':') {
        if let Some(rest) = u.strip_prefix("http://") {
            return format!("https://{rest}");
        }
        return u.to_string();
    }
    format!("https://img.wenku8.com/{u}")
}

pub struct WenkuChapterOut {
    pub title: String,
    pub text: String,
    pub images: Vec<String>,
}

pub fn parse_chapter(html: &str) -> WenkuChapterOut {
    let title = match re_title().captures(html) {
        Some(c) => clean(c.get(1).map(|m| m.as_str()).unwrap_or("")),
        None => String::new(),
    };

    const START_MARKER: &str = "<div id=\"content\">";
    const END_MARKER: &str = "<div id=\"footlink\"";
    let Some(start) = html.find(START_MARKER) else {
        return WenkuChapterOut {
            title,
            text: String::new(),
            images: Vec::new(),
        };
    };
    let body_start = start + START_MARKER.len();
    let raw = match html.find(END_MARKER) {
        Some(foot) if foot > body_start => &html[body_start..foot],
        _ => &html[body_start..],
    };

    let body = re_watermark().replace_all(raw, "");
    let mut images: Vec<String> = Vec::new();
    let body = re_img().replace_all(&body, |caps: &Captures| {
        let src = caps
            .get(1)
            .or_else(|| caps.get(2))
            .map(|m| m.as_str())
            .unwrap_or("");
        let src = normalize_image(src);
        if src.is_empty() || src.starts_with("data:") {
            return String::new();
        }
        let idx = images.len();
        images.push(src);
        format!("\n\u{0002}img{idx}\u{0002}\n")
    });
    let body = re_br().replace_all(&body, "\n");
    let body = re_p_end().replace_all(&body, "\n");
    let body = re_any_tag().replace_all(&body, "");
    let mut text = unescape(&body).replace('\u{3000}', "  ");
    for (idx, _) in images.iter().enumerate() {
        let mark = format!("\u{0002}img{idx}\u{0002}");
        if text.contains(&mark) {
            text = text.replace(&mark, &format!("image://img:{idx}"));
        }
    }
    let trimmed_lines: Vec<&str> = text.split('\n').map(trim_dart).collect();
    let joined = trimmed_lines.join("\n");
    let collapsed = re_multi_nl().replace_all(&joined, "\n\n").into_owned();
    let trimmed = trim_dart(&collapsed).to_string();
    let gapped = re_image_gap()
        .replace_all(&trimmed, |caps: &Captures| {
            let line = caps.get(2).map(|m| m.as_str()).unwrap_or("");
            format!("\n{line}\n")
        })
        .into_owned();
    let final_text = trim_dart(&gapped).to_string();

    WenkuChapterOut {
        title,
        text: final_text,
        images,
    }
}

pub struct WenkuTocChapter {
    pub id: i64,
    pub name: String,
}

pub struct WenkuTocVolume {
    pub name: String,
    pub chapters: Vec<WenkuTocChapter>,
}

fn flush_volume(
    volumes: &mut Vec<WenkuTocVolume>,
    current_volume: &mut String,
    current_chapters: &mut Vec<WenkuTocChapter>,
    has_volume: &mut bool,
) {
    if *has_volume || !current_chapters.is_empty() {
        volumes.push(WenkuTocVolume {
            name: std::mem::take(current_volume),
            chapters: std::mem::take(current_chapters),
        });
        *has_volume = false;
    }
}

/// 与 Dart `WenkuParser.parseToc` 逐行等价：按 `<td class="vcss|ccss">` 顺序
/// 扫卷/章节，章节从 `<a href="…">文字</a>` 取 href 的 `(\d+)\.htm$` 与 `clean(文字)`。
pub fn parse_toc(html: &str) -> Vec<WenkuTocVolume> {
    let mut volumes: Vec<WenkuTocVolume> = Vec::new();
    let mut current_volume = String::new();
    let mut current_chapters: Vec<WenkuTocChapter> = Vec::new();
    let mut has_volume = false;

    // 手工复刻 `<td[^>]*class="(vcss|ccss)"[^>]*>\s*(.*?)\s*</td>`（dotAll）。
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("<td") {
        let td = search + rel;
        let Some(gt_rel) = html[td + 3..].find('>') else {
            break;
        };
        let gt = td + 3 + gt_rel;
        let tag = &html[td + 3..gt];
        // `[^>]*` 贪婪：取标签内最后一个 `class="vcss|ccss"` 出现位置。
        let v_pos = tag.rfind("class=\"vcss\"");
        let c_pos = tag.rfind("class=\"ccss\"");
        let cls = match (v_pos, c_pos) {
            (Some(v), Some(c)) => {
                if v > c {
                    "vcss"
                } else {
                    "ccss"
                }
            }
            (Some(_), None) => "vcss",
            (None, Some(_)) => "ccss",
            (None, None) => {
                search = td + 3;
                continue;
            }
        };
        let content_start = gt + 1;
        let Some(td_close_rel) = html[content_start..].find("</td>") else {
            search = td + 3;
            continue;
        };
        let td_close = content_start + td_close_rel;
        let after_ws = skip_js_ws(html, content_start).min(td_close);
        let content_end = trim_end_js_ws(html, after_ws, td_close);
        let content = &html[after_ws..content_end];
        search = td_close + 5;

        if cls == "vcss" {
            flush_volume(
                &mut volumes,
                &mut current_volume,
                &mut current_chapters,
                &mut has_volume,
            );
            current_volume = clean(content);
            has_volume = true;
            continue;
        }
        let Some((href, raw_name)) = first_toc_link(content) else {
            continue;
        };
        let Some(id) = chapter_id_from_href(href) else {
            continue;
        };
        let name = clean(raw_name);
        if name.is_empty() {
            continue;
        }
        current_chapters.push(WenkuTocChapter { id, name });
    }
    flush_volume(
        &mut volumes,
        &mut current_volume,
        &mut current_chapters,
        &mut has_volume,
    );
    volumes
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

fn push_field(bytes: &mut Vec<u8>, s: &str) -> bool {
    if s.contains('\0') {
        return false;
    }
    bytes.extend_from_slice(s.as_bytes());
    bytes.push(0);
    true
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_chapter(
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
    let out = parse_chapter(html);
    let mut bytes: Vec<u8> = Vec::with_capacity(64 + out.text.len() + out.images.len() * 48);
    if !push_field(&mut bytes, &out.title)
        || !push_field(&mut bytes, &out.text)
        || !push_field(&mut bytes, &out.images.len().to_string())
    {
        return std::ptr::null_mut();
    }
    for img in out.images.iter() {
        if !push_field(&mut bytes, img) {
            return std::ptr::null_mut();
        }
    }
    alloc_out(&bytes, out_len)
}

/// 页面里出现过的 book id（来自 `href=".../novel/{gid}/{bid}/..."`）。
///
/// 与 `WenkuRules.novelLinkInPage` 逐字节同义：
/// `href=['"](?:[^'"]*/)?novel/(\d+)/(\d+)/`，取第 2 组（bid），按首次出现顺序去重。
/// 只要求 `novel/` 前是属性值开头或 `/`；gid/bid 至少一位数字，bid 超出 i64 跳过
/// （同 Dart `int.tryParse` 对超大数字返回 null）。
pub fn book_ids_in(html: &str) -> Vec<i64> {
    let b = html.as_bytes();
    let n = b.len();
    let mut out: Vec<i64> = Vec::new();
    let mut seen: std::collections::HashSet<i64> = std::collections::HashSet::new();
    let mut i = 0usize;
    while i + 6 <= n {
        if b[i] != b'h' || &b[i..i + 5] != b"href=" {
            i += 1;
            continue;
        }
        let mut j = i + 5;
        let q = b[j];
        if q != b'\'' && q != b'"' {
            i += 1;
            continue;
        }
        j += 1;
        let vstart = j;
        while j < n && b[j] != b'\'' && b[j] != b'"' {
            j += 1;
        }
        let val = &b[vstart..j];
        let mut search = 0usize;
        while search + 6 <= val.len() {
            let Some(rel) = val[search..].windows(6).position(|w| w == b"novel/") else {
                break;
            };
            let pos = search + rel;
            search = pos + 1;
            if pos != 0 && val[pos - 1] != b'/' {
                continue;
            }
            let mut p = pos + 6;
            let g0 = p;
            while p < val.len() && val[p].is_ascii_digit() {
                p += 1;
            }
            if p == g0 || p >= val.len() || val[p] != b'/' {
                continue;
            }
            p += 1;
            let b0 = p;
            while p < val.len() && val[p].is_ascii_digit() {
                p += 1;
            }
            if p == b0 || p >= val.len() || val[p] != b'/' {
                continue;
            }
            if let Ok(s) = std::str::from_utf8(&val[b0..p]) {
                if let Ok(id) = s.parse::<i64>() {
                    if seen.insert(id) {
                        out.push(id);
                    }
                }
            }
            break;
        }
        i = j;
    }
    out
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_book_ids(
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
    let ids = book_ids_in(html);
    let mut bytes: Vec<u8> = Vec::with_capacity(ids.len() * 8);
    for id in ids {
        bytes.extend_from_slice(id.to_string().as_bytes());
        bytes.push(0);
    }
    alloc_out(&bytes, out_len)
}

/// 与 Dart `RegExp('<caption>.*?结果.*?</caption>\\s*<tr>(.*?)</table>', dotAll)`
/// 等价：取 `<caption>` 后第一个「结果」到其后第一个 `</caption>`，跳过 JS 空白后接
/// `<tr>`，捕获到第一个 `</table>`。
fn search_scope_slice(html: &str) -> Option<&str> {
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find("<caption>") {
        let cstart = pos + rel;
        let after = cstart + 9;
        let Some(res_rel) = html[after..].find("结果") else {
            pos = cstart + 1;
            continue;
        };
        let res_at = after + res_rel;
        let Some(ce_rel) = html[res_at..].find("</caption>") else {
            pos = cstart + 1;
            continue;
        };
        let mut p = skip_ws_w(html, res_at + ce_rel + 10);
        if html[p..].starts_with("<tr>") {
            p += 4;
            if let Some(t) = html[p..].find("</table>") {
                return Some(&html[p..p + t]);
            }
        }
        pos = cstart + 1;
    }
    None
}

fn skip_ws_w(s: &str, mut p: usize) -> usize {
    while p < s.len() {
        let ch = match s[p..].chars().next() {
            Some(c) => c,
            None => break,
        };
        if !is_js_space(ch) {
            break;
        }
        p += ch.len_utf8();
    }
    p
}

/// `/image/<gid>/<bid>/<num>s.jpg` 的结构校验，返回 bid。
fn image_tail_bid(tail: &str) -> Option<&str> {
    let b = tail.as_bytes();
    let mut i = 0usize;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == 0 || i >= b.len() || b[i] != b'/' {
        return None;
    }
    i += 1;
    let bs = i;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == bs || i >= b.len() || b[i] != b'/' {
        return None;
    }
    let bid = &tail[bs..i];
    i += 1;
    let ns = i;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == ns {
        return None;
    }
    if &tail[i..] != "s.jpg" {
        return None;
    }
    Some(bid)
}

/// `src="([^"]*/image/\d+/(\d+)/\d+s\.jpg)"`：`[^"]*` 可回溯，从右往左找合法
/// `/image/` 起点；返回 (raw, bid)。
fn cover_src_match(raw: &str) -> Option<&str> {
    if !raw.ends_with("s.jpg") {
        return None;
    }
    let mut end = raw.len();
    loop {
        let idx = raw[..end].rfind("/image/")?;
        let tail = &raw[idx + 7..];
        if let Some(bid) = image_tail_bid(tail) {
            return Some(bid);
        }
        if idx == 0 {
            return None;
        }
        end = idx;
    }
}

/// `WenkuRules.linkTitleAttr`：`title=['"]([^'"]*)['"]` 在整段 anchor 里的首个匹配。
fn link_title_attr(whole: &str) -> Option<&str> {
    let b = whole.as_bytes();
    let mut pos = 0usize;
    while let Some(rel) = whole[pos..].find("title=") {
        let i = pos + rel;
        let q = i + 6;
        if q < b.len() && (b[q] == b'\'' || b[q] == b'"') {
            let cs = q + 1;
            let mut ce = cs;
            while ce < b.len() && b[ce] != b'\'' && b[ce] != b'"' {
                ce += 1;
            }
            if ce < b.len() {
                return Some(&whole[cs..ce]);
            }
        }
        pos = i + 1;
    }
    None
}

/// `WenkuRules.imgSrcAttr`：`<img[^>]+src=['"]([^'"]+)['"]` 的首个匹配。
fn img_src_attr(whole: &str) -> Option<&str> {
    let b = whole.as_bytes();
    let mut pos = 0usize;
    while let Some(rel) = whole[pos..].find("<img") {
        let i = pos + rel;
        let tag_start = i + 4;
        let Some(gt_rel) = whole[tag_start..].find('>') else {
            pos = i + 1;
            continue;
        };
        let gt = tag_start + gt_rel;
        let region = &whole[tag_start..gt];
        let rb = region.as_bytes();
        let mut chosen: Option<&str> = None;
        let mut rpos = 0usize;
        while let Some(srel) = region[rpos..].find("src=") {
            let idx = rpos + srel;
            if idx >= 1 {
                let q = idx + 4;
                if q < rb.len() && (rb[q] == b'\'' || rb[q] == b'"') {
                    let cs = tag_start + q + 1;
                    let mut ce = cs;
                    while ce < b.len() && b[ce] != b'\'' && b[ce] != b'"' {
                        ce += 1;
                    }
                    if ce < b.len() && ce > cs {
                        chosen = Some(&whole[cs..ce]);
                    }
                }
            }
            rpos = idx + 1;
        }
        if let Some(s) = chosen {
            return Some(s);
        }
        pos = i + 1;
    }
    None
}

/// 与 `WenkuBookBrief` 对齐：封面可为 null（无封面），非 null 时已 normalizeImage。
pub struct WenkuBookBrief {
    pub id: i64,
    pub name: String,
    pub cover: Option<String>,
}

/// 批 110：`WenkuParser.parseSearchResults`（手写扫描，等价三条正则）。
/// 无 `<caption>…结果…` 表时退化为 `parse_book_list`（与 Dart 一致）。
pub fn parse_search_results(html: &str) -> Vec<WenkuBookBrief> {
    let Some(scope) = search_scope_slice(html) else {
        return parse_book_list(html);
    };
    let mut covers: std::collections::HashMap<i64, String> = std::collections::HashMap::new();
    let sb = scope.as_bytes();
    // 封面前置索引：`src="…/image/{gid}/{bookId}/{bookId}s.jpg"`
    let mut pos = 0usize;
    while let Some(rel) = scope[pos..].find("src=\"") {
        let i = pos + rel;
        let a = i + 5;
        let Some(q_rel) = scope[a..].find('"') else {
            pos = i + 1;
            continue;
        };
        if q_rel == 0 {
            pos = i + 1;
            continue;
        }
        let raw = &scope[a..a + q_rel];
        if let Some(bid) = cover_src_match(raw) {
            if let Ok(id) = bid.parse::<i64>() {
                covers.insert(id, normalize_image(raw));
            }
            pos = a + q_rel + 1;
        } else {
            pos = i + 1;
        }
    }

    let mut out: Vec<WenkuBookBrief> = Vec::new();
    let mut seen: std::collections::HashSet<i64> = std::collections::HashSet::new();
    let mut pos = 0usize;
    while let Some(rel) = scope[pos..].find("href=\"") {
        let i = pos + rel;
        let mut a = i + 6;
        if scope[a..].starts_with("/book/") {
            a += 6;
        } else if scope[a..].starts_with("book/") {
            a += 5;
        } else {
            pos = i + 1;
            continue;
        }
        let ds = a;
        let mut de = ds;
        while de < sb.len() && sb[de].is_ascii_digit() {
            de += 1;
        }
        if de == ds || de + 5 > scope.len() || &scope[de..de + 5] != ".htm\"" {
            pos = i + 1;
            continue;
        }
        let after_htm = de + 5;
        let Some(gt_rel) = scope[after_htm..].find('>') else {
            pos = i + 1;
            continue;
        };
        let ns = after_htm + gt_rel + 1;
        let Some(lt_rel) = scope[ns..].find('<') else {
            pos = i + 1;
            continue;
        };
        if lt_rel == 0 || !scope[ns + lt_rel..].starts_with("</a>") {
            pos = i + 1;
            continue;
        }
        let name_raw = &scope[ns..ns + lt_rel];
        let end = ns + lt_rel + 4;
        pos = end;
        if let Ok(id) = scope[ds..de].parse::<i64>() {
            let name = clean(name_raw);
            if !name.is_empty() && name != "我要阅读" && seen.insert(id) {
                out.push(WenkuBookBrief {
                    id,
                    name,
                    cover: covers.get(&id).cloned(),
                });
            }
        }
    }
    out
}

/// 批 110：`WenkuParser.parseBookList`（手写扫描，等价四条正则 + 顺序 map）。
pub fn parse_book_list(html: &str) -> Vec<WenkuBookBrief> {
    let b = html.as_bytes();
    let mut out: Vec<WenkuBookBrief> = Vec::new();
    let mut idx: std::collections::HashMap<i64, usize> = std::collections::HashMap::new();
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find("<a") {
        let a_start = pos + rel;
        let attr_start = a_start + 2;
        let Some(gt_rel) = html[attr_start..].find('>') else {
            pos = a_start + 1;
            continue;
        };
        let gt = attr_start + gt_rel;
        let region = &html[attr_start..gt];
        let rb = region.as_bytes();
        // `<a[^>]+href=['"](?:/?)book/(\d+)\.htm['"][^>]*>`：
        // [^>]+ 至少一个字符且贪心，取区域内最靠后的合法 href。
        let mut chosen: Option<(usize, usize)> = None; // (id_s, id_e)
        let mut rpos = 0usize;
        while let Some(hrel) = region[rpos..].find("href=") {
            let hi = rpos + hrel;
            if hi >= 1 {
                let q = hi + 5;
                if q < rb.len() && (rb[q] == b'\'' || rb[q] == b'"') {
                    let mut vs = q + 1;
                    if vs < rb.len() && rb[vs] == b'/' {
                        vs += 1;
                    }
                    if region[vs..].starts_with("book/") {
                        let ds = vs + 5;
                        let mut de = ds;
                        while de < rb.len() && rb[de].is_ascii_digit() {
                            de += 1;
                        }
                        if de > ds
                            && de + 5 <= rb.len()
                            && &region[de..de + 4] == ".htm"
                            && (rb[de + 4] == b'\'' || rb[de + 4] == b'"')
                        {
                            chosen = Some((attr_start + ds, attr_start + de));
                        }
                    }
                }
            }
            rpos = hi + 1;
        }
        let Some((id_s, id_e)) = chosen else {
            pos = a_start + 1;
            continue;
        };
        let name_start = gt + 1;
        let Some(close_rel) = html[name_start..].find("</a>") else {
            pos = a_start + 1;
            continue;
        };
        let name_end = name_start + close_rel;
        let end = name_end + 4;
        let whole = &html[a_start..end];
        let id_raw = &html[id_s..id_e];
        let _ = b;
        let name_raw = &html[name_start..name_end];
        pos = end;
        let Ok(id) = id_raw.parse::<i64>() else {
            continue;
        };
        let name = match link_title_attr(whole) {
            Some(t) => clean(t),
            None => clean(name_raw),
        };
        if name.is_empty() {
            continue;
        }
        let cover = img_src_attr(whole).map(normalize_image);
        if let Some(&i) = idx.get(&id) {
            if out[i].cover.is_none() && cover.is_some() {
                out[i].name = name;
                out[i].cover = cover;
            }
        } else {
            idx.insert(id, out.len());
            out.push(WenkuBookBrief { id, name, cover });
        }
    }
    out
}

fn push_u32_wenku(buf: &mut Vec<u8>, v: usize) {
    buf.extend_from_slice(&(v as u32).to_le_bytes());
}

fn push_str_wenku(buf: &mut Vec<u8>, s: &str) {
    push_u32_wenku(buf, s.len());
    buf.extend_from_slice(s.as_bytes());
}

fn books_to_bytes(items: &[WenkuBookBrief]) -> Vec<u8> {
    let mut buf: Vec<u8> = Vec::with_capacity(8 + items.len() * 32);
    push_u32_wenku(&mut buf, items.len());
    for b in items {
        push_str_wenku(&mut buf, &b.id.to_string());
        push_str_wenku(&mut buf, &b.name);
        match &b.cover {
            Some(c) => {
                buf.push(1);
                push_str_wenku(&mut buf, c);
            }
            None => buf.push(0),
        }
    }
    buf
}

unsafe fn wenku_books_ffi(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
    f: fn(&str) -> Vec<WenkuBookBrief>,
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
    let items = f(html);
    let bytes = books_to_bytes(&items);
    alloc_out(&bytes, out_len)
}

/// C ABI：轻小说文库搜索结果页解析。输出二进制（小端）：
/// `u32 count` + count×(`u32 id_len`+id + `u32 name_len`+name +
/// `u8 has_cover` + has_cover 时 `u32 cover_len`+cover)。
/// 失败（非法 UTF-8 / 分配失败）返回 null，Dart 回落原实现。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    wenku_books_ffi(html_ptr, html_len, out_len, parse_search_results)
}

/// 批 115：`WenkuParser.parseShelf` 的一条在线书架记录。
pub struct WenkuShelfItem {
    pub aid: i64,
    pub bid: i64,
    pub name: String,
    pub latest: Option<String>,
    pub latest_cid: Option<String>,
}

/// 手写复刻 `shelfLink` 的 `<a[^>]+href="([^"]*readbookcase\.php[^"]*)"[^>]*>([^<]+?)</a>`
/// （dotAll）。`[^>]+` 贪婪：优先尝试标签内最靠后的合法 `href="`；引号内值
/// 可跨 `>`（`[^"]*` 不排除 `>`），随后 `[^>]*>` 取该引号后的首个 `>`。
fn next_shelf_link(html: &str, from: usize) -> Option<(usize, &str, &str)> {
    let b = html.as_bytes();
    let mut search = from;
    while let Some(rel) = html[search..].find("<a") {
        let a = search + rel;
        let attr_start = a + 2;
        let Some(gt_rel) = html[attr_start..].find('>') else {
            return None;
        };
        let gt = attr_start + gt_rel;
        let region = &html[attr_start..gt];
        // `[^>]+` 至少吃 1 个字符后接 href="，所以 href 起点相对 region ≥ 1。
        let mut limit = region.len();
        while limit > 0 {
            let Some(h_rel) = region[..limit].rfind("href=\"") else {
                break;
            };
            limit = h_rel;
            if h_rel == 0 {
                continue;
            }
            let quote = attr_start + h_rel + 5;
            let vstart = quote + 1;
            let Some(q_rel) = html[vstart..].find('"') else {
                continue;
            };
            let vend = vstart + q_rel;
            let val = &html[vstart..vend];
            if !val.contains("readbookcase.php") {
                continue;
            }
            let Some(gt2_rel) = html[vend + 1..].find('>') else {
                continue;
            };
            let text_start = vend + 1 + gt2_rel + 1;
            let Some(lt_rel) = html[text_start..].find('<') else {
                continue;
            };
            let lt = text_start + lt_rel;
            if lt > text_start && html[lt..].starts_with("</a>") {
                return Some((lt + 4, val, &html[text_start..lt]));
            }
        }
        search = a + 1;
    }
    None
}

fn is_dart_trim_space(c: char) -> bool {
    matches!(
        c as u32,
        0x09..=0x0D
            | 0x20
            | 0x85
            | 0xA0
            | 0x1680
            | 0x2000..=0x200A
            | 0x2028
            | 0x2029
            | 0x202F
            | 0x205F
            | 0x3000
            | 0xFEFF
    )
}

/// 精确复刻 Dart VM `int.tryParse`（默认 radix）：先 trim Unicode 空白，
/// 可选正负号，支持 `0x`/`0X` 十六进制（<= 0xFFFFFFFFFFFFFFFF 按 64 位补码
/// 解释，负数下限到 -2^63），十进制溢出/非法字符返回 None。
fn parse_dart_i64(s: &str) -> Option<i64> {
    let t = s.trim_matches(is_dart_trim_space);
    if t.is_empty() {
        return None;
    }
    let (neg, body) = if let Some(r) = t.strip_prefix('-') {
        (true, r)
    } else if let Some(r) = t.strip_prefix('+') {
        (false, r)
    } else {
        (false, t)
    };
    if body.is_empty() {
        return None;
    }
    let bb = body.as_bytes();
    if bb.len() >= 2 && bb[0] == b'0' && (bb[1] == b'x' || bb[1] == b'X') {
        let digits = &body[2..];
        if digits.is_empty() {
            return None;
        }
        let mut v: u64 = 0;
        for b in digits.bytes() {
            let d = match b {
                b'0'..=b'9' => (b - b'0') as u64,
                b'a'..=b'f' => (b - b'a' + 10) as u64,
                b'A'..=b'F' => (b - b'A' + 10) as u64,
                _ => return None,
            };
            v = v.checked_mul(16)?.checked_add(d)?;
        }
        if neg {
            if v > 0x8000_0000_0000_0000 {
                return None;
            }
            Some((v as i64).wrapping_neg())
        } else {
            Some(v as i64)
        }
    } else {
        t.parse::<i64>().ok()
    }
}

/// 与 Dart `WenkuParser.parseShelf` 逐行等价：
/// 提取 `readbookcase.php?...` 链接，`unescape(href)` 后按 `?` 取 query、按 `&`
/// 拆参数（仅 `=` 下标 > 0 的段，后出现的同名参数覆盖），`clean(text)`
/// （去标签→反转义→折叠 JS 空白→Dart trim）；同一 `bid` 原文合并书名与最新章节，
/// 保留首次出现顺序，最后过滤空条目并用最新章节名兜底空书名。
pub fn parse_shelf(html: &str) -> Vec<WenkuShelfItem> {
    let mut items: Vec<WenkuShelfItem> = Vec::new();
    let mut index: std::collections::HashMap<String, usize> = std::collections::HashMap::new();
    let mut pos = 0usize;
    while let Some((next_pos, href_raw, text_raw)) = next_shelf_link(html, pos) {
        pos = next_pos;
        let href = unescape(href_raw);
        let text = clean(text_raw);
        let qs = match href.find('?') {
            Some(i) => &href[i + 1..],
            None => "",
        };
        let mut params: std::collections::HashMap<&str, &str> =
            std::collections::HashMap::new();
        for kv in qs.split('&') {
            if let Some(i) = kv.find('=') {
                if i == 0 {
                    continue;
                }
                params.insert(&kv[..i], &kv[i + 1..]);
            }
        }
        let Some(&bid_raw) = params.get("bid") else {
            continue;
        };
        let aid = params
            .get("aid")
            .and_then(|s| parse_dart_i64(s))
            .unwrap_or(0);
        let bid = parse_dart_i64(bid_raw).unwrap_or(0);
        let has_cid = params.contains_key("cid");
        let cid = params.get("cid").map(|s| s.to_string());
        if let Some(&idx) = index.get(bid_raw) {
            if has_cid && items[idx].latest.is_none() {
                items[idx].latest = Some(text);
                items[idx].latest_cid = cid;
            } else if !has_cid && items[idx].name.is_empty() {
                items[idx].name = text;
            }
        } else {
            index.insert(bid_raw.to_string(), items.len());
            let (name, latest) = if has_cid {
                (String::new(), Some(text))
            } else {
                (text, None)
            };
            items.push(WenkuShelfItem {
                aid,
                bid,
                name,
                latest,
                latest_cid: if has_cid { cid } else { None },
            });
        }
    }
    let mut out: Vec<WenkuShelfItem> = Vec::with_capacity(items.len());
    for mut e in items {
        if e.name.is_empty() && e.latest.is_none() {
            continue;
        }
        if e.name.is_empty() {
            e.name = e.latest.clone().unwrap_or_default();
        }
        out.push(e);
    }
    out
}

/// 批 115：`WenkuParser.parseBookInfo` 的完整结果（id 由 Dart 侧持有）。
#[derive(Default)]
pub struct WenkuBookInfo {
    pub name: String,
    pub author: String,
    pub category: String,
    pub status: String,
    pub last_update: String,
    pub word_count: String,
    pub intro: String,
    pub cover: Option<String>,
    pub group_id: Option<i64>,
    pub tags: Vec<String>,
}

const BOOK_INFO_LABELS: [(&str, &str); 5] = [
    ("文库分类", "category"),
    ("小说作者", "author"),
    ("文章状态", "status"),
    ("最后更新", "lastUpdate"),
    ("全文长度", "wordCount"),
];

fn find_page_title(html: &str) -> Option<&str> {
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("<title>") {
        let start = search + rel + 7;
        if let Some(end_rel) = html[start..].find("</title>") {
            return Some(&html[start..start + end_rel]);
        }
        search += rel + 1;
    }
    None
}

fn table_rows(html: &str) -> Vec<&str> {
    let mut out: Vec<&str> = Vec::new();
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("<tr>") {
        let start = search + rel + 4;
        let Some(end_rel) = html[start..].find("</tr>") else {
            break;
        };
        let end = start + end_rel;
        out.push(&html[start..end]);
        search = end + 5;
    }
    out
}

fn table_cells<'a>(row: &'a str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut search = 0usize;
    while let Some(rel) = row[search..].find("<td") {
        let tag_start = search + rel + 3;
        let Some(gt_rel) = row[tag_start..].find('>') else {
            break;
        };
        let content_start = tag_start + gt_rel + 1;
        let Some(end_rel) = row[content_start..].find("</td>") else {
            break;
        };
        let end = content_start + end_rel;
        out.push(clean(&row[content_start..end]));
        search = end + 5;
    }
    out
}

fn find_book_desc(html: &str) -> Option<&str> {
    const MARKER: &str = "<span class=\"hottext\">内容简介：</span>";
    let mut search = 0usize;
    while let Some(rel) = html[search..].find(MARKER) {
        let after = search + rel + MARKER.len();
        let Some(br_rel) = html[after..].find("<br") else {
            search = after;
            continue;
        };
        let br = after + br_rel;
        let Some(gt_rel) = html[br + 3..].find('>') else {
            search = after;
            continue;
        };
        let after_br = br + 3 + gt_rel + 1;
        let Some(span_rel) = html[after_br..].find("<span") else {
            search = after;
            continue;
        };
        let span = after_br + span_rel;
        let Some(sgt_rel) = html[span + 5..].find('>') else {
            search = after;
            continue;
        };
        let content_start = span + 5 + sgt_rel + 1;
        let Some(end_rel) = html[content_start..].find("</span>") else {
            search = after;
            continue;
        };
        return Some(&html[content_start..content_start + end_rel]);
    }
    None
}

/// 手工切分 `(?i)<br\s*/?>|</p>`（ECMAScript `\s`）。
fn split_desc(raw: &str) -> Vec<&str> {
    let b = raw.as_bytes();
    let n = b.len();
    let mut out: Vec<&str> = Vec::new();
    let mut seg = 0usize;
    let mut i = 0usize;
    while i < n {
        if b[i] == b'<' {
            if i + 3 <= n
                && b[i + 1].eq_ignore_ascii_case(&b'b')
                && b[i + 2].eq_ignore_ascii_case(&b'r')
            {
                let mut p = i + 3;
                while p < n {
                    let Some(ch) = raw[p..].chars().next() else {
                        break;
                    };
                    if is_js_space(ch) {
                        p += ch.len_utf8();
                    } else {
                        break;
                    }
                }
                let mut q = p;
                if q < n && b[q] == b'/' {
                    q += 1;
                }
                if q < n && b[q] == b'>' {
                    out.push(&raw[seg..i]);
                    seg = q + 1;
                    i = seg;
                    continue;
                }
            }
            if i + 4 <= n
                && b[i + 1] == b'/'
                && b[i + 2].eq_ignore_ascii_case(&b'p')
                && b[i + 3] == b'>'
            {
                out.push(&raw[seg..i]);
                seg = i + 4;
                i = seg;
                continue;
            }
        }
        i += 1;
    }
    out.push(&raw[seg..]);
    out
}

fn find_book_cover(html: &str) -> Option<&str> {
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("<img") {
        let img = search + rel;
        let tag_start = img + 4;
        let Some(gt_rel) = html[tag_start..].find('>') else {
            break;
        };
        let gt = tag_start + gt_rel;
        let region = &html[tag_start..gt];
        let mut limit = region.len();
        while limit > 0 {
            let Some(s_rel) = region[..limit].rfind("src=\"") else {
                break;
            };
            limit = s_rel;
            if s_rel == 0 {
                continue;
            }
            let vstart = tag_start + s_rel + 5;
            let Some(q_rel) = html[vstart..].find('"') else {
                continue;
            };
            let val = &html[vstart..vstart + q_rel];
            if val.len() > 5 && val.ends_with("s.jpg") {
                return Some(val);
            }
        }
        search = img + 1;
    }
    None
}

fn find_tags_term(rest: &str) -> Option<usize> {
    let b = rest.as_bytes();
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            if rest[i..].starts_with("</b>")
                || rest[i..].starts_with("<br")
                || rest[i..].starts_with("</span>")
            {
                return Some(i);
            }
            if rest[i..].starts_with("<b") {
                if let Some(ch) = rest[i + 2..].chars().next() {
                    if is_js_space(ch) {
                        return Some(i);
                    }
                }
            }
        }
        i += 1;
    }
    None
}

fn find_book_tags(html: &str) -> Option<&str> {
    const MARKER: &str = "作品Tags：";
    let mut search = 0usize;
    while let Some(rel) = html[search..].find(MARKER) {
        let after = search + rel + MARKER.len();
        let p0 = skip_ws_w(html, after);
        if html[p0..].starts_with("</b>") {
            let p1 = skip_ws_w(html, p0 + 4);
            if let Some(t) = find_tags_term(&html[p1..]) {
                return Some(&html[p1..p1 + t]);
            }
        }
        if let Some(t) = find_tags_term(&html[p0..]) {
            return Some(&html[p0..p0 + t]);
        }
        search = after;
    }
    None
}

/// `href=['"](?:[^'"]*/)?novel/([0-9]+)/{book_id}/(?:index\.htm|[0-9]+\.htm)`
/// 的首个匹配的 gid 原文（`[^'"]*` 贪婪：从右往左尝试合法 `/novel/` 候选）。
fn find_group_id_raw<'a>(html: &'a str, book_id: i64) -> Option<&'a str> {
    let id_str = book_id.to_string();
    let idb = id_str.as_bytes();
    let b = html.as_bytes();
    let n = b.len();
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("href=") {
        let h = search + rel;
        let qpos = h + 5;
        if qpos >= n || (b[qpos] != b'\'' && b[qpos] != b'"') {
            search = h + 1;
            continue;
        }
        let vstart = qpos + 1;
        let mut vend = vstart;
        while vend < n && b[vend] != b'\'' && b[vend] != b'"' {
            vend += 1;
        }
        let val = &html[vstart..vend];
        let mut cands: Vec<usize> = Vec::new();
        let mut cs = 0usize;
        while let Some(r) = val[cs..].find("novel/") {
            let c = cs + r;
            if c == 0 || val.as_bytes()[c - 1] == b'/' {
                cands.push(c);
            }
            cs = c + 1;
        }
        for &c in cands.iter().rev() {
            let mut p = vstart + c + 6;
            let gs = p;
            while p < n && b[p].is_ascii_digit() {
                p += 1;
            }
            if p == gs || p >= n || b[p] != b'/' {
                continue;
            }
            let gid = &html[gs..p];
            p += 1;
            if p + idb.len() > n || &b[p..p + idb.len()] != idb {
                continue;
            }
            p += idb.len();
            if p >= n || b[p] != b'/' {
                continue;
            }
            p += 1;
            if html[p..].starts_with("index.htm") {
                return Some(gid);
            }
            let ds = p;
            while p < n && b[p].is_ascii_digit() {
                p += 1;
            }
            if p > ds && html[p..].starts_with(".htm") {
                return Some(gid);
            }
        }
        search = h + 1;
    }
    None
}

fn assign_book_field(info: &mut WenkuBookInfo, key: &str, val: &str) {
    if val.is_empty() {
        return;
    }
    match key {
        "category" if info.category.is_empty() => info.category = val.to_string(),
        "author" if info.author.is_empty() => info.author = val.to_string(),
        "status" if info.status.is_empty() => info.status = val.to_string(),
        "lastUpdate" if info.last_update.is_empty() => info.last_update = val.to_string(),
        "wordCount" if info.word_count.is_empty() => info.word_count = val.to_string(),
        _ => {}
    }
}

pub fn parse_book_info(html: &str, book_id: i64) -> WenkuBookInfo {
    let mut info = WenkuBookInfo::default();

    if let Some(raw) = find_page_title(html) {
        let cleaned = clean(raw);
        if let Some(first) = cleaned.split(" - ").next() {
            info.name = trim_dart(first).to_string();
        }
    }

    for row in table_rows(html) {
        let cells = table_cells(row);
        for (i, text) in cells.iter().enumerate() {
            if text.is_empty() {
                continue;
            }
            for (label, key) in BOOK_INFO_LABELS {
                let Some(rest) = text.strip_prefix(label) else {
                    continue;
                };
                let inline: String = if let Some(pos) = text.find('：') {
                    trim_dart(&text[pos + '：'.len_utf8()..]).to_string()
                } else {
                    trim_dart(rest).to_string()
                };
                if !inline.is_empty() {
                    assign_book_field(&mut info, key, &inline);
                } else if i + 1 < cells.len() {
                    assign_book_field(&mut info, key, &cells[i + 1]);
                }
            }
        }
    }

    if let Some(raw) = find_book_desc(html) {
        let mut paras: Vec<String> = Vec::new();
        for p in split_desc(raw) {
            let cleaned = clean(p);
            if !cleaned.is_empty() {
                paras.push(cleaned);
            }
        }
        info.intro = paras.join("\n");
    }

    if let Some(raw) = find_book_cover(html) {
        info.cover = Some(normalize_image(raw));
    }

    if let Some(raw) = find_book_tags(html) {
        let replaced = re_any_tag().replace_all(raw, " ");
        for tok in replaced.split(is_js_space) {
            let v = trim_dart(tok);
            if !v.is_empty() {
                info.tags.push(v.to_string());
            }
        }
    }

    if let Some(gid_raw) = find_group_id_raw(html, book_id) {
        info.group_id = parse_dart_i64(gid_raw);
    }

    info
}

fn push_i64_wenku(buf: &mut Vec<u8>, v: i64) {
    buf.extend_from_slice(&v.to_le_bytes());
}

fn wenku_shelf_to_bytes(items: &[WenkuShelfItem]) -> Vec<u8> {
    let mut buf: Vec<u8> = Vec::with_capacity(8 + items.len() * 48);
    push_u32_wenku(&mut buf, items.len());
    for it in items {
        push_i64_wenku(&mut buf, it.aid);
        push_i64_wenku(&mut buf, it.bid);
        push_str_wenku(&mut buf, &it.name);
        match &it.latest {
            Some(s) => {
                buf.push(1);
                push_str_wenku(&mut buf, s);
            }
            None => buf.push(0),
        }
        match &it.latest_cid {
            Some(s) => {
                buf.push(1);
                push_str_wenku(&mut buf, s);
            }
            None => buf.push(0),
        }
    }
    buf
}

fn wenku_book_info_to_bytes(info: &WenkuBookInfo) -> Vec<u8> {
    let mut buf: Vec<u8> = Vec::with_capacity(256);
    for s in [
        &info.name,
        &info.author,
        &info.category,
        &info.status,
        &info.last_update,
        &info.word_count,
        &info.intro,
    ] {
        push_str_wenku(&mut buf, s);
    }
    match &info.cover {
        Some(c) => {
            buf.push(1);
            push_str_wenku(&mut buf, c);
        }
        None => buf.push(0),
    }
    match info.group_id {
        Some(g) => {
            buf.push(1);
            push_i64_wenku(&mut buf, g);
        }
        None => buf.push(0),
    }
    push_u32_wenku(&mut buf, info.tags.len());
    for t in &info.tags {
        push_str_wenku(&mut buf, t);
    }
    buf
}

/// C ABI：轻小说文库在线书架页解析。输出二进制（小端）：
/// `u32 count` + count×(`i64 aid` + `i64 bid` + `str name` +
/// `u8 has_latest`[+`str latest`] + `u8 has_latest_cid`[+`str latest_cid`])，
/// 其中 `str = u32 字节长度 + UTF-8`。非法 UTF-8/分配失败返回 null。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_shelf(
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
    let bytes = wenku_shelf_to_bytes(&parse_shelf(html));
    alloc_out(&bytes, out_len)
}

/// C ABI：轻小说文库详情页解析。输出二进制（小端）：
/// `str name` + `str author` + `str category` + `str status` + `str lastUpdate` +
/// `str wordCount` + `str intro` + `u8 has_cover`[+`str cover`] +
/// `u8 has_group_id`[+`i64 groupId`] + `u32 tag_count` + tag_count×`str tag`。
/// 非法 UTF-8/分配失败返回 null。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_book_info(
    html_ptr: *const u8,
    html_len: usize,
    book_id: i64,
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
    let bytes = wenku_book_info_to_bytes(&parse_book_info(html, book_id));
    alloc_out(&bytes, out_len)
}

/// C ABI：轻小说文库通用书籍列表解析（与 `han_wenku_search` 同编码）。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_book_list(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    wenku_books_ffi(html_ptr, html_len, out_len, parse_book_list)
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku_toc(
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
    let volumes = parse_toc(html);
    let mut bytes: Vec<u8> = Vec::with_capacity(64 + volumes.len() * 32);
    if !push_field(&mut bytes, &volumes.len().to_string()) {
        return std::ptr::null_mut();
    }
    for v in volumes.iter() {
        if !push_field(&mut bytes, &v.name)
            || !push_field(&mut bytes, &v.chapters.len().to_string())
        {
            return std::ptr::null_mut();
        }
        for c in v.chapters.iter() {
            if !push_field(&mut bytes, &c.id.to_string()) || !push_field(&mut bytes, &c.name) {
                return std::ptr::null_mut();
            }
        }
    }
    alloc_out(&bytes, out_len)
}
