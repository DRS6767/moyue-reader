/// 批 93：`first_raw_text` 原生读取 `__NEXT_DATA__`、次元姬/起点/布谷接入与 qidianDetail 空 id 修复。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('GoQuery.firstRawText 编码为 first_raw_text 且无 arg', () {
    const q = GoQuery.firstRawText('script#__NEXT_DATA__');
    expect(q.op, 'first_raw_text');
    expect(q.selector, 'script#__NEXT_DATA__');
    expect(q.arg, '');
  });

  test('GoHtmlNative.query 在非 Android 环境安全回落 null', () {
    expect(
      GoHtmlNative.query(
        '<html><body><script id="__NEXT_DATA__">{"a":1}</script></body></html>',
        const [GoQuery.firstRawText('script#__NEXT_DATA__')],
      ),
      isNull,
    );
  });

  test('次元姬/起点/布谷接原生并保留回落', () {
    final src = File('lib/data/go_site_adapters.dart').readAsStringSync();

    String bodyOf(String startMarker, String endMarker) {
      final s = src.indexOf(startMarker);
      expect(s, isNonNegative, reason: '找不到 $startMarker');
      final e = src.indexOf(endMarker, s + startMarker.length);
      expect(e, isNonNegative, reason: '找不到 $endMarker');
      return src.substring(s, e);
    }

    final nextData = bodyOf(
      '({Map<String, dynamic>? data, Document? doc}) _nextDataFromBody(',
      'Future<Book> _ciyuanjiDetail(',
    );
    expect(nextData, contains('GoQuery.firstRawText('));
    expect(nextData, contains("GoQuery.firstRawText('script#__NEXT_DATA__')"));
    expect(nextData, contains('_nextData(doc)'));
    expect(nextData, contains('goDoc(body)'));

    const markers = <String, String>{
      '_ciyuanjiSearch': 'Future<List<Book>> _ciyuanjiSearch(',
      '_ciyuanjiDetail': 'Future<Book> _ciyuanjiDetail(',
      '_ciyuanjiToc': 'Future<List<Chapter>> _ciyuanjiToc(',
    };
    for (final e in markers.entries) {
      final b = bodyOf(e.value, '\nFuture<');
      expect(
        b,
        contains('_nextDataFromBody('),
        reason: '${e.key} 未走原生 NextData',
      );
    }

    final content = bodyOf(
      'Future<List<String>> _ciyuanjiContent(',
      '// 起点（qidian.go）',
    );
    expect(content, contains('GoHtmlNative.extract('));
    expect(content, contains('article[class*="chapter_article"]'));
    expect(content, contains('final doc = goDoc(body);'));

    final qd = bodyOf('Future<Book> _qidianDetail(', 'Future<List<Chapter>> _qidianToc(');
    expect(qd, contains("if (id.isEmpty) return book;"));
    expect(qd, contains('GoHtmlNative.query(body, const ['));
    expect(qd, contains("GoQuery.meta('og:novel:book_name')"));
    expect(qd, contains('final doc = goDoc(body);'));

    final bu = bodyOf('Future<List<Chapter>> _buguxsToc(', 'Future<List<String>> _buguxsContent(');
    expect(bu, contains('GoHtmlNative.links(body)'));
    expect(bu, contains("GoQuery.allAttr('option', 'value')"));
    expect(bu, contains('final doc = goDoc(body);'));
  });

  test('Rust 新增 first_raw_text 原始文本读取', () {
    final rule = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(rule, contains('fn go_raw_text_walk('));
    expect(rule, contains('"first_raw_text" =>'));
    expect(rule, contains('go_raw_text_walk(&doc, id)'));
    final extract = File('tool/hanmap_rs/src/go_extract.rs').readAsStringSync();
    expect(extract, contains('first_raw_text'));
  });
}