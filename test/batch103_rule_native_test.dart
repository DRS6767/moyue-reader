/// 批 103：通用 JSON 规则图源（搜索 / 详情 / 章节 / 图片）接入 GoHtmlNative
/// 原生批量查询，保留 DOM 回落；以及 Rust CSS 组合器空白解析修复回归。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/rule_comic_source.dart';

MangaSourceRule get _testRule => _TestRuleHolder.rule;

void main() {
  test('规则图源搜索/详情/图片均接入原生查询并保留 DOM 回落', () {
    final s = File('lib/manga/sources/rule_comic_source.dart').readAsStringSync();
    final i = s.indexOf('List<MangaBrief> parseSearchHtml(');
    final j = s.indexOf('MangaDetail parseDetailHtml(', i);
    final k = s.indexOf('List<MangaPage> parsePageHtml(', j);
    expect(i, isNonNegative);
    expect(j, greaterThan(i));
    expect(k, greaterThan(j));
    final search = s.substring(i, j);
    expect(search, contains('_parseSearchNative(html, rule)'));
    expect(search, contains('final doc = parse(html);'));
    final detail = s.substring(j, k);
    expect(detail, contains('_parseDetailNative(html, rule, brief)'));
    expect(detail, contains('final doc = parse(html);'));
    final page = s.substring(k);
    expect(page, contains('_parsePageNative(html, sel, attrs, pageUrl)'));
    expect(page, contains('final doc = parse(html);'));
    expect(s, contains('GoQuery.allFirstText(rule.searchItem, inner)'));
    expect(s, contains('GoQuery.allFirstAttr(rule.searchItem, inner, a)'));
    expect(s, contains('GoQuery.firstText(authorSel)'));
    expect(s, contains('GoQuery.allText(chapterSel)'));
    expect(s, contains("GoQuery.allAttr(chapterSel, 'href')"));
    expect(s, contains('GoQuery.allAttr(sel, a)'));
    expect(s, contains("GoQuery.allAttr(sel, 'width')"));
  });

  test('Rust CSS 组合器后的后代空白不再错误继承 +/~/ >', () {
    final s = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(s, contains('pending_combinator = \' \';'));
    final verify = File('tool/hanmap_rs/verify_go_queries103.mjs').readAsStringSync();
    expect(verify, contains("selector: '.meta-item + .meta-item b'"));
    expect(verify, contains("selector: '.a > .b i'"));
  });

  test('DOM 回落：搜索去重、空标题未命名与相对封面补全', () {
    const html = '''
<article class="card"><h3><a href="/c/1">  第一本  </a></h3><img class="cover" src="/img/1.webp"></article>
<article class="card"><h3><a href="/c/1">重复条目</a></h3></article>
<article class="card"><h3><a href="/c/2"></a></h3></article>
<article class="card"><span>没有链接</span></article>
''';
    final list = parseSearchHtml(html, _testRule);
    expect(list.length, 2);
    expect(list[0].title, '第一本');
    expect(list[0].url, 'https://example.com/c/1');
    expect(list[0].cover, 'https://example.com/img/1.webp');
    expect(list[1].title, '未命名');
    expect(list[1].url, 'https://example.com/c/2');
    expect(list[1].cover, '');
  });

  test('DOM 回落：章节错误/图片错误仍抛原解析异常', () {
    const brief = MangaBrief(
      id: 'x',
      title: '测试',
      cover: '',
      sourceId: 'demo',
      url: 'https://example.com/c/1',
    );
    expect(
      () => parseDetailHtml('<div class="no-chapter"></div>', _testRule, brief),
      throwsA(isA<MangaException>()),
    );
    expect(
      () => parsePageHtml('<img class="other" src="/1.jpg">', _testRule, 'https://example.com/read/1'),
      throwsA(isA<MangaException>()),
    );
  });

  test('DOM 回落：详情字段与多属性回退、宽度高度解析', () {
    const brief = MangaBrief(
      id: 'x',
      title: '测试',
      cover: 'https://example.com/fallback.webp',
      sourceId: 'demo',
      url: 'https://example.com/c/1',
    );
    const html = '''
<img class="cover" src="">
<div class="author">作者：阿甲</div>
<p class="intro">简介文字</p>
<span class="status">连载中</span>
<div class="chapters">
  <a href="/r/2">第2话</a><a href="/r/2">重复话</a><a href=" ">无链接</a><a href="/r/1">第1话</a>
</div>
''';
    final d = parseDetailHtml(html, _testRule, brief);
    expect(d.author, '作者：阿甲');
    expect(d.intro, '简介文字');
    expect(d.status, '连载中');
    expect(d.cover, 'https://example.com/fallback.webp');
    expect(d.chapters.map((c) => c.name).toList(), ['第2话', '第1话']);
    expect(d.lastChapter, '第1话');

    const page = '''
<img class="reader" data-src=" https://cdn.example.com/1.jpg " width="800" height="1200">
<img class="reader" src="/2.jpg" width="x" height=" 900 ">
<img class="reader" src=" ">
''';
    final pages = parsePageHtml(page, _testRule, 'https://example.com/read/1');
    expect(pages.map((p) => p.url).toList(), [
      'https://cdn.example.com/1.jpg',
      'https://example.com/2.jpg',
    ]);
    expect(pages[0].width, 800);
    expect(pages[0].height, 1200);
    expect(pages[1].width, 0);
    expect(pages[1].height, 900);
  });
}

class _TestRuleHolder {
  static final MangaSourceRule rule = MangaSourceRule.fromJson(const {
    'id': 'demo',
    'name': '示例',
    'baseUrl': 'https://example.com',
    'searchUrl': 'https://example.com/s?q={keyword}',
    'searchItem': 'article.card',
    'searchTitle': 'h3 a',
    'searchCover': 'img.cover@src|data-src',
    'searchLink': 'h3 a@href',
    'detailCover': 'img.cover@data-src|src',
    'detailAuthor': '.author',
    'detailIntro': '.intro',
    'detailStatus': '.status',
    'chapterItem': '.chapters a',
    'pageImage': 'img.reader@data-src|src',
  });
}