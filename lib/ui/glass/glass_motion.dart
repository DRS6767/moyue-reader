/// 手感层：阻尼拖拽 + 手指跟随的液态高光。
///
/// 对齐 demo 的 `DampedDragAnimation` / `InteractiveHighlight`：
///   · 按下 → 弹簧推进 pressProgress，玻璃变厚、整体轻微放大；
///   · 拖动 → 目标值按像素弹簧追随，速度驱动横向拉伸（液滴被甩出去）；
///   · 松手 → 等值动画停稳后回弹，避免回弹与吸附互相拉扯；
///   · 高光 → 半径 1.5×短边、smoothstep 衰减的白色径向光斑跟着手指走。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

double glassTanh(double x) {
  final e = math.exp((2 * x).clamp(-16.0, 16.0));
  return (e - 1) / (e + 1);
}

SpringDescription _spring(double ratio, double stiffness) =>
    SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: stiffness,
      ratio: ratio,
    );

/// 阻尼拖拽：Dock 选择器 / 开关 / 滑杆共用。
class DampedDrag extends ChangeNotifier {
  DampedDrag({
    required TickerProvider vsync,
    required this.minValue,
    required this.maxValue,
    required double initialValue,
    this.visibilityThreshold = 0.001,
    this.initialScale = 1,
    this.pressedScale = 1.39,
    this.onDragStopped,
  }) : _vsync = vsync,
       _target = initialValue.clamp(minValue, maxValue),
       _value = AnimationController.unbounded(
         vsync: vsync,
         value: initialValue.clamp(minValue, maxValue),
       ),
       _velocity = AnimationController.unbounded(vsync: vsync),
       _press = AnimationController.unbounded(vsync: vsync),
       _scaleX = AnimationController.unbounded(
         vsync: vsync,
         value: initialScale,
       ),
       _scaleY = AnimationController.unbounded(
         vsync: vsync,
         value: initialScale,
       ) {
    for (final c in _controllers) {
      c.addListener(notifyListeners);
    }
  }

  final double minValue;
  final double maxValue;
  final double visibilityThreshold;
  final double initialScale;
  final double pressedScale;
  final VoidCallback? onDragStopped;

  /// 点选动画要自己建 controller，必须留住 vsync。
  final TickerProvider _vsync;

  late final AnimationController _value;
  late final AnimationController _velocity;
  late final AnimationController _press;
  late final AnimationController _scaleX;
  late final AnimationController _scaleY;

  double _target;
  bool _releasePending = false;

  List<AnimationController> get _controllers => <AnimationController>[
    _value,
    _velocity,
    _press,
    _scaleX,
    _scaleY,
  ];

  double get value => _value.value;
  double get targetValue => _target;

  double get progress {
    final span = maxValue - minValue;
    if (span.abs() < 1e-9) return 0;
    return ((_value.value - minValue) / span).clamp(0.0, 1.0);
  }

  double get pressProgress => _press.value.clamp(0.0, 1.5);
  double get scaleX => _scaleX.value;
  double get scaleY => _scaleY.value;
  double get velocity => _velocity.value;

  final List<(int, double)> _samples = <(int, double)>[];

  void _animateTo(
    AnimationController c,
    double target,
    SpringDescription s, {
    double threshold = 0.001,
  }) {
    c.animateWith(
      SpringSimulation(
        s,
        c.value,
        target,
        c.velocity,
        tolerance: Tolerance(distance: threshold, velocity: threshold * 10),
      ),
    );
  }

  void press() {
    _abortTap();
    _samples.clear();
    _animateTo(_press, 1, _spring(1, 1000));
    _animateTo(_scaleX, pressedScale, _spring(0.6, 250));
    _animateTo(_scaleY, pressedScale, _spring(0.7, 250));
  }

  void release() {
    if (_releasePending) return;
    _releasePending = true;
    // 立刻回弹：值是独立弹簧，回弹压力不会打断它的飞行轨迹。
    // （不挂 Timer 也不等 value 停稳 —— 弹簧 tolerance 可能永不收敛，
    //   一旦卡死，后续所有 release 都会被吞掉。）
    _finishRelease();
  }

  void _finishRelease() {
    _releasePending = false;
    _animateTo(_press, 0, _spring(1, 1000));
    _animateTo(_scaleX, initialScale, _spring(0.6, 250));
    _animateTo(_scaleY, initialScale, _spring(0.7, 250));
    onDragStopped?.call();
  }

  /// 松手吸附：把值弹簧推到最近的档位。
  ///
  /// 必须**无条件**调用，不能依赖 `onDragStopped` 里的 `onChanged` 回调：
  /// 手指停在两格之间偏一点、`round()` 又落回原来那一项时，`onChanged` 不会
  /// 触发，父组件也就不重建 —— 选择器会永久停在两格之间的非整数位置。
  /// 这就是「划到两个选项中间停下会停在中间」的根因。
  ///
  /// 弹簧用 demo 的 `valueAnimationSpec = spring(1f, 1000f, 0.001f)`：
  /// 阻尼比 1（不回弹）、刚度 1000，落位是「干脆的一下」，不是软绵绵的滑。
  /// 之前这里是 `spring(1, 260)` / `spring(0.95, 480)`，明显偏慢。
  ///
  /// 不碰 press / scale：松手已经是回弹过程，这里只负责让位置落到整档。
  void snapTo(double v) {
    final next = v.clamp(minValue, maxValue);
    // 已经在飞向同一个目标时不要重启动画：点击路径先 snapTo，180ms 后的
    // release 还会触发 onDragStopped 再 snapTo 一次。重启动画会把起跳时间
    // 推到当前帧，低帧率或测试里单帧跨度较大时看起来像「完全没动」。
    if ((next - _target).abs() < 1e-6 && _value.isAnimating) return;
    _target = next;
    _animateTo(
      _value,
      _target,
      _spring(1, 1000),
      threshold: visibilityThreshold,
    );
    if (velocity != 0) _animateTo(_velocity, 0, _spring(0.5, 300));
  }

  /// 拖动中：值必须 1:1 跟着手指走。
  ///
  /// 早期实现把目标值交给弹簧追（`_animateTo(_value, target, spring)`）：
  /// 弹簧永远比手指慢半步，每帧都差一点点，手感就是「黏」「不跟手」——
  /// 加刚度只能缩小滞后，不能消除。这里直接赋值，弹簧只在松手吸附时用
  /// （见 [snapTo]）。速度仍然照常采样，留给横向拉伸用。
  void updateValue(double v) {
    _abortTap();
    final target = v.clamp(minValue, maxValue);
    _target = target;
    _value.value = target;
    _trackVelocity(target);
  }

  /// 外部动画（页面横滑）驱动：值 1:1 跟着走，**不采样速度**。
  ///
  /// 与 [updateValue] 的唯一区别就在速度采样：那套采样是给「拖动中甩出去」
  /// 用的，页面滑完手一松没人再把它拉回 0，水滴会一直斜着。这里顺手把
  /// 残留速度弹簧归零。
  void followValue(double v) {
    _abortTap();
    final t = v.clamp(minValue, maxValue).toDouble();
    _target = t;
    _value.value = t;
    if (velocity.abs() > 0.001) {
      _animateTo(_velocity, 0, _spring(0.5, 300));
    }
  }

  void animateToValue(double v) {
    _target = v.clamp(minValue, maxValue);
    _releasePending = false;
    press();
    // demo 的 valueAnimationSpec = spring(1f, 1000f, 0.001f)。
    _animateTo(
      _value,
      _target,
      _spring(1, 1000),
      threshold: visibilityThreshold,
    );
    if (velocity != 0) _animateTo(_velocity, 0, _spring(0.5, 300));
    _releaseWhenSettled();
  }

  /// 点选切换：**整段移动都保持按住态**，到位后才回弹。
  ///
  /// 之前是「下一帧就 release」——pressProgress 只闪一帧，水膜的折射、色散、
  /// 16dp 外扩全部来不及出现，点一下只看到胶囊平移过去，和拖动切换的手感完全
  /// 两码事（用户：不是简单的左右移动）。现在盯着值动画，停稳就回弹。
  ///
  /// 两条兜底：弹簧的 tolerance 在低帧率下可能迟迟不收敛，所以再压一个 360ms
  /// 的硬上限，避免按住态永远挂在那里（否则 Dock 会一直肿着）。
  bool _settleListening = false;
  Timer? _settleTimer;

  // ── 点按脉冲 ────────────────────────────────────────────────────
  //
  // 上面的 `animateToValue` 是**弹簧**驱动的：它有一个致命缺陷 —— 点当前
  // 这一格（位移为 0）时弹簧第一帧就静止，`_releaseWhenSettled` 立刻回弹，
  // press 只亮一帧 ≈ 16ms，肉眼完全看不到，等于「点了没反应」。
  //
  // 用户要的是「每一次点击都放一遍」：dock 放大 → 水滴出现 → 沿栏滑到那一格
  // → 收掉。这是一个**有固定节拍的时间轴**，和位移距离无关，所以不能再借用
  // 弹簧：这里开一条独立的 620ms 时间线，直接写 press / scale / value 三个
  // 通道的值。位移为 0 时水滴原地鼓起再收掉，一样看得见。
  //
  // 各通道共用一个 p（0→1）：
  //   0.00 ~ 0.18  press 起（dock 放大、水膜成形，水滴在**原位置**出现）
  //   0.18 ~ 0.74  value 走（水滴带着折射滑到目标格，press 保持 1）
  //   0.62 ~ 1.00  press 落（水滴收掉、dock 缩回）
  // 位移与 press 有一段重叠（0.18~0.62 同时进行），所以看起来是「边滑边鼓」，
  // 不是先鼓完再滑 —— 两段完全串行会显得拖沓。
  AnimationController? _tap;
  double _tapFrom = 0;
  double _tapStartPress = 0;

  bool get tapAnimating => _tap?.isAnimating ?? false;

  /// 点按脉冲：从当前位置滑到 [v]，无论是否发生位移都完整播一遍。
  void tapPulse(double v) {
    _target = v.clamp(minValue, maxValue);
    _tapFrom = _value.value;
    // 点下时 `onTapDown` 已经压过一次 press，这里接着往下鼓，不要归零 ——
    // 归零会让已经出现的dock放大「闪一下再重来」。
    _tapStartPress = _press.value.clamp(0.0, 1.0);
    _releasePending = false;
    _settleTimer?.cancel();
    _settleTimer = null;
    _tap ??= AnimationController(
      vsync: _vsync,
      duration: const Duration(milliseconds: 460),
    )..addListener(_tapTick);
    _tap!.forward(from: 0);
  }

  void _tapTick() {
    final t = _tap!.value;
    const riseEnd = 0.16;
    const fallStart = 0.66;

    final double press;
    if (t < riseEnd) {
      final k = Curves.easeOutCubic.transform(t / riseEnd);
      press = _tapStartPress + (1 - _tapStartPress) * k;
    } else if (t <= fallStart) {
      press = 1;
    } else {
      press =
          1 -
          Curves.easeInOutCubic.transform((t - fallStart) / (1 - fallStart));
    }

    // 直接赋值 = 顺手停掉这三个通道上还在跑的弹簧（AnimationController 的
    // value setter 会先 stop），所以按下时的 press() 不会和脉冲打架。
    _press.value = press;
    _scaleX.value = initialScale + (pressedScale - initialScale) * press;
    _scaleY.value = initialScale + (pressedScale - initialScale) * press;

    // 位移 0.16~0.72 ≈ 258ms，与页面切换动画（260ms）同步收尾。
    final move = ((t - riseEnd) / 0.56).clamp(0.0, 1.0);
    _value.value =
        _tapFrom + (_target - _tapFrom) * Curves.easeInOutCubic.transform(move);
    _velocity.value = 0;
  }

  /// 拖动 / 跟页开始：脉冲立刻让位，别和手指抢。
  ///
  /// 只停时间轴，不碰 press / scale —— 后续的 `press()` 会从当前值继续弹上去。
  /// 强行归零会让「按住」在脉冲被打断时闪一下。
  void _abortTap() {
    final c = _tap;
    if (c == null || !c.isAnimating) return;
    c.stop();
  }

  void _releaseWhenSettled() {
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 360), _releaseNow);
    if (_settleListening) return;
    _settleListening = true;
    void tick() {
      if (_value.isAnimating) return;
      _value.removeListener(tick);
      _settleListening = false;
      _releaseNow();
    }

    _value.addListener(tick);
  }

  void _releaseNow() {
    _settleTimer?.cancel();
    _settleTimer = null;
    _animateTo(_press, 0, _spring(1, 1000));
    _animateTo(_scaleX, initialScale, _spring(0.6, 250));
    _animateTo(_scaleY, initialScale, _spring(0.7, 250));
  }

  /// 把瞬时速度写进 velocity 通道：dt 越小越灵敏，夹在 ±8 之间。
  void _trackVelocity(double v) {
    final now = DateTime.now().microsecondsSinceEpoch;
    _samples.add((now, v));
    while (_samples.length > 8) {
      _samples.removeAt(0);
    }
    if (_samples.length < 2) return;
    final first = _samples.first;
    final dt = (now - first.$1) / 1e6;
    if (dt <= 0) return;
    final span = math.max(1e-6, maxValue - minValue);
    final raw = (v - first.$2) / dt / span;
    _animateTo(_velocity, raw.clamp(-8.0, 8.0), _spring(0.5, 300));
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
    _tap?.dispose();
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }
}

/// 手指跟随的液态高光：白色径向光斑 + 一层整体提亮，plus 混合。
class GlassGlow extends StatelessWidget {
  final double progress;
  final Offset position;
  final Widget? child;

  const GlassGlow({
    super.key,
    required this.progress,
    required this.position,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (progress <= 0) return child ?? const SizedBox.expand();
    return CustomPaint(
      foregroundPainter: GlassGlowPainter(
        progress: progress.clamp(0.0, 1.0),
        position: position,
      ),
      child: child,
    );
  }
}

/// 高光的绘制本体。公开是为了可单独验证「有没有被裁成方形」。
class GlassGlowPainter extends CustomPainter {
  final double progress;
  final Offset position;

  const GlassGlowPainter({required this.progress, required this.position});

  @override
  void paint(Canvas canvas, Size size) {
    // progress 归零 = 手指已经离开，一帧都不该再画。
    // （外层 `GlassGlow` 虽然也判断了，但选择器每帧都会把 painter 送进来，
    //   少这行在静息态仍会产生两笔全尺寸 plus 合成，白烧 GPU。）
    if (progress <= 0 || size.isEmpty) return;

    final p = Offset(
      position.dx.clamp(0.0, size.width),
      position.dy.clamp(0.0, size.height),
    );

    // 不要用 `clipRect(Rect.fromCircle(...))` 去「收窄合成面积」。
    //
    // 圆的外接矩形是**方形**：那笔均匀的 0.08 白色 plus 会在光斑四周铺出
    // 一块硬边方框，边缘直角可见 —— 这就是「光晕变成矩形」。
    // demo 的同一笔是 `drawRect(Color.White.copy(0.08f * progress), Plus)`
    // 画满整块，靠容器的 `Capsule()` 形状裁剪收边。这里的外层已经套了
    // `ClipRRect(_barHeight / 2)`，所以整块提亮自然被切成胶囊，不需要额外裁。
    // demo `InteractiveHighlight`：半径 `minDimension × 1.2`，光斑
    // `White.copy(0.12f × progress)`，再整块 Plus 叠一层 `0.06f × progress`。
    final radius = math.max(1.0, size.shortestSide * 1.2);

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.06 * progress)
        ..blendMode = BlendMode.plus,
    );

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(
          p,
          radius,
          <Color>[
            Colors.white.withValues(alpha: 0.12 * progress),
            Colors.white.withValues(alpha: 0.0),
          ],
          // demo `smoothstep(radius, radius*0.5, dist)`：半径一半处才开始衰减。
          <double>[0.5, 1.0],
        )
        ..blendMode = BlendMode.plus,
    );
  }

  @override
  bool shouldRepaint(covariant GlassGlowPainter old) =>
      old.progress != progress || old.position != position;
}
