/// 批 121：番茄正文 markup / 搜索落地页探针原生绑定 + 漫画号 params 提取 bug。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/data/fanqie_crypto.dart';
import 'package:moyue_reader/data/fanqie_markup_native.dart';
import 'package:moyue_reader/data/landing_probe_native.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/manga/sources/manhuahao_comic_source.dart';

Uint8List _u32(int v) {
  final bd = ByteData(4)..setUint32(0, v, Endian.little);
  return bd.buffer.asUint8List();
}

Uint8List _utf(String s) => Uint8List.fromList(utf8.encode(s));

Uint8List _cat(List<List<int>> parts) {
  final b = BytesBuilder();
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

Uint8List _strList(List<String> parts) => _cat([
  _u32(parts.length),
  for (final p in parts) ...[_u32(utf8.encode(p).length), _utf(p)],
]);

Uint8List _landingPayload({
  String h1 = '',
  String title = '',
  int tocLike = 0,
  bool hasToc = false,
  String author = '',
  String cover = '',
}) => _cat([
  _u32(utf8.encode(h1).length),
  _utf(h1),
  _u32(utf8.encode(title).length),
  _utf(title),
  _u32(tocLike),
  [hasToc ? 1 : 0],
  _u32(utf8.encode(author).length),
  _utf(author),
  _u32(utf8.encode(cover).length),
  _utf(cover),
]);

BookSource _src() => BookSource.fromJson({
  'bookSourceName': '测试源',
  'bookSourceUrl': 'https://a.com',
  'bookSourceType': 0,
  'searchUrl': 'https://a.com/search.php?searchkey={{key}}',
});

const String _bookPage = '''
<html><head><title>恶役少爷怎么可能会是圣女？_漢唐歸來_最新章节</title></head>
<body>
<div id="info">
  <h1>恶役少爷怎么可能会是圣女？</h1>
  <p>作&nbsp;&nbsp;者：漢唐歸來</p>
</div>
<div id="fmimg"><img src="/cover/8.jpg"></div>
<div id="list"><dl>
  <dd><a href="/0_8/1.html">序章~撞大运的倒霉蛋</a></dd>
  <dd><a href="/0_8/2.html">1~德行？血脉觉醒？？</a></dd>
  <dd><a href="/0_8/3.html">2~本少爷有洁癖！</a></dd>
</dl></div>
</body></html>
''';

void main() {
  tearDown(() {
    FanqieMarkupNative.debugMarkupOverride = null;
    LandingProbeNative.debugProbeOverride = null;
  });

  group('FanqieMarkupNative', () {
    test('解码 u32 段数 + 长度前缀 UTF-8', () {
      final data = _strList(['第一段', '', '第三段…']);
      expect(FanqieMarkupNative.debugParseStrList(data), ['第一段', '', '第三段…']);
      expect(FanqieMarkupNative.debugParseStrList(_strList([])), isEmpty);
    });

    test('截断 / 超长 / 坏 UTF-8 / 尾字节全部返回 null', () {
      final good = _strList(['abc']);
      expect(
        FanqieMarkupNative.debugParseStrList(
          Uint8List.sublistView(good, 0, good.length - 1),
        ),
        isNull,
      );
      expect(
        FanqieMarkupNative.debugParseStrList(Uint8List.fromList([9, 0, 0, 0])),
        isNull,
      );
      expect(
        FanqieMarkupNative.debugParseStrList(
          _cat([
            _u32(1),
            _u32(1),
            [0xff],
          ]),
        ),
        isNull,
      );
      expect(
        FanqieMarkupNative.debugParseStrList(
          _cat([
            good,
            [0],
          ]),
        ),
        isNull,
      );
      expect(FanqieMarkupNative.debugParseStrList(Uint8List(0)), isNull);
    });

    test('FqBookCrypto.markupToText 优先原生，失败/空回落 Dart', () {
      final markup = '<p>你好&nbsp;世界</p><p>&#x4E2D;文</p>';
      expect(FqBookCrypto.markupToText(markup), ['你好 世界', '中文']);

      FanqieMarkupNative.debugMarkupOverride = (s) => ['原生结果'];
      expect(FqBookCrypto.markupToText(markup), ['原生结果']);

      FanqieMarkupNative.debugMarkupOverride = (s) => null;
      expect(FqBookCrypto.markupToText(markup), ['你好 世界', '中文']);

      FanqieMarkupNative.debugMarkupOverride = (s) => throw StateError('x');
      expect(FqBookCrypto.markupToText(markup), ['你好 世界', '中文']);
    });

    test('Dart 回落：空段丢弃、无 p 段按行切、未知实体保留', () {
      expect(FqBookCrypto.markupToText('<p></p><p> </p><p>有效</p>'), ['有效']);
      expect(FqBookCrypto.markupToText('<div>第一行<br>第二行</div>\n\n\n第三行'), [
        '第一行第二行',
        '第三行',
      ]);
      expect(FqBookCrypto.markupToText('<p>&unknown; &amp</p>'), [
        '&unknown; &amp',
      ]);
    });
  });

  group('LandingProbeNative', () {
    test('解码字段与布尔 flag', () {
      final data = _landingPayload(
        h1: '斗破苍穹',
        title: '斗破苍穹_最新章节',
        tocLike: 220,
        hasToc: true,
        author: '天蚕土豆',
        cover: '/cover/1.jpg',
      );
      final r = LandingProbeNative.debugParse(data)!;
      expect(r.h1, '斗破苍穹');
      expect(r.title, '斗破苍穹_最新章节');
      expect(r.tocLike, 220);
      expect(r.hasTocContainer, isTrue);
      expect(r.author, '天蚕土豆');
      expect(r.cover, '/cover/1.jpg');
    });

    test('坏 flag / 截断 / 尾字节 / 坏 UTF-8 返回 null', () {
      final good = _landingPayload(h1: '书');
      final badFlag = _cat([
        _u32(3),
        _utf('书'),
        _cat([
          _u32(0),
          _u32(0),
          [2],
          _u32(0),
          _u32(0),
        ]),
      ]);
      expect(LandingProbeNative.debugParse(badFlag), isNull);
      expect(
        LandingProbeNative.debugParse(
          Uint8List.sublistView(good, 0, good.length - 1),
        ),
        isNull,
      );
      expect(
        LandingProbeNative.debugParse(
          _cat([
            good,
            [0],
          ]),
        ),
        isNull,
      );
      expect(
        LandingProbeNative.debugParse(
          _cat([
            _u32(1),
            [0xff],
          ]),
        ),
        isNull,
      );
    });

    test('SourceRepo.landingBook 走原生探针与 DOM 回落结果一致', () async {
      final repo = SourceRepo();
      final fallback = await repo.landingBook(
        _src(),
        '恶役少爷',
        'https://a.com/search.php?searchkey=x',
        FetchResult(_bookPage, 'https://a.com/0_8/', 200),
      );
      expect(fallback, isNotNull);
      expect(fallback!.name, '恶役少爷怎么可能会是圣女？');
      expect(fallback.author, '漢唐歸來');
      expect(fallback.coverUrl, 'https://a.com/cover/8.jpg');

      LandingProbeNative.debugProbeOverride = (html) {
        expect(html, contains('恶役少爷'));
        return const LandingProbeResult(
          h1: '恶役少爷怎么可能会是圣女？',
          title: '恶役少爷怎么可能会是圣女？_漢唐歸來_最新章节',
          tocLike: 2,
          hasTocContainer: true,
          author: '漢唐歸來',
          cover: '/cover/8.jpg',
        );
      };
      final native = await repo.landingBook(
        _src(),
        '恶役少爷',
        'https://a.com/search.php?searchkey=x',
        FetchResult(_bookPage, 'https://a.com/0_8/', 200),
      );
      expect(native, isNotNull);
      expect(native!.name, fallback.name);
      expect(native.author, fallback.author);
      expect(native.coverUrl, fallback.coverUrl);
    });

    test('原生探针：无 h1 用 title 第一段、无目录返回 null、同地址空 h1 不认', () async {
      final repo = SourceRepo();
      LandingProbeNative.debugProbeOverride = (html) =>
          const LandingProbeResult(
            h1: '',
            title: '某书_最新章节_站名',
            tocLike: 0,
            hasTocContainer: true,
            author: '',
            cover: '',
          );
      final b = await repo.landingBook(
        _src(),
        '某书',
        'https://a.com/search.php?searchkey=x',
        FetchResult('<html></html>', 'https://a.com/0_8/', 200),
      );
      expect(b?.name, '某书');
      expect(b?.coverUrl, '');

      LandingProbeNative.debugProbeOverride = (html) =>
          const LandingProbeResult(
            h1: '某书',
            title: '',
            tocLike: 0,
            hasTocContainer: false,
            author: '',
            cover: '',
          );
      expect(
        await repo.landingBook(
          _src(),
          '某书',
          'https://a.com/search.php?searchkey=x',
          FetchResult('<html></html>', 'https://a.com/0_8/', 200),
        ),
        isNull,
      );

      LandingProbeNative.debugProbeOverride = (html) =>
          const LandingProbeResult(
            h1: '',
            title: '某书_最新章节',
            tocLike: 0,
            hasTocContainer: true,
            author: '',
            cover: '',
          );
      expect(
        await repo.landingBook(
          _src(),
          '某书',
          'https://a.com/search.php?searchkey=x',
          FetchResult(
            '<html></html>',
            'https://a.com/search.php?searchkey=x',
            200,
          ),
        ),
        isNull,
      );
    });
  });

  group('漫画号 params 提取（批 121 bug 修复）', () {
    test('跳过 paramsFoo / my_params / 比较里的假 params', () {
      const html =
          "<script>var paramsFoo = 1; function f(){ if (params == 'x') return; }"
          "var my_params = 2;</script>"
          "<script>var params = 'AA+B\\/C=';</script>";
      expect(extractManhuahaoParams(html), r'AA+B\/C=');
    });

    test('跳过非赋值后继续找到真正的 params，双引号也可', () {
      const html =
          '<p>params 说明</p><script>var my_params = 1; params = 3; '
          'var params = "X+Y/Z==";</script>';
      expect(extractManhuahaoParams(html), 'X+Y/Z==');
    });

    test('保留原有行为：正常提取、无 params、= 后非引号返回 null', () {
      expect(
        extractManhuahaoParams("<script>var params = 'AA+B/C';</script>"),
        'AA+B/C',
      );
      expect(extractManhuahaoParams('no params here'), isNull);
      expect(extractManhuahaoParams('params = ;'), isNull);
      expect(extractManhuahaoParams('paramsFoo = \'x\';'), isNull);
      expect(extractManhuahaoParams('params == \'x\''), isNull);
    });

    test('转义引号不提前结束、字符串未闭合返回 null', () {
      expect(
        extractManhuahaoParams(r"<script>params = 'A\'B\\C';</script>"),
        r"A\'B\\C",
      );
      expect(extractManhuahaoParams("params = '未闭合"), isNull);
    });
  });
}
