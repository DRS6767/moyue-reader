/// 导入写盘：并发、进度回调、空正文不建文件。
///
/// 这几条都很难在真机上肉眼验收（「导入好像快了点」），而写错的表现又很硬：
/// 少写一章就是阅读时少一章，进度回调乱序会让对话框上的数字往回跳。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;
  late AppState app;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_import_');
    app = AppState();
    await app.init(dir);
    await app.prepareLocalBooks();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<Directory> bookDir(String bookUrl) async {
    final key = bookUrl.replaceFirst('local://', '');
    return Directory('${dir.path}/local/$key');
  }

  Future<Book> save(
    List<String> names,
    List<String> bodies, {
    void Function(int done, int total)? onWrite,
  }) {
    return app.saveLocalBook(
      title: '测试书',
      author: '作者',
      chapterNames: names,
      chapterBodies: bodies,
      onWrite: onWrite,
    );
  }

  test('每一章都落成独立文件，内容与写进去的一致', () async {
    final bodies = [for (var i = 0; i < 100; i++) '第 $i 章的正文\n第二段'];
    final book = await save([for (var i = 0; i < 100; i++) '第 $i 章'], bodies);

    final d = await bookDir(book.bookUrl);
    for (var i = 0; i < 100; i++) {
      final f = File('${d.path}/$i.txt');
      expect(await f.exists(), isTrue, reason: '第 $i 章没写出来');
      expect(await f.readAsString(), bodies[i]);
    }
    // 元数据是这本书的提交点：章名表必须在
    final meta = jsonDecode(await File('${d.path}/meta.json').readAsString());
    expect(meta['title'], '测试书');
    expect((meta['chapters'] as List).length, 100);
    expect((meta['chapters'] as List)[99], '第 99 章');
  });

  test('进度：单调递增，最后一回调正好是 (总数, 总数)', () async {
    final seen = <(int, int)>[];
    await save(
      [for (var i = 0; i < 400; i++) '第 $i 章'],
      [for (var i = 0; i < 400; i++) '正文 $i'],
      onWrite: (done, total) => seen.add((done, total)),
    );

    expect(seen, isNotEmpty);
    expect(seen.last, (400, 400));
    expect(seen.every((e) => e.$2 == 400), isTrue, reason: '总数不该变');
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i].$1, greaterThan(seen[i - 1].$1), reason: '进度回跳了');
    }
    // 每 32 章一报 + 收尾一条：400 / 32 = 12 次 + 1 = 13 次
    expect(seen.length, 13);
  });

  test('不传 onWrite 也能写完（调用方不关心进度时不该崩）', () async {
    final book = await save(['第一章'], ['正文']);
    final d = await bookDir(book.bookUrl);
    expect(await File('${d.path}/0.txt').readAsString(), '正文');
  });

  test('空正文不建文件，但进度照常数到总数', () async {
    // 漫画就是这么落盘的：正文在图片缓存里，章节文件本来是 0 字节。
    final seen = <(int, int)>[];
    final book = await save(
      ['第 1 话', '第 2 话', '第 3 话'],
      ['', '', ''],
      onWrite: (done, total) => seen.add((done, total)),
    );
    final d = await bookDir(book.bookUrl);
    for (var i = 0; i < 3; i++) {
      expect(await File('${d.path}/$i.txt').exists(), isFalse);
    }
    expect(seen.last, (3, 3));
    // 正文读出来是空表（和「文件不存在」一致），不能抛
    expect(await app.readLocalChapter(
      book.bookUrl.replaceFirst('local://', ''),
      0,
    ), isEmpty);
  });

  test('读不存在的章节返回空表，不抛异常', () async {
    final book = await save(['第一章'], ['正文']);
    final key = book.bookUrl.replaceFirst('local://', '');
    expect(await app.readLocalChapter(key, 5), isEmpty);
    expect(await app.readLocalChapter(key, -1), isEmpty);
  });

  test('读回来的正文按行切开，空行被滤掉', () async {
    final book = await save(['第一章'], ['第一段\n\n第二段\n   \n第三段']);
    final key = book.bookUrl.replaceFirst('local://', '');
    expect(await app.readLocalChapter(key, 0), ['第一段', '第二段', '第三段']);
  });
}
