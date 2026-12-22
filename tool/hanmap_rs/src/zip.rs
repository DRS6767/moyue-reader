//! 纯 Rust ZIP 打包器（EPUB 用），导出 C ABI：
//! `han_zip_build(entries_ptr, entries_len, level, out_len) -> *mut u8`。
//!
//! 输入 entries 自定义二进制格式，按顺序逐条：
//! ```text
//!   name_len : u32le
//!   name     : [u8; name_len]
//!   data_len : u32le
//!   data     : [u8; data_len]
//!   compress : u8   (0 = stored 不压缩, 1 = deflate)
//! ```
//! 输出是一整个合法 zip 文件字节（local header + data + central dir + EOCD），
//! 支持 stored / deflate（miniz_oxide 纯 Rust 实现），CRC32 自实现（无 build
//! script、不链接系统库），可编 wasm32-unknown-unknown。
//!
//! EPUB 约定第一个条目 mimetype 内容 application/epub+zip 且 stored 不压缩，
//! 由调用方保证把它放在第一条且 compress=0。

use std::alloc::{alloc, Layout};
use std::slice;

// ---------------------------------------------------------------------------
// CRC32（IEEE，多项式 0xEDB88320），表驱动，自实现避免 crc32fast 的 build script。
// ---------------------------------------------------------------------------

const fn make_crc_table() -> [u32; 256] {
    let mut table = [0u32; 256];
    let mut i = 0usize;
    while i < 256 {
        let mut c = i as u32;
        let mut k = 0;
        while k < 8 {
            if c & 1 != 0 {
                c = 0xEDB8_8320 ^ (c >> 1);
            } else {
                c >>= 1;
            }
            k += 1;
        }
        table[i] = c;
        i += 1;
    }
    table
}

static CRC_TABLE: [u32; 256] = make_crc_table();

pub(crate) fn crc32(data: &[u8]) -> u32 {
    let mut c: u32 = 0xFFFF_FFFF;
    for &b in data {
        let idx = ((c ^ b as u32) & 0xFF) as usize;
        c = CRC_TABLE[idx] ^ (c >> 8);
    }
    c ^ 0xFFFF_FFFF
}

// ---------------------------------------------------------------------------
// 小端写入辅助
// ---------------------------------------------------------------------------

fn push_u16(v: &mut Vec<u8>, x: u16) {
    v.extend_from_slice(&x.to_le_bytes());
}
fn push_u32(v: &mut Vec<u8>, x: u32) {
    v.extend_from_slice(&x.to_le_bytes());
}

// ---------------------------------------------------------------------------
// 输入解析
// ---------------------------------------------------------------------------

struct Entry<'a> {
    name: &'a [u8],
    data: &'a [u8],
    compress: bool,
}

fn parse_entries(buf: &[u8]) -> Result<Vec<Entry<'_>>, ()> {
    let mut off = 0usize;
    let mut out: Vec<Entry> = Vec::new();
    while off < buf.len() {
        if off + 4 > buf.len() {
            return Err(());
        }
        let name_len = u32::from_le_bytes(buf[off..off + 4].try_into().unwrap()) as usize;
        off += 4;
        if off + name_len > buf.len() {
            return Err(());
        }
        let name = &buf[off..off + name_len];
        off += name_len;

        if off + 4 > buf.len() {
            return Err(());
        }
        let data_len = u32::from_le_bytes(buf[off..off + 4].try_into().unwrap()) as usize;
        off += 4;
        if off + data_len > buf.len() {
            return Err(());
        }
        let data = &buf[off..off + data_len];
        off += data_len;

        if off + 1 > buf.len() {
            return Err(());
        }
        let compress = buf[off] != 0;
        off += 1;

        out.push(Entry { name, data, compress });
    }
    Ok(out)
}

const METHOD_STORED: u16 = 0;
const METHOD_DEFLATE: u16 = 8;

/// deflate 压缩级别的默认值（miniz_oxide 1..=9）。实测 level=6 在 wasm 下
/// 73ms/779KB，比生产 Dart `archive` 的 BEST_SPEED(1) 的 133ms/808KB 既更快
/// 又更小，故默认取 6。调用方可传 1..=9 覆盖。单条目压缩后若反而更大仍回退 stored。
const DEFLATE_LEVEL_DEFAULT: u8 = 6;

fn clamp_level(level: i32) -> u8 {
    if level <= 0 {
        DEFLATE_LEVEL_DEFAULT
    } else if level > 9 {
        9
    } else {
        level as u8
    }
}

// 固定的 DOS 时间/日期（2020-01-01 00:00:00），保证输出可复现。
const DOS_TIME: u16 = 0;
const DOS_DATE: u16 = ((2020 - 1980) << 9) | (1 << 5) | 1;

struct CdRecord {
    name: Vec<u8>,
    method: u16,
    crc: u32,
    comp_size: u32,
    uncomp_size: u32,
    local_offset: u32,
    flags: u16,
}

fn build_zip(entries: &[Entry], level: u8) -> Vec<u8> {
    let mut out: Vec<u8> = Vec::new();
    let mut records: Vec<CdRecord> = Vec::with_capacity(entries.len());

    for e in entries {
        let crc = crc32(e.data);
        let uncomp_size = e.data.len() as u32;

        // 压缩（若压缩后反而更大则回退为 stored —— 与主流 zip 实现一致）。
        let (method, payload): (u16, Vec<u8>) = if e.compress {
            let comp = miniz_oxide::deflate::compress_to_vec(e.data, level);
            if comp.len() < e.data.len() {
                (METHOD_DEFLATE, comp)
            } else {
                (METHOD_STORED, e.data.to_vec())
            }
        } else {
            (METHOD_STORED, e.data.to_vec())
        };
        let comp_size = payload.len() as u32;

        // 文件名非 ASCII 时置 UTF-8 标志位（bit 11）。
        let flags: u16 = if e.name.iter().any(|&b| b >= 0x80) {
            0x0800
        } else {
            0x0000
        };

        let local_offset = out.len() as u32;

        // ---- local file header ----
        push_u32(&mut out, 0x0403_4b50); // signature
        push_u16(&mut out, 20); // version needed
        push_u16(&mut out, flags); // gp flag
        push_u16(&mut out, method); // compression method
        push_u16(&mut out, DOS_TIME); // mod time
        push_u16(&mut out, DOS_DATE); // mod date
        push_u32(&mut out, crc); // crc32
        push_u32(&mut out, comp_size); // compressed size
        push_u32(&mut out, uncomp_size); // uncompressed size
        push_u16(&mut out, e.name.len() as u16); // name len
        push_u16(&mut out, 0); // extra len
        out.extend_from_slice(e.name); // file name
        out.extend_from_slice(&payload); // data

        records.push(CdRecord {
            name: e.name.to_vec(),
            method,
            crc,
            comp_size,
            uncomp_size,
            local_offset,
            flags,
        });
    }

    // ---- central directory ----
    let cd_start = out.len() as u32;
    for r in &records {
        push_u32(&mut out, 0x0201_4b50); // signature
        push_u16(&mut out, 20); // version made by
        push_u16(&mut out, 20); // version needed
        push_u16(&mut out, r.flags); // gp flag
        push_u16(&mut out, r.method); // compression method
        push_u16(&mut out, DOS_TIME); // mod time
        push_u16(&mut out, DOS_DATE); // mod date
        push_u32(&mut out, r.crc); // crc32
        push_u32(&mut out, r.comp_size); // compressed size
        push_u32(&mut out, r.uncomp_size); // uncompressed size
        push_u16(&mut out, r.name.len() as u16); // name len
        push_u16(&mut out, 0); // extra len
        push_u16(&mut out, 0); // comment len
        push_u16(&mut out, 0); // disk number start
        push_u16(&mut out, 0); // internal attrs
        push_u32(&mut out, 0); // external attrs
        push_u32(&mut out, r.local_offset); // local header offset
        out.extend_from_slice(&r.name);
    }
    let cd_size = out.len() as u32 - cd_start;

    // ---- EOCD ----
    push_u32(&mut out, 0x0605_4b50); // signature
    push_u16(&mut out, 0); // this disk
    push_u16(&mut out, 0); // disk with cd
    push_u16(&mut out, records.len() as u16); // records on this disk
    push_u16(&mut out, records.len() as u16); // total records
    push_u32(&mut out, cd_size); // cd size
    push_u32(&mut out, cd_start); // cd offset
    push_u16(&mut out, 0); // comment len

    out
}

// ---------------------------------------------------------------------------
// 内存分配（对齐 1，长度严格等于字节数）。本 crate 已有 `han_alloc`/`han_free`，
// 这里只保留内部 alloc，避免重复导出符号。
// ---------------------------------------------------------------------------

fn alloc_bytes(len: usize) -> *mut u8 {
    let layout = Layout::from_size_align(if len == 0 { 1 } else { len }, 1).unwrap();
    unsafe { alloc(layout) }
}

/// 打包 zip。返回指向 zip 字节的堆指针，长度写入 `*out_len`（非空时）。
/// 失败（输入格式非法）返回空指针，`*out_len` 置 0。
/// `level` 为 deflate 级别（<=0 用默认、>9 截到 9）。
///
/// 宿主用本 crate 的 `han_free` 释放返回的指针（长度取 `*out_len`）。
///
/// # Safety
/// `entries_ptr` 必须指向至少 `entries_len` 个有效字节；`out_len` 可为空指针。
#[no_mangle]
pub unsafe extern "C" fn han_zip_build(
    entries_ptr: *const u8,
    entries_len: usize,
    level: i32,
    out_len: *mut usize,
) -> *mut u8 {
    let input: &[u8] = if entries_ptr.is_null() || entries_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(entries_ptr, entries_len)
    };

    let entries = match parse_entries(input) {
        Ok(v) => v,
        Err(_) => {
            if !out_len.is_null() {
                *out_len = 0;
            }
            return std::ptr::null_mut();
        }
    };

    let zip = build_zip(&entries, clamp_level(level));

    if !out_len.is_null() {
        *out_len = zip.len();
    }
    let buf = alloc_bytes(zip.len());
    if !zip.is_empty() && !buf.is_null() {
        std::ptr::copy_nonoverlapping(zip.as_ptr(), buf, zip.len());
    }
    buf
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crc_known() {
        // "123456789" 的 CRC32 = 0xCBF43926
        assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
    }

    #[test]
    fn empty_zip_has_eocd() {
        let v = build_zip(&[], 1);
        assert_eq!(v.len(), 22);
        assert_eq!(&v[0..4], &[0x50, 0x4b, 0x05, 0x06]);
    }
}
