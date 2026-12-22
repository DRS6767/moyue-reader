/// 批 105：正文段落清洗 `_tidy` 原生接线（`ArticleTidyNative` / `han_article_tidy`）
/// 与 Dart 回落语义回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/article_tidy_native.dart';
import 'package:moyue_reader/core/clean_rule.dart';

void main() {
  tearDown(() {
    ArticleTidyNative.debugTidyOverride = null;
    setUserCleanRules(const []);
  });

  test('han_article_tidy 源检查：Rust 导出、模块声明与 Dart 接线', () {
    final lib = File('tool/hanmap_rs/src/lib.rs').readAsStringSync();
    expect(lib, contains('pub mod article_tidy;'));
    final rs = File('tool/hanmap_rs/src/article_tidy.rs').readAsStringSync();
    expect(rs, contains('pub unsafe extern "C" fn han_article_tidy('));
    expect(rs, contains('fn clean_into(raw: &str'));
    expect(rs, contains('fn tidy_encoded(input: &str) -> Vec<u8>'));
    expect(rs, contains('fn keep(line: &str)'));
    expect(rs.contains('fn han_tidy_probe'), isFalse);
    final dart = File('lib/assistant/search/article_extractor.dart')
        .readAsStringSync();
    expect(dart, contains('if (userCleanRules.isEmpty) {'));
    expect(dart, contains('final native = ArticleTidyNative.tidy(input);'));
    final native = File('lib/assistant/search/article_tidy_native.dart')
        .readAsStringSync();
    expect(
      native,
      contains("lookupFunction<_TidyC, _TidyD>('han_article_tidy')"),
    );
    expect(native, contains("p.contains('\\u0000')"));
  });

  test('cleanBodyLines Dart 实现：面包屑、广告短行、页码、字数行、重复段落', () {
    const raw = '''
　　第一章 开始<br>
千白羽的小说站 &gt; 玄幻小说 &gt; 书名 &gt; 第一章<br>
清晨的阳光照进屋子，少年睁开了眼睛，这一天他终于等到了。<br>
手机用户请浏览 m.example.com 阅读，更优质的阅读体验。<br>
清晨的阳光照进屋子，少年睁开了眼睛，这一天他终于等到了。<br>
字数：3280<br>
他站起身来，推开门走了出去，外面的世界很大，他要去看看。<br>
第三百六十二章 如此厚颜无耻！ (第1/2)页<br>
（本章完）<br>
他站起身来，推开门走了出去，外面的世界很大，他要去看看。
''';
    expect(cleanBodyLines(raw), [
      '第一章 开始',
      '清晨的阳光照进屋子，少年睁开了眼睛，这一天他终于等到了。',
      '他站起身来，推开门走了出去，外面的世界很大，他要去看看。',
    ]);
  });

  test('空白折叠与全角空格：NBSP / U+3000 / 制表符', () {
    expect(
      cleanBodyLines('a\u00a0\u00a0b<br>\u3000\u3000c\t\td<br>\u3000\u3000'),
      ['a b', 'c d'],
    );
  });

  test('debugTidyOverride 生效：原生可用时直接采用原生输出', () {
    final calls = <List<String>>[];
    ArticleTidyNative.debugTidyOverride = (input) {
      calls.add(List<String>.from(input));
      return const ['原生结果'];
    };
    final out = cleanBodyLines('第一段正文内容<br>第二段正文内容');
    expect(out, ['原生结果']);
    expect(calls, hasLength(1));
    expect(calls.single, contains('第一段正文内容'));
  });

  test('debugTidyOverride 返回 null 或抛异常时回落 Dart 实现', () {
    ArticleTidyNative.debugTidyOverride = (_) => null;
    expect(cleanBodyLines('第一段正文内容'), ['第一段正文内容']);
    ArticleTidyNative.debugTidyOverride = (_) => throw StateError('boom');
    expect(cleanBodyLines('第一段正文内容'), ['第一段正文内容']);
  });

  test('存在用户清洗规则时不走原生，规则照常生效', () {
    var called = 0;
    ArticleTidyNative.debugTidyOverride = (_) {
      called++;
      return const ['不该出现'];
    };
    setUserCleanRules(const [CleanRule(pattern: r'^第\d+段', replacement: '段')]);
    final out = cleanBodyLines('第1段正文内容');
    expect(called, 0);
    expect(out, ['段正文内容']);
  });

  test('空输入与纯噪声输入', () {
    expect(cleanBodyLines(''), isEmpty);
    expect(cleanBodyLines('<br><br>目录<br>字数：12<br>——'), isEmpty);
  });
}
