//! QQ 漫画章节数据解码的 Rust 实现（`decodeChapterData` 纯计算部分）。
//!
//! 站点把章节 JSON 做 base64 后，在开头附近插入了若干段垃圾字符，nonce 里的
//! 每个 `数字+字母` 对描述一次 `splice(数字 & 255, 字母个数)` 删除。Dart 原实现
//! 用 `data.split('')` 建整份单字符 List、逐个 `removeRange` 再 `join()`，180KB
//! 章节实测 45~50ms（桌面 JIT）。这里直接在字节缓冲上 `drain`，过滤非法字符、
//! 补 `=` 并手写 base64 解码，只把最终 JSON 文本交回 Dart 做 `jsonDecode`。
//!
//! 语义与 Dart 完全对齐（无法保证等价时返回 `None` 交回 Dart 原实现）：
//! - `data` 必须纯 ASCII（保证 UTF-16 码元下标与字节下标一致），否则回落；
//! - nonce 对按 `\d+[a-zA-Z]+` 顺序收集、倒序执行；数字溢出按 Dart
//!   `int.tryParse` 失败 → `0` 处理；`start/end` 均按当前长度 clamp；
//! - 过滤出 `[A-Za-z0-9+/=]`，去掉尾部所有 `=`，余数与长度模 4 余 1 视为
//!   非法（回落 Dart 抛原 `FormatException`）；补齐后再严格 base64 解码；
//! - 解码结果不是合法 UTF-8 时回落 Dart。
//!
//! 导出 `han_qq_decode(data_ptr, data_len, nonce_ptr, nonce_len, out_len)`。

/// 收集 nonce 中所有 `\d+[a-zA-Z]+` 匹配的字节区间（与 Dart RegExp 非重叠、
/// 从左到右一致）。
fn nonce_pairs(nonce: &[u8]) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < nonce.len() {
        if !nonce[i].is_ascii_digit() {
            i += 1;
            continue;
        }
        let d0 = i;
        while i < nonce.len() && nonce[i].is_ascii_digit() {
            i += 1;
        }
        let l0 = i;
        while i < nonce.len() && nonce[i].is_ascii_alphabetic() {
            i += 1;
        }
        if i > l0 {
            out.push((d0, i));
        }
        // 没有字母时从 d0 起无匹配，regex engine 会从 d0+1 继续；此时 i==l0==d0+数字段长，
        // 直接继续扫描即可（中间的数字段不可能作为新匹配起点产生更早字母）。
    }
    out
}

#[inline]
fn b64_val(b: u8) -> Option<u8> {
    match b {
        b'A'..=b'Z' => Some(b - b'A'),
        b'a'..=b'z' => Some(b - b'a' + 26),
        b'0'..=b'9' => Some(b - b'0' + 52),
        b'+' => Some(62),
        b'/' => Some(63),
        _ => None,
    }
}

/// 与 Dart `decodeChapterData` 的成功路径逐字等价：返回解码出的 JSON 文本；
/// 任何不保证等价/非法情况返回 `None`（调用方回落 Dart 走原异常与重试逻辑）。
pub fn decode_chapter_json(data: &str, nonce: &str) -> Option<String> {
    if data.is_empty() || nonce.is_empty() || !data.is_ascii() {
        return None;
    }
    let mut chars: Vec<u8> = data.as_bytes().to_vec();
    let nb = nonce.as_bytes();
    let pairs = nonce_pairs(nb);
    for &(ps, pe) in pairs.iter().rev() {
        let mut d_end = ps;
        while d_end < pe && nb[d_end].is_ascii_digit() {
            d_end += 1;
        }
        let num = std::str::from_utf8(&nb[ps..d_end]).ok()?;
        let value = num.parse::<i64>().unwrap_or(0);
        let locate = (value & 255) as usize;
        let letters_len = pe - d_end;
        if letters_len == 0 {
            continue;
        }
        let start = locate.min(chars.len());
        let end = (start + letters_len).min(chars.len());
        if start < end {
            chars.drain(start..end);
        }
    }

    // 与 Dart `.replaceAll(RegExp(r'[^A-Za-z0-9+/=]'), '')` 对齐。
    let mut cleaned: Vec<u8> = Vec::with_capacity(chars.len());
    for b in chars {
        if b.is_ascii_alphanumeric() || b == b'+' || b == b'/' || b == b'=' {
            cleaned.push(b);
        }
    }
    // `.replaceAll(RegExp(r'=+$'), '')`
    while cleaned.last() == Some(&b'=') {
        cleaned.pop();
    }
    let rem = cleaned.len() % 4;
    if rem == 1 {
        return None;
    }
    // 严格解码；内部出现 `=`（Dart 会抛 FormatException）也走回落。
    let mut out: Vec<u8> = Vec::with_capacity(cleaned.len() / 4 * 3 + 2);
    let mut i = 0usize;
    while i + 4 <= cleaned.len() {
        let a = b64_val(cleaned[i])?;
        let b = b64_val(cleaned[i + 1])?;
        let c = b64_val(cleaned[i + 2])?;
        let d = b64_val(cleaned[i + 3])?;
        out.push((a << 2) | (b >> 4));
        out.push((b << 4) | (c >> 2));
        out.push((c << 6) | d);
        i += 4;
    }
    match cleaned.len() - i {
        0 => {}
        2 => {
            let a = b64_val(cleaned[i])?;
            let b = b64_val(cleaned[i + 1])?;
            out.push((a << 2) | (b >> 4));
        }
        3 => {
            let a = b64_val(cleaned[i])?;
            let b = b64_val(cleaned[i + 1])?;
            let c = b64_val(cleaned[i + 2])?;
            out.push((a << 2) | (b >> 4));
            out.push((b << 4) | (c >> 2));
        }
        _ => return None,
    }
    String::from_utf8(out).ok()
}

// ---------- 批 108：搜索 / 详情页解析（QQ 漫画 `QqRules` 正则原生化） ----------
//
// Dart 原实现每次整页跑 10+ 条静态 RegExp（详情页 1198 话 136KB 实测约
// 9.2ms/次）。这里按同一组模式做纯字节手工扫描（不经过 regex crate），原生只做
// 「整页扫描 + 取捕获组」，trim / MangaSource.plain / absoluteUrl / 章节名前缀 /
// 兜底「第 N 话」等文本装配仍交回 Dart，保证与回落路径逐字一致。

/// 复刻 Dart `RegExp(r'href=["\']([^"\']*)["\']').firstMatch(tag)`：
/// 在 tag 内找最早的 `name=`，后跟单/双引号，捕获到下一个单/双引号（闭合引号
/// 不要求与开头同型，和正则字符类一致）；缺闭合引号时继续往后找下一个 `name=`。
/// 返回借用的切片，避免每章两次 String 分配（wasm 上 1198 章会多出 ~12ms）。
fn attr_first<'a>(tag: &'a [u8], name: &[u8]) -> Option<&'a str> {
    let n = name.len();
    if n == 0 || tag.len() < n + 2 {
        return None;
    }
    let mut i = 0usize;
    while i + n < tag.len() {
        if &tag[i..i + n] == name && tag[i + n] == b'=' {
            let qpos = i + n + 1;
            if qpos < tag.len() && (tag[qpos] == b'"' || tag[qpos] == b'\'') {
                let mut j = qpos + 1;
                while j < tag.len() && tag[j] != b'"' && tag[j] != b'\'' {
                    j += 1;
                }
                if j < tag.len() {
                    return std::str::from_utf8(&tag[qpos + 1..j]).ok();
                }
            }
        }
        i += 1;
    }
    None
}

/// 复刻 `anchorTag.allMatches(block)` + `attrHref` + `cidInHref` + `attrTitle`。
/// 返回借用切片 `(cid, rawTitle)`，无逐章堆分配。
fn scan_chapters<'a>(block: &'a str) -> Vec<(&'a str, &'a str)> {
    let b = block.as_bytes();
    let mut out: Vec<(&'a str, &'a str)> = Vec::new();
    let mut seen: std::collections::HashSet<&'a str> = std::collections::HashSet::new();
    let mut i = 0usize;
    while i + 2 <= b.len() {
        if b[i] == b'<' && b[i + 1] == b'a' {
            // `<a\b`：a 后必须是非 [A-Za-z0-9_] 或输入结束（ECMAScript 单词边界）。
            let boundary = i + 2 >= b.len()
                || !(b[i + 2].is_ascii_alphanumeric() || b[i + 2] == b'_');
            if boundary {
                let mut gt = i + 2;
                while gt < b.len() && b[gt] != b'>' {
                    gt += 1;
                }
                if gt >= b.len() {
                    break;
                }
                let tag = &b[i..=gt];
                if let Some(href) = attr_first(tag, b"href") {
                    if href.contains("/ComicView/index/id/") {
                        // cidInHref：第一个「/cid/ + ASCII 数字串」
                        let hb = href.as_bytes();
                        let mut pos = 0usize;
                        let mut found: Option<(usize, usize)> = None;
                        while pos + 5 <= hb.len() {
                            if &hb[pos..pos + 5] == b"/cid/" {
                                let start = pos + 5;
                                let mut end = start;
                                while end < hb.len() && hb[end].is_ascii_digit() {
                                    end += 1;
                                }
                                if end > start {
                                    found = Some((start, end));
                                    break;
                                }
                            }
                            pos += 1;
                        }
                        if let Some((s, e)) = found {
                            let cid = &href[s..e];
                            if seen.insert(cid) {
                                let name = attr_first(tag, b"title").unwrap_or("");
                                out.push((cid, name));
                            }
                        }
                    }
                }
                i = gt + 1;
                continue;
            }
        }
        i += 1;
    }
    out
}

// ---------- 批 108 第二版：纯字节手工扫描（不依赖 regex crate） ----------
//
// wasm 上 regex crate 跑 10+ 条带 lazy `.*?` 的模式约 18ms/页，比 Dart 的
// Irregexp 还慢。这里按原正则语义做字节级扫描：这些模式的分隔符全是 ASCII
//（< > " ' = ：），UTF-8 多字节续字节不会误撞；只有 `\s` 需要按 ECMAScript
// 空白集跳过完整 UTF-8 序列。保留原正则的 leftmost、greedy / lazy 语义。

#[inline]
fn find_byte(b: &[u8], needle: u8, from: usize) -> Option<usize> {
    if from >= b.len() {
        return None;
    }
    let mut i = from;
    while i < b.len() {
        if b[i] == needle {
            return Some(i);
        }
        i += 1;
    }
    None
}

#[inline]
fn search_sub(b: &[u8], sub: &[u8], from: usize) -> Option<usize> {
    let n = sub.len();
    if n == 0 {
        return if from <= b.len() { Some(from) } else { None };
    }
    if from >= b.len() || b.len() - from < n {
        return None;
    }
    let first = sub[0];
    let last = b.len() - n;
    let mut i = from;
    while i <= last {
        if b[i] == first && &b[i..i + n] == sub {
            return Some(i);
        }
        i += 1;
    }
    None
}

#[inline]
fn ascii_eq_ignore_case(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut i = 0;
    while i < a.len() {
        if a[i].to_ascii_lowercase() != b[i].to_ascii_lowercase() {
            return false;
        }
        i += 1;
    }
    true
}

/// ECMAScript `\s`（与 JS_WS_CLASS 同集合，不含 U+0085）。
fn skip_js_ws(b: &[u8], mut i: usize) -> usize {
    loop {
        let Some(&c) = b.get(i) else {
            return i;
        };
        match c {
            b'\t' | b'\n' | 0x0B | 0x0C | b'\r' | b' ' => i += 1,
            0xC2 if b.get(i + 1) == Some(&0xA0) => i += 2,
            0xE1 if b.get(i + 1) == Some(&0x9A) && b.get(i + 2) == Some(&0x80) => i += 3,
            0xE2 => {
                let b1 = b.get(i + 1).copied();
                let b2 = b.get(i + 2).copied();
                let hit = match (b1, b2) {
                    (Some(0x80), Some(x)) => (0x80..=0x8A).contains(&x) || x == 0xA8 || x == 0xA9 || x == 0xAF,
                    (Some(0x81), Some(0x9F)) => true,
                    _ => false,
                };
                if hit {
                    i += 3;
                } else {
                    return i;
                }
            }
            0xE3 if b.get(i + 1) == Some(&0x80) && b.get(i + 2) == Some(&0x80) => i += 3,
            0xEF if b.get(i + 1) == Some(&0xBB) && b.get(i + 2) == Some(&0xBF) => i += 3,
            _ => return i,
        }
    }
}

/// `attr=["']([^"']*)["']` 的 `+` 版本（至少 1 个字符）；返回借用切片。
fn attr_first_plus<'a>(tag: &'a [u8], name: &[u8]) -> Option<&'a str> {
    let n = name.len();
    if n == 0 || tag.len() < n + 3 {
        return None;
    }
    let first = name[0];
    let mut i = 0usize;
    while i + n < tag.len() {
        if tag[i] == first && &tag[i..i + n] == name && tag[i + n] == b'=' {
            let qpos = i + n + 1;
            if qpos < tag.len() && (tag[qpos] == b'"' || tag[qpos] == b'\'') {
                let start = qpos + 1;
                let mut j = start;
                while j < tag.len() && tag[j] != b'"' && tag[j] != b'\'' {
                    j += 1;
                }
                if j > start && j < tag.len() {
                    if let Ok(s) = std::str::from_utf8(&tag[start..j]) {
                        return Some(s);
                    }
                }
            }
        }
        i += 1;
    }
    None
}

/// `/<prefix>([0-9]+)/` 左起第一个匹配的数字串；prefix 不含捕获。
fn capture_digits_after<'a>(s: &'a [u8], prefix: &[u8]) -> Option<&'a str> {
    let mut from = 0usize;
    loop {
        let pos = search_sub(s, prefix, from)?;
        let start = pos + prefix.len();
        let mut end = start;
        while end < s.len() && s[end].is_ascii_digit() {
            end += 1;
        }
        if end > start {
            if let Ok(res) = std::str::from_utf8(&s[start..end]) {
                return Some(res);
            }
        }
        from = pos + 1;
    }
}

/// `mod_book_update[^>]*>([^<]+)<`（左起第一个能完整匹配的起点）。
fn capture_update_text<'a>(body: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"mod_book_update";
    let mut from = 0usize;
    loop {
        let Some(pos) = search_sub(body, MARK, from) else {
            return "";
        };
        if let Some(gt) = find_byte(body, b'>', pos + MARK.len()) {
            let start = gt + 1;
            if start < body.len() && body[start] != b'<' {
                if let Some(lt) = find_byte(body, b'<', start) {
                    if lt > start {
                        if let Ok(s) = std::str::from_utf8(&body[start..lt]) {
                            return s;
                        }
                    }
                }
            }
        }
        from = pos + 1;
    }
}

/// 在一个标签内找 `class="<prefix>[^"]*"` 并返回类名闭合引号之后的索引。
/// 对应正则 `class="prefix[^"]*"` 的贪婪前导 `[^>]*`：同一标签里若有多个
/// 候选，原正则会回溯到最右边一个仍能闭合引号的候选。
fn class_attr_end(tag: &[u8], prefix: &[u8]) -> Option<usize> {
    let mut pat = Vec::with_capacity(7 + prefix.len());
    pat.extend_from_slice(b"class=\"");
    pat.extend_from_slice(prefix);
    let mut from = 0usize;
    let mut last: Option<usize> = None;
    while let Some(pos) = search_sub(tag, &pat, from) {
        let qfrom = pos + pat.len();
        if let Some(q) = find_byte(tag, b'"', qfrom) {
            last = Some(q + 1);
        }
        from = pos + 1;
    }
    last
}

pub fn parse_search_raw<'a>(html: &'a str) -> Vec<QqSearchEntry<'a>> {
    let b = html.as_bytes();
    let mut out: Vec<QqSearchEntry<'a>> = Vec::new();
    let mut seen: std::collections::HashSet<&'a str> = std::collections::HashSet::new();
    let mut from = 0usize;
    while let Some(li) = search_sub(b, b"<li>", from) {
        let after_ws = skip_js_ws(b, li + 4);
        if !b[after_ws..].starts_with(b"<a") {
            from = li + 1;
            continue;
        }
        let Some(gt) = find_byte(b, b'>', after_ws + 2) else {
            break;
        };
        let tag = &b[after_ws..=gt];
        let Some(class_end) = class_attr_end(tag, b"mod_book_cover") else {
            from = li + 1;
            continue;
        };
        // `class="...[^"]*"` 之后是 `[^>]*>`：类名闭合引号必须落在 `>` 之前。
        if class_end > tag.len() - 1 {
            from = li + 1;
            continue;
        }
        let body_start = gt + 1;
        let Some(close) = search_sub(b, b"</a>", body_start) else {
            break;
        };
        let body = &b[body_start..close];
        let Some(id) = capture_digits_after(tag, b"/Comic/comicInfo/id/") else {
            from = close + 4;
            continue;
        };
        if id.is_empty() || !seen.insert(id) {
            from = close + 4;
            continue;
        }
        let Ok(tag_str) = std::str::from_utf8(tag) else {
            from = close + 4;
            continue;
        };
        let title = attr_first(tag_str.as_bytes(), b"title").unwrap_or("");
        let cover = attr_first_plus(body, b"data-original").unwrap_or("");
        let latest = capture_update_text(body);
        out.push(QqSearchEntry {
            id,
            title,
            cover,
            latest,
        });
        from = close + 4;
    }
    out
}


/// `<div class="works-cover[^"]*">.*?<img[^>]*src="([^"]+)"`
fn capture_works_cover<'a>(b: &'a [u8]) -> &'a str {
    const DIV: &[u8] = b"<div class=\"works-cover";
    let mut from = 0usize;
    loop {
        let Some(d) = search_sub(b, DIV, from) else {
            return "";
        };
        let Some(q) = find_byte(b, b'"', d + DIV.len()) else {
            return "";
        };
        if b.get(q + 1) == Some(&b'>') {
            let mut img_from = q + 2;
            while let Some(im) = search_sub(b, b"<img", img_from) {
                let Some(gt) = find_byte(b, b'>', im + 4) else {
                    break;
                };
                // `[^>]*` 贪婪：在第一个 `>` 之前取最右边一个可闭合的 `src="..."`。
                let tag = &b[im + 4..gt];
                let mut pfrom = 0usize;
                let mut picked: Option<&'a str> = None;
                while let Some(s) = search_sub(tag, b"src=\"", pfrom) {
                    let start = s + 5;
                    if let Some(end_rel) = find_byte(b, b'"', im + 4 + start) {
                        if end_rel > im + 4 + start {
                            if let Ok(v) = std::str::from_utf8(&b[im + 4 + start..end_rel]) {
                                picked = Some(v);
                            }
                        }
                    }
                    pfrom = s + 1;
                }
                if let Some(v) = picked {
                    return v;
                }
                img_from = im + 1;
            }
        }
        from = d + 1;
    }
}

/// `<h1 class="works-intro-title[^"]*">\s*<strong>([^<]+)</strong>`
fn capture_intro_title<'a>(b: &'a [u8]) -> &'a str {
    const H1: &[u8] = b"<h1 class=\"works-intro-title";
    let mut from = 0usize;
    loop {
        let Some(h) = search_sub(b, H1, from) else {
            return "";
        };
        if let Some(q) = find_byte(b, b'"', h + H1.len()) {
            if b.get(q + 1) == Some(&b'>') {
                let p = skip_js_ws(b, q + 2);
                if b[p..].starts_with(b"<strong>") {
                    let cap_s = p + 8;
                    if let Some(lt) = find_byte(b, b'<', cap_s) {
                        if lt > cap_s && b[lt..].starts_with(b"</strong>") {
                            if let Ok(s) = std::str::from_utf8(&b[cap_s..lt]) {
                                return s;
                            }
                        }
                    }
                }
            }
        }
        from = h + 1;
    }
}

/// `class="works-intro-status"[^>]*>([^<]+)<`
fn capture_intro_status<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"class=\"works-intro-status\"";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        if let Some(gt) = find_byte(b, b'>', p + MARK.len()) {
            let start = gt + 1;
            if start < b.len() && b[start] != b'<' {
                if let Some(lt) = find_byte(b, b'<', start) {
                    if lt > start {
                        if let Ok(s) = std::str::from_utf8(&b[start..lt]) {
                            return s;
                        }
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `作者：<em[^>]*>([^<]+)`（`[^<]+` 可直接到字符串末尾）
fn capture_intro_author<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = "作者：".as_bytes();
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let em = p + MARK.len();
        if b[em..].starts_with(b"<em") {
            if let Some(gt) = find_byte(b, b'>', em + 3) {
                let start = gt + 1;
                if start < b.len() && b[start] != b'<' {
                    let end = find_byte(b, b'<', start).unwrap_or(b.len());
                    if end > start {
                        if let Ok(s) = std::str::from_utf8(&b[start..end]) {
                            return s;
                        }
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `<p class="works-intro-short[^"]*">(.*?)</p>`
fn capture_intro_short<'a>(b: &'a [u8]) -> &'a str {
    const P: &[u8] = b"<p class=\"works-intro-short";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, P, from) else {
            return "";
        };
        if let Some(q) = find_byte(b, b'"', p + P.len()) {
            if b.get(q + 1) == Some(&b'>') {
                if let Some(close) = search_sub(b, b"</p>", q + 2) {
                    if let Ok(s) = std::str::from_utf8(&b[q + 2..close]) {
                        return s;
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `(?i)<meta name="Keywords" content="([^"]*)"`
fn capture_meta_keywords<'a>(b: &'a [u8]) -> &'a str {
    const PAT: &[u8] = b"<meta name=\"Keywords\" content=\"";
    let mut from = 0usize;
    while let Some(lt) = find_byte(b, b'<', from) {
        if lt + PAT.len() <= b.len() && ascii_eq_ignore_case(&b[lt..lt + PAT.len()], PAT) {
            let start = lt + PAT.len();
            if let Some(q) = find_byte(b, b'"', start) {
                if let Ok(s) = std::str::from_utf8(&b[start..q]) {
                    return s;
                }
            }
        }
        from = lt + 1;
    }
    ""
}

/// `<ol class="chapter-page-all[^"]*">(.*?)</ol>`
fn capture_chapter_block<'a>(b: &'a [u8]) -> &'a str {
    const OL: &[u8] = b"<ol class=\"chapter-page-all";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, OL, from) else {
            return "";
        };
        if let Some(q) = find_byte(b, b'"', p + OL.len()) {
            if b.get(q + 1) == Some(&b'>') {
                if let Some(close) = search_sub(b, b"</ol>", q + 2) {
                    if let Ok(s) = std::str::from_utf8(&b[q + 2..close]) {
                        return s;
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `<img[^>]*src=['"]([^'"]+)['"]`：同一个 `<img` 标签里贪婪匹配到最右边
/// 仍能闭合引号的 `src=`（引号可单可双，闭合引号不要求同型）。
fn capture_img_src<'a>(b: &'a [u8]) -> &'a str {
    let mut from = 0usize;
    while let Some(im) = search_sub(b, b"<img", from) {
        let Some(gt) = find_byte(b, b'>', im + 4) else {
            return "";
        };
        let tag = &b[im + 4..gt];
        let mut pfrom = 0usize;
        let mut picked: Option<&'a str> = None;
        while let Some(s) = search_sub(tag, b"src=", pfrom) {
            let q = s + 4;
            if q < tag.len() && (tag[q] == b'\'' || tag[q] == b'"') {
                let start = q + 1;
                let mut j = start;
                while j < tag.len() && tag[j] != b'\'' && tag[j] != b'"' {
                    j += 1;
                }
                if j > start && j < tag.len() {
                    if let Ok(v) = std::str::from_utf8(&tag[start..j]) {
                        picked = Some(v);
                    }
                }
            }
            pfrom = s + 1;
        }
        if let Some(v) = picked {
            return v;
        }
        from = im + 4;
    }
    ""
}

/// `更新到\s*<em>(\d+)</em>\s*话`
fn capture_rank_pages<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = "更新到".as_bytes();
    const EM_CLOSE: &[u8] = b"</em>";
    const HUA: &[u8] = "话".as_bytes();
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let em = skip_js_ws(b, p + MARK.len());
        if b[em..].starts_with(b"<em>") {
            let ds = em + 4;
            let mut de = ds;
            while de < b.len() && b[de].is_ascii_digit() {
                de += 1;
            }
            if de > ds && b[de..].starts_with(EM_CLOSE) {
                let after = skip_js_ws(b, de + EM_CLOSE.len());
                if b[after..].starts_with(HUA) {
                    if let Ok(s) = std::str::from_utf8(&b[ds..de]) {
                        return s;
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `<dd class="text-overflow">([^<]+)</dd>`
fn capture_dd_author<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"<dd class=\"text-overflow\">";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let start = p + MARK.len();
        if start < b.len() && b[start] != b'<' {
            if let Some(lt) = find_byte(b, b'<', start) {
                if lt > start && b[lt..].starts_with(b"</dd>") {
                    if let Ok(s) = std::str::from_utf8(&b[start..lt]) {
                        return s;
                    }
                }
            }
        }
        from = p + 1;
    }
}

/// `title="([^"]+)"`（仅双引号）
fn capture_title_dq_plus<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"title=\"";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let start = p + MARK.len();
        if let Some(q) = find_byte(b, b'"', start) {
            if q > start {
                if let Ok(s) = std::str::from_utf8(&b[start..q]) {
                    return s;
                }
            }
        }
        from = p + 1;
    }
}

/// `class="mod-cover-list-name"[\s\S]{0,200}?>\s*([^<]+)</a>`
fn capture_grid_name<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"class=\"mod-cover-list-name\"";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let after = p + MARK.len();
        let mut gt_from = after;
        let mut scanned_units = 0usize;
        while let Some(gt) = find_byte(b, b'>', gt_from) {
            // 计算从 after 到 gt 的 UTF-16 码元数（Dart RegExp 的量词按 UTF-16 计数）。
            let mut units = scanned_units;
            let mut k = gt_from;
            while k < gt {
                let c = b[k];
                if c & 0xC0 != 0x80 {
                    units += if c >= 0xF0 { 2 } else { 1 };
                }
                k += 1;
            }
            scanned_units = units;
            if units > 200 {
                break;
            }
            let ws = skip_js_ws(b, gt + 1);
            // Dart 正则 `\s*([^<]+)</a>` 中 `[^<]+` 至少 1 个码元，贪婪的 `\s*` 会回溯留下最后一个空白字符。
            if ws > gt + 1 && b[ws..].starts_with(b"</a>") {
                if let Ok(s) = std::str::from_utf8(&b[gt + 1..ws]) {
                    if let Some(last) = s.chars().next_back() {
                        let start = s.len() - last.len_utf8();
                        return &s[start..];
                    }
                }
            }
            if ws < b.len() && b[ws] != b'<' {
                if let Some(lt) = find_byte(b, b'<', ws) {
                    if lt > ws && b[lt..].starts_with(b"</a>") {
                        if let Ok(s) = std::str::from_utf8(&b[ws..lt]) {
                            return s;
                        }
                    }
                }
            }
            // 贪婪失败后 lazy 量词继续往后找下一个 `>`，仍受 200 码元上限约束。
            gt_from = gt + 1;
        }
        from = p + 1;
    }
}

/// `mod-cover-list-text">\s*([^<]*)</span>`
fn capture_grid_latest<'a>(b: &'a [u8]) -> &'a str {
    const MARK: &[u8] = b"mod-cover-list-text\">";
    let mut from = 0usize;
    loop {
        let Some(p) = search_sub(b, MARK, from) else {
            return "";
        };
        let ws = skip_js_ws(b, p + MARK.len());
        if let Some(lt) = find_byte(b, b'<', ws) {
            if b[lt..].starts_with(b"</span>") {
                if let Ok(s) = std::str::from_utf8(&b[ws..lt]) {
                    return s;
                }
            }
        }
        from = p + 1;
    }
}

/// `<li class="mod-rank[^"]*">(.*?)</li>` 的原始字段。
pub struct QqRankEntry<'a> {
    pub id: &'a str,
    pub title: &'a str,
    pub cover: &'a str,
    pub pages: &'a str,
    pub by: &'a str,
}

pub fn parse_ranking_raw<'a>(html: &'a str) -> Vec<QqRankEntry<'a>> {
    const LI: &[u8] = b"<li class=\"mod-rank";
    let b = html.as_bytes();
    let mut out: Vec<QqRankEntry<'a>> = Vec::new();
    let mut from = 0usize;
    while let Some(li) = search_sub(b, LI, from) {
        let Some(q) = find_byte(b, b'"', li + LI.len()) else {
            break;
        };
        if b.get(q + 1) != Some(&b'>') {
            from = li + 1;
            continue;
        }
        let body_start = q + 2;
        let Some(close) = search_sub(b, b"</li>", body_start) else {
            break;
        };
        let body = &b[body_start..close];
        if let Some(id) = capture_digits_after(body, b"/Comic/comicInfo/id/") {
            if !id.is_empty() {
                let title = attr_first(body, b"title").unwrap_or("");
                let cover = capture_img_src(body);
                let pages = capture_rank_pages(body);
                let by = capture_dd_author(body);
                out.push(QqRankEntry {
                    id,
                    title,
                    cover,
                    pages,
                    by,
                });
            }
        }
        from = close + 5;
    }
    out
}

/// `<li>\s*<a class="mod-cover-list-thumb[^"]*"[\s\S]*?</li>` 的原始字段。
pub struct QqRankGridEntry<'a> {
    pub id: &'a str,
    pub name: &'a str,
    pub title_attr: &'a str,
    pub cover: &'a str,
    pub latest: &'a str,
}

pub fn parse_ranking_grid_raw<'a>(html: &'a str) -> Vec<QqRankGridEntry<'a>> {
    const A: &[u8] = b"<a class=\"mod-cover-list-thumb";
    let b = html.as_bytes();
    let mut out: Vec<QqRankGridEntry<'a>> = Vec::new();
    let mut from = 0usize;
    while let Some(li) = search_sub(b, b"<li>", from) {
        let a = skip_js_ws(b, li + 4);
        if !b[a..].starts_with(A) {
            from = li + 1;
            continue;
        }
        let Some(q) = find_byte(b, b'"', a + A.len()) else {
            from = li + 1;
            continue;
        };
        let Some(close) = search_sub(b, b"</li>", q + 1) else {
            break;
        };
        let body = &b[li..close + 5];
        if let Some(id) = capture_digits_after(body, b"/Comic/ComicInfo/id/") {
            if !id.is_empty() {
                out.push(QqRankGridEntry {
                    id,
                    name: capture_grid_name(body),
                    title_attr: capture_title_dq_plus(body),
                    cover: attr_first_plus(body, b"data-original").unwrap_or(""),
                    latest: capture_grid_latest(body),
                });
            }
        }
        from = close + 5;
    }
    out
}

/// 搜索结果原始字段（trim / plain / absoluteUrl 由 Dart 侧原逻辑完成）。
pub struct QqSearchEntry<'a> {
    pub id: &'a str,
    pub title: &'a str,
    pub cover: &'a str,
    pub latest: &'a str,
}

/// 详情页原始字段 + 章节 `(cid, 原始 title 属性)`；装配由 Dart 侧完成。
pub struct QqDetailData<'a> {
    pub title: &'a str,
    pub cover: &'a str,
    pub author: &'a str,
    pub intro: &'a str,
    pub status: &'a str,
    pub keywords: &'a str,
    pub chapters: Vec<(&'a str, &'a str)>,
}

pub fn parse_detail_raw<'a>(html: &'a str) -> QqDetailData<'a> {
    let b = html.as_bytes();
    let title = capture_intro_title(b);
    let cover = capture_works_cover(b);
    let author = capture_intro_author(b);
    let intro = capture_intro_short(b);
    let status = capture_intro_status(b);
    let keywords = capture_meta_keywords(b);

    let block = capture_chapter_block(b);
    let chapters = scan_chapters(block);
    QqDetailData {
        title,
        cover,
        author,
        intro,
        status,
        keywords,
        chapters,
    }
}

fn push_u32(buf: &mut Vec<u8>, v: u32) {
    buf.extend_from_slice(&v.to_le_bytes());
}
fn push_str(buf: &mut Vec<u8>, s: &str) {
    push_u32(buf, s.len() as u32);
    buf.extend_from_slice(s.as_bytes());
}

fn write_buf_to_ffi(buf: &[u8], out_len: *mut usize) -> *mut u8 {
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        unsafe {
            std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
        }
    }
    unsafe {
        *out_len = total;
    }
    out
}

/// C ABI：搜索结果页 HTML → LE `u32 count` + count × (id,title,cover,latest) 长度串。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写；返回指针由 `han_free` 释放。
#[no_mangle]
pub unsafe extern "C" fn han_qq_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(html) = std::str::from_utf8(std::slice::from_raw_parts(html_ptr, html_len)) else {
        return std::ptr::null_mut();
    };
    let entries = parse_search_raw(html);
    let mut buf = Vec::with_capacity(4 + entries.len() * 96);
    push_u32(&mut buf, entries.len() as u32);
    for e in &entries {
        push_str(&mut buf, e.id);
        push_str(&mut buf, e.title);
        push_str(&mut buf, e.cover);
        push_str(&mut buf, e.latest);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：详情页 HTML → 6 个字段串 (title,cover,author,intro,status,keywords)
/// + LE `u32 chapter_count` + count × (cid, raw_title) 长度串。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写；返回指针由 `han_free` 释放。
#[no_mangle]
pub unsafe extern "C" fn han_qq_detail(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(html) = std::str::from_utf8(std::slice::from_raw_parts(html_ptr, html_len)) else {
        return std::ptr::null_mut();
    };
    let d = parse_detail_raw(html);
    let mut buf = Vec::with_capacity(64 + d.chapters.len() * 48);
    push_str(&mut buf, d.title);
    push_str(&mut buf, d.cover);
    push_str(&mut buf, d.author);
    push_str(&mut buf, d.intro);
    push_str(&mut buf, d.status);
    push_str(&mut buf, d.keywords);
    push_u32(&mut buf, d.chapters.len() as u32);
    for (cid, name) in &d.chapters {
        push_str(&mut buf, cid);
        push_str(&mut buf, name);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：榜单页 HTML → LE `u32 count` + count × (id,title,cover,pages,by)。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写；返回指针由 `han_free` 释放。
#[no_mangle]
pub unsafe extern "C" fn han_qq_rank(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(html) = std::str::from_utf8(std::slice::from_raw_parts(html_ptr, html_len)) else {
        return std::ptr::null_mut();
    };
    let entries = parse_ranking_raw(html);
    let mut buf = Vec::with_capacity(4 + entries.len() * 96);
    push_u32(&mut buf, entries.len() as u32);
    for e in &entries {
        push_str(&mut buf, e.id);
        push_str(&mut buf, e.title);
        push_str(&mut buf, e.cover);
        push_str(&mut buf, e.pages);
        push_str(&mut buf, e.by);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：封面网格榜单 HTML → LE `u32 count` + count × (id,name,title_attr,cover,latest)。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写；返回指针由 `han_free` 释放。
#[no_mangle]
pub unsafe extern "C" fn han_qq_rank_grid(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(html) = std::str::from_utf8(std::slice::from_raw_parts(html_ptr, html_len)) else {
        return std::ptr::null_mut();
    };
    let entries = parse_ranking_grid_raw(html);
    let mut buf = Vec::with_capacity(4 + entries.len() * 120);
    push_u32(&mut buf, entries.len() as u32);
    for e in &entries {
        push_str(&mut buf, e.id);
        push_str(&mut buf, e.name);
        push_str(&mut buf, e.title_attr);
        push_str(&mut buf, e.cover);
        push_str(&mut buf, e.latest);
    }
    write_buf_to_ffi(&buf, out_len)
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

// ---------- 批 111：章节页 `var DATA = '...'` 原生抽取 ----------

/// 等价于 Dart `QqRules.dataLiteral = RegExp(r"var\s+DATA\s*=\s*'([^']+)'", dotAll: true)`
/// 的首次匹配捕获组；无匹配返回 None（调用方回落正则，最终得到空串）。
pub fn extract_chapter_data(html: &str) -> Option<&str> {
    let bytes = html.as_bytes();
    let mut search = 0usize;
    while let Some(rel) = html[search..].find("var") {
        let after_var = search + rel + 3;
        let mut p = skip_js_ws(bytes, after_var);
        if p > after_var && html[p..].starts_with("DATA") {
            p += 4;
            p = skip_js_ws(bytes, p);
            if html[p..].starts_with('=') {
                p += 1;
                p = skip_js_ws(bytes, p);
                if html[p..].starts_with('\'') {
                    p += 1;
                    if let Some(end) = html[p..].find('\'') {
                        let value = &html[p..p + end];
                        if !value.is_empty() {
                            return Some(value);
                        }
                    }
                }
            }
        }
        search = search + rel + 1;
        if search >= html.len() {
            break;
        }
    }
    None
}

/// C ABI：章节页 HTML 进，`u32 len + UTF-8 DATA` 出（无匹配时 len=0）；
/// 仅非法 UTF-8 / 内存分配失败返回 null，Dart 侧回落原正则。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_qq_chapter_data(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if html_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let bytes = if html_len == 0 {
        &[][..]
    } else {
        std::slice::from_raw_parts(html_ptr, html_len)
    };
    let Ok(html) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let data = extract_chapter_data(html).unwrap_or("");
    let mut buf = Vec::with_capacity(4 + data.len());
    push_u32(&mut buf, data.len() as u32);
    buf.extend_from_slice(data.as_bytes());
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：UTF-8 的 data / nonce 进，解码后的 JSON UTF-8 出；失败返回 null。
///
/// # Safety
/// `(data_ptr,data_len)` 与 `(nonce_ptr,nonce_len)` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_qq_decode(
    data_ptr: *const u8,
    data_len: usize,
    nonce_ptr: *const u8,
    nonce_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if data_len == 0 || nonce_len == 0 || data_ptr.is_null() || nonce_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let data_bytes = std::slice::from_raw_parts(data_ptr, data_len);
    let nonce_bytes = std::slice::from_raw_parts(nonce_ptr, nonce_len);
    let Ok(data) = std::str::from_utf8(data_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(nonce) = std::str::from_utf8(nonce_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(json) = decode_chapter_json(data, nonce) else {
        return std::ptr::null_mut();
    };
    let total = json.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        std::ptr::copy_nonoverlapping(json.as_ptr(), out, total);
    }
    *out_len = total;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn b64(s: &str) -> String {
        // 简单测试用 base64 编码（避免额外依赖）
        const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let bytes = s.as_bytes();
        let mut out = String::new();
        for chunk in bytes.chunks(3) {
            let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
            let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
            out.push(T[((n >> 18) & 63) as usize] as char);
            out.push(T[((n >> 12) & 63) as usize] as char);
            out.push(if chunk.len() > 1 { T[((n >> 6) & 63) as usize] as char } else { '=' });
            out.push(if chunk.len() > 2 { T[(n & 63) as usize] as char } else { '=' });
        }
        out
    }

    #[test]
    fn extracts_chapter_data_like_dart_regex() {
        assert_eq!(
            extract_chapter_data("var DATA = 'abc';"),
            Some("abc")
        );
        assert_eq!(
            extract_chapter_data("<script>var\u{3000}\nDATA= \t'x y'</script>"),
            Some("x y")
        );
        assert_eq!(extract_chapter_data("var DATA = ''; var DATA = 'next';"), Some("next"));
        assert_eq!(extract_chapter_data("var DATA = 'a'b;"), Some("a"));
        // avatar 拼写为 a-v-a-t-a-r，不含连续的 var + 空白，Dart RegExp 同样不匹配。
        assert_eq!(extract_chapter_data("avatar DATA = 'no';"), None);
        assert_eq!(extract_chapter_data("varDATA = 'no';"), None);
        assert_eq!(extract_chapter_data("DATA = 'no';"), None);
        assert_eq!(extract_chapter_data("var DATA = 'unterminated"), None);
    }

    #[test]
    fn decodes_with_garbage_inserted() {
        let json = "{\"picture\":[{\"url\":\"https://a/b.webp\",\"width\":800}]}";
        let raw = b64(json);
        let mut data = String::new();
        data.push_str(&raw[..5]);
        data.push_str("XYZ");
        data.push_str(&raw[5..]);
        let nonce = "5AAA";
        assert_eq!(decode_chapter_json(&data, nonce).as_deref(), Some(json));
    }

    #[test]
    fn non_ascii_and_bad_nonce_fall_back() {
        let json = "{\"a\":1}";
        let raw = b64(json);
        assert_eq!(decode_chapter_json(&raw, "x"), Some(json.to_string()));
        assert_eq!(decode_chapter_json(&raw, ""), None);
        assert_eq!(decode_chapter_json("中文", "1a"), None);
        assert_eq!(decode_chapter_json(&"A".repeat(5), "x"), None);
        assert_eq!(decode_chapter_json(&format!("{raw}中文"), "x"), None);
    }
}
