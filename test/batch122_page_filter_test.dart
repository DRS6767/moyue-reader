/// 批 122：翻页 / 目录分页的候选预筛路径与回落行为。
///
/// 预筛只是把「明显不是翻页/页码的链接」提前丢掉，最终的 URL 补全、同模板、
/// 页码相邻、区间/页码组装仍由 Dart 原逻辑处理，因此对同一页面：
///   过滤路径 == 全量路径 == DOM 兜底路径。
/// 另外守住旧 so 无新符号 / 原生返回 null / 抛异常时的逐层回落。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/page_links_native.dart';
import 'package:moyue_reader/assistant/search/page_pager.dart';
import 'package:moyue_reader/assistant/search/page_toc_native.dart';

String _page(String body) => '<html><body>$body</body></html>';

PageLinkInfo _a(String href, String text, {String rel = ''}) =>
    PageLinkInfo(isAnchor: true, href: href, rel: rel, text: text);

void main() {
  tearDown(() {
    PageNextNative.debugNextOverride = null;
    PageLinksNative.debugLinksOverride = null;
    PageTocFilteredNative.debugTocFilteredOverride = null;
    PageTocNative.debugTocOverride = null;
  });

  group('findContentNextPage：预筛与回落', () {
    test('普通「下一页」：过滤路径命中且不调用全量路径', () {
      final html = _page(
        '<a href="/book/1/12345_1.html">上一页</a>'
        '<a href="/book/1/12345_3.html">下一页</a>'
        '<a href="/book/1/12345.html">目录</a>',
      );
      const cur = 'http://x.com/book/1/12345_2.html';
      final baseline = findContentNextPage(html, currentUrl: cur);
      expect(baseline, 'http://x.com/book/1/12345_3.html');

      var fullCalled = false;
      PageNextNative.debugNextOverride = (_) => [
        _a('/book/1/12345_3.html', '下一页'),
      ];
      PageLinksNative.debugLinksOverride = (_) {
        fullCalled = true;
        return [_a('/book/1/12345_3.html', '下一页')];
      };
      expect(findContentNextPage(html, currentUrl: cur), baseline);
      expect(fullCalled, isFalse);
    });

    test('推荐「第N章」不进候选：过滤路径无候选返回 null，与旧一致', () {
      final html = _page(
        '<a href="/book/1/200.html">第200章 推荐</a>'
        '<a href="/book/1/201.html">第201章 推荐</a>'
        '<a href="/book/1/12345.html">目录</a>',
      );
      const cur = 'http://x.com/book/1/12345.html';
      PageNextNative.debugNextOverride = (_) => const [];
      expect(findContentNextPage(html, currentUrl: cur), isNull);
    });

    test('「下一章」+ 第(1/3)页 标记：过滤候选保留并命中 _2 分页', () {
      final html = _page(
        '<div>第(1/3)页</div>'
        '<a href="/23/23046/448300_2.html">下一章</a>'
        '<a href="/23/23046/448301.html">下一章</a>'
        '<a href="/23/23046/">目录</a>',
      );
      const cur = 'http://x.com/23/23046/448300.html';
      final baseline = findContentNextPage(html, currentUrl: cur);
      expect(baseline, 'http://x.com/23/23046/448300_2.html');

      PageNextNative.debugNextOverride = (_) => [
        _a('/23/23046/448300_2.html', '下一章'),
        _a('/23/23046/448301.html', '下一章'),
      ];
      expect(findContentNextPage(html, currentUrl: cur), baseline);
    });

    test('没有多页标记时「下一章」不误判：过滤候选为空与全量一致', () {
      final html = _page(
        '<a href="/23/23046/448300_2.html">下一章</a>'
        '<a href="/23/23046/448301.html">下一章</a>',
      );
      const cur = 'http://x.com/23/23046/448300.html';
      PageNextNative.debugNextOverride = (_) => const [];
      expect(findContentNextPage(html, currentUrl: cur), isNull);
    });

    test('预筛返回 null / 抛异常 → 回落全量；全量也 null → 回落 DOM', () {
      final html = _page('<a href="/book/1/12345_3.html">下一页</a>');
      const cur = 'http://x.com/book/1/12345_2.html';

      PageNextNative.debugNextOverride = (_) => null;
      PageLinksNative.debugLinksOverride = (_) => [
        _a('/book/1/12345_3.html', '下一页'),
      ];
      expect(
        findContentNextPage(html, currentUrl: cur),
        'http://x.com/book/1/12345_3.html',
      );

      PageNextNative.debugNextOverride = (_) => throw StateError('boom');
      expect(
        findContentNextPage(html, currentUrl: cur),
        'http://x.com/book/1/12345_3.html',
      );

      PageLinksNative.debugLinksOverride = (_) => throw StateError('boom');
      expect(
        findContentNextPage(html, currentUrl: cur),
        'http://x.com/book/1/12345_3.html',
      );
    });
  });

  group('findTocPages：预筛与回落', () {
    const html =
        '<html><body>'
        '<div>第2/3页</div>'
        '<a href="/b/1.html">第1章 开始</a>'
        '<a href="/b/2.html">第2章 继续</a>'
        '<a href="/b/3.html">第3章 结束</a>'
        '<a href="/list?page=2">2</a>'
        '<a href="/list?page=3">3</a>'
        '<a href="/list?page=2">下一页</a>'
        '<a href="/list?page=2">101-200章</a>'
        '<a href="/list?page=3">201-300章</a>'
        '<select>'
        '<option value="/list?page=2">2</option>'
        '<option value="/list?page=3">3</option>'
        '</select>'
        '</body></html>';
    const base = 'http://x.com/list';

    PageTocScan fullScan() => PageTocScan(
      declaredTexts: const ['第2/3页'],
      anchors: [
        _a('/b/1.html', '第1章 开始'),
        _a('/b/2.html', '第2章 继续'),
        _a('/b/3.html', '第3章 结束'),
        _a('/list?page=2', '2'),
        _a('/list?page=3', '3'),
        _a('/list?page=2', '下一页'),
        _a('/list?page=2', '101-200章'),
        _a('/list?page=3', '201-300章'),
      ],
      options: const [
        PageTocOption(value: '/list?page=2', text: '2'),
        PageTocOption(value: '/list?page=3', text: '3'),
      ],
    );

    PageTocScan filteredScan() => PageTocScan(
      declaredTexts: const ['第2/3页'],
      anchors: [
        _a('/list?page=2', '2'),
        _a('/list?page=3', '3'),
        _a('/list?page=2', '下一页'),
        _a('/list?page=2', '101-200章'),
        _a('/list?page=3', '201-300章'),
      ],
      options: const [
        PageTocOption(value: '/list?page=2', text: '2'),
        PageTocOption(value: '/list?page=3', text: '3'),
      ],
    );

    test('过滤路径与 DOM 兜底 / 全量路径结果一致', () {
      final baseline = findTocPages(html, baseUrl: base);
      expect(baseline.pages, isNotEmpty);

      PageTocFilteredNative.debugTocFilteredOverride = (_) => filteredScan();
      final filtered = findTocPages(html, baseUrl: base);
      expect(filtered.pages, baseline.pages);
      expect(filtered.mode, baseline.mode);
      expect(filtered.totalPages, baseline.totalPages);

      PageTocFilteredNative.debugTocFilteredOverride = (_) => null;
      PageTocNative.debugTocOverride = (_) => fullScan();
      final full = findTocPages(html, baseUrl: base);
      expect(full.pages, baseline.pages);
      expect(full.mode, baseline.mode);
      expect(full.totalPages, baseline.totalPages);
    });

    test('预筛返回 null / 抛异常 → 回落全量；全量也 null → 回落 DOM', () {
      final baseline = findTocPages(html, baseUrl: base);

      PageTocFilteredNative.debugTocFilteredOverride = (_) => null;
      PageTocNative.debugTocOverride = (_) => fullScan();
      expect(findTocPages(html, baseUrl: base).pages, baseline.pages);

      PageTocFilteredNative.debugTocFilteredOverride = (_) =>
          throw StateError('boom');
      expect(findTocPages(html, baseUrl: base).pages, baseline.pages);

      PageTocNative.debugTocOverride = (_) => null;
      expect(findTocPages(html, baseUrl: base).pages, baseline.pages);
    });

    test('过滤路径只剩页码候选时总数仍从 declaredTexts 读出', () {
      PageTocFilteredNative.debugTocFilteredOverride = (_) => PageTocScan(
        declaredTexts: const ['1/2页'],
        anchors: [_a('/list?page=2', '2')],
        options: const [],
      );
      final plan = findTocPages(html, baseUrl: base);
      expect(plan.totalPages, 2);
      expect(plan.pages, ['http://x.com/list?page=2']);
    });

    test('过滤路径为空 → 没有分页（不会脑补）', () {
      PageTocFilteredNative.debugTocFilteredOverride = (_) =>
          const PageTocScan(declaredTexts: [], anchors: [], options: []);
      final plan = findTocPages(html, baseUrl: base);
      expect(plan.pages, isEmpty);
      expect(plan.mode, 'none');
    });
  });
}
