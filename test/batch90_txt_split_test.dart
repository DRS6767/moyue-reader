import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/importer.dart';
import 'package:moyue_reader/data/txt_split.dart';
import 'package:moyue_reader/data/txt_split_native.dart';
import 'package:moyue_reader/data/txt_toc.dart';

void main() {
  test('tocRuleMask 与 builtin 下标/强规则/禁用集合一致', () {
    final all = tocRuleMask(disabledIds: const {});
    expect(all, (1 << TxtTocRules.builtin.length) - 1);
    final strong = tocRuleMask(disabledIds: const {}, strongOnly: true);
    var expectStrong = 0;
    var expectDef = 0;
    for (var i = 0; i < TxtTocRules.builtin.length; i++) {
      final r = TxtTocRules.builtin[i];
      if (r.strong) expectStrong |= 1 << i;
      if (!TxtTocRules.defaultDisabled.contains(r.id)) expectDef |= 1 << i;
    }
    expect(strong, expectStrong);
    expect(
      tocRuleMask(disabledIds: TxtTocRules.defaultDisabled),
      expectDef,
    );
    final disabled = tocRuleMask(disabledIds: const {'cn_chapter'});
    final idx = TxtTocRules.builtin.indexWhere((r) => r.id == 'cn_chapter');
    expect(disabled & (1 << idx), 0);
    expect(disabled, all & ~(1 << idx));
  });

  test('stripLeadingMeta 最多剥 3 行、短行且含两个关键词、不误伤正文', () {
    const meta = '作者：漢唐歸來 更新时间：2024/12/27 19:04:53 字数：9959';
    expect(stripLeadingMeta('$meta\n\n正文开始'), '正文开始');
    expect(
      stripLeadingMeta('$meta\n$meta\n$meta\n$meta\n正文'),
      '$meta\n正文',
    );
    // 只有一个关键词 → 不剥
    expect(stripLeadingMeta('作者：某某\n这段是正文'), '作者：某某\n这段是正文');
    // 超过 120 字 → 不剥
    final long = '$meta${'很长' * 70}';
    expect(stripLeadingMeta('$long\n正文'), '$long\n正文');
    // 中文冒号/带空格写法也算（需同时命中两个关键词 token）
    expect(
      stripLeadingMeta('作  者：某某 更新时间：2024 字数：1\n正文'),
      '正文',
    );
    // 开头连续空行跟首个 trimLeft 一起吃掉；用「元信息+空行」测 3 轮上限：
    // 第 4 条元信息不会被处理。
    expect(
      stripLeadingMeta('$meta\n\n$meta\n\n$meta\n\n$meta\n正文'),
      '$meta\n正文',
    );
    expect(stripLeadingMeta('\n\n\n$meta\n正文'), '正文');
  });

  test('splitTxtChaptersDart：前言 + 空卷丢弃 + 公告卷保留 + 元信息剥离', () {
    final b = StringBuffer()
      ..writeln('书名')
      ..writeln('简介：${'前言内容。' * 60}')
      ..writeln()
      ..writeln('第一卷 初入江湖')
      ..writeln();
    for (var i = 1; i <= 10; i++) {
      if (i == 4) {
        b
          ..writeln('第二卷 上架感言')
          ..writeln()
          ..writeln('作者公告正文，不是空卷，不能丢。')
          ..writeln();
      }
      b
        ..writeln('第$i章 风起')
        ..writeln()
        ..writeln('作者：甲 更新时间：2024/12/27 字数：9959')
        ..writeln()
        ..writeln('这是第$i章的正文。' * 20)
        ..writeln();
    }
    final r = splitTxtChaptersDart(
      b.toString(),
      disabledIds: TxtTocRules.defaultDisabled,
    );
    expect(r.ok, isTrue);
    expect(r.weakUsed, isFalse);
    expect(r.chapterCount, 10);
    expect(r.volumeCount, 2);
    expect(r.likeCount, 10);
    expect(r.names.length, r.bodies.length);
    // 前言 + 10 章 + 公告卷
    expect(r.names.length, 12);
    expect(r.names.first, '前言');
    expect(r.names, contains('第二卷 上架感言'));
    expect(r.bodies.any((x) => x.contains('不是空卷')), isTrue);
    expect(r.bodies.any((x) => x.startsWith('作者：')), isFalse);
    expect(r.bodies.any((x) => x.contains('更新时间：')), isFalse);
    // 1 个空卷被剥掉
    expect(r.dropped, 1);
    expect(r.ruleIds, contains('cn_chapter'));
    expect(r.ruleIds, contains('cn_volume'));
  });

  test('splitTxtChaptersDart：弱规则提示 / 不可用扫描 / 卷降级', () {
    const nums = ['一', '二', '三', '四', '五', '六', '七', '八', '九', '十'];
    final weak = StringBuffer();
    for (final n in nums) {
      weak
        ..writeln('$n、晨光微露')
        ..writeln()
        ..writeln('正文内容，风吹过长街。')
        ..writeln();
    }
    final r = splitTxtChaptersDart(
      weak.toString(),
      disabledIds: TxtTocRules.defaultDisabled,
    );
    expect(r.ok, isTrue);
    expect(r.weakUsed, isTrue);
    expect(r.chapterCount, 10);
    expect(r.note, '强规则没命中，改用弱规则认出 10 个章标题');

    final f = splitTxtChaptersDart(
      '没有章节标题的长文本。' * 80,
      disabledIds: TxtTocRules.defaultDisabled,
    );
    expect(f.ok, isFalse);
    expect(f.names, isEmpty);
    expect(f.bodies, isEmpty);
    expect(f.note, '没认出章节标题：整本按 6000 字切块');

    // 只有卷（且卷下没有正文行与卷标题本身区分）→ 卷降级当章；这里
    // 正文避开「第N卷」开头，确保被 promote 成章。
    final vol = StringBuffer();
    for (var i = 1; i <= 5; i++) {
      vol
        ..writeln('第$i卷 卷名$i')
        ..writeln()
        ..writeln('这一卷的正文内容，人物走过长街，雨声落在青石板上。')
        ..writeln();
    }
    final v = splitTxtChaptersDart(
      vol.toString(),
      disabledIds: TxtTocRules.defaultDisabled,
    );
    expect(v.ok, isTrue);
    expect(v.volumeCount, 5);
    expect(v.chapterCount, 0);
    expect(v.names.length, 5);
    expect(v.names.first, '第1卷 卷名1');
  });

  test('parseBytes 仍走完导入全流程（目录、元信息、章节名截断、警告）', () async {
    final b = StringBuffer()
      ..writeln('测试书')
      ..writeln('作者：测试作者')
      ..writeln();
    for (var i = 1; i <= 12; i++) {
      b
        ..writeln('第$i章 ${'长标题' * 30}')
        ..writeln()
        ..writeln('作者：测试作者 更新时间：2024/12/27 字数：9959')
        ..writeln()
        ..writeln('第$i章正文。' * 30)
        ..writeln();
    }
    final book = await parseBytes(
      Uint8List.fromList(utf8.encode(b.toString())),
      '测试书.txt',
    );
    expect(book.title, '测试书');
    expect(book.author, '测试作者');
    expect(book.chapterNames.length, 12);
    expect(book.chapterBodies.length, 12);
    expect(book.chapterNames.first.length, 60);
    expect(book.chapterNames.first, startsWith('第1章 '));
    expect(book.tocNote, contains('目录：12 章'));
    expect(book.tocNote, contains('规则'));
    expect(book.intro, isNotEmpty);
    expect(book.intro.length, lessThanOrEqualTo(120));
  });

  test('原生入口与回落接线完整，Windows 上原生入口安全返回 null', () {
    expect(splitTxtChaptersNative('第1章 测试\n正文', disabledIds: const {}), isNull);
    String read(String p) => File(p).readAsStringSync();
    final importer = read('lib/data/importer.dart');
    expect(importer, contains('splitTxtChaptersNative(text'));
    expect(importer, contains('splitTxtChaptersDart(text'));
    expect(importer, contains('parts.dropped'));
    expect(importer, isNot(contains('_stripLeadingMeta(')));
    expect(importer, isNot(contains('text.split(\'\\n\')')));
    final native = read('lib/data/txt_split_native.dart');
    expect(native, contains("lookupFunction<_SplitC, _SplitD>('han_txt_split')"));
    expect(native, contains('Platform.isAndroid'));
    expect(native, contains('return null;'));
  });

  test('批 90 顺带修复：AI 卡片打开用渲染会话 id 而非当前会话 id', () {
    final chat = File('lib/assistant/ui/chat_page.dart').readAsStringSync();
    expect(chat, contains("heroPrefix: 'ai-novel-\${s.id}'"));
    expect(chat, contains("heroPrefix: 'ai-manga-\${s.id}'"));
    expect(chat, contains('onOpen: (c) => _openNovelCard(c, s.id)'));
    expect(chat, contains('onOpen: (c) => _openMangaCard(c, s.id)'));
    expect(chat, contains("final heroPrefix = 'ai-novel-\$sessionId';"));
    expect(chat, contains("final heroPrefix = 'ai-manga-\$sessionId';"));
    expect(chat, isNot(contains("'ai-novel-\${_store.current?.id}'")));
    expect(chat, isNot(contains("'ai-manga-\${_store.current?.id}'")));
  });
}