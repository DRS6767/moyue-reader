//! 正文抽取 —— `lib/data/rule_engine.dart:237` `parseContent` 的逐条等价实现。
//!
//! 【为什么值得搬】Dart 版单章 4.35ms、300 章 598–897ms、800 章整书 ~2393ms，
//! 而全链路只做「删节点 + 去标签 + 正则清洗」——纯字符串活，正是 Rust 的主场。
//!
//! 【为什么是 `tl` 而不是 html5ever】本机是 msvc host 但没有 MSVC linker，
//! 只编得动 wasm32/NDK。html5ever 的依赖链（markup5ever → serde → proc-macro2
//! → quote）全是 build script / proc-macro，必须给 **host** 编，直接死在
//! `link.exe`。`tl` 0.7.8 零依赖零 build script，wasm 仅 75KB，畸形 HTML 上的
//! 容错行为与 `package:html` 足够接近 —— 18 样本 / 170 段严格比对已验证。
//!
//! 【逐段对齐的关键 5 条】
//! 1. `dom.children()` 不是 `dom.nodes()`：后者含嵌套节点，父节点的
//!    `inner_text` 已经包含子节点文本，遍历它会把正文重复 N 倍（实测 3792 =
//!    1264×3）。
//! 2. `tl` 的 `inner_text` **不**解实体，必须再过一遍 `html_escape`；
//!    `package:html` 是解析期就解掉的，漏这步 `&nbsp;&amp;` 会原样残留。
//! 3. Dart `String.length` 是 UTF-16 码元数，推广行 40 字上限必须用
//!    `encode_utf16().count()`，用 `chars().count()` 会让带 emoji 的行判定不同。
//! 4. Dart `\w`/`\b` 是 **ASCII** 语义，Rust 默认 Unicode。网网址正则必须写
//!    `(?i-u)`，否则中文会被 `\w` 吞进去，剃出不同结果。
//! 5. `String.trim()` 在 Dart 里连 U+FEFF 也删，Rust `is_whitespace` 不含它。
//!    见 [`dart_trim`]，两者在此点上的差异会让首行判定漂移。
//!
//! 【降级契约】任何「无法保证与 Dart 逐字一致」的情形一律返回 `None`，
//! 由 Dart 侧走原实现：cleanTag 选择器 `tl` 解析不了、cleanTxt 在 Dart 里能
//! 编译但 Rust `regex` 编译不了（Dart 支持 lookaround，Rust 不支持）等。

use std::borrow::Cow;
use std::collections::HashSet;
use std::sync::{Arc, Mutex, OnceLock};

use regex::{Regex, RegexBuilder};
use tl::ParserOptions;

/// 整行推广的字符上限，对齐 `ContentCleaner.kPromoMaxChars`。
const PROMO_MAX_CHARS: usize = 40;

/// Dart `RegExp` 的 `\s` 集合，写成字符类内层（不含方括号）。
///
/// 【为什么不用 `\s`】Dart 的 `\w`/`\b` 是 **ASCII** 语义（实测 `\w` 不匹配
/// 「中」、`\bcom\b` 能匹配「中文com中文」），而 `\s` 却是 **Unicode** 语义
/// （实测匹配 U+3000 与 U+00A0）。Rust 的 `(?-u)` 会把三者一起降级，
/// 所以这里一项一项显式写死：
///   · `\w` → 下面的 `W`
///   · `\b` → 下面的 `B`（作用域降级）
///   · `\s` → 本集合
///
/// ECMAScript 的 `\s` 含 `\uFEFF`（ZWNBSP）但**不含** U+0085，与 Rust 的
/// `\p{White_Space}` 恰好在这两点上不同，所以不能用 `\s` 顶替。
const WS: &str = r"\t\n\x0B\x0C\r \u{00a0}\u{1680}\u{2000}-\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}\u{feff}";

/// ASCII word class，即 Dart 的 `\w`。
const W: &str = "0-9A-Za-z_";

/// Dart 的 `\b`：ASCII 单词边界。
///
/// Rust 开了 `unicode` 特性后 `\b` 默认是 Unicode 边界（中文算单词字符），
/// `\bcom\b` 在「中文com中文」里就匹配不上了，而 Dart 实测是匹配的 ——
/// 所以必须用 `(?-u:\b)` 把这个边界单独降级。
const B: &str = r"(?-u:\b)";

// ---------------------------------------------------------------------------
// 常量正则（每章都会跑，编一次复用）
// ---------------------------------------------------------------------------

/// 编译一次并缓存的字面量正则。
macro_rules! cached_re {
    ($name:ident, $pat:expr) => {
        fn $name() -> &'static Regex {
            static RE: OnceLock<Regex> = OnceLock::new();
            RE.get_or_init(|| Regex::new($pat).expect("内置正则必须能编译"))
        }
    };
}

// `_brTag`：`<br>` / `<br/>` / `<br />`。
cached_re!(re_br, r"(?i)<br\s*/?>");
// `_blockEnd`：块级闭合标签 → 换行。
cached_re!(re_block_end, r"(?i)</(p|div|h[1-6]|li|section|article|tr)>");
// `</?span ...>`：span 不产生段落，标签本身要抹掉。
cached_re!(re_span, r"(?i)</?span[^>]*>");
// 连续空白归一（只含空格与 tab，换行是段落分隔不能动）。
cached_re!(re_space_run, r"[ \t]+");

/// 行内网址。`(?i:…)` 只给前缀开忽略大小写，字符类保持大小写敏感 ——
/// 否则 Unicode 折叠会让 `[A-Za-z]` 把开尔文符号 U+212A 也吃进去。
/// 字符类用 Dart 的 ASCII `\w`，中文不能被吞。
fn re_inline_url() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"(?i:(?:https?://|www\.))[{W}\-./?=&%#:+~@!]+"
        ))
        .expect("行内网址正则")
    })
}

/// 裸域名：只认常见 TLD，避免把「3.5」当域名剃掉。
/// 尾部 `[^…]*` 用 Dart 的空白集合（含全角空格与 FEFF），遇到就停。
fn re_bare_domain() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"{B}[{W}\-]{{2,}}\.(?i:(?:com|net|org|cc|info|xyz|top|vip|cn|la|tv|me|co|io|app|site|club)){B}(?:/[^{WS}]*)?"
        ))
        .expect("裸域名正则")
    })
}

/// 剃完网址常留下「请看：」这种悬空标点，收掉。
fn re_lead_punct() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(r"^[：:，,、\-—{WS}]+")).expect("悬空标点正则")
    })
}

/// 7 条「整行就是推广」的判据，逐字抄自 `ContentCleaner._promoLine`。
///
/// 合并为**一条**带首锚点的交替正则：以前每行要依次跑 7 个正则，正常
/// 段落（没有一条命中）也得白扫 7 遍；合并后一次扫描就能判断。
static PROMO_PATTERNS: &[&str] = &[
    // 「一秒记住【笔趣阁】」「请记住本站域名」
    r"^(?:一秒记住|请记住|记住本站|本站域名|本书首发|首发域名|记住本书)",
    // 「手机用户请浏览 m.xxx.com 阅读」
    r"^(?:手机用户请|手机版阅读|手机阅读|移动端阅读|手机站)",
    // 「本章未完，请点击下一页继续阅读」
    r"^(?:本章未完|本章尚未完|请点击下一页|点击下一页|下一页继续)",
    // 「(本章完)」「（本章完）」「本章已完结」
    r"^[（(【\[]?\s*本章(?:已完结|完结|已完|完)\s*[）)】\]]?$",
    // 「百度搜索 xxx 最新章节」
    r"^(?:百度搜索|百度一下|搜索《|在百度)",
    // 「加入书签」「求收藏」「求月票」
    r"^(?:加入书签|投推荐票|求推荐票|求收藏|求月票|求打赏|求订阅|双击屏幕)",
    // 「最新章节地址」「txt下载地址」
    r"^(?:最新章节地址|全文阅读地址|txt下载地址|下载地址)",
];

fn re_promo() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let alts = PROMO_PATTERNS
            .iter()
            .map(|p| format!("(?:{})", p.strip_prefix('^').unwrap_or(p)))
            .collect::<Vec<_>>()
            .join("|");
        Regex::new(&format!("^(?:{alts})")).expect("推广行正则必须能编译")
    })
}

// ---------------------------------------------------------------------------
// 空白与长度：Dart 语义
// ---------------------------------------------------------------------------

/// `String.trim()` 认定的空白字符集合。
///
/// 与 Rust `char::is_whitespace` 的区别只有 U+FEFF（BOM/ZWNBSP）：Dart 删它，
/// Rust 不删。正文里 BOM 通常已在上游解码时剥掉，但保持一致不额外花钱。
#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

/// 等价 `String.trim()`（Dart 口径）。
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

// ---------------------------------------------------------------------------
// 管线各步
// ---------------------------------------------------------------------------

/// 每本书的 cleanTxt / 用户规则在每章 `parse_content` 里都会原样再传一遍；
/// 之前每章都 `RegexBuilder::build()` 重编一次（800 章 × 25 条广告模式 ≈ 多花
/// 0.3s，同步卡在翻章路径上）。这里按模式串做一个小容量（FIFO）缓存：
/// 命中直接 clone `Arc`，编译失败也缓存 `None`，避免每章重复撞同一个不支持的
/// 正则（lookahead 等）。
const REGEX_CACHE_MAX: usize = 64;

type RegexCache = OnceLock<Mutex<Vec<(String, Option<Arc<Regex>>)>>>;

fn cached_regex(
    cache: &'static RegexCache,
    key: &str,
    make: impl FnOnce() -> Option<Regex>,
) -> Option<Arc<Regex>> {
    let store = cache.get_or_init(|| Mutex::new(Vec::new()));
    {
        let guard = store.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((_, v)) = guard.iter().find(|(k, _)| k == key) {
            return v.clone();
        }
    }
    let compiled = make().map(Arc::new);
    let mut guard = store.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((_, v)) = guard.iter().find(|(k, _)| k == key) {
        return v.clone();
    }
    if guard.len() >= REGEX_CACHE_MAX {
        guard.remove(0);
    }
    guard.push((key.to_string(), compiled.clone()));
    compiled
}

fn clean_txt_cache() -> &'static RegexCache {
    static C: RegexCache = OnceLock::new();
    &C
}

fn user_rule_cache() -> &'static RegexCache {
    static C: RegexCache = OnceLock::new();
    &C
}

/// HTML5 void elements（与 `tl` 内部列表一致）。
const VOID_ELEMENTS: &[&str] = &[
    "area", "base", "br", "col", "command", "embed", "hr", "img", "input", "keygen", "link",
    "meta", "param", "source", "track", "wbr",
];

fn find_bytes(hay: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || from >= hay.len() {
        return None;
    }
    hay[from..]
        .windows(needle.len())
        .position(|w| w == needle)
        .map(|p| from + p)
}

fn find_ascii_ci(hay: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || hay.len() < needle.len() || from > hay.len() - needle.len() {
        return None;
    }
    (from..=hay.len() - needle.len()).find(|&i| {
        hay[i..i + needle.len()]
            .iter()
            .zip(needle.iter())
            .all(|(a, b)| a.eq_ignore_ascii_case(b))
    })
}

/// 归一化 void 标签写法，修 `tl` 解析器的两处 HTML5 偏差：
///   · void 标签名大小写敏感：`<BR>` 会被当成普通开标签，后续 `<p>` 等被
///     错误嵌进它内部，`outer_html()` 把闭合标签挪到末尾；
///   · 无空格的自闭合写法 `<br/>` 会把 `/` 算进标签名（`tl` 解析成 `br/`），
///     同样被当成普通开标签。
/// 解析前把 16 种 void 标签名降为小写，并把紧跟标签名的 `/` 去掉；
/// 文本、属性、`<script>/<style>` 原始内容和注释都不动。没有改动时零拷贝。
fn lowercase_void_tag_names(html: &str) -> Cow<'_, str> {
    let bytes = html.as_bytes();
    let mut changes: Vec<(usize, usize, String)> = Vec::new();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        if bytes[i..].starts_with(b"<!--") {
            match find_bytes(bytes, i + 4, b"-->") {
                Some(pos) => {
                    i = pos + 3;
                    continue;
                }
                None => break,
            }
        }
        let mut j = i + 1;
        let closing = j < bytes.len() && bytes[j] == b'/';
        if closing {
            j += 1;
        }
        let name_start = j;
        while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || bytes[j] == b'-') {
            j += 1;
        }
        if j == name_start {
            i += 1;
            continue;
        }
        let name = &html[name_start..j];
        let is_void = VOID_ELEMENTS.iter().any(|v| name.eq_ignore_ascii_case(v));
        let lower = name.to_ascii_lowercase();
        let self_close = !closing
            && j + 1 < bytes.len()
            && bytes[j] == b'/'
            && bytes[j + 1] == b'>';
        if is_void && (self_close || name.bytes().any(|b| b.is_ascii_uppercase())) {
            let end = if self_close { j + 1 } else { j };
            changes.push((name_start, end, lower.clone()));
        }
        // 跳到标签结束（属性值引号里的 '>' 不算）。
        let mut k = j;
        let mut quote: u8 = 0;
        while k < bytes.len() {
            let b = bytes[k];
            if quote != 0 {
                if b == quote {
                    quote = 0;
                }
            } else if b == b'"' || b == b'\'' {
                quote = b;
            } else if b == b'>' {
                k += 1;
                break;
            }
            k += 1;
        }
        i = k;
        // script/style 是原始文本，内容里的 `<BR>` 不是标签，整段跳过。
        if !closing && (lower == "script" || lower == "style") {
            let close = if lower == "script" {
                b"</script".as_slice()
            } else {
                b"</style".as_slice()
            };
            i = find_ascii_ci(bytes, i, close).unwrap_or(bytes.len());
        }
    }
    if changes.is_empty() {
        return Cow::Borrowed(html);
    }
    let mut out = String::with_capacity(html.len());
    let mut last = 0usize;
    for (s, e, rep) in changes {
        out.push_str(&html[last..s]);
        out.push_str(&rep);
        last = e;
    }
    out.push_str(&html[last..]);
    Cow::Owned(out)
}

/// 步骤 1：按 cleanTag 里的 CSS 选择器删节点，再把整棵树重新序列化。
///
/// `tl` 没有 parent 指针，删节点只能「先把待删 handle 收集起来，再遍历所有
/// 标签把自己的 children 过滤一遍」。倒序 remove 避免下标搬迁。
///
/// 选择器解析失败返回 `None`（→ Dart 原实现兜底）：`tl` 只支持 tag/id/class/
/// 属性/后代/子代，`:first-child`、`:not()` 这类伪类它不认，硬删会少删。
///
/// 没有任何节点被删时返回 `Cow::Borrowed(html)`：常见源写的 cleanTag 有时
/// 在本页一个都匹配不到，以前这里也会 `html.to_string()` 整页复制一份。
fn remove_tags<'a>(html: &'a str, clean_tag: &str) -> Option<Cow<'a, str>> {
    let normalized = lowercase_void_tag_names(html);
    let mut dom = tl::parse(&normalized, ParserOptions::default()).ok()?;

    // 先把要删的节点全找出来（query_selector 借 dom，必须在改树前放手）。
    let mut doomed: HashSet<u32> = HashSet::new();
    for sel in clean_tag.split(',') {
        let q = sel.trim();
        if q.is_empty() {
            continue;
        }
        let iter = match dom.query_selector(q) {
            Some(it) => it,
            // 选择器语法 `tl` 解析不了 —— 与 Dart 的结果无法保证一致。
            None => return None,
        };
        for h in iter {
            doomed.insert(h.get_inner());
        }
    }
    if doomed.is_empty() {
        // 下游仍要用原 HTML 跑 <br>/块级闭合正则；这里返回归一化后的版本
        // （没有大写 void 标签时就是 Cow::Borrowed，零拷贝）。
        drop(dom);
        return Some(normalized);
    }

    for node in dom.nodes_mut() {
        let Some(tag) = node.as_tag_mut() else {
            continue;
        };
        let mut kids = tag.children_mut();
        let kids = kids.top_mut();
        let mut i = kids.len();
        while i > 0 {
            i -= 1;
            if doomed.contains(&kids.as_slice()[i].get_inner()) {
                kids.remove(i);
            }
        }
    }

    Some(Cow::Owned(dom.outer_html()))
}

/// 把节点的文本按文档顺序追加进 [out]，语义与 `tl::Node::inner_text` 完全一致
/// （Raw 原样、Comment 跳过、Tag 递归 children）。
///
/// 直接往同一个 [String] 里写，避免 [`tl::Node::inner_text`] 在每个多子节点
/// 标签上分配一个临时 String、再被外层 `push_str` 复制一遍。
fn append_inner_text<'a>(
    node: &tl::Node<'a>,
    parser: &tl::Parser<'a>,
    out: &mut String,
) {
    match node {
        tl::Node::Tag(tag) => {
            for h in tag.children().top().as_slice() {
                if let Some(child) = h.get(parser) {
                    append_inner_text(child, parser, out);
                }
            }
        }
        tl::Node::Raw(raw) => out.push_str(&raw.as_utf8_str()),
        tl::Node::Comment(_) => {}
    }
}

/// 步骤 3：把（已被正则改造成半 HTML 的）字符串提成纯文本。
///
/// 只遍历 `dom.children()`（顶层），不走 `nodes()` —— 见模块头注释第 1 条。
fn inner_text_all(html: &str) -> Option<String> {
    let dom = tl::parse(html, ParserOptions::default()).ok()?;
    let parser = dom.parser();
    let mut out = String::with_capacity(html.len());
    for h in dom.children() {
        if let Some(node) = h.get(parser) {
            append_inner_text(node, parser, &mut out);
        }
    }
    // `tl` 不做实体解码，`package:html` 做。少了这步 `&nbsp;` 会原样留在正文里。
    Some(html_escape::decode_html_entities(&out).into_owned())
}

/// 控制字符转义（`\n`/`\r`/`\t` 等）。Rust regex 不支持 `\0`，统一写 `\xNN`。
fn push_control_escape(out: &mut String, e: char) -> bool {
    match e {
        'n' => out.push_str("\\n"),
        'r' => out.push_str("\\r"),
        't' => out.push_str("\\t"),
        'f' => out.push_str("\\x0C"),
        'v' => out.push_str("\\x0B"),
        '0' => out.push_str("\\x00"),
        _ => return false,
    }
    true
}

/// `\xHH` / `\uHHHH` / `\u{...}` 原样保留（Rust regex 支持同样写法）。
fn push_hex_escape(
    out: &mut String,
    kind: char,
    it: &mut std::iter::Peekable<std::str::Chars<'_>>,
) -> Option<()> {
    if kind == 'x' {
        let mut s = String::from("\\x");
        for _ in 0..2 {
            let c = it.next()?;
            if !c.is_ascii_hexdigit() {
                return None;
            }
            s.push(c);
        }
        out.push_str(&s);
        return Some(());
    }
    if it.peek() == Some(&'{') {
        it.next();
        let mut s = String::from("\\u{");
        let mut n = 0usize;
        while let Some(c) = it.next() {
            if c == '}' {
                if n == 0 {
                    return None;
                }
                s.push('}');
                out.push_str(&s);
                return Some(());
            }
            if !c.is_ascii_hexdigit() {
                return None;
            }
            n += 1;
            s.push(c);
        }
        return None;
    }
    let mut s = String::from("\\u");
    for _ in 0..4 {
        let c = it.next()?;
        if !c.is_ascii_hexdigit() {
            return None;
        }
        s.push(c);
    }
    out.push_str(&s);
    Some(())
}

/// 标点转义：Rust regex 对 `\/`、`\#` 这类「多余转义」不一定接受；只保留
/// 真 meta 字符前的反斜杠，其余按字面字符写出（JS 里 identity escape 等价字面量）。
fn push_punct_escape(out: &mut String, e: char) {
    match e {
        '/' => out.push('/'),
        '.' | '+' | '*' | '?' | '(' | ')' | '[' | ']' | '{' | '}' | '|' | '^' | '$' | '\\' | '-' => {
            out.push('\\');
            out.push(e);
        }
        _ => out.push(e),
    }
}

/// 将 Dart/ECMAScript（非 unicode 模式）正则保守转译为语义等价的 Rust regex。
///
/// Dart `RegExp` 的默认语义与 Rust `regex`（开 `unicode`）有几处硬差异：
///   · `\d` / `\w` / `\b` 是 **ASCII**（Rust 默认 Unicode，汉字会被 `\w` 吞进去、
///     `\b广告\b` 在 `abc广告def` 里反而匹配不上）；
///   · `\s` 是 ECMAScript 空白集（含 U+FEFF、不含 U+0085），见 [`WS`]；
///   · `.` 不匹配 `\n` `\r` U+2028 U+2029（Rust 默认只排除 `\n`）。
/// 逐字符扫描（区分字符类内外）改写这些结构；遇到 `\p{...}`、字符类里的
/// `\D/\W/\S`、无法保证等价的转义等一律返回 `None`，让调用方回落 Dart 原管线。
fn dart_regex_to_rust(pat: &str) -> Option<String> {
    let mut out = String::with_capacity(pat.len() + 16);
    let mut it = pat.chars().peekable();
    let mut in_class = false;
    let mut class_items = 0usize;
    while let Some(c) = it.next() {
        if in_class {
            match c {
                '\\' => {
                    let e = it.next()?;
                    match e {
                        'd' => out.push_str("0-9"),
                        'w' => out.push_str("0-9A-Za-z_"),
                        's' => out.push_str(WS),
                        'b' => out.push_str("\\x08"),
                        'D' | 'W' | 'S' | 'B' => return None,
                        'n' | 'r' | 't' | 'f' | 'v' | '0' => {
                            if !push_control_escape(&mut out, e) {
                                return None;
                            }
                        }
                        'x' | 'u' => push_hex_escape(&mut out, e, &mut it)?,
                        _ if e.is_ascii_punctuation() => push_punct_escape(&mut out, e),
                        _ => return None,
                    }
                    class_items += 1;
                }
                ']' => {
                    if class_items == 0 {
                        return None;
                    }
                    in_class = false;
                    out.push(']');
                }
                '^' if class_items == 0 && out.ends_with('[') => out.push('^'),
                _ => {
                    class_items += 1;
                    out.push(c);
                }
            }
        } else {
            match c {
                '\\' => {
                    let e = it.next()?;
                    match e {
                        'd' => out.push_str("[0-9]"),
                        'D' => out.push_str("[^0-9]"),
                        'w' => out.push_str("[0-9A-Za-z_]"),
                        'W' => out.push_str("[^0-9A-Za-z_]"),
                        's' => {
                            out.push('[');
                            out.push_str(WS);
                            out.push(']');
                        }
                        'S' => {
                            out.push_str("[^");
                            out.push_str(WS);
                            out.push(']');
                        }
                        'b' => out.push_str("(?-u:\\b)"),
                        'B' => out.push_str("(?-u:\\B)"),
                        'n' | 'r' | 't' | 'f' | 'v' | '0' => {
                            if !push_control_escape(&mut out, e) {
                                return None;
                            }
                        }
                        'x' | 'u' => push_hex_escape(&mut out, e, &mut it)?,
                        _ if e.is_ascii_punctuation() => push_punct_escape(&mut out, e),
                        _ => return None,
                    }
                }
                '[' => {
                    in_class = true;
                    class_items = 0;
                    out.push('[');
                }
                '.' => out.push_str("[^\\n\\r\\u{2028}\\u{2029}]"),
                _ => out.push(c),
            }
        }
    }
    if in_class {
        return None;
    }
    Some(out)
}

/// `ContentCleaner.compile` 的等价实现：`##` 前缀 / `/re/flags` 形式 / 裸正则。
///
/// 与 Dart 一致，编译失败返回 `None`（该条规则被跳过，不影响其余）。
fn compile_user_rule(raw: &str) -> Option<Regex> {
    let mut s = dart_trim(raw);
    if s.is_empty() {
        return None;
    }
    if let Some(rest) = s.strip_prefix("##") {
        s = dart_trim(rest);
    }
    let mut ignore_case = false;
    if s.len() >= 2 && s.starts_with('/') {
        // `/re/flags`：最后一个斜杠之后是标志位；标志里还能看到斜杠说明这串
        // 本身就是正则正文（`/a/b`），不当标志处理。
        if let Some(i) = s.rfind('/') {
            if i > 0 {
                let flags = &s[i + 1..];
                if !flags.contains('/') {
                    s = &s[1..i];
                    ignore_case = flags.contains('i');
                }
            }
        }
    }
    if s.is_empty() {
        return None;
    }
    let pat = dart_regex_to_rust(s)?;
    RegexBuilder::new(&pat)
        .multi_line(true)
        .case_insensitive(ignore_case)
        .build()
        .ok()
}

fn is_promo_line(line: &str) -> bool {
    let t = dart_trim(line);
    if t.is_empty() {
        return false;
    }
    // Dart 的 `length` 是 UTF-16 码元数，不是码点数。只看前 41 个码元就够判
    // 「是否超过 40」；超长段落不必把整行都数完。
    if t.encode_utf16().take(PROMO_MAX_CHARS + 1).count() > PROMO_MAX_CHARS {
        return false;
    }
    re_promo().is_match(t)
}

fn strip_urls(line: &str) -> String {
    // 全程 Cow 串起来：原来每一步 `replace_all(..).into_owned()` 都强制复制
    // 一份，哪怕这一行根本没有网址、没有连续空格；普通正文每行白拷贝 6 次。
    // `replace_all` 不命中时返回 Borrowed，只有真改过的步骤才分配一次。
    let c1 = re_inline_url().replace_all(line, "");
    let c2 = re_bare_domain().replace_all(&c1, "");
    let c3 = re_space_run().replace_all(&c2, " ");
    let c4 = dart_trim(&c3);
    let c5 = re_lead_punct().replace_all(c4, "");
    dart_trim(&c5).to_string()
}

/// 统一空白（对齐 Dart：nbsp→空格、全角空格→两个空格、`[ \t]+`→一个空格）。
///
/// 合并成单遍字符扫描：原来 `replace` 两次 + 正则一次固定分配 3 份整章字符串；
/// 依次把「nbsp / 全角空格 / 空格 / tab」都视作空格并把连续段压成一个，
/// 输出与三步串联完全一致。
fn normalize_ws(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut it = s.chars().peekable();
    while let Some(c) = it.next() {
        if matches!(c, '\u{00a0}' | '\u{3000}' | ' ' | '\t') {
            out.push(' ');
            while let Some(&n) = it.peek() {
                if matches!(n, '\u{00a0}' | '\u{3000}' | ' ' | '\t') {
                    it.next();
                } else {
                    break;
                }
            }
        } else {
            out.push(c);
        }
    }
    out
}

// ---------------------------------------------------------------------------
// 主入口
// ---------------------------------------------------------------------------

/// `RuleEngine.parseContent` 的等价实现。
///
/// * `clean_txt_valid` —— Dart 侧是否成功编译了 cleanTxt。为 true 而这里编不了
///   （典型：Dart 支持 lookahead/lookbehind，Rust `regex` 不支持）时返回 `None`，
///   宁可不接也不能给出和原实现不同的文本。
/// * `user_rules` —— 已在 Dart 侧确认可编译的规则；这里仍可能编不了，同样 `None`。
pub fn parse_content(
    html: &str,
    clean_tag: &str,
    clean_txt: &str,
    clean_txt_valid: bool,
    user_rules: &[String],
) -> Option<Vec<String>> {
    // 1) 删干扰元素（按 CSS 选择器）
    let cleaned: Option<Cow<'_, str>> = if !dart_trim(clean_tag).is_empty() {
        Some(remove_tags(html, clean_tag)?)
    } else {
        None
    };
    let base: &str = cleaned.as_deref().unwrap_or(html);

    // 2) 保留段落结构：`<br>`/块级收尾 → 换行，span 直接抹掉
    //    Cow 串联：没有对应标签时 replace_all 返回 Borrowed，不复制整页。
    let s1 = re_br().replace_all(base, "\n");
    let s2 = re_block_end().replace_all(&s1, "\n");
    let s3 = re_span().replace_all(&s2, "");

    // 3) 提纯文本（含实体解码）
    let mut plain = inner_text_all(&s3)?;

    // 4) 书源自带的 cleanTxt
    if !dart_trim(clean_txt).is_empty() && clean_txt_valid {
        let Some(re) = cached_regex(clean_txt_cache(), clean_txt, || {
            let pat = dart_regex_to_rust(clean_txt)?;
            RegexBuilder::new(&pat).multi_line(true).build().ok()
        }) else {
            return None;
        };
        if re.is_match(&plain) {
            plain = re.replace_all(&plain, "").into_owned();
        }
    }

    // 5) 统一空白（注意 `\u3000` 是换成**两个**空格，再由下一步压成一个）
    plain = normalize_ws(&plain);

    // 6) 切段 + 三层清洗
    // Dart 侧只传「Dart 能编译」的用户规则；这里任何一条编不过，都说明用了
    // Rust regex 不支持的语法（lookahead / 反向引用等）。此时不能像旧实现那样
    // filter_map 静默丢掉这条规则（正文会漏洗广告），必须整章回落 Dart。
    let mut compiled: Vec<Arc<Regex>> = Vec::with_capacity(user_rules.len());
    for r in user_rules {
        let Some(re) = cached_regex(user_rule_cache(), r, || compile_user_rule(r))
        else {
            return None;
        };
        compiled.push(re);
    }

    let mut lines: Vec<String> = Vec::new();
    for raw in plain.split('\n') {
        let line = dart_trim(raw);
        if line.is_empty() {
            continue;
        }
        if is_promo_line(line) {
            continue;
        }
        if compiled.iter().any(|r| r.is_match(line)) {
            continue;
        }
        let stripped = strip_urls(line);
        if stripped.is_empty() {
            continue;
        }
        lines.push(stripped);
    }
    Some(lines)
}

// ---------------------------------------------------------------------------
// C ABI（dart:ffi）
// ---------------------------------------------------------------------------

/// 输出缓冲分配：`len==0` 时也返回**非空**指针。
///
/// 这是「空结果 ≠ 失败」的契约：空正文是合法结果，宿主靠指针是否为空区分
/// 「native 说这章没内容」和「native 干不了，走 Dart」。
fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 从裸指针取 `&str`；空指针 + 零长视为空串。
unsafe fn str_arg<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if len == 0 {
        return Some("");
    }
    if ptr.is_null() {
        return None;
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
}

/// 正文抽取。输出是各段用 `\n` 连接的一段 UTF-8。
///
/// 返回 `null` = 「这一章 native 无法保证与 Dart 逐字一致，请走原实现」；
/// 返回非空指针 + `*out_len == 0` = 「确实没有正文」。
///
/// `user_rules` 是 `\n` 分隔的用户规则串（已在 Dart 侧编译通过）。
///
/// # Safety
/// 所有 `(ptr,len)` 必须描述有效 UTF-8；`out_len` 必须可写。
#[no_mangle]
pub unsafe extern "C" fn han_parse_content(
    html_ptr: *const u8,
    html_len: usize,
    tag_ptr: *const u8,
    tag_len: usize,
    txt_ptr: *const u8,
    txt_len: usize,
    txt_valid: i32,
    rules_ptr: *const u8,
    rules_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;

    let Some(html) = str_arg(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(clean_tag) = str_arg(tag_ptr, tag_len) else {
        return std::ptr::null_mut();
    };
    let Some(clean_txt) = str_arg(txt_ptr, txt_len) else {
        return std::ptr::null_mut();
    };
    let Some(rules_raw) = str_arg(rules_ptr, rules_len) else {
        return std::ptr::null_mut();
    };

    let rules: Vec<String> = if rules_raw.is_empty() {
        Vec::new()
    } else {
        rules_raw
            .split('\n')
            .map(|s| s.to_string())
            .filter(|s| !dart_trim(s).is_empty())
            .collect()
    };

    let Some(lines) = parse_content(html, clean_tag, clean_txt, txt_valid != 0, &rules) else {
        return std::ptr::null_mut();
    };

    let joined = lines.join("\n");
    let src = joined.as_bytes();
    let n = src.len();
    let out = alloc_out(n);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if n > 0 {
        std::ptr::copy_nonoverlapping(src.as_ptr(), out, n);
    }
    *out_len = n;
    out
}

// ---------------------------------------------------------------------------
// 单测（`cargo test` 需要 host linker，本机无 MSVC 跑不了；
// 实际校验走 `verify_parse.cjs` 加载 wasm，见该文件头注释）
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn promo_and_urls() {
        for p in [
            "一秒记住本站域名",
            "请记住笔趣阁",
            "手机用户请浏览",
            "手机版阅读",
            "本章未完，请点击下一页继续阅读",
            "点击下一页继续",
            "（本章完）",
            "(本章完)",
            "【本章完结】",
            "百度搜索 某某 最新章节",
            "加入书签",
            "求收藏",
            "求月票",
            "最新章节地址",
            "txt下载地址",
        ] {
            assert!(is_promo_line(p), "{p}");
        }
        // 短行（去空白后 ≤40 个 UTF-16 码元）才进入整行推广判定。
        let short_ad = "本章未完，请点击下一页继续阅读并且后面还有很长很长很长的正文内容超过四十个字了";
        assert_eq!(short_ad.encode_utf16().count(), 39);
        assert!(is_promo_line(short_ad));
        let long_body = format!("{short_ad}这里继续补足到严格超过四十个字符的长度");
        assert!(long_body.encode_utf16().count() > 40);
        assert!(!is_promo_line(&long_body));
        // Dart 原规则只看短行是否以「本章未完」开头，不校验后半句是否也是广告；
        // 这里锁定 fallback 的真实行为，避免 Rust 擅自变成「更聪明」的另一套规则。
        assert!(is_promo_line("本章未完，后面还有正常正文内容"));
        assert!(!is_promo_line("正文里提到加入书签但没有在开头"));
        // _leadPunctRe 只收行首悬空标点；末尾的冒号不在清理范围，Dart 也保留。
        assert_eq!(strip_urls("请看：www.abc.com"), "请看：");
        assert_eq!(strip_urls("正文没有网址"), "正文没有网址");
        assert_eq!(
            strip_urls("  甲  www.abc.com \t 乙  "),
            "甲 乙"
        );
        // 裸域名要求点前至少两个字符；单字母主机 b.net 不命中，Dart 同样保留。
        assert_eq!(
            strip_urls("https://a.com/x?y=1 也看 b.net/path"),
            "也看 b.net/path"
        );
        assert_eq!(strip_urls("https://a.com/x?y=1 也看 bb.net/path"), "也看");
    }

    #[test]
    fn normalize_ws_works() {
        assert_eq!(
            normalize_ws("甲\u{00a0}\u{3000}  \t乙\n丙 \t 丁"),
            "甲 乙\n丙 丁"
        );
        assert_eq!(normalize_ws(""), "");
        assert_eq!(normalize_ws("没有空白"), "没有空白");
    }

    #[test]
    fn paragraph_split() {
        let out = parse_content("<p>甲</p><p>乙</p>", "", "", true, &[]).unwrap();
        assert_eq!(out, vec!["甲".to_string(), "乙".to_string()]);
    }

    #[test]
    fn entities() {
        let out = parse_content("<p>a&nbsp;&amp;b</p>", "", "", true, &[]).unwrap();
        assert_eq!(out, vec!["a &b".to_string()]);
    }
}
