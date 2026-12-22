import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

ShelfItem _it(
  String name, {
  String author = '',
  int updatedAt = 0,
  int chapterIndex = 0,
  int total = 0,
  String sourceName = '测试源',
}) => ShelfItem(
  book: Book(
    name: name,
    author: author,
    bookUrl: 'http://x/$name',
    sourceUrl: 'http://src',
    sourceName: sourceName,
    // id 由 bookUrl + sourceUrl 派生，这里用 name 区分
  ),
  chapterIndex: chapterIndex,
  chapterCount: total,
  updatedAt: updatedAt,
);

void main() {
  group('命中判定', () {
    final book = ShelfItem(
      book: const Book(
        name: '三体',
        author: '刘慈欣',
        intro: '这是一本讲黑暗森林的书',
        bookUrl: 'http://x/1',
        sourceUrl: 'http://s',
        sourceName: '起点',
      ),
    );

    test('空查询命中一切', () {
      expect(shelfHit(book, ''), isTrue);
      expect(shelfHit(book, '   '), isTrue);
    });

    test('书名 / 作者 / 来源都能搜到', () {
      expect(shelfHit(book, '三体'), isTrue);
      expect(shelfHit(book, '刘慈欣'), isTrue);
      expect(shelfHit(book, '起点'), isTrue);
    });

    test('不搜简介（避免把「按书名找书」弄糊）', () {
      expect(shelfHit(book, '黑暗森林'), isFalse);
    });

    test('大小写不敏感', () {
      final en = ShelfItem(
        book: const Book(
          name: 'Kindle 使用指南',
          bookUrl: 'http://x/2',
          sourceUrl: 'http://s',
          sourceName: 'Amazon',
        ),
      );
      expect(shelfHit(en, 'kindle'), isTrue);
      expect(shelfHit(en, 'amazon'), isTrue);
      expect(shelfHit(en, 'AMAZON'), isTrue);
    });
  });

  group('排序', () {
    test('最近阅读：按 updatedAt 倒序', () {
      final list = [
        _it('A', updatedAt: 100),
        _it('B', updatedAt: 300),
        _it('C', updatedAt: 200),
      ];
      expect(arrangeShelf(list).map((e) => e.book.name), ['B', 'C', 'A']);
    });

    test('最近阅读：没读过（0）的一律沉底，且保持原相对顺序', () {
      final list = [
        _it('新读', updatedAt: 500),
        _it('没读1'),
        _it('没读2'),
        _it('早读', updatedAt: 100),
      ];
      expect(arrangeShelf(list).map((e) => e.book.name), [
        '新读',
        '早读',
        '没读1',
        '没读2',
      ]);
    });

    test('书名：中文按码位', () {
      final list = [_it('丙'), _it('甲'), _it('乙')];
      final sorted = arrangeShelf(
        list,
        sort: ShelfSort.title,
      ).map((e) => e.book.name).toList();
      // 码位：丙 0x4E19 / 乙 0x4E59 / 甲 0x7532
      expect(sorted, ['丙', '乙', '甲']);
    });

    test('作者：同作者再按书名', () {
      final list = [
        _it('Z', author: '张三'),
        _it('A', author: '张三'),
        _it('M', author: '李四'),
      ];
      // 码位：张 U+5F20 < 李 U+674E，所以「张三」整组在前；
      // 组内再按书名升序 → A、Z；最后才是李四的 M。
      expect(
        arrangeShelf(list, sort: ShelfSort.author).map((e) => e.book.name),
        ['A', 'Z', 'M'],
      );
    });

    test('书名完全相同时按 book.id 兜底，结果稳定', () {
      final a = ShelfItem(
        book: const Book(
          name: '同名',
          bookUrl: 'http://x/a',
          sourceUrl: 'http://s1',
          sourceName: 's1',
        ),
      );
      final b = ShelfItem(
        book: const Book(
          name: '同名',
          bookUrl: 'http://x/b',
          sourceUrl: 'http://s2',
          sourceName: 's2',
        ),
      );
      final r1 = arrangeShelf([
        a,
        b,
      ], sort: ShelfSort.title).map((e) => e.book.id).toList();
      final r2 = arrangeShelf([
        b,
        a,
      ], sort: ShelfSort.title).map((e) => e.book.id).toList();
      expect(r1, r2, reason: '换输入顺序结果必须一致，否则列表会抖');
    });

    test('进度：按百分比，不按绝对章数', () {
      final list = [
        _it('刚开 1/100', chapterIndex: 1, total: 100), // 1%
        _it('过半 5/10', chapterIndex: 5, total: 10), // 50%
        _it('快完 90/100', chapterIndex: 90, total: 100), // 90%
        _it('无目录', chapterIndex: 0, total: 0), // 0%
      ];
      expect(
        arrangeShelf(list, sort: ShelfSort.progress).map((e) => e.book.name),
        ['快完 90/100', '过半 5/10', '刚开 1/100', '无目录'],
      );
    });

    test('进度相同按 updatedAt 倒序', () {
      final list = [
        _it('旧', chapterIndex: 5, total: 10, updatedAt: 100),
        _it('新', chapterIndex: 5, total: 10, updatedAt: 200),
      ];
      expect(
        arrangeShelf(list, sort: ShelfSort.progress).map((e) => e.book.name),
        ['新', '旧'],
      );
    });
  });

  group('筛选 + 排序组合', () {
    test('先筛后排，筛掉的不会占位', () {
      final list = [
        _it('斗破 1', author: '天蚕土豆', updatedAt: 300),
        _it('三体', author: '刘慈欣', updatedAt: 200),
        _it('斗破 2', author: '天蚕土豆', updatedAt: 100),
      ];
      final r = arrangeShelf(list, sort: ShelfSort.recent, query: '斗破');
      expect(r.map((e) => e.book.name), ['斗破 1', '斗破 2']);
    });

    test('不改入参（全局 shelf 不能被就地排序）', () {
      final list = [_it('B', updatedAt: 1), _it('A', updatedAt: 9)];
      final before = list.map((e) => e.book.name).toList();
      arrangeShelf(list, sort: ShelfSort.title);
      expect(list.map((e) => e.book.name).toList(), before);
    });

    test('空书架返回空，不抛', () {
      expect(arrangeShelf(const [], sort: ShelfSort.progress), isEmpty);
    });
  });

  group('排序方式落盘 index', () {
    test('枚举顺序是契约，改了老配置就串', () {
      expect(ShelfSort.values.map((e) => e.name), [
        'recent',
        'title',
        'author',
        'progress',
        'updated',
      ]);
    });

    test('越界 index 回落到最近阅读', () {
      expect(shelfSortOf(-1), ShelfSort.recent);
      expect(shelfSortOf(99), ShelfSort.recent);
      expect(shelfSortOf(1), ShelfSort.title);
    });

    test('每种都有中文名', () {
      for (final s in ShelfSort.values) {
        expect(s.label.trim(), isNotEmpty);
      }
    });
  });
}
