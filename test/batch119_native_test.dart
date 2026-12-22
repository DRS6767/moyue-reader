// 批 119：n8novel 正文两页 / SF 网页兜底目录与正文 / cleanBodyLines 全链路
// 原生化：二进制解码、override 注入、DOM 回落与直接子节点 <img> 丢图 bug 修复。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/article_tidy_native.dart';
import 'package:moyue_reader/core/clean_rule.dart';
import 'package:moyue_reader/data/go_extra_native.dart';
import 'package:moyue_reader/data/go_site_adapters.dart';

class _Bin {
  final BytesBuilder _b = BytesBuilder();

  void u8(int v) => _b.addByte(v & 0xff);

  void u32(int v) => _b.add([
    v & 0xff,
    (v >> 8) & 0xff,
    (v >> 16) & 0xff,
    (v >> 24) & 0xff,
  ]);

  void str(String s) {
    final u = utf8.encode(s);
    u32(u.length);
    _b.add(u);
  }

  void raw(List<int> v) => _b.add(v);

  Uint8List bytes() => _b.toBytes();
}

const String _wrapHead =
    '<!DOCTYPE html><html><head><title>t</title></head><body>';
const String _wrapTail = '</body></html>';

void main() {
  tearDown(() {
    GoExtraNative.debugN8PlanOverride = null;
    GoExtraNative.debugN8ContentOverride = null;
    GoExtraNative.debugSfacgWebTocOverride = null;
    GoExtraNative.debugSfacgWebPageOverride = null;
    ArticleTidyNative.debugCleanBodyLinesOverride = null;
  });

  group('n8novel 计划与正文原生化', () {
    test('goAbs 绝对路径不再拼出 ?# 且丢掉 base 的 query/fragment', () {
      expect(
        goAbs('https://www.8novel.com', '/img/a.jpg'),
        'https://www.8novel.com/img/a.jpg',
      );
      expect(
        goAbs('https://x.com/book/1?y=2#z', '/img/a.jpg'),
        'https://x.com/img/a.jpg',
      );
      expect(
        goAbs('https://x.com/book/1?y=2', 'img/a.jpg'),
        'https://x.com/book/img/a.jpg',
      );
    });

    test('计划 override 与正则回落', () {
      GoExtraNative.debugN8PlanOverride = (html) {
        expect(html, 'RAW_PLAN');
        return (seed: '0123456789', txtDir: '5');
      };
      final np = n8NovelParsePlan('RAW_PLAN');
      expect(np.seed, '0123456789');
      expect(np.txtDir, '5');

      GoExtraNative.debugN8PlanOverride = (_) => null;
      const html =
          '<script>var a = "1,2,old" .split(\',\');'
          'var b = \'9,8, last \' .split( "," );</script>'
          '<img src="/a%2fx%b%2f7%c.png">';
      final fb = n8NovelParsePlan(html);
      expect(fb.seed, 'last');
      expect(fb.txtDir, '7');
      expect(n8NovelParsePlan('no seed here').seed, '');
      expect(n8NovelParsePlan('no dir').txtDir, '0');
    });

    test('正文 override 映射与直接子节点 img 修复 + DOM 回落', () {
      GoExtraNative.debugN8ContentOverride = (html) {
        expect(html, 'RAW_N8_CONTENT');
        return const [
          N8ContentNativeItem(isImage: false, text: '第一段'),
          N8ContentNativeItem(isImage: true, text: ' /img/a.jpg '),
          N8ContentNativeItem(isImage: true, text: '//cdn/b.jpg'),
          N8ContentNativeItem(isImage: false, text: '  '),
        ];
      };
      final out = n8NovelParseContentHtml('RAW_N8_CONTENT');
      expect(out, [
        '第一段',
        '[图片] https://www.8novel.com/img/a.jpg',
        '[图片] https://cdn/b.jpg',
      ]);

      GoExtraNative.debugN8ContentOverride = (_) => null;
      const body =
          '裸文本 &nbsp;\n'
          '<br>'
          '<p>段落一<br>段落二</p>'
          '<div class="content-pics"><img src=" /img/a.jpg ">'
          '<img data-src="//cdn/b.jpg"></div>'
          '<img data-src="/img/direct.jpg">'
          '<div>前<span>中</span>后</div>';
      final fb = n8NovelParseContentHtml(body);
      expect(fb, [
        '裸文本',
        '段落一',
        '段落二',
        '[图片] https://www.8novel.com/img/a.jpg',
        '[图片] https://cdn/b.jpg',
        '[图片] https://www.8novel.com/img/direct.jpg',
        '前中后',
      ]);
    });

    test('二进制解码正常/异常载荷', () {
      final p = _Bin()
        ..str('abcdef')
        ..str('3');
      final gp = GoExtraNative.debugParseN8PlanBytes(p.bytes())!;
      expect(gp.seed, 'abcdef');
      expect(gp.txtDir, '3');
      expect(
        GoExtraNative.debugParseN8PlanBytes(Uint8List.fromList([0, 0, 0, 0])),
        isNull,
      );
      final pTail = _Bin()
        ..str('a')
        ..str('b')
        ..u8(1);
      expect(GoExtraNative.debugParseN8PlanBytes(pTail.bytes()), isNull);

      final c = _Bin()
        ..u32(2)
        ..u8(0)
        ..str('文字')
        ..u8(1)
        ..str('i.jpg');
      final gc = GoExtraNative.debugParseN8ContentBytes(c.bytes())!;
      expect(gc.length, 2);
      expect(gc[0].isImage, isFalse);
      expect(gc[0].text, '文字');
      expect(gc[1].isImage, isTrue);
      expect(gc[1].text, 'i.jpg');
      expect(
        GoExtraNative.debugParseN8ContentBytes(
          Uint8List.fromList([0, 0, 0, 0]),
        ),
        isEmpty,
      );
      final badFlag = _Bin()
        ..u32(1)
        ..u8(2)
        ..str('x');
      expect(GoExtraNative.debugParseN8ContentBytes(badFlag.bytes()), isNull);
      final trunc = _Bin()
        ..u32(1)
        ..u8(0)
        ..u32(9);
      expect(GoExtraNative.debugParseN8ContentBytes(trunc.bytes()), isNull);
      final tail = _Bin()
        ..u32(0)
        ..u8(0);
      expect(GoExtraNative.debugParseN8ContentBytes(tail.bytes()), isNull);
      final badUtf = _Bin()
        ..u32(1)
        ..u8(0)
        ..u32(1)
        ..raw([0xff]);
      expect(GoExtraNative.debugParseN8ContentBytes(badUtf.bytes()), isNull);
    });
  });

  group('SF 网页兜底目录原生化', () {
    test('override 映射与 DOM 回落', () {
      GoExtraNative.debugSfacgWebTocOverride = (html) {
        expect(html, 'RAW_SF_TOC');
        return const [
          (cid: '123', name: '第1话 开端', volume: '第一卷'),
          (cid: '456', name: '第2话 续', volume: '第二卷'),
        ];
      };
      final out = sfParseWebToc('RAW_SF_TOC');
      expect(out.map((e) => e.name).toList(), ['第1话 开端', '第2话 续']);
      expect(out.map((e) => e.url).toList(), [
        'https://m.sfacg.com/c/123/',
        'https://m.sfacg.com/c/456/',
      ]);
      expect(out.map((e) => e.volume).toList(), ['第一卷', '第二卷']);

      GoExtraNative.debugSfacgWebTocOverride = (_) => null;
      const html =
          '$_wrapHead'
          '<div class="mulu"><h3>第一卷</h3></div>'
          '<ul class="mulu_list">'
          '<li><a href=" /c/123/ "> 第1话 开端 </a></li>'
          '<li><a href="javascript:void(0)">无效</a></li>'
          '<li><a href="/c/456_2/">第2话 续</a></li>'
          '<li><a href="/c/123/">重复跳过</a></li>'
          '<li><a href="sfapp://chap/789">第3话 终章</a></li>'
          '<li><a href=" 55 ">第4话</a></li>'
          '<li><a>没有 href</a></li>'
          '<li><a href="/c/000/">   </a></li>'
          '</ul>'
          '<div class="mulu"><h3>第二卷</h3></div>'
          '<ul class="mulu_list">'
          '<li><a href="/c/999/">第5话</a></li>'
          '</ul>'
          '<div><a href="/c/888/">不在 mulu_list 祖先下</a></div>'
          '$_wrapTail';
      final fb = sfParseWebToc(html);
      expect(fb.map((e) => e.url).toList(), [
        'https://m.sfacg.com/c/123/',
        'https://m.sfacg.com/c/456/',
        'https://m.sfacg.com/c/789/',
        'https://m.sfacg.com/c/55/',
        'https://m.sfacg.com/c/999/',
      ]);
      expect(fb.map((e) => e.name).toList(), [
        '第1话 开端',
        '第2话 续',
        '第3话 终章',
        '第4话',
        '第5话',
      ]);
      expect(fb.map((e) => e.volume).toList(), [
        '第一卷',
        '第一卷',
        '第一卷',
        '第一卷',
        '第二卷',
      ]);
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..u32(1)
        ..str('123')
        ..str('章')
        ..str('卷一');
      final g = GoExtraNative.debugParseSfacgWebTocBytes(b.bytes())!;
      expect(g.single.cid, '123');
      expect(g.single.name, '章');
      expect(g.single.volume, '卷一');
      expect(
        GoExtraNative.debugParseSfacgWebTocBytes(
          Uint8List.fromList([0, 0, 0, 0]),
        ),
        isEmpty,
      );
      expect(
        GoExtraNative.debugParseSfacgWebTocBytes(
          Uint8List.fromList([1, 0, 0, 0]),
        ),
        isNull,
      );
      final trunc = _Bin()
        ..u32(1)
        ..str('1');
      expect(GoExtraNative.debugParseSfacgWebTocBytes(trunc.bytes()), isNull);
      final tail = _Bin()
        ..u32(0)
        ..u8(1);
      expect(GoExtraNative.debugParseSfacgWebTocBytes(tail.bytes()), isNull);
      final badUtf = _Bin()
        ..u32(1)
        ..u32(1)
        ..raw([0xff])
        ..str('')
        ..str('');
      expect(GoExtraNative.debugParseSfacgWebTocBytes(badUtf.bytes()), isNull);
    });
  });

  group('SF 网页兜底正文原生化', () {
    test('override 与 DOM 回落（title / 分段 / 坏节点 / 锁章行）', () {
      GoExtraNative.debugSfacgWebPageOverride = (html) {
        expect(html, 'RAW_SF_PAGE');
        return const SfacgWebPageNative(
          pageTitle: '标题',
          hasBox: true,
          lines: ['原生段'],
        );
      };
      final p = sfParseWebPage('RAW_SF_PAGE');
      expect(p.pageTitle, '标题');
      expect(p.hasBox, isTrue);
      expect(p.lines, ['原生段']);

      GoExtraNative.debugSfacgWebPageOverride = (_) => null;
      const html =
          '$_wrapHead'
          '<div class="yuedu Content_Frame">'
          '<div style="text-indent: 2em;">第一段<p>第二段</p><p>第三段</p></div>'
          '<div class="yuedu_menu"><a href="/c/1">上一章</a>'
          '<a href="/i/2/">目录</a><a href="/c/3">下一章</a></div>'
          '<div class="Tips" id="Loading">加载中</div>'
          '<p>本章为VIP章节，请先购买</p>'
          '<p>真正的<br>正文</p>'
          '</div>'
          '<div class="yuedu Content_Frame">第二容器不取</div>'
          '$_wrapTail';
      final fb = sfParseWebPage(html);
      expect(fb.pageTitle, 't');
      expect(fb.hasBox, isTrue);
      expect(fb.lines, ['第一段', '第二段', '第三段', '真正的', '正文']);

      final noBox = sfParseWebPage(
        '<html><head><title> 出错啦 </title></head>'
        '<body><div>无正文</div></body></html>',
      );
      expect(noBox.pageTitle, '出错啦');
      expect(noBox.hasBox, isFalse);
      expect(noBox.lines, isEmpty);
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..str('标题')
        ..u8(1)
        ..u32(2)
        ..str('一')
        ..str('二');
      final g = GoExtraNative.debugParseSfacgWebPageBytes(b.bytes())!;
      expect(g.pageTitle, '标题');
      expect(g.hasBox, isTrue);
      expect(g.lines, ['一', '二']);

      final none = _Bin()
        ..str('出错啦')
        ..u8(0)
        ..u32(0);
      final gn = GoExtraNative.debugParseSfacgWebPageBytes(none.bytes())!;
      expect(gn.hasBox, isFalse);
      expect(gn.pageTitle, '出错啦');

      final badFlag = _Bin()
        ..str('')
        ..u8(2)
        ..u32(0);
      expect(
        GoExtraNative.debugParseSfacgWebPageBytes(badFlag.bytes()),
        isNull,
      );
      final badNone = _Bin()
        ..str('')
        ..u8(0)
        ..u32(1)
        ..str('x');
      expect(
        GoExtraNative.debugParseSfacgWebPageBytes(badNone.bytes()),
        isNull,
      );
      expect(
        GoExtraNative.debugParseSfacgWebPageBytes(
          Uint8List.fromList([0, 0, 0, 0]),
        ),
        isNull,
      );
      final tail = _Bin()
        ..str('')
        ..u8(1)
        ..u32(0)
        ..u8(9);
      expect(
        GoExtraNative.debugParseSfacgWebPageBytes(tail.bytes()),
        isNull,
      );
    });
  });

  group('cleanBodyLines 全链路原生化', () {
    test('override、文档标签/用户规则回落与原生不可用回落', () {
      var called = false;
      ArticleTidyNative.debugCleanBodyLinesOverride = (raw) {
        called = true;
        expect(raw, 'RAW_BODY');
        return const ['原生清洗'];
      };
      expect(cleanBodyLines('RAW_BODY'), ['原生清洗']);
      expect(called, isTrue);

      // 含整页结构标签不走原生。
      called = false;
      ArticleTidyNative.debugCleanBodyLinesOverride = (raw) {
        called = true;
        return const ['不应命中'];
      };
      expect(
        cleanBodyLines('<html><body><p>正文段落</p></body></html>'),
        ['正文段落'],
      );
      expect(called, isFalse);

      // 有用户清洗规则时不走原生，规则必须生效。
      final prevRules = userCleanRules;
      addTearDown(() => setUserCleanRules(prevRules));
      setUserCleanRules(const [
        CleanRule(pattern: '水印', replacement: ''),
      ]);
      called = false;
      ArticleTidyNative.debugCleanBodyLinesOverride = (raw) {
        called = true;
        return const ['不应命中'];
      };
      expect(
        cleanBodyLines('<p>正文水印内容</p><p>第二段</p>'),
        ['正文内容', '第二段'],
      );
      expect(called, isFalse);

      // 原生返回 null → 回落 Dart 片段解析 + 块级换行 + 广告过滤。
      setUserCleanRules(const []);
      ArticleTidyNative.debugCleanBodyLinesOverride = (_) => null;
      expect(
        cleanBodyLines(
          '<p>第一段&nbsp;&nbsp;正文</p>'
          '<p>第二段<br class="x">续行</p>'
          '<p>本章完</p>'
          '<p>请记住本站域名</p>',
        ),
        ['第一段 正文', '第二段', '续行'],
      );
    });
  });
}