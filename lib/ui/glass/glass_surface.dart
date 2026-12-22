/// 液态玻璃底层：实时背景折射 + 模糊 + 表面色 + 高光 / 内阴影 / 投影。
///
/// 【为什么不再截图】
/// 旧实现用 `RepaintBoundary.toImage()` 抓一张整屏快照，再由片元着色器采样。
/// 快照是**静态**的：滚动/拖动时玻璃里的画面不跟着变，而且每次 toImage
/// 都要 GPU→CPU 回读，一帧几十毫秒，这就是「移动很卡、看不到实时折射」的根因。
///
/// 【现在的做法】
/// `BackdropFilter(filter: ImageFilter.shader(...))`：Impeller 每帧把玻璃**背后
/// 的真实画面**作为 sampler2D 注入着色器（见 painting.dart:4426 与引擎
/// runtime_effect_filter_contents.cc 的 `memcpy(uniforms, size)`）。着色器在
/// 圆角矩形边缘做 SDF 折射 + 7 通道色散，再与 blur 串成滤镜链——和
/// AndroidLiquidGlass 的 `drawBackdrop { blur; lens }` 完全同构，且全程在 GPU、
/// 无回读，移动时实时变化。
///
/// 【为什么不用 LayoutBuilder】
/// `LayoutBuilder` 只能拿到父给的**约束上限**，拿不到 child 的实际尺寸。放进
/// `Column` / 纵向列表时上限是 ∞（算不出形状 → ClipPath 整块失效），放进
/// `Center` 时上限是整屏（玻璃被撑成整屏）。所以改用 `Stack`：玻璃层用
/// `Positioned.fill` 铺满，Stack 自身尺寸由非定位的 child 决定——child 多大，
/// 玻璃就多大。形状与半径在 `CustomClipper.getClip(size)` /
/// `CustomPainter.paint(size)` 里拿到真实尺寸再算，不再依赖布局阶段猜。
///
/// 坐标系：作为 imageFilter 时 `FlutterFragCoord()` 与注入的 uSize 都是**像素**，
/// 因此半径 / 折射高度 / 位移都要乘 dpr。高光画笔仍在逻辑坐标（CustomPaint）。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'lens.dart';

/// 效果链里的一项（保留 API，调用方不用改）。
abstract class GlassEffect {
  const GlassEffect();
}

/// 提饱和（对齐原实现 vibrancy：saturation 1.5）。
class GlassVibrancy extends GlassEffect {
  final double saturation;
  const GlassVibrancy({this.saturation = 1.5});
}

/// 高斯模糊（逻辑像素 sigma）。
class GlassBlur extends GlassEffect {
  final double sigma;
  const GlassBlur(this.sigma);
}

/// 背景源占位：实时实现不再需要快照，保留类与 [invalidate]/[capture] 让
/// shell 与旧调用方零改动；所有方法为 no-op。
class GlassBackdrop {
  GlassBackdrop({required this.key});
  final GlobalKey key;
  int revision = 0;
  bool get isReady => true;
  Future<ui.Image>? capture(double dpr) => null;
  void invalidate() {}
}

/// 向下传递背景来源（保留兼容；实时实现不依赖它）。
class GlassScope extends InheritedWidget {
  final GlassBackdrop? backdrop;
  const GlassScope({super.key, required this.backdrop, required super.child});

  static GlassBackdrop? backdropOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>()?.backdrop;

  @override
  bool updateShouldNotify(GlassScope old) => old.backdrop != backdrop;
}

/// 玻璃表面：背后内容实时折射 + 模糊，表面色，高光 / 内阴影 / 投影。
/// 全局材质档位。
///
/// 关（默认）：不跑折射 shader、不画高光/内阴影，只留一层低 sigma 模糊，
/// 适合中低端机与省电场景；开：完整的实时折射 + 色散 + 轮廓光。
/// 变更时通过 [revision] 通知所有 GlassSurface 重绘，设置页一拨就全局生效。
///
/// 【v1.24.6 起不再有「滚动期 / 切后台挂起模糊」这一档】
/// 1.24.1 曾把滚动与切后台时的玻璃降级成纯色，理由是「滚动是光栅化瓶颈」。
/// 但用户实测后明确指出：书架卡是**封面图片加载**造成的，不是模糊；滚动时
/// 组件后面（顶部标题带、Dock）突然没了模糊，观感非常割裂。现已整档移除，
/// 模糊在所有状态下都保留。
class GlassQuality {
  GlassQuality._();

  static bool advanced = false;

  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static void setAdvanced(bool value) {
    if (advanced == value) return;
    advanced = value;
    revision.value++;
  }
}

class GlassSurface extends StatefulWidget {
  final double radius;
  final List<GlassEffect> effects;
  final double refractionHeight;
  final double refractionAmount;

  /// 内部放大倍率（实时路径）：0.08 → 玻璃背后的内容看起来大 8%。
  /// 水滴选择器靠它把图标「放大在水里」，0 = 只弯边缘不放大。
  final double depthEffect;
  final bool chromatic;
  final GlassHighlight highlight;
  final GlassInnerShadow innerShadow;
  final Color? shadowColor;
  final double shadowBlur;
  final Offset shadowOffset;
  final Color? surfaceColor;
  final Color fallbackColor;
  final Path Function(Size size)? pathBuilder;
  final Widget? child;

  /// 是否启用实时折射着色器。
  ///
  /// 只有 Dock 这种大块玻璃该开：每开一个 `GlassSurface` 就要多一个
  /// `ImageFilter.shader` 的离屏层，设置页里几十个开关/按钮全开会把
  /// GPU 拖死，而且小尺寸（40×24 的开关钮）折射出来只有一团糊。
  /// 默认 false = 走纯 blur 的老路径，与 v51 的观感一致。
  final bool live;

  /// 无视全局「高级材质」开关，永远走完整材质（含着色器）。
  ///
  /// 谨慎使用：GLES 设备上 ImageFilter.shader 可能链接失败。
  final bool forceAdvanced;

  /// 只强制画高光 / 内阴影（纯 CPU 画笔，不走着色器）。
  ///
  /// Dock 是这套设计的主角：折射、色散、双峰高光缺一项就不是液态玻璃了。
  /// 它只有 400×64 一小块，代价可控，所以不受省电档影响。
  final bool forceHighlight;

  /// 玻璃当前的缩放比（**外部驱动**，只给容器这种「整条被 Transform 放大」
  /// 的场景用）：Dock 按下时整条胶囊被放大，透镜边带必须等比变厚，否则
  /// 玻璃变大而 24dp 的边带不变，观感会从「厚玻璃」退成「薄薄一层膜」。
  ///
  /// 传 `ValueListenable` 而不是普通 `double`，是因为容器的 widget 树是
  /// 缓存着建的（每帧重建会连带重建一堆 Paint）；这里只让 GlassSurface
  /// 自己在值变了的时候重算滤镜链。
  final ValueListenable<double>? lensScale;

  const GlassSurface({
    super.key,
    this.radius = 32,
    this.effects = const <GlassEffect>[],
    this.refractionHeight = 24,
    this.refractionAmount = 24,
    this.depthEffect = 0,
    this.chromatic = false,
    this.highlight = const GlassHighlight(),
    this.innerShadow = GlassInnerShadow.none,
    this.shadowColor,
    this.shadowBlur = 16,
    this.shadowOffset = const Offset(0, 6),
    this.surfaceColor,
    this.fallbackColor = const Color(0x33FFFFFF),
    this.pathBuilder,
    this.child,
    this.live = false,
    this.forceAdvanced = false,
    this.forceHighlight = false,
    this.lensScale,
  });

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  ui.FragmentShader? _lens;
  ui.FragmentShader? _hl;

  /// 滤镜缓存：`ImageFilter` 没有值相等，重建一次就是一个新对象，
  /// `BackdropFilter` 会当成换了滤镜 → 重新分配离屏缓冲 + 重跑整条链。
  /// 所以参数没变就直接把上一次的对象还回去。
  ui.ImageFilter? _filterCache;
  String _filterSig = '';
  ui.ImageFilter? _simpleCache;
  double _simpleSigma = 0;

  @override
  void initState() {
    super.initState();
    GlassQuality.revision.addListener(_onQualityChanged);
    widget.lensScale?.addListener(_onLensScaleChanged);
    _createShaders();
    if (!GlassShaders.isReady) {
      GlassShaders.ensure().then((_) {
        if (!mounted) return;
        setState(() => _createShaders());
      });
    }
  }

  @override
  void didUpdateWidget(covariant GlassSurface old) {
    super.didUpdateWidget(old);
    if (old.lensScale != widget.lensScale) {
      old.lensScale?.removeListener(_onLensScaleChanged);
      widget.lensScale?.addListener(_onLensScaleChanged);
      _filterSig = '';
    }
  }

  /// Dock 按压缩放逐帧变化：透镜边带要跟着等比变厚，所以滤镜链每次都要重算。
  ///
  /// 这里不 `setState` —— `lensScale` 是 `ValueListenable`，只在
  /// `_buildFilter()` 里读值；挂一个空监听会让它每帧触发重建整棵子树（容器
  /// 那层有一堆 Paint），反而更贵。真正的重建由 `AnimatedBuilder` 驱动。
  void _onLensScaleChanged() {
    _filterSig = '';
  }

  void _onQualityChanged() {
    if (!mounted) return;
    _filterSig = '';
    _simpleCache = null;
    setState(() {});
  }

  void _createShaders() {
    _lens?.dispose();
    _hl?.dispose();
    _lens = GlassShaders.newRealtime();
    _hl = GlassShaders.newHighlight();
  }

  @override
  void dispose() {
    GlassQuality.revision.removeListener(_onQualityChanged);
    widget.lensScale?.removeListener(_onLensScaleChanged);
    _lens?.dispose();
    _hl?.dispose();
    super.dispose();
  }

  /// 关闭高级材质时的替代方案：不做折射/色散，只留 [sigma] 的高斯模糊。
  /// 这是移动端最便宜的「毛玻璃」——单趟高斯，没有 shader、没有每帧重采样。
  ///
  /// [sigma] 取调用方 `effects` 里的 [GlassBlur]，**不再写死 6**：水滴滑块
  /// 只声明折射、没有 GlassBlur，写死 6 就会在按下时把底下的图标糊成一块
  /// 蓝雾（「水滴里是个糊块」就是这么来的）。
  ui.ImageFilter? _buildSimpleFilter(double sigma) {
    if (sigma <= 0) return null;
    if (_simpleSigma == sigma) return _simpleCache;
    _simpleSigma = sigma;
    return _simpleCache = ui.ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: TileMode.clamp,
    );
  }

  /// 玻璃自身在 backdrop 纹理里的逻辑矩形（相对屏幕左上角）。
  ///
  /// [GlassScope.backdrop] 非空的场景（Dock）里，backdrop 的取样区就是整屏，
  /// 纹理左上角 = 屏幕左上角；没有 scope 时 `BackdropFilter` 的输入同样是
  /// 从屏幕原点起的整帧，所以一律用全局坐标。
  ///
  /// 拿不到 render box（首帧 / 组件在测试里还没布局）时返回 null，shader 侧
  /// 退回「整块纹理就是玻璃」的老行为，不画错也不崩。
  Rect? _glassRect() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    // 祖先有 Transform（Dock 按下整条放大）时 `size` 是布局尺寸、不含缩放，
    // 用 `localToGlobal` 把右下角也换出去，两个角一比就得到**屏幕上的**
    // 实际矩形，缩放 / 位移全自动跟上。
    final bottomRight = box.localToGlobal(box.size.bottomRight(Offset.zero));
    final rect = Rect.fromPoints(topLeft, bottomRight);
    if (rect.width <= 0 || rect.height <= 0) return null;
    return rect;
  }

  /// 玻璃当前的缩放比（1 = 未缩放）。
  ///
  /// [GlassSurface.lensScale] 优先（由调用方按每帧的 press 直接给），否则从
  /// 渲染树里反推 —— 后者只在父级重建时才更新，Dock 这种「整条缓存着建、
  /// 只靠 Transform 每帧变」的场景必须用前者。
  double get _glassScale {
    final driven = widget.lensScale?.value;
    if (driven != null && driven.isFinite && driven > 0) {
      return driven.clamp(1.0, 3.0);
    }
    return _measureScale();
  }

  /// 从渲染树反推缩放比（1 = 未缩放）。
  ///
  /// Dock 按下时整条走 `Transform.scale`：**折射必须跟着放大**，否则玻璃变大
  /// 而 24dp 的透镜边带不变，边带相对整块玻璃变薄，观感从「厚玻璃」退成
  /// 「薄薄一层膜」。用户 v1.23.100 原话：「dock栏本身存在折射，放大的话折射
  /// 跟着放大」。
  ///
  /// 取宽高两个方向里较小的那个：Dock 是等比缩放，两者相等；万一将来出现
  /// 非等比缩放，按小的来不会让边带越过短边一半。
  double _measureScale() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return 1;
    if (box.size.width <= 0 || box.size.height <= 0) return 1;
    final rect = _glassRect();
    if (rect == null) return 1;
    final sx = rect.width / box.size.width;
    final sy = rect.height / box.size.height;
    final s = math.min(sx, sy);
    // 极端脏值（布局未稳 / 祖先有 0 缩放）不放大折射，避免 NaN 边缘。
    if (!s.isFinite || s <= 0) return 1;
    return s.clamp(1.0, 3.0);
  }

  /// blur ∘ lens（与 Kyant 的 effect chain 同序）。
  ///
  /// `ImageFilter.compose(outer, inner)` = outer(inner(source))：先模糊再折射。
  ui.ImageFilter? _buildFilter() {
    var sigma = 0.0;
    var saturation = 1.0;
    for (final e in widget.effects) {
      if (e is GlassBlur) sigma = e.sigma;
      if (e is GlassVibrancy) saturation = e.saturation;
    }

    // 什么都不做（没有模糊、折射高度 0、无内部放大）= 透传。
    final nothing =
        sigma <= 0 && widget.refractionHeight <= 0 && widget.depthEffect == 0;
    if (nothing) return _filterCache = null;

    if (!GlassQuality.advanced && !widget.forceAdvanced) {
      // 省电档跑不了折射着色器，只能把模糊落地：有 GlassBlur 就糊，
      // 没有就不建层——以前写死 sigma 6，水滴一按下就把图标糊成一块蓝雾。
      return _filterCache = _buildSimpleFilter(sigma);
    }

    final shader = _lens;
    final canShader =
        widget.live && shader != null && ui.ImageFilter.isShaderFilterSupported;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    // 玻璃自身在**backdrop 纹理**里的像素矩形。
    //
    // `ImageFilter.shader` 下的 `FlutterFragCoord()` 是整块 backdrop 的物理
    // 像素坐标（`glass_drop.frag` 那边已经按这个约定在跑），而引擎注入的
    // 第一个 uniform 是**纹理**尺寸 —— 也就是整屏。早期实现把纹理尺寸当成
    // 玻璃尺寸，`sd` 于是恒为正、整块玻璃走 pass-through：Dock 容器写了
    // `refractionHeight = 24` 却一点弯折都没有，用户看到的就是「只有一层
    // 白色模糊，不是折射」。
    final rect = _glassRect();
    final originPx = rect == null
        ? Offset.zero
        : Offset(rect.left * dpr, rect.top * dpr);
    final sizePx = rect == null
        ? Size.zero
        : Size(rect.width * dpr, rect.height * dpr);
    final hasRect = !sizePx.isEmpty;

    // 玻璃当前的缩放比（Dock 按下整条放大 → 折射跟着放大）。
    final glassScale = _glassScale;

    // 参数签名：只要它没变，上一条滤镜链就还能原样复用。
    final sig =
        '${widget.live}|$sigma|$saturation|$dpr|${widget.radius}|'
        '${widget.refractionHeight}|${widget.refractionAmount}|'
        '${widget.depthEffect}|${widget.chromatic}|'
        '$originPx|$sizePx|$glassScale|'
        '${identityHashCode(shader)}';
    if (sig == _filterSig) return _filterCache;
    _filterSig = sig;

    // 折射全关（高度 0 + 无内部放大）且不模糊：着色器只会原样透传背景，
    // 这条链等于「一次全屏拷贝」。直接不建 layer，静止态零 GPU 成本 ——
    // demo 的选择器在 pressProgress=0 时 lens(0,0)，效果本来就与透传等价。
    final idle =
        widget.refractionHeight <= 0 && widget.depthEffect == 0 && sigma <= 0;
    if (idle) return _filterCache = null;

    if (!canShader && sigma <= 0) return _filterCache = null;

    ui.ImageFilter? lensFilter;
    // 折射量 0、无内部放大、也没要提饱和 → 这一趟着色器就是「原样采样」，
    // 等于多一次全幅纹理读 + 一次离屏。Dock 容器、只有 GlassBlur 的弹层都会
    // 走到这里：省掉它等于整条玻璃少跑一趟，画面像素完全不变。
    final lensIdentity =
        widget.refractionHeight <= 0 &&
        widget.depthEffect == 0 &&
        (saturation - 1).abs() < 0.001;
    // 首帧布局还没量到玻璃矩形时，先用纯模糊顶一帧；若直接拿 0 原点
    // 建透镜滤镜，镜片会按整屏算，第一帧颜色和折射都不对，后面的重建
    // 看起来就像闪一下。
    if (canShader && !lensIdentity && (hasRect || sigma <= 0)) {
      // 引擎注入了 uSize（纹理像素），而几何就是 `Rect::MakeSize(texture)`，
      // 所以 fragCoord 与 uSize 同单位（都是像素）。
      //
      // 半径 / 折射高度 / 折射位移都先乘**玻璃当前缩放比** [glassScale]，
      // 再乘 dpr：Dock 按下整条被 `Transform.scale` 放大时，透镜边带跟着
      // 一起变厚变深，观感才是「一整块厚玻璃被放大」，而不是「玻璃变大、
      // 边却还是原来那么薄」。用户 v1.23.100：「dock栏本身存在折射，放大的
      // 话折射跟着放大」。
      final s = glassScale;
      final r = widget.radius * s * dpr;
      shader
        ..setFloat(2, r)
        ..setFloat(3, r)
        ..setFloat(4, r)
        ..setFloat(5, r)
        ..setFloat(6, widget.refractionHeight * s * dpr)
        ..setFloat(7, -widget.refractionAmount * s * dpr)
        ..setFloat(8, widget.depthEffect)
        ..setFloat(9, widget.chromatic ? 1 : 0)
        // 提饱和在着色器里做：`ImageFilter.matrix` 是**几何变换**矩阵，
        // 拿它套颜色矩阵会把背景整块拉歪（曾把整页画成白屏）。
        ..setFloat(10, saturation)
        // 玻璃自身的像素矩形（相对 backdrop 纹理左上角）。取不到时传 0，
        // shader 退化为「整块纹理就是玻璃」的旧行为。
        ..setFloat(11, hasRect ? originPx.dx : 0)
        ..setFloat(12, hasRect ? originPx.dy : 0)
        ..setFloat(13, hasRect ? sizePx.width : 0)
        ..setFloat(14, hasRect ? sizePx.height : 0);
      lensFilter = ui.ImageFilter.shader(shader);
    }

    final blurFilter = sigma > 0
        ? ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.clamp,
          )
        : null;

    // 增艳已经并进折射着色器（uSaturation），这里不再叠 ColorFilter。
    if (lensFilter == null) return _filterCache = blurFilter;
    if (blurFilter == null) return _filterCache = lensFilter;
    return _filterCache = ui.ImageFilter.compose(
      outer: lensFilter,
      inner: blurFilter,
    );
  }

  @override
  Widget build(BuildContext context) {
    final driven = widget.lensScale;
    if (driven == null) return _build(driven: false);
    // Dock 按压缩放时，每帧都要按新的缩放比重建折射滤镜 —— 由
    // `ValueListenableBuilder` 驱动，只重建 GlassSurface 自己这棵子树，
    // 不影响外面的图标层 / 选择器。
    return ValueListenableBuilder<double>(
      valueListenable: driven,
      builder: (context, _, _) => _build(driven: true),
    );
  }

  Widget _build({required bool driven}) {
    final filter = _buildFilter();
    final child = widget.child ?? const SizedBox.expand();

    // 有滤镜时表面色叠在实时画面上；没滤镜时用 fallback 托底避免透成黑洞。
    final Color surface = filter == null
        ? Color.alphaBlend(
            widget.surfaceColor ?? const Color(0x00000000),
            widget.fallbackColor,
          )
        : (widget.surfaceColor ?? const Color(0x00000000));

    final shapeLayer = Positioned.fill(
      child: IgnorePointer(
        child: ClipPath(
          clipper: _PathClipper(widget.radius, widget.pathBuilder),
          child: filter != null
              ? BackdropFilter(
                  filter: filter,
                  child: ColoredBox(color: surface),
                )
              : ColoredBox(color: surface),
        ),
      ),
    );

    final hasShadow = (widget.shadowColor?.a ?? 0) > 0;
    final needOverlay =
        (GlassQuality.advanced || widget.forceHighlight) &&
        ((widget.highlight.color.a > 0 && widget.highlight.alpha > 0) ||
            (widget.innerShadow.alpha > 0 && widget.innerShadow.radius > 0));

    return Stack(
      fit: StackFit.loose,
      // 阴影要画到形状外面，所以不能裁。
      clipBehavior: Clip.none,
      children: [
        shapeLayer,
        child,
        if (hasShadow)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _GlassShadowPainter(
                  radius: widget.radius,
                  pathBuilder: widget.pathBuilder,
                  color: widget.shadowColor!,
                  blur: widget.shadowBlur,
                  offset: widget.shadowOffset,
                ),
              ),
            ),
          ),
        if (needOverlay)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _GlassOverlayPainter(
                  radius: widget.radius,
                  pathBuilder: widget.pathBuilder,
                  highlight: widget.highlight,
                  innerShadow: widget.innerShadow,
                  highlightShader: _hl,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 圆角矩形路径：圆角自动收敛到短边一半以内（胶囊 / 小方块通用）。
Path glassShape(double radius, Path Function(Size size)? builder, Size size) {
  if (builder != null) return builder(size);
  final r = math.min(radius, math.min(size.width, size.height) / 2);
  return Path()
    ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(r)));
}

class _PathClipper extends CustomClipper<Path> {
  final double radius;
  final Path Function(Size size)? builder;
  const _PathClipper(this.radius, this.builder);
  @override
  Path getClip(Size size) => glassShape(radius, builder, size);
  @override
  bool shouldReclip(_PathClipper old) =>
      old.radius != radius || old.builder != builder;
}

/// 玻璃**外**的投影：裁掉形状内部，只让阴影留在轮廓外圈。
class _GlassShadowPainter extends CustomPainter {
  final double radius;
  final Path Function(Size size)? pathBuilder;
  final Color color;
  final double blur;
  final Offset offset;

  const _GlassShadowPainter({
    required this.radius,
    required this.pathBuilder,
    required this.color,
    required this.blur,
    required this.offset,
  });

  @override
  bool shouldRepaint(covariant _GlassShadowPainter old) =>
      old.radius != radius ||
      old.color != color ||
      old.blur != blur ||
      old.offset != offset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || color.a <= 0) return;

    final shape = glassShape(radius, pathBuilder, size);
    final rect = Offset.zero & size;
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(rect.inflate(blur * 3 + 48)),
      shape,
    );
    canvas.save();
    canvas.clipPath(outside);
    canvas.translate(offset.dx, offset.dy);
    canvas.drawPath(
      shape,
      Paint()
        ..color = color
        ..maskFilter = ui.MaskFilter.blur(
          ui.BlurStyle.normal,
          blur > 0 ? blur * 0.5 : 0.5,
        ),
    );
    canvas.restore();
  }
}

/// 玻璃**上面**的装饰层：轮廓高光 + 内阴影。
/// 折射/模糊已由 BackdropFilter 完成，这里只画"表面之上"的东西。
class _GlassOverlayPainter extends CustomPainter {
  final double radius;
  final Path Function(Size size)? pathBuilder;
  final GlassHighlight highlight;
  final GlassInnerShadow innerShadow;
  final ui.FragmentShader? highlightShader;

  const _GlassOverlayPainter({
    required this.radius,
    required this.pathBuilder,
    required this.highlight,
    required this.innerShadow,
    required this.highlightShader,
  });

  @override
  bool shouldRepaint(covariant _GlassOverlayPainter old) =>
      old.radius != radius ||
      old.highlight != highlight ||
      old.innerShadow != innerShadow ||
      old.highlightShader != highlightShader;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final shape = glassShape(radius, pathBuilder, size);

    // 轮廓高光：1~2px 描边 + 轻微模糊，方向性着色器当画笔。
    final hlShader = highlightShader;
    if (hlShader != null &&
        highlight.color.a > 0 &&
        highlight.alpha > 0 &&
        highlight.width > 0) {
      final rect = Offset.zero & size;
      final rr = math.min(radius, math.min(size.width, size.height) / 2);
      final c = highlight.color;
      final a = c.a * highlight.alpha;
      hlShader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, rr)
        ..setFloat(3, rr)
        ..setFloat(4, rr)
        ..setFloat(5, rr)
        ..setFloat(6, c.r * a)
        ..setFloat(7, c.g * a)
        ..setFloat(8, c.b * a)
        ..setFloat(9, a)
        ..setFloat(10, highlight.angleDegrees * 3.141592653589793 / 180)
        ..setFloat(11, highlight.falloff)
        ..setFloat(12, highlight.backFill);

      final strokeWidth = highlight.width * 2;
      canvas.save();
      canvas.clipRect(rect);
      canvas.drawPath(
        shape,
        Paint()
          ..shader = hlShader
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..blendMode = highlight.blendMode
          ..maskFilter = ui.MaskFilter.blur(
            ui.BlurStyle.normal,
            highlight.width * 0.5,
          ),
      );
      canvas.restore();
    }

    // 内阴影：轮廓外的环反向灌进来，只在内侧留一圈暗边。
    if (innerShadow.alpha > 0 && innerShadow.radius > 0) {
      final rect = Offset.zero & size;
      final outer = Path()..addRect(rect.inflate(innerShadow.radius * 3 + 32));
      final ring = Path.combine(PathOperation.difference, outer, shape);
      canvas.save();
      canvas.clipPath(shape);
      canvas.translate(-innerShadow.offset.dx, -innerShadow.offset.dy);
      canvas.drawPath(
        ring,
        Paint()
          ..color = innerShadow.color.withValues(
            alpha: innerShadow.color.a * innerShadow.alpha,
          )
          ..maskFilter = ui.MaskFilter.blur(
            ui.BlurStyle.normal,
            innerShadow.radius * 0.55,
          ),
      );
      canvas.restore();
    }
  }
}
