/// AI 助手 · 模型列表的排序与批量上限（纯函数，可单测）
///
/// 面板本身要联网 + 弹层，不好测；但它**怎么排序**、**最多能加几个**、
/// **多出来的档案叫什么名字** 都是纯逻辑，写错了用户会直接看到（付费模型排
/// 在最前面、配置列表被几百份档案刷爆、名字撑满整行）。抽出来单独钉住。
library;

/// 一次最多新增几份档案。
///
/// Kilo 挂着 461 个模型，其中绝大多数匿名调不动；要是能「全选」，配置列表
/// 会瞬间变成一片无法辨认的名字，用户只能一份份删。
const int kMaxModelBatch = 20;

/// 这个模型是不是「免费档」。
///
/// 两个来源（见 `docs/免费源.md`）：Kilo 的匿名自动路由 `kilo-auto/*`，
/// 以及 OpenRouter 系统一的 `:free` 后缀。付费档在免费 key 下点了也是 401/402，
/// 排在后面能省掉一大段滚动。
bool isFreeTierModel(String model) {
  final l = model.toLowerCase();
  return l.startsWith('kilo-auto/') || l.endsWith(':free');
}

/// 面板里的展示顺序：免费档在前，其余保持传入顺序（`parseModels` 已按字母排）。
///
/// 去重也在这里做：不同网关会把同一个模型列两遍（`gpt-4o` 与 `openai/gpt-4o`），
/// 列表里出现两行一模一样的名字只会让用户以为界面坏了。
List<String> orderModelsForPick(Iterable<String> models) {
  final seen = <String>{};
  final free = <String>[];
  final rest = <String>[];
  for (final raw in models) {
    final m = raw.trim();
    if (m.isEmpty || !seen.add(m)) continue;
    (isFreeTierModel(m) ? free : rest).add(m);
  }
  return [...free, ...rest];
}

/// 批量新增档案时用的名字：「渠道名 · 模型名」。
///
/// 模型名可能很长（`inclusionai/ling-3.2-flash:free`），整个塞进去会把渠道名
/// 挤成省略号 —— 而用户认的是渠道。超长就截断到 32 个字符。
String modelProfileName(String stem, String model) {
  final m = model.length > 32 ? '${model.substring(0, 32)}…' : model;
  final s = stem.trim();
  return s.isEmpty ? m : '$s · $m';
}
