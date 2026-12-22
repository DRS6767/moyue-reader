// 批 117：Go 站点补充解析（aaa 搜索 / 17K 详情与目录 / 文库8 正文 /
// 刺猬猫正文 / 布谷正文分页）原生化：二进制解码、override 注入、DOM 回落与 bug 修复。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_extra_native.dart';
import 'package:moyue_reader/data/go_site_adapters.dart';
import 'package:moyue_reader/data/models.dart';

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
    GoExtraNative.debugAaatxtOverride = null;
    GoExtraNative.debugN17kDetailOverride = null;
    GoExtraNative.debugN17kTocOverride = null;
    GoExtraNative.debugWenku8Override = null;
    GoExtraNative.debugCiweimaoOverride = null;
    GoExtraNative.debugBuguxsOverride = null;
  });

  group('aaa 搜索原生化与回落', () {
    test('override 映射 + 回落修空书名占位', () {
      final src = BookSource(name: 'aaa', url: 'https://www.aaatxt.com');
      GoExtraNative.debugAaatxtOverride = (html) {
        expect(html, 'RAW_AAA');
        return const [
          (id: '42', name: '原生书', author: '甲', intro: '简介', cover: '/c.jpg'),
        ];
      };
      final out = aaatxtParseSearch(src, 'RAW_AAA');
      expect(out.single.name, '原生书');
      expect(out.single.author, '甲');
      expect(out.single.intro, '简介');
      expect(out.single.bookUrl, endsWith('/shu/42.html'));
      expect(out.single.coverUrl, contains('/c.jpg'));

      GoExtraNative.debugAaatxtOverride = (_) => null;
      final html =
          '$_wrapHead<div class="list sort">'
          '<table><tr><td class="cover"><img src="//cdn/c.jpg"></td>'
          '<td class="name"><a><img src="x.png"></a>'
          '<a href="/shu/9.html"> 真书名 &nbsp; </a></td>'
          '<td class="size">上传： 作者甲</td>'
          '<td class="intro">更新：昨天\n第二行</td></tr></table>'
          '<table><tr><td class="name"><a href="/shu/9.html">重复</a></td>'
          '</tr></table></div>$_wrapTail';
      final fb = aaatxtParseSearch(src, html);
      expect(fb.length, 1);
      expect(fb.single.name, '真书名');
      expect(fb.single.author, '作者甲');
      // 更新文案在非末行：无 dotAll 的 `.*$` 不匹配，保留原文。
      expect(fb.single.intro, '更新：昨天\n第二行');
      expect(fb.single.coverUrl, 'https://cdn/c.jpg');
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..u32(1)
        ..str('7')
        ..str('书 & 😀')
        ..str('甲')
        ..str('简介')
        ..str('/c.jpg');
      final got = GoExtraNative.debugParseAaatxtBytes(b.bytes())!;
      expect(got.single.id, '7');
      expect(got.single.name, '书 & 😀');
      expect(got.single.cover, '/c.jpg');

      expect(
        GoExtraNative.debugParseAaatxtBytes(Uint8List.fromList([0, 0, 0, 0])),
        isEmpty,
      );
      expect(
        GoExtraNative.debugParseAaatxtBytes(Uint8List.fromList([2, 0, 0, 0])),
        isNull,
      );
      final trunc = _Bin()
        ..u32(1)
        ..u32(99);
      expect(GoExtraNative.debugParseAaatxtBytes(trunc.bytes()), isNull);
      final tail = _Bin()
        ..u32(0)
        ..u8(1);
      expect(GoExtraNative.debugParseAaatxtBytes(tail.bytes()), isNull);
      final badUtf = _Bin()
        ..u32(1)
        ..u32(1)
        ..raw([0xff])
        ..str('')
        ..str('')
        ..str('')
        ..str('');
      expect(GoExtraNative.debugParseAaatxtBytes(badUtf.bytes()), isNull);
    });
  });

  group('17K 详情与目录原生化与回落', () {
    Book oldBook() => const Book(
      name: '旧名',
      author: '旧作者',
      intro: '旧简介',
      coverUrl: '旧封面',
      bookUrl: 'https://www.17k.com/book/123.html',
      sourceUrl: 'https://www.17k.com',
      sourceName: '17K',
    );

    test('详情 override 映射与空值回落旧字段', () {
      final src = BookSource(name: '17K', url: 'https://www.17k.com');
      GoExtraNative.debugN17kDetailOverride = (html) {
        expect(html, 'RAW_DETAIL');
        return (name: '原生书名', intro: '', cover: '新封面');
      };
      final out = n17kParseDetail(src, oldBook(), 'RAW_DETAIL');
      expect(out.name, '原生书名');
      expect(out.intro, '旧简介');
      expect(out.coverUrl, '新封面');

      GoExtraNative.debugN17kDetailOverride = (_) => null;
      final html =
          '$_wrapHead<div class="Info Sign"><h1><a> </a>'
          '<a href="/book/1.html"> 真正书名 </a></h1>'
          '<p class="intro">简介<br>第二行</p></div>'
          '<span id="bookCover" src=" c.jpg "></span>$_wrapTail';
      final fb = n17kParseDetail(src, oldBook(), html);
      expect(fb.name, '真正书名');
      expect(fb.intro, '简介第二行');
      expect(fb.coverUrl, 'c.jpg');
    });

    test('目录 override 映射与回落修锁章吞 id', () {
      GoExtraNative.debugN17kTocOverride = (html) {
        expect(html, 'RAW_TOC');
        return const [
          (href: '/chapter/1/2.html', name: '一', volume: '卷一'),
          (href: '/chapter/1/2.html', name: '重复', volume: '卷一'),
          (href: 'https://www.17k.com/chapter/1/3.html?x=1', name: '二', volume: ''),
          (href: '/bad/4.html', name: '坏', volume: ''),
        ];
      };
      final out = n17kParseTocHtml('RAW_TOC');
      expect(out.map((e) => e.name).toList(), ['一', '二']);
      expect(out[0].url, 'https://www.17k.com/chapter/1/2.html');
      expect(out[0].volume, '卷一');
      expect(out[1].volume, '正文');

      GoExtraNative.debugN17kTocOverride = (_) => null;
      final html =
          '$_wrapHead<dl class="Volume"><dt><span class="tit"> 卷 一 </span></dt>'
          '<dd><a href="/chapter/1/2.html"><span class="vip">锁</span>锁章</a>'
          '<a href="/chapter/1/2.html">解锁真名</a>'
          '<a href="/chapter/1/3.html">第三章</a></dd>'
          '<dd><a href="/chapter/1/2.html">重复</a></dd></dl>$_wrapTail';
      final fb = n17kParseTocHtml(html);
      expect(fb.map((e) => e.name).toList(), ['解锁真名', '第三章']);
      expect(fb[0].url, 'https://www.17k.com/chapter/1/2.html');
      expect(fb[0].volume, '卷 一');
    });

    test('二进制解码正常/异常载荷', () {
      final d = _Bin()
        ..str('书名')
        ..str('简介')
        ..str('c.jpg');
      final gd = GoExtraNative.debugParseN17kDetailBytes(d.bytes())!;
      expect(gd.name, '书名');
      expect(gd.cover, 'c.jpg');
      expect(
        GoExtraNative.debugParseN17kDetailBytes(Uint8List.fromList([0, 0, 0, 0])),
        isNull,
      );
      final dTail = _Bin()
        ..str('')
        ..str('')
        ..str('')
        ..u8(1);
      expect(GoExtraNative.debugParseN17kDetailBytes(dTail.bytes()), isNull);

      final t = _Bin()
        ..u32(1)
        ..str('/chapter/1/2.html')
        ..str('章')
        ..str('');
      final gt = GoExtraNative.debugParseN17kTocBytes(t.bytes())!;
      expect(gt.single.href, '/chapter/1/2.html');
      expect(
        GoExtraNative.debugParseN17kTocBytes(Uint8List.fromList([0, 0, 0, 0])),
        isEmpty,
      );
      expect(
        GoExtraNative.debugParseN17kTocBytes(Uint8List.fromList([9, 0, 0, 0])),
        isNull,
      );
      final tTrunc = _Bin()
        ..u32(1)
        ..str('a');
      expect(GoExtraNative.debugParseN17kTocBytes(tTrunc.bytes()), isNull);
    });
  });

  group('文库8 正文原生化与回落', () {
    test('override 图片绝对化 + 回落跳过 contentdp/script', () {
      GoExtraNative.debugWenku8Override = (html) {
        expect(html, 'RAW_W8');
        return const [
          Wenku8NativeItem(isImage: false, text: '文字'),
          Wenku8NativeItem(isImage: true, text: 'd.jpg'),
        ];
      };
      final out = wenku8ParseContentHtml('RAW_W8', baseUrl: 'https://x.test/book/1.html');
      expect(out, ['文字', '[图片] https://x.test/book/d.jpg']);

      GoExtraNative.debugWenku8Override = (_) => null;
      const html =
          '$_wrapHead<div id="content">前置文字<div id="contentdp">来源</div>'
          '<p>段落一<br>段落二</p><img data-src="d.jpg" src="s.jpg">'
          '<img data-src=" " src=" s2.jpg "><script>x()</script></div>$_wrapTail';
      final fb = wenku8ParseContentHtml(html, baseUrl: 'https://x.test/book/1.html');
      expect(fb, [
        '前置文字',
        '段落一\n段落二',
        '[图片] https://x.test/book/d.jpg',
        '[图片] https://x.test/book/s2.jpg',
      ]);
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..u32(2)
        ..u8(0)
        ..str('文字')
        ..u8(1)
        ..str('i.jpg');
      final got = GoExtraNative.debugParseWenku8Bytes(b.bytes())!;
      expect(got.length, 2);
      expect(got[0].isImage, isFalse);
      expect(got[1].isImage, isTrue);
      final badFlag = _Bin()
        ..u32(1)
        ..u8(2)
        ..str('x');
      expect(GoExtraNative.debugParseWenku8Bytes(badFlag.bytes()), isNull);
      expect(
        GoExtraNative.debugParseWenku8Bytes(Uint8List.fromList([9, 0, 0, 0])),
        isNull,
      );
      final tail = _Bin()
        ..u32(0)
        ..u8(0);
      expect(GoExtraNative.debugParseWenku8Bytes(tail.bytes()), isNull);
    });
  });

  group('刺猬猫正文原生化与回落', () {
    test('override + 回落删 span 与无 p 时按 body 拆行', () {
      GoExtraNative.debugCiweimaoOverride = (html) {
        expect(html, 'RAW_CWM');
        return const ['原生段'];
      };
      expect(ciweimaoParseContentHtml('RAW_CWM'), ['原生段']);

      GoExtraNative.debugCiweimaoOverride = (_) => null;
      expect(
        ciweimaoParseContentHtml(
          '<p>正文 <span>水印</span> 段</p><p><span>全删</span></p>',
        ),
        ['正文 段'],
      );
      expect(
        ciweimaoParseContentHtml('<div>第一行<br>第二行 <span>藏起来</span></div>'),
        ['第一行', '第二行'],
      );
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..u32(2)
        ..str('一')
        ..str('二');
      expect(GoExtraNative.debugParseCiweimaoBytes(b.bytes()), ['一', '二']);
      expect(GoExtraNative.debugParseCiweimaoBytes(Uint8List.fromList([])), isNull);
      expect(
        GoExtraNative.debugParseCiweimaoBytes(Uint8List.fromList([9, 0, 0, 0])),
        isNull,
      );
      final tail = _Bin()
        ..u32(0)
        ..u8(1);
      expect(GoExtraNative.debugParseCiweimaoBytes(tail.bytes()), isNull);
    });
  });

  group('布谷正文单页原生化与回落', () {
    test('override + 回落过滤广告与提取 next_raw', () {
      GoExtraNative.debugBuguxsOverride = (html) {
        expect(html, 'RAW_BG');
        return const BuguxsNativePage(
          hasBox: true,
          lines: ['原生行'],
          nextRaw: '/book/1/2_4.html',
        );
      };
      final p = buguxsParsePageHtml('RAW_BG');
      expect(p.hasBox, isTrue);
      expect(p.lines, ['原生行']);
      expect(p.nextRaw, '/book/1/2_4.html');

      GoExtraNative.debugBuguxsOverride = (_) => null;
      const html =
          '$_wrapHead<div id="chaptercontent">裸文本<p>段落<br>换行</p>'
          '<div id="morecontent">更多内容加载中</div><span>不取</span>'
          '<p>布谷小说网第一时间更新</p></div>'
          "<a id=\"next_url\" onclick=\"location.href='/book/1/2_4.html?x=1'\">下一页</a>"
          '$_wrapTail';
      final fb = buguxsParsePageHtml(html);
      expect(fb.hasBox, isTrue);
      expect(fb.lines, ['裸文本', '段落\n换行']);
      expect(fb.nextRaw, '/book/1/2_4.html?x=1');

      final none = buguxsParsePageHtml('$_wrapHead<div>无框</div>$_wrapTail');
      expect(none.hasBox, isFalse);
      expect(none.lines, isEmpty);
      expect(none.nextRaw, isNull);
    });

    test('二进制解码正常/异常载荷', () {
      final b = _Bin()
        ..u8(1)
        ..u32(1)
        ..str('行')
        ..u8(1)
        ..str('/n');
      final got = GoExtraNative.debugParseBuguxsBytes(b.bytes())!;
      expect(got.hasBox, isTrue);
      expect(got.lines, ['行']);
      expect(got.nextRaw, '/n');
      final none = _Bin()
        ..u8(0)
        ..u32(0)
        ..u8(0);
      final g0 = GoExtraNative.debugParseBuguxsBytes(none.bytes())!;
      expect(g0.hasBox, isFalse);
      expect(g0.nextRaw, isNull);

      // hasBox=0 却带正文行 → 畸形
      final badNone = _Bin()
        ..u8(0)
        ..u32(1)
        ..str('x')
        ..u8(0);
      expect(GoExtraNative.debugParseBuguxsBytes(badNone.bytes()), isNull);
      // next flag 非法
      final badNext = _Bin()
        ..u8(1)
        ..u32(0)
        ..u8(2);
      expect(GoExtraNative.debugParseBuguxsBytes(badNext.bytes()), isNull);
      final tail = _Bin()
        ..u8(1)
        ..u32(0)
        ..u8(0)
        ..u8(9);
      expect(GoExtraNative.debugParseBuguxsBytes(tail.bytes()), isNull);
    });
  });

  group('SF 搜索回落 bug 修复', () {
    test('空文本图标链接不占 id，后面同 id 书名正常出卡', () {
      final src = BookSource(name: 'SF', url: 'https://www.sfacg.com');
      const html =
          '$_wrapHead<ul style="width: 100%">'
          '<a href="https://book.sfacg.com/Novel/123/"><img src="icon"></a>'
          '<li class="Conjunction">'
          '<a href="https://book.sfacg.com/Novel/123/"> 真书名 </a>'
          '<img src="c.jpg"></li>'
          '<li>综合信息：作者 / 分类</li><li>简介文字</li></ul>'
          '<ul style="width:100%"><li><a href="/Novel/123/">重复</a></li></ul>'
          '$_wrapTail';
      final out = sfParseSearch(src, html);
      expect(out.length, 1);
      expect(out.single.name, '真书名');
      expect(out.single.author, '作者');
      expect(out.single.intro, '简介文字');
      expect(out.single.bookUrl, 'https://book.sfacg.com/Novel/123/');
      expect(out.single.coverUrl, 'https://book.sfacg.com/c.jpg');
    });
  });
}