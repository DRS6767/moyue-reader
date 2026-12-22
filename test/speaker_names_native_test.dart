/// [nativeLearnNames] 的降级契约：本机（Windows 测试机）无 `libhanmap.so`，
/// 必须返回 null，让 `_Scanner.run` 回落原 `_learnNames`。
///
/// 正确性验证在 `tool/hanmap_rs/verify_speaker.cjs`（10 样本 + 300 章宽样本，
/// 3053 人名逐条+顺序一致）；这里只钉住「拿不到 native 时不抛、不误报」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';
import 'package:moyue_reader/tts/speaker_names_native.dart' as snn;

void main() {
  test('非 Android 上 nativeLearnNames 返回 null', () {
    expect(snn.speakerNativeReady, isFalse);
    expect(snn.nativeLearnNames('张三说道：“你好。”'), isNull);
  });

  test('空串不崩', () {
    expect(snn.nativeLearnNames(''), isNull);
  });

  test('回落路径：detectCast 在无 native 时仍能认出人（走原 _learnNames）', () {
    final d = detectCast('张三说道：“你来了。”李四笑道：“我等你很久了。”');
    final names = d.speakers.map((s) => s.id).toSet();
    expect(names.contains('张三') || names.contains('李四'), isTrue);
  });
}