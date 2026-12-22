/// 液态玻璃 Dock：照 demo 的 `LiquidBottomTabs` 复刻。
///
/// 【当前基线 = v1.23.20 / v1.23.26 的抓图方案】
/// 用户要的「水滴里图标被折开」只能由这套实现产生：采样源是**图标层自己**
/// 的抓图（透明底），所以水滴里被放大、被向内弯折、四角出色散的是图标笔画
/// 本身，背景则是水滴下面的磨砂玻璃。整份光学链路：
///   `RepaintBoundary.toImage` → `glass_water.frag`（Paint..shader，局部坐标）
///   → 覆盖在 `_HoleClipper` 挖出的胶囊洞里。
///
/// 相对 v1.23.20 只改三处，光学数值一处未动：
///   ① `GlassDockItem.selectedIcon`：选中 filled / 未选中 outlined；
///   ② 果冻幅度 78/56 → 77.1933/56、甩动形变 clamp 0.2182（用户逐轮微调）；
///   ③ 浅色按住 3% 黑 → 3% 白（见 [DockGlass.fill]）；
///   ④ `glass_water.frag` 的 v 轴翻转改为无条件 —— 原版只在
///      `IMPELLER_TARGET_OPENGLES` 下翻，当前 Impeller/Vulkan 后端不进这个宏，
///      水滴里的图标会整块上下颠倒（文字倒挂、图标跑到文字下面）。
///
/// 另有一层 `glass_drop.frag`（`ImageFilter.shader` 的 backdrop）垫在图标水膜
/// 下面：它把「水滴底下的画面」也按同一组光学参数折一遍。**容器不挖洞**，
/// 所以那层画面就是 dock 自己的磨砂玻璃 —— 水滴里看到的是被折弯的 dock，
/// 而不是一块把 dock 打穿的透明窗。
///
/// 三层，自下而上就是它的物理结构：
///   ① 容器胶囊 64dp：blur(8) + 表面 40% 底色 + 45° 轮廓光，按下时整条放大
///      `1+16dp/width`（像被捏住的液滴）。
///   ② 图标层：贴在玻璃上，**必须在选择器之下**，外面套一层
///      `RepaintBoundary` —— 选择器要折射的就是这一层。
///   ③ 选择器 56dp：水膜本体。位置 `pad + value*tabWidth + panelOffset`，
///      尺寸 `tabWidth × 56`。
///   ④ 手势层：命中区独立置顶，点击不被玻璃吞。
///
/// 【为什么选择器不用 BackdropFilter 的 shader 滤镜】
/// demo 里选择器采样的是 `rememberCombinedBackdrop(backdrop, tabsBackdrop)`
/// —— 那份 `tabsBackdrop` 是**单独的**一层，位置与选择器无关，所以永远不会
/// 采错格。而 Flutter 的 `ImageFilter.shader` 只能拿到「本层边界内的背景」，
/// 引擎注入的纹理原点由内部裁剪 / 模糊决定，Dart 侧无从得知。原点偏一点，
/// 着色器就把「组件上方一点」的像素当成自己的内容 —— 这正是用户截图里的
/// 现象：水滴里的图标整体上移，透过去看不见当前选项。
///
/// 所以换成等价但坐标可控的做法：
///   · 图标层抓成一张 `ui.Image`（只在选中项 / 主题 / 宽度变化时抓一次）；
///   · 选择器用 `shaders/glass_water.frag` 采样这张图，**采样坐标由我们按
///     真实布局算**（`uCenter` = 水膜中心在 dock 里的位置），像素级对齐；
///   · 水膜背后的页面内容由 GlassSurface 的**固定 sigma blur** 提供 —— 模糊
///     是平移不变算子，纹理原点差几个像素看不出来。
///
/// 这同时解决了「没有折射」和「拖动很卡」：折射参数改成每帧 `setFloat`
/// （不再换 `ImageFilter` 对象，Impeller 不会重新分配离屏缓冲 + 重跑整条链）。
///
/// 【为什么可见图标层要挖一个洞】
/// demo 里 `drawBackdrop` 是**取代**背景：backdrop 采样的是屏幕上真实像素
/// （不透明），所以水滴落地的地方，底下那份图标被完全盖住，用户只看到折射
/// 后的那一份。而我方的采样源是**透明底**的图标抓图 —— 折射结果在图标笔画
/// 之外的像素是透明的，原图标就从缝隙里透出来。按住时水膜内放大 1.2×，
/// 于是「原地那层 + 放大那层」同时可见 = 用户说的「还有一层多余的图标」。
/// 所以在可见图标层上按水滴当前位置挖一个胶囊洞（[DockLensPainter.holeRectFor]），
/// 洞里由水膜把折射结果画回来。抓图用的 `RepaintBoundary` 在洞的**内部**，
/// 它自己那一层不经过这个裁剪，抓出来的仍然是完整图标。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

import '../../core/haptics.dart';
import '../../core/theme.dart';
import 'dock_motion.dart';
import 'glass_motion.dart';
import 'glass_surface.dart';
import 'lens.dart';

@immutable
class GlassDockItem {
  /// 未选中图标（outlined）。
  final IconData icon;

  /// 选中图标（filled）。不传则退回 [icon]。
  final IconData? selectedIcon;

  final String label;

  /// 触感档位（保留字段，兼容既有调用方）。
  ///
  /// v1.34.112 起 Dock 切页与「校园跑组队匹配」APP 对齐：不再用自定义波形，
  /// 统一由 [_select] 调一次系统 `selectionClick`；点当前页签不震动。
  final HapticLevel haptic;

  const GlassDockItem({
    required this.icon,
    required this.label,
    this.selectedIcon,
    this.haptic = HapticLevel.dock,
  });
}

/// 手指位置的高光。用 [ValueNotifier] 送进去，避免每帧 setState 整棵树。
@immutable
class _DockGlow {
  final double progress;
  final Offset position;

  const _DockGlow(this.progress, this.position);

  static const none = _DockGlow(0, Offset.zero);
}

/// 选择器的水膜：采样「图标层抓图」，按凸透镜折射 + 7 通道色散。
///
/// uniform 槽位见 `shaders/glass_water.frag`：0,1=局部尺寸 / 2,3=水膜中心在
/// 内容坐标系里的位置 / 4,5=局部→内容的缩放 / 6,7=内容像素尺寸 /
/// 8..11=四角半径 / 12=折射高度 / 13=位移 / 14=内部放大 / 15=色散 /
/// 16=逻辑→像素倍率 / sampler0=内容。
class DockLensPainter extends CustomPainter {
  /// 图标层抓图（像素尺寸 = dock × dpr，**不含**按下时的整体放大）。
  final ui.Image? content;

  /// 每个 painter 独占的着色器实例，由 [_GlassDockState] 持有并释放。
  final ui.FragmentShader? shader;

  /// 水膜中心在 **dock 坐标系**里的位置（逻辑像素，已折算放大）。
  ///
  /// 不是「选择器中心」：图标层按下时会被整体放大 `grow`，而抓图是放大前
  /// 的，所以这里要传 `dockCenter + (selectorCenter - dockCenter) / grow`。
  final Offset center;

  /// 局部 → 内容的缩放：选择器自身的拉伸 ÷ 图标层的放大。
  final Offset warp;

  final double radius;

  /// 按下进度：0 = 静息，1 = 按住。
  final double progress;

  final double dpr;

  const DockLensPainter({
    required this.content,
    required this.shader,
    required this.center,
    required this.radius,
    required this.progress,
    required this.dpr,
    this.warp = const Offset(1, 1),
  });

  /// 折射边带厚度：`11dp × pressProgress`。
  ///
  /// **必须乘 pressProgress**（demo `LiquidBottomTabs.kt:246`：
  /// `lens(10f.dp.toPx() * progress, 14f.dp.toPx() * progress)`）。
  ///
  /// 静息时透镜折射归零，选择器画出来的就是图标层的**原样复制**，
  /// 与底下真实图标逐像素重合 → 看不出有两层。
  /// 早期版本用 `6 + 4 * p`（静息 6dp 非零），静息态下选择器把抓图按
  /// 6dp 边带 + 5% 放大重新画了一遍，与底下那层错开 → 一移动就露出
  /// **两层图标的重影**。这是「多放了一层图标」的真正来源，不是真多放了一层。
  ///
  /// 【v1.26.33】整体折射 ×1.1（用户「折射度和水滴的折射值强十分之一」）：
  /// 10 → 11。三档（边带 / 位移 / 内部放大）等比放大，透镜观感更「厚」。
  static double bandFor(double p) => 11 * p;

  /// 边带内向位移：`15.4dp × pressProgress`。**负值 = 向内**。
  static double amountFor(double p) => -15.4 * p;

  /// 内部放大：`1/(1-0.1837) ≈ 1.225` —— 按住时图标在水膜里放大 ~1.22×。
  ///
  /// demo 的做法是把采样源单独放大（`LocalLiquidBottomTabScale`
  /// `lerp(1f, 1.2f, pressProgress)`，`LiquidBottomTabs.kt:191`），
  /// 我们的采样源就是可见的图标层本身，所以用「采样时放大」表达同一效果。
  /// 静息必须为 0。
  ///
  /// 【v1.26.33】0.167 → 0.1837（×1.1，与边带/位移同步）。
  static double depthFor(double p) => 0.1837 * p;

  /// 色散强度（demo 的 `chromaticAberration = 0.5f`）。
  ///
  /// 看似「静息也有彩虹」，其实不会：着色器里 `dispersedCoord = d·grad·intensity`，
  /// 而 `d` 正比于 `refractionAmount × progress`，静息时 d = 0，色散整项归零。
  /// 所以直接用定值就同时满足「静息无彩虹 + 按下满强度」。
  ///
  /// 【v1.26.33】0.5 → 0.55（折射整体 ×1.1，色散跟着强一点）。
  static double chromaticFor(double p) => p <= 0.02 ? 0 : 0.55;

  // ── 页面层（`glass_drop.frag`）的数，与图标层分开 ──────────────
  //
  // 图标层用的是 v1.23.20 原值（10 / -14 / 0.167），那套是为「透明底图标
  // 抓图」调的：源里只有笔画，10dp 的边带刚好把笔画卷到滴心。
  //
  // 页面层的源是**不透明整帧**（dock 玻璃 + 图标 + 页面合成）。
  //
  // 这三个数按「水滴放到最大时，上下要看见 dock 栏与页面内容的交界」反推：
  //
  //   · 水滴放到最大 = 56 × 78/56 = **78dp**，栏高 64dp，上下各溢出 **7dp**
  //     —— 这 7dp 里必须能读出「栏内玻璃 → 栏边 → 页面」；
  //   · **内部放大（uDepth）会把交界线往水滴边缘推**：栏边在下滴半高 32dp
  //     处，放大 1/(1-uDepth) 后落到 32/(1-uDepth)。取 0.04 时落到 33.3dp，
  //     边缘还剩 39 - 33.3 = 5.7dp 的真页面；
  //   · **边带（uBand）必须小于这 5.7dp**：边带内的采样被向内位移拉回栏内。
  //     取 4dp 时缝外仍有 1.7dp 的采样是 1:1 的，交界线是一条干净的弧。
  //
  // 图标层的 10 / -14 / 0.167 不动：那一层采样的是透明底图标，水滴里图标
  // 的「向上下两边折」全靠它，且 0.167 正是 demo 的
  // `lerp(1f, 1.2f, pressProgress)`（1/(1-0.167) = 1.2）。
  //
  // ── 页面层：v1.33.5 按新水滴尺寸重推 ────────────────────────────
  //
  // 上面那套 4.4 / -8.8 / 0.044 是按**86dp 水滴**调的（整块 scale 1.54）。
  // v1.33.5 水滴改回 demo 的 `+16dp × lift` = **72dp**，溢出从
  // (86.25 − 64)/2 = 11.1dp 掉到 (72 − 64)/2 = **4dp**。
  // 同样的边带会把整块溢出区吞掉 —— 水滴上下那圈「玻璃边 → 页面」的
  // 交界线就看不见了，边缘糊成一圈折射。
  //
  // 约束没变，只是输入变了：`缝隙 = 水滴半高 − 栏半高/(1−depth)`，
  // 必须大于边带，交界线才落在边带外。
  //   72dp 水滴：半高 36；depth 0.02 → 栏边落到 32/0.98 = 32.65；
  //   缝隙 = 3.35dp；边带 2.4dp → 还留 0.95dp 的 1:1 采样。
  //
  // 图标层那三个数**不跟着缩**：它们描述的是「笔画被折向滴心」的强度，
  // 与水滴外沿无关，用户 v1.26.33 明确要求过 +10%。

  /// 页面层边带：2.4dp × press。
  static double pageBandFor(double p) => 2.4 * p;

  /// 页面层位移：-4.8dp × press（负 = 向内卷）。
  static double pageAmountFor(double p) => -4.8 * p;

  /// 页面层内部放大：0.02 × press → 1/(1-0.02) ≈ 1.02×。
  static double pageDepthFor(double p) => 0.02 * p;

  /// 水膜**是否绘制内容**。低于阈值就一格都不画，把图标还给底下那层。
  ///
  /// demo 的 `lens()` 在 `refractionHeight <= 0` 时直接 return（`Lens.kt:23`），
  /// 静息态的水膜只剩表面色与轮廓光。我们照做：静息时图标由真实的图标层
  /// 提供（像素级清晰），按住时图标改由水膜提供（带折射），两者**互斥**。
  /// 若两边同时画，就是「一层多余的图标」。
  static bool drawsAt(double p) => p > 0.02;

  /// 按下时图标层整体的放大倍率：`1 + growPx / dockWidth * press`。
  static double growFor(double dockWidth, double growPx, double press) =>
      dockWidth <= 0 ? 1 : 1 + (growPx / dockWidth) * press;

  /// 屏幕坐标（dock 坐标系，放大**后**）→ 抓图坐标（放大**前**）。
  ///
  /// 图标层被 `Transform.scale` 以自身中心为原点放大 `grow`，所以映射是
  /// `p_screen = dockC + (p_shot - dockC) * grow`，反解就是
  /// `p_shot = dockC + (p_screen - dockC) / grow`。
  ///
  /// 选择器自己还会被 `Transform.scale` 拉成 `sx/sy`，那部分由 shader 的
  /// `uWarp` 负责（见 [warpFor]），不在这里折算 —— 否则会被算两次。
  static Offset shotCenterFor({
    required Offset screenCenter,
    required Offset dockCenter,
    required double grow,
  }) {
    if (grow <= 0) return screenCenter;
    return dockCenter + (screenCenter - dockCenter) / grow;
  }

  /// 选择器局部 → 内容的缩放：自身拉伸 ÷ 图标层的放大。
  static Offset warpFor({
    required double scaleX,
    required double scaleY,
    required double grow,
  }) {
    if (grow <= 0) return Offset(scaleX, scaleY);
    return Offset(scaleX / grow, scaleY / grow);
  }

  /// 水滴此刻在屏幕上盖住的胶囊 → **图标层抓图坐标系**里的圆角矩形。
  ///
  /// 这个形状就是「可见图标层要挖掉的洞」：洞里的原图标不画，改由水膜把
  /// 折射结果画回来。demo 里 `drawBackdrop` 的 backdrop 是屏幕上真实像素、
  /// 不透明，所以它天生就能盖住下面的图标；我方的采样源是透明底抓图，
  /// 折射结果在图标笔画之外是透明的 —— 不挖洞的话，原图标会从缝隙里透出来，
  /// 与放大后的那份并排，就是用户说的「一层多余的图标」。
  ///
  /// 坐标系必须是**抓图坐标系**（dock 局部、未含 `grow`）：挖洞的 `ClipPath`
  /// 挂在 `RepaintBoundary` **外面**、位于 `Transform.scale(grow)` 里面，
  /// 它看到的坐标正是放大前的那套。
  ///
  /// 圆角必须**仿射地**跟着走：水膜本体在 `(sx, sy)` 下是圆的胶囊，
  /// 但 `sx`、`sy` 拖动中并不相等（速度拉伸），映射回抓图坐标后是两个
  /// 不同的半径。只传一个半径会在四角差出一条月牙。
  static RRect holeFor({
    required Offset dockCenter,
    required Offset selectorCenter,
    required double selectorWidth,
    required double selectorHeight,
    required double radius,
    required double scaleX,
    required double scaleY,
    required double grow,
  }) {
    final g = grow <= 0 ? 1.0 : grow;
    final c = shotCenterFor(
      screenCenter: selectorCenter,
      dockCenter: dockCenter,
      grow: g,
    );
    // 选择器自身被 `Transform.scale(sx, sy)` 拉伸过，屏幕尺寸 = 局部尺寸 × 拉伸，
    // 再除以 grow 折回抓图坐标系。
    final w = math.max(selectorWidth * scaleX / g, 1.0);
    final h = math.max(selectorHeight * scaleY / g, 1.0);
    // 圆角走同一套仿射变换：`_CapsuleClipper` 用 r 裁出来的是圆角，
    // 经 `(sx, sy)` 拉伸后成了椭圆角（rx = r·sx, ry = r·sy），再除以 grow。
    final r = math.min(radius, math.min(selectorWidth, selectorHeight) / 2);
    final rx = math.min(r * scaleX.abs() / g, w / 2);
    final ry = math.min(r * scaleY.abs() / g, h / 2);
    return RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: w, height: h),
      Radius.elliptical(rx, ry),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final img = content;
    final sh = shader;
    if (img == null || sh == null || size.isEmpty) return;

    final w = size.width;
    final h = size.height;
    final r = math.min(radius, math.min(w, h) / 2);
    final p = progress.clamp(0.0, 1.0);

    // 静息（p<=0.02）时**一格都不画**：图标由底下那层真实的图标层提供，
    // 这里再画一份就是「一层多余的图标」。见 [drawsAt] 与 demo `Lens.kt:23`。
    if (!drawsAt(p)) return;

    sh
      ..setFloat(0, w)
      ..setFloat(1, h)
      ..setFloat(2, center.dx)
      ..setFloat(3, center.dy)
      ..setFloat(4, warp.dx)
      ..setFloat(5, warp.dy)
      ..setFloat(6, img.width.toDouble())
      ..setFloat(7, img.height.toDouble())
      ..setFloat(8, r)
      ..setFloat(9, r)
      ..setFloat(10, r)
      ..setFloat(11, r)
      ..setFloat(12, bandFor(p))
      ..setFloat(13, amountFor(p))
      ..setFloat(14, depthFor(p))
      ..setFloat(15, chromaticFor(p))
      ..setFloat(16, dpr)
      ..setImageSampler(0, img);

    canvas.drawRect(Offset.zero & size, Paint()..shader = sh);
  }

  @override
  bool shouldRepaint(covariant DockLensPainter old) =>
      old.content != content ||
      old.shader != shader ||
      old.center != center ||
      old.warp != warp ||
      old.radius != radius ||
      old.progress != progress ||
      old.dpr != dpr;
}

class GlassDock extends StatefulWidget {
  final List<GlassDockItem> items;
  final int selected;
  final ValueChanged<int> onChanged;
  final int revision;

  /// 页面横滑的连续位置（0..n-1）。非空时水滴 1:1 跟着走：
  /// 页面滑到一半，水滴就停在两格之间，松手落位后由 [selected] 收尾。
  ///
  /// 用 [ValueListenable] 而不是普通 double：PageView 每帧都在变，走父级
  /// setState 会把整棵页面树重建一遍，这里只让 Dock 自己重绘。
  final ValueListenable<double>? pageProgress;

  const GlassDock({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.revision = 0,
    this.pageProgress,
  });

  @override
  State<GlassDock> createState() => _GlassDockState();
}

class _GlassDockState extends State<GlassDock> with TickerProviderStateMixin {
  /// 整条 dock 高度 = **demo 原值 64dp**。
  ///
  /// 历史：64 → 60.8（×19/20）→ 63.84（×21/20）→ 59.58（×14/15）。
  /// v1.23.98 起一律照 demo 的 `MiuixLiquidBottomBar` 取值，不再做等比缩放：
  /// 「以 demo 的 dock 大小 / 形变 / 位置为范本」是用户这一轮的原话。
  static const double _barHeight = DockGlass.barHeight;

  /// demo 的 accentColor（light #0088FF / dark #0091FF）：
  /// 只给 Dock 的选中图标用，全局主色仍是柔和的 RiseDiary 蓝。
  static const Color _accentLight = Color(0xFF0088FF);
  static const Color _accentDark = Color(0xFF0091FF);

  /// 内层（图标格）高度 = demo 的 56dp。
  static const double _innerHeight = DockGlass.innerHeight;

  /// 内容左右内边距 = demo 的 `padding(4.dp)`。
  static const double _pad = DockGlass.pad;

  // 容器放大不再由这里算：它是 `DockMotion.panelScale`（独立 puff 通道
  // + demo 的 `1 + 16 / dockWidth` 口径），见 `dock_motion.dart`。

  /// 水膜背后那层页面内容的模糊。**固定值 0 = 不建滤镜链**。
  ///
  /// 这里原先是 3，想做出「隔着磨砂看图标」。实测两个问题：
  /// ① `BackdropFilter` 每帧都要就着**新位置**重新采样整块背景再模糊一遍，
  ///    选择器一移动就是每帧一次全屏级的离屏 pass —— 这是拖动卡顿的主因；
  /// ② sigma 3 在 dpr 3 上等于 9 物理像素，直接把图标糊掉，
  ///    与「隔着玻璃看清选项」相反。
  ///
  /// 现在背后是纯半透明表面色 + 水膜折射（`DockLensPainter`）自己做光学，
  /// 既清晰又零滤镜成本。想要一点柔化就把折射的 `depthFor` 调大，别再加 blur。
  ///
  /// 保留这个常量是为了记录结论；实际已不使用（选择器不再挂 BackdropFilter）。
  // ignore: unused_field
  static const double _waterBlur = 0;

  /// Dock 的五通道弹簧（中心 / 宽度 / 水滴抬起 / 容器放大 / 拉伸）。
  ///
  /// **数值逐条来自 demo 的 `NavigationTabMotion`**（Glasmio 0.1.4），
  /// 见 `dock_motion.dart` 顶部的参数表。此前这里用的是 `DampedDrag` +
  /// 自造的 460ms 时间轴（`Curves.easeOutCubic` / `easeInOutCubic`），
  /// 那是「按固定节拍播一遍」，没有弹簧的余韵，观感就是用户说的「生硬」。
  late final DockMotion _drag = DockMotion(
    vsync: this,
    itemCount: widget.items.length.toDouble(),
    initialValue: widget.selected.toDouble(),
    tabWidth: _tabWidth > 0 ? _tabWidth : 1,
    dockWidth: _width > 0 ? _width : 1,
    height: _innerHeight,
    onDragStopped: () {
      final target = _drag.targetValue.round().clamp(
        0,
        widget.items.length - 1,
      );
      if (target != widget.selected) widget.onChanged(target);
      // demo 的橡皮筋复位：`animateTo(0f, spring(1f, 300f, .5f))`。
      _panel.animateWith(
        SpringSimulation(
          SpringDescription.withDampingRatio(mass: 1, stiffness: 300, ratio: 1),
          _panel.value,
          0,
          _panel.velocity,
        ),
      );
    },
  );

  /// 容器整体随拖动偏移的像素量（液态鼓包）。
  late final AnimationController _panel = AnimationController.unbounded(
    vsync: this,
  );

  /// 位置 / 缩放这类「只动 Transform」的动画共用一条通知。
  late final Listenable _paint = Listenable.merge(<Listenable>[_drag, _panel]);

  final ValueNotifier<_DockGlow> _glow = ValueNotifier(_DockGlow.none);

  /// 整条胶囊的当前放大比（1 = 静息）。
  ///
  /// 容器玻璃的折射要跟着它一起缩放（用户：「dock栏本身存在折射，放大的话
  /// 折射跟着放大」）。容器那棵 widget 树是缓存着建的，所以这里只把缩放比
  /// 喂给 `GlassSurface.lensScale`，让它自己重算滤镜链，不牵动其余图层。
  ///
  /// 用 `ValueNotifier`（值相等不通知）而不是每帧 setState：静息时 grow 恒为
  /// 1，滤镜链一次都不用重建。
  final ValueNotifier<double> _lensScale = ValueNotifier<double>(1);

  /// 图标层的抓图句柄 + 透镜着色器（各一份，随 State 生命周期）。
  final GlobalKey _iconKey = GlobalKey();
  ui.Image? _icons;
  ui.FragmentShader? _water;

  /// 第二层：折射水滴底下的页面内容（backdrop 由引擎注入）。
  ui.FragmentShader? _drop;

  /// 整条 dock 的引用：读屏幕位置，换算水滴的物理像素矩形。
  final GlobalKey _dockKey = GlobalKey();
  Offset _globalOrigin = Offset.zero;

  /// 抓图签名：选中项 / 深浅色 / 宽度 / 字号任一变化才重抓。
  String _captureSig = '';
  bool _capturing = false;

  /// 首帧往往还没 paint（`findRenderObject` 拿不到 boundary，或 layer 未建），
  /// 必须允许重试。早期版本在「没准备好」时直接 return，签名却已经写死，
  /// 结果整个生命周期一次都不再抓 → 水膜里永远空白，看着像「完全没有折射」。
  int _captureTries = 0;
  static const int _maxCaptureTries = 8;

  /// 最近一次布局的宽度，供 [_onTick] 换算位置用。
  double _width = 0;
  double _tabWidth = 0;

  @override
  void initState() {
    super.initState();
    _drag.addListener(_onTick);
    // 高级材质开关拨动后重建：选择器的折射、图标挖洞都跟着 [_refractionOn]
    // 走，不监听就只在下次按下才生效（用户会以为开关没反应）。
    GlassQuality.revision.addListener(_onQualityChanged);
    _water = GlassShaders.newWater();
    _drop = GlassShaders.newDrop();
    widget.pageProgress?.addListener(_followPage);
    if (!GlassShaders.isWaterReady || !GlassShaders.isDropReady) {
      GlassShaders.ensure().then((_) {
        if (!mounted) return;
        setState(() {
          _water = GlassShaders.newWater();
          _drop = GlassShaders.newDrop();
        });
      });
    }
  }

  /// 拖动 / 弹簧每帧：只更新高光位置与折射缩放比，不 setState。
  ///
  /// 折射缩放比在这里更新而不是 build 里：`_lensScale` 的监听方是子树里的
  /// `ValueListenableBuilder`，在 build 阶段改值会让它在同一帧被标脏。
  /// `_drag` 的通知来自动画 tick，改值安全；值相等时 `ValueNotifier` 不通知，
  /// 静息与匀速拖动期间滤镜链不会被无谓重建。
  void _onTick() {
    // demo 的 panelScale：`1 + 16 / dockWidth × puff`，puff 是独立通道
    // （按下 ζ=0.625 / 0.30s，松开 ζ=0.50 / 0.38s）。它比 lift 早到位一点，
    // 所以观感是「容器先微微张开，水滴再鼓起来」。
    _lensScale.value = _drag.panelScale;
    final g = _glow.value;
    if (g.progress > 0 && _tabWidth > 0) {
      _glow.value = _DockGlow(
        g.progress,
        Offset(
          _pad + (_drag.value + 0.5) * _tabWidth + _panelOffset(_width),
          _barHeight / 2,
        ),
      );
    }
  }

  @override
  void didUpdateWidget(covariant GlassDock old) {
    super.didUpdateWidget(old);
    if (old.pageProgress != widget.pageProgress) {
      old.pageProgress?.removeListener(_followPage);
      widget.pageProgress?.addListener(_followPage);
    }
    if (old.selected != widget.selected) {
      // 页面横滑已经在 1:1 驱动位置，这里再跑一次弹簧只会和手指抢方向盘；
      // 页面滑动落位后的膨胀由 `onPageChanged` 那次 press 提供。
      //
      // 点按脉冲正在播时也要让开：`_select` 已经启动了自己的时间轴，
      // 再叠一次弹簧会把 press 从半路打断，看起来像「鼓一下就断」。
      if (widget.pageProgress == null && !_drag.tapAnimating) {
        _drag.animateToValue(widget.selected.toDouble());
      }
    }
  }

  /// 页面横滑：1:1 跟随，不跑弹簧（弹簧会永远慢半拍）。
  void _followPage() {
    // 点按脉冲期间由它自己驱动位置：页面切换（260ms）比脉冲（460ms）先结束，
    // 让 followValue 插进来会把水滴从半路拽走 + 打断 press。
    if (_drag.tapAnimating) return;
    final v = widget.pageProgress?.value;
    if (v != null) _drag.followValue(v);
  }

  @override
  void dispose() {
    GlassQuality.revision.removeListener(_onQualityChanged);
    widget.pageProgress?.removeListener(_followPage);
    _drag.removeListener(_onTick);
    _drag.dispose();
    _panel.dispose();
    _glow.dispose();
    _lensScale.dispose();
    _icons?.dispose();
    _water?.dispose();
    _drop?.dispose();
    super.dispose();
  }

  void _onQualityChanged() {
    if (mounted) setState(() {});
  }

  /// 手指累计位置（格）。**不能用 `_drag.targetValue` 累加**：
  /// 中心弹簧有 0.2s 的滞后，目标值会一直落后于手指，delta 再叠上去
  /// 就成了「越拖越慢」，松手时会差出小半格。
  double _dragValue = 0;

  void _onDragStart(DragStartDetails d) {
    _dragValue = _drag.value;
    _drag.press();
    _setGlow(d.localPosition);
  }

  void _onDragUpdate(DragUpdateDetails d, double tabWidth) {
    if (tabWidth <= 0) return;
    _dragValue += d.delta.dx / tabWidth;
    _drag.updateValue(_dragValue);
    _panel.value = _panel.value + d.delta.dx;
    _setGlow(d.localPosition);
  }

  void _setGlow(Offset local) {
    if (_tabWidth <= 0) return;
    _glow.value = _DockGlow(
      1,
      Offset(
        _pad + (_drag.value + 0.5) * _tabWidth + _panelOffset(_width),
        local.dy.clamp(0.0, _barHeight),
      ),
    );
  }

  /// demo 的 panelOffset：4dp × sign × easeOut(|offset/width|)。
  double _panelOffset(double width) {
    if (width <= 0) return 0;
    final fraction = (_panel.value / width).clamp(-1.0, 1.0);
    final sign = fraction == 0 ? 0.0 : fraction.sign;
    return 4 * sign * Curves.easeOut.transform(fraction.abs());
  }

  /// 水滴这一帧的几何。图标层的「挖洞」和水膜本体都从这里取，
  /// 两处必须用**同一组**数字，否则洞和折射结果差几个像素就会露出月牙。
  _SelectorGeo _selectorGeo(double width, double tabWidth) {
    final left = _pad + _drag.value * tabWidth;
    final panel = _panelOffset(width);
    final press = _drag.pressProgress.clamp(0.0, 1.0);
    // 尺寸：**基准 格子宽 × 56dp，靠 scaleX / scaleY 放大**。
    //
    // 这是 `Liquid Dock Demo` 的做法（`DampedDragAnimation`）：
    //   按下时 `pressedScale = 78f / 56f = 1.39286`，56dp → 78dp，
    //   比 64dp 的 dock 栏还高 —— 上下各溢出 7dp，这才是用户要的「超过 dock 栏」。
    //   X / Y 走两条弹簧（0.6 / 0.7 阻尼比），鼓起来时先横后纵，带一点液态的弹。
    //
    // v1.33.5 曾改成「宽高各 + 16dp」：水滴只长到 72dp、且圆角恒半高，
    // 结果**几乎看不出放大**（用户报「水滴为什么没有缩放」）。加尺寸不是这个
    // demo 的模型，已撤回。
    final sx = _drag.scaleX;
    final sy = _drag.scaleY;
    return _SelectorGeo(
      left: left,
      panel: panel,
      press: press,
      scaleX: sx,
      scaleY: sy,
      grow: _drag.panelScale,
      width: _drag.selectorWidth,
      height: _drag.selectorHeight,
      dockWidth: width,
      barHeight: _barHeight,
    );
  }

  /// 图标层抓图。只在内容真变了的时候跑，正常拖动期间 0 次。
  void _scheduleCapture() {
    final sig = _liveSig();
    // 内容变了就重置重试预算（选中项/宽度/配色变化理应再给一次机会）。
    if (sig != _lastTriedSig) {
      _lastTriedSig = sig;
      _captureTries = 0;
    }
    // 已抓到当前签名对应的图，无需再抓。
    if (_icons != null && _captureSig == sig) return;
    if (_capturing) return;
    if (_captureTries >= _maxCaptureTries) return;
    _capturing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _capture(_liveSig());
    });
  }

  /// 最近一次发起抓图时的签名，用来判断「内容真变了」而重置重试预算。
  String _lastTriedSig = '';

  /// 当前内容的签名。抓图期间也可能变化，所以成功时按「抓图那一刻」的
  /// 签名落库，而不是按发起时的 —— 否则一次内容变更期间的抓图会把新签名
  /// 标成已抓，实际却还是旧图。
  String _liveSig() =>
      '${widget.selected}|${AppColors.isDark}|'
      '${_width.round()}|${_tabWidth.toStringAsFixed(2)}';

  Future<void> _capture(String sig) async {
    try {
      final ro = _iconKey.currentContext?.findRenderObject();
      if (ro is! RenderRepaintBoundary || !mounted) {
        // 首帧还没 paint / boundary 未挂上：清签名，下一帧再试。
        _retryLater();
        return;
      }
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final img = await ro.toImage(pixelRatio: dpr);
      if (!mounted) {
        img.dispose();
        return;
      }
      // 抓的过程中内容又变了：这张作废，用最新签名重抓（次数受 _maxCaptureTries 限）。
      if (sig != _liveSig()) {
        img.dispose();
        _captureTries++;
        // 此刻 _capturing 仍为 true，直接调 _scheduleCapture 会被自己吞掉，
        // 所以推到下一帧（finally 已经把它清掉了）。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scheduleCapture();
        });
        return;
      }
      final old = _icons;
      setState(() {
        _icons = img;
        _captureSig = sig;
        _captureTries = 0;
      });
      // 这一帧仍然用新图绘制，旧的等本帧画完再释放。
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    } catch (_) {
      // 抓不到（layer 未建 / 测试环境无光栅化）：透镜退回不画，其余照常。
      _retryLater();
    } finally {
      _capturing = false;
    }
  }

  /// 抓失败：清签名 + 记次数，下一帧再来（最多 [_maxCaptureTries] 次，
  /// 避免在没有光栅化的环境里每帧空转）。
  void _retryLater() {
    _captureTries++;
    _captureSig = '';
    if (_captureTries < _maxCaptureTries) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scheduleCapture();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final n = widget.items.length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final tabWidth = (width - _pad * 2) / n;
        _width = width;
        _tabWidth = tabWidth;
        // 每格宽度 / 整条宽度变了（旋转、分屏、平板）：位置按格换算，不跳。
        _drag.setLayout(tabWidth: tabWidth, dockWidth: width);
        _scheduleCapture();

        return SizedBox(
          key: _dockKey,
          height: _barHeight,
          child: Stack(
            key: const ValueKey('dock-stack'),
            clipBehavior: Clip.none,
            children: [
              // ① 容器：整条随按下放大。玻璃子树只建一次。
              //
              // **整条不挖洞**：水滴的内容由它自己的 BackdropFilter 采样
              // 「容器玻璃 + 页面」的合成结果，所以水滴里看到的是被折弯的
              // dock 玻璃 —— 磨砂、表面色、轮廓都在，只是被透镜弯了一下。
              // 挖洞那版把 dock 在水滴位置整块掏空，水滴里只剩页面原图，
              // dock 栏像被打穿一个洞，用户报的就是这个。
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _paint,
                  child: _containerLayer(dark),
                  builder: (context, child) {
                    final grow = _drag.panelScale;
                    return Transform.scale(
                      scaleX: grow,
                      scaleY: grow,
                      child: child,
                    );
                  },
                ),
              ),

              // ② 图标：压在水滴底下。外层 RepaintBoundary 供选择器折射取样。
              // 和容器一起放大：demo 里图标就是那个 Row 的子节点，整体被
              // layerBlock 的 scale 缩放，所以按下时图标会跟着胶囊一起变大。
              //
              // **水滴盖住的那一格要挖掉**（见文件头的说明）：可见图标层挖洞，
              // 洞里只留水膜画出来的折射结果。`ClipPath` 必须挂在
              // `RepaintBoundary` **外面** —— 抓图取的是 boundary 自己的 layer，
              // 不含祖先裁剪，所以采样源仍然是完整图标。
              Positioned.fill(
                key: const ValueKey('dock-icons'),
                child: AnimatedBuilder(
                  animation: _paint,
                  child: RepaintBoundary(
                    key: _iconKey,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _pad),
                      child: Row(
                        children: [
                          for (var i = 0; i < n; i++)
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: (d) {
                                  _drag.press();
                                  _glow.value = _DockGlow(
                                    1,
                                    Offset(
                                      _pad +
                                          i * tabWidth +
                                          tabWidth / 2 +
                                          _panelOffset(width),
                                      _barHeight / 2,
                                    ),
                                  );
                                },
                                onTapUp: (_) {
                                  _select(i);
                                  _glow.value = _DockGlow.none;
                                },
                                onTapCancel: () {
                                  _glow.value = _DockGlow.none;
                                  _drag.release();
                                },
                                child: _tabIcon(i, dark),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  builder: (context, child) {
                    final press = _drag.pressProgress.clamp(0.0, 1.0);
                    final grow = _drag.panelScale;
                    final geo = _selectorGeo(width, tabWidth);
                    // 挖洞与「水膜是否绘制内容」必须同一个判据（[drawsAt]）：
                    // 静息时水膜一格不画，洞就必须是空的 —— 否则图标被挖掉
                    // 却没人画回来，整格变透明。
                    //
                    // 还必须要求 `_icons` 已抓到：抓图失败（首帧 / 无光栅化
                    // 环境）时水膜是空的，这时候挖洞等于把图标直接抹掉。
                    //
                    // 也必须和选择器同一判据（[_refractionOn]）：省电档不画
                    // 水膜，挖了洞没人补回来，那一格会直接空掉。
                    final cut =
                        _refractionOn &&
                        _icons != null &&
                        DockLensPainter.drawsAt(press);
                    final hole = cut
                        ? DockLensPainter.holeFor(
                            dockCenter: Offset(width / 2, _barHeight / 2),
                            selectorCenter: geo.center,
                            selectorWidth: geo.width,
                            selectorHeight: geo.height,
                            radius: geo.height / 2,
                            scaleX: geo.scaleX,
                            scaleY: geo.scaleY,
                            grow: grow,
                          )
                        : null;
                    return Transform.scale(
                      scaleX: grow,
                      scaleY: grow,
                      child: ClipPath(
                        clipper: _HoleClipper(hole),
                        child: child,
                      ),
                    );
                  },
                ),
              ),

              // ③ 水滴：位置只动 Transform；折射每帧只更新 uniform。
              Positioned.fill(
                key: const ValueKey('dock-lens'),
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _paint,
                    builder: (context, _) {
                      final geo = _selectorGeo(width, tabWidth);
                      final press = geo.press;
                      final sx = geo.scaleX;
                      final sy = geo.scaleY;
                      final grow = geo.grow;

                      // 页面折射层的采样坐标必须是**屏幕物理像素**：
                      // `glass_drop.frag` 的 `FlutterFragCoord()` 在
                      // `ImageFilter.shader` 下是整块 backdrop 的物理坐标。
                      final dro = _dockKey.currentContext?.findRenderObject();
                      if (dro is RenderBox && dro.hasSize) {
                        _globalOrigin = dro.localToGlobal(Offset.zero);
                      }
                      final dpr = MediaQuery.devicePixelRatioOf(context);
                      final centerPx = (_globalOrigin + geo.center) * dpr;
                      final rectPx = Rect.fromCenter(
                        center: centerPx,
                        width: tabWidth * DockGlass.lensScale * sx * dpr,
                        height: DockGlass.lensHeight * sy * dpr,
                      );

                      return Transform.translate(
                        key: const ValueKey('dock-selector'),
                        // 水滴比一格宽 10%，左移 5% 保持格子中心不变。
                        offset: Offset(
                          geo.left +
                              geo.panel -
                              tabWidth * (DockGlass.lensScale - 1) / 2,
                          0,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: tabWidth * DockGlass.lensScale,
                            height: DockGlass.lensHeight,
                            child: Transform.scale(
                              scaleX: sx,
                              scaleY: sy,
                              child: _selectorLayer(
                                dark: dark,
                                press: press,
                                // 图标层随按下整体放大 grow（抓图是放大前的），
                                // 所以采样中心要按 grow 缩回去，否则按住时图标
                                // 在水膜里会偏移。
                                center: DockLensPainter.shotCenterFor(
                                  screenCenter: geo.center,
                                  dockCenter: Offset(width / 2, _barHeight / 2),
                                  grow: grow,
                                ),
                                warp: DockLensPainter.warpFor(
                                  scaleX: sx,
                                  scaleY: sy,
                                  grow: grow,
                                ),
                                rectPx: rectPx,
                                screenPx: MediaQuery.sizeOf(context) * dpr,
                                dpr: dpr,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // ④ 拖动手势盖在最上层（图标自己处理 tap，不冲突）。
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: _onDragStart,
                  onHorizontalDragUpdate: (d) => _onDragUpdate(d, tabWidth),
                  onHorizontalDragEnd: (_) {
                    _drag.endDrag();
                    _glow.value = _DockGlow.none;
                  },
                  onHorizontalDragCancel: () {
                    _drag.endDrag();
                    _glow.value = _DockGlow.none;
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 容器玻璃 + 手指高光。只在这里建一次玻璃，之后靠 Transform 动画。
  Widget _containerLayer(bool dark) {
    final containerColor = dark
        ? const Color(0xFF121212).withValues(alpha: 0.4)
        : const Color(0xFFFAFAFA).withValues(alpha: 0.4);

    return Stack(
      fit: StackFit.expand,
      children: [
        // RepaintBoundary 是必须的：下面是 `BackdropFilter`（整条 dock 的
        // 磨砂）。没有独立图层时，旁边那个每帧都在变的高光会让父级 Stack
        // 整块重绘 —— BackdropFilter 于是每帧重新采样并模糊一遍背景。
        // 隔离之后，高光每帧重绘只影响它自己那一层。
        RepaintBoundary(
          child: GlassSurface(
            // **照 demo 的四项光学**（`drawBackdrop` 的 effects 段）：
            //   vibrancy()                     → GlassVibrancy(1.5)
            //   blur(4.dp, 4.dp)               → GlassBlur(4)（v1.26.33 → 4.4）
            //   lens(24.dp, 24.dp)             → refractionHeight/Amount = 24（→ 26.4）
            //   highlight alpha = 0.75，-45°   → GlassHighlight(0.75, angle -45)
            //
            // 【v1.26.33】用户「dock 栏折射度和水滴折射值强十分之一，模糊度
            // 深/浅色都多一点、加十分之一就行（可读性有点差）」：
            // blur 4 → 4.4、lens 24 → 26.4，两项都 +10%。模糊提高背后内容
            // 更糊、图标与标签的对比更稳，可读性的根因就此解决；折射 +10%
            // 让玻璃边更「有厚度」，与水滴的折射一起变强。
            //
            // 之前这里 refractionHeight = 0（「容器只做磨砂」），于是整条胶囊
            // 边缘是死的 —— demo 那圈「玻璃有厚度」的边就是靠这 24dp 透镜。
            //
            // blur 只在「按下放大」时随 Transform 变化：拖动过程中
            // pressProgress 恒为 1、grow 不变，所以不会每帧重新模糊。
            //
            // v1.23.100：透镜边带跟着按压缩放一起变厚（`lensScale`）。容器这
            // 棵树是缓存着建的、靠外层 `Transform.scale` 每帧放大，缩放比必须
            // 走 `ValueListenable` 传进来 —— 玻璃变大而边带还是 24dp，观感就
            // 退成「薄薄一层膜」（用户：「放大的话折射跟着放大」）。
            lensScale: _lensScale,
            radius: _barHeight / 2,
            effects: const <GlassEffect>[GlassVibrancy(), GlassBlur(4.4)],
            refractionHeight: 26.4,
            refractionAmount: 26.4,
            live: true,
            surfaceColor: containerColor,
            // 着色器/模糊都不可用时的托底：半透明玻璃，不是死白
            fallbackColor: dark
                ? const Color(0x59121212)
                : const Color(0x59FAFAFA),
            // demo `rememberTiltBrightHighlight(extraDegrees = -45f)`：
            // alpha 0.75、色 `White(0.12)`、1dp BloomStroke + 2dp 内模糊。
            // 双峰：主光 1.0（迎光侧）、副光 0.4（背光侧）→ backFill = 0.4，
            // 上亮下暗，玻璃才有厚度。angle = -45° 让「迎光侧」落在上边。
            highlight: GlassHighlight(
              color: Colors.white.withValues(alpha: 0.12),
              alpha: 0.75,
              angleDegrees: -45,
              backFill: 0.4,
              width: 0.5,
            ),
            // demo `dropShadow(radius = 10.dp, color = Black, alpha = dark ? 0.2 : 0.1)`
            shadowColor: Colors.black.withValues(alpha: dark ? 0.2 : 0.1),
            shadowBlur: 10,
            shadowOffset: Offset.zero,
            child: const SizedBox.expand(),
          ),
        ),
        // 手指跟随的水滴高光（在内容之下、玻璃之上）。同样隔离成独立图层。
        IgnorePointer(
          child: RepaintBoundary(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_barHeight / 2),
              child: ValueListenableBuilder<_DockGlow>(
                valueListenable: _glow,
                builder: (context, g, _) =>
                    GlassGlow(progress: g.progress, position: g.position),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 折射是否开启：**只有打开高级材质才折内容**（v1.23.100 用户要求）。
  ///
  /// 关掉时整个 Dock（容器 + 图标层 + 页面层）只做模糊与表面色，不跑
  /// `glass_water.frag` / `glass_drop.frag`。容器那层由 `GlassSurface`
  /// 内部的同一个判据负责，这里管选择器的两层与图标挖洞。
  ///
  /// v1.24.6：不再因为「滚动中」而关掉折射 —— 用户要求滚动时 Dock 的模糊 /
  /// 折射照常保留（卡顿根因是封面图片加载，不是这里）。
  bool get _refractionOn => GlassQuality.advanced;

  /// 选择器 = 水膜：折射后的图标 + 折射后的页面 + 轮廓光 / 内阴影 / 投影 + 表面色。
  ///
  /// 【性能设计（v1.23.3）】
  /// 这里**不再用 `GlassSurface`**。拖动时 press 每帧都在变，而
  /// `GlassSurface` 的 `build` 会把 `surfaceColor` / `highlight` /
  /// `innerShadow` / `shadow` 全塞进一个新 widget 树 —— 每帧重建
  /// `ClipPath` + `_CapsuleClipper` + `_GlassOverlayPainter` + 一堆 Paint，
  /// 帧分配量太大，GC 一抖手上就顿。
  ///
  /// 现在拆成三层，各管各的：
  ///   ① 表面色 / 投影 / 内阴影 / 轮廓光 → 一个 `_SelectorChromePainter`，
  ///      每帧只新建这一个 painter（轻量，纯几何 + 一次 maskFilter）；
  ///   ② 图标折射 → `DockLensPainter`，每帧只 `setFloat`，不产生新对象；
  ///   ③ 页面折射 → `BackdropFilter` + `glass_drop.frag`，垫在图标水膜
  ///      **下面**：图标抓图是透明底的，需要一层有像素的底，正好由它提供。
  /// 形状裁剪 → 常驻的 `ClipPath`，clipper 不变就不重算。
  Widget _selectorLayer({
    required bool dark,
    required double press,
    required Offset center,
    required Offset warp,
    required Rect rectPx,
    required Size screenPx,
    required double dpr,
  }) {
    final water = DockLensPainter(
      content: _icons,
      shader: _water,
      center: center,
      warp: warp,
      radius: DockGlass.lensRadius,
      progress: press,
      dpr: dpr,
    );

    // 页面层：与图标层**同一组光学参数**，两层折得一样狠。
    final drop = _drop;
    final p = press.clamp(0.0, 1.0);
    // 「所有折射只在开启高级材质后开启」（v1.23.100 用户要求）：
    // 省电档不跑 `glass_water.frag` / `glass_drop.frag`，水滴退回 demo 在
    // `refractionHeight <= 0` 时的语义 —— 只留表面色 / 轮廓光 / 内阴影，
    // 不折内容。图标层的「挖洞」也走同一个判据（见 [_refractionOn]），
    // 否则洞挖了却没人画回来，那一格会直接消失。
    final refract = _refractionOn && DockLensPainter.drawsAt(p);

    Widget body = CustomPaint(
      painter: refract ? water : null,
      child: const SizedBox.expand(),
    );

    if (refract && drop != null && ui.ImageFilter.isShaderFilterSupported) {
      drop
        ..setFloat(0, screenPx.width)
        ..setFloat(1, screenPx.height)
        ..setFloat(2, rectPx.left)
        ..setFloat(3, rectPx.top)
        ..setFloat(4, rectPx.width)
        ..setFloat(5, rectPx.height)
        ..setFloat(6, rectPx.height / 2)
        ..setFloat(7, DockLensPainter.pageBandFor(p) * dpr)
        ..setFloat(8, DockLensPainter.pageAmountFor(p) * dpr)
        ..setFloat(9, DockLensPainter.pageDepthFor(p))
        ..setFloat(10, DockLensPainter.chromaticFor(p));

      body = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          BackdropFilter(
            filter: ui.ImageFilter.shader(drop),
            child: const SizedBox.expand(),
          ),
          CustomPaint(painter: water, child: const SizedBox.expand()),
        ],
      );
    }

    return ClipPath(
      clipper: const _CapsuleClipper(DockGlass.lensRadius),
      child: CustomPaint(
        foregroundPainter: _SelectorChromePainter(
          radius: DockGlass.lensRadius,
          press: press,
          dark: dark,
        ),
        child: body,
      ),
    );
  }

  /// 单个图标：静止不动 —— 放大交给水滴的折射，不给图标挂每帧重建的动画。
  Widget _tabIcon(int i, bool dark) {
    final content = dark ? Colors.white : Colors.black;
    final accent = dark ? _accentDark : _accentLight;
    final on = i == widget.selected;

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            on
                ? (widget.items[i].selectedIcon ?? widget.items[i].icon)
                : widget.items[i].icon,
            // demo `Modifier.size(24.dp)`。
            size: 24,
            color: on ? accent : content.withValues(alpha: 0.88),
          ),
          const SizedBox(height: 1),
          Text(
            widget.items[i].label,
            // demo `MiuixTheme.textStyles.footnote2`（11sp，行高 1）。
            style: TextStyle(
              fontSize: 11,
              height: 1,
              fontWeight: FontWeight.w500,
              color: on ? accent : content.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  void _select(int i) {
    // 每一次点击都完整播一遍「dock 放大 → 水滴鼓起 → 滑到那一格 → 收掉」。
    //
    // 这条**由 demo 的弹簧时序保证**，不是自造的时间轴：
    //   · `press()` 把 lift 推向 1（LensLift：ζ=1、response 0.25s）；
    //   · 中心弹簧飞向目标（BottomRestingCenter：ζ=0.85、response 0.4s）；
    //   · `release()` 只是登记意图 —— 真正的回落要等
    //     `liftedFor ≥ 0.22s` 且中心离目标 ≤ 8dp。
    //
    // 所以点**当前这一格**（位移为 0）时也不是「点了没反应」：
    // 0.22s 的最短保持足以看清一鼓一收，而且节奏是弹簧的，
    // 不是一条固定曲线播完就断。
    _drag.animateToValue(i.toDouble());
    // 对齐「校园跑组队匹配」APP 的 Dock 振动：
    //   · 点当前页签不震动（视觉上的鼓起 → 回落照常保留）；
    //   · 切到未选中页签只在落定时给一次系统 selectionClick，无自定义波形。
    if (i == widget.selected) return;
    AppHaptics.selectionClick();
    widget.onChanged(i);
  }
}

class _CapsuleClipper extends CustomClipper<Path> {
  final double radius;
  const _CapsuleClipper(this.radius);

  @override
  Path getClip(Size size) {
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    return Path()..addRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)),
    );
  }

  @override
  bool shouldReclip(_CapsuleClipper old) => old.radius != radius;
}

/// 水滴这一帧的几何快照。图标层挖洞、水膜折射都从同一个 [_selectorGeo] 取，
/// 保证「洞里空出来的形状」与「水膜画回去的形状」是同一个。
@immutable
class _SelectorGeo {
  /// 水滴左边缘（dock 坐标系，含 panelOffset）。
  final double left;

  /// demo 的液态鼓包偏移。
  final double panel;

  final double press;
  final double scaleX;
  final double scaleY;
  final double grow;

  /// 水滴局部尺寸（拉伸前）。
  final double width;
  final double height;

  /// dock 整体尺寸。缩放原点（`Transform.scale` 默认以中心为原点）要用它。
  final double dockWidth;
  final double barHeight;

  const _SelectorGeo({
    required this.left,
    required this.panel,
    required this.press,
    required this.scaleX,
    required this.scaleY,
    required this.grow,
    required this.width,
    required this.height,
    required this.dockWidth,
    required this.barHeight,
  });

  /// 水滴中心在屏幕（dock 坐标系，已含 grow）里的位置。
  ///
  /// 竖直方向必须居中对齐 dock：水滴是 `SizedBox(height: 56)` 被父级
  /// `Positioned.fill` 顶端对齐的，所以它自己的中心在 28，而 dock 的中心
  /// 在 32 —— 差的那 4 就是挖洞与折射结果错位的量。
  Offset get center => Offset(left + panel + width / 2, barHeight / 2);

  Offset get dockCenter => Offset(dockWidth / 2, barHeight / 2);
}

/// 在图标层上挖掉水滴覆盖的那块，只保留洞外的图标。
///
/// 为什么要挖：`DockLensPainter` 的采样源是**透明底**的图标抓图，折射结果在
/// 笔画之外是透明的 —— 不挖的话原图标会从这些缝隙里透出来，与放大后的那份
/// 并排显示，就是「一层多余的图标」。demo 的 backdrop 是屏幕上真实像素
/// （不透明），天生就盖得住，所以它不需要挖。
class _HoleClipper extends CustomClipper<Path> {
  /// 洞（抓图坐标系）。null = 不挖。
  final RRect? hole;

  const _HoleClipper(this.hole);

  @override
  Path getClip(Size size) {
    final keep = Path()..addRect(Offset.zero & size);
    final h = hole;
    if (h == null) return keep;
    return Path.combine(PathOperation.difference, keep, Path()..addRRect(h));
  }

  @override
  bool shouldReclip(_HoleClipper old) => old.hole != hole;
}

/// 选择器「玻璃本体」：表面色 + 内阴影 + 轮廓光 —— **逐项照 demo 的滑块**。
///
/// demo 的滑块（`MiuixLiquidBottomBar.kt` 的 `drawBackdrop` + `innerShadow`）
/// 只有这三笔，没有外投影：
///
/// | 项目 | demo | 这里 |
/// | --- | --- | --- |
/// | 表面色 | `10% × (1-p)` 叠 `3% × p` | [DockGlass.fill]（等价 lerp） |
/// | 内阴影 | `innerShadow(radius = 8.dp × p, color = Black(0.15), alpha = p)` | 同 |
/// | 轮廓光 | `pillHighlight(extraDegrees = 90°, alpha = p)`，色 `White(0.12)` | 同 |
///
/// 之前多画了一笔 0.18 × press 的外投影，水滴落地时会在栏内投出一圈灰边，
/// 与 demo 的「滑块就是一块贴平的水」不一样，这轮去掉。
///
/// 单独拎成 painter 的理由不变：这几笔**每帧都随 press 变**，而折射着色器
/// 每帧只改 uniform。合成一个 painter 比让 `GlassSurface` 重建整棵 widget 树
/// 便宜一个数量级（没有 ClipPath / clipper / Paint 的新分配，也没有
/// BackdropFilter）。
class _SelectorChromePainter extends CustomPainter {
  final double radius;
  final double press;
  final bool dark;

  const _SelectorChromePainter({
    required this.radius,
    required this.press,
    required this.dark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final p = press.clamp(0.0, 1.0);
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final shape = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)),
      );

    // ① 表面色：静息 10%，按住 3%（深色压黑、浅色提白）。
    canvas.drawPath(shape, Paint()..color = DockGlass.fill(dark, p));

    // ② 内阴影：demo `innerShadow(radius = 8.dp × p, color = Black(0.15), alpha = p)`。
    //    半径随按压增长、透明度同步从 0 到 0.15 —— 按下去像被压凹了一点。
    if (p > 0.003) {
      final ring = Path.combine(
        PathOperation.difference,
        Path()..addRect((Offset.zero & size).inflate(8 * p * 3 + 32)),
        shape,
      );
      canvas.save();
      canvas.clipPath(shape);
      canvas.drawPath(
        ring,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.15 * p)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 8 * p * 0.55),
      );
      canvas.restore();
    }

    // ③ 轮廓光：demo `pillHighlight`（`extraDegrees = 90°`，alpha = pressProgress，
    //    色 `White(0.12)`，BloomStroke 1dp + 2dp 内模糊）。静息不画 —— 滑块静息
    //    只是一块贴平的半透明面，亮边留给按下的那一瞬。
    if (p > 0.003) {
      canvas.drawPath(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: 0.12 * p)
          ..blendMode = BlendMode.plus
          ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 0.25),
      );
    }
  }

  @override
  bool shouldRepaint(_SelectorChromePainter old) =>
      old.press != press || old.dark != dark || old.radius != radius;
}

/// 几何与表面色常量 —— **逐项照 demo 的 `MiuixLiquidBottomBar` 取值**。
///
/// 用户这轮的要求：「把 demo 的 dock 大小 / 形变 / 位置当作范本」。所以这里
/// 不再做任何等比缩放，六个数字与 demo 一一对应：
///
/// | 项目 | demo | 这里 |
/// | --- | --- | --- |
/// | 外胶囊高 | `height(64.dp)` | [barHeight] = 64 |
/// | 内层 / 滑块高 | `height(56.dp)` | [innerHeight] = [lensHeight] = 56 |
/// | 容器内边距 | `padding(4.dp)` | [pad] = 4 |
/// | 按压缩放 | `lerp(1, 1 + 16.dp/width, press)` | [growPx] = 16 |
/// | 水滴按下缩放 | `pressedScale = 78f / 56f` | [pressedScale] = 1.39286 |
/// | 滑块宽 | `width(tabWidthDp)` | [lensScale] = 1（与格子等宽） |
///
/// 【为什么 [lensScale] 从 1.1 回到 1.0】
/// 之前把水滴做得比一格宽 10%、比内层高 6dp，是为了「水滴盖住相邻两格」的
/// 观感。demo 里滑块**就是一格大小**（56 × tabWidth），「超出栏外」的其实是
/// 按压时 scale 到 78/56 ≈ 1.39 的那一下，加上折射把图标放大。两处一起放大
/// 就变成「常年一个偏大的水滴 + 按下再胀一圈」—— 用户说的「大小太难看了」
/// 指的就是这个偏大的本体。现在本体交给 demo，溢出只由按下那一下产生。
abstract final class DockGlass {
  /// 整条 dock 高度（demo `height(64.dp)`）。
  static const double barHeight = 64;

  /// 图标格 / 滑块高度（demo 内层 `height(56.dp)`）。
  static const double innerHeight = 56;

  /// 内容左右内边距（demo `padding(4.dp)`）。
  static const double pad = 4;

  /// 按住时容器放大（demo `lerp(1f, 1f + 16.dp.toPx()/width, press)`）。
  static const double growPx = 16;

  /// 水滴按下时的缩放（demo `DampedDragAnimation(pressedScale = 78f / 56f)`）。
  ///
  /// 直接从 APK `classes5.dex 0x009312` 读出：`const v42, #float 1.39286`，
  /// 紧跟着就是 `DampedDragAnimation.<init>` —— 第 6 个参数就是 `pressedScale`。
  ///
  /// 56 × 1.39286 ≈ 78dp，而 dock 栏只有 64dp → **上下各溢出 7dp**。
  /// 这就是「长按的时候水滴变大的幅度会超过 dock 栏」。
  static const double pressedScale = 78 / 56;

  /// 滑块本体相对一格的宽度系数。demo 的滑块 `width(tabWidthDp)` = 与格子等宽。
  static const double lensScale = 1;

  /// 滑块本体高度，与图标格一致（56）。
  static const double lensHeight = innerHeight;
  static const double lensRadius = lensHeight / 2;

  static double growFor(double width, double growPx, double press) {
    if (width <= 0) return 1;
    return 1 + growPx / width * press;
  }

  /// 滑块表面色：静息 10%，按住 3%。
  ///
  /// demo 的 `onDrawSurface` 是两笔叠加：`10% × (1 - progress)` 再叠
  /// `3% × progress`；等价于在「10% ↔ 3%」之间线性过渡，所以这里用 lerp。
  /// 深色压黑、浅色提白 —— 浅色原来也压 3% 黑，水滴在亮背景上会发灰。
  static Color fill(bool dark, double press) {
    final p = press.clamp(0.0, 1.0);
    final base = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.black.withValues(alpha: 0.10);
    final pressed = dark
        ? Colors.black.withValues(alpha: 0.03)
        : Colors.white.withValues(alpha: 0.03);
    return Color.lerp(base, pressed, p)!;
  }
}
