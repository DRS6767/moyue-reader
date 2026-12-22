/// 批 98：all_first_text_br 查询编码、刺猬猫 / ESJ 搜索原生接线与 Libgen
/// 搜索表原生查询（保留 DOM 回落）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/lit/libgen_source.dart';

void main() {
  test('GoQuery.allFirstTextBr 编码为 all_first_text_br', () {
    const q = GoQuery.allFirstTextBr('li[data-book-id]', 'div.desc');
    expect(q.op, 'all_first_text_br');
    expect(q.selector, 'li[data-book-id]');
    expect(q.arg, 'div.desc');
  });

  test('刺猬猫搜索：7 路原生查询 + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _ciweimaoSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _ciweimaoDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("GoQuery.allAttr('li[data-book-id]', 'data-book-id')"));
    expect(
      body,
      contains("GoQuery.allAttrJoin('li[data-book-id]', '.tit a', 'href')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstTextBr('li[data-book-id]', 'div.desc')"),
    );
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('ESJ 搜索：4 路原生查询、空结果继续下一镜像、DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _esjSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _esjDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(
      body,
      contains(
        "GoQuery.allAttrJoin('.card-body', '.card-title a', 'href')",
      ),
    );
    expect(
      body,
      contains(
        "GoQuery.allFirstNearAttr('.card-body', '.lazyload', 'data-src')",
      ),
    );
    expect(body, contains('if (out.isNotEmpty) return out;'));
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('Libgen 搜索：表格行原生查询 + TD 文本清理', () {
    final s = File('lib/lit/libgen_source.dart').readAsStringSync();
    final i = s.indexOf('static List<LitHit> parseSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('static String? parseDownloadPath(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains("'#tablelibgen tbody tr'"));
    expect(body, contains('td:nth-child(9) a[href*="md5="]'));
    expect(body, contains("GoQuery.allFirstText('#tablelibgen tbody tr', 'td:nth-child(1) b')"));
    expect(body, contains('final doc = html.parse(source);'));
  });

  test('Libgen 空白/坏行跳过、md5 与列字段解析保持', () {
    const html = '''
    <table id="tablelibgen"><tbody>
      <tr>
        <td><b>  Book
          Title </b></td><td>Author A</td><td>Pub</td><td>2020</td>
        <td>English</td><td>300</td><td>2 MB</td><td> PDF </td>
        <td><a href="/ads.php?md5=0123456789abcdef0123456789abcdef">GET</a></td>
      </tr>
      <tr><td>bad row</td></tr>
      <tr><td></td><td></td><td></td><td></td><td></td><td></td><td></td><td></td><td></td></tr>
    </tbody></table>''';
    final hits = LibgenSource.parseSearch(html, host: 'https://libgen.bz');
    expect(hits, hasLength(1));
    expect(hits.first.id, '0123456789abcdef0123456789abcdef');
    expect(hits.first.title, 'Book Title');
    expect(hits.first.author, 'Author A');
    expect(hits.first.ext, 'pdf');
    expect(hits.first.size, '2 MB');
  });
}