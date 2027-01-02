/// iOS 27 设计令牌：系统色、连续曲率、排版、材质、动效。
///
/// 放在 core 层，供 `core/theme.dart` 与所有 `ui/` 页面共用。
/// 这里只描述「系统界面长什么样」，不含任何业务逻辑；安卓平台适配
/// （状态栏 / 导航栏 / 返回逻辑）由 main.dart 与原生层负责。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// 系统色板（浅色 / 暗色）。
///
/// 对齐 iOS 系统设置 / 通知中心那套低饱和系统色：
/// 背景是「分组灰」，卡片是近白，文字分三级，强调色是柔和蓝，
/// 没有高饱和渐变与品牌色。暗色用黑蓝 + 低饱和强调色保持通透。
class Ios27Colors {
  const Ios27Colors._();

  // 配色对齐 Glasmio / iOS 27 Liquid Glass：分组灰底 + 纯白卡片 + 系统蓝。
  // 底色不再渐变：玻璃需要一张稳定的分组底，模糊与折射才有参照物。
  static const Map<String, Color> light = <String, Color>{
    /// 页面底色（Glasmio groupedBackground）
    'bg': Color(0xFFF2F2F7),
    // 渐变已废弃，保留同值让旧页面平滑过渡（flat）
    'bgEnd': Color(0xFFF2F2F7),

    /// 卡片 / 列表容器 / 浮起面板
    'surface': Color(0xFFFFFFFF),

    /// 次级填充：分段轨道、输入框、卡片内嵌块
    'surfaceAlt': Color(0xFFE9E9EE),
    'ink': Color(0xFF000000),
    'inkSoft': Color(0xFF6E6E73),
    'inkFaint': Color(0xFFB0B0B5),
    'line': Color(0xFFE6E6E6),

    /// 主色：iOS 系统蓝（Glasmio 默认 colorScheme primary）
    'accent': Color(0xFF0088FF),
    'accentSoft': Color(0xFFD6EAFF),
    'danger': Color(0xFFFF383C),
  };

  static const Map<String, Color> dark = <String, Color>{
    'bg': Color(0xFF000000),
    'bgEnd': Color(0xFF000000),
    'surface': Color(0xFF1C1C1E),
    'surfaceAlt': Color(0xFF2C2C2E),
    'ink': Color(0xFFFFFFFF),
    'inkSoft': Color(0xFFB3B3B8),
    'inkFaint': Color(0xFF6E6E73),
    'line': Color(0xFF3A3A3C),
    'accent': Color(0xFF0091FF),
    'accentSoft': Color(0xFF0A2A44),
    'danger': Color(0xFFFF4245),
  };

  /// 玻璃底色：Glasmio container（浅 #F8F8FA 64% / 深 #1C1C1E 54%）。
  static const Color glassLight = Color(0xA3F8F8FA);
  static const Color glassDark = Color(0x8A1C1C1E);

  /// 顶部高光（材质迎光的那条边）
  static const Color glossLight = Color(0x59FFFFFF);
  static const Color glossDark = Color(0x2BFFFFFF);

  /// 液态玻璃折射高光：一条锐利迎光边 + 一点冷色背光。
  static const Color specularLight = Color(0x66FFFFFF);
  static const Color specularDark = Color(0x33FFFFFF);
  static const Color causticLight = Color(0x0F0088FF);
  static const Color causticDark = Color(0x143A5C80);

  /// 浮层遮罩：浅色 20% / 深色 48%，与 Glasmio 的 Alert/Sheet 暗化一致。
  static const Color scrim = Color(0x33000000);

  /// 图标容器底色：主色淡淡的底
  static const Color iconTintLight = Color(0xFFE5F2FF);
  static const Color iconTintDark = Color(0xFF0E2A40);

  /// 开关打开：固定系统绿，不随主题强调色变化。
  static const Color switchGreenLight = Color(0xFF34C759);
  static const Color switchGreenDark = Color(0xFF30D158);

  /// 语义状态色（浅 / 深）：全应用「进行中 / 完成 / 受阻 / 失败」等状态统一取这组，
  /// 页面不再各自写死 0xFF2A7BE4 / 0xFF2E9E5B / 0xFFB4762B / 0xFFFF3B30。
  static const Color successLight = Color(0xFF2E9E5B);
  static const Color successDark = Color(0xFF30D158);
  static const Color warningLight = Color(0xFFB4762B);
  static const Color warningDark = Color(0xFFFF9F0A);
  static const Color infoLight = Color(0xFF2A7BE4);
  static const Color infoDark = Color(0xFF64A8FF);
}

/// Apple 圆角规范：超椭圆 squircle（exponent = 5）+ 固定系统档位。
///
/// 「苹果的那个度数」有两层含义，这里都钉死：
/// 1. 形状不是圆弧也不是 Flutter 的近似，而是 **n = 5 的超椭圆**，
///    直线与角部曲率连续（Apple 的 continuous corner curvature / squircle）；
/// 2. 半径取 Apple 系统档位，图标容器按 **短边 × 0.2237**（App 图标的圆角比例）。
///
/// 所有卡片、按钮、图标容器、封面、sheet、胶囊都走同一个 `shape()`，
/// 不允许任何页面自己写 `BorderRadius.circular(任意值)`。
class AppleSquircle {
  const AppleSquircle._();

  /// 超椭圆指数：Apple 图标轮廓用的是 5 次方（圆弧为 2 次方）。
  static const double exponent = 5.0;

  /// App 图标圆角占边长的比例（Apple squircle 的经验值 ≈ 22.37%）。
  static const double cornerRatio = 0.2237;

  /// 组件圆角档位：图标 8 / 标签与单元 16 / 卡片 26 /
  /// 菜单与弹窗 34 / 弹层 32（对齐校园跑 32pt 超椭圆）/ Dock 32 不动。
  static const double icon = 8;
  static const double chip = 16;
  static const double cell = 16;
  static const double card = 26;
  static const double menu = 34;
  static const double alert = 34;

  /// 底部 Dock 栏：高度一半（62dp → 31dp），连续曲率 squircle。
  static const double dock = 32;
  static const double sheet = 32;
  static const double sheetBottom = 32;

  /// 给定短边，返回 Apple 比例圆角（图标容器、封面缩略图用）。
  static double radiusFor(double shortSide) => shortSide * cornerRatio;

  static OutlinedBorder shape(double radius, {bool topOnly = false}) =>
      AppleSquircleBorder(radius: radius, exponent: exponent, topOnly: topOnly);
}

/// n 次方超椭圆圆角矩形。四段角弧按
/// `x = r·sgn(cosθ)|cosθ|^(2/n)`、`y = r·sgn(sinθ)|sinθ|^(2/n)` 采样，
/// 圆弧（n=2）会退化成普通圆角，n=5 即 Apple 的 squircle。
///
/// 路径按 `(rect, 半径, topOnly)` 记忆化（见 [_path]）：这条路径要采
/// 52 个点、每个点两次 `pow`，而书架一屏二十格封面滚动时每帧都要求一次。
class _PathKey {
  const _PathKey(this.rect, this.corners, this.exponent);

  final Rect rect;
  final BorderRadius corners;
  final double exponent;

  @override
  bool operator ==(Object other) =>
      other is _PathKey &&
      other.corners == corners &&
      other.exponent == exponent &&
      other.rect == rect;

  @override
  int get hashCode => Object.hash(rect, corners, exponent);
}

class AppleSquircleBorder extends OutlinedBorder {
  const AppleSquircleBorder({
    super.side,
    this.radius = AppleSquircle.cell,
    this.exponent = AppleSquircle.exponent,
    this.topOnly = false,
    this.corners,
  });

  final double radius;
  final double exponent;
  final bool topOnly;
  final BorderRadius? corners;

  static double _signedPow(double v, double p) =>
      v == 0 ? 0 : (v > 0 ? 1 : -1) * math.pow(v.abs(), p).toDouble();

  BorderRadius resolved(Size size) {
    final all = corners ?? BorderRadius.all(Radius.circular(radius));
    final limit = math.max(0.0, size.shortestSide / 2);
    Radius fit(Radius r) => Radius.elliptical(
      r.x.clamp(0.0, limit), r.y.clamp(0.0, limit),
    );
    return BorderRadius.only(
      topLeft: fit(all.topLeft), topRight: fit(all.topRight),
      bottomLeft: topOnly ? Radius.zero : fit(all.bottomLeft),
      bottomRight: topOnly ? Radius.zero : fit(all.bottomRight),
    );
  }

  static final _pathCache = <_PathKey, Path>{};

  Path _path(Rect rect, [double inset = 0]) {
    final box = rect.deflate(inset);
    if (box.isEmpty) return Path();
    final outer = resolved(rect.size);
    final radii = inset == 0 ? outer : Ios27Radii.insetCorners(
      outer, EdgeInsets.all(inset), size: box.size, minimum: 0,
    );
    final key = _PathKey(box, radii, exponent);
    final cached = _pathCache[key];
    if (cached != null) return cached;
    if (_pathCache.length >= 96) _pathCache.clear();
    final path = Path()..moveTo(box.left + radii.topLeft.x, box.top);
    void corner(Offset point, Radius r, int sx, int sy, int quadrant) {
      final cx = point.dx - sx * r.x;
      final cy = point.dy - sy * r.y;
      for (var i = 0; i <= 12; i++) {
        final angle = (quadrant + i / 12) * math.pi / 2;
        path.lineTo(
          cx + r.x * _signedPow(math.cos(angle), 2 / exponent),
          cy + r.y * _signedPow(math.sin(angle), 2 / exponent),
        );
      }
    }
    corner(box.topRight, radii.topRight, 1, -1, -1);
    corner(box.bottomRight, radii.bottomRight, 1, 1, 0);
    corner(box.bottomLeft, radii.bottomLeft, -1, 1, 1);
    corner(box.topLeft, radii.topLeft, -1, -1, 2);
    return _pathCache[key] = path..close();
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _path(rect, side.strokeInset);

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    TextDirection? textDirection,
    BoxShape shape = BoxShape.rectangle,
    BorderRadius? borderRadius,
  }) {
    if (side == BorderSide.none || side.width <= 0) return;
    canvas.drawPath(
      _path(rect, -side.strokeOffset / 2),
      Paint()
        ..color = side.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = side.width,
    );
  }

  @override
  OutlinedBorder copyWith({
    BorderSide? side,
    double? radius,
    double? exponent,
    bool? topOnly,
  }) => AppleSquircleBorder(
    corners: corners,
    side: side ?? this.side,
    radius: radius ?? this.radius,
    exponent: exponent ?? this.exponent,
    topOnly: topOnly ?? this.topOnly,
  );

  @override
  ShapeBorder scale(double t) => AppleSquircleBorder(
    corners: corners == null ? null : corners! * t,
    side: side.scale(t),
    radius: radius * t,
    exponent: exponent,
    topOnly: topOnly,
  );

  BorderRadius? _interpolate(AppleSquircleBorder other, double t) =>
      corners == null && other.corners == null ? null : BorderRadius.lerp(
        corners ?? BorderRadius.all(Radius.circular(radius)),
        other.corners ?? BorderRadius.all(Radius.circular(other.radius)), t);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is AppleSquircleBorder) {
      return AppleSquircleBorder(
        side: BorderSide.lerp(a.side, side, t),
        corners: a._interpolate(this, t),
        radius: a.radius + (radius - a.radius) * t,
        exponent: a.exponent + (exponent - a.exponent) * t,
        topOnly: t < 0.5 ? a.topOnly : topOnly,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is AppleSquircleBorder) {
      return AppleSquircleBorder(
        side: BorderSide.lerp(side, b.side, t),
        corners: _interpolate(b, t),
        radius: radius + (b.radius - radius) * t,
        exponent: exponent + (b.exponent - exponent) * t,
        topOnly: t < 0.5 ? topOnly : b.topOnly,
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  int get hashCode => Object.hash(side, radius, exponent, topOnly, corners);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppleSquircleBorder &&
          other.side == side &&
          other.corners == corners &&
          other.radius == radius &&
          other.exponent == exponent &&
          other.topOnly == topOnly;

  @override
  String toString() =>
      'AppleSquircleBorder(r=$radius, n=$exponent, topOnly=$topOnly)';
}

/// 统一圆角入口：所有组件读这一组 Apple 档位。
class Ios27Radii {
  const Ios27Radii._();

  static const double xs = AppleSquircle.icon;
  static const double sm = AppleSquircle.chip;
  static const double md = AppleSquircle.cell;
  static const double lg = AppleSquircle.card;

  /// 底部 Dock 栏 31pt 连续圆角。
  static const double dock = AppleSquircle.dock;
  static const double xl = AppleSquircle.sheet;
  static const double menu = AppleSquircle.menu;
  static const double alert = AppleSquircle.alert;
  static const double sheetBottom = AppleSquircle.sheetBottom;
  static const double pill = 999;

  /// 输入父形状的实际半径和从外沿量到外沿的距离。描边已算在距离内。
  static double inner(double outer, double inset, {double minimum = 4,
      double shortSide = double.infinity}) =>
      math.min(math.max(0, shortSide / 2), math.max(minimum, outer - inset));

  /// 横竖内缩不一致时分别扣减 x/y 半轴，保留每角原有的曲率中心。
  /// 传入上一次的返回值即可逐层推导。方角（如半屏弹层底部）保持方角。
  static BorderRadius insetCorners(BorderRadius outer, EdgeInsets insets,
      {required Size size, double minimum = 4}) {
    Radius inset(Radius r, double dx, double dy) => r == Radius.zero
        ? Radius.zero : Radius.elliptical(
          inner(r.x, dx, minimum: minimum, shortSide: size.shortestSide),
          inner(r.y, dy, minimum: minimum, shortSide: size.shortestSide),
        );
    return BorderRadius.only(
      topLeft: inset(outer.topLeft, insets.left, insets.top),
      topRight: inset(outer.topRight, insets.right, insets.top),
      bottomLeft: inset(outer.bottomLeft, insets.left, insets.bottom),
      bottomRight: inset(outer.bottomRight, insets.right, insets.bottom),
    );
  }

  static AppleSquircleBorder nested(double outer, EdgeInsets insets,
      {double minimum = 4, Size parent = Size.infinite}) {
    final corners = AppleSquircleBorder(radius: outer).resolved(parent);
    return AppleSquircleBorder(corners: insetCorners(corners, insets,
        size: insets.deflateSize(parent), minimum: minimum));
  }

  static ShapedInputBorder field(double radius) => ShapedInputBorder(
    shape: shape(radius), borderSide: BorderSide.none,
  );

  static BorderRadius radius(double r) => BorderRadius.circular(r);

  /// Apple squircle（n=5）形状，用于 ShapeDecoration / Material / 按钮 shape。
  static OutlinedBorder shape(double r, {bool topOnly = false}) => r >= 999
      ? const StadiumBorder()
      : AppleSquircle.shape(r, topOnly: topOnly);

  /// Apple squircle 裁剪，用于封面、图片、玻璃容器。
  static CustomClipper<Path> clipper(
    double r, {
    TextDirection? textDirection,
  }) => ShapeBorderClipper(shape: shape(r), textDirection: textDirection);
}

/// 网格与留白。低信息密度靠间距建立层级，不靠描边和投影。
class Ios27Spacing {
  const Ios27Spacing._();

  static const double unit = 4;
  static const double tight = 8;
  static const double cell = 16;
  static const double gutter = 16;
  static const double group = 32;
  static const double section = 32;
  static const double pageTop = 16;
}

/// 控件尺寸阶梯：主按钮 / 紧凑按钮 / 胶囊 / 动作钮 / 分段 / 搜索栏 / Dock。
///
/// v1.34 统一设计语言：这些尺寸此前散落在 `widgets.dart`、`ios27/components.dart`、
/// `glass/glass_components.dart` 里各写一份魔法数字（50 / 40 / 34 / 44 / 48 / 32 / 64），
/// 现在集中到这里，主控件只取这几档。
class Ios27Sizes {
  const Ios27Sizes._();

  /// 主按钮 / 次按钮标准高（PrimaryButton、GhostButton、FilledButton），
  /// 对齐校园跑 44pt。
  static const double button = 44;

  /// 紧凑按钮高（dense: true）。
  static const double buttonDense = 36;

  /// 胶囊控件高（IosPill、GlasmioCapsuleAction）。
  static const double capsule = 34;

  /// 顶部圆形动作钮（GlasmioHeaderAction）。
  static const double headerAction = 44;

  /// 搜索栏高（GlasmioSearchBar）。
  static const double searchBar = 48;

  /// 分段控件高（IosSegmented）。
  static const double segmented = 32;

  /// 底部 Dock 高与内侧滑块高（与 `DockGlass.barHeight` / `innerHeight` 同值）。
  static const double dock = 64;
  static const double dockInner = 56;

  /// 图标尺寸档位：行内小图标 / 标题栏与按钮 / 强调图标 / Dock 图标。
  static const double iconSm = 15;
  static const double iconMd = 17;
  static const double iconLg = 20;
  static const double iconDock = 24;

  /// 最小可点触控尺寸（Apple HIG / Material 3 的 44dp 下限）。
  static const double touchTarget = 44;
}

/// 极轻、极软的系统阴影：卡片几乎贴在背景上，浮层只略微抬起。
class Ios27Shadow {
  const Ios27Shadow._();

  /// Glasmio Regular 材质：半径 4 / Y 8 / 黑 0.04 × 0.3 ≈ 1.2%。
  static BoxShadow soft(bool dark) => BoxShadow(
    color: dark ? const Color(0x04FFFFFF) : const Color(0x03000000),
    blurRadius: 4,
    offset: const Offset(0, 8),
  );

  /// 浮层 / 导航：15dp，2% 黑。
  static BoxShadow floating(bool dark) => BoxShadow(
    color: dark ? const Color(0x0A000000) : const Color(0x05000000),
    blurRadius: 15,
    offset: const Offset(0, 8),
  );

  static List<BoxShadow> forSurface(bool dark) => [soft(dark)];
  static List<BoxShadow> forOverlay(bool dark) => [floating(dark)];
}

/// 排版：HarmonyOS Sans 全局统一，字号 / 字重 / 字距 / 行距成套设计。
///
/// 数值对齐 Glasmio 的 11 个语义样式：Large 34/41、Title2 22/28、
/// Title3 20/25、Headline 17/22、Body 17/22、Footnote 13/18、Caption 11/13。
class Ios27Type {
  const Ios27Type._();

  /// 内置字族名（pubspec 里声明的那套 HarmonyOS Sans SC）。
  static const String family = 'HarmonyOS Sans SC';

  /// 【v1.26.95】是否改用系统字体。
  ///
  /// 打开后**不再**在 TextStyle 上指定字族（`fontFamily: null`），交给
  /// 系统默认（Android 是 Noto Sans CJK / 厂商字体，iOS 是 PingFang SC）。
  /// 用于「内置字体在某些字形上不合口味」或者「想在包里省掉 6.7MB 字体」
  /// 的场景 —— 开关是运行期的，包里的字体仍在，切回来立刻恢复。
  static bool get systemFont => _systemFont;
  static set systemFont(bool on) {
    if (on == _systemFont) return;
    _systemFont = on;
    // 样式缓存按「当前字族」生成，切换时必须整批作废。
    _styles = null;
  }

  static bool _systemFont = false;

  /// 写进 TextStyle 的字族。系统字体模式返回 null（= 不指定，走系统）。
  static String? get fontFamily => _systemFont ? null : family;

  static _TypeStyles? _styles;

  static _TypeStyles get _s => _styles ??= _TypeStyles(fontFamily);

  static TextStyle get largeTitle => _s.largeTitle;
  static TextStyle get title => _s.title;
  static TextStyle get section => _s.section;
  static TextStyle get headline => _s.headline;
  static TextStyle get body => _s.body;
  static TextStyle get caption => _s.caption;
  static TextStyle get micro => _s.micro;
  static TextStyle get label => _s.label;
  static TextStyle get button => _s.button;
}

/// 一套语义字号。字族只有两种取值，整批建一次、切开关时整批换掉 ——
/// 别在每次 build 里新建 TextStyle，否则 `identical` 判等失效，
/// 依赖样式对象做 diff 的组件会白重建。
class _TypeStyles {
  _TypeStyles(this.family);

  final String? family;

  late final TextStyle largeTitle = TextStyle(
    fontFamily: family,
    fontSize: 34,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.4,
    height: 1.206,
  );

  late final TextStyle title = TextStyle(
    fontFamily: family,
    fontSize: 22,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.26,
    height: 1.273,
  );

  late final TextStyle section = TextStyle(
    fontFamily: family,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.45,
    height: 1.25,
  );

  late final TextStyle headline = TextStyle(
    fontFamily: family,
    fontSize: 17,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.43,
    height: 1.294,
  );

  late final TextStyle body = TextStyle(
    fontFamily: family,
    fontSize: 17,
    fontWeight: FontWeight.w400,
    letterSpacing: -0.43,
    height: 1.294,
  );

  late final TextStyle caption = TextStyle(
    fontFamily: family,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    letterSpacing: -0.08,
    height: 1.385,
  );

  late final TextStyle micro = TextStyle(
    fontFamily: family,
    fontSize: 11,
    fontWeight: FontWeight.w400,
    letterSpacing: 0.06,
    height: 1.182,
  );

  late final TextStyle label = TextStyle(
    fontFamily: family,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.23,
    height: 1.333,
  );

  late final TextStyle button = TextStyle(
    fontFamily: family,
    fontSize: 17,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.43,
    height: 1.059,
  );
}

/// 系统动效：强 ease-out 进入、iOS sheet 曲线、临界阻尼弹簧。
///
/// 弹簧用于所有可按压组件（[IosPressable]），支持中途反向：
/// 新目标从当前屏幕值与当前速度接着跑，而不是从 1.0 重新开始。
class Ios27Motion {
  const Ios27Motion._();

  static const Cubic easeOut = Cubic(0.23, 1.0, 0.32, 1.0);
  static const Cubic standard = Cubic(0.4, 0.0, 0.2, 1.0);
  static const Cubic sheet = Cubic(0.32, 0.72, 0.0, 1.0);

  /// A critically damped spring reaches the endpoint without crossing it
  /// when the initial velocity towards it does not exceed ω × distance.
  static final control = SpringDescription.withDampingRatio(
    mass: 1, stiffness: 625, ratio: 1,
  );

  static void settle(AnimationController controller, double target,
      {required bool reduced, double? velocity}) {
    final delta = target - controller.value;
    if (reduced || delta.abs() < 0.0001) {
      controller.value = target;
      return;
    }
    final speed = velocity ?? controller.velocity;
    final limit = delta * math.sqrt(control.stiffness / control.mass);
    controller.animateWith(SpringSimulation(control, controller.value,
        target, delta > 0 ? math.min(speed, limit) : math.max(speed, limit),
        snapToEnd: true));
  }

  static const Duration fast = Duration(milliseconds: 100);
  static const Duration base = Duration(milliseconds: 300);
  static const Duration slow = Duration(milliseconds: 380);
  static const Duration theme = Duration(milliseconds: 420);

  /// Glasmio 全局位移：damping 0.8 / response 0.30（stiffness = (2π/T)² ≈ 438.6）。
  static SpringDescription get spring => SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 438.65,
    ratio: 0.8,
  );

  /// 分段控件 / 小幅形变：Glasmio 的 glass puff（0.75 / 0.292s ≈ 462.9）。
  static SpringDescription get expressiveSpring =>
      SpringDescription.withDampingRatio(
        mass: 1,
        stiffness: 462.94,
        ratio: 0.75,
      );
}

/// 安卓上也要有 iOS 的滚动手感：自然减速 + 边缘回弹，且没有发光水波。
class Ios27ScrollBehavior extends MaterialScrollBehavior {
  const Ios27ScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) == true
          ? const ClampingScrollPhysics(parent: RangeMaintainingScrollPhysics())
          : const ReaderListPhysics(parent: RangeMaintainingScrollPhysics());
}

/// Keep Flutter's single ballistic simulation and gesture arbitration, including
/// pull-to-refresh and direct recapture. Only adjust outward edge resistance.
class ReaderListPhysics extends BouncingScrollPhysics {
  const ReaderListPhysics({super.parent});

  @override
  ReaderListPhysics applyTo(ScrollPhysics? ancestor) =>
      ReaderListPhysics(parent: buildParent(ancestor));

  @override
  double frictionFactor(double overscrollFraction) {
    final remaining = 1 - overscrollFraction.clamp(0.0, 1.0);
    return 0.52 * remaining * remaining * remaining;
  }

  @override
  SpringDescription get spring => Ios27Motion.control;
}
