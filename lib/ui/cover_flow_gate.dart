/// 封面出图闸门：**严格按顺序、一次一张**（v1.34.5）。
///
/// 用户口径：
/// 「按顺序加载 123 / 456 / 789，不要直接一片出来」
/// 「滑动流畅性第一，加载速度第二，所有页面的封面加载都是」。
///
/// 机制：
/// 1. 每个 [Cover] 在 initState 领票（order = 视觉位置，缺省按 build 顺序），
///    并 [request] 表示「可以开始」。滚动中不派发；
/// 2. 闸门按 (order, 领票序) 只放行队首一张：完成它的 [CoverTicket.turn]，
///    该 [Cover] 才被允许去读盘 / 联网 / setState / 解码；
/// 3. 首选帧落地（或失败）后 [release] 放行下一张。
///
/// 与旧版区别：不再「先并发取字节、谁先就绪谁超车」。队首没就绪就等它，
/// 不设 overdue 超车，也不在出图中途按定时器强行放行 —— 网络层有超时，
/// 失败的封面会自己 release，顺序不会被后来的图插队。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cover_paint_memo.dart';

class CoverTicket {
  CoverTicket(this.order, this.seq);

  /// 视觉顺序（列表下标，越小越靠前）。
  final int order;

  /// 领票序（同 order 时的兜底次序）。
  final int seq;

  /// 已经请求开始（允许加载）。
  bool ready = false;

  /// 已作废（出过图 / 放弃 / 被回收）。
  bool done = false;

  /// 「轮到你加载并出图了」。
  final Completer<void> turn = Completer<void>();

  bool get granted => turn.isCompleted;

  int get sortKey => (order + 1000000) * 100000 + seq;

  @override
  String toString() => 'CoverTicket(order:$order seq:$seq)';
}

class CoverFlowGate {
  CoverFlowGate._();

  /// 滚动中：true 时一张都不放行。
  static final ValueNotifier<bool> scrolling = ValueNotifier<bool>(false);

  static bool get shouldFetch => !scrolling.value;

  static void setScrolling(bool value) {
    if (scrolling.value == value) return;
    scrolling.value = value;
    if (!value) _pump();
  }

  /// 同时加载并出图的张数：恒为 1。
  static const int maxActive = 1;

  static final List<CoverTicket> _queue = <CoverTicket>[];
  static CoverTicket? _active;
  static int _seq = 0;

  static int get active => _active == null ? 0 : 1;

  static int get queued => _queue.length;

  static int get headId => _queue.isEmpty ? -1 : _queue.first.order;

  static CoverTicket join({int order = 0}) {
    final t = CoverTicket(order, _seq++);
    _queue.add(t);
    return t;
  }

  /// 请求开始：队首在非滚动状态下立即获得放行。
  static void request(CoverTicket? t) {
    if (t == null || t.done || t.ready) return;
    t.ready = true;
    _pump();
  }

  static Future<void> turn(CoverTicket? t) {
    if (t == null) return Future<void>.value();
    return t.turn.future;
  }

  static void release(CoverTicket? t) {
    if (t == null || t.done) return;
    t.done = true;
    _queue.remove(t);
    if (identical(_active, t)) _active = null;
    if (!t.turn.isCompleted) t.turn.complete();
    _pump();
  }

  static void abandon(CoverTicket? t) => release(t);

  static void _pump() {
    if (scrolling.value) return;
    while (_active == null) {
      _queue.removeWhere((t) => t.done);
      if (_queue.isEmpty) return;
      CoverTicket? head;
      for (final t in _queue) {
        if (head == null || t.sortKey < head.sortKey) head = t;
      }
      if (head == null) return;
      if (!head.ready) return;
      _queue.remove(head);
      _active = head;
      if (!head.turn.isCompleted) head.turn.complete();
      return;
    }
  }

  static void reset() {
    scrolling.value = false;
    _active = null;
    for (final t in _queue) {
      if (!t.turn.isCompleted) t.turn.complete();
      t.done = true;
    }
    _queue.clear();
    _seq = 0;
    CoverPaintMemo.clear();
  }
}
