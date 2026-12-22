/// 生成 GBK 解码 golden 数据：用 Dart 的 `decodeText` 对一组样本求输出，
/// 导出 JSON 供 Node 脚本拿 wasm 版 `han_decode_text` 逐条比对。
///
/// 只跑一次生成文件：`flutter test test/_gen_gbk_golden_test.dart`。
/// 比对脚本：`node tool/hanmap_rs/verify_gbk.cjs`。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/data/importer.dart';

/// 把字符串编成 UTF-16 字节（不含 BOM）。
List<int> _utf16Bytes(String s, {required bool little}) {
  final out = <int>[];
  for (final u in s.codeUnits) {
    final hi = (u >> 8) & 0xFF;
    final lo = u & 0xFF;
    if (little) {
      out..add(lo)..add(hi);
    } else {
      out..add(hi)..add(lo);
    }
  }
  return out;
}

void main() {
  const cn = '第一章 风起\n他抬起头，望向远方的山峦。这是一本中文小说。';
  const ascii = 'hello world\nplain ascii text, no Chinese.\nsecond line.';
  // 无 BOM UTF-16 探测要求前 16 字节里 NUL 落在同一奇偶且占比过半，
  // 所以用一段纯 ASCII 才能触发（纯中文 UTF-16 两字节都非 0，探测不到）。
  const asciiLeProbe = 'abcdefghijklmnopqrstuvwx';

  final samples = <Map<String, dynamic>>[
    {
      'name': 'empty',
      'bytes': <int>[],
    },
    {
      'name': 'ascii_only',
      'bytes': utf8.encode(ascii),
    },
    {
      'name': 'utf8_chinese',
      'bytes': utf8.encode(cn),
    },
    {
      'name': 'utf8_chinese_with_bom',
      'bytes': [0xEF, 0xBB, 0xBF, ...utf8.encode(cn)],
    },
    {
      'name': 'gbk_chinese',
      'bytes': gbk.encode(cn),
    },
    {
      'name': 'gbk_ascii_mix',
      'bytes': gbk.encode('GBK 混合 ASCII 文本：测试 123。'),
    },
    {
      'name': 'utf16le_bom',
      'bytes': [0xFF, 0xFE, ..._utf16Bytes(cn, little: true)],
    },
    {
      'name': 'utf16be_bom',
      'bytes': [0xFE, 0xFF, ..._utf16Bytes(cn, little: false)],
    },
    {
      'name': 'utf16le_no_bom_ascii',
      'bytes': _utf16Bytes(asciiLeProbe, little: true),
    },
    {
      'name': 'utf16be_no_bom_ascii',
      'bytes': _utf16Bytes(asciiLeProbe, little: false),
    },
    {
      'name': 'mixed_invalid_ff',
      'bytes': [0x41, 0xFF, 0x42],
    },
    {
      'name': 'gbk_with_odd_invalid_tail',
      // 合法 GBK 中文后接一个孤立高位字节 0xFF（非法），逼 UTF-8 严格失败、
      // GBK 也失败，最终落 utf8_malformed。
      'bytes': [0xB6, 0xF1, 0xD2, 0xDB, 0xFF],
    },
    {
      'name': 'pure_invalid_high_bytes',
      'bytes': [0xFF, 0xFF, 0xFE, 0x80, 0x81],
    },
  ];

  for (final s in samples) {
    final bytes = (s['bytes'] as List).cast<int>();
    final decoded = decodeText(bytes);
    s['expectUnits'] = decoded.codeUnits;
    s['expectString'] = decoded;
  }

  final outPath = 'test/_gbk_golden.json';
  File(outPath).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(samples),
  );

  // 生成一个真实 ~0.8MB 的 GBK 段落样本，供 Node 性能测试用。
  const para =
      '第一章 风起云涌\n他抬起头，望向远方的山峦，心中百感交集。岁月如流水，一去不返。\n';
  final sb = StringBuffer();
  while (sb.length < 420000) {
    sb.write(para);
  }
  final bigGb = gbk.encode(sb.toString());
  File('tool/hanmap_rs/_big_gbk.bin').writeAsBytesSync(bigGb);
  // ignore: avoid_print
  print('wrote ${samples.length} samples -> $outPath; big GBK ${bigGb.length} bytes');

  // 自检：样本均已成功解码
  test('golden samples generated', () {
    expect(samples.length, greaterThan(0));
    for (final s in samples) {
      expect(s['expectString'], isNotNull);
    }
  });
}
