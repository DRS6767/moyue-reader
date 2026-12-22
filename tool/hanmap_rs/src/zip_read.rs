//! ZIP 读取/解压（CBZ 漫画导入、EPUB 导入）Rust 实现。
//!
//! 导出 C ABI：`han_zip_extract(input_ptr, input_len, out_len) -> *mut u8`。
//!
//! 输入是一整个 ZIP 文件字节；输出自定义二进制（小端）：
//! ```text
//!   count : u32
//!   repeat count:
//!     name_len : u32
//!     name     : [u8; name_len]（UTF-8）
//!     data_len : u32
//!     data     : [u8; data_len]（已解压）
//! ```
//!
//! 支持的 ZIP 子集（覆盖正常 CBZ/EPUB）：
//!   - 中央目录（EOCD + central directory + local header）
//!   - stored(0) / deflate(8)，`miniz_oxide` 解压
//!   - 只输出普通文件，跳过目录项（名字以 `/` 结尾）
//! 不处理/保守回落 Dart `package:archive` 的情况：
//!   - 加密、ZIP64、多卷、非 UTF-8 文件名、未知压缩方式、损坏/越界、
//!     单文件或总计解压超过 256MB。
//! 这样导入行为与以前完全一致，只是正常压缩包不再走纯 Dart 解压循环。

use std::slice;

/// 单文件 / 总计解压上限；超过则返回 null 让 Dart 回落原实现。
const MAX_ENTRY_BYTES: usize = 256 * 1024 * 1024;
const MAX_TOTAL_BYTES: usize = 256 * 1024 * 1024;
const MAX_ENTRIES: usize = 20000;

#[inline]
fn rd_u16(b: &[u8], off: usize) -> Option<u16> {
    if off + 2 > b.len() {
        return None;
    }
    Some(u16::from_le_bytes([b[off], b[off + 1]]))
}

#[inline]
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

fn find_eocd(buf: &[u8]) -> Option<usize> {
    if buf.len() < 22 {
        return None;
    }
    let min = buf.len().saturating_sub(22 + 65535);
    let mut i = buf.len() - 22;
    loop {
        if rd_u32(buf, i) == Some(0x0605_4b50) {
            let comment_len = rd_u16(buf, i + 20)? as usize;
            if i + 22 + comment_len <= buf.len() {
                return Some(i);
            }
        }
        if i == min {
            break;
        }
        i -= 1;
    }
    None
}

fn extract_impl(input: &[u8]) -> Option<Vec<u8>> {
    if input.len() < 22 {
        return None;
    }
    let eocd = find_eocd(input)?;
    let disk = rd_u16(input, eocd + 4)?;
    let cd_disk = rd_u16(input, eocd + 6)?;
    let entries_disk = rd_u16(input, eocd + 8)?;
    let total_entries = rd_u16(input, eocd + 10)? as usize;
    let cd_size = rd_u32(input, eocd + 12)? as usize;
    let cd_offset = rd_u32(input, eocd + 16)? as usize;
    // 多卷 / ZIP64 / 不合法：交给 Dart。
    if disk != 0 || cd_disk != 0 || entries_disk as usize != total_entries {
        return None;
    }
    if total_entries == 0xffff || cd_size == usize::MAX || cd_offset == 0xffff_ffff {
        return None;
    }
    if total_entries > MAX_ENTRIES {
        return None;
    }
    if cd_offset.checked_add(cd_size)? > input.len() {
        return None;
    }

    let mut out = Vec::new();
    out.extend_from_slice(&0u32.to_le_bytes()); // 占位 count
    let mut count: u32 = 0;
    let mut total_out: usize = 0;
    let mut p = cd_offset;
    for _ in 0..total_entries {
        if rd_u32(input, p)? != 0x0201_4b50 {
            return None;
        }
        let flags = rd_u16(input, p + 8)?;
        let method = rd_u16(input, p + 10)?;
        let comp_size = rd_u32(input, p + 20)? as usize;
        let uncomp_size = rd_u32(input, p + 24)? as usize;
        let name_len = rd_u16(input, p + 28)? as usize;
        let extra_len = rd_u16(input, p + 30)? as usize;
        let comment_len = rd_u16(input, p + 32)? as usize;
        let local_off = rd_u32(input, p + 42)? as usize;

        let name_start = p + 46;
        let name_end = name_start.checked_add(name_len)?;
        if name_end + extra_len + comment_len > input.len() {
            return None;
        }
        let name_bytes = &input[name_start..name_end];
        // 加密 / 非 UTF-8 名称 / 非普通文件：保守回落。
        if (flags & 1) != 0 {
            return None;
        }
        let name = std::str::from_utf8(name_bytes).ok()?;
        p = name_end + extra_len + comment_len;

        // 目录项跳过（与 archive 的 isFile 口径一致）。
        if name.ends_with('/') {
            continue;
        }
        if flags & 8 != 0 {
            // data descriptor 本身没问题，中央目录已有大小；继续走本地头。
        }
        if local_off.checked_add(30)? > input.len() {
            return None;
        }
        if rd_u32(input, local_off)? != 0x0403_4b50 {
            return None;
        }
        let l_name_len = rd_u16(input, local_off + 26)? as usize;
        let l_extra_len = rd_u16(input, local_off + 28)? as usize;
        let data_start = local_off
            .checked_add(30)?
            .checked_add(l_name_len)?
            .checked_add(l_extra_len)?;
        let data_end = data_start.checked_add(comp_size)?;
        if data_end > input.len() {
            return None;
        }
        if uncomp_size > MAX_ENTRY_BYTES {
            return None;
        }
        let comp = &input[data_start..data_end];
        let data: Vec<u8> = match method {
            0 => {
                if comp_size != uncomp_size {
                    return None;
                }
                comp.to_vec()
            }
            8 => {
                let limit = if uncomp_size == 0 { 1 } else { uncomp_size };
                let v = miniz_oxide::inflate::decompress_to_vec_with_limit(comp, limit).ok()?;
                if v.len() != uncomp_size {
                    return None;
                }
                v
            }
            _ => return None,
        };
        total_out = total_out.checked_add(data.len())?;
        if total_out > MAX_TOTAL_BYTES {
            return None;
        }
        if out.len().checked_add(8 + name_bytes.len() + data.len())? > MAX_TOTAL_BYTES + 1024 * 1024 {
            return None;
        }
        out.extend_from_slice(&(name_bytes.len() as u32).to_le_bytes());
        out.extend_from_slice(name_bytes);
        out.extend_from_slice(&(data.len() as u32).to_le_bytes());
        out.extend_from_slice(&data);
        count += 1;
    }
    out[0..4].copy_from_slice(&count.to_le_bytes());
    Some(out)
}

/// ZIP 解压为自定义条目包；失败返回 null（调用方回落 `package:archive`）。
///
/// # Safety
/// `input_ptr`/`input_len` 描述一段可读内存；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_zip_extract(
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
    let out = match extract_impl(input) {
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
    fn empty_and_garbage_rejected() {
        assert!(extract_impl(&[]).is_none());
        assert!(extract_impl(b"not a zip").is_none());
        assert!(extract_impl(&[0u8; 64]).is_none());
    }
}