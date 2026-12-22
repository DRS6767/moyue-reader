//! Legado 规则引擎（HTML 选择器 / CSS 匹配 / 文本提取）的 Rust 实现。
//!
//! 与 Dart 侧 `lib/data/legado_rule.dart`（`LegadoRule`）、
//! `lib/data/css_matcher.dart`（`CssMatcher`）、`lib/data/rule_eval.dart`
//! 的 HTML 分支逐条对齐。为什么值得：`package:html` 解析 70–110KB 页面实测
//! 41–53ms/次（纯 Dart），聚合搜索几百个源、目录几十页叠加就是肉眼可见的
//! 掉帧；`tl` 解析同一份页面约 1–2ms，规则求值再省掉全部 Dart 对象开销。
//!
//! 边界与降级（Dart 侧配合）：
//!   * 含 JS（`@js:` / `<js>` / `var ` 开头 / `result.match(` / `java.`）、
//!     JSONPath（`$` / `$.`）、`@XPath:`、`@json:`、加密规则 `:_` 的规则
//!     一律返回 null，让 Dart 走原实现。
//!   * `##正则##替换` 与单 `#` 净化正则**不在 Rust 里做**：Dart `RegExp` 与
//!     Rust `regex` 的 `\w`/`\d`/lookaround 语义不一致。Dart 在调用前已按
//!     `##` 切开规则、求值后再做净化；单 `#` 清洗规则由 `split_clean` 识别到
//!     后返回 None 交回 Dart 用 Dart RegExp 处理。
//!   * 文档句柄放在全局注册表（LRU 上限 16 份），被淘汰/被关掉的句柄后续
//!     调用返回 null，Dart 自动回落。
//!
//! 【Dart 语义对齐要点】
//!   1. `String.trim()` 是 Unicode White_Space + U+FEFF（含 U+0085）；而
//!      `RegExp(r'\s')` 是 ECMAScript 集合（含 U+FEFF、不含 U+0085），
//!      两套空白集合不同，分别用 `is_dart_space` / `is_regex_ws`。
//!   2. Dart `\w` 是 ASCII 语义，所有手写字符类按 ASCII 写死。
//!   3. `el.text` 是全部后代文本节点（含 script/style 文本）原样拼接；
//!      `text` 提取器会再把 `\s+` 压成单空格并 trim。
//!   4. CSS `_parseGroup` 里 `pendingCombinator` 从不重置（Dart 原样如此）。
//!   5. 属性序列化（`@html`）按 package:html 的 `outerHtml` 规则转义：
//!      `&`→`&amp;`、U+00A0→`&nbsp;`、文本里 `<`/`>`、属性里 `"`。

use std::cell::RefCell;
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};

use regex::Regex;
use tl::ParserOptions;

const DART_DOC: u32 = 0;
const NO_PARENT: u32 = u32::MAX;
/// Dart 侧特殊节点号：documentElement（`RuleEval.strOfDoc` 的上下文）。
pub const NODE_DOC_ROOT: u32 = u32::MAX;
const SENTINEL: &str = "\u{0}unsupported";
/// 规则求值中途遇到「原生不保真」的步骤（HTML 序列化：tl 属性无序、包:html 保序），
/// 整条规则交回 Dart 用 package:html 重算。
const FALLBACK: &str = "\u{0}fallback";

/// Dart `RegExp(r'\s')` 的字符集合（ECMAScript）：不含 U+0085，含 U+FEFF。
#[inline]
pub fn is_regex_ws(c: char) -> bool {
    matches!(
        c as u32,
        0x09..=0x0D
            | 0x20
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

/// Dart `String.trim()` 认定的空白：Unicode White_Space + U+FEFF。
#[inline]
pub fn is_dart_space(c: char) -> bool {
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

fn dart_trim(s: &str) -> &str {
    let mut start: Option<usize> = None;
    let mut end = 0usize;
    for (i, c) in s.char_indices() {
        if is_dart_space(c) {
            continue;
        }
        if start.is_none() {
            start = Some(i);
        }
        end = i + c.len_utf8();
    }
    match start {
        Some(st) => &s[st..end],
        None => "",
    }
}

/// Dart `s.replaceAll(RegExp(r'\s+'), ' ')`（不 trim）。
fn collapse_ws(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_ws = false;
    for c in s.chars() {
        if is_regex_ws(c) {
            if !in_ws {
                out.push(' ');
                in_ws = true;
            }
        } else {
            out.push(c);
            in_ws = false;
        }
    }
    out
}

/// `e.text.replaceAll(_wsRe, ' ').trim()`。
fn collapse_ws_trim(s: &str) -> String {
    // 快路径：没有需要折叠的空白（单空格在中间原样保留）时，
    // 结果就是原串（最多两端各去掉一个 U+0085，它属于 Dart trim 但不属于 \s）。
    let mut in_ws = false;
    let mut needs = false;
    for c in s.chars() {
        if c == ' ' {
            if in_ws {
                needs = true;
                break;
            }
            in_ws = true;
        } else if is_regex_ws(c) {
            // 非 ASCII 空白的单个字符也会被 \s+ 替换成普通空格。
            needs = true;
            break;
        } else {
            in_ws = false;
        }
    }
    // 走到结尾还停在空白上：末尾有空白，或整串都是空白。
    if !needs && in_ws {
        needs = true;
    }
    // 前导空白 / 末尾 U+0085 需要处理。
    if !needs {
        if let Some(first) = s.chars().next() {
            if is_dart_space(first) {
                needs = true;
            }
        }
        if !needs && s.ends_with('\u{85}') {
            needs = true;
        }
    }
    if !needs {
        return s.to_string();
    }
    let c = collapse_ws(s);
    dart_trim(&c).to_string()
}

// ---------------------------------------------------------------------------
// DOM
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, Debug)]
enum Kid {
    El(u32),
    Text(u32),
    Comment(u32),
}

struct RNode {
    parent: u32,
    tag: String,
    attrs: Vec<(String, String)>,
    /// 元素子节点（文档顺序）。
    children: Vec<u32>,
    /// 全部子节点（含文本/注释，文档顺序）。
    kids: Vec<Kid>,
    /// `el.nodes.isNotEmpty`（`:empty` 判据）。
    has_nodes: bool,
}

pub struct Doc {
    nodes: Vec<RNode>,
    texts: Vec<String>,
    html_id: u32,
    body_id: u32,
    /// 按根节点缓存的 onclick 脚本上下文（模板 + 变量表）。
    onclick_cache: RefCell<HashMap<u32, Option<Arc<OnclickScripts>>>>,
}

struct OnclickScripts {
    tpl: String,
    vars: Vec<(String, String)>,
}

fn is_rawtext_tag(t: &str) -> bool {
    matches!(
        t,
        "script" | "style" | "xmp" | "iframe" | "noembed" | "noframes" | "noscript" | "plaintext"
    )
}

fn attach(doc: &mut Doc, parent: u32, kid: Kid) {
    if let Some(n) = doc.nodes.get_mut(parent as usize) {
        n.has_nodes = true;
        if let Kid::El(c) = kid {
            n.children.push(c);
        }
        n.kids.push(kid);
    }
}

// ---------------------------------------------------------------------------
// HTML 结构体检（tl 与 html5lib 树结构一致性闸门）
// ---------------------------------------------------------------------------
//
// tl 是宽松解析器，不做 HTML5 的隐式闭合（<p>/<li>/<td>/<tr>）、隐式 <tbody>、
// 格式化元素重建（adoption agency）、表格 foster parenting 等，畸形属性引号也会
// 吞掉后续标签。真站上（实测 libgen）这些差异会让 tl 建出与 package:html 完全
// 不同的树，规则结果就会静默出错。
//
// 所以打开原生文档前先过一道**保守的严格体检**：只有结构上「怎么写的就是什么树」
// 的文档才交给 tl；任何可能触发 html5lib 隐式修正的写法一律拒绝（返回 0），
// Dart 侧自动回落原 package:html 路径。宁可少加速，也不能给出不同结果。

const VOID_TAGS: &[&str] = &[
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
    "param", "source", "track", "wbr",
];

/// 关闭 `<p>` 的块级起始标签（HTML5 "in body" 规则）。
const P_CLOSERS: &[&str] = &[
    "address", "article", "aside", "blockquote", "details", "dialog", "div", "dl",
    "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
    "h5", "h6", "header", "hgroup", "hr", "main", "menu", "nav", "ol", "p", "pre",
    "section", "table", "ul",
];

/// 树构造有特殊规则、严格校验不覆盖的元素：整份文档拒绝原生。
const REJECT_TAGS: &[&str] = &[
    "svg", "math", "template", "select", "option", "optgroup", "datalist",
    "plaintext", "xmp", "iframe", "noembed", "noframes", "noscript", "listing",
    "frameset", "frame", "object", "applet", "basefont", "bgsound", "isindex",
    "keygen", "menuitem", "image", "ruby", "rt", "rp", "rb", "rtc", "noframes",
];

#[inline]
fn is_ascii_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\x0c')
}

fn ascii_lower(b: &[u8]) -> String {
    let mut s = String::with_capacity(b.len());
    for &c in b {
        s.push((c as char).to_ascii_lowercase());
    }
    s
}

fn is_heading(tag: &str) -> bool {
    matches!(tag, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
}

fn in_table_ctx(top: Option<&str>) -> bool {
    matches!(
        top,
        Some("table") | Some("thead") | Some("tbody") | Some("tfoot") | Some("tr") | Some("colgroup")
    )
}

/// 校验 [text] 里所有 `&` 都是带分号的合法实体写法（HTML 字符引用或未知命名引用）。
/// 不带分号的 legacy 实体（`&#8597` / `&nbsp`）html5lib 会解码而 html_escape 不会，
/// 遇到就拒绝。
fn entities_ok(text: &[u8]) -> bool {
    let n = text.len();
    let mut i = 0usize;
    while i < n {
        if text[i] != b'&' {
            i += 1;
            continue;
        }
        let r = &text[i + 1..];
        if r.is_empty() {
            return false;
        }
        if r[0] == b'#' {
            let (hex, mut k) = if r.len() > 1 && (r[1] == b'x' || r[1] == b'X') {
                (true, 2usize)
            } else {
                (false, 1usize)
            };
            let start = k;
            if hex {
                while k < r.len() && (r[k] as char).is_ascii_hexdigit() {
                    k += 1;
                }
            } else {
                while k < r.len() && r[k].is_ascii_digit() {
                    k += 1;
                }
            }
            if k == start {
                return false;
            }
            if k >= r.len() || r[k] != b';' {
                return false;
            }
            i += 1 + k + 1;
            continue;
        }
        if (r[0] as char).is_ascii_alphabetic() {
            let mut k = 0usize;
            while k < r.len() && (r[k] as char).is_ascii_alphanumeric() {
                k += 1;
            }
            if k >= r.len() || r[k] != b';' {
                return false;
            }
            i += 1 + k + 1;
            continue;
        }
        i += 1;
    }
    true
}

fn is_clean_html(html: &str) -> bool {
    let b = html.as_bytes();
    let n = b.len();
    let mut i = 0usize;
    let mut stack: Vec<String> = Vec::new();
    let mut saw_html = false;
    let mut saw_head = false;
    let mut saw_body = false;
    while i < n {
        let c = b[i];
        if c == b'<' {
            if i + 1 >= n {
                return false;
            }
            let c1 = b[i + 1];
            if c1 == b'!' {
                if b[i..].starts_with(b"<!--") {
                    let rest = &b[i + 4..];
                    let mut found = None;
                    let mut k = 0usize;
                    while k + 2 < rest.len() + 1 && k + 3 <= rest.len() {
                        if &rest[k..k + 3] == b"-->" {
                            found = Some(k);
                            break;
                        }
                        k += 1;
                    }
                    let Some(p) = found else {
                        return false;
                    };
                    let body = &rest[..p];
                    if body.is_empty() || body.windows(2).any(|w| w == b"--") || body.ends_with(b"-") {
                        return false;
                    }
                    i = i + 4 + p + 3;
                    continue;
                }
                if i + 9 <= n && b[i..i + 9].eq_ignore_ascii_case(b"<!doctype") {
                    let mut j = i + 9;
                    while j < n && b[j] != b'>' {
                        j += 1;
                    }
                    if j >= n {
                        return false;
                    }
                    i = j + 1;
                    continue;
                }
                return false;
            }
            if c1 == b'/' {
                let mut j = i + 2;
                let start = j;
                while j < n && (b[j].is_ascii_alphanumeric() || b[j] == b'-') {
                    j += 1;
                }
                if j == start {
                    return false;
                }
                let name = ascii_lower(&b[start..j]);
                while j < n && is_ascii_ws(b[j]) {
                    j += 1;
                }
                if j >= n || b[j] != b'>' {
                    return false;
                }
                i = j + 1;
                if VOID_TAGS.contains(&name.as_str()) {
                    return false;
                }
                match stack.pop() {
                    Some(top) if top == name => {}
                    _ => return false,
                }
                continue;
            }
            if c1 == b'?' {
                // 只放行 <?xml ... ?> 声明（html5lib 当 document 级注释，不在 html 子树内）
                if b[i..].starts_with(b"<?xml") {
                    let mut j = i + 2;
                    while j + 1 < n && !(b[j] == b'?' && b[j + 1] == b'>') {
                        j += 1;
                    }
                    if j + 1 >= n {
                        return false;
                    }
                    i = j + 2;
                    continue;
                }
                return false;
            }
            if !(c1 as char).is_ascii_alphabetic() {
                return false;
            }
            let mut j = i + 1;
            let name_start = j;
            while j < n && (b[j].is_ascii_alphanumeric() || b[j] == b'-') {
                j += 1;
            }
            let name = ascii_lower(&b[name_start..j]);
            let mut attrs: Vec<String> = Vec::new();
            let mut self_close = false;
            loop {
                let mut had_ws = false;
                while j < n && is_ascii_ws(b[j]) {
                    j += 1;
                    had_ws = true;
                }
                if j >= n {
                    return false;
                }
                if b[j] == b'>' {
                    j += 1;
                    break;
                }
                if b[j] == b'/' {
                    if j + 1 < n && b[j + 1] == b'>' {
                        self_close = true;
                        j += 2;
                        break;
                    }
                    return false;
                }
                if !had_ws {
                    return false;
                }
                let astart = j;
                if !(b[j] as char).is_ascii_alphabetic() && b[j] != b'_' && b[j] != b':' {
                    return false;
                }
                j += 1;
                while j < n
                    && (b[j].is_ascii_alphanumeric()
                        || b[j] == b'_'
                        || b[j] == b':'
                        || b[j] == b'.'
                        || b[j] == b'-')
                {
                    j += 1;
                }
                let aname = ascii_lower(&b[astart..j]);
                if attrs.contains(&aname) {
                    return false;
                }
                attrs.push(aname);
                let save = j;
                while j < n && is_ascii_ws(b[j]) {
                    j += 1;
                }
                if j < n && b[j] == b'=' {
                    j += 1;
                    while j < n && is_ascii_ws(b[j]) {
                        j += 1;
                    }
                    if j >= n {
                        return false;
                    }
                    if b[j] == b'"' || b[j] == b'\'' {
                        let q = b[j];
                        j += 1;
                        let vs = j;
                        while j < n && b[j] != q {
                            if b[j] == b'<' {
                                return false;
                            }
                            j += 1;
                        }
                        if j >= n {
                            return false;
                        }
                        let _ = vs;
                        j += 1;
                    } else {
                        let vs = j;
                        while j < n
                            && !is_ascii_ws(b[j])
                            && b[j] != b'>'
                            && b[j] != b'"'
                            && b[j] != b'\''
                            && b[j] != b'<'
                            && b[j] != b'='
                            && b[j] != b'`'
                        {
                            j += 1;
                        }
                        if j == vs {
                            return false;
                        }
                    }
                } else {
                    j = save;
                }
            }
            i = j;
            if REJECT_TAGS.contains(&name.as_str()) {
                return false;
            }
            let is_void = VOID_TAGS.contains(&name.as_str());
            if self_close && !is_void {
                return false;
            }
            let parent = stack.last().map(|s| s.as_str()).unwrap_or("");
            if name == "head" || name == "body" {
                if parent != "html" {
                    return false;
                }
                if name == "head" && saw_head {
                    return false;
                }
                if name == "body" && saw_body {
                    return false;
                }
            }
            if parent == "html" && name != "head" && name != "body" {
                return false;
            }
            if parent == "head"
                && !matches!(
                    name.as_str(),
                    "title" | "base" | "link" | "meta" | "style" | "script"
                )
            {
                return false;
            }
            // 表格内容模型（html5lib：隐式 tbody / foster parenting / 单元格隐式闭合）
            match parent {
                "table" => {
                    if !matches!(
                        name.as_str(),
                        "caption" | "colgroup" | "thead" | "tbody" | "tfoot"
                    ) {
                        return false;
                    }
                }
                "thead" | "tbody" | "tfoot" => {
                    if name != "tr" {
                        return false;
                    }
                }
                "tr" => {
                    if name != "td" && name != "th" {
                        return false;
                    }
                }
                "colgroup" => {
                    if name != "col" {
                        return false;
                    }
                }
                _ => {}
            }
            if matches!(name.as_str(), "thead" | "tbody" | "tfoot" | "caption" | "colgroup")
                && parent != "table"
            {
                return false;
            }
            if name == "col" && parent != "colgroup" {
                return false;
            }
            // 可选闭合标签的嵌套写法会让 html5lib 隐式闭合 / 重建，一律拒绝
            if name == "p" && stack.iter().any(|s| s == "p") {
                return false;
            }
            if parent == "p" && P_CLOSERS.contains(&name.as_str()) {
                return false;
            }
            if matches!(name.as_str(), "li" | "dt" | "dd") && stack.iter().any(|s| s == &name) {
                return false;
            }
            if is_heading(&name) && stack.iter().any(|s| is_heading(s)) {
                return false;
            }
            if (name == "a" || name == "button" || name == "form" || name == "nobr")
                && stack.iter().any(|s| s == &name)
            {
                return false;
            }
            if name == "html" && (saw_html || !stack.is_empty()) {
                return false;
            }
            if name == "html" {
                saw_html = true;
            }
            if is_void {
                continue;
            }
            if matches!(name.as_str(), "title" | "textarea") {
                // RCDATA：扫到同名闭合标签，期间只校验实体写法
                let mut k = i;
                let mut found = None;
                while k + 2 < n {
                    if b[k] == b'<' && b[k + 1] == b'/' {
                        let ts = k + 2;
                        if ts + name.len() <= n && ascii_lower(&b[ts..ts + name.len()]) == name {
                            let mut m = ts + name.len();
                            if m < n
                                && (is_ascii_ws(b[m]) || b[m] == b'>' || b[m] == b'/')
                            {
                                while m < n && b[m] != b'>' {
                                    if !is_ascii_ws(b[m]) && b[m] != b'/' {
                                        return false;
                                    }
                                    m += 1;
                                }
                                if m >= n {
                                    return false;
                                }
                                found = Some((k, m + 1));
                                break;
                            }
                        }
                    }
                    k += 1;
                }
                let Some((cstart, cend)) = found else {
                    return false;
                };
                if !entities_ok(&b[i..cstart]) {
                    return false;
                }
                i = cend;
                continue;
            }
            if name == "script" || name == "style" {
                // 原样文本：只找同名闭合标签
                let mut k = i;
                let mut found = None;
                while k + 2 < n {
                    if b[k] == b'<' && b[k + 1] == b'/' {
                        let ts = k + 2;
                        if ts + name.len() <= n && ascii_lower(&b[ts..ts + name.len()]) == name {
                            let mut m = ts + name.len();
                            if m < n
                                && (is_ascii_ws(b[m]) || b[m] == b'>' || b[m] == b'/')
                            {
                                while m < n && b[m] != b'>' {
                                    if !is_ascii_ws(b[m]) && b[m] != b'/' {
                                        return false;
                                    }
                                    m += 1;
                                }
                                if m >= n {
                                    return false;
                                }
                                found = Some(m + 1);
                                break;
                            }
                        }
                    }
                    k += 1;
                }
                match found {
                    Some(e) => {
                        i = e;
                        continue;
                    }
                    None => return false,
                }
            }
            if name == "head" {
                saw_head = true;
            }
            if name == "body" {
                saw_body = true;
            }
            stack.push(name);
            continue;
        }
        if c == b'&' {
            if in_table_ctx(stack.last().map(|s| s.as_str())) || !stack.iter().any(|s| s == "body") {
                return false;
            }
            let r = &b[i + 1..];
            if r.is_empty() {
                return false;
            }
            if r[0] == b'#' {
                let (hex, mut k) = if r.len() > 1 && (r[1] == b'x' || r[1] == b'X') {
                    (true, 2usize)
                } else {
                    (false, 1usize)
                };
                let start = k;
                if hex {
                    while k < r.len() && (r[k] as char).is_ascii_hexdigit() {
                        k += 1;
                    }
                } else {
                    while k < r.len() && r[k].is_ascii_digit() {
                        k += 1;
                    }
                }
                if k == start || k >= r.len() || r[k] != b';' {
                    return false;
                }
                i += 1 + k + 1;
                continue;
            }
            if (r[0] as char).is_ascii_alphabetic() {
                let mut k = 0usize;
                while k < r.len() && (r[k] as char).is_ascii_alphanumeric() {
                    k += 1;
                }
                if k >= r.len() || r[k] != b';' {
                    return false;
                }
                i += 1 + k + 1;
                continue;
            }
            i += 1;
            continue;
        }
        if !is_ascii_ws(c) {
            let top = stack.last().map(|s| s.as_str());
            if in_table_ctx(top) {
                return false;
            }
            if !stack.iter().any(|s| s == "body") {
                return false;
            }
        }
        i += 1;
    }
    if !stack.is_empty() || !saw_html || !saw_body {
        return false;
    }
    true
}

fn normalize_newlines(html: &str) -> String {
    if !html.contains('\r') {
        return html.to_string();
    }
    let mut out = String::with_capacity(html.len());
    let mut it = html.chars().peekable();
    while let Some(c) = it.next() {
        if c == '\r' {
            if it.peek() == Some(&'\n') {
                it.next();
            }
            out.push('\n');
        } else {
            out.push(c);
        }
    }
    out
}

pub fn build_doc(html: &str) -> Option<Doc> {
    if html.len() > u32::MAX as usize {
        return None;
    }
    let normalized = normalize_newlines(html);
    let crate::htmlnorm::Normalized { html: skeleton, attrs: tag_attrs } =
        crate::htmlnorm::normalize(&normalized)?;
    let dom = unsafe { tl::parse_owned(skeleton, ParserOptions::default()) }.ok()?;
    let vd = dom.get_ref();
    let parser = vd.parser();
    let mut doc = Doc {
        nodes: vec![RNode {
            parent: NO_PARENT,
            tag: "#document".to_string(),
            attrs: Vec::new(),
            children: Vec::new(),
            kids: Vec::new(),
            has_nodes: false,
        }],
        texts: Vec::new(),
        html_id: DART_DOC,
        body_id: DART_DOC,
        onclick_cache: RefCell::new(HashMap::new()),
    };
    let mut stack: Vec<(tl::NodeHandle, u32)> = Vec::new();
    for &h in vd.children().iter().rev() {
        stack.push((h, DART_DOC));
    }
    while let Some((h, parent)) = stack.pop() {
        let Some(node) = h.get(parser) else {
            continue;
        };
        let parent_tag = doc
            .nodes
            .get(parent as usize)
            .map(|n| n.tag.clone())
            .unwrap_or_default();
        match node {
            tl::Node::Tag(tag) => {
                let name = match tag.name().try_as_utf8_str() {
                    Some(s) => s.to_ascii_lowercase(),
                    None => tag.name().as_utf8_str().to_ascii_lowercase(),
                };
                let (start_off, _) = tag.boundaries(parser);
                let mut attrs: Vec<(String, String)> = Vec::new();
                if let Some(raw_list) = tag_attrs.get(&start_off) {
                    for (k, rawv) in raw_list.iter() {
                        attrs.push((k.clone(), crate::htmlnorm::decode_entities(rawv, true)));
                    }
                }
                let id = doc.nodes.len() as u32;
                doc.nodes.push(RNode {
                    parent,
                    tag: name.clone(),
                    attrs,
                    children: Vec::new(),
                    kids: Vec::new(),
                    has_nodes: false,
                });
                attach(&mut doc, parent, Kid::El(id));
                if doc.html_id == DART_DOC && name == "html" {
                    doc.html_id = id;
                }
                if doc.body_id == DART_DOC && name == "body" {
                    doc.body_id = id;
                }
                for &ch in tag.children().top().as_slice().iter().rev() {
                    stack.push((ch, id));
                }
            }
            tl::Node::Raw(b) => {
                let s = b.try_as_utf8_str()?;
                let decoded = if is_rawtext_tag(&parent_tag) {
                    if s.contains('\u{F0000}') {
                        s.replace('\u{F0000}', "<")
                    } else {
                        s.to_string()
                    }
                } else {
                    crate::htmlnorm::decode_entities(s, false)
                };
                let idx = doc.texts.len() as u32;
                doc.texts.push(decoded);
                attach(&mut doc, parent, Kid::Text(idx));
            }
            tl::Node::Comment(b) => {
                let raw = b.try_as_utf8_str().unwrap_or("");
                let data = if raw.starts_with("<!--") && raw.ends_with("-->") && raw.len() >= 7 {
                    &raw[4..raw.len() - 3]
                } else {
                    raw
                };
                let idx = doc.texts.len() as u32;
                doc.texts.push(data.to_string());
                attach(&mut doc, parent, Kid::Comment(idx));
            }
        }
    }
    Some(doc)
}

/// 页面链接记录（供 `page_pager.dart` 的翻页识别用）。
///
/// 顺序与文档流一致；`is_anchor=true` 是 `<a href>`，`text` 是去掉
/// script/style/noscript 后的后代文本原文（实体已解码、未做空白折叠）；
/// `is_anchor=false` 是 `<link rel>`，`text` 恒为空串。
pub struct PageLink {
    pub is_anchor: bool,
    pub href: String,
    pub rel: String,
    pub text: String,
}

/// 元素后代文本，跳过 `skip` 里列出的标签子树（对应 Dart 先 `node.remove()`
/// 这些节点后再取 `el.text`）。注释不参与拼接（同 package:html `el.text`）。
fn text_skipping_tags(doc: &Doc, id: u32, skip: &[&str]) -> String {
    let mut out = String::new();
    let mut stack: Vec<Kid> = match doc.node(id) {
        Some(n) => n.kids.iter().rev().copied().collect(),
        None => return out,
    };
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::El(c) => {
                let Some(n) = doc.node(c) else { continue };
                if skip.contains(&n.tag.as_str()) {
                    continue;
                }
                for &kk in n.kids.iter().rev() {
                    stack.push(kk);
                }
            }
            Kid::Comment(_) => {}
        }
    }
    out
}

/// 与 `findContentNextPage` 里「先删 script/style/noscript 再取 a.text」等价的
/// 文本提取：跳过这三个元素子树（package:html 的 `el.text` 原本会含它们）。
fn page_text_of(doc: &Doc, id: u32) -> String {
    text_skipping_tags(doc, id, &["script", "style", "noscript"])
}

// ---------------------------------------------------------------------------
// EPUB 章节正文抽取（对应 importer.dart::_parseEpub 里的 walk）
// ---------------------------------------------------------------------------

/// `_parseEpub` 逐章 walk 产生的一段输出：普通文本或待解析的图片 src。
pub enum EpubChunk {
    Text(String),
    Img(String),
}

/// EPUB 单章抽取结果；最终拼装/图片读取/标题默认值仍由 Dart 侧完成。
pub struct EpubChapterRaw {
    /// 第一个 h1/h2/h3 的文本（去 script/style、Dart trim）；没有则取第一个
    /// title；都没有则为空串。与 Dart 的 `querySelector(...)?... ?? ''` 等价。
    pub title: String,
    /// 按文档顺序的文本与图片片段；文本节点已按 Dart trim 口径裁掉首尾空白，
    /// 块级元素前后换行与 Dart walk 写入 `buf` 的内容逐字一致。
    pub chunks: Vec<EpubChunk>,
}

const EPUB_BLOCKISH: &[&str] = &[
    "p",
    "div",
    "br",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "li",
    "tr",
    "section",
    "article",
    "blockquote",
    "figcaption",
];

fn epub_push_text(chunks: &mut Vec<EpubChunk>, s: &str) {
    if let Some(EpubChunk::Text(t)) = chunks.last_mut() {
        t.push_str(s);
    } else {
        chunks.push(EpubChunk::Text(s.to_string()));
    }
}

fn epub_walk(doc: &Doc, id: u32, chunks: &mut Vec<EpubChunk>, depth: usize) -> bool {
    if depth > 256 {
        return false;
    }
    let Some(n) = doc.node(id) else {
        return true;
    };
    for &k in n.kids.iter() {
        match k {
            Kid::Comment(_) => {}
            Kid::Text(i) => {
                let raw = doc.texts.get(i as usize).map(|s| s.as_str()).unwrap_or("");
                let t = dart_trim(raw);
                if !t.is_empty() {
                    epub_push_text(chunks, t);
                }
            }
            Kid::El(c) => {
                let Some(cn) = doc.node(c) else { continue };
                let tag = cn.tag.as_str();
                // Dart 先 querySelectorAll('script,style') 全部删除再 walk。
                if tag == "script" || tag == "style" {
                    continue;
                }
                if tag == "img" {
                    // 与 Dart pick(['src','data-src','xlink:href','href']) 一致：
                    // 取第一个 trim 后非空的属性值。
                    let mut src = "";
                    for key in ["src", "data-src", "xlink:href", "href"] {
                        if let Some(v) = doc.attr_lower(c, key) {
                            let t = dart_trim(v);
                            if !t.is_empty() {
                                src = t;
                                break;
                            }
                        }
                    }
                    if !src.is_empty() {
                        chunks.push(EpubChunk::Img(src.to_string()));
                    }
                    continue;
                }
                let block = EPUB_BLOCKISH.contains(&tag);
                if block {
                    epub_push_text(chunks, "\n");
                }
                if !epub_walk(doc, c, chunks, depth + 1) {
                    return false;
                }
                if block && tag != "br" && tag != "tr" {
                    epub_push_text(chunks, "\n");
                }
            }
        }
    }
    true
}

fn epub_first_tag_text(doc: &Doc, tags: &[&str]) -> Option<String> {
    for id in 1..doc.nodes.len() {
        let n = &doc.nodes[id];
        if tags.contains(&n.tag.as_str()) {
            let raw = text_skipping_tags(doc, id as u32, &["script", "style"]);
            return Some(dart_trim(&raw).to_string());
        }
    }
    None
}

/// 用规则引擎同一套 htmlnorm + tl 建树，复刻 `_parseEpub` 的逐章 walk。
/// 结构无法保证与 package:html 一致（htmlnorm 拒绝/嵌套过深）时返回 None，
/// Dart 侧回落原实现。
pub fn extract_epub_chapter(html: &str) -> Option<EpubChapterRaw> {
    let doc = build_doc(html)?;
    let start = if doc.body_id != DART_DOC {
        doc.body_id
    } else if doc.html_id != DART_DOC {
        doc.html_id
    } else {
        DART_DOC
    };
    let mut chunks: Vec<EpubChunk> = Vec::new();
    if start != DART_DOC && !epub_walk(&doc, start, &mut chunks, 0) {
        return None;
    }
    let title = match epub_first_tag_text(&doc, &["h1", "h2", "h3"]) {
        Some(t) => t,
        None => epub_first_tag_text(&doc, &["title"]).unwrap_or_default(),
    };
    Some(EpubChapterRaw { title, chunks })
}

/// 用与规则引擎相同的 HTML5 归一化 + tl 建树提取所有 `<a href>` / `<link rel>`。
///
/// 返回 `None` = `htmlnorm` 不支持的页面（畸形/iframe/noscript 等），Dart 侧
/// 回落 `package:html` 原实现，保证与旧行为逐字一致。
pub fn extract_page_links(html: &str) -> Option<Vec<PageLink>> {
    let doc = build_doc(html)?;
    let mut out: Vec<PageLink> = Vec::new();
    for id in 1..doc.nodes.len() {
        let node = &doc.nodes[id];
        if node.tag == "link" {
            // 对应 querySelectorAll('link[rel]')：必须有 rel 属性。
            if let Some(rel) = doc.attr_raw(id as u32, "rel") {
                let href = doc.attr_raw(id as u32, "href").unwrap_or("");
                out.push(PageLink {
                    is_anchor: false,
                    href: href.to_string(),
                    rel: rel.to_string(),
                    text: String::new(),
                });
            }
        } else if node.tag == "a" {
            // 对应 querySelectorAll('a[href]')：必须有 href 属性。
            if let Some(href) = doc.attr_raw(id as u32, "href") {
                let rel = doc.attr_raw(id as u32, "rel").unwrap_or("");
                out.push(PageLink {
                    is_anchor: true,
                    href: href.to_string(),
                    rel: rel.to_string(),
                    text: page_text_of(&doc, id as u32),
                });
            }
        }
    }
    Some(out)
}

/// 章节页 / 详情页导航扫描里的一条 `<a href>`（原始 href + 后代文本）。
pub struct PageNavAnchor {
    pub href: String,
    pub text: String,
}

/// `toc_reader.dart` 的导航识别（`readChapterPage` / `findBookPageLink` /
/// `findFirstChapterLink` / `findTocEntryLink`）所需的全部页面信息。
pub struct PageNavScan {
    /// 文档里第一个 `<h1>` 的后代文本（无则空串）。
    pub h1: String,
    /// 文档里第一个 `<title>` 的后代文本（无则空串）。
    pub title: String,
    /// 全部 `<a href>`（文档顺序，原始 href + 后代文本含所有子树）。
    pub anchors: Vec<PageNavAnchor>,
}

/// 复用 `rule::build_doc` 一趟扫出导航识别需要的 h1 / title / 全部
/// `<a href>`。与 `package:html` 的 `root.querySelector('h1')?.text`、
/// `root.querySelector('title')?.text`、`a.text` 同口径（不跳过任何标签）。
/// `htmlnorm` 不支持的页面返回 None，由 Dart 回落原 DOM 实现。
pub fn extract_page_nav(html: &str) -> Option<PageNavScan> {
    let doc = build_doc(html)?;
    let mut h1: Option<String> = None;
    let mut title: Option<String> = None;
    let mut anchors: Vec<PageNavAnchor> = Vec::new();
    for id in 1..doc.nodes.len() {
        let node = &doc.nodes[id];
        let id = id as u32;
        match node.tag.as_str() {
            "h1" => {
                if h1.is_none() {
                    h1 = Some(doc.text_of(id));
                }
            }
            "title" => {
                if title.is_none() {
                    title = Some(doc.text_of(id));
                }
            }
            "a" => {
                if let Some(href) = doc.attr_raw(id, "href") {
                    anchors.push(PageNavAnchor {
                        href: href.to_string(),
                        text: doc.text_of(id),
                    });
                }
            }
            _ => {}
        }
    }
    Some(PageNavScan {
        h1: h1.unwrap_or_default(),
        title: title.unwrap_or_default(),
        anchors,
    })
}

/// 目录页 `<option value>` 记录。
pub struct PageTocOption {
    pub value: String,
    pub text: String,
}

/// 目录页分页识别（`page_pager.dart` 的 `findTocPages`）所需的全部 DOM 信息。
pub struct PageTocScan {
    /// 所有 `<a href>`（文档顺序）。
    pub anchors: Vec<PageLink>,
    /// 所有 `<option value>`（文档顺序）。
    pub options: Vec<PageTocOption>,
    /// `_declaredTotalPages` 候选文本：selector 元素 `text` 经 `_flat` 后
    /// 长度 ≤ 24 且含 `/`、`页` 或 `頁` 的（文档顺序）。Dart 侧仍用自己的
    /// 正则判定，避免 Rust/Dart 正则语义差异。
    pub declared_texts: Vec<String>,
}

/// 用与规则引擎相同的 htmlnorm + tl 建树，一次提取目录页识别要用的
/// anchors / options / 总页数候选文本；`htmlnorm` 不支持的页面返回 None，
/// Dart 侧回落 `package:html` 原实现。
pub fn extract_page_toc(html: &str) -> Option<PageTocScan> {
    let doc = build_doc(html)?;
    let mut scan = PageTocScan {
        anchors: Vec::new(),
        options: Vec::new(),
        declared_texts: Vec::new(),
    };
    for id in 1..doc.nodes.len() {
        let node = &doc.nodes[id];
        let tag = node.tag.as_str();
        let in_selector = matches!(
            tag,
            "a" | "span"
                | "b"
                | "em"
                | "i"
                | "strong"
                | "font"
                | "label"
                | "button"
                | "li"
                | "option"
        );
        if !in_selector {
            continue;
        }
        let raw = page_text_of(&doc, id as u32);
        if tag == "a" {
            if let Some(href) = doc.attr_raw(id as u32, "href") {
                let rel = doc.attr_raw(id as u32, "rel").unwrap_or("");
                scan.anchors.push(PageLink {
                    is_anchor: true,
                    href: href.to_string(),
                    rel: rel.to_string(),
                    text: raw.clone(),
                });
            }
        } else if tag == "option" {
            if let Some(value) = doc.attr_raw(id as u32, "value") {
                scan.options.push(PageTocOption {
                    value: value.to_string(),
                    text: raw.clone(),
                });
            }
        }
        let flat = collapse_ws_trim(&raw);
        if !flat.is_empty()
            && flat.encode_utf16().count() <= 24
            && (flat.contains('/') || flat.contains('页') || flat.contains('頁'))
        {
            scan.declared_texts.push(flat);
        }
    }
    Some(scan)
}

/// 兜底目录选择器扫描跳过（等同于删除）的标签：对应 `toc_reader.dart`
/// `_tocDocument` 里的 `script,style,noscript,header,footer,nav`。
const TOC_FALLBACK_SKIP_TAGS: &[&str] = &[
    "script", "style", "noscript", "header", "footer", "nav",
];

/// 兜底目录链接记录：`<a>` 的原始 href 属性值与后代文本（已跳过被删标签）。
pub struct TocFallbackAnchor {
    pub href: String,
    pub text: String,
}

/// 收集 root 后代里「仍活跃」的 `<a href>`（不包含 root 自己），文档顺序。
fn collect_active_anchors(doc: &Doc, root: u32, out: &mut Vec<TocFallbackAnchor>) {
    let Some(rn) = doc.node(root) else { return };
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else { continue };
        if TOC_FALLBACK_SKIP_TAGS.contains(&n.tag.as_str()) {
            continue;
        }
        if n.tag == "a" {
            if let Some(href) = doc.attr_raw(id, "href") {
                out.push(TocFallbackAnchor {
                    href: href.to_string(),
                    text: text_skipping_tags(doc, id, TOC_FALLBACK_SKIP_TAGS),
                });
            }
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
}

/// 供 `toc_reader.dart` 的 `selectorFallbackToc` 用：按给定 CSS 选择器列表
/// 依次在「删掉 script/style/noscript/header/footer/nav 后的文档」里找命中
/// 节点，再收集每个命中节点下（或自身为 `<a>` 时自身）的 `<a href>`。
///
/// 语义对照 `_tocDocument` + `_anchors` + `querySelectorAll`。`htmlnorm` 不支持
/// 的页面返回 None，Dart 回落原 `package:html` 实现。
pub fn extract_toc_fallback(
    html: &str,
    selectors: &[String],
) -> Option<Vec<Vec<TocFallbackAnchor>>> {
    let doc = build_doc(html)?;
    // 一次性遍历整棵树，同时匹配所有选择器（等价于每个选择器各调一次
    // `querySelectorAll`，但不用把整棵树扫 N 遍）。跳过被删标签的子树。
    let compiled: Vec<CssGroups> = selectors
        .iter()
        .map(|s| css_parse_cached(s).unwrap_or_default())
        .collect();
    let mut matched: Vec<Vec<u32>> = vec![Vec::new(); selectors.len()];
    if compiled.iter().any(|g| !g.is_empty()) {
        let Some(root) = doc.node(DART_DOC) else {
            return Some((0..selectors.len()).map(|_| Vec::new()).collect());
        };
        let mut stack: Vec<u32> = root.children.iter().rev().copied().collect();
        while let Some(id) = stack.pop() {
            let Some(n) = doc.node(id) else { continue };
            if TOC_FALLBACK_SKIP_TAGS.contains(&n.tag.as_str()) {
                continue;
            }
            for (si, groups) in compiled.iter().enumerate() {
                if groups.is_empty() {
                    continue;
                }
                let mut hit = false;
                for g in groups.iter() {
                    if doc.match_steps(id, g, g.len() as isize - 1) {
                        hit = true;
                        break;
                    }
                }
                if hit {
                    matched[si].push(id);
                }
            }
            for &c in n.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    let mut groups_out: Vec<Vec<TocFallbackAnchor>> = Vec::with_capacity(selectors.len());
    for ids in matched {
        let mut anchors: Vec<TocFallbackAnchor> = Vec::new();
        for id in ids {
            let Some(n) = doc.node(id) else { continue };
            if n.tag == "a" {
                let href = doc.attr_raw(id, "href").unwrap_or("");
                anchors.push(TocFallbackAnchor {
                    href: href.to_string(),
                    text: text_skipping_tags(&doc, id, TOC_FALLBACK_SKIP_TAGS),
                });
            } else {
                collect_active_anchors(&doc, id, &mut anchors);
            }
        }
        groups_out.push(anchors);
    }
    Some(groups_out)
}

// ---------------------------------------------------------------------------
// 目录页主路径扫描（toc_reader.readTocFull 原生化）
// ---------------------------------------------------------------------------

/// 目录页主路径原生计划里的一条 `<a href>`。
pub(crate) struct TocPageAnchor {
    pub id: u32,
    pub href: String,
    pub text: String,
    pub in_selector: bool,
    /// 父元素链（直接父元素 → 根元素，不含 #document），用于
    /// `_splitClusters` 的最深公共容器分块与 `_expandGroup` 的子树展开。
    pub ancestors: Vec<u32>,
}

pub(crate) struct TocPagePlanOut {
    pub anchors: Vec<TocPageAnchor>,
    pub body_id: u32,
    pub html_id: u32,
}

/// 与 Dart `toc_reader.dart` 的 `_allSimpleCssSelectors` 对齐的保守闸门：
/// 仅接受「字母数字 / `_` / `#` / `.` / `-`」以空白分隔的选择器，保证
/// Rust CSS 匹配器与 `package:html` 的语义零偏差；其他选择器整次回落 DOM。
fn toc_simple_selector_ok(sel: &str) -> bool {
    let mut has_token = false;
    for c in sel.chars() {
        if is_regex_ws(c) {
            continue;
        }
        if c.is_ascii_alphanumeric() || matches!(c, '_' | '#' | '.' | '-') {
            has_token = true;
        } else {
            return false;
        }
    }
    has_token
}

/// 用与规则引擎相同的 htmlnorm + tl 建树，复刻 `toc_reader.dart`：
///   * `_tocDocument`：先删 `script/style/noscript/header/footer/nav` 子树；
///   * `_links(root.querySelectorAll('a[href]'))`：按文档顺序收集所有
///     `<a href>` 的原始 href 与后代文本（跳过已删子树）；
///   * `selected = _anchors(root.querySelectorAll(sel)).toSet()`：给每条
///     anchor 标记是否被调用方 selector 圈中（简单选择器由 Rust 匹配，
///     复杂选择器返回 None 整条回落 Dart）。
/// 建树失败、缺 body、含 NUL 字段由 FFI 层返回 null 由 Dart 回落原实现。
pub(crate) fn toc_page_plan_dom(html: &str, selector: &str) -> Option<TocPagePlanOut> {
    let sel = dart_trim(selector);
    if !sel.is_empty() && !toc_simple_selector_ok(sel) {
        return None;
    }
    let doc = build_doc(html)?;
    if doc.body_id == DART_DOC {
        return None;
    }
    let groups = if sel.is_empty() {
        None
    } else {
        Some(css_parse_cached(sel)?)
    };
    let root = doc.node(DART_DOC)?;
    let mut anchors: Vec<TocPageAnchor> = Vec::new();
    let mut matched_non_anchor: Vec<bool> = vec![false; doc.nodes.len()];
    let mut matched_anchor: Vec<bool> = vec![false; doc.nodes.len()];
    let mut stack: Vec<u32> = root.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else { continue };
        if TOC_FALLBACK_SKIP_TAGS.contains(&n.tag.as_str()) {
            continue;
        }
        let mut hit = false;
        if let Some(groups) = &groups {
            for g in groups.iter() {
                if doc.match_steps(id, g, g.len() as isize - 1) {
                    hit = true;
                    break;
                }
            }
        }
        if hit {
            if n.tag == "a" {
                matched_anchor[id as usize] = true;
            } else {
                matched_non_anchor[id as usize] = true;
            }
        }
        if n.tag == "a" {
            if let Some(href) = doc.attr_raw(id, "href") {
                let mut ancestors: Vec<u32> = Vec::with_capacity(4);
                let mut p = n.parent;
                while p != NO_PARENT && p != DART_DOC {
                    ancestors.push(p);
                    p = doc.node(p).map(|x| x.parent).unwrap_or(NO_PARENT);
                }
                anchors.push(TocPageAnchor {
                    id,
                    href: href.to_string(),
                    text: text_skipping_tags(&doc, id, TOC_FALLBACK_SKIP_TAGS),
                    in_selector: false,
                    ancestors,
                });
            }
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    if !sel.is_empty() && !anchors.is_empty() {
        for a in anchors.iter_mut() {
            if matched_anchor[a.id as usize]
                || a.ancestors
                    .iter()
                    .any(|&p| matched_non_anchor.get(p as usize).copied().unwrap_or(false))
            {
                a.in_selector = true;
            }
        }
    }
    Some(TocPagePlanOut {
        anchors,
        body_id: doc.body_id,
        html_id: doc.html_id,
    })
}

fn push_le_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

/// 把 `text_skipping_tags` 直接写进二进制缓冲，同时检查 NUL（遇到返回 false，
/// 整次回落 Dart，与旧文本协议拒绝字段内 NUL 的语义一致）。
fn text_skipping_tags_into(
    doc: &Doc,
    id: u32,
    skip: &[&str],
    out: &mut Vec<u8>,
) -> bool {
    let mut stack: Vec<Kid> = match doc.node(id) {
        Some(n) => n.kids.iter().rev().copied().collect(),
        None => return true,
    };
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    if t.as_bytes().contains(&0) {
                        return false;
                    }
                    out.extend_from_slice(t.as_bytes());
                }
            }
            Kid::El(c) => {
                let Some(n) = doc.node(c) else { continue };
                if skip.contains(&n.tag.as_str()) {
                    continue;
                }
                for &kk in n.kids.iter().rev() {
                    stack.push(kk);
                }
            }
            Kid::Comment(_) => {}
        }
    }
    true
}

/// `toc_page_plan_dom` 的紧凑二进制版本（`han_toc_page_plan_bin` 的后端）：
/// 单次遍历直接写输出，不再为每条 anchor 克隆 href / 分配 text String /
/// 十进制格式化 u32。协议（全部 little-endian u32）：
///   `anchor_count`；
///   每条 anchor：`id`, `flags`(bit0=in_selector), `anc_count`,
///   `anc_count × 祖先 id`, `href_len + href UTF-8`, `text_len + text UTF-8`；
///   最后 `body_id`, `html_id`。
/// 字段含 NUL、结构不支持、复杂 selector 返回 None（由 Dart 回落 DOM）。
pub(crate) fn toc_page_plan_dom_bin(html: &str, selector: &str) -> Option<Vec<u8>> {
    let sel = dart_trim(selector);
    if !sel.is_empty() && !toc_simple_selector_ok(sel) {
        return None;
    }
    let doc = build_doc(html)?;
    if doc.body_id == DART_DOC {
        return None;
    }
    let groups = if sel.is_empty() {
        None
    } else {
        Some(css_parse_cached(sel)?)
    };
    let root = doc.node(DART_DOC)?;
    let mut anchor_ids: Vec<u32> = Vec::new();
    let mut matched_non_anchor: Vec<bool> = vec![false; doc.nodes.len()];
    let mut matched_anchor: Vec<bool> = vec![false; doc.nodes.len()];
    let mut stack: Vec<u32> = root.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else { continue };
        if TOC_FALLBACK_SKIP_TAGS.contains(&n.tag.as_str()) {
            continue;
        }
        let mut hit = false;
        if let Some(groups) = &groups {
            for g in groups.iter() {
                if doc.match_steps(id, g, g.len() as isize - 1) {
                    hit = true;
                    break;
                }
            }
        }
        if hit {
            if n.tag == "a" {
                matched_anchor[id as usize] = true;
            } else {
                matched_non_anchor[id as usize] = true;
            }
        }
        if n.tag == "a" && doc.attr_raw(id, "href").is_some() {
            anchor_ids.push(id);
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    let sel_active = !sel.is_empty();
    let mut out: Vec<u8> = Vec::with_capacity(16 + anchor_ids.len() * 80);
    push_le_u32(&mut out, anchor_ids.len() as u32);
    let mut anc: Vec<u32> = Vec::with_capacity(8);
    for &id in anchor_ids.iter() {
        let n = doc.node(id)?;
        let href = doc.attr_raw(id, "href")?;
        let hb = href.as_bytes();
        if hb.contains(&0) {
            return None;
        }
        anc.clear();
        let mut in_sel = sel_active && matched_anchor[id as usize];
        let mut p = n.parent;
        while p != NO_PARENT && p != DART_DOC {
            anc.push(p);
            if sel_active
                && matched_non_anchor
                    .get(p as usize)
                    .copied()
                    .unwrap_or(false)
            {
                in_sel = true;
            }
            p = doc.node(p).map(|x| x.parent).unwrap_or(NO_PARENT);
        }
        push_le_u32(&mut out, id);
        push_le_u32(&mut out, if in_sel { 1 } else { 0 });
        push_le_u32(&mut out, anc.len() as u32);
        for &a in anc.iter() {
            push_le_u32(&mut out, a);
        }
        push_le_u32(&mut out, hb.len() as u32);
        out.extend_from_slice(hb);
        let len_pos = out.len();
        out.extend_from_slice(&[0u8; 4]);
        let text_start = out.len();
        if !text_skipping_tags_into(&doc, id, TOC_FALLBACK_SKIP_TAGS, &mut out) {
            return None;
        }
        let tlen = out.len() - text_start;
        if tlen > u32::MAX as usize {
            return None;
        }
        out[len_pos..len_pos + 4].copy_from_slice(&(tlen as u32).to_le_bytes());
    }
    push_le_u32(&mut out, doc.body_id);
    push_le_u32(&mut out, doc.html_id);
    Some(out)
}

// ---------------------------------------------------------------------------
// Go 站点适配器正文抽取（go_extract.rs FFI 的后端）
// ---------------------------------------------------------------------------

/// Go 站点正文抽取规格（字段与 `go_extract.rs` 的 NUL 分隔请求一一对应）。
pub(crate) struct GoExtractSpec<'a> {
    /// 0：首个目标容器 `goTextClean(br).split('\n')`；
    /// 1：逐个匹配元素 `goTextClean(br)`（整块，可含换行）；
    /// 2：逐个匹配元素 `goTextClean(br).split('\n')`。
    pub mode: u8,
    /// mode 0 为容器选择器优先级（`|` 分隔）；mode 1/2 为作用域选择器优先级。
    pub scope_selector: &'a str,
    /// mode 1/2 在作用域内匹配元素的 CSS 选择器。
    pub selector: &'a str,
    pub br: bool,
    pub scope_fallback_root: bool,
    pub exclude_classes: &'a [&'a str],
    pub exclude_class_contains: &'a [&'a str],
    pub require_ancestor_classes: &'a [&'a str],
    pub require_ancestor_tags: &'a [&'a str],
    pub exclude_ancestor_classes: &'a [&'a str],
    /// 非空时：序列化文档 outerHTML 命中任一 `|` 分隔子串就标记 precheck_hit。
    pub precheck_outer_contains: &'a str,
    /// 非空时：找首个 `goTextClean(a) == next_text` 的 `<a>`，取其 trim 后 href。
    pub next_text: &'a str,
    /// `build_doc` 失败时，是否给无 html/body 的片段补壳再解析。
    pub wrap_fragment: bool,
}

pub(crate) struct GoExtractOut {
    pub precheck_hit: bool,
    pub next_href: String,
    pub items: Vec<String>,
}

fn contains_ascii_case(hay: &str, needle: &str) -> bool {
    if needle.is_empty() {
        return true;
    }
    let nb = needle.as_bytes();
    if hay.len() < nb.len() {
        return false;
    }
    hay.as_bytes()
        .windows(nb.len())
        .any(|w| w.eq_ignore_ascii_case(nb))
}

/// 拼接后代全部原始文本（含 script/style 内部 rawtext），不折叠空白。
/// 供 `han_go_queries` 的 `first_raw_text` 读取 `__NEXT_DATA__` 这类脚本 JSON。
fn go_raw_text_walk(doc: &Doc, id: u32) -> String {
    let mut out = String::new();
    let Some(n) = doc.node(id) else {
        return out;
    };
    let mut stack: Vec<Kid> = n.kids.iter().rev().copied().collect();
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::El(c) => {
                if let Some(cn) = doc.node(c) {
                    for &kk in cn.kids.iter().rev() {
                        stack.push(kk);
                    }
                }
            }
            Kid::Comment(_) => {}
        }
    }
    out
}

/// `goText(node, br)`：拼接后代文本，跳过 script/style，br 为真时 `<br>` 输出换行。
fn go_text_walk(doc: &Doc, id: u32, br: bool) -> String {
    let mut out = String::new();
    let Some(n) = doc.node(id) else {
        return out;
    };
    if n.tag == "script" || n.tag == "style" {
        return out;
    }
    if n.tag == "br" {
        if br {
            out.push('\n');
        }
        return out;
    }
    let mut stack: Vec<Kid> = n.kids.iter().rev().copied().collect();
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::El(c) => {
                let Some(cn) = doc.node(c) else { continue };
                if cn.tag == "script" || cn.tag == "style" {
                    continue;
                }
                if cn.tag == "br" {
                    if br {
                        out.push('\n');
                    }
                    continue;
                }
                for &kk in cn.kids.iter().rev() {
                    stack.push(kk);
                }
            }
            Kid::Comment(_) => {}
        }
    }
    out
}

/// `goFirst(doc, selector)`：`|` 分隔的优先级选择器，各自按文档序取首个。
fn go_first_by_priority(doc: &Doc, root: u32, selector: &str) -> Option<u32> {
    for part in selector.split('|') {
        let s = part.trim();
        if s.is_empty() {
            continue;
        }
        if let Some(&id) = doc.select_all(root, s).first() {
            return Some(id);
        }
    }
    None
}

fn go_passes_filters(doc: &Doc, id: u32, spec: &GoExtractSpec<'_>) -> bool {
    if spec
        .exclude_classes
        .iter()
        .any(|c| !c.is_empty() && doc.has_class(id, c))
    {
        return false;
    }
    if !spec.exclude_class_contains.is_empty() {
        let cls = doc.attr_lower(id, "class").unwrap_or("");
        if spec
            .exclude_class_contains
            .iter()
            .any(|s| !s.is_empty() && cls.contains(s))
        {
            return false;
        }
    }
    let need_tags = !spec.require_ancestor_tags.is_empty();
    let need_classes = !spec.require_ancestor_classes.is_empty();
    let exclude_anc = !spec.exclude_ancestor_classes.is_empty();
    if !need_tags && !need_classes && !exclude_anc {
        return true;
    }
    let mut tag_found = vec![false; spec.require_ancestor_tags.len()];
    let mut class_found = vec![false; spec.require_ancestor_classes.len()];
    let mut cur = doc.node(id).map(|n| n.parent).unwrap_or(NO_PARENT);
    while cur != NO_PARENT {
        let Some(n) = doc.node(cur) else { break };
        if need_tags {
            for (i, t) in spec.require_ancestor_tags.iter().enumerate() {
                if !t.is_empty() && n.tag.eq_ignore_ascii_case(t) {
                    tag_found[i] = true;
                }
            }
        }
        if need_classes {
            for (i, c) in spec.require_ancestor_classes.iter().enumerate() {
                if !c.is_empty() && doc.has_class(cur, c) {
                    class_found[i] = true;
                }
            }
        }
        if exclude_anc
            && spec
                .exclude_ancestor_classes
                .iter()
                .any(|c| !c.is_empty() && doc.has_class(cur, c))
        {
            return false;
        }
        cur = n.parent;
    }
    if tag_found.iter().any(|x| !x) || class_found.iter().any(|x| !x) {
        return false;
    }
    true
}

fn go_find_next_link(doc: &Doc, want: &str) -> String {
    for id in doc.select_all(DART_DOC, "a") {
        let t = go_text_walk(doc, id, false);
        if crate::go_clean::go_clean_str(&t) == want {
            let href = doc.attr_lower(id, "href").unwrap_or("");
            return dart_trim(href).to_string();
        }
    }
    String::new()
}

/// 供 `go_extract.rs` 调用：解析失败返回 None（Dart 回落原 DOM 实现）。
// ---------------------------------------------------------------------------
// 批 106：AI 工具 extract_core（`lib/assistant/tools/extract_core.dart::extractFromHtml`）
// ---------------------------------------------------------------------------
//
// Dart 侧步骤：package:html 整页解析 → 按 strip 删节点（remove）→ 选择器选节点
// → 按 attr 取值（text 要走 cleanBodyLines：<br>/块级切段 + _tidy）。
// 这里复用同一套 build_doc 树 / 选择器，删节点用 removed 标记（查询与遍历时跳过
// 整棵子树），text 直接按 package:html 的「innerHtml → parseFragment → _walk」
// 等价规则在 DOM 上走一遍，再交给 article_tidy::tidy_slices（与 Dart `_tidy` 同一
// 套判据）。返回 None 时调用方回落 Dart 实现。

pub(crate) enum ExtractCoreOut {
    /// attr=text / html（以及未知 attr，Dart 里与 text 同分支）：结果已算完。
    Final { matched: usize, text: String },
    /// attr=href / src：逐元素原始属性值（空串表示没取到），
    /// URL resolve / trim / join 留给 Dart 侧做（与 HttpTool 里 Uri.resolve 同款）。
    RawParts { matched: usize, parts: Vec<String> },
}

/// Dart `article_extractor.dart::_blockTags`（14 个块级标签，`_walk` 前后各补 `\n`）。
const EXTRACT_BLOCK_TAGS: [&str; 14] = [
    "div", "p", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article",
    "blockquote", "pre",
];

/// Dart `_walk`：Text 原样写；`<br>` → `\n`；块级元素前后补 `\n`；注释忽略。
/// `removed` 命中的节点（被 strip 掉的）连同整棵子树跳过。
fn extract_walk(doc: &Doc, kids: &[Kid], removed: &[bool], out: &mut String) {
    for &k in kids {
        match k {
            Kid::Text(i) => {
                if let Some(s) = doc.texts.get(i as usize) {
                    out.push_str(s);
                }
            }
            Kid::El(c) => {
                if removed.get(c as usize).copied().unwrap_or(false) {
                    continue;
                }
                let Some(n) = doc.node(c) else { continue };
                if n.tag == "br" {
                    out.push('\n');
                    continue;
                }
                let block = EXTRACT_BLOCK_TAGS.contains(&n.tag.as_str());
                if block {
                    out.push('\n');
                }
                extract_walk(doc, &n.kids, removed, out);
                if block {
                    out.push('\n');
                }
            }
            Kid::Comment(_) => {}
        }
    }
}

/// 伪类闸门：package:html 的 CSS 只实现了极少数伪类，而且 `:nth-child` 走的
/// 是「匹配到的元素下标」（实测 `li:nth-child(1)` 命中第 2 个 li），
/// `:nth-of-type` 等直接抛 UnimplementedError（Dart 侧 catch 吞成 0 个命中）。
/// 只要选择器 / strip 里出现白名单之外的伪类，就整次回落 Dart，保证与参考实现
/// 逐字一致。
fn extract_risky_pseudo(sel: &str) -> bool {
    let b = sel.as_bytes();
    let mut i = 0usize;
    let mut bracket = 0i32;
    let mut quote: u8 = 0;
    while i < b.len() {
        let c = b[i];
        if quote != 0 {
            if c == b'\\' {
                i += 2;
                continue;
            }
            if c == quote {
                quote = 0;
            }
            i += 1;
            continue;
        }
        match c {
            b'"' | b'\'' => {
                quote = c;
                i += 1;
            }
            b'[' => {
                bracket += 1;
                i += 1;
            }
            b']' => {
                if bracket > 0 {
                    bracket -= 1;
                }
                i += 1;
            }
            b'\\' => {
                i += 2;
            }
            b':' if bracket == 0 => {
                let mut j = i + 1;
                let mut is_fn = false;
                while j < b.len() {
                    let ch = b[j];
                    if ch.is_ascii_alphabetic() || ch == b'-' {
                        j += 1;
                    } else {
                        if ch == b'(' {
                            is_fn = true;
                        }
                        break;
                    }
                }
                let name = &sel[i + 1..j];
                if is_fn || !matches!(name, "first-child" | "last-child" | "only-child") {
                    return true;
                }
                i = j;
            }
            _ => i += 1,
        }
    }
    false
}

/// 与 `Doc::select_all` 相同（root 的后代、文档顺序），但跳过 `removed` 节点及其
/// 整棵子树 —— 等价 Dart 侧 `n.remove()` 之后这些节点从 root 上消失。
fn extract_select_all(doc: &Doc, root: u32, selector: &str, removed: &[bool]) -> Vec<u32> {
    let Some(groups) = css_parse_cached(selector) else {
        return Vec::new();
    };
    let mut out: Vec<u32> = Vec::new();
    let Some(rn) = doc.node(root) else {
        return out;
    };
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        if removed.get(id as usize).copied().unwrap_or(false) {
            continue;
        }
        for g in groups.iter() {
            if doc.match_steps(id, g, g.len() as isize - 1) {
                out.push(id);
                break;
            }
        }
        if let Some(n) = doc.node(id) {
            for &c in n.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    out
}

/// Dart `s.replaceAll(RegExp(r'<[^>]+>'), ' ')`：`<` 起、下一个 `>` 前至少一个
/// 字符（不含 `>`）为一次命中。逐字节扫（`<`/`>` 是 ASCII，不会落在多字节里）。
fn extract_strip_tags(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0usize;
    let mut seg = 0usize;
    while i < b.len() {
        if b[i] == b'<' {
            let mut j = i + 1;
            while j < b.len() && b[j] != b'>' {
                j += 1;
            }
            if j < b.len() && j > i + 1 {
                out.push_str(&s[seg..i]);
                out.push(' ');
                i = j + 1;
                seg = i;
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&s[seg..]);
    out
}

pub(crate) fn extract_core_dom(
    html: &str,
    selector: &str,
    attr: &str,
    all: bool,
    join: &str,
    strip: &[&str],
) -> Option<ExtractCoreOut> {
    if extract_risky_pseudo(selector) || strip.iter().any(|s| extract_risky_pseudo(s)) {
        return None;
    }
    let built = match build_doc(html) {
        Some(d) => Some(d),
        None if !contains_ascii_case(html, "<html") && !contains_ascii_case(html, "<body") => {
            let wrapped = format!("<html><head></head><body>{html}</body></html>");
            build_doc(&wrapped)
        }
        None => None,
    };
    let doc = built?;
    // Dart `root = doc.body ?? doc.documentElement`。
    let root = if doc.body_id != DART_DOC {
        doc.body_id
    } else if doc.html_id != DART_DOC {
        doc.html_id
    } else {
        DART_DOC
    };
    let mut removed = vec![false; doc.nodes.len()];
    let mut strip_all: Vec<&str> = Vec::with_capacity(3 + strip.len());
    strip_all.push("script");
    strip_all.push("style");
    strip_all.push("noscript");
    for s in strip {
        let t = dart_trim(s);
        if !t.is_empty() {
            strip_all.push(t);
        }
    }
    for sel in strip_all {
        for id in extract_select_all(&doc, root, sel, &removed) {
            if let Some(slot) = removed.get_mut(id as usize) {
                *slot = true;
            }
        }
    }
    let sel_trim = dart_trim(selector);
    let use_ids: Vec<u32> = if sel_trim.is_empty() {
        vec![root]
    } else {
        let hits = extract_select_all(&doc, root, sel_trim, &removed);
        if hits.is_empty() {
            return Some(ExtractCoreOut::Final {
                matched: 0,
                text: String::new(),
            });
        }
        if all {
            hits
        } else {
            vec![hits[0]]
        }
    };
    let matched = use_ids.len();
    let a = dart_trim(attr).to_lowercase();
    if a == "href" || a == "src" {
        let want = a.as_str();
        let mut parts: Vec<String> = Vec::with_capacity(matched);
        for &el_id in use_ids.iter() {
            let tag = doc.node(el_id).map(|n| n.tag.as_str()).unwrap_or("");
            let direct = (tag == "a" && want == "href") || (tag == "img" && want == "src");
            let target: Option<u32> = if direct {
                Some(el_id)
            } else if want == "href" {
                extract_select_all(&doc, el_id, "a[href]", &removed)
                    .first()
                    .copied()
            } else {
                extract_select_all(&doc, el_id, "img[src],source[src]", &removed)
                    .first()
                    .copied()
            };
            let raw = target
                .and_then(|t| doc.attr_raw(t, want))
                .or_else(|| doc.attr_raw(el_id, want))
                .unwrap_or("");
            parts.push(raw.to_string());
        }
        return Some(ExtractCoreOut::RawParts { matched, parts });
    }
    // text / html（未知 attr 走 Dart switch default = text）。
    let mut parts: Vec<String> = Vec::new();
    for &el_id in use_ids.iter() {
        let h = doc.inner_html_filtered(el_id, Some(removed.as_slice()));
        let t = dart_trim(&h);
        if !t.is_empty() {
            parts.push(t.to_string());
        }
    }
    if parts.is_empty() {
        return Some(ExtractCoreOut::Final {
            matched,
            text: String::new(),
        });
    }
    // Dart 第 4 步：`if (a == 'text')` 才走 cleanBodyLines；其余（html 以及
    // 未知 attr 走 default 收集的 innerHtml）都直接 join。
    if a != "text" {
        let sep = if join.is_empty() { "\n" } else { join };
        let mut out = String::new();
        for (i, p) in parts.iter().enumerate() {
            if i > 0 {
                out.push_str(sep);
            }
            out.push_str(p);
        }
        return Some(ExtractCoreOut::Final { matched, text: out });
    }
    // text：等价 `cleanBodyLines(parts.join('\n'))` 的 <br>/块级切段 + `_tidy`。
    let mut buf = String::new();
    for (i, &el_id) in use_ids.iter().enumerate() {
        if i > 0 {
            buf.push('\n');
        }
        if let Some(n) = doc.node(el_id) {
            extract_walk(&doc, &n.kids, &removed, &mut buf);
        }
    }
    let lines: Vec<&str> = buf.split('\n').collect();
    let tidied = crate::article_tidy::tidy_slices(&lines);
    if !tidied.is_empty() {
        return Some(ExtractCoreOut::Final {
            matched,
            text: tidied.join("\n"),
        });
    }
    // lines 为空：Dart 回落正则去标签路径。
    let mut fallback: Vec<String> = Vec::with_capacity(parts.len());
    for p in parts.iter() {
        let sp = extract_strip_tags(p);
        fallback.push(dart_trim(&sp).to_string());
    }
    let joined = fallback.join("\n");
    let text = dart_trim(&joined).to_string();
    Some(ExtractCoreOut::Final { matched, text })
}

pub(crate) fn go_extract_dom(html: &str, spec: &GoExtractSpec<'_>) -> Option<GoExtractOut> {
    let built = match build_doc(html) {
        Some(d) => Some(d),
        None
            if spec.wrap_fragment
                && !contains_ascii_case(html, "<html")
                && !contains_ascii_case(html, "<body") =>
        {
            let wrapped = format!("<html><head></head><body>{html}</body></html>");
            build_doc(&wrapped)
        }
        None => None,
    };
    let doc = built?;
    let mut out = GoExtractOut {
        precheck_hit: false,
        next_href: String::new(),
        items: Vec::new(),
    };
    if !spec.precheck_outer_contains.is_empty() {
        let outer = doc.inner_html(DART_DOC);
        if spec
            .precheck_outer_contains
            .split('|')
            .any(|needle| !needle.is_empty() && outer.contains(needle))
        {
            out.precheck_hit = true;
            return Some(out);
        }
    }
    if spec.mode == 0 {
        // 原 DOM 代码在容器缺失时直接 break / return []，不继续找下一页链接。
        let target = go_first_by_priority(&doc, DART_DOC, spec.scope_selector)?;
        let text = go_text_walk(&doc, target, spec.br);
        let cleaned = crate::go_clean::go_clean_str(&text);
        if !cleaned.is_empty() {
            out.items
                .extend(cleaned.split('\n').map(|s| s.to_string()));
        }
        if !spec.next_text.is_empty() {
            out.next_href = go_find_next_link(&doc, spec.next_text);
        }
        return Some(out);
    }
    if spec.mode != 1 && spec.mode != 2 {
        return None;
    }
    let root = if spec.scope_selector.trim().is_empty() {
        DART_DOC
    } else {
        match go_first_by_priority(&doc, DART_DOC, spec.scope_selector) {
            Some(id) => id,
            None if spec.scope_fallback_root => DART_DOC,
            None => return Some(out),
        }
    };
    if spec.selector.trim().is_empty() {
        return Some(out);
    }
    for id in doc.select_all(root, spec.selector) {
        if !go_passes_filters(&doc, id, spec) {
            continue;
        }
        let text = go_text_walk(&doc, id, spec.br);
        let cleaned = crate::go_clean::go_clean_str(&text);
        if cleaned.is_empty() {
            continue;
        }
        if spec.mode == 1 {
            out.items.push(cleaned);
        } else {
            out.items
                .extend(cleaned.split('\n').map(|s| s.to_string()));
        }
    }
    if !spec.next_text.is_empty() {
        out.next_href = go_find_next_link(&doc, spec.next_text);
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// Go 站点目录页链接抽取（go_links.rs FFI 的后端）
// ---------------------------------------------------------------------------

/// 目录页单个 `<a>` 的三个字段（与 `go_site_adapters.dart` 的 `goAttr` /
/// `goTextClean` 逐字对齐：href/onclick 做 Dart trim，text 走 go_text_walk + go_clean）。
pub(crate) struct GoLink {
    pub href: String,
    pub onclick: String,
    pub text: String,
    pub klass: String,
}

pub(crate) struct GoLinksSpec<'a> {
    /// 作用域选择器（`|` 分隔优先级）；空 = 整份文档。
    pub scope_selector: &'a str,
    /// 链接的任一祖先必须全部带齐的 class（逗号分隔后传入）。
    pub require_ancestor_classes: &'a [&'a str],
    /// 链接的任一祖先带其中任一 class 就跳过。
    pub exclude_ancestor_classes: &'a [&'a str],
    /// 链接自身 class 属性包含任一子串就跳过（Dart 端 `contains` 语义）。
    pub exclude_link_class_contains: &'a [&'a str],
    /// 作用域选择器没命中时是否退回整份文档。
    pub scope_fallback_root: bool,
}

/// 供 `go_extract.rs::han_go_links` 调用：解析失败返回 None（Dart 回落原 DOM）。
pub(crate) fn go_links_dom(html: &str, spec: &GoLinksSpec<'_>) -> Option<Vec<GoLink>> {
    let doc = build_doc(html)?;
    let root = if spec.scope_selector.trim().is_empty() {
        DART_DOC
    } else {
        match go_first_by_priority(&doc, DART_DOC, spec.scope_selector) {
            Some(id) => id,
            None if spec.scope_fallback_root => DART_DOC,
            None => return Some(Vec::new()),
        }
    };
    let need_anc_classes = !spec.require_ancestor_classes.is_empty();
    let has_excl_anc = !spec.exclude_ancestor_classes.is_empty();
    let has_excl_link = !spec.exclude_link_class_contains.is_empty();
    let mut out: Vec<GoLink> = Vec::new();
    // 目录页元素极多，固定找 `<a>` 不必走通用 CSS 匹配器：直接先序遍历。
    let mut stack: Vec<u32> = match doc.node(root) {
        Some(n) => n.children.iter().rev().copied().collect(),
        None => return Some(out),
    };
    while let Some(id) = stack.pop() {
        let Some(node) = doc.node(id) else { continue };
        for &c in node.children.iter().rev() {
            stack.push(c);
        }
        if node.tag != "a" {
            continue;
        }
        if need_anc_classes || has_excl_anc {
            let mut found = vec![false; spec.require_ancestor_classes.len()];
            let mut excluded = false;
            let mut cur = doc.node(id).map(|n| n.parent).unwrap_or(NO_PARENT);
            while cur != NO_PARENT {
                let Some(n) = doc.node(cur) else { break };
                if need_anc_classes {
                    for (i, c) in spec.require_ancestor_classes.iter().enumerate() {
                        if !c.is_empty() && doc.has_class(cur, c) {
                            found[i] = true;
                        }
                    }
                }
                if has_excl_anc
                    && spec
                        .exclude_ancestor_classes
                        .iter()
                        .any(|c| !c.is_empty() && doc.has_class(cur, c))
                {
                    excluded = true;
                    break;
                }
                cur = n.parent;
            }
            if excluded || found.iter().any(|x| !x) {
                continue;
            }
        }
        if has_excl_link {
            let cls = doc.attr_lower(id, "class").unwrap_or("");
            if spec
                .exclude_link_class_contains
                .iter()
                .any(|s| !s.is_empty() && cls.contains(s))
            {
                continue;
            }
        }
        let href = dart_trim(doc.attr_lower(id, "href").unwrap_or("")).to_string();
        let onclick = dart_trim(doc.attr_lower(id, "onclick").unwrap_or("")).to_string();
        let raw_text = go_text_walk(&doc, id, false);
        let text = crate::go_clean::go_clean_str(&raw_text);
        let klass = doc.attr_lower(id, "class").unwrap_or("").to_string();
        out.push(GoLink {
            href,
            onclick,
            text,
            klass,
        });
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// Go 站点目录页结构化抽取（han_go_toc）
// ---------------------------------------------------------------------------

/// 目录页结构化事件：`V` 表示分卷更新（has=false 为「进入新容器但没找到卷名」，
/// 调用方按站点默认卷名重置）；`L` 表示一个链接记录。
pub(crate) struct GoTocLink {
    pub href: String,
    pub onclick: String,
    pub text: String,
    pub klass: String,
    pub name_attr: String,
    pub first_inner: String,
    pub container_text: String,
}

pub(crate) enum GoTocEvent {
    Volume { has: bool, text: String },
    Link(GoTocLink),
}

pub(crate) struct GoTocSpec<'a> {
    /// 0 = 按容器分组抽取；1 = 文档顺序扫描卷标题与链接。
    pub mode: u8,
    pub scope_selector: &'a str,
    pub scope_fallback_root: bool,
    pub container_selector: &'a str,
    pub container_priority: bool,
    pub container_required_attr: &'a str,
    pub container_parent_id: &'a str,
    pub container_exclude_classes: &'a [&'a str],
    pub container_skip_prev_class: &'a str,
    pub container_skip_prev_text: &'a str,
    pub volume_selector: &'a str,
    pub heading_selector: &'a str,
    pub link_selector: &'a str,
    pub link_first_only: bool,
    pub require_ancestor_any_classes: &'a [&'a str],
    pub exclude_ancestor_classes: &'a [&'a str],
    pub exclude_link_class_contains: &'a [&'a str],
    pub link_name_attr: &'a str,
    pub link_text_selector: &'a str,
    pub collect_container_text: bool,
}

fn go_prev_element_sibling(doc: &Doc, id: u32) -> Option<u32> {
    let n = doc.node(id)?;
    let parent = doc.node(n.parent)?;
    let mut prev: Option<u32> = None;
    for k in parent.kids.iter() {
        if let Kid::El(c) = *k {
            if c == id {
                return prev;
            }
            prev = Some(c);
        }
    }
    None
}

fn go_toc_link_allowed(doc: &Doc, id: u32, spec: &GoTocSpec<'_>) -> bool {
    let has_req = !spec.require_ancestor_any_classes.is_empty();
    let has_excl = !spec.exclude_ancestor_classes.is_empty();
    if has_req || has_excl {
        let mut req_ok = !has_req;
        let mut cur = doc.node(id).map(|n| n.parent).unwrap_or(NO_PARENT);
        while cur != NO_PARENT {
            let Some(n) = doc.node(cur) else { break };
            if has_req
                && !req_ok
                && spec
                    .require_ancestor_any_classes
                    .iter()
                    .any(|c| !c.is_empty() && doc.has_class(cur, c))
            {
                req_ok = true;
            }
            if has_excl
                && spec
                    .exclude_ancestor_classes
                    .iter()
                    .any(|c| !c.is_empty() && doc.has_class(cur, c))
            {
                return false;
            }
            cur = n.parent;
        }
        if !req_ok {
            return false;
        }
    }
    if !spec.exclude_link_class_contains.is_empty() {
        let cls = doc.attr_lower(id, "class").unwrap_or("");
        if spec
            .exclude_link_class_contains
            .iter()
            .any(|s| !s.is_empty() && cls.contains(s))
        {
            return false;
        }
    }
    true
}

fn go_toc_make_link(
    doc: &Doc,
    id: u32,
    container: u32,
    spec: &GoTocSpec<'_>,
) -> GoTocLink {
    let href = dart_trim(doc.attr_lower(id, "href").unwrap_or("")).to_string();
    let onclick = dart_trim(doc.attr_lower(id, "onclick").unwrap_or("")).to_string();
    let raw_text = go_text_walk(doc, id, false);
    let text = crate::go_clean::go_clean_str(&raw_text);
    let klass = doc.attr_lower(id, "class").unwrap_or("").to_string();
    let name_attr = if spec.link_name_attr.is_empty() {
        String::new()
    } else {
        dart_trim(doc.attr_lower(id, spec.link_name_attr).unwrap_or("")).to_string()
    };
    let first_inner = if spec.link_text_selector.is_empty() {
        String::new()
    } else {
        match doc.select_all(id, spec.link_text_selector).first().copied() {
            Some(inner) => {
                let raw = go_text_walk(doc, inner, false);
                crate::go_clean::go_clean_str(&raw)
            }
            None => String::new(),
        }
    };
    let container_text = if spec.collect_container_text && text.is_empty() {
        let raw = go_text_walk(doc, container, false);
        crate::go_clean::go_clean_str(&raw)
    } else {
        String::new()
    };
    GoTocLink {
        href,
        onclick,
        text,
        klass,
        name_attr,
        first_inner,
        container_text,
    }
}

/// 供 `go_extract.rs::han_go_toc` 调用：解析失败返回 None（Dart 回落原 DOM）。
pub(crate) fn go_toc_dom(html: &str, spec: &GoTocSpec<'_>) -> Option<Vec<GoTocEvent>> {
    // 刺猬猫等站的目录接口返回的是 HTML 片段（无 <html>/<body>），
    // package:html.parse 会自动补齐文档骨架；这里同样补一次，避免片段
    // 请求永远回落 DOM。完整页面不受影响。
    let doc = match build_doc(html) {
        Some(d) => d,
        None
            if !contains_ascii_case(html, "<html")
                && !contains_ascii_case(html, "<body") =>
        {
            let wrapped = format!("<html><head></head><body>{html}</body></html>");
            build_doc(&wrapped)?
        }
        None => return None,
    };
    let root = if spec.scope_selector.trim().is_empty() {
        DART_DOC
    } else {
        match go_first_by_priority(&doc, DART_DOC, spec.scope_selector) {
            Some(id) => id,
            None if spec.scope_fallback_root => DART_DOC,
            None => return Some(Vec::new()),
        }
    };
    let link_sel = if spec.link_selector.trim().is_empty() {
        "a"
    } else {
        spec.link_selector
    };
    let mut out: Vec<GoTocEvent> = Vec::new();
    if spec.mode == 1 {
        let heading_ids: std::collections::HashSet<u32> = if spec.heading_selector.trim().is_empty() {
            std::collections::HashSet::new()
        } else {
            doc.select_all(root, spec.heading_selector)
                .into_iter()
                .collect()
        };
        let link_ids: std::collections::HashSet<u32> =
            doc.select_all(root, link_sel).into_iter().collect();
        let mut stack: Vec<u32> = match doc.node(root) {
            Some(n) => n.children.iter().rev().copied().collect(),
            None => return Some(out),
        };
        while let Some(id) = stack.pop() {
            let Some(node) = doc.node(id) else { continue };
            for &c in node.children.iter().rev() {
                stack.push(c);
            }
            if heading_ids.contains(&id) {
                let raw = go_text_walk(&doc, id, false);
                let text = crate::go_clean::go_clean_str(&raw);
                out.push(GoTocEvent::Volume { has: true, text });
            }
            if !link_ids.contains(&id) {
                continue;
            }
            if !go_toc_link_allowed(&doc, id, spec) {
                continue;
            }
            out.push(GoTocEvent::Link(go_toc_make_link(&doc, id, root, spec)));
        }
        return Some(out);
    }

    let mut containers: Vec<u32> = if spec.container_selector.trim().is_empty() {
        vec![root]
    } else if spec.container_priority {
        let mut seen: std::collections::HashSet<u32> = std::collections::HashSet::new();
        let mut list: Vec<u32> = Vec::new();
        for part in spec.container_selector.split('|') {
            let part = part.trim();
            if part.is_empty() {
                continue;
            }
            if let Some(id) = doc.select_all(root, part).first().copied() {
                if seen.insert(id) {
                    list.push(id);
                }
            }
        }
        list
    } else {
        doc.select_all(root, spec.container_selector)
    };
    containers.retain(|&id| {
        if !spec.container_required_attr.is_empty() {
            let v = doc.attr_lower(id, spec.container_required_attr).unwrap_or("");
            if v.is_empty() {
                return false;
            }
        }
        if !spec.container_parent_id.is_empty() {
            let Some(n) = doc.node(id) else { return false };
            if n.parent == NO_PARENT
                || doc.attr_lower(n.parent, "id") != Some(spec.container_parent_id)
            {
                return false;
            }
        }
        if spec
            .container_exclude_classes
            .iter()
            .any(|c| !c.is_empty() && doc.has_class(id, c))
        {
            return false;
        }
        if !spec.container_skip_prev_class.is_empty() {
            if let Some(prev) = go_prev_element_sibling(&doc, id) {
                if doc.has_class(prev, spec.container_skip_prev_class) {
                    if spec.container_skip_prev_text.is_empty() {
                        return false;
                    }
                    let raw = go_text_walk(&doc, prev, false);
                    let text = crate::go_clean::go_clean_str(&raw);
                    if text.contains(spec.container_skip_prev_text) {
                        return false;
                    }
                }
            }
        }
        true
    });

    for cid in containers {
        if !spec.volume_selector.trim().is_empty() {
            match doc.select_all(cid, spec.volume_selector).first().copied() {
                Some(vid) => {
                    let raw = go_text_walk(&doc, vid, false);
                    let text = crate::go_clean::go_clean_str(&raw);
                    out.push(GoTocEvent::Volume { has: true, text });
                }
                None => out.push(GoTocEvent::Volume {
                    has: false,
                    text: String::new(),
                }),
            }
        }
        let mut links = doc.select_all(cid, link_sel);
        if spec.link_first_only {
            links.truncate(1);
        }
        for lid in links {
            if !go_toc_link_allowed(&doc, lid, spec) {
                continue;
            }
            out.push(GoTocEvent::Link(go_toc_make_link(&doc, lid, cid, spec)));
        }
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// Go 详情/搜索页批量字段查询（han_go_queries）
// ---------------------------------------------------------------------------

pub(crate) struct GoQuerySpec<'a> {
    pub op: &'a str,
    pub selector: &'a str,
    pub arg: &'a str,
}

fn go_query_clean_text(doc: &Doc, id: u32) -> String {
    let raw = go_text_walk(doc, id, false);
    crate::go_clean::go_clean_str(&raw)
}

/// 与 Dart `goTextClean(node, br: true)` 对齐：`<br>` 保留为换行再按行清洗。
fn go_query_clean_text_br(doc: &Doc, id: u32) -> String {
    let raw = go_text_walk(doc, id, true);
    crate::go_clean::go_clean_str(&raw)
}

/// `dt.nextElementSibling`：跳过文本/注释节点取下一个元素兄弟。
fn go_next_element_sibling(doc: &Doc, id: u32) -> Option<u32> {
    let n = doc.node(id)?;
    let parent = doc.node(n.parent)?;
    let mut seen = false;
    for k in parent.kids.iter() {
        if let Kid::El(c) = *k {
            if seen {
                return Some(c);
            }
            if c == id {
                seen = true;
            }
        }
    }
    None
}

fn go_query_meta<'s>(
    doc: &Doc,
    cache: &mut HashMap<&'s str, Vec<u32>>,
    attr: &str,
    name: &str,
    non_empty: bool,
) -> Vec<String> {
    let want = name.to_lowercase();
    let sel = if attr == "property" {
        "meta[property]"
    } else {
        "meta[name]"
    };
    for &id in select_cached(doc, cache, sel) {
        let want_val = doc.attr_lower(id, attr).unwrap_or("");
        if want_val.to_lowercase() != want {
            continue;
        }
        let content = dart_trim(doc.attr_lower(id, "content").unwrap_or("")).to_string();
        if non_empty && content.is_empty() {
            continue;
        }
        return vec![content];
    }
    Vec::new()
}

/// 同一次 `go_queries_dom` 里按 selector 缓存 `select_all` 结果：漫画详情/
/// 搜索常对同一批节点连续取 href / title / text / 内层 img 属性，避免
/// 每个查询都从根重扫整棵 DOM。
fn select_cached<'a, 's>(
    doc: &Doc,
    cache: &'a mut HashMap<&'s str, Vec<u32>>,
    selector: &'s str,
) -> &'a [u32] {
    if !cache.contains_key(selector) {
        let v = doc.select_all(DART_DOC, selector);
        cache.insert(selector, v);
    }
    cache.get(selector).map(|v| v.as_slice()).unwrap_or(&[])
}

/// `first_text`/`first_attr` 等按 `|` 优先级找首个节点时也复用本调用内的
/// selector 缓存：详情页常对同一张封面连续取 `data-src`/`src`，或连续读
/// 多个 `meta`，不必每次都从根 `select_all`。
fn first_by_priority_cached<'s>(
    doc: &Doc,
    cache: &mut HashMap<&'s str, Vec<u32>>,
    selector: &'s str,
) -> Option<u32> {
    for part in selector.split('|') {
        let s = part.trim();
        if s.is_empty() {
            continue;
        }
        if !cache.contains_key(s) {
            let v = doc.select_all(DART_DOC, s);
            cache.insert(s, v);
        }
        if let Some(&id) = cache.get(s).and_then(|v| v.first()) {
            return Some(id);
        }
    }
    None
}

fn qidian_url_path(href: &str) -> &str {
    let rest = if let Some(pos) = href.find("://") {
        let after = &href[pos + 3..];
        match after.find('/') {
            Some(j) => &after[j..],
            None => "",
        }
    } else if let Some(after) = href.strip_prefix("//") {
        match after.find('/') {
            Some(j) => &after[j..],
            None => "",
        }
    } else {
        href
    };
    let end = rest.find(|c| c == '?' || c == '#').unwrap_or(rest.len());
    &rest[..end]
}

fn qidian_leading_digits(s: &str) -> Option<(&str, &str)> {
    let n = s.bytes().take_while(|b| b.is_ascii_digit()).count();
    if n == 0 {
        None
    } else {
        Some((&s[..n], &s[n..]))
    }
}

/// 对齐起点搜索页的四条 id 规则（按顺序）：/book/<id>、
/// //m.qidian.com/chapter/<id>/0、/chapter/<id>/0、纯数字 data-bid。
fn qidian_book_id(href: &str, data_bid: &str) -> Option<String> {
    let path = qidian_url_path(href);
    if let Some(rest) = path.strip_prefix("/book/") {
        if let Some((d, _)) = qidian_leading_digits(rest) {
            return Some(d.to_string());
        }
    }
    if let Some(rest) = href.strip_prefix("//m.qidian.com/chapter/") {
        if let Some((d, tail)) = qidian_leading_digits(rest) {
            if tail.starts_with("/0") {
                return Some(d.to_string());
            }
        }
    }
    if let Some(rest) = path.strip_prefix("/chapter/") {
        if let Some((d, tail)) = qidian_leading_digits(rest) {
            if tail.starts_with("/0") {
                return Some(d.to_string());
            }
        }
    }
    let db = dart_trim(data_bid);
    if !db.is_empty() && db.bytes().all(|b| b.is_ascii_digit()) {
        return Some(db.to_string());
    }
    None
}

fn qidian_by_class_part(doc: &Doc, card: u32, part: &str) -> String {
    for e in doc.select_all(card, "[class]") {
        let cls = doc.attr_lower(e, "class").unwrap_or("");
        if !cls.contains(part) {
            continue;
        }
        let t = go_query_clean_text(doc, e);
        if !t.is_empty() {
            return t;
        }
    }
    String::new()
}

fn qidian_clean_field(s: &str) -> String {
    s.replace('\u{1f}', " ").replace('\0', " ")
}

/// 起点搜索页整卡抽取：遍历所有 <a>，按四条 URL 规则认书 id 并去重，
/// 向上找首个含卡片类名子串的祖先，再抽书名/作者/简介/封面。
/// 每行用 US 分隔 5 个字段：id、name、author、intro、cover。
fn go_query_qidian_search<'s>(
    doc: &Doc,
    cache: &mut HashMap<&'s str, Vec<u32>>,
) -> Vec<String> {
    let anchors = select_cached(doc, cache, "a").to_vec();
    let mut seen: HashSet<String> = HashSet::new();
    let mut out: Vec<String> = Vec::new();
    for a in anchors {
        let href = dart_trim(doc.attr_lower(a, "href").unwrap_or(""));
        let data_bid = doc.attr_lower(a, "data-bid").unwrap_or("");
        let Some(id) = qidian_book_id(href, data_bid) else {
            continue;
        };
        if !seen.insert(id.clone()) {
            continue;
        }
        let mut card = a;
        let mut p = doc.node(a).map(|n| n.parent).unwrap_or(NO_PARENT);
        while p != NO_PARENT && p != DART_DOC {
            let Some(pn) = doc.node(p) else { break };
            let cls = doc.attr_lower(p, "class").unwrap_or("");
            if cls.contains("y-list__item")
                || cls.contains("res-book-item")
                || cls.contains("book-img-text")
                || cls.contains("book-mid-info")
                || cls.contains("list__item")
            {
                card = p;
                break;
            }
            p = pn.parent;
        }
        let mut name = qidian_by_class_part(doc, card, "searchBookName");
        if name.is_empty() {
            name = qidian_by_class_part(doc, card, "bookName");
        }
        if name.is_empty() {
            name = qidian_by_class_part(doc, card, "book-title");
        }
        if name.is_empty() {
            name = go_query_clean_text(doc, a);
        }
        if name.is_empty() {
            continue;
        }
        let mut author = qidian_by_class_part(doc, card, "searchBookAuthor");
        if author.is_empty() {
            for x in doc.select_all(card, "a") {
                let xh = dart_trim(doc.attr_lower(x, "href").unwrap_or(""));
                if !xh.contains("/author/") {
                    continue;
                }
                let t = go_query_clean_text(doc, x);
                let t = t.strip_prefix("作者：").unwrap_or(&t).to_string();
                if !t.is_empty() {
                    author = t;
                    break;
                }
            }
        }
        let mut intro = qidian_by_class_part(doc, card, "searchBookDesc");
        if intro.is_empty() {
            intro = qidian_by_class_part(doc, card, "bookDesc");
        }
        let mut cover = String::new();
        if let Some(&img) = doc.select_all(card, "img").first() {
            let ds = dart_trim(doc.attr_lower(img, "data-src").unwrap_or(""));
            cover = if !ds.is_empty() {
                ds.to_string()
            } else {
                dart_trim(doc.attr_lower(img, "src").unwrap_or("")).to_string()
            };
        }
        out.push(format!(
            "{}\u{1f}{}\u{1f}{}\u{1f}{}\u{1f}{}",
            id,
            qidian_clean_field(&name),
            qidian_clean_field(&author),
            qidian_clean_field(&intro),
            qidian_clean_field(&cover)
        ));
    }
    out
}

/// `all_first_text` / `all_first_attr` / `all_first_near_attr` 常对同一批外层
/// 容器连续查不同的 inner（或同一 inner 取不同属性），这里把「某容器下首个
/// inner 匹配」按 (外层节点号, inner selector) 缓存，避免每个容器反复
/// `select_all` 重扫子树。
fn first_in_cached<'a, 's>(
    doc: &Doc,
    cache: &'a mut HashMap<(u32, &'s str), Vec<u32>>,
    outer: u32,
    inner: &'s str,
) -> Option<u32> {
    if inner.is_empty() {
        return Some(outer);
    }
    if !cache.contains_key(&(outer, inner)) {
        let v = doc.select_all(outer, inner);
        cache.insert((outer, inner), v);
    }
    cache.get(&(outer, inner)).and_then(|v| v.first().copied())
}

fn first_in_priority_cached<'a, 's>(
    doc: &Doc,
    cache: &'a mut HashMap<(u32, &'s str), Vec<u32>>,
    outer: u32,
    chain: &'s str,
) -> Option<u32> {
    let mut any = false;
    for part in chain.split('|') {
        let s = part.trim();
        if s.is_empty() {
            continue;
        }
        any = true;
        if let Some(id) = first_in_cached(doc, cache, outer, s) {
            return Some(id);
        }
    }
    if !any {
        Some(outer)
    } else {
        None
    }
}

/// 封面候选：对齐 `cover_tools.dart::_coversInPage`。
/// 先按 og:image / og:image:url / twitter:image / itemprop=image 的 meta content，
/// 再扫全部 `<img>`：src 存在优先（空串也算存在，不回退），否则 data-src、
/// data-original、srcset 第一项；自身 class/id/alt 或父级 class/id 含
/// cover/fengmian/bookimg/book-img/pic 才收；trim 后非空且去重，最多 12 条。
fn go_query_cover_candidates(
    doc: &Doc,
    sel_cache: &mut HashMap<&str, Vec<u32>>,
) -> Vec<String> {
    fn push_cand(out: &mut Vec<String>, raw: &str) {
        let s = dart_trim(raw);
        if s.is_empty() || out.len() >= 12 {
            return;
        }
        if !out.iter().any(|x| x == s) {
            out.push(s.to_string());
        }
    }
    let mut out: Vec<String> = Vec::new();
    const META_SELS: [&str; 4] = [
        "meta[property=\"og:image\"]",
        "meta[property=\"og:image:url\"]",
        "meta[name=\"twitter:image\"]",
        "meta[itemprop=\"image\"]",
    ];
    for sel in META_SELS {
        for &id in select_cached(doc, sel_cache, sel) {
            if let Some(v) = doc.attr_lower(id, "content") {
                push_cand(&mut out, v);
            }
        }
    }
    const HINTS: [&str; 6] = [
        "cover",
        "fengmian",
        "bookimg",
        "book-img",
        "bookimg",
        "pic",
    ];
    for &id in select_cached(doc, sel_cache, "img") {
        if out.len() >= 12 {
            break;
        }
        let src = doc
            .attr_lower(id, "src")
            .or_else(|| doc.attr_lower(id, "data-src"))
            .or_else(|| doc.attr_lower(id, "data-original"))
            .or_else(|| {
                doc.attr_lower(id, "srcset")
                    .and_then(|s| s.split(',').next())
                    .and_then(|s| s.split(' ').next())
            });
        let Some(src) = src else { continue };
        if dart_trim(src).is_empty() {
            continue;
        }
        let cls = doc.attr_lower(id, "class").unwrap_or("");
        let idv = doc.attr_lower(id, "id").unwrap_or("");
        let alt = doc.attr_lower(id, "alt").unwrap_or("");
        let self_s = format!("{cls} {idv}{alt}");
        let p = doc.node(id).map(|n| n.parent).unwrap_or(NO_PARENT);
        let (pcls, pid) = if p != NO_PARENT && p != DART_DOC {
            (
                doc.attr_lower(p, "class").unwrap_or(""),
                doc.attr_lower(p, "id").unwrap_or(""),
            )
        } else {
            ("", "")
        };
        let parent_s = format!("{pcls} {pid}");
        let near = format!("{} {}", self_s.to_lowercase(), parent_s.to_lowercase());
        if HINTS.iter().any(|h| near.contains(h)) {
            push_cand(&mut out, src);
        }
    }
    out
}

/// 批量在共享 DOM 上执行查询，结果按查询顺序返回。
/// 解析失败或未知 op 返回 None（Dart 回落原 DOM 实现）。
pub(crate) fn go_queries_dom(
    html: &str,
    specs: &[GoQuerySpec<'_>],
) -> Option<Vec<Vec<String>>> {
    let doc = build_doc(html)?;
    let mut out: Vec<Vec<String>> = Vec::with_capacity(specs.len());
    let mut sel_cache: HashMap<&str, Vec<u32>> = HashMap::new();
    let mut inner_cache: HashMap<(u32, &str), Vec<u32>> = HashMap::new();
    for spec in specs {
        let mut vals: Vec<String> = Vec::new();
        match spec.op {
            "first_text" => {
                if let Some(id) = first_by_priority_cached(&doc, &mut sel_cache, spec.selector) {
                    vals.push(go_query_clean_text(&doc, id));
                }
            }
            "first_raw_text" => {
                if let Some(id) = first_by_priority_cached(&doc, &mut sel_cache, spec.selector) {
                    vals.push(go_raw_text_walk(&doc, id));
                }
            }
            "first_attr" => {
                if let Some(id) = first_by_priority_cached(&doc, &mut sel_cache, spec.selector) {
                    let name = spec.arg.to_ascii_lowercase();
                    let v = dart_trim(doc.attr_lower(id, &name).unwrap_or("")).to_string();
                    vals.push(v);
                }
            }
            "first_text_br" => {
                if let Some(id) = first_by_priority_cached(&doc, &mut sel_cache, spec.selector) {
                    vals.push(go_query_clean_text_br(&doc, id));
                }
            }
            "all_first_text" => {
                // 每个外层容器产出一个值（找不到内层匹配给空串），保证与
                // Dart 侧按容器下标对齐，外层容器数量即结果长度。
                let inner = spec.arg.trim();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found = first_in_cached(&doc, &mut inner_cache, outer, inner);
                    vals.push(
                        found
                            .map(|x| go_query_clean_text(&doc, x))
                            .unwrap_or_default(),
                    );
                }
            }
            "all_first_text_br" => {
                // 每个外层容器取内部首个 inner 匹配的 br 清洗文本（保留换行）；
                // 找不到给空串，保证结果能按外层容器下标对齐。
                let inner = spec.arg.trim();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found = first_in_cached(&doc, &mut inner_cache, outer, inner);
                    vals.push(
                        found
                            .map(|x| go_query_clean_text_br(&doc, x))
                            .unwrap_or_default(),
                    );
                }
            }
            "all_first_attr" => {
                // arg = `内层选择器\u001f属性名`；内层为空表示取外层元素自身属性。
                let Some((inner, attr)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let inner = inner.trim();
                let name = attr.trim().to_ascii_lowercase();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found = first_in_cached(&doc, &mut inner_cache, outer, inner);
                    let v = found
                        .map(|x| dart_trim(doc.attr_lower(x, &name).unwrap_or("")).to_string())
                        .unwrap_or_default();
                    vals.push(v);
                }
            }
            "all_first_text_priority" => {
                // arg = 用 `|` 分隔的内层选择器优先级链：对每个外层容器按顺序
                // 找第一个存在的内层节点并取其清洗文本（存在但为空不回退），
                // 找不到给空串，保证结果按外层容器下标对齐。
                let chain = spec.arg.trim();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found = first_in_priority_cached(&doc, &mut inner_cache, outer, chain);
                    vals.push(
                        found
                            .map(|x| go_query_clean_text(&doc, x))
                            .unwrap_or_default(),
                    );
                }
            }
            "all_first_attr_priority" => {
                // arg = `内层选择器优先级链\u001f属性名`（链用 `|` 分隔）；
                // 按链顺序找第一个存在的内层节点取该属性 trim 值，找不到给空串。
                let Some((chain, attr)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let chain = chain.trim();
                let name = attr.trim().to_ascii_lowercase();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found = first_in_priority_cached(&doc, &mut inner_cache, outer, chain);
                    let v = found
                        .map(|x| dart_trim(doc.attr_lower(x, &name).unwrap_or("")).to_string())
                        .unwrap_or_default();
                    vals.push(v);
                }
            }
            "all_first_near_attr" => {
                // arg = `内层选择器\u001f属性名`：对每个外层节点先取其内部首个
                // inner 属性；内部没有时回退到父容器内首个 inner 属性（对齐
                // `el.querySelector(inner) ?? el.parent?.querySelector(inner)`）。
                let Some((inner, attr)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let inner = inner.trim();
                let name = attr.trim().to_ascii_lowercase();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let mut found = first_in_cached(&doc, &mut inner_cache, outer, inner);
                    if found.is_none() && !inner.is_empty() {
                        if let Some(p) = doc.node(outer).map(|n| n.parent) {
                            if p != NO_PARENT && p != DART_DOC {
                                found = first_in_cached(&doc, &mut inner_cache, p, inner);
                            }
                        }
                    }
                    let v = found
                        .map(|x| dart_trim(doc.attr_lower(x, &name).unwrap_or("")).to_string())
                        .unwrap_or_default();
                    vals.push(v);
                }
            }
            "all_text_join" => {
                // arg = 内层选择器：每个外层容器产出一个值，把该容器内全部
                // inner 匹配的清洗文本用 US（\u001f）拼起来；没有匹配给空串。
                let inner = spec.arg.trim();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found: Vec<u32> = if inner.is_empty() {
                        vec![outer]
                    } else {
                        if !inner_cache.contains_key(&(outer, inner)) {
                            let v = doc.select_all(outer, inner);
                            inner_cache.insert((outer, inner), v);
                        }
                        inner_cache.get(&(outer, inner)).cloned().unwrap_or_default()
                    };
                    let joined = found
                        .iter()
                        .map(|&x| go_query_clean_text(&doc, x))
                        .collect::<Vec<_>>()
                        .join("\u{1f}");
                    vals.push(joined);
                }
            }
            "all_attr_join" => {
                // arg = `内层选择器\u001f属性名`：每个外层容器把全部 inner 匹配的
                // 属性值用 US 拼起来；内层为空时取外层自身属性。
                let Some((inner, attr)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let inner = inner.trim();
                let name = attr.trim().to_ascii_lowercase();
                for &outer in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let found: Vec<u32> = if inner.is_empty() {
                        vec![outer]
                    } else {
                        if !inner_cache.contains_key(&(outer, inner)) {
                            let v = doc.select_all(outer, inner);
                            inner_cache.insert((outer, inner), v);
                        }
                        inner_cache.get(&(outer, inner)).cloned().unwrap_or_default()
                    };
                    let joined = found
                        .iter()
                        .map(|&x| dart_trim(doc.attr_lower(x, &name).unwrap_or("")).to_string())
                        .collect::<Vec<_>>()
                        .join("\u{1f}");
                    vals.push(joined);
                }
            }
            "first_next_sibling_text" => {
                // arg = `marker\u001f标签名`：取首个文本含 marker 的匹配元素，
                // 其下一个元素兄弟 tag 相符时返回该兄弟的清洗文本（lnovel 的 dt/dd）。
                let Some((marker, tag)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let want_tag = tag.trim().to_ascii_lowercase();
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    if !go_query_clean_text(&doc, id).contains(marker) {
                        continue;
                    }
                    let Some(sib) = go_next_element_sibling(&doc, id) else {
                        continue;
                    };
                    let Some(n) = doc.node(sib) else { continue };
                    if want_tag.is_empty() || n.tag == want_tag {
                        vals.push(go_query_clean_text(&doc, sib));
                        break;
                    }
                }
            }
            "first_text_attr_prefix" => {
                if let Some((attr, prefix)) = spec.arg.split_once('\u{1f}') {
                    let name = attr.to_ascii_lowercase();
                    for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                        let v = dart_trim(doc.attr_lower(id, &name).unwrap_or(""));
                        if v.starts_with(prefix) {
                            vals.push(go_query_clean_text(&doc, id));
                            break;
                        }
                    }
                } else {
                    return None;
                }
            }
            "all_text" => {
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    vals.push(go_query_clean_text(&doc, id));
                }
            }
            "all_text_br" => {
                // 逐个匹配元素取 br 清洗文本（保留 <br> 换行），供 QQ 阅读
                // 正文这类一次要取多组标签（p/h2..h6）的场景免整页 DOM。
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    vals.push(go_query_clean_text_br(&doc, id));
                }
            }
            "all_attr" => {
                let name = spec.arg.to_ascii_lowercase();
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let v = dart_trim(doc.attr_lower(id, &name).unwrap_or("")).to_string();
                    vals.push(v);
                }
            }
            "all_attr_present" => {
                // arg = `属性1\u001f属性2...`：每个外层元素按顺序找第一个“存在”的
                // 属性（存在但空串也算命中，对齐 Dart `attr1 ?? attr2 ?? ''`）。
                let attrs: Vec<String> = spec
                    .arg
                    .split('\u{1f}')
                    .map(|a| a.trim().to_ascii_lowercase())
                    .filter(|a| !a.is_empty())
                    .collect();
                if attrs.is_empty() {
                    return None;
                }
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let mut v = String::new();
                    for name in attrs.iter() {
                        if let Some(raw) = doc.attr_lower(id, name) {
                            v = dart_trim(raw).to_string();
                            break;
                        }
                    }
                    vals.push(v);
                }
            }
            "all_attr_or_text" => {
                // arg = `属性名\u001f内层选择器`：属性存在（含空串）用属性值，否则
                // 取内部首个 inner 清洗文本，对齐 `attr ?? querySelector(inner)?.text`。
                let Some((attr, inner)) = spec.arg.split_once('\u{1f}') else {
                    return None;
                };
                let name = attr.trim().to_ascii_lowercase();
                let inner = inner.trim();
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    if let Some(raw) = doc.attr_lower(id, &name) {
                        vals.push(dart_trim(raw).to_string());
                        continue;
                    }
                    let mut v = String::new();
                    if !inner.is_empty() {
                        if let Some(x) = doc.select_all(id, inner).first().copied() {
                            v = go_query_clean_text(&doc, x);
                        }
                    }
                    vals.push(v);
                }
            }
            "all_first_text_self" => {
                // arg = 内层选择器：内层存在（含空文本）取内层清洗文本，否则取外层
                // 自身，对齐 `querySelector(inner) ?? outer` 后取文本。
                let inner = spec.arg.trim();
                for &id in select_cached(&doc, &mut sel_cache, spec.selector) {
                    let x = if inner.is_empty() {
                        id
                    } else {
                        doc.select_all(id, inner).first().copied().unwrap_or(id)
                    };
                    vals.push(go_query_clean_text(&doc, x));
                }
            }
            "cover_candidates" => {
                vals = go_query_cover_candidates(&doc, &mut sel_cache);
            }
            "qidian_search" => {
                vals = go_query_qidian_search(&doc, &mut sel_cache);
            }
            "meta" => vals = go_query_meta(&doc, &mut sel_cache, "property", spec.arg, true),
            "meta_name" => {
                vals = go_query_meta(&doc, &mut sel_cache, "name", spec.arg, false);
            }
            _ => return None,
        }
        out.push(vals);
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// 页面摘要（page_reader.dart::digestHtml）原生抽取
// ---------------------------------------------------------------------------

pub(crate) struct PageDigestLink {
    pub href: String,
    pub text: String,
}

pub(crate) struct PageDigestField {
    pub name: String,
    pub value: String,
}

pub(crate) struct PageDigestForm {
    pub action: String,
    pub method_present: bool,
    pub method_raw: String,
    pub fields: Vec<PageDigestField>,
}

pub(crate) struct PageDigestOut {
    pub title: String,
    pub charset: String,
    pub text: String,
    pub links: Vec<PageDigestLink>,
    pub forms: Vec<PageDigestForm>,
}

const PAGE_DIGEST_BLOCKS: &[&str] = &[
    "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt",
    "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
    "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre",
    "section", "table", "tbody", "tr", "ul",
];

fn page_digest_removed(doc: &Doc, id: u32) -> bool {
    let Some(n) = doc.node(id) else { return true; };
    if matches!(
        n.tag.as_str(),
        "script" | "style" | "noscript" | "svg" | "iframe" | "template"
    ) {
        return true;
    }
    if n.tag == "meta" {
        if let Some(p) = doc.node(n.parent) {
            if p.tag == "head" {
                return true;
            }
        }
    }
    false
}

fn page_digest_plain_text(doc: &Doc, id: u32) -> String {
    let mut out = String::new();
    let mut stack: Vec<Kid> = match doc.node(id) {
        Some(n) => n.kids.iter().rev().copied().collect(),
        None => return out,
    };
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::El(c) => {
                if page_digest_removed(doc, c) {
                    continue;
                }
                if let Some(n) = doc.node(c) {
                    for &kk in n.kids.iter().rev() {
                        stack.push(kk);
                    }
                }
            }
            Kid::Comment(_) => {}
        }
    }
    out
}

fn page_digest_squash(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_ws = false;
    for ch in s.chars() {
        let c = if ch == '\u{00A0}' { ' ' } else { ch };
        if is_regex_ws(c) {
            if !in_ws {
                out.push(' ');
                in_ws = true;
            }
        } else {
            in_ws = false;
            out.push(c);
        }
    }
    dart_trim(&out).to_string()
}

fn page_digest_clean(s: &str) -> String {
    let mut stage = String::with_capacity(s.len());
    let mut in_space_run = false;
    for ch in s.chars() {
        if ch == '\r' {
            continue;
        }
        let c = if ch == '\u{00A0}' { ' ' } else { ch };
        if matches!(c, ' ' | '\t' | '\u{000C}' | '\u{000B}') {
            if !in_space_run {
                stage.push(' ');
                in_space_run = true;
            }
        } else {
            in_space_run = false;
            stage.push(c);
        }
    }
    let mut lines: Vec<&str> = Vec::new();
    for raw in stage.split('\n') {
        let v = dart_trim(raw);
        if v.is_empty() {
            if !lines.is_empty() && !lines.last().unwrap().is_empty() {
                lines.push("");
            }
        } else {
            lines.push(v);
        }
    }
    while let Some(&last) = lines.last() {
        if last.is_empty() {
            lines.pop();
        } else {
            break;
        }
    }
    lines.join("\n")
}

fn page_digest_charset(doc: &Doc) -> String {
    let mut stack: Vec<u32> = match doc.node(DART_DOC) {
        Some(n) => n.children.iter().rev().copied().collect(),
        None => return String::new(),
    };
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else { continue };
        if n.tag == "meta" {
            if let Some(v) = doc.attr_lower(id, "charset") {
                return dart_trim(v).to_string();
            }
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    String::new()
}

fn page_digest_walk_body(doc: &Doc, root: u32, out: &mut String) {
    enum Act {
        Kid(Kid),
        Newline,
    }
    let mut stack: Vec<Act> = match doc.node(root) {
        Some(n) => n.kids.iter().rev().map(|k| Act::Kid(*k)).collect(),
        None => return,
    };
    while let Some(act) = stack.pop() {
        match act {
            Act::Newline => out.push('\n'),
            Act::Kid(k) => match k {
                Kid::Text(i) => {
                    if let Some(t) = doc.texts.get(i as usize) {
                        out.push_str(t);
                    }
                }
                Kid::Comment(_) => {}
                Kid::El(c) => {
                    if page_digest_removed(doc, c) {
                        continue;
                    }
                    let Some(n) = doc.node(c) else { continue };
                    let block = PAGE_DIGEST_BLOCKS.contains(&n.tag.as_str());
                    if block {
                        out.push('\n');
                        stack.push(Act::Newline);
                    }
                    for &kk in n.kids.iter().rev() {
                        stack.push(Act::Kid(kk));
                    }
                }
            },
        }
    }
}

fn page_digest_links(doc: &Doc) -> Vec<PageDigestLink> {
    let mut links: Vec<PageDigestLink> = Vec::new();
    let mut stack: Vec<u32> = match doc.node(DART_DOC) {
        Some(n) => n.children.iter().rev().copied().collect(),
        None => return links,
    };
    while let Some(id) = stack.pop() {
        if page_digest_removed(doc, id) {
            continue;
        }
        let Some(n) = doc.node(id) else { continue };
        if n.tag == "a" {
            if let Some(raw_href) = doc.attr_lower(id, "href") {
                let href = dart_trim(raw_href);
                if !href.is_empty() && !href.starts_with("javascript:") && href != "#" {
                    let label = page_digest_squash(&page_digest_plain_text(doc, id));
                    links.push(PageDigestLink {
                        href: href.to_string(),
                        text: label,
                    });
                }
            }
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    links
}

fn page_digest_forms(doc: &Doc) -> Vec<PageDigestForm> {
    let mut forms: Vec<PageDigestForm> = Vec::new();
    let mut stack: Vec<u32> = match doc.node(DART_DOC) {
        Some(n) => n.children.iter().rev().copied().collect(),
        None => return forms,
    };
    while let Some(id) = stack.pop() {
        if page_digest_removed(doc, id) {
            continue;
        }
        let Some(n) = doc.node(id) else { continue };
        if n.tag == "form" {
            let mut fields: Vec<PageDigestField> = Vec::new();
            let mut fstack: Vec<u32> = n.children.iter().rev().copied().collect();
            while let Some(fid) = fstack.pop() {
                if page_digest_removed(doc, fid) {
                    continue;
                }
                let Some(fn_) = doc.node(fid) else { continue };
                if matches!(fn_.tag.as_str(), "input" | "select" | "textarea") {
                    let name = dart_trim(doc.attr_lower(fid, "name").unwrap_or(""));
                    if !name.is_empty() {
                        let ty = doc
                            .attr_lower(fid, "type")
                            .unwrap_or("")
                            .to_ascii_lowercase();
                        if ty != "submit" && ty != "button" && ty != "image" {
                            let value = dart_trim(doc.attr_lower(fid, "value").unwrap_or(""));
                            if let Some(existing) =
                                fields.iter_mut().find(|f| f.name == name)
                            {
                                existing.value = value.to_string();
                            } else {
                                fields.push(PageDigestField {
                                    name: name.to_string(),
                                    value: value.to_string(),
                                });
                            }
                        }
                    }
                }
                for &c in fn_.children.iter().rev() {
                    fstack.push(c);
                }
            }
            if !fields.is_empty() {
                let action = dart_trim(doc.attr_lower(id, "action").unwrap_or(""));
                let (method_present, method_raw) = match doc.attr_lower(id, "method") {
                    Some(m) => (true, m.to_string()),
                    None => (false, String::new()),
                };
                forms.push(PageDigestForm {
                    action: action.to_string(),
                    method_present,
                    method_raw,
                    fields,
                });
                if forms.len() >= 6 {
                    break;
                }
            }
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    forms
}

/// 供 `page_digest.rs` 调用：解析失败返回 None（Dart 回落原 `package:html` 实现）。
pub(crate) fn page_digest_dom(html: &str) -> Option<PageDigestOut> {
    let doc = build_doc(html)?;
    let charset = page_digest_charset(&doc);
    let mut title = String::new();
    {
        let mut stack: Vec<u32> = match doc.node(DART_DOC) {
            Some(n) => n.children.iter().rev().copied().collect(),
            None => Vec::new(),
        };
        while let Some(id) = stack.pop() {
            if page_digest_removed(&doc, id) {
                continue;
            }
            let Some(n) = doc.node(id) else { continue };
            if n.tag == "title" {
                title = page_digest_squash(&page_digest_plain_text(&doc, id));
                break;
            }
            for &c in n.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    let root = if doc.body_id != DART_DOC {
        doc.body_id
    } else if doc.html_id != DART_DOC {
        doc.html_id
    } else {
        DART_DOC
    };
    let mut raw = String::new();
    page_digest_walk_body(&doc, root, &mut raw);
    let text = page_digest_clean(&raw);
    let links = page_digest_links(&doc);
    let forms = page_digest_forms(&doc);
    Some(PageDigestOut {
        title,
        charset,
        text,
        links,
        forms,
    })
}

// ---------------------------------------------------------------------------
// 文章正文抽取（article_extractor.dart::extractArticle）的 DOM 扫描
// ---------------------------------------------------------------------------
//
// Dart 侧原实现每次整页 `package:html` 解析 + 删除噪声 + 后序统计 + 删链接墙 +
// 给候选容器打分 + 抽段落。这里把「解析 + 结构扫描」整段搬到 Rust；_tidy /
// judgeArticle / dedupeHead 留在 Dart（它们依赖用户清洗规则与质量评分）。
// 只返回按分数排序后的前 16 个候选容器（及 body 兜底）；如候选被截断且 Dart
// 需要继续试下一个，Dart 整条回落到原实现，保证结果一致。

pub(crate) struct ArticleCandOut {
    pub raw: usize,
    pub score: f64,
    pub tag: String,
    pub id: String,
    pub class: String,
    pub h1: String,
    pub paragraphs: Vec<String>,
}

pub(crate) struct ArticlePlanOut {
    pub doc_title: String,
    pub candidates: Vec<ArticleCandOut>,
    pub more: bool,
    pub body_raw: usize,
    pub body_h1: String,
    pub body_paragraphs: Vec<String>,
}

const ARTICLE_NOISE_TAGS: &[&str] = &[
    "script", "style", "noscript", "iframe", "svg", "form", "nav", "header", "footer",
    "aside",
];
const ARTICLE_CAND_TAGS: &[&str] = &["div", "article", "section", "main", "td", "center"];
const ARTICLE_LINKWALL_TAGS: &[&str] = &[
    "div", "section", "ul", "ol", "p", "dl", "aside", "table",
];
const ARTICLE_BLOCK_TAGS: &[&str] = &[
    "div", "p", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article",
    "blockquote", "pre",
];
const ARTICLE_POS_HINTS: &[&str] = &[
    "content", "article", "chapter", "read", "txt", "text", "main", "novel", "book",
    "post", "entry", "正文", "内容", "阅读",
];
const ARTICLE_NEG_HINTS: &[&str] = &[
    "comment", "footer", "header", "nav", "menu", "sidebar", "side", "advert", "banner",
    "recommend", "related", "share", "copyright", "toolbar", "pager", "crumb",
    "breadcrumb", "vote", "hot", "rank", "list",
];
const ARTICLE_CONTROL_WORDS: &[&str] = &[
    "字体", "字号", "背景色", "滚屏", "翻页", "护眼", "阅读设置", "行距", "亮度",
];
const ARTICLE_TOP_K: usize = 16;

#[derive(Clone, Copy, Default)]
struct ArticleStats {
    text_len: usize,
    link_text_len: usize,
    link_count: usize,
    p_count: usize,
}

fn article_utf16_len(s: &str) -> usize {
    s.chars().map(|c| c.len_utf16()).sum()
}

fn article_mark_removed(doc: &Doc, removed: &mut [bool], root: u32) {
    let mut stack: Vec<u32> = vec![root];
    while let Some(id) = stack.pop() {
        let Some(slot) = removed.get_mut(id as usize) else {
            continue;
        };
        if *slot {
            continue;
        }
        *slot = true;
        if let Some(n) = doc.node(id) {
            for &c in n.children.iter() {
                stack.push(c);
            }
        }
    }
}

fn article_text_live(doc: &Doc, removed: &[bool], root: u32) -> String {
    let mut out = String::new();
    let mut stack: Vec<Kid> = match doc.node(root) {
        Some(n) => n.kids.iter().rev().copied().collect(),
        None => return out,
    };
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::Comment(_) => {}
            Kid::El(c) => {
                if removed.get(c as usize).copied().unwrap_or(true) {
                    continue;
                }
                if let Some(n) = doc.node(c) {
                    for &kk in n.kids.iter().rev() {
                        stack.push(kk);
                    }
                }
            }
        }
    }
    out
}

fn article_first_tag(doc: &Doc, removed: &[bool], root: u32, tag: &str) -> Option<u32> {
    let n = doc.node(root)?;
    let mut stack: Vec<u32> = n.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        if removed.get(id as usize).copied().unwrap_or(true) {
            continue;
        }
        let Some(cur) = doc.node(id) else { continue };
        if cur.tag == tag {
            return Some(id);
        }
        for &c in cur.children.iter().rev() {
            stack.push(c);
        }
    }
    None
}

fn article_collect_tag(
    doc: &Doc,
    removed: &[bool],
    root: u32,
    tag: &str,
    out: &mut Vec<u32>,
) {
    let Some(n) = doc.node(root) else { return };
    let mut stack: Vec<u32> = n.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        if removed.get(id as usize).copied().unwrap_or(true) {
            continue;
        }
        let Some(cur) = doc.node(id) else { continue };
        if cur.tag == tag {
            out.push(id);
        }
        for &c in cur.children.iter().rev() {
            stack.push(c);
        }
    }
}

fn article_compute_stats(doc: &Doc, removed: &[bool], stats: &mut [ArticleStats]) {
    for id in (0..doc.nodes.len()).rev() {
        if removed.get(id).copied().unwrap_or(true) {
            stats[id] = ArticleStats::default();
            continue;
        }
        let Some(node) = doc.node(id as u32) else { continue };
        let mut st = ArticleStats::default();
        for k in node.kids.iter() {
            match *k {
                Kid::Text(i) => {
                    if let Some(t) = doc.texts.get(i as usize) {
                        st.text_len += article_utf16_len(t);
                    }
                }
                Kid::El(c) => {
                    if !removed.get(c as usize).copied().unwrap_or(true) {
                        let cs = stats[c as usize];
                        st.text_len += cs.text_len;
                        st.link_text_len += cs.link_text_len;
                        st.link_count += cs.link_count;
                        st.p_count += cs.p_count;
                    }
                }
                Kid::Comment(_) => {}
            }
        }
        if node.tag == "a" {
            st.link_text_len += st.text_len;
            st.link_count += 1;
        } else if node.tag == "p" {
            st.p_count += 1;
        }
        stats[id] = st;
    }
}

fn article_h1_text(doc: &Doc, removed: &[bool], container: u32) -> String {
    if let Some(h1) = article_first_tag(doc, removed, container, "h1") {
        return article_text_live(doc, removed, h1);
    }
    if let Some(h1) = article_first_tag(doc, removed, DART_DOC, "h1") {
        return article_text_live(doc, removed, h1);
    }
    String::new()
}

fn article_walk_live(doc: &Doc, removed: &[bool], root: u32, out: &mut String) {
    enum Act {
        Kid(Kid),
        EndNl,
    }
    let Some(rn) = doc.node(root) else { return };
    if rn.tag == "br" {
        out.push('\n');
        return;
    }
    let root_block = ARTICLE_BLOCK_TAGS.contains(&rn.tag.as_str());
    if root_block {
        out.push('\n');
    }
    let mut stack: Vec<Act> = Vec::new();
    if root_block {
        stack.push(Act::EndNl);
    }
    for &k in rn.kids.iter().rev() {
        stack.push(Act::Kid(k));
    }
    while let Some(act) = stack.pop() {
        match act {
            Act::EndNl => out.push('\n'),
            Act::Kid(k) => match k {
                Kid::Text(i) => {
                    if let Some(t) = doc.texts.get(i as usize) {
                        out.push_str(t);
                    }
                }
                Kid::Comment(_) => {}
                Kid::El(c) => {
                    if removed.get(c as usize).copied().unwrap_or(true) {
                        continue;
                    }
                    let Some(n) = doc.node(c) else { continue };
                    if n.tag == "br" {
                        out.push('\n');
                        continue;
                    }
                    let block = ARTICLE_BLOCK_TAGS.contains(&n.tag.as_str());
                    if block {
                        out.push('\n');
                        stack.push(Act::EndNl);
                    }
                    for &kk in n.kids.iter().rev() {
                        stack.push(Act::Kid(kk));
                    }
                }
            },
        }
    }
}

fn article_paragraphs(doc: &Doc, removed: &[bool], container: u32) -> Vec<String> {
    let mut ps: Vec<u32> = Vec::new();
    article_collect_tag(doc, removed, container, "p", &mut ps);
    if ps.len() >= 3 {
        let mut out: Vec<String> = Vec::new();
        for p in ps {
            let t = article_text_live(doc, removed, p);
            if !dart_trim(&t).is_empty() {
                out.push(t);
            }
        }
        return out;
    }
    let mut buf = String::new();
    article_walk_live(doc, removed, container, &mut buf);
    buf.split('\n').map(|s| s.to_string()).collect()
}

fn article_control_hits(text: &str) -> usize {
    if text.is_empty() {
        return 0;
    }
    let mut n = 0usize;
    for w in ARTICLE_CONTROL_WORDS.iter() {
        let mut from = 0usize;
        loop {
            let Some(off) = text[from..].find(w) else { break };
            let at = from + off;
            n += 1;
            from = at + w.len();
            if n > 12 {
                return n;
            }
        }
    }
    n
}

fn article_score(
    attr_lower: &str,
    text_len: usize,
    link_len: usize,
    p_count: usize,
    control_hits: usize,
) -> f64 {
    let mut bonus = 0.0f64;
    for w in ARTICLE_POS_HINTS.iter() {
        if attr_lower.contains(w) {
            bonus += 0.30;
        }
    }
    for w in ARTICLE_NEG_HINTS.iter() {
        if attr_lower.contains(w) {
            bonus -= 0.45;
        }
    }
    let density = if text_len == 0 {
        1.0
    } else {
        (link_len as f64 / text_len as f64).clamp(0.0, 1.0)
    };
    let base = text_len as f64 * (1.0 - density);
    let shaped = base * (1.0 + bonus);
    let ctrl_penalty = (control_hits as f64 * 0.12).clamp(0.0, 0.92);
    shaped * (1.0 - ctrl_penalty) + p_count as f64 * 30.0
}

/// 供 `article.rs` 调用；解析失败/缺少 body 返回 None，Dart 回落原 DOM 实现。
pub(crate) fn article_plan_dom(html: &str) -> Option<ArticlePlanOut> {
    let doc = build_doc(html)?;
    if doc.body_id == DART_DOC {
        return None;
    }
    let n_nodes = doc.nodes.len();
    let mut removed = vec![false; n_nodes];

    // 1) 删除噪声元素（等价于 Dart 对 10 个选择器逐个 querySelectorAll().remove()）。
    {
        let mut stack: Vec<u32> = match doc.node(DART_DOC) {
            Some(n) => n.children.iter().rev().copied().collect(),
            None => Vec::new(),
        };
        while let Some(id) = stack.pop() {
            let Some(node) = doc.node(id) else { continue };
            if ARTICLE_NOISE_TAGS.contains(&node.tag.as_str()) {
                article_mark_removed(&doc, &mut removed, id);
                continue;
            }
            for &c in node.children.iter().rev() {
                stack.push(c);
            }
        }
    }

    // 2) 删除噪声后按子树后序统计（父节点 id 恒小于子节点 id）。
    let mut stats = vec![ArticleStats::default(); n_nodes];
    article_compute_stats(&doc, &removed, &mut stats);

    // 3) 删链接墙（按文档序；父先于子，删除后子树不再参与后续统计/遍历）。
    let mut dropped_any = false;
    {
        let body_id = doc.body_id;
        let mut stack: Vec<u32> = match doc.node(DART_DOC) {
            Some(n) => n.children.iter().rev().copied().collect(),
            None => Vec::new(),
        };
        while let Some(id) = stack.pop() {
            if removed[id as usize] {
                continue;
            }
            let Some(node) = doc.node(id) else { continue };
            if id != body_id && ARTICLE_LINKWALL_TAGS.contains(&node.tag.as_str()) {
                let st = stats[id as usize];
                let len = st.text_len;
                if len >= 40
                    && len <= 1200
                    && st.link_count >= 4
                    && st.link_text_len.saturating_mul(10) >= len.saturating_mul(6)
                {
                    article_mark_removed(&doc, &mut removed, id);
                    dropped_any = true;
                    continue;
                }
            }
            for &c in node.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    if dropped_any {
        // 与 Dart 对齐：链接墙真的被删掉后重算，祖先候选不能把已删子树算进
        // raw/linkLen/pCount（否则 rawChars 虚高、链接密度也会被污染）。
        stats.fill(ArticleStats::default());
        article_compute_stats(&doc, &removed, &mut stats);
    }

    // 4) 候选容器打分（raw/linkLen/pCount 用删链接墙后的当前子树统计，
    //    controlHits 用当前 DOM 文本）。
    let mut cands: Vec<(usize, u32, usize, f64)> = Vec::new();
    {
        let mut order = 0usize;
        let mut stack: Vec<u32> = match doc.node(DART_DOC) {
            Some(n) => n.children.iter().rev().copied().collect(),
            None => Vec::new(),
        };
        while let Some(id) = stack.pop() {
            if removed[id as usize] {
                continue;
            }
            let Some(node) = doc.node(id) else { continue };
            if ARTICLE_CAND_TAGS.contains(&node.tag.as_str()) {
                let st = stats[id as usize];
                let raw = st.text_len;
                if raw >= 120 {
                    let text = article_text_live(&doc, &removed, id);
                    let ctrl = article_control_hits(&text);
                    let id_attr = doc.attr_lower(id, "id").unwrap_or("");
                    let cls = doc.attr_lower(id, "class").unwrap_or("");
                    let attr = format!("{} {}", id_attr, cls).to_lowercase();
                    let score =
                        article_score(&attr, raw, st.link_text_len, st.p_count, ctrl);
                    cands.push((order, id, raw, score));
                    order += 1;
                }
            }
            for &c in node.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    cands.sort_by(|a, b| {
        b.3.partial_cmp(&a.3)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(a.0.cmp(&b.0))
    });
    let eligible: Vec<(usize, u32, usize, f64)> =
        cands.into_iter().filter(|c| c.2 >= 200).collect();
    let more = eligible.len() > ARTICLE_TOP_K;
    let take_n = eligible.len().min(ARTICLE_TOP_K);

    let doc_title = match article_first_tag(&doc, &removed, DART_DOC, "title") {
        Some(t) => article_text_live(&doc, &removed, t),
        None => String::new(),
    };
    let mut candidates: Vec<ArticleCandOut> = Vec::with_capacity(take_n);
    for &(_, id, raw, score) in eligible.iter().take(take_n) {
        let node = doc.node(id)?;
        let h1 = article_h1_text(&doc, &removed, id);
        let paragraphs = article_paragraphs(&doc, &removed, id);
        candidates.push(ArticleCandOut {
            raw,
            score,
            tag: node.tag.clone(),
            id: doc.attr_lower(id, "id").unwrap_or("").to_string(),
            class: doc.attr_lower(id, "class").unwrap_or("").to_string(),
            h1,
            paragraphs,
        });
    }

    let body_id = doc.body_id;
    let body_text = article_text_live(&doc, &removed, body_id);
    let body_raw = article_utf16_len(&body_text);
    let body_h1 = article_h1_text(&doc, &removed, body_id);
    let body_paragraphs = article_paragraphs(&doc, &removed, body_id);

    Some(ArticlePlanOut {
        doc_title,
        candidates,
        more,
        body_raw,
        body_h1,
        body_paragraphs,
    })
}

impl Doc {
    fn node(&self, id: u32) -> Option<&RNode> {
        self.nodes.get(id as usize)
    }

    /// 元素后代文本节点按文档顺序拼接（`package:html` 的 `el.text`）。
    fn text_of(&self, id: u32) -> String {
        let mut out = String::new();
        let mut stack: Vec<Kid> = match self.node(id) {
            Some(n) => n.kids.iter().rev().copied().collect(),
            None => return out,
        };
        while let Some(k) = stack.pop() {
            match k {
                Kid::Text(i) => {
                    if let Some(t) = self.texts.get(i as usize) {
                        out.push_str(t);
                    }
                }
                Kid::El(c) => {
                    if let Some(n) = self.node(c) {
                        for &kk in n.kids.iter().rev() {
                            stack.push(kk);
                        }
                    }
                }
                Kid::Comment(_) => {}
            }
        }
        out
    }

    /// 直接文本子节点拼接（`owntext`）。
    fn own_text_of(&self, id: u32) -> String {
        let mut out = String::new();
        if let Some(n) = self.node(id) {
            for k in n.kids.iter() {
                if let Kid::Text(i) = k {
                    if let Some(t) = self.texts.get(*i as usize) {
                        out.push_str(t);
                    }
                }
            }
        }
        out
    }

    fn attr_raw(&self, id: u32, name: &str) -> Option<&str> {
        let n = self.node(id)?;
        for (k, v) in n.attrs.iter() {
            if k == name {
                return Some(v.as_str());
            }
        }
        None
    }

    fn attr_lower(&self, id: u32, name_lower: &str) -> Option<&str> {
        // 属性名解析期已小写化；name 调用方传小写或混合，这里按原名与常见小写各试一次。
        if let Some(v) = self.attr_raw(id, name_lower) {
            return Some(v);
        }
        let lower = name_lower.to_ascii_lowercase();
        if lower != name_lower {
            return self.attr_raw(id, &lower);
        }
        None
    }

    fn has_attr(&self, id: u32, name: &str) -> bool {
        self.attr_lower(id, name).is_some()
    }

    /// `CssMatcher.selectAll`：root 的**后代**元素里匹配选择器的（文档顺序）。
    fn select_all(&self, root: u32, selector: &str) -> Vec<u32> {
        let Some(groups) = css_parse_cached(selector) else {
            return Vec::new();
        };
        let mut out: Vec<u32> = Vec::new();
        let Some(rn) = self.node(root) else {
            return out;
        };
        let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
        while let Some(id) = stack.pop() {
            for g in groups.iter() {
                if self.match_steps(id, g, g.len() as isize - 1) {
                    out.push(id);
                    break;
                }
            }
            if let Some(n) = self.node(id) {
                for &c in n.children.iter().rev() {
                    stack.push(c);
                }
            }
        }
        out
    }

    /// `Element.innerHtml`（package:html 的序列化规则）。
    fn inner_html(&self, root: u32) -> String {
        self.inner_html_filtered(root, None)
    }

    /// 同 `inner_html`，但 `removed`（strip 掉的节点）连同子树不参与序列化。
    fn inner_html_filtered(&self, root: u32, removed: Option<&[bool]>) -> String {
        enum Act {
            Kid(Kid, bool),
            End(String),
        }
        let mut out = String::new();
        let Some(n) = self.node(root) else {
            return out;
        };
        let raw_ctx = is_rawtext_tag(&n.tag);
        let mut stack: Vec<Act> = n
            .kids
            .iter()
            .rev()
            .map(|k| Act::Kid(*k, raw_ctx))
            .collect();
        while let Some(act) = stack.pop() {
            match act {
                Act::End(name) => {
                    out.push_str("</");
                    out.push_str(&name);
                    out.push('>');
                }
                Act::Kid(k, raw_ctx) => match k {
                    Kid::Text(i) => {
                        let s = self
                            .texts
                            .get(i as usize)
                            .map(|x| x.as_str())
                            .unwrap_or("");
                        if raw_ctx {
                            out.push_str(s);
                        } else {
                            esc_html(s, false, &mut out);
                        }
                    }
                    Kid::Comment(i) => {
                        let s = self
                            .texts
                            .get(i as usize)
                            .map(|x| x.as_str())
                            .unwrap_or("");
                        out.push_str("<!--");
                        out.push_str(s);
                        out.push_str("-->");
                    }
                    Kid::El(c) => {
                        if let Some(rm) = removed {
                            if rm.get(c as usize).copied().unwrap_or(false) {
                                continue;
                            }
                        }
                        let Some(cn) = self.node(c) else { continue };
                        out.push('<');
                        out.push_str(&cn.tag);
                        for (k, v) in cn.attrs.iter() {
                            out.push(' ');
                            out.push_str(k);
                            out.push_str("=\"");
                            esc_html(v, true, &mut out);
                            out.push('"');
                        }
                        out.push('>');
                        if is_void_element(&cn.tag) {
                            continue;
                        }
                        // pre/textarea/listing：首个文本节点以 \n 开头时补一个
                        if cn.tag == "pre" || cn.tag == "textarea" || cn.tag == "listing" {
                            if let Some(Kid::Text(i)) = cn.kids.first() {
                                if self
                                    .texts
                                    .get(*i as usize)
                                    .map(|t| t.starts_with('\n'))
                                    .unwrap_or(false)
                                {
                                    out.push('\n');
                                }
                            }
                        }
                        stack.push(Act::End(cn.tag.clone()));
                        let child_raw = is_rawtext_tag(&cn.tag);
                        for &kk in cn.kids.iter().rev() {
                            stack.push(Act::Kid(kk, child_raw));
                        }
                    }
                },
            }
        }
        out
    }

    fn match_steps(&self, el: u32, steps: &[CStep], i: isize) -> bool {
        if i < 0 {
            return true;
        }
        let Some(st) = steps.get(i as usize) else {
            return false;
        };
        if !self.match_compound(el, &st.compound) {
            return false;
        }
        if i == 0 {
            return true;
        }
        match st.combinator {
            '>' => {
                let Some(p) = self.node(el).map(|n| n.parent) else {
                    return false;
                };
                if p == NO_PARENT || p == DART_DOC {
                    return false;
                }
                self.match_steps(p, steps, i - 1)
            }
            '+' => match self.prev_element(el) {
                Some(prev) => self.match_steps(prev, steps, i - 1),
                None => false,
            },
            '~' => {
                let mut prev = self.prev_element(el);
                while let Some(p) = prev {
                    if self.match_steps(p, steps, i - 1) {
                        return true;
                    }
                    prev = self.prev_element(p);
                }
                false
            }
            _ => {
                let Some(mut p) = self.node(el).map(|n| n.parent) else {
                    return false;
                };
                while p != NO_PARENT && p != DART_DOC {
                    if self.match_steps(p, steps, i - 1) {
                        return true;
                    }
                    p = self.node(p).map(|n| n.parent).unwrap_or(NO_PARENT);
                }
                false
            }
        }
    }

    fn prev_element(&self, el: u32) -> Option<u32> {
        let p = self.node(el)?.parent;
        if p == NO_PARENT {
            return None;
        }
        let pn = self.node(p)?;
        let pos = pn.children.iter().position(|&c| c == el)?;
        if pos == 0 {
            None
        } else {
            Some(pn.children[pos - 1])
        }
    }

    fn match_compound(&self, el: u32, c: &Compound) -> bool {
        let Some(n) = self.node(el) else {
            return false;
        };
        if let Some(t) = &c.tag {
            if t != "*" && n.tag != *t {
                return false;
            }
        }
        if let Some(id) = &c.id {
            if self.attr_lower(el, "id").unwrap_or("") != id {
                return false;
            }
        }
        for cls in c.classes.iter() {
            if !self.has_class(el, cls) {
                return false;
            }
        }
        for a in c.attrs.iter() {
            if !self.match_attr(el, a) {
                return false;
            }
        }
        for p in c.pseudos.iter() {
            if !self.match_pseudo(el, p) {
                return false;
            }
        }
        true
    }

    fn has_class(&self, el: u32, cls: &str) -> bool {
        // 对齐 Dart `CssMatcher.hasClass` / `_hasClassToken`：
        // class token 以 ECMAScript `\s`（含 tab/换行/NBSP）分隔，不是只认空格；
        // 类名自身含空白或为空时直接不匹配。
        if cls.is_empty() || cls.chars().any(is_regex_ws) {
            return false;
        }
        let Some(v) = self.attr_lower(el, "class") else {
            return false;
        };
        if v.is_empty() {
            return false;
        }
        let mut from = 0usize;
        while let Some(rel) = v[from..].find(cls) {
            let at = from + rel;
            let before = at == 0
                || v[..at]
                    .chars()
                    .next_back()
                    .map(is_regex_ws)
                    .unwrap_or(true);
            let end = at + cls.len();
            let after = end == v.len()
                || v[end..]
                    .chars()
                    .next()
                    .map(is_regex_ws)
                    .unwrap_or(true);
            if before && after {
                return true;
            }
            // 从下一个字符继续找，避免非 ASCII 类名按字节切到非法边界。
            from = at
                + v[at..]
                    .chars()
                    .next()
                    .map(|c| c.len_utf8())
                    .unwrap_or(1);
            if from >= v.len() {
                break;
            }
        }
        false
    }

    fn match_attr(&self, el: u32, expr: &str) -> bool {
        let Some(e) = attr_expr_cached(expr.trim()) else {
            return false;
        };
        let Some(v) = self.attr_lower(el, &e.name) else {
            return false;
        };
        let (Some(op), Some(raw)) = (e.op.as_deref(), e.raw.as_deref()) else {
            return true;
        };
        match op {
            "=" => v == raw,
            "~=" => split_ws_tokens(v).iter().any(|t| *t == raw),
            "^=" => v.starts_with(raw),
            "$=" => v.ends_with(raw),
            "*=" => v.contains(raw),
            "|=" => v == raw || v.starts_with(&format!("{raw}-")),
            _ => false,
        }
    }

    fn match_pseudo(&self, el: u32, p: &str) -> bool {
        if p.starts_with("not(") {
            if !p.ends_with(')') || p.len() < 5 {
                return false;
            }
            let inner = p[4..p.len() - 1].trim();
            let Some(groups) = css_parse_cached(inner) else {
                return false;
            };
            for g in groups.iter() {
                if self.match_steps(el, g, g.len() as isize - 1) {
                    return false;
                }
            }
            return true;
        }
        if p.starts_with("contains(") {
            if !p.ends_with(')') || p.len() < 10 {
                return false;
            }
            let mut arg = p[9..p.len() - 1].trim();
            if arg.len() >= 2
                && ((arg.starts_with('"') && arg.ends_with('"'))
                    || (arg.starts_with('\'') && arg.ends_with('\'')))
            {
                arg = &arg[1..arg.len() - 1];
            }
            return self.text_of(el).contains(arg);
        }
        let (name, arg): (&str, Option<&str>) = match p.find('(') {
            Some(i) if p.ends_with(')') && p.len() >= i + 2 => {
                (&p[..i], Some(p[i + 1..p.len() - 1].trim()))
            }
            _ => (p, None),
        };
        match name {
            "first-child" => self.index_among_siblings(el) == 0,
            "last-child" => {
                self.index_among_siblings(el) == self.sibling_count(el) - 1
            }
            "only-child" => self.sibling_count(el) == 1,
            "nth-child" => match arg {
                Some(a) => nth_match(a, self.index_among_siblings(el) + 1),
                None => false,
            },
            "nth-last-child" => match arg {
                Some(a) => nth_match(a, self.sibling_count(el) - self.index_among_siblings(el)),
                None => false,
            },
            "first-of-type" => self.index_among_type(el) == 0,
            "last-of-type" => self.index_among_type(el) == self.type_count(el) - 1,
            "nth-of-type" => match arg {
                Some(a) => nth_match(a, self.index_among_type(el) + 1),
                None => false,
            },
            "nth-last-of-type" => match arg {
                Some(a) => nth_match(a, self.type_count(el) - self.index_among_type(el)),
                None => false,
            },
            "empty" => !self.node(el).map(|n| n.has_nodes).unwrap_or(true),
            "root" => self.node(el).map(|n| n.parent == DART_DOC).unwrap_or(false),
            "link" | "visited" => {
                let n = self.node(el);
                n.map(|x| x.tag == "a").unwrap_or(false) && self.has_attr(el, "href")
            }
            _ => false,
        }
    }

    fn index_among_siblings(&self, el: u32) -> i64 {
        let Some(p) = self.node(el).map(|n| n.parent) else {
            return 0;
        };
        if p == NO_PARENT {
            return 0;
        }
        let Some(pn) = self.node(p) else {
            return 0;
        };
        match pn.children.iter().position(|&c| c == el) {
            Some(i) => i as i64,
            None => pn.children.len() as i64,
        }
    }

    fn sibling_count(&self, el: u32) -> i64 {
        let Some(p) = self.node(el).map(|n| n.parent) else {
            return 1;
        };
        if p == NO_PARENT {
            return 1;
        }
        match self.node(p) {
            Some(pn) => pn.children.len() as i64,
            None => 1,
        }
    }

    fn index_among_type(&self, el: u32) -> i64 {
        let Some(p) = self.node(el).map(|n| n.parent) else {
            return 0;
        };
        if p == NO_PARENT {
            return 0;
        }
        let Some(pn) = self.node(p) else {
            return 0;
        };
        let Some(tag) = self.node(el).map(|n| n.tag.as_str()) else {
            return 0;
        };
        let mut i = 0i64;
        for &c in pn.children.iter() {
            let same = self.node(c).map(|n| n.tag == tag).unwrap_or(false);
            if !same {
                continue;
            }
            if c == el {
                return i;
            }
            i += 1;
        }
        i
    }

    fn type_count(&self, el: u32) -> i64 {
        let Some(p) = self.node(el).map(|n| n.parent) else {
            return 1;
        };
        if p == NO_PARENT {
            return 1;
        }
        let Some(pn) = self.node(p) else {
            return 1;
        };
        let Some(tag) = self.node(el).map(|n| n.tag.as_str()) else {
            return 1;
        };
        let mut n = 0i64;
        for &c in pn.children.iter() {
            if self.node(c).map(|x| x.tag == tag).unwrap_or(false) {
                n += 1;
            }
        }
        n
    }
}

fn is_void_element(tag: &str) -> bool {
    matches!(
        tag,
        "area"
            | "base"
            | "br"
            | "col"
            | "command"
            | "embed"
            | "hr"
            | "img"
            | "input"
            | "keygen"
            | "link"
            | "meta"
            | "param"
            | "source"
            | "track"
            | "wbr"
    )
}

fn esc_html(s: &str, attr_mode: bool, out: &mut String) {
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '\u{00A0}' => out.push_str("&nbsp;"),
            '"' if attr_mode => out.push_str("&quot;"),
            '<' if !attr_mode => out.push_str("&lt;"),
            '>' if !attr_mode => out.push_str("&gt;"),
            _ => out.push(c),
        }
    }
}

fn split_ws_tokens(s: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut start: Option<usize> = None;
    for (i, c) in s.char_indices() {
        if is_regex_ws(c) {
            if let Some(st) = start.take() {
                out.push(&s[st..i]);
            }
        } else if start.is_none() {
            start = Some(i);
        }
    }
    if let Some(st) = start {
        out.push(&s[st..]);
    }
    out
}

// ---------------------------------------------------------------------------
// CSS 选择器（CssMatcher 移植）
// ---------------------------------------------------------------------------

#[derive(Clone, Debug, Default)]
struct Compound {
    tag: Option<String>,
    id: Option<String>,
    classes: Vec<String>,
    attrs: Vec<String>,
    pseudos: Vec<String>,
}

impl Compound {
    fn is_empty(&self) -> bool {
        self.tag.is_none()
            && self.id.is_none()
            && self.classes.is_empty()
            && self.attrs.is_empty()
            && self.pseudos.is_empty()
    }
}

#[derive(Clone, Debug)]
struct CStep {
    compound: Compound,
    /// `'\0'` = ''（第一段），其余 ' ' '>' '+' '~'
    combinator: char,
}

type CssGroups = Arc<Vec<Vec<CStep>>>;

static CSS_CACHE: OnceLock<Mutex<HashMap<String, Option<CssGroups>>>> = OnceLock::new();

fn css_cache() -> &'static Mutex<HashMap<String, Option<CssGroups>>> {
    CSS_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn css_parse_cached(selector: &str) -> Option<CssGroups> {
    let key = dart_trim(selector).to_string();
    if key.is_empty() {
        return None;
    }
    if let Ok(c) = css_cache().lock() {
        if let Some(v) = c.get(&key) {
            return v.clone();
        }
    }
    let parsed = css_parse(&key).map(Arc::new);
    if let Ok(mut c) = css_cache().lock() {
        if c.len() > 400 {
            c.clear();
        }
        c.insert(key, parsed.clone());
    }
    parsed
}

fn css_parse(selector: &str) -> Option<Vec<Vec<CStep>>> {
    let key = dart_trim(selector);
    if key.is_empty() {
        return None;
    }
    let mut groups: Vec<Vec<CStep>> = Vec::new();
    for part in split_top_level(key, ',') {
        let steps = parse_css_group(&part)?;
        if steps.is_empty() {
            return None;
        }
        groups.push(steps);
    }
    if groups.is_empty() {
        None
    } else {
        Some(groups)
    }
}

/// Dart 的 `_splitTopLevel`：忽略 [] () "" '' 内部的分隔符。
fn split_top_level(s: &str, sep: char) -> Vec<String> {
    let mut out = Vec::new();
    let mut buf = String::new();
    let mut depth: i32 = 0;
    let mut quote: Option<char> = None;
    for c in s.chars() {
        if let Some(q) = quote {
            buf.push(c);
            if c == q {
                quote = None;
            }
            continue;
        }
        if c == '"' || c == '\'' {
            quote = Some(c);
            buf.push(c);
            continue;
        }
        if c == '[' || c == '(' {
            depth += 1;
        }
        if c == ']' || c == ')' {
            depth -= 1;
        }
        if c == sep && depth == 0 {
            out.push(buf.clone());
            buf.clear();
            continue;
        }
        buf.push(c);
    }
    out.push(buf);
    out
}

#[inline]
fn is_ident_css(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || c == '-' || (c as u32) >= 0xA0
}

#[inline]
fn is_pseudo_name_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || c == '-'
}

/// `_findClose`：返回配对闭括号的字节下标。
fn find_close(s: &str, start: usize, open: char, close: char) -> Option<usize> {
    let mut depth: i32 = 0;
    let mut quote: Option<char> = None;
    let mut i = start;
    while i < s.len() {
        let c = s[i..].chars().next()?;
        if let Some(q) = quote {
            if c == q {
                quote = None;
            }
            i += c.len_utf8();
            continue;
        }
        if c == '"' || c == '\'' {
            quote = Some(c);
            i += c.len_utf8();
            continue;
        }
        if c == open {
            depth += 1;
        }
        if c == close {
            depth -= 1;
            if depth == 0 {
                return Some(i);
            }
        }
        i += c.len_utf8();
    }
    None
}

fn parse_css_group(raw: &str) -> Option<Vec<CStep>> {
    let s = dart_trim(raw);
    let mut steps: Vec<CStep> = Vec::new();
    let mut pending_combinator = ' ';
    let mut comp = Compound::default();
    let mut i = 0usize;
    while i < s.len() {
        let c = s[i..].chars().next()?;
        if c == ' ' || c == '\t' || c == '\n' {
            if !comp.is_empty() {
                let comb = if steps.is_empty() { '\0' } else { pending_combinator };
                steps.push(CStep {
                    compound: std::mem::take(&mut comp),
                    combinator: comb,
                });
                // 空白已把上一段与下一段分隔开：消费掉之前的 `+`/`>`/`~`
                // 组合器，否则 `.a + .b b` 末尾的 `b` 会错误继承 `+`。
                pending_combinator = ' ';
            }
            i += 1;
            continue;
        }
        if c == '>' || c == '+' || c == '~' {
            if !comp.is_empty() {
                let comb = if steps.is_empty() { '\0' } else { pending_combinator };
                steps.push(CStep {
                    compound: std::mem::take(&mut comp),
                    combinator: comb,
                });
            }
            pending_combinator = c;
            i += 1;
            continue;
        }
        if c == '#' {
            let mut j = i + 1;
            let mut val = String::new();
            while j < s.len() {
                let ch = s[j..].chars().next().unwrap_or('\0');
                if is_ident_css(ch) {
                    val.push(ch);
                    j += ch.len_utf8();
                } else {
                    break;
                }
            }
            if val.is_empty() {
                return None;
            }
            comp.id = Some(val);
            i = j;
            continue;
        }
        if c == '.' {
            let mut j = i + 1;
            let mut val = String::new();
            while j < s.len() {
                let ch = s[j..].chars().next().unwrap_or('\0');
                if is_ident_css(ch) {
                    val.push(ch);
                    j += ch.len_utf8();
                } else {
                    break;
                }
            }
            if val.is_empty() {
                return None;
            }
            comp.classes.push(val);
            i = j;
            continue;
        }
        if c == '[' {
            let end = find_close(s, i, '[', ']')?;
            comp.attrs.push(dart_trim(&s[i + 1..end]).to_string());
            i = end + 1;
            continue;
        }
        if c == ':' {
            let mut j = i + 1;
            if j < s.len() && s[j..].starts_with(':') {
                j += 1;
            }
            let mut name = String::new();
            while j < s.len() {
                let ch = s[j..].chars().next().unwrap_or('\0');
                if is_pseudo_name_char(ch) {
                    name.push(ch);
                    j += ch.len_utf8();
                } else {
                    break;
                }
            }
            if name.is_empty() {
                return None;
            }
            if j < s.len() && s[j..].starts_with('(') {
                let end = find_close(s, j, '(', ')')?;
                name.push_str(&s[j..=end]);
                j = end + 1;
            }
            comp.pseudos.push(name);
            i = j;
            continue;
        }
        if c == '*' {
            comp.tag = Some("*".to_string());
            i += 1;
            continue;
        }
        // 标签名
        let mut j = i;
        let mut name = String::new();
        while j < s.len() {
            let ch = s[j..].chars().next().unwrap_or('\0');
            if is_ident_css(ch) {
                name.push(ch);
                j += ch.len_utf8();
            } else {
                break;
            }
        }
        if !name.is_empty() {
            comp.tag = Some(name.to_ascii_lowercase());
            i = j;
            continue;
        }
        return None;
    }
    if !comp.is_empty() {
        let comb = if steps.is_empty() { '\0' } else { pending_combinator };
        steps.push(CStep {
            compound: comp,
            combinator: comb,
        });
    }
    Some(steps)
}

const WS_CLASS: &str = r"\t\n\x0B\x0C\r \u{00a0}\u{1680}\u{2000}-\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}\u{feff}";

#[derive(Clone, Debug)]
struct AttrExpr {
    name: String,
    op: Option<String>,
    raw: Option<String>,
}

static ATTR_CACHE: OnceLock<Mutex<HashMap<String, Option<AttrExpr>>>> = OnceLock::new();

fn attr_expr_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let pat = format!(
            r"^(?P<name>[A-Za-z0-9_\-:]+)[{WS_CLASS}]*(?:(?P<op>[~^$*|]?=)[{WS_CLASS}]*(?P<raw>.+?))?[{WS_CLASS}]*(?:[iI])?$"
        );
        Regex::new(&pat).expect("attr expr regex")
    })
}

fn attr_expr_cached(key: &str) -> Option<AttrExpr> {
    let cache = ATTR_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(c) = cache.lock() {
        if let Some(v) = c.get(key) {
            return v.clone();
        }
    }
    let parsed = parse_attr_expr(key);
    if let Ok(mut c) = cache.lock() {
        if c.len() >= 512 {
            c.clear();
        }
        c.insert(key.to_string(), parsed.clone());
    }
    parsed
}

fn parse_attr_expr(key: &str) -> Option<AttrExpr> {
    let caps = attr_expr_re().captures(key)?;
    let name = caps.name("name")?.as_str().to_ascii_lowercase();
    let op = caps.name("op").map(|m| m.as_str().to_string());
    let raw = caps.name("raw").map(|m| {
        let mut r = dart_trim(m.as_str());
        if r.len() >= 2
            && ((r.starts_with('"') && r.ends_with('"'))
                || (r.starts_with('\'') && r.ends_with('\'')))
        {
            r = &r[1..r.len() - 1];
        }
        r.to_string()
    });
    Some(AttrExpr { name, op, raw })
}

/// `_nthMatch`：解析 an+b（2 / odd / even / 2n+1 / -n+3）。
fn nth_match(expr: &str, index: i64) -> bool {
    let mut e = String::with_capacity(expr.len());
    for c in expr.chars() {
        if c == ' ' {
            continue;
        }
        e.push(c.to_ascii_lowercase());
    }
    if e == "odd" {
        return index % 2 == 1;
    }
    if e == "even" {
        return index % 2 == 0;
    }
    if let Ok(v) = e.parse::<i64>() {
        return index == v;
    }
    // ^([+-]?\d*)n([+-]\d+)?$
    let Some(npos) = e.find('n') else {
        return false;
    };
    let a_str = &e[..npos];
    let b_str = &e[npos + 1..];
    // 校验 a_str：可选 +/- 后全数字
    let a_digits = a_str
        .strip_prefix('+')
        .or_else(|| a_str.strip_prefix('-'))
        .unwrap_or(a_str);
    if !a_digits.chars().all(|c| c.is_ascii_digit()) {
        return false;
    }
    let mut a: i64 = 1;
    if a_str == "-" {
        a = -1;
    } else if !a_str.is_empty() && a_str != "+" {
        a = a_str.parse::<i64>().unwrap_or(1);
    }
    let b: i64 = if b_str.is_empty() {
        0
    } else {
        let ok = {
            let rest = b_str
                .strip_prefix('+')
                .or_else(|| b_str.strip_prefix('-'))
                .unwrap_or("");
            !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit())
        };
        if !ok {
            return false;
        }
        b_str.parse::<i64>().unwrap_or(0)
    };
    if a == 0 {
        return index == b;
    }
    let n = (index - b) as f64 / a as f64;
    n >= 0.0 && n == n.round()
}

// ---------------------------------------------------------------------------
// LegadoRule（legado_rule.dart 移植）
// ---------------------------------------------------------------------------

const EXTRACTORS: [&str; 6] = ["text", "textnodes", "owntext", "html", "all", "ownhtml"];

const ATTR_NAMES: [&str; 19] = [
    "href",
    "src",
    "content",
    "title",
    "alt",
    "value",
    "onclick",
    "data-src",
    "data-original",
    "data-lazy-src",
    "data-echo",
    "data-url",
    "data-id",
    "class",
    "id",
    "style",
    "name",
    "datetime",
    "poster",
];

const HTML_TAGS: [&str; 88] = [
    "a",
    "abbr",
    "address",
    "article",
    "aside",
    "audio",
    "b",
    "blockquote",
    "body",
    "br",
    "button",
    "canvas",
    "caption",
    "center",
    "code",
    "col",
    "dd",
    "del",
    "details",
    "div",
    "dl",
    "dt",
    "em",
    "fieldset",
    "figcaption",
    "figure",
    "font",
    "footer",
    "form",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "head",
    "header",
    "hr",
    "html",
    "i",
    "iframe",
    "img",
    "input",
    "label",
    "legend",
    "li",
    "link",
    "main",
    "map",
    "meta",
    "nav",
    "noscript",
    "object",
    "ol",
    "option",
    "p",
    "param",
    "pre",
    "q",
    "s",
    "script",
    "section",
    "select",
    "small",
    "source",
    "span",
    "strong",
    "style",
    "sub",
    "summary",
    "sup",
    "svg",
    "table",
    "tbody",
    "td",
    "textarea",
    "tfoot",
    "th",
    "thead",
    "title",
    "tr",
    "u",
    "ul",
    "video",
    "amp-img",
    "amp-carousel",
    "picture",
    "path",
];

#[derive(Clone, Debug)]
enum StepKind {
    Selector(String),
    SelfIdx,
    Children,
    Extract(String),
    Attribute(String),
    TextOf(String),
    Unsupported,
}

#[derive(Clone, Debug)]
struct LStep {
    kind: StepKind,
    index: Option<i64>,
}

static PARSE_CACHE: OnceLock<Mutex<HashMap<String, Arc<Vec<LStep>>>>> = OnceLock::new();

fn parse_cache() -> &'static Mutex<HashMap<String, Arc<Vec<LStep>>>> {
    PARSE_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn parse_rule_cached(raw: &str) -> Arc<Vec<LStep>> {
    if let Ok(c) = parse_cache().lock() {
        if let Some(v) = c.get(raw) {
            return v.clone();
        }
    }
    let steps = Arc::new(parse_uncached(raw));
    if let Ok(mut c) = parse_cache().lock() {
        if c.len() >= 512 {
            c.clear();
        }
        c.insert(raw.to_string(), steps.clone());
    }
    steps
}

/// `LegadoRule.stripHeader`。
fn strip_header(rule: &str) -> String {
    match rule.find("@Header:") {
        None => rule.to_string(),
        Some(i) => {
            let rest0 = rule[i + 8..].trim();
            let tail = if rest0.starts_with('{') {
                let mut depth: i32 = 0;
                let mut end: Option<usize> = None;
                for (j, ch) in rest0.char_indices() {
                    if ch == '{' {
                        depth += 1;
                    } else if ch == '}' {
                        depth -= 1;
                        if depth == 0 {
                            end = Some(j);
                            break;
                        }
                    }
                }
                match end {
                    Some(e) => &rest0[e + 1..],
                    None => "",
                }
            } else {
                ""
            };
            format!("{}{}", &rule[..i], tail).trim().to_string()
        }
    }
}

fn js_prefix(r: &str) -> bool {
    for kw in ["var", "let", "const", "function"] {
        if let Some(rest) = r.strip_prefix(kw) {
            if let Some(c) = rest.chars().next() {
                if is_regex_ws(c) {
                    return true;
                }
            }
        }
    }
    false
}

/// `LegadoRule.unsupported`。
pub fn is_unsupported(r: &str) -> bool {
    if r.is_empty() {
        return false;
    }
    if r.starts_with('$') || r.contains("$.") {
        return true;
    }
    if r.starts_with(":_") {
        return true;
    }
    if js_prefix(r) {
        return true;
    }
    if r.contains("result.match(") || r.contains("result.replace(") || r.contains("java.") {
        return true;
    }
    if r.contains("@js:") || r.contains("<js>") {
        return true;
    }
    if r.contains("@XPath:") || r.contains("@json:") {
        return true;
    }
    false
}

/// `LegadoRule._splitClean` / `RuleEval._splitClean` 的切分结果（只关心有没有净化段）。
fn split_clean<'a>(r: &'a str) -> Vec<&'a str> {
    if r.contains("##") {
        return r.split("##").collect();
    }
    if let Some(at) = r.rfind('@') {
        if let Some(rel) = r[at + 1..].find('#') {
            let hash = at + 1 + rel;
            return vec![&r[..hash], &r[hash + 1..]];
        }
    }
    vec![r]
}

/// `LegadoRule._splitTop`：顶层切分（跳过引号与括号内的分隔符）。
fn split_top(s: &str, sep: &str) -> Vec<String> {
    let b = s.as_bytes();
    let sepb = sep.as_bytes();
    if sepb.is_empty() {
        return vec![s.to_string()];
    }
    let sep0 = sepb[0];
    let mut out: Vec<String> = Vec::new();
    let mut depth: i32 = 0;
    let mut in_quote = false;
    let mut start = 0usize;
    let mut i = 0usize;
    while i < b.len() {
        let c = b[i];
        if c == b'"' || c == b'\'' {
            in_quote = !in_quote;
        }
        if !in_quote {
            if c == b'(' || c == b'[' {
                depth += 1;
            }
            if c == b')' || c == b']' {
                depth -= 1;
            }
            if depth == 0 && c == sep0 && (sepb.len() == 1 || b[i..].starts_with(sepb)) {
                out.push(s[start..i].to_string());
                i += sepb.len();
                start = i;
                continue;
            }
        }
        i += 1;
    }
    out.push(s[start..].to_string());
    out
}

/// `LegadoRule._splitOr`（`||` 先切，再切单 `|`）。
fn split_or_legado(s: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for a in split_top(s, "||") {
        for b in split_top(&a, "|") {
            let t = dart_trim(&b);
            if !t.is_empty() {
                out.push(t.to_string());
            }
        }
    }
    if out.is_empty() {
        vec![s.to_string()]
    } else {
        out
    }
}

/// `RuleEval._splitOr`：一次扫描里 `||` 和单 `|` 都当分隔符（只在无 JS 时走这里）。
fn split_or_rule_eval(s: &str) -> Vec<String> {
    let b = s.as_bytes();
    let mut raw: Vec<&str> = Vec::new();
    let mut depth: i32 = 0;
    let mut quote: Option<u8> = None;
    let mut start = 0usize;
    let mut i = 0usize;
    while i < b.len() {
        let c = b[i];
        if let Some(q) = quote {
            if c == q {
                quote = None;
            }
            i += 1;
            continue;
        }
        if c == b'"' || c == b'\'' {
            quote = Some(c);
            i += 1;
            continue;
        }
        if c == b'(' || c == b'[' {
            depth += 1;
        }
        if c == b')' || c == b']' {
            depth -= 1;
        }
        if depth == 0 && b[i..].starts_with(b"||") {
            raw.push(&s[start..i]);
            i += 2;
            start = i;
            continue;
        }
        if depth == 0 && c == b'|' {
            raw.push(&s[start..i]);
            i += 1;
            start = i;
            continue;
        }
        i += 1;
    }
    raw.push(&s[start..]);
    let mut res: Vec<String> = Vec::new();
    for e in raw {
        let t = dart_trim(e);
        if !t.is_empty() {
            res.push(t.to_string());
        }
    }
    if res.is_empty() {
        vec![s.to_string()]
    } else {
        res
    }
}

fn is_ident_rule(s: &str) -> bool {
    let mut it = s.chars();
    let Some(first) = it.next() else {
        return false;
    };
    if !first.is_ascii_alphabetic() {
        return false;
    }
    it.all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

fn escape_class(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 4);
    for c in s.chars() {
        let keep = c.is_ascii_alphanumeric()
            || c == '_'
            || c == '-'
            || ('\u{4e00}'..='\u{9fa5}').contains(&c);
        if keep {
            out.push(c);
        } else {
            out.push('\\');
            out.push(c);
        }
    }
    out
}

/// 找结尾数字索引：`lead` 为 `!` 或 `.`，返回 (数值, lead 的字节位置)。
fn suffix_index(s: &str, lead: u8) -> Option<(i64, usize)> {
    let b = s.as_bytes();
    let mut k = b.len();
    while k > 0 && b[k - 1].is_ascii_digit() {
        k -= 1;
    }
    if k == b.len() {
        return None;
    }
    let mut num_start = k;
    if k > 0 && b[k - 1] == b'-' {
        num_start = k - 1;
    }
    if num_start == 0 {
        return None;
    }
    if b[num_start - 1] != lead {
        return None;
    }
    let val = s[num_start..].parse::<i64>().ok()?;
    Some((val, num_start - 1))
}

fn parse_segment(raw: &str) -> Option<LStep> {
    let mut s = dart_trim(raw).to_string();
    if s.is_empty() {
        return None;
    }
    if s.len() > 5 && s.as_bytes()[..5].eq_ignore_ascii_case(b"text.") {
        let kw = dart_trim(&s[5..]).to_string();
        if kw.is_empty() {
            return None;
        }
        return Some(LStep {
            kind: StepKind::TextOf(kw),
            index: None,
        });
    }
    let lower = s.to_lowercase();
    if EXTRACTORS.contains(&lower.as_str()) {
        return Some(LStep {
            kind: StepKind::Extract(lower),
            index: None,
        });
    }
    if lower == "children" {
        return Some(LStep {
            kind: StepKind::Children,
            index: None,
        });
    }
    if ATTR_NAMES.contains(&lower.as_str()) {
        return Some(LStep {
            kind: StepKind::Attribute(lower),
            index: None,
        });
    }
    if is_ident_rule(&s) && !HTML_TAGS.contains(&lower.as_str()) {
        return Some(LStep {
            kind: StepKind::Attribute(lower),
            index: None,
        });
    }

    let mut index: Option<i64> = None;
    if let Some((v, pos)) = suffix_index(&s, b'!') {
        index = Some(v);
        s = dart_trim(&s[..pos]).to_string();
    } else if let Some((v, pos)) = suffix_index(&s, b'.') {
        index = Some(v);
        s = dart_trim(&s[..pos]).to_string();
    }

    if s.is_empty() {
        return Some(LStep {
            kind: StepKind::SelfIdx,
            index,
        });
    }

    while s.ends_with('.') && s.len() > 1 {
        s = dart_trim(&s[..s.len() - 1]).to_string();
    }
    if s.ends_with('.') {
        return None;
    }

    let sel: String;
    if let Some(rest) = s.strip_prefix("class.") {
        let rest = dart_trim(rest);
        let mut classes = String::new();
        for tok in split_ws_tokens(rest) {
            if tok.is_empty() {
                continue;
            }
            classes.push('.');
            classes.push_str(&escape_class(tok));
        }
        if classes.is_empty() {
            return None;
        }
        sel = classes;
    } else if let Some(rest) = s.strip_prefix("id.") {
        let rest = dart_trim(rest);
        if rest.is_empty() {
            return None;
        }
        let first = split_ws_tokens(rest).into_iter().next().unwrap_or("");
        if first.is_empty() {
            return None;
        }
        sel = format!("#{}", escape_class(first));
    } else if let Some(rest) = s.strip_prefix("tag.") {
        let rest = dart_trim(rest);
        let name = split_ws_tokens(rest).into_iter().next().unwrap_or("");
        if name.is_empty() {
            return None;
        }
        sel = escape_class(name);
    } else {
        sel = s;
    }
    Some(LStep {
        kind: StepKind::Selector(sel),
        index,
    })
}

fn parse_uncached(raw: &str) -> Vec<LStep> {
    let r = strip_header(dart_trim(raw));
    if r.is_empty() {
        return Vec::new();
    }
    if let Some(rest) = r.strip_prefix("@css:") {
        return vec![LStep {
            kind: StepKind::Selector(dart_trim(rest).to_string()),
            index: None,
        }];
    }
    if let Some(rest) = r.strip_prefix("css:") {
        return vec![LStep {
            kind: StepKind::Selector(dart_trim(rest).to_string()),
            index: None,
        }];
    }
    if r.starts_with("@XPath:") || r.starts_with("@json:") || r.starts_with("@js:") {
        return vec![LStep {
            kind: StepKind::Unsupported,
            index: None,
        }];
    }
    if r.starts_with("<js>") {
        return vec![LStep {
            kind: StepKind::Unsupported,
            index: None,
        }];
    }

    let mut segs: Vec<&str> = Vec::new();
    let mut start = 0usize;
    let mut i = 0usize;
    while i < r.len() {
        let ch = r[i..].chars().next().unwrap_or('\0');
        if ch == '@' {
            let rest = &r[i..];
            if rest.starts_with("@js:")
                || rest.starts_with("@XPath:")
                || rest.starts_with("@json:")
                || rest.starts_with("@css:")
            {
                break;
            }
            segs.push(&r[start..i]);
            start = i + 1;
        }
        i += ch.len_utf8();
    }
    segs.push(&r[start..]);

    let mut steps: Vec<LStep> = Vec::new();
    for seg in segs {
        if let Some(st) = parse_segment(seg) {
            if matches!(st.kind, StepKind::Unsupported) {
                return vec![LStep {
                    kind: StepKind::Unsupported,
                    index: None,
                }];
            }
            steps.push(st);
        }
    }
    steps
}

fn as_element(doc: &Doc, ctx: u32) -> Option<u32> {
    if ctx == DART_DOC {
        if doc.body_id != DART_DOC {
            Some(doc.body_id)
        } else if doc.html_id != DART_DOC {
            Some(doc.html_id)
        } else {
            None
        }
    } else if (ctx as usize) < doc.nodes.len() {
        Some(ctx)
    } else {
        None
    }
}

fn extract_value(doc: &Doc, id: u32, kind: &str) -> String {
    match kind {
        "text" | "textnodes" => collapse_ws_trim(&doc.text_of(id)),
        "owntext" => collapse_ws_trim(&doc.own_text_of(id)),
        "html" | "all" | "ownhtml" => doc.inner_html(id),
        _ => doc.text_of(id),
    }
}

// 静态正则（`_hrefFromOnclick` 用）。
macro_rules! cached_re {
    ($name:ident, $pat:expr) => {
        fn $name() -> &'static Regex {
            static RE: OnceLock<Regex> = OnceLock::new();
            RE.get_or_init(|| Regex::new($pat).expect("内置正则必须能编译"))
        }
    };
}

fn re_onclick_call() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let pat = format!(
            r#"([A-Za-z_$][A-Za-z0-9_$]*)[{WS_CLASS}]*\([{WS_CLASS}]*['"]?([0-9]+)['"]?[{WS_CLASS}]*\)"#
        );
        Regex::new(&pat).expect("onclick 正则")
    })
}

fn re_read_rewrite() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let pat = format!(
            r#"read_rewrite[{WS_CLASS}]*=[{WS_CLASS}]*['"]([^'"]*\{{cid\}}[^'"]*)['"]"#
        );
        Regex::new(&pat).expect("read_rewrite 正则")
    })
}

cached_re!(
    re_any_tpl,
    r#"['"]([^'"]*\{cid\}[^'"]*)['"]"#
);

fn re_var_assign() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let pat = format!(
            r#"([A-Za-z_$][A-Za-z0-9_$.]*)[{WS_CLASS}]*=[{WS_CLASS}]*['"]([A-Za-z0-9_-]+)['"]"#
        );
        Regex::new(&pat).expect("变量赋值正则")
    })
}

cached_re!(re_placeholder, r"\{([A-Za-z0-9_]+)\}");
cached_re!(re_placeholder_any, r"\{[A-Za-z0-9_]+\}");

fn map_set(m: &mut Vec<(String, String)>, k: &str, v: &str) {
    if let Some(e) = m.iter_mut().find(|e| e.0 == k) {
        e.1 = v.to_string();
    } else {
        m.push((k.to_string(), v.to_string()));
    }
}

fn map_put_if_absent(m: &mut Vec<(String, String)>, k: &str, v: &str) {
    if !m.iter().any(|e| e.0 == k) {
        m.push((k.to_string(), v.to_string()));
    }
}

fn onclick_scripts(doc: &Doc, root: u32) -> Option<Arc<OnclickScripts>> {
    let cached = { doc.onclick_cache.borrow().get(&root).cloned() };
    if let Some(hit) = cached {
        return hit;
    }
    let computed = compute_onclick_scripts(doc, root);
    doc.onclick_cache
        .borrow_mut()
        .insert(root, computed.clone());
    computed
}

fn compute_onclick_scripts(doc: &Doc, root: u32) -> Option<Arc<OnclickScripts>> {
    // scope.querySelectorAll('script')
    let mut scripts: Vec<u32> = Vec::new();
    let mut stack: Vec<u32> = doc
        .node(root)
        .map(|n| n.children.iter().rev().copied().collect())
        .unwrap_or_default();
    while let Some(id) = stack.pop() {
        if doc.node(id).map(|n| n.tag == "script").unwrap_or(false) {
            scripts.push(id);
        }
        if let Some(n) = doc.node(id) {
            for &c in n.children.iter().rev() {
                stack.push(c);
            }
        }
    }
    let mut texts: Vec<String> = Vec::with_capacity(scripts.len());
    for &sid in scripts.iter() {
        let js = doc.text_of(sid);
        if !js.is_empty() {
            texts.push(js);
        }
    }
    let mut tpl: Option<String> = None;
    for js in texts.iter() {
        if let Some(c) = re_read_rewrite().captures(js) {
            tpl = Some(c.get(1).map(|m| m.as_str()).unwrap_or("").to_string());
            break;
        }
    }
    if tpl.is_none() {
        for js in texts.iter() {
            if let Some(c) = re_any_tpl().captures(js) {
                tpl = Some(c.get(1).map(|m| m.as_str()).unwrap_or("").to_string());
                break;
            }
        }
    }
    let tpl = tpl?;
    if tpl.is_empty() {
        return None;
    }
    let all_js = texts.join("\n");
    let mut vars: Vec<(String, String)> = Vec::new();
    for c in re_var_assign().captures_iter(&all_js) {
        let k = c.get(1).map(|m| m.as_str()).unwrap_or("");
        let v = c.get(2).map(|m| m.as_str()).unwrap_or("");
        if k.is_empty() {
            continue;
        }
        map_set(&mut vars, k, v);
        let short = match k.rfind('.') {
            Some(i) => &k[i + 1..],
            None => k,
        };
        map_put_if_absent(&mut vars, short, v);
    }
    Some(Arc::new(OnclickScripts { tpl, vars }))
}

fn href_from_onclick(doc: &Doc, el: u32) -> String {
    let onclick = dart_trim(doc.attr_lower(el, "onclick").unwrap_or(""));
    if onclick.is_empty() {
        return String::new();
    }
    let Some(call) = re_onclick_call().captures(onclick) else {
        return String::new();
    };
    let fn_name = call.get(1).map(|m| m.as_str()).unwrap_or("");
    let cid = call.get(2).map(|m| m.as_str()).unwrap_or("");
    if fn_name.is_empty() || cid.is_empty() {
        return String::new();
    }
    // root：从 el 沿 parent 上溯到最外层元素
    let mut root = el;
    loop {
        let Some(p) = doc.node(root).map(|n| n.parent) else {
            break;
        };
        if p == NO_PARENT || p == DART_DOC {
            break;
        }
        root = p;
    }
    let Some(info) = onclick_scripts(doc, root) else {
        return String::new();
    };
    let tpl = &info.tpl;
    let vars = &info.vars;
    let lookup = |key: &str| -> Option<String> {
        if let Some((_, v)) = vars.iter().find(|e| e.0 == key) {
            if !v.is_empty() {
                return Some(v.clone());
            }
        }
        let mut hit: Option<String> = None;
        for (k, v) in vars.iter() {
            let tail = match k.rfind('_') {
                Some(i) => &k[i + 1..],
                None => k.as_str(),
            };
            if tail != key {
                continue;
            }
            if let Some(h) = &hit {
                if h != v {
                    return None;
                }
            }
            hit = Some(v.clone());
        }
        hit
    };
    let mut out = tpl.clone();
    let mut keys: Vec<String> = Vec::new();
    for c in re_placeholder().captures_iter(tpl) {
        keys.push(c.get(1).map(|m| m.as_str()).unwrap_or("").to_string());
    }
    for k in keys {
        let v: Option<String> = if k == "cid" {
            Some(cid.to_string())
        } else {
            lookup(&k)
        };
        let Some(v) = v else { return String::new() };
        if v.is_empty() {
            return String::new();
        }
        out = out.replace(&format!("{{{k}}}"), &v);
    }
    if re_placeholder_any().is_match(&out) {
        return String::new();
    }
    out
}

fn attr_value(doc: &Doc, el: u32, name: &str) -> String {
    if name == "content" {
        let c = doc
            .attr_lower(el, "content")
            .map(|s| s.to_string())
            .unwrap_or_else(|| doc.text_of(el));
        return collapse_ws_trim(&c);
    }
    if let Some(v) = doc.attr_lower(el, name) {
        return dart_trim(v).to_string();
    }
    if name == "src" {
        for k in ["data-src", "data-original", "data-lazy-src"] {
            if let Some(v) = doc.attr_lower(el, k) {
                return dart_trim(v).to_string();
            }
        }
        return String::new();
    }
    if name == "href" {
        let from_js = href_from_onclick(doc, el);
        if !from_js.is_empty() {
            return from_js;
        }
    }
    String::new()
}

/// `LegadoRule._selectByText`（迭代后序，语义同 Dart 递归 walk）。
fn select_by_text(doc: &Doc, scopes: &[u32], keyword: &str) -> Vec<u32> {
    let kw = dart_trim(keyword);
    if kw.is_empty() {
        return Vec::new();
    }
    // 【批 79】关键词不含空白时，折叠空白不可能「凭空拼出」这个关键词：
    // 折叠只把空白压成单个 ASCII 空格并 trim，不会把非空白字符挪到一起。
    // 所以原始文本里 `contains` 都不成立时，直接跳过 collapse_ws_trim 的
    // 整段分配；绝大多数未命中的节点都省一次 String 分配。
    let kw_plain = !kw.chars().any(char::is_whitespace);
    let mut exact: Option<u32> = None;
    let mut loose: Option<u32> = None;
    struct Frame {
        node: u32,
        idx: usize,
        child_hit: bool,
    }
    for &scope in scopes {
        let mut stack: Vec<Frame> = vec![Frame {
            node: scope,
            idx: 0,
            child_hit: false,
        }];
        while let Some(top) = stack.last_mut() {
            let node = top.node;
            let next_child = doc
                .node(node)
                .and_then(|n| n.children.get(top.idx).copied());
            match next_child {
                Some(c) => {
                    top.idx += 1;
                    stack.push(Frame {
                        node: c,
                        idx: 0,
                        child_hit: false,
                    });
                }
                None => {
                    let child_hit = top.child_hit;
                    stack.pop();
                    if child_hit {
                        // 后代已经命中：本节点的 own 文本不再参与判据
                        // （`hit && !child_hit` 不成立），也不必重复展开整棵子树。
                        if let Some(parent) = stack.last_mut() {
                            parent.child_hit = true;
                        }
                        continue;
                    }
                    let raw = doc.text_of(node);
                    if kw_plain && !raw.contains(kw) {
                        continue;
                    }
                    if kw_plain && raw == kw {
                        exact = Some(node);
                        break;
                    }
                    let own = collapse_ws_trim(&raw);
                    if own == kw {
                        exact = Some(node);
                        break;
                    }
                    if own.contains(kw) {
                        if loose.is_none() {
                            loose = Some(node);
                        }
                        if let Some(parent) = stack.last_mut() {
                            parent.child_hit = true;
                        }
                    }
                }
            }
        }
        if exact.is_some() {
            break;
        }
    }
    let Some(hit_el) = exact.or(loose) else {
        return Vec::new();
    };
    let mut out: Vec<u32> = Vec::new();
    let mut cur = hit_el;
    while cur != DART_DOC && cur != NO_PARENT {
        out.push(cur);
        let Some(p) = doc.node(cur).map(|n| n.parent) else {
            break;
        };
        cur = p;
    }
    out
}

fn extract_nodes(doc: &Doc, nodes: &[u32], kind: &str) -> String {
    let is_text = kind == "text" || kind == "textnodes" || kind == "owntext";
    let is_html = kind == "html" || kind == "all" || kind == "ownhtml";
    let mut buf = String::new();
    for &n in nodes {
        let v = extract_value(doc, n, kind);
        let t = dart_trim(&v);
        if t.is_empty() {
            continue;
        }
        if !is_text && !is_html {
            return t.to_string();
        }
        if !buf.is_empty() {
            buf.push(if is_html { '\n' } else { ' ' });
        }
        buf.push_str(t);
    }
    buf
}

fn attr_nodes(doc: &Doc, nodes: &[u32], name: &str) -> String {
    for &n in nodes {
        let v = attr_value(doc, n, name);
        let t = dart_trim(&v);
        if t.is_empty() {
            continue;
        }
        return t.to_string();
    }
    String::new()
}

fn eval_at(doc: &Doc, part: &str, ctx: u32) -> String {
    let steps = parse_rule_cached(part);
    if steps.is_empty() {
        return String::new();
    }
    if matches!(steps[0].kind, StepKind::Unsupported) {
        return SENTINEL.to_string();
    }
    let mut nodes: Vec<u32> = Vec::new();
    if let Some(root) = as_element(doc, ctx) {
        nodes.push(root);
    }
    for st in steps.iter() {
        match &st.kind {
            StepKind::TextOf(kw) => {
                let picked = select_by_text(doc, &nodes, kw);
                if picked.is_empty() {
                    return String::new();
                }
                nodes = picked;
                continue;
            }
            StepKind::Extract(kind) => {
                return extract_nodes(doc, &nodes, kind);
            }
            StepKind::Attribute(name) => {
                return attr_nodes(doc, &nodes, name);
            }
            StepKind::Children => {
                let mut next: Vec<u32> = Vec::new();
                for &n in nodes.iter() {
                    if let Some(nd) = doc.node(n) {
                        next.extend_from_slice(&nd.children);
                    }
                }
                nodes = next;
            }
            StepKind::SelfIdx => {
                // 仅索引：在当前节点集合里挑第 n 个
                if nodes.is_empty() {
                    return String::new();
                }
                if let Some(idx) = st.index {
                    let len = nodes.len() as i64;
                    let i = if idx < 0 { len + idx } else { idx };
                    if i < 0 || i >= len {
                        return String::new();
                    }
                    nodes = vec![nodes[i as usize]];
                }
            }
            StepKind::Selector(sel) => {
                let mut next: Vec<u32> = Vec::new();
                for &n in nodes.iter() {
                    next.extend(doc.select_all(n, sel));
                }
                if let Some(idx) = st.index {
                    if next.is_empty() {
                        return String::new();
                    }
                    let len = next.len() as i64;
                    let i = if idx < 0 { len + idx } else { idx };
                    if i < 0 || i >= len {
                        return String::new();
                    }
                    nodes = vec![next[i as usize]];
                } else {
                    nodes = next;
                }
            }
            StepKind::Unsupported => return SENTINEL.to_string(),
        }
        if nodes.is_empty() {
            return String::new();
        }
    }
    for &n in nodes.iter() {
        let t = extract_value(doc, n, "text");
        let tt = dart_trim(&t);
        if !tt.is_empty() {
            return tt.to_string();
        }
    }
    String::new()
}

fn eval_and(doc: &Doc, body: &str, ctx: u32) -> String {
    let parts = split_top(body, "&&");
    if parts.len() == 1 {
        return eval_at(doc, &parts[0], ctx);
    }
    let mut buf = String::new();
    for p in parts.iter() {
        let v = eval_at(doc, p, ctx);
        if v.is_empty() {
            continue;
        }
        if v == SENTINEL || v == FALLBACK {
            if v == FALLBACK {
                return v;
            }
            continue;
        }
        if !buf.is_empty() {
            buf.push('\n');
        }
        buf.push_str(&v);
    }
    buf
}

fn eval_or_legado(doc: &Doc, body: &str, ctx: u32) -> String {
    for alt in split_or_legado(body) {
        let v = eval_and(doc, &alt, ctx);
        if v.is_empty() {
            continue;
        }
        if v == SENTINEL || v == FALLBACK {
            return v;
        }
        return v;
    }
    String::new()
}

fn select_one(doc: &Doc, rule: &str, ctx: u32) -> Vec<u32> {
    let steps = parse_rule_cached(dart_trim(rule));
    if steps.is_empty() {
        return Vec::new();
    }
    if matches!(steps[0].kind, StepKind::Unsupported) {
        return Vec::new();
    }
    let mut nodes: Vec<u32> = Vec::new();
    if let Some(root) = as_element(doc, ctx) {
        nodes.push(root);
    }
    for st in steps.iter() {
        match &st.kind {
            StepKind::TextOf(kw) => {
                let picked = select_by_text(doc, &nodes, kw);
                if picked.is_empty() {
                    return Vec::new();
                }
                nodes = picked;
                continue;
            }
            StepKind::Extract(_) | StepKind::Attribute(_) => break,
            StepKind::Children => {
                let mut next: Vec<u32> = Vec::new();
                for &n in nodes.iter() {
                    if let Some(nd) = doc.node(n) {
                        next.extend_from_slice(&nd.children);
                    }
                }
                if let Some(idx) = st.index {
                    if next.is_empty() {
                        return Vec::new();
                    }
                    let len = next.len() as i64;
                    let i = if idx < 0 { len + idx } else { idx };
                    if i < 0 || i >= len {
                        return Vec::new();
                    }
                    nodes = vec![next[i as usize]];
                } else {
                    nodes = next;
                }
            }
            StepKind::SelfIdx => {
                if nodes.is_empty() {
                    return Vec::new();
                }
                if let Some(idx) = st.index {
                    let len = nodes.len() as i64;
                    let i = if idx < 0 { len + idx } else { idx };
                    if i < 0 || i >= len {
                        return Vec::new();
                    }
                    nodes = vec![nodes[i as usize]];
                }
            }
            StepKind::Selector(sel) => {
                let mut next: Vec<u32> = Vec::new();
                for &n in nodes.iter() {
                    next.extend(doc.select_all(n, sel));
                }
                if let Some(idx) = st.index {
                    if next.is_empty() {
                        return Vec::new();
                    }
                    let len = next.len() as i64;
                    let i = if idx < 0 { len + idx } else { idx };
                    if i < 0 || i >= len {
                        return Vec::new();
                    }
                    nodes = vec![next[i as usize]];
                } else {
                    nodes = next;
                }
            }
            StepKind::Unsupported => return Vec::new(),
        }
        if nodes.is_empty() {
            return Vec::new();
        }
    }
    nodes
}

fn select_nodes(doc: &Doc, rule: &str, ctx: u32) -> Vec<u32> {
    let r = strip_header(dart_trim(rule));
    if r.is_empty() || is_unsupported(&r) {
        return Vec::new();
    }
    for alt in split_or_legado(&r) {
        let nodes = select_one(doc, &alt, ctx);
        if !nodes.is_empty() {
            return nodes;
        }
    }
    Vec::new()
}

/// `RuleEval.list` 的 HTML 分支。返回 None = 规则含 Rust 不处理的能力（JS/JSONPath），交回 Dart。
pub fn rule_list(doc: &Doc, rule: &str) -> Option<Vec<u32>> {
    let r = strip_header(dart_trim(rule));
    if r.is_empty() {
        return Some(Vec::new());
    }
    if r.starts_with(":_") {
        return Some(Vec::new());
    }
    if is_unsupported(&r) {
        return None;
    }
    for alt in split_or_rule_eval(&r) {
        let t = dart_trim(&alt);
        if t.is_empty() {
            continue;
        }
        if t.starts_with("<js>") || t.starts_with('$') {
            return None;
        }
        let nodes = select_nodes(doc, t, DART_DOC);
        if !nodes.is_empty() {
            return Some(nodes);
        }
    }
    Some(Vec::new())
}

/// `LegadoRule.evaluate(rule, ctx)`：返回 None = 需要 Dart 回落（JS/JSONPath/单 `#` 净化）。
pub fn eval_rule_native(doc: &Doc, rule: &str, ctx: u32) -> Option<String> {
    let r = strip_header(dart_trim(rule));
    if r.is_empty() {
        return Some(String::new());
    }
    if is_unsupported(&r) {
        return None;
    }
    let parts = split_clean(&r);
    if parts.len() > 1 {
        return None;
    }
    let text = eval_or_legado(doc, parts[0], ctx);
    if text == FALLBACK {
        return None;
    }
    if text == SENTINEL {
        return Some(String::new());
    }
    Some(dart_trim(&text).to_string())
}

/// 按节点号求值（`NODE_DOC_ROOT` = documentElement）。
pub fn eval_on_node(doc: &Doc, node: u32, rule: &str) -> Option<String> {
    let ctx = if node == NODE_DOC_ROOT {
        doc.html_id
    } else {
        node
    };
    if ctx != DART_DOC && (ctx as usize) >= doc.nodes.len() {
        return None;
    }
    eval_rule_native(doc, rule, ctx)
}

// ---------------------------------------------------------------------------
// Go 站点点名解析：笔趣阁 345 搜索 / AI 下载入口探测
// ---------------------------------------------------------------------------

fn first_descendant_tag(doc: &Doc, root: u32, tag: &str) -> Option<u32> {
    let rn = doc.node(root)?;
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let n = doc.node(id)?;
        if n.tag == tag {
            return Some(id);
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    None
}

fn collect_descendant_elements(doc: &Doc, root: u32, tags: &[&str]) -> Vec<u32> {
    let mut out = Vec::new();
    let Some(rn) = doc.node(root) else {
        return out;
    };
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else {
            continue;
        };
        if tags.contains(&n.tag.as_str()) {
            out.push(id);
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    out
}

/// Dart `_goRe13 = RegExp(r'/book/(\d+)')` 的首个匹配捕获组（ASCII 数字）。
fn find_book_id(href: &str) -> Option<String> {
    let bytes = href.as_bytes();
    let mut i = 0usize;
    while i + 6 <= bytes.len() {
        if &bytes[i..i + 6] == b"/book/" {
            let mut j = i + 6;
            while j < bytes.len() && bytes[j].is_ascii_digit() {
                j += 1;
            }
            if j > i + 6 {
                return Some(href[i + 6..j].to_string());
            }
        }
        i += 1;
    }
    None
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Biquge345Item {
    pub(crate) id: String,
    pub(crate) name: String,
    pub(crate) author: String,
    pub(crate) latest: String,
}

fn climb_has_class(doc: &Doc, mut p: u32, cls: &str) -> bool {
    while p != NO_PARENT && p != DART_DOC {
        if doc.has_class(p, cls) {
            return true;
        }
        p = doc.node(p).map(|n| n.parent).unwrap_or(NO_PARENT);
    }
    false
}

fn climb_first_class<'a>(doc: &Doc, mut p: u32, classes: &[&'a str]) -> Option<&'a str> {
    while p != NO_PARENT && p != DART_DOC {
        for &c in classes {
            if doc.has_class(p, c) {
                return Some(c);
            }
        }
        p = doc.node(p).map(|n| n.parent).unwrap_or(NO_PARENT);
    }
    None
}

/// 与 Dart `_biquge345Search` 等价，另修两个旧缺陷：
/// 1. `.name` 里首个链接是空文本（封面/图标）时不再产出空书名卡片、也不占用 id；
/// 2. 改为找到首个非空书名链接，后面的真实书名链接仍能正常取出。
pub(crate) fn biquge345_search_dom(html: &str) -> Option<Vec<Biquge345Item>> {
    let doc = build_doc(html)?;
    let mut out: Vec<Biquge345Item> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for ul in doc.select_all(DART_DOC, "[class]") {
        if !doc.has_class(ul, "search") {
            continue;
        }
        let Some(uln) = doc.node(ul) else {
            continue;
        };
        let children = uln.children.clone();
        for li in children {
            let Some(lin) = doc.node(li) else {
                continue;
            };
            if lin.tag != "li" || doc.has_class(li, "fen") {
                continue;
            }
            let anchors = doc.select_all(li, "a");
            let mut title_a: Option<u32> = None;
            let mut title_name = String::new();
            for &a in &anchors {
                let parent = doc.node(a).map(|n| n.parent).unwrap_or(NO_PARENT);
                if !climb_has_class(&doc, parent, "name") {
                    continue;
                }
                let name = go_query_clean_text(&doc, a);
                if name.is_empty() {
                    continue;
                }
                title_a = Some(a);
                title_name = name;
                break;
            }
            let Some(a) = title_a else {
                continue;
            };
            let href_raw = doc.attr_lower(a, "href").unwrap_or("");
            let href = dart_trim(href_raw);
            let Some(id) = find_book_id(href) else {
                continue;
            };
            if !seen.insert(id.clone()) {
                continue;
            }
            let mut author = String::new();
            let mut latest = String::new();
            for &x in &anchors {
                let parent = doc.node(x).map(|n| n.parent).unwrap_or(NO_PARENT);
                if let Some(hit) = climb_first_class(&doc, parent, &["zuo", "jie"]) {
                    let t = go_query_clean_text(&doc, x);
                    if hit == "zuo" {
                        author = t;
                    } else {
                        latest = t;
                    }
                }
            }
            out.push(Biquge345Item {
                id,
                name: title_name,
                author,
                latest,
            });
        }
    }
    Some(out)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DownloadProbeElement {
    pub(crate) tag: String,
    pub(crate) href: String,
    pub(crate) onclick: String,
    pub(crate) has_download: bool,
    pub(crate) label: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DownloadProbeForm {
    pub(crate) action: String,
    pub(crate) method: String,
    pub(crate) said: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DownloadProbeOut {
    pub(crate) title: String,
    pub(crate) elements: Vec<DownloadProbeElement>,
    pub(crate) forms: Vec<DownloadProbeForm>,
}

fn download_label(doc: &Doc, id: u32, tag: &str) -> String {
    let mut raw = String::new();
    if tag == "input" || tag == "area" {
        raw.push_str(doc.attr_lower(id, "value").unwrap_or(""));
        raw.push(' ');
        raw.push_str(doc.attr_lower(id, "alt").unwrap_or(""));
    } else {
        raw.push_str(&doc.text_of(id));
    }
    raw.push(' ');
    if let Some(img) = first_descendant_tag(doc, id, "img") {
        raw.push_str(doc.attr_lower(img, "alt").unwrap_or(""));
    }
    raw.push(' ');
    raw.push_str(doc.attr_lower(id, "title").unwrap_or(""));
    raw.push(' ');
    raw.push_str(doc.attr_lower(id, "aria-label").unwrap_or(""));
    collapse_ws_trim(&raw)
}

/// 供 AI `web_fetch` / `probe_downloads` 使用：一次 DOM 扫描同时给出
/// 页面标题、所有 `a/area/button/input` 候选（含按 Dart `_labelOf` 拼好的
/// squashed 文案）与所有 `form`（含 `_fromForm` 拼接的 said 串）。
/// 下载判定、URL 解析与排序仍留在 Dart，原生侧只做逐节点提取。
pub(crate) fn download_probe_dom(html: &str) -> Option<DownloadProbeOut> {
    let doc = build_doc(html)?;
    let title = first_descendant_tag(&doc, DART_DOC, "title")
        .map(|id| collapse_ws_trim(&doc.text_of(id)))
        .unwrap_or_default();
    let mut elements = Vec::new();
    for id in collect_descendant_elements(&doc, DART_DOC, &["a", "area", "button", "input"]) {
        let Some(n) = doc.node(id) else {
            continue;
        };
        let tag = n.tag.clone();
        elements.push(DownloadProbeElement {
            tag: tag.clone(),
            href: dart_trim(doc.attr_lower(id, "href").unwrap_or("")).to_string(),
            onclick: dart_trim(doc.attr_lower(id, "onclick").unwrap_or("")).to_string(),
            has_download: doc.has_attr(id, "download"),
            label: download_label(&doc, id, &tag),
        });
    }
    let mut forms = Vec::new();
    for id in collect_descendant_elements(&doc, DART_DOC, &["form"]) {
        let action = dart_trim(doc.attr_lower(id, "action").unwrap_or("")).to_string();
        let method = doc.attr_lower(id, "method").unwrap_or("get").to_string();
        let mut said = String::new();
        for el in collect_descendant_elements(&doc, id, &["input", "button", "a"]) {
            said.push_str(doc.attr_lower(el, "value").unwrap_or(""));
            said.push_str(doc.attr_lower(el, "onclick").unwrap_or(""));
            let t = doc.text_of(el);
            if !t.is_empty() {
                said.push_str(&t);
            }
        }
        forms.push(DownloadProbeForm {
            action,
            method,
            said,
        });
    }
    Some(DownloadProbeOut {
        title,
        elements,
        forms,
    })
}

// ---------------------------------------------------------------------------
// 文档注册表（全局句柄表 + LRU 淘汰）
// ---------------------------------------------------------------------------

struct Registry {
    docs: HashMap<u64, Doc>,
    order: VecDeque<u64>,
    next_id: u64,
}

const MAX_DOCS: usize = 16;

static REG: OnceLock<Mutex<Registry>> = OnceLock::new();

fn registry() -> &'static Mutex<Registry> {
    REG.get_or_init(|| {
        Mutex::new(Registry {
            docs: HashMap::new(),
            order: VecDeque::new(),
            next_id: 1,
        })
    })
}

pub fn doc_open(html: &str) -> u64 {
    let Some(doc) = build_doc(html) else {
        return 0;
    };
    let Ok(mut g) = registry().lock() else {
        return 0;
    };
    while g.docs.len() >= MAX_DOCS {
        let Some(old) = g.order.pop_front() else {
            break;
        };
        g.docs.remove(&old);
    }
    let id = g.next_id;
    g.next_id = g.next_id.wrapping_add(1);
    if g.next_id == 0 {
        g.next_id = 1;
    }
    g.docs.insert(id, doc);
    g.order.push_back(id);
    id
}

pub fn doc_close(id: u64) {
    if id == 0 {
        return;
    }
    if let Ok(mut g) = registry().lock() {
        g.docs.remove(&id);
        if let Some(pos) = g.order.iter().position(|&x| x == id) {
            g.order.remove(pos);
        }
    }
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

fn alloc_out(len: usize) -> *mut u8 {
    let sz = if len == 0 { 1 } else { len };
    match std::alloc::Layout::from_size_align(sz, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

unsafe fn write_out(bytes: &[u8], out_len: *mut usize) -> *mut u8 {
    let p = alloc_out(bytes.len());
    if p.is_null() {
        *out_len = 0;
        return std::ptr::null_mut();
    }
    if !bytes.is_empty() {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len());
    }
    *out_len = bytes.len();
    p
}

unsafe fn str_arg<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if len == 0 {
        return Some("");
    }
    if ptr.is_null() {
        return None;
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
}

/// 打开一份 HTML 文档，返回句柄（0 = 失败，调用方走 Dart）。
///
/// # Safety
/// `(ptr, len)` 必须是有效 UTF-8。
#[no_mangle]
pub unsafe extern "C" fn han_rule_open(ptr: *const u8, len: usize) -> u64 {
    let Some(html) = str_arg(ptr, len) else {
        return 0;
    };
    doc_open(html)
}

/// 关闭文档句柄（幂等）。Dart Finalizer / 显式释放都会调。
#[no_mangle]
pub extern "C" fn han_rule_close(doc_id: u64) {
    doc_close(doc_id);
}

/// 列表规则求值。输出：小端 `u32 count` + count 个 `u32` 节点号。
/// 返回 null = 规则含 Rust 不支持的能力（JS/JSONPath 等），交回 Dart。
///
/// # Safety
/// 句柄有效或已淘汰；`rule` 为有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_rule_list(
    doc_id: u64,
    rule_ptr: *const u8,
    rule_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(rule) = str_arg(rule_ptr, rule_len) else {
        return std::ptr::null_mut();
    };
    let Ok(g) = registry().lock() else {
        return std::ptr::null_mut();
    };
    let Some(doc) = g.docs.get(&doc_id) else {
        return std::ptr::null_mut();
    };
    let Some(ids) = rule_list(doc, rule) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(4 + ids.len() * 4);
    buf.extend_from_slice(&(ids.len() as u32).to_le_bytes());
    for id in ids {
        buf.extend_from_slice(&id.to_le_bytes());
    }
    write_out(&buf, out_len)
}

/// 单值规则求值。返回 null = 不支持/句柄失效（交回 Dart）；非空指针 + out_len=0 = 空串。
///
/// # Safety
/// 同 [han_rule_list]。
#[no_mangle]
pub unsafe extern "C" fn han_rule_eval(
    doc_id: u64,
    node_id: u32,
    rule_ptr: *const u8,
    rule_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(rule) = str_arg(rule_ptr, rule_len) else {
        return std::ptr::null_mut();
    };
    let Ok(g) = registry().lock() else {
        return std::ptr::null_mut();
    };
    let Some(doc) = g.docs.get(&doc_id) else {
        return std::ptr::null_mut();
    };
    let Some(v) = eval_on_node(doc, node_id, rule) else {
        return std::ptr::null_mut();
    };
    write_out(v.as_bytes(), out_len)
}

/// 取元素原始属性值（未 trim、已解实体）。返回 null = 句柄失效或属性不存在。
///
/// # Safety
/// 同 [han_rule_list]；`name` 为有效 UTF-8。
#[no_mangle]
pub unsafe extern "C" fn han_rule_attr(
    doc_id: u64,
    node_id: u32,
    name_ptr: *const u8,
    name_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(name) = str_arg(name_ptr, name_len) else {
        return std::ptr::null_mut();
    };
    let Ok(g) = registry().lock() else {
        return std::ptr::null_mut();
    };
    let Some(doc) = g.docs.get(&doc_id) else {
        return std::ptr::null_mut();
    };
    if node_id == NODE_DOC_ROOT || node_id == DART_DOC || (node_id as usize) >= doc.nodes.len() {
        return std::ptr::null_mut();
    }
    let Some(v) = doc.attr_lower(node_id, name) else {
        return std::ptr::null_mut();
    };
    let bytes = v.as_bytes();
    write_out(bytes, out_len)
}

/// 解析网格批量求值的「规则列表」二进制：
/// `u32 count` + count × (`u32 len` + utf8)。
fn parse_grid_rules(bytes: &[u8]) -> Option<Vec<&str>> {
    if bytes.len() < 4 {
        return None;
    }
    let count = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    // 防止畸形输入把容量算爆；实际循环仍按字节边界检查。
    let mut out: Vec<&str> = Vec::with_capacity(count.min(4096));
    let mut pos = 4usize;
    for _ in 0..count {
        if pos + 4 > bytes.len() {
            return None;
        }
        let len = u32::from_le_bytes([
            bytes[pos],
            bytes[pos + 1],
            bytes[pos + 2],
            bytes[pos + 3],
        ]) as usize;
        pos += 4;
        if pos.checked_add(len)? > bytes.len() {
            return None;
        }
        out.push(std::str::from_utf8(&bytes[pos..pos + len]).ok()?);
        pos += len;
    }
    if pos != bytes.len() {
        return None;
    }
    Some(out)
}

/// 解析节点号数组：`u32 count` + count × `u32`。
fn parse_grid_nodes(bytes: &[u8]) -> Option<Vec<u32>> {
    if bytes.len() < 4 {
        return None;
    }
    let count = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    let need = 4usize.checked_add(count.checked_mul(4)?)?;
    if need != bytes.len() {
        return None;
    }
    let mut out: Vec<u32> = Vec::with_capacity(count);
    for i in 0..count {
        let o = 4 + i * 4;
        out.push(u32::from_le_bytes([
            bytes[o],
            bytes[o + 1],
            bytes[o + 2],
            bytes[o + 3],
        ]));
    }
    Some(out)
}

/// 批量网格求值：对多个节点 × 多条规则一次性求值，省掉逐项跨 FFI。
///
/// 输入：
///   * `rules`：`u32 rule_count` + rule_count × (`u32 len` + utf8)
///   * `nodes`：`u32 node_count` + node_count × `u32` 节点号（`NODE_DOC_ROOT` 表示整页根）
///
/// 输出：
///   `u32 node_count` + `u32 rule_count` +
///   按「节点外层、规则内层」排列的格子，每格：
///     * `u8 0` = 该格原生不支持/节点无效（Dart 侧回退 `RuleEval.str`）
///     * `u8 1` + `u32 len` + utf8 = 原生求值结果（与 `han_rule_eval` 同口径，已 trim）
///
/// 返回 null = 参数非法/句柄失效/内存不足（整批回落 Dart 逐格求值）。
///
/// # Safety
/// 两个二进制输入必须可读；`out_len` 可写。句柄有效或已淘汰。
#[no_mangle]
pub unsafe extern "C" fn han_rule_eval_grid(
    doc_id: u64,
    rules_ptr: *const u8,
    rules_len: usize,
    nodes_ptr: *const u8,
    nodes_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let rules_bytes: &[u8] = if rules_len == 0 {
        &[]
    } else if rules_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(rules_ptr, rules_len)
    };
    let nodes_bytes: &[u8] = if nodes_len == 0 {
        &[]
    } else if nodes_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(nodes_ptr, nodes_len)
    };
    let Some(rules) = parse_grid_rules(rules_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(nodes) = parse_grid_nodes(nodes_bytes) else {
        return std::ptr::null_mut();
    };
    // 规则预处理一次：trim/strip_header/unsupported/split_clean 都是规则级判断，
    // 不该在「772 章 × 2 规则」里重复做 1544 遍。
    // Some(rule_body) = 可原生求值（空串表示结果恒为空）；None = 该列全部回落 Dart。
    let prepared: Vec<Option<String>> = rules
        .iter()
        .map(|raw| {
            let r = strip_header(dart_trim(raw));
            if r.is_empty() {
                return Some(String::new());
            }
            if is_unsupported(&r) {
                return None;
            }
            let parts = split_clean(&r);
            if parts.len() > 1 {
                return None;
            }
            Some(parts[0].to_string())
        })
        .collect();

    let Ok(g) = registry().lock() else {
        return std::ptr::null_mut();
    };
    let Some(doc) = g.docs.get(&doc_id) else {
        return std::ptr::null_mut();
    };

    let nc = nodes.len();
    let rc = rules.len();
    let mut buf: Vec<u8> = Vec::with_capacity(8 + nc.saturating_mul(rc).saturating_mul(24));
    buf.extend_from_slice(&(nc as u32).to_le_bytes());
    buf.extend_from_slice(&(rc as u32).to_le_bytes());
    for &node in &nodes {
        let ctx = if node == NODE_DOC_ROOT {
            doc.html_id
        } else {
            node
        };
        let ctx_valid = ctx == DART_DOC || (ctx as usize) < doc.nodes.len();
        for prep in &prepared {
            let Some(body) = prep else {
                buf.push(0);
                continue;
            };
            if !ctx_valid {
                buf.push(0);
                continue;
            }
            let v = if body.is_empty() {
                Some(String::new())
            } else {
                let text = eval_or_legado(doc, body, ctx);
                if text == FALLBACK {
                    None
                } else if text == SENTINEL {
                    Some(String::new())
                } else {
                    Some(dart_trim(&text).to_string())
                }
            };
            match v {
                Some(s) => {
                    buf.push(1);
                    buf.extend_from_slice(&(s.len() as u32).to_le_bytes());
                    buf.extend_from_slice(s.as_bytes());
                }
                None => buf.push(0),
            }
        }
    }
    write_out(&buf, out_len)
}

// ---------------------------------------------------------------------------
// 批 117：Go 站点剩余主路径（aaa 搜索 / 17K 详情与目录 / 文库8 正文 /
// 刺猬猫正文 / 布谷正文分页）的 DOM 预扫描
// ---------------------------------------------------------------------------

fn first_descendant_with_id(doc: &Doc, root: u32, want: &str) -> Option<u32> {
    let rn = doc.node(root)?;
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let n = doc.node(id)?;
        if doc.attr_lower(id, "id") == Some(want) {
            return Some(id);
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
    None
}

fn parent_of(doc: &Doc, id: u32) -> u32 {
    doc.node(id).map(|n| n.parent).unwrap_or(NO_PARENT)
}

/// `_goRe16 = RegExp(r'/shu/(\d+)\.html')` 的首个捕获组。
fn find_shu_id(href: &str) -> Option<String> {
    let bytes = href.as_bytes();
    let mut i = 0usize;
    while i + 5 <= bytes.len() {
        if &bytes[i..i + 5] == b"/shu/" {
            let mut j = i + 5;
            while j < bytes.len() && bytes[j].is_ascii_digit() {
                j += 1;
            }
            if j > i + 5
                && j + 5 <= bytes.len()
                && &bytes[j..j + 5] == b".html"
            {
                return Some(href[i + 5..j].to_string());
            }
        }
        i += 1;
    }
    None
}

fn strip_upload_prefix(s: &str) -> String {
    let Some(rest) = s
        .strip_prefix("上传:")
        .or_else(|| s.strip_prefix("上传："))
    else {
        return s.to_string();
    };
    let mut cut = 0usize;
    for (i, c) in rest.char_indices() {
        if is_regex_ws(c) {
            cut = i + c.len_utf8();
        } else {
            break;
        }
    }
    rest[cut..].to_string()
}

/// `replaceFirst(RegExp(r'更新[:：].*$'), '')`（无 dotAll / 无 multiLine）。
/// goClean 后的换行只剩 `\n`；若 `更新` 后到文末都无换行则整段删掉，
/// 否则该次匹配失败、继续找后续出现的 `更新`（与 JS 正则引擎扫描一致）。
fn strip_update_tail(s: &str) -> String {
    for (idx, _) in s.char_indices() {
        let tail = &s[idx..];
        let rest = if let Some(r) = tail.strip_prefix("更新:") {
            r
        } else if let Some(r) = tail.strip_prefix("更新：") {
            r
        } else {
            continue;
        };
        if !rest.contains('\n') {
            return s[..idx].to_string();
        }
    }
    s.to_string()
}

pub(crate) struct AaatxtSearchItem {
    pub(crate) id: String,
    pub(crate) name: String,
    pub(crate) author: String,
    pub(crate) intro: String,
    pub(crate) cover: String,
}

/// 与 Dart `_aaatxtSearch` 等价，另修空书名 bug：`.name` 里首个 `<a>` 文本为空
/// （图标/封面链接）时跳过它继续找首个非空书名，且空名/无 id 不再占用 `seen`。
pub(crate) fn aaatxt_search_dom(html: &str) -> Option<Vec<AaatxtSearchItem>> {
    let doc = build_doc(html)?;
    let mut out: Vec<AaatxtSearchItem> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for table in doc.select_all(DART_DOC, "table") {
        let mut in_list = false;
        let mut in_sort = false;
        let mut p = parent_of(&doc, table);
        while p != NO_PARENT && p != DART_DOC {
            if doc.has_class(p, "list") {
                in_list = true;
            }
            if doc.has_class(p, "sort") {
                in_sort = true;
            }
            p = parent_of(&doc, p);
        }
        if !in_list || !in_sort {
            continue;
        }
        let anchors = doc.select_all(table, "a");
        let mut picked: Option<(u32, String)> = None;
        for &a in &anchors {
            let parent = parent_of(&doc, a);
            if !climb_has_class(&doc, parent, "name") {
                continue;
            }
            let name = go_query_clean_text(&doc, a);
            if name.is_empty() {
                continue;
            }
            picked = Some((a, name));
            break;
        }
        let Some((a, name)) = picked else {
            continue;
        };
        let href = dart_trim(doc.attr_lower(a, "href").unwrap_or(""));
        let Some(id) = find_shu_id(href) else {
            continue;
        };
        if !seen.insert(id.clone()) {
            continue;
        }
        let mut author = String::new();
        let mut intro = String::new();
        for td in doc.select_all(table, "[class]") {
            let need_author = author.is_empty() && doc.has_class(td, "size");
            let need_intro = intro.is_empty() && doc.has_class(td, "intro");
            if !need_author && !need_intro {
                continue;
            }
            let t = go_query_clean_text(&doc, td);
            if need_author {
                author = strip_upload_prefix(&t);
            }
            if need_intro {
                let stripped = strip_update_tail(&t);
                intro = dart_trim(&stripped).to_string();
            }
        }
        let mut cover = String::new();
        for img in doc.select_all(table, "img") {
            let parent = parent_of(&doc, img);
            if climb_has_class(&doc, parent, "cover") {
                cover = dart_trim(doc.attr_lower(img, "src").unwrap_or("")).to_string();
                break;
            }
        }
        out.push(AaatxtSearchItem {
            id,
            name,
            author,
            intro,
            cover,
        });
    }
    Some(out)
}

pub(crate) struct N17kDetailOut {
    pub(crate) name: String,
    pub(crate) intro: String,
    pub(crate) cover: String,
}

/// 与 Dart `_n17kDetail` 等价；书名为空的结构候选（图标链接等）不再截断，
/// 继续找首个非空候选（旧实现选中第一个结构匹配的 `<a>` 后直接取空串）。
pub(crate) fn n17k_detail_dom(html: &str) -> Option<N17kDetailOut> {
    let doc = build_doc(html)?;
    let mut name = String::new();
    for a in doc.select_all(DART_DOC, "a") {
        let mut info = false;
        let mut sign = false;
        let mut p = parent_of(&doc, a);
        while p != NO_PARENT && p != DART_DOC {
            if doc.has_class(p, "Info") {
                info = true;
            }
            if doc.has_class(p, "Sign") {
                sign = true;
            }
            p = parent_of(&doc, p);
        }
        if !info || !sign {
            continue;
        }
        let parent_tag_is_h1 = doc
            .node(parent_of(&doc, a))
            .map(|n| n.tag == "h1")
            .unwrap_or(false);
        if !parent_tag_is_h1 && first_descendant_tag(&doc, a, "h1").is_none() {
            continue;
        }
        let t = go_query_clean_text(&doc, a);
        if t.is_empty() {
            continue;
        }
        name = t;
        break;
    }
    let mut intro = String::new();
    for p in doc.select_all(DART_DOC, "p") {
        if doc.has_class(p, "intro") {
            intro = go_query_clean_text(&doc, p);
            break;
        }
    }
    let cover = first_descendant_with_id(&doc, DART_DOC, "bookCover")
        .map(|id| dart_trim(doc.attr_lower(id, "src").unwrap_or("")).to_string())
        .unwrap_or_default();
    Some(N17kDetailOut {
        name,
        intro,
        cover,
    })
}

pub(crate) struct N17kLink {
    pub(crate) href: String,
    pub(crate) name: String,
    pub(crate) volume: String,
}

/// 与 Dart `_n17kToc` 的 DOM 提取部分等价：按文档序扫描 `dl.Volume`，卷名取首个
/// `span.tit`；直属父节点为 `dd` 的 `<a>` 取链接文本（若内部首个 `<span>` 是
/// `vip` 锁章则跳过，旧实现先 `seen.add` 再判锁，会让后面的同 id 非锁链接被吞）。
/// `href` 的 `Uri.path` 正则、去重与最终 URL 拼接留在 Dart。
pub(crate) fn n17k_toc_dom(html: &str) -> Option<Vec<N17kLink>> {
    let doc = build_doc(html)?;
    let mut out: Vec<N17kLink> = Vec::new();
    for vol in doc.select_all(DART_DOC, "[class]") {
        let Some(vn) = doc.node(vol) else { continue };
        if vn.tag != "dl" || !doc.has_class(vol, "Volume") {
            continue;
        }
        let mut volume = String::new();
        for cand in doc.select_all(vol, "[class]") {
            let Some(cn) = doc.node(cand) else { continue };
            if cn.tag == "span" && doc.has_class(cand, "tit") {
                volume = go_query_clean_text(&doc, cand);
                break;
            }
        }
        for a in doc.select_all(vol, "a") {
            let p = parent_of(&doc, a);
            let parent_is_dd = doc.node(p).map(|n| n.tag == "dd").unwrap_or(false);
            if !parent_is_dd {
                continue;
            }
            let lock = first_descendant_tag(&doc, a, "span");
            if let Some(l) = lock {
                if doc.attr_lower(l, "class").unwrap_or("").contains("vip") {
                    continue;
                }
            }
            let mut name = lock
                .map(|l| go_query_clean_text(&doc, l))
                .unwrap_or_default();
            if name.is_empty() {
                name = go_query_clean_text(&doc, a);
            }
            if name.is_empty() {
                continue;
            }
            let href = dart_trim(doc.attr_lower(a, "href").unwrap_or("")).to_string();
            out.push(N17kLink {
                href,
                name,
                volume: volume.clone(),
            });
        }
    }
    Some(out)
}

pub(crate) struct ExtraContentItem {
    pub(crate) is_image: bool,
    pub(crate) text: String,
}

/// 与 Dart `_wenku8Content` 等价：定位 `#content`，按其直接子节点顺序输出
/// 文本块（`goTextClean(node, br: true)` 整块保留）或图片原始 src（`data-src`
/// 优先，空则 `src`，再空跳过）；`id=contentdp` 直接元素跳过；URL 绝对化留 Dart。
pub(crate) fn wenku8_content_dom(html: &str) -> Option<Vec<ExtraContentItem>> {
    let doc = build_doc(html)?;
    let Some(box_id) = first_descendant_with_id(&doc, DART_DOC, "content") else {
        return Some(Vec::new());
    };
    let kids = doc.node(box_id)?.kids.clone();
    let mut out: Vec<ExtraContentItem> = Vec::new();
    for k in kids {
        match k {
            Kid::Text(i) => {
                let Some(t) = doc.texts.get(i as usize) else {
                    continue;
                };
                let clean = crate::go_clean::go_clean_str(t);
                if !clean.is_empty() {
                    out.push(ExtraContentItem {
                        is_image: false,
                        text: clean,
                    });
                }
            }
            Kid::El(c) => {
                let Some(n) = doc.node(c) else { continue };
                if doc.attr_lower(c, "id") == Some("contentdp") {
                    continue;
                }
                if n.tag == "img" {
                    let ds = dart_trim(doc.attr_lower(c, "data-src").unwrap_or(""));
                    let raw = if !ds.is_empty() {
                        ds
                    } else {
                        dart_trim(doc.attr_lower(c, "src").unwrap_or(""))
                    };
                    if !raw.is_empty() {
                        out.push(ExtraContentItem {
                            is_image: true,
                            text: raw.to_string(),
                        });
                    }
                    continue;
                }
                let clean = go_query_clean_text_br(&doc, c);
                if !clean.is_empty() {
                    out.push(ExtraContentItem {
                        is_image: false,
                        text: clean,
                    });
                }
            }
            Kid::Comment(_) => {}
        }
    }
    Some(out)
}

fn go_text_walk_skip_span(doc: &Doc, id: u32, br: bool) -> String {
    let mut out = String::new();
    let Some(n) = doc.node(id) else {
        return out;
    };
    if n.tag == "span" || n.tag == "script" || n.tag == "style" {
        return out;
    }
    if n.tag == "br" {
        if br {
            out.push('\n');
        }
        return out;
    }
    let mut stack: Vec<Kid> = n.kids.iter().rev().copied().collect();
    while let Some(k) = stack.pop() {
        match k {
            Kid::Text(i) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Kid::El(c) => {
                let Some(cn) = doc.node(c) else { continue };
                if cn.tag == "span" || cn.tag == "script" || cn.tag == "style" {
                    continue;
                }
                if cn.tag == "br" {
                    if br {
                        out.push('\n');
                    }
                    continue;
                }
                for &kk in cn.kids.iter().rev() {
                    stack.push(kk);
                }
            }
            Kid::Comment(_) => {}
        }
    }
    out
}

fn collect_p_skip_span(doc: &Doc, root: u32, out: &mut Vec<u32>) {
    let Some(rn) = doc.node(root) else { return };
    let mut stack: Vec<u32> = rn.children.iter().rev().copied().collect();
    while let Some(id) = stack.pop() {
        let Some(n) = doc.node(id) else { continue };
        if n.tag == "span" {
            continue;
        }
        if n.tag == "p" {
            out.push(id);
        }
        for &c in n.children.iter().rev() {
            stack.push(c);
        }
    }
}

fn build_doc_lenient(html: &str) -> Option<Doc> {
    if let Some(d) = build_doc(html) {
        return Some(d);
    }
    let wrapped = format!("<html><head></head><body>{html}</body></html>");
    build_doc(&wrapped)
}

/// 与 Dart `_ciweimaoContent` 的解密后 HTML 处理等价：移除全部 `<span>`（整棵子树），
/// 按文档序取剩余 `<p>` 的 `goTextClean(br:true)`；若一个都没有，则取 body 全文
/// 按 `\n` 拆行（goClean 后每行已 trim 且非空）。入参允许是 HTML 片段。
pub(crate) fn ciweimao_content_dom(html: &str) -> Option<Vec<String>> {
    let doc = build_doc_lenient(html)?;
    let mut ps: Vec<u32> = Vec::new();
    collect_p_skip_span(&doc, DART_DOC, &mut ps);
    let mut out: Vec<String> = Vec::new();
    for p in ps {
        let raw = go_text_walk_skip_span(&doc, p, true);
        let clean = crate::go_clean::go_clean_str(&raw);
        if !clean.is_empty() {
            out.push(clean);
        }
    }
    if out.is_empty() {
        let body = if doc.body_id == DART_DOC {
            DART_DOC
        } else {
            doc.body_id
        };
        let raw = go_text_walk_skip_span(&doc, body, true);
        let clean = crate::go_clean::go_clean_str(&raw);
        for line in clean.split('\n') {
            let t = dart_trim(line);
            if !t.is_empty() {
                out.push(t.to_string());
            }
        }
    }
    Some(out)
}

pub(crate) struct BuguxsPageOut {
    pub(crate) has_box: bool,
    pub(crate) lines: Vec<String>,
    pub(crate) next_raw: Option<String>,
}

/// 与 Dart `_buguxsContent` 单页 DOM 部分等价：`#chaptercontent` 直接子节点里，
/// 文本节点 goClean；元素仅取 `<p>`/`<div>`（跳过 `div#morecontent`）做
/// `goTextClean(br:true)` 并套用原站广告过滤；再从 `#next_url` 的 onclick 里
/// 提取 `location.href='...'` 的原始地址（绝对化与 `_\d+\.html$` 判定留 Dart）。
pub(crate) fn buguxs_page_dom(html: &str) -> Option<BuguxsPageOut> {
    let doc = build_doc(html)?;
    let Some(box_id) = first_descendant_with_id(&doc, DART_DOC, "chaptercontent") else {
        return Some(BuguxsPageOut {
            has_box: false,
            lines: Vec::new(),
            next_raw: None,
        });
    };
    const MARKERS: &[&str] = &[
        "章节内容加载失败",
        "更多内容加载中",
        "关闭浏览器的阅读模式",
        "先注册个会员",
        "此章节正在努力更新",
        "最新章节遇到防盗章节",
        "手机访问的帅哥美女读者",
    ];
    let kids = doc.node(box_id)?.kids.clone();
    let mut lines: Vec<String> = Vec::new();
    for k in kids {
        match k {
            Kid::Text(i) => {
                let Some(t) = doc.texts.get(i as usize) else {
                    continue;
                };
                let clean = crate::go_clean::go_clean_str(t);
                if !clean.is_empty() {
                    lines.push(clean);
                }
            }
            Kid::El(c) => {
                let Some(n) = doc.node(c) else { continue };
                if n.tag == "div" && doc.attr_lower(c, "id") == Some("morecontent") {
                    continue;
                }
                if n.tag != "p" && n.tag != "div" {
                    continue;
                }
                let t = go_query_clean_text_br(&doc, c);
                if t.is_empty() {
                    continue;
                }
                if t.starts_with("布谷小说网") && t.contains("第一时间更新") {
                    continue;
                }
                if MARKERS.iter().any(|m| t.contains(m)) {
                    continue;
                }
                lines.push(t);
            }
            Kid::Comment(_) => {}
        }
    }
    let mut next_raw: Option<String> = None;
    if let Some(nid) = first_descendant_with_id(&doc, DART_DOC, "next_url") {
        let onclick = dart_trim(doc.attr_lower(nid, "onclick").unwrap_or(""));
        let mut from = 0usize;
        while let Some(rel) = onclick[from..].find("location.href='") {
            let start = from + rel + "location.href='".len();
            if let Some(q) = onclick[start..].find('\'') {
                if q > 0 {
                    next_raw = Some(onclick[start..start + q].to_string());
                    break;
                }
                // 空捕获不匹配（[^']+），JS 正则会从下一个位置继续找。
            }
            from = from + rel + 1;
            if from >= onclick.len() {
                break;
            }
        }
    }
    Some(BuguxsPageOut {
        has_box: true,
        lines,
        next_raw,
    })
}

// ---------------------------------------------------------------------------
// 批 119：n8novel 正文两页解析 / SF 网页兜底目录与正文 / 正文片段清洗
// ---------------------------------------------------------------------------

fn js_skip_ws(s: &str, mut i: usize) -> usize {
    while i < s.len() {
        let Some(c) = s[i..].chars().next() else {
            break;
        };
        if is_regex_ws(c) {
            i += c.len_utf8();
        } else {
            break;
        }
    }
    i
}

/// `_goRe39` 全部匹配中，最后一个 `.split(',')` 段数 > 2 的捕获尾段 trim 结果。
fn n8_seed_from_html(html: &str) -> String {
    let b = html.as_bytes();
    let n = b.len();
    let mut i = 0usize;
    let mut seed = String::new();
    while i < n {
        let c = b[i];
        if c != b'\'' && c != b'"' {
            i += 1;
            continue;
        }
        let cap_start = i + 1;
        let mut j = cap_start;
        while j < n && b[j] != b'\'' && b[j] != b'"' {
            j += 1;
        }
        if j >= n || j == cap_start {
            i += 1;
            continue;
        }
        let mut k = js_skip_ws(html, j + 1);
        if !html[k..].starts_with(".split") {
            i += 1;
            continue;
        }
        k += 6;
        k = js_skip_ws(html, k);
        if k >= n || b[k] != b'(' {
            i += 1;
            continue;
        }
        k += 1;
        k = js_skip_ws(html, k);
        if k >= n || (b[k] != b'\'' && b[k] != b'"') {
            i += 1;
            continue;
        }
        k += 1;
        k = js_skip_ws(html, k);
        if k >= n || b[k] != b',' {
            i += 1;
            continue;
        }
        k += 1;
        k = js_skip_ws(html, k);
        if k >= n || (b[k] != b'\'' && b[k] != b'"') {
            i += 1;
            continue;
        }
        k += 1;
        k = js_skip_ws(html, k);
        if k >= n || b[k] != b')' {
            i += 1;
            continue;
        }
        k += 1;
        let cap = &html[cap_start..j];
        if cap.split(',').count() > 2 {
            seed = dart_trim(cap.split(',').last().unwrap_or("")).to_string();
        }
        i = k;
    }
    seed
}

/// `%2f(\d)%` 的首个捕获组，缺省 `"0"`。
fn n8_txt_dir_from_html(html: &str) -> String {
    let b = html.as_bytes();
    if b.len() >= 5 {
        for i in 0..=b.len() - 5 {
            if b[i] == b'%'
                && b[i + 1] == b'2'
                && b[i + 2] == b'f'
                && b[i + 3].is_ascii_digit()
                && b[i + 4] == b'%'
            {
                return (b[i + 3] as char).to_string();
            }
        }
    }
    "0".to_string()
}

pub(crate) struct N8Plan {
    pub(crate) seed: String,
    pub(crate) txt_dir: String,
}

pub(crate) fn n8_plan_from_html(html: &str) -> N8Plan {
    N8Plan {
        seed: n8_seed_from_html(html),
        txt_dir: n8_txt_dir_from_html(html),
    }
}

/// 与 Dart `_n8novelContent` 的正文 DOM 提取等价：outer `<div>` 直接子节点，
/// 文本节点 goClean；`br` 跳过；`img` / `.content-pics` 输出内部图片原始 src
/// （`src` 优先、空取 `data-src`；直接子节点就是 `<img>` 时也收，修旧实现
/// `querySelectorAll('img')` 不含自身导致丢图）；其余元素 goTextClean(br:true)。
pub(crate) fn n8_content_dom(body: &str) -> Option<Vec<ExtraContentItem>> {
    let wrapped = format!("<div>{}</div>", body);
    let doc = build_doc_lenient(&wrapped)?;
    let Some(box_el) = first_descendant_tag(&doc, DART_DOC, "div") else {
        return Some(Vec::new());
    };
    let kids = doc.node(box_el)?.kids.clone();
    let mut out: Vec<ExtraContentItem> = Vec::new();

    fn push_lines(clean: &str, out: &mut Vec<ExtraContentItem>) {
        for line in clean.split('\n') {
            let t = dart_trim(line);
            if !t.is_empty() {
                out.push(ExtraContentItem {
                    is_image: false,
                    text: t.to_string(),
                });
            }
        }
    }

    for k in kids {
        match k {
            Kid::Text(i) => {
                let Some(t) = doc.texts.get(i as usize) else {
                    continue;
                };
                let clean = crate::go_clean::go_clean_str(t);
                push_lines(&clean, &mut out);
            }
            Kid::El(c) => {
                let Some(node) = doc.node(c) else { continue };
                if node.tag == "br" {
                    continue;
                }
                if node.tag == "img" || doc.has_class(c, "content-pics") {
                    let mut imgs: Vec<u32> = Vec::new();
                    if node.tag == "img" {
                        imgs.push(c);
                    } else {
                        imgs.extend(doc.select_all(c, "img"));
                    }
                    for img in imgs {
                        let src = dart_trim(doc.attr_lower(img, "src").unwrap_or(""));
                        let raw = if !src.is_empty() {
                            src
                        } else {
                            dart_trim(doc.attr_lower(img, "data-src").unwrap_or(""))
                        };
                        if !raw.is_empty() {
                            out.push(ExtraContentItem {
                                is_image: true,
                                text: raw.to_string(),
                            });
                        }
                    }
                    continue;
                }
                let clean = go_query_clean_text_br(&doc, c);
                push_lines(&clean, &mut out);
            }
            Kid::Comment(_) => {}
        }
    }
    Some(out)
}

pub(crate) struct SfacgWebTocItem {
    pub(crate) cid: String,
    pub(crate) name: String,
    pub(crate) volume: String,
}

fn sf_chapter_id(url: &str) -> Option<String> {
    let b = url.as_bytes();
    let mut i = 0usize;
    while i + 3 <= b.len() {
        if b[i] == b'/' && b[i + 1] == b'c' && b[i + 2] == b'/' {
            let mut j = i + 3;
            while j < b.len() && b[j].is_ascii_digit() {
                j += 1;
            }
            if j > i + 3 {
                return Some(url[i + 3..j].to_string());
            }
        }
        i += 1;
    }
    if let Some(rest) = url.strip_prefix("sfapp://chap/") {
        let rb = rest.as_bytes();
        let mut j = 0usize;
        while j < rb.len() && rb[j].is_ascii_digit() {
            j += 1;
        }
        if j > 0 {
            return Some(rest[..j].to_string());
        }
    }
    let t = dart_trim(url);
    if !t.is_empty() && t.bytes().all(|c| c.is_ascii_digit()) {
        return Some(t.to_string());
    }
    None
}

/// 与 Dart `_sfToc` 网页兜底等价：按文档序扫带 `mulu` class 的元素更新卷名，
/// 取其 `nextElementSibling` 里祖先含 `.mulu_list` 的 `<a>`，提取 `_sfChapterId`。
pub(crate) fn sfacg_web_toc_dom(html: &str) -> Option<Vec<SfacgWebTocItem>> {
    let doc = build_doc(html)?;
    let mut out: Vec<SfacgWebTocItem> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut volume = "正文".to_string();
    for e in doc.select_all(DART_DOC, "[class]") {
        if !doc.has_class(e, "mulu") {
            continue;
        }
        let label = go_query_clean_text(&doc, e);
        if !label.is_empty() {
            volume = label;
        }
        let Some(box_el) = go_next_element_sibling(&doc, e) else {
            continue;
        };
        for a in doc.select_all(box_el, "a") {
            let mut in_list = false;
            let mut p = parent_of(&doc, a);
            while p != NO_PARENT && p != DART_DOC {
                if doc.has_class(p, "mulu_list") {
                    in_list = true;
                    break;
                }
                p = parent_of(&doc, p);
            }
            if !in_list {
                continue;
            }
            let href = dart_trim(doc.attr_lower(a, "href").unwrap_or(""));
            let Some(cid) = sf_chapter_id(href) else {
                continue;
            };
            if !seen.insert(cid.clone()) {
                continue;
            }
            let name = go_query_clean_text(&doc, a);
            if name.is_empty() {
                continue;
            }
            out.push(SfacgWebTocItem {
                cid,
                name,
                volume: volume.clone(),
            });
        }
    }
    Some(out)
}

pub(crate) struct SfacgWebPageOut {
    pub(crate) page_title: String,
    pub(crate) has_box: bool,
    pub(crate) lines: Vec<String>,
}

/// 与 Dart `_sfContent` 网页兜底等价：`title` 的 goTextClean+trim；正文容器为
/// 同时带 `yuedu` 与 `Content_Frame` class 的首个元素；按 `_sfParagraphs` 的
/// 坏节点跳过 / br 与块级换行 / 碎文本 flush 规则产出段落。
pub(crate) fn sfacg_web_page_dom(html: &str) -> Option<SfacgWebPageOut> {
    let doc = build_doc(html)?;
    let page_title = doc
        .select_all(DART_DOC, "title")
        .first()
        .map(|&id| dart_trim(&go_query_clean_text(&doc, id)).to_string())
        .unwrap_or_default();
    let mut box_id: Option<u32> = None;
    for e in doc.select_all(DART_DOC, "[class]") {
        if doc.has_class(e, "yuedu") && doc.has_class(e, "Content_Frame") {
            box_id = Some(e);
            break;
        }
    }
    let Some(box_el) = box_id else {
        return Some(SfacgWebPageOut {
            page_title,
            has_box: false,
            lines: Vec::new(),
        });
    };
    enum Act {
        Kid(Kid),
        Flush,
    }
    let mut out: Vec<String> = Vec::new();
    let mut buf = String::new();
    let flush = |buf: &mut String, out: &mut Vec<String>| {
        let line = crate::go_clean::go_clean_str(buf);
        buf.clear();
        if line.is_empty() {
            return;
        }
        if line == "上一章" || line == "目录" || line == "下一章" {
            return;
        }
        if line.contains("本章为VIP章节") {
            return;
        }
        out.push(line);
    };
    let box_kids = doc.node(box_el)?.kids.clone();
    let mut stack: Vec<Act> = vec![Act::Flush];
    for k in box_kids.iter().rev() {
        stack.push(Act::Kid(*k));
    }
    while let Some(act) = stack.pop() {
        match act {
            Act::Flush => flush(&mut buf, &mut out),
            Act::Kid(Kid::Text(i)) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    buf.push_str(t);
                }
            }
            Act::Kid(Kid::Comment(_)) => {}
            Act::Kid(Kid::El(c)) => {
                let Some(n) = doc.node(c) else { continue };
                if doc.has_class(c, "yuedu_menu")
                    || doc.has_class(c, "Tips")
                    || n.tag == "script"
                    || n.tag == "style"
                {
                    continue;
                }
                if n.tag == "br" {
                    flush(&mut buf, &mut out);
                    continue;
                }
                let is_block = n.tag == "p" || n.tag == "div";
                if is_block {
                    flush(&mut buf, &mut out);
                    stack.push(Act::Flush);
                }
                for k in n.kids.iter().rev() {
                    stack.push(Act::Kid(*k));
                }
            }
        }
    }
    Some(SfacgWebPageOut {
        page_title,
        has_box: true,
        lines: out,
    })
}

/// `_kBrRe = RegExp(r'<br\\s*/?>', caseSensitive: false)` 替换为 `\n`。
fn replace_br_tags(raw: &str) -> String {
    let b = raw.as_bytes();
    let n = b.len();
    let mut out = String::with_capacity(n);
    let mut last = 0usize;
    let mut i = 0usize;
    while i < n {
        if b[i] == b'<'
            && i + 2 < n
            && (b[i + 1] | 0x20) == b'b'
            && (b[i + 2] | 0x20) == b'r'
        {
            let mut j = i + 3;
            while j < n {
                let Some(c) = raw[j..].chars().next() else {
                    break;
                };
                if is_regex_ws(c) {
                    j += c.len_utf8();
                } else {
                    break;
                }
            }
            if j < n && b[j] == b'/' {
                j += 1;
            }
            if j < n && b[j] == b'>' {
                out.push_str(&raw[last..i]);
                out.push('\n');
                i = j + 1;
                last = i;
                continue;
            }
        }
        i += 1;
    }
    out.push_str(&raw[last..]);
    out
}

/// 与 Dart `cleanBodyLines` 等价：先按 `<br>` 替换换行 → 解析片段 → `_walk`
/// （块级标签与 br 前后夹 `\n`）→ `_tidy`（无用户规则时的 Rust 清洗）。
pub(crate) fn clean_body_lines_dom(raw: &str) -> Option<Vec<String>> {
    let replaced = replace_br_tags(raw);
    let doc = build_doc_lenient(&replaced)?;
    let root = if doc.body_id != DART_DOC {
        doc.body_id
    } else {
        DART_DOC
    };
    enum Act {
        Kid(Kid),
        Newline,
    }
    let mut out = String::with_capacity(replaced.len());
    let root_kids = doc.node(root)?.kids.clone();
    let mut stack: Vec<Act> = Vec::new();
    for k in root_kids.iter().rev() {
        stack.push(Act::Kid(*k));
    }
    while let Some(act) = stack.pop() {
        match act {
            Act::Newline => out.push('\n'),
            Act::Kid(Kid::Text(i)) => {
                if let Some(t) = doc.texts.get(i as usize) {
                    out.push_str(t);
                }
            }
            Act::Kid(Kid::Comment(_)) => {}
            Act::Kid(Kid::El(c)) => {
                let Some(n) = doc.node(c) else { continue };
                if n.tag == "br" {
                    out.push('\n');
                    continue;
                }
                let block = matches!(
                    n.tag.as_str(),
                    "div"
                        | "p"
                        | "li"
                        | "tr"
                        | "h1"
                        | "h2"
                        | "h3"
                        | "h4"
                        | "h5"
                        | "h6"
                        | "section"
                        | "article"
                        | "blockquote"
                        | "pre"
                );
                if block {
                    out.push('\n');
                    stack.push(Act::Newline);
                }
                for k in n.kids.iter().rev() {
                    stack.push(Act::Kid(*k));
                }
            }
        }
    }
    let lines: Vec<&str> = out.split('\n').collect();
    Some(crate::article_tidy::tidy_slices(&lines))
}
// ---------------------------------------------------------------------------
// 批 121：搜索落地页书页判定（han_landing_probe）
// ---------------------------------------------------------------------------

pub(crate) struct LandingProbeOut {
    pub h1: String,
    pub title: String,
    pub toc_like: usize,
    pub has_toc_container: bool,
    pub author: String,
    pub cover: String,
}

/// Dart `_landingTocLikeRe`：`第\s*[0-9一二三四五六七八九十百]+\s*[章回节话]`
/// 或 `[0-9]{1,4}\s*[~～]`（`\s` 为 ECMAScript 集合，`is_regex_ws`）。
fn landing_toc_like(s: &str) -> bool {
    let b = s.as_bytes();
    let n = b.len();
    // 分支 2：数字 + \s* + ~/～。按字节扫 ASCII 数字，避免给每个链接建 Vec<char>。
    let mut i = 0usize;
    while i < n {
        if b[i].is_ascii_digit() {
            let mut j = i;
            let mut cnt = 0usize;
            while j < n && cnt < 4 && b[j].is_ascii_digit() {
                j += 1;
                cnt += 1;
            }
            let mut k = j;
            while k < n {
                let c = s[k..].chars().next().unwrap();
                if is_regex_ws(c) {
                    k += c.len_utf8();
                } else {
                    break;
                }
            }
            if k < n {
                let c = s[k..].chars().next().unwrap();
                if c == '~' || c == '～' {
                    return true;
                }
            }
        }
        i += 1;
    }
    // 分支 1：`第...章`，只在文本里真有「第」时才建字符数组。
    if s.contains('第') {
        let cs: Vec<char> = s.chars().collect();
        let len = cs.len();
        for idx in 0..len {
            if cs[idx] != '第' {
                continue;
            }
            let mut j = idx + 1;
            while j < len && is_regex_ws(cs[j]) {
                j += 1;
            }
            let start = j;
            while j < len
                && (cs[j].is_ascii_digit()
                    || matches!(
                        cs[j],
                        '一' | '二' | '三' | '四' | '五' | '六' | '七' | '八' | '九' | '十' | '百'
                    ))
            {
                j += 1;
            }
            if j > start {
                while j < len && is_regex_ws(cs[j]) {
                    j += 1;
                }
                if j < len && matches!(cs[j], '章' | '回' | '节' | '话') {
                    return true;
                }
            }
        }
    }
    false
}

/// Dart `t.replaceAll(RegExp(r'作\s*者[：:\s]*'), '')`。
fn landing_strip_author(s: &str) -> String {
    let cs: Vec<char> = s.chars().collect();
    let len = cs.len();
    let mut out = String::with_capacity(s.len());
    let mut i = 0usize;
    while i < len {
        if cs[i] == '作' {
            let mut j = i + 1;
            while j < len && is_regex_ws(cs[j]) {
                j += 1;
            }
            if j < len && cs[j] == '者' {
                let mut k = j + 1;
                while k < len && (cs[k] == '：' || cs[k] == ':' || is_regex_ws(cs[k])) {
                    k += 1;
                }
                i = k;
                continue;
            }
        }
        out.push(cs[i]);
        i += 1;
    }
    out
}

pub(crate) fn landing_probe_dom(html: &str) -> Option<LandingProbeOut> {
    let doc = build_doc(html)?;
    let text_plain = |id: u32| -> String { collapse_ws_trim(&doc.text_of(id)) };

    let h1_id = doc
        .select_all(DART_DOC, "#info h1")
        .first()
        .copied()
        .or_else(|| doc.select_all(DART_DOC, "h1").first().copied());
    let h1 = h1_id.map(text_plain).unwrap_or_default();
    let title = doc
        .select_all(DART_DOC, "title")
        .first()
        .copied()
        .map(text_plain)
        .unwrap_or_default();

    let toc_like = doc
        .select_all(DART_DOC, "a[href]")
        .into_iter()
        .filter(|&id| landing_toc_like(&doc.text_of(id)))
        .count();

    let has_toc_container = [
        "#list",
        "#chapterlist",
        ".listmain",
        ".chapterlist",
        "#acontent",
        ".book_list",
        ".catalog-grid",
    ]
    .iter()
    .any(|sel| !doc.select_all(DART_DOC, sel).is_empty());

    let mut author = String::new();
    for id in doc.select_all(DART_DOC, "#info p, .book-info p, .bookinfo p") {
        let t = text_plain(id);
        if !t.contains('作') || !t.contains('者') {
            continue;
        }
        let stripped = landing_strip_author(&t);
        let cs: Vec<char> = stripped.chars().collect();
        let mut cut = cs.len();
        for (idx, c) in cs.iter().enumerate() {
            if *c == '|' || *c == '｜' || is_regex_ws(*c) {
                cut = idx;
                break;
            }
        }
        let seg: String = cs[..cut].iter().collect();
        let a = dart_trim(&seg);
        if !a.is_empty() {
            author = a.to_string();
            break;
        }
    }

    let mut cover = String::new();
    for sel in ["#fmimg img", "#info img", ".book-img img", ".cover img"] {
        let Some(id) = doc.select_all(DART_DOC, sel).first().copied() else {
            continue;
        };
        let mut v = dart_trim(doc.attr_lower(id, "src").unwrap_or("")).to_string();
        if v.is_empty() {
            v = dart_trim(doc.attr_lower(id, "data-src").unwrap_or("")).to_string();
        }
        if !v.is_empty() {
            cover = v;
            break;
        }
    }

    Some(LandingProbeOut {
        h1,
        title,
        toc_like,
        has_toc_container,
        author,
        cover,
    })
}

// ---------------------------------------------------------------------------
// 批 122：翻页 / 目录分页识别预筛（page_pager.dart）
// ---------------------------------------------------------------------------

/// `rel.toLowerCase().contains('next')` 的无分配版：只对 ASCII 做忽略大小写子串匹配。
fn pager_rel_has_next(rel: &str) -> bool {
    let b = rel.as_bytes();
    if b.len() < 4 {
        return false;
    }
    b.windows(4).any(|w| w.eq_ignore_ascii_case(b"next"))
}

/// 与 `page_pager.dart::_nextText` 对齐的前缀匹配（不区分 ASCII 大小写）：
/// `^(下一?[页頁]|下一页|下一頁|下頁|next|more|继续阅读|繼續閱讀|»|›|>|→|≫)`。
fn pager_next_text_match(s: &str) -> bool {
    if let Some(rest) = s.strip_prefix('下') {
        let rest = rest.strip_prefix('一').unwrap_or(rest);
        if rest.starts_with('页') || rest.starts_with('頁') {
            return true;
        }
    }
    let b = s.as_bytes();
    if b.len() >= 4 {
        let p = &b[..4];
        if p.eq_ignore_ascii_case(b"next") || p.eq_ignore_ascii_case(b"more") {
            return true;
        }
    }
    if s.starts_with("继续阅读") || s.starts_with("繼續閱讀") {
        return true;
    }
    matches!(
        s.chars().next(),
        Some('»') | Some('›') | Some('>') | Some('→') | Some('≫')
    )
}

/// 保守判断 href 的 path 是否可能以 `[_-]\d{1,3}(\.\w+)?` 结尾
/// （对应 Dart `_suffixPage`；拿不准的 `%` 编码一律保留，交给 Dart 判定）。
/// 只用于把「含章字且不是下一页」的候选提前丢掉：没有后缀页序时
/// `_acceptNext(suffixOnly:true)` 必拒，与 Dart 侧新加的便宜跳过一致。
fn pager_href_may_have_suffix_page(href: &str) -> bool {
    let h = dart_trim(href);
    let path = match h.find(|c| c == '?' || c == '#') {
        Some(i) => &h[..i],
        None => h,
    };
    if path.contains('%') {
        return true;
    }
    let b = path.as_bytes();
    let core_end = match path.rfind('.') {
        Some(dot) => {
            let ext = &b[dot + 1..];
            if !ext.is_empty()
                && ext
                    .iter()
                    .all(|c| c.is_ascii_alphanumeric() || *c == b'_')
            {
                dot
            } else {
                b.len()
            }
        }
        None => b.len(),
    };
    let mut j = core_end;
    while j > 0 && b[j - 1].is_ascii_digit() {
        j -= 1;
    }
    let digits = core_end - j;
    digits >= 1 && digits <= 3 && j > 0 && (b[j - 1] == b'_' || b[j - 1] == b'-')
}

/// 与 `_chapterWords = RegExp(r'[章回节節話话篇集卷]')` 对齐。
fn pager_chapter_words(s: &str) -> bool {
    s.chars().any(|c| {
        matches!(
            c,
            '章' | '回' | '节' | '節' | '話' | '话' | '篇' | '集' | '卷'
        )
    })
}

fn pager_next_char(s: &str, i: usize) -> Option<(char, usize)> {
    let c = s.get(i..)?.chars().next()?;
    Some((c, i + c.len_utf8()))
}

fn pager_skip_ws(s: &str, i: &mut usize) {
    while let Some((c, ni)) = pager_next_char(s, *i) {
        if is_regex_ws(c) {
            *i = ni;
        } else {
            break;
        }
    }
}

fn pager_digit_run(s: &str, i: &mut usize) -> usize {
    let b = s.as_bytes();
    let start = *i;
    while *i < b.len() && b[*i].is_ascii_digit() {
        *i += 1;
    }
    *i - start
}

/// `^\d{1,4}$`（输入已 `_flat`，不含首尾空白）。
fn pager_pure_number(s: &str) -> bool {
    let b = s.as_bytes();
    !b.is_empty() && b.len() <= 4 && b.iter().all(|c| c.is_ascii_digit())
}

/// `^第?\s*(\d{1,5})\s*[-~～—–－至]\s*(\d{1,5})\s*[章话节節頁页]?$`
fn pager_range_text(s: &str) -> bool {
    let mut i = 0usize;
    if s.starts_with('第') {
        i += '第'.len_utf8();
    }
    pager_skip_ws(s, &mut i);
    let n1 = pager_digit_run(s, &mut i);
    if n1 == 0 || n1 > 5 {
        return false;
    }
    pager_skip_ws(s, &mut i);
    let Some((sep, ni)) = pager_next_char(s, i) else {
        return false;
    };
    if !matches!(sep, '-' | '~' | '～' | '—' | '–' | '－' | '至') {
        return false;
    }
    i = ni;
    pager_skip_ws(s, &mut i);
    let n2 = pager_digit_run(s, &mut i);
    if n2 == 0 || n2 > 5 {
        return false;
    }
    pager_skip_ws(s, &mut i);
    if let Some((c, ni2)) = pager_next_char(s, i) {
        if matches!(c, '章' | '话' | '节' | '節' | '頁' | '页') {
            i = ni2;
        } else {
            return false;
        }
    }
    i == s.len()
}

/// 复刻 `_hasMultiPageMarker`：`第\s*[\(（]?\s*(\d+)\s*/\s*(\d+)\s*[\)）]?\s*页` 任一 total>1。
fn pager_has_multi_page_marker(html: &str) -> bool {
    fn parse_i64(s: &str, i: &mut usize) -> Option<i64> {
        let b = s.as_bytes();
        let start = *i;
        let mut v: i64 = 0;
        let mut overflow = false;
        while *i < b.len() && b[*i].is_ascii_digit() {
            let d = (b[*i] - b'0') as i64;
            if let Some(x) = v.checked_mul(10).and_then(|x| x.checked_add(d)) {
                v = x;
            } else {
                overflow = true;
            }
            *i += 1;
        }
        if *i == start || overflow {
            None
        } else {
            Some(v)
        }
    }
    // 标记必须以「页」结尾：整页没有这个字就直接排除，省掉全页 char 级扫描
    // （正文段落里大量「第N段」时尤其明显）。
    if !html.contains('页') {
        return false;
    }
    let b_all = html.as_bytes();
    let mut i = 0usize;
    while i + 3 <= b_all.len() {
        // '第' = E7 AC AC；按字节扫比 `s.get(i..).chars().next()` 快一个量级。
        if !(b_all[i] == 0xE7 && b_all[i + 1] == 0xAC && b_all[i + 2] == 0xAC) {
            i += 1;
            continue;
        }
        let ni = i + 3;
        let mut p = ni;
        pager_skip_ws(html, &mut p);
        if let Some((pc, pni)) = pager_next_char(html, p) {
            if pc == '(' || pc == '（' {
                p = pni;
                pager_skip_ws(html, &mut p);
            }
        }
        if parse_i64(html, &mut p).is_none() {
            i = ni;
            continue;
        }
        pager_skip_ws(html, &mut p);
        if pager_next_char(html, p).map(|x| x.0) != Some('/') {
            i = ni;
            continue;
        }
        p += 1;
        pager_skip_ws(html, &mut p);
        let Some(total) = parse_i64(html, &mut p) else {
            i = ni;
            continue;
        };
        pager_skip_ws(html, &mut p);
        if let Some((pc, pni)) = pager_next_char(html, p) {
            if pc == ')' || pc == '）' {
                p = pni;
                pager_skip_ws(html, &mut p);
            }
        }
        if pager_next_char(html, p).map(|x| x.0) == Some('页') && total > 1 {
            return true;
        }
        i = ni;
    }
    false
}

/// `han_content_next_links` 的 Rust 内核：返回正文翻页识别真正可能用到的
/// `<link rel=next>` 与候选 `<a>`（按旧逻辑先 links 后 anchors 的顺序）。
/// 逐条对齐 `page_pager.dart::_findContentNextPageFromLinks` 的准入：
///   - `<link rel>`：rel 小写含 next；
///   - `<a>`：`_flat` 文本命中断页前缀 / 含换章字 / rel 含 next；其中
///     「只含换章字、不是下一页、也不是 rel=next」的候选仅当页面自报多页
///     （`_hasMultiPageMarker`）时才返回。
/// `htmlnorm` 不支持的页面返回 None，Dart 侧回落旧实现。
pub fn extract_content_next_links(html: &str) -> Option<Vec<PageLink>> {
    let doc = build_doc(html)?;
    let mut links: Vec<PageLink> = Vec::new();
    let mut anchors: Vec<PageLink> = Vec::new();
    let mut multi: Option<bool> = None;
    for id in 1..doc.nodes.len() {
        let node = &doc.nodes[id];
        let id_u = id as u32;
        if node.tag == "link" {
            if let Some(rel) = doc.attr_raw(id_u, "rel") {
                if rel.to_lowercase().contains("next") {
                    let href = doc.attr_raw(id_u, "href").unwrap_or("");
                    links.push(PageLink {
                        is_anchor: false,
                        href: href.to_string(),
                        rel: rel.to_string(),
                        text: String::new(),
                    });
                }
            }
        } else if node.tag == "a" {
            if let Some(href) = doc.attr_raw(id_u, "href") {
                let rel = doc.attr_raw(id_u, "rel").unwrap_or("");
                let rel_next = pager_rel_has_next(rel);
                let raw = page_text_of(&doc, id_u);
                // 只需前缀/含字判定：trim 后与 `_flat` 等价，省掉每个锚点一次
                // 空白折叠分配（600 条目录链接能少 600 次 String 拷贝）。
                let text = dart_trim(&raw);
                let looks_page = pager_next_text_match(text);
                let has_chapter = pager_chapter_words(text);
                if !looks_page && !has_chapter && !rel_next {
                    continue;
                }
                if has_chapter && !looks_page && !rel_next {
                    // 含章字但不是下一页/rel=next：Dart 只认同文件 `_N` 后缀页序。
                    // 没后缀的（几十条「第N章」推荐）直接丢，连多页标记都不用扫。
                    if !pager_href_may_have_suffix_page(href) {
                        continue;
                    }
                    let has_multi = *multi.get_or_insert_with(|| pager_has_multi_page_marker(html));
                    if !has_multi {
                        continue;
                    }
                }
                anchors.push(PageLink {
                    is_anchor: true,
                    href: href.to_string(),
                    rel: rel.to_string(),
                    text: raw,
                });
            }
        }
    }
    links.extend(anchors);
    Some(links)
}

/// `han_page_toc_filtered` 的 Rust 内核：在 `extract_page_toc` 的基础上只保留
/// 目录分页识别三组判据可能命中的 anchor/option（纯数字页 / 区间页 / 下一页
/// 或 rel=next 且不含换章字），declared_texts 仍按原逻辑全量收集。
/// 候选与旧实现三组判据的并集严格等价；Dart 侧仍跑原正则与 URL 判据。
pub fn extract_page_toc_filtered(html: &str) -> Option<PageTocScan> {
    let doc = build_doc(html)?;
    let mut scan = PageTocScan {
        anchors: Vec::new(),
        options: Vec::new(),
        declared_texts: Vec::new(),
    };
    for id in 1..doc.nodes.len() {
        let node = &doc.nodes[id];
        let tag = node.tag.as_str();
        let in_selector = matches!(
            tag,
            "a" | "span"
                | "b"
                | "em"
                | "i"
                | "strong"
                | "font"
                | "label"
                | "button"
                | "li"
                | "option"
        );
        if !in_selector {
            continue;
        }
        let id_u = id as u32;
        let raw = page_text_of(&doc, id_u);
        // trim 后直接判定即可：纯数字 / 区间 / 下一页都只依赖 trim 与 \s 语义，
        // 与 `_flat` 的空白折叠等价；只有真的像总页数文本时才折叠输出。
        let text = dart_trim(&raw);
        if tag == "a" {
            if let Some(href) = doc.attr_raw(id_u, "href") {
                let rel = doc.attr_raw(id_u, "rel").unwrap_or("");
                let next_link = (pager_next_text_match(text)
                    || pager_rel_has_next(rel))
                    && !pager_chapter_words(text);
                if pager_pure_number(text) || pager_range_text(text) || next_link {
                    scan.anchors.push(PageLink {
                        is_anchor: true,
                        href: href.to_string(),
                        rel: rel.to_string(),
                        text: raw.clone(),
                    });
                }
            }
        } else if tag == "option" {
            if let Some(value) = doc.attr_raw(id_u, "value") {
                if pager_pure_number(text) || pager_range_text(text) {
                    scan.options.push(PageTocOption {
                        value: value.to_string(),
                        text: raw.clone(),
                    });
                }
            }
        }
        if !text.is_empty()
            && (text.contains('/') || text.contains('页') || text.contains('頁'))
        {
            let flat = collapse_ws_trim(text);
            if !flat.is_empty()
                && flat.encode_utf16().count() <= 24
            {
                scan.declared_texts.push(flat);
            }
        }
    }
    Some(scan)
}
