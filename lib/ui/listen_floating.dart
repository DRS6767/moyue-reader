///
/// 交互（按用户给的样张重做）：
/// - 展开态：深色胶囊「圆书封 | 环形进度+播放键 | ×」，只能贴左右两边上下移动，
///   往中间拖会被阻尼拽回，松手按「哪边近去哪边」弹回去；
/// - 5 秒没有任何操作 → 收成贴边的小侧栏（只剩一个箭头）；
/// - 侧栏同样可以贴边上下拖，点一下重新弹成胶囊；
/// - 点胶囊进入听书页，× 暂停并收起（再次播放自动回来）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../core/bus.dart';
import '../core/tts.dart';
import '../data/models.dart';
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
  // 展开态尺寸（100×32 的 1.6 倍）
  static const double _pillW = 160;
  static const double _pillH = 51;

  // 收起态尺寸（13×36 的 1.6 倍）
  static const double _tabW = 21;
  static const double _tabH = 58;

  static const Duration _idleTimeout = Duration(seconds: 5);

  /// 停靠边：true = 左边
  bool _onLeft = false;

  /// 垂直位置（顶部 y）
  double? _y;

  /// 展开进度 0（侧栏）~ 1（胶囊）
  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    value: 1,
  );

  /// 水平回弹（松手后贴边）
  late final AnimationController _snap = AnimationController.unbounded(
    vsync: this,
  )..addListener(_onSnapTick);

  Timer? _idle;
  bool _dismissed = false;
  bool _sawIdle = true;
  bool _dragging = false;
  bool _appActive = true;
  double _dragDx = 0;
  String _bookId = '';

  late final Listenable _repaint = Listenable.merge([tts, immersiveReading]);
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    tts.addListener(_onTts);
    immersiveReading.addListener(_onImmersive);
    _expand.addStatusListener(_onExpandStatus);
    _bookId = tts.bookId;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSpin());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    tts.removeListener(_onTts);
    immersiveReading.removeListener(_onImmersive);
    _expand.removeStatusListener(_onExpandStatus);
    _idle?.cancel();
    _expand.dispose();
    _snap.dispose();
    _spin.dispose();
    super.dispose();
  }

  void _onSnapTick() {
    if (mounted) setState(() {});
  }

  void _onImmersive() => _syncSpin();

  void _onExpandStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _syncSpin();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    _appActive = state == AppLifecycleState.resumed;
    _syncSpin();
  }

  /// 封面旋转只在「前台 + 悬浮条可见 + 展开态 + 正在播放」时运行。
  ///
  /// 以前只要 tts.playing 为真就一直 repeat：即使悬浮条在阅读页沉浸态被藏掉、
  /// 收成侧栏只剩 21px 箭头，甚至在后台，Ticker 仍每帧跑，纯白烧电。
  void _syncSpin() {
    if (!mounted) return;
    final shouldSpin =
        _appActive &&
        _visible &&
        _expand.value > 0.01 &&
        tts.playing;
    if (shouldSpin) {
      if (!_spin.isAnimating) _spin.repeat();
    } else if (_spin.isAnimating) {
      _spin.stop();
    }
  }

  void _onTts() {
    var changed = false;
    if (tts.bookId != _bookId) {
      _bookId = tts.bookId;
      if (_dismissed && tts.bookId.isNotEmpty) {
        _dismissed = false;
        _sawIdle = true;
        changed = true;
      }
    }
    if (_dismissed) {
      if (!tts.playing) {
        _sawIdle = true;
      } else if (_sawIdle) {
        _dismissed = false;
        changed = true;
      }
    }
    if (!mounted) return;
    _syncSpin();
    if (changed) setState(() {});
  }

  bool get _visible =>
      !_dismissed &&
      !_immersive &&
      (tts.playing || tts.building || (!tts.stopped && tts.hasSession));

  bool get _immersive => immersiveReading.value;

  // ---------------------------------------------------------------- 计时

  void _restartIdle() {
    _idle?.cancel();
    if (!_visible) return;
    _idle = Timer(_idleTimeout, () {
      if (!mounted || _dragging) return;
      _collapse();
    });
  }

  void _collapse() {
    if (_expand.value == 0) return;
    _expand.animateTo(0, curve: Curves.easeOutCubic);
    _syncSpin();
  }

  void _expandBar() {
    _expand.animateTo(1, curve: Curves.easeOutCubic);
    _restartIdle();
    _syncSpin();
  }

  // ---------------------------------------------------------------- 交互

  void _dismiss() {
    setState(() {
      _dismissed = true;
      _sawIdle = false;
    });
    _syncSpin();
    _idle?.cancel();
    if (tts.playing || tts.building) {
      unawaited(tts.pause());
      toast('已暂停朗读');
    }
  }

  void _toggle() {
    tts.togglePlay();
    _restartIdle();
  }

  void _enter() {
    final nav = rootNavKey.currentState;
    if (nav == null) return;
    final item = _findItem();
    if (item == null) {
      toast('这本书已不在书架上');
      return;
    }
    final max = item.chapters.isEmpty ? 0 : item.chapters.length - 1;
    final idx = tts.activeChapterIndex.clamp(0, max);
    nav.pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => item.book.isComic
            ? ComicPage(item: item, startIndex: idx)
            : ReaderPage(item: item, startIndex: idx, autoOpenListen: true),
      ),
      (route) => route.isFirst,
    );
  }

  ShelfItem? _findItem() => app.shelfItemForId(tts.bookId);

  Size _size(Size screen) {
    final t = Curves.easeOutCubic.transform(_expand.value.clamp(0.0, 1.0));
    return Size(
      _pillW + (_tabW - _pillW) * (1 - t),
      _pillH + (_tabH - _pillH) * (1 - t),
    );
  }

  /// 贴边 x：展开留 8pt，收起完全贴边。
  double _edgeX(Size screen, bool left) {
    final t = Curves.easeOutCubic.transform(_expand.value.clamp(0.0, 1.0));
    final gap = 8 * t;
    final size = _size(screen);
    return left ? gap : screen.width - size.width - gap;
  }

  double _currentX(Size screen) {
    final base = _edgeX(screen, _onLeft);
    if (!_dragging || _dragDx == 0) return base;
    // tanh 阻尼：最多被拽到屏幕 35% 处，永远不会停在正中间。
    final reach = screen.width * 0.35;
    final damped = reach * _tanh(_dragDx / 160);
    return (base + damped).clamp(0.0, screen.width - _size(screen).width);
  }

  double _tanh(double x) {
    final e = math.exp((2 * x).clamp(-16.0, 16.0));
    return (e - 1) / (e + 1);
  }

  void _onPanStart(DragStartDetails d) {
    _dragging = true;
    _dragDx = 0;
    _idle?.cancel();
    setState(() {});
  }

  void _onPanUpdate(DragUpdateDetails d, Size screen) {
    setState(() {
      _y = ((_y ?? screen.height * 0.32) + d.delta.dy).clamp(
        60.0,
        screen.height - _size(screen).height - 24,
      );
      _dragDx += d.delta.dx;
    });
  }

  void _onPanEnd(Size screen) {
    final x = _currentX(screen);
    final centerX = x + _size(screen).width / 2;
    final goLeft = centerX <= screen.width / 2;

    // 落点在中段（离两边都远）→ 除了贴边，还要收成侧栏。
    final midBand =
        centerX > screen.width * 0.28 && centerX < screen.width * 0.72;

    setState(() {
      _dragging = false;
      _dragDx = 0;
      _onLeft = goLeft;
    });

    _snap.value = x - _edgeX(screen, _onLeft);
    _snap.animateWith(_springSim(x - _edgeX(screen, _onLeft), 0));

    if (midBand) _collapse();
    _restartIdle();
  }

  SpringSimulation _springSim(double from, double to) => SpringSimulation(
    const SpringDescription(mass: 1, stiffness: 260, damping: 26),
    from,
    to,
    _snap.velocity,
  );

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _repaint,
      builder: (context, _) {
        if (!_visible) {
          _idle?.cancel();
          return const SizedBox.shrink();
        }
        // 首次出现：给个默认位置 + 5 秒后自动收起。
        if (_idle == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _restartIdle();
          });
        }
        final size = MediaQuery.sizeOf(context);
        final top = (_y ?? size.height * 0.32).clamp(
          60.0,
          size.height - _pillH - 24,
        );
        return AnimatedBuilder(
          animation: Listenable.merge([_expand, _snap]),
          builder: (context, _) {
            final s = _size(size);
            final x = _currentX(size) + _snap.value;
            return Stack(
              children: [
                Positioned(
                  left: x,
                  top: top,
                  width: s.width,
                  height: s.height,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: _onPanStart,
                    onPanUpdate: (d) => _onPanUpdate(d, size),
                    onPanEnd: (_) => _onPanEnd(size),
                    onPanCancel: () => _onPanEnd(size),
                    child: _body(s),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _body(Size s) {
    final t = Curves.easeOutCubic.transform(_expand.value.clamp(0.0, 1.0));
    return ClipRRect(
      borderRadius: BorderRadius.horizontal(
        left: Radius.circular(26 * t + (_onLeft ? 0 : 22) * (1 - t)),
        right: Radius.circular(26 * t + (_onLeft ? 22 : 0) * (1 - t)),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF3E3E42).withValues(alpha: 0.94),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Stack(
          children: [
            // 胶囊内容
            Positioned.fill(
              child: Opacity(
                opacity: t,
                child: IgnorePointer(ignoring: t < 0.5, child: _pillContent()),
              ),
            ),
            // 侧栏内容
            Positioned.fill(
              child: Opacity(
                opacity: 1 - t,
                child: IgnorePointer(ignoring: t >= 0.5, child: _tabContent()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pillContent() {
    final t = tts;
    final totalMs = t.duration.inMilliseconds;
    final posMs = totalMs <= 0
        ? 0.0
        : t.position.inMilliseconds.clamp(0, totalMs).toDouble();
    final ratio = totalMs <= 0 ? 0.0 : posMs / totalMs;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _restartIdle();
        _enter();
      },
      child: Row(
        children: [
          const SizedBox(width: 5),
          _cover(t),
          const Spacer(),
          _ringButton(t, ratio),
          const Spacer(),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _dismiss,
            child: SizedBox(
              width: 35,
              height: 51,
              child: Icon(
                IosIcons.close_rounded,
                size: 21,
                color: Colors.white.withValues(alpha: 0.92),
              ),
            ),
          ),
          const SizedBox(width: 3),
        ],
      ),
    );
  }

  /// 左侧圆形书封（播放时缓慢旋转）
  Widget _cover(TtsService t) {
    final item = _findItem();
    final coverUrl = item?.book.coverUrl ?? '';
    final bookUrl = item?.book.bookUrl ?? '';
    final name = t.bookName;
    return AnimatedBuilder(
      animation: _spin,
      builder: (context, child) =>
          Transform.rotate(angle: _spin.value * 2 * math.pi, child: child),
      child: ClipOval(
        child: SizedBox(
          width: 42,
          height: 42,
          child: Cover(
            url: coverUrl,
            title: name,
            width: 42,
            height: 42,
            referer: bookUrl,
          ),
        ),
      ),
    );
  }

  /// 中间环形进度 + 播放 / 暂停
  Widget _ringButton(TtsService t, double ratio) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: SizedBox(
        width: 51,
        height: 51,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 40,
              height: 40,
              child: CircularProgressIndicator(
                value: ratio.clamp(0.0, 1.0),
                strokeWidth: 2,
                backgroundColor: Colors.white.withValues(alpha: 0.22),
                valueColor: AlwaysStoppedAnimation<Color>(
                  Colors.white.withValues(alpha: 0.9),
                ),
                strokeCap: StrokeCap.round,
              ),
            ),
            Icon(
              t.playing
                  ? IosIcons.pause_solid_rounded
                  : IosIcons.play_solid_rounded,
              color: Colors.white.withValues(alpha: 0.92),
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  /// 收起态：贴边小侧栏，箭头朝屏幕内侧
  Widget _tabContent() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _expandBar,
      child: Center(
        child: Icon(
          _onLeft
              ? IosIcons.chevron_right_rounded
              : IosIcons.chevron_left_rounded,
          size: 21,
          color: Colors.white.withValues(alpha: 0.75),
        ),
      ),
    );
  }
}
