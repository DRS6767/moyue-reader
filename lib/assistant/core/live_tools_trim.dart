/// 执行时间线 · 工具卡「收尾」规则（v1.26.82）。
///
/// 对话页底部会画一层**实时工具卡**（`AgentRunner.tools`），用于展示「正在
/// 跑的那一步」。它必须在对的时机退场，否则时间线会自我复制：
///
///   · `toolResult` 之后 agent 立刻把 tool 消息落盘 → 历史里已经有一张完成态
///     的卡；实时层再留着，用户就同时看到两张一样的卡；
///   · 留到下一段正文开始吐字才清，卡片会排到新正文**下面** —— 顺序反了。
///
/// 所以规则是：**换阶段（新一轮正文开始 / 下一个工具开始）时，丢掉所有已经
/// 有结果的卡**；还没有结果的必须留着，那是「正在执行」的那一步。
library;

/// 一条实时工具卡在清理判定里需要的最小信息。
class ToolSettled {
  /// 是否已经有结果（`toolResult` 已到）。
  final bool hasResult;

  const ToolSettled({required this.hasResult});
}

/// 该保留哪些卡。返回**保留**的下标，顺序不变。
///
/// 纯函数：输入是「每张卡有没有结果」，输出是「哪些还要继续画」。没有结果
/// 的一律保留 —— 把正在跑的那一步藏起来，用户会以为任务卡死了。
List<int> keepLiveTools(List<bool> hasResult) {
  final keep = <int>[];
  for (var i = 0; i < hasResult.length; i++) {
    if (!hasResult[i]) keep.add(i);
  }
  return keep;
}

/// 该保留哪些卡：**已经写进会话的不画**。
///
/// 【v1.26.85】上一版按「换阶段」清卡（[keepLiveTools]），漏掉的是**交棒那一
/// 瞬间**：`toolResult` 事件先到、`appendToBranch` 后到，两次 notify 之间历史
/// 里已经有这张卡了，实时层却还留着它 —— 同一次搜索在时间线上出现两遍，一直
/// 挂到模型吐出第一个字为止（免费源上常常是一两秒，慢的时候十秒）。
///
/// 判据换成「这个 callId 落盘了没有」就不依赖时序：落盘即交棒，历史卡原地
/// 接手，位置和长相都不变（两张卡画的是同一个 widget）。
///
/// [callIds] 为 null 的卡（旧存档 / 异常）一律保留：没有身份就无从判断是否
/// 已落盘，宁可多画一张，也不能把「正在执行」的那一步藏掉。
List<int> keepUnsettledLiveTools(
  List<String?> callIds,
  Set<String> persistedIds,
) {
  final keep = <int>[];
  for (var i = 0; i < callIds.length; i++) {
    final id = callIds[i];
    if (id == null || id.isEmpty || !persistedIds.contains(id)) keep.add(i);
  }
  return keep;
}
