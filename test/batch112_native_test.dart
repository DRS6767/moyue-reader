/// 批 112：目录页原生计划紧凑二进制协议解析 + `findTocPages` 折叠文本预计算回归。
library;

import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/page_pager.dart';
import 'package:moyue_reader/assistant/search/toc_page_native.dart';

List<int> _u32(int v) =>
    [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

List<int> _binPlan({
  required List<Map<String, Object>> anchors,
  int bodyId = 2,
  int htmlId = 1,
}) {
  final out = <int>[..._u32(anchors.length)];
  for (final a in anchors) {
    final href = utf8.encode(a['href'] as String);
    final text = utf8.encode(a['text'] as String);
    final anc = a['anc'] as List<int>;
    out.addAll(_u32(a['id'] as int));
    out.addAll(_u32((a['inSel'] as bool) ? 1 : 0));
    out.addAll(_u32(anc.length));
    for (final p in anc) {
      out.addAll(_u32(p));
    }
    out.addAll(_u32(href.length));
    out.addAll(href);
    out.addAll(_u32(text.length));
    out.addAll(text);
  }
  out.addAll(_u32(bodyId));
  out.addAll(_u32(htmlId));
  return out;
}

void main() {
  group('TocPageNative 紧凑二进制解析', () {
    test('正常计划：字段 / 中文 UTF-8 / 空 href / 祖先链完整还原', () {
      final bytes = _binPlan(
        anchors: [
          {
            'id': 10,
            'inSel': true,
            'anc': [7, 5, 2, 1],
            'href': '/book/1/1.html',
            'text': '第1章 开始',
          },
          {
            'id': 12,
            'inSel': false,
            'anc': [7, 5, 2, 1],
            'href': '',
            'text': '  第2章 嵌套 ',
          },
        ],
        bodyId: 2,
        htmlId: 1,
      );
      final p = TocPageNative.debugParsePlanBinary(bytes);
      expect(p, isNotNull);
      expect(p!.bodyId, 2);
      expect(p.htmlId, 1);
      expect(p.anchors.length, 2);
      final a0 = p.anchors[0];
      expect(a0.id, 10);
      expect(a0.inSelector, isTrue);
      expect(a0.href, '/book/1/1.html');
      expect(a0.text, '第1章 开始');
      expect(a0.ancestors, [7, 5, 2, 1]);
      final a1 = p.anchors[1];
      expect(a1.id, 12);
      expect(a1.inSelector, isFalse);
      expect(a1.href, '');
      expect(a1.text, '  第2章 嵌套 ');
      expect(a1.ancestors, [7, 5, 2, 1]);
    });

    test('空计划（0 条 anchor）也能还原 body/html', () {
      final bytes = _binPlan(anchors: [], bodyId: 2, htmlId: 1);
      final p = TocPageNative.debugParsePlanBinary(bytes);
      expect(p, isNotNull);
      expect(p!.anchors, isEmpty);
      expect(p.bodyId, 2);
      expect(p.htmlId, 1);
    });

    test('截断 / 尾巴多余字节 / 非法标志 / 零 id / 零祖先 / 零 body 全部回落 null', () {
      final valid = _binPlan(
        anchors: [
          {'id': 9, 'inSel': true, 'anc': [2, 1], 'href': '/a', 'text': 'A'},
        ],
      );
      expect(TocPageNative.debugParsePlanBinary(valid), isNotNull);

      expect(TocPageNative.debugParsePlanBinary([]), isNull);
      expect(TocPageNative.debugParsePlanBinary([1, 2]), isNull);
      expect(
        TocPageNative.debugParsePlanBinary(valid.sublist(0, valid.length - 1)),
        isNull,
      );
      expect(
        TocPageNative.debugParsePlanBinary([...valid, 0]),
        isNull,
      );

      // 非法 flags（bit1 置位）
      final badFlags = List<int>.from(valid);
      // count(4) + id(4) 之后是 flags
      badFlags[8] = 2;
      expect(TocPageNative.debugParsePlanBinary(badFlags), isNull);

      // id = 0
      final zeroId = List<int>.from(valid);
      zeroId.fillRange(4, 8, 0);
      expect(TocPageNative.debugParsePlanBinary(zeroId), isNull);

      // 祖先里有 0（count 在第 12..15，首个祖先在第 16..19）
      final zeroAnc = List<int>.from(valid);
      zeroAnc.fillRange(16, 20, 0);
      expect(TocPageNative.debugParsePlanBinary(zeroAnc), isNull);

      // bodyId = 0（最后 8 字节）
      final zeroBody = List<int>.from(valid);
      zeroBody.fillRange(valid.length - 8, valid.length - 4, 0);
      expect(TocPageNative.debugParsePlanBinary(zeroBody), isNull);

      // 超大 count（直接拒绝，不尝试分配）
      expect(
        TocPageNative.debugParsePlanBinary([0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0]),
        isNull,
      );
    });

    test('非法 UTF-8 字符串返回 null 不抛异常', () {
      final bytes = <int>[
        ..._u32(1),
        ..._u32(1), // id
        ..._u32(0), // flags
        ..._u32(0), // anc count
        ..._u32(1), // href len
        0xFF, // 非法 UTF-8
        ..._u32(0), // text len
        ..._u32(2),
        ..._u32(1),
      ];
      expect(TocPageNative.debugParsePlanBinary(bytes), isNull);
    });
  });

  group('findTocPages 折叠文本预计算回归', () {
    String page(String body) => '<html><body>$body</body></html>';

    test('anchor 文本含全角空格仍能进页码组', () {
      final plan = findTocPages(
        page(
          '<a href="index_2.html">\u00a02\u00a0</a>'
          '<a href="index_3.html">\u30003\u3000</a>',
        ),
        baseUrl: 'http://x.com/book/1/',
      );
      expect(plan.mode, 'page-links');
      expect(plan.pages, [
        'http://x.com/book/1/index_2.html',
        'http://x.com/book/1/index_3.html',
      ]);
    });

    test('anchor 区间文本含空白仍能进区间组', () {
      final plan = findTocPages(
        page(
          '<a href="?page=2">101\u3000-\u3000200章</a>'
          '<a href="?page=3">201 - 300章</a>',
        ),
        baseUrl: 'http://x.com/book/1/index.html',
      );
      expect(plan.mode, 'range-links');
      expect(plan.pages, [
        'http://x.com/book/1/index.html?page=2',
        'http://x.com/book/1/index.html?page=3',
      ]);
    });

    test('「下一页」文本带空白仍能走 next-link', () {
      final plan = findTocPages(
        page('<a href="index_2.html">  下一页  </a>'),
        baseUrl: 'http://x.com/book/1/',
      );
      expect(plan.mode, 'next-link');
      expect(plan.pages, ['http://x.com/book/1/index_2.html']);
    });

    test('option 文本含全角空格仍能进页码组 / 区间组', () {
      final numPlan = findTocPages(
        page(
          '<select><option value="/book/1/index_2.html">\u00a02</option>'
          '<option value="/book/1/index_3.html">\u30003</option></select>',
        ),
        baseUrl: 'http://x.com/book/1/',
      );
      expect(numPlan.mode, 'page-links');
      expect(numPlan.pages.length, 2);

      final rangePlan = findTocPages(
        page(
          '<select><option value="?page=2">101\u00a0-\u00a0200章</option>'
          '<option value="?page=3">201~300章</option></select>',
        ),
        baseUrl: 'http://x.com/book/1/index.html',
      );
      expect(rangePlan.mode, 'range-links');
      expect(rangePlan.pages.length, 2);
    });
  });
}