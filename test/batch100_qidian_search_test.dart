/// 批 100：qidian_search 查询编码、起点搜索原生接线与回落保留，
/// 以及人人详情简介只解析一次。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('GoQuery.qidianSearch 编码为 qidian_search', () {
    const q = GoQuery.qidianSearch();
    expect(q.op, 'qidian_search');
    expect(q.selector, '');
    expect(q.arg, '');
  });

  test('起点搜索：原生整卡抽取 + 读到空结果继续下一镜像 + DOM 回落保留', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _qidianSearch(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<Book> _qidianDetail(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains('GoQuery.qidianSearch()'));
    expect(body, contains("row.split('\\u001f')"));
    expect(body, contains('if (out.isNotEmpty) return out;'));
    expect(body, contains('continue;'));
    expect(body, contains('final doc = goDoc(body);'));
  });

  test('起点搜索保留旧解析规则兜底', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<List<Book>> _qidianSearch(');
    final j = s.indexOf('Future<Book> _qidianDetail(', i);
    final body = s.substring(i, j);
    expect(body, contains('_goRe79.firstMatch(path)'));
    expect(body, contains('byClassPart(\'searchBookName\')'));
    expect(body, contains("cls.contains('book-mid-info')"));
  });

  test('人人详情简介只解析一次', () {
    final s = File('lib/data/go_site_adapters.dart').readAsStringSync();
    final i = s.indexOf('Future<Book> _renrenDetail(');
    expect(i, isNonNegative);
    final j = s.indexOf('Future<List<Chapter>> _renrenToc(', i);
    expect(j, greaterThan(i));
    final body = s.substring(i, j);
    expect(body, contains('final intro = _renrenIntro(j[\'intro\']);'));
    expect('_renrenIntro('.allMatches(body).length, 1);
  });
}