import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/tts_audio_handler.dart';
import 'package:moyue_reader/tts/tts_events.dart';
import 'package:moyue_reader/tts/tts_service.dart';

class _FakeTtsHandler extends TtsAudioHandler {
  _FakeTtsHandler({this.systemHasChinese = false});

  bool systemHasChinese;
  bool systemEngineFails = false;
  SpeechSource current = SpeechSource.system;

  @override
  SpeechSource get source => current;

  @override
  Future<void> setSource(SpeechSource value) async {
    current = value;
  }

  @override
  Future<void> ensureEngine() async {
    if (current == SpeechSource.system && systemEngineFails) {
      throw StateError('没有系统语音引擎');
    }
  }

  @override
  Future<bool> hasChineseVoice() async =>
      current == SpeechSource.edge || systemHasChinese;

  @override
  Future<List<({String name, String label, String locale, bool installed})>>
  voices() async => const [];

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setVoice(String name) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('缺中文语音包会暴露提示，切换在线语音后清掉旧问题', () async {
    final handler = _FakeTtsHandler();
    final tts = TtsService.test(handler);
    addTearDown(tts.dispose);

    expect(await tts.init(), isTrue);
    expect(tts.ready, isTrue);
    expect(tts.sourceIssue, contains('没有中文发音人'));

    handler.debugEmit(const TtsFailed('上一次播放失败'));
    await Future<void>.delayed(Duration.zero);
    expect(tts.lastError, '上一次播放失败');

    await tts.setSource(SpeechSource.edge);
    expect(tts.ready, isTrue);
    expect(tts.sourceIssue, isNull);
    expect(tts.lastError, isNull);
  });

  test('切换到没有引擎的系统语音会暴露可处理提示', () async {
    final handler = _FakeTtsHandler(systemHasChinese: true);
    final tts = TtsService.test(handler);
    addTearDown(tts.dispose);

    expect(await tts.init(), isTrue);
    await tts.setSource(SpeechSource.edge);
    expect(tts.sourceIssue, isNull);

    handler.systemEngineFails = true;
    await tts.setSource(SpeechSource.system);
    expect(tts.ready, isFalse);
    expect(tts.sourceIssue, contains('没有可用的系统语音引擎'));
  });
}
