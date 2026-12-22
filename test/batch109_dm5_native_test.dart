@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/dm5_native.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/sources/dm5_comic_source.dart';
import 'package:moyue_reader/manga/sources/onekkk_comic_source.dart';

void main() {
  tearDown(() {
    Dm5Native.debugDm5SearchOverride = null;
    Dm5Native.debugKkkSearchOverride = null;
    Dm5Native.debugDm5DetailOverride = null;
    Dm5Native.debugKkkDetailOverride = null;
  });

  test('动漫屋搜索：原生原始字段装配（plain / 去重 / id 截取）', () {
    Dm5Native.debugDm5SearchOverride = (html) => const <Dm5SearchNativeEntry>[
      Dm5SearchNativeEntry(path: '/manhua-123/', title: ' 航海王 &amp; 续 '),
      Dm5SearchNativeEntry(path: '/manhua-123/', title: '重复路径'),
      Dm5SearchNativeEntry(path: '/manhua-9/', title: '第二本'),
      Dm5SearchNativeEntry(path: '/bad/', title: '畸形忽略'),
    ];
    final list = Dm5ComicSource.parseSearch('<html></html>');
    expect(list.map((e) => e.id).toList(), <String>['123', '9']);
    expect(list.first.title, '航海王 & 续');
    expect(list.first.url, 'https://www.dm5.com/manhua-123/');
    expect(list.first.sourceId, 'dm5');
  });

  test('动漫屋搜索：无结果提示仍优先返回空', () {
    Dm5Native.debugDm5SearchOverride = (html) => const <Dm5SearchNativeEntry>[
      Dm5SearchNativeEntry(path: '/manhua-1/', title: '推荐位'),
    ];
    final list = Dm5ComicSource.parseSearch('<html>很遗憾，您搜索的内容暂时没有找到</html>');
    expect(list, isEmpty);
  });

  test('动漫屋详情：原生原始 HTML 装配（plain / cid 去重 / 空名兜底）', () {
    Dm5Native.debugDm5DetailOverride = (html) => const Dm5DetailNativeData(
      desc: ' 简介 &amp; 说明 ',
      chapters: <Dm5ChapterNativeEntry>[
        Dm5ChapterNativeEntry(cid: '100', raw: ' 第1话 &amp; 序 '),
        Dm5ChapterNativeEntry(cid: '100', raw: '重复'),
        Dm5ChapterNativeEntry(cid: '101', raw: '<b>第2话</b>'),
        Dm5ChapterNativeEntry(cid: '102', raw: '   '),
      ],
    );
    const brief = MangaBrief(
      id: 'slug',
      title: '漫画',
      cover: '',
      sourceId: 'dm5',
      url: 'https://www.dm5.com/manhua-slug/',
    );
    final d = Dm5ComicSource.parseDetail('<html></html>', brief);
    expect(d.intro, '简介 & 说明');
    expect(d.chapters.map((c) => c.id).toList(), <String>['100', '101', '102']);
    expect(
      d.chapters.map((c) => c.name).toList(),
      <String>['第1话 & 序', '第2话', '第 3 话'],
    );
    expect(d.chapters.first.url, 'manga:dm5:slug:100');
    expect(d.lastChapter, '第 3 话');
  });

  test('动漫屋详情：原生无章节沿用原异常', () {
    Dm5Native.debugDm5DetailOverride = (_) => const Dm5DetailNativeData(
      desc: '',
      chapters: <Dm5ChapterNativeEntry>[],
    );
    const brief = MangaBrief(
      id: 'x',
      title: 'x',
      cover: '',
      sourceId: 'dm5',
      url: '',
    );
    expect(
      () => Dm5ComicSource.parseDetail('<html></html>', brief),
      throwsA(isA<MangaException>()),
    );
  });

  test('动漫屋：原生返回 null / 抛异常时回落 Dart 正则', () {
    Dm5Native.debugDm5SearchOverride = (_) => throw StateError('boom');
    const searchHtml =
        '<a href="/manhua-123/" title="航海王"></a>'
        '<a href="/manhua-123/" title="重复"></a>'
        '<a href="/manhua-456/" title="第二本"></a>';
    expect(
      Dm5ComicSource.parseSearch(searchHtml).map((e) => e.id).toList(),
      <String>['123', '456'],
    );

    Dm5Native.debugDm5DetailOverride = (_) => null;
    final d = Dm5ComicSource.parseDetail(
      '<meta name="Description" content="简介"><div id="chapterlistload">'
      '<a href="/m100/" class="x">第1话 &amp; 序</a>'
      '<a href="/m101/"><b>第2话</b></a>'
      '<a href="/m101/">重复</a></div></ul>',
      const MangaBrief(
        id: 'slug',
        title: '漫画',
        cover: '',
        sourceId: 'dm5',
        url: '',
      ),
    );
    expect(d.intro, '简介');
    expect(d.chapters.map((c) => c.id).toList(), <String>['100', '101']);
    expect(d.chapters.map((c) => c.name).toList(), <String>['第1话 & 序', '第2话']);
  });

  test('极速漫画搜索：原生主匹配装配；原生为空时回落原正则（含倒序属性兜底）', () {
    Dm5Native.debugKkkSearchOverride = (html) =>
        const <KkkSearchNativeEntry>[
          KkkSearchNativeEntry(id: '42', title: ' 测试 &amp; 标题 '),
          KkkSearchNativeEntry(id: '42', title: '重复'),
          KkkSearchNativeEntry(id: '7', title: '第二本'),
        ];
    final list = OneKkkComicSource.parseSearch('<html></html>');
    expect(list.map((e) => e.id).toList(), <String>['42', '7']);
    expect(list.first.title, '测试 & 标题');
    expect(list.first.url, 'https://www.1kkk.com/manhua42/');

    Dm5Native.debugKkkSearchOverride = (_) => const <KkkSearchNativeEntry>[];
    final fallback = OneKkkComicSource.parseSearch(
      '<a title="倒序属性" href="/manhua55/">x</a>',
    );
    expect(fallback.single.id, '55');
    expect(fallback.single.title, '倒序属性');
    expect(fallback.single.url, 'https://www.1kkk.com/manhua55/');
  });

  test('极速漫画详情：原生字段装配（plain / 回数格式 / cid 去重）', () {
    Dm5Native.debugKkkDetailOverride = (html) => const KkkDetailNativeData(
      desc: ' 极速简介 ',
      chapters: <KkkChapterNativeEntry>[
        KkkChapterNativeEntry(num: '11', cid: '9001', title: ' 起航 &amp; 出发 '),
        KkkChapterNativeEntry(num: '12', cid: '9001', title: '重复 cid'),
        KkkChapterNativeEntry(num: '13', cid: '9002', title: '   '),
      ],
    );
    const brief = MangaBrief(
      id: '77',
      title: '漫画',
      cover: '',
      sourceId: '1kkk',
      url: '',
    );
    final d = OneKkkComicSource.parseDetail('<html></html>', brief);
    expect(d.intro, '极速简介');
    expect(d.chapters.map((c) => c.id).toList(), <String>['9001', '9002']);
    expect(
      d.chapters.map((c) => c.name).toList(),
      <String>['第 11 回 · 起航 & 出发', '第 13 回'],
    );
    expect(d.chapters.first.url, 'manga:1kkk:77:9001');
    expect(d.lastChapter, '第 13 回');
  });

  test('极速漫画：原生返回 null 时回落 Dart 正则', () {
    Dm5Native.debugKkkDetailOverride = (_) => null;
    final d = OneKkkComicSource.parseDetail(
      '<meta name="description" content="简介"><div id="chapterlistload">'
      '<a href="/ch11-9001/" title="起航">x</a>'
      '<a href="/ch12-9002/" title="">y</a></div></ul>',
      const MangaBrief(
        id: '77',
        title: '漫画',
        cover: '',
        sourceId: '1kkk',
        url: '',
      ),
    );
    expect(d.intro, '简介');
    expect(d.chapters.map((c) => c.id).toList(), <String>['9001', '9002']);
    expect(
      d.chapters.map((c) => c.name).toList(),
      <String>['第 11 回 · 起航', '第 12 回'],
    );
  });
}