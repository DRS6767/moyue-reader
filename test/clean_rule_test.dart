/// 用户自定义正文清洗规则。
///
/// 这组测试守三件事：
///   1. 规则真的删掉了该删的（不是「设置里看得见、抓书时没生效」）；
///   2. 关掉 / 写错的正则不会连累正文（宁可规则无效，不能整本书废掉）；
///   3. 存盘往返不丢规则 —— 用户手敲的正则丢了，等于白配。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/tools/scrape_tools.dart';
import 'package:moyue_reader/core/clean_rule.dart';
import 'package:moyue_reader/data/app_state.dart';

String _page(String body) => '<html><body><div id="content">$body</div></body></html>';

void main() {
  setUp(() => setUserCleanRules(const []));

  group('applyUserCleanRules', () {
    test('命中的部分被删掉', () {
      setUserCleanRules([
        CleanRule(pattern: r'记住本站[^\n]*'),
      ]);
      expect(
        applyUserCleanRules('请记住本站域名 www.x.com'),
        '请',
      );
    });

    test('可以替换成别的文字', () {
      setUserCleanRules([
        CleanRule(pattern: r'（第\d+更）', replacement: ''),
      ]);
      expect(applyUserCleanRules('他说完就走了（第3更）'), '他说完就走了');
    });

    test('关掉的规则不生效', () {
      setUserCleanRules([
        CleanRule(pattern: r'广告', enabled: false),
      ]);
      expect(applyUserCleanRules('这是广告'), '这是广告');
    });

    test('正则写错时跳过这一条，不抛异常', () {
      setUserCleanRules([
        CleanRule(pattern: '(未闭合'),
        CleanRule(pattern: r'广告'),
      ]);
      expect(applyUserCleanRules('这是广告'), '这是');
    });

    test('空规则表原样返回', () {
      expect(applyUserCleanRules('正文'), '正文');
    });

    test('cleanRuleError 认得出坏正则与空串', () {
      expect(cleanRuleError(''), isNotNull);
      expect(cleanRuleError('(未闭合'), isNotNull);
      expect(cleanRuleError(r'\d+'), isNull);
    });
  });

  group('接进正文抽取', () {
    test('extractArticle 把用户规则删掉的整行也丢掉', () {
      setUserCleanRules([
        CleanRule(pattern: r'^请记住本站.*$'),
      ]);
      final html = _page(
        '<p>${'他推开门走了进去，屋里没有人。' * 3}</p>'
        '<p>请记住本站域名 www.example.com</p>'
        '<p>${'桌上放着一封信，信封上没有署名。' * 3}</p>',
      );
      final art = extractArticle(html);
      expect(art.text, isNot(contains('请记住本站')));
      expect(art.text, contains('他推开门'));
    });

    test('规则把整段删空后那一行消失，不留空段', () {
      setUserCleanRules([CleanRule(pattern: r'^广告位$')]);
      final html = _page(
        '<p>${'正文第一段，讲的是一个人在路上走。' * 3}</p>'
        '<p>广告位</p>'
        '<p>${'正文第二段，讲的是他停下来看了看天。' * 3}</p>',
      );
      final art = extractArticle(html);
      expect(art.paragraphs.where((p) => p.isEmpty), isEmpty);
      expect(art.text, isNot(contains('广告位')));
    });

    test('cleanBodyLines 也走同一套规则（书源路径）', () {
      setUserCleanRules([CleanRule(pattern: r'【.*?】')]);
      final lines = cleanBodyLines('${'正文内容在这里。' * 6}<br>【求收藏】');
      expect(lines.join(), isNot(contains('【求收藏】')));
    });
  });

  group('补章参数 parseOnlyArg', () {
    test('单个章号', () {
      expect(parseOnlyArg('137'), {137});
    });

    test('区间（含两端）', () {
      expect(parseOnlyArg('137-140'), {137, 138, 139, 140});
    });

    test('逗号混写、全角逗号、空格都能拆', () {
      expect(parseOnlyArg('3, 5，7'), {3, 5, 7});
    });

    test('空串返回 null（按「不限」处理）', () {
      expect(parseOnlyArg(''), isNull);
      expect(parseOnlyArg('   '), isNull);
    });

    test('半截输入与非法片段忽略，不抛', () {
      // 「137-」这种半截区间不去猜它是不是「137 到结尾」——猜错就是悄悄
      // 补了一整本。宁可忽略，让调用方拿不到目标 → 走完整模式。
      expect(parseOnlyArg('137-'), isNull);
      expect(parseOnlyArg('abc'), isNull);
      expect(parseOnlyArg('5-3'), isNull);
    });

    test('区间超长时截断在 200 章（那是想全抓，不是补章）', () {
      final s = parseOnlyArg('1-9999')!;
      expect(s.length, 200);
      expect(s.contains(1), isTrue);
      expect(s.contains(201), isFalse);
    });
  });

  group('存盘往返', () {
    test('cleanRules 写进 JSON 再读回来一模一样', () {
      final s = ReaderSettings(
        cleanRules: const [
          CleanRule(pattern: r'广告', replacement: '', enabled: true),
          CleanRule(pattern: r'第\d+更', replacement: '（更新）', enabled: false),
        ],
      );
      final back = ReaderSettings.fromJson(s.toJson());
      expect(back.cleanRules.length, 2);
      expect(back.cleanRules[0].pattern, r'广告');
      expect(back.cleanRules[1].replacement, '（更新）');
      expect(back.cleanRules[1].enabled, false);
    });

    test('老配置没有 cleanRules 字段时给空表，不炸', () {
      final back = ReaderSettings.fromJson(const {'settingsVersion': 2});
      expect(back.cleanRules, isEmpty);
    });
  });
}
