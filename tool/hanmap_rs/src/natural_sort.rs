//! 文件名自然排序（`importer.dart::_naturalCompare` 的批量版本）。
//!
//! 导出 C ABI：`han_natural_sort(input_ptr, input_len, out_len) -> *mut u8`。
//! 输入（小端）：
//!   count : u32
//!   repeat count: len : u32 + utf8 bytes
//! 输出（小端）：
//!   count : u32
//!   repeat count: 排好序的原始下标 u32（升序比较器，规则与 Dart 版逐行一致）
//!
//! 用 UTF-16 码元而不是 Rust 字符/字节比较，与 Dart `String.codeUnitAt`
//! 完全同口径（含 emoji 代理对、非 BMP 字符）；数字段按数值比较并忽略
//! 前导 0，ASCII 字母大小写不敏感，其余码元按 UTF-16 码元序。

use std::cmp::Ordering;
use std::slice;

const MAX_NAMES: usize = 200000;

fn rd_u32(b: &[u8], off: usize) -> Option<u32> {
    if off + 4 > b.len() {
        return None;
    }
    Some(u32::from_le_bytes([
        b[off],
        b[off + 1],
        b[off + 2],
        b[off + 3],
    ]))
}

#[inline]
fn is_ascii_digit(c: u16) -> bool {
    (0x30..=0x39).contains(&c)
}

#[inline]
fn ascii_lower(c: u16) -> u16 {
    if (0x41..=0x5a).contains(&c) {
        c + 0x20
    } else {
        c
    }
}

fn natural_cmp(a: &[u16], b: &[u16]) -> Ordering {
    let mut i = 0usize;
    let mut j = 0usize;
    while i < a.len() && j < b.len() {
        let ca = a[i];
        let cb = b[j];
        if is_ascii_digit(ca) && is_ascii_digit(cb) {
            let sa = i;
            while i < a.len() && is_ascii_digit(a[i]) {
                i += 1;
            }
            let sb = j;
            while j < b.len() && is_ascii_digit(b[j]) {
                j += 1;
            }
            let mut ai = sa;
            let mut bj = sb;
            while ai < i - 1 && a[ai] == 0x30 {
                ai += 1;
            }
            while bj < j - 1 && b[bj] == 0x30 {
                bj += 1;
            }
            let la = i - ai;
            let lb = j - bj;
            if la != lb {
                return la.cmp(&lb);
            }
            for k in 0..la {
                let c = a[ai + k].cmp(&b[bj + k]);
                if c != Ordering::Equal {
                    return c;
                }
            }
            continue;
        }
        let la = ascii_lower(ca);
        let lb = ascii_lower(cb);
        if la != lb {
            return la.cmp(&lb);
        }
        i += 1;
        j += 1;
    }
    let rest = (a.len() - i).cmp(&(b.len() - j));
    if rest != Ordering::Equal {
        return rest;
    }
    a.cmp(b)
}

fn sort_impl(input: &[u8]) -> Option<Vec<u8>> {
    let count = rd_u32(input, 0)? as usize;
    if count > MAX_NAMES {
        return None;
    }
    let mut off = 4usize;
    let mut names: Vec<Vec<u16>> = Vec::with_capacity(count);
    for _ in 0..count {
        let n = rd_u32(input, off)? as usize;
        off += 4;
        if off.checked_add(n)? > input.len() {
            return None;
        }
        let s = std::str::from_utf8(&input[off..off + n]).ok()?;
        names.push(s.encode_utf16().collect());
        off += n;
    }
    if off != input.len() {
        return None;
    }
    let mut order: Vec<u32> = (0..count as u32).collect();
    order.sort_by(|&x, &y| natural_cmp(&names[x as usize], &names[y as usize]));
    let mut out = Vec::with_capacity(4 + count * 4);
    out.extend_from_slice(&(count as u32).to_le_bytes());
    for idx in order {
        out.extend_from_slice(&idx.to_le_bytes());
    }
    Some(out)
}

/// 批量自然排序；非法输入返回 null（调用方回落 Dart `_naturalCompare`）。
///
/// # Safety
/// `input_ptr`/`input_len` 描述可读内存；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_natural_sort(
    input_ptr: *const u8,
    input_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    if input_ptr.is_null() && input_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if input_len == 0 {
        &[][..]
    } else {
        slice::from_raw_parts(input_ptr, input_len)
    };
    let out = match sort_impl(input) {
        Some(v) if !v.is_empty() => v,
        _ => return std::ptr::null_mut(),
    };
    let ptr = crate::han_alloc(out.len());
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
    *out_len = out.len();
    ptr
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn natural_order_digits_leading_zero_case() {
        let names = ["p10.jpg", "p2.jpg", "p02.jpg", "p1.jpg", "A.txt", "a.txt", "第10话", "第2话"];
        let mut input = Vec::new();
        input.extend_from_slice(&(names.len() as u32).to_le_bytes());
        for n in names {
            input.extend_from_slice(&(n.len() as u32).to_le_bytes());
            input.extend_from_slice(n.as_bytes());
        }
        let out = sort_impl(&input).unwrap();
        assert_eq!(rd_u32(&out, 0).unwrap() as usize, names.len());
        let idx: Vec<usize> = (0..names.len())
            .map(|i| rd_u32(&out, 4 + i * 4).unwrap() as usize)
            .collect();
        let sorted: Vec<&str> = idx.iter().map(|&i| names[i]).collect();
        assert_eq!(
            sorted,
            vec!["A.txt", "a.txt", "p1.jpg", "p02.jpg", "p2.jpg", "p10.jpg", "第2话", "第10话"]
        );
    }

    #[test]
    fn rejects_bad_input() {
        assert!(sort_impl(&[]).is_none());
        assert!(sort_impl(&[1, 0, 0, 0, 5, 0, 0, 0]).is_none());
    }
}