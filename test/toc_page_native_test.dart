import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_page_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

TocPagePlan _plan({
  required List<TocPlanAnchor> anchors,
  int bodyId = 2,
  int htmlId = 1,
}) => TocPagePlan(anchors: anchors, bodyId: bodyId, htmlId: htmlId);

TocPlanAnchor _anchor({
  required int id,
  required String title,
  required String href,
  bool inSelector = false,
  List<int> ancestors = const [3, 2, 1],
}) => TocPlanAnchor(
  id: id,
  href: href,
  text: title,
  inSelector: inSelector,
  ancestors: ancestors,
);

const _html = '<html><head><title>t</title></head><body><div id="list"></div></body></html>';

void main() {
  tearDown(() => TocPageNative.debugPlanOverride = null);

  group('TocPageNative.plan 安全回落', () {
    test('非 Android（无 libhanmap.so）返回 null，不抛异常', () {
      expect(TocPageNative.plan('', ''), isNull);
      expect(TocPageNative.plan(_html, ''), isNull);
      expect(TocPageNative.plan('<div><a href="/b/1.html">第1章</a></div>', '#x'), isNull);
    });
  });

  group('原生计划 → Dart 装配路径（debugPlanOverride）', () {
    test('简单目录：过滤/标题清洗/URL 解析/条目顺序与 Dart 路径一致', () {
      final plan = _plan(
        anchors: [
          _anchor(id: 10, title: '第1章 一', href: '/b/1.html'),
          _anchor(id: 11, title: ' 第2章\u3000二 ', href: '/b/2.html'),
          _anchor(id: 12, title: '第3章 三', href: '/b/3.html'),
          _anchor(id: 13, title: '第4章 四', href: '/b/4.html'),
        ],
      );
      TocPageNative.debugPlanOverride = (html, sel) => plan;
      final r = readTocFull(_html, baseUrl: 'http://x.com/book/1/');
      expect(r.entries.map((e) => e.title).toList(), [
        '第1章 一',
        '第2章 二',
        '第3章 三',
        '第4章 四',
      ]);
      expect(r.entries.first.url, 'http://x.com/b/1.html');
      expect(r.groups, 1);
      expect(r.trusted, isTrue);
    });

    test('selector 只圈到顶部预览块 → 被覆盖成全目录，并报 overrode/skipped', () {
      final full = <TocPlanAnchor>[
        for (var i = 1; i <= 8; i++)
          _anchor(
            id: 100 + i,
            title: '第$i章 标题$i',
            href: '/b/$i.html',
            ancestors: [50, 2, 1],
          ),
      ];
      final latest = <TocPlanAnchor>[
        _anchor(
          id: 201,
          title: '第7章 标题7',
          href: '/b/7.html',
          inSelector: true,
          ancestors: [40, 2, 1],
        ),
        _anchor(
          id: 202,
          title: '第8章 标题8',
          href: '/b/8.html',
          inSelector: true,
          ancestors: [40, 2, 1],
        ),
      ];
      final plan = _plan(anchors: [...latest, ...full]);
      TocPageNative.debugPlanOverride = (html, sel) => plan;
      final r = readTocFull(
        _html,
        baseUrl: 'http://x.com/book/100/',
        selector: '.latest a',
      );
      expect(r.entries.length, 8);
      expect(r.entries.first.title, '第1章 标题1');
      expect(r.overrodeSelector, isTrue);
      expect(r.skipped, 1);
    });

    test('_expandGroup：块容器里的「目录」导航链接被过滤，不混进章节', () {
      final plan = _plan(
        anchors: [
          _anchor(id: 30, title: '目录', href: '/book/1/', inSelector: true),
          _anchor(id: 31, title: '第1章 一', href: '/b/1.html', inSelector: true),
          _anchor(id: 32, title: '第2章 二', href: '/b/2.html', inSelector: true),
          _anchor(id: 33, title: '第3章 三', href: '/b/3.html', inSelector: true),
          _anchor(id: 34, title: '第4章 四', href: '/b/4.html', inSelector: true),
        ],
      );
      TocPageNative.debugPlanOverride = (html, sel) => plan;
      final r = readTocFull(
        _html,
        baseUrl: 'http://x.com/book/1/',
        selector: 'div#list',
      );
      expect(r.entries.length, 4);
      expect(r.entries.any((e) => e.title == '目录'), isFalse);
      expect(r.entries.first.title, '第1章 一');
    });

    test('空 anchors 计划 → 空目录（与原实现 all.isEmpty 一致）', () {
      TocPageNative.debugPlanOverride = (html, sel) =>
          _plan(anchors: const []);
      final r = readTocFull(_html, baseUrl: 'http://x.com/book/1/');
      expect(r.entries, isEmpty);
    });
  });

  group('readChapterPage 空 h1 回归', () {
    test('h1 是空白时回落 title 判章序号，不把章节页误判成非章节页', () {
      const html = '''
<html><head><title>第237章 归来_某站</title></head>
<body><h1>   </h1><a href="/book/1/">目录</a></body></html>''';
      final hint = readChapterPage(
        html,
        baseUrl: 'http://x.com/book/1/237.html',
      );
      expect(hint.tocUrl, 'http://x.com/book/1/');
      expect(hint.isChapterPage, isTrue);
    });
  });
}