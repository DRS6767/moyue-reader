/// [nativeParseContent] 的降级契约：本机（Windows 测试机）没有
/// `libhanmap.so`，因此必须返回 null，让 `RuleEngine.parseContent` 走原 Dart 管线。
///
/// 正确性验证不在这里 —— 它需要真实 .so，走
/// `tool/hanmap_rs/verify_parse.cjs`（18 样本 / 170 段严格比对）；
/// 这里只钉住「拿不到 native 时不抛、不误报可用」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/parse_native.dart' as pn;

void main() {
  test('非 Android 上 nativeParseContent 返回 null 而不是抛异常', () {
    expect(pn.parseNativeReady, isFalse);
    expect(
      pn.nativeParseContent('<p>甲</p><p>乙</p>'),
      isNull,
      reason: '没有 .so 时必须返回 null，让调用方回落纯 Dart',
    );
  });

  test('带 cleanTag / cleanTxt / userRules 也返回 null', () {
    expect(
      pn.nativeParseContent(
        '<div><p>正文</p></div>',
        cleanTag: 'div.ad, script',
        cleanTxt: r'www\.\w+\.com',
        cleanTxtValid: true,
        userRules: const ['广告'],
      ),
      isNull,
    );
  });

  test('空 HTML 不崩', () {
    expect(pn.nativeParseContent(''), isNull);
  });
}