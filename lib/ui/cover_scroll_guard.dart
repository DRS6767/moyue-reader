/// 全局滚动暂停封面加载：任何页面滚动期间闸门不放行新封面，停稳 80ms 后续上。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'cover_flow_gate.dart';

class CoverScrollGuard extends StatefulWidget {
  final Widget child;
  const CoverScrollGuard({super.key, required this.child});

  @override
  State<CoverScrollGuard> createState() => _CoverScrollGuardState();
}

class _CoverScrollGuardState extends State<CoverScrollGuard> {
  Timer? _idle;
  final Stopwatch _watch = Stopwatch()..start();
  int _lastScrollMs = 0;
  static const int _idleMs = 80;

  bool _onNotification(ScrollNotification n) {
    if (n is ScrollStartNotification ||
        n is ScrollUpdateNotification ||
        n is OverscrollNotification ||
        n is ScrollEndNotification) {
      CoverFlowGate.setScrolling(true);
      _lastScrollMs = _watch.elapsedMilliseconds;
      // 旧实现每次滚动通知都 cancel + 新建 Timer：120Hz 拖动下每秒
      // 上百次定时器分配，全压在滚动回调这一帧里。现在改成一个
      // 定时器链：只在空闲后再补一次检查，滚动过程中不重建。
      _arm(_idleMs);
    }
    return false;
  }

  void _arm(int delayMs) {
    if (_idle != null) return;
    _idle = Timer(Duration(milliseconds: delayMs), _checkIdle);
  }

  void _checkIdle() {
    _idle = null;
    final remain = _idleMs - (_watch.elapsedMilliseconds - _lastScrollMs);
    if (remain > 0) {
      _arm(remain);
      return;
    }
    CoverFlowGate.setScrolling(false);
  }

  @override
  void dispose() {
    _idle?.cancel();
    _watch.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onNotification,
        child: widget.child,
      );
}
