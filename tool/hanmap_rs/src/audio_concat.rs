//! 听书章节音频拼接（MP3 / WAV）的 Rust 内核。
//!
//! 与 Dart `AudioConcat` / `ChapterAudioBuilder.build` 逐字节等价：
//!   * MP3：逐段跳过 ID3v2，扫描合法 MPEG Layer III 帧，跳过 Xing/Info/VBRI/LAME
//!     元数据帧，按静音帧比例（帧体 0x00 >= 92%）裁句首/句尾，只拷贝保留下来的帧；
//!     段与首段采样率 / MPEG 版本不一致则记录到 mismatched 并跳过该段。
//!   * WAV：解析 RIFF 头与 fmt/data 块，校验采样率/声道/位深一致；按 16 位阈值 200
//!     静音裁剪保留句首 24ms / 句尾 72ms（两侧最多各剪 40%），重算 44 字节 WAV 头后拼 PCM。
//!
//! 输入协议（小端，打包多段）：
//!   `u32 seg_count`，随后每段 `u32 seg_id, u32 byte_len`，再依次是各段原始字节。
//!
//! 输出协议（小端）：
//!   `u32 magic(0x41434E31)`, `u32 sample_rate`, `u32 mpeg1`, `u32 total_ms`,
//!   `u32 span_count`, `u32 mismatched_count`,
//!   span × (`u32 segment, u32 start_ms, u32 duration_ms`),
//!   mismatched × `u32 segment`，最后是可直接写盘的音频字节。
//!
//! 任一输入损坏 / 参数不一致（Dart 会抛 AudioConcatException 的情形）返回 null，
//! 由 Dart 走原实现抛同样的错误；空输入 / 非法长度同样返回 null。

use std::slice;

const MAGIC: u32 = 0x4143_4E31;

const BR_V1: [u32; 16] = [
    0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0,
];
const BR_V2: [u32; 16] = [
    0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0,
];
const SR_V1: [u32; 4] = [44100, 48000, 32000, 0];
const SR_V2: [u32; 4] = [22050, 24000, 16000, 0];
const SR_V25: [u32; 4] = [11025, 12000, 8000, 0];

struct Segment<'a> {
    id: u32,
    data: &'a [u8],
}

fn read_u32(data: &[u8], off: &mut usize) -> Option<u32> {
    if *off + 4 > data.len() {
        return None;
    }
    let v = u32::from_le_bytes([
        data[*off],
        data[*off + 1],
        data[*off + 2],
        data[*off + 3],
    ]);
    *off += 4;
    Some(v)
}

fn parse_input(data: &[u8]) -> Option<Vec<Segment<'_>>> {
    if data.len() < 4 {
        return None;
    }
    let mut off = 0usize;
    let n = read_u32(data, &mut off)? as usize;
    if n == 0 || n > 100_000 {
        return None;
    }
    let mut descs = Vec::with_capacity(n);
    for _ in 0..n {
        let id = read_u32(data, &mut off)?;
        let len = read_u32(data, &mut off)? as usize;
        descs.push((id, len));
    }
    let mut segs = Vec::with_capacity(n);
    for (id, len) in descs {
        if off.checked_add(len)? > data.len() {
            return None;
        }
        segs.push(Segment {
            id,
            data: &data[off..off + len],
        });
        off += len;
    }
    if off != data.len() {
        return None;
    }
    Some(segs)
}

#[derive(Clone, Copy)]
struct Mp3Frame {
    offset: usize,
    length: usize,
    sample_rate: u32,
    samples: u32,
    mpeg1: bool,
    is_metadata: bool,
}

fn skip_id3(b: &[u8]) -> usize {
    if b.len() < 10 {
        return 0;
    }
    if b[0] != b'I' || b[1] != b'D' || b[2] != b'3' {
        return 0;
    }
    let size = (((b[6] & 0x7F) as usize) << 21)
        | (((b[7] & 0x7F) as usize) << 14)
        | (((b[8] & 0x7F) as usize) << 7)
        | ((b[9] & 0x7F) as usize);
    let footer = if (b[5] & 0x10) != 0 { 10 } else { 0 };
    let end = 10usize.saturating_add(size).saturating_add(footer);
    if end > b.len() {
        b.len()
    } else {
        end
    }
}

fn is_metadata_frame(b: &[u8], offset: usize, length: usize) -> bool {
    let end = offset + length.min(64);
    let mut i = offset + 4;
    while i + 4 <= end {
        let c0 = b[i];
        let c1 = b[i + 1];
        let c2 = b[i + 2];
        let c3 = b[i + 3];
        if (c0 == 0x58 && c1 == 0x69 && c2 == 0x6E && c3 == 0x67) // Xing
            || (c0 == 0x49 && c1 == 0x6E && c2 == 0x66 && c3 == 0x6F) // Info
            || (c0 == 0x56 && c1 == 0x42 && c2 == 0x52 && c3 == 0x49) // VBRI
            || (c0 == 0x4C && c1 == 0x41 && c2 == 0x4D && c3 == 0x45)
        // LAME
        {
            return true;
        }
        i += 1;
    }
    false
}

fn parse_mp3_frame(b: &[u8], offset: usize) -> Option<Mp3Frame> {
    if offset + 4 > b.len() {
        return None;
    }
    if b[offset] != 0xFF || (b[offset + 1] & 0xE0) != 0xE0 {
        return None;
    }
    let version = (b[offset + 1] >> 3) & 0x03;
    if version == 1 {
        return None;
    }
    let layer = (b[offset + 1] >> 1) & 0x03;
    if layer != 1 {
        return None;
    }
    let br_index = ((b[offset + 2] >> 4) & 0x0F) as usize;
    let sr_index = ((b[offset + 2] >> 2) & 0x03) as usize;
    let padding = ((b[offset + 2] >> 1) & 0x01) as usize;
    let mpeg1 = version == 3;
    let sr = match version {
        0 => SR_V25[sr_index],
        2 => SR_V2[sr_index],
        _ => SR_V1[sr_index],
    };
    let br_kbps = if mpeg1 {
        BR_V1[br_index]
    } else {
        BR_V2[br_index]
    };
    if sr == 0 || br_kbps == 0 {
        return None;
    }
    let length = ((if mpeg1 { 144u64 } else { 72u64 }) * (br_kbps as u64) * 1000
        / (sr as u64)) as usize
        + padding;
    if length < 24 || offset + length > b.len() {
        return None;
    }
    let samples = if mpeg1 { 1152 } else { 576 };
    let is_metadata = is_metadata_frame(b, offset, length);
    Some(Mp3Frame {
        offset,
        length,
        sample_rate: sr,
        samples,
        mpeg1,
        is_metadata,
    })
}

fn mp3_frames(b: &[u8]) -> Vec<Mp3Frame> {
    let mut out = Vec::new();
    let mut i = skip_id3(b);
    while i + 4 <= b.len() {
        match parse_mp3_frame(b, i) {
            None => i += 1,
            Some(f) => {
                if !f.is_metadata {
                    out.push(f);
                }
                i = f.offset + f.length;
            }
        }
    }
    out
}

fn is_silent_mp3_frame(b: &[u8], f: &Mp3Frame) -> bool {
    let start = f.offset + 4;
    let end = f.offset + f.length;
    if end.saturating_sub(start) < 16 {
        return false;
    }
    let mut zeros = 0usize;
    for &x in &b[start..end] {
        if x == 0 {
            zeros += 1;
        }
    }
    (zeros as f64) / ((end - start) as f64) >= 0.92
}

fn trim_mp3_silence(b: &[u8], frames: &[Mp3Frame]) -> (usize, usize) {
    let n = frames.len();
    if n < 6 {
        return (0, n);
    }
    let silent: Vec<bool> = frames.iter().map(|f| is_silent_mp3_frame(b, f)).collect();
    let mut lead = 0usize;
    while lead < n && silent[lead] {
        lead += 1;
    }
    let mut tail = n;
    while tail > 0 && silent[tail - 1] {
        tail -= 1;
    }
    if lead >= n || tail == 0 {
        return (0, n);
    }
    let lead_run = lead;
    let tail_run = n - tail;
    let mut start = if lead_run >= 2 { lead - 1 } else { 0 };
    let mut end = if tail_run >= 2 { tail + 3 } else { n };
    let cap = n * 4 / 10;
    if start > cap {
        start = cap;
    }
    if end < n - cap {
        end = n - cap;
    }
    if end > n {
        end = n;
    }
    if end <= start {
        return (0, n);
    }
    (start, end)
}

struct Header {
    sample_rate: u32,
    mpeg1: u32,
    total_ms: u32,
    spans: Vec<(u32, u32, u32)>,
    mismatched: Vec<u32>,
    audio: Vec<u8>,
}

fn pack_output(h: Header) -> Option<Vec<u8>> {
    let span_bytes = h.spans.len().checked_mul(12)?;
    let mis_bytes = h.mismatched.len().checked_mul(4)?;
    let head_len = 24usize.checked_add(span_bytes)?.checked_add(mis_bytes)?;
    let total_len = head_len.checked_add(h.audio.len())?;
    if total_len > u32::MAX as usize || h.audio.len() > u32::MAX as usize {
        return None;
    }
    let mut out = Vec::with_capacity(total_len);
    out.extend_from_slice(&MAGIC.to_le_bytes());
    out.extend_from_slice(&h.sample_rate.to_le_bytes());
    out.extend_from_slice(&h.mpeg1.to_le_bytes());
    out.extend_from_slice(&h.total_ms.to_le_bytes());
    out.extend_from_slice(&(h.spans.len() as u32).to_le_bytes());
    out.extend_from_slice(&(h.mismatched.len() as u32).to_le_bytes());
    for (seg, start, dur) in &h.spans {
        out.extend_from_slice(&seg.to_le_bytes());
        out.extend_from_slice(&start.to_le_bytes());
        out.extend_from_slice(&dur.to_le_bytes());
    }
    for seg in &h.mismatched {
        out.extend_from_slice(&seg.to_le_bytes());
    }
    out.extend_from_slice(&h.audio);
    Some(out)
}

fn concat_mp3_impl(data: &[u8]) -> Option<Vec<u8>> {
    let segs = parse_input(data)?;
    let first_frames = mp3_frames(segs[0].data);
    if first_frames.is_empty() {
        return None;
    }
    let sample_rate = first_frames[0].sample_rate;
    let mpeg1 = first_frames[0].mpeg1;

    let mut spans: Vec<(u32, u32, u32)> = Vec::new();
    let mut mismatched: Vec<u32> = Vec::new();
    let mut audio: Vec<u8> = Vec::new();
    let mut acc_ms: f64 = 0.0;

    for seg in &segs {
        let frames = if std::ptr::eq(seg.data.as_ptr(), segs[0].data.as_ptr()) {
            first_frames.clone()
        } else {
            mp3_frames(seg.data)
        };
        if frames.is_empty() {
            return None;
        }
        if frames[0].sample_rate != sample_rate || frames[0].mpeg1 != mpeg1 {
            mismatched.push(seg.id);
            continue;
        }
        let start_ms = acc_ms.round();
        let (from, to) = trim_mp3_silence(seg.data, &frames);
        for f in &frames[from..to] {
            audio.extend_from_slice(&seg.data[f.offset..f.offset + f.length]);
            acc_ms += (f.samples as f64) * 1000.0 / (f.sample_rate as f64);
        }
        let span_start = start_ms as u32;
        let span_dur = (acc_ms.round() - start_ms) as u32;
        spans.push((seg.id, span_start, span_dur));
    }
    let total_ms = acc_ms.round();
    if total_ms < 0.0 || total_ms > u32::MAX as f64 {
        return None;
    }
    pack_output(Header {
        sample_rate,
        mpeg1: u32::from(mpeg1),
        total_ms: total_ms as u32,
        spans,
        mismatched,
        audio,
    })
}

#[derive(Clone, Copy)]
struct WavInfo {
    format_tag: u16,
    channels: u16,
    sample_rate: u32,
    bits_per_sample: u16,
    data_offset: usize,
    data_length: usize,
}

impl WavInfo {
    fn bytes_per_sample(self) -> usize {
        (self.bits_per_sample as usize) / 8
    }
    fn bytes_per_second(self) -> u64 {
        (self.sample_rate as u64)
            * (self.channels as u64)
            * ((self.bits_per_sample as u64) / 8)
    }
    fn same_format(self, o: WavInfo) -> bool {
        self.format_tag == o.format_tag
            && self.channels == o.channels
            && self.sample_rate == o.sample_rate
            && self.bits_per_sample == o.bits_per_sample
    }
}

fn parse_wav(b: &[u8]) -> Option<WavInfo> {
    if b.len() < 44 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return None;
    }
    let mut i = 12usize;
    let mut fmt_tag: Option<u16> = None;
    let mut channels: Option<u16> = None;
    let mut sample_rate: Option<u32> = None;
    let mut bits: Option<u16> = None;
    let mut data_offset: Option<usize> = None;
    let mut data_length: Option<usize> = None;
    while i + 8 <= b.len() {
        let id = &b[i..i + 4];
        let size = u32::from_le_bytes([b[i + 4], b[i + 5], b[i + 6], b[i + 7]]) as usize;
        let body = i + 8;
        if body.checked_add(size)? > b.len() {
            break;
        }
        if id == b"fmt " {
            if size >= 16 {
                fmt_tag = Some(u16::from_le_bytes([b[body], b[body + 1]]));
                channels = Some(u16::from_le_bytes([b[body + 2], b[body + 3]]));
                sample_rate = Some(u32::from_le_bytes([
                    b[body + 4],
                    b[body + 5],
                    b[body + 6],
                    b[body + 7],
                ]));
                bits = Some(u16::from_le_bytes([b[body + 14], b[body + 15]]));
            }
        } else if id == b"data" {
            data_offset = Some(body);
            let mut dl = size;
            if body + dl > b.len() {
                dl = b.len() - body;
            }
            data_length = Some(dl);
            break;
        }
        i = body.checked_add(size)?.checked_add(size & 1)?;
    }
    Some(WavInfo {
        format_tag: fmt_tag?,
        channels: channels?,
        sample_rate: sample_rate?,
        bits_per_sample: bits?,
        data_offset: data_offset?,
        data_length: data_length?,
    })
}

fn is_silent_frame(b: &[u8], at: usize, channels: usize, bps: usize) -> bool {
    for c in 0..channels {
        let o = at + c * bps;
        if bps == 2 {
            let mut v = (b[o] as i32) | ((b[o + 1] as i32) << 8);
            if v >= 0x8000 {
                v -= 0x10000;
            }
            if v.abs() > 200 {
                return false;
            }
        } else if bps == 1 {
            if ((b[o] as i32) - 128).abs() * 256 > 200 {
                return false;
            }
        } else if bps == 3 {
            let mut v =
                (b[o] as i32) | ((b[o + 1] as i32) << 8) | ((b[o + 2] as i32) << 16);
            if v >= 0x800000 {
                v -= 0x1000000;
            }
            if (v.abs() >> 8) > 200 {
                return false;
            }
        } else if bps >= 4 {
            let v = i32::from_le_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]]);
            if (v.abs() >> 16) > 200 {
                return false;
            }
        }
    }
    true
}

fn trim_wav_silence(
    b: &[u8],
    info: WavInfo,
    keep_lead_ms: u64,
    keep_tail_ms: u64,
) -> Option<(usize, usize)> {
    let bps = info.bytes_per_sample();
    let align = (info.channels as usize).checked_mul(bps)?;
    if bps == 0 || align == 0 || info.sample_rate == 0 {
        return Some((0, info.data_length));
    }
    let frames = info.data_length / align;
    if frames <= 2 {
        return Some((0, info.data_length));
    }
    let base = info.data_offset;
    let channels = info.channels as usize;
    if base + frames * align > b.len() {
        return None;
    }
    let mut first: Option<usize> = None;
    let mut last: usize = 0;
    for i in 0..frames {
        if !is_silent_frame(b, base + i * align, channels, bps) {
            if first.is_none() {
                first = Some(i);
            }
            last = i;
        }
    }
    let Some(first) = first else {
        return Some((0, info.data_length));
    };
    let lead_frames = (info.sample_rate as u64) * keep_lead_ms / 1000;
    let tail_frames = (info.sample_rate as u64) * keep_tail_ms / 1000;
    let mut start = (first as i64) - (lead_frames as i64);
    let mut end = (last as i64) + 1 + (tail_frames as i64);
    let cap = (frames * 4 / 10) as i64;
    if start > cap {
        start = cap;
    }
    if end < (frames as i64) - cap {
        end = (frames as i64) - cap;
    }
    if start < 0 {
        start = 0;
    }
    if end > frames as i64 {
        end = frames as i64;
    }
    if end <= start {
        return Some((0, info.data_length));
    }
    Some(((start as usize) * align, ((end - start) as usize) * align))
}

fn concat_wav_impl(data: &[u8]) -> Option<Vec<u8>> {
    let segs = parse_input(data)?;
    let ref_info = parse_wav(segs[0].data)?;
    let mut infos: Vec<WavInfo> = Vec::with_capacity(segs.len());
    infos.push(ref_info);
    for seg in &segs[1..] {
        let info = parse_wav(seg.data)?;
        if !info.same_format(ref_info) {
            return None;
        }
        infos.push(info);
    }
    let bps = ref_info.bytes_per_sample();
    if bps == 0 {
        return None;
    }
    let align = (ref_info.channels as usize).checked_mul(bps)?;
    if align == 0 {
        return None;
    }
    let mut spans: Vec<(u32, u32, u32)> = Vec::with_capacity(segs.len());
    let mut pcm: Vec<u8> = Vec::new();
    let mut cursor_ms: u64 = 0;
    for (seg, info) in segs.iter().zip(infos.iter()) {
        let (cut_start, cut_bytes) = trim_wav_silence(seg.data, *info, 24, 72)?;
        let bps_sec = info.bytes_per_second();
        let ms = if bps_sec == 0 {
            0
        } else {
            (cut_bytes as u64) * 1000 / bps_sec
        };
        if cursor_ms > u32::MAX as u64 || ms > u32::MAX as u64 {
            return None;
        }
        spans.push((seg.id, cursor_ms as u32, ms as u32));
        cursor_ms += ms;
        if cursor_ms > u32::MAX as u64 {
            return None;
        }
        let from = info.data_offset + cut_start;
        let to = from + cut_bytes;
        if to > seg.data.len() {
            return None;
        }
        pcm.extend_from_slice(&seg.data[from..to]);
    }
    if pcm.len() > (u32::MAX as usize) - 36 {
        return None;
    }
    let byte_rate = (ref_info.sample_rate as u64)
        * (ref_info.channels as u64)
        * ((ref_info.bits_per_sample as u64) / 8);
    if byte_rate > u32::MAX as u64 {
        return None;
    }
    let mut audio = Vec::with_capacity(44 + pcm.len());
    audio.extend_from_slice(b"RIFF");
    audio.extend_from_slice(&((36usize + pcm.len()) as u32).to_le_bytes());
    audio.extend_from_slice(b"WAVE");
    audio.extend_from_slice(b"fmt ");
    audio.extend_from_slice(&16u32.to_le_bytes());
    audio.extend_from_slice(&1u16.to_le_bytes());
    audio.extend_from_slice(&ref_info.channels.to_le_bytes());
    audio.extend_from_slice(&ref_info.sample_rate.to_le_bytes());
    audio.extend_from_slice(&(byte_rate as u32).to_le_bytes());
    audio.extend_from_slice(&(align as u16).to_le_bytes());
    audio.extend_from_slice(&ref_info.bits_per_sample.to_le_bytes());
    audio.extend_from_slice(b"data");
    audio.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
    audio.extend_from_slice(&pcm);
    pack_output(Header {
        sample_rate: ref_info.sample_rate,
        mpeg1: 0,
        total_ms: cursor_ms as u32,
        spans,
        mismatched: Vec::new(),
        audio,
    })
}

unsafe fn export(result: Option<Vec<u8>>, out_len: *mut usize) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(bytes) = result else {
        return std::ptr::null_mut();
    };
    let out = crate::han_alloc(bytes.len());
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len());
    *out_len = bytes.len();
    out
}

/// 合并多段 MP3。失败返回 null（`out_len=0`），调用方回落 Dart。
#[no_mangle]
pub unsafe extern "C" fn han_audio_concat_mp3(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() || len == 0 {
        return std::ptr::null_mut();
    }
    let data = slice::from_raw_parts(ptr, len);
    export(concat_mp3_impl(data), out_len)
}

/// 合并多段 WAV。失败返回 null（`out_len=0`），调用方回落 Dart。
#[no_mangle]
pub unsafe extern "C" fn han_audio_concat_wav(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() || len == 0 {
        return std::ptr::null_mut();
    }
    let data = slice::from_raw_parts(ptr, len);
    export(concat_wav_impl(data), out_len)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mp3_roundtrip_and_trim() {
        let mut seg = Vec::new();
        let fl = 144;
        for f in 0..300usize {
            let mut frame = vec![0u8; fl];
            frame[0] = 0xFF;
            frame[1] = 0xF3;
            frame[2] = 0x64;
            frame[3] = 0xC4;
            let silent = f < 2 || f >= 298;
            for i in 4..fl {
                frame[i] = if silent { 0 } else { ((i * 37 + f * 13) & 0x7F) as u8 };
            }
            seg.extend_from_slice(&frame);
        }
        // pack one segment
        let mut input = Vec::new();
        input.extend_from_slice(&1u32.to_le_bytes());
        input.extend_from_slice(&7u32.to_le_bytes());
        input.extend_from_slice(&(seg.len() as u32).to_le_bytes());
        input.extend_from_slice(&seg);
        let out = concat_mp3_impl(&input).unwrap();
        assert_eq!(u32::from_le_bytes(out[0..4].try_into().unwrap()), MAGIC);
        let span_count = u32::from_le_bytes(out[16..20].try_into().unwrap()) as usize;
        assert_eq!(span_count, 1);
    }
}