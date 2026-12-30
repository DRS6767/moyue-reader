/// AI 助手 · 失败回合自动续跑策略。
///
/// 对齐 dsh-Go 的失败恢复思路：只有「续了可能就好了」的瞬时失败（连接中断、
/// 超时、429/5xx、空响应）才自动在**同一轮原分支**上接着跑；鉴权/参数错误、
/// 上下文超限、用户主动停止都不续，避免对着错误反复烧 token。
///
/// 纯函数、无计时器：等待与调度在 `agent_runner.dart` 里做，方便单测。
library;

class AutoContinue {
  AutoContinue._();

  /// 整轮失败后最多自动续跑几次。
  static const int maxAttempts = 2;

  /// 第 1、2 次续跑前的等待（依次递增，上限不受 Retry-After 控制）。
  static const List<Duration> delays = [
    Duration(seconds: 2),
    Duration(seconds: 5),
  ];

  static bool shouldRetry({
    required bool retryable,
    required bool stopped,
    required int attemptsUsed,
    int maxAttempts = AutoContinue.maxAttempts,
  }) {
    if (!retryable || stopped) return false;
    if (attemptsUsed < 0) return false;
    return attemptsUsed < maxAttempts;
  }

  /// [attempt] 从 1 开始（第几次续跑）。
  static Duration delayFor(int attempt, {List<Duration>? customDelays}) {
    final list = customDelays ?? delays;
    if (list.isEmpty) return Duration.zero;
    final i = (attempt - 1).clamp(0, list.length - 1);
    return list[i];
  }

  /// 等待续跑时给用户看的一句话。
  static String note(int attempt, Duration delay, {required int maxAttempts, String? error}) {
    final secs = delay.inMilliseconds <= 0
        ? 0
        : (delay.inMilliseconds / 1000).ceil();
    final wait = secs > 0 ? '$secs 秒后' : '马上';
    return '连接中断，$wait自动续跑（$attempt/$maxAttempts）…';
  }
}