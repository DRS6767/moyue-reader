@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_classify_native.dart';
import 'package:moyue_reader/assistant/search/toc_page_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/manga/qq_comic_native.dart';

TocPagePlan _plan(List<TocPlanAnchor> anchors) =>
    TocPagePlan(anchors: anchors, bodyId: 2, htmlId: 1);

TocPlanAnchor _a(
  int id,
  String href,
  String text, {
  List<int> ancestors = const [10, 3, 2],
  bool inSelector = true,
}) => TocPlanAnchor(
  id: id,
  href: href,
  text: text,
  inSelector: inSelector,
  ancestors: ancestors,
);

void main() {
  tearDown(() {
    TocPageNative.debugPlanOverride = null;
    debugTocClassifyExtOverride = null;
    QqComicNative.debugChapterDataOverride = null;
  });

  group('批 111 toc_classify_ext 装配', () {
    test('章节链接强特征用原生 chapterLike：选定特殊标题所在目录', () {
      final anchors = <TocPlanAnchor>[
        for (var i = 1; i <= 3; i++)
          _a(i, '/book/1/$i.html', '特别$i', ancestors: const [20, 3, 2]),
        for (var i = 1; i <= 5; i++)
          _a(
            100 + i,
            '/other/$i.html',
            '其他$i',
            ancestors: const [30, 4, 2],
            inSelector: false,
          ),
      ];
      TocPageNative.debugPlanOverride = (_, __) => _plan(anchors);

      // 原生扩展标记 3 条「特别N」是章节链接 → 强特征路径选中 /book/1/。
      debugTocClassifyExtOverride = (titles) => [
        for (final t in titles)
          (
            descOrdinal: null,
            chapterLike: t.startsWith('特别'),
            navWord: false,
          ),
      ];
      final r = readTocFull('<html></html>', baseUrl: 'https://x.test/a/');
      expect(r.entries.map((e) => e.title).toList(), ['特别1', '特别2', '特别3']);

      // 扩展不可用 → 回落 Dart：强特征 <3 走同前缀兜底，选条数更多的 /other/。
      debugTocClassifyExtOverride = null;
      final r2 = readTocFull('<html></html>', baseUrl: 'https://x.test/a/');
      expect(r2.entries.map((e) => e.title).toList(), [
        '其他1',
        '其他2',
        '其他3',
        '其他4',
        '其他5',
      ]);
    });

    test('扩展数量不匹配/抛异常时自动走原 Dart 判定', () {
      final anchors = <TocPlanAnchor>[
        _a(1, '/book/1/1.html', '第1章 甲'),
        _a(2, '/book/1/2.html', '第2章 乙'),
        _a(3, '/book/1/3.html', '第3章 丙'),
      ];
      TocPageNative.debugPlanOverride = (_, __) => _plan(anchors);
      debugTocClassifyExtOverride = (titles) => const [];
      final r = readTocFull('<html></html>', baseUrl: 'https://x.test/book/1/');
      expect(r.entries.length, 3);

      debugTocClassifyExtOverride = (titles) => throw StateError('boom');
      final r2 = readTocFull('<html></html>', baseUrl: 'https://x.test/book/1/');
      expect(r2.entries.length, 3);
    });

    test('展开容器时用原生 navWord 排掉导航链接', () {
      final anchors = <TocPlanAnchor>[
        _a(1, '/book/1/1.html', '第1章 甲'),
        _a(2, '/book/1/2.html', '第2章 乙'),
        _a(3, '/book/1/3.html', '特别篇'),
        _a(4, '/book/1/4.html', '第3章 丙'),
      ];
      TocPageNative.debugPlanOverride = (_, __) => _plan(anchors);

      // override 把「特别篇」判成导航词（Dart 原正则不会命中它）。
      debugTocClassifyExtOverride = (titles) => [
        for (final t in titles)
          (
            descOrdinal: null,
            chapterLike: t.startsWith('第'),
            navWord: t == '特别篇',
          ),
      ];
      final withExt = readTocFull(
        '<html></html>',
        baseUrl: 'https://x.test/book/1/',
      );
      expect(withExt.entries.map((e) => e.title).toList(), [
        '第1章 甲',
        '第2章 乙',
        '第3章 丙',
      ]);

      // 无扩展时由 Dart 原逻辑处理：特别篇被展开保留。
      debugTocClassifyExtOverride = null;
      final noExt = readTocFull(
        '<html></html>',
        baseUrl: 'https://x.test/book/1/',
      );
      expect(noExt.entries.length, 4);
      expect(noExt.entries.map((e) => e.title), contains('特别篇'));
    });

    test('倒序检测复用原生 descOrdinal（32 条整份倒序会翻正）', () {
      final anchors = <TocPlanAnchor>[
        for (var i = 32; i >= 1; i--) _a(100 + i, '/book/1/$i.html', '段落$i'),
      ];
      TocPageNative.debugPlanOverride = (_, __) => _plan(anchors);
      debugTocClassifyExtOverride = (titles) => [
        for (final t in titles)
          (
            descOrdinal: int.parse(t.substring(2)),
            chapterLike: true,
            navWord: false,
          ),
      ];
      final r = readTocFull('<html></html>', baseUrl: 'https://x.test/book/1/');
      expect(r.entries.length, 32);
      expect(r.reversed, isTrue);
      expect(r.entries.first.title, '段落1');
      expect(r.entries.last.title, '段落32');
      expect(r.entries.first.index, 0);
    });

    test('站内绝对路径 URL 快速路径与复杂 href 回落结果一致', () {
      final anchors = <TocPlanAnchor>[
        for (var i = 1; i <= 35; i++) _a(i, '/book/1/$i.html', '第$i章 标题'),
        _a(40, '/book/1/q.html?a=1&b=2', '第40章 查询'),
        _a(41, '/book/1/a%2Fb.html', '第41章 编码'),
        _a(42, '/book/1/f.html#top', '第42章 片段'),
      ];
      TocPageNative.debugPlanOverride = (_, __) => _plan(anchors);
      debugTocClassifyExtOverride = (titles) => [
        for (final t in titles)
          (
            descOrdinal: null,
            chapterLike: t.startsWith('第'),
            navWord: false,
          ),
      ];
      final r = readTocFull('<html></html>', baseUrl: 'https://x.test/book/1/');
      expect(r.entries.length, 38);
      expect(r.entries[0].url, 'https://x.test/book/1/1.html');
      expect(r.entries[34].url, 'https://x.test/book/1/35.html');
      expect(r.entries[35].url, 'https://x.test/book/1/q.html?a=1&b=2');
      expect(r.entries[36].url, 'https://x.test/book/1/a%2Fb.html');
      expect(r.entries[37].url, 'https://x.test/book/1/f.html#top');
    });
  });

  group('批 111 QQ 章节 DATA 原生抽取', () {
    test('原生覆盖优先，空串与 null（回落）语义区分', () {
      QqComicNative.debugChapterDataOverride = (html) => 'native-data';
      expect(QqComicNative.chapterData('var DATA = \'x\';'), 'native-data');

      QqComicNative.debugChapterDataOverride = (html) => '';
      expect(QqComicNative.chapterData('ignored'), '');

      QqComicNative.debugChapterDataOverride = (html) => null;
      expect(QqComicNative.chapterData('ignored'), isNull);

      QqComicNative.debugChapterDataOverride = (html) =>
          throw StateError('boom');
      expect(QqComicNative.chapterData('ignored'), isNull);
    });
  });
}