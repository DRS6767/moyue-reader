/// 进行中请求的「合并等待」（single-flight）。
///
/// 【为什么需要】
/// 同一块音频可能同时被两个任务要：后台 `_fillAhead` 正在合成下一块时，
/// 恰好块播完、前台切换也要这一块。以前前台会「抢占」打断后台的合成、
/// 自己重新排一轮——同一块合成两遍，播放还停在那里等，听感就是
/// **「播几段就卡一下」**。
///
/// 合并之后：后台已经在合成的块，前台直接等它的结果（同一个 Future），
/// 谁也不打断谁；先到的发起合成，后到的免费搭车。
///
/// 【取消语义】
/// 等待方可以随时取消等待（返回 null），但**不影响**真正合成的那一方
/// 继续把活干完——结果会留着给下一个需要它的人。
///
/// 纯 Dart，可离线单测（`test/inflight_coalescer_test.dart`）。
library;

import 'dart:async';

class InflightCoalescer<K, V> {
  final Map<K, Future<V>> _inflight = {};

  /// 当前在飞的 key 数量（测试/诊断用）
  int get activeCount => _inflight.length;

  bool contains(K key) => _inflight.containsKey(key);

  /// 发起 [body] 并把 Future 记在 [key] 下；同 key 的并发调用直接共享它。
  ///
  /// [body] 返回后自动清账（无论成功失败），下一次同 key 调用会重新发起。
  Future<V> run(K key, Future<V> Function() body) {
    final existing = _inflight[key];
    if (existing != null) return existing;
    final future = body();
    _inflight[key] = future;
    // whenComplete 的派生 Future 必须 ignore：否则 body 抛错时会多出
    // 一条无人监听的 error（原 future 的 error 交给调用方处理）。
    future.whenComplete(() {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    }).ignore();
    return future;
  }

  /// 等一次已经在飞的合成：返回它的结果，但 [cancelled] 为真时立刻撒手
  /// （返回 null 的替代值 [ifCancelled]），不拖着调用方。
  ///
  /// [pollMs] 取消轮询粒度，与 synthesizer 的取消粒度（120ms）保持一致。
  Future<V?> join(
    K key, {
    required V? ifCancelled,
    bool Function()? cancelled,
    Duration pollMs = const Duration(milliseconds: 120),
  }) async {
    final future = _inflight[key];
    if (future == null) return ifCancelled;
    if (cancelled == null) return future;
    // 已经取消了就别再等一个轮询周期。
    if (cancelled()) return ifCancelled;
    final stop = Completer<void>();
    late final Timer poll;
    poll = Timer.periodic(pollMs, (_) {
      if (cancelled()) {
        poll.cancel();
        if (!stop.isCompleted) stop.complete();
      }
    });
    try {
      return await Future.any<V?>([
        future,
        stop.future.then<V?>((_) => ifCancelled),
      ]);
    } finally {
      poll.cancel();
    }
  }
}
