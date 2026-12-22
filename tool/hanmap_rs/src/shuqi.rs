//! 书旗小说（www.shuqi.com）目录页解析原生化。
//!
//! Dart 侧 `lib/assistant/search/shuqi_client.dart::_parseToc` 对整页 HTML 跑
//! `href="/reader\?bid=<id>&amp;cid=(\d+)"[^>]*>(.*?)</a>`（dotAll + 懒匹配），
//! 再逐章做去标签 / 实体解码 / 空白折叠。实测真站目录页 815KB、1655 章，
//! Dart 版约 30~36ms/次（主 isolate 卡顿）；本模块按字节扫描等价实现，
//! 输出 `u32 count` + count×(`u32 cid_len` + UTF-8 cid + `u32 name_len` + UTF-8 name)。
//!
//! 遇到无法无损表示的输入（非法 UTF-8、数字实体落在代理区/超出 Unicode）
//! 返回 null，由 Dart 回落原实现。

use crate::rule::is_dart_space;
use crate::toc_classify::dart_trim;

/// Dart RegExp `\s`（ECMAScript 空白，不含 U+0085，含 U+FEFF）。
fn is_js_space(c: char) -> bool {
    is_dart_space(c) && c != '\u{85}'
}

/// 去标签：等价 `String.replaceAll(RegExp(r'<[^>]+>'), '')`。
fn strip_tags(s: &str) -> String {
    let b = s.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(b.len());
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            let mut j = i + 1;
            while j < b.len() && b[j] != b'>' {
                j += 1;
            }
            if j < b.len() && j > i + 1 {
                i = j + 1;
                continue;
            }
            out.push(b'<');
            i += 1;
            continue;
        }
        out.push(b[i]);
        i += 1;
    }
    // 只删过完整的 ASCII 片段，剩余字节仍是合法 UTF-8。
    String::from_utf8(out).unwrap_or_default()
}

/// 解实体：等价 `_text` 里 6 个具名实体 `replaceAll` + `&#(\d+);` 映射。
/// 数字实体可能生成孤立代理/越界字符，Dart 侧能表示而 Rust `char` 不行，返回 None。
fn decode_entities(s: &str) -> Option<String> {
    if !s.contains('&') {
        return Some(s.to_string());
    }
    let mut t = s.replace("&amp;", "&");
    t = t.replace("&lt;", "<");
    t = t.replace("&gt;", ">");
    t = t.replace("&quot;", "\"");
    t = t.replace("&#39;", "'");
    t = t.replace("&nbsp;", " ");
    if !t.contains("&#") {
        return Some(t);
    }
    let b = t.as_bytes();
    let mut out = String::with_capacity(t.len());
    let mut i = 0usize;
    let mut seg_start = 0usize;
    while i + 1 < b.len() {
        if b[i] == b'&' && b[i + 1] == b'#' {
            // 读 1+ 位 ASCII 数字后必须紧跟 ';'
            let mut j = i + 2;
            let mut code: Option<u64> = Some(0);
            while j < b.len() && b[j].is_ascii_digit() {
                let d = (b[j] - b'0') as u64;
                code = match code {
                    Some(v) => v.checked_mul(10).and_then(|v| v.checked_add(d)),
                    None => None,
                };
                j += 1;
            }
            if j > i + 2 && j < b.len() && b[j] == b';' {
                out.push_str(&t[seg_start..i]);
                // int.tryParse 溢出 -> null -> 32；Dart String.fromCharCode 对
                // 代理区/越界值不抛异常但 Rust 无法表示 -> 整体回落 Dart。
                let cp = match code {
                    Some(v) if v <= 0x10FFFF => v as u32,
                    _ => 32,
                };
                if cp >= 0xD800 && cp <= 0xDFFF {
                    return None;
                }
                match char::from_u32(cp) {
                    Some(c) => out.push(c),
                    None => return None,
                }
                i = j + 1;
                seg_start = i;
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&t[seg_start..]);
    Some(out)
}

/// `_text`：去标签 + 解实体 + `\s+`→单空格 + Dart `trim()`。
fn clean_text(raw: &str) -> Option<String> {
    let stripped = strip_tags(raw);
    let decoded = decode_entities(&stripped)?;
    let mut out = String::with_capacity(decoded.len());
    let mut pending_space = false;
    for c in decoded.chars() {
        if is_js_space(c) {
            if !out.is_empty() {
                pending_space = true;
            }
        } else {
            if pending_space {
                out.push(' ');
                pending_space = false;
            }
            out.push(c);
        }
    }
    // Dart 末尾 `.trim()` 按 Unicode White_Space（含 U+0085 / U+FEFF）裁首尾，
    // 与上面 `\s+` 折叠（JS 空白，不含 U+0085）集合不同，需再裁一次。
    Some(out.trim_matches(is_dart_space).to_string())
}

/// 解析目录页。返回 None 仅在 `clean_text` 遇到无法无损表示的实体时。
pub fn parse_toc(html: &str, id: &str) -> Option<Vec<(String, String)>> {
    let mut out: Vec<(String, String)> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    if id.is_empty() {
        return Some(out);
    }
    let hb = html.as_bytes();
    let prefix = b"href=\"/reader?bid=";
    let idb = id.as_bytes();
    let mid = b"&amp;cid=";
    // 从 pos 起找下一个候选：返回 (start, cid_end_after_digits, quote_end, gt_pos, anchor_start, anchor_end)
    let mut pos = 0usize;
    while pos < hb.len() {
        // 找字面量前缀
        let Some(rel) = html[pos..].find("href=\"/reader?bid=") else {
            break;
        };
        let start = pos + rel;
        let mut p = start + prefix.len();
        // 匹配 id 字面量（RegExp.escape(id) 的转义对常见 id 即字面量语义）
        if p + idb.len() > hb.len() || &hb[p..p + idb.len()] != idb {
            pos = start + 1;
            continue;
        }
        p += idb.len();
        if p + mid.len() > hb.len() || &hb[p..p + mid.len()] != mid {
            pos = start + 1;
            continue;
        }
        p += mid.len();
        // (\d+)
        let digits_start = p;
        while p < hb.len() && hb[p].is_ascii_digit() {
            p += 1;
        }
        if p == digits_start || p >= hb.len() || hb[p] != b'"' {
            pos = start + 1;
            continue;
        }
        let cid = html[digits_start..p].to_string();
        p += 1; // 跳过 '"'
        // [^>]*>
        while p < hb.len() && hb[p] != b'>' {
            p += 1;
        }
        if p >= hb.len() {
            // 本候选的 [^>]* 到文件尾没有 '>'，正则从这个起点匹配失败，试下一个起点
            pos = start + 1;
            continue;
        }
        p += 1; // 跳过 '>'
        // (.*?)</a>：到下一个 "</a>"，允许捕获内容为空
        let Some(a_rel) = html[p..].find("</a>") else {
            pos = start + 1;
            continue;
        };
        let anchor_start = p;
        let anchor_end = p + a_rel;
        let after = anchor_end + 4; // "</a>" 长度
        // 正文：本次匹配结束，下一次搜索从 </a> 之后开始（allMatches 非重叠）
        pos = after;
        let Some(name) = clean_text(&html[anchor_start..anchor_end]) else {
            return None;
        };
        if name.is_empty() {
            continue;
        }
        if !seen.insert(cid.clone()) {
            continue;
        }
        out.push((cid, name));
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// 批 110：搜索页 / 详情页解析原生化
//
// 逐个对齐 `shuqi_client.dart` 里的静态正则（dotAll、贪婪/懒匹配回溯语义）。
// 顺手修复 Dart 旧实现的 2 个清洗 bug（Dart 回落路径同步修）：
//  1) 搜索页 author/kind/intro 与详情页 name/author/heat 之前只 `_first` 不
//     `_text`，高亮标签 `<em>`、实体或换行会原样进 UI；现在统一 `_text`；
//  2) 搜索页之前先 `seen.add(id)` 再判空书名，同 id 首条空名会把后续有效卡
//     片吞掉；现在书名非空后才占用去重名额。
// ---------------------------------------------------------------------------


fn abs_url(raw: &str) -> String {
    let u = dart_trim(raw);
    if u.is_empty() {
        return String::new();
    }
    if u.starts_with("//") {
        return format!("https:{u}");
    }
    if u.starts_with("http") {
        return u.to_string();
    }
    if u.starts_with('/') {
        return format!("https://www.shuqi.com{u}");
    }
    u.to_string()
}

fn strip_author(cleaned: &str) -> String {
    let p = skip_ws_at(cleaned, 0);
    if cleaned[p..].starts_with("作者") {
        let a = p + "作者".len();
        let colon = if cleaned[a..].starts_with(':') {
            1
        } else if cleaned[a..].starts_with('：') {
            '：'.len_utf8()
        } else {
            0
        };
        if colon > 0 {
            let r = skip_ws_at(cleaned, a + colon);
            return dart_trim(&cleaned[r..]).to_string();
        }
    }
    dart_trim(cleaned).to_string()
}

/// `_text(intro).replaceAll(_kExpandTailRe, '').trim()`：已 collapse 过的文本
/// 只需检查结尾「展开 / 收起」并裁掉再 dart_trim。
fn strip_expand_tail(cleaned: &str) -> String {
    let cut = cleaned
        .strip_suffix("展开")
        .or_else(|| cleaned.strip_suffix("收起"));
    match cut {
        Some(v) => dart_trim(v).to_string(),
        None => cleaned.to_string(),
    }
}

fn skip_ws_at(s: &str, mut p: usize) -> usize {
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

/// 对应 Dart `RegExp('<open>(.*?)<close>', dotAll: true).firstMatch(...)`：
/// 找不到成对标签返回空串；某个起点没有闭合标签时继续尝试后面的 open。
fn capture_between<'a>(s: &'a str, open: &str, close: &str) -> &'a str {
    let mut pos = 0usize;
    while let Some(rel) = s[pos..].find(open) {
        let a = pos + rel + open.len();
        if let Some(j) = s[a..].find(close) {
            return &s[a..a + j];
        }
        pos = pos + rel + 1;
    }
    ""
}

/// 对应 `<a[^>]*>(.*?)</a>` 在 s 里的首个捕获。
fn _unused_first_anchor_capture<'a>(s: &'a str) -> &'a str {
    let mut pos = 0usize;
    while let Some(rel) = s[pos..].find("<a") {
        let i = pos + rel;
        let Some(gt_rel) = s[i + 2..].find('>') else {
            return "";
        };
        let a = i + 2 + gt_rel + 1;
        if let Some(c) = s[a..].find("</a>") {
            return &s[a..a + c];
        }
        pos = i + 1;
    }
    ""
}

fn all_li_captures<'a>(s: &'a str) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut pos = 0usize;
    while let Some(rel) = s[pos..].find("<li>") {
        let a = pos + rel + 4;
        if let Some(j) = s[a..].find("</li>") {
            out.push(&s[a..a + j]);
            pos = a + j + 5;
        } else {
            pos = pos + rel + 1;
        }
    }
    out
}

fn all_anchor_captures<'a>(s: &'a str) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut pos = 0usize;
    while let Some(rel) = s[pos..].find("<a") {
        let i = pos + rel;
        let Some(gt_rel) = s[i + 2..].find('>') else {
            pos = i + 1;
            continue;
        };
        let a = i + 2 + gt_rel + 1;
        if let Some(c) = s[a..].find("</a>") {
            out.push(&s[a..a + c]);
            pos = a + c + 4;
        } else {
            pos = i + 1;
        }
    }
    out
}

fn search_author_capture(rest: &str) -> &str {
    let marker = "class=\"book-autor\"";
    let mut pos = 0usize;
    while let Some(rel) = rest[pos..].find(marker) {
        let i = pos + rel;
        let Some(gt) = rest[i + marker.len()..].find('>') else {
            return "";
        };
        let p = skip_ws_at(rest, i + marker.len() + gt + 1);
        if rest[p..].starts_with("<a") {
            let Some(gt2) = rest[p + 2..].find('>') else {
                pos = i + 1;
                continue;
            };
            let a = p + 2 + gt2 + 1;
            if let Some(c) = rest[a..].find("</a>") {
                return &rest[a..a + c];
            }
        }
        pos = i + 1;
    }
    ""
}

fn heat_capture(html: &str) -> &str {
    let marker = "热度：";
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find(marker) {
        let a = pos + rel + marker.len();
        if let Some(lt) = html[a..].find('<') {
            if lt > 0 {
                return &html[a..a + lt];
            }
        }
        pos = pos + rel + 1;
    }
    ""
}

fn first_date(s: &str) -> Option<&str> {
    let b = s.as_bytes();
    if b.len() < 10 {
        return None;
    }
    let digit = |v: u8| v.is_ascii_digit();
    for i in 0..=b.len() - 10 {
        if digit(b[i])
            && digit(b[i + 1])
            && digit(b[i + 2])
            && digit(b[i + 3])
            && b[i + 4] == b'-'
            && digit(b[i + 5])
            && digit(b[i + 6])
            && b[i + 7] == b'-'
            && digit(b[i + 8])
            && digit(b[i + 9])
        {
            return Some(&s[i..i + 10]);
        }
    }
    None
}

fn parse_search_id(path: &str) -> String {
    // path 形如 `/book/123.html`
    path.strip_prefix("/book/")
        .and_then(|r| r.strip_suffix(".html"))
        .unwrap_or("")
        .to_string()
}

struct RawSearchCard<'a> {
    id: String,
    cover: &'a str,
    name: &'a str,
    author: &'a str,
    kind: &'a str,
    intro: &'a str,
}

/// 从 `html[start..]` 的 `<li>` 起按 `search_card_re` 的顺序匹配一张卡片。
/// 返回 `(captures, end)`；end 为 `</li>` 之后的位置（正则匹配结束处）。
fn parse_one_search_card<'a>(
    html: &'a str,
    start: usize,
) -> Option<(RawSearchCard<'a>, usize)> {
    let b = html.as_bytes();
    let _ = b;
    if !html[start..].starts_with("<li>") {
        return None;
    }
    let mut p = skip_ws_at(html, start + 4);
    let cover_a = "<a class=\"book-cover\"";
    if !html[p..].starts_with(cover_a) {
        return None;
    }
    p += cover_a.len();
    // `[^>]*href="(/book/[0-9]+\.html)"`：贪心的 [^>]* 取最靠后的合法 href。
    let gt = p + html[p..].find('>')?;
    let region = &html[p..gt];
    let mut path: Option<&str> = None;
    let mut rpos = 0usize;
    while let Some(rel) = region[rpos..].find("href=\"") {
        let i = rpos + rel;
        let after = &region[i + 6..];
        if let Some(rest) = after.strip_prefix("/book/") {
            let digits = rest.bytes().take_while(|c| c.is_ascii_digit()).count();
            if digits > 0 && rest[digits..].starts_with(".html\"") {
                path = Some(&after[..6 + digits + 5]);
            }
        }
        rpos = i + 1;
    }
    let path = path?;
    let id = parse_search_id(path);
    p = gt + 1;
    p = skip_ws_at(html, p);
    let img_open = "<img src=\"";
    if !html[p..].starts_with(img_open) {
        return None;
    }
    let ia = p + img_open.len();
    let iq = html[ia..].find('"')?;
    if iq == 0 {
        return None;
    }
    let cover = &html[ia..ia + iq];
    p = ia + iq + 1;
    let gt2 = p + html[p..].find('>')?;
    p = gt2 + 1;
    p = skip_ws_at(html, p);
    if !html[p..].starts_with("</a>") {
        return None;
    }
    p += 4;
    p = skip_ws_at(html, p);
    let ell = "<a class=\"ellipsis\"";
    if !html[p..].starts_with(ell) {
        return None;
    }
    p += ell.len();
    let href_rel = html[p..].find("href=\"")?;
    let href_at = p + href_rel;
    // `[^>]*href` 之前不能跨过 `>`。
    if html[p..href_at].contains('>') {
        return None;
    }
    let qa = href_at + 6;
    let qend = qa + html[qa..].find('"')?;
    let gt3 = qend + 1 + html[qend + 1..].find('>')?;
    p = gt3 + 1;
    let name_end = p + html[p..].find("</a>")?;
    let name = &html[p..name_end];
    p = name_end + 4;
    let li_end = p + html[p..].find("</li>")?;
    let rest = &html[p..li_end];
    let end = li_end + 5;
    Some((
        RawSearchCard {
            id,
            cover,
            name,
            author: search_author_capture(rest),
            kind: capture_between(rest, "<div class=\"category\">", "</div>"),
            intro: capture_between(rest, "<p class=\"book-newc\">", "</p>"),
        },
        end,
    ))
}

pub struct ShuqiSearchItem {
    pub id: String,
    pub cover: String,
    pub name: String,
    pub author: String,
    pub kind: String,
    pub intro: String,
}

pub fn parse_search(html: &str) -> Option<Vec<ShuqiSearchItem>> {
    let mut out: Vec<ShuqiSearchItem> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find("<li>") {
        let start = pos + rel;
        let Some((card, end)) = parse_one_search_card(html, start) else {
            pos = start + 1;
            continue;
        };
        pos = end;
        let name = clean_text(card.name)?;
        if name.is_empty() {
            continue;
        }
        let id = card.id;
        if !seen.insert(id.clone()) {
            continue;
        }
        let cover = abs_url(card.cover);
        let author = strip_author(&clean_text(card.author)?);
        let kind = clean_text(card.kind)?;
        let intro = clean_text(card.intro)?;
        out.push(ShuqiSearchItem {
            id,
            cover,
            name,
            author,
            kind,
            intro,
        });
    }
    Some(out)
}

pub struct ShuqiDetailItem {
    pub name: String,
    pub cover: String,
    pub author: String,
    pub intro: String,
    pub kind: String,
    pub status: String,
    pub word_count: String,
    pub heat: String,
    pub tags: String,
    pub update_time: String,
}

fn detail_cover_capture(html: &str) -> &str {
    let marker = "<img src=\"";
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find(marker) {
        let i = pos + rel;
        let a = i + marker.len();
        if let Some(q) = html[a..].find('"') {
            if q > 0 && html[a + q + 1..].starts_with(" class=\"cover\"") {
                return &html[a..a + q];
            }
        }
        pos = i + 1;
    }
    ""
}

fn detail_author_capture(html: &str) -> &str {
    let marker = "class=\"bauthor\">";
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find(marker) {
        let i = pos + rel;
        let mut apos = i + marker.len();
        while let Some(arel) = html[apos..].find("<a") {
            let ai = apos + arel;
            let Some(gt) = html[ai + 2..].find('>') else {
                break;
            };
            let a = ai + 2 + gt + 1;
            if let Some(c) = html[a..].find("</a>") {
                return &html[a..a + c];
            }
            apos = ai + 1;
        }
        pos = i + 1;
    }
    ""
}

fn detail_show_desc_capture(html: &str) -> &str {
    let marker = "class=\"show js-showDesc\"";
    let dt = "data-text=\"";
    let mut pos = 0usize;
    while let Some(rel) = html[pos..].find(marker) {
        let i = pos + rel;
        let Some(gt) = html[i + marker.len()..].find('>') else {
            return "";
        };
        let region = &html[i + marker.len()..i + marker.len() + gt];
        if let Some(d) = region.find(dt) {
            let a = i + marker.len() + d + dt.len();
            if let Some(q) = html[a..].find('"') {
                return &html[a..a + q];
            }
        }
        pos = i + 1;
    }
    ""
}

/// 外层 None = 无法无损表示（Dart 回落）；Some(None) = 页面没有书名（返回 null）；
/// Some(Some(item)) = 正常结果。
pub fn parse_detail(html: &str) -> Option<Option<ShuqiDetailItem>> {
    let name = clean_text(capture_between(html, "<span class=\"bname\">", "</span>"))?;
    if name.is_empty() {
        return Some(None);
    }
    let cover = abs_url(detail_cover_capture(html));
    let author = strip_author(&clean_text(detail_author_capture(html))?);
    let mut intro_raw = detail_show_desc_capture(html);
    if dart_trim(intro_raw).is_empty() {
        intro_raw = capture_between(html, "<span class=\"js-descContent\">", "</span>");
    }
    if dart_trim(intro_raw).is_empty() {
        intro_raw = capture_between(html, "<p class=\"bookDesc\">", "</p>");
    }
    let intro_clean = clean_text(intro_raw)?;
    let intro = strip_expand_tail(&intro_clean);

    let tags_block = capture_between(html, "class=\"tags clear\">", "</div>");
    let mut tag_vec: Vec<String> = Vec::new();
    for raw in all_anchor_captures(tags_block) {
        if tag_vec.len() >= 8 {
            break;
        }
        let t = clean_text(raw)?;
        if t.is_empty() {
            continue;
        }
        tag_vec.push(t);
    }
    let tags = tag_vec.join(",");

    let meta_block = capture_between(html, "class=\"lastchapter clear\">", "</div>");
    let mut lis: Vec<String> = Vec::new();
    for raw in all_li_captures(meta_block) {
        let t = clean_text(raw)?;
        if !t.is_empty() {
            lis.push(t);
        }
    }
    let mut kind = String::new();
    let mut word_count = String::new();
    let mut status = String::new();
    let mut update_time = String::new();
    for s in lis {
        if s.contains("万字") {
            word_count = s;
        } else if s == "完结" || s.contains("完结") {
            status = "完结".to_string();
        } else if s == "连载中" || s.contains("连载") {
            status = "连载中".to_string();
        } else if let Some(m) = first_date(&s) {
            update_time = m.to_string();
        } else if kind.is_empty() {
            kind = s;
        }
    }

    let heat = clean_text(heat_capture(html))?;
    Some(Some(ShuqiDetailItem {
        name,
        cover,
        author,
        intro,
        kind,
        status,
        word_count,
        heat,
        tags,
        update_time,
    }))
}

fn push_u32_out(buf: &mut Vec<u8>, v: usize) {
    buf.extend_from_slice(&(v as u32).to_le_bytes());
}

fn push_str_out(buf: &mut Vec<u8>, s: &str) {
    push_u32_out(buf, s.len());
    buf.extend_from_slice(s.as_bytes());
}

fn emit_out(buf: &[u8], out_len: *mut usize) -> *mut u8 {
    let ptr = alloc_out(buf.len());
    if ptr.is_null() {
        return ptr;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, buf.len());
        *out_len = buf.len();
    }
    ptr
}

/// C ABI：书旗搜索结果页解析。输出 `u32 count` + count × 6 串
/// (id, cover, name, author, kind, intro)。返回 null 表示回落 Dart。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_shuqi_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_len > 0 && html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let html_bytes: &[u8] = if html_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(html_ptr, html_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(items) = parse_search(html) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(8 + items.len() * 64);
    push_u32_out(&mut buf, items.len());
    for it in &items {
        push_str_out(&mut buf, &it.id);
        push_str_out(&mut buf, &it.cover);
        push_str_out(&mut buf, &it.name);
        push_str_out(&mut buf, &it.author);
        push_str_out(&mut buf, &it.kind);
        push_str_out(&mut buf, &it.intro);
    }
    emit_out(&buf, out_len)
}

/// C ABI：书旗详情页解析。输出 `u32 status`（0 = 无书名，1 = 有结果）；
/// status=1 后跟 10 个串：name, cover, author, intro, kind, status,
/// wordCount, heat, tags, updateTime。返回 null 表示回落 Dart。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_shuqi_detail(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_len > 0 && html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let html_bytes: &[u8] = if html_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(html_ptr, html_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(parsed) = parse_detail(html) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(128);
    match parsed {
        None => {
            push_u32_out(&mut buf, 0);
        }
        Some(it) => {
            push_u32_out(&mut buf, 1);
            push_str_out(&mut buf, &it.name);
            push_str_out(&mut buf, &it.cover);
            push_str_out(&mut buf, &it.author);
            push_str_out(&mut buf, &it.intro);
            push_str_out(&mut buf, &it.kind);
            push_str_out(&mut buf, &it.status);
            push_str_out(&mut buf, &it.word_count);
            push_str_out(&mut buf, &it.heat);
            push_str_out(&mut buf, &it.tags);
            push_str_out(&mut buf, &it.update_time);
        }
    }
    emit_out(&buf, out_len)
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

fn push_u32(buf: &mut Vec<u8>, v: usize) {
    buf.extend_from_slice(&(v as u32).to_le_bytes());
}

fn push_str(buf: &mut Vec<u8>, s: &str) {
    push_u32(buf, s.len());
    buf.extend_from_slice(s.as_bytes());
}

/// C ABI：UTF-8 的 html / bid 进，LE 编码的 (cid, name) 列表出；失败返回 null。
///
/// # Safety
/// `(html_ptr,html_len)` 与 `(id_ptr,id_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_shuqi_toc(
    html_ptr: *const u8,
    html_len: usize,
    id_ptr: *const u8,
    id_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if id_len == 0 || id_ptr.is_null() {
        return std::ptr::null_mut();
    }
    if html_len > 0 && html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let html_bytes: &[u8] = if html_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(html_ptr, html_len)
    };
    let id_bytes = std::slice::from_raw_parts(id_ptr, id_len);
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(id) = std::str::from_utf8(id_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(entries) = parse_toc(html, id) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(8 + entries.len() * 16);
    push_u32(&mut buf, entries.len());
    for (cid, name) in &entries {
        push_str(&mut buf, cid);
        push_str(&mut buf, name);
    }
    let out = alloc_out(buf.len());
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, buf.len());
    *out_len = buf.len();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_and_detail_manual() {
        let html = r#"<ul><li><a class="book-cover" href="/book/9.html"><img src="//i/a.jpg"></a><a class="ellipsis" href="/book/9.html"><em>斗</em>破 &amp; 续</a><p class="book-autor"><a>作者：天蚕&nbsp;土豆</a></p><div class="category">玄幻</div><p class="book-newc"> 简介 展开 </p></li></ul>"#;
        let r = parse_search(html).unwrap();
        assert_eq!(r.len(), 1);
        assert_eq!(r[0].id, "9");
        assert_eq!(r[0].cover, "https://i/a.jpg");
        assert_eq!(r[0].name, "斗破 & 续");
        assert_eq!(r[0].author, "天蚕 土豆");
        assert_eq!(r[0].kind, "玄幻");
        assert_eq!(r[0].intro, "简介 展开");

        let detail = r#"<span class="bname"> 斗破 </span><img src="//i/d.jpg" class="cover">class="bauthor"><a>作者：天蚕土豆</a>class="show js-showDesc" data-text=" 简介 展开">class="tags clear"><a>玄幻</a><a>斗气</a></div>class="lastchapter clear"><ul><li>玄幻</li><li>522.50万字</li><li>完结</li><li>更新 2025-06-25</li></ul></div>热度：601.72W</span>"#;
        let d = parse_detail(detail).unwrap().unwrap();
        assert_eq!(d.name, "斗破");
        assert_eq!(d.cover, "https://i/d.jpg");
        assert_eq!(d.author, "天蚕土豆");
        assert_eq!(d.intro, "简介");
        assert_eq!(d.tags, "玄幻,斗气");
        assert_eq!(d.kind, "玄幻");
        assert_eq!(d.word_count, "522.50万字");
        assert_eq!(d.status, "完结");
        assert_eq!(d.update_time, "2025-06-25");
        assert_eq!(d.heat, "601.72W");
    }

    #[test]
    fn basic_toc() {
        let html = r#"<ul>
<li><a href="/reader?bid=53258&amp;cid=11">第1章 <i>开始</i></a></li>
<li><a href="/reader?bid=53258&amp;cid=12" target="_blank">  第2章
  &amp; 继续&nbsp;</a></li>
<li><a href="/reader?bid=53258&amp;cid=11">重复</a></li>
<li><a href="/reader?bid=99999&amp;cid=13">别的书</a></li>
<li><a href="/reader?bid=53258&amp;cid=14">   </a></li>
</ul>"#;
        let got = parse_toc(html, "53258").unwrap();
        assert_eq!(
            got,
            vec![
                ("11".to_string(), "第1章 开始".to_string()),
                ("12".to_string(), "第2章 & 继续".to_string()),
            ]
        );
    }

    #[test]
    fn entity_and_edges() {
        assert_eq!(
            clean_text("<b>&lt;x&gt; &#20013;&#x;&#65;&nbsp;</b>").unwrap(),
            "<x> 中&#x;A"
        );
        // &#x; 不匹配 &#(\d+);，保持原样（后面的 &#65; 仍要解成 A）；
        // U+0085 不是 JS \s（也不会被替换/折叠，但首尾会被 trim 掉）。
        assert_eq!(strip_tags("<> <<> a<b"), "<>  a<b");
        assert_eq!(clean_text(" \u{FEFF}a\u{3000}\u{85}b\t").unwrap(), "a \u{85}b");
        assert_eq!(clean_text(" \u{85}x\u{85} ").unwrap(), "x");
    }
}
