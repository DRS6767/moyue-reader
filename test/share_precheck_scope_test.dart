import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

/// A2：分享一章的预检不再枚举整个缓存目录。
///
/// 缓存目录里放 2 万个无关文件，量 [AppState.cachedIndexSet] 实际做了多少 I/O。
/// 「列目录 / 访问条目 / 查文件长度」三个计数来自 AppState 上可替换的 I/O
/// 入口，生产行为与真实文件系统一致。耗时只作记录，不作断言。
void main() {
  const unrelatedFiles = 20000;
  const samples = 30;

  late Directory root;
  late AppState app;
  late ShelfItem item;
  var listings = 0;
  var visited = 0;
  var lengthChecks = 0;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('maodie_precheck_');
    app = AppState();
    await app.init(root);
    await app.prepareCache();
    item = ShelfItem(
      book: const Book(
        name: '预检范围',
        author: '测试作者',
        bookUrl: 'https://example.com/book/1',
        sourceUrl: 'https://example.com',
        sourceName: '测试书源',
      ),
      chapters: const [
        Chapter(name: '第一章', url: 'u0'),
        Chapter(name: '第二章', url: 'u1'),
        Chapter(name: '第三章', url: 'u2'),
      ],
      chapterCount: 3,
      chapterIndex: 0,
    );
    // 走正式入口写一章，文件名规则变了测试也不用跟着改。
    expect(await app.writeCached(item, 0, ['第一章', '正文']), isTrue);
    final dir = app.cacheDir!;
    final mine = dir.listSync().single;
    final name = mine.path.split(Platform.pathSeparator).last;
    final prefix = name.substring(0, name.length - '0.txt'.length);
    // 第 2 章落了一个 0 字节文件：不算已缓存。
    File('${dir.path}/${prefix}2.txt').writeAsStringSync('');

    var batch = <Future<void>>[];
    for (var i = 0; i < unrelatedFiles; i++) {
      batch.add(File('${dir.path}/other_$i.txt').create());
      if (batch.length == 128) {
        await Future.wait(batch);
        batch = <Future<void>>[];
      }
    }
    if (batch.isNotEmpty) await Future.wait(batch);

    AppState.listChapterCache = (d) {
      listings++;
      return d.list().map((e) {
        visited++;
        return e;
      });
    };
    AppState.chapterCacheLength = (f) {
      lengthChecks++;
      return f.length();
    };
  });

  tearDownAll(() async {
    AppState.listChapterCache = AppState.listChapterCacheIo;
    AppState.chapterCacheLength = AppState.chapterCacheLengthIo;
    if (await root.exists()) await root.delete(recursive: true);
  });

  setUp(() {
    listings = 0;
    visited = 0;
    lengthChecks = 0;
  });

  test('对照：整本口径要枚举整个目录', () async {
    expect(await app.cachedIndexSet(item), {0});
    expect(listings, 1);
    // 2 万个无关文件 + 本书 2 个文件（正文、0 字节）
    expect(visited, unrelatedFiles + 2);
    expect(lengthChecks, 2);
  });

  test('只查一章：0 次列目录、0 个条目、1 次目标文件检查', () async {
    expect(await app.cachedIndexSet(item, only: const [0]), {0});
    expect(listings, 0);
    expect(visited, 0);
    expect(lengthChecks, 1);
  });

  test('目标缺失：同样不列目录，返回空', () async {
    expect(await app.cachedIndexSet(item, only: const [1]), isEmpty);
    expect(listings, 0);
    expect(lengthChecks, 1);
  });

  test('0 字节文件不算已缓存', () async {
    expect(await app.cachedIndexSet(item, only: const [2]), isEmpty);
    expect(listings, 0);
    expect(lengthChecks, 1);
  });

  test('32 章以内逐个查文件，不列目录', () async {
    final only = List<int>.generate(32, (i) => i % 3);
    expect(await app.cachedIndexSet(item, only: only), {0});
    expect(listings, 0);
    expect(lengthChecks, 32);
  });

  test('超过 32 章改为一次枚举后筛选', () async {
    final only = List<int>.generate(33, (i) => i % 3);
    expect(await app.cachedIndexSet(item, only: only), {0});
    expect(listings, 1);
    expect(visited, unrelatedFiles + 2);
  });

  test('本地书不碰缓存目录', () async {
    final local = ShelfItem(
      book: const Book(
        name: '本地书',
        author: '',
        bookUrl: 'local://local_book',
        sourceUrl: 'local',
        sourceName: '本地',
      ),
      chapters: const [Chapter(name: '一', url: 'u0')],
      chapterCount: 1,
      chapterIndex: 0,
    );
    expect(await app.cachedIndexSet(local, only: const [0, 5, -1]), {0});
    expect(listings, 0);
    expect(lengthChecks, 0);
  });

  test('越界与负数下标不抛错', () async {
    expect(await app.cachedIndexSet(item, only: const [-1, 99]), isEmpty);
    expect(listings, 0);
    expect(lengthChecks, 1);
  });

  test('耗时记录（交错各 30 次，只打印不断言）', () async {
    Future<Set<int>> whole() => app.cachedIndexSet(item);
    Future<Set<int>> one() => app.cachedIndexSet(item, only: const [0]);
    for (var i = 0; i < 5; i++) {
      await whole();
      await one();
    }
    final w = <int>[];
    final o = <int>[];
    for (var i = 0; i < samples; i++) {
      final sw = Stopwatch()..start();
      await whole();
      w.add(sw.elapsedMicroseconds);
      final sw2 = Stopwatch()..start();
      await one();
      o.add(sw2.elapsedMicroseconds);
    }
    w.sort();
    o.sort();
    int p(List<int> xs, double q) => xs[(xs.length * q).ceil() - 1];
    // ignore: avoid_print
    print(
      'PRECHECK_BENCH mode=local-debug dir=files:${unrelatedFiles + 2} '
      'samples=$samples '
      'whole_p50_us=${p(w, 0.5)} whole_p95_us=${p(w, 0.95)} '
      'only_p50_us=${p(o, 0.5)} only_p95_us=${p(o, 0.95)}',
    );
  });
}
