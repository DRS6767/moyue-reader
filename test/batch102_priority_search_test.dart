/// 批 102：all_first_text_priority / all_first_attr_priority 编码，
/// Bing 解析与漫画号搜索原生接线、DOM 回落，以及响应体 BytesBuilder 优化。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('优先级链式查询 op 与参数编码', () {
    const a = GoQuery.allFirstTextPriority('.card', '.a|.b');
    expect(a.op, 'all_first_text_priority');
    expect(a.selector, '.card');
    expect(a.arg, '.a|.b');
    const b = GoQuery.allFirstAttrPriority('.card', 'a.cover|h3 a', 'href');
    expect(b.op, 'all_first_attr_priority');
    expect(b.selector, '.card');
    expect(b.arg, 'a.cover|h3 a\u001fhref');
  });

  test('Bing 解析接入 3 路原生查询并保留 html.parse 回落', () {
    final s = File('lib/assistant/search/web_search.dart').readAsStringSync();
    final i = s.indexOf('static List<WebResult> parseBing(');
    expect(i, isNonNegative);
    final j = s.indexOf('static String _unwrapBing(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains('GoQuery.allFirstAttrPriority('));
    expect(body, contains("'.b_caption p|p'"));
    expect(body, contains('final doc = html.parse(source);'));
    expect(body, contains('_unwrapBing(native[0][i])'));
  });

  test('漫画号搜索接入 6 路原生查询并保留 DOM 回落', () {
    final s = File(
      'lib/manga/sources/manhuahao_comic_source.dart',
    ).readAsStringSync();
    final i = s.indexOf('List<MangaBrief> parseManhuahaoSearchHtml(');
    expect(i, isNonNegative);
    final j = s.indexOf('MangaDetail parseManhuahaoDetailHtml(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect('GoQuery.allFirstAttrPriority('.allMatches(body).length, 2);
    expect(body, contains('GoQuery.allFirstText(\'article.comic-card\', \'h3\')'));
    expect(body, contains('GoQuery.allFirstAttr(\'article.comic-card\', \'img\', \'data-src\')'));
    expect(body, contains('final doc = html_parser.parse(body);'));
  });

  test('网页抓取响应体改用 BytesBuilder 避免反复 addAll 拷贝', () {
    final s = File('lib/assistant/search/web_search.dart').readAsStringSync();
    expect(s, contains('final builder = BytesBuilder(copy: false);'));
    expect(s, contains('await res.forEach(builder.add)'));
    expect(s, isNot(contains('fold<List<int>>')));
  });
}