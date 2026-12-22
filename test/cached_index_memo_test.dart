import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/cache_revision.dart';
import 'package:moyue_reader/data/models.dart';

/// D1 遗留项：`cachedIndexSet` 整本口径的版本化 memo。
///
/// 口径：
/// - `only == null` 时按书键 memo，命中后不再枚举目录也不查文件长度；
/// - 版本由 [cacheContentRevision] + 该书缓存 epoch + 缓存目录路径组成，
///   写 / 删缓存后必须重新枚举看到最新结果；
/// - `only != null` 永不读 memo、永不写 memo（分享预检必须 0 枚举）；
/// - 返回集合是副本，调用方改动不会污染 memo。
void main() {
  late Directory root;
  late AppState app;
  late ShelfItem item;
  var listings = 0;
  var lengthChecks = 0;

  setUpAll(() {
    AppState.listChapterCache = (d) {
      listings++;
      return d.list();
    };
    AppState.chapterCacheLength = (f) {
      lengthChecks++;
      return f.length();
    };
  });

  tearDownAll(() {
    AppState.listChapterCache = AppState.listChapterCacheIo;
    AppState.chapterCacheLength = AppState.chapterCacheLengthIo;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('maodie_cached_idx_memo_');
    app = AppState();
    await app.init(root);
    await app.prepareCache();
    item = ShelfItem(
      book: const Book(
        name: 'memo 测试书',
        author: '测试作者',
        bookUrl: 'https://example.com/book/memo',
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
    listings = 0;
    lengthChecks = 0;
  });

  tearDown(() async {
    for (var i = 0; i < 6; i++) {
      try {
        if (!await root.exists()) break;
        await root.delete(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  test('整本口径第二次命中 memo：0 次列目录、0 次查长度', () async {
    expect(await app.cachedIndexSet(item), {0});
    expect(listings, 1);
    expect(lengthChecks, 1);

    final hitsBefore = app.cachedIndexMemoHits;
    listings = 0;
    lengthChecks = 0;
    expect(await app.cachedIndexSet(item), {0});
    expect(listings, 0);
    expect(lengthChecks, 0);
    expect(app.cachedIndexMemoHits, hitsBefore + 1);
  });

  test('内容版本变化（写缓存）后失效并看到新章节', () async {
    expect(await app.cachedIndexSet(item), {0});
    expect(await app.writeCached(item, 1, ['第二章', '正文']), isTrue);
    listings = 0;
    lengthChecks = 0;
    expect(await app.cachedIndexSet(item), {0, 1});
    expect(listings, 1);

    listings = 0;
    expect(await app.cachedIndexSet(item), {0, 1});
    expect(listings, 0);
  });

  test('仅版本自增也失效（外部清理缓存场景）', () async {
    expect(await app.cachedIndexSet(item), {0});
    final dir = app.cacheDir!;
    final mine = dir.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('0.txt'),
        );
    await mine.delete();
    markCacheContentChanged();
    listings = 0;
    lengthChecks = 0;
    expect(await app.cachedIndexSet(item), isEmpty);
    expect(listings, 1);
  });

  test('only != null 永不读写 memo：0 次列目录、命中数不变', () async {
    expect(await app.cachedIndexSet(item), {0});
    final hits = app.cachedIndexMemoHits;
    final misses = app.cachedIndexMemoMisses;

    listings = 0;
    lengthChecks = 0;
    expect(await app.cachedIndexSet(item, only: const [0]), {0});
    expect(listings, 0);
    expect(lengthChecks, 1);
    expect(app.cachedIndexMemoHits, hits);
    expect(app.cachedIndexMemoMisses, misses);
  });

  test('返回集合是副本：调用方改动不污染 memo', () async {
    final first = await app.cachedIndexSet(item);
    expect(first, {0});
    first.add(999);
    first.removeWhere((i) => i != 999);
    final second = await app.cachedIndexSet(item);
    expect(second, isNot(contains(999)));
    expect(second, contains(0));
  });

  test('本地书走范围分支，不碰缓存目录也不进 memo', () async {
    final local = ShelfItem(
      book: const Book(
        name: '本地书',
        author: '',
        bookUrl: 'local://memo_local',
        sourceUrl: 'local',
        sourceName: '本地',
      ),
      chapters: const [Chapter(name: '一', url: 'u0'), Chapter(name: '二', url: 'u1')],
      chapterCount: 2,
      chapterIndex: 0,
    );
    final hits = app.cachedIndexMemoHits;
    final misses = app.cachedIndexMemoMisses;
    listings = 0;
    lengthChecks = 0;
    expect(await app.cachedIndexSet(local), {0, 1});
    expect(await app.cachedIndexSet(local, only: const [1, 5, -1]), {1});
    expect(listings, 0);
    expect(lengthChecks, 0);
    expect(app.cachedIndexMemoHits, hits);
    expect(app.cachedIndexMemoMisses, misses);
  });
}