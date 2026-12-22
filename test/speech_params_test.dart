/// 语速 / 音调范围的跨层契约。
///
/// 重点不是「常量等于几」，而是**滑块拖到的每一档都真的能传到 SSML**：
/// 以前 UI 是 0.6~1.8，SSML 映射又只有 ±8~16Hz，听着跟没调一样；
/// 也曾出现 UI 放宽但 service / handler 仍 clamp 回旧值的假调节。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/speech_params.dart';

void main() {
  group('SpeechRange 统一范围', () {
    test('语速到 4×，音调上下都明显放宽', () {
      expect(SpeechRange.minRate, 0.5);
      expect(SpeechRange.maxRate, 4.0);
      expect(SpeechRange.minPitch, lessThan(0.5));
      expect(SpeechRange.maxPitch, greaterThan(2.0));
    });

    test('clamp 把越界值拉回边界', () {
      expect(SpeechRange.clampRate(0.01), SpeechRange.minRate);
      expect(SpeechRange.clampRate(99), SpeechRange.maxRate);
      expect(SpeechRange.clampPitch(-3), SpeechRange.minPitch);
      expect(SpeechRange.clampPitch(99), SpeechRange.maxPitch);
    });

    test('滑块步长：语速 0.1×、音调 0.05', () {
      final rateStep = (SpeechRange.maxRate - SpeechRange.minRate) /
          SpeechRange.rateDivisions;
      final pitchStep = (SpeechRange.maxPitch - SpeechRange.minPitch) /
          SpeechRange.pitchDivisions;
      expect(rateStep, closeTo(0.1, 1e-9));
      expect(pitchStep, closeTo(0.05, 1e-9));
      expect(SpeechRange.rateDivisions, greaterThan(12));
      expect(SpeechRange.pitchDivisions, greaterThan(12));
    });

    test('听书档位单调递增、含 1× 与极速档、且都在范围内', () {
      final r = SpeechRange.ratePresets;
      expect(r.first, SpeechRange.minRate);
      expect(r.last, SpeechRange.maxRate);
      expect(r, contains(1.0));
      expect(r.length, greaterThanOrEqualTo(12));
      for (var i = 1; i < r.length; i++) {
        expect(r[i], greaterThan(r[i - 1]));
      }
      expect(r.every((v) =>
          v >= SpeechRange.minRate && v <= SpeechRange.maxRate), isTrue);
    });
  });

  group('UI 范围 → SSML 映射没有死区', () {
    test('语速滑块每一档的百分比都严格递增', () {
      final step = (SpeechRange.maxRate - SpeechRange.minRate) /
          SpeechRange.rateDivisions;
      var last = -999;
      for (var i = 0; i <= SpeechRange.rateDivisions; i++) {
        final v = SpeechRange.minRate + step * i;
        final p = EdgeSpeechClient.prosody(v, 1.0).rate;
        expect(p, greaterThan(last), reason: '第 $i 档 ($v×) 被 clamp 削平了');
        last = p;
      }
      expect(last, 300);
    });

    test('音调滑块每一档的 Hz 都严格递增，且两端变化明显', () {
      final step = (SpeechRange.maxPitch - SpeechRange.minPitch) /
          SpeechRange.pitchDivisions;
      var last = -999;
      for (var i = 0; i <= SpeechRange.pitchDivisions; i++) {
        final v = SpeechRange.minPitch + step * i;
        final p = EdgeSpeechClient.prosody(1.0, v).pitch;
        expect(p, greaterThan(last), reason: '第 $i 档 ($v) 被 clamp 削平了');
        last = p;
      }
      expect(EdgeSpeechClient.prosody(1.0, SpeechRange.minPitch).pitch,
          lessThan(-40));
      expect(EdgeSpeechClient.prosody(1.0, SpeechRange.maxPitch).pitch,
          greaterThan(60));
    });
  });
}
