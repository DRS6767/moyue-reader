import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_native.dart';
import 'package:moyue_reader/assistant/search/toc_classify_native.dart';
import 'package:moyue_reader/assistant/search/toc_page_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

void _u32(BytesBuilder b, int v) {
  final d = ByteData(4)..setUint32(0, v, Endian.little);
  b.add(d.buffer.asUint8List());
}

void _str(BytesBuilder b, String s) {
  final bytes = utf8.encode(s);
  _u32(b, bytes.length);
  b.add(bytes);
}

Uint8List _articleBin({
  String docTitle = '标题',
  int more = 0,
  List<List<Object>> candidates = const [],
  int bodyRaw = 0,
  String bodyH1 = '',
  List<String> bodyParas = const [],
}) {
  final b = BytesBuilder();
  _str(b, docTitle);
  b.addByte(more);
  _u32(b, candidates.length);
  for (final c in candidates) {
    _u32(b, c[0] as int);
    final score = ByteData(8)..setFloat64(0, c[1] as double, Endian.little);
    b.add(score.buffer.asUint8List());
    _str(b, c[2] as String);
    _str(b, c[3] as String);
    _str(b, c[4] as String);
    _str(b, c[5] as String);
    final paras = c[6] as List;
    _u32(b, paras.length);
    for (final p in paras) {
      _str(b, p as String);
    }
  }
  _u32(b, bodyRaw);
  _str(b, bodyH1);
  _u32(b, bodyParas.length);
  for (final p in bodyParas) {
    _str(b, p);
  }
  return b.toBytes();
}

TocPagePlan _plan(List<TocPlanAnchor> anchors) =>
    TocPagePlan(anchors: anchors, bodyId: 900, htmlId: 901);

TocPlanAnchor _a(
  int id,
  String href,
  String text, {
  List<int> ancestors = const [10, 5],
  bool inSelector = false,
}) => TocPlanAnchor(
  id: id,
  href: href,
  text: text,
  inSelector: inSelector,
  ancestors: ancestors,
);

void main() {
  tearDown(() {
    ArticleNative.debugPlanOverride = null;
    TocPageNative.debugPlanOverride = null;
    debugTocClassifyExtOverride = null;
  });

  group('批 113 文章计划二进制解析', () {
    test('正常解析 docTitle/more/候选段落/body 兜底', () {
      final data = _articleBin(
        docTitle: '测试文章',
        more: 1,
        candidates: [
          [500, 123.5, 'div', 'content', 'read-content', '小标题', ['第一段', '第二段']],
          [80, 1.25, 'article', '', '', '', []],
        ],
        bodyRaw: 12,
        bodyH1: '正文',
        bodyParas: ['body 段一', 'body 段二'],
      );
      final r = ArticleNative.debugParsePlanBinary(data);
      expect(r, isNotNull);
      expect(r!.docTitle, '测试文章');
      expect(r.more, isTrue);
      expect(r.candidates.length, 2);
      expect(r.candidates[0].raw, 500);
      expect(r.candidates[0].score, 123.5);
      expect(r.candidates[0].tag, 'div');
      expect(r.candidates[0].id, 'content');
      expect(r.candidates[0].className, 'read-content');
      expect(r.candidates[0].h1, '小标题');
      expect(r.candidates[0].paragraphs, ['第一段', '第二段']);
      expect(r.candidates[1].paragraphs, isEmpty);
      expect(r.bodyRaw, 12);
      expect(r.bodyH1, '正文');
      expect(r.bodyParagraphs, ['body 段一', 'body 段二']);
    });

    test('空候选与零长度字符串', () {
      final r = ArticleNative.debugParsePlanBinary(_articleBin());
      expect(r, isNotNull);
      expect(r!.docTitle, '标题');
      expect(r.more, isFalse);
      expect(r.candidates, isEmpty);
      expect(r.bodyParagraphs, isEmpty);
    });

    test('异常输入一律返回 null', () {
      final good = _articleBin(
        candidates: [
          [10, 2.5, 'div', 'c', 'cls', 'h', ['p']],
        ],
        bodyParas: ['b'],
      );
      expect(ArticleNative.debugParsePlanBinary(const []), isNull);
      expect(ArticleNative.debugParsePlanBinary(const [1, 2, 3]), isNull);
      for (var cut = 1; cut < good.length; cut++) {
        // 任意截断都必须安全返回 null（不抛异常）。
        expect(ArticleNative.debugParsePlanBinary(good.sublist(0, cut)), isNull);
      }
      // more 非法。
      expect(
        ArticleNative.debugParsePlanBinary(_articleBin(more: 2)),
        isNull,
      );
      // raw 超上限。
      expect(
        ArticleNative.debugParsePlanBinary(
          _articleBin(
            candidates: [
              [100001, 1.0, 'div', '', '', '', []],
            ],
          ),
        ),
        isNull,
      );
      // score 非有限。
      expect(
        ArticleNative.debugParsePlanBinary(
          _articleBin(
            candidates: [
              [1, double.nan, 'div', '', '', '', []],
            ],
          ),
        ),
        isNull,
      );
      // 尾随字节。
      final trailing = Uint8List.fromList([...good, 0]);
      expect(ArticleNative.debugParsePlanBinary(trailing), isNull);
      // 非法 UTF-8。
      final badUtf8 = BytesBuilder()
        ..addByte(1)
        ..addByte(0xFF)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0)
        ..addByte(0);
      expect(ArticleNative.debugParsePlanBinary(badUtf8.toBytes()), isNull);
    });

    test('bodyRaw 超上限 / 段落数越界返回 null', () {
      expect(
        ArticleNative.debugParsePlanBinary(_articleBin(bodyRaw: 100001)),
        isNull,
      );
      // 手工把 body_para_count 改成 1000 但只保留原字节。
      final b = BytesBuilder();
      _str(b, '');
      b.addByte(0);
      _u32(b, 0);
      _u32(b, 0);
      _str(b, '');
      _u32(b, 1000);
      expect(ArticleNative.debugParsePlanBinary(b.toBytes()), isNull);
    });
  });

  group('批 113 原生目录后续装配', () {
    String chapters(int n, {String prefix = '/book/1/'}) =>
        List.generate(
          n,
          (i) => '<li><a href="$prefix${i + 1}.html">第${i + 1}章 标题${i + 1}</a></li>',
        ).join();

    test('标题空白折叠/水印/80 字截断与 href 安全路径语义保持', () {
      final anchors = [
        _a(1, ' /book/1/1.html ', '  第1章　　第一\u00A0章  测试_笔趣阁  '),
        _a(2, '/book/1/2.html', '第2章 正常标题'),
        _a(3, '/book/1/3.html', '第3章 ${'长' * 100}'),
        _a(4, '/book/1/%E4%B8%AD.html', '第4章 百分号路径'),
        _a(5, '/book/1/../2.html', '第5章 点点路径'),
        _a(6, '//other.com/x.html', '第6章 协议相对'),
        _a(7, '/book/1/7.html#frag', '第7章 片段'),
      ];
      TocPageNative.debugPlanOverride = (_, _) => _plan(anchors);
      final r = readTocFull(
        '<html><head><title>t</title></head><body></body></html>',
        baseUrl: 'http://x.com/book/1/',
      );
      // 4 条强特征有效：1/2/3/4；5 解析为 http://x.com/book/2.html 仍同站且标题是第5章，
      // 6 跨站被丢，7 带 # 走 Uri.resolve 保留 fragment 仍是同站。
      final titles = r.entries.map((e) => e.title).toList();
      expect(titles[0], '第1章 第一 章 测试');
      expect(titles[1], '第2章 正常标题');
      expect(titles[2].length, 80);
      for (final e in r.entries) {
        expect(e.url.startsWith('http://x.com/'), isTrue);
        expect(e.url.contains('other.com'), isFalse);
      }
      expect(r.entries.any((e) => e.title == '第5章 点点路径'), isTrue);
      expect(r.entries.any((e) => e.title == '第7章 片段'), isTrue);
    });

    test('原生聚类保留预览块剔除 + 容器展开补回收录内非强特征章', () {
      // 预览块 id=10 两条（同一 URL 也在完整目录 id=20）；完整目录 30 章，
      // 其中混入「上架感言」「下一页」导航。
      final anchors = <TocPlanAnchor>[];
      for (var i = 1; i <= 2; i++) {
        anchors.add(
          _a(i, '/book/1/$i.html', '第$i章 预览$i', ancestors: const [10, 5]),
        );
      }
      for (var i = 1; i <= 30; i++) {
        anchors.add(
          _a(
            100 + i,
            '/book/1/$i.html',
            '第$i章 正文$i',
            ancestors: const [20, 6],
          ),
        );
      }
      anchors.add(
        _a(200, '/book/1/31.html', '上架感言', ancestors: const [20, 6]),
      );
      anchors.add(
        _a(201, '/book/1/32.html', '下一页', ancestors: const [20, 6]),
      );
      TocPageNative.debugPlanOverride = (_, _) => _plan(anchors);
      final r = readTocFull(
        '<html><head><title>t</title></head><body></body></html>',
        baseUrl: 'http://x.com/book/1/',
      );
      expect(r.groups, 2);
      expect(r.skipped, 1);
      expect(r.entries.length, 31);
      expect(r.entries.first.title, '第1章 正文1');
      expect(r.entries.last.title, '上架感言');
      expect(r.entries.any((e) => e.title == '下一页'), isFalse);
      expect(
        r.entries.map((e) => e.index).toList(),
        List.generate(31, (i) => i),
      );
    });

    test('原生路径倒序目录翻正后重排 index', () {
      final anchors = <TocPlanAnchor>[];
      for (var i = 30; i >= 1; i--) {
        anchors.add(
          _a(
            100 + i,
            '/book/1/$i.html',
            '第$i章 标题',
            ancestors: const [10, 5],
          ),
        );
      }
      // 使用原生 ext 倒序序号（模拟 han_toc_classify_ext）。
      debugTocClassifyExtOverride = (titles) => [
        for (var i = 0; i < titles.length; i++)
          (descOrdinal: 30 - i, chapterLike: true, navWord: false),
      ];
      TocPageNative.debugPlanOverride = (_, _) => _plan(anchors);
      final r = readTocFull(
        '<html><head><title>t</title></head><body></body></html>',
        baseUrl: 'http://x.com/book/1/',
      );
      expect(r.reversed, isTrue);
      expect(r.entries.first.title, '第1章 标题');
      expect(r.entries.last.title, '第30章 标题');
      expect(r.entries.first.index, 0);
      expect(r.entries.last.index, 29);
    });

    test('非原生环境原有 DOM 路径行为不回归', () {
      final html =
          '<html><head><title>t</title></head><body><div id="list">'
          '${chapters(35)}'
          '</div></body></html>';
      final r = readTocFull(html, baseUrl: 'http://x.com/book/1/');
      expect(r.entries.length, 35);
      expect(r.entries.first.title, '第1章 标题1');
      expect(r.entries.first.index, 0);
    });
  });
}