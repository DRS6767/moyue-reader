/// C6：AI 抓书断点工作目录的恢复行为。
///
/// 重点钉住五条边界：新目录不枚举、已有目录只枚举一次并只读存在的章、
/// 万章不漏 10001、旧/不匹配元数据隔离而不是复用或删除、正式/临时写入失败
/// 不丢可恢复数据。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/novel_fetch_work_cache.dart';

List<NovelFetchChapterId> _toc(int n, {String prefix = 'u'}) => [
  for (var i = 0; i < n; i++)
    NovelFetchChapterId(name: '第 ${i + 1} 章', url: '$prefix$i'),
];

Future<NovelFetchWorkCache> _seed(
  Directory root, {
  required int chapters,
  String prefix = 'u',
  String key = 'web:src#book',
}) {
  return NovelFetchWorkCache.open(
    root: root,
    dirName: 'bookkey',
    key: key,
    title: '测试书',
    author: '作者',
    source: 'https://src.example',
    bookUrl: 'https://src.example/book/1',
    chapters: _toc(chapters, prefix: prefix),
  );
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('novel_fetch_cache_test_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('新建空目录跳过枚举；再次打开只枚举一次并跳过全部缺失章读取', () async {
    var lists = 0;
    var reads = 0;
    final cache = await NovelFetchWorkCache.open(
      root: root,
      dirName: 'bookkey',
      key: 'web:src#book',
      title: '测试书',
      author: '作者',
      source: 'https://src.example',
      bookUrl: 'https://src.example/book/1',
      chapters: _toc(40),
      listDir: (d) async {
        lists++;
        return d.list().toList();
      },
      readText: (f) async {
        reads++;
        return f.readAsString();
      },
    );
    expect(lists, 0, reason: '全新目录明确为空，不该扫盘');
    expect(reads, 0);
    expect(cache.availableIndexes, isEmpty);

    // 已有且元数据匹配的空目录：枚举一次，后续只读存在的章。
    var reopenedLists = 0;
    var chapterReads = 0;
    final reopened = await NovelFetchWorkCache.open(
      root: root,
      dirName: 'bookkey',
      key: 'web:src#book',
      title: '测试书',
      author: '作者',
      source: 'https://src.example',
      bookUrl: 'https://src.example/book/1',
      chapters: _toc(40),
      listDir: (d) async {
        reopenedLists++;
        return d.list().toList();
      },
      readText: (f) async {
        if (f.uri.pathSegments.last.startsWith('c_')) chapterReads++;
        return f.readAsString();
      },
    );
    expect(reopenedLists, 1);
    expect(reopened.availableIndexes, isEmpty);
    for (var i = 0; i < 40; i++) {
      expect(await reopened.readChapter(i), isNull);
    }
    expect(chapterReads, 0, reason: '不存在的章不能靠一次一次读文件试探');
  });

  test('已有目录只枚举一次，万章只读存在的章，10001 章的文件名不被漏掉', () async {
    // 先建出合法的 v2 meta.json
    await _seed(root, chapters: 10001);
    final dir = Directory('${root.path}/bookkey');
    final expectedFiles = <File>[
      for (var i = 0; i < 10000; i++)
        File('${dir.path}/${NovelFetchWorkCache.fileNameFor(i)}'),
      File('${dir.path}/c_10000.txt'),
      // 杂质：临时文件、非规范命名、越界章号、目录
      File('${dir.path}/c_0000.txt.tmp'),
      File('${dir.path}/c_00000.txt'),
      File('${dir.path}/c_99999.txt'),
      File('${dir.path}/notes.txt'),
    ];
    var listCalls = 0;
    var chapterReads = 0;
    final cache = await NovelFetchWorkCache.open(
      root: root,
      dirName: 'bookkey',
      key: 'web:src#book',
      title: '测试书',
      author: '作者',
      source: 'https://src.example',
      bookUrl: 'https://src.example/book/1',
      chapters: _toc(10001),
      listDir: (d) async {
        listCalls++;
        return expectedFiles;
      },
      readText: (f) async {
        final name = f.uri.pathSegments.last;
        if (name == 'meta.json') return f.readAsString();
        chapterReads++;
        return '正文 $name\n第二行';
      },
    );
    expect(listCalls, 1, reason: '只枚举一次，不能每章 try 文件');
    expect(cache.availableCount, 10001);
    expect(cache.availableIndexes.first, 0);
    expect(cache.availableIndexes.last, 10000);
    expect(cache.hasAvailable(10000), isTrue);

    final read = await cache.readChapter(10000);
    expect(read, ['正文 c_10000.txt', '第二行']);
    // 逐章读存在的 10001 章（不包含任何缺失试探）
    for (final i in cache.availableIndexes) {
      expect(await cache.readChapter(i), isNotNull);
    }
    expect(chapterReads, 10002); // 10001 次 + 上面那次 10000
  });

  test('非规范命名的临时文件、目录、越界章号不会进入续传', () async {
    await _seed(root, chapters: 5);
    final dir = Directory('${root.path}/bookkey');
    await File('${dir.path}/c_0000.txt').writeAsString('第一章\n正文');
    await File('${dir.path}/c_00000.txt').writeAsString('重复零填充');
    await File('${dir.path}/c_001.txt').writeAsString('宽度不够');
    await File('${dir.path}/c_0001.txt.tmp').writeAsString('临时文件');
    await File('${dir.path}/c_9999.txt').writeAsString('越界');
    await Directory('${dir.path}/c_0002.txt').create();

    final cache = await _seed(root, chapters: 5);
    expect(cache.availableIndexes, [0]);
    expect(await cache.readChapter(0), ['第一章', '正文']);
    expect(await cache.readChapter(1), isNull);
    expect(cache.availableCount, 1);
  });

  test('旧版仅章名元数据不可信：隔离旧进度并保留文件，不复用旧章', () async {
    final dir = Directory('${root.path}/bookkey');
    await dir.create(recursive: true);
    await File('${dir.path}/meta.json').writeAsString(
      jsonEncode({
        'title': '测试书',
        'author': '作者',
        'source': 'https://src.example',
        'at': 1,
        'chapters': ['第 1 章', '第 2 章'],
      }),
    );
    await File('${dir.path}/c_0000.txt').writeAsString('旧内容');

    final cache = await _seed(root, chapters: 2);
    expect(cache.availableIndexes, isEmpty);
    expect(await cache.readChapter(0), isNull);

    final stale = root
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.contains('.stale-'))
        .toList();
    expect(stale, hasLength(1), reason: '旧目录应改名隔离保留');
    expect(
      await File('${stale.single.path}/c_0000.txt').readAsString(),
      '旧内容',
    );
    expect(
      jsonDecode(await File('${dir.path}/meta.json').readAsString())['version'],
      2,
    );
  });

  test('目录章节 URL 变化视为不同目录：隔离旧进度，不把旧章套到新目录', () async {
    final first = await _seed(root, chapters: 2, prefix: 'old');
    expect(await first.writeChapter(0, ['旧正文']), isTrue);
    expect(first.availableIndexes, [0]);

    final changed = await _seed(root, chapters: 2, prefix: 'new');
    expect(changed.availableIndexes, isEmpty);
    expect(await changed.readChapter(0), isNull);
    final stale = root
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.contains('.stale-'))
        .toList();
    expect(stale, hasLength(1));
    expect(
      await File('${stale.single.path}/c_0000.txt').readAsString(),
      '旧正文',
    );
  });

  test('临时写入失败返回 false 不留脏索引；成功后可读回；清空目录', () async {
    var fail = true;
    final cache = await NovelFetchWorkCache.open(
      root: root,
      dirName: 'bookkey',
      key: 'web:src#book',
      title: '测试书',
      author: '作者',
      source: 'https://src.example',
      bookUrl: 'https://src.example/book/1',
      chapters: _toc(2),
      writeText: (f, text) async {
        if (fail && f.uri.pathSegments.last.startsWith('c_')) {
          throw const FileSystemException('磁盘满');
        }
        await f.writeAsString(text);
      },
    );
    expect(await cache.writeChapter(0, ['会失败']), isFalse);
    expect(cache.availableIndexes, isEmpty);

    fail = false;
    expect(await cache.writeChapter(0, ['第一章', '正文']), isTrue);
    expect(cache.availableIndexes, [0]);
    expect(await cache.readChapter(0), ['第一章', '正文']);

    await cache.drop();
    expect(await Directory('${root.path}/bookkey').exists(), isFalse);
  });

  test('枚举失败不能当成空目录：抛出错误且旧目录保留', () async {
    await _seed(root, chapters: 2);
    await expectLater(
      NovelFetchWorkCache.open(
        root: root,
        dirName: 'bookkey',
        key: 'web:src#book',
        title: '测试书',
        author: '作者',
        source: 'https://src.example',
        bookUrl: 'https://src.example/book/1',
        chapters: _toc(2),
        listDir: (d) async => throw const FileSystemException('权限不足'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await Directory('${root.path}/bookkey').exists(), isTrue);
  });
}