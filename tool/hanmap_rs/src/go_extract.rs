//! Go 站点适配器正文抽取的 C ABI 包装。
//!
//! 与规则引擎共用 `rule::build_doc`（htmlnorm + tl）与 CSS 匹配器，
//! 把常见站点的“选容器 / 逐段提取 / 祖先与 class 过滤 / 下一页链接”
//! 收敛到一个通用入口，避免每章再走 `package:html` 整页建 DOM。
//!
//! 导出 `han_go_extract(html_ptr, html_len, req_ptr, req_len, out_len)`：
//!   - 请求为 UTF-8 文本，NUL 分隔字段：
//!     0 mode("0"容器分行/"1"元素整块/"2"元素分行)
//!     1 scope_selector（mode0 容器优先级；mode1/2 作用域优先级，`|` 分隔）
//!     2 selector（mode1/2 元素 CSS 选择器）
//!     3 br("1"/"0")
//!     4 scope_fallback_root("1"/"0")
//!     5 exclude_classes（逗号分隔）
//!     6 exclude_class_contains（逗号分隔，class 属性子串）
//!     7 require_ancestor_classes（逗号分隔，全部满足）
//!     8 require_ancestor_tags（逗号分隔，全部满足）
//!     9 exclude_ancestor_classes（逗号分隔，任一命中排除）
//!     10 precheck_outer_contains（`|` 分隔，序列化文档任一命中即 precheck）
//!     11 next_text（空=不找；非空=首个文本匹配的 `<a>` 的 href）
//!     12 wrap_fragment("1"/"0")
//!   - 输出 UTF-8，NUL 分隔字段：`status`("0"/"1" precheck) / `next_href` / items...
//!   - 返回 null 表示解析不支持、字段非法或结果含 NUL，调用方回落原 DOM 实现。

use std::slice;

use crate::rule::{go_extract_dom, GoExtractSpec};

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
        // SAFETY: ptr is valid for bytes.len() bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
        }
    }
    unsafe {
        *out_len = bytes.len();
    }
    ptr
}

fn split_list(s: &str) -> Vec<&str> {
    if s.is_empty() {
        return Vec::new();
    }
    s.split(',')
        .map(|x| x.trim())
        .filter(|x| !x.is_empty())
        .collect()
}

/// # Safety
/// `html_ptr/html_len` 与 `req_ptr/req_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_go_extract(
    html_ptr: *const u8,
    html_len: usize,
    req_ptr: *const u8,
    req_len: usize,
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
    let req_bytes: &[u8] = if req_len == 0 {
        &[]
    } else if req_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(req_ptr, req_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(req_str) = std::str::from_utf8(req_bytes) else {
        return std::ptr::null_mut();
    };
    let f: Vec<&str> = req_str.split('\0').collect();
    if f.len() < 13 {
        return std::ptr::null_mut();
    }
    let mode: u8 = match f[0] {
        "0" => 0,
        "1" => 1,
        "2" => 2,
        _ => return std::ptr::null_mut(),
    };
    let br = match f[3] {
        "1" => true,
        "0" => false,
        _ => return std::ptr::null_mut(),
    };
    let scope_fallback_root = match f[4] {
        "1" => true,
        "0" => false,
        _ => return std::ptr::null_mut(),
    };
    let wrap_fragment = match f[12] {
        "1" => true,
        "0" => false,
        _ => return std::ptr::null_mut(),
    };
    let exclude_classes = split_list(f[5]);
    let exclude_class_contains = split_list(f[6]);
    let require_ancestor_classes = split_list(f[7]);
    let require_ancestor_tags = split_list(f[8]);
    let exclude_ancestor_classes = split_list(f[9]);
    let spec = GoExtractSpec {
        mode,
        scope_selector: f[1],
        selector: f[2],
        br,
        scope_fallback_root,
        exclude_classes: &exclude_classes,
        exclude_class_contains: &exclude_class_contains,
        require_ancestor_classes: &require_ancestor_classes,
        require_ancestor_tags: &require_ancestor_tags,
        exclude_ancestor_classes: &exclude_ancestor_classes,
        precheck_outer_contains: f[10],
        next_text: f[11],
        wrap_fragment,
    };
    let Some(out) = go_extract_dom(html, &spec) else {
        return std::ptr::null_mut();
    };
    if out.next_href.contains('\0') || out.items.iter().any(|s| s.contains('\0')) {
        return std::ptr::null_mut();
    }
    let mut bytes: Vec<u8> = Vec::with_capacity(64);
    bytes.push(if out.precheck_hit { b'1' } else { b'0' });
    bytes.push(0);
    bytes.extend_from_slice(out.next_href.as_bytes());
    bytes.push(0);
    for item in out.items.iter() {
        bytes.extend_from_slice(item.as_bytes());
        bytes.push(0);
    }
    alloc_out(&bytes, out_len)
}

/// 目录页链接抽取：与 `han_go_extract` 相同的入参形状（html + NUL 分隔请求）。
///
/// 请求字段：
///   0 scope_selector（`|` 分隔优先级；空 = 整份文档）
///   1 require_ancestor_classes（逗号分隔，祖先需全部满足）
///   2 exclude_ancestor_classes（逗号分隔，任一命中排除）
///   3 exclude_link_class_contains（逗号分隔，链接 class 子串命中排除）
///   4 scope_fallback_root（"1"/"0"）
///
/// 输出 UTF-8，NUL 分隔：`status`("0") / 之后每 4 个字段为一组
/// `href` / `onclick` / `text` / `class`。返回 null 表示解析不支持、字段非法或结果
/// 含 NUL，调用方回落原 DOM 实现。
///
/// # Safety
/// `html_ptr/html_len` 与 `req_ptr/req_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_go_links(
    html_ptr: *const u8,
    html_len: usize,
    req_ptr: *const u8,
    req_len: usize,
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
    let req_bytes: &[u8] = if req_len == 0 {
        &[]
    } else if req_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(req_ptr, req_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(req_str) = std::str::from_utf8(req_bytes) else {
        return std::ptr::null_mut();
    };
    let f: Vec<&str> = req_str.split('\0').collect();
    if f.len() < 5 {
        return std::ptr::null_mut();
    }
    let scope_fallback_root = match f[4] {
        "1" => true,
        "0" => false,
        _ => return std::ptr::null_mut(),
    };
    let require_ancestor_classes = split_list(f[1]);
    let exclude_ancestor_classes = split_list(f[2]);
    let exclude_link_class_contains = split_list(f[3]);
    let spec = crate::rule::GoLinksSpec {
        scope_selector: f[0],
        require_ancestor_classes: &require_ancestor_classes,
        exclude_ancestor_classes: &exclude_ancestor_classes,
        exclude_link_class_contains: &exclude_link_class_contains,
        scope_fallback_root,
    };
    let Some(links) = crate::rule::go_links_dom(html, &spec) else {
        return std::ptr::null_mut();
    };
    if links.iter().any(|l| {
        l.href.contains('\0')
            || l.onclick.contains('\0')
            || l.text.contains('\0')
            || l.klass.contains('\0')
    }) {
        return std::ptr::null_mut();
    }
    let mut bytes: Vec<u8> = Vec::with_capacity(64);
    bytes.push(b'0');
    bytes.push(0);
    for l in links.iter() {
        bytes.extend_from_slice(l.href.as_bytes());
        bytes.push(0);
        bytes.extend_from_slice(l.onclick.as_bytes());
        bytes.push(0);
        bytes.extend_from_slice(l.text.as_bytes());
        bytes.push(0);
        bytes.extend_from_slice(l.klass.as_bytes());
        bytes.push(0);
    }
    alloc_out(&bytes, out_len)
}

/// Go 目录页结构化抽取（分卷 + 章节链接）。
///
/// 请求为 UTF-8 NUL 分隔字段（共 20 个）：
///   0 mode（"0" 按容器分组 / "1" 文档顺序事件）
///   1 scope_selector（`|` 分隔优先级；空 = 整份文档）
///   2 scope_fallback_root（"1"/"0"）
///   3 container_selector（mode0；支持逗号选择器；空 = 作用域自身）
///   4 container_priority（"1" 时 container_selector 用 `|` 分隔优先级，各取首个）
///   5 container_required_attr（属性名非空才保留）
///   6 container_parent_id（父元素 id 精确匹配）
///   7 container_exclude_classes（逗号分隔，任一命中排除）
///   8 container_skip_prev_class（前一元素兄弟带该类则跳过）
///   9 container_skip_prev_text（配合上一字段：前一兄弟清洗文本含该串才跳过）
///   10 volume_selector（mode0：容器内首个匹配作为卷名；每容器都会发 V 事件）
///   11 heading_selector（mode1：首个匹配按文档顺序发 V 事件）
///   12 link_selector（空 = `a`）
///   13 link_first_only（mode0："1" 只取容器内首个链接）
///   14 require_ancestor_any_classes（逗号分隔，任一祖先带任一 class）
///   15 exclude_ancestor_classes（逗号分隔，任一祖先带则排除）
///   16 exclude_link_class_contains（逗号分隔，链接 class 子串命中排除）
///   17 link_name_attr（属性名；原样 trim 输出到 name_attr 字段）
///   18 link_text_selector（链接内首个匹配清洗文本输出到 first_inner）
///   19 collect_container_text（"1"：链接文本为空时附带容器清洗文本）
///
/// 输出 UTF-8，NUL 分隔：`status`("0") / 事件序列：
///   V 事件：`V` / has("1"/"0") / 卷名
///   L 事件：`L` / href / onclick / text / class / name_attr / first_inner / container_text
/// 返回 null 表示解析不支持、字段非法或结果含 NUL，调用方回落原 DOM 实现。
///
/// # Safety
/// `html_ptr/html_len` 与 `req_ptr/req_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_go_toc(
    html_ptr: *const u8,
    html_len: usize,
    req_ptr: *const u8,
    req_len: usize,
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
    let req_bytes: &[u8] = if req_len == 0 {
        &[]
    } else if req_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(req_ptr, req_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(req_str) = std::str::from_utf8(req_bytes) else {
        return std::ptr::null_mut();
    };
    let f: Vec<&str> = req_str.split('\0').collect();
    if f.len() != 20 {
        return std::ptr::null_mut();
    }
    let mode: u8 = match f[0] {
        "0" => 0,
        "1" => 1,
        _ => return std::ptr::null_mut(),
    };
    let parse_bool = |s: &str| -> Option<bool> {
        match s {
            "1" => Some(true),
            "0" => Some(false),
            _ => None,
        }
    };
    let Some(scope_fallback_root) = parse_bool(f[2]) else {
        return std::ptr::null_mut();
    };
    let Some(container_priority) = parse_bool(f[4]) else {
        return std::ptr::null_mut();
    };
    let Some(link_first_only) = parse_bool(f[13]) else {
        return std::ptr::null_mut();
    };
    let Some(collect_container_text) = parse_bool(f[19]) else {
        return std::ptr::null_mut();
    };
    let container_exclude_classes = split_list(f[7]);
    let require_ancestor_any_classes = split_list(f[14]);
    let exclude_ancestor_classes = split_list(f[15]);
    let exclude_link_class_contains = split_list(f[16]);
    let spec = crate::rule::GoTocSpec {
        mode,
        scope_selector: f[1],
        scope_fallback_root,
        container_selector: f[3],
        container_priority,
        container_required_attr: f[5],
        container_parent_id: f[6],
        container_exclude_classes: &container_exclude_classes,
        container_skip_prev_class: f[8],
        container_skip_prev_text: f[9],
        volume_selector: f[10],
        heading_selector: f[11],
        link_selector: f[12],
        link_first_only,
        require_ancestor_any_classes: &require_ancestor_any_classes,
        exclude_ancestor_classes: &exclude_ancestor_classes,
        exclude_link_class_contains: &exclude_link_class_contains,
        link_name_attr: f[17],
        link_text_selector: f[18],
        collect_container_text,
    };
    let Some(events) = crate::rule::go_toc_dom(html, &spec) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(256);
    bytes.push(b'0');
    bytes.push(0);
    for ev in events.iter() {
        match ev {
            crate::rule::GoTocEvent::Volume { has, text } => {
                if text.contains('\0') {
                    return std::ptr::null_mut();
                }
                bytes.push(b'V');
                bytes.push(0);
                bytes.push(if *has { b'1' } else { b'0' });
                bytes.push(0);
                bytes.extend_from_slice(text.as_bytes());
                bytes.push(0);
            }
            crate::rule::GoTocEvent::Link(l) => {
                if l.href.contains('\0')
                    || l.onclick.contains('\0')
                    || l.text.contains('\0')
                    || l.klass.contains('\0')
                    || l.name_attr.contains('\0')
                    || l.first_inner.contains('\0')
                    || l.container_text.contains('\0')
                {
                    return std::ptr::null_mut();
                }
                bytes.push(b'L');
                bytes.push(0);
                bytes.extend_from_slice(l.href.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.onclick.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.text.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.klass.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.name_attr.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.first_inner.as_bytes());
                bytes.push(0);
                bytes.extend_from_slice(l.container_text.as_bytes());
                bytes.push(0);
            }
        }
    }
    alloc_out(&bytes, out_len)
}

/// Go 详情/搜索页批量字段查询。
///
/// 请求为 UTF-8 NUL 分隔字段：`count` / 之后每 3 个字段一组
/// `op`（first_text / first_text_br / first_attr / first_raw_text /
/// all_text / all_attr / meta / meta_name / all_first_text /
/// all_first_attr / first_next_sibling_text / first_text_attr_prefix）/
/// `selector`（`|` 分隔优先级）/ `arg`（属性名、meta 的 property/name，
/// 或组合参数用 `\u001f` 分隔）。
/// 输出：`status`("0") / `count` / 每个查询的 `n` + n 个结果字段。
/// 解析失败、字段非法、未知 op、结果含 NUL 返回 null，调用方回落原 DOM。
///
/// # Safety
/// `html_ptr/html_len` 与 `req_ptr/req_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_go_queries(
    html_ptr: *const u8,
    html_len: usize,
    req_ptr: *const u8,
    req_len: usize,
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
        unsafe { slice::from_raw_parts(html_ptr, html_len) }
    };
    let req_bytes: &[u8] = if req_len == 0 {
        &[]
    } else if req_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        unsafe { slice::from_raw_parts(req_ptr, req_len) }
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(req_str) = std::str::from_utf8(req_bytes) else {
        return std::ptr::null_mut();
    };
    let f: Vec<&str> = req_str.split('\0').collect();
    if f.is_empty() {
        return std::ptr::null_mut();
    }
    let Ok(count) = f[0].parse::<usize>() else {
        return std::ptr::null_mut();
    };
    if count > 4096 || f.len() != 1 + count * 3 {
        return std::ptr::null_mut();
    }
    let mut specs: Vec<crate::rule::GoQuerySpec<'_>> = Vec::with_capacity(count);
    for i in 0..count {
        let base = 1 + i * 3;
        specs.push(crate::rule::GoQuerySpec {
            op: f[base],
            selector: f[base + 1],
            arg: f[base + 2],
        });
    }
    let Some(results) = crate::rule::go_queries_dom(html, &specs) else {
        return std::ptr::null_mut();
    };
    if results.iter().any(|vals| vals.iter().any(|v| v.contains('\0'))) {
        return std::ptr::null_mut();
    }
    let mut bytes: Vec<u8> = Vec::with_capacity(64);
    bytes.push(b'0');
    bytes.push(0);
    bytes.extend_from_slice(count.to_string().as_bytes());
    bytes.push(0);
    for vals in results.iter() {
        bytes.extend_from_slice(vals.len().to_string().as_bytes());
        bytes.push(0);
        for v in vals.iter() {
            bytes.extend_from_slice(v.as_bytes());
            bytes.push(0);
        }
    }
    alloc_out(&bytes, out_len)
}