/// 仿真翻页 —— 与 `bbd_reader_flip` 的 `bezier_page_turn.dart` **同一套几何**。
///
/// 【这次是照搬，不是重写】
/// 上一版（v1.33.4 / 1.33.5）是「照着感觉重做」的简化几何：折痕采样成 24 段
/// 折线、半平面裁切、两端用 `Opacity(0.01)` + 端点显隐遮丑。结果就是用户
/// 看到的「还是没用这个 demo 的效果」和「翻页会闪」。
///
/// 现在按 demo 逐段搬：
///
///   · 屏幕被折痕严格切成两半（`halfPlane`），两半都**完整渲染**，
///     任意手指位置 / 任意折痕角度都不缺块、不退化；
///   · 折痕 = 锚点 A(W, cy) 与触点 T 的中垂线；A 侧整片沿折痕**镜像**到 T 侧；
///   · 锚点纵坐标**连续**（按在哪就是哪）：cy=0 右上角单角卷、cy=H/2 整条边齐卷；
///   · 书脊守位：折痕与上下边缘的交点不得越过 `_spineGuard`，否则左上书角
///     会被连根掀起（那是装订侧，不能翻）；
///   · 进度 t：翻下一页 0→1，翻上一页 **1→0**（同一套几何的倒放，不是镜像重做）；
///   · 末端对齐：t≥0.9995（下一页）/ t≤0.0005（上一页）直接画目标页整页，
///     与 commit 之后的静止页逐像素一致 —— 这是「不闪」的另一半。
///
/// 【参考的是旧包 `(1).1`，不是磁盘上的 v28 源码】
/// 解包核对：`(1).1` 里有 `_paintMirror` / `_calcBezier` / `_spineGuard`，
/// **没有** `_paintCurlCylinder`（=0）。所以对应源码是 `.bak_before_v28`，
/// 渲染是「折痕半平面 + 整片镜像」的硬纸翻折，不是 v28 的圆柱卷页。
/// 本文件按 `.bak_before_v28` 的 `_paintMirror` 搬。
///
/// 【为什么不闪】
/// demo 的页面是缓存的 `ui.Picture`（`pictureBuilder`），落页前后画的是**同一个
/// 对象**，没有「图片↔widget」的跳变。我方页面是 widget，只能抓图。三处对照：
///   1. 抓图用 `toImageSync()`（同步），不是 `await toImage()`（第一帧必空）；
///   2. `_commit()` **不清** `_pageCache` / `_plates`，落页帧立刻有图接上动画末帧；
///   3. `didUpdateWidget()` 里父级把 index 回填成 `_index` 时**不 Reset** ——
///      那是进度同步，不是跳章；否则会把刚保住的快照清掉，静止帧没图只能让
///      widget 顶着，下一帧才抓到，那一下就是闪。
/// 没有图时画家什么都不画、让底下 widget 顶着，**绝不画纸色白板兜底**。
///
/// 【只删了暗部阴影】
/// 用户要求「除了暗部的阴影不要用」，所以这些整块没搬：
///   · `_drawTopPageShadow` / `_drawBottomPageShadow` / `_drawBackAreaShadow`；
///   · `_paintMirror` 里 16 层同心描边的掀起投影、底页压暗、折痕两侧渐变带。
/// **几何、镜像、纸色透印（0.70 + drawPaint）全部保留** —— 那是形状，不是阴影。
///
/// 另外没搬 `TurnMode.flip` / `_paintFlip`：demo 里 `_onUpdate` 两个分支都赋
/// `TurnMode.curl`，只有 `debugFreezeFlip` 这个调试钩子能进 3D 那条路，
/// release 里是死代码。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 拖过 `0.7 × min(w,h)` 就走到 t = 1（demo 的 `q` 口径）。
const double _fullTurnDistance = 0.7;

/// 点击 / 自动翻页的时长（demo `turnNext` / `turnPrevious` 的 380ms）。
const Duration _autoTurnDuration = Duration(milliseconds: 380);

/// 外层点击翻页用的控制器。
class PageTurnController {
  _PageTurnViewState? _state;

  /// dir = 1 下一页，-1 上一页。动画中调用会被忽略。
  void turn(int dir) {
    final s = _state;
    if (s == null || !s.mounted) return;
    if (dir > 0) {
      s.turnNext();
    } else {
      s.turnPrevious();
    }
  }

  bool get isAnimating => _state?._anim.isAnimating ?? false;

  /// 测试 / 调试钩子 —— 与 demo 的 `debugTouchForTest` / `debugCornerForTest` /
  /// `debugTForTest` / `debugTopForTest` / `debugBotForTest` 一一对应。
  ///
  /// 折痕几何是私有实现细节，外面只能看到「画出来的样子」；这些读数让回归
  /// 测试能直接盯住「哪一页被掀起、锚点落在哪、书脊有没有被切」。
  ({
    double t,
    bool next,
    double cornerX,
    double cornerY,
    Offset touch,
    int top,
    int bot,
  })?
  get debugFrame {
    final s = _state;
    if (s == null) return null;
    return (
      t: s._t,
      next: s._next,
      cornerX: s._cornerX,
      cornerY: s._cornerY,
      touch: s._touch,
      top: s._topIdx,
      bot: s._botIdx,
    );
  }
}

class PageTurnView extends StatefulWidget {
  const PageTurnView({
    super.key,
    required this.pageCount,
    required this.index,
    required this.itemBuilder,
    required this.onChanged,
    required this.paperColor,
    this.controller,
    this.duration = const Duration(milliseconds: 460),
  });

  final int pageCount;
  final int index;
  final IndexedWidgetBuilder itemBuilder;

  /// 落页回调。含越界：-1 表示需要上一章，pageCount 表示需要下一章。
  final ValueChanged<int> onChanged;

  /// 纸张底色（没取到图时的底、纸背透印色）。
  final Color paperColor;

  final PageTurnController? controller;
  final Duration duration;

  @override
  State<PageTurnView> createState() => _PageTurnViewState();
}

class _PageTurnViewState extends State<PageTurnView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  Tween<double>? _tweenT;

  // ---- 几何状态（与 demo 同名同义）----
  double _t = 0;
  bool _active = false;
  bool _next = true;
  double _cornerX = 0;
  double _cornerY = 0;
  Size _size = Size.zero;
  late int _index;
  bool _manualTouch = false;
  Offset _manualPos = Offset.zero;
  Offset _touch = Offset.zero;

  // ---- 手势 ----
  Offset _down = Offset.zero;
  bool _dragging = false;
  Axis? _dragAxis;
  double _q = 0;

  // ---- 页面快照 ----
  final GlobalKey _kPrev = GlobalKey();
  final GlobalKey _kCur = GlobalKey();
  final GlobalKey _kNext = GlobalKey();
  final Map<int, ui.Image> _plates = <int, ui.Image>{};
  final Map<int, Widget> _pageCache = <int, Widget>{};
  bool _captureScheduled = false;

  int get _count => widget.pageCount;
  bool get _canGoNext => _index < _count - 1;
  bool get _canGoPrev => _index > 0;

  int get _topIdx => _next ? _index : (_index - 1).clamp(0, _count - 1);
  int get _botIdx => _next ? (_index + 1).clamp(0, _count - 1) : _index;

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    _anim = AnimationController(vsync: this, duration: widget.duration)
      ..addListener(_onTick);
    widget.controller?._state = this;
  }

  @override
  void didUpdateWidget(PageTurnView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?._state = null;
      widget.controller?._state = this;
    }
    if (old.duration != widget.duration) _anim.duration = widget.duration;
    // 父级**真的换了页**才对齐（`index` 这个 prop 本身变了）。
    //
    // demo 写的是 `if (!_active && widget.index != _index)`。在这里不行：
    // 我方阅读页的 `onChanged` 是往上抛给宿主去落进度的，宿主只要有一次
    // 「重建了但 index 没变」，就会把刚刚翻过去的页**又拽回来**（闪一下）。
    // 用「prop 前后是否相同」判据，既不会拽回，也不会漏掉跳章 / 改字号那种
    // 父级强制换页。
    if (!_active && widget.index != old.index) {
      final int incoming = widget.index;
      // 落页后父级把进度同步回来，widget.index 会从旧页变成刚落的新页。
      // 这时 incoming == _index（我方已经翻过去了）——**不能清快照**，否则
      // 静止帧没图、只能让 widget 顶着，下一帧才抓到，那一下就是闪。
      // 只有父级传来的页和我方当前页**不一致**（跳章 / 外部定位）才真的 Reset。
      if (incoming == _index) {
        // 进度回填，什么都不做：保留页缓存与快照。
      } else {
        _index = incoming;
        _pageCache.clear();
        _dropPlates();
      }
    }
    if (old.pageCount != widget.pageCount) {
      _pageCache.clear();
      _dropPlates();
    }
  }

  @override
  void dispose() {
    widget.controller?._state = null;
    _anim.dispose();
    _dropPlates();
    super.dispose();
  }

  void _onTick() {
    final Tween<double>? tw = _tweenT;
    if (tw != null) setState(() => _t = tw.evaluate(_anim));
  }

  // ---------------- 页面快照（同步） ----------------

  void _dropPlates() {
    for (final img in _plates.values) {
      img.dispose();
    }
    _plates.clear();
  }

  /// 这一帧需要的三张底片。`_index` 最后挂 → 画在最上面，静止时就是可见页。
  List<MapEntry<int, GlobalKey>> get _deck {
    if (_count <= 0) return const <MapEntry<int, GlobalKey>>[];
    final out = <MapEntry<int, GlobalKey>>[];
    void add(int i, GlobalKey k) {
      final c = i.clamp(0, _count - 1);
      if (out.any((e) => e.key == c)) return;
      out.add(MapEntry<int, GlobalKey>(c, k));
    }

    add(_index - 1, _kPrev);
    add(_index + 1, _kNext);
    add(_index, _kCur);
    return out;
  }

  Widget _pageOf(int i) {
    if (_count <= 0) return const SizedBox.shrink();
    final safe = i < 0 ? 0 : (i >= _count ? _count - 1 : i);
    return _pageCache[safe] ??= widget.itemBuilder(context, safe);
  }

  void _scheduleCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (!mounted) return;
      final bool got = _captureNow();
      // 抓齐后裁掉 deck 之外的旧快照：每张 image 几十 MB，连翻几百页会 OOM。
      // 只在**静止帧**裁 —— 动画帧里 deck 基于旧 index，而动画末帧要画的目标页
      // 虽也在新 deck 内，但保险起见不在动画期 dispose。
      _prunePlates();
      if (got && mounted) setState(() {});
    });
  }

  /// 只保留当前 deck（prev / cur / next）三张快照。
  /// 落页后 deck 已经指向新 index，翻走那侧的旧页此刻没人会画，可以安全释放。
  void _prunePlates() {
    if (_active) return;
    final Set<int> keep = _deck.map((e) => e.key).toSet();
    final List<int> stale = _plates.keys
        .where((k) => !keep.contains(k))
        .toList();
    for (final int k in stale) {
      _plates.remove(k)?.dispose();
    }
  }

  /// 同步取图。返回是否拿到了新图。
  bool _captureNow() {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    var got = false;
    for (final e in _deck) {
      if (_plates.containsKey(e.key)) continue;
      final ro = e.value.currentContext?.findRenderObject();
      if (ro is! RenderRepaintBoundary) continue;
      if (ro.size.width < 4 || ro.size.height < 4) continue;
      try {
        final img = ro.toImageSync(pixelRatio: dpr.clamp(1.0, 3.0));
        _plates[e.key]?.dispose();
        _plates[e.key] = img;
        got = true;
      } catch (_) {
        // 还没 paint 过（首帧 / 无光栅化环境）：这一帧让 widget 顶着，下一帧再取。
      }
    }
    return got;
  }

  void _ensurePlates() {
    // 拖动开始那一刻同步取一次：deck 上一帧已经 paint 过，`toImageSync` 可用。
    if (_deck.every((e) => _plates.containsKey(e.key))) return;
    _captureNow();
  }

  void _drawPlate(Canvas canvas, int index) {
    final img = _plates[index];
    if (img == null) {
      // 绝不能用纸色兜底：那会在还没取到图的一帧糊出一张白纸（用户说的「闪」）。
      // 底下 deck 里那张页面 widget 顶着，逐像素就是目标页。
      return;
    }
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Offset.zero & _size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  // ---------------- 几何（demo 原样） ----------------

  /// 书脊守位：折痕起点不得越过这条线（随进度收尾线性放开到 0）。
  double _spineGuard(double prog) {
    final double s = ((prog - 0.80) / 0.20).clamp(0.0, 1.0);
    return _size.width * 0.26 * (1 - s);
  }

  /// 把触点夹回「折痕不切书脊」的安全锥内。
  ///
  /// 折痕 = A 与 T 的中垂线；它与上/下边缘的交点必须留在 x ≥ guard，否则
  /// 左上角 / 左下角会随折走的纸一起被掀起来（书脊被翻动）。
  Offset _clampTouchForSpine(Offset a, Offset t, double guard) {
    if (guard <= 0) return t;
    final double w = _size.width;
    final double h = _size.height;
    final double safe = w - guard;
    double dx = t.dx - a.dx;
    if (dx > -1) dx = -1; // 触点始终在右侧锚点左边
    final double rMax = h - a.dy > 1 ? safe / (h - a.dy) : 1e6;
    final double rMin = a.dy > 1 ? -safe / a.dy : -1e6;
    double r = (t.dy - a.dy) / dx;
    if (r > rMax) r = rMax;
    if (r < rMin) r = rMin;
    final Offset cand = Offset(a.dx + dx, a.dy + r * dx);

    bool clears(Offset p) {
      final double ddx = p.dx - a.dx;
      if (ddx.abs() < 1e-6) return false;
      final double rr = (p.dy - a.dy) / ddx;
      final double mx = (a.dx + p.dx) * 0.5;
      final double my = (a.dy + p.dy) * 0.5;
      return mx + rr * my >= guard && mx - rr * (h - my) >= guard;
    }

    if (clears(cand)) return cand;
    double lo = 0;
    double hi = 1;
    for (int i = 0; i < 24; i++) {
      final double mid = (lo + hi) * 0.5;
      final Offset p = Offset(
        a.dx + (cand.dx - a.dx) * mid,
        a.dy + (cand.dy - a.dy) * mid,
      );
      if (clears(p)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return Offset(a.dx + (cand.dx - a.dx) * lo, a.dy + (cand.dy - a.dy) * lo);
  }

  void _setCorner(double cx, double cy) {
    _cornerX = cx;
    _cornerY = _size.height <= 0 ? cy : cy.clamp(0.0, _size.height);
  }

  bool _nearLiftableEdge(Offset p) {
    final double w = _size.width;
    final double h = _size.height;
    final double e = (w < h ? w : h) * 0.18;
    final bool right = p.dx >= w - e;
    final bool bottom = p.dy >= h - e && p.dx >= w * 0.30;
    return right || bottom;
  }

  bool _nearCorner(Offset p) {
    final double w = _size.width;
    final double h = _size.height;
    final double r = math.min(w, h) * 0.22;
    for (final Offset c in <Offset>[
      const Offset(0, 0),
      Offset(w, 0),
      Offset(0, h),
      Offset(w, h),
    ]) {
      if ((p - c).distance <= r) return true;
    }
    return false;
  }

  /// 卷曲进度 t 对应的渲染触点（t=0 平展，t=1 退到对侧屏外）。
  ///
  /// 轨迹纵向随锚点连续插值：cy=0 走上半，cy=H/2 走正中（整条边齐卷），
  /// cy=H 走下半。两个方向共用同一条轨迹 => 同一几何，只是时间方向相反。
  Offset _touchAtT(double t) {
    final double w = _size.width;
    final double h = _size.height;
    final double f = h <= 0 ? 0.0 : (_cornerY / h).clamp(0.0, 1.0);
    final double cy = ui.lerpDouble(h * 0.24, h * 0.76, f)!;
    final double fy = ui.lerpDouble(-0.04 * h, 1.04 * h, f)!;
    final Offset near = Offset(w * 0.90, cy);
    // 用户要求「翻上一页从最左边开始」：demo 的 far.x=-0.5W 会让 t=1 时
    // 折痕落在 x≈0.25W（看着像从中间冒出来）。推到 -W 后折痕起点贴住左边缘。
    // 两方向共用这条轨迹，t≥0.9995 画整页对齐兜底，落地不跳。
    final Offset far = Offset(-w, fy);
    return Offset.lerp(near, far, t)!;
  }

  Path _rectPath() => Path()
    ..moveTo(0, 0)
    ..lineTo(_size.width, 0)
    ..lineTo(_size.width, _size.height)
    ..lineTo(0, _size.height)
    ..close();

  // ---------------- 绘制（demo `_paint` / `_paintMirror`） ----------------

  void _paint(Canvas canvas, Size size) {
    final bool active = _active && _size.width > 0;
    if (active) {
      // prog: 0=平展（本页铺满屏）, 1=完全折过去（露出对侧那页）。
      // 翻下一页 _t 由 0→1；翻上一页 _t 由 1→0。两个方向都直接取 prog = _t
      // —— 翻上一页天然就是翻下一页的时间倒放。
      final double prog = _t;
      final Offset anchor = Offset(_cornerX, _cornerY);
      final Offset raw = _manualTouch ? _manualPos : _touchAtT(prog);
      // 书脊守位**只对手动拖拽生效**：手指按在上/下角时会拉出斜折痕，
      // 可能把装订侧的书角连根掀起，所以要夹。自动翻页（点击/控制器）的
      // 锚点固定在右边缘正中、折痕恒竖直，根本不会切书脊；若照样套 guard，
      // far=-W 的轨迹会在 prog<0.8 被夹死在 x=0.26W，到 prog>0.8 才放开 ——
      // 用户看到的「翻一半动画消失」「从中间冒出来」正源于此。
      // 自动段放开 guard，纸才能一路翻出（进）屏幕外。
      final double guard = _manualTouch ? _spineGuard(prog) : 0.0;
      _touch = _clampTouchForSpine(anchor, raw, guard);
    }
    if (!active) {
      // 静止时由 deck 里那张页面 widget 顶着；取到图之后画上去，逐像素相同。
      if (_plates.containsKey(_index)) _drawPlate(canvas, _index);
      return;
    }
    // 图还没就绪（首帧 / 无光栅化环境）：**什么都不画**，让 deck 顶上那一页
    // 顶着。绝不能用纸色兜底 —— 那会在拖动第一帧糊出一张白纸。
    if (_plates[_topIdx] == null || _plates[_botIdx] == null) return;
    // 卷角末帧对齐到「翻页完成」整页，消除与 commit 后整页的跳变（文字闪烁）。
    if (_next && _t >= 0.9995) {
      _drawPlate(canvas, _botIdx);
      return;
    }
    if (!_next && _t <= 0.0005) {
      _drawPlate(canvas, _topIdx);
      return;
    }
    _paintMirror(canvas, size);
  }

  /// 整页翻转（唯一翻页渲染）。
  ///
  /// 折痕 = 锚点 A(W,cy) 与触点 T 的中垂线（直线，永不失真）。
  /// 屏幕被折痕严格切成两半：
  ///   · A 侧（含锚点）→ 纸被折走，露出下一页；
  ///   · T 侧（触点侧）→ 顶页正面 + 从 A 侧折过来的纸背镜像。
  /// 两侧都完整渲染，任意手指位置 / 任意折痕角度都不缺块、不退化。
  void _paintMirror(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    // sheet = 正在翻动的那一页（next 时 = i，prev 时 = i-1）；
    // revealed = 露出来的那一页（next 时 = i+1，prev 时 = i）。
    final int sheetIdx = _topIdx;
    final int revealedIdx = _botIdx;

    // 整页先铺底：翻出后要露出的那一页（A 侧折走后露出的就是它）。
    _drawPlate(canvas, revealedIdx);

    final Offset a = Offset(_cornerX, _cornerY);
    final Offset t = _touch;
    final Offset axis = t - a;
    final double l = axis.distance;
    if (l < 2) {
      _drawPlate(canvas, sheetIdx);
      return;
    }
    final Offset n = axis / l; // 折痕法线 A→T
    final Offset m = (a + t) * 0.5; // 折痕中点
    final Offset u = Offset(-n.dy, n.dx); // 折痕方向
    final double th = math.atan2(u.dy, u.dx); // 折痕倾角
    final double s = 4.0 * (w + h);

    // 半平面路径（sign=+1 → n 正侧/T 侧；sign=-1 → n 负侧/A 侧），限大矩形。
    Path halfPlane(double sign) {
      final Offset d = n * s * sign;
      return Path()
        ..moveTo(m.dx + u.dx * (-s), m.dy + u.dy * (-s))
        ..lineTo(m.dx + u.dx * s, m.dy + u.dy * s)
        ..lineTo(m.dx + u.dx * s + d.dx, m.dy + u.dy * s + d.dy)
        ..lineTo(m.dx + u.dx * (-s) + d.dx, m.dy + u.dy * (-s) + d.dy)
        ..close();
    }

    final Path tHalf = Path.combine(
      PathOperation.intersect,
      _rectPath(),
      halfPlane(1),
    );
    final Path aHalf = Path.combine(
      PathOperation.intersect,
      _rectPath(),
      halfPlane(-1),
    );

    // 镜像矩阵：A 侧整片沿折痕翻到 T 侧。
    final Matrix4 mirror = Matrix4.identity()
      ..translateByDouble(m.dx, m.dy, 0, 1);
    mirror.multiply(Matrix4.rotationZ(th));
    mirror.multiply(Matrix4.diagonal3Values(1, -1, 1));
    mirror.multiply(Matrix4.rotationZ(-th));
    mirror.translateByDouble(-m.dx, -m.dy, 0, 1);

    // 1) T 侧：正在翻动的当前页正面（未被折走的保留部分）。
    canvas.save();
    canvas.clipPath(tHalf);
    _drawPlate(canvas, sheetIdx);
    canvas.restore();

    // 2) 折过来的纸：A 侧整片沿折痕镜像，落在 T 侧的「投影足迹」上。
    canvas.save();
    canvas.transform(mirror.storage);
    canvas.clipPath(aHalf); // 镜像域内的 A 侧 → 设备空间即足迹
    _drawPlate(canvas, sheetIdx);
    // 纸色透印：纸背透出一层底纸色，文字变成隐约可见的背面印痕。
    // demo `.bak_before_v28` 原值 = 0.70 + drawPaint（不是 0.34 + drawRect）。
    // drawRect 在镜像变换下只盖住原矩形、边角会露出未压暗的纸背；drawPaint 配合
    // 上面的 clipPath(aHalf) 正好压满整个足迹。
    canvas.drawPaint(
      Paint()..color = widget.paperColor.withValues(alpha: 0.70),
    );
    canvas.restore();
  }

  // ---------------- 手势（demo `_onDown` / `_onUpdate` / `_onEnd`）------

  void _onDown(DragDownDetails d) {
    if (_anim.isAnimating) {
      _dragging = false;
      return;
    }
    _down = d.localPosition;
    _dragging = true;
    _dragAxis = null;
    _manualTouch = false;
    // 铰链恒在右侧，锚点纵坐标取按下点的 y（连续）：按在边的任何位置都能
    // 拉起，按上角=斜折痕、按边中=竖直折痕整条边齐卷。
    _setCorner(_size.width, _down.dy);
  }

  void _onUpdate(DragUpdateDetails d) {
    if (_anim.isAnimating || !_dragging) return;
    final Offset p = d.localPosition;
    final double dxs = p.dx - _down.dx;
    final double dys = p.dy - _down.dy;

    if (_dragAxis == null) {
      if (dxs.abs() < 8 && dys.abs() < 8) return;
      final bool horiz = dxs.abs() >= dys.abs();
      bool wantNext;
      if (_nearCorner(_down)) {
        // 捏住页角拖拽：仍走同一套卷角，但要守住「可起翻边缘」。
        if (horiz) {
          if (dxs < 0) {
            if (!_nearLiftableEdge(_down)) return;
            wantNext = true;
          } else {
            wantNext = false;
          }
        } else {
          if (dys < 0) {
            if (!_nearLiftableEdge(_down)) return;
            wantNext = true;
          } else {
            wantNext = false;
          }
        }
      } else {
        wantNext = horiz ? (dxs < 0) : (dys < 0);
      }
      _dragAxis = horiz ? Axis.horizontal : Axis.vertical;
      _next = wantNext;
      _setCorner(_size.width, _down.dy);
      // 方向定了才知道要哪两张底片，第一帧就必须有。
      _ensurePlates();
    }

    final double w = _size.width;
    final double h = _size.height;
    // 只计起翻方向上的净位移；反拖越过按下点后，进度应归零而不是重新增长。
    final double displacement = _dragAxis == Axis.horizontal ? dxs : dys;
    final double dist = _next ? -displacement : displacement;
    final double q = (dist / (_fullTurnDistance * math.min(w, h))).clamp(
      0.0,
      1.0,
    );
    // 锚点 A 固定在按下点（_onDown 已设 _down.dy），触点 T 跟手移动 =>
    // 折痕从按下点向手指方向倾斜：按边中往左拉=竖直折痕，按上角往左下拖=斜折痕。
    _manualTouch = true;
    _manualPos = p;
    setState(() {
      // 进度归零时直接显示当前页，避免仍按反向触点绘制折痕。
      _active = q > 0;
      _q = q;
      _t = _next ? q : 1 - q;
    });
  }

  void _onEnd(DragEndDetails d) {
    if (!_dragging) return;
    _dragging = false;
    _manualTouch = false;
    if (_dragAxis == null || !_active) {
      if (mounted) setState(() => _active = false);
      return;
    }
    _settle(_q > 0.5);
  }

  void _onCancelGesture() {
    if (!_dragging) return;
    _dragging = false;
    _manualTouch = false;
    if (_dragAxis == null || !_active) {
      if (mounted) setState(() => _active = false);
      return;
    }
    _settle(false);
  }

  /// 手指抬起后的收尾：confirm = 翻过去，否则回弹。
  void _settle(bool confirm) {
    if (_next) {
      if (confirm && _canGoNext) {
        _animateTo(1.0, then: () => _commit(1));
      } else {
        _animateTo(
          0.0,
          then: () {
            if (mounted) setState(() => _active = false);
          },
        );
      }
    } else {
      if (confirm && _canGoPrev) {
        _animateTo(0.0, then: () => _commit(-1));
      } else {
        _animateTo(
          1.0,
          then: () {
            if (mounted) setState(() => _active = false);
          },
        );
      }
    }
  }

  void _commit(int delta) {
    if (!mounted) return;
    setState(() {
      _index = (_index + delta).clamp(0, _count - 1);
      _active = false;
      _t = delta > 0 ? 0.0 : 1.0;
      // 关键：这里**不清** `_pageCache` / `_plates`。
      // demo 的页面是缓存的 ui.Picture，落页前后画的是同一个对象，所以没有
      // 「图片↔widget」的跳变。我方若在落页这一帧把快照全部 dispose，静止分支
      // 就只能让底下 widget 顶着，下一帧才重新抓图 —— 那一下就是用户看到的闪。
      // 快照留着：落页帧 `_drawPlate(_index)` 立刻有图，逐像素接上动画末帧。
      // 真正的失效交给 `didUpdateWidget`（换章 / 改字号 / pageCount 变化）。
    });
    widget.onChanged(_index);
  }

  void _animateTo(double target, {VoidCallback? then, Duration? duration}) {
    _tweenT = Tween<double>(begin: _t, end: target);
    _anim.duration = duration ?? widget.duration;
    _anim.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      _t = target;
      then?.call();
    });
  }

  void _startProg({required bool next, Duration? duration}) {
    if (_anim.isAnimating) return;
    if (next && !_canGoNext) return;
    if (!next && !_canGoPrev) return;
    _ensurePlates();
    _manualTouch = false;
    setState(() {
      _next = next;
      // 点击 / 自动：锚点取右边缘正中 => 折痕竖直，上下两角同时被带动、
      // 整条边齐卷过去。
      _setCorner(_size.width, _size.height / 2);
      _active = true;
      _t = next ? 0.0 : 1.0;
    });
    _animateTo(
      next ? 1.0 : 0.0,
      duration: duration,
      then: () => _commit(next ? 1 : -1),
    );
  }

  /// 点击 / 自动翻下一页（两角齐卷，380ms）。
  void turnNext() => _startProg(next: true, duration: _autoTurnDuration);

  /// 点击 / 自动翻上一页（同一套纸卷引擎，时间倒放）。
  void turnPrevious() => _startProg(next: false, duration: _autoTurnDuration);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        _size = Size(c.maxWidth, c.maxHeight);
        final deck = _deck;
        // 还没取到图：这一帧让 widget 顶着，取到之后画家再盖上去。
        if (deck.any((e) => !_plates.containsKey(e.key))) _scheduleCapture();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanDown: _onDown,
          onPanUpdate: _onUpdate,
          onPanEnd: _onEnd,
          onPanCancel: _onCancelGesture,
          child: ClipRect(
            child: Stack(
              children: [
                for (final e in deck)
                  Positioned.fill(
                    child: RepaintBoundary(key: e.value, child: _pageOf(e.key)),
                  ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      willChange: true,
                      painter: _BezierPainter(this),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _BezierPainter extends CustomPainter {
  _BezierPainter(this.state);
  final _PageTurnViewState state;

  @override
  void paint(Canvas canvas, Size size) => state._paint(canvas, size);

  @override
  bool shouldRepaint(covariant _BezierPainter oldDelegate) => true;
}
