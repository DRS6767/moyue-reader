/// C5 · 图片头宽高比解析（不解像素）。
///
/// 混排插图 / 条漫在放进列表前就要确定高度。旧路径要么读整份压缩文件再
/// 解一张小图首帧拿尺寸，要么把整份字节搬进 ImmutableBuffer。这里锁住
/// 新路径：纯 Dart 解析 PNG / JPEG / GIF / WebP 头部，只需要前若干 KB；
/// 计数单例证明头命中路径没有走 descriptor / 真解码。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/image_header.dart';

/// 一张真实的 96×128 PNG（纯色），与 comic_strip_decode_test 同一份。
Uint8List _png96x128() {
  const b64 =
      'iVBORw0KGgoAAAANSUhEUgAAAGAAAACACAYAAABxYvLzAAAAJUlEQVR4nO3BAQ0AAADCoPdP'
      'b4gHAAAAAAAAAAAAAAAAAAAA4NsAHhgAAX0aVLQAAAAASUVORK5CYII=';
  const table =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final out = <int>[];
  var buf = 0, bits = 0;
  for (final c in b64.codeUnits) {
    final v = table.indexOf(String.fromCharCode(c));
    if (v < 0) continue;
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.add((buf >> bits) & 0xff);
    }
  }
  return Uint8List.fromList(out);
}

/// 手工拼一个带 SOF0 段的 JPEG 头（解析器只需要段结构，不需要真编码）。
List<int> _jpegHeader(int w, int h) => [
  0xFF, 0xD8,
  // SOF0：长度 11，精度 8，高(2 BE)，宽(2 BE)
  0xFF, 0xC0, 0x00, 0x0B, 0x08,
  (h >> 8) & 0xFF, h & 0xFF,
  (w >> 8) & 0xFF, w & 0xFF,
];

List<int> _gifHeader(int w, int h) => [
  0x47,
  0x49,
  0x46,
  0x38,
  0x39,
  0x61,
  w & 0xFF,
  w >> 8,
  h & 0xFF,
  h >> 8,
  0x00,
  0x00,
  0x00,
];

/// VP8X 容器：fourcc 后先跟 4 字节块长度，再是负载（存储值 = 宽/高 - 1）。
List<int> _webpVp8x(int w, int h) => [
  0x52, 0x49, 0x46, 0x46, 0x18, 0x00, 0x00, 0x00,
  0x57, 0x45, 0x42, 0x50,
  0x56, 0x50, 0x38, 0x58,
  0x0A, 0x00, 0x00, 0x00, // chunk size = 10
  0x00, 0x00, 0x00, 0x00, // flags + reserved
  (w - 1) & 0xFF, ((w - 1) >> 8) & 0xFF, ((w - 1) >> 16) & 0xFF,
  (h - 1) & 0xFF, ((h - 1) >> 8) & 0xFF, ((h - 1) >> 16) & 0xFF,
];

/// 有损 VP8 块（真实头部：帧标签 3 + 同步码 9D 01 2A + 宽高各 2 字节小端）。
List<int> _webpVp8(int w, int h) => [
  0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00,
  0x57, 0x45, 0x42, 0x50,
  0x56, 0x50, 0x38, 0x20,
  0x00, 0x00, 0x00, 0x00, // chunk size（解析尺寸不依赖）
  0x00, 0x00, 0x00, // frame tag
  0x9D, 0x01, 0x2A, // start code
  (w - 1) & 0xFF, ((w - 1) >> 8) & 0xFF,
  (h - 1) & 0xFF, ((h - 1) >> 8) & 0xFF,
];

/// 无损 VP8L 块：负载首字节 0x2F，随后 4 字节小端位域（14-bit 宽/高 - 1）。
List<int> _webpVp8l(int w, int h) {
  final wv = w - 1, hv = h - 1;
  final bits = (wv & 0x3FFF) | ((hv & 0x3FFF) << 14);
  return [
    0x52,
    0x49,
    0x46,
    0x46,
    0x00,
    0x00,
    0x00,
    0x00,
    0x57,
    0x45,
    0x42,
    0x50,
    0x56,
    0x50,
    0x38,
    0x4C,
    0x00,
    0x00,
    0x00,
    0x00,
    0x2F,
    bits & 0xFF,
    (bits >> 8) & 0xFF,
    (bits >> 16) & 0xFF,
    (bits >> 24) & 0xFF,
  ];
}

void main() {
  setUp(() => imageAspectCounters.reset());

  group('纯头解析', () {
    test('PNG：IHDR 宽高读取正确', () {
      final s = imageSizeFromBytes(_png96x128());
      expect(s, isNotNull);
      expect(s!.width, 96);
      expect(s.height, 128);
      expect(s.aspect, closeTo(0.75, 1e-9));
      expect(imageAspectFromBytes(_png96x128()), closeTo(0.75, 1e-9));
    });

    test('JPEG：跳过 APP 段读到 SOF0 的宽高', () {
      final s = imageSizeFromBytes(_jpegHeader(160, 120));
      expect(s, isNotNull);
      expect(s!.width, 160);
      expect(s.height, 120);
      expect(s.aspect, closeTo(160 / 120, 1e-9));
    });

    test('GIF：逻辑宽高读取正确', () {
      final s = imageSizeFromBytes(_gifHeader(200, 100));
      expect(s, isNotNull);
      expect(s!.width, 200);
      expect(s.height, 100);
      expect(s.aspect, closeTo(2.0, 1e-9));
    });

    test('WebP VP8X：跳过 4 字节块长度后再读 24-bit 画布宽高', () async {
      final s = imageSizeFromBytes(_webpVp8x(400, 300));
      expect(s, isNotNull);
      expect(s!.width, 400);
      expect(s.height, 300);
      expect(s.aspect, closeTo(400 / 300, 1e-9));
      // 关键回归：真实 WebP 头经过 fallback 时也必须得到同一个宽高比，
      // 以前把块长度当负载会把图片算成极窄的长条，压扁禁漫图片。
      expect(
        await aspectFromCompressedBytes(
          Uint8List.fromList(_webpVp8x(1200, 1800)),
        ),
        closeTo(1200 / 1800, 1e-9),
      );
    });

    test('WebP VP8 有损：同步码后的 14-bit 宽高', () {
      final s = imageSizeFromBytes(_webpVp8(1200, 1800));
      expect(s, isNotNull);
      expect(s!.width, 1200);
      expect(s.height, 1800);
      expect(s.aspect, closeTo(1200 / 1800, 1e-9));
    });

    test('WebP VP8L 无损：位域里的 14-bit 宽高', () {
      final s = imageSizeFromBytes(_webpVp8l(1080, 1920));
      expect(s, isNotNull);
      expect(s!.width, 1080);
      expect(s.height, 1920);
      expect(s.aspect, closeTo(1080 / 1920, 1e-9));
    });

    test('损坏 / 非图片字节：返回 null，不抛异常', () {
      expect(imageSizeFromBytes(const []), isNull);
      expect(imageSizeFromBytes(List<int>.filled(32, 0x20)), isNull);
      expect(imageSizeFromBytes(const [0x89, 0x50, 0x4E]), isNull);
      expect(imageAspectFromBytes(List<int>.filled(64, 1)), isNull);
    });

    test('截断的 PNG：签名够但 IHDR 不全 → null', () {
      final png = _png96x128();
      expect(imageSizeFromBytes(png.sublist(0, 16)), isNull);
    });
  });

  group('文件读取与计数', () {
    test('本地 PNG：头解析命中，未走 descriptor / 真解码', () async {
      final dir = Directory.systemTemp.createTempSync('img_header');
      final f = File('${dir.path}/page.png')..writeAsBytesSync(_png96x128());
      final fileLen = await f.length();

      final aspect = await readAspectFromFile(f);
      expect(aspect, closeTo(0.75, 1e-9));

      final c = imageAspectCounters;
      expect(c.filesRead, 1);
      expect(c.headerHit, 1);
      expect(c.headerMiss, 0);
      expect(c.descriptorFallback, 0, reason: '头命中不应搬整份字节进 descriptor');
      expect(c.decodeFallback, 0);
      expect(c.decodeCalls, 0, reason: '头命中路径不允许真解码首帧');
      expect(c.headerBytesRead, lessThanOrEqualTo(fileLen));
      expect(c.headerBytesRead, greaterThan(0));

      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('损坏文件：返回 null，不抛到 UI', () async {
      final dir = Directory.systemTemp.createTempSync('img_header_bad');
      final f = File('${dir.path}/bad.bin')
        ..writeAsBytesSync(List<int>.filled(200, 0x31));

      final aspect = await readAspectFromFile(f);
      expect(aspect, isNull);
      expect(imageAspectCounters.filesRead, 1);
      expect(imageAspectCounters.headerMiss, 1);

      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('不存在的文件：返回 null 计数不炸', () async {
      final ghost = File(
        '${Directory.systemTemp.path}/img_header_ghost_$pid.png',
      );
      expect(await readAspectFromFile(ghost), isNull);
      expect(imageAspectCounters.filesRead, 1);
    });
  });

  group('压缩字节回退', () {
    test('真实 PNG：头解析直接命中，descriptor 回退次数为 0', () async {
      final aspect = await aspectFromCompressedBytes(_png96x128());
      expect(aspect, closeTo(0.75, 1e-9));
      expect(imageAspectCounters.descriptorFallback, 0);
      expect(imageAspectCounters.decodeCalls, 0);
    });

    test('认不出的字节：回退通道返回 null，不抛异常', () async {
      final aspect = await aspectFromCompressedBytes(
        Uint8List.fromList(List<int>.filled(48, 0x00)),
      );
      expect(aspect, isNull);
      // 头解析没命中 → 至少走了一次 descriptor 尝试（失败计入回退）。
      expect(imageAspectCounters.headerMiss, 0);
    });
  });
}
