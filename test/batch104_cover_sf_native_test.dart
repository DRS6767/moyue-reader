/// 批 104：封面候选原生 op（cover_candidates）与 SF 目录原生查询接线、
/// DOM 回落行为回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/book_url_scope.dart';
import 'package:moyue_reader/assistant/tools/cover_tools.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  test('cover_candidates 查询构造与原生接线源检查', () {
    const q = GoQuery.coverCandidates();
    expect(q.op, 'cover_candidates');
    expect(q.selector, '');
    expect(q.arg, '');
    final cover = File('lib/assistant/tools/cover_tools.dart').readAsStringSync();
    expect(cover, contains('GoQuery.coverCandidates()'));
    expect(cover, contains('final doc = html_parser.parse(html);'));
    final url = File('lib/assistant/tools/book_url_scope.dart').readAsStringSync();
    expect(url, contains("const sel = 'ul.mulu_list a[href]';"));
    expect(url, contains("GoQuery.allAttr(sel, 'href')"));
    expect(url, contains('GoQuery.allText(sel)'));
    expect(url, contains('final doc = html_parser.parse(html);'));
    final rust = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(rust, contains('fn go_query_cover_candidates('));
    expect(rust, contains('"cover_candidates" =>'));
  });

  test('coversInPage DOM 回落：meta 优先、img 属性回退与 hints 过滤', () {
    const html = '''
<html><head>
<meta property="og:image" content=" https://cdn.example/og1.jpg ">
<meta property="og:image" content="https://cdn.example/og1.jpg">
<meta property="og:image:url" content="   ">
<meta name="twitter:image" content="https://cdn.example/tw.jpg">
</head><body>
<img src="https://cdn.example/noisy.jpg" class="banner">
<img src="" data-src="https://cdn.example/empty-src-skip.jpg" class="book-cover">
<img data-src="https://cdn.example/cover-data.jpg" alt="Book Cover">
<div class="fengmian-wrap"><img data-original="https://cdn.example/parent.jpg" class="thumb"></div>
<img srcset="https://cdn.example/srcset1.jpg 1x, https://cdn.example/srcset2.jpg 2x" id="bookimg-1">
<img src="https://cdn.example/idonly.jpg" id="cover-id">
<img src="https://cdn.example/no-hint.jpg">
<img src="https://cdn.example/cover-data.jpg" class="cover">
</body></html>
''';
    final got = CoverTools.coversInPage(html, base: 'https://example.com/book/1');
    expect(got, [
      'https://cdn.example/og1.jpg',
      'https://cdn.example/tw.jpg',
      'https://cdn.example/cover-data.jpg',
      'https://cdn.example/parent.jpg',
      'https://cdn.example/srcset1.jpg',
      'https://cdn.example/idonly.jpg',
    ]);
  });

  test('coversInPage 最多 12 条，没有提示词时不把普通图当封面', () {
    final many = [
      for (var i = 0; i < 20; i++)
        '<img src="https://cdn.example/cover-$i.jpg" class="cover">',
      '<img src="https://cdn.example/plain.jpg">',
    ].join();
    final got = CoverTools.coversInPage('<html><body>$many</body></html>', base: 'https://e.com/');
    expect(got.length, 12);
    expect(got.first, 'https://cdn.example/cover-0.jpg');
    expect(got.last, 'https://cdn.example/cover-11.jpg');
    expect(
      CoverTools.coversInPage('<html><body><img src="https://e.com/a.jpg"></body></html>', base: 'https://e.com/'),
      isEmpty,
    );
  });

  test('sfTocEntries DOM 回落：卷列表顺序、章节地址归一与去重', () {
    const html = '''
<div class="mulu"><h3>第一卷</h3></div>
<ul class="mulu_list">
  <li><a href=" /c/123/ "> 第1话 开端 </a></li>
  <li><a href="javascript:void(0)">无效</a></li>
  <li><a href="#top">回到顶部</a></li>
  <li><a href="https://book.sfacg.com/c/456_2/">第2话 续</a></li>
  <li><a href="/c/123/">重复跳过</a></li>
  <li><a>没有 href 不匹配</a></li>
</ul>
<div class="mulu"><h3>第二卷</h3></div>
<ul class="mulu_list">
  <li><a href="/c/789/"><span>第3话</span>  终章</a></li>
  <li><a href="/c/000/">   </a></li>
</ul>
''';
    final out = sfTocEntries(html, baseUrl: 'https://book.sfacg.com/Novel/1/MainIndex/');
    expect(out.map((e) => e.url).toList(), [
      'https://m.sfacg.com/c/123/',
      'https://m.sfacg.com/c/456/',
      'https://m.sfacg.com/c/789/',
    ]);
    expect(out.map((e) => e.title).toList(), ['第1话 开端', '第2话 续', '第3话 终章']);
    expect(out.map((e) => e.index).toList(), [0, 1, 2]);
  });
}