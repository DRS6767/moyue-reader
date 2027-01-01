import '../data/book_query.dart';
import '../data/models.dart';
import '../data/search_compat.dart';
import '../data/source_repo.dart';
import 'search_merge.dart';
import 'search_sort.dart';

final _quotedTitle = RegExp(r'《([^《》]+)》');

/// 《》内按完整书名打分，外面的作者等关键词仍逐词匹配。
/// 没有书名号时只用连写形式判定精确书名，不改变多词召回。
({String title, List<String> terms}) _parseQuery(String keyword) {
  final text = cleanSearchText(keyword);
  final match = _quotedTitle.firstMatch(text);
  final title = match == null ? '' : normalizeBookText(match[1]!);
  final terms = SourceRepo.relevanceTerms(
    match == null
        ? text
        : text.replaceRange(match.start, match.end, ' $title '),
  );
  return (title: title.isEmpty ? terms.join() : title, terms: terms);
}

/// 只活一轮搜索。按当前排序档位比较：时间 / 热度档先比时间或热度，再依次
/// 按相关性、源权重、首次到达顺序；「相关度」档（默认）先比文本相关性
/// （书名精确 > 前缀 > 包含 > 作者，见 `SourceRepo.relevanceWithTerms`），
/// 同档再比源权重（番茄 > 七猫 > 人人书库 > 其它正规平台 > 聚合站），
/// 最后更新时间新的靠前、再按首次到达顺序。
/// 每批只重排有变化的组，旧列表仍供上一帧的网格按原下标访问。
class SearchResultIndex {
  SearchResultIndex(String keyword, {DateTime? reference})
    : _query = _parseQuery(keyword),
      _reference = reference ?? DateTime.now();

  final ({String title, List<String> terms}) _query;
  final DateTime _reference;
  final _groups = <String, BookGroup>{};
  final _ranks = <BookGroup, _Rank>{};
  final _dirty = <BookGroup>{};
  final _orderedByMode = <SearchSortMode, List<BookGroup>>{};

  int get length => _groups.length;
  bool get isNotEmpty => _groups.isNotEmpty;

  int _relevanceOf(Book b) => SourceRepo.relevanceWithTerms(
    _query.terms,
    b.name,
    b.author,
    aliases: b.aliases,
    authorMatched: b.authorMatched,
  );

  void add(Iterable<Book> books) {
    mergeSearchBooks(
      _groups,
      books.where((b) => _relevanceOf(b) > 0),
      weight: SourceRepo.weightOfBook,
      onChanged: (group, book, replaced) {
        final rel = _relevanceOf(book);
        final rank = _ranks.putIfAbsent(
          group,
          () => _Rank(
            _ranks.length,
            _query.title.isNotEmpty &&
                normalizeBookText(group.name) == _query.title,
            SourceRepo.relevanceWithTerms(
              _query.terms,
              group.name,
              group.author,
              aliases: group.items.expand((b) => b.aliases),
              authorMatched: group.items.any((b) => b.authorMatched),
            ),
          ),
        );
        // 同一组的另一条结果可能带着曾用名/作者匹配标记，相关性别漏算。
        if (rel > rank.relevance) rank.relevance = rel;
        // 更完整的同源版本也可能丢失原来的最高评分或更新时间。
        if (replaced) {
          rank.latest = null;
          rank.hot = null;
          var bestRel = 0;
          for (final item in group.items) {
            rank.include(item, _reference);
            final r = _relevanceOf(item);
            if (r > bestRel) bestRel = r;
          }
          rank.relevance = bestRel;
        } else {
          rank.include(book, _reference);
        }
        rank.weight = SourceRepo.weightOfBook(group.items.first);
        _dirty.add(group);
      },
    );
  }

  List<BookGroup> sorted(SearchSortMode mode) {
    // 合并有实质变化时必有 onChanged（包括卡数不变的作者升级和同源替换）。
    // 没有变化时可直接复用各档结果，不必为每次读取构造存活集合。
    final cached = _orderedByMode[mode];
    if (_dirty.isEmpty && cached != null) return cached;

    int compare(BookGroup a, BookGroup b) {
      final x = _ranks[a]!;
      final y = _ranks[b]!;
      if (mode == SearchSortMode.relevance) {
        // 书名前缀和作者分可叠加，不能让总分反超完整书名。
        if (x.exactTitle != y.exactTitle) return x.exactTitle ? -1 : 1;
        final relevance = y.relevance.compareTo(x.relevance);
        if (relevance != 0) return relevance;
        final weight = y.weight.compareTo(x.weight);
        if (weight != 0) return weight;
        final fresh = compareSearchKeys(
          x.latest,
          y.latest,
          SearchSortMode.timeDesc,
        );
        if (fresh != 0) return fresh;
        return x.order.compareTo(y.order);
      }
      final primary = mode == SearchSortMode.hot
          ? compareSearchKeys(x.hot, y.hot, mode)
          : compareSearchKeys(x.latest, y.latest, mode);
      if (primary != 0) return primary;
      final relevance = y.relevance.compareTo(x.relevance);
      if (relevance != 0) return relevance;
      final weight = y.weight.compareTo(x.weight);
      return weight != 0 ? weight : x.order.compareTo(y.order);
    }

    final List<BookGroup> ordered;
    if (cached == null || cached.isEmpty) {
      ordered = _groups.values.toList()..sort(compare);
    } else {
      // 空作者组升级后，同一键还可能重建；旧列表和本批变更都要按实例判活。
      bool isLive(BookGroup group) => identical(_groups[group.key], group);
      final changes = _dirty.where(isLive).toList()..sort(compare);
      ordered = <BookGroup>[];
      var i = 0;
      for (final old in cached) {
        if (_dirty.contains(old) || !isLive(old)) continue;
        while (i < changes.length && compare(changes[i], old) < 0) {
          ordered.add(changes[i++]);
        }
        ordered.add(old);
      }
      ordered.addAll(changes.skip(i));
    }
    // 只有本档已合入变更，清掉其它档的旧快照后再消费脏标记。
    if (_dirty.isNotEmpty) {
      _orderedByMode.clear();
      _dirty.clear();
    }
    _orderedByMode[mode] = ordered;
    return ordered;
  }
}

class _Rank {
  _Rank(this.order, this.exactTitle, this.relevance);
  final int order;
  final bool exactTitle;
  int relevance;
  int weight = 0;
  int? latest;
  double? hot;

  void include(Book book, DateTime reference) {
    final updated = parseSearchTimeMillis(
      book.updateTime,
      reference: reference,
    );
    if (updated != null && (latest == null || updated > latest!)) {
      latest = updated;
    }
    final score = searchHotScore(rating: book.rating, heat: book.heat);
    if (score != null && (hot == null || score > hot!)) hot = score;
  }
}
