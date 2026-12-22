/// `shelfItemForKey` / `find` / `contains` 走的是惰性索引表（v1.23.86）。
///
/// 原来这三个都是线性扫 `shelf`，下载管理页每张卡片每帧都要扫一遍。
/// 换成索引后必须保证：增删改之后查到的**一定是当前**的条目，不能给旧引用。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_idx_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Book book(String name, String url) =>
      Book(name: name, bookUrl: url, sourceUrl: 'http://s', sourceName: 's');

  /// 与 `AppState._bookKey` 同算法（FNV-1a，64 位截断到 63 位）。
  String keyOf(String bookId) {
    var h = 0xcbf29ce484222325;
    for (final c in bookId.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return h.toRadixString(16);
  }

  test('加书后能按 bookKey / Book 查到，删书后立刻查不到', () async {
    final app = AppState();
    await app.init(dir);
    final b = book('甲', 'http://x/1');
    await app.addToShelf(b, chapterCount: 10);

    final key = keyOf(b.id);
    expect(app.shelfItemForKey(key)?.book.name, '甲');
    expect(app.find(b)?.book.name, '甲');
    expect(app.contains(b), isTrue);

    await app.removeFromShelf(b);
    expect(app.shelfItemForKey(key), isNull);
    expect(app.find(b), isNull);
    expect(app.contains(b), isFalse);
  });

  test('静默进度回写（touch notify:false）后索引不会给旧条目', () async {
    final app = AppState();
    await app.init(dir);
    final b = book('乙', 'http://x/2');
    await app.addToShelf(b, chapterCount: 20);

    // 先读一次，把索引建出来（缓存命中旧值）。
    expect(app.shelfItemForKey(keyOf(b.id))?.chapterIndex, 0);

    // 翻到第 7 章：走的是 `_saveSoonQuiet`，不发通知。
    await app.touch(b, chapterIndex: 7, notify: false);

    expect(app.shelfItemForKey(keyOf(b.id))?.chapterIndex, 7);
    expect(app.find(b)?.chapterIndex, 7);
  });

  test('同一本书只留第一条：重复 id 的条目不会顶掉原条目', () async {
    final app = AppState();
    await app.init(dir);
    final b = book('丙', 'http://x/3');
    await app.addToShelf(b, chapterCount: 5);
    // contains 拦住了重复添加，这里直接验证索引对重复 id 的处理口径。
    await app.addToShelf(book('丙-重复', 'http://x/3'), chapterCount: 5);

    expect(app.shelf.length, 1);
    expect(app.find(b)?.book.name, '丙');
  });
}
