/// 文献检索的**界面判据**。纯函数，没有 widget、没有网络，可以直接单测。
///
/// 为什么单独拎出来：这里三条规则都源自用户报过的具体现象，
/// 埋在 `build` 里既说不清也测不到。
///
/// 1. **慢源不许拖住快源**（「搜索全部一直在转圈，被其他慢的源影响了」）：
///    只要有一家已经落地，就不能再整屏转圈 —— 哪怕它返回 0 条。
/// 2. **空结果不等于没回音**：一个源正常返回 0 条时界面两边都没痕迹，
///    所以「还在等谁」必须由调用方按源 id 显式划过，不能从结果反推。
/// 3. **报错要看得见但不挡路**：错的那行附在列表尾部，不能顶掉别人的结果。
library;

import 'lit_models.dart';

/// 该不该整屏转圈。
///
/// 只有「一条结果都没有、且**一家都还没回话**」时才转 —— 那时屏幕上是真的
/// 什么都没有，不转圈用户会以为卡死。一旦有人落地（哪怕 0 条），
/// 就切成列表 / 提示文案，让用户看到进展。
bool shouldSpin({
  required bool busy,
  required int hitCount,
  required int pendingCount,
  required int totalSources,
}) {
  if (!busy) return false;
  if (hitCount > 0) return false;
  return pendingCount >= totalSources;
}

/// 列表本身不可用时的提示。`pendingLines` 空 = 全部源都已回音。
String emptyHint({
  required String keyword,
  required List<String> pending,
  required List<String> errors,
}) {
  if (keyword.isEmpty) {
    if (errors.isNotEmpty) return errors.join('\n');
    return '古登堡（公版书 7 万种）/ Libgen（书刊）/ 标准电子书（精校）/ '
        'arXiv（预印本）/ Crossref（论文元数据）/ Unpaywall（合法开放获取全文）/ '
        "Sci-Hub（按 DOI 取 PDF）。\n"
        '搜 DOI（10.xxxx/xxxx）会先查 Unpaywall 的合法 OA 全文，'
        '没有才退 Sci-Hub。';
  }
  if (pending.isEmpty) {
    return errors.isEmpty ? '换个关键词，或换一个源试试。' : errors.join('\n');
  }
  return '${pending.join(' / ')} 还在检索，已到的结果会立刻显示。';
}

/// 列表尾部要追加的行：先「还在等谁」，再各家错因。空 = 不追加。
List<String> tailLines({
  required List<String> pending,
  required List<String> errors,
}) {
  return <String>[
    if (pending.isNotEmpty) '⏳ 还在等：${pending.join(' / ')}',
    ...errors,
  ];
}

/// 结果里各源各占几条。给「再从某个源筛」的入口用，也方便测试断言合并顺序。
Map<String, int> countBySource(List<LitHit> hits) {
  final out = <String, int>{};
  for (final h in hits) {
    out[h.source] = (out[h.source] ?? 0) + 1;
  }
  return out;
}
