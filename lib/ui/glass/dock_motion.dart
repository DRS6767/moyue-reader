/// Dock 动效层：**逐行照搬** demo `Liquid Dock Demo`（`com.example.liquiddockdemo`）
/// 的 `DampedDragAnimation.kt`。
///
/// 为什么整段重写：上一版（v1.33.5）用的是 Glasmio 的 `NavigationTabMotion` ——
/// 它把「按下鼓起」做成了**加尺寸**（`w = tabWidth + 16`、`h = 56 + 16`），
/// 水滴只长 16dp、且**永远不超过 dock 栏**（72 < 想看到的溢出）。
/// 而用户看的这个 demo 是**整块缩放**：
///
/// ```kotlin
/// pressedScale = 78f / 56f          // 56dp 的水滴按下去变 78dp
/// scaleXAnimationSpec = spring(0.6f, 250f, 0.001f)
/// scaleYAnimationSpec = spring(0.7f, 250f, 0.001f)
/// ```
///
/// 78dp > 64dp（dock 栏总高）→ 上下各溢出 7dp，这才是「变大到超过 dock 栏」。
/// X / Y 用两条**不同的**弹簧（0.6 与 0.7 的阻尼比），所以鼓起来时会先横向
/// 撑开、再纵向跟上，带一点液态的弹。
///
/// 其余数值一并照搬（一个没改）：
///
/// | 通道 | dampingRatio | stiffness |
/// |---|---|---|
/// | value（选中位置） | 1.0 | 1000 |
/// | velocity（拉伸用） | 0.5 | 300 |
/// | pressProgress | 1.0 | 1000 |
/// | scaleX | 0.6 | 250 |
/// | scaleY | 0.7 | 250 |
///
/// 两条时序也照搬：
///   · `release()` 先 `awaitFrame()` 等一帧，再等 `|value - target| < 2.5% × 档距`
///     才收水滴 —— 所以点远处那一格时，水滴是「鼓着飞过去、到了才收」；
///   · `animateToValue()` = `press()` + value 飞过去 + velocity 归零 + `release()`。
///
/// 拉伸（loupe）也照搬 demo 的**速度**口径，不是 Glasmio 的加速度口径：
///
/// ```kotlin
/// val velocity = dampedDragAnimation.velocity / 10f
/// scaleX /= 1f - (velocity * 0.75f).coerceIn(-0.2f, 0.2f)
/// scaleY *= 1f - (velocity * 0.25f).coerceIn(-0.2f, 0.2f)
/// ```
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Compose 的 `spring(dampingRatio, stiffness)`。
///
/// `ω = √k`（mass = 1），`α = ζ·ω`。与 Glasmio 的 `response` 口径可以互换算，
/// 但这里**保留 demo 的原始参数**，不做二次换算 —— 换算会引入舍入差。
@immutable
class DockSpringSpec {
  const DockSpringSpec(this.dampingRatio, this.stiffness);

  final double dampingRatio;
  final double stiffness;

  double get omega => math.sqrt(stiffness);
  double get alpha => dampingRatio * omega;
  double get frequency => dampingRatio >= 0.9999
      ? 0
      : omega * math.sqrt(1 - dampingRatio * dampingRatio);
}

/// demo `DampedDragAnimation` 的五个弹簧（数值原样）。
const DockSpringSpec _valueSpec = DockSpringSpec(1.0, 1000);
const DockSpringSpec _velocitySpec = DockSpringSpec(0.5, 300);
const DockSpringSpec _pressSpec = DockSpringSpec(1.0, 1000);
const DockSpringSpec _scaleXSpec = DockSpringSpec(0.6, 250);
const DockSpringSpec _scaleYSpec = DockSpringSpec(0.7, 250);

/// 按下时水滴的缩放：demo 的 `pressedScale = 78f / 56f`。
const double kDockPressedScale = 78 / 56;

/// demo `DampedDragAnimation` 的 Flutter 版。
///
/// 与 demo 的对应关系：
///   `value`         → `value`
///   `targetValue`   → `targetValue`
///   `pressProgress` → `pressProgress`
///   `scaleX/Y`      → `scaleX/Y`（**已含 78/56 的按下缩放与速度拉伸**）
class DockMotion extends ChangeNotifier {
  DockMotion({
    required TickerProvider vsync,
    required double itemCount,
    required double initialValue,
    required double tabWidth,
    required this.dockWidth,
    this.height = 56,
    this.onDragStopped,
  }) : _tabWidth = tabWidth <= 0 ? 1 : tabWidth,
       _value = _Spring(valueTolerance: 0.001, velocityTolerance: 0.05),
       _velocity = _Spring(valueTolerance: 0.05, velocityTolerance: 0.5),
       _press = _Spring(valueTolerance: 0.001, velocityTolerance: 0.015),
       _scaleX = _Spring(valueTolerance: 0.001, velocityTolerance: 0.015),
       _scaleY = _Spring(valueTolerance: 0.001, velocityTolerance: 0.015) {
    _maxValue = math.max(0, itemCount - 1);
    _value.reset(initialValue.clamp(0.0, _maxValue));
    _scaleX.reset(1);
    _scaleY.reset(1);
    _ticker = vsync.createTicker(_tick);
  }

  /// 内层胶囊高度（demo 的 56dp）。水滴缩放以此为基。
  final double height;

  /// 整条 dock 的宽度（dp）。容器放大是 `1 + 16 / dockWidth × pressProgress`。
  double dockWidth;

  final VoidCallback? onDragStopped;

  late final Ticker _ticker;

  final _Spring _value;
  final _Spring _velocity;
  final _Spring _press;
  final _Spring _scaleX;
  final _Spring _scaleY;

  double _tabWidth;
  double _maxValue = 0;
  double _lastFrame = -1;

  bool _dragging = false;
  bool _releasePending = false;
  bool _releaseArmed = false;

  // ── 对外读数 ────────────────────────────────────────────────────

  /// 选中位置（格，可小数）。
  double get value => _value.value;

  /// 目标位置（格）。
  double get targetValue => _value.destination.clamp(0.0, _maxValue);

  /// 按下进度 0→1。
  double get pressProgress => _press.value.clamp(0.0, 1.0);

  /// 选中位置的瞬时速度（**归一化到整条档距**，demo 的 `velocity`）。
  double get velocity => _velocity.value;

  /// demo `layerBlock` 里的拉伸系数：`velocity / 10`，X 用 0.75、Y 用 0.25，
  /// 各自夹在 ±0.2 —— 这是「甩出去那一下被拉长」的来源。
  ///
  /// 注意它是**读数时**的乘数，不是一条弹簧：速度归零拉伸立刻归零，
  /// 不会像弹簧那样拖着一条尾巴。
  double _flexXFactor() => ((_velocity.value / 10) * 0.75).clamp(-0.2, 0.2);

  double _flexYFactor() => ((_velocity.value / 10) * 0.25).clamp(-0.2, 0.2);

  /// 水滴 X 缩放：**78/56 的按下放大 ÷ (1 - 拉伸)**。
  double get scaleX => _scaleX.value / (1 - _flexXFactor());

  /// 水滴 Y 缩放：同上，但走另一条（0.7）弹簧，且拉伸是**乘**上去的
  /// （X 拉长时 Y 变扁，面积近似守恒）。
  double get scaleY => _scaleY.value * (1 - _flexYFactor());

  /// 整条 dock 的放大比（demo 的 `layerBlock`：`1 + 16dp / width`）。
  double get panelScale {
    if (dockWidth <= 0) return 1;
    return 1 + 16 * pressProgress / dockWidth;
  }

  /// 水滴的**基**宽度（未缩放）。
  double get selectorWidth => _tabWidth;

  /// 水滴的**基**高度（未缩放）：demo 的 56dp。
  double get selectorHeight => height;

  bool get isAnimating => _ticker.isActive;

  /// 点按序列是否还在跑（用于让页面横滑的 1:1 跟随让路）。
  bool get tapAnimating => _press.value > 0.001 || _releasePending;

  bool get isDragging => _dragging;

  // ── 布局变化 ────────────────────────────────────────────────────

  /// 每格宽度变化（旋转 / 分屏 / 平板）。位置按格换算，不跳。
  void setLayout({required double tabWidth, required double dockWidth}) {
    final next = tabWidth <= 0 ? 1.0 : tabWidth;
    // 参数与字段同名，必须写 `this.` —— 否则是自赋值，`panelScale` 会一直
    // 按初始的 1 算（16 / 1 = 17 倍放大，整条 dock 直接炸出屏幕）。
    this.dockWidth = dockWidth <= 0 ? 1 : dockWidth;
    if ((next - _tabWidth).abs() > 1e-9) {
      _tabWidth = next;
      _value.reset(value.clamp(0.0, _maxValue));
      _velocity.reset(0);
    }
  }

  // ── 手势入口（demo 的 press / release / updateValue / animateToValue）──

  /// demo `press()`：按下进度、两条缩放弹簧一起冲向 `pressedScale`。
  void press() {
    _releasePending = false;
    _releaseArmed = false;
    _press.target(1, _pressSpec);
    _scaleX.target(kDockPressedScale, _scaleXSpec);
    _scaleY.target(kDockPressedScale, _scaleYSpec);
    _start();
  }

  /// demo `release()`：
  ///
  /// ```kotlin
  /// awaitFrame()
  /// if (value != targetValue) { …等 |value-target| < 2.5% × 档距… }
  /// pressProgress → 0; scaleX/Y → 1
  /// ```
  ///
  /// 「先等一帧」是为了让 `press()` 的效果真的发出来一帧，否则极快的
  /// 点按会连一帧放大都没有（demo 里就是为了修这个）。
  void release() {
    _releasePending = true;
    _releaseArmed = false;
    _releaseFor = 0;
    _start();
  }

  /// 拖动中：目标跟着手指走。
  ///
  /// 速度不在这里采：拖动事件的间隔与帧不对齐，用事件时间算出来的 `dv/dt`
  /// 会抖。这里交给 [_tick] 按帧算（见 [_sampleVelocity]）。
  void updateValue(double v) {
    _dragging = true;
    _value.target(v.clamp(0.0, _maxValue), _valueSpec);
    _start();
  }

  /// 页面横滑：**不经过弹簧**，1:1 跟随（demo 没有这个入口，它的底栏不与
  /// PageView 联动；若也走弹簧，每帧都在 retarget，手感是「黏」的）。
  void followValue(double v) {
    _dragging = false;
    _value.reset(v.clamp(0.0, _maxValue));
    _velocity.reset(0);
    _lastSampleValue = _value.value;
    notifyListeners();
  }

  /// 点击落位（demo `animateToValue`）：按下 → 飞过去 → velocity 归零 → 收。
  void animateToValue(double v) {
    press();
    _value.target(v.clamp(0.0, _maxValue), _valueSpec);
    _velocity.target(0, _velocitySpec);
    release();
  }

  /// 点按脉冲：demo 里点击与 [animateToValue] 是同一条路径。
  void tapPulse(double v) => animateToValue(v);

  /// 立即落位（不播动画）。
  void snapTo(double v) {
    _dragging = false;
    _value.reset(v.clamp(0.0, _maxValue));
    _velocity.reset(0);
    _lastSampleValue = _value.value;
    notifyListeners();
    if (!_ticker.isActive && _press.value > 0.001) _start();
  }

  /// 松手：吸附到最近整档。
  void endDrag() {
    _dragging = false;
    final target = targetValue.round().clamp(0, _maxValue.round());
    _value.target(target.toDouble(), _valueSpec);
    release();
    onDragStopped?.call();
    _start();
  }

  // ── 速度采样（demo 的 `VelocityTracker`）─────────────────────────

  double _lastSampleValue = 0;

  /// demo 把 `Offset(value, 0)` 喂给 `VelocityTracker`，再除以档距：
  /// 于是 `velocity` 的单位是「整条档距 / 秒」。
  ///
  /// [`VelocityTracker`]: https://developer.android.com/reference/android/view/VelocityTracker
  ///
  /// 这里按**帧**取差商而不是按拖动事件的时间戳：事件间隔与帧不对齐，
  /// 用事件时间算出来的 `dv/dt` 会抖成锯齿；而且帧时间在测试里是可推进的，
  /// 事件时间不是。`velocity` 本身还要再过一条 (0.5, 300) 的弹簧，够平滑。
  void _sampleVelocity(double dt) {
    final v = _value.value;
    if (dt > 1e-4) {
      final span = _maxValue <= 0 ? 1.0 : _maxValue;
      final raw = (v - _lastSampleValue) / dt / span;
      _velocity.target(raw.clamp(-20.0, 20.0), _velocitySpec);
    }
    _lastSampleValue = v;
  }

  // ── 弹簧推进 ────────────────────────────────────────────────────

  void _start() {
    if (_ticker.isActive) return;
    _lastFrame = -1;
    _ticker.start();
  }

  double _releaseFor = 0;

  void _tick(Duration elapsed) {
    final now = elapsed.inMicroseconds / 1e6;
    // 第一帧的 elapsed 从 start 时刻算起；`_lastFrame < 0` 时直接拿 now 当 dt。
    final raw = _lastFrame < 0 ? (now <= 0 ? 1 / 60 : now) : (now - _lastFrame);
    _lastFrame = now;
    final dt = raw.clamp(0.0, 0.5);

    _sampleVelocity(dt);
    _advance(dt);
    notifyListeners();
    if (!_needsFrame) {
      _ticker.stop();
      _lastFrame = -1;
    }
  }

  void _advance(double dt) {
    if (dt <= 0) return;
    _value.advance(dt);
    _velocity.advance(dt);
    _press.advance(dt);
    _scaleX.advance(dt);
    _scaleY.advance(dt);

    if (!_releasePending) return;
    _releaseFor += dt;
    // 先等一帧（demo 的 `awaitFrame()`）。
    if (_releaseFor < 1 / 120) return;
    if (!_releaseArmed) {
      // 位置已经到位：直接收。
      if (_value.isSettled || _value.destination == _value.value) {
        _releaseArmed = true;
      } else {
        // demo：`|value - target| < 2.5% × (range.end - range.start)`
        final threshold = 0.025 * (_maxValue <= 0 ? 1.0 : _maxValue);
        if ((_value.value - _value.destination).abs() < threshold) {
          _releaseArmed = true;
        }
      }
      if (!_releaseArmed) return;
    }
    _releasePending = false;
    _press.target(0, _pressSpec);
    _scaleX.target(1, _scaleXSpec);
    _scaleY.target(1, _scaleYSpec);
  }

  bool get _needsFrame =>
      !_value.isSettled ||
      !_velocity.isSettled ||
      !_press.isSettled ||
      !_scaleX.isSettled ||
      !_scaleY.isSettled ||
      _releasePending;

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// Compose 的弹簧：这里用**闭式解**，不用欧拉积分 —— 一帧很长（卡顿 / 30Hz）
/// 时数值积分会注入能量，弹簧「越跑越猛」；闭式解无论 dt 多大都落在解析轨道上。
class _Spring {
  _Spring({required this.valueTolerance, required this.velocityTolerance});

  final double valueTolerance;
  final double velocityTolerance;

  double _value = 0;
  double _velocity = 0;
  double _destination = 0;
  DockSpringSpec _spec = const DockSpringSpec(1, 300);

  double get value => _value;
  double get velocity => _velocity;
  double get destination => _destination;

  bool get isSettled =>
      (_value - _destination).abs() < valueTolerance &&
      _velocity.abs() < velocityTolerance;

  void reset(double v) {
    _value = v;
    _destination = v;
    _velocity = 0;
  }

  void target(double v, DockSpringSpec spec) {
    _destination = v;
    _spec = spec;
  }

  void advance(double seconds) {
    if (seconds <= 0) return;
    final omega = _spec.omega;
    final displacement = _value - _destination;
    final alpha = _spec.alpha;
    final decay = math.exp(-alpha * seconds);
    if (_spec.dampingRatio >= 0.9999) {
      final coefficient = _velocity + omega * displacement;
      _value = _destination + decay * (displacement + coefficient * seconds);
      _velocity = decay * (_velocity - omega * coefficient * seconds);
    } else {
      final frequency = _spec.frequency;
      final cosine = math.cos(frequency * seconds);
      final sine = math.sin(frequency * seconds);
      final coefficient = (_velocity + alpha * displacement) / frequency;
      _value =
          _destination +
          decay * (displacement * cosine + coefficient * sine);
      _velocity =
          decay *
          (-alpha * (displacement * cosine + coefficient * sine) +
              frequency * (-displacement * sine + coefficient * cosine));
    }
    if (isSettled) {
      _value = _destination;
      _velocity = 0;
    }
  }
}
