//! 漫画超分卷积 —— 逐条对齐 `lib/manga/upscale.dart` 的 `scaleRgba`。
//!
//! 【为什么值得移植】实测 1080×1600 → 1620×2400 单张 **1337ms**（纯 Dart，
//! 可分离两趟卷积 + unsharp）。而现有「分带多 isolate」在本机反而只有
//! 0.59x —— isolate 的输入/输出拷贝（一次 15MB 浮点）压过了并行收益。
//! 单线程 Rust 没有拷贝、没有 GC、没有装箱，这张图能压到百毫秒级。
//!
//! 【浮点语义必须对齐，但不必追逐字节】
//! Dart 用 `Float32List` 存中间结果、`double` 累加。这里照抄：中间缓冲一律
//! `f32`，累加器 `f64`。唯一无法保证逐位相同的是 `sin`（Lanczos 核）在不同
//! libm 上的 ULP 级差异 —— 最终 `clamp255(round())` 之后极个别像素可能差 1。
//! 这属于「放大」这个有损操作里完全不可见的一档，验证标准定为
//! **maxAbsDiff <= 1 且全图视觉一致**，而不是强求 0。
//!
//! 算法（与 Dart 一字一句对应）：
//!   1. 检测是否含半透明像素；有则按预乘 alpha 过滤（避免透明区黑边）。
//!   2. 可分离两趟卷积：横 sw→dw，纵 sh→dh；每趟逐输出像素取 taps 个
//!      加权源像素，权重/索引由 `plan_weights` 预计算。
//!   3. unsharp mask（3×3，分离成横/纵 1-2-1），clamp-to-edge。
//!   4. 反预乘 + clamp255。

use std::alloc::Layout;

// ---------------------------------------------------------------------------
// 插值核
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq)]
pub enum Kernel {
    Nearest,
    Bilinear,
    CatmullRom,
    Lanczos3,
}

impl Kernel {
    fn from_id(id: i32) -> Kernel {
        match id {
            0 => Kernel::Nearest,
            1 => Kernel::Bilinear,
            2 => Kernel::CatmullRom,
            _ => Kernel::Lanczos3,
        }
    }

    fn taps(self) -> usize {
        match self {
            Kernel::Nearest => 1,
            Kernel::Bilinear => 2,
            Kernel::CatmullRom => 4,
            Kernel::Lanczos3 => 6,
        }
    }

    fn support(self) -> f64 {
        match self {
            Kernel::Nearest => 0.5,
            Kernel::Bilinear => 1.0,
            Kernel::CatmullRom => 2.0,
            Kernel::Lanczos3 => 3.0,
        }
    }

    fn at(self, t: f64) -> f64 {
        let x = t.abs();
        match self {
            Kernel::Nearest => {
                if x < 0.5 {
                    1.0
                } else {
                    0.0
                }
            }
            Kernel::Bilinear => {
                if x < 1.0 {
                    1.0 - x
                } else {
                    0.0
                }
            }
            Kernel::CatmullRom => {
                const A: f64 = -0.5;
                if x < 1.0 {
                    (A + 2.0) * x * x * x - (A + 3.0) * x * x + 1.0
                } else if x < 2.0 {
                    A * x * x * x - 5.0 * A * x * x + 8.0 * A * x - 4.0 * A
                } else {
                    0.0
                }
            }
            Kernel::Lanczos3 => {
                if x == 0.0 {
                    1.0
                } else if x >= 3.0 {
                    0.0
                } else {
                    let px = std::f64::consts::PI * x;
                    3.0 * px.sin() * (px / 3.0).sin() / (px * px)
                }
            }
        }
    }
}

struct Plan {
    weights: Vec<f32>,
    index: Vec<i32>,
}

/// 逐输出像素算出 taps 个 (权重, 源索引)。源索引越界 clamp 到边缘。
/// 与 Dart `_planWeights` 完全一致的浮点顺序。
fn plan_weights(src_len: usize, dst_len: usize, k: Kernel, taps: usize) -> Plan {
    let mut weights = vec![0f32; dst_len * taps];
    let mut index = vec![0i32; dst_len * taps];
    let ratio = src_len as f64 / dst_len as f64;
    let filter_scale = if ratio < 1.0 { 1.0 } else { ratio };
    let support = k.support() * filter_scale;
    let half = taps / 2;
    let src_max = src_len as i64 - 1;

    for i in 0..dst_len {
        let center = (i as f64 + 0.5) * ratio - 0.5;
        let base = (center - support).floor() as i64 + 1;
        let mut sum = 0.0f64;
        let off = i * taps;
        for t in 0..taps {
            let s = base + t as i64;
            let t0 = (center - s as f64) / filter_scale;
            let mut wgt = k.at(t0);
            if wgt < 0.0 {
                wgt = 0.0;
            }
            weights[off + t] = wgt as f32;
            let ci = if s < 0 {
                0
            } else if s >= src_len as i64 {
                src_max
            } else {
                s
            };
            index[off + t] = ci as i32;
            sum += wgt;
        }
        if sum > 0.0 {
            let inv = 1.0 / sum;
            for t in 0..taps {
                weights[off + t] = (weights[off + t] as f64 * inv) as f32;
            }
        } else {
            let ci = (center.round() as i64).clamp(0, src_max);
            for t in 0..taps {
                weights[off + t] = if t == half { 1.0 } else { 0.0 };
                index[off + t] = ci as i32;
            }
        }
    }
    Plan { weights, index }
}

#[inline]
fn clamp255(v: f64) -> u8 {
    if v <= 0.0 {
        0
    } else if v >= 255.0 {
        255
    } else {
        // Dart 的 num.round() 是「四舍五入、.5 远离零」，与 f64::round 一致
        v.round() as u8
    }
}

/// 3×3 可分离 unsharp mask（横/纵 1-2-1），clamp-to-edge。
/// 与 Dart `_unsharp` 同序：先横出 tmp、再纵出 blur、最后原地叠加。
fn unsharp(p: &mut [f32], w: usize, h: usize, amount: f64, has_alpha: bool) {
    let mut blur = vec![0f32; w * h * 4];
    let mut tmp = vec![0f32; w * h * 4];
    let amt = amount as f32;

    // 横
    for y in 0..h {
        for x in 0..w {
            let xm = if x == 0 { 0 } else { x - 1 };
            let xp = if x == w - 1 { w - 1 } else { x + 1 };
            for c in 0..4 {
                let o = (y * w + x) * 4 + c;
                if c == 3 && !has_alpha {
                    tmp[o] = p[o];
                    continue;
                }
                let a = p[(y * w + xm) * 4 + c];
                let b = p[o];
                let d = p[(y * w + xp) * 4 + c];
                tmp[o] = (a + 2.0 * b + d) * 0.25;
            }
        }
    }
    // 纵
    for y in 0..h {
        let ym = if y == 0 { 0 } else { y - 1 };
        let yp = if y == h - 1 { h - 1 } else { y + 1 };
        for x in 0..w {
            for c in 0..4 {
                let o = (y * w + x) * 4 + c;
                if c == 3 && !has_alpha {
                    blur[o] = tmp[o];
                    continue;
                }
                let a = tmp[(ym * w + x) * 4 + c];
                let b = tmp[o];
                let d = tmp[(yp * w + x) * 4 + c];
                blur[o] = (a + 2.0 * b + d) * 0.25;
            }
        }
    }
    for i in 0..w * h * 4 {
        p[i] += amt * (p[i] - blur[i]);
    }
}

/// 主卷积。返回 `(dst_rgba, has_alpha)`。
pub fn scale_rgba(
    src: &[u8],
    sw: usize,
    sh: usize,
    dw: usize,
    dh: usize,
    kernel: Kernel,
    sharpen: f64,
) -> (Vec<u8>, bool) {
    if dw == sw && dh == sh {
        let has_alpha = src.chunks_exact(4).any(|px| px[3] != 255);
        return (src.to_vec(), has_alpha);
    }

    let has_alpha = src.chunks_exact(4).any(|px| px[3] != 255);

    // 预乘（仅确有透明像素时）
    // 注意：Dart 是 `a / 255.0`（f64）再 `src * f`（f64）存进 Float32List。
    // 这里必须用 f64 算，最后再 as f32 —— 若在 f32 里算 a/255 会有 ULP 差，
    // 反预乘放大后能看出 1 的差。
    let mut work = vec![0f32; sw * sh * 4];
    if has_alpha {
        for i in 0..sw * sh {
            let a = src[i * 4 + 3];
            let f = a as f64 / 255.0;
            work[i * 4] = (src[i * 4] as f64 * f) as f32;
            work[i * 4 + 1] = (src[i * 4 + 1] as f64 * f) as f32;
            work[i * 4 + 2] = (src[i * 4 + 2] as f64 * f) as f32;
            work[i * 4 + 3] = a as f32;
        }
    } else {
        for i in 0..sw * sh * 4 {
            work[i] = src[i] as f32;
        }
    }

    let taps = kernel.taps();
    let x_plan = plan_weights(sw, dw, kernel, taps);
    let y_plan = plan_weights(sh, dh, kernel, taps);

    // 横向：sw×sh → dw×sh
    let mut tmp = vec![0f32; dw * sh * 4];
    for y in 0..sh {
        let row_base = y * sw * 4;
        let out_row = y * dw * 4;
        for x in 0..dw {
            let off = x * taps;
            let mut r = 0.0f64;
            let mut g = 0.0f64;
            let mut b = 0.0f64;
            let mut a = 0.0f64;
            for t in 0..taps {
                let wgt = x_plan.weights[off + t] as f64;
                if wgt == 0.0 {
                    continue;
                }
                let sx = x_plan.index[off + t] as usize;
                let p = row_base + sx * 4;
                r += work[p] as f64 * wgt;
                g += work[p + 1] as f64 * wgt;
                b += work[p + 2] as f64 * wgt;
                a += work[p + 3] as f64 * wgt;
            }
            let o = out_row + x * 4;
            tmp[o] = r as f32;
            tmp[o + 1] = g as f32;
            tmp[o + 2] = b as f32;
            tmp[o + 3] = a as f32;
        }
    }

    // 纵向：dw×sh → dw×dh
    let mut out = vec![0f32; dw * dh * 4];
    for x in 0..dw {
        let col = x * 4;
        for y in 0..dh {
            let off = y * taps;
            let mut r = 0.0f64;
            let mut g = 0.0f64;
            let mut b = 0.0f64;
            let mut a = 0.0f64;
            for t in 0..taps {
                let wgt = y_plan.weights[off + t] as f64;
                if wgt == 0.0 {
                    continue;
                }
                let p = y_plan.index[off + t] as usize * dw * 4 + col;
                r += tmp[p] as f64 * wgt;
                g += tmp[p + 1] as f64 * wgt;
                b += tmp[p + 2] as f64 * wgt;
                a += tmp[p + 3] as f64 * wgt;
            }
            let o = (y * dw + x) * 4;
            out[o] = r as f32;
            out[o + 1] = g as f32;
            out[o + 2] = b as f32;
            out[o + 3] = a as f32;
        }
    }

    if sharpen > 0.0 {
        unsharp(&mut out, dw, dh, sharpen, has_alpha);
    }

    // 回 uint8（含反预乘）
    let mut dst = vec![0u8; dw * dh * 4];
    if has_alpha {
        for i in 0..dw * dh {
            let a = out[i * 4 + 3] as f64;
            let ai = clamp255(a);
            dst[i * 4 + 3] = ai;
            if ai == 0 {
                dst[i * 4] = 0;
                dst[i * 4 + 1] = 0;
                dst[i * 4 + 2] = 0;
                continue;
            }
            let inv = 255.0 / a;
            dst[i * 4] = clamp255(out[i * 4] as f64 * inv);
            dst[i * 4 + 1] = clamp255(out[i * 4 + 1] as f64 * inv);
            dst[i * 4 + 2] = clamp255(out[i * 4 + 2] as f64 * inv);
        }
    } else {
        for i in 0..dw * dh * 4 {
            dst[i] = clamp255(out[i] as f64);
        }
    }
    (dst, has_alpha)
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

unsafe fn return_bytes(buf: Vec<u8>, out_len: *mut usize) -> *mut u8 {
    let len = buf.len();
    if len == 0 {
        if !out_len.is_null() {
            *out_len = 0;
        }
        return std::ptr::null_mut();
    }
    let ptr = match Layout::from_size_align(len, 1) {
        Ok(layout) => std::alloc::alloc(layout),
        Err(_) => return std::ptr::null_mut(),
    };
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, len);
    if !out_len.is_null() {
        *out_len = len;
    }
    ptr
}

/// RGBA 超分。成功返回堆指针（长度写回 `out_len`），`*out_has_alpha` 写 1/0。
/// 参数非法（尺寸为 0、src 长度不足）返回 null。
#[no_mangle]
pub unsafe extern "C" fn han_ups_scale_rgba(
    src_ptr: *const u8,
    src_len: usize,
    sw: usize,
    sh: usize,
    dw: usize,
    dh: usize,
    kernel_id: i32,
    sharpen: f64,
    out_len: *mut usize,
    out_has_alpha: *mut i32,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    if !out_has_alpha.is_null() {
        *out_has_alpha = 0;
    }
    if src_ptr.is_null() || sw == 0 || sh == 0 || dw == 0 || dh == 0 {
        return std::ptr::null_mut();
    }
    if src_len < sw * sh * 4 {
        return std::ptr::null_mut();
    }
    let src = std::slice::from_raw_parts(src_ptr, sw * sh * 4);
    let kernel = Kernel::from_id(kernel_id);
    let (dst, has_alpha) = scale_rgba(src, sw, sh, dw, dh, kernel, sharpen);
    if !out_has_alpha.is_null() {
        *out_has_alpha = if has_alpha { 1 } else { 0 };
    }
    return_bytes(dst, out_len)
}
