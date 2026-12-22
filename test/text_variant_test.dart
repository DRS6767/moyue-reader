// 正文字形方向判定（v1.26.41）。
//
// 这是「默认简体、开关切繁体」这条规则的唯一入口，测试钉住三个组合：
// 简体原文 × 简体目标（不动）、繁体原文 × 简体目标（转简）、
// 简体原文 × 繁体目标（转繁）、繁体原文 × 繁体目标（不动）。
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/text_variant.dart';

bool _isImage(String line) => line.startsWith('image://');

List<String> _perLine(List<String> lines, bool traditional) => [
  for (final line in lines)
    _isImage(line) ? line : TextVariant.toTarget(line, traditional: traditional),
];

void main() {
  setUpAll(TextVariant.warmUp);

  test('默认简体：繁体书进来就转简', () {
    expect(TextVariant.toTarget('臺灣的輕小說', traditional: false), '台湾的轻小说');
    expect(TextVariant.toTarget('乾隆皇帝', traditional: false), '乾隆皇帝');
  });

  test('默认简体：简体书原样返回同一个对象', () {
    const src = '这是一本简体书';
    final out = TextVariant.toTarget(src, traditional: false);
    expect(out, src);
    expect(identical(out, src), isTrue);
  });

  test('繁体目标：简体书转繁', () {
    expect(TextVariant.toTarget('台湾的轻小说', traditional: true), '臺灣的輕小說');
    expect(TextVariant.toTarget('发现头发', traditional: true), '發現頭髮');
  });

  test('繁体目标：本来就是繁体，原样不动', () {
    const src = '臺灣的輕小說';
    final out = TextVariant.toTarget(src, traditional: true);
    expect(out, src);
    expect(identical(out, src), isTrue);
  });

  test('探针：looksTraditional 只按 T2S 命中判', () {
    expect(TextVariant.looksTraditional('臺灣'), isTrue);
    expect(TextVariant.looksTraditional('台湾'), isFalse);
  });

  test('空串两边都返回同一对象', () {
    expect(identical(TextVariant.toTarget('', traditional: false), ''), isTrue);
    expect(identical(TextVariant.toTarget('', traditional: true), ''), isTrue);
  });

  test('toTargetLines：整章转换结果与逐行 toTarget 完全一致', () {
    final mixed = <String>[
      '臺灣的輕小說',
      '台湾的轻小说',
      '发现头发',
      '發現頭髮',
      '',
      '123 abc ！？',
      'image://章:0',
      '乾隆皇帝',
      '混合：臺灣与台湾、發現与发现',
    ];
    for (final traditional in [false, true]) {
      final out = TextVariant.toTargetLines(
        mixed,
        traditional: traditional,
        skip: _isImage,
      );
      expect(out, _perLine(mixed, traditional), reason: 'traditional=$traditional');
      expect(out.length, mixed.length);
      // image:// 行必须保留原对象，且不能把 `image://` 前缀改坏
      expect(identical(out[6], mixed[6]), isTrue);
    }
  });

  test('toTargetLines：无需改动时返回原列表对象', () {
    final simplified = List<String>.of(['这是简体书', '第二段', 'image://k:1']);
    for (final line in simplified) {
      if (!_isImage(line)) {
        expect(identical(TextVariant.toTarget(line, traditional: false), line), isTrue);
      }
    }
    final outS = TextVariant.toTargetLines(
      simplified,
      traditional: false,
      skip: _isImage,
    );
    expect(identical(outS, simplified), isTrue);

    final traditionalList = List<String>.of(['這是繁體書', '第二段', 'image://k:2']);
    final outT = TextVariant.toTargetLines(
      traditionalList,
      traditional: true,
      skip: _isImage,
    );
    expect(identical(outT, traditionalList), isTrue);
  });

  test('toTargetLines：空列表/单空行/含换行的异常行回落', () {
    const empty = <String>[];
    expect(identical(TextVariant.toTargetLines(empty, traditional: false), empty), isTrue);
    final oneEmpty = <String>[''];
    expect(
      identical(TextVariant.toTargetLines(oneEmpty, traditional: true), oneEmpty),
      isTrue,
    );
    final weird = <String>['第一行\n臺灣第二行', '发现头发'];
    for (final traditional in [false, true]) {
      expect(
        TextVariant.toTargetLines(weird, traditional: traditional),
        _perLine(weird, traditional),
      );
    }
  });

  test('toTargetLines：随机混排语料与逐行实现逐项一致', () {
    final rnd = Random(20261217);
    const pool = [
      '台', '湾', '臺', '灣', '发', '髮', '现', '現', '轻', '輕', '小', '说', '說',
      '皇', '后', '头', '頭', '干', '乾', '干', 'a', 'Z', '1', ' ', '。', '，', '！',
      '😀', 'image://tag:0',
    ];
    for (var c = 0; c < 80; c++) {
      final n = rnd.nextInt(9);
      final lines = <String>[
        for (var i = 0; i < n; i++)
          i == 3 && rnd.nextBool()
              ? 'image://tag:$c'
              : [
                  for (var k = 0; k < rnd.nextInt(14); k++)
                    pool[rnd.nextInt(pool.length)],
                ].join(),
      ];
      for (final traditional in [false, true]) {
        expect(
          TextVariant.toTargetLines(
            lines,
            traditional: traditional,
            skip: _isImage,
          ),
          _perLine(lines, traditional),
          reason: 'case=$c traditional=$traditional lines=$lines',
        );
      }
    }
  });
}
