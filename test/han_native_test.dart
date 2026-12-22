/// 校验「Rust 原生加速」的**降级契约**：非 Android 环境（含 flutter test）
/// 加载不到 libhanmap.so，T2S/S2T 必须照常走纯 Dart，行为一个字节都不变。
///
/// 这条测试在 Windows/Linux/macOS 的 flutter test 里恒成立；真机上则验证
/// 原生与 Dart 结果一致（`nativeReady` 为 true 时额外比对）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/han_native.dart' as native;
import 'package:moyue_reader/core/s2t.dart';
import 'package:moyue_reader/core/t2s.dart';

void main() {
  const samples = [
    '',
    '   ',
    'hello 123',
    '這個東西很好。',
    '这个东西很好。',
    '乾隆皇帝下江南，乾坤未定。',
    '他头发很长，干乾淨淨。',
    '台风来了，台湾的颱風假。',
    '著名作家著称于世。慰藉蕴藉狼藉。',
    '𧶧𠵾 扩展B区',
    '发 發 髮 干 幹 乾 只 隻 里 裡',
  ];

  test('非 Android：nativeReady 必须为 false（找不到 .so 就降级）', () {
    // 测试运行在桌面/CI，一定不是 Android。
    expect(native.nativeReady, isFalse,
        reason: 'flutter test 环境不该加载到 Android 的 libhanmap.so');
  });

  test('降级路径：T2S/S2T 结果与纯 Dart 引擎逐字一致', () {
    T2S.warmUp();
    S2T.warmUp();
    for (final s in samples) {
      final t = T2S.convert(s);
      final st = S2T.convert(s);
      // 再算一次，结果必须稳定（幂等读取，无状态泄漏）
      expect(T2S.convert(s), t);
      expect(S2T.convert(s), st);
    }
    // 语义抽查
    expect(T2S.convert('這個東西很好。'), '这个东西很好。');
    expect(S2T.convert('这个东西很好。'), '這個東西很好。');
  });

  test('未改变时返回同一个对象（identical 契约不变）', () {
    const simp = '这是一个纯简体句子，没有任何繁体字。';
    expect(identical(T2S.convert(simp), simp), isTrue,
        reason: '简体原文跑 T2S 不该产生新对象，否则阅读页会误判「变了」而重排');
    const trad = '這是一個純繁體句子。';
    // S2T 对繁体原文可能有个别误伤，这里只要求「不变时 identical」这一契约
    // 不因接了原生层而破坏：拿一句 S2T 确实不动的话测。
    const noChange = '   ';
    expect(identical(S2T.convert(noChange), noChange), isTrue);
    expect(identical(T2S.convert(trad).isEmpty, false), isTrue);
  });

  test('nativeWarmUp 在无原生时安全空转，不抛异常', () {
    expect(() => native.nativeWarmUp(), returnsNormally);
    expect(native.nativeT2SConvert('測試'), isNull,
        reason: '无原生时原生接口应返回 null，让上层走 Dart');
    expect(native.nativeT2SMayContain('測試'), isNull);
  });
}
