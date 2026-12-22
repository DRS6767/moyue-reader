import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/cache_revision.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

/// A3 第二次交付：缓存内容版本只在真的写 / 删缓存文件时自增；
/// 普通进度、元数据保存不会让设置页以为下载占用变了。
void main() {
  late Directory root;
  late AppState app;
  late Book book;
  late ShelfItem item;

  int rev() => cacheContentRevision.value;

  List<int> png(int n, int fill) =>
      [0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(n - 4, fill)];

  setUp(() async {
    resetCacheContentRevisionForTest();
    LitRepo.debugListFiles = () async => const <LitFile>[];
    root = await Directory.systemTemp.createTemp('maodie_cache_rev_');
    app = AppState();
    await app.init(root);
    await app.prepareCache();
    await app.prepareImageCache();
    await app.prepareComicCache();
    book = Book(
      name: '版本测试书',
      author: '作者',
      bookUrl: 'https://example.com/book/1',
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
    );
    await app.addToShelf(
      book,
      chapters: const [
        Chapter(name: '第一章', url: 'u0'),
        Chapter(name: '第二章', url: 'u1'),
      ],
      chapterCount: 2,
    );
    item = app.find(book)!;
  });

  tearDown(() async {
    LitRepo.debugListFiles = null;
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('只翻页 / 改书架元数据：版本不变', () async {
    final before = rev();
    await app.touch(book, chapterIndex: 1, pageIndex: 3);
    await app.save();
    await app.updateBookMeta(book.copyWith(author: '新作者'));
    await app.save();
    expect(rev(), before, reason: '进度和元数据不是缓存内容变化');
  });

  test('正文写入 / 单章清理 / 整本清理 / 按路径删除都会推进版本', () async {
    var before = rev();
    expect(await app.writeCached(item, 0, ['第一章', '正文']), isTrue);
    expect(rev(), before + 1, reason: '写入一章正文');

    before = rev();
    expect(
      await app.writeCachedGuarded(item, 1, ['第二章', '正文'], expectedVersion: app.cacheVersionOf(item, 1)),
      isTrue,
    );
    expect(rev(), before + 1, reason: '受保护的写入成功');

    before = rev();
    await app.clearChapterCache(item, 0);
    expect(rev(), before + 1, reason: '清一章缓存');

    before = rev();
    final dir = app.cacheDir!;
    final f = Directory(dir.path).listSync().whereType<File>().first;
    expect(await app.deleteCacheFiles([f.path]), 1);
    expect(rev(), before + 1, reason: '按路径删除');

    await app.writeCached(item, 0, ['第一章', '正文']);
    before = rev();
    await app.clearCache(item);
    expect(rev(), before + 1, reason: '清整本缓存');
  });

  test('图片章 / 漫画章节的写入与删除都会推进版本', () async {
    var before = rev();
    expect(await app.writeChapterImages(item, 0, [png(256, 1)]), isTrue);
    expect(rev(), before + 1, reason: '正文图片写入');

    before = rev();
    await app.clearChapterImages(item, 0);
    expect(rev(), before + 1, reason: '正文图片删除');

    before = rev();
    await app.writeCachedImages(item, 0, [png(256, 2), png(256, 3)]);
    expect(rev(), before + 1, reason: '漫画章节写入');

    before = rev();
    await app.clearComicCache(item, 0);
    expect(rev(), before + 1, reason: '漫画单话删除');

    await app.writeCachedImages(item, 1, [png(256, 4)]);
    final key = app.comicRoot!
        .listSync()
        .whereType<Directory>()
        .first
        .uri
        .pathSegments
        .lastWhere((s) => s.isNotEmpty);
    before = rev();
    await app.clearComicGroup(key);
    expect(rev(), before + 1, reason: '漫画整本目录删除');
  });

  test('Literature snapshot：删文件推进版本；复用快照不重复枚举；过期快照回退重新枚举', () async {
    var calls = 0;
    final srcDir = Directory('${root.path}/picked')..createSync(recursive: true);
    final src = File('${srcDir.path}/paper.txt')..writeAsStringSync('hello');
    final list = <LitFile>[
      LitFile(
        path: src.path,
        filename: 'paper.txt',
        bytes: 5,
        modifiedAt: 1,
        title: '',
        author: '',
        source: '',
        ext: 'txt',
      ),
    ];
    LitRepo.debugListFiles = () async {
      calls++;
      return list;
    };

    final snapRev = LitRepo.revision;
    var before = rev();
    final added = await app.syncLitShelf(snapshot: list, snapshotRevision: snapRev);
    expect(added, 1);
    expect(calls, 0, reason: '快照未过期时不重新枚举文献目录');
    expect(rev(), before + 1, reason: '文献搬入 files/lit 计入缓存');

    before = rev();
    final again = await app.syncLitShelf(snapshot: list, snapshotRevision: snapRev);
    expect(again, 0, reason: '已存在的不重复入库');
    expect(calls, 0);
    expect(rev(), before, reason: '没有新增时版本不变');

    // 期间另一个入口改了文献目录：旧快照作废，回退重新枚举
    final second = Directory('${root.path}/picked2')..createSync(recursive: true);
    final f2 = File('${second.path}/paper2.txt')..writeAsStringSync('world');
    list.add(
      LitFile(
        path: f2.path,
        filename: 'paper2.txt',
        bytes: 5,
        modifiedAt: 2,
        title: '第二篇',
        author: '',
        source: '',
        ext: 'txt',
      ),
    );
    LitRepo.debugMarkListChanged();
    final staleAdded = await app.syncLitShelf(snapshot: list..removeLast(), snapshotRevision: snapRev);
    expect(staleAdded, 0, reason: '旧快照只剩已入库的那篇');
    expect(calls, 1, reason: '快照过期后回退重新枚举一次');
  });

  test('文献删除推进版本', () async {
    final before = rev();
    final f = File('${root.path}/x.pdf')..writeAsStringSync('pdf');
    await LitRepo.instance.deleteFile(f.path);
    expect(await f.exists(), isFalse);
    expect(rev(), before + 1);
  });
}