/// 段级播放的预取调度（纯函数，可离线单测）。
///
/// 【为什么需要】
/// v1.22.2 的预取是「3 句窗口 + 一次一句串行」：对话文的短句只有 1 秒音频，
/// 3 句窗口 ≈ 3 秒缓冲，网络稍有抖动就见底，播放只能停下来现场合成——
/// 听感就是「播几句就停 3~4 秒」。
///
/// v1.22.4 起一个「段」是 100~180 字的多句合并（15~50 秒音频），
/// 窗口按段计，缓冲量比旧版高一个数量级：
///   1. **优先窗口**：当前段之后 [lookAhead] 段先补（最近要播的先合成）；
///   2. **向后预热**：窗口齐了再往后补 [warmLimit] 段，不一口气把整章
///      几百条请求打出去（在线音源会限流），随播放推进不断续上；
///   3. **失败只跳过**：本轮试过（[isTried]）的不再挑，绝不整条链退出——
///      下一轮预取（每推进一段都会触发）会重新尝试失败的段。
library;

/// 选下一个要预取的语段下标；没有可补的返回 null。
///
/// 多个 worker 并发调用时，调用方拿到下标后必须立刻把它标进自己的
/// [isTried]（认领）再开始合成——本函数不做认领，纯查表。
int? nextPrefetchTarget({
  required int count,
  required int current,
  required int lookAhead,
  required bool Function(int index) isReady,
  required bool Function(int index) isTried,
  int warmLimit = 48,
}) {
  if (count <= 0) return null;
  // 优先窗口：current+1 ..< current+1+lookAhead
  final windowEnd = (current + 1 + lookAhead).clamp(0, count);
  for (var i = current + 1; i < windowEnd; i++) {
    if (!isReady(i) && !isTried(i)) return i;
  }
  // 窗口齐了：再向后预热有限的一段，避免整章连打
  final warmEnd = (windowEnd + warmLimit).clamp(windowEnd, count);
  for (var i = windowEnd; i < warmEnd; i++) {
    if (!isReady(i) && !isTried(i)) return i;
  }
  return null;
}
