/// P3-3 空作者同名合并（保守规则）回归测试。
///
/// 修复前红、修复后绿；只覆盖纯逻辑与 SearchResultIndex 增量路径，不触网。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/ui/search_merge.dart';
import 'package:moyue_reader/ui/search_result_index.dart';
import 'package:moyue_reader/ui/search_sort.dart';

Book _book(
  String name, {
  String author = '',
  String sourceUrl = 'src-a',
  String sourceName = 'A源',
  String lastChapter = '',
  String wordCount = '',
}) => Book(
  name: name,
  author: author,
  bookUrl: 'https://x/$name',
  sourceUrl: sourceUrl,
  sourceName: sourceName,
  lastChapter: lastChapter,
  wordCount: wordCount,
);

int _weight(Book b) => b.sourceUrl == 'fanqie'
    ? 1000
    : b.sourceUrl == 'qimao'
        ? 900
        : 0;

void main() {
  group('P3-3 空作者同名合并（保守规则）', () {
    test('3 个有作者源 + 3 个空作者源：同名且唯一作者 -> 合成 1 组 6 源', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          for (var i = 0; i < 3; i++)
            _book('同名书', author: '同一作者', sourceUrl: 'n$i'),
          for (var i = 0; i < 3; i++)
            _book('同名书', author: '', sourceUrl: 'e$i'),
        ],
        weight: _weight,
      );
      expect(groups.length, 1, reason: '同名且只有一个作者组时空作者应并入，不再拆两张卡');
      final g = groups.values.single;
      expect(g.author, '同一作者');
      expect(g.items.length, 6);
      expect(g.items.map((b) => b.sourceUrl).toSet().length, 6);
    });

    test('空作者先到、带作者后到（增量批次）-> 仍合成 1 组，作者取非空', () {
      final groups = <String, BookGroup>{};
      final added1 = mergeSearchBooks(
        groups,
        [
          _book('同名书', sourceUrl: 'e0'),
          _book('同名书', sourceUrl: 'e1'),
        ],
        weight: _weight,
      );
      expect(added1, isTrue);
      expect(groups.length, 1);
      final added2 = mergeSearchBooks(
        groups,
        [_book('同名书', author: '同一作者', sourceUrl: 'a0')],
        weight: _weight,
      );
      expect(added2, isFalse, reason: '空作者组升级为作者组，卡数未新增');
      expect(groups.length, 1);
      final g = groups.values.single;
      expect(g.key, '同名书|同一作者');
      expect(g.author, '同一作者');
      expect(g.items.length, 3);
    });

    test('同名不同作者不合并；多作者 + 空作者不猜 -> 保持 3 组', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          _book('长生', author: '作者甲', sourceUrl: 'a'),
          _book('长生', author: '作者乙', sourceUrl: 'b'),
          _book('长生', author: '', sourceUrl: 'c'),
        ],
        weight: _weight,
      );
      expect(groups.length, 3, reason: '存在两个不同非空作者组时，空作者不并入任何一方');
      expect(groups.containsKey('长生|'), isTrue);
      expect(groups['长生|']!.items.single.sourceUrl, 'c');
      expect(groups['长生|甲']!.items.single.sourceUrl, 'a');
      expect(groups['长生|乙']!.items.single.sourceUrl, 'b');
    });

    test('空作者先到、随后出现两个不同作者 -> 非空作者永不互并，且不误吞第二作者', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(groups, [_book('长生', sourceUrl: 'e')], weight: _weight);
      mergeSearchBooks(
        groups,
        [_book('长生', author: '作者甲', sourceUrl: 'a')],
        weight: _weight,
      );
      mergeSearchBooks(
        groups,
        [_book('长生', author: '作者乙', sourceUrl: 'b')],
        weight: _weight,
      );
      expect(groups.length, 2);
      expect(
        groups['长生|甲']!.items.map((b) => b.sourceUrl),
        containsAll(['a', 'e']),
      );
      expect(groups['长生|乙']!.items.single.sourceUrl, 'b');
      expect(groups.containsKey('长生|'), isFalse);
    });

    test('迁移时空作者与带作者同源重复 -> 同源只留更富的一条', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [_book('书', sourceUrl: 'src-a', wordCount: '1万字')],
        weight: _weight,
      );
      mergeSearchBooks(
        groups,
        [
          _book('书', author: '甲', sourceUrl: 'src-a', wordCount: '50万字'),
          _book('书', author: '甲', sourceUrl: 'src-b'),
        ],
        weight: _weight,
      );
      expect(groups.length, 1);
      final items = groups.values.single.items;
      expect(items.length, 2);
      expect(
        items.firstWhere((b) => b.sourceUrl == 'src-a').wordCount,
        '50万字',
      );
    });

    test('作者归一化后相同仍视为同一作者；空作者可并入', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          _book('书', author: '甲', sourceUrl: 'a'),
          _book('书', author: '甲  ', sourceUrl: 'b'),
          _book('书', author: '', sourceUrl: 'c'),
        ],
        weight: _weight,
      );
      expect(groups.length, 1);
      expect(groups.values.single.items.length, 3);
    });

    test('SearchResultIndex：先显示空作者组，再收入唯一作者，增量排序后不残留旧卡', () {
      final idx = SearchResultIndex('同名书', reference: DateTime(2026, 12, 30));
      idx.add([
        _book('同名书', sourceUrl: 'https://fanqienovel.com', sourceName: '番茄'),
      ]);
      var list = idx.sorted(SearchSortMode.timeAsc);
      expect(list.length, 1);
      expect(list.single.author, '');

      idx.add([
        _book('同名书',
            author: '同一作者',
            sourceUrl: 'https://www.qimao.com',
            sourceName: '七猫',
            lastChapter: '第10章'),
      ]);
      list = idx.sorted(SearchSortMode.timeAsc);
      expect(idx.length, 1, reason: '空组应被升级合并而非多出一组');
      expect(list.length, 1, reason: '旧缓存里的空作者组不能残留成第二张卡');
      expect(list.single.author, '同一作者');
      expect(list.single.items.length, 2);
      expect(list.single.items.first.sourceUrl, 'https://fanqienovel.com',
          reason: '迁移后仍按权重降序：番茄 > 七猫');
    });

    test('SearchResultIndex：多作者时空作者不猜（保持独立空组）', () {
      final idx = SearchResultIndex('长生', reference: DateTime(2026, 12, 30));
      idx.add([
        _book('长生', author: '作者甲', sourceUrl: 'a'),
        _book('长生', author: '作者乙', sourceUrl: 'b'),
      ]);
      idx.sorted(SearchSortMode.timeAsc);
      idx.add([_book('长生', author: '', sourceUrl: 'c')]);
      final list = idx.sorted(SearchSortMode.timeAsc);
      expect(list.length, 3);
      // cleanSearchAuthor 会去掉作者字段开头的「作者」前缀，展示名为「甲」「乙」。
      expect(list.map((g) => g.author).toList(), unorderedEquals(['', '甲', '乙']));
    });
  });
}
