/// 搜索页多源结果的聚合 / 去重 / 排序（纯逻辑，无 UI、无网络）。
///
/// 刻意只依赖 [models] 与 [book_query] 两个叶子文件，不 import 任何服务 /
/// 页面 —— 这样它既能被搜索页直接用，也能被单测在「不拉起整个 App 依赖图」
/// 的前提下加载（`test/search_dedupe_test.dart`），不会被别处正在改动的
/// 服务文件编译错误连坐。
///
/// 起因：几十上百个书源并发搜索，同一本书会在多个源出现，且不同源的书名
/// 常有细微差异（全半角标点、作者名后缀）。以前用原始「书名|作者」做聚合
/// 键，会把同一本书拆成好几张卡——用户看到「同一本书重复出现」。
library;

import '../data/book_query.dart';
import '../data/models.dart';
import '../data/search_compat.dart';

/// 一条结果按「归一化书名 + 归一化作者」聚合。
class BookGroup {
  final String key;
  final String name;
  final String author;
  final List<Book> items = [];
  BookGroup(this.key, this.name, this.author);
}

/// 一本书在结果聚合里的唯一键：归一化书名 + 归一化作者。
///
/// 归一化复用 [normalizeBookText]：全半角、分隔符、大小写不干扰判断。
/// 展示名 / 作者仍用第一次见到的原文，不做改动。
String bookGroupKey(Book b) =>
    '${normalizeBookText(cleanSearchText(b.name))}|'
    '${normalizeBookText(cleanSearchAuthor(b.author))}';

/// 「信息更完整」判定：同源重复（或同名书换源）时留正文更多的那本。
///
/// 搜索结果的 [Book] 还没有章数（`chapterCount` 只在详情 / TOC 阶段才有），
/// 能反映「有没有正文」的只有 `lastChapter` 与 `wordCount`。这里做纯字符串
/// 长度比较：有最新章节 & 字数越多的越可能是正主（不是占位空壳）。
int bookRichness(Book b) =>
    b.lastChapter.trim().length + b.wordCount.trim().length;

/// 把一批搜索结果并入 [groups]，就地更新。
///
/// 规则（可单测）：
///  · 同 [bookGroupKey]（归一化书名+作者）→ 同一本书 → 归入同一张卡；
///  · 同一张卡里同 `sourceUrl` 的只留一条，用 [bookRichness] 更高的替换；
///  · 卡内书目按 [weight] 降序（番茄打头），同权重保持到达顺序。
///
/// [weight] 由调用方注入（搜索页传 `SourceRepo.weightOfBook`），避免这里直接
/// 依赖 `source_repo` 这个重文件。
///
/// 返回本次**是否新增了一张卡**——UI 靠它决定「找到 N 本书」的计数。
bool mergeSearchBooks(
  Map<String, BookGroup> groups,
  Iterable<Book> books, {
  required int Function(Book) weight,
  void Function(BookGroup group, Book book, bool replaced)? onChanged,
}) {
  var addedNewGroup = false;
  for (final b in books) {
    final k = bookGroupKey(b);
    final existed = groups.containsKey(k);
    final g = groups.putIfAbsent(
      k,
      () => BookGroup(
        k,
        cleanSearchText(b.name),
        cleanSearchAuthor(b.author),
      ),
    );
    if (!existed) addedNewGroup = true;
    final i = g.items.indexWhere((x) => x.sourceUrl == b.sourceUrl);
    if (i < 0) {
      // 新增：已有列表始终按权重降序，直接插到同权重块末尾（同权重保持
      // 到达顺序），不再每来一本就整表重排 + 反复回调 weight。
      final w = weight(b);
      var at = g.items.length;
      for (var j = 0; j < g.items.length; j++) {
        if (weight(g.items[j]) < w) {
          at = j;
          break;
        }
      }
      g.items.insert(at, b);
      onChanged?.call(g, b, false);
    } else if (bookRichness(b) > bookRichness(g.items[i])) {
      // 同源替换（少见的丰富度升级）：原地换掉后按权重稳定重排一次，
      // 保持与旧实现完全一致的相对顺序。
      g.items[i] = b;
      final weights = <int>[for (final x in g.items) weight(x)];
      final order = List<int>.generate(g.items.length, (j) => j);
      order.sort((x, y) {
        final c = weights[y].compareTo(weights[x]);
        return c != 0 ? c : x.compareTo(y);
      });
      final sorted = [for (final j in order) g.items[j]];
      g.items
        ..clear()
        ..addAll(sorted);
      onChanged?.call(g, b, true);
    }
  }
  return addedNewGroup;
}
