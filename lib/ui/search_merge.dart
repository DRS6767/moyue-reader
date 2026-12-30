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

/// 同名条目是否可以并入一个**作者非空**的组：作者键必须归一化后非空。
///
/// 只判 `author.isNotEmpty` 不够：作者字段可能只有标点（如 `---`），
/// 归一化后为空，与空作者共用同一个 `title|` 键。
bool _hasAuthorKey(BookGroup g) =>
    normalizeBookText(cleanSearchAuthor(g.author)).isNotEmpty;

/// 把一批搜索结果并入 [groups]，就地更新。
///
/// 规则（可单测）：
///  · 同 [bookGroupKey]（归一化书名+作者）→ 同一本书 → 归入同一张卡；
///  · 同名但作者缺失（空作者键）的结果：仅当该书名下恰好只有一个非空
///    作者组时并入该组；没有或有多个非空作者组时留在独立的空作者组，
///    不猜作者；
///  · 带作者的结果若没有精确匹配组，且同名下没有任何其它非空作者组：
///    若已有空作者组则把它升级成该作者组（同源按 richness 取舍、按权重
///    稳定插入，并逐个回调，保证结果索引的排名信息不丢）；否则新建组；
///  · 同名下已有其它非空作者组时，不同作者一律不合并，独立新建组；
///  · 同一张卡里同 `sourceUrl` 的只留一条，用 [bookRichness] 更高的替换；
///  · 卡内书目按 [weight] 降序（番茄打头），同权重保持到达顺序。
///
/// [weight] 由调用方注入（搜索页传 `SourceRepo.weightOfBook`），避免这里直接
/// 依赖 `source_repo` 这个重文件。
///
/// 返回本次**是否净新增了一张卡**（空作者组升级为作者组时卡片总数不变，
/// 返回 false）——UI 用 `SearchResultIndex.length` 计「找到 N 本书」。
bool mergeSearchBooks(
  Map<String, BookGroup> groups,
  Iterable<Book> books, {
  required int Function(Book) weight,
  void Function(BookGroup group, Book book, bool replaced)? onChanged,
}) {
  var addedNewGroup = false;

  // 书名 → 该书名下已有分组。一次调用内 O(1) 判断唯一作者组/空作者组；
  // 跨批次调用时按 groups 现状重建（分组数通常几十个，代价可忽略）。
  final byTitle = <String, List<BookGroup>>{};
  for (final g in groups.values) {
    final t = normalizeBookText(cleanSearchText(g.name));
    byTitle.putIfAbsent(t, () => <BookGroup>[]).add(g);
  }

  // 把一条结果放进组内：同源留更富；否则按权重降序稳定插入。
  void insertOrReplace(BookGroup g, Book b) {
    final i = g.items.indexWhere((x) => x.sourceUrl == b.sourceUrl);
    if (i < 0) {
      // 已有列表始终按权重降序，直接插到同权重块末尾（同权重保持到达
      // 顺序），不再每来一本就整表重排 + 反复回调 weight。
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

  for (final b in books) {
    // 书名/作者只清洗一次：归一化键与新建分组的展示文本共用结果，
    // 避免每条新分组（多源结果里的大多数）把两组正则清洗再跑一遍。
    final name = cleanSearchText(b.name);
    final author = cleanSearchAuthor(b.author);
    final title = normalizeBookText(name);
    final authorKey = normalizeBookText(author);
    final k = '$title|$authorKey';
    final same = byTitle.putIfAbsent(title, () => <BookGroup>[]);
    final existing = groups[k];
    if (existing != null) {
      // 精确匹配（含「同名同作者」与「同名无作者」两种既有组）。
      insertOrReplace(existing, b);
      continue;
    }

    if (authorKey.isEmpty) {
      final authors = [for (final g in same) if (_hasAuthorKey(g)) g];
      if (authors.length == 1) {
        // 同名下只有一个作者组：空作者结果并入它，避免同一本书拆两张卡。
        insertOrReplace(authors.single, b);
        continue;
      }
      // 0 个作者组 → 进空组；多个作者组 → 不猜作者，留在独立空组。
      final emptyKey = '$title|';
      final empty = groups[emptyKey];
      if (empty != null) {
        insertOrReplace(empty, b);
        continue;
      }
      final g = BookGroup(emptyKey, name, author);
      groups[emptyKey] = g;
      same.add(g);
      addedNewGroup = true;
      insertOrReplace(g, b);
      continue;
    }

    // 带作者、但精确组还不存在：看同名下有没有其它非空作者组。
    final otherAuthors = [for (final g in same) if (_hasAuthorKey(g)) g];
    final g = BookGroup(k, name, author);
    groups[k] = g;
    same.add(g);
    if (otherAuthors.isNotEmpty) {
      // 同名异作者：绝不合并，独立新建（空作者组若有也保持原样，不猜）。
      addedNewGroup = true;
      insertOrReplace(g, b);
      continue;
    }
    final emptyKey = '$title|';
    final empty = groups[emptyKey];
    if (empty != null && !_hasAuthorKey(empty)) {
      // 唯一的空作者组升级为作者组：卡数净增 0。先把旧条目的排名信息逐条
      // 回调给新组，再按同源留更富 / 权重降序放入带作者的这条。
      groups.remove(emptyKey);
      same.remove(empty);
      g.items.addAll(empty.items);
      for (final item in empty.items) {
        onChanged?.call(g, item, false);
      }
      insertOrReplace(g, b);
    } else {
      addedNewGroup = true;
      insertOrReplace(g, b);
    }
  }
  return addedNewGroup;
}
