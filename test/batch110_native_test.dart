@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/shuqi_client.dart';
import 'package:moyue_reader/assistant/search/shuqi_native.dart';
import 'package:moyue_reader/manga/kuaikan_native.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/kuaikan_comic_source.dart';
import 'package:moyue_reader/wenku/wenku_native.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';

/// 批 110：书旗搜索/详情、快看目录/图片、轻小说文库搜索/书单的原生装配与回落。
void main() {
  tearDown(() {
    ShuqiNative.debugSearchOverride = null;
    ShuqiNative.debugDetailOverride = null;
    KuaikanNative.debugEntriesOverride = null;
    KuaikanNative.debugPagesOverride = null;
    WenkuNative.debugSearchOverride = null;
    WenkuNative.debugBookListOverride = null;
  });

  // ------------------------------------------------------------------ //
  // 书旗
  // ------------------------------------------------------------------ //

  group('书旗搜索', () {
    test('原生字段装配（书名/作者/封面/分类/简介与 Book 元信息）', () {
      ShuqiNative.debugSearchOverride = ({required String html}) =>
          const <ShuqiSearchEntry>[
            ShuqiSearchEntry(
              id: '52774',
              cover: 'https://x.test/cover.jpg',
              name: '斗破苍穹',
              author: '天蚕土豆',
              kind: '异界大陆',
              intro: '三十年河东',
            ),
            ShuqiSearchEntry(
              id: '52775',
              cover: '',
              name: '第二本',
              author: '',
              kind: '',
              intro: '',
            ),
          ];
      final list = ShuqiClient.parseSearchForTest('<html></html>');
      expect(list.map((b) => b.name).toList(), <String>['斗破苍穹', '第二本']);
      final first = list.first;
      expect(first.author, '天蚕土豆');
      expect(first.coverUrl, 'https://x.test/cover.jpg');
      expect(first.kind, '异界大陆');
      expect(first.intro, '三十年河东');
      expect(first.bookUrl, 'https://www.shuqi.com/book/52774.html');
      expect(first.source, 'shuqi');
      expect(first.sourceUrl, 'https://www.shuqi.com');
      expect(first.sourceName, '书旗小说');
    });

    test('原生抛异常/返回 null 回落 Dart：清洗 em/实体/作者前缀，空名不吞去重名额', () {
      ShuqiNative.debugSearchOverride = ({required String html}) =>
          throw StateError('boom');
      const html = '<ul>'
          '<li><a class="book-cover" href="/book/52774.html">'
          '<img src="//img.test/1.jpg"></a>'
          '<a class="ellipsis" href="/book/52774.html">   </a>'
          '<p class="book-autor"><a>作者：坏卡片</a></p></li>'
          '<li><a class="book-cover" href="/book/52774.html">'
          '<img src="//img.test/1.jpg"></a>'
          '<a class="ellipsis" href="/book/52774.html"><em>斗破</em>苍穹 &amp; 续</a>'
          '<p class="book-autor"><a>作者：天蚕土豆</a></p>'
          '<div class="category">异界<em>大陆</em></div>'
          '<p class="book-newc">简介<br>&nbsp;换行 &lt;b&gt;</p></li>'
          '<li><a class="book-cover" href="/book/52774.html">'
          '<img src="//img.test/dup.jpg"></a>'
          '<a class="ellipsis" href="/book/52774.html">重复同 id</a></li>'
          '</ul>';
      final list = ShuqiClient.parseSearchForTest(html);
      expect(list.length, 1);
      final b = list.single;
      expect(b.name, '斗破苍穹 & 续');
      expect(b.author, '天蚕土豆');
      expect(b.kind, '异界大陆');
      expect(b.intro, '简介 换行 <b>');
      expect(b.coverUrl, 'https://img.test/1.jpg');
      expect(b.bookUrl, 'https://www.shuqi.com/book/52774.html');
    });
  });

  group('书旗详情', () {
    test('原生完整字段装配', () {
      ShuqiNative.debugDetailOverride = ({required String html}) =>
          const ShuqiDetailData(
            found: true,
            name: '斗破苍穹',
            cover: 'https://x.test/cover.jpg',
            author: '天蚕土豆',
            intro: '完整简介',
            kind: '异界大陆',
            status: '完结',
            wordCount: '522.50万字',
            heat: '601.72W',
            tags: '热血,升级',
            updateTime: '2025-06-25',
          );
      final b = ShuqiClient.parseDetailForTest('<html></html>', '52774')!;
      expect(b.name, '斗破苍穹');
      expect(b.author, '天蚕土豆');
      expect(b.coverUrl, 'https://x.test/cover.jpg');
      expect(b.intro, '完整简介');
      expect(b.kind, '异界大陆');
      expect(b.status, '完结');
      expect(b.wordCount, '522.50万字');
      expect(b.heat, '601.72W');
      expect(b.tags, '热血,升级');
      expect(b.updateTime, '2025-06-25');
      expect(b.bookUrl, 'https://www.shuqi.com/book/52774.html');
      expect(b.source, 'shuqi');
    });

    test('原生 found=false 直接返回 null（不回落）', () {
      ShuqiNative.debugDetailOverride = ({required String html}) =>
          ShuqiDetailData.notFound;
      expect(
        ShuqiClient.parseDetailForTest(
          '<span class="bname">其实有书名</span>',
          '1',
        ),
        isNull,
      );
    });

    test('原生抛异常回落 Dart：标签/实体清洗与作者前缀剥离', () {
      ShuqiNative.debugDetailOverride = ({required String html}) =>
          throw StateError('boom');
      const html = '<span class="bname"><em>斗破</em>苍穹 &amp; 续</span>'
          '<img src="//img.test/cover.jpg" class="cover">'
          '<div class="bauthor">作者：<a>作者：天蚕土豆</a></div>'
          '<div class="show js-showDesc" data-text="简介 &amp; 更多 展开">x</div>'
          '<div class="tags clear"><a>热血</a><a>升级</a></div>'
          '<div class="lastchapter clear">'
          '<li>异界大陆</li><li>522.50万字</li><li>完结</li>'
          '<li>2025-06-25 09:49更新</li></div>'
          '<span>热度：601.72W</span>';
      final b = ShuqiClient.parseDetailForTest(html, '52774')!;
      expect(b.name, '斗破苍穹 & 续');
      expect(b.coverUrl, 'https://img.test/cover.jpg');
      expect(b.author, '天蚕土豆');
      expect(b.intro, '简介 & 更多');
      expect(b.tags, '热血,升级');
      expect(b.kind, '异界大陆');
      expect(b.wordCount, '522.50万字');
      expect(b.status, '完结');
      expect(b.updateTime, '2025-06-25');
      expect(b.heat, '601.72W');
    });
  });

  // ------------------------------------------------------------------ //
  // 快看
  // ------------------------------------------------------------------ //

  group('快看漫画', () {
    const nuxtHtml = '<html><head>'
        '<meta name="description" content="漫画 &amp; 简介"></head><body>'
        '<script>window.__NUXT__=(function(a,b,c,d,e,f,g,h){'
        'return {topic:{comics:[{id:f,title:g},{id:e,title:d}]},'
        'chapter:{comic_images:['
        '{url:"https:\\u002F\\u002Fcdn.test\\u002F1.jpg",'
        'url1280:h},'
        '{url:"https:\\u002F\\u002Fcdn.test\\u002F2.jpg"}'
        ']}};'
        '}(false,0,true,"第2话",2002,64873,"第1话",'
        '"https:\\u002F\\u002Fcdn.test\\u002F1_big.jpg"))'
        ';</script></body></html>';

    const brief = MangaBrief(
      id: '1745',
      title: '漫画',
      cover: '',
      sourceId: 'kuaikan',
      url: 'https://www.kuaikanmanhua.com/web/topic/1745/',
    );

    test('目录：原生 entries 装配（空标题兜底「第 N 话」、章节 url/index）', () {
      KuaikanNative.debugEntriesOverride = (_) =>
          const <KuaikanNativeEntry>[
            KuaikanNativeEntry(id: '64873', title: '第1话 起始'),
            KuaikanNativeEntry(id: '2002', title: ''),
          ];
      final d = KuaikanComicSource.parseDetailHtml(brief, nuxtHtml);
      expect(d.intro, '漫画 & 简介');
      expect(d.chapters.map((c) => c.id).toList(), <String>['64873', '2002']);
      expect(
        d.chapters.map((c) => c.name).toList(),
        <String>['第1话 起始', '第 2 话'],
      );
      expect(d.chapters[0].url, 'manga:kuaikan:1745:64873');
      expect(d.chapters[1].index, 1);
      expect(d.lastChapter, '第 2 话');
      expect(d.status, '连载');
    });

    test('目录：原生返回空表沿用原解析异常', () {
      KuaikanNative.debugEntriesOverride =
          (_) => const <KuaikanNativeEntry>[];
      expect(
        () => KuaikanComicSource.parseDetailHtml(brief, nuxtHtml),
        throwsA(
          isA<MangaException>().having(
            (e) => e.message,
            'message',
            contains('目录结构已变化'),
          ),
        ),
      );
    });

    test('目录：原生抛异常/返回 null 回落 Dart NuxtPayload', () {
      KuaikanNative.debugEntriesOverride = (_) => throw StateError('boom');
      final a = KuaikanComicSource.parseDetailHtml(brief, nuxtHtml);
      expect(a.chapters.map((c) => c.id).toList(), <String>['64873', '2002']);
      expect(
        a.chapters.map((c) => c.name).toList(),
        <String>['第1话', '第2话'],
      );

      KuaikanNative.debugEntriesOverride = (_) => null;
      final b = KuaikanComicSource.parseDetailHtml(brief, nuxtHtml);
      expect(b.chapters.map((c) => c.name).toList(), <String>['第1话', '第2话']);
    });

    test('图片：原生 pages 直接装配', () {
      KuaikanNative.debugPagesOverride = (_) => const <String>[
            'https://cdn.test/a.jpg',
            'https://cdn.test/b.jpg',
          ];
      final pages = KuaikanComicSource.parsePagesHtml('<html></html>');
      expect(pages.map((p) => p.url).toList(), <String>[
        'https://cdn.test/a.jpg',
        'https://cdn.test/b.jpg',
      ]);
    });

    test('图片：原生返回空表沿用付费/无图异常文案', () {
      KuaikanNative.debugPagesOverride = (_) => const <String>[];
      expect(
        () => KuaikanComicSource.parsePagesHtml(nuxtHtml),
        throwsA(
          isA<MangaException>().having(
            (e) => e.message,
            'message',
            contains('没有取到图片'),
          ),
        ),
      );
    });

    test('图片：原生抛异常/返回 null 回落 Dart 合并与 <img> 兜底', () {
      KuaikanNative.debugPagesOverride = (_) => throw StateError('boom');
      final merged = KuaikanComicSource.parsePagesHtml(nuxtHtml);
      expect(merged.map((p) => p.url).toList(), <String>[
        'https://cdn.test/1.jpg',
        'https://cdn.test/2.jpg',
        'https://cdn.test/1_big.jpg',
      ]);

      KuaikanNative.debugPagesOverride = (_) => null;
      const fallbackHtml = '<img src="https://hs1.v3mh.com/image/c1.jpg?a=1&amp;b=2">'
          '<img src="https://hs1.v3mh.com/image/c2.jpg">';
      final fallback = KuaikanComicSource.parsePagesHtml(fallbackHtml);
      expect(fallback.map((p) => p.url).toList(), <String>[
        'https://hs1.v3mh.com/image/c1.jpg?a=1&b=2',
        'https://hs1.v3mh.com/image/c2.jpg',
      ]);
    });
  });

  // ------------------------------------------------------------------ //
  // 轻小说文库
  // ------------------------------------------------------------------ //

  group('轻小说文库', () {
    const searchHtml = '''
<html><body>
<div class="sidebar"><a href="book/999.htm">侧边栏推荐</a></div>
<table width="100%" border="0" cellspacing="0">
<caption>轻小说搜索结果</caption>
<tr>
<td width="80"><a href="book/1234.htm"><img src="/image/1/1234/1234s.jpg" border="0"></a></td>
<td><a href="book/1234.htm">刀剑神域</a></td>
</tr>
<tr>
<td width="80"><a href="book/5678.htm"><img src="http://img.wenku8.com/image/1/5678/5678s.jpg" border="0"></a></td>
<td><a href="book/5678.htm">关于我转生变成史莱姆这档事</a></td>
</tr>
</table></body></html>
''';

    test('搜索：原生 brief 装配（id/name/cover 可为空）', () {
      WenkuNative.debugSearchOverride = (_) => <WenkuNativeBrief>[
            (id: 1234, name: '刀剑神域', cover: 'https://img.test/1.jpg'),
            (id: 5678, name: '史莱姆', cover: null),
          ];
      final list = WenkuParser.parseSearchResults('<html></html>');
      expect(list.map((b) => b.id).toList(), <int>[1234, 5678]);
      expect(list.map((b) => b.name).toList(), <String>['刀剑神域', '史莱姆']);
      expect(list[0].cover, 'https://img.test/1.jpg');
      expect(list[1].cover, isNull);
    });

    test('搜索：原生抛异常/返回 null 回落 Dart（scope 裁区间/封面补全/过滤）', () {
      WenkuNative.debugSearchOverride = (_) => throw StateError('boom');
      final a = WenkuParser.parseSearchResults(searchHtml);
      expect(a.map((b) => b.id).toList(), <int>[1234, 5678]);
      expect(a[0].cover, 'https://img.wenku8.com/image/1/1234/1234s.jpg');
      expect(a[1].cover, 'https://img.wenku8.com/image/1/5678/5678s.jpg');
      expect(a.any((b) => b.id == 999), isFalse);

      WenkuNative.debugSearchOverride = (_) => null;
      final b = WenkuParser.parseSearchResults(
        '<a href="/book/4321.htm" title="完整书名">截断的书…</a>',
      );
      expect(b.single.id, 4321);
      expect(b.single.name, '完整书名');
    });

    test('书单：原生 brief 装配', () {
      WenkuNative.debugBookListOverride = (_) => <WenkuNativeBrief>[
            (id: 11, name: '书A', cover: 'https://img.test/a.jpg'),
            (id: 12, name: '书B', cover: null),
          ];
      final list = WenkuParser.parseBookList('<html></html>');
      expect(list.map((b) => b.id).toList(), <int>[11, 12]);
      expect(list.first.cover, 'https://img.test/a.jpg');
      expect(list.last.cover, isNull);
    });

    test('书单：原生抛异常/返回 null 回落 Dart（title 优先、重复 id 补封面、保序）', () {
      WenkuNative.debugBookListOverride = (_) => throw StateError('boom');
      const html = '<a href="/book/11.htm" title="完整书名">截断…</a>'
          '<a href="/book/12.htm">第二本</a>'
          '<a href="/book/11.htm"><img src="/image/1/11/11s.jpg">完整书名带图</a>'
          '<a href="/book/12.htm" title="第二本改名"><img src="http://img.wenku8.com/x.jpg"></a>';
      final list = WenkuParser.parseBookList(html);
      expect(list.map((b) => b.id).toList(), <int>[11, 12]);
      expect(list[0].name, '完整书名带图');
      expect(list[0].cover, 'https://img.wenku8.com/image/1/11/11s.jpg');
      expect(list[1].name, '第二本改名');
      expect(list[1].cover, 'https://img.wenku8.com/x.jpg');

      WenkuNative.debugBookListOverride = (_) => null;
      final fallback = WenkuParser.parseBookList(
        '<a href="/book/77.htm">单本</a>',
      );
      expect(fallback.single.id, 77);
      expect(fallback.single.name, '单本');
    });
  });
}