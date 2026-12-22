// 批 120：ComicABC / MangaKatana / 漫画人整页扫描原生化
// （二进制解码、override 注入与回落、漫画柜 LZ 畸形输入防崩溃）。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_scan_native.dart';
import 'package:moyue_reader/manga/sources/comicabc_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuagui_comic_source.dart';
import 'package:moyue_reader/manga/sources/manhuaren_comic_source.dart';
import 'package:moyue_reader/manga/sources/mangakatana_comic_source.dart';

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

void main() {
  tearDown(() {
    MangaScanNative.debugComicabcBigOverride = null;
    MangaScanNative.debugMangakatanaPagesOverride = null;
    MangaScanNative.debugManhuarenImagesOverride = null;
  });

  group('MangaScanNative 二进制解码', () {
    test('ComicABC found / not found 与异常载荷', () {
      final hit = _Bin()
        ..u8(1)
        ..str('最长字面量');
      final r = MangaScanNative.debugParseComicabcBig(hit.bytes())!;
      expect(r.found, isTrue);
      expect(r.value, '最长字面量');

      final miss = _Bin()..u8(0);
      final m = MangaScanNative.debugParseComicabcBig(miss.bytes())!;
      expect(m.found, isFalse);
      expect(m.value, '');

      expect(
        MangaScanNative.debugParseComicabcBig(Uint8List.fromList([2])),
        isNull,
      );
      expect(
        MangaScanNative.debugParseComicabcBig(Uint8List.fromList([0, 1])),
        isNull,
      );
      expect(MangaScanNative.debugParseComicabcBig(Uint8List(0)), isNull);
      final tail = _Bin()
        ..u8(1)
        ..str('a')
        ..u8(9);
      expect(MangaScanNative.debugParseComicabcBig(tail.bytes()), isNull);
      final trunc = _Bin()
        ..u8(1)
        ..u32(5)
        ..raw([0x61, 0x62]);
      expect(MangaScanNative.debugParseComicabcBig(trunc.bytes()), isNull);
      final badUtf = _Bin()
        ..u8(1)
        ..u32(1)
        ..raw([0xff]);
      expect(MangaScanNative.debugParseComicabcBig(badUtf.bytes()), isNull);
    });

    test('字符串列表解码与异常载荷', () {
      final ok = _Bin()
        ..u32(2)
        ..str('https://a/1.jpg')
        ..str('中文');
      expect(MangaScanNative.debugParseStrList(ok.bytes()), [
        'https://a/1.jpg',
        '中文',
      ]);

      final empty = _Bin()..u32(0);
      expect(MangaScanNative.debugParseStrList(empty.bytes()), isEmpty);

      final huge = _Bin()..u32(100);
      expect(MangaScanNative.debugParseStrList(huge.bytes()), isNull);
      final short = _Bin()
        ..u32(1)
        ..str('a');
      expect(MangaScanNative.debugParseStrList(short.bytes()), [
        'a',
      ]);
      final trunc = _Bin()
        ..u32(1)
        ..u32(9);
      expect(MangaScanNative.debugParseStrList(trunc.bytes()), isNull);
      final tail = _Bin()
        ..u32(0)
        ..u8(0);
      expect(MangaScanNative.debugParseStrList(tail.bytes()), isNull);
      final badUtf = _Bin()
        ..u32(1)
        ..u32(1)
        ..raw([0xff]);
      expect(MangaScanNative.debugParseStrList(badUtf.bytes()), isNull);
      expect(MangaScanNative.debugParseStrList(Uint8List(0)), isNull);
      expect(
        MangaScanNative.debugParseStrList(Uint8List.fromList([1, 2, 3])),
        isNull,
      );
    });
  });

  group('ComicABC findBigString 原生化', () {
    test('override 命中 / 未命中 / 回落 Dart 正则', () {
      MangaScanNative.debugComicabcBigOverride = (html) {
        expect(html, 'RAW_COMIC');
        return const ComicabcBigNativeResult(found: true, value: '原生大串');
      };
      expect(ComicabcComicSource.findBigString('RAW_COMIC'), '原生大串');

      MangaScanNative.debugComicabcBigOverride = (_) =>
          const ComicabcBigNativeResult(found: false, value: '');
      expect(ComicabcComicSource.findBigString('RAW_COMIC'), isNull);

      MangaScanNative.debugComicabcBigOverride = (_) => null;
      final big = '${'x' * 1000}.length-47-abc*6';
      expect(
        ComicabcComicSource.findBigString("var a='$big';"),
        big,
      );
      final short = '${'x' * 900}.length-47-abc*6';
      expect(ComicabcComicSource.findBigString("var a='$short';"), isNull);

      MangaScanNative.debugComicabcBigOverride = (_) => throw StateError('x');
      expect(ComicabcComicSource.findBigString("var a='$big';"), big);
    });
  });

  group('MangaKatana parsePages 原生化', () {
    test('override 返回原始串后做 absoluteUrl / 协议过滤 / 去重', () {
      MangaScanNative.debugMangakatanaPagesOverride = (html) {
        expect(html, 'RAW_MK');
        return const [
          '/p/1.jpg',
          'https://cdn/2.jpg',
          '/p/1.jpg',
          'ftp://x/3.jpg',
          '//cdn/4.jpg',
        ];
      };
      final pages = MangakatanaComicSource.parsePages('RAW_MK');
      expect(pages.map((p) => p.url).toList(), [
        'https://mangakatana.com/p/1.jpg',
        'https://cdn/2.jpg',
        'https://cdn/4.jpg',
      ]);
      expect(MangakatanaComicSource.parsePages('RAW_MK').length, 3);
    });

    test('override 返回 null 回落 Dart 正则（含单引号字面量与去重）', () {
      MangaScanNative.debugMangakatanaPagesOverride = (_) => null;
      const html = '''
<script>
var thzq=['https://a/x/1.jpg','/img/2.jpg','https://a/x/1.jpg','https://a/x/3.jpg'];
</script>
<div data-src', thzq></div>''';
      final pages = MangakatanaComicSource.parsePages(html);
      expect(pages.map((p) => p.url).toList(), [
        'https://a/x/1.jpg',
        'https://mangakatana.com/img/2.jpg',
        'https://a/x/3.jpg',
      ]);
      expect(MangakatanaComicSource.parsePages('<html>无</html>'), isEmpty);
    });
  });

  group('漫画人 unpackImages 原生化', () {
    test('override 优先，失败回落 Dart', () {
      MangaScanNative.debugManhuarenImagesOverride = (html) {
        expect(html, 'RAW_MHR');
        return const ['https://x/native.jpg'];
      };
      expect(ManhuarenComicSource.unpackImages('RAW_MHR'), [
        'https://x/native.jpg',
      ]);

      MangaScanNative.debugManhuarenImagesOverride = (_) => null;
      const html =
          "eval(function(p,a,c,k,e,d){}('var newImgs=[\"https://x/1.jpg\","
          "\"https://x/2.jpg\"]',62,1,''.split('|'),0,{}))";
      expect(ManhuarenComicSource.unpackImages(html), [
        'https://x/1.jpg',
        'https://x/2.jpg',
      ]);
      expect(ManhuarenComicSource.unpackImages('<html>无</html>'), isEmpty);

      MangaScanNative.debugManhuarenImagesOverride = (_) =>
          throw StateError('bad');
      expect(
        ManhuarenComicSource.unpackImages(
          "eval(function(p,a,c,k,e,d){}('var newImgs=[\"https://x/z.jpg\"]'"
          ",62,1,''.split('|'),0,{}))",
        ),
        ['https://x/z.jpg'],
      );
    });
  });

  group('漫画柜 LZ 字典畸形输入防崩溃', () {
    test('读空 / 非法回退索引返回空串而不是 RangeError', () {
      expect(ManhuaguiComicSource.lzStringDecompress('E'), '');
      expect(ManhuaguiComicSource.lzStringDecompress('A'), '');
      expect(ManhuaguiComicSource.lzStringDecompress(''), '');
      expect(ManhuaguiComicSource.lzStringDecompress('/////'), '');
      expect(
        ManhuaguiComicSource.decodeCookie("}('p',36,2,'E')["),
        isNull,
      );
    });
  });
}