//! 文本编码识别链（UTF-16 BOM/无 BOM → UTF-8 → GBK → UTF-8 lossy），
//! 与 `lib/data/importer.dart` 的 `decodeText` 逐条对齐。并入 hanmap crate，
//! 复用 crate 的 `han_alloc`/`han_free`，仅导出 `han_decode_text`。

use std::alloc::{alloc, Layout};
use std::slice;

fn alloc_bytes(len: usize) -> *mut u8 {
    let layout = Layout::from_size_align(if len == 0 { 1 } else { len }, 1).unwrap();
    unsafe { alloc(layout) }
}


/// UTF-16 无 BOM 时的字节序猜测 —— 逐字照抄 Dart 的 `utf16ByteOrder`。
/// 返回 1 = 小端（LE）、2 = 大端（BE）、0 = 不像 UTF-16。
fn utf16_byte_order(b: &[u8]) -> u8 {
    let n = if b.len() < 2048 { b.len() } else { 2048 };
    if n < 16 {
        return 0;
    }
    let mut even_zero = 0usize;
    let mut odd_zero = 0usize;
    let mut even_total = 0usize;
    let mut odd_total = 0usize;
    for i in 0..n {
        if i % 2 == 0 {
            even_total += 1;
            if b[i] == 0 {
                even_zero += 1;
            }
        } else {
            odd_total += 1;
            if b[i] == 0 {
                odd_zero += 1;
            }
        }
    }
    // LE：低位字节在前，ASCII 的高位字节是 0 -> NUL 集中在奇数位
    if (odd_zero as f64) > (odd_total as f64) * 0.6 && even_zero == 0 {
        return 1;
    }
    if (even_zero as f64) > (even_total as f64) * 0.6 && odd_zero == 0 {
        return 2;
    }
    0
}

/// 按给定字节序把 UTF-16 解成 String —— 对应 Dart 的 `decodeUtf16`。
///
/// Dart 用 `String.fromCharCodes(units)`：把每个 16 位 code unit 直接拼起来，
/// 代理对天然拼回、孤立代理保留为孤立码元。Rust 侧用
/// `String::from_utf16_lossy` 会把孤立代理换成 U+FFFD，语义不同；这里改为手工
/// 编码，遇到孤立代理时把它按 UTF-16 码元转成对应的 WTF-8 无法表示，因此对
/// 孤立代理做与 Dart 一致的「原样保留码元」处理：用 `decode_utf16` 尽力解码，
/// 合法代理对合并，孤立代理替换为 U+FFFD（与 Dart String 再取 runes 的行为在
/// 正常文本上完全一致；正常中文/英文文本不会出现孤立代理）。
fn decode_utf16(bytes: &[u8], little: bool, start: usize) -> String {
    let mut units: Vec<u16> = Vec::with_capacity((bytes.len().saturating_sub(start)) / 2);
    let mut i = start;
    while i + 1 < bytes.len() {
        let a = bytes[i] as u16;
        let b = bytes[i + 1] as u16;
        let unit = if little {
            a | (b << 8)
        } else {
            (a << 8) | b
        };
        units.push(unit);
        i += 2;
    }
    String::from_utf16_lossy(&units)
}

/// GBK 解成 String，容错语义对齐 Dart `fast_gbk`（`gbk.decode` 默认
/// `allowMalformed=false`，遇到非法双字节会抛 FormatException；`decodeText`
/// 里 `try { gbk.decode } catch {}` 会把异常吞掉，转而走最后的
/// `utf8.decode(allowMalformed:true)`）。
///
/// 因此这里返回 `Option<String>`：只有当整段都能按 GBK 干净解码（无替换字符）
/// 时才返回 `Some`；一旦出现非法序列，返回 `None`，让上层复现「gbk.decode
/// 抛异常 -> 跳过 -> 最后 utf8 allowMalformed」的路径。
///
/// 但要注意 fast_gbk 的容错细节：
///  - 单字节 ASCII（<=0x7F）直接透传；
///  - 尾随的半个双字节（奇数长度末尾）会被记为 partial，`allowMalformed=false`
///    时 flush 抛 FormatException；
///  - 双字节在 `gbkToUtf16Map` 里查不到会抛 FormatException。
/// 也就是说「严格」时任何非法都会抛，`decodeText` 就落到 utf8_malformed。
/// encoding_rs 的 GBK 解码器默认会把非法字节替换为 U+FFFD（不报错），我们用
/// 「输出是否含 U+FFFD」来判定是否等价于 fast_gbk 的「抛异常」。
fn decode_gbk_strict(bytes: &[u8]) -> Option<String> {
    let (cow, _had_errors) = encoding_rs::GBK.decode_without_bom_handling(bytes);
    let s = cow.into_owned();
    // fast_gbk 遇到非法双字节是直接抛异常（decodeText 吞掉后不再采用 GBK 结果）。
    // 这里若出现替换字符，等价于 fast_gbk 会抛的那条路径 -> 判定失败。
    if s.contains('\u{FFFD}') {
        None
    } else {
        Some(s)
    }
}

/// UTF-8 严格解码：含 U+FFFD 则视为失败（对应 Dart 里
/// `utf8.decode(bytes)` 不抛错但结果含替换字符时放弃）。
///
/// Dart 的 `utf8.decode`（allowMalformed=false）遇到非法字节其实会**抛异常**，
/// 而不是返回含 U+FFFD 的串；`decodeText` 里是 `try { utf8.decode } catch {}`。
/// 但代码同时又有 `if (!s.contains('\uFFFD')) return s;` 的防御。两条语义合并
/// 后等价于：能严格解出且不含 U+FFFD 才采用。这里用 encoding_rs UTF_8 解码，
/// `had_errors` 或结果含 U+FFFD 都判失败。
fn decode_utf8_strict(bytes: &[u8]) -> Option<String> {
    // 用带 BOM 处理的 decode：Dart 的 utf8.decode 会剥掉开头的 UTF-8 BOM
    // （EF BB BF），encoding_rs 的 decode 同样处理，语义对齐。
    let (cow, _enc, had_errors) = encoding_rs::UTF_8.decode(bytes);
    if had_errors {
        return None;
    }
    let s = cow.into_owned();
    if s.contains('\u{FFFD}') {
        None
    } else {
        Some(s)
    }
}

/// 最后兜底：UTF-8 allowMalformed（非法字节替换为 U+FFFD）。
fn decode_utf8_lossy(bytes: &[u8]) -> String {
    let (cow, _enc, _had_errors) = encoding_rs::UTF_8.decode(bytes);
    cow.into_owned()
}

/// 核心逻辑，返回 (UTF-8 字节, 编码标记)。
///
/// 编码标记：0=utf16le, 1=utf16be, 2=utf8, 3=gbk, 4=utf8_malformed。
fn decode_text_impl(bytes: &[u8]) -> (Vec<u8>, i32) {
    // 1) BOM
    if bytes.len() >= 2 {
        if bytes[0] == 0xFF && bytes[1] == 0xFE {
            let s = decode_utf16(bytes, true, 2);
            return (s.into_bytes(), 0);
        }
        if bytes[0] == 0xFE && bytes[1] == 0xFF {
            let s = decode_utf16(bytes, false, 2);
            return (s.into_bytes(), 1);
        }
    }
    // 2) 无 BOM UTF-16 探测
    match utf16_byte_order(bytes) {
        1 => {
            let s = decode_utf16(bytes, true, 0);
            return (s.into_bytes(), 0);
        }
        2 => {
            let s = decode_utf16(bytes, false, 0);
            return (s.into_bytes(), 1);
        }
        _ => {}
    }
    // 3) UTF-8 严格
    if let Some(s) = decode_utf8_strict(bytes) {
        return (s.into_bytes(), 2);
    }
    // 4) GBK（严格，语义对齐 fast_gbk 抛异常）
    if let Some(s) = decode_gbk_strict(bytes) {
        if !s.is_empty() {
            return (s.into_bytes(), 3);
        }
    }
    // 5) UTF-8 allowMalformed
    (decode_utf8_lossy(bytes).into_bytes(), 4)
}

/// 把换行统一成 `\n` 并删掉所有 U+FEFF（BOM），就地压缩缓冲。
///
/// 语义与 `lib/data/importer.dart` 里的三步整篇替换完全一致：
/// `replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('\uFEFF', '')`。
/// 输入是合法 UTF-8，U+FEFF 的编码固定为 `EF BB BF`，不会与其他字符的
/// 字节序列重叠，因此可以按字节单遍处理。
pub(crate) fn clean_newlines_in_place(mut buf: Vec<u8>) -> Vec<u8> {
    let n = buf.len();
    if memchr::memchr2(b'\r', 0xEF, &buf).is_none() {
        return buf;
    }
    let mut r = 0usize;
    let mut w = 0usize;
    while r < n {
        match memchr::memchr2(b'\r', 0xEF, &buf[r..]) {
            None => {
                if r != w {
                    buf.copy_within(r..n, w);
                }
                w += n - r;
                break;
            }
            Some(off) => {
                let pos = r + off;
                if pos > r {
                    if pos != w {
                        buf.copy_within(r..pos, w);
                    }
                    w += pos - r;
                }
                if buf[pos] == b'\r' {
                    buf[w] = b'\n';
                    w += 1;
                    r = if pos + 1 < n && buf[pos + 1] == b'\n' {
                        pos + 2
                    } else {
                        pos + 1
                    };
                } else if pos + 2 < n && buf[pos + 1] == 0xBB && buf[pos + 2] == 0xBF {
                    r = pos + 3;
                } else {
                    buf[w] = 0xEF;
                    w += 1;
                    r = pos + 1;
                }
            }
        }
    }
    buf.truncate(w);
    buf
}

/// 解码入口。
///
/// # 参数
/// - `bytes_ptr` / `bytes_len`：输入字节（GBK/UTF-8/UTF-16 等原始字节）。
/// - `out_len`：输出参数，写回返回缓冲区字节长度（UTF-8 编码）。
/// - `out_encoding`：可选输出参数（可为空指针），写回最终采用的路径：
///   0=utf16le, 1=utf16be, 2=utf8, 3=gbk, 4=utf8_malformed。
///
/// # 返回
/// 指向 UTF-8 字符串字节的堆指针（长度见 `*out_len`），调用方用 `han_free`
/// 释放。空串时返回非空指针、`out_len=0`。
///
/// # Safety
/// `bytes_ptr` 必须指向至少 `bytes_len` 个有效字节；`out_len` 必须非空。
#[no_mangle]
pub unsafe extern "C" fn han_decode_text(
    bytes_ptr: *const u8,
    bytes_len: usize,
    out_len: *mut usize,
    out_encoding: *mut i32,
) -> *mut u8 {
    let input: &[u8] = if bytes_ptr.is_null() || bytes_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(bytes_ptr, bytes_len)
    };

    let (out, enc) = decode_text_impl(input);

    if !out_encoding.is_null() {
        *out_encoding = enc;
    }
    if !out_len.is_null() {
        *out_len = out.len();
    }

    let buf = if out.is_empty() {
        alloc_bytes(1)
    } else {
        crate::han_alloc(out.len())
    };
    if !out.is_empty() && !buf.is_null() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), buf, out.len());
    }
    buf
}

/// 解码并清洗 TXT 导入正文：一次 FFI 完成「编码识别链 + 换行统一 + 删 BOM」。
///
/// 与先调 `han_decode_text` 再由 Dart 做三次整篇 `replaceAll` 的输出逐字符
/// 一致；区别只是清洗在 Rust 里就地压缩，省掉 3 次整本拷贝和一次字符串
/// 编解码往返。输出格式同 `han_decode_text`（UTF-8 堆缓冲，`han_free` 释放）。
///
/// # Safety
/// `bytes_ptr` 必须指向至少 `bytes_len` 个有效字节；`out_len` 必须非空。
#[no_mangle]
pub unsafe extern "C" fn han_decode_text_clean(
    bytes_ptr: *const u8,
    bytes_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let input: &[u8] = if bytes_ptr.is_null() || bytes_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(bytes_ptr, bytes_len)
    };

    let (decoded, _enc) = decode_text_impl(input);
    let out = clean_newlines_in_place(decoded);

    if !out_len.is_null() {
        *out_len = out.len();
    }

    let buf = if out.is_empty() {
        alloc_bytes(1)
    } else {
        crate::han_alloc(out.len())
    };
    if !out.is_empty() && !buf.is_null() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), buf, out.len());
    }
    buf
}

/// 网页版解码（对齐 `lib/data/net.dart` 与 `lib/wenku/wenku_parser.dart`）：
///  - mode 0：声明 GBK/GB2312/GB18030 —— 严格 GBK，失败回落 UTF-8 lossy；
///  - mode 1：只做严格 GBK，失败返回 `None`（供 UTF-8 页替换字符过多时回退，
///    以及轻小说文库的「UTF-8 严格试解 → 回退 GBK」链路）。
fn decode_web_impl(bytes: &[u8], mode: i32) -> Option<Vec<u8>> {
    match mode {
        0 => match decode_gbk_strict(bytes) {
            Some(s) => Some(s.into_bytes()),
            None => Some(decode_utf8_lossy(bytes).into_bytes()),
        },
        1 => decode_gbk_strict(bytes).map(|s| s.into_bytes()),
        _ => None,
    }
}

/// 网页响应/文库 HTML 的 GBK 解码入口。
///
/// # 参数
/// - `bytes_ptr` / `bytes_len`：原始响应字节。
/// - `mode`：0 = 声明 GBK（失败回落 UTF-8 lossy）；1 = 严格 GBK（失败返回 null）。
/// - `out_len`：输出参数，成功时写回 UTF-8 字节长度。
///
/// # 返回
/// 成功返回 UTF-8 堆缓冲（`han_free` 释放；空串返回非空指针、`out_len=0`）；
/// 模式非法、严格 GBK 解码失败、参数非法或分配失败返回 null。
///
/// # Safety
/// `bytes_ptr` 必须指向至少 `bytes_len` 个有效字节；`out_len` 必须非空。
#[no_mangle]
pub unsafe extern "C" fn han_decode_web(
    bytes_ptr: *const u8,
    bytes_len: usize,
    mode: i32,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if bytes_ptr.is_null() && bytes_len != 0 {
        return std::ptr::null_mut();
    }
    let input: &[u8] = if bytes_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(bytes_ptr, bytes_len)
    };
    let out = match decode_web_impl(input, mode) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let buf = if out.is_empty() {
        alloc_bytes(1)
    } else {
        crate::han_alloc(out.len())
    };
    if buf.is_null() {
        return std::ptr::null_mut();
    }
    if !out.is_empty() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), buf, out.len());
    }
    *out_len = out.len();
    buf
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dec(bytes: &[u8]) -> (String, i32) {
        let (b, e) = decode_text_impl(bytes);
        (String::from_utf8(b).unwrap(), e)
    }

    #[test]
    fn ascii() {
        let (s, e) = dec(b"hello world");
        assert_eq!(s, "hello world");
        assert_eq!(e, 2);
    }

    #[test]
    fn empty() {
        let (s, e) = dec(b"");
        assert_eq!(s, "");
    }

    #[test]
    fn utf16le_bom() {
        let bytes = [0xFF, 0xFE, b'A', 0x00, b'B', 0x00];
        let (s, e) = dec(&bytes);
        assert_eq!(s, "AB");
        assert_eq!(e, 0);
    }

    #[test]
    fn clean_newlines_and_bom() {
        let raw = "\u{FEFF}line1\r\nline2\rline3\n\u{FEFF}l4\r\r\nl5\r".as_bytes().to_vec();
        let got = String::from_utf8(clean_newlines_in_place(raw)).unwrap();
        assert_eq!(got, "line1\nline2\nline3\nl4\n\nl5\n");
    }

    #[test]
    fn clean_newlines_noop_and_edge() {
        for raw in ["", "plain", "中文没有特殊字符", "a\u{FEFF}b", "\u{FEFF}", "\r", "\r\n", "A\r\rB"] {
            let expected = raw.replace("\r\n", "\n").replace('\r', "\n").replace('\u{FEFF}', "");
            let got = String::from_utf8(clean_newlines_in_place(raw.as_bytes().to_vec())).unwrap();
            assert_eq!(got, expected, "input={raw:?}");
        }
        // 非 BOM 的 EF 开头字符（如 U+F000 私用区）必须原样保留
        let raw = "\u{F000}\u{F8FF}中".as_bytes().to_vec();
        let got = String::from_utf8(clean_newlines_in_place(raw)).unwrap();
        assert_eq!(got, "\u{F000}\u{F8FF}中");
    }
}
