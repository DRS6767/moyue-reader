/// 液态玻璃交互组件：按钮、开关、滑杆 —— 全部按 demo 的对应组件重写。
///
/// 对齐关系：
///   · [GlassButton]   ← LiquidButton   （vibrancy + blur(2) + lens(12,24)，tanh 跟手）
///   · [GlassToggle]   ← LiquidToggle   （64×28 轨道，40×24 玻璃钮，lens(5,10) + 色散）
///   · [GlassSlider]   ← LiquidSlider   （6dp 轨道，40×24 玻璃钮，lens(10,14) + 色散）
///
/// 手感层统一走 [DampedDrag]：按下弹簧、拖动追随、松手按速度拉伸。
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../core/haptics.dart';
import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../ios27/spring_slider.dart';
import 'glass_motion.dart';
import 'glass_surface.dart';
import 'lens.dart';

/// 触觉反馈：轻点 / 切换 / 确认（各自对应分类波形）。
///
/// v1.34 起统一委托给 [AppHaptics]（全应用唯一触感出口，带总开关与节流）。
/// 保留类名兼容既有调用点。
class GlassHaptics {
  GlassHaptics._();

  /// 切换 / 轻点：两粒紧挨的小珠（selection 分类）。
  static void selection() {
    AppHaptics.selection();
  }

  /// 普通点按：极轻一触（tick 分类）。
  static void tap() {
    AppHaptics.tick();
  }

  /// 主按钮：上行确认拍（confirm 分类）。
  static void confirm() {
    AppHaptics.confirm();
  }
}

/// 统一的按压 / 拖拽容器（旧 API，保留给外部复用）。
class GlassMotion extends StatefulWidget {
  final Widget Function(BuildContext, double press, Offset drag) builder;
  final VoidCallback? onTap;
  final bool draggable;
  final ValueChanged<double>? onDragProgress;
  final double dragExtent;

  const GlassMotion({
    super.key,
    required this.builder,
    this.onTap,
    this.draggable = false,
    this.onDragProgress,
    this.dragExtent = 80,
  });

  @override
  State<GlassMotion> createState() => _GlassMotionState();
}

class _GlassMotionState extends State<GlassMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press = AnimationController.unbounded(
    vsync: this,
    value: 0,
  );
  Offset _drag = Offset.zero;
  Offset _dragStart = Offset.zero;
  bool _claimed = false;

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _springTo(double target) {
    _press.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(
          mass: 1,
          stiffness: target > _press.value ? 420 : 220,
          ratio: target > _press.value ? 0.72 : 0.62,
        ),
        _press.value,
        target,
        _press.velocity,
      ),
    );
  }

  void _down(TapDownDetails _) {
    _claimed = true;
    _springTo(1);
  }

  void _up() {
    if (!_claimed) return;
    _claimed = false;
    _springTo(0);
    final onTap = widget.onTap;
    if (onTap != null) {
      GlassHaptics.selection();
      onTap();
    }
  }

  void _cancel() {
    if (!_claimed) return;
    _claimed = false;
    _springTo(0);
  }

  void _dragUpdate(DragUpdateDetails d) {
    _dragStart += d.delta;
    final damped = Offset(
      glassTanh(_dragStart.dx / widget.dragExtent) * widget.dragExtent * 0.5,
      glassTanh(_dragStart.dy / (widget.dragExtent * 0.6)) *
          widget.dragExtent *
          0.35,
    );
    setState(() => _drag = damped);
    widget.onDragProgress?.call(_dragStart.dx);
  }

  void _dragEnd() {
    _dragStart = Offset.zero;
    setState(() => _drag = Offset.zero);
    _springTo(0);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _down,
      onTapUp: (_) => _up(),
      onTapCancel: _cancel,
      onHorizontalDragUpdate: widget.draggable ? _dragUpdate : null,
      onHorizontalDragEnd: widget.draggable ? (_) => _dragEnd() : null,
      onHorizontalDragCancel: widget.draggable ? _dragEnd : null,
      child: AnimatedBuilder(
        animation: _press,
        builder: (context, _) =>
            widget.builder(context, _press.value.clamp(0.0, 1.4), _drag),
      ),
    );
  }
}

/// 玻璃按钮：胶囊 48dp，按下变厚、跟手位移，手指处起一团液态高光。
class GlassButton extends StatefulWidget {
  final String label;
  final Widget? leading;
  final VoidCallback? onTap;
  final bool filled;
  final double height;

  const GlassButton({
    super.key,
    required this.label,
    this.leading,
    this.onTap,
    this.filled = false,
    this.height = 48,
  });

  @override
  State<GlassButton> createState() => _GlassButtonState();
}

class _GlassButtonState extends State<GlassButton>
    with TickerProviderStateMixin {
  late final DampedDrag _drag = DampedDrag(
    vsync: this,
    minValue: 0,
    maxValue: 1,
    initialValue: 0,
    pressedScale: 1,
  );

  Offset _offset = Offset.zero;
  Offset _glow = Offset.zero;
  double _glowProgress = 0;
  bool _dragged = false;

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  void _down(Offset local) {
    _dragged = false;
    _drag.press();
    setState(() {
      _glow = local;
      _glowProgress = 1;
    });
  }

  void _up() {
    if (_dragged) return;
    _drag.release();
    setState(() => _glowProgress = 0);
    // 主操作（filled）中档、次级轻档；统一走 AppHaptics。
    AppHaptics.play(widget.filled ? HapticLevel.medium : HapticLevel.light);
    widget.onTap?.call();
  }

  void _update(DragUpdateDetails d, Size size) {
    _dragged = true;
    _offset += d.delta;
    setState(() {
      _glow = d.localPosition;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final accent = AppColors.accent;

    return LayoutBuilder(
      builder: (context, c) {
        final size = Size(c.maxWidth, widget.height);
        final maxOffset = size.shortestSide;
        return AnimatedBuilder(
          animation: _drag,
          builder: (context, _) {
            final progress = _drag.pressProgress;
            final scale = 1 + (4 / widget.height) * progress;

            // tanh 阻尼：越拖越沉，位移永远收敛在 maxOffset 以内。
            final dx = maxOffset * glassTanh(0.05 * _offset.dx / maxOffset);
            final dy = maxOffset * glassTanh(0.05 * _offset.dy / maxOffset);

            final maxDragScale = 4 / widget.height;
            final angle = math.atan2(_offset.dy, _offset.dx);
            final sx =
                scale +
                maxDragScale *
                    (math.cos(angle) * _offset.dx / size.longestSide).abs() *
                    math.min(1.0, size.width / size.height);
            final sy =
                scale +
                maxDragScale *
                    (math.sin(angle) * _offset.dy / size.longestSide).abs() *
                    math.min(1.0, size.height / size.width);

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _down(d.localPosition),
              onTapUp: (_) => _up(),
              onTapCancel: () {
                setState(() => _glowProgress = 0);
                _drag.release();
              },
              onHorizontalDragStart: (d) => _down(d.localPosition),
              onHorizontalDragUpdate: (d) => _update(d, size),
              onHorizontalDragEnd: (_) {
                _offset = Offset.zero;
                setState(() => _glowProgress = 0);
                _drag.release();
              },
              child: Transform.translate(
                offset: Offset(dx, dy),
                child: Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.identity()..scale(sx, sy),
                  child: SizedBox(
                    height: widget.height,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        GlassSurface(
                          radius: widget.height / 2,
                          effects: const <GlassEffect>[
                            GlassVibrancy(),
                            GlassBlur(2),
                          ],
                          refractionHeight: 12,
                          refractionAmount: 24,
                          surfaceColor: widget.filled
                              ? accent.withValues(alpha: 0.86)
                              : (dark
                                    ? Colors.white.withValues(alpha: 0.10)
                                    : Colors.white.withValues(alpha: 0.38)),
                          fallbackColor: dark
                              ? const Color(0x33FFFFFF)
                              : const Color(0x66FFFFFF),
                          highlight: GlassHighlight(
                            color: Colors.white.withValues(
                              alpha: dark ? 0.26 : 0.5,
                            ),
                          ),
                          child: const SizedBox.expand(),
                        ),
                        IgnorePointer(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              widget.height / 2,
                            ),
                            child: GlassGlow(
                              progress: _glowProgress * progress,
                              position: _glow,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (widget.leading != null) ...[
                                widget.leading!,
                                const SizedBox(width: 8),
                              ],
                              Text(
                                widget.label,
                                // 15/w600 = Ios27Type.label，与全应用按钮字阶统一。
                                style: Ios27Type.label.copyWith(
                                  color: widget.filled
                                      ? Colors.white
                                      : AppColors.ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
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

/// 圆形液态玻璃图标按钮：对齐校园跑组队匹配 APP 的 GlassIconButton 手感。
///
/// · 44dp 圆形玻璃底座（vibrancy + blur(2) + 镜头折射 + 高光），图标默认 20dp；
/// · 按下沿指尖锚点弹簧缩到 0.95（[Ios27Motion.spring]），松手回弹，不震动；
/// · 触摸点起一团 [GlassGlow]，与 [GlassButton] 的液态高光一致。
///
/// 动效参数直接参考 `liquid_glass_widgets` 的 `GlassIconButton`：
/// `size=44`、`interactionScale=0.95`、`anchorStretch=true`。
class GlassIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback onTap;
  final double size;
  final double iconSize;
  final Color? iconColor;

  /// 深色玻璃底：给压在浅色封面 / 图片上的返回键（如漫画阅读页）用。
  final bool darkTint;

  const GlassIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 44,
    this.iconSize = 20,
    this.iconColor,
    this.darkTint = false,
  });

  @override
  State<GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<GlassIconButton>
    with SingleTickerProviderStateMixin {
  /// 0 = 静息，1 = 按住到底（缩放 0.95）。按需首次按下才建，平时不挂 Ticker。
  AnimationController? _press;

  /// 按压锚点：沿手指落点缩放，对应参考实现的 anchorStretch。
  Alignment _anchor = Alignment.center;
  Offset _glow = Offset.zero;

  AnimationController _ensure() {
    final old = _press;
    if (old != null) return old;
    return _press = AnimationController.unbounded(vsync: this, value: 0);
  }

  void _springTo(double target) {
    final c = _press;
    if (c == null) {
      if (target == 0) return;
      final created = _ensure();
      setState(() {});
      created.animateWith(
        SpringSimulation(Ios27Motion.spring, 0, target, 0),
      );
      return;
    }
    if (!c.isAnimating && c.value == target) return;
    c.animateWith(
      SpringSimulation(Ios27Motion.spring, c.value, target, c.velocity),
    );
  }

  void _down(TapDownDetails d) {
    final half = widget.size / 2;
    _anchor = Alignment(
      ((d.localPosition.dx - half) / half).clamp(-1.0, 1.0),
      ((d.localPosition.dy - half) / half).clamp(-1.0, 1.0),
    );
    _glow = d.localPosition;
    _springTo(1);
  }

  @override
  void dispose() {
    _press?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;

    Widget buildButton(double press) {
      final p = press.clamp(0.0, 1.2);
      final scale = 1 - 0.05 * p;
      final glow = p.clamp(0.0, 1.0);
      final surface = widget.darkTint
          ? Colors.black.withValues(alpha: 0.30)
          : (dark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.white.withValues(alpha: 0.40));
      final fallback = widget.darkTint
          ? const Color(0x73000000)
          : (dark ? const Color(0x33FFFFFF) : const Color(0x73FFFFFF));
      final rimAlpha = (dark || widget.darkTint) ? 0.30 : 0.55;

      return Transform.scale(
        scale: scale,
        alignment: _anchor,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GlassSurface(
                radius: widget.size / 2,
                effects: const <GlassEffect>[
                  GlassVibrancy(),
                  GlassBlur(2),
                ],
                refractionHeight: 10,
                refractionAmount: 20,
                surfaceColor: surface,
                fallbackColor: fallback,
                highlight: GlassHighlight(
                  color: Colors.white.withValues(alpha: rimAlpha),
                ),
                forceHighlight: true,
                child: const SizedBox.expand(),
              ),
              IgnorePointer(
                child: ClipOval(
                  child: GlassGlow(
                    progress: glow,
                    position: _glow,
                  ),
                ),
              ),
              Center(
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: widget.iconColor ?? AppColors.ink,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final press = _press;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _down,
      onTapUp: (_) => _springTo(0),
      onTapCancel: () => _springTo(0),
      onTap: widget.onTap,
      child: press == null
          ? buildButton(0)
          : AnimatedBuilder(
              animation: press,
              builder: (context, _) => buildButton(press.value),
            ),
    );
  }
}

/// 开关：64×28 实色轨道 + 40×24 纯白圆钮。
///
/// v1.23.67 起去掉全部玻璃效果（vibrancy / blur / 折射 / 色散 / 高光 / 内阴影 /
/// 按压缩放），只留「灰轨道 → 绿轨道 + 白色圆钮滑动」这一层最基本的开关语义。
/// 拖动与点击逻辑不变。
class GlassToggle extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const GlassToggle({super.key, required this.value, this.onChanged});

  @override
  State<GlassToggle> createState() => _GlassToggleState();
}

class _GlassToggleState extends State<GlassToggle>
    with SingleTickerProviderStateMixin {
  static const _trackW = 64.0;
  static const _trackH = 28.0;
  static const _knobW = 40.0;
  static const _gap = 2.0;
  static const _travel = _trackW - _knobW - 2 * _gap;
  late final _position = AnimationController(
    vsync: this, value: widget.value ? 1 : 0,
  );
  bool _dragging = false;
  bool _cancelled = false;
  bool get _enabled => widget.onChanged != null;
  double get _direction => Directionality.of(context) == TextDirection.rtl ? -1 : 1;

  void _settle(bool value, [double? velocity]) {
    Ios27Motion.settle(_position, value ? 1 : 0,
      reduced: MediaQuery.disableAnimationsOf(context), velocity: velocity);
  }

  void _commit(bool value, [double? velocity]) {
    _dragging = false;
    _settle(value, velocity);
    if (!_enabled || value == widget.value) return;
    AppHaptics.tick();
    widget.onChanged!(value);
    // A controlled toggle may be rejected by its owner (e.g. permissions).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_dragging && widget.value != value) _settle(widget.value);
    });
  }

  void _cancel() {
    _cancelled = true;
    _dragging = false;
    _settle(widget.value);
  }

  @override
  void didUpdateWidget(covariant GlassToggle old) {
    super.didUpdateWidget(old);
    if (!_enabled || old.value != widget.value) {
      if (!_enabled) return _cancel();
      if (!_dragging) _settle(widget.value);
    }
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final accent = AppColors.isDark
        ? Ios27Colors.switchGreenDark : Ios27Colors.switchGreenLight;
    final track = AppColors.inkSoft.withValues(alpha: AppColors.isDark ? 0.36 : 0.2);
    final media = MediaQuery.of(context);
    void tap() => _commit(!widget.value);
    // Keep the existing 64×28 visual. A 20dp travel cannot use Android's
    // default 18dp horizontal slop. A vertical scroll never commits a tap.
    return Semantics(
      toggled: widget.value, enabled: _enabled, onTap: _enabled ? tap : null,
      child: MediaQuery(
        data: media.copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 3)),
        child: Listener(
          onPointerDown: (_) => _cancelled = false,
          onPointerCancel: (_) => _cancel(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque, excludeFromSemantics: true,
            onTap: _enabled ? tap : null,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: !_enabled ? null : (_) {
              _position.stop();
              _dragging = true;
            },
            onHorizontalDragUpdate: !_enabled ? null : (d) {
              if (_dragging) _position.value += _direction * d.delta.dx / _travel;
            },
            onHorizontalDragCancel: !_enabled ? null : () { if (_dragging) _cancel(); },
            onHorizontalDragEnd: !_enabled ? null : (d) {
              if (_cancelled || !_dragging) return;
              final v = _direction * d.velocity.pixelsPerSecond.dx / _travel;
              _commit(_position.value + v.clamp(-4, 4) * 0.04 >= 0.5, v);
            },
            child: SizedBox(
              width: _trackW, height: _trackH,
              child: AnimatedBuilder(
                animation: _position,
                builder: (context, knob) => Stack(children: [
                  Positioned.fill(child: DecoratedBox(decoration: ShapeDecoration(
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                    color: Color.lerp(track, accent, _position.value),
                  ))),
                  PositionedDirectional(
                    start: _gap + _travel * _position.value,
                    top: _gap, bottom: _gap, width: _knobW, child: knob!,
                  ),
                ]),
                child: DecoratedBox(decoration: ShapeDecoration(
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                  color: Ios27Colors.light['surface'],
                  shadows: Ios27Shadow.forSurface(AppColors.isDark),
                )),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 兼容已有玻璃滑杆接口，手势与设置页共用一份。
class GlassSlider extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final ValueChanged<double>? onChanged;
  final double height;

  const GlassSlider({
    super.key,
    required this.value,
    this.min = 0,
    this.max = 1,
    this.onChanged,
    this.height = 40,
  });

  @override
  State<GlassSlider> createState() => _GlassSliderState();
}

class _GlassSliderState extends State<GlassSlider> {
  @override
  Widget build(BuildContext context) => SizedBox(
    height: widget.height,
    child: SliderTheme(
      data: SliderTheme.of(context).copyWith(trackHeight: 6,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 12)),
      child: SpringSlider(
        min: widget.min, max: widget.max, value: widget.value,
        onChanged: widget.onChanged,
      ),
    ),
  );
}
