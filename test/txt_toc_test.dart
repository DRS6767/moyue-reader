/// TXT 目录规则引擎的测试。
///
/// 规则表来自 Lumi_Books（Apache-2.0）的 `lumi_txt_toc_presets.json`，
/// 但这里验的是**我们的**行为：分层（强/弱）、间隔去重、卷的处理、
/// 以及「认不出时不瞎切」。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/native.dart';
import 'package:moyue_reader/data/importer.dart';
import 'package:moyue_reader/data/txt_toc.dart';

/// 造一段正文，保证两个标题之间有足够距离（> kTocNearLength = 100 字符）。
/// 太短的正文会让相邻标题落进「近距命中」，那是真实的判定逻辑，不是 bug ——
/// 所以测试数据必须像真书一样，两章之间隔着几百字。
String _body(String tag, [int repeat = 6]) =>
    List.generate(
      repeat,
      (i) => '这是$tag的第$i段正文，紫电青霜横过天际，他抬手挡住风声，'
          '脚下的石阶湿得发亮，远处有人在唤他的名字。',
    ).join('\n');

String _book(List<String> titles, {int bodyRepeat = 6}) {
  final buf = StringBuffer();
  for (var i = 0; i < titles.length; i++) {
    buf.writeln(titles[i]);
    buf.writeln(_body('${i + 1}', bodyRepeat));
    buf.writeln();
  }
  return buf.toString();
}

void main() {
  group('单行判定：十二种标题写法', () {
    const yes = [
      '第一章 山间来信',
      '第 12 章 夜行',
      '第二十三回 雪落',
      '第十二話 新しい朝',
      '第一百零五节 终局',
      '第二卷 星河',
      '序章 启程',
      '楔子',
      '尾声 归途',
      '番外 三日后',
      'Chapter IV A New Day',
      'Part II The Journey',
      '12. 林中小屋',
      '十二、晨光',
      '제12장 아침',
      '1~前世今生',
      '30～觉醒',
    ];

    for (final s in yes) {
      test('认成标题：$s', () {
        expect(looksLikeTocTitle(s), isTrue);
      });
    }

    const no = [
      '3.5米高的墙',
      '他说：第三章讲的是这个',
      '她走了。',
      '',
      '   ',
      // 符号类标题单行不认（见 TxtTocRule.singleLineSafe）：抓取器宁可补前缀，
      // 也不要把正文里带装饰符的句子原样写成章节。整本扫描时仍会认。
      '【远行】',
      '[Side Story]',
      '◆ 星光',
    ];

    for (final s in no) {
      test('不认成标题：${s.isEmpty ? '(空)' : s.substring(0, s.length.clamp(0, 20))}', () {
        expect(looksLikeTocTitle(s), isFalse);
      });
    }

    test('超长行不认：一行超过 90 字只可能是正文段落', () {
      expect(looksLikeTocTitle('第一章 ${'长' * 100}'), isFalse);
      expect(looksLikeTocTitle('第一章 ${'长' * 80}'), isTrue);
    });

    test('全角空格缩进的标题照认（中文 TXT 最常见）', () {
      expect(looksLikeTocTitle('\u3000\u3000第三章 雨夜'), isTrue);
    });

    test('裸数字默认关掉：页码和数据行不该成为章节', () {
      expect(looksLikeTocTitle('2024'), isFalse);
      final t = TxtTocRules.builtin.firstWhere((r) => r.id == 'bare_number');
      expect(t.enabledByDefault, isFalse);
    });
  });

  group('整本扫描：强规则一轮定案', () {
    test('中文书：五章全认出，且不用弱规则', () {
      final text = _book([
        '第一章 山间来信',
        '第二章 老屋',
        '第三章 雨夜',
        '第四章 归途',
        '第五章 春天',
      ]);
      final scan = scanToc(text.split('\n'));
      expect(scan.ok, isTrue);
      expect(scan.chapterCount, 5);
      expect(scan.weakUsed, isFalse);
      expect(scan.ruleIds, contains('cn_chapter'));
      expect(scan.hits, greaterThanOrEqualTo(5));
    });

    test('弱规则书：强规则零命中时才启用，且要求 ≥8 章', () {
      final text = _book([
        '1. 出发',
        '2. 渡河',
        '3. 山洞',
        '4. 守夜',
        '5. 破晓',
        '6. 集市',
        '7. 争执',
        '8. 离别',
        '9. 长路',
        '10. 到家',
      ]);
      final scan = scanToc(text.split('\n'));
      expect(scan.ok, isTrue);
      expect(scan.weakUsed, isTrue);
      expect(scan.ruleIds, contains('ar_dot'));
      expect(scan.chapterCount, 10);
    });

    test('弱规则只认出 3 章 → 拒绝（阈值 8），不当成目录', () {
      final text = _book(['1. 出发', '2. 渡河', '3. 山洞']);
      final scan = scanToc(text.split('\n'));
      expect(scan.ok, isFalse);
      expect(scan.note, isNotNull);
    });
  });

  group('整本扫描：符号类标题', () {
    test('八条以上 【xxx】 标题能认出（单行判定不认，整本认）', () {
      final text = _book([for (var i = 1; i <= 10; i++) '【第$i 幕】']);
      final scan = scanToc(text.split('\n'));
      expect(scan.ok, isTrue);
      expect(scan.chapterCount, 10);
      expect(scan.ruleIds, contains('bracket'));
    });
  });

  group('间隔去重：正文里的章节号不算标题', () {
    test('顶部「最新章节」紧排 10 条 → 判为近距命中，不认', () {
      // 模拟站点顶部预览块：十行标题紧挨着，中间没有正文
      final buf = StringBuffer()
        ..writeln('最新章节')
        ..writeln('第十章 风雪')
        ..writeln('第九章 夜行')
        ..writeln('第八章 断桥')
        ..writeln('第七章 旧信')
        ..writeln('第六章 重逢')
        ..writeln('第五章 春分')
        ..writeln('第四章 逆流')
        ..writeln('第三章 归人')
        ..writeln('第二章 长夜')
        ..writeln('第一章 起点');

      final scan = scanToc(buf.toString().split('\n'));
      expect(scan.ok, isFalse, reason: '紧排的预览块不该被当成目录');
    });

    test('正文里提到「第三章」但标题本身完整 → 只算标题', () {
      final buf = StringBuffer();
      for (var i = 1; i <= 6; i++) {
        buf.writeln('第$i章 标题$i');
        buf.writeln('正文开始。他想起第三章里写过的那些事，忍不住摇头。');
        buf.writeln(_body('$i', 4));
        buf.writeln();
      }
      final scan = scanToc(buf.toString().split('\n'));
      expect(scan.chapterCount, 6);
      // 正文里的「第三章」以「正」开头，整行匹配进不来 —— 近距命中应为 0
      expect(scan.closeHits, 0);
    });
  });

  group('卷的处理', () {
    test('有 ≥2 章时，卷标题不进 headings 的章（由调用方剥掉那一行）', () {
      final text = _book([
        '第一卷 少年',
        '第一章 起点',
        '第二章 远行',
        '第二卷 江湖',
        '第三章 酒楼',
        '第四章 刀',
      ]);
      final scan = scanToc(text.split('\n'));
      expect(scan.chapterCount, 4);
      expect(scan.volumeCount, 2);
      expect(scan.ruleIds, containsAll(['cn_chapter', 'cn_volume']));
    });

    test('全书只有卷、没有章：卷降级当章用（chapterCount=0）', () {
      final text = _book(['第一卷 少年', '第二卷 江湖', '第三卷 归途']);
      final scan = scanToc(text.split('\n'));
      expect(scan.chapterCount, 0);
      expect(scan.volumeCount, 3);
      // 调用方据此把卷当章切
      expect(scan.chapterCount >= 2, isFalse);
      expect(scan.headings.length, 3);
    });
  });

  group('关掉的规则不生效', () {
    test('关掉 cn_chapter 后，第X章 认不出来', () {
      final text = _book(['第一章 甲', '第二章 乙', '第三章 丙']);
      final scan = scanToc(
        text.split('\n'),
        disabledIds: {...TxtTocRules.defaultDisabled, 'cn_chapter'},
      );
      expect(scan.ok, isFalse);
    });
  });

  group('中文数字', () {
    test('常见章节号', () {
      expect(cnNumber('一'), 1);
      expect(cnNumber('十'), 10);
      expect(cnNumber('十二'), 12);
      expect(cnNumber('二十'), 20);
      expect(cnNumber('二十三'), 23);
      expect(cnNumber('一百'), 100);
      expect(cnNumber('一百零五'), 105);
      expect(cnNumber('两千三百'), 2300);
      expect(cnNumber('一二三'), 123);
    });
  });

  group('「第X节课」不是章节（真书里的量词误判）', () {
    // 症状：正文段落「第一节课是诗词课，老师……」被 cn_chapter 的 `[…节…]`
    // 命中，把一整章正文劈成两半 —— 前半落成假章「第一节课是诗词课…」，
    // 后半顶替真章。实测一本 3.8MB 的书里出现 3 次。
    test('单行不认：第一节课…', () {
      expect(looksLikeTocTitle('第一节课是诗词课，老师是一位佝偻老头子。'), isFalse);
      expect(
        looksLikeTocTitle('第一节课就当着所有学员的面说他们选的这个术魂没前途。'),
        isFalse,
      );
    });

    test('合法的「第X节」仍认', () {
      expect(looksLikeTocTitle('第一百零五节 终局'), isTrue);
      expect(looksLikeTocTitle('第三节 出发'), isTrue);
      // 节后面紧跟标点/空格也要认（只排「课」这一个量词）
      expect(looksLikeTocTitle('第3节：夜行'), isTrue);
    });

    test('整本扫描：正文里的「第一节课…」不产生假章', () {
      final buf = StringBuffer();
      for (var i = 1; i <= 6; i++) {
        buf.writeln('$i~第$i夜');
        buf.writeln(_body('$i', 4));
        buf.writeln('第一节课是诗词课，老师是一位戴着老花眼镜的佝偻老头子。');
        buf.writeln(_body('$i-散文', 3));
        buf.writeln();
      }
      final scan = scanToc(buf.toString().split('\n'));
      expect(scan.chapterCount, 6, reason: '「第一节课…」不该被当成章');
      expect(scan.headings.any((h) => h.title.startsWith('第一节课')), isFalse);
    });
  });

  group('导入集成：真的切成章', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('toc_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<ImportedBook> importTxt(String name, String content) async {
      final f = File('${tmp.path}/$name')..writeAsStringSync(content);
      return parseFile(PickedFile(f.path, name));
    }

    test('阿拉伯数字目录的书不再变成「第 1 部分」', () async {
      final text = _book([
        for (var i = 1; i <= 10; i++) '$i. 第$i 个地方',
      ]);
      final b = await importTxt('数字目录.txt', text);
      expect(b.count, 10);
      expect(b.chapterNames.first, '1. 第1 个地方');
      expect(b.chapterNames.any((n) => n.contains('部分')), isFalse);
      expect(b.tocNote, contains('10 章'));
    });

    test('卷标题被剥掉，不产生空壳章', () async {
      // 真实排版：卷标题紧贴下一章，中间没有正文
      final text = [
        '第一卷 少年',
        '第一章 起点',
        _body('1'),
        '',
        '第二章 远行',
        _body('2'),
        '',
        '第二卷 江湖',
        '第三章 酒楼',
        _body('3'),
      ].join('\n');
      final b = await importTxt('分卷.txt', text);
      expect(b.count, 3);
      expect(b.chapterNames, ['第一章 起点', '第二章 远行', '第三章 酒楼']);
      // 卷标题那一行不该出现在任何一章正文里
      expect(
        b.chapterBodies.any((x) => x.contains('第二卷 江湖')),
        isFalse,
      );
    });

    test('整本认不出 → 按字数切块，并给出说明', () async {
      // 没有任何标题，只有连续正文
      final text = List.generate(3000, (i) => '第$i行，这一段完全没有章节结构。').join('\n');
      final b = await importTxt('无目录.txt', text);
      expect(b.chapterNames.first, contains('部分'));
      expect(b.tocNote, contains('没认出'));
    });

    test('序章/楔子/尾声都进目录', () async {
      final text = _book(['楔子', '第一章 甲', '第二章 乙', '尾声 之后']);
      final b = await importTxt('序章书.txt', text);
      expect(b.count, 4);
      expect(b.chapterNames.first, '楔子');
      expect(b.chapterNames.last, '尾声 之后');
    });

    test('章首的「作者/更新时间/字数」元信息行被剥掉，不进正文', () async {
      // 书站导出的真实排版：章名 / 空行 / 元信息 / 空行 / 正文。
      final buf = StringBuffer();
      for (var i = 1; i <= 4; i++) {
        buf
          ..writeln('第$i章 标题$i')
          ..writeln()
          ..writeln('作者：漢唐歸來 更新时间：2024/12/2$i 19:04:53 字数：9959')
          ..writeln()
          ..writeln(_body('$i'))
          ..writeln();
      }
      final b = await importTxt('元信息.txt', buf.toString());
      expect(b.count, 4);
      for (final body in b.chapterBodies) {
        expect(
          body.contains('更新时间：'),
          isFalse,
          reason: '元信息行不该留在正文里：${body.substring(0, 40)}',
        );
        expect(body.startsWith('作者：'), isFalse);
      }
      // 正文本身没被削掉：每章仍有实际内容
      expect(b.chapterBodies.first.contains('紫电青霜'), isTrue);
    });

    test('正文里提到「作者：」但不是元信息行 → 不动', () async {
      final text = [
        '第1章 叙事',
        '',
        _body('1'),
        '他说：作者，你这一段写得不对。',
        _body('2'),
        '',
        '第2章 续',
        '',
        _body('3'),
      ].join('\n');
      final b = await importTxt('引用作者.txt', text);
      expect(b.count, 2);
      expect(b.chapterBodies.first.contains('作者，你这一段写得不对'), isTrue);
    });

    test('卷标题下面真有正文（作者公告）→ 不剥，内容不丢', () async {
      // `第一卷 上架感言` 被 cn_volume 认成卷，但它下面是一段公告正文，
      // 不是紧贴下一章 → 旧逻辑会把整段公告剥掉，内容凭空消失。
      final text = [
        '第一卷 风起',
        '',
        '第1章 起点',
        _body('1'),
        '',
        '第2章 远行',
        _body('2'),
        '',
        '第一卷 上架感言',
        '',
        '作者：漢唐歸來 更新时间：2025/1/31 21:02:01 字数：218',
        '',
        '这些天因为要准备上架，所以这三天都是单更，还请见谅。',
        '',
        '第3章 归途',
        _body('3'),
      ].join('\n');
      final b = await importTxt('公告不丢.txt', text);
      final flat = b.chapterBodies.join('\n');
      expect(flat.contains('这些天因为要准备上架'), isTrue, reason: '公告正文丢了');
      expect(b.chapterNames.any((n) => n.contains('上架感言')), isTrue);
      // 空壳卷（`第一卷 风起` 紧贴第1章）仍照旧剥掉
      expect(b.chapterNames.any((n) => n.trim() == '第一卷 风起'), isFalse);
      expect(b.chapterNames.where((n) => n.contains('第') && n.contains('章')),
          ['第1章 起点', '第2章 远行', '第3章 归途']);
    });
  });

  group('批 43：analyzeToc 与 scanToc / countChapterLikeLines 完全一致', () {
    void expectSameScan(TocScan got, TocScan exp, String label) {
      expect(got.ok, exp.ok, reason: '$label ok');
      expect(got.hits, exp.hits, reason: '$label hits');
      expect(got.closeHits, exp.closeHits, reason: '$label closeHits');
      expect(got.weakUsed, exp.weakUsed, reason: '$label weakUsed');
      expect(got.ruleIds, exp.ruleIds, reason: '$label ruleIds');
      expect(got.headings.length, exp.headings.length, reason: '$label length');
      for (var i = 0; i < exp.headings.length; i++) {
        expect(got.headings[i].line, exp.headings[i].line, reason: '$label #$i line');
        expect(got.headings[i].role, exp.headings[i].role, reason: '$label #$i role');
        expect(got.headings[i].ruleId, exp.headings[i].ruleId, reason: '$label #$i rule');
        expect(got.headings[i].title, exp.headings[i].title, reason: '$label #$i title');
      }
    }

    final strongBook = _book([
      '第一卷 星河',
      '第一章 山间来信',
      '第 12 章 夜行',
      '序章 启程',
      'Chapter IV A New Day',
      '第二卷 风暴',
      '第二章 归途',
      '第 13 章 破晓',
      '尾声 之后',
    ]);
    final weakBook = _book([
      '12. 林中小屋',
      '十二、晨光',
      '제12장 아침',
      '【远行】',
      '◆ 星光',
      '13. 渡河',
      '十三、山洞',
      '제13장 저녁',
      '【归途】',
      '◆ 余晖',
    ]);
    final cases = <(String, String)>[
      ('strong', strongBook),
      ('weak', weakBook),
      ('volume-mix', _book(['第五卷 207~院长的亲笔信', '第一章 起', '第五卷 12. 标题', '第二章 承', '第三章 转'])),
    ];
    final disabledSets = <Set<String>>[
      const {},
      {'bare_number'},
      {'cn_volume'},
      {'cn_chapter'},
      {'en_volume'},
      {'cn_volume', 'cn_chapter'},
      {'ar_dot', 'bracket', 'symbol'},
      {for (final r in TxtTocRules.builtin.where((r) => r.strong)) r.id},
    ];
    for (final (name, txt) in cases) {
      for (final disabled in disabledSets) {
        test('$name disabled=$disabled', () {
          final lines = txt.split('\n');
          final exp = scanToc(lines, disabledIds: disabled);
          final expLike = countChapterLikeLines(lines, disabledIds: disabled);
          final a = analyzeToc(lines, disabledIds: disabled);
          expectSameScan(a.scan, exp, '$name fallback');
          expect(a.likeCount, expLike, reason: '$name likeCount fallback');
          // 与传入 text（原生路径会走 han_toc_scan2；桌面测试走同一套合并逻辑）
          final b = analyzeToc(lines, text: txt, disabledIds: disabled);
          expectSameScan(b.scan, exp, '$name text');
          expect(b.likeCount, expLike, reason: '$name likeCount text');
        });
      }
    }
  });
}
