/// 手工扒书落库链：ensure → 铺空壳 → 逐章写 → 补章 → 端到端模拟。
///
/// 覆盖用户要的核心场景：「进书架创建对应的章节数量，粘贴进第一章，再识别第二章、
/// 粘贴、以此往复」。证明 `ensureLocalBook` / `fillLocalChapterSlots` /
/// `setLocalChapter` 三个增量接口能真的把一章一章写进同一本书、写进 meta.json、
/// 并让章节表跟着变长。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';

void main() {
  late Directory dir;
  late AppState app;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_manual_');
    app = AppState();
    await app.init(dir);
    await app.prepareLocalBooks();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  String keyOf(String bookUrl) => bookUrl.replaceFirst('local://', '');
  Future<Map<String, dynamic>> readMeta(String key) async {
    final f = File('${dir.path}/local/$key/meta.json');
    return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
  }

  test('ensure → 铺 3 空壳 → 写第 1 章 → 再补第 3 章，章数与磁盘都对', () async {
    final book = await app.ensureLocalBook('测试手扒书', author: '无名氏');
    final key = keyOf(book.bookUrl);
    expect(book.name, '测试手扒书');
    expect(book.sourceUrl, 'manual');
    expect(book.isLocal, isTrue);

    // 先铺 3 章空壳
    await app.fillLocalChapterSlots(book, ['第1章 起', '第2章 承', '第3章 转']);
    var meta = await readMeta(key);
    expect((meta['chapters'] as List).length, 3);
    expect((meta['chapters'] as List)[0], '第1章 起');

    // 写第 1 章正文
    const body1 =
        '“这是第一章的正文。”他站在山顶上看着远处的云海，心里想着该怎么把这句话说完。'
        '风很大，吹起他的衣角，他却一动也不动。';
    await app.setLocalChapter(book, 0, '第1章 起', body1);
    final f0 = File('${dir.path}/local/$key/0.txt');
    expect(await f0.exists(), isTrue);
    expect(await f0.readAsString(), body1);

    // 再补第 3 章（index=2）
    const body3 =
        '第三章的正文来了。夜色渐深，街上只剩下一盏昏黄的路灯，照亮他脚下的青石板路。'
        '他推开门，屋里传来一阵熟悉的咳嗽声。';
    await app.setLocalChapter(book, 2, '第3章 转', body3);
    final f2 = File('${dir.path}/local/$key/2.txt');
    expect(await f2.readAsString(), body3);

    meta = await readMeta(key);
    expect((meta['chapters'] as List).length, 3);
    expect((meta['chapters'] as List)[2], '第3章 转');

    // 书架条目的章节表也跟着变长到 3
    final item = app.find(book);
    expect(item, isNotNull);
    expect(item!.totalChapters, 3);
  });

  test('ensureLocalBook 幂等：同名同来源再调一次，不新建目录也不多一本书', () async {
    final b1 = await app.ensureLocalBook('幂等书');
    final k1 = keyOf(b1.bookUrl);
    final b2 = await app.ensureLocalBook('幂等书');
    expect(b2.bookUrl, b1.bookUrl, reason: '同一个 key，不能 hash 出新目录');
    expect(keyOf(b2.bookUrl), k1);
    // 书架上只有一本
    final count = app.shelf.where((e) => e.book.name == '幂等书').length;
    expect(count, 1);
  });

  test('setLocalChapter 章号超出当前章数会自动补空壳，且章名可留空用占位名', () async {
    final book = await app.ensureLocalBook('自动补壳');
    final key = keyOf(book.bookUrl);
    // 直接写第 5 章（index=4），中间 0..3 应自动补成空壳
    const body =
        '直接写第五章。清晨的雾气还没散，街角的早点摊已经冒出了热气，老板熟练地翻着锅里的饼。'
        '他买了一个，边走边吃，热乎乎的。';
    await app.setLocalChapter(book, 4, '第5章', body);
    final meta = await readMeta(key);
    expect((meta['chapters'] as List).length, 5);
    expect((meta['chapters'] as List)[0], '第 1 章'); // 空壳占位名
    expect((meta['chapters'] as List)[4], '第5章');
    final f4 = File('${dir.path}/local/$key/4.txt');
    expect(await f4.readAsString(), body);
    // 中间空壳章不该有正文文件（空章不建 0 字节文件）
    expect(await File('${dir.path}/local/$key/3.txt').exists(), isFalse);
  });

  test('端到端：模拟 AI 抓了 3 章网页 → 逐章写入 → 书架上 3 章正文都正确', () async {
    // 模拟 web_article 抽出来的三章正文（彼此不同，长度都过 50）
    final pages = <(String, String)>[
      (
        '第一章 夜行',
        '“走吧。”他把斗篷的帽子往下压了压，率先迈进了雨里。雨点砸在青石板上，溅起一片片水花，'
            '远处的灯火在雨幕里晕成一团模糊的橙色。身后的人犹豫了一下，还是跟了上去。',
      ),
      (
        '第二章 灯火',
        '酒馆里很暖和，木柴在壁炉里噼啪作响。掌柜擦着杯子，抬眼打量进门的两人，'
            '“这样的鬼天气，二位也要赶路？”他把两杯热酒推了过来，酒面上浮着一层白气。',
      ),
      (
        '第三章 来客',
        '敲门声在半夜响起，一下，两下，不紧不慢。屋里的人全醒了，谁也没有动。'
            '门外的声音停了一会儿，然后是第三下，比前两下更重，像是用整只手拍在门板上。',
      ),
    ];

    // 1) AI 先建书，按目录铺 3 个空壳
    final book = await app.ensureLocalBook('手工扒的书', author: '某作者');
    await app.fillLocalChapterSlots(book, [for (final p in pages) p.$1]);

    // 2) 逐章写入（模拟「抓到一章 → manual_chapter_write(index=章号, ...)」）
    for (var i = 0; i < pages.length; i++) {
      await app.setLocalChapter(book, i, pages[i].$1, pages[i].$2);
    }

    // 3) 校验：书架上一本 3 章的书，每章正文正确
    final item = app.find(book);
    expect(item, isNotNull);
    expect(item!.totalChapters, 3);

    final key = keyOf(book.bookUrl);
    for (var i = 0; i < pages.length; i++) {
      final lines = await app.readLocalChapter(key, i);
      expect(lines.join('\n'), pages[i].$2, reason: '第 ${i + 1} 章正文对不上');
    }
    // meta 章名也正确
    final meta = await readMeta(key);
    expect((meta['chapters'] as List), ['第一章 夜行', '第二章 灯火', '第三章 来客']);
  });
}
