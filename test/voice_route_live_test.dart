/// 真实链路验证（需联网）：走 EdgeSpeechClient 的真实合成，
/// 确认「中文段用中文音色、英文段用英文音色」都能出货。
///
/// 默认 **skip**，避免离线环境红。要跑：
///   LIVE_TTS=1 flutter test test/voice_route_live_test.dart
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/speech_lang.dart';

// 用环境变量而不是 --dart-define：`flutter test` 在某些版本里对
// bool.fromEnvironment 的传递有坑（值没进到 isolate），环境变量稳定得多。
bool get _live => Platform.environment['LIVE_TTS'] == '1';

void main() {
  final skip = _live
      ? false
      : '需要联网：LIVE_TTS=1 flutter test test/voice_route_live_test.dart';

  test('中文/英文/日文 三段都能合成出 MP3', () async {
    final edge = EdgeSpeechClient();
    final dir = Directory('.probe/voice_route');
    if (!dir.existsSync()) dir.createSync(recursive: true);

    const cases = <(String, String)>[
      ('zh', '他推开门，看见雨还在下。屋檐下的水声一阵一阵。'),
      ('en', 'She opened the door and looked outside. The rain had not stopped.'),
      ('ja', '彼はドアを開けて、外を見ました。'),
    ];

    for (final (tag, text) in cases) {
      final lang = detectSpeechLang(text);
      final voice = kEdgeVoiceByLang[lang.name] ?? kDefaultEdgeVoice;
      final bytes = await edge.synthesize(
        text,
        voice: voice,
        locale: lang.locale,
      );
      expect(bytes.length, greaterThan(2000), reason: '$tag 音频过短');
      // MP3 帧头校验：不是合法 MP3 说明端点返回了别的东西
      final head = bytes.sublist(0, 3);
      expect(
        head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 || head[0] == 0x49,
        isTrue,
        reason: '$tag 不是合法 MP3 头',
      );
      File('${dir.path}/$tag.mp3').writeAsBytesSync(bytes);
    }
  }, skip: skip);
}
