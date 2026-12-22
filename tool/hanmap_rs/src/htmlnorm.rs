//! HTML 预归一化器（把真实站点的宽松 HTML 规整成 tl 能无损建树的“骨架”）。
//!
//! tl 0.7 只做简单的栈式配对，不实现 HTML5 的可选闭合标签、隐式 tbody、
//! 格式化元素重建、adoption agency、畸形属性引号等规则。这里按 package:html
//! (html5lib) 的树构造行为做一遍子集化模拟：
//!   - 输出只含纯净的 `<tag>` / `</tag>`（属性完全剥离），避免 tl 被畸形属性带偏；
//!   - 每个显式起始标签在输出串中的字节偏移记录原始属性（保持源顺序、小写名、
//!     首值优先、实体原始保存），供 build_doc 回填；
//!   - 任何本归一化器无法保证与 html5lib 一致的结构（foster parenting、带
//!     furthest block 的 adoption、svg/math/template 等）直接返回 None，
//!     让 Dart 侧回落到 package:html。
//!
//! 文本处理：普通文本原样输出但把字面 `<` 转义成 `&lt;`；实体保持原样，由
//! build_doc 的宽松解码器统一解码。script/style 原样文本把 `<` 换成私用哨兵
//! 字符 U+F0000（build_doc 在 rawtext 父节点里还原），避免 tl 把脚本里的 `<`
//! 当成标签；title/textarea 用 `&lt;` 转义。

use std::collections::HashMap;

pub struct Normalized {
    pub html: String,
    pub attrs: HashMap<usize, Vec<(String, String)>>,
}

const LT_SENTINEL: char = '\u{F0000}';

// ---------------------------------------------------------------------------
// 字符引用解码（与 html5lib 对齐：支持无分号数字引用与 HTML4 legacy 命名引用）
// ---------------------------------------------------------------------------

fn map_cp(v: u64) -> u32 {
    if v == 0 || v > 0x10FFFF || (0xD800..=0xDFFF).contains(&v) {
        return 0xFFFD;
    }
    match v {
        0x80 => 0x20AC,
        0x82 => 0x201A,
        0x83 => 0x0192,
        0x84 => 0x201E,
        0x85 => 0x2026,
        0x86 => 0x2020,
        0x87 => 0x2021,
        0x88 => 0x02C6,
        0x89 => 0x2030,
        0x8A => 0x0160,
        0x8B => 0x2039,
        0x8C => 0x0152,
        0x8E => 0x017D,
        0x91 => 0x2018,
        0x92 => 0x2019,
        0x93 => 0x201C,
        0x94 => 0x201D,
        0x95 => 0x2022,
        0x96 => 0x2013,
        0x97 => 0x2014,
        0x98 => 0x02DC,
        0x99 => 0x2122,
        0x9A => 0x0161,
        0x9B => 0x203A,
        0x9C => 0x0153,
        0x9E => 0x017E,
        0x9F => 0x0178,
        _ => v as u32,
    }
}

fn legacy_entity(name: &str) -> Option<&'static str> {
    Some(match name {
        "AElig" => "\u{00C6}",
        "AMP" | "amp" => "&",
        "Aacute" => "\u{00C1}",
        "Acirc" => "\u{00C2}",
        "Agrave" => "\u{00C0}",
        "Aring" => "\u{00C5}",
        "Atilde" => "\u{00C3}",
        "Auml" => "\u{00C4}",
        "COPY" | "copy" => "\u{00A9}",
        "Ccedil" => "\u{00C7}",
        "ETH" => "\u{00D0}",
        "Eacute" => "\u{00C9}",
        "Ecirc" => "\u{00CA}",
        "Egrave" => "\u{00C8}",
        "Euml" => "\u{00CB}",
        "GT" | "gt" => ">",
        "Iacute" => "\u{00CD}",
        "Icirc" => "\u{00CE}",
        "Igrave" => "\u{00CC}",
        "Iuml" => "\u{00CF}",
        "LT" | "lt" => "<",
        "Ntilde" => "\u{00D1}",
        "Oacute" => "\u{00D3}",
        "Ocirc" => "\u{00D4}",
        "Ograve" => "\u{00D2}",
        "Oslash" => "\u{00D8}",
        "Otilde" => "\u{00D5}",
        "Ouml" => "\u{00D6}",
        "QUOT" | "quot" => "\"",
        "REG" | "reg" => "\u{00AE}",
        "THORN" => "\u{00DE}",
        "Uacute" => "\u{00DA}",
        "Ucirc" => "\u{00DB}",
        "Ugrave" => "\u{00D9}",
        "Uuml" => "\u{00DC}",
        "Yacute" => "\u{00DD}",
        "aacute" => "\u{00E1}",
        "acirc" => "\u{00E2}",
        "acute" => "\u{00B4}",
        "aelig" => "\u{00E6}",
        "agrave" => "\u{00E0}",
        "aring" => "\u{00E5}",
        "atilde" => "\u{00E3}",
        "auml" => "\u{00E4}",
        "brvbar" => "\u{00A6}",
        "ccedil" => "\u{00E7}",
        "cedil" => "\u{00B8}",
        "cent" => "\u{00A2}",
        "curren" => "\u{00A4}",
        "deg" => "\u{00B0}",
        "divide" => "\u{00F7}",
        "eacute" => "\u{00E9}",
        "ecirc" => "\u{00EA}",
        "egrave" => "\u{00E8}",
        "eth" => "\u{00F0}",
        "euml" => "\u{00EB}",
        "frac12" => "\u{00BD}",
        "frac14" => "\u{00BC}",
        "frac34" => "\u{00BE}",
        "iacute" => "\u{00ED}",
        "icirc" => "\u{00EE}",
        "iexcl" => "\u{00A1}",
        "igrave" => "\u{00EC}",
        "iquest" => "\u{00BF}",
        "iuml" => "\u{00EF}",
        "laquo" => "\u{00AB}",
        "macr" => "\u{00AF}",
        "micro" => "\u{00B5}",
        "middot" => "\u{00B7}",
        "nbsp" => "\u{00A0}",
        "not" => "\u{00AC}",
        "ntilde" => "\u{00F1}",
        "oacute" => "\u{00F3}",
        "ocirc" => "\u{00F4}",
        "ograve" => "\u{00F2}",
        "ordf" => "\u{00AA}",
        "ordm" => "\u{00BA}",
        "oslash" => "\u{00F8}",
        "otilde" => "\u{00F5}",
        "ouml" => "\u{00F6}",
        "para" => "\u{00B6}",
        "plusmn" => "\u{00B1}",
        "pound" => "\u{00A3}",
        "raquo" => "\u{00BB}",
        "sect" => "\u{00A7}",
        "shy" => "\u{00AD}",
        "sup1" => "\u{00B9}",
        "sup2" => "\u{00B2}",
        "sup3" => "\u{00B3}",
        "szlig" => "\u{00DF}",
        "thorn" => "\u{00FE}",
        "times" => "\u{00D7}",
        "uacute" => "\u{00FA}",
        "ucirc" => "\u{00FB}",
        "ugrave" => "\u{00F9}",
        "uml" => "\u{00A8}",
        "uuml" => "\u{00FC}",
        "yacute" => "\u{00FD}",
        "yen" => "\u{00A5}",
        "yuml" => "\u{00FF}",
        _ => return None,
    })
}

/// 尝试从 `s[at..]` 解析一个字符引用（`s[at] == '&'`）。
/// 返回 (替换串, 从 `&` 起消耗的字节数)；不是引用则 None。
fn parse_char_ref(s: &str, at: usize, in_attr: bool) -> Option<(String, usize)> {
    let b = s.as_bytes();
    if at >= b.len() || b[at] != b'&' {
        return None;
    }
    let rest = &b[at + 1..];
    if rest.is_empty() {
        return None;
    }
    if rest[0] == b'#' {
        let hex = rest.len() > 1 && (rest[1] == b'x' || rest[1] == b'X');
        let ds = if hex { 2 } else { 1 };
        let mut k = ds;
        while k < rest.len() {
            let c = rest[k] as char;
            if if hex { c.is_ascii_hexdigit() } else { c.is_ascii_digit() } {
                k += 1;
            } else {
                break;
            }
        }
        if k == ds {
            return None;
        }
        let mut val: u64 = 0;
        for &c in &rest[ds..k] {
            let d = if hex {
                match c {
                    b'0'..=b'9' => (c - b'0') as u64,
                    b'a'..=b'f' => (c - b'a' + 10) as u64,
                    _ => (c - b'A' + 10) as u64,
                }
            } else {
                (c - b'0') as u64
            };
            val = val.saturating_mul(if hex { 16 } else { 10 }).saturating_add(d);
        }
        let has_semi = k < rest.len() && rest[k] == b';';
        if !has_semi && in_attr && k < rest.len() {
            let nx = rest[k] as char;
            if nx.is_ascii_alphanumeric() || nx == '=' {
                return None;
            }
        }
        let consumed = 1 + k + if has_semi { 1 } else { 0 };
        let cp = map_cp(val);
        let ch = char::from_u32(cp).unwrap_or('\u{FFFD}');
        return Some((ch.to_string(), consumed));
    }
    if (rest[0] as char).is_ascii_alphabetic() {
        let mut k = 0usize;
        while k < rest.len() && (rest[k] as char).is_ascii_alphanumeric() {
            k += 1;
        }
        if k < rest.len() && rest[k] == b';' {
            let total = 1 + k + 1;
            let candidate = &s[at..at + total];
            let dec = html_escape::decode_html_entities(candidate);
            if dec.as_ref() != candidate {
                return Some((dec.into_owned(), total));
            }
            return None;
        }
        // 无分号：按最长前缀匹配 HTML4 legacy 实体（长度上限 6）
        let name = &s[at + 1..at + 1 + k];
        let max_l = k.min(6);
        for l in (2..=max_l).rev() {
            let pre = &name[..l];
            if let Some(rep) = legacy_entity(pre) {
                let next_idx = at + 1 + l;
                if in_attr && next_idx < b.len() {
                    let nx = b[next_idx] as char;
                    if nx.is_ascii_alphanumeric() || nx == '=' {
                        continue;
                    }
                }
                return Some((rep.to_string(), 1 + l));
            }
        }
        return None;
    }
    None
}

pub fn decode_entities(s: &str, in_attr: bool) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut i = 0usize;
    while i < s.len() {
        let ch = s[i..].chars().next().unwrap();
        if ch != '&' {
            out.push(ch);
            i += ch.len_utf8();
            continue;
        }
        if let Some((rep, n)) = parse_char_ref(s, i, in_attr) {
            out.push_str(&rep);
            i += n;
        } else {
            out.push('&');
            i += 1;
        }
    }
    out
}

// ---------------------------------------------------------------------------
// 词法 + 树构造归一化
// ---------------------------------------------------------------------------

#[inline]
fn is_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\x0c' | b'\r')
}

fn is_ws_str(s: &str) -> bool {
    s.bytes().all(is_ws)
}

fn valid_tag_name(b: &[u8]) -> bool {
    if b.is_empty() || !b[0].is_ascii_alphabetic() {
        return false;
    }
    b.iter()
        .all(|&c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_' || c == b':')
}

const VOID_TAGS: &[&str] = &[
    "area", "base", "br", "col", "command", "embed", "hr", "img", "input", "keygen",
    "link", "meta", "param", "source", "track", "wbr",
];

const REJECT_TAGS: &[&str] = &[
    "svg", "math", "template", "plaintext", "xmp", "iframe", "noembed", "noframes",
    "noscript", "listing", "frameset", "frame",
    "basefont", "bgsound", "isindex", "datalist", "ruby", "rt", "rp", "rb", "rtc",
    "menuitem", "keygen", "command",
];

const HEAD_ONLY: &[&str] = &["title", "base", "link", "meta", "style", "script"];

const BLOCK_CLOSE_P: &[&str] = &[
    "address", "article", "aside", "blockquote", "center", "details", "dir",
    "div", "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup",
    "main", "menu", "nav", "ol", "p", "section", "summary", "ul",
];

const FORMATTING: &[&str] = &[
    "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike",
    "strong", "tt", "u",
];

const SPECIAL: &[&str] = &[
    "address", "applet", "area", "article", "aside", "base", "basefont", "bgsound",
    "blockquote", "body", "br", "button", "caption", "center", "col", "colgroup",
    "command", "dd", "details", "dir", "div", "dl", "dt", "embed", "fieldset",
    "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
    "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html", "iframe", "img",
    "input", "isindex", "li", "link", "listing", "main", "marquee", "menu", "meta",
    "nav", "noembed", "noframes", "noscript", "object", "ol", "p", "param",
    "plaintext", "pre", "script", "section", "select", "source", "style", "summary",
    "table", "tbody", "td", "template", "textarea", "tfoot", "th", "thead", "title",
    "tr", "track", "ul", "wbr", "xmp",
];

const SCOPE_BARRIER: &[&str] = &[
    "applet", "caption", "html", "marquee", "object", "table", "td", "th", "template",
];

const TABLE_STRUCT: &[&str] = &[
    "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr",
];

const TABLE_RELATED: &[&str] = &[
    "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "colgroup",
];

const TBODY_SECTION: &[&str] = &["thead", "tbody", "tfoot"];

const IMPLIED_END: &[&str] = &[
    "dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc",
];

fn is_heading(t: &str) -> bool {
    matches!(t, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
}

fn is_special(t: &str) -> bool {
    SPECIAL.contains(&t)
}

fn is_formatting(t: &str) -> bool {
    FORMATTING.contains(&t)
}

struct Open {
    name: String,
    fmt: Option<u32>,
}

struct ActiveFmt {
    id: u32,
    name: String,
    attrs: Vec<(String, String)>,
}

enum Active {
    Marker,
    Fmt(ActiveFmt),
}

enum Tok {
    Text(String),
    Start {
        name: String,
        attrs: Vec<(String, String)>,
    },
    End {
        name: String,
    },
    Comment(String),
    Doctype(bool), // true = <!doctype html>（非 quirks）
}

struct Norm<'a> {
    s: &'a str,
    b: &'a [u8],
    i: usize,
    out: String,
    attrs: HashMap<usize, Vec<(String, String)>>,
    stack: Vec<Open>,
    active: Vec<Active>,
    next_fmt_id: u32,
    saw_html: bool,
    saw_head: bool,
    saw_body: bool,
    saw_doctype_ok: bool,
    after_body: bool,
    after_html: bool,
    drop_newline: bool,
}

impl<'a> Norm<'a> {
    fn new(s: &'a str) -> Self {
        Norm {
            s,
            b: s.as_bytes(),
            i: 0,
            out: String::with_capacity(s.len() + 64),
            attrs: HashMap::new(),
            stack: Vec::new(),
            active: Vec::new(),
            next_fmt_id: 1,
            saw_html: false,
            saw_head: false,
            saw_body: false,
            saw_doctype_ok: false,
            after_body: false,
            after_html: false,
            drop_newline: false,
        }
    }

    // ---- 词法 ----

    fn next_token(&mut self) -> Result<Option<Tok>, ()> {
        loop {
            if self.i >= self.b.len() {
                return Ok(None);
            }
            if self.b[self.i] != b'<' {
                let start = self.i;
                while self.i < self.b.len() && self.b[self.i] != b'<' {
                    self.i += 1;
                }
                return Ok(Some(Tok::Text(self.s[start..self.i].to_string())));
            }
            if self.i + 1 >= self.b.len() {
                self.i += 1;
                return Ok(Some(Tok::Text("<".to_string())));
            }
            let c1 = self.b[self.i + 1];
            if c1.is_ascii_alphabetic() {
                return self.parse_start_tag().map(Some);
            }
            if c1 == b'/' {
                if self.i + 2 < self.b.len() && self.b[self.i + 2].is_ascii_alphabetic() {
                    return self.parse_end_tag().map(Some);
                }
                // 畸形 `</...>`：按 html5lib 当注释/忽略，跳过到 `>`；若无 `>` 拒绝
                let mut j = self.i + 2;
                while j < self.b.len() && self.b[j] != b'>' {
                    j += 1;
                }
                if j >= self.b.len() {
                    return Err(());
                }
                self.i = j + 1;
                continue;
            }
            if c1 == b'!' {
                if self.b[self.i..].starts_with(b"<!--") {
                    let rest = &self.s[self.i + 4..];
                    let Some(p) = rest.find("-->") else {
                        return Err(());
                    };
                    let data = &rest[..p];
                    if data.contains("--") {
                        return Err(());
                    }
                    self.i = self.i + 4 + p + 3;
                    return Ok(Some(Tok::Comment(data.to_string())));
                }
                if self.b.len() >= self.i + 9
                    && self.b[self.i..self.i + 9].eq_ignore_ascii_case(b"<!doctype")
                {
                    let mut j = self.i + 9;
                    while j < self.b.len() && self.b[j] != b'>' {
                        j += 1;
                    }
                    if j >= self.b.len() {
                        return Err(());
                    }
                    let content = self.s[self.i + 9..j].trim().to_ascii_lowercase();
                    self.i = j + 1;
                    return Ok(Some(Tok::Doctype(content == "html")));
                }
                return Err(());
            }
            if c1 == b'?' {
                let mut j = self.i + 2;
                while j < self.b.len() && self.b[j] != b'>' {
                    j += 1;
                }
                if j >= self.b.len() {
                    return Err(());
                }
                self.i = j + 1;
                continue;
            }
            // 字面 `<`
            self.i += 1;
            return Ok(Some(Tok::Text("<".to_string())));
        }
    }

    fn parse_start_tag(&mut self) -> Result<Tok, ()> {
        self.i += 1; // <
        let ns = self.i;
        while self.i < self.b.len() {
            let c = self.b[self.i];
            if is_ws(c) || c == b'/' || c == b'>' {
                break;
            }
            if c == b'<' {
                return Err(());
            }
            self.i += 1;
        }
        if self.i == ns || self.i >= self.b.len() {
            return Err(());
        }
        let raw_name = &self.s[ns..self.i];
        if !valid_tag_name(raw_name.as_bytes()) {
            return Err(());
        }
        let name = raw_name.to_ascii_lowercase();
        let mut attrs: Vec<(String, String)> = Vec::new();
        loop {
            while self.i < self.b.len() && is_ws(self.b[self.i]) {
                self.i += 1;
            }
            if self.i >= self.b.len() {
                return Err(());
            }
            let c = self.b[self.i];
            if c == b'>' {
                self.i += 1;
                break;
            }
            if c == b'/' {
                if self.i + 1 < self.b.len() && self.b[self.i + 1] == b'>' {
                    self.i += 2;
                    break;
                }
                return Err(());
            }
            let astart = self.i;
            while self.i < self.b.len() {
                let ac = self.b[self.i];
                if is_ws(ac) || ac == b'/' || ac == b'>' || ac == b'=' {
                    break;
                }
                self.i += 1;
            }
            if self.i == astart {
                return Err(());
            }
            let aname = self.s[astart..self.i].to_ascii_lowercase();
            let after_name = self.i;
            while self.i < self.b.len() && is_ws(self.b[self.i]) {
                self.i += 1;
            }
            let mut aval = String::new();
            if self.i < self.b.len() && self.b[self.i] == b'=' {
                self.i += 1;
                while self.i < self.b.len() && is_ws(self.b[self.i]) {
                    self.i += 1;
                }
                if self.i >= self.b.len() {
                    return Err(());
                }
                if self.b[self.i] == b'"' || self.b[self.i] == b'\'' {
                    let q = self.b[self.i];
                    self.i += 1;
                    let vs = self.i;
                    while self.i < self.b.len() && self.b[self.i] != q {
                        self.i += 1;
                    }
                    if self.i >= self.b.len() {
                        return Err(());
                    }
                    aval = self.s[vs..self.i].to_string();
                    self.i += 1;
                } else {
                    let vs = self.i;
                    while self.i < self.b.len()
                        && !is_ws(self.b[self.i])
                        && self.b[self.i] != b'>'
                    {
                        self.i += 1;
                    }
                    if self.i == vs {
                        return Err(());
                    }
                    aval = self.s[vs..self.i].to_string();
                }
            } else {
                self.i = after_name;
            }
            if !attrs.iter().any(|(k, _)| k == &aname) {
                attrs.push((aname, aval));
            }
        }
        Ok(Tok::Start { name, attrs })
    }

    fn parse_end_tag(&mut self) -> Result<Tok, ()> {
        self.i += 2; // </
        let ns = self.i;
        while self.i < self.b.len() {
            let c = self.b[self.i];
            if is_ws(c) || c == b'/' || c == b'>' {
                break;
            }
            if c == b'<' {
                return Err(());
            }
            self.i += 1;
        }
        if self.i == ns {
            return Err(());
        }
        let raw_name = &self.s[ns..self.i];
        if !valid_tag_name(raw_name.as_bytes()) {
            return Err(());
        }
        let name = raw_name.to_ascii_lowercase();
        // 跳过属性直到 `>`
        while self.i < self.b.len() && self.b[self.i] != b'>' {
            self.i += 1;
        }
        if self.i >= self.b.len() {
            return Err(());
        }
        self.i += 1;
        Ok(Tok::End { name })
    }

    // ---- 输出与栈操作 ----

    fn emit_start(&mut self, name: &str, attrs: &[(String, String)]) {
        let off = self.out.len();
        self.attrs.insert(off, attrs.to_vec());
        self.out.push('<');
        self.out.push_str(name);
        self.out.push('>');
    }

    fn emit_end(&mut self, name: &str) {
        self.out.push_str("</");
        self.out.push_str(name);
        self.out.push('>');
    }

    fn push_el(&mut self, name: &str, attrs: &[(String, String)], fmt: Option<u32>) {
        self.emit_start(name, attrs);
        self.stack.push(Open {
            name: name.to_string(),
            fmt,
        });
    }

    fn pop_one(&mut self) -> Option<Open> {
        let top = self.stack.pop()?;
        self.emit_end(&top.name);
        if top.name == "td" || top.name == "th" {
            self.clear_active_to_marker();
        }
        Some(top)
    }

    fn pop_to_idx(&mut self, idx: usize) {
        while self.stack.len() > idx {
            let top = self.stack.pop().unwrap();
            self.emit_end(&top.name);
            if top.name == "td" || top.name == "th" {
                self.clear_active_to_marker();
            }
        }
    }

    fn clear_active_to_marker(&mut self) {
        while let Some(a) = self.active.pop() {
            if matches!(a, Active::Marker) {
                break;
            }
        }
    }

    fn remove_active_id(&mut self, id: u32) {
        if let Some(pos) = self.active.iter().position(|a| match a {
            Active::Fmt(f) => f.id == id,
            _ => false,
        }) {
            self.active.remove(pos);
        }
    }

    fn active_has_name(&self, name: &str) -> bool {
        for a in self.active.iter().rev() {
            match a {
                Active::Marker => return false,
                Active::Fmt(f) => {
                    if f.name == name {
                        return true;
                    }
                }
            }
        }
        false
    }

    fn last_active_for_name(&self, name: &str) -> Option<u32> {
        for a in self.active.iter().rev() {
            match a {
                Active::Marker => return None,
                Active::Fmt(f) => {
                    if f.name == name {
                        return Some(f.id);
                    }
                }
            }
        }
        None
    }

    fn reconstruct_active(&mut self) {
        if self.active.is_empty() {
            return;
        }
        // 从后往前找第一个仍在栈里的条目或 marker
        let mut idx = self.active.len();
        let mut start = 0usize;
        loop {
            if idx == 0 {
                start = 0;
                break;
            }
            idx -= 1;
            match &self.active[idx] {
                Active::Marker => {
                    start = idx + 1;
                    break;
                }
                Active::Fmt(f) => {
                    let id = f.id;
                    if self.stack.iter().any(|o| o.fmt == Some(id)) {
                        start = idx + 1;
                        break;
                    }
                }
            }
        }
        for k in start..self.active.len() {
            let (id, name, attrs) = match &self.active[k] {
                Active::Fmt(f) => (f.id, f.name.clone(), f.attrs.clone()),
                _ => continue,
            };
            if self.stack.iter().any(|o| o.fmt == Some(id)) {
                continue;
            }
            self.push_el(&name, &attrs, Some(id));
        }
    }

    fn add_formatting(&mut self, name: &str, attrs: &[(String, String)]) {
        // Noah's Ark：最后一个 marker 之后，同名同属性的条目最多 3 个
        let mut matches: Vec<u32> = Vec::new();
        for a in self.active.iter().rev() {
            match a {
                Active::Marker => break,
                Active::Fmt(f) => {
                    if f.name == name && f.attrs == attrs {
                        matches.push(f.id);
                        if matches.len() == 3 {
                            break;
                        }
                    }
                }
            }
        }
        if matches.len() == 3 {
            let oldest = *matches.last().unwrap();
            self.remove_active_id(oldest);
        }
        let id = self.next_fmt_id;
        self.next_fmt_id += 1;
        self.active.push(Active::Fmt(ActiveFmt {
            id,
            name: name.to_string(),
            attrs: attrs.to_vec(),
        }));
        self.push_el(name, attrs, Some(id));
    }

    // ---- 作用域辅助 ----

    fn find_last(&self, name: &str) -> Option<usize> {
        self.stack.iter().rposition(|o| o.name == name)
    }

    fn in_scope(&self, name: &str, variant: &str) -> bool {
        for o in self.stack.iter().rev() {
            if o.name == name {
                return true;
            }
            let barrier = match variant {
                "button" => SCOPE_BARRIER.contains(&o.name.as_str()) || o.name == "button",
                "list" => {
                    SCOPE_BARRIER.contains(&o.name.as_str())
                        || o.name == "ol"
                        || o.name == "ul"
                }
                "table" => o.name == "html" || o.name == "table",
                "select" => o.name != "optgroup" && o.name != "option",
                _ => SCOPE_BARRIER.contains(&o.name.as_str()),
            };
            if barrier {
                return false;
            }
        }
        false
    }

    fn has_p_button_scope(&self) -> bool {
        self.in_scope("p", "button")
    }

    fn close_p(&mut self) {
        if let Some(idx) = self.find_last("p") {
            if self.in_scope("p", "button") {
                self.pop_to_idx(idx);
            }
        }
    }

    /// 当前最深的相关表元素（推断插入模式）。
    fn table_mode(&self) -> Option<&str> {
        for o in self.stack.iter().rev() {
            if TABLE_RELATED.contains(&o.name.as_str()) {
                return Some(o.name.as_str());
            }
        }
        None
    }

    fn select_mode(&self) -> bool {
        // select 比最近的表元素更深（或没有表元素）时处于 select / select-in-table 模式
        let mut found_select = false;
        for o in self.stack.iter().rev() {
            if o.name == "select" {
                found_select = true;
                break;
            }
            if TABLE_RELATED.contains(&o.name.as_str()) {
                return false;
            }
        }
        found_select
    }

    fn deepest_cell(&self) -> Option<usize> {
        for (idx, o) in self.stack.iter().enumerate().rev() {
            if o.name == "td" || o.name == "th" {
                return Some(idx);
            }
            if o.name == "table" {
                return None;
            }
        }
        None
    }

    fn close_cell(&mut self) {
        if let Some(idx) = self.deepest_cell() {
            self.pop_to_idx(idx);
        }
    }

    fn close_to_table_ctx(&mut self) {
        while let Some(top) = self.stack.last() {
            if top.name == "table" || top.name == "html" {
                break;
            }
            self.pop_one();
        }
    }

    // ---- 原始文本元素 ----

    fn emit_raw_element(
        &mut self,
        name: &str,
        attrs: &[(String, String)],
        rawtext: bool,
    ) -> Result<(), ()> {
        self.push_el(name, attrs, None);
        let s_all = self.s;
        let b = self.b;
        let n = b.len();
        let name_b = name.as_bytes();
        let mut k = self.i;
        let mut found: Option<(usize, usize)> = None;
        while k + 2 + name_b.len() <= n {
            if b[k] == b'<' && b[k + 1] == b'/' {
                let seg = &b[k + 2..k + 2 + name_b.len()];
                if seg.eq_ignore_ascii_case(name_b) {
                    let m = k + 2 + name_b.len();
                    if m < n && (is_ws(b[m]) || b[m] == b'>' || b[m] == b'/') {
                        let mut j = m;
                        let mut bad = false;
                        while j < n && b[j] != b'>' {
                            if !is_ws(b[j]) && b[j] != b'/' {
                                bad = true;
                                break;
                            }
                            j += 1;
                        }
                        if bad || j >= n {
                            return Err(());
                        }
                        found = Some((k, j + 1));
                        break;
                    }
                }
            }
            k += 1;
        }
        let Some((cstart, cend)) = found else {
            return Err(());
        };
        let content = &s_all[self.i..cstart];
        let mut content_str = content;
        if self.drop_newline && content_str.starts_with('\n') {
            content_str = &content_str[1..];
        }
        self.drop_newline = false;
        if rawtext {
            if content_str.contains(LT_SENTINEL) {
                return Err(());
            }
            for ch in content_str.chars() {
                if ch == '<' {
                    self.out.push(LT_SENTINEL);
                } else {
                    self.out.push(ch);
                }
            }
        } else {
            // title / textarea（RCDATA）：`<` 转义，实体留给 build_doc 解码
            for ch in content_str.chars() {
                if ch == '<' {
                    self.out.push_str("&lt;");
                } else {
                    self.out.push(ch);
                }
            }
        }
        self.i = cend;
        self.pop_one();
        Ok(())
    }

    // ---- 文本 ----

    fn handle_text(&mut self, text: String) -> Result<(), ()> {
        if text.is_empty() {
            return Ok(());
        }
        if self.after_body || self.after_html {
            if is_ws_str(&text) {
                // AfterBody / AfterAfterBody 的空白委托给 in body → 落到 body 里
                if self.stack.len() <= 1 {
                    return Err(());
                }
                if self.after_html {
                    self.reconstruct_active();
                }
                self.emit_text_raw(&text);
                return Ok(());
            }
            self.after_body = false;
            self.after_html = false;
        }
        let whitespace = is_ws_str(&text);
        if !self.saw_html {
            if whitespace {
                return Ok(());
            }
            return Err(());
        }
        let top = self.stack.last().map(|o| o.name.as_str()).unwrap_or("");
        if top == "html" {
            if !self.saw_head {
                // before head：空白忽略
                if whitespace {
                    return Ok(());
                }
                return Err(());
            }
            if !self.saw_body {
                // after head：空白会成为 html 的子文本节点；非空白触发隐式 body
                if whitespace {
                    self.out.push_str(&text);
                    return Ok(());
                }
                return Err(());
            }
            return Err(());
        }
        if top == "head" {
            if whitespace {
                self.out.push_str(&text);
                return Ok(());
            }
            return Err(());
        }
        if !self.saw_body {
            return Err(());
        }
        // select 模式：直接插入文本（不重建格式元素）
        if self.select_mode() {
            if self.drop_newline && self.stack.last().map(|o| o.name == "textarea").unwrap_or(false) {
                // 不会发生（textarea 走原始文本）
            }
            self.emit_text_raw(&text);
            return Ok(());
        }
        let tm = self.table_mode();
        if let Some(mode) = tm {
            if matches!(mode, "table" | "thead" | "tbody" | "tfoot" | "tr" | "colgroup") {
                if whitespace {
                    self.out.push_str(&text);
                    return Ok(());
                }
                // foster parenting：本归一化器不模拟
                return Err(());
            }
            if matches!(mode, "caption" | "td" | "th") {
                // 正常 in body 文本流程
            } else {
                return Err(());
            }
        }
        self.handle_text_in_body(&text)
    }

    fn handle_text_in_body(&mut self, text: &str) -> Result<(), ()> {
        let mut data = text;
        if self.drop_newline {
            self.drop_newline = false;
            if data.starts_with('\n') {
                let top = self.stack.last().map(|o| o.name.as_str()).unwrap_or("");
                if matches!(top, "pre" | "listing") {
                    data = &data[1..];
                }
            }
        }
        if data.is_empty() {
            return Ok(());
        }
        self.reconstruct_active();
        self.emit_text_raw(data);
        Ok(())
    }

    fn emit_text_raw(&mut self, s: &str) {
        for ch in s.chars() {
            if ch == '<' {
                self.out.push_str("&lt;");
            } else {
                self.out.push(ch);
            }
        }
    }

    // ---- 结点分派 ----

    fn handle_comment(&mut self, data: String) -> Result<(), ()> {
        self.drop_newline = false;
        if self.after_body || self.after_html {
            return Err(());
        }
        if !self.saw_html {
            // 文档级注释（html 之前）：规则不会查询注释节点，直接丢弃
            return Ok(());
        }
        if self.stack.is_empty() {
            return Err(());
        }
        self.out.push_str("<!--");
        self.out.push_str(&data);
        self.out.push_str("-->");
        Ok(())
    }

    fn close_select(&mut self) {
        if let Some(idx) = self.find_last("select") {
            self.pop_to_idx(idx);
        }
    }

    fn handle_start(
        &mut self,
        name: String,
        attrs: Vec<(String, String)>,
        is_image: bool,
    ) -> Result<(), ()> {
        self.drop_newline = false;
        if self.after_body || self.after_html {
            self.after_body = false;
            self.after_html = false;
        }
        let _ = is_image;
        if REJECT_TAGS.contains(&name.as_str()) {
            return Err(());
        }
        if name == "html" {
            if self.saw_html || !self.stack.is_empty() {
                return Err(());
            }
            self.saw_html = true;
            self.push_el("html", &attrs, None);
            return Ok(());
        }
        if name == "head" {
            if self.saw_head
                || self.stack.len() != 1
                || self.stack[0].name != "html"
            {
                return Err(());
            }
            self.saw_head = true;
            self.push_el("head", &attrs, None);
            return Ok(());
        }
        if name == "body" {
            if self.saw_body {
                return Err(());
            }
            if self.stack.len() != 1 || self.stack[0].name != "html" || !self.saw_head {
                return Err(());
            }
            self.saw_body = true;
            self.push_el("body", &attrs, None);
            return Ok(());
        }
        if self.stack.is_empty() {
            return Err(());
        }
        let top = self.stack.last().unwrap().name.clone();
        if top == "html" {
            return Err(());
        }
        if top == "head" {
            if !HEAD_ONLY.contains(&name.as_str()) {
                return Err(());
            }
            if name == "base" || name == "link" || name == "meta" {
                self.emit_start(&name, &attrs);
                return Ok(());
            }
            let rawtext = name != "title";
            return self.emit_raw_element(&name, &attrs, rawtext);
        }
        if !self.saw_body {
            return Err(());
        }

        // select 模式优先于表模式判断
        if self.select_mode() {
            let tm = self.table_mode().is_some();
            if tm && matches!(name.as_str(), "caption" | "table" | "tbody" | "tfoot" | "thead" | "tr" | "td" | "th") {
                self.close_select();
                return self.handle_start(name, attrs, is_image);
            }
            match name.as_str() {
                "option" => {
                    if self.stack.last().map(|o| o.name == "option").unwrap_or(false) {
                        self.pop_one();
                    }
                    self.push_el("option", &attrs, None);
                    return Ok(());
                }
                "optgroup" => {
                    if self.stack.last().map(|o| o.name == "option").unwrap_or(false) {
                        self.pop_one();
                    }
                    if self.stack.last().map(|o| o.name == "optgroup").unwrap_or(false) {
                        self.pop_one();
                    }
                    self.push_el("optgroup", &attrs, None);
                    return Ok(());
                }
                "select" => {
                    self.close_select();
                    return Ok(());
                }
                "input" | "textarea" | "keygen" => {
                    self.close_select();
                    return self.handle_start(name, attrs, is_image);
                }
                "script" => {
                    return self.emit_raw_element("script", &attrs, true);
                }
                _ => {
                    // in select 会忽略其他起止标签
                    return Ok(());
                }
            }
        }

        // 表相关模式
        let tm_owned = self.table_mode().map(|s| s.to_string());
        if let Some(mode) = tm_owned {
            match mode.as_str() {
                "table" => {
                    if name == "style" || name == "script" {
                        return self.emit_raw_element(&name, &attrs, true);
                    }
                    match name.as_str() {
                        "caption" => {
                            self.push_el("caption", &attrs, None);
                            self.active.push(Active::Marker);
                            return Ok(());
                        }
                        "colgroup" | "thead" | "tbody" | "tfoot" => {
                            self.push_el(&name, &attrs, None);
                            return Ok(());
                        }
                        "col" => {
                            self.emit_start("colgroup", &[]);
                            self.stack.push(Open {
                                name: "colgroup".to_string(),
                                fmt: None,
                            });
                            self.emit_start("col", &attrs);
                            return Ok(());
                        }
                        "tr" | "td" | "th" => {
                            self.emit_start("tbody", &[]);
                            self.stack.push(Open {
                                name: "tbody".to_string(),
                                fmt: None,
                            });
                            return self.handle_start(name, attrs, is_image);
                        }
                        "table" => {
                            // 遇到内嵌同名 table：关闭当前 table 后重新处理
                            if let Some(idx) = self.find_last("table") {
                                self.pop_to_idx(idx);
                            }
                            return self.handle_start(name, attrs, is_image);
                        }
                        "input" => {
                            let hidden = attrs
                                .iter()
                                .any(|(k, v)| k == "type" && v.eq_ignore_ascii_case("hidden"));
                            if hidden {
                                self.emit_start("input", &attrs);
                                return Ok(());
                            }
                            return Err(());
                        }
                        _ => return Err(()),
                    }
                }
                "thead" | "tbody" | "tfoot" => {
                    if name == "style" || name == "script" {
                        return self.emit_raw_element(&name, &attrs, true);
                    }
                    match name.as_str() {
                        "tr" => {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.push_el("tr", &attrs, None);
                            return Ok(());
                        }
                        "td" | "th" => {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.emit_start("tr", &[]);
                            self.stack.push(Open {
                                name: "tr".to_string(),
                                fmt: None,
                            });
                            return self.handle_start(name, attrs, is_image);
                        }
                        "caption" | "col" | "colgroup" | "tbody" | "tfoot" | "thead" => {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.pop_one(); // 弹出当前 section
                            return self.handle_start(name, attrs, is_image);
                        }
                        "table" => {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.pop_one();
                            return self.handle_start(name, attrs, is_image);
                        }
                        _ => return Err(()),
                    }
                }
                "tr" => {
                    if name == "style" || name == "script" {
                        return self.emit_raw_element(&name, &attrs, true);
                    }
                    match name.as_str() {
                        "td" | "th" => {
                            // clear stack back to row context
                            while let Some(o) = self.stack.last() {
                                if o.name == "tr" || o.name == "html" {
                                    break;
                                }
                                self.pop_one();
                            }
                            self.push_el(&name, &attrs, None);
                            self.active.push(Active::Marker);
                            return Ok(());
                        }
                        "caption" | "col" | "colgroup" | "tbody" | "tfoot" | "thead"
                        | "tr" | "table" => {
                            if !self.in_scope("tr", "table") {
                                return Ok(());
                            }
                            while let Some(o) = self.stack.last() {
                                if o.name == "tr" || o.name == "html" {
                                    break;
                                }
                                self.pop_one();
                            }
                            self.pop_one(); // tr
                            return self.handle_start(name, attrs, is_image);
                        }
                        _ => return Err(()),
                    }
                }
                "td" | "th" => {
                    if matches!(
                        name.as_str(),
                        "caption" | "col" | "colgroup" | "tbody" | "td" | "tfoot" | "th"
                            | "thead" | "tr"
                    ) {
                        self.close_cell();
                        return self.handle_start(name, attrs, is_image);
                    }
                    // 其他标签按 in body 处理（包括嵌套 table）
                }
                "caption" => {
                    if matches!(
                        name.as_str(),
                        "caption" | "col" | "colgroup" | "tbody" | "td" | "tfoot" | "th"
                            | "thead" | "tr"
                    ) {
                        self.pop_caption();
                        return self.handle_start(name, attrs, is_image);
                    }
                    // 其他按 in body
                }
                "colgroup" => {
                    if name == "col" {
                        self.emit_start("col", &attrs);
                        return Ok(());
                    }
                    // 关闭 colgroup 后重新处理
                    if let Some(idx) = self.find_last("colgroup") {
                        self.pop_to_idx(idx);
                    }
                    return self.handle_start(name, attrs, is_image);
                }
                _ => return Err(()),
            }
        }

        // ---- 普通 InBody ----
        // 表结构标签在 body 中被忽略
        if TABLE_STRUCT.contains(&name.as_str()) {
            return Ok(());
        }
        if name == "head" {
            return Ok(());
        }
        if name == "base" || name == "link" || name == "meta" {
            self.emit_start(&name, &attrs);
            return Ok(());
        }
        if name == "title" || name == "style" || name == "script" {
            let rawtext = name != "title";
            return self.emit_raw_element(&name, &attrs, rawtext);
        }
        if name == "body" || name == "frameset" {
            return Err(());
        }
        if matches!(name.as_str(), "applet" | "marquee" | "object") {
            // html5lib startTagAppletMarqueeObject：重建格式化元素、入栈、压 marker
            self.reconstruct_active();
            self.push_el(&name, &attrs, None);
            self.active.push(Active::Marker);
            return Ok(());
        }
        if BLOCK_CLOSE_P.contains(&name.as_str()) {
            self.close_p();
            self.push_el(&name, &attrs, None);
            return Ok(());
        }
        if name == "pre" {
            self.close_p();
            self.push_el("pre", &attrs, None);
            self.drop_newline = true;
            return Ok(());
        }
        if is_heading(&name) {
            self.close_p();
            if self.stack.last().map(|o| is_heading(&o.name)).unwrap_or(false) {
                self.pop_one();
            }
            self.push_el(&name, &attrs, None);
            return Ok(());
        }
        if name == "form" {
            if self.stack.iter().any(|o| o.name == "form") {
                // html5lib 忽略嵌套 form 起始标签
                return Ok(());
            }
            self.close_p();
            self.push_el("form", &attrs, None);
            return Ok(());
        }
        if name == "li" || name == "dd" || name == "dt" {
            self.close_list_item_for(&name);
            self.close_p();
            self.push_el(&name, &attrs, None);
            return Ok(());
        }
        if name == "a" {
            if self.active_has_name("a") {
                self.end_formatting("a")?;
                if let Some(id) = self.last_active_for_name("a") {
                    self.remove_active_id(id);
                }
            }
            self.reconstruct_active();
            self.add_formatting("a", &attrs);
            return Ok(());
        }
        if is_formatting(&name) {
            if name == "nobr" {
                self.reconstruct_active();
                if self.in_scope("nobr", "") {
                    self.end_formatting("nobr")?;
                    self.reconstruct_active();
                }
                self.add_formatting("nobr", &attrs);
                return Ok(());
            }
            self.reconstruct_active();
            self.add_formatting(&name, &attrs);
            return Ok(());
        }
        if name == "button" {
            if self.in_scope("button", "") {
                self.end_block_simple("button");
                return self.handle_start(name, attrs, is_image);
            }
            self.reconstruct_active();
            self.push_el("button", &attrs, None);
            return Ok(());
        }
        if name == "table" {
            if !self.is_quirks() {
                self.close_p();
            }
            self.push_el("table", &attrs, None);
            return Ok(());
        }
        if matches!(name.as_str(), "area" | "br" | "embed" | "img" | "wbr") {
            self.reconstruct_active();
            self.emit_start(&name, &attrs);
            return Ok(());
        }
        if matches!(name.as_str(), "param" | "source" | "track") {
            self.emit_start(&name, &attrs);
            return Ok(());
        }
        if name == "input" {
            self.reconstruct_active();
            self.emit_start("input", &attrs);
            return Ok(());
        }
        if name == "hr" {
            self.close_p();
            self.emit_start("hr", &attrs);
            return Ok(());
        }
        if name == "textarea" {
            self.push_el("textarea", &attrs, None);
            self.drop_newline = true;
            // 直接解析 RCDATA 内容
            let b = self.b;
            let n = b.len();
            let mut k = self.i;
            let mut found: Option<(usize, usize)> = None;
            while k + 2 + 8 <= n {
                if b[k] == b'<' && b[k + 1] == b'/' {
                    let seg = &b[k + 2..k + 10];
                    if seg.eq_ignore_ascii_case(b"textarea") {
                        let m = k + 10;
                        if m < n && (is_ws(b[m]) || b[m] == b'>' || b[m] == b'/') {
                            let mut j = m;
                            let mut bad = false;
                            while j < n && b[j] != b'>' {
                                if !is_ws(b[j]) && b[j] != b'/' {
                                    bad = true;
                                    break;
                                }
                                j += 1;
                            }
                            if bad || j >= n {
                                return Err(());
                            }
                            found = Some((k, j + 1));
                            break;
                        }
                    }
                }
                k += 1;
            }
            let Some((cstart, cend)) = found else {
                return Err(());
            };
            let s_all = self.s;
            let mut content = &s_all[self.i..cstart];
            if self.drop_newline && content.starts_with('\n') {
                content = &content[1..];
            }
            self.drop_newline = false;
            for ch in content.chars() {
                if ch == '<' {
                    self.out.push_str("&lt;");
                } else {
                    self.out.push(ch);
                }
            }
            self.i = cend;
            self.pop_one();
            return Ok(());
        }
        if name == "select" {
            self.reconstruct_active();
            self.push_el("select", &attrs, None);
            return Ok(());
        }
        if name == "option" || name == "optgroup" {
            if self.stack.last().map(|o| o.name == "option").unwrap_or(false) {
                self.pop_one();
            }
            self.reconstruct_active();
            self.push_el(&name, &attrs, None);
            return Ok(());
        }
        // 普通内联/自定义标签
        self.reconstruct_active();
        self.push_el(&name, &attrs, None);
        Ok(())
    }

    
    fn pop_back_to_ctx(&mut self, stops: &[&str]) {
        while let Some(top) = self.stack.last() {
            if stops.contains(&top.name.as_str()) || top.name == "html" {
                break;
            }
            self.pop_one();
        }
    }

    fn pop_caption(&mut self) {
        if let Some(idx) = self.find_last("caption") {
            if self.in_scope("caption", "") {
                self.pop_to_idx(idx);
                self.clear_active_to_marker();
            }
        }
    }

    fn is_quirks(&self) -> bool {
        !self.saw_doctype_ok
    }

    fn close_list_item_for(&mut self, new_name: &str) {
        let stop: &[&str] = match new_name {
            "li" => &["li"],
            _ => &["dt", "dd"],
        };
        let mut target: Option<String> = None;
        for o in self.stack.iter().rev() {
            if stop.contains(&o.name.as_str()) {
                target = Some(o.name.clone());
                break;
            }
            if is_special(&o.name) && !matches!(o.name.as_str(), "address" | "div" | "p") {
                break;
            }
        }
        if let Some(t) = target {
            self.end_list_item(&t);
        }
    }

    fn end_list_item(&mut self, name: &str) {
        let variant = if name == "li" { "list" } else { "" };
        if !self.in_scope(name, variant) {
            return;
        }
        if let Some(idx) = self.stack.iter().rposition(|o| o.name == name) {
            self.pop_to_idx(idx);
        }
    }

    fn end_block_simple(&mut self, name: &str) {
        if !self.in_scope(name, "") {
            return;
        }
        if let Some(idx) = self.stack.iter().rposition(|o| o.name == name) {
            self.pop_to_idx(idx);
        }
    }

    fn end_formatting(&mut self, name: &str) -> Result<(), ()> {
        let Some(id) = self.last_active_for_name(name) else {
            return Ok(());
        };
        let Some(idx) = self
            .stack
            .iter()
            .rposition(|o| o.fmt == Some(id) && o.name == name)
        else {
            // 不在栈里：从 active 移除
            self.remove_active_id(id);
            return Ok(());
        };
        if !self.in_scope(name, "") {
            return Ok(());
        }
        // 检查 furthest block
        for o in self.stack[idx + 1..].iter() {
            if is_special(&o.name) {
                // 带 furthest block 的 adoption agency：不模拟，交回 Dart
                return Err(());
            }
        }
        self.pop_to_idx(idx);
        self.remove_active_id(id);
        Ok(())
    }

    fn handle_end(&mut self, name: String) -> Result<(), ()> {
        if self.after_body || self.after_html {
            self.after_body = false;
            self.after_html = false;
        }
        if self.stack.is_empty() || !self.saw_body {
            if name == "head" {
                if let Some(idx) = self.find_last("head") {
                    self.pop_to_idx(idx);
                    return Ok(());
                }
            }
            return Ok(());
        }

        if self.select_mode() {
            let tm = self.table_mode().is_some();
            if tm && matches!(name.as_str(), "caption" | "table" | "tbody" | "tfoot" | "thead" | "tr" | "td" | "th") {
                if self.in_scope(&name, "table") {
                    self.close_select();
                    return self.handle_end(name);
                }
                return Ok(());
            }
            match name.as_str() {
                "option" => {
                    if self.stack.last().map(|o| o.name == "option").unwrap_or(false) {
                        self.pop_one();
                    }
                    return Ok(());
                }
                "optgroup" => {
                    if self.stack.last().map(|o| o.name == "option").unwrap_or(false)
                        && self.stack.len() >= 2
                        && self.stack[self.stack.len() - 2].name == "optgroup"
                    {
                        self.pop_one();
                    }
                    if self.stack.last().map(|o| o.name == "optgroup").unwrap_or(false) {
                        self.pop_one();
                    }
                    return Ok(());
                }
                "select" => {
                    if self.in_scope("select", "select") {
                        self.close_select();
                    }
                    return Ok(());
                }
                _ => return Ok(()),
            }
        }

        let tm_owned = self.table_mode().map(|s| s.to_string());
        if let Some(mode) = tm_owned {
            match mode.as_str() {
                "table" => {
                    if name == "table" {
                        if self.in_scope("table", "table") {
                            if let Some(idx) = self.find_last("table") {
                                self.pop_to_idx(idx);
                            }
                        }
                        return Ok(());
                    }
                    if matches!(
                        name.as_str(),
                        "body" | "caption" | "col" | "colgroup" | "html" | "tbody" | "td"
                            | "tfoot" | "th" | "thead" | "tr"
                    ) {
                        return Ok(());
                    }
                    // html5lib 会 foster parenting 后按 in body 处理，不模拟
                    return Err(());
                }
                "thead" | "tbody" | "tfoot" => {
                    if TBODY_SECTION.contains(&name.as_str()) {
                        if self.in_scope(&name, "table") {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.pop_one();
                        }
                        return Ok(());
                    }
                    if name == "table" {
                        if self.in_scope("tbody", "table")
                            || self.in_scope("thead", "table")
                            || self.in_scope("tfoot", "table")
                        {
                            self.pop_back_to_ctx(TBODY_SECTION);
                            self.pop_one();
                            return self.handle_end("table".to_string());
                        }
                        return Ok(());
                    }
                    if matches!(
                        name.as_str(),
                        "body" | "caption" | "col" | "colgroup" | "html" | "td" | "th" | "tr"
                    ) {
                        return Ok(());
                    }
                    return Err(());
                }
                "tr" => {
                    if name == "tr" {
                        if self.in_scope("tr", "table") {
                            while let Some(o) = self.stack.last() {
                                if o.name == "tr" || o.name == "html" {
                                    break;
                                }
                                self.pop_one();
                            }
                            self.pop_one();
                        }
                        return Ok(());
                    }
                    if name == "table" || TBODY_SECTION.contains(&name.as_str()) {
                        if name == "table" {
                            if self.in_scope("tr", "table") {
                                while let Some(o) = self.stack.last() {
                                    if o.name == "tr" || o.name == "html" {
                                        break;
                                    }
                                    self.pop_one();
                                }
                                self.pop_one();
                                return self.handle_end("table".to_string());
                            }
                            return Ok(());
                        }
                        if self.in_scope(&name, "table") {
                            if self.in_scope("tr", "table") {
                                while let Some(o) = self.stack.last() {
                                    if o.name == "tr" || o.name == "html" {
                                        break;
                                    }
                                    self.pop_one();
                                }
                                self.pop_one();
                                return self.handle_end(name);
                            }
                        }
                        return Ok(());
                    }
                    if matches!(
                        name.as_str(),
                        "body" | "caption" | "col" | "colgroup" | "html" | "td" | "th"
                    ) {
                        return Ok(());
                    }
                    return Err(());
                }
                "td" | "th" => {
                    if name == "td" || name == "th" {
                        if let Some(idx) = self.deepest_cell() {
                            if self.stack[idx].name == name {
                                self.pop_to_idx(idx);
                            }
                        }
                        return Ok(());
                    }
                    if matches!(name.as_str(), "table" | "tbody" | "tfoot" | "thead" | "tr") {
                        if self.in_scope(&name, "table") {
                            self.close_cell();
                            return self.handle_end(name);
                        }
                        return Ok(());
                    }
                    if matches!(name.as_str(), "body" | "caption" | "col" | "colgroup" | "html") {
                        return Ok(());
                    }
                    // 否则按 in body
                }
                "caption" => {
                    if name == "caption" {
                        self.pop_caption();
                        return Ok(());
                    }
                    if name == "table" {
                        if self.in_scope("caption", "") {
                            self.pop_caption();
                            return self.handle_end(name);
                        }
                        return Ok(());
                    }
                    if matches!(
                        name.as_str(),
                        "body" | "col" | "colgroup" | "html" | "tbody" | "td" | "tfoot" | "th"
                            | "thead" | "tr"
                    ) {
                        return Ok(());
                    }
                }
                "colgroup" => {
                    if name == "colgroup" {
                        if let Some(idx) = self.find_last("colgroup") {
                            let in_tbl = self.in_scope("colgroup", "");
                            if in_tbl {
                                self.pop_to_idx(idx);
                            }
                        }
                        return Ok(());
                    }
                    if name == "col" {
                        return Ok(());
                    }
                    if let Some(idx) = self.find_last("colgroup") {
                        self.pop_to_idx(idx);
                    }
                    return self.handle_end(name);
                }
                _ => return Err(()),
            }
        }

        // ---- InBody 结束标签 ----
        if name == "html" {
            if self.saw_body {
                self.after_html = true;
            }
            return Ok(());
        }
        if name == "body" {
            if self.saw_body {
                self.after_body = true;
            }
            return Ok(());
        }
        if name == "br" {
            self.reconstruct_active();
            self.emit_start("br", &[]);
            return Ok(());
        }
        if name == "p" {
            if !self.has_p_button_scope() {
                self.emit_start("p", &[]);
                self.emit_end("p");
                return Ok(());
            }
            if let Some(idx) = self.find_last("p") {
                self.pop_to_idx(idx);
            }
            return Ok(());
        }
        if name == "form" {
            if let Some(idx) = self.find_last("form") {
                // 若 form 不是栈顶或被特殊元素挡住，结构性差异交给回落
                if idx + 1 < self.stack.len() {
                    return Err(());
                }
                self.pop_to_idx(idx);
            }
            return Ok(());
        }
        if name == "li" || name == "dd" || name == "dt" {
            self.end_list_item(&name);
            return Ok(());
        }
        if is_heading(&name) {
            let mut target: Option<usize> = None;
            for (idx, o) in self.stack.iter().enumerate().rev() {
                if is_heading(&o.name) {
                    target = Some(idx);
                    break;
                }
                if SCOPE_BARRIER.contains(&o.name.as_str()) {
                    break;
                }
            }
            if let Some(idx) = target {
                self.pop_to_idx(idx);
            }
            return Ok(());
        }
        if matches!(name.as_str(), "applet" | "marquee" | "object") {
            if !self.in_scope(&name, "") {
                return Ok(());
            }
            if let Some(idx) = self.stack.iter().rposition(|o| o.name == name) {
                self.pop_to_idx(idx);
            }
            self.clear_active_to_marker();
            return Ok(());
        }
        if is_formatting(&name) {
            return self.end_formatting(&name);
        }
        if matches!(
            name.as_str(),
            "address" | "article" | "aside" | "blockquote" | "button" | "center" | "details"
                | "dir" | "div" | "dl" | "fieldset" | "figcaption" | "figure" | "footer"
                | "header" | "hgroup" | "menu" | "nav" | "ol" | "pre" | "section"
                | "summary" | "ul"
        ) {
            self.end_block_simple(&name);
            if name == "pre" {
                self.drop_newline = false;
            }
            return Ok(());
        }
        // 其他结束标签（endTagOther）：遇到 special 元素停止
        for (idx, o) in self.stack.iter().enumerate().rev() {
            if o.name == name {
                self.pop_to_idx(idx);
                return Ok(());
            }
            if is_special(&o.name) {
                return Ok(());
            }
        }
        Ok(())
    }

    // ---- 主循环 ----

    fn run(mut self) -> Result<(String, HashMap<usize, Vec<(String, String)>>), ()> {
        loop {
            let tok = self.next_token()?;
            let Some(tok) = tok else { break };
            match tok {
                Tok::Text(t) => self.handle_text(t)?,
                Tok::Comment(c) => self.handle_comment(c)?,
                Tok::Doctype(ok) => {
                    if self.saw_html {
                        // html 之后的 doctype 被忽略
                    } else {
                        self.saw_doctype_ok = ok;
                    }
                }
                Tok::Start { name, attrs } => {
                    let is_image = name == "image";
                    let name = if is_image { "img".to_string() } else { name };
                    self.handle_start(name, attrs, is_image)?;
                }
                Tok::End { name } => self.handle_end(name)?,
            }
        }
        // EOF：补齐所有未闭合标签（html5lib 自动闭合，但树结构等价）
        while let Some(o) = self.stack.pop() {
            self.emit_end(&o.name);
        }
        if !self.saw_html || !self.saw_body {
            return Err(());
        }
        Ok((self.out, self.attrs))
    }
}

/// 归一化入口。失败返回 None（Dart 侧回落 package:html）。
pub fn normalize(input: &str) -> Option<Normalized> {
    if input.len() > u32::MAX as usize {
        return None;
    }
    let n = Norm::new(input);
    match n.run() {
        Ok((html, attrs)) => Some(Normalized { html, attrs }),
        Err(()) => None,
    }
}