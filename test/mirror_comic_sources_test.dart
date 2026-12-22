/// 批32 镜像站规则族离线回归：搜索/详情/章节选择器、目录倒序修正、Referer。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';
import 'package:moyue_reader/manga/sources/mirror_rule_comic_source.dart';
import 'package:moyue_reader/manga/sources/rule_comic_source.dart';

void main() {
  group('镜像站规则注册', () {
    test('规则新源已注册且规则有效', () {
      final repo = MangaRepository();
      for (final id in ['guazi', 'songzi', 'hazel', 'hlg', 'mhguicc']) {
        expect(repo.sources.containsKey(id), isTrue, reason: id);
        expect(repo.visibleSources.any((s) => s.id == id), isTrue, reason: id);
      }
      // 批32 时 18；批33 接入看漫网 + 漫画号后共 20。
      expect(repo.sources.length, 20);
      for (final s in [
        GuaziComicSource(),
        SongziComicSource(),
        HazelComicSource(),
        HlgComicSource(),
        ManhuaguiCcComicSource(),
      ]) {
        expect(s.rule.valid, isTrue, reason: s.id);
        expect(s.canSearch, isTrue, reason: s.id);
      }
    });
  });

  group('瓜子漫画', () {
    final src = GuaziComicSource();
    const searchHtml = '''
<article class="card">
  <a class="cover-wrap" href="/comic.php?id=19751"><img class="cover" src="https://img.guazicdn.com/cover.webp"></a>
  <h3><a href="/comic.php?id=19751">女神降临</a></h3>
  <div class="meta">喵喵 · 恋爱</div>
</article>''';
    const detailHtml = '''
<div class="cinema-info"><h1>女神降临</h1><div class="meta"><a class="badge hot">恋爱</a><span class="badge">连载</span></div>
<p>女神妆前妆后差别大！</p></div>
<img class="cover cinema-cover" src="https://img.guazicdn.com/gz/cover.jpg">
<div class="cinema-strip"><div><span>作者</span><b>喵喵</b></div></div>
<div class="mobile-chapter-grid">
  <a href="/chapter.php?id=3">第3话</a>
  <a href="/chapter.php?id=2">第2话</a>
  <a href="/chapter.php?id=1">第1话</a>
</div>''';
    const pageHtml =
        '<html><body><img class="reading-image" src="https://img.guazicdn.com/1.webp"><img class="reading-image" src="https://img.guazicdn.com/2.webp"></body></html>';

    test('搜索解析', () {
      final list = parseSearchHtml(searchHtml, src.rule);
      expect(list.length, 1);
      expect(list.first.title, '女神降临');
      expect(list.first.url, 'https://www.guazimanhua.com/comic.php?id=19751');
      expect(list.first.cover, 'https://img.guazicdn.com/cover.webp');
    });

    test('详情字段、目录反转与图片地址', () {
      final brief = parseSearchHtml(searchHtml, src.rule).first;
      final d = parseDetailHtml(detailHtml, src.rule, brief);
      expect(d.author, '喵喵');
      expect(d.status, '连载');
      expect(d.intro, '女神妆前妆后差别大！');
      expect(d.cover, 'https://img.guazicdn.com/gz/cover.jpg');
      expect(d.chapters.map((c) => c.name).toList(), ['第3话', '第2话', '第1话']);

      final fixed = reverseNewestFirstDetail(d);
      expect(fixed.chapters.map((c) => c.name).toList(), ['第1话', '第2话', '第3话']);
      expect(fixed.chapters.map((c) => c.index).toList(), [0, 1, 2]);
      expect(fixed.lastChapter, '第3话');
      expect(fixed.brief.latest, '第3话');
      expect(
        decodeLink(fixed.chapters.first.id),
        'https://www.guazimanhua.com/chapter.php?id=1',
      );

      final pages = parsePageHtml(pageHtml, src.rule, 'https://www.guazimanhua.com/chapter.php?id=1');
      expect(pages.map((p) => p.url).toList(), [
        'https://img.guazicdn.com/1.webp',
        'https://img.guazicdn.com/2.webp',
      ]);
    });
  });

  group('松子漫画', () {
    final src = SongziComicSource();
    const searchHtml = '''
<a class="comic-card" href="/book/19751/"><img src="https://img.songzimanhua.com/cover.webp"><strong>女神降临</strong><span>连载</span></a>''';
    const detailHtml = '''
<img src="https://img.songzimanhua.com/cover.webp" alt="女神降临漫画封面">
<div class="detail-main"><h1>女神降临</h1>
<div class="detail-author-line">作者：<a href="/creator/19751/">喵喵</a></div>
<strong data-detail-status>连载</strong><p class="intro">女神妆前妆后差别大</p></div>
<div id="all-chapters" class="all-chapter-grid">
  <a href="/read/3/"><span>第3话</span></a><a href="/read/2/"><span>第2话</span></a><a href="/read/1/"><span>第1话</span></a>
</div>''';
    const pageHtml = '<img class="reader-page-image" src="https://img.songzimanhua.com/1.webp">';

    test('搜索、详情与章节', () {
      final list = parseSearchHtml(searchHtml, src.rule);
      expect(list.length, 1);
      expect(list.first.title, '女神降临');
      expect(list.first.url, 'https://songzimanhua.com/book/19751/');
      final d = parseDetailHtml(detailHtml, src.rule, list.first);
      expect(d.cover, 'https://img.songzimanhua.com/cover.webp');
      expect(d.author, '喵喵');
      expect(d.status, '连载');
      expect(d.intro, '女神妆前妆后差别大');
      expect(d.chapters.length, 3);
      final fixed = reverseNewestFirstDetail(d);
      expect(fixed.chapters.map((c) => c.name).toList(), ['第1话', '第2话', '第3话']);
      final pages = parsePageHtml(pageHtml, src.rule, 'https://songzimanhua.com/read/1/');
      expect(pages.first.url, 'https://img.songzimanhua.com/1.webp');
    });
  });

  group('榛果漫画', () {
    final src = HazelComicSource();
    const searchHtml = '''
<article class="comic-card issue-card">
  <a href="/comic/19751/" class="cover-link"><img src="https://img.hazelmaka.com/cover.webp"></a>
  <h3><a href="/comic/19751/">女神降临</a></h3>
</article>''';
    const detailHtml = '''
<img class="detail-cover" src="https://img.hazelmaka.com/cover.webp">
<h1>女神降临</h1><p class="detail-desc">女神妆前妆后差别大</p>
<dl class="detail-meta"><div><dt>作者</dt><dd>喵喵</dd></div></dl>
<div class="chapter-list"><a href="/chapter/3/"><span class="chapter-name">第3话</span></a><a href="/chapter/1/"><span class="chapter-name">第1话</span></a></div>''';
    const pageHtml =
        '<img data-reader-page="0" src="https://img.hazelmaka.com/1.webp"><img data-reader-page="1" src="https://img.hazelmaka.com/2.webp">';

    test('搜索、详情与章节', () {
      final list = parseSearchHtml(searchHtml, src.rule);
      expect(list.length, 1);
      expect(list.first.title, '女神降临');
      expect(list.first.url, 'https://hazelmaka.com/comic/19751/');
      expect(list.first.cover, 'https://img.hazelmaka.com/cover.webp');
      final d = parseDetailHtml(detailHtml, src.rule, list.first);
      expect(d.author, '喵喵');
      expect(d.intro, '女神妆前妆后差别大');
      expect(d.cover, 'https://img.hazelmaka.com/cover.webp');
      final fixed = reverseNewestFirstDetail(d);
      expect(fixed.chapters.map((c) => c.name).toList(), ['第1话', '第3话']);
      final pages = parsePageHtml(pageHtml, src.rule, 'https://hazelmaka.com/chapter/1/');
      expect(pages.length, 2);
      expect(pages.first.url, 'https://img.hazelmaka.com/1.webp');
    });
  });

  group('火龙果漫画', () {
    final src = HlgComicSource();
    const searchHtml = '''
<article class="search-result-card">
  <a href="/comic/hlg-f8n" class="search-result-cover"><img src="https://img.guazicdn.com/cover.webp"></a>
  <h2><a href="/comic/hlg-f8n">女神降临</a></h2>
</article>''';
    const detailHtml = '''
<h1>女神降临</h1><p class="comic-author">作者：<a href="/authors/x">喵喵</a></p>
<dl class="comic-meta-v2"><div><span class="comic-tag-links"><a data-comic-filter="status" href="/category?status=x">连载</a></span></div></dl>
<p class="comic-summary-v2">女神妆前妆后差别大</p>
<div class="chapter-grid-v2">
  <a href="/chapter/hlg-mgjs"><span>外传 最终话</span></a>
  <a href="/chapter/hlg-m5t8"><span>第1话</span></a>
</div>''';
    const pageHtml = '<img id="page-1" class="reader-page-image" src="/hlgmh-image-v2/1.webp">';

    test('搜索、详情与相对图片地址补全', () {
      final list = parseSearchHtml(searchHtml, src.rule);
      expect(list.length, 1);
      expect(list.first.title, '女神降临');
      expect(list.first.url, 'https://hlgmh.com/comic/hlg-f8n');
      final d = parseDetailHtml(detailHtml, src.rule, list.first);
      expect(d.author, '喵喵');
      expect(d.status, '连载');
      expect(d.intro, '女神妆前妆后差别大');
      expect(d.cover, 'https://img.guazicdn.com/cover.webp');
      final fixed = reverseNewestFirstDetail(d);
      expect(fixed.chapters.map((c) => c.name).toList(), ['第1话', '外传 最终话']);
      final pages = parsePageHtml(pageHtml, src.rule, 'https://hlgmh.com/chapter/hlg-m5t8');
      expect(pages.first.url, 'https://hlgmh.com/hlgmh-image-v2/1.webp');
    });
  });

  group('漫画之家', () {
    final src = ManhuaguiCcComicSource();
    const searchHtml = '''
<a class="comics-card" href="/comic/bolatu"><img src="https://img.bzcdn.net/cover.jpg"><p class="title">女神降临</p></a>''';
    const detailHtml = '''
<div class="cover-wrapper"><img src="https://img.bzcdn.net/cover.jpg"></div>
<div class="meta-item">作者：<b>喵喵</b></div>
<div class="meta-item"><b>连载</b></div>
<div class="meta-item"><b>恋爱</b></div>
<div class="summary">女神妆前妆后差别大</div>
<div class="chapter-list"><a class="chapter-item" href="/comic/bolatu/3.html">第3话</a><a class="chapter-item" href="/comic/bolatu/2.html">第2话</a><a class="chapter-item" href="/comic/bolatu/1.html">第1话</a></div>''';
    const pageHtml = '''
<div id="reader-container">
  <img class="manga-img" data-src="https://s2.bzcdn.net/comics/cover/banner.jpg">
  <img class="manga-img" data-src="https://s2.bzcdn.net/comics/1.jpg">
  <img class="manga-img" data-src="https://s2.bzcdn.net/comics/2.jpg">
  <img class="manga-img" src="https://s2.bzcdn.net/comics/3.jpg">
</div>''';

    test('搜索、详情、目录反转与过滤推荐封面', () {
      final list = parseSearchHtml(searchHtml, src.rule);
      expect(list.length, 1);
      expect(list.first.title, '女神降临');
      expect(list.first.url, 'https://manhuagui.cc/comic/bolatu');
      expect(list.first.cover, 'https://img.bzcdn.net/cover.jpg');
      final d = parseDetailHtml(detailHtml, src.rule, list.first);
      expect(d.author, '喵喵');
      expect(d.status, '连载');
      expect(d.intro, '女神妆前妆后差别大');
      expect(d.cover, 'https://img.bzcdn.net/cover.jpg');
      expect(d.chapters.map((c) => c.name).toList(), ['第3话', '第2话', '第1话']);
      final fixed = reverseNewestFirstDetail(d);
      expect(fixed.chapters.map((c) => c.name).toList(), ['第1话', '第2话', '第3话']);
      expect(fixed.chapters.map((c) => c.index).toList(), [0, 1, 2]);
      expect(fixed.lastChapter, '第3话');
      final pages = parsePageHtml(pageHtml, src.rule, 'https://manhuagui.cc/comic/bolatu/1.html');
      expect(pages.map((p) => p.url).toList(), [
        'https://s2.bzcdn.net/comics/1.jpg',
        'https://s2.bzcdn.net/comics/2.jpg',
        'https://s2.bzcdn.net/comics/3.jpg',
      ]);
    });
  });

  group('图片 Referer', () {
    test('四个新源按各自站点根地址发 Referer', () {
      expect(
        GuaziComicSource().imageHeaders('https://img.guazicdn.com/a.webp')['Referer'],
        'https://www.guazimanhua.com',
      );
      expect(
        SongziComicSource().imageHeaders('https://img.songzimanhua.com/a.webp')['Referer'],
        'https://songzimanhua.com',
      );
      expect(
        HazelComicSource().imageHeaders('https://img.hazelmaka.com/a.webp')['Referer'],
        'https://hazelmaka.com',
      );
      expect(
        HlgComicSource().imageHeaders('https://hlgmh.com/hlgmh-image-v2/a.webp')['Referer'],
        'https://hlgmh.com',
      );
    });

    test('漫画人图床 Referer 精确到章节页', () {
      final src = ManhuarenComicSource();
      expect(
        src.imageHeaders(
          'https://x.cdndm5.com/1.jpg',
          chapterUrl: 'manga:manhuaren:abc:487947',
        )['Referer'],
        'https://www.manhuaren.com/m487947/',
      );
      expect(
        src.imageHeaders('https://x.cdndm5.com/1.jpg')['Referer'],
        'https://www.manhuaren.com/',
      );
    });
  });
}
