/// 书籍「类型」字段的清洗。
///
/// 【为什么需要】用户实测 `reading_stats.byKind` 里出现
/// 「我人类的身份 · 被恶灵老婆曝光了 · 我人类的身份 · 被恶灵老婆曝光了漫画」
/// 「穿越漫画 · 赵玖 · 穿越南宋 · 岳飞」这类条目 —— 源站把「书名 · 作者 ·
/// 简介」整条塞进了 kind 字段，统计里二十多个「类型」全是脏数据。
///
/// 这里只做**统计口径**的清洗，不改书本身的字段（那属于数据层，动了会让
/// 详情页显示也跟着变）。判据是「短的、像标签的那个词」：
///   · 只取第一个分隔符之前的部分（源站惯用 `主类型 · 细节 · 细节`）；
///   · 超过 8 字、或含书名 / 作者、或含冒号书名号 → 不像分类，归「未分类」。
library;

/// 分类名之间的分隔符。
final RegExp _sep = RegExp(r'[·・|/\\、,，;；]+');

const String kUnknownKind = '未分类';
const String kOtherKind = '其他';

/// 把源站那一坨 kind 收成一个分类标签。
String normalizeKind(String raw, {String title = '', String author = ''}) {
  var s = raw.trim();
  if (s.isEmpty) return kUnknownKind;
  // 第一个分隔符之前就是主类型
  final first = s.split(_sep).first.trim();
  if (first.isNotEmpty) s = first;
  s = s.replaceAll(RegExp(r'^[《「【\[]|[》」】\]]$'), '').trim();
  if (s.isEmpty) return kUnknownKind;
  // 「我人类的身份 · 被恶灵老婆曝光了 · 我人类的身份 · 了漫画」
  // 这种是把「书名 · 副标题」整条塞进来：同一个**完整分段**在后面又出现一次。
  // 只比整段（不按子串）：`玄幻 · 东方玄幻` 里的「玄幻」只是词根，不算重复。
  final segs = raw
      .split(_sep)
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (segs.length > 1 && segs.where((e) => e == s).length > 1) {
    return kUnknownKind;
  }
  if (s.length > 8) return kUnknownKind;
  if (RegExp(r'[:：]').hasMatch(s)) return kUnknownKind;
  final t = title.trim();
  if (t.isNotEmpty && (s == t || t.contains(s) && s.length > 3))
    return kUnknownKind;
  final a = author.trim();
  if (a.isNotEmpty && s == a) return kUnknownKind;
  return s;
}

/// 统计分类分布：只留前 [maxKinds] 个，其余并成「其他」。
///
/// 不设上限的话，脏数据会把统计刷成一张几十行的表，AI 转述给用户时反而
/// 看不出「他平时读什么」。
Map<String, int> bucketKinds(Iterable<String> kinds, {int maxKinds = 8}) {
  final counts = <String, int>{};
  for (final k in kinds) {
    counts[k] = (counts[k] ?? 0) + 1;
  }
  if (counts.length <= maxKinds) return counts;
  final entries = counts.entries.toList()
    ..sort((a, b) {
      final d = b.value.compareTo(a.value);
      return d != 0 ? d : a.key.compareTo(b.key);
    });
  final out = <String, int>{};
  for (final e in entries.take(maxKinds)) {
    out[e.key] = e.value;
  }
  var rest = 0;
  for (final e in entries.skip(maxKinds)) {
    rest += e.value;
  }
  if (rest > 0) out[kOtherKind] = rest;
  return out;
}
