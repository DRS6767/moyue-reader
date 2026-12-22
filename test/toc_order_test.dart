/// 目录顺序：站方把整份目录倒着排时，必须翻回正序。
///
/// 真事（2026-12 实网）：`banruyun` / `molinxs` 这类站的目录页是「最新 → 最早」，
/// 几十上百条一页排完，`readTocFull` 因为「条数够多就信 DOM」把这一整串倒序
/// 当成真相 —— 做出来的书从末章开始，用户读到第 2 章才发现接不上。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/search/toc_reader.dart';

/// 造一页目录：`<li><a href="/b/N.html">章名</a></li>`。
String _page(List<String> titles) {
  final buf = StringBuffer('<html><body><div id="list"><ul>');
  for (var i = 0; i < titles.length; i++) {
    buf.write('<li><a href="/b/${i + 1}.html">${titles[i]}</a></li>');
  }
  buf.write('</ul></div></body></html>');
  return buf.toString();
}

List<String> _chapters(int from, int to) =>
    [for (var i = from; i <= to; i++) '第$i章 标题$i'];

void main() {
  test('正序目录原样保留，不被翻', () {
    final html = _page(_chapters(1, 40));
    final read = readTocFull(html, baseUrl: 'https://a.com/b/');
    expect(read.entries.length, 40);
    expect(read.reversed, isFalse);
    expect(read.entries.first.title, '第1章 标题1');
    expect(read.entries.last.title, '第40章 标题40');
  });

  test('整份倒序（40 → 1）会被翻回 1 → 40', () {
    final html = _page(_chapters(1, 40).reversed.toList());
    final read = readTocFull(html, baseUrl: 'https://a.com/b/');
    expect(read.entries.length, 40);
    expect(read.reversed, isTrue);
    expect(read.entries.first.title, '第1章 标题1');
    expect(read.entries.last.title, '第40章 标题40');
  });

  test('倒序但首条就是「序章」→ 不动（可能是站方故意把序章放前面）', () {
    final titles = ['序章 撞大运', ..._chapters(1, 40)];
    final read = readTocFull(_page(titles), baseUrl: 'https://a.com/b/');
    expect(read.reversed, isFalse);
    expect(read.entries.first.title, '序章 撞大运');
  });

  test('章数太少（十几条）时不猜顺序', () {
    final titles = _chapters(1, 12).reversed.toList();
    final read = readTocFull(_page(titles), baseUrl: 'https://a.com/b/');
    expect(read.reversed, isFalse);
  });

  test('「第66章」式（不带空格）也能认出倒序', () {
    final titles = [for (var i = 60; i >= 1; i--) '第${i}章'];
    final read = readTocFull(_page(titles), baseUrl: 'https://a.com/b/');
    expect(read.reversed, isTrue);
    expect(read.entries.first.title, '第1章');
  });

  test('分卷混排（第五卷 30~xx）+ 倒序：也能翻', () {
    final titles = [
      for (var v = 5; v >= 1; v--)
        for (var i = 30; i >= 1; i--) '第$v卷 $i~标题',
    ];
    final read = readTocFull(_page(titles), baseUrl: 'https://a.com/b/');
    expect(read.entries.length, 150);
    // 首条翻完应是「第1卷 1~」
    expect(read.entries.first.title, '第1卷 1~标题');
    expect(read.reversed, isTrue);
  });
}
