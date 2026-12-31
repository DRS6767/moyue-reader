// flutter test test/bench/search_stream_test.dart --no-pub -r expanded
// 使用相同的到达顺序，不包含请求、Flutter 绘制或磁盘 I/O。
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/ui/search_merge.dart';
import 'package:moyue_reader/ui/search_result_index.dart';
import 'package:moyue_reader/ui/search_sort.dart';

const _keyword = '山海';

List<List<Book>> _batches() {
  final rand = Random(157);
  return List.generate(80, (i) {
    final source = i == 27 ? SourceRepo.fanqieSourceUrl : 'https://s$i.test';
    return List.generate(12, (j) {
      final id = j < 3 ? j : 12 * i + j;
      final day = DateTime(2022, 1, 1 + rand.nextInt(1100));
      return Book(
        name: '山海录$id',
        author: '作者${id % 29}',
        bookUrl: '$source/$id',
        sourceUrl: source,
        sourceName: '来源$i',
        updateTime: j == 7 ? '' : day.toIso8601String().substring(0, 10),
        rating: '${7 + rand.nextInt(3)}.${rand.nextInt(10)}',
      );
    });
  });
}

// 原有的全量排序作为等价性参照。
List<BookGroup> _reference(Map<String, BookGroup> groups, SearchSortMode mode) {
  final base = SourceRepo.sortBySourcePriority(
    groups.values.toList(),
    keyword: _keyword,
    title: (g) => g.name,
    author: (g) => g.author,
    weight: (g) => g.items.map(SourceRepo.weightOfBook).reduce(max),
  );
  return sortBySearchMode(
    base,
    mode,
    timeOf: (g) {
      int? best;
      for (final b in g.items) {
        final t = parseSearchTimeMillis(b.updateTime);
        if (t != null && (best == null || t > best)) best = t;
      }
      return best;
    },
    hotOf: (g) {
      double? best;
      for (final b in g.items) {
        final score = searchHotScore(rating: b.rating, heat: b.heat);
        if (score != null && (best == null || score > best)) best = score;
      }
      return best;
    },
  );
}

/// 相关度档的参照实现：相关性 → 源权重 → 更新时间新者靠前 → 到达顺序。
List<BookGroup> _referenceRelevance(Map<String, BookGroup> groups) {
  final list = groups.values.toList();
  final terms = SourceRepo.relevanceTerms(_keyword);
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

List<List<BookGroup>> _run(List<List<Book>> batches) {
  final index = SearchResultIndex(_keyword);
  final frames = <List<BookGroup>>[];
  for (final batch in batches) {
    index.add(batch);
    frames.add(index.sorted(SearchSortMode.timeAsc));
  }
  return frames;
}

void main() {
  test('每批到达的顺序和全量排序一致，切换模式和缺少数据仍然稳定', () {
    final batches = _batches();
    final groups = <String, BookGroup>{};
    final index = SearchResultIndex(_keyword);
    for (final batch in batches) {
      mergeSearchBooks(groups, batch, weight: SourceRepo.weightOfBook);
      index.add(batch);
      final actual = index.sorted(SearchSortMode.timeAsc);
      final expected = _reference(groups, SearchSortMode.timeAsc);
      expect(actual.map((g) => g.key), expected.map((g) => g.key));
      expect(index.sorted(SearchSortMode.timeAsc), same(actual));
    }
    for (final mode in SearchSortMode.values.reversed) {
      final expected = mode == SearchSortMode.relevance
          ? _referenceRelevance(groups)
          : _reference(groups, mode);
      expect(index.sorted(mode).map((g) => g.key), expected.map((g) => g.key));
    }
  });
  test('80 批来源，每批 12 本，每批展示一次排序结果', () {
    final batches = _batches();
    final samples = <int>[];
    for (var i = 0; i < 6; i++) {
      final timer = Stopwatch()..start();
      final frames = _run(batches);
      timer.stop();
      expect(frames, hasLength(80));
      expect(frames.last, hasLength(723));
      if (i > 0) samples.add(timer.elapsedMicroseconds);
    }
    samples.sort();
    // ignore: avoid_print
    print('search stream (us) $samples median=${samples[2]}');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
