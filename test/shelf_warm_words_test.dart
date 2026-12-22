/// C4：书架只预热可见窗口的封面与字数，重复请求合并、字数分片且可续算。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('shelf_warm_words_test_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('封面预热：并发重复请求同一批 URL 只读一次盘，峰值并发不超过上限', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final urls = <String>[];
    for (var i = 0; i < 12; i++) {
      final f = File('${dir.path}/cover_$i.png');
      await f.writeAsBytes(png);
      urls.add('file://${f.path}');
    }
    final store = CoverStore.instance;
    store.resetWarmDebugForTest();
    final results = await Future.wait([
      store.warmFromDisk(urls),
      store.warmFromDisk(urls),
    ]);
    expect(results, [12, 12]);
    expect(store.debugWarmReads, 12, reason: '重复请求必须归并成一次读盘');
    expect(
      store.debugWarmPeak,
      lessThanOrEqualTo(CoverStore.parallel),
      reason: '预热并发不能超过 parallel',
    );
    for (final u in urls) {
      expect(store.peek(u), isNotNull);
    }
  });

  test('字数只补指定的可见窗口；同帧重复调用只扫描一次；再次调用只补新书', () async {
    final app = AppState();
    await app.init(dir);
    await app.prepareCache();
    final items = <ShelfItem>[];
    for (var i = 0; i < 3; i++) {
      final b = Book(
        name: '书$i',
        bookUrl: 'https://src.example/book/$i',
        sourceUrl: 'https://src.example',
        sourceName: '源',
      );
      final item = ShelfItem(
        book: b,
        chapters: [Chapter(name: '第 1 章', url: 'u$i')],
        chapterCount: 1,
      );
      app.shelf.add(item);
      expect(
        await app.writeCached(item, 0, [List.filled(600, '正').join()]),
        isTrue,
      );
      items.add(item);
    }
    final id0 = items[0].book.id;
    final id1 = items[1].book.id;
    final id2 = items[2].book.id;

    var sections = app.debugWordScanSections;
    final a = app.ensureWordCounts(onlyIds: [id0]);
    final b = app.ensureWordCounts(onlyIds: [id0]);
    await Future.wait([a, b]);
    expect(app.wordFallbackWan(items[0].book), isNotNull);
    expect(app.wordFallbackWan(items[1].book), isNull);
    expect(app.wordFallbackWan(items[2].book), isNull);
    expect(app.debugWordScanSections - sections, 1);

    // 滚到没算过的书：只补新窗口里的书，算过的书不再重复扫。
    await app.ensureWordCounts(onlyIds: [id1, id2]);
    expect(app.wordFallbackWan(items[1].book), isNotNull);
    expect(app.wordFallbackWan(items[2].book), isNotNull);
  });

  test('整架字数按每片 16 本时间片处理，结果分批通知，缓存后再次调用零扫描', () async {
    final app = AppState();
    await app.init(dir);
    await app.prepareCache();
    for (var i = 0; i < 40; i++) {
      final b = Book(
        name: '批量$i',
        bookUrl: 'https://src.example/batch/$i',
        sourceUrl: 'https://src.example',
        sourceName: '源',
      );
      final item = ShelfItem(
        book: b,
        chapters: [Chapter(name: '第 1 章', url: 'bu$i')],
        chapterCount: 1,
      );
      app.shelf.add(item);
      expect(
        await app.writeCached(item, 0, [List.filled(330, '字').join()]),
        isTrue,
      );
    }
    var notified = 0;
    app.addListener(() => notified++);
    app.debugWordScanSections = 0;
    await app.ensureWordCounts();
    expect(app.debugWordScanSections, 3, reason: '40 本按 16 本一片应为 3 片');
    expect(notified, greaterThanOrEqualTo(2));
    for (final it in app.shelf) {
      expect(app.wordFallbackWan(it.book), isNotNull, reason: it.book.name);
    }

    app.debugWordScanSections = 0;
    await app.ensureWordCounts();
    expect(app.debugWordScanSections, 0, reason: '结果已缓存，再次调用不应重扫');
  });
}