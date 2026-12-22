/// 批 99：all_text_br 查询编码、爱丽丝 / 布谷 / QQ 正文 / 漫画人搜索原生接线
/// （保留 DOM 回落），以及漫画人搜索解析语义回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';

void main() {
  test('GoQuery.allTextBr 编码为 all_text_br', () {
    const q = GoQuery.allTextBr('p');
    expect(q.op, 'all_text_br');
    expect(q.selector, 'p');
    expect(q.arg, '');
  });

  test('爱丽丝搜索：4 路原生查询 + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _aliceswSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _aliceswDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(
      body,
      contains("GoQuery.allAttrJoin('.list-group-item', 'h5 a', 'href')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstText('.list-group-item', 'h5 a')"),
    );
    expect(
      body,
      contains("GoQuery.allTextJoin('.list-group-item', '.text-muted a')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstText('.list-group-item', 'p.content-txt')"),
    );
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('布谷搜索：6 路原生查询 + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _buguxsSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _buguxsDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(
      body,
      contains("GoQuery.allAttrJoin('.book-coverlist', 'a.cover, .name > a', 'href')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstTextBr('.book-coverlist', '.intro')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstAttr('.book-coverlist', 'img', 'data-src')"),
    );
    expect(
      body,
      contains("GoQuery.allFirstAttr('.book-coverlist', 'img', 'src')"),
    );
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('QQ 正文：p/h2..h6 六路 all_text_br + 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<String>> _qqContent(');
    expect(i, isNonNegative);
    final j = s.indexOf('// 若初文学', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    for (final tag in const ['p', 'h2', 'h3', 'h4', 'h5', 'h6']) {
      expect(body, contains("GoQuery.allTextBr('$tag')"));
    }
    expect(body, contains('final doc = goDoc(raw);'));
  });

  test('漫画人搜索：7 路原生查询 + DOM 回落保留', () {
    final s = File('lib/manga/sources/manhuaren_comic_source.dart')
        .readAsStringSync();
    final i = s.indexOf('static List<MangaBrief> parseSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<MangaDetail> detail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains('GoQuery.allFirstAttr('));
    expect(body, contains("'.book-list-cover a[href^=\"/manhua-\"]'"));
    expect(body, contains('GoQuery.allFirstText('));
    expect(body, contains('final doc = html.parse(htmlText);'));
  });

  test('漫画人搜索解析：标题/封面/坏链接/去重语义保持', () {
    const htmlText = '''
    <ul class="book-list">
      <li>
        <div class="book-list-cover"><a href="/manhua-one/" title="备用甲"><img class="book-list-cover-img" src="https://img/one.jpg"></a></div>
        <p class="book-list-info-title"> 作品甲 </p>
      </li>
      <li>
        <a href="/manhua-two/" title=" 作品乙 ">作品乙链接</a>
        <img class="book-list-cover-img" src=" " data-src="https://img/two.jpg">
      </li>
      <li><a href="/manhua-one/">重复</a></li>
      <li><a href="/other/x/">其它</a></li>
      <li><a href="/manhua-bad">坏链接</a></li>
    </ul>''';
    final hits = ManhuarenComicSource.parseSearch(htmlText);
    expect(hits, hasLength(2));
    expect(hits[0].id, 'one');
    expect(hits[0].title, '作品甲');
    expect(hits[0].cover, 'https://img/one.jpg');
    expect(hits[0].sourceId, 'manhuaren');
    expect(hits[1].id, 'two');
    expect(hits[1].title, '作品乙');
    expect(hits[1].cover, 'https://img/two.jpg');
    expect(hits[1].url, 'https://www.manhuaren.com/manhua-two/');
  });

  }