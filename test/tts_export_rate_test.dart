/// 「文字转语音」导出链路的回归测试。
///
/// 工具箱导出的是音频文件，没有播放器，语速必须写进 SSML 并且单独建缓存；
/// 听书链路的语速由播放器 setSpeed 控制，缓存键不能变（否则升级后旧缓存全作废）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/synthesizer.dart';
import 'package:moyue_reader/tts/system_speech.dart';
import 'package:moyue_reader/tts/tts_events.dart';

SegmentSynthesizer synth({
  double rate = 1.0,
  double pitch = 1.0,
  String voice = 'zh-CN-XiaoxiaoNeural',
  SpeechSource source = SpeechSource.edge,
}) =>
    SegmentSynthesizer(
      edge: EdgeSpeechClient(),
      system: SystemSpeechClient(),
      source: source,
      edgeVoice: voice,
      systemEngine: '@default',
      systemVoice: '@default',
      systemLocale: 'zh-CN',
      rate: rate,
      pitch: pitch,
    );

void main() {
  group('导出变速：缓存键隔离', () {
    test('rate=1.0 与听书链路共用同一份缓存', () {
      expect(synth().cacheKey('你好'), synth(rate: 1.0).cacheKey('你好'));
      expect(synth().cacheKey('你好').length, 24);
    });

    test('变速导出不与 1.0 共用缓存（否则会拿到没变速的音频）', () {
      expect(synth().cacheKey('你好'),
          isNot(synth(rate: 1.5).cacheKey('你好')));
    });

    test('不同语速互不串音', () {
      expect(synth(rate: 1.25).cacheKey('你好'),
          isNot(synth(rate: 1.75).cacheKey('你好')));
    });

    test('音色 / 音调 / 文本仍然参与缓存键', () {
      const text = '今天天气不错';
      final base = synth().cacheKey(text);
      expect(base, isNot(synth(voice: 'zh-CN-YunxiNeural').cacheKey(text)));
      expect(base, isNot(synth(pitch: 1.3).cacheKey(text)));
      expect(base, isNot(synth().cacheKey('明天天气不错')));
    });

    test('变调缓存键记映射后的 Hz：映射一改旧音频自动作废', () {
      const text = '你好';
      final low = synth(pitch: 0.2).cacheKey(text);
      final normal = synth(pitch: 1.0).cacheKey(text);
      final high = synth(pitch: 2.2).cacheKey(text);
      expect(low, isNot(normal));
      expect(high, isNot(normal));
      expect(low, isNot(high));
      // pitch==1.0 不加额外段，听书默认缓存键保持 24 位不变
      expect(normal.length, 24);
    });
  });

  group('在线音色兜底', () {
    test('内置列表含默认在线音色，且覆盖朗读需要的语种', () {
      expect(kEdgeVoices, isNotEmpty);
      expect(kEdgeVoices.any((v) => v.id == kDefaultEdgeVoice), isTrue);
      // 以前这里断言「全部是中文」。现在内置表要额外覆盖英文/日文/韩文：
      // 中文书里整段英文必须用英文音色念，否则是「中文腔念英文」。
      // 具体覆盖规则由 test/tts_voice_route_test.dart 的「内置音色表」组钉住。
      expect(
        kEdgeVoices.where((v) => v.locale.startsWith('zh')),
        isNotEmpty,
      );
      expect(
        kEdgeVoices.where((v) => v.locale.startsWith('en')),
        isNotEmpty,
      );
    });

    test('SSML 的语速按倍率写成百分比', () {
      final s = EdgeSpeechClient.buildSsml(
        '你好',
        voice: kDefaultEdgeVoice,
        locale: 'zh-CN',
        rate: 1.5,
      );
      expect(s, contains('rate="+50%"'));
    });
  });
}
