import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/ui/search_merge.dart';
import 'package:moyue_reader/ui/search_result_index.dart';
import 'package:moyue_reader/ui/search_sort.dart';

const _keyword = '山海';

List<BookGroup> _reference(Map<String, BookGroup> groups, SearchSortMode mode) {
  final base = SourceRepo.sortBySourcePriority(
    groups.values.toList(),
    keyword: _keyword,
    title: (g) => g.name,
    author: (g) => g.author,
    weight: (g) => g.items.map(SourceRepo.weightOfBook).reduce(math.max),
  );
  return sortBySearchMode(
    base,
    mode,
    timeOf: (g) {
      int? best;
      for (final book in g.items) {
        final time = parseSearchTimeMillis(book.updateTime);
        if (time != null && (best == null || time > best)) best = time;
      }
      return best;
    },
    hotOf: (g) {
      double? best;
      for (final book in g.items) {
        final score = searchHotScore(rating: book.rating, heat: book.heat);
        if (score != null && (best == null || score > best)) best = score;
      }
      return best;
    },
  );
}

/// 相关度档的参照实现：相关性 → 源权重 → 更新时间新者靠前 → 到达顺序。
List<BookGroup> _referenceRelevance(
  Map<String, BookGroup> groups, {
  required String keyword,
}) {
  final list = groups.values.toList();
  final terms = SourceRepo.relevanceTerms(keyword);
  final rel = <BookGroup, int>{
    for (final g in list)
      g: SourceRepo.relevanceWithTerms(
        terms,
        g.name,
        g.author,
        aliases: g.items.expand((b) => b.aliases),
        authorMatched: g.items.any((b) => b.authorMatched),
      ),
  };
  final weight = <BookGroup, int>{
    for (final g in list) g: SourceRepo.weightOfBook(g.items.first),
  };
  final latest = <BookGroup, int?>{
    for (final g in list)
      g: g.items
          .map((b) => parseSearchTimeMillis(b.updateTime))
          .whereType<int>()
          .fold<int?>(null, (a, b) => a == null || b > a ? b : a),
  };
  final order = List<int>.generate(list.length, (i) => i);
  order.sort((a, b) {
    final x = list[a], y = list[b];
    final r = rel[y]!.compareTo(rel[x]!);
    if (r != 0) return r;
    final w = weight[y]!.compareTo(weight[x]!);
    if (w != 0) return w;
    final tx = latest[x], ty = latest[y];
    if (tx == null && ty != null) return 1;
    if (tx != null && ty == null) return -1;
    if (tx != null && ty != null && tx != ty) return ty.compareTo(tx);
    return a.compareTo(b);
  });
  return [for (final i in order) list[i]];
}

List<BookGroup> _expected(Map<String, BookGroup> groups, SearchSortMode mode) =>
    mode == SearchSortMode.relevance
        ? _referenceRelevance(groups, keyword: _keyword)
        : _reference(groups, mode);

Book _book({
  required String name,
  required String sourceUrl,
  String author = '作者甲',
  String updateTime = '',
  String rating = '',
  String heat = '',
  String lastChapter = '',
  String wordCount = '',
}) => Book(
  name: name,
  author: author,
  bookUrl: '$sourceUrl/book',
  sourceUrl: sourceUrl,
  sourceName: sourceUrl,
  updateTime: updateTime,
  rating: rating,
  heat: heat,
  lastChapter: lastChapter,
  wordCount: wordCount,
);

void main() {
  test('增量索引在各批次和三种排序下与全量排序一致', () {
    final batches = <List<Book>>[
      [
        _book(
          name: '山海录',
          sourceUrl: 'https://s1.test',
          updateTime: '2024-01-03',
          rating: '8.2',
        ),
        _book(
          name: '山海录2',
          sourceUrl: SourceRepo.fanqieSourceUrl,
          updateTime: '2024-01-01',
          rating: '9.4',
        ),
        _book(
          name: '山海外传',
          sourceUrl: 'https://s2.test',
          updateTime: '2024-02-01',
        ),
      ],
      [
        _book(
          name: '山海录',
          sourceUrl: 'https://s2.test',
          updateTime: '2025-01-01',
          heat: '30万人在读',
        ),
        _book(name: '山海旧闻', sourceUrl: 'https://s3.test', rating: '8.8'),
        _book(
          name: '山海录',
          author: '作者乙',
          sourceUrl: 'https://s4.test',
          updateTime: '2023-01-01',
          rating: '9.1',
        ),
      ],
      [
        _book(
          name: '山海录',
          sourceUrl: 'https://s1.test',
          updateTime: '2022-01-01',
          rating: '7.0',
        ),
        _book(
          name: '山海新传',
          sourceUrl: SourceRepo.fanqieSourceUrl,
          heat: '170万人在读',
        ),
        _book(
          name: '山海录2',
          sourceUrl: 'https://s5.test',
          updateTime: '2021-01-01',
          rating: '9.9',
        ),
      ],
    ];

    final groups = <String, BookGroup>{};
    final index = SearchResultIndex(_keyword, reference: DateTime(2026));
    for (final batch in batches) {
      mergeSearchBooks(groups, batch, weight: SourceRepo.weightOfBook);
      index.add(batch);
      for (final mode in SearchSortMode.values) {
        expect(
          index.sorted(mode).map((g) => g.key),
          _expected(groups, mode).map((g) => g.key),
          reason: '批次 ${batches.indexOf(batch) + 1}，模式 $mode',
        );
      }
    }

    // 缓存后的重复读取不应变化，即使这次没有新批次。
    final cached = index.sorted(SearchSortMode.timeDesc);
    expect(index.sorted(SearchSortMode.timeDesc), same(cached));
  });

  test('同源更完整的版本替换后，会重新计算该组的最高时间与热度', () {
    final groups = <String, BookGroup>{};
    final index = SearchResultIndex(_keyword, reference: DateTime(2026));
    final first = [
      _book(
        name: '山海录',
        sourceUrl: 'https://same.test',
        updateTime: '2025-12-01',
        rating: '9.8',
        lastChapter: '短',
      ),
      _book(
        name: '山海外传',
        sourceUrl: 'https://other.test',
        updateTime: '2024-01-01',
        rating: '8.0',
      ),
    ];
    mergeSearchBooks(groups, first, weight: SourceRepo.weightOfBook);
    index.add(first);
    expect(index.sorted(SearchSortMode.timeDesc).first.name, '山海录');
    expect(index.sorted(SearchSortMode.hot).first.name, '山海录');

    final richer = _book(
      name: '山海录',
      sourceUrl: 'https://same.test',
      updateTime: '',
      rating: '',
      lastChapter: '这是一条明显更完整的最新章节信息',
      wordCount: '三百五十万字',
    );
    mergeSearchBooks(groups, [richer], weight: SourceRepo.weightOfBook);
    index.add([richer]);

    final card = index
        .sorted(SearchSortMode.timeDesc)
        .singleWhere((g) => g.name == '山海录');
    expect(card.items.single.lastChapter, richer.lastChapter);
    for (final mode in SearchSortMode.values) {
      expect(
        index.sorted(mode).map((g) => g.key),
        _expected(groups, mode).map((g) => g.key),
        reason: '替换后模式 $mode',
      );
    }
  });

  test('缺少主键时排最后，同为主键相同的组保持原到达顺序', () {
    final books = [
      _book(name: '山海甲', sourceUrl: 'https://a.test'),
      _book(name: '山海乙', sourceUrl: 'https://b.test', updateTime: '2024-01-02'),
      _book(name: '山海中', sourceUrl: 'https://c.test'),
      _book(name: '山海丙', sourceUrl: 'https://d.test', updateTime: '2024-03-01'),
    ];
    final index = SearchResultIndex(_keyword, reference: DateTime(2026))
      ..add(books);

    expect(index.sorted(SearchSortMode.timeAsc).map((g) => g.name), [
      '山海乙',
      '山海丙',
      '山海甲',
      '山海中',
    ]);
    expect(index.sorted(SearchSortMode.timeDesc).map((g) => g.name), [
      '山海丙',
      '山海乙',
      '山海甲',
      '山海中',
    ]);
    expect(index.sorted(SearchSortMode.hot).map((g) => g.name), [
      '山海甲',
      '山海乙',
      '山海中',
      '山海丙',
    ]);
  });

  test('相对日期使用固定参考时刻，排序键每项只提取一次且稳定排序', () {
    final reference = DateTime(2026, 2, 10, 12);
    expect(
      parseSearchTimeMillis('3分钟前', reference: reference),
      reference.subtract(const Duration(minutes: 3)).millisecondsSinceEpoch,
    );
    expect(
      parseSearchTimeMillis('刚刚', reference: reference),
      reference.millisecondsSinceEpoch,
    );
    expect(
      parseSearchTimeMillis('昨天 08:30', reference: reference),
      DateTime(2026, 2, 9, 8, 30).millisecondsSinceEpoch,
    );

    var calls = 0;
    final items = ['甲', '乙', '丙', '丁'];
    final keys = {'甲': 2.0, '乙': null, '丙': 2.0, '丁': 8.0};
    final sorted = sortBySearchMode(
      items,
      SearchSortMode.timeDesc,
      timeOf: (item) {
        calls++;
        return keys[item]?.toInt();
      },
    );
    expect(calls, items.length);
    expect(sorted, ['丁', '甲', '丙', '乙']);
    expect(compareSearchKeys(8, null, SearchSortMode.timeAsc), -1);
    expect(compareSearchKeys(null, 8, SearchSortMode.timeDesc), 1);
    expect(compareSearchKeys(null, null, SearchSortMode.hot), 0);
  });
}
