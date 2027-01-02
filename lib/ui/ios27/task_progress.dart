import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';

/// One ticket owns the action until cancellation or completion. A stale
/// callback (including finally) cannot unlock a later request.
class TaskGate {
  Object? _current;
  bool get busy => _current != null;
  Object? begin() => busy ? null : _current = Object();
  bool owns(Object ticket) => identical(ticket, _current);
  bool finish(Object ticket) {
    if (!owns(ticket)) return false;
    cancel();
    return true;
  }
  void cancel() => _current = null;
}

/// An estimate only for opaque work. At one budget the slow stage still has
/// ~35% left. No timer can mark a request successful.
double estimatedFraction(Duration elapsed, Duration budget) {
  final seconds = elapsed.inMilliseconds.clamp(0, double.infinity);
  final weight = budget.inMilliseconds.clamp(1, double.infinity) * .55;
  return .04 + .9 * seconds / (weight + seconds);
}

class TaskProgress extends StatefulWidget {
  const TaskProgress({super.key, required this.budget, required this.label,
    this.success = false});
  final Duration budget;
  final String label;
  final bool success;

  @override
  State<TaskProgress> createState() => _TaskProgressState();
}

class _TaskProgressState extends State<TaskProgress> {
  Timer? _timer;
  Duration _elapsed = Duration.zero;
  @override
  void initState() {
    super.initState();
    if (!widget.success) {
      _timer = Timer.periodic(const Duration(milliseconds: 250), (t) {
        setState(() => _elapsed = Duration(milliseconds: 250 * t.tick));
      });
    }
  }

  @override
  void didUpdateWidget(TaskProgress old) {
    super.didUpdateWidget(old);
    if (widget.success) _timer?.cancel();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final slow = _elapsed > widget.budget;
    final status = widget.success ? '已完成' :
        '${widget.label} · ${_elapsed.inSeconds} 秒${slow ? '，仍在处理' : ''}';
    final fraction = widget.success ? 1.0 : estimatedFraction(_elapsed, widget.budget);
    return Semantics(
      label: status,
      value: widget.success ? '100%' : '进度为时间估计',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(status, style: T.caption.copyWith(color: AppColors.inkSoft)),
          const SizedBox(height: Ios27Spacing.unit),
          TweenAnimationBuilder<double>(
            duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero :
                widget.success ? Ios27Motion.fast : const Duration(milliseconds: 240),
            tween: Tween(end: fraction),
            builder: (_, value, _) => LinearProgressIndicator(
              value: value, backgroundColor: AppColors.line, color: AppColors.accent,
            ),
          ),
        ],
      ),
    );
  }
}
