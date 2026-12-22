/// 共享元素飞行的「组件遮挡」层。
///
/// 问题：Flutter 的 Hero 飞行层挂在 Navigator Overlay 上，天然画在整页
/// （包括顶部栏、底部输入框）之上。AI 对话结果里的封面如果被列表视口裁掉
/// 了一半（上半截缩进顶部组件下面、或下半截压在输入框后面），起飞那一下
/// 整张封面会突然浮在组件上方，再飞进详情页；回来时也是先浮在组件上方飞，
/// 落位前才突然钻回组件后面。
///
/// 解法：只对登记过的 tag 前缀（AI 对话卡片 `ai-novel-*` / `ai-manga-*`）
/// 在飞行层里按「聊天页当前真正露出来的区域」把顶部组件、底部输入区的
/// 矩形从飞行画面里裁掉。聊天页被详情页盖住的部分不参与遮挡 —— 详情页的
/// 转场本身是横向滑入，所以这里用详情页路由当前的实际屏幕左边缘当边界，
/// 边界左侧（聊天页仍可见）才裁，边界右侧（详情页已盖上来）不裁。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../ios27/progressive_blur.dart';

/// 页面顶部渐进模糊带的几何信息。
///
/// `PageChrome` 把「状态栏 + 标题栏 + 34dp 渐隐支撑区」的带高挂在整页最外
/// 层。Hero 飞行层通过源/目的两个 Hero 的上下文各自拿到所在页面的带高，
/// 在飞行封面上叠加**同一条**渐进模糊着色器：封面在模糊带里时是糊的，离开
/// 模糊带往下/往目的地位置移动时逐渐清晰；返回时反向逐渐变糊直到隐入模糊带。
class HeroFrostGeometry extends InheritedWidget {
  const HeroFrostGeometry({
    super.key,
    required this.bandHeight,
    this.sigma = 10,
    required super.child,
  });

  /// 模糊带总高度（逻辑像素，从屏幕顶边起算）。
  final double bandHeight;

  /// 高斯 sigma（dp），与页面顶部模糊带一致。
  final double sigma;

  static HeroFrostGeometry? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HeroFrostGeometry>();

  @override
  bool updateShouldNotify(HeroFrostGeometry oldWidget) =>
      oldWidget.bandHeight != bandHeight || oldWidget.sigma != sigma;
}

/// 某个 Hero tag 前缀对应的遮挡矩形读取器（全局坐标，逻辑像素）。
typedef HeroOccluderResolver = List<Rect> Function();

/// 页面作用域内的浮层遮挡源。
///
/// 和按 tag 前缀登记的 AI 对话遮挡不同，这个作用域挂在页面容器上（Shell 的
/// Dock、聊天页的输入区等），页面里的任意封面 Hero 在起飞/落地时都能顺着
/// 上下文找到它。读取器返回当前**全局坐标**下的硬遮挡矩形（Dock 胶囊、
/// 输入框、队列条等），飞行层会据此先让封面脱出遮挡再飞往另一页，并在
/// 最终落回遮挡后面时继续按实时矩形裁剪。
class HeroOcclusionScope extends InheritedWidget {
  const HeroOcclusionScope({
    super.key,
    required this.resolver,
    this.aboveFlight = false,
    required super.child,
  });

  final HeroOccluderResolver resolver;

  /// true 表示这层遮挡会由页面自己在 Hero 飞行层上方实时重建（例如 Shell
  /// 的液态玻璃 Dock）：飞行层不再把它的矩形挖空，而是让封面真正从它下面
  /// 穿过，由上层遮挡自己采样背景做实时玻璃/模糊。
  final bool aboveFlight;

  static List<HeroOcclusionScope> scopesOf(BuildContext context) {
    final out = <HeroOcclusionScope>[];
    context.visitAncestorElements((element) {
      final w = element.widget;
      if (w is HeroOcclusionScope) out.add(w);
      return true;
    });
    return out;
  }

  static List<HeroOccluderResolver> resolversOf(BuildContext context) => [
    for (final s in scopesOf(context)) s.resolver,
  ];

  @override
  bool updateShouldNotify(HeroOcclusionScope oldWidget) =>
      oldWidget.resolver != resolver || oldWidget.aboveFlight != aboveFlight;
}

/// 一次封面飞行的「绕行矢量」。
///
/// `beginDelta` / `endDelta` 分别表示起飞端、落地端的封面要先从原位置平移
/// 多少才能完整脱离遮挡层（顶部渐进模糊带、Dock、输入框/对话框等）。
/// 偏移是相对端点自身的矢量，所以返回时底层页面仍在横向滑动、终点矩形逐帧
/// 更新，绕行点也会跟着终点一起移动。
class HeroFlightDetour {
  const HeroFlightDetour({
    this.beginDelta = Offset.zero,
    this.endDelta = Offset.zero,
    this.beginFrostCleared = false,
    this.endFrostCleared = false,
  });

  final Offset beginDelta;
  final Offset endDelta;

  /// 起/落两端是不是「原本压在顶部渐进模糊带里、专门向下脱出」。
  ///
  /// 两端都属于这种情况时，主航程必须先保持在同一水平线上横飞，等到了
  /// 详情页那一侧再竖直升上去；否则会在书架还露着的时候又抬回顶部模糊带，
  /// 看起来像刚出去又立刻钻回去。
  final bool beginFrostCleared;
  final bool endFrostCleared;

  bool get isNotEmpty => beginDelta != Offset.zero || endDelta != Offset.zero;
}

/// 登记 / 查询 Hero 飞行的遮挡信息与绕行信息。
class HeroFlightOcclusion {
  const HeroFlightOcclusion._();

  static final Map<String, HeroOccluderResolver> _byPrefix =
      <String, HeroOccluderResolver>{};
  static final Map<String, HeroFlightDetour> _detours =
      <String, HeroFlightDetour>{};

  /// 正在飞行、且需要页面把 aboveFlight 遮挡层抬到飞行层上方的次数。
  static final ValueNotifier<int> raisedFlightCount = ValueNotifier<int>(0);

  /// 当前活跃飞行里「底层页还露到屏幕哪里」的读取器。镜像 Dock 用它把
  /// 自己裁在底层页仍可见的区域内，避免顶层页滑上来后 Dock 还浮在上面。
  static final List<double Function()> _revealRightReaders =
      <double Function()>[];

  /// Shell 的镜像 Dock 已经插到飞行层上方（同一帧内先建后画，因此飞行层
  /// 可以在 paint 时跳过 Dock 挖洞，让封面真正从玻璃后面穿过去）。
  static bool raisedDockMounted = false;

  static double? revealRight() {
    for (final read in _revealRightReaders) {
      try {
        final v = read();
        if (v.isFinite) return v;
      } catch (_) {
        // 飞行层刚卸载：换下一个。
      }
    }
    return null;
  }

  static void _registerFlight(double Function() revealRight, bool raised) {
    _revealRightReaders.add(revealRight);
    if (raised) raisedFlightCount.value = raisedFlightCount.value + 1;
  }

  static void _unregisterFlight(double Function() revealRight, bool raised) {
    _revealRightReaders.remove(revealRight);
    if (raised && raisedFlightCount.value > 0) {
      raisedFlightCount.value = raisedFlightCount.value - 1;
    }
  }

  static void registerPrefix(String prefix, HeroOccluderResolver resolver) {
    if (prefix.isEmpty) return;
    _byPrefix[prefix] = resolver;
  }

  static void unregisterPrefix(String prefix) {
    _byPrefix.remove(prefix);
  }

  static String? _matchPrefix(Object tag) {
    final s = tag.toString();
    String? best;
    for (final k in _byPrefix.keys) {
      if (!s.startsWith(k)) continue;
      if (best == null || k.length > best.length) best = k;
    }
    return best;
  }

  static bool hasPrefixFor(Object tag) => _matchPrefix(tag) != null;

  /// 当前 tag 的遮挡矩形；没登记 / 读取失败返回空表（不裁）。
  static List<Rect> occludersFor(Object tag) {
    final key = _matchPrefix(tag);
    if (key == null) return const <Rect>[];
    try {
      return _byPrefix[key]!();
    } catch (_) {
      return const <Rect>[];
    }
  }

  static HeroFlightDetour? detourFor(Object tag) => _detours[tag.toString()];

  static void setDetour(Object tag, HeroFlightDetour detour) {
    final key = tag.toString();
    if (detour.isNotEmpty) {
      _detours[key] = detour;
    } else {
      _detours.remove(key);
    }
  }

  /// 飞行开始时由 `heroFlightCover` 调用：量出起落两端各自被什么挡住、
  /// 需要先平移到哪里才算完全出来，并记在同一个 tag 下给 [HeroCoverRectTween]
  /// 使用。没有屏幕尺寸或读不到 Hero 矩形时退回直线飞行。
  static void prepareCoverFlight({
    required Object tag,
    required BuildContext flightContext,
    required BuildContext fromHeroContext,
    required BuildContext toHeroContext,
  }) {
    final screen =
        MediaQuery.maybeSizeOf(flightContext) ??
        MediaQuery.maybeSizeOf(fromHeroContext) ??
        MediaQuery.maybeSizeOf(toHeroContext);
    if (screen == null || screen.width <= 0 || screen.height <= 0) {
      _detours.remove(tag.toString());
      return;
    }

    ({Offset delta, bool frostCleared}) measure(BuildContext heroContext) {
      // Hero 补间的起落点都是相对各自路由的 subtree 坐标（不含 Cupertino
      // 转场位移）。这里也必须在同一坐标系里量：否则推入详情页时它还在屏幕
      // 右侧外面、返回时书架被底页视差推到左侧 -1/3 屏宽，封面矩形会落到
      // 屏幕外，heroFlightClearDelta 的「留在屏幕内」检查直接拒绝绕行。
      final routeRo = ModalRoute.of(heroContext)?.subtreeContext
          ?.findRenderObject();
      final rect = _heroRectInRouteSpace(heroContext, routeRo);
      if (rect == null || rect.isEmpty) {
        return (delta: Offset.zero, frostCleared: false);
      }
      final scopeRo =
          routeRo is RenderBox && routeRo.attached && routeRo.hasSize
          ? routeRo
          : null;
      Rect toRouteSpace(Rect r) {
        if (scopeRo == null) return r;
        final mapped = Rect.fromPoints(
          scopeRo.globalToLocal(r.topLeft),
          scopeRo.globalToLocal(r.bottomRight),
        );
        return mapped.isFinite ? mapped : r;
      }

      final blockers = <Rect>[];
      for (final resolver in HeroOcclusionScope.resolversOf(heroContext)) {
        try {
          blockers.addAll(resolver().map(toRouteSpace));
        } catch (_) {
          // 浮层刚卸载：忽略这一帧读不到的遮挡矩形。
        }
      }
      // 兼容旧的按前缀登记（AI 对话封面）；同时作用域里也会提供同一张
      // 输入区矩形，重复矩形在清障里不会造成额外偏移。
      blockers.addAll(occludersFor(tag).map(toRouteSpace));
      final frost = HeroFrostGeometry.maybeOf(heroContext);
      final rawBand = frost?.bandHeight;
      final band = rawBand != null && rawBand.isFinite && rawBand > 0
          ? rawBand
          : null;
      final delta = heroFlightClearDelta(
        rect: rect,
        occluders: blockers,
        frostBandHeight: band,
        screen: screen,
      );
      var frostCleared = false;
      if (band != null && delta != Offset.zero) {
        final underFrost = rect.top < band - 0.01 && rect.bottom > 0.01;
        final moved = rect.shift(delta);
        frostCleared =
            underFrost && moved.top >= band + kHeroFlightClearGap - 0.5;
      }
      return (delta: delta, frostCleared: frostCleared);
    }

    final from = measure(fromHeroContext);
    final to = measure(toHeroContext);
    setDetour(
      tag,
      HeroFlightDetour(
        beginDelta: from.delta,
        endDelta: to.delta,
        beginFrostCleared: from.frostCleared,
        endFrostCleared: to.frostCleared,
      ),
    );
  }

  /// 只给测试用。
  static void resetForTest() {
    _byPrefix.clear();
    _detours.clear();
    raisedFlightCount.value = 0;
    _revealRightReaders.clear();
    raisedDockMounted = false;
  }
}

/// 读取 Hero 上下文对应 RenderBox 在所属路由子树坐标系里的矩形。
///
/// 路由的 Cupertino 转场位移在 [ModalRoute.subtreeContext] 外层，Hero 自己的
/// 补间也是相对该子树计算的，所以端点遮挡测量不能直接用 `localToGlobal`。
Rect? _heroRectInRouteSpace(BuildContext context, RenderObject? routeRo) {
  final ro = context.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  if (routeRo is RenderBox && routeRo.attached && routeRo.hasSize) {
    final m = ro.getTransformTo(routeRo);
    final rect = MatrixUtils.transformRect(m, Offset.zero & ro.size);
    if (rect.isFinite && !rect.isEmpty) return rect;
  }
  return heroGlobalRect(context);
}

/// 读取 Hero 上下文对应 RenderBox 当前在屏幕上的全局矩形。
Rect? heroGlobalRect(BuildContext context) {
  final ro = context.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  final off = ro.localToGlobal(Offset.zero);
  if (!off.dx.isFinite || !off.dy.isFinite) return null;
  if (!ro.size.width.isFinite || !ro.size.height.isFinite) return null;
  return Rect.fromLTWH(off.dx, off.dy, ro.size.width, ro.size.height);
}

/// 封面脱出遮挡层时和遮挡边缘保留的呼吸间距（逻辑像素）。
const double kHeroFlightClearGap = 6;

bool _heroRectsOverlap(Rect a, Rect b) =>
    a.left < b.right - 0.01 &&
    a.right > b.left + 0.01 &&
    a.top < b.bottom - 0.01 &&
    a.bottom > b.top + 0.01;

/// 计算一张封面要完整脱出所有遮挡（顶部渐进模糊带 + Dock/输入框等硬遮挡）
/// 所需的最小平移矢量。
///
/// 顶部模糊带和底部 Dock/输入框都是贴边浮层：前者只能向下出，后者只能向上
/// 出；若遇到居中浮层则在上/下/左/右四个方向里挑位移最小且仍在屏幕内的
/// 方向。返回 [Offset.zero] 表示本来就没被挡住，或空间不够无法完整脱出
/// （不做半吊子绕行）。
Offset heroFlightClearDelta({
  required Rect rect,
  required List<Rect> occluders,
  double? frostBandHeight,
  required Size screen,
  double gap = kHeroFlightClearGap,
}) {
  if (rect.isEmpty || screen.width <= 0 || screen.height <= 0) {
    return Offset.zero;
  }
  final blockers = <Rect>[];
  if (frostBandHeight != null &&
      frostBandHeight.isFinite &&
      frostBandHeight > 0) {
    blockers.add(Rect.fromLTRB(0, 0, screen.width, frostBandHeight));
  }
  blockers.addAll(occluders);
  if (blockers.isEmpty) return Offset.zero;

  var current = rect;
  var total = Offset.zero;
  for (var step = 0; step < 8; step++) {
    Rect? hit;
    for (final b in blockers) {
      if (b.width <= 0 || b.height <= 0) continue;
      if (_heroRectsOverlap(current, b)) {
        hit = b;
        break;
      }
    }
    if (hit == null) return total;
    final o = hit;
    final candidates = <Offset>[
      Offset(0, o.top - gap - current.bottom), // 往上出
      Offset(0, o.bottom + gap - current.top), // 往下出
      Offset(o.left - gap - current.right, 0), // 往左出
      Offset(o.right + gap - current.left, 0), // 往右出
    ];
    Offset? best;
    var bestScore = double.infinity;
    for (final d in candidates) {
      if (d.dx.abs() < 0.01 && d.dy.abs() < 0.01) continue;
      final moved = current.shift(d);
      if (moved.left < -0.5 ||
          moved.top < -0.5 ||
          moved.right > screen.width + 0.5 ||
          moved.bottom > screen.height + 0.5) {
        continue;
      }
      if (_heroRectsOverlap(moved, o)) continue;
      var score = d.distance;
      // 同等距离优先上下脱出，横向移动略贵一点，避免封面突然横甩。
      if (d.dx != 0) score *= 1.12;
      if (score < bestScore) {
        bestScore = score;
        best = d;
      }
    }
    if (best == null) return Offset.zero;
    current = current.shift(best);
    total += best;
  }
  return Offset.zero;
}

/// 封面 Hero 的三点式飞行矩形：被遮住的一端先沿直线完整脱出遮挡，再飞向
/// 另一端；返回时路径完全反向。
///
/// 时间按路径分段加权（脱出段额外加 [detourWeightBonus]，避免 20dp 的小
/// 脱出被主航程压成一闪而过）；尺寸只在主航程里从源尺寸插值到目标尺寸，
/// 脱出/钻回段保持端点原尺寸，这样脱出时不会因为封面变大又重新压回遮挡。
class HeroCoverRectTween extends RectTween {
  HeroCoverRectTween({required this.tag, super.begin, super.end});

  final Object tag;

  /// 脱出/钻回段的额外时间权重（逻辑像素等价的距离）。
  static const double detourWeightBonus = 72.0;

  @override
  Rect? lerp(double t) {
    final b = begin;
    final e = end;
    if (b == null || e == null) return super.lerp(t);
    final detour = HeroFlightOcclusion.detourFor(tag);
    if (detour == null || !detour.isNotEmpty) return Rect.lerp(b, e, t);

    final hasBegin = detour.beginDelta != Offset.zero;
    final hasEnd = detour.endDelta != Offset.zero;
    final start = b.topLeft;
    final outEnd = b.shift(detour.beginDelta).topLeft;
    final tuckStart = e.shift(detour.endDelta).topLeft;
    final finish = e.topLeft;

    final segFrom = <Offset>[];
    final segTo = <Offset>[];
    final segWeights = <double>[];
    void addSegment(Offset from, Offset to, double bonus) {
      final len = (to - from).distance;
      if (len <= 0.001) return;
      segFrom.add(from);
      segTo.add(to);
      segWeights.add(len + bonus);
    }

    final outLen = (outEnd - start).distance;
    final mainLen = (tuckStart - outEnd).distance;
    final tuckLen = (finish - tuckStart).distance;
    final outWeight = hasBegin && outLen > 0.001
        ? outLen + detourWeightBonus
        : 0.0;
    final tuckWeight = hasEnd && tuckLen > 0.001
        ? tuckLen + detourWeightBonus
        : 0.0;

    if (outWeight > 0) addSegment(start, outEnd, detourWeightBonus);
    if (mainLen > 0.001) {
      // 两端都原本压在顶部渐进模糊带里：先在同一高度横飞到另一侧，再竖直
      // 上去落位。直接斜着飞的话，书架还露着的时候封面就会提前抬回顶部
      // 模糊带，看着像刚脱出去又立刻被糊了一次。
      final cruise =
          detour.beginFrostCleared &&
          detour.endFrostCleared &&
          (outEnd.dy - tuckStart.dy).abs() > 0.5 &&
          (outEnd.dx - tuckStart.dx).abs() > 0.5;
      if (cruise) {
        final safeY = outEnd.dy > tuckStart.dy ? outEnd.dy : tuckStart.dy;
        if (outEnd.dy < safeY - 0.5) {
          // 返回方向：先在详情页一侧竖着降到安全高度，再横飞回去。
          final corner = Offset(outEnd.dx, safeY);
          addSegment(outEnd, corner, 0);
          addSegment(corner, tuckStart, 0);
        } else {
          // 去详情页：先在安全高度横飞过去，到了详情页上方再升上去。
          final corner = Offset(tuckStart.dx, safeY);
          addSegment(outEnd, corner, 0);
          addSegment(corner, tuckStart, 0);
        }
      } else {
        addSegment(outEnd, tuckStart, 0);
      }
    }
    if (tuckWeight > 0) addSegment(tuckStart, finish, detourWeightBonus);
    if (segWeights.isEmpty) return Rect.lerp(b, e, t);

    final totalWeight = segWeights.fold<double>(0, (a, w) => a + w);
    final tt = t.clamp(0.0, 1.0);
    var remain = tt * totalWeight;
    var pos = segFrom.first;
    for (var i = 0; i < segWeights.length; i++) {
      final w = segWeights[i];
      if (remain <= w || i == segWeights.length - 1) {
        final f = w <= 0 ? 0.0 : (remain / w).clamp(0.0, 1.0);
        pos = Offset.lerp(segFrom[i], segTo[i], f)!;
        break;
      }
      remain -= w;
    }

    // 尺寸进度：脱出段保持源尺寸，主航程内线性过渡到目标尺寸，钻回段保持
    // 目标尺寸。tOut / tTuck 以加权时间为准，和位置分段严格对齐。
    final tOut = outWeight > 0 ? outWeight / totalWeight : 0.0;
    final tTuck = tuckWeight > 0 ? 1.0 - tuckWeight / totalWeight : 1.0;
    final span = tTuck - tOut;
    final double sizeT;
    if (span <= 0.0001) {
      sizeT = tt < tOut ? 0.0 : 1.0;
    } else {
      sizeT = ((tt - tOut) / span).clamp(0.0, 1.0);
    }
    final sz = Size.lerp(b.size, e.size, sizeT)!;
    return Rect.fromLTWH(pos.dx, pos.dy, sz.width, sz.height);
  }
}

/// 给一次 Hero 飞行套上遮挡裁剪与顶部渐进模糊；没登记、也没有页面模糊
/// 几何信息时原样返回。
Widget applyHeroFlightOcclusion({
  required BuildContext flightContext,
  required HeroFlightDirection flightDirection,
  required BuildContext fromHeroContext,
  required BuildContext toHeroContext,
  required Object tag,
  required Widget child,
}) {
  final cutResolvers = <HeroOccluderResolver>[];
  final raisedResolvers = <HeroOccluderResolver>[];
  void collect(BuildContext heroContext) {
    for (final scope in HeroOcclusionScope.scopesOf(heroContext)) {
      final list = scope.aboveFlight ? raisedResolvers : cutResolvers;
      if (!list.contains(scope.resolver)) list.add(scope.resolver);
    }
  }

  collect(fromHeroContext);
  collect(toHeroContext);
  // 同一个读取器如果两边都登记了只留一份；aboveFlight 优先级更高。
  for (final r in raisedResolvers) {
    cutResolvers.remove(r);
  }
  final hasOccluder =
      HeroFlightOcclusion.hasPrefixFor(tag) ||
      cutResolvers.isNotEmpty ||
      raisedResolvers.isNotEmpty;
  final fromFrost = HeroFrostGeometry.maybeOf(fromHeroContext);
  final toFrost = HeroFrostGeometry.maybeOf(toHeroContext);
  if (!hasOccluder && fromFrost == null && toFrost == null) return child;

  // 推入时详情页是 to 侧；退出时正在退场（仍在屏幕上）的详情页是 from 侧。
  final topContext = flightDirection == HeroFlightDirection.push
      ? toHeroContext
      : fromHeroContext;
  final topRoute = ModalRoute.of(topContext);
  final screenW = MediaQuery.maybeSizeOf(flightContext)?.width ?? 0.0;
  final dpr = MediaQuery.maybeDevicePixelRatioOf(flightContext) ?? 1.0;

  double visibleChatRight() {
    if (screenW <= 0) return screenW;
    final ro = topRoute?.subtreeContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      // 顶层页子树（含 Cupertino 滑入/滑出的 Transform）当前的真实左边缘。
      // 它左侧是下面那一页仍露出的区域，右侧是顶层页已经盖上的区域。
      final left = ro.localToGlobal(Offset.zero).dx;
      return left.clamp(0.0, screenW);
    }
    return screenW;
  }

  // 分界线左边是源页 / 底层页，右边是顶层页：
  // 推入时左=源页、右=详情页；返回时左=源页、右=正在退场的详情页。
  final isPush = flightDirection == HeroFlightDirection.push;
  return HeroFlightOcclusionClip(
    tag: tag,
    visibleChatRight: visibleChatRight,
    leftFrostBandHeight: isPush ? fromFrost?.bandHeight : toFrost?.bandHeight,
    rightFrostBandHeight: isPush ? toFrost?.bandHeight : fromFrost?.bandHeight,
    leftFrostSigma: isPush ? (fromFrost?.sigma ?? 10) : (toFrost?.sigma ?? 10),
    rightFrostSigma: isPush ? (toFrost?.sigma ?? 10) : (fromFrost?.sigma ?? 10),
    screenWidth: screenW,
    dpr: dpr,
    extraOccluders: cutResolvers,
    raisedOccluders: raisedResolvers,
    child: child,
  );
}

/// 裁剪载体：在飞行层绘制时，把「聊天页仍可见区域内」的底部组件矩形挖掉，
/// 并在顶部模糊带覆盖层上按页面同款渐进模糊着色器处理。
class HeroFlightOcclusionClip extends SingleChildRenderObjectWidget {
  const HeroFlightOcclusionClip({
    super.key,
    required this.tag,
    required this.visibleChatRight,
    this.leftFrostBandHeight,
    this.rightFrostBandHeight,
    this.leftFrostSigma = 10,
    this.rightFrostSigma = 10,
    this.screenWidth = 0,
    this.dpr = 1,
    this.extraOccluders = const <HeroOccluderResolver>[],
    this.raisedOccluders = const <HeroOccluderResolver>[],
    required super.child,
  });

  final Object tag;
  final double Function() visibleChatRight;
  final double? leftFrostBandHeight;
  final double? rightFrostBandHeight;
  final double leftFrostSigma;
  final double rightFrostSigma;
  final double screenWidth;
  final double dpr;

  /// 页面作用域（聊天输入区等）提供的实时硬遮挡读取器：仍在飞行层下方，
  /// 飞行时从封面里裁掉。
  final List<HeroOccluderResolver> extraOccluders;

  /// 会由页面自己抬到飞行层上方重画的遮挡读取器（Shell 液态玻璃 Dock）。
  /// 正常由镜像 Dock 盖在上面；镜像尚未挂上（第一帧）时才退回挖洞。
  final List<HeroOccluderResolver> raisedOccluders;

  @override
  HeroFlightOcclusionRenderObject createRenderObject(BuildContext context) =>
      HeroFlightOcclusionRenderObject(
        tag: tag,
        visibleChatRight: visibleChatRight,
        leftFrostBandHeight: leftFrostBandHeight,
        rightFrostBandHeight: rightFrostBandHeight,
        leftFrostSigma: leftFrostSigma,
        rightFrostSigma: rightFrostSigma,
        screenWidth: screenWidth,
        dpr: dpr,
        extraOccluders: extraOccluders,
        raisedOccluders: raisedOccluders,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    HeroFlightOcclusionRenderObject renderObject,
  ) {
    renderObject
      ..tag = tag
      ..visibleChatRight = visibleChatRight
      ..extraOccluders = extraOccluders
      ..raisedOccluders = raisedOccluders
      ..setFrost(
        leftBandHeight: leftFrostBandHeight,
        rightBandHeight: rightFrostBandHeight,
        leftSigma: leftFrostSigma,
        rightSigma: rightFrostSigma,
        screenWidth: screenWidth,
        dpr: dpr,
      );
  }
}

/// 计算飞行层本地坐标下的可见区域路径（完整矩形减去遮挡矩形）。
///
/// [bounds] 是飞行层自己的局部矩形；[origin] 是它在屏幕上的左上角；
/// [visibleRight] 是聊天页仍可见的右边界（详情页左边缘）。
/// 返回 null 表示无需裁剪（整张飞行层原样画）。
ui.Path? heroFlightClipPath({
  required Rect bounds,
  required Offset origin,
  required List<Rect> occluders,
  required double visibleRight,
}) {
  if (visibleRight <= 0 || occluders.isEmpty || bounds.isEmpty) return null;
  final cut = ui.Path();
  var hasCut = false;
  for (final r0 in occluders) {
    final clippedRight = r0.right < visibleRight ? r0.right : visibleRight;
    if (clippedRight <= r0.left) continue;
    final r = Rect.fromLTRB(
      r0.left,
      r0.top,
      clippedRight,
      r0.bottom,
    ).shift(-origin).intersect(bounds);
    if (r.width <= 0 || r.height <= 0) continue;
    cut.addRect(r);
    hasCut = true;
  }
  if (!hasCut) return null;
  final full = ui.Path()..addRect(bounds);
  final visible = ui.Path.combine(ui.PathOperation.difference, full, cut);
  // 完全被遮挡时要返回**空路径**而不是 null：null 代表「不用裁」，
  // 调用方会整张画出来，封面就会在组件上方突然闪现；空路径才会真正不画。
  return visible.getBounds().isEmpty ? ui.Path() : visible;
}

class HeroFlightOcclusionRenderObject extends RenderProxyBox {
  HeroFlightOcclusionRenderObject({
    required this.tag,
    required this.visibleChatRight,
    this.leftFrostBandHeight,
    this.rightFrostBandHeight,
    this.leftFrostSigma = 10,
    this.rightFrostSigma = 10,
    this.screenWidth = 0,
    this.dpr = 1,
    this.extraOccluders = const <HeroOccluderResolver>[],
    this.raisedOccluders = const <HeroOccluderResolver>[],
  });

  Object tag;
  double Function() visibleChatRight;
  double? leftFrostBandHeight;
  double? rightFrostBandHeight;
  double leftFrostSigma;
  double rightFrostSigma;
  double screenWidth;
  double dpr;
  List<HeroOccluderResolver> extraOccluders;
  List<HeroOccluderResolver> raisedOccluders;

  double Function()? _registeredRight;
  bool _registeredRaised = false;

  ProgressiveBlurBuiltFilter? _leftFilter;
  ProgressiveBlurBuiltFilter? _rightFilter;
  bool _waitingProgram = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _registeredRight = visibleChatRight;
    _registeredRaised = raisedOccluders.isNotEmpty;
    HeroFlightOcclusion._registerFlight(_registeredRight!, _registeredRaised);
  }

  @override
  void detach() {
    final r = _registeredRight;
    if (r != null) {
      HeroFlightOcclusion._unregisterFlight(r, _registeredRaised);
      _registeredRight = null;
      _registeredRaised = false;
    }
    super.detach();
  }

  void setFrost({
    required double? leftBandHeight,
    required double? rightBandHeight,
    required double leftSigma,
    required double rightSigma,
    required double screenWidth,
    required double dpr,
  }) {
    final changed =
        leftBandHeight != leftFrostBandHeight ||
        rightBandHeight != rightFrostBandHeight ||
        leftSigma != leftFrostSigma ||
        rightSigma != rightFrostSigma ||
        screenWidth != this.screenWidth ||
        dpr != this.dpr;
    leftFrostBandHeight = leftBandHeight;
    rightFrostBandHeight = rightBandHeight;
    leftFrostSigma = leftSigma;
    rightFrostSigma = rightSigma;
    this.screenWidth = screenWidth;
    this.dpr = dpr;
    if (changed) {
      _disposeFilters();
      markNeedsPaint();
    }
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  void _disposeFilters() {
    _leftFilter?.dispose();
    _rightFilter?.dispose();
    _leftFilter = null;
    _rightFilter = null;
  }

  @override
  void dispose() {
    _disposeFilters();
    super.dispose();
  }

  void _scheduleProgramLoad() {
    if (_waitingProgram) return;
    _waitingProgram = true;
    unawaited(
      ProgressiveBlurProgram.load().then((_) {
        _waitingProgram = false;
        if (attached) markNeedsPaint();
      }),
    );
  }

  void _ensureFilters() {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    final lh = leftFrostBandHeight;
    if (lh != null && lh.isFinite && lh > 0 && _leftFilter == null) {
      final prog = ProgressiveBlurProgram.loaded;
      if (prog == null) {
        _scheduleProgramLoad();
      } else {
        _leftFilter = buildProgressiveBlurFilter(
          sigma: leftFrostSigma,
          bandHeight: lh,
          dpr: dpr,
          program: prog,
        );
      }
    }
    final rh = rightFrostBandHeight;
    if (rh != null && rh.isFinite && rh > 0 && _rightFilter == null) {
      final prog = ProgressiveBlurProgram.loaded;
      if (prog == null) {
        _scheduleProgramLoad();
      } else {
        _rightFilter = buildProgressiveBlurFilter(
          sigma: rightFrostSigma,
          bandHeight: rh,
          dpr: dpr,
          program: prog,
        );
      }
    }
  }

  void _paintFrostRegion(
    PaintingContext context,
    Offset offset,
    Rect localRegion,
    ProgressiveBlurBuiltFilter built,
    ui.Path? visiblePath,
  ) {
    void paintBackdrop(PaintingContext ctx, Offset off) {
      final rect = Rect.fromLTWH(
        localRegion.left + off.dx,
        localRegion.top + off.dy,
        localRegion.width,
        localRegion.height,
      );
      // 和页面顶部模糊带同一套 1.34.156 单层 compose 滤镜（纵向趟同样上移）。
      // 1/255 的黑只用于确保 BackdropFilterLayer 有绘制指令。
      ctx.pushLayer(
        BackdropFilterLayer(filter: built.filter),
        (c, o) =>
            c.canvas.drawRect(rect, Paint()..color = const Color(0x01000000)),
        off,
      );
    }

    if (visiblePath != null) {
      context.pushClipPath(
        true,
        offset,
        Offset.zero & size,
        visiblePath,
        (ctx, off) => ctx.pushClipRect(true, off, localRegion, paintBackdrop),
      );
    } else {
      context.pushClipRect(true, offset, localRegion, paintBackdrop);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c == null) return;

    final rawRight = visibleChatRight();
    final right = screenWidth > 0 ? rawRight.clamp(0.0, screenWidth) : rawRight;
    final occluders = <Rect>[...HeroFlightOcclusion.occludersFor(tag)];
    for (final resolver in extraOccluders) {
      try {
        occluders.addAll(resolver());
      } catch (_) {
        // 浮层刚卸载，跳过这一帧。
      }
    }
    // 页面级「抬到飞行层上方」的遮挡（Dock）在镜像层还没挂上的第一帧
    // 仍按老方式挖洞，避免封面突然盖到 Dock 上面闪一下。
    if (!HeroFlightOcclusion.raisedDockMounted) {
      for (final resolver in raisedOccluders) {
        try {
          occluders.addAll(resolver());
        } catch (_) {
          // 同上。
        }
      }
    }
    final bounds = Offset.zero & size;

    ui.Path? visible;
    if (right > 0 && occluders.isNotEmpty) {
      // 飞行层坐标 = 屏幕坐标减去自己当前在屏幕上的左上角。
      visible = heroFlightClipPath(
        bounds: bounds,
        origin: localToGlobal(Offset.zero),
        occluders: occluders,
        visibleRight: right,
      );
      // 空路径 = 整张封面都在硬遮挡后面，这一帧什么都不画。
      if (visible != null && visible.getBounds().isEmpty) return;
    }

    // ① 先把清晰版封面按硬遮挡矩形裁好画出来。
    if (visible != null) {
      context.pushClipPath(
        needsCompositing,
        offset,
        bounds,
        visible,
        (ctx, off) => ctx.paintChild(c, off),
      );
    } else {
      context.paintChild(c, offset);
    }

    // ② 再把页面同款渐进模糊叠在「封面与顶部模糊带相交」的区域上：
    //    分界线左边用底层页带高、右边用顶层页带高；模糊和竖向渐隐都由
    //    同一条着色器完成，等于把封面放回真实模糊带下面。
    _ensureFilters();
    final lf = _leftFilter;
    final rf = _rightFilter;
    if (lf == null && rf == null) return;

    final origin = localToGlobal(Offset.zero);
    final screenRect = origin & size;
    if (screenRect.isEmpty) return;
    final split = right;
    final sw = screenWidth > 0 ? screenWidth : screenRect.right;

    if (lf != null && leftFrostBandHeight != null) {
      final region = Rect.fromLTRB(
        0,
        0,
        split,
        leftFrostBandHeight!,
      ).intersect(screenRect);
      if (region.width > 0 && region.height > 0) {
        _paintFrostRegion(context, offset, region.shift(-origin), lf, visible);
      }
    }
    if (rf != null && rightFrostBandHeight != null) {
      final region = Rect.fromLTRB(
        split,
        0,
        sw,
        rightFrostBandHeight!,
      ).intersect(screenRect);
      if (region.width > 0 && region.height > 0) {
        _paintFrostRegion(context, offset, region.shift(-origin), rf, visible);
      }
    }
  }
}
