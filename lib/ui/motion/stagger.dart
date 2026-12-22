/// 错峰入场：列表 / 网格 / 分组里的每一项，在页面**第一次**出现时按次序
/// 淡入 + 上移落位。
///
/// HIG「Motion」：动效要引导注意力，一屏里不要所有东西同时动。错峰是让用户
/// 看清「这一页有哪些东西」最省力的办法 —— 它同时解决了另一个老问题：
/// 骨架屏之后一屏二十张封面同时顶上来，眼睛不知道该看哪。
///
/// 三条实现约束（都是踩过的坑）：
///
/// 1. **不用 Timer 做延迟**。flutter_test 里 widget tree dispose 之后还挂着
///    Timer 会直接判失败（「A Timer is still pending…」）。延迟一律编码进
///    `AnimationController` 的时间轴里（`Interval`），`pumpAndSettle` 能把
///    整段动画跑完，测试里零悬挂。
/// 2. **每个位置只播一次**。ListView / SliverGrid 会回收格子，滚回来又是一次
///    `initState`；不记「播过」就会每滚一次重播一遍淡入（一格一个 saveLayer，
///    书架几十本时纯浪费）。记在页面级的 [StaggerRegistry] 里，key =
///    （页面 scope, 分组 group, 下标 index）。
/// 3. **播完就把包装层拆掉**。入场结束后直接返回 `child`，不留
///    `Opacity` / `Transform`，滚动热路径上零额外 RenderObject。
library;

import 'package:flutter/material.dart';

import 'apple_motion.dart';

/// 「这个位置已经播过入场」的记录。
///
/// key 的三段分别是：页面 scope（[StaggerScope] 的 id，由 [StaggerHost] 生成，
/// 页面 pop 掉即作废）、分组 group（同一页里不同的列表各用各的，避免两个
/// 列表的第 3 项互相顶掉）、下标 index。
class StaggerRegistry {
  const StaggerRegistry._();

  static final Map<String, Set<int>> _played = <String, Set<int>>{};

  static String _keyOf(String scope, String group) => '$scope|$group';

  static bool hasPlayed(String scope, String group, int index) =>
      _played[_keyOf(scope, group)]?.contains(index) ?? false;

  static void markPlayed(String scope, String group, int index) {
    (_played[_keyOf(scope, group)] ??= <int>{}).add(index);
  }

  /// 丢掉某个分组的记录：数据整体换了一批（新的搜索结果）时调用，下一轮
  /// 入场会重播。
  static void resetGroup(String scope, String group) {
    _played.remove(_keyOf(scope, group));
  }

  /// 丢掉整个页面的记录。页面 pop 时由 [StaggerHost] 自动调。
  static void resetScope(String scope) {
    if (scope.isEmpty) return;
    _played.removeWhere((k, _) => k.startsWith('$scope|'));
  }

  /// 只给测试 / 极端场景用。
  static void clear() => _played.clear();
}

/// 把「当前页面」告诉给子树里的 [StaggerItem]。
///
/// 只提供 id，不带任何状态：它的作用范围就是「同一个页面里的同一批东西」。
class StaggerScope extends InheritedWidget {
  const StaggerScope({super.key, required this.id, required super.child});

  final String id;

  /// 当前页面 scope 的 id；不在任何 scope 里（弹窗 / sheet / 裸页面）返回 null。
  static String? idOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StaggerScope>()?.id;

  @override
  bool updateShouldNotify(StaggerScope oldWidget) => oldWidget.id != id;
}

/// 给一个页面发一张「scope 身份证」，并在页面销毁时把它在
/// [StaggerRegistry] 里的记录清掉（下次再进这个页面，入场重播）。
///
/// 放在页面骨架（`PageChrome`）里，子树的 [StaggerItem] 自动归属到它。
class StaggerHost extends StatefulWidget {
  const StaggerHost({super.key, required this.child});

  final Widget child;

  @override
  State<StaggerHost> createState() => _StaggerHostState();
}

class _StaggerHostState extends State<StaggerHost> {
  static int _seq = 0;

  late final String _id = 'scope-${_seq++}';

  @override
  void dispose() {
    StaggerRegistry.resetScope(_id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      StaggerScope(id: _id, child: widget.child);
}

/// 错峰入场的单项。
///
/// 用法只有一行：
///
/// ```dart
/// StaggerItem(index: i, group: 'shelf-grid', child: cell)
/// ```
///
/// * [index] —— 在这一组里的序号，决定它第几个动。
/// * [group] —— 同一页面里有多个列表时各给一个名字，互不干扰；
///   数据整体换一批时也换一个名字（或调 [StaggerRegistry.resetGroup]），入场重播。
/// * [rise] / [scaleFrom] —— 覆盖默认的位移 / 缩放幅度。
/// * [enabled] —— false 时本项不参与（已读过的老页面 / 性能敏感处）。
class StaggerItem extends StatefulWidget {
  const StaggerItem({
    super.key,
    required this.index,
    required this.child,
    this.group = '',
    this.rise,
    this.scaleFrom,
    this.enabled = true,
    this.track = true,
  });

  final int index;
  final String group;
  final Widget child;
  final double? rise;
  final double? scaleFrom;
  final bool enabled;

  /// 是否把「已播过」记进 [StaggerRegistry]。
  ///
  /// false = 每个元素实例自己播一次（列表滚回来会重播）。给
  /// 「同一个页面里有好几张列表、下标会撞车、又没法给分组起名」的老调用点
  /// （[EnterIn]）用：宁可不记，也不能因为下标撞车导致整段列表不播。
  final bool track;

  /// 只有前 [limit] 项参与错峰，其余原样返回。
  ///
  /// 长列表的标准用法：入场动画只给头两屏（默认 12 项）。滚进视口的新行
  /// 不播 —— 每播一行就是一个 `saveLayer`，快速滑动时十几行同时在动，
  /// 掉帧换来的只是「滚到哪淡到哪」的噪音。
  static Widget maybe({
    required int index,
    required Widget child,
    String group = '',
    int limit = 12,
    bool track = true,
  }) => index < limit
      ? StaggerItem(index: index, group: group, track: track, child: child)
      : child;

  @override
  State<StaggerItem> createState() => _StaggerItemState();
}

class _StaggerItemState extends State<StaggerItem>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _curved;
  bool _decided = false;
  bool _playing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;

    if (!widget.enabled) return;
    if (AppleMotion.reduceMotionOf(context)) return;

    // 不在任何 scope 里（弹窗 / sheet / 没套页面骨架的页面）：每个元素
    // 自己播一次，不进全局表 —— 否则「同一个下标」在别的页面也永远不播了。
    final scope = widget.track ? StaggerScope.idOf(context) : null;
    if (scope != null) {
      if (StaggerRegistry.hasPlayed(scope, widget.group, widget.index)) return;
      StaggerRegistry.markPlayed(scope, widget.group, widget.index);
    }

    final delay = AppleMotion.staggerDelay(widget.index);
    final total = delay + AppleMotion.staggerItem;
    final begin = total.inMicroseconds == 0
        ? 0.0
        : delay.inMicroseconds / total.inMicroseconds;
    final controller = AnimationController(vsync: this, duration: total);
    controller.addStatusListener(_onStatus);
    _controller = controller;
    _curved = CurvedAnimation(
      parent: controller,
      curve: Interval(begin, 1.0, curve: AppleMotion.enter),
    );
    _playing = true;
    controller.forward();
  }

  /// 播完拆包装层：之后这一项就是 `child` 本身，零额外 RenderObject。
  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final c = _controller;
    if (c != null) c.removeStatusListener(_onStatus);
    if (!mounted || !_playing) return;
    setState(() => _playing = false);
  }

  @override
  void dispose() {
    final c = _controller;
    if (c != null) {
      c.removeStatusListener(_onStatus);
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = _curved;
    if (!_playing || curved == null) return widget.child;

    final rise = widget.rise ?? AppleMotion.staggerRise;
    final from = widget.scaleFrom ?? AppleMotion.staggerScaleFrom;
    return AnimatedBuilder(
      animation: curved,
      child: widget.child,
      builder: (context, child) {
        final v = curved.value.clamp(0.0, 1.0);
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, rise * (1 - v)),
            child: Transform.scale(scale: from + (1 - from) * v, child: child),
          ),
        );
      },
    );
  }
}

/// 一次性给一串 child 套上错峰：等价于 `for (var i = 0; i < n; i++)
/// StaggerItem(index: i, ...)`，只是省掉调用点的循环。
class StaggerColumn extends StatelessWidget {
  const StaggerColumn({
    super.key,
    required this.children,
    this.group = '',
    this.enabled = true,
    this.track = true,
  });

  final List<Widget> children;
  final String group;
  final bool enabled;
  final bool track;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      for (var i = 0; i < children.length; i++)
        StaggerItem(
          index: i,
          group: group,
          enabled: enabled,
          track: track,
          child: children[i],
        ),
    ],
  );
}
