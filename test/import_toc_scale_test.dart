/// 入库侧「真实规模」回归：AI 抓 700+ 章 / 6 卷拼成一本 TXT 后，入库只剩第一卷。
///
/// 用户原话：「ai明明扒取了700多章，一共6卷，但是入库的只有第一卷的内容，
/// 入库的工具链有问题」。
///
/// 抓取器（`scrape_tools.dart`）拼 TXT 的格式是固定的：
///   第 1 行书名、第 2 行作者（可为空行）、空行；之后每章 = 章名 / 空行 / 正文 / 空行。
/// 所以章名一定是**独立一行**，这里按同样的格式造多组输入，全部走
/// `parseFile`（真实临时文件，不是 mock），断言入库后的章数。
///
/// 各组对应的硬伤：
///   1. 纯「第N章」+ 卷标题交替（6 卷 × 120 章 = 720）；
///   2. 章名超长（109 字，超过旧的 kTocMaxLineLength = 90）；
///   3. 章名混着卷号（`第五卷 207~xxx`）—— 卷规则会不会吞掉真章节；
///   4. 每章正文只有 30 字 —— 「近距命中」判据会不会把密集短章错误地排除；
///   5. 只有 `1~标题` 一种形态；
///   6. 正文里夹着别的章号引用；
///   7. 卷名独立成行 + 正常「第N章」（跨卷连续编号 1..720，正文写成「正文N」）；
///   8. 卷名独立成行 + 章号卷内重新计数（每卷都是第1章..第120章）；
///   9. 目录完全认不出 → 退化成 6000 字切块必须带说明；
///  10. 端到端：`importLocalFile` 的 message 必须带 ⚠️；
///  11. 有章被吞 → message 必须报出两个数字。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/native.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/importer.dart';

/// 一章的正文：默认 6 段、每段 50 字上下，和真书一样两章之间隔着几百字。
String _body(int i, {int repeat = 6}) => List.generate(
  repeat,
  (j) =>
      '这是第$i章的第$j段正文。他抬手挡住风声，脚下的石阶湿得发亮，'
      '远处有人在唤他的名字，青石巷子尽头那盏灯忽然亮了又暗下去。',
).join('\n');

/// 抓取器写 TXT 的同一套排版：书名 / 作者 / 空行 / (章名, 空行, 正文, 空行)*。
String _scrapedBook(List<({String name, String body})> chapters) {
  final buf = StringBuffer()
    ..writeln('测试之书')
    ..writeln('墨月')
    ..writeln();
  for (final c in chapters) {
    buf
      ..writeln(c.name)
      ..writeln()
      ..writeln(c.body)
      ..writeln();
  }
  return buf.toString();
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('import_scale_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<ImportedBook> importTxt(String name, String content) async {
    final f = File('${tmp.path}/$name')..writeAsStringSync(content);
    return parseFile(PickedFile(f.path, name));
  }

  /// 断言总章数，并把真实数字打出来 —— 报告里要能贴真实数。
  void expectChapters(ImportedBook b, int want, String tag) {
    // ignore: avoid_print
    print('[$tag] chapters=${b.chapterNames.length} want=$want '
        'first=${b.chapterNames.isEmpty ? '-' : b.chapterNames.first} '
        'last=${b.chapterNames.isEmpty ? '-' : b.chapterNames.last} '
        'tocNote=${b.tocNote?.replaceAll('\n', ' | ')}');
    expect(b.chapterNames.length, want, reason: '$tag: ${b.tocNote}');
  }

  test('1) 6 卷 × 120 章 = 720 章，卷标题独立成行 → 720 章（卷剥掉、章不丢）', () async {
    final buf = StringBuffer()
      ..writeln('测试之书')
      ..writeln('墨月')
      ..writeln();
    var n = 0;
    for (var v = 1; v <= 6; v++) {
      buf
        ..writeln('第$v卷 风起')
        ..writeln();
      for (var k = 0; k < 120; k++) {
        n++;
        buf
          ..writeln('第$n章 第$n 夜')
          ..writeln()
          ..writeln(_body(n))
          ..writeln();
      }
    }
    final b = await importTxt('六卷七百章.txt', buf.toString());
    expectChapters(b, 720, 'case1');
    expect(b.chapterNames.first, contains('第1章'));
    expect(b.chapterNames.last, contains('第720章'));
    // 卷标题不能被并进正文，也不能变成章
    expect(b.chapterNames.any((x) => x.contains('卷')), isFalse);
    expect(b.chapterBodies.any((x) => x.contains('风起')), isFalse);
  });

  test('2) 章名超长（第207章 + 90 个汉字，共 109 字）→ 仍认成 700 章', () async {
    final chapters = [
      for (var n = 1; n <= 700; n++)
        (name: '第$n章 ${'长标题占位文字' * 15}', body: _body(n)),
    ];
    expect(chapters.first.name.length, greaterThan(90));
    final b = await importTxt('超长章名.txt', _scrapedBook(chapters));
    expectChapters(b, 700, 'case2');
  });

  test('3) 章名混着卷号（第五卷 207~院长的亲笔信）→ 700 章，不被卷规则吞掉', () async {
    // 3a：700 章全是「卷号 + 章号 + ~标题」的形态
    final all = <({String name, String body})>[];
    for (var n = 1; n <= 700; n++) {
      final v = (n - 1) ~/ 120 + 1;
      all.add((name: '第$v卷 $n~院长的亲笔信', body: _body(n)));
    }
    final b1 = await importTxt('卷章混排a.txt', _scrapedBook(all));
    expectChapters(b1, 700, 'case3a');

    // 3b：第一卷是「第N章」、后面五卷是「第X卷 207~xxx」——
    // 这才是用户遇到的形态：卷规则吃掉后 5 卷，只剩第一卷。
    final mixed = <({String name, String body})>[];
    for (var n = 1; n <= 700; n++) {
      final v = (n - 1) ~/ 120 + 1;
      mixed.add((
        name: v == 1 ? '第$n章 第$n 夜' : '第$v卷 $n~院长的亲笔信',
        body: _body(n),
      ));
    }
    final b2 = await importTxt('卷章混排b.txt', _scrapedBook(mixed));
    expectChapters(b2, 700, 'case3b');
  });

  test('4) 每章正文只有 30 字（密集短章）→ 仍认成 700 章', () async {
    final chapters = [
      for (var n = 1; n <= 700; n++)
        (name: '第$n章 短', body: '只有三十个字的一段正文，他回头看了一眼就继续往前走。'),
    ];
    final b = await importTxt('短章.txt', _scrapedBook(chapters));
    expectChapters(b, 700, 'case4');
  });

  test('5) 只有「1~前世今生」形态 × 700 → 700 章', () async {
    final chapters = [
      for (var n = 1; n <= 700; n++) (name: '$n~前世今生', body: _body(n)),
    ];
    final b = await importTxt('编号加分隔符.txt', _scrapedBook(chapters));
    expectChapters(b, 700, 'case5');
  });

  test('6) 正文里夹着别的章号引用 → 仍是 700 章', () async {
    final chapters = [
      for (var n = 1; n <= 700; n++)
        (
          name: '第$n章 第$n 夜',
          body:
              '他忽然想起第${(n % 700) + 1}章里写过的那些事，忍不住摇了摇头。\n'
              '${_body(n, repeat: 3)}',
        ),
    ];
    final b = await importTxt('正文夹章号.txt', _scrapedBook(chapters));
    expectChapters(b, 700, 'case6');
  });

  test('7) 卷名独立成行 + 第1..720章 → 720 章，且每章正文是它自己那段', () async {
    final buf = StringBuffer()
      ..writeln('测试之书')
      ..writeln('墨月')
      ..writeln();
    var n = 0;
    for (var v = 1; v <= 6; v++) {
      buf
        ..writeln('第$v卷 ${['龙城', '雪原', '归途', '长风', '暮色', '晨星'][v - 1]}')
        ..writeln();
      for (var k = 0; k < 120; k++) {
        n++;
        buf
          ..writeln('第$n章 标题$n')
          ..writeln()
          // 正文里埋一个唯一标记，验证「章不丢」之外还验证「正文不串」
          ..writeln('正文$n')
          ..writeln();
      }
    }
    final b = await importTxt('卷名独立.txt', buf.toString());
    expectChapters(b, 720, 'case7');
    expect(b.chapterNames.first, '第1章 标题1');
    expect(b.chapterNames.last, '第720章 标题720');
    // 正文归属：第 i 章（下标 +1）必须含「正文{i+1}」，且不含别的编号
    for (final i in [0, 119, 120, 599, 719]) {
      expect(
        b.chapterBodies[i],
        contains('正文${i + 1}'),
        reason: '第 ${i + 1} 章正文串了：${b.chapterBodies[i]}',
      );
      expect(b.chapterBodies[i].split('\n'), hasLength(1));
    }
  });

  test('8) 卷内重新计数（每卷都是第1章..第120章）→ 720 章，不去重', () async {
    final buf = StringBuffer()
      ..writeln('测试之书')
      ..writeln('墨月')
      ..writeln();
    for (var v = 1; v <= 6; v++) {
      buf
        ..writeln('第$v卷 卷$v')
        ..writeln();
      for (var k = 1; k <= 120; k++) {
        buf
          ..writeln('第$k章 第$k 夜')
          ..writeln()
          ..writeln('正文$v-$k')
          ..writeln();
      }
    }
    final b = await importTxt('卷内重计.txt', buf.toString());
    expectChapters(b, 720, 'case8');
    // 六个「第1章」都必须在（没有按章名去重的逻辑）
    expect(b.chapterNames.where((x) => x == '第1章 第1 夜').length, 6);
    // 正文归属逐卷抽查
    expect(b.chapterBodies[0], contains('正文1-1'));
    expect(b.chapterBodies[119], contains('正文1-120'));
    expect(b.chapterBodies[120], contains('正文2-1'));
    expect(b.chapterBodies[719], contains('正文6-120'));
  });

  test('9) 退化成 6000 字切块时，tocNote 必须说明「不是真章节」', () async {
    // 700 个章名全部识别不出来（不是任何规则认得的写法）
    final chapters = [
      for (var n = 1; n <= 700; n++) (name: '无名标题 $n ✦✦', body: _body(n)),
    ];
    final b = await importTxt('无规则章名.txt', _scrapedBook(chapters));
    // ignore: avoid_print
    print('[case9] chapters=${b.chapterNames.length} tocNote=${b.tocNote}');
    expect(b.chapterNames.first, contains('部分'));
    expect(b.tocNote, contains('6000'));
    expect(b.tocNote, contains('audit_book_chapters'));
  });

  test('10) 端到端：importLocalFile 的 message 必须带着 ⚠️ 警告', () async {
    // 走完整入库链（parseFile → importParsed → saveLocalBook），
    // 验证「不静默」这条交付真的到了用户看得见的 message 上。
    final app = AppState();
    final appDir = Directory.systemTemp.createTempSync('import_app_');
    addTearDown(() => appDir.deleteSync(recursive: true));
    await app.init(appDir);
    await app.prepareLocalBooks();

    final chapters = [
      for (var n = 1; n <= 700; n++) (name: '无名标题 $n ✦✦', body: _body(n)),
    ];
    final f = File('${tmp.path}/无规则章名.txt')
      ..writeAsStringSync(_scrapedBook(chapters));
    final r = await app.importLocalFile(PickedFile(f.path, '无规则章名.txt'));
    // ignore: avoid_print
    print('[case10] message=${r.message}');
    expect(r.message, contains('⚠️'));
    expect(r.message, contains('6000'));
    expect(r.message, contains('audit_book_chapters'));
  });

  test('10b) 端到端：CBZ 漫画后台 isolate 解析并入架', () async {
    final app = AppState();
    final appDir = Directory.systemTemp.createTempSync('import_comic_');
    addTearDown(() => appDir.deleteSync(recursive: true));
    await app.init(appDir);
    await app.prepareLocalBooks();
    await app.prepareComicCache();

    final r = await app.importLocalFile(
      PickedFile('test/fixtures/测试漫画.cbz', '测试漫画.cbz'),
    );
    expect(r.message, contains('已导入漫画《测试漫画》'));
    expect(r.message, contains('3 话 / 9 页'));
    final item = app.find(r.book)!;
    expect(item.chapters.length, 3);
    final files = await app.readCachedImages(item, 0);
    expect(files!.length, 3);
    expect(await files.first.length(), greaterThan(0));
  });

  test('11) 只有第一卷有正文（其余 580 章空正文）→ message 必须报出两个数字', () async {
    // 用户报的症状的最直接复刻：700 个章名都在，但后 5 卷的正文全空 ——
    // 落库只剩 120 章，而书架上看着像一本正常的书。这条闸必须能把差值喊出来。
    final buf = StringBuffer()
      ..writeln('测试之书')
      ..writeln('墨月')
      ..writeln();
    var n = 0;
    for (var v = 1; v <= 6; v++) {
      for (var k = 0; k < 120; k++) {
        n++;
        buf
          ..writeln('第$n章 第$n 夜')
          ..writeln();
        if (v == 1) buf.writeln(_body(n));
        buf.writeln();
      }
    }
    final b = await importTxt('只有第一卷有正文.txt', buf.toString());
    // ignore: avoid_print
    print('[case11] chapters=${b.chapterNames.length} '
        'tocNote=${b.tocNote?.replaceAll('\n', ' | ')}');
    expect(b.chapterNames.length, 120);
    expect(b.tocNote, contains('章数对不上'));
    // 两个数字都要在：TXT 里看着像章名的行数 720，实际切出 120
    expect(b.tocNote, contains('720'));
    expect(b.tocNote, contains('120'));
  });
}