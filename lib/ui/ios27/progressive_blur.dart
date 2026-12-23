import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../glass/glass_surface.dart';

/// 纵向趟渐隐曲线上移的偏移（dp）。
///
/// 只移动「满模糊 → 透明」的渐隐曲线：顶部实打实盖住，底部透明区提前收完。
/// 采样坐标保持原位；compose 中间快照的 1px 透明 padding 在 shader 里
/// 通过把采样 UV 夹到有效内容区解决，不再靠移动采样绕开。
const double kProgressiveBlurUpShift = 18.0;

/// 全局共享的渐进模糊着色器程序。
///
/// 页面自己的 [ProgressiveBlurBand] 和封面 Hero 飞行层共用这套参数，
/// 避免出现两种模糊半径或两套渐隐曲线。
class ProgressiveBlurProgram {
  ProgressiveBlurProgram._();

  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  static ui.FragmentProgram? get loaded => _program;

  static Future<ui.FragmentProgram?> load() {
    final ready = _program;
    if (ready != null) return Future<ui.FragmentProgram?>.value(ready);
    final pending = _loading;
    if (pending != null) return pending.then((_) => _program);
    final future = () async {
      try {
        _program = await ui.FragmentProgram.fromAsset(
          'shaders/glass_progressive_blur.frag',
        );
      } catch (_) {
        // 加载失败交给调用方重试 / 退回引擎高斯。
      }
      if (_program == null) _loading = null;
    }();
    _loading = future;
    return future.then((_) => _program);
  }
}

/// 一次构建好的渐进模糊过滤器；[dispose] 释放它独占的两个 shader 实例。
///
/// 和 1.34.156 一致：横向、纵向各一个 shader，用
/// `ImageFilter.compose(outer: 纵向, inner: 横向)` 串起来（单层
/// BackdropFilter，底部渐隐才会正常透出原内容）。
class ProgressiveBlurBuiltFilter {
  ProgressiveBlurBuiltFilter({
    required this.filter,
    required this.horizontalShader,
    required this.verticalShader,
  });

  final ui.ImageFilter filter;
  final ui.FragmentShader horizontalShader;
  final ui.FragmentShader verticalShader;

  void dispose() {
    horizontalShader.dispose();
    verticalShader.dispose();
  }
}

/// 按 (sigma, bandHeight, dpr) 构建两趟可分离高斯：
/// 每趟中心 1 点 + 正负各 5 点、步距 0.355σ、覆盖 ±1.775σ（与旧版
/// 19 点 × 6px 的 ±54px 范围基本一致）；权重按高斯 exp(-d² / 2σ²)
/// 在 Dart 侧算好传进着色器；纵向趟按带高 0.42 → 1.0 做 alpha 渐隐。
/// 纵向趟另外把渐隐曲线上移 [kProgressiveBlurUpShift]，
/// 采样坐标不动，模糊内容保持和页面内容对齐。
///
/// 采样数从 19 降到 11（纹理读取少约 42%），真实界面截图上与原核
/// PSNR≈42dB，肉眼无差；顶部模糊在滑动期间的 GPU 开销明显下降。
///
/// 返回 null 表示着色器尚未就绪或当前后端用不了 `ImageFilter.shader`。
ProgressiveBlurBuiltFilter? buildProgressiveBlurFilter({
  required double sigma,
  required double bandHeight,
  required double dpr,
  ui.FragmentProgram? program,
}) {
  final prog = program ?? ProgressiveBlurProgram.loaded;
  if (prog == null || !ui.ImageFilter.isShaderFilterSupported) return null;

  final sigmaPx = math.max(sigma * dpr, 0.5);
  final bandPx = bandHeight * dpr;

  const taps = 5;
  // 0.355σ 使 5 个采样点恰好覆盖 ±1.775σ（旧版 ±1.8σ）；
  // 离散核的有效方差也与旧 19 点核差不到 2%。
  final step = sigmaPx * 0.355;
  final weights = List<double>.filled(taps, 0);
  var weightSum = 1.0; // 中心点权重 = 1
  for (var i = 0; i < taps; i++) {
    final d = (i + 1) * step;
    final w = math.exp(-(d * d) / (2 * sigmaPx * sigmaPx));
    weights[i] = w;
    weightSum += 2 * w;
  }
  final invW = 1.0 / weightSum;

  final horizontalShader = prog.fragmentShader();
  final verticalShader = prog.fragmentShader();
  try {
    void configure(ui.FragmentShader shader, double vertical) {
      // uniform 顺序：uSize(vec2, 0-1 引擎注入) → uBand(2) → uStep(3)
      // → uW1..uW5(4..8) → uInvW(9) → uVertical(10) → uShift(11)
      // → uInput(sampler 0)。
      shader.setFloat(2, bandPx);
      shader.setFloat(3, step);
      for (var i = 0; i < taps; i++) {
        shader.setFloat(4 + i, weights[i]);
      }
      shader.setFloat(9, invW);
      shader.setFloat(10, vertical);
      // 只偏移纵向趟的渐隐坐标（shader 里 fadeCoord.y += uShift），
      // 采样 coord 不动，避免模糊内容整体错位偏上。
      shader.setFloat(11, vertical > 0.5 ? kProgressiveBlurUpShift * dpr : 0.0);
    }

    configure(horizontalShader, 0.0);
    configure(verticalShader, 1.0);
    final filter = ui.ImageFilter.compose(
      outer: ui.ImageFilter.shader(verticalShader),
      inner: ui.ImageFilter.shader(horizontalShader),
    );
    return ProgressiveBlurBuiltFilter(
      filter: filter,
      horizontalShader: horizontalShader,
      verticalShader: verticalShader,
    );
  } catch (_) {
    horizontalShader.dispose();
    verticalShader.dispose();
    return null;
  }
}

/// 顶部渐进模糊带（等效 1.34.156 模糊范围，纵向趟整体上移一点）：
/// 两趟可分离高斯，纵向按带高 0.42 → 1.0 渐隐到透明。
class ProgressiveBlurBand extends StatefulWidget {
  final double height;

  /// 高斯 sigma（dp）。v1.23.29 起固定 10。
  final double sigma;

  /// 仅用于渐隐的延展区（着色器未就绪时的兜底裁切）。
  final double fadeExtent;

  /// false = 完全不画，整帧不产生离屏。
  final bool enabled;

  const ProgressiveBlurBand({
    super.key,
    required this.height,
    this.sigma = 10,
    this.fadeExtent = 0,
    this.enabled = true,
  });

  @override
  State<ProgressiveBlurBand> createState() => _ProgressiveBlurBandState();
}

class _ProgressiveBlurBandState extends State<ProgressiveBlurBand> {
  ProgressiveBlurBuiltFilter? _built;

  /// `ImageFilter` 没有值相等，新建一个就是一个新对象，`BackdropFilter` 会
  /// 当成换了滤镜 → 重新分配离屏缓冲 + 重跑整条链。按 (sigma, 带高) 缓存。
  (bool, double, double, double)? _key;

  /// 本实例已经重试过几次（见 [_load] 的失败分支）。
  int _tries = 0;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    GlassQuality.revision.addListener(_onQuality);
    if (ui.ImageFilter.isShaderFilterSupported) _load();
  }

  void _onQuality() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final prog = await ProgressiveBlurProgram.load();
    if (!mounted) return;
    if (prog == null) {
      if (_tries < 2) {
        _tries++;
        _retryTimer?.cancel();
        _retryTimer = Timer(Duration(milliseconds: 400 * _tries), () {
          _retryTimer = null;
          if (mounted) _load();
        });
      }
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _retryTimer = null;
    GlassQuality.revision.removeListener(_onQuality);
    _built?.dispose();
    _built = null;
    super.dispose();
  }

  ProgressiveBlurBuiltFilter? _buildBuilt(double dpr) {
    final h = widget.height;
    final prog = ProgressiveBlurProgram.loaded;
    final ready = prog != null && ui.ImageFilter.isShaderFilterSupported;

    final key = (ready, widget.sigma, h, dpr);
    if (_key == key) return _built;
    _key = key;
    _built?.dispose();
    _built = null;
    if (!ready) return null;

    _built = buildProgressiveBlurFilter(
      sigma: widget.sigma,
      bandHeight: h,
      dpr: dpr,
      program: prog,
    );
    return _built;
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.height;
    if (!widget.enabled || !h.isFinite || h <= 0) {
      return SizedBox(height: h.isFinite ? h : 0, width: double.infinity);
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final built = _buildBuilt(dpr);
    if (built != null) {
      // 1.34.156 的单层 BackdropFilter + compose；不能拆成两层顺序
      // BackdropFilter——第一层不透明模糊会留在画面上，底部就透不出来了。
      return SizedBox(
        height: h,
        width: double.infinity,
        child: ClipRect(
          child: BackdropFilter(
            filter: built.filter,
            // 1/255 的黑只用于确保 BackdropFilterLayer 有绘制指令。
            child: const ColoredBox(color: Color(0x01000000)),
          ),
        ),
      );
    }

    // 着色器未就绪 / 后端不支持时的兜底：和旧版一样用引擎高斯并裁掉
    // 底部渐隐延展区。
    return SizedBox(
      height: h,
      width: double.infinity,
      child: Padding(
        padding: EdgeInsets.only(bottom: widget.fadeExtent),
        child: ClipRect(
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(
              sigmaX: widget.sigma,
              sigmaY: widget.sigma,
              tileMode: TileMode.clamp,
            ),
            child: const ColoredBox(color: Color(0x01000000)),
          ),
        ),
      ),
    );
  }
}
