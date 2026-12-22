// 批 114：arXiv Atom 解析原生绑定（han_arxiv_feed）安全回落与二进制边界。
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/arxiv_native.dart';
import 'package:moyue_reader/lit/arxiv_source.dart';

Uint8List _bin(List<String> fields, {int? countOverride}) {
  final b = BytesBuilder();
  void u32(int v) =>
      b.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  final count = countOverride ?? fields.length ~/ 6;
  u32(count);
  for (final s in fields) {
    final u = utf8.encode(s);
    u32(u.length);
    b.add(u);
  }
  return b.toBytes();
}

void main() {
  final fixture = File('test/fixtures/lit/arxiv.xml').readAsStringSync();

  tearDown(() {
    ArxivNative.debugOverride = null;
  });

  group('ArxivNative 安全回落', () {
    test('非 Android（无 libhanmap.so）返回 null，不抛异常', () {
      expect(ArxivNative.parse(''), isNull);
      expect(ArxivNative.parse(fixture), isNull);
    });

    test('debugOverride 抛异常或返回 null 时回落 Dart 实现', () {
      ArxivNative.debugOverride = (_) => throw StateError('boom');
      final hits = ArxivSource.parseFeed(fixture);
      expect(hits.length, 2);
      expect(hits.first.title, isNotEmpty);

      ArxivNative.debugOverride = (_) => null;
      expect(ArxivSource.parseFeed(fixture).length, 2);
    });

    test('debugOverride 非空时 parseFeed 直接采用原生结果且不入 Dart 解析', () {
      ArxivNative.debugOverride = (xml) {
        expect(xml, 'RAW');
        return const [
          ArxivNativeItem(
            id: '2401.1',
            title: '原生标题',
            author: '作者',
            year: '2024',
            summary: '摘要',
            directUrl: 'https://arxiv.org/pdf/2401.1',
          ),
        ];
      };
      final hits = ArxivSource.parseFeed('RAW');
      expect(hits.length, 1);
      final h = hits.single;
      expect(h.source, 'arxiv');
      expect(h.id, '2401.1');
      expect(h.title, '原生标题');
      expect(h.author, '作者');
      expect(h.year, '2024');
      expect(h.language, 'English');
      expect(h.summary, '摘要');
      expect(h.ext, 'pdf');
      expect(h.size, '');
      expect(h.detailUrl, 'https://arxiv.org/abs/2401.1');
      expect(h.directUrl, 'https://arxiv.org/pdf/2401.1');
    });

    test('原生返回空列表时不回落 Dart（保留空结果）', () {
      ArxivNative.debugOverride = (_) => const [];
      expect(ArxivSource.parseFeed(fixture), isEmpty);
    });
  });

  group('ArxivNative 二进制解码', () {
    test('正常解码含中文/空白/NUL 的 6 字段', () {
      final bytes = _bin([
        '2401.00001v1',
        '标题 A',
        '作者\n甲',
        '2024',
        '摘要\u0000尾',
        'https://arxiv.org/pdf/2401.00001v1',
      ]);
      final got = ArxivNative.debugParseBytes(bytes)!;
      expect(got.length, 1);
      expect(got.single.id, '2401.00001v1');
      expect(got.single.title, '标题 A');
      expect(got.single.author, '作者\n甲');
      expect(got.single.year, '2024');
      expect(got.single.summary, '摘要\u0000尾');
      expect(got.single.directUrl, 'https://arxiv.org/pdf/2401.00001v1');
    });

    test('空结果 count=0 合法（4 字节）', () {
      expect(ArxivNative.debugParseBytes(Uint8List.fromList([0, 0, 0, 0])), isEmpty);
    });

    test('畸形缓冲返回 null 不抛异常', () {
      // 不足 4 字节
      expect(ArxivNative.debugParseBytes(Uint8List(0)), isNull);
      expect(ArxivNative.debugParseBytes(Uint8List.fromList([0, 0, 1])), isNull);
      // count 过大（> len/24）
      expect(
        ArxivNative.debugParseBytes(Uint8List.fromList([1, 0, 0, 0])),
        isNull,
      );
      // 合法 count=1 但字段截断
      expect(
        ArxivNative.debugParseBytes(
          Uint8List.fromList([1, 0, 0, 0, 5, 0, 0, 0, 65]),
        ),
        isNull,
      );
      // 字符串长度越界
      final over = _bin(['a', 'b', 'c', 'd', 'e', 'f']);
      over[4] = 255;
      expect(ArxivNative.debugParseBytes(over), isNull);
      // 尾随字节
      final trailing = _bin(['a', 'b', 'c', 'd', 'e', 'f']);
      final tb = BytesBuilder()..add(trailing)..addByte(0);
      expect(ArxivNative.debugParseBytes(tb.toBytes()), isNull);
      // 非法 UTF-8
      final bad = BytesBuilder();
      bad.add([1, 0, 0, 0]);
      for (var i = 0; i < 6; i++) {
        final u = i == 0 ? [0xff] : <int>[];
        bad.add([u.length, 0, 0, 0]);
        bad.add(u);
      }
      expect(ArxivNative.debugParseBytes(bad.toBytes()), isNull);
    });

    test('多条目混入空字段与 emoji 正常解码', () {
      final bytes = _bin([
        'a',
        '😀',
        '',
        '2023',
        's1',
        'd1',
        'b',
        't2',
        'a2',
        '20',
        '',
        'http://x',
      ]);
      final got = ArxivNative.debugParseBytes(bytes)!;
      expect(got.length, 2);
      expect(got[0].title, '😀');
      expect(got[0].author, '');
      expect(got[1].year, '20');
      expect(got[1].summary, '');
    });
  });
}