/// 从「目录页地址」推出「书详情页地址」。
///
/// 【为什么要推】抓书时用户/模型给的常常是**目录页**（`/book/123/index.html`、
/// `/book/123/all.html`），而真正能代表「这本书」的那一页是详情页
/// （`/book/123/`）。来源行要指向详情页 —— 点进去得看到书名、作者、简介、
/// 封面，而不是又一屏章节列表。
///
/// 判据保守：只剥掉**明确是目录文件名**的最后一段（index/list/all/mulu/
/// chapters/dir/catalog + .html/.htm/.php/.asp/.jsp/.shtml）。剥完如果路径
/// 空了就不动 —— 宁可给目录页，也不能把地址改成一个 404。
library;

/// 目录页常见的文件名（去后缀后的词干）。
const Set<String> _tocStems = {
  'index',
  'list',
  'all',
  'mulu',
  'chapters',
  'chapter',
  'dir',
  'catalog',
  'directory',
  'xiaoshuomulu',
  'novelindex',
  'mainindex',
  'bookindex',
};

/// 目录页常见的**目录段名**（整段就是目录，而不是文件名）。
const Set<String> _tocSegments = {'index', 'list', 'mulu', 'all', 'chapters'};

/// 目录页地址 → 详情页地址。认不出来就原样返回。
///
/// 例：
///   `https://a.com/book/123/index.html`  → `https://a.com/book/123/`
///   `https://a.com/book/123/mulu.html`   → `https://a.com/book/123/`
///   `https://a.com/book/123/`            → 原样
///   `https://a.com/index.html`           → 原样（剥完就空了）
String detailUrlFrom(String tocUrl) {
  final raw = tocUrl.trim();
  if (raw.isEmpty) return '';
  Uri u;
  try {
    u = Uri.parse(raw);
  } catch (_) {
    return raw;
  }
  if (!u.hasScheme || u.host.isEmpty) return raw;
  final segs = List<String>.from(u.pathSegments);
  if (segs.isEmpty) return raw;

  var changed = false;
  // ① 最后一段是目录**文件名**：`index.html` / `list.php` ……
  if (segs.length >= 2) {
    final last = segs.last;
    final dot = last.lastIndexOf('.');
    final stem = (dot > 0 ? last.substring(0, dot) : last).toLowerCase();
    if (dot > 0 && _tocStems.contains(stem)) {
      segs.removeLast();
      changed = true;
    }
  }
  // ② 最后一段是目录**段名**：`/book/123/chapters`
  if (!changed && segs.length >= 2) {
    if (_tocSegments.contains(segs.last.toLowerCase())) {
      segs.removeLast();
      changed = true;
    }
  }
  if (!changed || segs.isEmpty) return raw;

  final b = StringBuffer('${u.scheme}://${u.host}');
  if (u.hasPort) b.write(':${u.port}');
  b
    ..write('/')
    ..write(segs.join('/'));
  // 详情页习惯带尾斜杠：`/book/123/` 比 `/book/123` 更容易被站方当成目录索引。
  b.write('/');
  return b.toString();
}
