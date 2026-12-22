/// 批 94：漫画柜 / ComicABC / 漫画人 搜索和详情接入 `han_go_queries`，
/// 以及 Rust 单次查询内 selector 结果缓存。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/comicabc_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuagui_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';
import 'package:moyue_reader/manga/sources/rule_comic_source.dart'
    show encodeLink;

void main() {
  test('GoQuery.allFirstAttr 编码为 all_first_attr 且用 US 分隔 inner/attr', () {
    const q = GoQuery.allFirstAttr('a[href]', 'img', 'data-src');
    expect(q.op, 'all_first_attr');
    expect(q.selector, 'a[href]');
    expect(q.arg, 'img\u001fdata-src');
  });

  test('漫画柜搜索：空 title 属性回退文本，data-src 为空继续取 data-original', () {
    const html = '''
    <a href="/comic/123/" title=""><img data-src="" data-original="/cover/1.jpg" src="/cover/f.jpg"><span>海贼王</span></a>
    <a href="/comic/123/" title="重复"><img src="/cover/x.jpg"></a>
    <a href="/comic/456/" title="   "><img src="/cover/2.jpg">火影</a>''';
    final out = ManhuaguiComicSource.parseSearch(html);
    expect(out.length, 2);
    expect(out[0].id, '123');
    expect(out[0].title, '海贼王');
    expect(out[0].cover, 'https://www.manhuagui.com/cover/1.jpg');
    expect(out[0].url, 'https://www.manhuagui.com/comic/123/');
    expect(out[1].id, '456');
    expect(out[1].title, '火影');
    expect(out[1].cover, 'https://www.manhuagui.com/cover/2.jpg');
  });

  test('漫画柜详情：父级 status0 与自身 status0 都收，简介与标签正常', () {
    const html = '''
    <div class="comic-info"><div id="intro"> 简介 &amp; 正文 </div></div>
    <ul>
      <li><a href="/comic/123/456.html" class="status0">第 2 话</a></li>
      <li class="status0"><a href="/comic/123/455.html"> 第 1 话 </a></li>
      <li><a href="/comic/123/454.html" class="status1">第 3 话</a></li>
    </ul>
    <li>作者：张三</li><li>类别：热血 / 冒险</li><span>状态：连载</span>''';
    const brief = MangaBrief(
      id: '123',
      title: '测试',
      cover: '',
      sourceId: 'manhuagui',
      url: 'https://www.manhuagui.com/comic/123/',
    );
    final d = ManhuaguiComicSource.parseDetail(html, brief);
    expect(d.chapters.length, 2);
    expect(d.chapters.map((e) => e.name).toList(), ['第 1 话', '第 2 话']);
    expect(d.intro, '简介 & 正文');
    expect(d.author, '张三');
    expect(d.categories, '热血 / 冒险');
    expect(d.status, '连载');
    expect(d.lastChapter, '第 2 话');
  });

  test('ComicABC 搜索：空 title 回退文本，空 data-src 回退 src，仍剔除登录墙', () {
    const html = '''
    <a class="comicpic_col6" href="/html/10.html" title=""><img data-src="" src="/c1.jpg">作品甲</a>
    <a class="x comicpic_col6 y" href="/html/11.html" title="作品乙"><img></a>
    <a class="comicpic_col6" href="/html/12.html" title="登入觀看">登录墙</a>''';
    final out = ComicabcComicSource.parseSearch(html);
    expect(out.length, 2);
    expect(out[0].id, '10');
    expect(out[0].title, '作品甲');
    expect(out[0].cover, 'https://www.comicabc.com/c1.jpg');
    expect(out[0].url, 'https://www.comicabc.com/html/10.html');
    expect(out[1].id, '11');
    expect(out[1].title, '作品乙');
    expect(out[1].cover, '');
  });

  test('ComicABC 详情：onclick 与纯 a 文本下标对齐', () {
    const html = '''
    <a onclick="cview('12-345.html')"> 第 5 话 </a>
    <div onclick="cview('12-346.html')"><span>第 6 话</span></div>
    <a href="/x">no onclick</a>''';
    const brief = MangaBrief(
      id: '12',
      title: '测试',
      cover: '',
      sourceId: 'comicabc',
      url: 'https://www.comicabc.com/html/12.html',
    );
    final d = ComicabcComicSource.parseDetail(html, brief);
    expect(d.chapters.map((e) => e.name).toList(), ['第 6 话', '第 5 话']);
    expect(
      d.chapters.first.url,
      'manga:comicabc:12:${encodeLink('https://articles.onemoreplace.tw/online/new-12.html?ch=346')}',
    );
  });

  test('漫画人搜索：空标题元素回退锚点 title，空 src 回退 data-src', () {
    const html = '''
    <ul class="book-list">
      <li>
        <div class="book-list-cover">
          <a href="/manhua-abc/" title="回退标题">
            <img class="book-list-cover-img" src="" data-src="/cover.jpg">
          </a>
        </div>
        <div class="book-list-info-title">   </div>
      </li>
    </ul>''';
    final out = ManhuarenComicSource.parseSearch(html);
    expect(out.length, 1);
    expect(out[0].id, 'abc');
    expect(out[0].title, '回退标题');
    expect(out[0].cover, 'https://www.manhuaren.com/cover.jpg');
    expect(out[0].url, 'https://www.manhuaren.com/manhua-abc/');
  });

  test('三个漫画源接 GoHtmlNative.query 且保留 DOM 回落', () {
    String bodyOf(String path, String start, String end) {
      final s = File(path).readAsStringSync();
      final i = s.indexOf(start);
      expect(i, isNonNegative, reason: '找不到 $start @ $path');
      final j = s.indexOf(end, i + start.length);
      expect(j, isNonNegative, reason: '找不到 $end @ $path');
      return s.substring(i, j);
    }

    final mhg = bodyOf(
      'lib/manga/sources/manhuagui_comic_source.dart',
      'static List<MangaBrief> parseSearch(',
      'static int _chapterNo(',
    );
    expect(mhg, contains('GoHtmlNative.query(html, const ['));
    expect(mhg, contains("GoQuery.allFirstAttr('a[href]', 'img', 'data-src')"));
    expect(mhg, contains('GoQuery.firstText(\'#intro, .comic-info .intro\')'));
    expect(mhg, contains('final doc = parse(html);'));
    expect(mhg, contains("'a[href][class*=\"status0\"], *[class*=\"status0\"] > a[href]'"));

    final mhr = bodyOf(
      'lib/manga/sources/manhuaren_comic_source.dart',
      'static MangaDetail parseDetail(',
      'static String _q1(',
    );
    expect(mhr, contains('GoHtmlNative.query(htmlText, const ['));
    expect(mhr, contains("GoQuery.firstText('.detail-main-info-title')"));
    expect(mhr, contains("GoQuery.allAttr('a.chapteritem', 'href')"));
    expect(mhr, contains('final doc = html.parse(htmlText);'));

    final abc = bodyOf(
      'lib/manga/sources/comicabc_comic_source.dart',
      'static List<MangaBrief> parseSearch(',
      'static MangaDetail parseDetail(',
    );
    expect(abc, contains('GoHtmlNative.query(html, const ['));
    expect(abc, contains("const sel = 'a[href][class*=\"comicpic_col6\"]';"));
    expect(abc, contains('GoQuery.allFirstAttr(sel, \'img\', \'data-src\')'));
    expect(abc, contains('final doc = parse(html);'));

    final abcDetail = bodyOf(
      'lib/manga/sources/comicabc_comic_source.dart',
      'static MangaDetail parseDetail(',
      'static String _plainDecoded(',
    );
    expect(abcDetail, contains("GoQuery.allAttr('a, [onclick]', 'onclick')"));
    expect(abcDetail, contains('final doc = parse(html);'));
  });

  test('Rust go_queries_dom 单次调用内按 selector 缓存节点', () {
    final rule = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(rule, contains('fn select_cached<'));
    expect(rule, contains('let mut sel_cache: HashMap<&str, Vec<u32>> = HashMap::new();'));
    final hits = RegExp(
      r'select_cached\(&doc, &mut sel_cache, spec\.selector\)',
    ).allMatches(rule).length;
    expect(hits, greaterThanOrEqualTo(4));
  });
}