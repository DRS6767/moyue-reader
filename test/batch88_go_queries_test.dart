/// 批 88：Go 详情/搜索页更多批量查询接入 + 元数据回退修复。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('GoQuery 新增批量查询构造器协议字段正确', () {
    const br = GoQuery.firstTextBr('.brbox');
    expect(br.op, 'first_text_br');
    expect(br.selector, '.brbox');
    expect(br.arg, '');

    const firstText = GoQuery.allFirstText('div.item', 'h3 a');
    expect(firstText.op, 'all_first_text');
    expect(firstText.selector, 'div.item');
    expect(firstText.arg, 'h3 a');

    const firstAttr = GoQuery.allFirstAttr('div.item', 'img', 'src');
    expect(firstAttr.op, 'all_first_attr');
    expect(firstAttr.selector, 'div.item');
    expect(firstAttr.arg, 'img\u001fsrc');

    const selfAttr = GoQuery.allFirstAttr('div.item', '', 'class');
    expect(selfAttr.arg, '\u001fclass');

    const sibling = GoQuery.firstNextSiblingText('dt', '作者', 'dd');
    expect(sibling.op, 'first_next_sibling_text');
    expect(sibling.selector, 'dt');
    expect(sibling.arg, '作者\u001fdd');
  });

  test('decodeGoQueriesPayload 保留对齐用空串', () {
    // 外层 3 个卡片，中间缺内层匹配 -> 空串占位，下标不能塌缩。
    final got = decodeGoQueriesPayload(
      '0\u00002\u00003\u0000甲\u0000\u0000乙\u00003\u0000/a\u0000\u0000/c\u0000',
    );
    expect(got, isNotNull);
    expect(got![0], ['甲', '', '乙']);
    expect(got[1], ['/a', '', '/c']);
  });

  test('批 88 接入的详情/搜索函数都有原生查询且保留 DOM 回退', () {
    final src = File('lib/data/go_site_adapters.dart').readAsStringSync();
    const fns = <String>[
      '_lnovelDetail',
      '_falooDetail',
      '_ixdzsSearch',
      '_ixdzsDetail',
      '_linovelSearch',
      '_n23qbSearch',
      '_n23qbDetail',
      '_n8novelSearch',
      '_n8novelDetail',
      '_aliceswDetail',
      '_alphapolisDetail',
      '_buguxsDetail',
      '_esjDetail',
      '_ruochuDetail',
      '_wenku8Detail',
      '_ciweimaoDetail',
    ];
    for (final fn in fns) {
      final start = src.indexOf('Future<Book> $fn(');
      final startList = src.indexOf('Future<List<Book>> $fn(');
      final at = start >= 0 ? start : startList;
      expect(at, isNonNegative, reason: '$fn 不存在');
      final next = RegExp(r'\nFuture<').firstMatch(src.substring(at + 1));
      final body = next == null
          ? src.substring(at)
          : src.substring(at, at + 1 + next.start);
      expect(
        body,
        contains('GoHtmlNative.query('),
        reason: '$fn 未接原生批量查询',
      );
      expect(
        body,
        contains('goDoc('),
        reason: '$fn 必须保留旧 so 的 DOM 回退',
      );
    }
  });

  test('详情页不再用空值覆盖已知元数据（回退到 book）', () {
    final src = File('lib/data/go_site_adapters.dart').readAsStringSync();
    String bodyOf(String fn) {
      final re = RegExp('Future<Book> $fn\\(');
      final m = re.firstMatch(src)!;
      final next = src.indexOf('\nFuture<', m.end);
      return next < 0 ? src.substring(m.start) : src.substring(m.start, next);
    }

    // 23qb 详情：作者/简介/封面缺失时保留原 Book 值，封面相对地址补全。
    final n23 = bodyOf('_n23qbDetail');
    expect(n23, contains('book.author'));
    expect(n23, contains('book.intro'));
    expect(n23, contains('book.coverUrl'));
    expect(n23, contains('goAbs(book.bookUrl, _goQ1(nr, 5))'));

    // alicesw 详情以前根本没传 author，会把已知作者清成空串。
    final ali = bodyOf('_aliceswDetail');
    expect(ali, contains('author: book.author'));

    // buguxs 详情要同时读 og:novel:author 和 p.author，并回退 book。
    final bug = bodyOf('_buguxsDetail');
    expect(bug, contains("GoQuery.meta('og:novel:author')"));
    expect(bug, contains("GoQuery.firstText('p.author')"));
    expect(bug, contains('book.author'));

    // ixdzs 详情名称缺失时回退已知书名。
    final ix = bodyOf('_ixdzsDetail');
    expect(ix, contains('book.name'));
    expect(ix, contains('book.author'));
  });

  test('批 88 golden 向量包含新增查询操作', () {
    final raw = File(
      'tool/hanmap_rs/golden/go_queries_vectors.json',
    ).readAsStringSync();
    final cases = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final c = cases.firstWhere((e) => e['name'] == 'synthetic_b88_ops');
    final qs = (c['queries'] as List).cast<Map<String, dynamic>>();
    final ops = qs.map((q) => q['op'] as String).toSet();
    expect(ops, contains('first_text_br'));
    expect(ops, contains('all_first_text'));
    expect(ops, contains('all_first_attr'));
    expect(ops, contains('first_next_sibling_text'));
    expect((c['expected'] as List).length, qs.length);
  });
}