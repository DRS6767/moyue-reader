/// 双指捏合缩放查看细节；默认松手回弹，也可保留当前缩放等待用户手动还原。
///
/// 关键设计：**只用 [Listener] 收原始指针事件，不注册任何手势识别器**。
/// GestureDetector/InteractiveViewer 的 scale recognizer 要进手势竞技场，
/// 会跟 PageView 的水平拖动、ListView 的纵向拖动抢手势（旧版每页包
/// InteractiveViewer 导致滑不出上一页，就是这个坑）。Listener 不进竞技场：
/// 只有第二根手指落下、[Map.length] >= 2 时才接管画面做 Transform 缩放；
/// 单指滑动、单击、双击事件原样穿透给底下的翻页/滚动/双击逻辑。
/// 第二根手指落下时通过 [onPinchChanged] 同步锁住滚动偏移，松手恢复。
library;

import 'dart:async';

import 'package:flutter/material.dart';

/// 两指落下到下一帧切换 NeverScrollableScrollPhysics 之间仍可能收到拖动。
/// 直接拦下这段位移，避免在指针回调里调用只允许在布局期使用的 setCanDrag。
class PinchScrollPhysics extends ScrollPhysics {
  const PinchScrollPhysics(this.isPinching, {super.parent});

  final ValueGetter<bool> isPinching;

  @override
  PinchScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      PinchScrollPhysics(isPinching, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      isPinching() ? 0 : super.applyPhysicsToUserOffset(position, offset);
}

class PinchPeek extends StatefulWidget {
  const PinchPeek({
    super.key,
    required this.child,
    this.onPinchChanged,
    this.transformKey = const ValueKey('pinch-peek-transform'),
    this.autoResetOnRelease = true,
  });

  final Widget child;
  final ValueChanged<bool>? onPinchChanged;
  final Key transformKey;

  /// 为 true 时松手自动回弹到 1×；PDF 等需要持久缩放的场景可设为 false。
  final bool autoResetOnRelease;

  @override
  State<PinchPeek> createState() => _PinchPeekState();
}

class _PinchPeekState extends State<PinchPeek>
    with SingleTickerProviderStateMixin {
  static const double _maxScale = 4.0;
  static const Duration _springBackDuration = Duration(milliseconds: 180);

  final Map<int, Offset> _pointers = <int, Offset>{};
  late final AnimationController _anim =
      AnimationController(vsync: this, duration: _springBackDuration)
        ..addListener(_onAnimTick)
        ..addStatusListener(_onAnimStatus);

  bool _pinching = false;

  /// 当前施加在画面上的变换：p' = scale * p + (tx, ty)。
  double _scale = 1;
  double _tx = 0;
  double _ty = 0;

  /// 本次捏合基准（第二根手指落下 / 指针组合变化时重置，保证不跳变）。
  double _baseScale = 1;
  double _baseTx = 0;
  double _baseTy = 0;
  double _baseDist = 1;
  Offset _baseFocal = Offset.zero;

  /// 回弹动画起点。
  double _fromScale = 1;
  double _fromTx = 0;
  double _fromTy = 0;

  @override
  void dispose() {
    _anim.dispose();
    if (_pinching) {
      final cb = widget.onPinchChanged;
      if (cb != null) {
        // 捏合中途被销毁（例如切入缩放态/翻页重建）：下一帧再通知解锁，
        // 不能在 dispose 期间直接 setState 父级。
        scheduleMicrotask(() => cb(false));
      }
    }
    super.dispose();
  }

  RenderBox? _box() {
    final ro = context.findRenderObject();
    return ro is RenderBox && ro.hasSize ? ro : null;
  }

  Offset _toLocal(Offset global) => _box()?.globalToLocal(global) ?? global;

  List<Offset> _two() {
    final it = _pointers.values.iterator;
    it.moveNext();
    final a = it.current;
    it.moveNext();
    return [a, it.current];
  }

  Offset _focal() {
    final p = _two();
    return (p[0] + p[1]) / 2;
  }

  double _dist() {
    final p = _two();
    return (p[0] - p[1]).distance;
  }

  void _reanchor() {
    _baseScale = _scale;
    _baseTx = _tx;
    _baseTy = _ty;
    _baseFocal = _focal();
    _baseDist = _dist() < 1 ? 1 : _dist();
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = _toLocal(e.position);
    if (_pointers.length < 2) return;
    _anim.stop();
    if (!_pinching) {
      _pinching = true;
      widget.onPinchChanged?.call(true);
    }
    // 第三根手指落下 / 回弹途中重新捏合：按当前画面重新取基准，不跳变。
    _reanchor();
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = _toLocal(e.position);
    if (!_pinching || _pointers.length < 2) return;
    final dist = _dist();
    final focal = _focal();
    var s = _baseScale * (dist / _baseDist);
    if (s <= 1.0001) {
      s = 1;
    } else if (s > _maxScale) {
      s = _maxScale;
    }
    double tx;
    double ty;
    if (s <= 1) {
      tx = 0;
      ty = 0;
    } else {
      // 基准焦点下的内容点跟着当前两指中点走（同时支持双指拖动平移）。
      final k = s / _baseScale;
      tx = focal.dx - k * (_baseFocal.dx - _baseTx);
      ty = focal.dy - k * (_baseFocal.dy - _baseTy);
      final box = _box();
      if (box != null) {
        // 边界夹住：放大后的画面不能露出视口外的空白。
        final minTx = -(s - 1) * box.size.width;
        final minTy = -(s - 1) * box.size.height;
        tx = tx.clamp(minTx, 0.0).toDouble();
        ty = ty.clamp(minTy, 0.0).toDouble();
      }
    }
    if (s == _scale && tx == _tx && ty == _ty) return;
    setState(() {
      _scale = s;
      _tx = tx;
      _ty = ty;
    });
  }

  void _onPointerEnd(PointerEvent e) {
    if (_pointers.remove(e.pointer) == null) return;
    if (_pointers.length >= 2) {
      // 三指变两指：以剩下的两指重新取基准，保持当前缩放不跳。
      _reanchor();
      return;
    }
    // 捏合后先抬起一根手指时不立即解锁：剩下那根手指继续落在屏幕上，
    // 若此时恢复翻页/滚屏，会被误判为一次拖动。等所有手指都离开再收尾。
    if (!_pinching || _pointers.isNotEmpty) return;
    _pinching = false;
    widget.onPinchChanged?.call(false);
    if (widget.autoResetOnRelease) _springBack();
  }

  /// 松手回弹：180ms easeOutCubic 从当前比例/位置还原到 1× / 原点。
  void _springBack() {
    if (_scale <= 1.0001 && _tx.abs() < 0.01 && _ty.abs() < 0.01) {
      if (_scale != 1 || _tx != 0 || _ty != 0) {
        setState(() {
          _scale = 1;
          _tx = 0;
          _ty = 0;
        });
      }
      return;
    }
    _fromScale = _scale;
    _fromTx = _tx;
    _fromTy = _ty;
    _anim.forward(from: 0);
  }

  void _onAnimTick() {
    final t = Curves.easeOutCubic.transform(_anim.value);
    setState(() {
      _scale = _fromScale + (1 - _fromScale) * t;
      _tx = _fromTx + (0 - _fromTx) * t;
      _ty = _fromTy + (0 - _fromTy) * t;
    });
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() {
        _scale = 1;
        _tx = 0;
        _ty = 0;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Matrix4 m;
    if (_scale == 1 && _tx == 0 && _ty == 0) {
      m = Matrix4.identity();
    } else {
      m = Matrix4.identity()
        ..setEntry(0, 0, _scale)
        ..setEntry(1, 1, _scale)
        ..setEntry(0, 3, _tx)
        ..setEntry(1, 3, _ty);
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: ClipRect(
        child: Transform(
          key: widget.transformKey,
          transform: m,
          child: widget.child,
        ),
      ),
    );
  }
}
