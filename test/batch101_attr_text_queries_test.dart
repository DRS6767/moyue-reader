/// 批 101：all_attr_present / all_attr_or_text / all_first_text_self 编码，
/// 飞卢搜索、Z-Library、Anna's Archive 原生查询接线与 DOM 回落保留。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('新查询 op 与参数编码', () {
    const a = GoQuery.allAttrPresent('.x', 'href\u001fdata-href');
    expect(a.op, 'all_attr_present');
    expect(a.selector, '.x');
    expect(a.arg, 'href\u001fdata-href');
    const b = GoQuery.allAttrOrText('.x', 'title', '[slot="title"]');
    expect(b.op, 'all_attr_or_text');
    expect(b.arg, 'title\u001f[slot="title"]');
    const c = GoQuery.allFirstTextSelf('a.md5', 'h3');
    expect(c.op, 'all_first_text_self');
    expect(c.arg, 'h3');
  });

  test('飞卢搜索接入 8 路原生查询并保留 DOM 回落', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _falooSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _falooDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect('GoQuery.allFirstAttr('.allMatches(body).length, 4);
    expect(body, contains("GoQuery.allTextJoin('.TwoBox02_02', '.TwoBox02_09 a')"));
    expect(body, contains("GoQuery.allTextJoin('.TwoBox02_02', '.TwoBox02_06 a')"));
    expect(body, contains('lastJoined(nr[3][i])'));
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('Z-Library 新版与老版解析均走原生，保留 html.parse 回落', () {
    final s = File('lib/assistant/search/zlib_source.dart').readAsStringSync();
    expect(s, contains("GoQuery.allAttrPresent('z-bookcard', 'href\\u001fdata-href')"));
    expect(s, contains("GoQuery.allAttrOrText('z-bookcard', 'title', '[slot=\"title\"]')"));
    expect(s, contains("GoQuery.allAttrOrText('z-bookcard', 'author', '[slot=\"author\"]')"));
    expect(s, contains("GoQuery.allFirstAttr(\n        'div.resItemBox, div.book-item'"));
    expect(s, contains('final doc = html.parse(source);'));
  });

  test('Z-Library 新版命中保留 source=zlib（修复局部 id 遮蔽）', () {
    final s = File('lib/assistant/search/zlib_source.dart').readAsStringSync();
    expect('final bookId ='.allMatches(s).length, 2);
    expect(s, isNot(contains('id: id,')));
    expect('source: id,'.allMatches(s).length, 4);
  });

  test('Anna 解析走原生查询，保留 html.parse 回落', () {
    final s = File('lib/assistant/search/anna_source.dart').readAsStringSync();
    expect(s, contains("GoQuery.allAttr('a[href*=\"/md5/\"]', 'href')"));
    expect(s, contains("GoQuery.allFirstTextSelf('a[href*=\"/md5/\"]', 'h3')"));
    expect(s, contains("GoQuery.allText('a[href*=\"/md5/\"]')"));
    expect(s, contains('if (out.length >= 25) break;'));
    expect(s, contains('final doc = html.parse(source);'));
  });
}