import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/tts_audio_handler.dart';
import 'package:moyue_reader/tts/tts_events.dart';
import 'package:moyue_reader/tts/tts_service.dart';

typedef _Voice = ({String name, String label, String locale, bool installed});

_Voice _voice(String name, {bool installed = true}) =>
    (name: name, label: name, locale: 'zh-CN', installed: installed);

class _StartupHandler extends TtsAudioHandler {
  SpeechSource current = SpeechSource.edge;
  int engineCalls = 0;
  final requests = <Completer<List<_Voice>>>[];
  final selections = <String>[];
  final starts = <int>[];

  @override
  SpeechSource get source => current;

  @override
  Future<void> setSource(SpeechSource value) async {
    current = value;
  }

  @override
  Future<void> ensureEngine() async {
    engineCalls++;
  }

  @override
  Future<bool> hasChineseVoice() async => true;

  @override
  Future<List<_Voice>> voices() {
    final request = Completer<List<_Voice>>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setVoice(String name) async {
    selections.add(name);
  }

  @override
  Future<void> loadChapter(
    TtsChapterData data, {
    int startSegment = 0,
    bool startFine = false,
    bool autoPlay = true,
  }) async {
    starts.add(startSegment);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _StartupHandler handler;
  late TtsService tts;

  setUp(() {
    handler = _StartupHandler();
    tts = TtsService.test(handler);
  });

  tearDown(() => tts.dispose());

  test('内置在线音色首播不等列表，并发初始化和面板刷新各只请求一次', () async {
    final init = tts.init();
    final started = tts.speakAll(['第一段', '第二段'], from: 1);
    // 只清空微任务；音色响应仍由测试扣住，不按耗时判定。
    await Future<void>.delayed(Duration.zero);
    expect(handler.engineCalls, 1);
    expect(handler.starts, [1]);
    expect(await init, isTrue);
    expect(await started, isTrue);
    expect(tts.voices.map((v) => v.name), contains(tts.edgeVoice));
    final refresh = tts.loadVoices();
    expect(handler.requests, hasLength(1));
    handler.requests.single.complete([_voice(tts.edgeVoice), _voice('新增')]);
    await refresh;
    expect(tts.voices.map((v) => v.name), contains('新增'));
    expect(handler.selections, [tts.edgeVoice]);
  });

  test('在线列表晚到时不覆盖等待期间手选的音色，也不触发重载', () async {
    await tts.init();
    final initial = tts.edgeVoice;
    final chosen = tts.voices.firstWhere((v) => v.name != initial).name;
    await tts.setVoice(chosen);
    final refresh = tts.loadVoices();
    handler.requests.single.complete([_voice(initial)]);
    await refresh;
    expect(tts.edgeVoice, chosen);
    expect(tts.currentVoice, chosen);
    expect(tts.voices.map((v) => v.name), contains(chosen));
    expect(handler.selections, [initial, chosen]);
  });

  test('切到系统再切回在线，上一轮结果不覆盖或清掉新的请求', () async {
    await tts.init();
    final first = tts.loadVoices();
    final switching = tts.setSource(SpeechSource.system);
    await Future<void>.delayed(Duration.zero);
    expect(tts.ready, isFalse);
    handler.requests[1].complete([
      _voice('未安装', installed: false),
      _voice('本机'),
    ]);
    await switching;
    expect(tts.currentVoice, '本机');
    await tts.setSource(SpeechSource.edge);
    handler.requests.first.complete([_voice('旧列表')]);
    await first;
    expect(tts.voices.map((v) => v.name), isNot(contains('旧列表')));
    final latest = tts.loadVoices();
    expect(handler.requests, hasLength(3));
    handler.requests.last.complete([_voice(tts.edgeVoice), _voice('新列表')]);
    await latest;
    expect(tts.voices.map((v) => v.name), contains('新列表'));
  });

  test('保存的非内置音色仍要校验，失效时先回退再装载章节', () async {
    tts.edgeVoice = '已下线';
    final started = tts.speakAll(['正文']);
    await Future<void>.delayed(Duration.zero);
    expect(tts.ready, isFalse);
    expect(handler.starts, isEmpty);
    handler.requests.single.complete([_voice('可用')]);
    expect(await started, isTrue);
    expect(handler.selections, ['已下线', '可用']);
    expect(tts.currentVoice, '可用');
    expect(handler.starts, [0]);
  });

  test('后台音色请求失败不影响就绪状态和内置列表，仍可重试', () async {
    await tts.init();
    handler.requests.single.completeError(StateError('离线'));
    await Future<void>.delayed(Duration.zero);
    expect(tts.ready, isTrue);
    expect(tts.sourceIssue, isNull);
    expect(tts.voices.map((v) => v.name), contains(tts.edgeVoice));
    final retry = tts.loadVoices();
    expect(handler.requests, hasLength(2));
    handler.requests.last.complete([_voice(tts.edgeVoice), _voice('恢复')]);
    await retry;
    expect(tts.voices.map((v) => v.name), contains('恢复'));
  });
}
