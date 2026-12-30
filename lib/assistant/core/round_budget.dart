/// AI 助手 · 轮次预算（纯逻辑，可单测）
///
/// 【要解决的问题】扒一本几百章的书，AI 要来回调几十上百次工具（看目录 →
/// 试抓 3 章 → 全量抓 → 补缺章 → 校对）。旧的实现是「一个固定的轮次上限」，
/// 不管是普通闲聊还是扒整本书都用同一个数：普通档 6 次，命中「长任务工具」
/// 抬到 40 次。结果就是**扒书扒到一半被剪断**，弹「轮次用尽，点重试继续」，
/// 用户得手动点几十次。
///
/// 【怎么改】把「还剩几次」换成分级的 [RoundBudget]：
///   · 普通对话 → 6 次；
///   · 命中一次扒书 / 网页工具 → 抬到 40 次；
///   · 本轮累计命中 ≥ [deepTaskThreshold] 次 → 进入「深度扒书档」，
///     轮次**完全不设上限**（[deep] 为 true）。
///
/// 无上限并不等于会无限打转：真正的兜底换成两个**时间 / 空转**判据 ——
///
///   · **无进展超过 [maxElapsed]（45 分钟）** → 停一下，提示用户点继续。
///     这里按「最后一次成功结果」算，不是从开始跑就一直倒计时：只要还在
///     一章一章拿到新内容，扒几个小时都不会被硬停；真正卡住 45 分钟没新
///     结果，才停车（避免需要用户一直手动发「继续」）；
///   · 连续 [maxStuckStreak]（8）次工具调用都没有产生**新的成功结果**
///     （全失败 / 全是「本轮缓存命中」）→ 停一下，提示模型换思路。
///
/// 这两个判据比「调了几次工具」有用得多：正常的扒书就算调一百次工具，也总在
/// 不断拿到新章节（有新成功结果、且不会连挂 8 次），永远不会被误伤；而真正
/// 卡在一个死网页上死磕的情况，8 次就会被逮住。
///
/// 纯逻辑、不碰网络 / Flutter，方便在 `test/round_budget_test.dart` 里覆盖。
library;

/// 一次工具调用对「空转判据」的贡献。
enum ToolOutcome {
  /// 拿到了**新的**成功结果（抓到了新页面 / 新章节 / 新数据）。
  success,

  /// 失败，或只是「本轮缓存命中」—— 没带来任何新东西。
  noNew,
}

class RoundBudget {
  /// 普通对话一轮最多几次工具往返。
  final int normalRoundLimit;

  /// 命中长任务工具后抬到的上限。
  final int longTaskRoundLimit;

  /// 累计命中长任务工具达到这个次数 → 进入无上限的深度扒书档。
  final int deepTaskThreshold;

  /// 深度扒书档的无进展时间上限（超过就停一下，防真死循环）。
  final Duration maxElapsed;

  /// 连续多少次「没有新成功结果」就判定空转。
  final int maxStuckStreak;

  /// 已经跑了几轮（每次模型往返算一轮）。
  int _rounds = 0;

  /// 本轮累计命中长任务工具的次数（按**单个工具调用**计，不是按轮）。
  int _longTaskHits = 0;

  /// 连续多少次没有新成功结果。
  int _stuckStreak = 0;

  /// 本轮累计成功的工具调用数（只用于判断「有没有在往前走」，不进判据本身）。
  int _successCount = 0;

  /// 最后一次拿到新成功结果时的耗时；无进展超时从这里起算。
  Duration _lastProgressAt = Duration.zero;

  /// 总耗时（由调用方驱动；测试可用 [debugElapse] 直接推进）。
  final Stopwatch _watch = Stopwatch();
  Duration _elapsedOffset = Duration.zero;

  /// 已经触发过停车，避免退出循环后又重复判一次。
  String? _pauseReason;

  RoundBudget({
    this.normalRoundLimit = 6,
    this.longTaskRoundLimit = 40,
    this.deepTaskThreshold = 3,
    this.maxElapsed = const Duration(minutes: 45),
    this.maxStuckStreak = 8,
  });

  /// 是否已进入「深度扒书档」（无轮次上限）。
  bool get deep => _longTaskHits >= deepTaskThreshold;

  /// 当前生效的轮次上限。null = 不设限。
  int? get roundLimit {
    if (deep) return null;
    if (_longTaskHits > 0) return longTaskRoundLimit;
    return normalRoundLimit;
  }

  int get rounds => _rounds;
  int get longTaskHits => _longTaskHits;
  int get stuckStreak => _stuckStreak;
  int get successCount => _successCount;

  /// 已耗时（真实 + 测试偏移）。
  Duration get elapsed => _watch.elapsed + _elapsedOffset;

  /// 开始计时（每轮任务开始时调一次）。可重复调用，已启动时无副作用。
  void startClock() {
    if (!_watch.isRunning) _watch.start();
  }

  /// 记一轮（每次「模型往返 → 可能调工具」算一轮）。
  void onRound() {
    _rounds++;
  }

  /// 记一次工具调用。
  ///
  /// [isLongTask] 为 true 表示这次调的是扒书 / 网页类工具；累计够
  /// [deepTaskThreshold] 次就进入无上限档。
  void onTool({required bool isLongTask, required ToolOutcome outcome}) {
    if (isLongTask) _longTaskHits++;
    switch (outcome) {
      case ToolOutcome.success:
        _successCount++;
        _stuckStreak = 0;
        _lastProgressAt = elapsed;
      case ToolOutcome.noNew:
        _stuckStreak++;
    }
  }

  /// 这一轮还该不该继续。true = 停车（不再发起下一轮）。
  ///
  /// 三种停车来源任一成立：
  ///   · 轮次到顶（普通 6 / 长任务 40；无限档 [roundLimit] 为 null 时此项恒不成立）；
  ///   · 空转（连续多次没新结果）；
  ///   · 超时（跑满 [maxElapsed]）。
  bool get exhausted {
    final lim = roundLimit;
    if (lim != null && _rounds >= lim) return true;
    return pauseReason != null;
  }

  /// 停车原因（null = 还在正常跑）。
  ///
  /// 只管「空转 / 超时」两种**需要额外说明**的原因；单纯「轮次到顶」不在这里
  /// 编文案（由 `agent.dart` 的 `_pauseTextFor` 按档位生成）。
  ///
  /// 优先级：空转 > 超时（空转说明「卡住了」，比「跑太久」更贴近根因）。
  String? get pauseReason {
    if (_pauseReason != null) return _pauseReason;
    // 空转：连续多次没拿到新结果 → 别在原地打转。
    if (_stuckStreak >= maxStuckStreak) {
      _pauseReason =
          '连续 $maxStuckStreak 次工具调用都没有新结果（空转），我可能卡住了。'
          '点「继续」我换个思路再试，或者你告诉我换个地址。';
      return _pauseReason;
    }
    /// 超时：超过 [maxElapsed] 没有任何新的成功结果 → 先停一下。
    // 只要还在持续拿到章节/页面（_lastProgressAt 不断刷新），扒多久都
    // 不会因墙钟到点被硬停，不需要用户手动发「继续」。
    if (elapsed - _lastProgressAt >= maxElapsed) {
      final m = maxElapsed.inMinutes;
      _pauseReason =
          '已经 $m 分钟没有新进展了，先停一下免得一直占着额度。'
          '点「继续」我接着往下扒，已经抓到的都在。';
      return _pauseReason;
    }
    return null;
  }

  /// 测试用：把时钟直接推进到指定耗时（不必真的等 45 分钟）。
  void debugElapse(Duration d) {
    _elapsedOffset = d;
  }
}
