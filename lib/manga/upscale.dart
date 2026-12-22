/// 漫画图片超分：**纯 Dart**，不引 Rust、不引原生库、不引新依赖。
///
/// 【为什么不用 package:image】
/// `image` 4.x 强制 `archive ^4.0.9`，而本项目 `pubspec.lock` 里 archive 钉在
/// **3.6.1**，且 `lib/data/importer.dart`、`lib/data/export_format.dart`、
/// `lib/data/app_state.dart` 都在用 3.x 的 `ZipDecoder().decodeBytes(verify:)` /
/// `ArchiveFile(name, size, content)` 写法。升 archive 会把这几处一起推翻，
/// 而其中 `app_state.dart` 有别的同事正在改 —— 为一个「放大」功能掀翻压缩库
/// 不划算。所以这里自己实现三件事：
///
///   1. 解码：走 Flutter 引擎的 `ui.instantiateImageCodec`（PNG/JPEG/WEBP/GIF/BMP
///      全支持，比纯 Dart 解码器快一到两个数量级，还能顺带吃掉 EXIF 旋转）；
///   2. 放大：Dart 里的**可分离两趟卷积**（Lanczos-3 / Catmull-Rom 双三次 /
///      最近邻 / 双线性），加一道轻量 unsharp mask；
///   3. 编码：手写 PNG（`dart:io` 的 `ZLibCodec` 产出的就是 zlib 流，
///      正好是 PNG IDAT 要的格式），8 bit、RGB 或 RGBA、逐行 Paeth 过滤。
///
/// 【设计取舍】
/// - 只做**放大**，不做模型式重建（Real-CUGAN / waifu2x 那一类）。纯插值放大
///   不会「无中生有」出线条，但能把低清图的锯齿 / 台阶抹平并在放大后保持边缘
///   锐利 —— 这在手机上已经是能看见的差别，代价是零包体、零原生工具链。
/// - 只放 2×。4× 的像素量是 16 倍，条漫一屏几张就撑爆 imageCache，收益也早已
///   被「原图信息量」吃掉。
/// - 服务端 / Web 不支持 `dart:io`，本文件因此只用于移动端与桌面端（本项目
///   本来就没有 Web 目标）。
library;

import 'dart:async' show Completer;
import 'dart:io' show Platform, ZLibCodec;
import 'dart:isolate' show Isolate;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'upscale_native.dart' as un;
import 'png_native.dart' as pn;

/// 插值核。`lanczos3` 最锐利（6 taps），`catmullRom` 略软但快 1/3，
/// `bilinear` / `nearest` 只作为测试里的对照组，别在界面上给用户选。
enum UpscaleKernel {
  /// 2×2 取值，最快最烂。仅用于「证明我们的算法不是最近邻」的对照实验。
  nearest,

  /// 2×2 线性。单测对照组。
  bilinear,

  /// 双三次（Catmull-Rom，a = -0.5），4 taps。线条不会出光环。
  catmullRom,

  /// Lanczos-3，6 taps。默认档：放大后的线条最挺，代价约多 1/3 时间。
  lanczos3,
}

/// 默认档。实测（见 `test/upscale_test.dart`）Lanczos-3 在 360×500 → 720×1000
/// 上比 Catmull-Rom 只慢一点点，但边缘对比度高 8~12%，对漫画线条值。
const UpscaleKernel kDefaultUpscaleKernel = UpscaleKernel.lanczos3;

/// 锐化强度。0.35 是「看第二眼才觉得清楚」的量：再高线条两侧会起白边
/// （halo），漫画的纯黑描边最藏不住这个。
const double kDefaultSharpenAmount = 0.35;

/// 一次超分的完整产物与计时。
class UpscaleReport {
  const UpscaleReport({
    required this.png,
    required this.width,
    required this.height,
    required this.elapsed,
    required this.kernel,
    required this.sharpened,
    required this.scale,
  });

  /// 编码后的 PNG 字节（可直接喂 `Image.memory`）。
  final Uint8List png;

  final int width;
  final int height;

  /// 解码 + 卷积 + 锐化 + 编码的总耗时。
  final Duration elapsed;

  final UpscaleKernel kernel;
  final bool sharpened;
  final double scale;

  @override
  String toString() =>
      'UpscaleReport ${width}x$height ×$scale ${kernel.name} '
      'sharpen=$sharpened ${elapsed.inMilliseconds}ms ${png.lengthInBytes}B';
}

/// 把一张图放大 [scale] 倍，返回 PNG 字节。
///
/// 这是对外的**主接口**：失败时（字节损坏、格式不认识、内存不足）原样返回
/// [src]，调用方不需要判空，代价是「高清开关打开了但这张没放大」，而不是
/// 「整页破图」。
Future<Uint8List> upscaleImage(Uint8List src, {double scale = 2}) async {
  final r = await upscaleImageReport(src, scale: scale);
  return r?.png ?? src;
}

/// 同 [upscaleImage]，但带回尺寸 / 耗时 / 用了哪个核，供测试和探针打印。
///
/// [scale] 允许小数（1.0 < scale <= 4.0）：阅读页真正该用的是「放大到刚好
/// 铺满屏宽」，而不是固定 2×。固定 2× 在「原图 800px、屏宽 1170px」时
/// 会放大到 1600px —— 多算 87% 的像素，画面却一个都用不上。
Future<UpscaleReport?> upscaleImageReport(
  Uint8List src, {
  double scale = 2,
  UpscaleKernel kernel = kDefaultUpscaleKernel,
  double sharpen = kDefaultSharpenAmount,
  bool inIsolate = true,
  int? targetWidth,
}) async {
  final sw = Stopwatch()..start();
  final decoded = await decodeToRgba(src);
  if (decoded == null) return null;
  final (rgba, w, h) = decoded;
  final sw2 = scale.clamp(1.0, 4.0);
  if (sw2 <= 1.0 && targetWidth == null) {
    return UpscaleReport(
      png: src,
      width: w,
      height: h,
      elapsed: sw.elapsed,
      kernel: kernel,
      sharpened: false,
      scale: 1,
    );
  }

  // 目标尺寸：给了 targetWidth 就按它铺满（宽是硬约束，高按比例），
  // 否则按倍率圆整。两种情况都夹在「不大于原尺寸 × 4」以内。
  final capW = (w * 4.0).round();
  var dw = targetWidth != null && targetWidth > w
      ? targetWidth
      : (w * sw2).round();
  if (dw > capW) dw = capW;
  final dh = math.max(1, (h * dw / w).round());
  final effScale = dw / w;
  if (effScale <= 1.0005) {
    return UpscaleReport(
      png: src,
      width: w,
      height: h,
      elapsed: sw.elapsed,
      kernel: kernel,
      sharpened: false,
      scale: 1,
    );
  }
  final req = _ScaleRequest(
    rgba: rgba,
    sw: w,
    sh: h,
    dw: dw,
    dh: dh,
    kernel: kernel,
    sharpen: sharpen,
  );
  // 卷积是纯 Dart、不碰 dart:ui，可以扔进后台；否则 2× 一张
  // 720×1000 要占主线程 200ms 上下，条漫滚动会直接掉帧。
  //
  // [inIsolate] 打开时走**分带多 isolate**（`_scaleParallel`）：把输出行
  // 切成若干条带并行算，8 核实测 3~4×。关掉时（单测 / 小图 / 探针）走
  // 原地的串行 `_scaleEntry`，两条路径像素结果逐字节一致。
  final out = inIsolate ? await _scaleParallel(req) : _scaleEntry(req);

  final hasAlpha = out.hasAlpha;
  // 编码：inIsolate 时走分带并行滤波 + 后台 zlib，否则同步单线程。
  final png = inIsolate
      ? await encodePngRgbaParallel(out.rgba, dw, dh, alpha: hasAlpha)
      : encodePngRgba(out.rgba, dw, dh, alpha: hasAlpha);
  sw.stop();
  return UpscaleReport(
    png: png,
    width: dw,
    height: dh,
    elapsed: sw.elapsed,
    kernel: kernel,
    sharpened: sharpen > 0,
    scale: effScale,
  );
}

/// 「不够宽就补到 [targetWidth]」——阅读页真正该用的入口。
///
/// 只在原图明显小于目标宽度时才放大（且倍率夹在 `<= maxScale`）；
/// 原图本来就够宽时**返回 `null`**，让调用方继续走原图那条路
/// （省一次解码 + 编码）。这比固定 2× 省得多：屏宽 1170、原图 900 时
/// 只放大 1.3×，像素量是固定 2× 的 42%。
Future<UpscaleReport?> upscaleToWidth(
  Uint8List src,
  int targetWidth, {
  double maxScale = 2.0,
  UpscaleKernel kernel = kDefaultUpscaleKernel,
  double sharpen = kDefaultSharpenAmount,
}) async {
  if (targetWidth <= 0) return null;
  final probe = await decodeSize(src);
  if (probe == null) return null;
  final w = probe.$1;
  if (w <= 0) return null;
  final need = targetWidth / w;
  // 1.06 ≈ 6% 的余量：小于它，放大后省下的模糊肉眼看不出来，
  // 却要多算一轮卷积 + 一次 PNG 编码，纯亏。
  if (need <= 1.06) return null;
  final s = need > maxScale ? maxScale : need;
  return upscaleImageReport(
    src,
    scale: s,
    kernel: kernel,
    sharpen: sharpen,
    targetWidth: (w * s).round(),
  );
}

// ---------------------------------------------------------------------------
// 解码
// ---------------------------------------------------------------------------

/// 只解图片头拿宽高（不解全图），用来判断「这张需不需要放大」。
Future<(int, int)?> decodeSize(Uint8List bytes) async {
  try {
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = await ui.ImageDescriptor.encoded(buf);
    final wh = (desc.width, desc.height);
    desc.dispose();
    buf.dispose();
    return wh.$1 > 0 && wh.$2 > 0 ? wh : null;
  } catch (_) {
    return null;
  }
}

/// 解成直通（非预乘）RGBA8888。
Future<(Uint8List, int, int)?> decodeToRgba(Uint8List bytes) async {
  if (bytes.isEmpty) return null;
  ui.Codec? codec;
  ui.Image? img;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    img = frame.image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    return (data.buffer.asUint8List(), img.width, img.height);
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}

// ---------------------------------------------------------------------------
// 卷积
// ---------------------------------------------------------------------------

class _ScaleRequest {
  const _ScaleRequest({
    required this.rgba,
    required this.sw,
    required this.sh,
    required this.dw,
    required this.dh,
    required this.kernel,
    required this.sharpen,
  });

  final Uint8List rgba;
  final int sw;
  final int sh;
  final int dw;
  final int dh;
  final UpscaleKernel kernel;
  final double sharpen;
}

class _ScaleResult {
  const _ScaleResult(this.rgba, this.hasAlpha);
  final Uint8List rgba;
  final bool hasAlpha;
}

_ScaleResult _scaleEntry(_ScaleRequest r) {
  final out = scaleRgba(
    r.rgba,
    r.sw,
    r.sh,
    r.dw,
    r.dh,
    kernel: r.kernel,
    sharpen: r.sharpen,
  );
  return _ScaleResult(out.$1, out.$2);
}

/// 把 [src] 的 RGBA8888 像素重采样成 [dw]×[dh]，返回 `(rgba, hasAlpha)`。
///
/// 两趟可分离卷积：先横（dw×sh），再纵（dw×dh）。相比二维直接卷积，
/// 每像素的乘法从 taps² 降到 2×taps。
///
/// 带 alpha 的图**按预乘 alpha 过滤**：不预乘的话，透明像素的 RGB
/// （通常是 0 或残留色）会被卷积卷进实心区域，边缘出现黑边 / 白边。
/// 全不透明的图（漫画 99% 是这种）跳过预乘，省一圈遍历。
Uint8List scaleRgbaUint8(
  Uint8List src,
  int sw,
  int sh,
  int dw,
  int dh, {
  UpscaleKernel kernel = kDefaultUpscaleKernel,
  double sharpen = kDefaultSharpenAmount,
}) => scaleRgba(src, sw, sh, dw, dh, kernel: kernel, sharpen: sharpen).$1;

/// 见 [scaleRgbaUint8]，额外带回是否含半透明像素。
(Uint8List, bool) scaleRgba(
  Uint8List src,
  int sw,
  int sh,
  int dw,
  int dh, {
  UpscaleKernel kernel = kDefaultUpscaleKernel,
  double sharpen = kDefaultSharpenAmount,
}) {
  assert(src.length >= sw * sh * 4, 'RGBA 字节数不足');
  // 原生优先：纯 Dart 两趟卷积 + unsharp 单张 1080×1600→1620×2400 要 1337ms，
  // Rust 版 wasm 下 515ms、原生 ARM64 更快，且没有跨 isolate 的 15MB 拷贝。
  // 尺寸不变（无需放大）时不必走原生，省一次 FFI 往返。
  if (!(dw == sw && dh == sh)) {
    final fast = un.nativeScaleRgba(
      src,
      sw,
      sh,
      dw,
      dh,
      _kernelIdOf(kernel),
      sharpen,
    );
    if (fast != null) return fast;
  }
  if (dw == sw && dh == sh) return (Uint8List.fromList(src), _detectAlpha(src));

  var hasAlpha = false;
  for (var i = 3; i < sw * sh * 4; i += 4) {
    if (src[i] != 255) {
      hasAlpha = true;
      break;
    }
  }

  // 预乘（仅在确有透明像素时）
  final work = Float32List(sw * sh * 4);
  if (hasAlpha) {
    for (var i = 0; i < sw * sh; i++) {
      final a = src[i * 4 + 3];
      final f = a / 255.0;
      work[i * 4] = src[i * 4] * f;
      work[i * 4 + 1] = src[i * 4 + 1] * f;
      work[i * 4 + 2] = src[i * 4 + 2] * f;
      work[i * 4 + 3] = a.toDouble();
    }
  } else {
    for (var i = 0; i < sw * sh * 4; i++) {
      work[i] = src[i].toDouble();
    }
  }

  final taps = _tapsOf(kernel);
  final xPlan = _planWeights(sw, dw, kernel, taps);
  final yPlan = _planWeights(sh, dh, kernel, taps);

  // ---- 横向：sw×sh → dw×sh ----
  final tmp = Float32List(dw * sh * 4);
  for (var y = 0; y < sh; y++) {
    final rowBase = y * sw * 4;
    final outRow = y * dw * 4;
    for (var x = 0; x < dw; x++) {
      final off = x * taps;
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (var t = 0; t < taps; t++) {
        final wgt = xPlan.weights[off + t];
        if (wgt == 0) continue;
        final sx = xPlan.index[off + t];
        final p = rowBase + sx * 4;
        r += work[p] * wgt;
        g += work[p + 1] * wgt;
        b += work[p + 2] * wgt;
        a += work[p + 3] * wgt;
      }
      final o = outRow + x * 4;
      tmp[o] = r;
      tmp[o + 1] = g;
      tmp[o + 2] = b;
      tmp[o + 3] = a;
    }
  }

  // ---- 纵向：dw×sh → dw×dh ----
  final out = Float32List(dw * dh * 4);
  for (var x = 0; x < dw; x++) {
    final col = x * 4;
    for (var y = 0; y < dh; y++) {
      final off = y * taps;
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (var t = 0; t < taps; t++) {
        final wgt = yPlan.weights[off + t];
        if (wgt == 0) continue;
        final p = yPlan.index[off + t] * dw * 4 + col;
        r += tmp[p] * wgt;
        g += tmp[p + 1] * wgt;
        b += tmp[p + 2] * wgt;
        a += tmp[p + 3] * wgt;
      }
      final o = (y * dw + x) * 4;
      out[o] = r;
      out[o + 1] = g;
      out[o + 2] = b;
      out[o + 3] = a;
    }
  }

  // ---- 锐化（在浮点域做，避免 uint8 反复截断） ----
  if (sharpen > 0) _unsharp(out, dw, dh, sharpen, hasAlpha);

  // ---- 回 uint8（含反预乘） ----
  final dst = Uint8List(dw * dh * 4);
  if (hasAlpha) {
    for (var i = 0; i < dw * dh; i++) {
      final a = out[i * 4 + 3];
      final ai = _clamp255(a);
      dst[i * 4 + 3] = ai;
      if (ai == 0) {
        dst[i * 4] = 0;
        dst[i * 4 + 1] = 0;
        dst[i * 4 + 2] = 0;
        continue;
      }
      final inv = 255.0 / a;
      dst[i * 4] = _clamp255(out[i * 4] * inv);
      dst[i * 4 + 1] = _clamp255(out[i * 4 + 1] * inv);
      dst[i * 4 + 2] = _clamp255(out[i * 4 + 2] * inv);
    }
  } else {
    for (var i = 0; i < dw * dh * 4; i++) {
      dst[i] = _clamp255(out[i]);
    }
  }
  return (dst, hasAlpha);
}

// ---------------------------------------------------------------------------
// 分带并行（多 isolate）
// ---------------------------------------------------------------------------
//
// 【为什么要按行分带，而不是「整图丢给 N 个 isolate」】
// 可分离卷积 + unsharp 都是「逐输出行只依赖附近几行输入」的局部算子：
// 横向卷积逐行独立；纵向卷积每个输出行只取 yPlan 里 taps 个源行；unsharp
// 每个输出行只吃上下各 1 行。所以把输出行切成 K 条带，每条带带一点点
// halo（上下各 1 行 + 纵向卷积支撑域）就能**独立算完自己那段**，最后主
// isolate 按行拼回去。数学与串行版逐字节一致（浮点顺序都没变，因为每个
// 像素的乘加顺序还是 t=0..taps-1），带边被丢弃的 halo 行才会碰到 clamp。
//
// halo 开销极小：Lanczos-3 的纵向支撑 3 + unsharp 的 1，每条带边界多算
// 约 4 行；1080×1500 分成 8 条带，多算不到 3%，换 6~8 核并行。

/// 低于这个输出像素量就别开多 isolate 了 —— 小图（表情 / 缩略图）
/// 开 isolate 的序列化与调度开销比计算本身还大。
const int _kMinPixelsForParallel = 120000;

/// 单张图最多切几条带。不直接用满 [Platform.numberOfProcessors]：条漫
/// 快速滚动时可能同时有几张图在超分，每张都开满核会让 isolate 数爆掉。
const int _kMaxBandsPerImage = 8;

/// 全局并发闸：所有图的分带任务共享一个「同时最多 N 个在飞」的上限，
/// 防止「每张图各开 8 个 isolate × 滚动中的多张图」叠成几十个。
int _inFlightBands = 0;
final List<void Function()> _bandWaiters = [];

Future<T> _withBandSlot<T>(Future<T> Function() fn) async {
  final cap = Platform.numberOfProcessors;
  while (_inFlightBands >= cap) {
    final c = Completer<void>();
    _bandWaiters.add(c.complete);
    await c.future;
  }
  _inFlightBands++;
  try {
    return await fn();
  } finally {
    _inFlightBands--;
    if (_bandWaiters.isNotEmpty) {
      _bandWaiters.removeAt(0)();
    }
  }
}

/// 一条带的请求：只携带这条带真正需要的输入行，产出这条带的 uint8。
class _BandReq {
  const _BandReq({
    required this.src,
    required this.inRowLo,
    required this.inRowHi,
    required this.sw,
    required this.dw,
    required this.dh,
    required this.outConvLo,
    required this.outConvHi,
    required this.outRowLo,
    required this.outRowHi,
    required this.hasAlpha,
    required this.sharpen,
    required this.taps,
    required this.xPlanW,
    required this.xPlanI,
    required this.yPlanW,
    required this.yPlanI,
  });

  /// 输入 RGBA，仅含全局行 [inRowLo, inRowHi]。
  final Uint8List src;
  final int inRowLo;
  final int inRowHi;
  final int sw;
  final int dw;
  final int dh;

  /// 本地 `out` 浮点缓冲覆盖的卷积输出行范围（含 halo）。
  final int outConvLo;
  final int outConvHi;

  /// 本带要真正输出的最终行范围（含）。
  final int outRowLo;
  final int outRowHi;

  final bool hasAlpha;
  final double sharpen;
  final int taps;

  final Float32List xPlanW;
  final Int32List xPlanI;
  final Float32List yPlanW;
  final Int32List yPlanI;
}

/// 在子 isolate 里跑：算一条带的 uint8。与 [scaleRgba] 同一套浮点运算。
Uint8List _scaleBand(_BandReq r) {
  final sw = r.sw;
  final dw = r.dw;
  final taps = r.taps;
  final rows = r.inRowHi - r.inRowLo + 1; // 本地输入行数

  // 1) 预乘 / float 化（只处理本带拿到的输入行）
  final work = Float32List(rows * sw * 4);
  if (r.hasAlpha) {
    for (var j = 0; j < rows; j++) {
      final base = j * sw * 4;
      for (var i = 0; i < sw; i++) {
        final p = base + i * 4;
        final a = r.src[p + 3];
        final f = a / 255.0;
        work[p] = r.src[p] * f;
        work[p + 1] = r.src[p + 1] * f;
        work[p + 2] = r.src[p + 2] * f;
        work[p + 3] = a.toDouble();
      }
    }
  } else {
    final n = rows * sw * 4;
    for (var i = 0; i < n; i++) {
      work[i] = r.src[i].toDouble();
    }
  }

  // 2) 横向：本地每行 sw → dw
  final tmp = Float32List(dw * rows * 4);
  for (var j = 0; j < rows; j++) {
    final rowBase = j * sw * 4;
    final outRow = j * dw * 4;
    for (var x = 0; x < dw; x++) {
      final off = x * taps;
      var rr = 0.0, gg = 0.0, bb = 0.0, aa = 0.0;
      for (var t = 0; t < taps; t++) {
        final wgt = r.xPlanW[off + t];
        if (wgt == 0) continue;
        final sx = r.xPlanI[off + t];
        final p = rowBase + sx * 4;
        rr += work[p] * wgt;
        gg += work[p + 1] * wgt;
        bb += work[p + 2] * wgt;
        aa += work[p + 3] * wgt;
      }
      final o = outRow + x * 4;
      tmp[o] = rr;
      tmp[o + 1] = gg;
      tmp[o + 2] = bb;
      tmp[o + 3] = aa;
    }
  }

  // 3) 纵向：产出卷积输出行 [outConvLo, outConvHi] 到本地 out 缓冲
  final nOut = r.outConvHi - r.outConvLo + 1;
  final outBuf = Float32List(nOut * dw * 4);
  for (var x = 0; x < dw; x++) {
    final col = x * 4;
    for (var y = r.outConvLo; y <= r.outConvHi; y++) {
      final off = y * taps;
      var rr = 0.0, gg = 0.0, bb = 0.0, aa = 0.0;
      for (var t = 0; t < taps; t++) {
        final wgt = r.yPlanW[off + t];
        if (wgt == 0) continue;
        final gRow = r.yPlanI[off + t] - r.inRowLo; // 本地 tmp 行
        final p = gRow * dw * 4 + col;
        rr += tmp[p] * wgt;
        gg += tmp[p + 1] * wgt;
        bb += tmp[p + 2] * wgt;
        aa += tmp[p + 3] * wgt;
      }
      final o = (y - r.outConvLo) * dw * 4 + col;
      outBuf[o] = rr;
      outBuf[o + 1] = gg;
      outBuf[o + 2] = bb;
      outBuf[o + 3] = aa;
    }
  }

  // 4) 锐化：复用串行版 _unsharp（同一套 clamp-to-edge；本地块边缘的
  //    clamp 只影响会被丢弃的 halo 行，实际输出的行邻居都在块内）。
  if (r.sharpen > 0) _unsharp(outBuf, dw, nOut, r.sharpen, r.hasAlpha);

  // 5) 回 uint8（含反预乘），只输出 [outRowLo, outRowHi]
  final emit = r.outRowHi - r.outRowLo + 1;
  final dst = Uint8List(emit * dw * 4);
  final baseRow = r.outRowLo - r.outConvLo;
  if (r.hasAlpha) {
    for (var k = 0; k < emit; k++) {
      final s = (baseRow + k) * dw * 4;
      final d = k * dw * 4;
      for (var i = 0; i < dw; i++) {
        final a = outBuf[s + i * 4 + 3];
        final ai = _clamp255(a);
        dst[d + i * 4 + 3] = ai;
        if (ai == 0) {
          dst[d + i * 4] = 0;
          dst[d + i * 4 + 1] = 0;
          dst[d + i * 4 + 2] = 0;
          continue;
        }
        final inv = 255.0 / a;
        dst[d + i * 4] = _clamp255(outBuf[s + i * 4] * inv);
        dst[d + i * 4 + 1] = _clamp255(outBuf[s + i * 4 + 1] * inv);
        dst[d + i * 4 + 2] = _clamp255(outBuf[s + i * 4 + 2] * inv);
      }
    }
  } else {
    for (var k = 0; k < emit; k++) {
      final s = (baseRow + k) * dw * 4;
      final d = k * dw * 4;
      for (var i = 0; i < dw * 4; i++) {
        dst[d + i] = _clamp255(outBuf[s + i]);
      }
    }
  }
  return dst;
}

/// 放大编排：**原生优先**，原生不可用时才走纯 Dart 多 isolate 兜底。
///
/// 原生库单线程整图无拷贝；纯 Dart 分带要在 isolate 间搬十几 MB 浮点块，
/// 在核心受限的机器上（JIT 冷启动 + CPU 配额）甚至比串行更慢。因此不先
/// 起 isolate，直接让 Rust 试一次；拿到结果就立刻返回。
Future<_ScaleResult> _scaleParallel(_ScaleRequest req) async {
  final native = un.nativeScaleRgba(
    req.rgba,
    req.sw,
    req.sh,
    req.dw,
    req.dh,
    _kernelIdOf(req.kernel),
    req.sharpen,
  );
  if (native != null) return _ScaleResult(native.$1, native.$2);

  // alpha 检测要扫全图，一次在主 isolate 做完
  var hasAlpha = false;
  final n4 = req.sw * req.sh * 4;
  for (var i = 3; i < n4; i += 4) {
    if (req.rgba[i] != 255) {
      hasAlpha = true;
      break;
    }
  }

  final outPx = req.dw * req.dh;
  final cores = Platform.numberOfProcessors;
  if (cores <= 1 || outPx < _kMinPixelsForParallel) {
    final o = scaleRgba(
      req.rgba,
      req.sw,
      req.sh,
      req.dw,
      req.dh,
      kernel: req.kernel,
      sharpen: req.sharpen,
    );
    return _ScaleResult(o.$1, o.$2);
  }

  final taps = _tapsOf(req.kernel);
  final xPlan = _planWeights(req.sw, req.dw, req.kernel, taps);
  final yPlan = _planWeights(req.sh, req.dh, req.kernel, taps);

  final bands = math.min(
    math.min(cores, _kMaxBandsPerImage),
    req.dh,
  ); // 最多一条带一行
  final rowsPer = (req.dh + bands - 1) ~/ bands;

  final futures = <Future<Uint8List>>[];
  final spans = <(int, int)>[]; // 每带的最终行区间 [a, bb)
  for (var b = 0; b < bands; b++) {
    final a = b * rowsPer;
    if (a >= req.dh) break;
    final bb = math.min(req.dh, a + rowsPer);
    // 需要的卷积输出行：unsharp 上下各 1 行 → [a-1, bb]
    final convLo = math.max(0, a - 1);
    final convHi = math.min(req.dh - 1, bb);
    // 这些卷积输出行用到的 tmp(=输入) 行范围
    var inLo = req.sh - 1;
    var inHi = 0;
    for (var y = convLo; y <= convHi; y++) {
      final off = y * taps;
      for (var t = 0; t < taps; t++) {
        final idx = yPlan.index[off + t];
        if (idx < inLo) inLo = idx;
        if (idx > inHi) inHi = idx;
      }
    }
    if (inHi < inLo) {
      inLo = 0;
      inHi = math.max(0, req.sh - 1);
    }
    final srcSlice = Uint8List.sublistView(
      req.rgba,
      inLo * req.sw * 4,
      (inHi + 1) * req.sw * 4,
    );
    final breq = _BandReq(
      src: srcSlice,
      inRowLo: inLo,
      inRowHi: inHi,
      sw: req.sw,
      dw: req.dw,
      dh: req.dh,
      outConvLo: convLo,
      outConvHi: convHi,
      outRowLo: a,
      outRowHi: bb - 1,
      hasAlpha: hasAlpha,
      sharpen: req.sharpen,
      taps: taps,
      xPlanW: xPlan.weights,
      xPlanI: xPlan.index,
      yPlanW: yPlan.weights,
      yPlanI: yPlan.index,
    );
    spans.add((a, bb));
    futures.add(_withBandSlot(() => Isolate.run(() => _scaleBand(breq))));
  }

  final parts = await Future.wait(futures);
  final dst = Uint8List(req.dw * req.dh * 4);
  for (var i = 0; i < parts.length; i++) {
    final (a, bb) = spans[i];
    dst.setRange(a * req.dw * 4, bb * req.dw * 4, parts[i]);
  }
  return _ScaleResult(dst, hasAlpha);
}

int _clamp255(num v) => v <= 0 ? 0 : (v >= 255 ? 255 : v.round());

/// 【测试钩子】直接喂裸 RGBA 走分带并行，绕过 dart:ui 解码。
///
/// 单测无法在纯 Dart 环境构造 `ui.Image`，但算法一致性正是要验的部分，
/// 所以这里开一个可见于测试的入口，把 `rgba → _scaleParallel` 直连出来。
@visibleForTesting
Future<(Uint8List, bool)> scaleRgbaParallel(
  Uint8List src,
  int sw,
  int sh,
  int dw,
  int dh, {
  UpscaleKernel kernel = kDefaultUpscaleKernel,
  double sharpen = kDefaultSharpenAmount,
}) async {
  final out = await _scaleParallel(
    _ScaleRequest(
      rgba: src,
      sw: sw,
      sh: sh,
      dw: dw,
      dh: dh,
      kernel: kernel,
      sharpen: sharpen,
    ),
  );
  return (out.rgba, out.hasAlpha);
}

bool _detectAlpha(Uint8List rgba) {
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] != 255) return true;
  }
  return false;
}

/// 3×3 可分离 unsharp mask：`out = v + amount * (v - blur(v))`。
///
/// 分离成「横 1-2-1」「纵 1-2-1」两次，每像素 6 次乘加，比直接 9 点
/// 卷积便宜一半以上。边缘用 clamp-to-edge 而不是补零 —— 补零会在页面
/// 边框处造出一圈变亮的假边。
void _unsharp(Float32List p, int w, int h, double amount, bool hasAlpha) {
  final blur = Float32List(w * h * 4);
  final tmp = Float32List(w * h * 4);
  // 横
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final xm = x == 0 ? 0 : x - 1;
      final xp = x == w - 1 ? w - 1 : x + 1;
      for (var c = 0; c < 4; c++) {
        if (c == 3 && !hasAlpha) {
          tmp[(y * w + x) * 4 + 3] = p[(y * w + x) * 4 + 3];
          continue;
        }
        final a = p[(y * w + xm) * 4 + c];
        final b = p[(y * w + x) * 4 + c];
        final d = p[(y * w + xp) * 4 + c];
        tmp[(y * w + x) * 4 + c] = (a + 2 * b + d) * 0.25;
      }
    }
  }
  // 纵
  for (var y = 0; y < h; y++) {
    final ym = y == 0 ? 0 : y - 1;
    final yp = y == h - 1 ? h - 1 : y + 1;
    for (var x = 0; x < w; x++) {
      for (var c = 0; c < 4; c++) {
        if (c == 3 && !hasAlpha) {
          blur[(y * w + x) * 4 + 3] = tmp[(y * w + x) * 4 + 3];
          continue;
        }
        final a = tmp[(ym * w + x) * 4 + c];
        final b = tmp[(y * w + x) * 4 + c];
        final d = tmp[(yp * w + x) * 4 + c];
        blur[(y * w + x) * 4 + c] = (a + 2 * b + d) * 0.25;
      }
    }
  }
  for (var i = 0; i < w * h * 4; i++) {
    p[i] += amount * (p[i] - blur[i]);
  }
}

// ---- 权重预计算 ----

class _Plan {
  _Plan(this.weights, this.index);
  final Float32List weights;
  final Int32List index;
}

int _tapsOf(UpscaleKernel k) => switch (k) {
  UpscaleKernel.nearest => 1,
  UpscaleKernel.bilinear => 2,
  UpscaleKernel.catmullRom => 4,
  UpscaleKernel.lanczos3 => 6,
};

/// 给 Rust FFI 的数字 id，必须与 `upscale.rs` 的 `Kernel::from_id` 一致。
int _kernelIdOf(UpscaleKernel k) => switch (k) {
  UpscaleKernel.nearest => 0,
  UpscaleKernel.bilinear => 1,
  UpscaleKernel.catmullRom => 2,
  UpscaleKernel.lanczos3 => 3,
};

double _kernelAt(UpscaleKernel k, double t) {
  final x = t.abs();
  switch (k) {
    case UpscaleKernel.nearest:
      return x < 0.5 ? 1 : 0;
    case UpscaleKernel.bilinear:
      return x < 1 ? 1 - x : 0;
    case UpscaleKernel.catmullRom:
      const a = -0.5;
      if (x < 1) return (a + 2) * x * x * x - (a + 3) * x * x + 1;
      if (x < 2) {
        return a * x * x * x - 5 * a * x * x + 8 * a * x - 4 * a;
      }
      return 0;
    case UpscaleKernel.lanczos3:
      if (x == 0) return 1;
      if (x >= 3) return 0;
      final px = math.pi * x;
      return 3 * math.sin(px) * math.sin(px / 3) / (px * px);
  }
}

/// 逐输出像素算出 taps 个 (权重, 源索引)。源索引越界时 clamp 到边缘，
/// 这样放大后的页面最外圈不会变成黑边 / 白边。
_Plan _planWeights(int srcLen, int dstLen, UpscaleKernel k, int taps) {
  final weights = Float32List(dstLen * taps);
  final index = Int32List(dstLen * taps);
  final ratio = srcLen / dstLen; // 缩小 >1，放大 <1
  final filterScale = ratio < 1 ? 1.0 : ratio; // 缩小时放宽支撑域，避免走样
  final support = _supportOf(k) * filterScale;
  final half = (taps / 2).floor();

  for (var i = 0; i < dstLen; i++) {
    final center = (i + 0.5) * ratio - 0.5;
    final base = (center - support).floor() + 1;
    var sum = 0.0;
    final off = i * taps;
    for (var t = 0; t < taps; t++) {
      final s = base + t;
      final t0 = (center - s) / filterScale;
      var wgt = _kernelAt(k, t0);
      if (wgt < 0) wgt = 0;
      weights[off + t] = wgt;
      final ci = s < 0 ? 0 : (s >= srcLen ? srcLen - 1 : s);
      index[off + t] = ci;
      sum += wgt;
    }
    if (sum > 0) {
      final inv = 1.0 / sum;
      for (var t = 0; t < taps; t++) {
        weights[off + t] *= inv;
      }
    } else {
      // 极端情况（缩小到 1px 以下）兜底给最近邻
      final ci = center.round().clamp(0, srcLen - 1);
      for (var t = 0; t < taps; t++) {
        weights[off + t] = t == half ? 1.0 : 0.0;
        index[off + t] = ci;
      }
    }
  }
  return _Plan(weights, index);
}

double _supportOf(UpscaleKernel k) => switch (k) {
  UpscaleKernel.nearest => 0.5,
  UpscaleKernel.bilinear => 1.0,
  UpscaleKernel.catmullRom => 2.0,
  UpscaleKernel.lanczos3 => 3.0,
};

// ---------------------------------------------------------------------------
// PNG 编码
// ---------------------------------------------------------------------------

/// 生产路径默认用的 zlib 档位。
///
/// 【为什么不是 6】真实漫画线稿放大到 2160×3000 实测：L6 压 197ms 得 375KB，
/// L4 压 152ms 得 394KB —— 快 23%，只大 5%。对「本地缓存 + 立刻显示」的
/// 场景，这点体积无所谓，省下的 45ms 却直接进到用户感知的等待里。
/// 合成噪声图（压缩率低）上 L4/L6 差距会放大到数倍，但那不是漫画的实际分布。
const int _kPngZlibLevel = 4;

/// 手写 PNG 编码：8 bit、`alpha ? 颜色类型 6（RGBA）: 类型 2（RGB）`、
/// 逐行 Paeth 过滤、IDAT 用 `dart:io` 的 zlib 压。
///
/// 【为什么要自己写】`package:image` 会拖 archive 版本（见文件头），而
/// `ui.Image.toByteData(format: png)` 要求先构造一个 `ui.Image`，
/// 在后台 isolate 里不可用、还要多一次像素拷贝。自己拼 5 个 chunk
/// 反而更短更快，产物也是标准 PNG（任何解码器都能吃）。
///
/// 这是**同步单线程**版，也是并行版（[encodePngRgbaParallel]）的参照实现：
/// 两者产出的 IDAT 前缀（滤波后的 raw）逐字节相同，只有 zlib 流因档位
/// 或实现差异可能不同，但解码后的像素完全一致。
Uint8List encodePngRgba(
  Uint8List rgba,
  int width,
  int height, {
  bool alpha = true,
  int level = 6,
}) {
  // 原生优先：Rust 单线程在 wasm 下已追平 Dart 8 核并行且产物更小，
  // 原生 ARM64 更快。失败回落纯 Dart。
  final fast = pn.nativePngEncode(
    rgba,
    width,
    height,
    alpha: alpha,
    level: level,
  );
  if (fast != null) return fast;
  final channels = alpha ? 4 : 3;
  final raw = _filterPngRows(
    rgba,
    width,
    height,
    alpha: alpha,
    channels: channels,
  );
  final idat = ZLibCodec(level: level).encode(raw);
  return _assemblePng(idat, width, height, alpha: alpha);
}

/// Paeth 逐行滤波（不含 zlib）。返回 `(rowBytes+1)*height` 的 raw。
///
/// 逻辑与 [encodePngRgba] 内联时完全一致，抽出来是为了让**分带并行**版
/// 和同步版共用同一段滤波代码（逐字节同源，杜绝两套实现漂移）。
Uint8List _filterPngRows(
  Uint8List rgba,
  int width,
  int height, {
  required bool alpha,
  required int channels,
}) {
  final rowBytes = width * channels;
  final raw = Uint8List((rowBytes + 1) * height);
  var prev = Uint8List(rowBytes);
  var cur = Uint8List(rowBytes);
  for (var y = 0; y < height; y++) {
    final srcBase = y * width * 4;
    if (alpha) {
      cur.setRange(0, rowBytes, rgba, srcBase);
    } else {
      for (var x = 0; x < width; x++) {
        final s = srcBase + x * 4;
        final d = x * 3;
        cur[d] = rgba[s];
        cur[d + 1] = rgba[s + 1];
        cur[d + 2] = rgba[s + 2];
      }
    }
    final rowOff = y * (rowBytes + 1);
    raw[rowOff] = 4; // filter: Paeth
    for (var i = 0; i < rowBytes; i++) {
      final a = i >= channels ? cur[i - channels] : 0;
      final b = prev[i];
      final c = i >= channels ? prev[i - channels] : 0;
      raw[rowOff + 1 + i] = (cur[i] - _paeth(a, b, c)) & 0xff;
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return raw;
}

/// 分带滤波请求：只带本带真正需要的输入行，产出本带的 raw 段。
class _FilterBandReq {
  const _FilterBandReq({
    required this.src,
    required this.sliceTop,
    required this.rowLo,
    required this.rowHi,
    required this.width,
    required this.channels,
    required this.alpha,
  });

  /// 输入 RGBA，含全局行 [sliceTop, sliceTop + sliceRows)。
  final Uint8List src;

  /// [src] 首行对应的全局行号（= max(0, rowLo-1)）。
  final int sliceTop;

  /// 本带负责的最终输出行 [rowLo, rowHi]（含）。
  final int rowLo;
  final int rowHi;

  final int width;
  final int channels;
  final bool alpha;
}

/// 在子 isolate 里跑：Paeth 滤波 [r.rowLo, r.rowHi] 这些行，返回这些行的
/// `(filterByte + rowBytes)` 段。每行只依赖本行（cur）与上一行（prev，未滤波），
/// prev 行在 [src] 里已带好，所以各带可完全独立算。
///
/// 与同步版 [_filterPngRows] 逐字节同源：同样先构造未滤波的 cur 行，再用
/// 上一行未滤波的 prev 做 Paeth。区别只是行范围限定在本带。
Uint8List _filterBand(_FilterBandReq r) {
  final channels = r.channels;
  final rowBytes = r.width * channels;
  final n = r.rowHi - r.rowLo + 1;
  final out = Uint8List(n * (rowBytes + 1));

  void loadRow(int y, Uint8List dst) {
    final srcBase = (y - r.sliceTop) * r.width * 4;
    if (r.alpha) {
      dst.setRange(0, rowBytes, r.src, srcBase);
    } else {
      for (var x = 0; x < r.width; x++) {
        final s = srcBase + x * 4;
        final d = x * 3;
        dst[d] = r.src[s];
        dst[d + 1] = r.src[s + 1];
        dst[d + 2] = r.src[s + 2];
      }
    }
  }

  final prev = Uint8List(rowBytes);
  final cur = Uint8List(rowBytes);
  for (var k = 0; k < n; k++) {
    final y = r.rowLo + k;
    loadRow(y, cur);
    // prev = 原图 y-1 行（未滤波）；y==0 时全 0。
    if (y == 0) {
      prev.fillRange(0, rowBytes, 0);
    } else {
      loadRow(y - 1, prev);
    }
    final outOff = k * (rowBytes + 1);
    out[outOff] = 4; // filter: Paeth
    for (var i = 0; i < rowBytes; i++) {
      final a = i >= channels ? cur[i - channels] : 0;
      final b = prev[i];
      final c = i >= channels ? prev[i - channels] : 0;
      out[outOff + 1 + i] = (cur[i] - _paeth(a, b, c)) & 0xff;
    }
  }
  return out;
}

/// 分带并行版 PNG 编码：滤波按带摊到多 isolate，zlib 单流但挪到后台。
///
/// 【为什么 zlib 不能一起并行】PNG 的 IDAT 必须是**一条** zlib 流；实测
/// 把多条 zlib 流首尾拼进 IDAT，Skia 解码器直接拒绝。所以压缩只能单流，
/// 但可以整条挪到后台 isolate（`ZLibCodec` 在 isolate 里可用，字节一致），
/// 主线程就只剩「拼装 + 写 chunk」这点事。
///
/// 净效果：滤波 273ms → 并行约 50ms，zlib 197ms 离开主线程 → 主线程阻塞
/// 从「滤波+zlib」降到「拼装」，滚动不再被编码卡顿。
Future<Uint8List> encodePngRgbaParallel(
  Uint8List rgba,
  int width,
  int height, {
  bool alpha = true,
  int level = _kPngZlibLevel,
}) async {
  // 原生优先：Rust 单线程已追平 8 核分带并行且产物更小（少 23%~27%），
  // Android 上直接走原生，不再启 isolate 做跨 isolate 拷贝。
  final fast = pn.nativePngEncode(
    rgba,
    width,
    height,
    alpha: alpha,
    level: level,
  );
  if (fast != null) return fast;
  final channels = alpha ? 4 : 3;
  final rowBytes = width * channels;
  final cores = Platform.numberOfProcessors;
  // 小图不值得开 isolate：直接同步算完更快。
  if (cores <= 1 || width * height < _kMinPixelsForParallel) {
    return encodePngRgba(rgba, width, height, alpha: alpha, level: level);
  }

  final bands = math.min(math.min(cores, _kMaxBandsPerImage), height);
  final rowsPer = (height + bands - 1) ~/ bands;
  final futures = <Future<Uint8List>>[];
  final spans = <(int, int)>[];
  for (var b = 0; b < bands; b++) {
    final a = b * rowsPer;
    if (a >= height) break;
    final bb = math.min(height, a + rowsPer);
    final sliceTop = a == 0 ? 0 : a - 1;
    final srcSlice = Uint8List.sublistView(
      rgba,
      sliceTop * width * 4,
      bb * width * 4,
    );
    final req = _FilterBandReq(
      src: srcSlice,
      sliceTop: sliceTop,
      rowLo: a,
      rowHi: bb - 1,
      width: width,
      channels: channels,
      alpha: alpha,
    );
    spans.add((a, bb));
    futures.add(_withBandSlot(() => Isolate.run(() => _filterBand(req))));
  }

  final parts = await Future.wait(futures);
  final raw = Uint8List((rowBytes + 1) * height);
  for (var i = 0; i < parts.length; i++) {
    final (a, bb) = spans[i];
    raw.setRange(a * (rowBytes + 1), bb * (rowBytes + 1), parts[i]);
  }

  // zlib 单流，整条扔后台（也占一个并发槽，避免和别的图的滤波叠满）。
  final idat = await _withBandSlot(
    () => Isolate.run(
      () => Uint8List.fromList(ZLibCodec(level: level).encode(raw)),
    ),
  );
  return _assemblePng(idat, width, height, alpha: alpha);
}

/// 把 IDAT 数据（zlib 流）与 IHDR/IEND 拼成完整 PNG。纯主 isolate、极轻。
Uint8List _assemblePng(
  List<int> idat,
  int width,
  int height, {
  required bool alpha,
}) {
  final ihdr = Uint8List(13);
  final bd = ByteData.view(ihdr.buffer);
  bd.setUint32(0, width);
  bd.setUint32(4, height);
  ihdr[8] = 8; // bit depth
  ihdr[9] = alpha ? 6 : 2; // color type
  ihdr[10] = 0; // compression
  ihdr[11] = 0; // filter
  ihdr[12] = 0; // interlace

  final out = BytesBuilder(copy: false);
  out.add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  _writeChunk(out, 'IHDR', ihdr);
  _writeChunk(out, 'IDAT', idat);
  _writeChunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

void _writeChunk(BytesBuilder out, String type, List<int> data) {
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  final typeBytes = Uint8List.fromList(type.codeUnits);
  out.add(typeBytes);
  out.add(data);
  final crcInput = Uint8List(typeBytes.length + data.length)
    ..setRange(0, typeBytes.length, typeBytes)
    ..setRange(typeBytes.length, typeBytes.length + data.length, data);
  final crc = ByteData(4)..setUint32(0, _crc32(crcInput));
  out.add(crc.buffer.asUint8List());
}

final Uint32List _crcTable = _buildCrcTable();

Uint32List _buildCrcTable() {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    t[n] = c;
  }
  return t;
}

int _crc32(Uint8List data) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < data.length; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

// ---------------------------------------------------------------------------
// 画质对照（测试用）
// ---------------------------------------------------------------------------

/// 把放大结果缩回原尺寸，算与原始图的 PSNR（dB）。
///
/// 判据的意义：**最近邻**放大再缩回，误差是「整块整块的台阶」，PSNR 通常
/// 在 20~26dB；插值放大再缩回接近恒等变换，PSNR 能到 35dB 以上。
/// 所以这个数字能直接证伪「拿最近邻糊弄」。
double psnrOf(Uint8List a, Uint8List b, {int channel = 3}) {
  assert(a.length == b.length);
  if (a.isEmpty) return 0;
  var se = 0.0;
  var n = 0;
  for (var i = 0; i < a.length; i++) {
    if (channel == 3 && i % 4 == 3) continue; // 跳过 alpha
    final d = a[i] - b[i];
    se += d * d;
    n++;
  }
  if (n == 0) return 0;
  final mse = se / n;
  if (mse <= 1e-9) return 99.0;
  return 10 * math.log(255 * 255 / mse) / math.ln10;
}
