import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/ios27.dart';

/// Material still owns layout, focus, keyboard, semantics and track hit tests.
/// Keep a continuous display position during contact, publish only legal
/// values, then settle the remaining distance to the selected tick.
class SpringSlider extends StatefulWidget {
  const SpringSlider({
    super.key, required this.value, required this.onChanged, this.divisions,
    this.min = 0, this.max = 1, this.activeColor, this.inactiveColor,
    this.semanticFormatterCallback, this.label, this.onChangeEnd,
  });

  final double value, min, max;
  final int? divisions;
  final Color? activeColor, inactiveColor;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final String? label;
  final ValueChanged<double>? onChanged, onChangeEnd;

  @override
  State<SpringSlider> createState() => _SpringSliderState();
}

class _SpringSliderState extends State<SpringSlider>
    with SingleTickerProviderStateMixin {
  late final _fraction = AnimationController(vsync: this, value: _normalize(widget.value));
  VelocityTracker? _tracker;
  bool _tracking = false;
  bool _cancelled = false;
  double? _lastSent;
  double get _span => widget.max - widget.min;
  double _normalize(double v) => _span <= 0 ? 0 : ((v - widget.min) / _span).clamp(0.0, 1.0);
  double _snap(double v) {
    final n = widget.divisions;
    return n == null ? v : widget.min + _span * (_normalize(v) * n).round() / n;
  }

  @override
  void didUpdateWidget(SpringSlider old) {
    super.didUpdateWidget(old);
    if (widget.onChanged == null || widget.max != old.max || widget.min != old.min) {
      _tracking = false;
      _fraction.value = _normalize(widget.value);
    } else if (!_tracking && widget.value != old.value &&
        (!_fraction.isAnimating || widget.value != _lastSent)) {
      _fraction.value = _normalize(widget.value);
    }
  }

  void _change(double v) {
    if (_cancelled) return;
    _fraction.value = _normalize(v);
    final next = _snap(v);
    if (_lastSent != next) {
      _lastSent = next;
      widget.onChanged?.call(next);
    }
  }

  void _end(double v) {
    _tracking = false;
    final target = _cancelled ? widget.value : _snap(v);
    final width = context.size?.width ?? 0;
    final direction = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    final vx = _tracker?.getVelocity().pixelsPerSecond.dx ?? 0;
    Ios27Motion.settle(_fraction, _normalize(target),
      velocity: width > 0 ? direction * vx / width : 0,
      reduced: MediaQuery.disableAnimationsOf(context));
    if (!_cancelled) widget.onChangeEnd?.call(target);
    _tracker = null;
  }

  @override
  void dispose() {
    _fraction.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) {
      _cancelled = false;
      _tracker = VelocityTracker.withKind(e.kind)..addPosition(e.timeStamp, e.position);
    },
    onPointerMove: (e) => _tracker?.addPosition(e.timeStamp, e.position),
    onPointerCancel: (_) {
      _cancelled = true;
      _tracking = false;
      _fraction.value = _normalize(widget.value);
    },
    child: AnimatedBuilder(
      animation: _fraction,
      builder: (context, _) => Slider(
        min: widget.min, max: widget.max,
        value: (widget.min + _fraction.value * _span).clamp(widget.min, widget.max),
        activeColor: widget.activeColor, inactiveColor: widget.inactiveColor,
        semanticFormatterCallback: widget.semanticFormatterCallback,
        divisions: _tracking || _fraction.isAnimating ? null : widget.divisions,
        label: widget.label,
        onChangeStart: (_) {
          _tracking = true;
          _lastSent = null;
          _fraction.stop();
          setState(() {});
        },
        onChanged: widget.onChanged == null ? null : _change,
        onChangeEnd: (v) { _end(v); setState(() {}); },
      ),
    ),
  );
}
