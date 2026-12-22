/// 批 96：MangaPill / MangaKatana 搜索详情取图原生查询、all_first_near_attr
/// 与 inner 选择器缓存，漫画源空白属性回退修复，Libgen/arXiv 正则静态化。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/lit/arxiv_source.dart';
import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/comicabc_comic_source.dart';
import 'package:moyue_reader/manga/sources/mangakatana_comic_source.dart';
import 'package:moyue_reader/manga/sources/mangapill_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuagui_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';

void main() {
  test('GoQuery.allFirstNearAttr 编码为 all_first_near_attr', () {
    const q = GoQuery.allFirstNearAttr('a[href]', 'img', 'data-src');
    expect(q.op, 'all_first_near_attr');
    expect(q.selector, 'a[href]');
    expect(q.arg, 'img\u001fdata-src');
  });

  test('MangaPill：空白 data-src 回退 src、空 title 回退文本、chip 跳过含链接项', () {
    const search = '''
    <div>
      <a href="/manga/9/one"><img data-src="   " src=" https://img/m.jpg "></a>
      <a href="/manga/9/one">  One  </a>
    </div>''';
    final hits = MangapillComicSource.parseSearch(search);
    expect(hits, hasLength(1));
    expect(hits.first.id, '9');
    expect(hits.first.title, 'One');
    expect(hits.first.cover, 'https://img/m.jpg');

    const detail = '''
    <html><head>
      <meta property="description" content="  A pirate story. ">
      <meta name="author" content=" Eiichiro Oda ">
    </head><body>
      <a href="/chapters/9-200/one-ch-2" title=""> Chapter 2 </a>
      <a href="/chapters/9-100/one-ch-1" title="Chapter 1">ignored</a>
      <div class="bg-card">Action</div>
      <div class="bg-card extra"><a href="/x">Link chip</a></div>
      <div class="bg-card">This chip text is much longer than twenty four chars</div>
      <div class="bg-green-500">Ongoing</div>
    </body></html>''';
    const brief = MangaBrief(
      id: '9',
      title: 'One',
      cover: '',
      sourceId: 'mangapill',
      url: 'https://mangapill.com/manga/9/one',
    );
    final d = MangapillComicSource.parseDetail(detail, brief);
    expect(d.intro, 'A pirate story.');
    expect(d.author, 'Eiichiro Oda');
    expect(d.status, 'Ongoing');
    expect(d.categories, 'Action');
    expect(d.chapters.map((e) => e.name).toList(), ['第 2 话', '第 1 话']);

    const pages = '''
    <img class="js-page" data-src="   " src=" https://img/p.jpg " width="800" height="1200">
    <img data-src="https://img/q.jpg" src="">''';
    final ps = MangapillComicSource.parsePages(pages);
    expect(ps.map((e) => e.url).toList(), [
      'https://img/p.jpg',
      'https://img/q.jpg',
    ]);
  });

  test('MangaKatana：空白 src 回退 data-src，详情标签/简介正常', () {
    const search = '''
    <div id="book_list"><div class="item">
      <a href="https://mangakatana.com/manga/k.7"><img src="  " data-src=" https://img/k.jpg "></a>
      <h3 class="title"><a href="https://mangakatana.com/manga/k.7"> Katana Title </a></h3>
      <div class="status">Chapter 7</div>
    </div></div>''';
    final out = MangakatanaComicSource.parseSearch(search);
    expect(out, hasLength(1));
    expect(out.first.cover, 'https://img/k.jpg');
    expect(out.first.title, 'Katana Title');
    expect(out.first.latest, 'Chapter 7');

    const detail = '''
    <div><span>Author:</span> Oda</div>
    <div>Genres: Action, Adventure</div>
    <div>Status: Ongoing</div>
    <div>
      <a href="https://mangakatana.com/manga/k.7/c7">Chapter 7</a>
      <a href="https://mangakatana.com/manga/k.7/c7.5">Chapter 7.5</a>
    </div>
    <div class="summary">This is a long enough summary over twenty chars.</div>''';
    const brief = MangaBrief(
      id: '7',
      title: 'K',
      cover: '',
      sourceId: 'mangakatana',
      url: 'https://mangakatana.com/manga/k.7',
    );
    final d = MangakatanaComicSource.parseDetail(detail, brief);
    expect(d.author, 'Oda');
    expect(d.categories, 'Action, Adventure');
    expect(d.status, 'Ongoing');
    expect(d.intro, 'This is a long enough summary over twenty chars.');
    expect(d.chapters.map((e) => e.name).toList(), ['Chapter 7.5', 'Chapter 7']);
  });

  test('漫画柜 / ComicABC / 漫画人：空白封面属性回退下一候选', () {
    const mhg = '''
    <a href="/comic/1/" title="甲"><img data-src="   " data-original=" /cover/1.jpg "></a>''';
    final mhgOut = ManhuaguiComicSource.parseSearch(mhg);
    expect(mhgOut.first.cover, 'https://www.manhuagui.com/cover/1.jpg');

    const abc = '''
    <a class="comicpic_col6" href="/html/10.html" title="作品甲"><img data-src="  " src=" /c1.jpg "></a>''';
    final abcOut = ComicabcComicSource.parseSearch(abc);
    expect(abcOut.first.cover, 'https://www.comicabc.com/c1.jpg');

    const mhr = '''
    <ul class="book-list"><li>
      <div class="book-list-cover"><a href="/manhua-abc/" title="标题">
        <img class="book-list-cover-img" src="   " data-src=" /cover.jpg ">
      </a></div>
      <div class="book-list-info-title">标题</div>
    </li></ul>''';
    final mhrOut = ManhuarenComicSource.parseSearch(mhr);
    expect(mhrOut.first.cover, 'https://www.manhuaren.com/cover.jpg');
  });

  test('Libgen 解析：空白压缩、md5 提取与下载票据正则正常', () {
    const html = '''
    <table id="tablelibgen"><tbody>
      <tr>
        <td><b>  Book
          Title </b></td><td>Author A</td><td>Pub</td><td>2020</td>
        <td>English</td><td>300</td><td>2 MB</td><td> PDF </td>
        <td><a href="/ads.php?md5=0123456789abcdef0123456789abcdef">GET</a></td>
      </tr>
      <tr><td>bad row</td></tr>
    </tbody></table>''';
    final hits = LibgenSource.parseSearch(html, host: 'https://libgen.bz');
    expect(hits, hasLength(1));
    expect(hits.first.id, '0123456789abcdef0123456789abcdef');
    expect(hits.first.title, 'Book Title');
    expect(hits.first.author, 'Author A');
    expect(hits.first.ext, 'pdf');
    expect(
      LibgenSource.parseDownloadPath(
        '<a href="get.php?md5=0123456789abcdef0123456789abcdef&amp;key=ABC123">dl</a>',
      ),
      'get.php?md5=0123456789abcdef0123456789abcdef&amp;key=ABC123',
    );
  });

  test('arXiv Atom 解析：实体、PDF 链接两种属性顺序与年份', () {
    const xml = '''
    <feed>
      <entry>
        <id>http://arxiv.org/abs/2401.00001v1</id>
        <published>2024-01-01T00:00:00Z</published>
        <title>  First
          Paper &amp; More </title>
        <summary>  Abstract   one. </summary>
        <author><name> Alice </name></author>
        <link href="http://arxiv.org/pdf/2401.00001v1" title="pdf" />
      </entry>
      <entry>
        <id>http://arxiv.org/abs/2402.00002v1</id>
        <published>2024-02-01T00:00:00Z</published>
        <title>Second &lt;Paper&gt;</title>
        <summary>Two.</summary>
        <author><name>Bob</name></author>
        <link title="pdf" href="https://arxiv.org/pdf/2402.00002v1" />
      </entry>
    </feed>''';
    final out = ArxivSource.parseFeed(xml);
    expect(out, hasLength(2));
    expect(out[0].title, 'First Paper & More');
    expect(out[0].author, 'Alice');
    expect(out[0].year, '2024');
    expect(out[0].directUrl, 'https://arxiv.org/pdf/2401.00001v1');
    expect(out[1].title, 'Second <Paper>');
    expect(out[1].directUrl, 'https://arxiv.org/pdf/2402.00002v1');
  });

  test('原生查询接线、Rust near-attr/inner 缓存与正则静态化断言', () {
    String bodyOf(String path, String start, String end) {
      final s = File(path).readAsStringSync();
      final i = s.indexOf(start);
      expect(i, isNonNegative, reason: '找不到 $start @ $path');
      final j = s.indexOf(end, i + start.length);
      expect(j, isNonNegative, reason: '找不到 $end @ $path');
      return s.substring(i, j);
    }

    final mpSearch = bodyOf(
      'lib/manga/sources/mangapill_comic_source.dart',
      'static List<MangaBrief> parseSearch(',
      'static MangaDetail parseDetail(',
    );
    expect(mpSearch, contains('GoQuery.allFirstNearAttr(\'a[href]\', \'img\', \'data-src\')'));
    expect(mpSearch, contains('GoQuery.allFirstNearAttr(\'a[href]\', \'img\', \'src\')'));
    expect(mpSearch, contains('final doc = parse(html);'));

    final mpDetail = bodyOf(
      'lib/manga/sources/mangapill_comic_source.dart',
      'static MangaDetail parseDetail(',
      'static List<MangaPage> parsePages(',
    );
    expect(mpDetail, contains('GoQuery.metaName(\'description\')'));
    expect(mpDetail, contains('GoQuery.allFirstAttr(\'div[class*="bg-card"]\', \'a\', \'href\')'));
    expect(mpDetail, contains('final doc = parse(html);'));

    final mpPages = bodyOf(
      'lib/manga/sources/mangapill_comic_source.dart',
      '  static List<MangaPage> parsePages(String html) {',
      '\n}\n',
    );
    expect(mpPages, contains('GoQuery.allAttr(\'img.js-page, img[data-src]\', \'data-src\')'));
    expect(mpPages, contains('final doc = parse(html);'));

    final mk = File('lib/manga/sources/mangakatana_comic_source.dart').readAsStringSync();
    expect(mk, contains('GoQuery.allFirstAttr(\'#book_list .item\', \'a[href]\', \'href\')'));
    expect(mk, contains('GoQuery.allFirstText(\'#book_list .item\', \'h3.title a\')'));
    expect(mk, contains('_kVarReCache.putIfAbsent('));

    final native = File('lib/data/go_html_native.dart').readAsStringSync();
    expect(native, contains('const GoQuery.allFirstNearAttr('));
    expect(native, contains("'all_first_near_attr'"));

    final rule = File('tool/hanmap_rs/src/rule.rs').readAsStringSync();
    expect(rule, contains('fn first_in_cached<'));
    expect(rule, contains('"all_first_near_attr" =>'));
    expect(rule, contains('let mut inner_cache: HashMap<(u32, &str), Vec<u32>>'));
    final innerCalls = RegExp(r'first_in_cached\(&doc, &mut inner_cache').allMatches(rule).length;
    expect(innerCalls, greaterThanOrEqualTo(4));

    final libgen = File('lib/lit/libgen_source.dart').readAsStringSync();
    expect(libgen, contains('static final RegExp _kWsRe'));
    expect(libgen, contains('static final RegExp _kMd5Re'));
    expect("RegExp(r'md5=".allMatches(libgen).length, 1);
    expect(libgen, isNot(contains("replaceAll(RegExp(r'\\s+')")));

    final arxiv = File('lib/lit/arxiv_source.dart').readAsStringSync();
    expect(arxiv, contains('static final RegExp _kWsRe'));
    expect(arxiv, contains('static final Map<String, RegExp> _kTagReCache'));
    expect(arxiv, isNot(contains('RegExp(r\'<link')));
    expect(File('tool/hanmap_rs/verify_go_comic_queries96.mjs').existsSync(), isTrue);
  });
}