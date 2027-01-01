import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/ui/search_merge.dart';
import 'package:moyue_reader/ui/search_result_index.dart';
import 'package:moyue_reader/ui/search_sort.dart';

Book _book({
  required String name,
  required String sourceUrl,
  String author = '作者甲',
  String sourceName = '',
  String updateTime = '',
}) => Book(
  name: name,
  author: author,
  bookUrl: '$sourceUrl/book',
  sourceUrl: sourceUrl,
  sourceName: sourceName.isEmpty ? sourceUrl : sourceName,
  updateTime: updateTime,
);

void main() {
  test('相关度档默认把书名精确命中的正主排第一，其次前缀、包含、作者', () {
    final index = SearchResultIndex('蛊真人', reference: DateTime(2026));
    index.add([
      // 二创 / 同人：书名只是包含或前缀。
      _book(name: '重生之蛊真人', sourceUrl: 'https://a.test'),
      _book(name: '蛊真人之诸天之旅', sourceUrl: 'https://b.test'),
      _book(name: '蛊真人同人小说', sourceUrl: 'https://c.test'),
      _book(name: '我用蛊真人的方式修仙', sourceUrl: 'https://d.test'),
      // 正主：书名精确命中（哪怕更新时间最旧、来源只是采集站）。
      _book(
        name: '蛊真人',
        author: '蛊真人',
        sourceUrl: 'https://e.test',
        updateTime: '2018-01-01',
      ),
      // 只有作者命中：排在所有书名命中之后。
      _book(name: '大爱仙尊', author: '蛊真人', sourceUrl: 'https://f.test'),
    ]);

    final names = index
        .sorted(SearchSortMode.relevance)
        .map((g) => g.name)
        .toList();
    expect(names.first, '蛊真人');
    expect(names.last, '大爱仙尊');
    // 前缀（蛊真人xxx）排在任何位置的包含（xxx蛊真人）之前。
    final firstPrefix = names.indexOf('蛊真人之诸天之旅');
    final firstContains = names.indexOf('重生之蛊真人');
    expect(firstPrefix, lessThan(firstContains));

    // 时间正序档保持原口径：按更新时间，而不是相关性。
    final byTime = index
        .sorted(SearchSortMode.timeAsc)
        .map((g) => g.name)
        .toList();
    expect(byTime.first, '蛊真人');
    expect(byTime.last, isNot('蛊真人'));
  });

  test('完整书名优先于书名前缀叠加作者命中，同为精确命中仍按来源权重', () {
    for (final query in ['山海', ' 《山　海》 ', '山 海']) {
      final index = SearchResultIndex(query);
      index.add([
        _book(
          name: '山海外传',
          author: '山海',
          sourceUrl: SourceRepo.fanqieSourceUrl,
          updateTime: '2026-01-01',
        ),
        _book(name: '《山 海》', author: '甲', sourceUrl: 'https://a.test'),
      ]);
      final first = index.sorted(SearchSortMode.relevance);
      expect(first.first.author, '甲', reason: query);

      index.add([
        _book(name: '山海', author: '乙', sourceUrl: SourceRepo.fanqieSourceUrl),
      ]);
      final sorted = index.sorted(SearchSortMode.relevance);
      expect(sorted.map((g) => g.author), ['乙', '甲', '山海'], reason: query);
      expect(index.sorted(SearchSortMode.relevance), same(sorted));
      expect(first, hasLength(2));
      expect(index.sorted(SearchSortMode.timeDesc).first.name, '山海外传');
    }
  });

  test('无变化时切回各档复用原列表，新增批次先读未缓存档也会刷新其它档', () {
    final index = SearchResultIndex('山海');
    final book = _book(name: '山海', sourceUrl: 'https://a.test');
    index.add([
      book,
      _book(name: '山海录', sourceUrl: 'https://b.test', updateTime: '2024'),
    ]);
    final relevance = index.sorted(SearchSortMode.relevance);
    final recent = index.sorted(SearchSortMode.timeDesc);
    expect(relevance.first.name, '山海');
    expect(recent.first.name, '山海录');

    index.add([book, _book(name: '无关', sourceUrl: 'https://c.test')]);
    expect(index.sorted(SearchSortMode.relevance), same(relevance));
    expect(index.sorted(SearchSortMode.timeDesc), same(recent));

    index.add([
      _book(name: '山海外传', sourceUrl: 'https://d.test', updateTime: '2025'),
    ]);
    expect(index.sorted(SearchSortMode.timeAsc).map((g) => g.name), [
      '山海录',
      '山海外传',
      '山海',
    ]);
    expect(index.sorted(SearchSortMode.timeDesc).map((g) => g.name), [
      '山海外传',
      '山海录',
      '山海',
    ]);
    expect(index.sorted(SearchSortMode.relevance).map((g) => g.name), [
      '山海',
      '山海录',
      '山海外传',
    ]);
    expect(relevance, hasLength(2));
    expect(recent, hasLength(2));
  });

  test('空作者组先变更再升级，增量归并和切档都不保留旧组', () {
    final index = SearchResultIndex('山海');
    final empty = _book(name: '山海', author: '', sourceUrl: 'https://a.test');
    index.add([empty]);
    final before = index.sorted(SearchSortMode.relevance);
    index.sorted(SearchSortMode.hot);
    index.add([empty.copyWith(sourceUrl: 'https://b.test')]);
    index.add([empty.copyWith(author: '青石', sourceUrl: 'https://c.test')]);
    for (final mode in SearchSortMode.values) {
      final group = index.sorted(mode).single;
      expect(group.author, '青石');
      expect(group.items, hasLength(3));
    }
    expect(before.single.author, isEmpty);
  });

  test('同源替换未增加卡数，热度增量重排后切回相关度和时间也不读旧排名', () {
    final index = SearchResultIndex('山海');
    final a = _book(name: '山海甲', sourceUrl: 'https://a.test');
    final b = _book(name: '山海乙', sourceUrl: 'https://b.test');
    index.add([
      a.copyWith(updateTime: '2025', rating: '9'),
      b.copyWith(updateTime: '2024', rating: '8'),
    ]);
    final before = index.sorted(SearchSortMode.hot);
    expect(before.first.name, '山海甲');
    expect(index.sorted(SearchSortMode.relevance).first.name, '山海甲');
    expect(index.sorted(SearchSortMode.timeDesc).first.name, '山海甲');

    index.add([
      a.copyWith(updateTime: '2023', rating: '7', lastChapter: '第一章'),
    ]);
    for (final mode in [
      SearchSortMode.hot,
      SearchSortMode.relevance,
      SearchSortMode.timeDesc,
    ]) {
      expect(index.sorted(mode).map((g) => g.name), ['山海乙', '山海甲']);
    }
    expect(before.first.name, '山海甲');
  });

  test('书名与作者混搜仍逐词计分，不把所有空格都当作书名分隔符', () {
    final index = SearchResultIndex('《山 海》 青石');
    index.add([
      _book(name: '山海', author: '乙', sourceUrl: SourceRepo.fanqieSourceUrl),
      _book(name: '山海', author: '作者：青石', sourceUrl: 'https://a.test'),
      _book(name: '山海青石', author: '丙', sourceUrl: 'https://b.test'),
    ]);
    expect(index.sorted(SearchSortMode.relevance).first.author, '青石');
  });

  test('相关度同档时正规平台排在聚合站前：番茄 > 其它正规平台 > 采集站', () {
    final index = SearchResultIndex('蛊真人', reference: DateTime(2026));
    index.add([
      _book(name: '蛊真人', author: '甲', sourceUrl: 'https://biquge.test'),
      _book(name: '蛊真人', author: '乙', sourceUrl: SourceRepo.fanqieSourceUrl),
      _book(
        name: '蛊真人',
        author: '丙',
        sourceUrl: 'https://book.sfacg.com',
        sourceName: 'SF轻小说',
      ),
    ]);

    final authors = index
        .sorted(SearchSortMode.relevance)
        .map((g) => g.author)
        .toList();
    expect(authors, ['乙', '丙', '甲']);
  });

  test('同一本书多源命中时，正规平台的版本排在组内第一位', () {
    final groups = <String, BookGroup>{};
    mergeSearchBooks(groups, [
      _book(name: '蛊真人', author: '蛊真人', sourceUrl: 'https://biquge.test'),
      _book(
        name: '蛊真人',
        author: '蛊真人',
        sourceUrl: 'https://book.sfacg.com',
        sourceName: 'SF轻小说',
      ),
    ], weight: SourceRepo.weightOfBook);
    final g = groups.values.single;
    expect(g.items, hasLength(2));
    expect(g.items.first.sourceUrl, 'https://book.sfacg.com');
    expect(SourceRepo.weightOfBook(g.items.first), SourceRepo.kLegitWeight);
  });

  test('正常/聚合源的权重：内置官方 > 其它正规平台 > 采集站', () {
    expect(
      SourceRepo.weightOfBook(
        _book(name: 'x', sourceUrl: SourceRepo.fanqieSourceUrl),
      ),
      greaterThan(
        SourceRepo.weightOfBook(
          _book(name: 'x', sourceUrl: 'https://book.sfacg.com'),
        ),
      ),
    );
    expect(
      SourceRepo.weightOfBook(
        _book(name: 'x', sourceUrl: 'https://book.sfacg.com'),
      ),
      greaterThan(
        SourceRepo.weightOfBook(
          _book(name: 'x', sourceUrl: 'https://biquge.test'),
        ),
      ),
    );
    expect(
      SourceRepo.weightOfBook(
        _book(name: 'x', sourceUrl: 'https://biquge.test'),
      ),
      0,
    );
  });

  test('排序菜单：小说页给四档（相关度默认），文献/漫画页只给时间两档', () {
    expect(SearchSortMode.values.first, SearchSortMode.relevance);
    expect(SearchSortMode.values.map((m) => m.label), [
      '相关度',
      '时间正序',
      '时间倒序',
      '热度评分',
    ]);
    expect(kTimeBasedSortModes, [
      SearchSortMode.timeAsc,
      SearchSortMode.timeDesc,
      SearchSortMode.hot,
    ]);
  });
}
