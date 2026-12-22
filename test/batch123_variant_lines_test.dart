// 批 123：整章按行目标字形转换 Rust FFI 接线与严格解码测试。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/han_native.dart' as native;
import 'package:moyue_reader/core/text_variant.dart';

Uint8List _pack(List<(int, String)> edits) {
  final b = BytesBuilder(copy: false);
  final head = ByteData(4)..setUint32(0, edits.length, Endian.little);
  b.add(head.buffer.asUint8List());
  for (final e in edits) {
    final h = ByteData(8)
      ..setUint32(0, e.$1, Endian.little)
      ..setUint32(4, utf8.encode(e.$2).length, Endian.little);
    b.add(h.buffer.asUint8List());
    b.add(utf8.encode(e.$2));
  }
  return b.toBytes();
}

void main() {
  setUpAll(TextVariant.warmUp);
  tearDown(() {
    native.debugVariantLinesOverride = null;
  });

  group('parseVariantLineEdits', () {
    test('空编辑与正常编辑', () {
      final empty = native.parseVariantLineEdits(_pack(const []), 3);
      expect(empty, isNotNull);
      expect(empty!.isEmpty, isTrue);

      final edits = native.parseVariantLineEdits(
        _pack(const [(1, '發現頭髮'), (3, '臺灣')]),
        4,
      );
      expect(edits, isNotNull);
      expect(edits!.length, 2);
      expect(edits[0].index, 1);
      expect(edits[0].text, '發現頭髮');
      expect(edits[1].index, 3);
      expect(edits[1].text, '臺灣');
    });

    test('非法打包数据都返回 null', () {
      expect(native.parseVariantLineEdits(Uint8List(0), 2), isNull);
      expect(native.parseVariantLineEdits(Uint8List(3), 2), isNull);
      // count > lineCount
      final b = ByteData(4)..setUint32(0, 3, Endian.little);
      expect(native.parseVariantLineEdits(b.buffer.asUint8List(), 2), isNull);
      // 截断字符串长度
      final trunc = ByteData(12)
        ..setUint32(0, 1, Endian.little)
        ..setUint32(4, 0, Endian.little)
        ..setUint32(8, 99, Endian.little);
      expect(
        native.parseVariantLineEdits(trunc.buffer.asUint8List(), 2),
        isNull,
      );
      // 非法 UTF-8
      final badUtf8 = Uint8List.fromList([
        1, 0, 0, 0, // count=1
        0, 0, 0, 0, // index=0
        1, 0, 0, 0, // len=1
        0xFF, // invalid
      ]);
      expect(native.parseVariantLineEdits(badUtf8, 1), isNull);
      // 下标乱序 / 重复
      expect(
        native.parseVariantLineEdits(_pack(const [(2, 'a'), (1, 'b')]), 3),
        isNull,
      );
      expect(
        native.parseVariantLineEdits(_pack(const [(1, 'a'), (1, 'b')]), 3),
        isNull,
      );
      // 下标越界
      expect(native.parseVariantLineEdits(_pack(const [(3, 'a')]), 3), isNull);
      // 尾部多余字节
      final good = _pack(const [(0, 'x')]);
      expect(
        native.parseVariantLineEdits(Uint8List.fromList([...good, 0]), 1),
        isNull,
      );
    });
  });

  group('nativeVariantLines 接线', () {
    test('选择掩码正确传入、编辑行按索引替换', () {
      List<int>? seenMask;
      var seenTraditional = false;
      native.debugVariantLinesOverride = (lines, traditional, skipMask) {
        seenMask = List<int>.of(skipMask);
        seenTraditional = traditional;
        return const [
          native.VariantLineEdit(0, '臺灣'),
          native.VariantLineEdit(2, '發現'),
        ];
      };
      final lines = <String>['台湾', 'image://k:0', '发现'];
      final out = TextVariant.toTargetLines(
        lines,
        traditional: true,
        skip: (l) => l.startsWith('image://'),
      );
      expect(seenTraditional, isTrue);
      expect(seenMask, [0, 1, 0]);
      expect(out, ['臺灣', 'image://k:0', '發現']);
      expect(identical(out, lines), isFalse);
    });

    test('空编辑表保持原列表对象', () {
      native.debugVariantLinesOverride = (lines, traditional, skipMask) =>
          const [];
      final lines = <String>['这是简体书', 'image://k:1'];
      final out = TextVariant.toTargetLines(
        lines,
        traditional: true,
        skip: (l) => l.startsWith('image://'),
      );
      expect(identical(out, lines), isTrue);
    });

    test('原生抛异常 / 返回 null / 越界下标都回落旧 Dart 路径', () {
      final lines = <String>['台湾的轻小说', '发现头发'];
      final expected = ['臺灣的輕小說', '發現頭髮'];
      for (final mode in [0, 1, 2]) {
        native.debugVariantLinesOverride = (l, t, m) {
          if (mode == 0) throw StateError('boom');
          if (mode == 1) return null;
          return const [native.VariantLineEdit(99, '坏')];
        };
        final out = TextVariant.toTargetLines(
          List<String>.of(lines),
          traditional: true,
        );
        expect(out, expected, reason: 'mode=$mode');
      }
    });

    test('即使默认简体路径，测试注入也能走原生接线', () {
      var called = false;
      native.debugVariantLinesOverride = (lines, traditional, skipMask) {
        called = true;
        return const [native.VariantLineEdit(0, '台湾')];
      };
      final lines = <String>['臺灣'];
      final out = TextVariant.toTargetLines(lines, traditional: false);
      expect(called, isTrue);
      expect(out, ['台湾']);
    });

    test('空列表 / 掩码长度不匹配时 nativeVariantLines 直接返回 null', () {
      var called = false;
      native.debugVariantLinesOverride = (lines, traditional, skipMask) {
        called = true;
        return const [];
      };
      expect(
        native.nativeVariantLines(
          const [],
          traditional: true,
          skipMask: Uint8List(0),
        ),
        isNull,
      );
      expect(
        native.nativeVariantLines(
          const ['a', 'b'],
          traditional: true,
          skipMask: Uint8List(1),
        ),
        isNull,
      );
      expect(called, isFalse);
    });
  });
}
