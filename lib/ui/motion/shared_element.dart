/// 共享元素转场（Apple HIG「Motion」：用动效交代空间关系）。
///
/// 两套机制，按场景选：
///
/// * **Hero**（Flutter 原生）—— 封面 / 标题这类「两边都有、而且长得一样」的
///   元素。搜索 / 推荐 / 漫画详情已经在用；本文件提供统一的飞行曲线与
///   [sharedHero] 封装，书架等入口补齐配对即可。
/// * **zoom-from-origin**（iOS 18 的导航缩放转场）—— 目的页**没有**对应元素
///   时（书架封面 → 阅读器），让整页从「被点的那一块」里长出来，退出时缩回
///   去。[SharedOrigin] 登记源矩形，[ApplePageTransitionsBuilder] 负责转场。
///
/// 为什么两套并存而不是只用 Hero：Hero 要求两侧各有一个同 tag 的元素。阅读器
/// 里没有封面可配对，这时 iOS 的做法是容器缩放 —— 语义上是同一个东西
/// （「这块 → 这一页」），只是被共享的是容器而不是封面。
library;

import 'dart:ui' show lerpDouble;

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'apple_motion.dart';

/// 共享元素标签的命名规范。
///
/// 同一个页面（同一棵子树）里**不允许**出现两个相同 tag —— 书架 / 搜索 /
/// 探索三页都常驻在首页的 `PageView` 里，所以每个入口各带自己的前缀。
class SharedTag {
  const SharedTag._();

  /// 小说封面：搜索结果 / `BookRow` → 详情页。
  static String bookCover(Object id) => 'book-cover:$id';

  /// 小说封面：书架网格 → 详情页。
  static String shelfCover(Object id) => 'shelf:book-cover:$id';

  /// 小说封面：书架列表 → 详情页。
  static String shelfListCover(Object id) => 'shelf-list:book-cover:$id';

  /// 小说封面：书架「继续阅读」卡 → 详情页。
  static String shelfContinueCover(Object id) =>
      'shelf-continue:book-cover:$id';

  /// 漫画封面。
  static String mangaCover(Object id) => 'manga-cover:$id';

  /// 书架格子整体（zoom 源）。
  static String shelfCell(Object id) => 'shelf-cell:$id';

  /// 书架列表行整体（zoom 源）。
  static String shelfListCell(Object id) => 'shelf-list-cell:$id';

  /// 书架「继续阅读」卡的封面（zoom 源）。
  static String shelfContinueCell(Object id) => 'shelf-continue-cell:$id';
}

/// 直线飞行的 Rect 插值。
///
/// Flutter 默认给 `MaterialPageRoute` 用的是 `MaterialRectArcTween`（拱形轨迹，
/// Material 的味道）。Apple 的共享元素是**直线 + 强 ease-out** —— 拱形在
/// 封面这种小图上会显得「拐了个弯」，和 iOS 18 的 zoom 转场不是一路。
RectTween _straightRectTween(Rect? begin, Rect? end) =>
    RectTween(begin: begin, end: end);

/// 统一的 Hero 封装：直线飞行 + 默认 shuttle。
///
/// [flightShuttleBuilder] 为 null 时用 Flutter 默认（飞行期间画目的侧子树）；
/// 封面必须传 `heroFlightCover`（见 `ui/widgets.dart`），否则飞行途中会重新
/// 解码一次大图。
Hero sharedHero({
  required Object tag,
  required Widget child,
  HeroFlightShuttleBuilder? flightShuttleBuilder,
  bool straight = true,
}) => Hero(
  tag: tag,
  flightShuttleBuilder: flightShuttleBuilder,
  createRectTween: straight ? _straightRectTween : null,
  child: child,
);

/// 源元素的屏幕矩形 + 圆角。
class SharedOriginInfo {
  const SharedOriginInfo(this.rect, this.radius);

  final Rect rect;
  final double radius;
}

/// 「被点的那一块」的登记处。
///
/// 用法只有两步：
///
/// ```dart
/// // 1. 把要被点的元素包起来（登记它此刻在屏幕上的矩形）
/// SharedOrigin(tag: 'shelf-cell:$id', radius: 10, child: cover)
/// // 2. push 之前点名（告诉转场「下一页是从这一块长出来的」）
/// SharedOrigin.mark('shelf-cell:$id');
/// ```
///
/// 只登记、不点名就没有任何效果 —— 源元素和转场之间没有隐式关联，
/// 「点了它但推的是别的页」这种误配对不会发生。
class SharedOriginRegistry {
  const SharedOriginRegistry._();

  static final Map<String, SharedOriginState> _live =
      <String, SharedOriginState>{};

  static String? _pendingTag;
  static int _pendingAt = 0;

  /// 正在做 zoom 转场的路由（给「被盖住的那一页」判断该不该后退）。
  static Route<dynamic>? _zoomingRoute;

  /// 点名之后多久内推入的路由才认领（毫秒）。超时作废，避免误配对。
  static const int _pendingWindowMs = 800;

  static void register(String tag, SharedOriginState state) {
    _live[tag] = state;
  }

  static void unregister(String tag, SharedOriginState state) {
    if (identical(_live[tag], state)) _live.remove(tag);
  }

  /// 源元素此刻的屏幕矩形；它已经不在树上（被回收 / 页面已弹）时返回 null。
  static SharedOriginInfo? infoOf(String tag) {
    final st = _live[tag];
    if (st == null || !st.mounted) return null;
    return st.info;
  }

  static void mark(String tag) {
    _pendingTag = tag;
    _pendingAt = DateTime.now().millisecondsSinceEpoch;
  }

  /// 下一个被推入的路由来认领。
  static String? takePending() {
    final tag = _pendingTag;
    if (tag == null) return null;
    _pendingTag = null;
    if (DateTime.now().millisecondsSinceEpoch - _pendingAt > _pendingWindowMs) {
      return null;
    }
    return tag;
  }

  static void setZoomingRoute(Route<dynamic>? route) {
    if (identical(_zoomingRoute, route)) return;
    _zoomingRoute = route;
    _zoomingRevision.value++;
  }

  /// 本路由是不是「正被一个 zoom 页盖住」。
  ///
  /// 【v1.32.7】这种情况底下那一页**不能**做 Cupertino 那 1/3 的视差位移：
  /// 整页左移 1/3，右边三分之一就空了 —— 露出来的正是 Navigator 底色（黑），
  /// 也就是用户说的「黑色矩形框架」。
  ///
  /// 判据里带上 `_pendingTag`：`mark()` 紧接着就是 `Navigator.push`，而同一
  /// 帧里**下层路由先 build、上层路由的 initState 后跑**。只看 `_zoomingRoute`
  /// 的话，第一帧会漏判（那时还没认领）。`mark` 只会为 zoom 转场调用，
  /// 所以它在场就等价于「马上要有一个 zoom 页压上来」。
  static bool coveredByZoom(Route<dynamic> route) =>
      (_zoomingRoute != null && !identical(_zoomingRoute, route)) ||
      _pendingTag != null;

  /// 「当前上层是不是一个 zoom 路由」的变更信号。
  ///
  /// 【v1.32.7】上层路由会把它自己登记进来（[setZoomingRoute]）。这个信号
  /// 存在的意义只有一条：**别让底层页面去读静态量再切组件分支** —— 那样
  /// 每次转场都会重挂整棵子树，返回时那一下「闪」就是这么来的。
  static final ValueNotifier<int> zoomingRevision = _zoomingRevision;
  static final ValueNotifier<int> _zoomingRevision = ValueNotifier<int>(0);

  /// 只给测试用。
  static void reset() {
    _live.clear();
    _pendingTag = null;
    _zoomingRoute = null;
  }
}

/// 把一个元素登记为「可以被 zoom 出来的源」。
///
/// 它只多了一层零开销的 `RenderProxyBox`（拿得到自己的屏幕矩形），
/// 不改布局、不改手势、不参与绘制。
class SharedOrigin extends StatefulWidget {
  const SharedOrigin({
    super.key,
    required this.tag,
    required this.child,
    this.radius = 0,
  });

  final String tag;

  /// 源元素自己的圆角（zoom 起始圆角）。封面这类给 10~12，单元格给 16。
  final double radius;

  final Widget child;

  /// 点名：告诉转场「下一个推入的页面是从这一块长出来的」。
  static void mark(String tag) => SharedOriginRegistry.mark(tag);

  @override
  State<SharedOrigin> createState() => SharedOriginState();
}

class SharedOriginState extends State<SharedOrigin> {
  @override
  void initState() {
    super.initState();
    SharedOriginRegistry.register(widget.tag, this);
  }

  @override
  void didUpdateWidget(covariant SharedOrigin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tag == widget.tag) return;
    SharedOriginRegistry.unregister(oldWidget.tag, this);
    SharedOriginRegistry.register(widget.tag, this);
  }

  @override
  void dispose() {
    SharedOriginRegistry.unregister(widget.tag, this);
    super.dispose();
  }

  SharedOriginInfo? get info {
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final size = ro.size;
    if (size.isEmpty) return null;
    return SharedOriginInfo(
      ro.localToGlobal(Offset.zero) & size,
      widget.radius,
    );
  }

  @override
  Widget build(BuildContext context) => _OriginBox(child: widget.child);
}

/// 零开销的代理盒：只为 `findRenderObject()` 能拿到「这一块」的屏幕矩形。
class _OriginBox extends SingleChildRenderObjectWidget {
  const _OriginBox({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => RenderProxyBox();
}

/// 裁到「正在变形的那块矩形」。
class _RectClipper extends CustomClipper<Path> {
  const _RectClipper(this.rect, this.radius);

  final Rect rect;
  final double radius;

  @override
  Path getClip(Size size) =>
      Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

  @override
  bool shouldReclip(covariant _RectClipper oldClipper) =>
      oldClipper.rect != rect || oldClipper.radius != radius;
}

/// Apple 页面转场：**默认与现在完全一致**（iOS 侧滑），
/// 只有被 [SharedOrigin.mark] 点名的路由才走 zoom。
///
/// 把兜底路径做成「原样委托给 `CupertinoPageTransitionsBuilder`」是刻意的：
/// 一百多个 `MaterialPageRoute` 里绝大多数没有任何源元素，它们的观感、
/// 时长、手势一个字节都不该变。
class ApplePageTransitionsBuilder extends PageTransitionsBuilder {
  const ApplePageTransitionsBuilder();

  /// **不要**用 Cupertino 的 `delegatedTransition`。
  ///
  /// 【v1.32.7 修「返回时 dock / 封面闪一下」】
  ///
  /// 框架那边 `TransitionRoute.buildTransitions` 的逻辑是：
  ///
  /// ```dart
  /// if (receivedTransition == null || secondaryAnimation.isDismissed) {
  ///   return buildTransitions(...);           // 下层路由：普通构建
  /// }
  /// return receivedTransition!(...) ?? proxied; // 下层路由：外面再套一层
  /// ```
  ///
  /// `secondaryAnimation` 在 push 完成时是 1.0（dismissed = false）、在 push
  /// 刚开始是 0.0（dismissed = true）。也就是说**下层路由的包装层会在转场
  /// 首尾各换一次结构**：由 `SlideTransition(...)` 换成别的、再换回来。
  /// 结构一变，Flutter 就把整棵子树拆掉重建 —— 书架 / 探索页的 State 全丢：
  /// 玻璃 dock 的图标抓图（`_icons`）、封面已解码的字节都要重新来过，屏幕
  /// 上就是「回来的一瞬间闪一下」。
  ///
  /// 返回 null 之后下层路由永远走同一条构建路径（它自己的 `buildTransitions`
  /// 同样会按 `secondaryAnimation` 做那 1/3 的视差，观感不变），结构不再
  /// 切换，整棵子树一次都不重建。
  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _AppleRouteTransition<T>(
    route: route,
    animation: animation,
    secondaryAnimation: secondaryAnimation,
    child: child,
  );
}

class _AppleRouteTransition<T> extends StatefulWidget {
  const _AppleRouteTransition({
    required this.route,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final PageRoute<T> route;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_AppleRouteTransition<T>> createState() =>
      _AppleRouteTransitionState<T>();
}

class _AppleRouteTransitionState<T> extends State<_AppleRouteTransition<T>> {
  static const CupertinoPageTransitionsBuilder _cupertino =
      CupertinoPageTransitionsBuilder();

  /// 本路由的 zoom 源标签（没被点名则为 null）。**一旦确定就永不变**。
  String? _tag;

  /// 推入那一刻锁定的源矩形。退出时会按源「此刻」的位置刷新一次；
  /// 源已经不存在（格子被回收 / 已滚走）时置回 null → 从右侧滑出。
  SharedOriginInfo? _origin;

  bool _popChecked = false;

  /// 喂给 Cupertino 转场的「视差驱动」，被 zoom 页盖住时压成恒 0。
  ///
  /// 【为什么是 ProxyAnimation 而不是在 build 里分支】
  ///
  /// Cupertino 的转场就是 `SlideTransition(secondary) → SlideTransition(primary)`。
  /// 想让底层页面**不动**，有两条路：
  ///   a) build 里换成「直接返回 child」 —— 换结构，子树重挂，返回时闪；
  ///   b) 保留同一棵 `SlideTransition` 树，只把 secondary 的值按住不放。
  ///
  /// 这里走 b。`SlideTransition` 自己监听 position 动画，改 `parent` 它就重绘，
  /// 我的 `build` 一次都不用重跑 —— 结构恒定，观感精确。
  late final ProxyAnimation _secondaryProxy = ProxyAnimation(
    const AlwaysStoppedAnimation<double>(0),
  );

  @override
  void initState() {
    super.initState();
    final route = widget.route;
    // 只有「当前最上面、正在推入」的路由才认领待处理的源。
    //
    // 这里**不能**用 `animation.status == forward` 判断：这个 SDK 里
    // `Navigator.push` 之后、下一帧之前，路由动画的 status 是 `completed`
    //（value=1.0），第一帧 pump 才变成 `forward`（value=0.0）—— 真正在推入的
    // 路由在 initState 里看到的是 completed，按 status 判断会让 zoom 永远不触发。
    // `isCurrent` 才是可靠信号：刚 push 的路由就是栈顶，首页在启动时也满足，
    // 但那时还没有任何待认领的 tag（mark 只在 push 之前调用）。
    if (route.isCurrent) {
      final tag = SharedOriginRegistry.takePending();
      if (tag != null) {
        final info = SharedOriginRegistry.infoOf(tag);
        if (info != null) {
          _tag = tag;
          _origin = info;
          SharedOriginRegistry.setZoomingRoute(route);
        }
      }
    }
    widget.animation.addStatusListener(_onStatus);
    _syncSecondary();
  }

  @override
  void didUpdateWidget(covariant _AppleRouteTransition<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.animation, widget.animation)) {
      oldWidget.animation.removeStatusListener(_onStatus);
      widget.animation.addStatusListener(_onStatus);
    }
    _syncSecondary();
  }

  /// 把「本页要不要跟着视差走」换算成 proxy 的输入。
  ///
  /// 判据只看静态登记表，**不产生任何组件结构差异**。
  void _syncSecondary() {
    final mute =
        _tag == null && SharedOriginRegistry.coveredByZoom(widget.route);
    _secondaryProxy.parent = mute
        ? const AlwaysStoppedAnimation<double>(0)
        : widget.secondaryAnimation;
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    if (_tag != null) SharedOriginRegistry.setZoomingRoute(null);
    super.dispose();
  }

  void _onStatus(AnimationStatus status) {
    if (_tag == null) return;
    if (status != AnimationStatus.reverse || _popChecked) return;
    // 开始退出：源格子可能已经滚走 / 被回收，重新取一次它**此刻**的位置。
    // 只改数据（`_origin`），不改 build 里的组件结构。
    _popChecked = true;
    final info = SharedOriginRegistry.infoOf(_tag!);
    if (!mounted) return;
    setState(() => _origin = info);
  }

  @override
  Widget build(BuildContext context) {
    final origin = _origin;

    // 【v1.32.7 关键：结构恒定】
    //
    // 以前这里有三条分支：zoom / recede / 委托 Cupertino。三种结构会在
    // 一次转场的首尾来回切换 —— `animation.status` 一变就换包装层，整棵
    // 子树被拆掉重挂：书架 / 探索页的 State 全丢（玻璃 dock 的图标抓图、
    // 封面已解码字节都要重来），屏幕上就是「返回时闪一下」。
    //
    // 现在只有一条路径，永远是同一个 `_zoomIn`：它自身按 `animation` 算
    // 矩形 + 缩放，`animation == 1` 时正好等于整屏（矩形 = 全屏、缩放 = 1、
    // 透明 = 1），静止态零观感差异。**没有任何分支会因为动画状态而改结构。**
    //
    // 没被点名的路由（占绝大多数）仍然原样委托 Cupertino：它们两侧都在
    // 各自的路由里构建，结构本来就不会因为对方状态变化而切换。
    if (_tag == null) {
      // 被 zoom 页盖住时视差归零（`_secondaryProxy` 恒 0），否则照常。
      // **结构完全一致**：永远同一个 Cupertino 转场树。
      return _cupertino.buildTransitions<T>(
        widget.route,
        context,
        widget.animation,
        _secondaryProxy,
        widget.child,
      );
    }

    // 源丢了（格子被回收 / 已滚走）：从屏幕右侧滑进来，而不是缩放。
    // 注意这里换的只是**起始矩形**，组件结构不变。
    final from = origin ?? SharedOriginInfo(
      Rect.fromLTWH(
        MediaQuery.sizeOf(context).width,
        0,
        MediaQuery.sizeOf(context).width,
        MediaQuery.sizeOf(context).height,
      ),
      0,
    );
    return _zoomIn(context, from, widget.child);
  }

  /// 页面从源矩形里长出来（推入）/ 缩回去（退出）。
  ///
  /// **这个函数返回的结构永远不变**：`LayoutBuilder → AnimatedBuilder →
  /// ClipPath → Transform → Transform → SizedBox → Opacity`。它只按
  /// `animation.value` 改矩形 / 缩放 / 透明度，所以整棵子树一次都不会重挂。
  Widget _zoomIn(BuildContext context, SharedOriginInfo origin, Widget child) {
    return LayoutBuilder(
      builder: (context, box) {
        final full = Offset.zero & Size(box.maxWidth, box.maxHeight);
        final reduce = AppleMotion.reduceMotionOf(context);
        return AnimatedBuilder(
          animation: widget.animation,
          child: child,
          builder: (context, child) {
            final raw = widget.animation.value.clamp(0.0, 1.0);
            // 「减弱动态效果」：把缩放 / 位移换成淡入淡出。
            if (reduce) return Opacity(opacity: raw, child: child);

            final t = AppleMotion.flight.transform(raw);
            final rect = Rect.lerp(origin.rect, full, t) ?? full;
            final radius = lerpDouble(origin.radius, 0, t) ?? 0;
            // 内容在前 55% 里淡进来：起始那一帧是透明的，
            // 透过去看到的是上一页里那块封面 —— 「它变成了这一页」。
            final fade = (raw / 0.55).clamp(0.0, 1.0);
            final scale = full.width <= 0 ? 1.0 : rect.width / full.width;

            return ClipPath(
              clipper: _RectClipper(rect, radius),
              child: Transform.translate(
                offset: rect.topLeft,
                child: Transform.scale(
                  scale: scale,
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: full.width,
                    height: full.height,
                    child: Opacity(opacity: fade, child: child),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
