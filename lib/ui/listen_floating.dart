/// 贴边听书条：封面进听书页，播放键切换朗读，× 暂停并隐藏。
/// 拖到中段或空闲 5 秒收成侧栏，轻点侧栏展开。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../core/bus.dart';
import '../core/ios27.dart';
import '../main.dart';
import 'comic_page.dart';
import 'ios27/icons.dart';
import 'reader_page.dart';
import 'widgets.dart' show Cover;

class ListenFloatingBar extends StatefulWidget {
  const ListenFloatingBar({super.key});

  @override
  State<ListenFloatingBar> createState() => _ListenFloatingBarState();
}

class _ListenFloatingBarState extends State<ListenFloatingBar>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _pill = Size(160, 51);
  static const _tab = Size(kMinInteractiveDimension, 58);
  static const _tabFace = 21.0;
  static const _idleTimeout = Duration(seconds: 5);
  static final _ink = Ios27Colors.dark['ink']!;

  late final _playback = Listenable.merge([tts, immersiveReading]);
  late final _expand = AnimationController(
    vsync: this,
    duration: Ios27Motion.slow,
    value: 1,
  )..addStatusListener((_) => _syncActivity());
  late final _snap = AnimationController.unbounded(vsync: this);
  late final _motion = Listenable.merge([_expand, _snap]);
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );

  Timer? _idle;
  final _lastTap = Stopwatch();
  bool _toggling = false;
  bool _dismissed = false;
  bool _sawIdle = true;
  late String _bookId;
  bool _appActive = true;
  bool _accessible = false;
  bool _reduceMotion = false;
  bool _focused = false;
  bool _held = false;
  bool _onLeft = false;
  double _vertical = 0.32;
  double? _dragDx;

  bool get _moving => _expand.isAnimating || _snap.value.abs() > kTouchSlop;

  bool get _visible =>
      !_dismissed &&
      !immersiveReading.value &&
      (tts.playing || tts.building || (!tts.stopped && tts.hasSession));

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _bookId = tts.bookId;
    WidgetsBinding.instance.addObserver(this);
    _playback.addListener(_onPlayback);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessible = MediaQuery.accessibleNavigationOf(context);
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      if (_snap.isAnimating) _snap.value = 0;
      if (_expand.isAnimating) {
        _expand.value = _expand.status == AnimationStatus.forward ? 1 : 0;
      }
    }
    _syncActivity();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _playback.removeListener(_onPlayback);
    _idle?.cancel();
    _expand.dispose();
    _snap.dispose();
    _spin.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncActivity();
  }

  void _onPlayback() {
    // 暂停回执到达前可能仍报告播放中。等真正停过再恢复，换书则直接恢复。
    if (_dismissed) {
      if (!tts.playing) _sawIdle = true;
      if ((_sawIdle && tts.playing) ||
          (tts.bookId.isNotEmpty && tts.bookId != _bookId)) {
        _dismissed = false;
      }
    }
    _bookId = tts.bookId;
    _syncActivity();
    setState(() {});
  }

  void _syncActivity() {
    if (!mounted) return;
    final active = _appActive && _visible;
    if (!active) {
      _held = false;
      _dragDx = null;
      if (!_visible) _focused = false;
      if (_snap.value != 0) _snap.value = 0;
    }
    if (active && _expand.isCompleted && !_held && !_focused && !_accessible) {
      // 播放进度更新不延长倒计时，重新可见时再开始计时。
      _idle ??= Timer(_idleTimeout, () => _setExpanded(false));
    } else {
      _idle?.cancel();
      _idle = null;
    }
    if (active && !_reduceMotion && !_expand.isDismissed && tts.playing) {
      if (!_spin.isAnimating) _spin.repeat();
    } else if (_spin.isAnimating) {
      _spin.stop();
    }
  }

  void _setExpanded(bool expanded) {
    if (_reduceMotion) {
      _expand.value = expanded ? 1 : 0;
    } else if (expanded) {
      _expand.animateTo(1, curve: Curves.easeOutCubic);
    } else {
      _expand.animateBack(0, curve: Curves.easeOutCubic);
    }
  }

  void _activate(VoidCallback action) {
    if (!_visible || !_appActive || _dragDx != null || _moving) {
      return;
    }
    if (_lastTap.isRunning && _lastTap.elapsed < kDoubleTapTimeout) return;
    _lastTap
      ..reset()
      ..start();
    _idle?.cancel();
    _idle = null;
    action();
    _syncActivity();
  }

  void _dismiss() {
    setState(() {
      _dismissed = true;
      _sawIdle = !tts.playing;
    });
    if (tts.playing || tts.building) {
      unawaited(tts.pause());
      toast('已暂停朗读');
    }
  }

  Future<void> _toggle() async {
    if (_toggling) return;
    _toggling = true;
    try {
      await tts.togglePlay();
    } catch (_) {
      if (mounted) toast('切换朗读失败，请重试');
    } finally {
      _toggling = false;
    }
  }

  void _enter() {
    final nav = rootNavKey.currentState;
    if (nav == null) return;
    final item = app.shelfItemForId(tts.bookId);
    if (item == null) {
      toast('这本书已不在书架上');
      return;
    }
    final last = math.max(0, item.totalChapters - 1);
    final idx = tts.activeChapterIndex.clamp(0, last).toInt();
    nav.pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => item.book.isComic
            ? ComicPage(item: item, startIndex: idx)
            : ReaderPage(item: item, startIndex: idx, autoOpenListen: true),
      ),
      (route) => route.isFirst,
    );
  }

  double _edge(double travel) {
    final gap = math.min(Ios27Spacing.tight * _expand.value, travel / 2);
    return _onLeft ? gap : travel - gap;
  }

  double _x(double travel, double width) {
    final reach = width * 0.35;
    final e = math.exp((2 * (_dragDx ?? 0) / reach).clamp(-16.0, 16.0));
    final damped = reach * (e - 1) / (e + 1);
    return (_edge(travel) + _snap.value + damped).clamp(0.0, travel);
  }

  void _move(DragUpdateDetails d, Size travel) {
    if (_dragDx == null) return;
    setState(() {
      _dragDx = _dragDx! + d.delta.dx;
      if (travel.height > 0) {
        _vertical = (_vertical + d.delta.dy / travel.height).clamp(0.0, 1.0);
      }
    });
  }

  void _release(double travel, double width, {bool cancelled = false}) {
    _held = false;
    final dx = _dragDx;
    // 普通点按胜出时，父级也会收到 panCancel；它不是一次松手吸附。
    if (dx == null) {
      _syncActivity();
      return;
    }
    final x = _x(travel, width);
    // 阻尼仅影响显示，按真实拖动距离判边，窄侧栏也能换边。
    final center = _edge(travel) + _snap.value + dx + (width - travel) / 2;
    final horizontal = !cancelled && dx.abs() > kTouchSlop;
    setState(() {
      _dragDx = null;
      if (horizontal) _onLeft = center < width / 2;
    });
    final offset = x - _edge(travel);
    _snap.value = _reduceMotion ? 0 : offset;
    if (!_reduceMotion && offset.abs() > 0.01) {
      _snap.animateWith(
        SpringSimulation(Ios27Motion.spring, offset, 0, 0, snapToEnd: true),
      );
    }
    if (horizontal && center > width * 0.28 && center < width * 0.72) {
      _setExpanded(false);
    }
    _syncActivity();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final insets =
        MediaQuery.paddingOf(context) + MediaQuery.viewInsetsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final view = Offset.zero & constraints.biggest;
        var area = insets
            .copyWith(
              top: math.max(60, insets.top),
              bottom: math.max(24, insets.bottom),
            )
            .deflateRect(view);
        // 横屏、分屏或键盘挤压时先让出装饰留白，绝不让出系统安全区。
        if (area.height < _tab.height) area = insets.deflateRect(view);
        if (area.isEmpty) return const SizedBox.shrink();
        return AnimatedBuilder(
          animation: _motion,
          builder: (context, _) {
            final t = _expand.value;
            final desired = Size.lerp(_tab, _pill, t)!;
            final size = Size(
              math.min(area.width, desired.width),
              math.min(area.height, desired.height),
            );
            final travel = Size(
              area.width - size.width,
              area.height - size.height,
            );
            final moving = _moving || _dragDx != null;
            return Stack(
              children: [
                Positioned(
                  left: area.left + _x(travel.width, area.width),
                  top: area.top + _vertical * travel.height,
                  width: size.width,
                  height: size.height,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    dragStartBehavior: DragStartBehavior.down,
                    onPanDown: (_) {
                      _held = true;
                      _syncActivity();
                    },
                    onPanStart: (_) {
                      _snap.stop();
                      _dragDx = 0;
                    },
                    onPanUpdate: (d) => _move(d, travel),
                    onPanEnd: (_) => _release(travel.width, area.width),
                    onPanCancel: () =>
                        _release(travel.width, area.width, cancelled: true),
                    child: Focus(
                      canRequestFocus: false,
                      onFocusChange: (focused) {
                        _focused = focused;
                        _syncActivity();
                      },
                      child: ExcludeSemantics(
                        excluding: moving,
                        child: IgnorePointer(
                          ignoring: moving,
                          child: _body(t, size),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _body(double t, Size size) {
    // 侧栏只露出 21dp，触控区向内扩展；展开内容按固定宽度布局，过渡时不会挤爆 Row。
    final inset =
        math.max(0.0, math.min(size.width, _tab.width) - _tabFace) * (1 - t);
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: _onLeft ? null : inset,
          right: _onLeft ? inset : null,
          top: 0,
          bottom: 0,
          width: math.max(size.width, size.height),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: Ios27Colors.dark['line']!.withValues(alpha: 0.96),
              shape: Ios27Radii.shape(Ios27Radii.pill),
            ),
          ),
        ),
        if (t > 0)
          Opacity(
            opacity: t,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox.fromSize(size: _pill, child: _pillContent()),
            ),
          ),
        if (t < 1)
          Opacity(
            opacity: 1 - t,
            child: _button(
              '展开听书悬浮条',
              () => _setExpanded(true),
              Align(
                alignment: _onLeft
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: Icon(
                  _onLeft
                      ? IosIcons.chevron_right_rounded
                      : IosIcons.chevron_left_rounded,
                  size: _tabFace,
                  color: _ink,
                ),
              ),
              value: '${tts.bookName}，${tts.playing ? '正在朗读' : '已暂停'}',
            ),
          ),
      ],
    );
  }

  Widget _button(
    String label,
    VoidCallback action,
    Widget child, {
    String? value,
  }) {
    return Semantics(
      container: true,
      button: true,
      label: label,
      value: value,
      customSemanticsActions: {
        if (_expand.isCompleted)
          const CustomSemanticsAction(label: '收起听书悬浮条'): () =>
              _setExpanded(false),
        CustomSemanticsAction(label: _onLeft ? '移到右边' : '移到左边'): () =>
            setState(() => _onLeft = !_onLeft),
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => _activate(action),
          customBorder: Ios27Radii.shape(Ios27Radii.pill),
          overlayColor: WidgetStatePropertyAll(_ink.withValues(alpha: 0.16)),
          child: ExcludeSemantics(child: Center(child: child)),
        ),
      ),
    );
  }

  Widget _pillContent() {
    final book = app.shelfItemForId(tts.bookId)?.book;
    final total = tts.duration.inMilliseconds;
    final ratio = total > 0
        ? (tts.position.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: kMinInteractiveDimension,
          child: _button(
            book?.isComic == true ? '打开漫画' : '打开听书页',
            _enter,
            RotationTransition(
              turns: _spin,
              child: ClipOval(
                child: Cover(
                  url: book?.coverUrl ?? '',
                  title: tts.bookName,
                  width: 42,
                  height: 42,
                  referer: book?.bookUrl,
                ),
              ),
            ),
            value: tts.bookName,
          ),
        ),
        SizedBox(
          width: kMinInteractiveDimension,
          child: _button(
            tts.playing ? '暂停朗读' : '继续朗读',
            _toggle,
            Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.square(
                  dimension: 40,
                  child: CircularProgressIndicator(
                    value: ratio,
                    strokeWidth: 2,
                    strokeCap: StrokeCap.round,
                    backgroundColor: _ink.withValues(alpha: 0.22),
                    color: _ink,
                  ),
                ),
                IosIcon(
                  tts.playing
                      ? IosIcons.pause_solid_rounded
                      : IosIcons.play_solid_rounded,
                  color: _ink,
                  size: 22,
                ),
              ],
            ),
            value: total > 0 ? '本章进度 ${(ratio * 100).round()}%' : null,
          ),
        ),
        SizedBox(
          width: kMinInteractiveDimension,
          child: _button(
            tts.playing || tts.building ? '暂停朗读并隐藏悬浮条' : '隐藏听书悬浮条',
            _dismiss,
            Icon(
              IosIcons.close_rounded,
              size: Ios27Sizes.iconLg,
              color: _ink.withValues(alpha: 0.82),
            ),
          ),
        ),
      ],
    );
  }
}
