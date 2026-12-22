/// 液态玻璃底层：GPU 片元着色器实现的折射 / 色散 / 边缘高光。
///
/// 与 Kyant0/Backdrop（Apache-2.0）的 AGSL 一一对应：
///   · `glass_realtime.frag`      ← RoundedRectRefraction[WithDispersion]
///   · `glass_highlight.frag` ← DefaultHighlightShaderString
/// SDF、circleMap、法线、7 通道色散权重逐行照抄，不再用顶点网格近似。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 着色器程序缓存。程序只编一次，每个玻璃面持有自己的 shader 实例。
class GlassShaders {
  GlassShaders._();

  static ui.FragmentProgram? _realtime;
  static ui.FragmentProgram? _highlight;
  static ui.FragmentProgram? _water;
  static ui.FragmentProgram? _drop;
  static Future<void>? _loading;

  static bool get isReady => _realtime != null && _highlight != null;

  /// 幂等加载。失败时保持 [isReady] == false，玻璃退回纯色托底。
  static Future<void> ensure() {
    final pending = _loading;
    if (pending != null) return pending;
    final f = _load();
    _loading = f;
    return f;
  }

  static Future<void> _load() async {
    try {
      final realtime = await ui.FragmentProgram.fromAsset(
        'shaders/glass_realtime.frag',
      );
      final highlight = await ui.FragmentProgram.fromAsset(
        'shaders/glass_highlight.frag',
      );
      _realtime = realtime;
      _highlight = highlight;
    } catch (_) {
      _loading = null;
    }
    // 水膜着色器独立加载：它只给 Dock 选择器用，失败也只影响那一个水滴。
    try {
      _water = await ui.FragmentProgram.fromAsset('shaders/glass_water.frag');
    } catch (_) {}
    // 水滴的第二层：折射页面内容（backdrop 由引擎每帧注入）。
    try {
      _drop = await ui.FragmentProgram.fromAsset('shaders/glass_drop.frag');
    } catch (_) {}
  }

  static ui.FragmentShader? newRealtime() => _realtime?.fragmentShader();

  static ui.FragmentShader? newHighlight() => _highlight?.fragmentShader();

  /// 水膜着色器：采样显式传入的图标图，坐标完全由调用方算。
  static ui.FragmentShader? newWater() => _water?.fragmentShader();

  static bool get isWaterReady => _water != null;

  /// 页面折射层：采样源由 `BackdropFilter` 每帧注入。
  static ui.FragmentShader? newDrop() => _drop?.fragmentShader();

  static bool get isDropReady => _drop != null;
}

/// 折射数学。全部静态，便于单测直接断言（与着色器里的公式同值）。
class LensMath {
  LensMath._();

  static double hypot(double a, double b) => math.sqrt(a * a + b * b);

  /// 圆角矩形有符号距离：内部为负、外部为正。
  static double sdRoundedRect(
    double x,
    double y,
    double halfWidth,
    double halfHeight,
    double radius,
  ) {
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final cx = x.abs() - (halfWidth - r);
    final cy = y.abs() - (halfHeight - r);
    final outside = hypot(math.max(cx, 0.0), math.max(cy, 0.0)) - r;
    final inside = math.min(math.max(cx, cy), 0.0);
    return outside + inside;
  }

  /// SDF 梯度。外部按归一化法线；内部退化成象限轴向单位向量（与原实现一致，
  /// 这样内部高光强度恒为 |cos(45°)|，玻璃整体被均匀提亮）。
  static Offset sdGradient(
    double x,
    double y,
    double halfWidth,
    double halfHeight,
    double radius,
  ) {
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final cx = x.abs() - (halfWidth - r);
    final cy = y.abs() - (halfHeight - r);
    final sx = x >= 0 ? 1.0 : -1.0;
    final sy = y >= 0 ? 1.0 : -1.0;
    if (cx >= 0 || cy >= 0) {
      final vx = math.max(cx, 0.0);
      final vy = math.max(cy, 0.0);
      final len = hypot(vx, vy);
      if (len == 0) return Offset(sx, 0);
      return Offset(sx * vx / len, sy * vy / len);
    }
    final gx = cx >= cy ? 1.0 : 0.0;
    return Offset(sx * gx, sy * (1.0 - gx));
  }

  /// 球面映射：x=0 时 0，x=1 时 1，但斜率在边缘陡然上升。
  static double circleMap(double x) {
    final t = x.clamp(0.0, 1.0);
    return 1.0 - math.sqrt(math.max(0.0, 1.0 - t * t));
  }

  /// 像素相对采样点的位移（逻辑像素）。
  static Offset displacement({
    required double x,
    required double y,
    required double halfWidth,
    required double halfHeight,
    required double radius,
    required double refractionHeight,
    required double refractionAmount,
    double depthEffect = 0,
  }) {
    if (refractionHeight <= 0 || refractionAmount <= 0) return Offset.zero;
    final r = math.min(radius, math.min(halfWidth, halfHeight));
    final sd = sdRoundedRect(x, y, halfWidth, halfHeight, r);
    if (-sd >= refractionHeight) return Offset.zero;
    final depth = math.min(sd, 0.0);
    final t = 1.0 - (-depth) / refractionHeight;
    final d = -circleMap(t) * refractionAmount;

    final gradRadius = math.min(r * 1.5, math.min(halfWidth, halfHeight));
    var g = sdGradient(x, y, halfWidth, halfHeight, gradRadius);
    if (depthEffect != 0) {
      final len = hypot(x, y);
      if (len > 0) {
        g = Offset(g.dx + depthEffect * x / len, g.dy + depthEffect * y / len);
      }
    }
    final gl = hypot(g.dx, g.dy);
    if (gl == 0) return Offset.zero;
    return Offset(d * g.dx / gl, d * g.dy / gl);
  }

  /// 色散强度：四角为极值、边中为零，正负决定该角的彩虹朝向。
  static double dispersionIntensity({
    required double x,
    required double y,
    required double halfWidth,
    required double halfHeight,
  }) {
    final denom = math.max(1e-3, halfWidth * halfHeight);
    return (x * y) / denom;
  }

  /// 轮廓高光强度：沿法线与入射方向点积的绝对值取 falloff 次幂。
  static double highlightIntensity({
    required double x,
    required double y,
    required double halfWidth,
    required double halfHeight,
    required double radius,
    required double angleRadians,
    required double falloff,
  }) {
    final gradRadius = math.min(radius * 1.5, math.min(halfWidth, halfHeight));
    final g = sdGradient(x, y, halfWidth, halfHeight, gradRadius);
    final d = g.dx * math.cos(angleRadians) + g.dy * math.sin(angleRadians);
    return math.pow(d.abs(), math.max(0.01, falloff)).toDouble();
  }

  /// 色散的 7 个采样倍率（相对基础位移），从红到紫。
  static const List<double> dispersionOffsets = <double>[
    1.0,
    2.0 / 3.0,
    1.0 / 3.0,
    0.0,
    -1.0 / 3.0,
    -2.0 / 3.0,
    -1.0,
  ];
}

/// 轮廓高光参数（对齐 Highlight.Default）。
@immutable
class GlassHighlight {
  final Color color;

  /// 光从哪个方向来（度）。默认 45°。
  final double angleDegrees;

  /// 越大越集中在迎光侧。
  final double falloff;

  final BlendMode blendMode;

  /// 描边宽度（dp）。原实现 0.5dp 再在绘制时 ×2。
  final double width;

  final double alpha;

  /// 背光侧强度：1 = 四周等亮（旧观感），0.4 = 上亮下暗（双峰高光）。
  final double backFill;

  const GlassHighlight({
    this.color = const Color(0x80FFFFFF),
    this.angleDegrees = 45,
    this.falloff = 1,
    this.blendMode = BlendMode.plus,
    this.width = 0.5,
    this.alpha = 1,
    this.backFill = 1,
  });

  GlassHighlight copyWith({Color? color, double? alpha, double? width}) =>
      GlassHighlight(
        color: color ?? this.color,
        angleDegrees: angleDegrees,
        falloff: falloff,
        blendMode: blendMode,
        width: width ?? this.width,
        alpha: alpha ?? this.alpha,
        backFill: backFill,
      );

  static const GlassHighlight none = GlassHighlight(color: Color(0x00000000));

  @override
  bool operator ==(Object other) =>
      other is GlassHighlight &&
      other.color == color &&
      other.angleDegrees == angleDegrees &&
      other.falloff == falloff &&
      other.blendMode == blendMode &&
      other.width == width &&
      other.alpha == alpha &&
      other.backFill == backFill;

  @override
  int get hashCode => Object.hash(
    color,
    angleDegrees,
    falloff,
    blendMode,
    width,
    alpha,
    backFill,
  );
}

/// 内阴影参数（对齐 InnerShadow.Default：默认从顶部往下压）。
@immutable
class GlassInnerShadow {
  final double radius;
  final Offset offset;
  final Color color;
  final double alpha;

  const GlassInnerShadow({
    this.radius = 12,
    this.offset = const Offset(0, 6),
    this.color = const Color(0xFF000000),
    this.alpha = 1,
  });

  static const GlassInnerShadow none = GlassInnerShadow(alpha: 0);

  @override
  bool operator ==(Object other) =>
      other is GlassInnerShadow &&
      other.radius == radius &&
      other.offset == offset &&
      other.color == color &&
      other.alpha == alpha;

  @override
  int get hashCode => Object.hash(radius, offset, color, alpha);
}
