/// 批 97：all_text_join / all_attr_join 查询编码、SF / 铅笔小说 / 轻小说文库
/// 搜索原生接线（含轻小说文库去重顺序修复）与 Crossref/GitHub 正则静态化。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/lit/github_source.dart';

void main() {
  test('GoQuery.allTextJoin / allAttrJoin 编码为带 US 分隔的 join op', () {
    const t = GoQuery.allTextJoin('ul', 'li:not(.Conjunction)');
    expect(t.op, 'all_text_join');
    expect(t.selector, 'ul');
    expect(t.arg, 'li:not(.Conjunction)');

    const a = GoQuery.allAttrJoin('ul', 'a[href]', 'href');
    expect(a.op, 'all_attr_join');
    expect(a.selector, 'ul');
    expect(a.arg, 'a[href]\u001fhref');
  });

  test('SF 搜索：原生 join 查询 + width:100% 过滤 + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('List<Book> sfParseSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _sfDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("GoQuery.allAttr('ul', 'style')"));
    expect(body, contains("GoQuery.allAttrJoin('ul', 'a[href]', 'href')"));
    expect(body, contains("GoQuery.allTextJoin('ul', 'a[href]')"));
    expect(body, contains("GoQuery.allTextJoin('ul', 'li:not(.Conjunction)')"));
    expect(
      body,
      contains("GoQuery.allFirstAttr('ul', '[class*=\"Conjunction\"] img', 'data-src')"),
    );
    expect(body, contains('final doc = goDoc(html);'));
    // 入口仍走 goFetch 后交给纯解析（原生优先），不直接内联 DOM。
    final call = s.indexOf('return sfParseSearch(src, r.body);');
    expect(call, greaterThan(-1));
    expect(call, lessThan(i));
  });

  test('铅笔小说搜索：p.line 原生 join + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _ltxswuSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _ltxswuDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("GoQuery.allAttrJoin('p.line', 'a', 'href')"));
    expect(body, contains("GoQuery.allTextJoin('p.line', 'a')"));
    expect(body, contains('final doc = goDoc(r.body);'));
  });

  test('轻小说文库搜索：td 原生 join，先校验书名再去重，保留 DOM 回落', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _wenku8Search(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _wenku8Detail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("GoQuery.allAttrJoin('table.grid td', 'a', 'href')"));
    expect(body, contains("GoQuery.allTextJoin('table.grid td', 'p')"));
    expect(
      body,
      contains("GoQuery.allFirstNearAttr('table.grid td', 'img', 'src')"),
    );
    expect(body, contains('if (id.isEmpty || name.isEmpty || !seen.add(id)) continue;'));
    expect(body, contains('final doc = goDoc(r.body);'));
  });

  test('笔趣阁分页搜索：dl 原生 join + 保留 DOM 回落', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _biqugePagedSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _biqugePagedDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("GoQuery.allAttrJoin('dl', 'h3 a', 'href')"));
    expect(body, contains("GoQuery.allTextJoin('dl', '[class*=\"book_other\"]')"));
    expect(body, contains("GoQuery.allFirstAttr('dl', 'img', 'src')"));
    expect(body, contains('final doc = goDoc(r.body);'));
  });

  test('GitHub 标题清洗保持行为且正则静态化', () {
    expect(GithubSource.titleOf('SICP_2nd-Edition.pdf'), 'SICP 2nd Edition');
    final s = File('lib/lit/github_source.dart').readAsStringSync();
    expect(s, contains('static final RegExp _kSepRe'));
    expect(s, isNot(contains("replaceAll(RegExp(r'[_-]+')")));
    final c = File('lib/lit/crossref_source.dart').readAsStringSync();
    expect(c, contains('static final RegExp _kWsRe'));
    expect(c, isNot(contains("replaceAll(RegExp(r'<[^>]+>')")));
  });
}