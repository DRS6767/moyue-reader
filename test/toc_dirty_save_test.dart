import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/atomic_io.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

/// 性能卡 D2：目录变更版本化，只写脏目录。
void main() {
  late Directory root;
  late AppState app;
  late Book book;
  final writes = <String>[];
  final writtenFiles = <File>[];

  const v1 = [
    Chapter(name: '第一章', url: 'https://e/0'),
    Chapter(name: '第二章', url: 'https://e/1'),
    Chapter(name: '第三章', url: 'https://e/2'),
  ];
  const v2 = [
    Chapter(name: '第一章', url: 'https://e/0'),
    Chapter(name: '第二章·改', url: 'https://e/1-new'),
    Chapter(name: '第三章', url: 'https://e/2'),
  ];
  const v3 = [
    Chapter(name: '第一章', url: 'https://e/0'),
    Chapter(name: '第二章·改二', url: 'https://e/1-new2'),
    Chapter(name: '第三章', url: 'https://e/2'),
  ];
  const v4 = [
    Chapter(name: '第一章', url: 'https://e/0'),
    Chapter(name: '第二章·终于', url: 'https://e/1-final'),
    Chapter(name: '第三章', url: 'https://e/2'),
  ];

  Future<void> recordWrite(File f, String text) async {
    writes.add(text);
    writtenFiles.add(f);
    await atomicWriteString(f, text);
  }

  Future<void> waitForWrites(int n) async {
    final sw = Stopwatch()..start();
    while (writes.length < n && sw.elapsedMilliseconds < 3000) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(writes.length, greaterThanOrEqualTo(n), reason: '等待写盘开始');
  }

  List<dynamic> readToc(File f) => jsonDecode(f.readAsStringSync()) as List;

  setUp(() async {
    writes.clear();
    writtenFiles.clear();
    LitRepo.debugListFiles = () async => const <LitFile>[];
    AppState.debugWriteToc = recordWrite;
    root = await Directory.systemTemp.createTemp('maodie_toc_dirty_');
    app = AppState();
    await app.init(root);
    book = Book(
      name: '目录版本测试书',
      author: '作者',
      bookUrl: 'https://example.com/book/toc',
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
    );
  });

  tearDown(() async {
    AppState.debugWriteToc = null;
    LitRepo.debugListFiles = null;
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('只翻页 / 改元数据：目录写入数为 0', () async {
    await app.addToShelf(book, chapters: v1);
    expect(writes.length, 1, reason: '加书时写一次目录');
    writes.clear();

    await app.touch(book, chapterIndex: 2, pageIndex: 5);
    await app.save();
    expect(writes, isEmpty, reason: '只翻页不写目录');

    await app.updateBookMeta(book.copyWith(author: '新作者'));
    await app.save();
    expect(writes, isEmpty, reason: '只改书架元数据不写目录');
  });

  test('中间章节改名 / 换 URL（长度首尾不变）也会重写；重启后读到新目录', () async {
    await app.addToShelf(book, chapters: v1);
    final tocFile = writtenFiles.last;
    expect(readToc(tocFile)[1]['name'], '第二章');
    writes.clear();

    // 旧实现按「长度|首 URL|尾 URL」签名，这份改动会被跳过
    await app.touch(book, chapters: v2);
    await app.save();
    expect(writes.length, 1, reason: '中间章节变了要重写');
    final saved = readToc(tocFile);
    expect(saved[1]['name'], '第二章·改');
    expect(saved[1]['url'], 'https://e/1-new');

    // 模拟重启：新 AppState 从磁盘恢复
    writes.clear();
    final app2 = AppState();
    await app2.init(root);
    final item = app2.find(book)!;
    expect(item.chapters, isEmpty, reason: '冷启动不带目录，用到再加载');
    final loaded = await app2.ensureToc(item);
    expect(loaded.chapters[1].name, '第二章·改');
    expect(loaded.chapters[1].url, 'https://e/1-new');
    // 刚从磁盘加载完标干净：再保存不重写目录
    await app2.save();
    expect(writes, isEmpty, reason: '加载已落盘目录后标为干净');
  });

  test('并发保存：旧写入完成不会把新版本标干净，最终落盘的是最新目录', () async {
    await app.addToShelf(book, chapters: v1);
    final tocFile = writtenFiles.last;
    writes.clear();

    final gate = Completer<void>();
    var first = true;
    AppState.debugWriteToc = (f, text) async {
      writes.add(text);
      if (first) {
        first = false;
        await gate.future;
      }
      await atomicWriteString(f, text);
    };

    await app.touch(book, chapters: v2);
    final s1 = app.save();
    await waitForWrites(1); // 第一发在写 v2 时被闸住

    await app.touch(book, chapters: v3);
    final s2 = app.save();
    gate.complete();
    await s1;
    await s2;

    expect(writes.length, 2, reason: '旧写入完成后还要补写最新版本');
    final saved = readToc(tocFile);
    expect(saved[1]['name'], '第二章·改二');
    expect(saved[1]['url'], 'https://e/1-new2');

    // 两轮都结束：已经干净，再保存不再写
    await app.save();
    expect(writes.length, 2);
  });

  test('写目录失败保持脏：不抛给调用方、下次保存重试，成功后才标干净', () async {
    await app.addToShelf(book, chapters: v1);
    final tocFile = writtenFiles.last;
    writes.clear();

    var failNext = true;
    AppState.debugWriteToc = (f, text) async {
      writes.add(text);
      if (failNext) {
        failNext = false;
        throw const FileSystemException('no space left on device');
      }
      await atomicWriteString(f, text);
    };

    await app.touch(book, chapters: v4);
    await app.save(); // 不应抛出
    expect(writes.length, 1);
    expect(readToc(tocFile)[1]['name'], '第二章', reason: '失败不覆盖旧文件');

    await app.save(); // 重试
    expect(writes.length, 2);
    expect(readToc(tocFile)[1]['name'], '第二章·终于');
    expect(readToc(tocFile)[1]['url'], 'https://e/1-final');

    await app.save(); // 成功后标干净
    expect(writes.length, 2);
  });
}