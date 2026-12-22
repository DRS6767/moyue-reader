/// 批 81：speaker 判定链 Rust 化（han_speaker_scan）的定向测试。
///
/// 三层覆盖：
/// 1. 降级契约：Windows 测试机无 libhanmap.so，`SpeakerScanNative.scan` 必须
///    返回 null，`_Scanner.run` 回落原 Dart 实现，不抛、不误报。
/// 2. 协议解码：`decodeSpeakerScanOutput` 用手工二进制喂入，钉住布局、
///    UTF-16 偏移、说话人下标映射与全部越界/截断校验（这些在真机上由 FFI 产出）。
/// 3. 回落回归：无 native 时 `detectCast` 仍按原判据认出说话人、区间合法。
///
/// Rust 侧逐字段正确性由 `tool/hanmap_rs/verify_speaker_scan81.mjs`
/// （wasm + node，583 例 golden，mismatch=0）保证。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';
import 'package:moyue_reader/tts/speaker_scan_native.dart';

Uint8List _buildOutput(List<Map<String, dynamic>> records) {
  final bd = ByteData(4 + records.length * 16);
  bd.setUint32(0, records.length, Endian.little);
  var o = 4;
  for (final r in records) {
    bd.setUint32(o, r['s'] as int, Endian.little);
    bd.setUint32(o + 4, r['e'] as int, Endian.little);
    bd.setUint32(o + 8, (r['d'] as int?) ?? 0, Endian.little);
    bd.setUint32(o + 12, (r['idx'] as int?) ?? 0xFFFFFFFF, Endian.little);
    o += 16;
  }
  return bd.buffer.asUint8List();
}

void main() {
  group('native 降级契约（非 Android 测试机）', () {
    test('speakerScanNativeReady 为 false，scan 恒返回 null', () {
      expect(speakerScanNativeReady, isFalse);
      expect(SpeakerScanNative.scan('张三说道：“你好。”', const ['张三']), isNull);
      expect(SpeakerScanNative.scan('', const []), isNull);
      expect(SpeakerScanNative.scan('纯旁白无对白', const []), isNull);
    });
  });

  group('人名编码', () {
    test('多个人名用真 NUL(0x00) 分隔，而不是字符 0', () {
      final bytes = SpeakerScanNative.encodeNames(const ['张三', '李四']);
      // 张三 UTF-8 6 字节 + NUL 1 + 李四 6 字节 = 13
      expect(bytes.length, 13);
      expect(bytes[6], 0x00);
      // 不能把分隔符编成 ASCII '0'（0x30）；CJK 的 UTF-8 字节均 >= 0x80
      expect(bytes.contains(0x30), isFalse);
      // 往返解码后按 NUL 切回两个名字
      expect(utf8.decode(bytes).split('\x00'), ['张三', '李四']);
    });

    test('空人名列表编码为空缓冲', () {
      expect(SpeakerScanNative.encodeNames(const []), isEmpty);
    });
  });

  group('decodeSpeakerScanOutput 协议解析', () {
    const text = '张三说道：“你好。”';
    const names = ['张三'];

    test('正常两条：对白具名 + 旁白无名，text 按 UTF-16 偏移切出', () {
      // 逐码元定位：“你好。” 的内容区间
      final start = text.indexOf('你');
      final end = text.indexOf('”');
      final raw = _buildOutput([
        {'s': start, 'e': end, 'd': 1, 'idx': 0},
        {'s': 0, 'e': start - 1, 'd': 0, 'idx': 0xFFFFFFFF},
      ]);
      final marks = decodeSpeakerScanOutput(raw, text, names);
      expect(marks, isNotNull);
      expect(marks!.length, 2);
      expect(marks[0].isDialog, isTrue);
      expect(marks[0].speaker, '张三');
      expect(marks[0].text, '你好。');
      expect(marks[0].start, start);
      expect(marks[0].end, end);
      expect(marks[1].isDialog, isFalse);
      expect(marks[1].speaker, isNull);
    });

    test('空 count 合法返回空列表', () {
      final raw = _buildOutput(const []);
      final marks = decodeSpeakerScanOutput(raw, text, names);
      expect(marks, isNotNull);
      expect(marks, isEmpty);
    });

    test('UTF-16 代理对（emoji）偏移不错位', () {
      const t = 'a😀b'; // a=0, 😀=1..3（两个码元）, b=3
      expect(t.length, 4);
      final raw = _buildOutput([
        {'s': 1, 'e': 3, 'd': 1, 'idx': 0xFFFFFFFF},
      ]);
      final marks = decodeSpeakerScanOutput(raw, t, const []);
      expect(marks, isNotNull);
      expect(marks!.single.text, '😀');
    });

    test('缓冲短于 4 字节 → null', () {
      expect(decodeSpeakerScanOutput(Uint8List(2), text, names), isNull);
    });

    test('count 超出实际长度 → null', () {
      final raw = _buildOutput([
        {'s': 0, 'e': 1, 'd': 1, 'idx': 0},
      ]);
      // 把 count 改成 5，但缓冲只有 1 条
      final bd = ByteData.sublistView(raw);
      bd.setUint32(0, 5, Endian.little);
      expect(decodeSpeakerScanOutput(raw, text, names), isNull);
    });

    test('截断的记录体 → null', () {
      final raw = Uint8List(4 + 10); // 声称 1 条但不足 16 字节
      final bd = ByteData.sublistView(raw);
      bd.setUint32(0, 1, Endian.little);
      expect(decodeSpeakerScanOutput(raw, text, names), isNull);
    });

    test('start > end → null', () {
      final raw = _buildOutput([
        {'s': 5, 'e': 2, 'd': 1, 'idx': 0},
      ]);
      expect(decodeSpeakerScanOutput(raw, text, names), isNull);
    });

    test('end 超出正文长度 → null', () {
      final raw = _buildOutput([
        {'s': 0, 'e': text.length + 1, 'd': 1, 'idx': 0},
      ]);
      expect(decodeSpeakerScanOutput(raw, text, names), isNull);
    });

    test('speakerIdx 越界 → null', () {
      final raw = _buildOutput([
        {'s': 0, 'e': 1, 'd': 1, 'idx': 3},
      ]);
      expect(decodeSpeakerScanOutput(raw, text, names), isNull);
    });
  });

  group('回落路径 detectCast 回归（无 native 走 Dart _Scanner）', () {
    const ch1 = '''
第3章 断桥

　　雨下了一整夜。张三推开门，看见桥上站着一个人。

　　“你来了。”李四说道。

　　张三点了点头，没有答话。

　　李四笑道：“我等你很久了。”

　　王五：“你们两个都别走。”

　　“谁说我们要走？”张三反问道。

　　“我说。”王五沉声道。
''';

    test('三种写法都认出说话人，且 marks 区间合法、可切回原文', () {
      final d = detectCast(ch1);
      final names = d.speakers.map((s) => s.id).toSet();
      expect(names.containsAll(<String>['张三', '李四', '王五']), isTrue);

      final li = d.marks.firstWhere((m) => m.text.contains('你来了'));
      expect(li.isDialog, isTrue);
      expect(li.speaker, '李四');
      expect(ch1.substring(li.start, li.end), li.text);

      final wang = d.marks.firstWhere((m) => m.text.contains('你们两个都别走'));
      expect(wang.speaker, '王五');

      for (final m in d.marks) {
        expect(m.start, inInclusiveRange(0, ch1.length));
        expect(m.end, inInclusiveRange(m.start, ch1.length));
        expect(ch1.substring(m.start, m.end), m.text);
      }
    });

    test('空文本 / 纯空白不抛异常', () {
      expect(detectCast('').marks, isEmpty);
      expect(detectCast('   \n\n  \t\u3000').marks, isEmpty);
    });

    test('纯旁白不产生对白 mark', () {
      const narration = '天色渐暗，风从窗缝里钻进来。张三合上书，站起身。';
      final d = detectCast(narration);
      expect(d.marks.where((m) => m.isDialog), isEmpty);
    });
  });
}
