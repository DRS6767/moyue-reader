// 换源之后「书架条目原地迁移」的契约测试。
//
// 背景：`Book.id` 是 `'$sourceUrl|$bookUrl'`，换源后两个字段都变 → id 变 →
// `updateBookMeta` 的 `indexWhere` 直接 -1 返回。于是详情页里看着换好了，书架里
// 还是旧源那条坏记录，用户退出去再点进来又是「加载失败」。
//
// 这里锁住 `replaceBookEntry` 的五件事：位置不变、重复合并、进度 clamp、
// 不在书架返回 null、幂等。
//
// AppState 是普通的 ChangeNotifier（全局实例在 `main.dart` 的 `app`），
// 这里直接 new 一个：不调 `init()`，因此 `_dir == null`，`save()` / `clearCache()`
// 都是安全的空操作，不会落盘、不碰真实文件。

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

Book _book(
  String name, {
  String sourceUrl = 'https://old.com',
  String bookUrl = '/book/1',
  String author = '某作者',
}) => Book(
  name: name,
  author: author,
  bookUrl: bookUrl,
  sourceUrl: sourceUrl,
  sourceName: '源',
);

List<Chapter> _chapters(int n) => [
  for (var i = 0; i < n; i++) Chapter(name: '第${i + 1}章', url: '/c/$i'),
];

void main() {
  test('普通替换：位置不变、id 已变、条数不变、旧章节表清空', () async {
    final a = AppState();
    final first = _book('第一本', bookUrl: '/book/1');
    final old = _book('被换的书', bookUrl: '/book/2');
    final third = _book('第三本', bookUrl: '/book/3');
    a.shelf.addAll([
      ShelfItem(book: first, chapterCount: 10),
      ShelfItem(book: old, chapters: _chapters(100), chapterIndex: 50),
      ShelfItem(book: third, chapterCount: 10),
    ]);
    final oldId = old.id;

    final newBook = _book(
      '被换的书',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );
    final got = await a.replaceBookEntry(oldId, newBook);

    expect(got, isNotNull);
    expect(got!.book.id, newBook.id);
    expect(got.book.id, isNot(oldId));
    // 条数与**顺序**都没变 —— remove+add 会把书挪到末尾，用户以为书丢了。
    expect(a.shelf.length, 3);
    expect(
      a.shelf.map((e) => e.book.name).toList(),
      ['第一本', '被换的书', '第三本'],
    );
    expect(a.shelf[0].book.id, first.id);
    expect(a.shelf[1].book.id, newBook.id);
    expect(a.shelf[2].book.id, third.id);
    // 章节表属于老源：第 N 条 URL 已不是同一章，必须清空。
    expect(a.shelf[1].chapters, isEmpty);
  });

  test('重复合并：架上同时有 old 和 new → 只剩一条，且占 old 的位置', () async {
    final a = AppState();
    final first = _book('第一本', bookUrl: '/book/1');
    final old = _book('同一本', bookUrl: '/book/2');
    final newBook = _book(
      '同一本',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );
    a.shelf.addAll([
      ShelfItem(book: first),
      ShelfItem(book: old),
      ShelfItem(book: newBook),
    ]);

    final got = await a.replaceBookEntry(old.id, newBook);

    expect(got, isNotNull);
    expect(a.shelf.length, 2);
    expect(a.shelf.map((e) => e.book.id).toList(), [first.id, newBook.id]);
    // 位置：仍占 old 原来那一格（第 2 条），不是被挪到末尾/开头。
    expect(a.shelf[1].book.id, newBook.id);
  });

  test('重复合并（new 在 old 前面）：删掉靠前那条，结果仍停在 old 的格子', () async {
    final a = AppState();
    final first = _book('第一本', bookUrl: '/book/1');
    final newBook = _book(
      '同一本',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );
    final old = _book('同一本', bookUrl: '/book/2');
    a.shelf.addAll([
      ShelfItem(book: first),
      ShelfItem(book: newBook),
      ShelfItem(book: old),
    ]);

    await a.replaceBookEntry(old.id, newBook);

    expect(a.shelf.length, 2);
    expect(a.shelf.map((e) => e.book.id).toList(), [first.id, newBook.id]);
  });

  test('进度保留 + clamp：老进度 50，新条目只有 30 章 → ≤ 29', () async {
    final a = AppState();
    final old = _book('同一本', bookUrl: '/book/2');
    final newBook = _book(
      '同一本',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );
    a.shelf.addAll([
      // 老条目：读到第 50 章（0 基），共 100 章。
      ShelfItem(book: old, chapters: _chapters(100), chapterIndex: 50),
      // 用户以前自己换过源留下的那条：新源只有 30 章。
      ShelfItem(book: newBook, chapterCount: 30),
    ]);

    final got = await a.replaceBookEntry(old.id, newBook);

    expect(got, isNotNull);
    // 不清零（相对位置比「从头读」有用），但绝不越界。
    expect(got!.chapterIndex, lessThanOrEqualTo(29));
    expect(got.chapterIndex, 29);
    expect(got.chapterCount, 30);
  });

  test('没有重复条目时进度原样保留（上界取旧条目章节数）', () async {
    final a = AppState();
    final old = _book('被换的书', bookUrl: '/book/2');
    a.shelf.add(ShelfItem(book: old, chapters: _chapters(100), chapterIndex: 77));
    final newBook = _book(
      '被换的书',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );

    final got = await a.replaceBookEntry(old.id, newBook);

    expect(got!.chapterIndex, 77);
  });

  test('oldId 不在书架 → 返回 null，书架一字未变', () async {
    final a = AppState();
    final only = _book('唯一一本');
    a.shelf.add(ShelfItem(book: only));
    final before = a.shelf.map((e) => e.book.id).toList();

    final got = await a.replaceBookEntry(
      'https://nowhere.com|/book/999',
      _book('别的书', sourceUrl: 'https://x.com', bookUrl: '/book/9'),
    );

    expect(got, isNull);
    expect(a.shelf.length, before.length);
    expect(a.shelf.map((e) => e.book.id).toList(), before);
  });

  test('幂等：同一个 oldId 连调两次，第二次返回 null', () async {
    final a = AppState();
    final old = _book('被换的书', bookUrl: '/book/2');
    a.shelf.add(ShelfItem(book: old, chapters: _chapters(10)));
    final newBook = _book(
      '被换的书',
      sourceUrl: 'https://new.com',
      bookUrl: '/book/222',
    );

    final first = await a.replaceBookEntry(old.id, newBook);
    final second = await a.replaceBookEntry(old.id, newBook);

    expect(first, isNotNull);
    // 第一次已经把 id 换掉，旧 id 不再存在 → 第二次是「不在书架」。
    expect(second, isNull);
    expect(a.shelf.length, 1);
    expect(a.shelf.single.book.id, newBook.id);
  });
}
