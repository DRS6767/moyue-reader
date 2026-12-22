@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/qq_comic_native.dart';
import 'package:moyue_reader/manga/sources/qq_comic_source.dart';

const String _detailHtml = '''
<meta name="Keywords" content="航海王,热血,在线阅读,腾讯动漫">
<div class="works-cover"><img src="//manhua.acimg.cn/cover.jpg"></div>
<h1 class="works-intro-title"><strong>航海王</strong></h1>
<p class="works-intro-digi">作者：<em>尾田荣一郎</em></p>
<p class="works-intro-short">路飞成为海贼王的故事。</p>
<label class="works-intro-status">连载中</label>
<ol class="chapter-page-all">
<li><a title="航海王：第1话 起航" href="/ComicView/index/id/505430/cid/1">1</a></li>
<li><a title="航海王：第2话" href="/ComicView/index/id/505430/cid/2">2</a></li>
<li><a title="重复" href="/ComicView/index/id/505430/cid/2">2</a></li>
<li><a title="" href="/ComicView/index/id/505430/cid/3">3</a></li>
</ol>
''';

void main() {
  tearDown(() {
    QqComicNative.debugSearchOverride = null;
    QqComicNative.debugDetailOverride = null;
    QqComicNative.debugRankOverride = null;
    QqComicNative.debugRankGridOverride = null;
  });

  test('搜索：原生原始字段按原逻辑装配，重复 id / 空标题只跳过标题那条', () {
    QqComicNative.debugSearchOverride = (html) => const <QqSearchNativeEntry>[
      QqSearchNativeEntry(
        id: '505430',
        title: ' 航海王 ',
        cover: '//manhua.acimg.cn/a.jpg',
        latest: '<b>更新至1198话</b>',
      ),
      QqSearchNativeEntry(
        id: '505430',
        title: '重复id',
        cover: '//x.jpg',
        latest: 'dup',
      ),
      QqSearchNativeEntry(
        id: '77',
        title: '   ',
        cover: '//y.jpg',
        latest: '空标题',
      ),
      QqSearchNativeEntry(
        id: '77',
        title: '同一id后续补到标题也应跳过',
        cover: '//z.jpg',
        latest: 'same id',
      ),
      QqSearchNativeEntry(
        id: '88',
        title: '第二本',
        cover: '//manhua.acimg.cn/b.jpg',
        latest: '更新至2话',
      ),
    ];
    final list = parseSearchResults('<html>ignored</html>');
    expect(list.map((e) => e.id).toList(), <String>['505430', '88']);
    expect(list.first.title, '航海王');
    expect(list.first.cover, 'https://manhua.acimg.cn/a.jpg');
    expect(list.first.latest, contains('更新至1198话'));
    expect(list.first.sourceId, 'qq');
    expect(list.first.url, 'https://ac.qq.com/Comic/comicInfo/id/505430');
    expect(list.last.cover, 'https://manhua.acimg.cn/b.jpg');
  });

  test('详情：原生字段装配章节（书名去前缀 / 兜底第 N 话 / cid 去重）', () {
    QqComicNative.debugDetailOverride = (html) => const QqDetailNativeData(
      title: ' 航海王 ',
      cover: '//manhua.acimg.cn/cover.jpg',
      author: '尾田荣一郎',
      intro: '第一行\n第二行',
      status: ' 连载中 ',
      keywords: '航海王,热血，冒险, 在线阅读,免费,腾讯动漫,魔法',
      chapters: <QqDetailNativeChapter>[
        QqDetailNativeChapter(cid: '1', title: ' 航海王：第1话 起航 '),
        QqDetailNativeChapter(cid: '1', title: '重复cid'),
        QqDetailNativeChapter(cid: '2', title: '航海王:第2话'),
        QqDetailNativeChapter(cid: '3', title: '   '),
        QqDetailNativeChapter(cid: '', title: '空cid'),
      ],
    );
    final d = parseDetail('<html>ignored</html>', '505430');
    expect(d.title, '航海王');
    expect(d.cover, 'https://manhua.acimg.cn/cover.jpg');
    expect(d.author, '尾田荣一郎');
    expect(d.status, '连载中');
    expect(d.categories, '热血 · 冒险 · 魔法');
    expect(d.chapters.map((c) => c.id).toList(), <String>['1', '2', '3']);
    expect(d.chapters.map((c) => c.name).toList(), <String>['第1话 起航', '第2话', '第 3 话']);
    expect(d.chapters.first.url, 'manga:qq:505430:1');
    expect(d.chapters.last.index, 2);
    expect(d.lastChapter, '第 3 话');
  });

  test('原生返回 null 或抛异常时回落 Dart 正则解析', () {
    QqComicNative.debugDetailOverride = (_) => throw StateError('boom');
    final d = parseDetail(_detailHtml, '505430');
    expect(d.title, '航海王');
    expect(d.cover, 'https://manhua.acimg.cn/cover.jpg');
    expect(d.status, '连载中');
    expect(d.chapters.map((c) => c.id).toList(), <String>['1', '2', '3']);
    expect(d.chapters.map((c) => c.name).toList(), <String>['第1话 起航', '第2话', '第 3 话']);

    QqComicNative.debugSearchOverride = (_) => null;
    final list = parseSearchResults(
      '<li><a class="mod_book_cover" href="/Comic/comicInfo/id/9" title="示例">'
      '<img data-original="//cdn/9.jpg"><i class="mod_book_update">更新至5话</i>'
      '</a></li>',
    );
    expect(list.single.id, '9');
    expect(list.single.title, '示例');
    expect(list.single.cover, 'https://cdn/9.jpg');
    expect(list.single.latest, '更新至5话');
  });

  test('原生详情空标题沿用原 MangaException 语义', () {
    QqComicNative.debugDetailOverride = (html) => const QqDetailNativeData(
      title: '  ',
      cover: '',
      author: '',
      intro: '',
      status: '',
      keywords: '',
      chapters: <QqDetailNativeChapter>[],
    );
    expect(
      () => parseDetail('<html></html>', '1'),
      throwsA(isA<MangaException>()),
    );
  });

  test('榜单：原生字段按原逻辑装配（空标题跳过、重复 id 跳过、作者兜底）', () {
    QqComicNative.debugRankOverride = (html) => const <QqRankNativeEntry>[
      QqRankNativeEntry(
        id: '505430',
        title: ' 航海王 ',
        cover: '//cdn/1.jpg',
        pages: '1198',
        by: ' 尾田 ',
      ),
      QqRankNativeEntry(
        id: '505430',
        title: '重复id',
        cover: '//cdn/dup.jpg',
        pages: '1',
        by: 'x',
      ),
      QqRankNativeEntry(
        id: '77',
        title: '   ',
        cover: '//cdn/2.jpg',
        pages: '2',
        by: '空标题但占用了 id',
      ),
      QqRankNativeEntry(
        id: '77',
        title: '同 id 后续补标题跳过',
        cover: '//cdn/3.jpg',
        pages: '3',
        by: 'x',
      ),
      QqRankNativeEntry(
        id: '88',
        title: '无话数',
        cover: '//cdn/4.jpg',
        pages: '',
        by: ' 作者乙 ',
      ),
      QqRankNativeEntry(
        id: '99',
        title: '全空',
        cover: '',
        pages: '',
        by: '   ',
      ),
    ];
    final list = parseRanking('<html>ignored</html>');
    expect(list.map((e) => e.id).toList(), <String>['505430', '88', '99']);
    expect(list[0].title, '航海王');
    expect(list[0].cover, 'https://cdn/1.jpg');
    expect(list[0].latest, '更新至1198话 · 尾田');
    expect(list[0].url, 'https://ac.qq.com/Comic/comicInfo/id/505430');
    expect(list[1].latest, '作者乙');
    expect(list[1].cover, 'https://cdn/4.jpg');
    expect(list[2].latest, '');
  });

  test('网格榜单：原生字段装配（空名称用 title 属性去前缀兜底）', () {
    QqComicNative.debugRankGridOverride =
        (html) => const <QqRankGridNativeEntry>[
          QqRankGridNativeEntry(
            id: '42',
            name: ' 航海王 ',
            titleAttr: '不用',
            cover: '//cdn/42.jpg',
            latest: ' 更新至1198话 ',
          ),
          QqRankGridNativeEntry(
            id: '42',
            name: '重复id',
            titleAttr: '',
            cover: '',
            latest: '',
          ),
          QqRankGridNativeEntry(
            id: '43',
            name: '   ',
            titleAttr: '腾讯动漫－ 标题兜底 ',
            cover: '//cdn/43.jpg',
            latest: '',
          ),
          QqRankGridNativeEntry(
            id: '44',
            name: '',
            titleAttr: '没有前缀',
            cover: '//cdn/44.jpg',
            latest: '更新至2话',
          ),
          QqRankGridNativeEntry(
            id: '45',
            name: '  ',
            titleAttr: '腾讯动漫-   ',
            cover: '',
            latest: '',
          ),
        ];
    final list = parseRankingGrid('<html>ignored</html>');
    expect(list.map((e) => e.id).toList(), <String>['42', '43', '44']);
    expect(list.map((e) => e.title).toList(), <String>['航海王', '标题兜底', '没有前缀']);
    expect(list[0].latest, '更新至1198话');
    expect(list[0].cover, 'https://cdn/42.jpg');
    expect(list[2].latest, '更新至2话');
  });

  test('榜单原生抛异常/返回 null 时回落 Dart 正则，结果一致', () {
    const rankHtml =
        '<li class="mod-rank-1"><a href="/Comic/comicInfo/id/123" title="航海王">'
        '<img src="//cdn/a.jpg"></a><dd class="text-overflow">尾田</dd>'
        '<span>更新到 <em>1198</em> 话</span></li>'
        '<li class="mod-rank-2"><a href="/Comic/comicInfo/id/456" title="无作者">'
        '<span>更新到<em>3</em>话</span></a></li>';
    QqComicNative.debugRankOverride = (_) => throw StateError('boom');
    final fallbackRank = parseRanking(rankHtml);
    expect(fallbackRank.map((e) => e.id).toList(), <String>['123', '456']);
    expect(fallbackRank[0].latest, '更新至1198话 · 尾田');
    expect(fallbackRank[1].latest, '更新至3话');

    const gridHtml =
        '<li><a class="mod-cover-list-thumb" href="/Comic/ComicInfo/id/42/">'
        '<img data-original="//cdn/42.jpg"></a>'
        '<a class="mod-cover-list-name">航海王</a>'
        '<span class="mod-cover-list-text">更新至1198话</span></li>'
        '<li><a class="mod-cover-list-thumb" href="/Comic/ComicInfo/id/43/">'
        '<img data-original="//cdn/43.jpg"></a>'
        '<a class="mod-cover-list-name">   </a>'
        '<span class="mod-cover-list-text">更新至 2 话</span>'
        '<i title="腾讯动漫－标题兜底"></i></li>';
    QqComicNative.debugRankGridOverride = (_) => null;
    final fallbackGrid = parseRankingGrid(gridHtml);
    expect(fallbackGrid.map((e) => e.id).toList(), <String>['42', '43']);
    expect(fallbackGrid.map((e) => e.title).toList(), <String>['航海王', '标题兜底']);
    expect(fallbackGrid[0].cover, 'https://cdn/42.jpg');
    expect(fallbackGrid[0].latest, '更新至1198话');
  });
}