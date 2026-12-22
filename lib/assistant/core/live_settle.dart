/// 流式实时态与「已落盘的历史消息」之间的去重判定。
///
/// 为什么需要它：`AssistantAgent` 的时序是
/// ① 模型把这一轮的字吐完 → ② `appendToBranch(assistantMsg)` → ③ 发下一个
/// 事件（`toolStart` 或 `done`）。而 `appendToBranch` 里是**先** `notifyListeners`
/// 再 `await _persist()`（写盘）—— 写盘那几十毫秒里，页面上同时存在：
///
///   · 刚渲染出来的历史气泡（第 ② 步已经进了 `turns`）
///   · 还没清掉的底部流式气泡（第 ③ 步才会清）
///
/// 结果是同一段话在时间线里出现两遍，中间夹着一条「正在思考」的转圈。用户
/// 滚动时看到的是一条自我复制的对话。这里用「已落盘的最后一条 assistant 正文
/// 是否等于当前的流式正文」把那一帧挡掉。
library;

/// [liveText] 是否已经被写进会话（即 [lastAssistant] 就是它）。
///
/// 只在**完全相等**时判真：流式过程中正文是一直在增长的，任何一次真的还在
/// 吐字都不可能和已落盘的那条相等，所以不会误杀正常流式显示。
///
/// 空串一律判假 —— 「没有内容」谈不上「已经落盘」，把转圈隐藏掉反而更糟。
bool liveTextSettled({required String liveText, String? lastAssistant}) {
  final live = liveText.trim();
  if (live.isEmpty) return false;
  final last = (lastAssistant ?? '').trim();
  if (last.isEmpty) return false;
  return last == live;
}

/// 思考摘要版本的同一条判定（正文还没开始时，界面上显示的是思考块）。
///
/// 与 [liveTextSettled] 分开是因为两者的「已落盘」判据可以不同：正文落盘时
/// 思考通常也一起落盘了，但只吐了思考、正文还没来的那一轮，正文是空的，
/// 不能拿空正文去比。
bool liveReasoningSettled({
  required String liveReasoning,
  required String liveText,
  String? lastAssistant,
  String? lastReasoning,
}) {
  // 正文都没落盘，思考块当然还是实时的；交给正文那条判定处理。
  if (liveText.trim().isNotEmpty) return false;
  final live = liveReasoning.trim();
  if (live.isEmpty) return false;
  final last = (lastReasoning ?? '').trim();
  if (last.isEmpty) return false;
  return last == live;
}
