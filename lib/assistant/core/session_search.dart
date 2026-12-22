/// 会话搜索的纯逻辑（可离线单测）。
///
/// 【为什么单独抽出来】
/// 侧栏搜索框要回答两个问题：
///   1. 这条会话要不要出现在结果里？
///   2. 如果标题里没有关键词，命中在哪一句、给什么片段？
///
/// 两件事都是纯字符串判断，放在 widget 里既没法单测，也会和
/// `setState` 混在一起。这里只保留判断本身，UI 负责取语料和缓存。
///
/// 【搜索范围】
/// 标题优先；标题没命中时再扫正文（调用方只喂最近若干条消息的文本，
/// 不把整章几万字都塞进来 —— 输入框每敲一个字都扫全量会卡）。
library;

final RegExp _kWsRe = RegExp(r'\s+');

/// [query] 是否命中这条会话。
///
/// [title] 会话标题，[corpus] 已拼好的正文语料（可为空）。
/// 两边都不区分大小写；[query] 为空视为「不过滤」，返回 true。
bool sessionHit({
  required String title,
  required String corpus,
  required String query,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (title.toLowerCase().contains(q)) return true;
  return corpus.toLowerCase().contains(q);
}

/// 标题是否直接命中（用来决定要不要显示正文片段）。
bool sessionTitleHit({required String title, required String query}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return title.toLowerCase().contains(q);
}

/// 从 [corpus] 里截出关键词前后的一小段，作为「为什么匹配」的提示。
///
/// 返回空串表示没找到（或 [query] 为空）。片段两端补省略号由调用方决定，
/// 这里只给中间那段，并把换行压成空格 —— 侧栏一行显示不下多行文本。
String sessionSnippet(String corpus, String query, {int radius = 18}) {
  final q = query.trim();
  if (q.isEmpty || corpus.isEmpty) return '';
  final at = corpus.toLowerCase().indexOf(q.toLowerCase());
  if (at < 0) return '';
  final start = (at - radius).clamp(0, corpus.length);
  final end = (at + q.length + radius).clamp(0, corpus.length);
  final raw = corpus.substring(start, end);
  return raw.replaceAll(_kWsRe, ' ').trim();
}
