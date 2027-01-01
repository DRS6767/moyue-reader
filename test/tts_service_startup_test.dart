import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/tts_audio_handler.dart';
import 'package:moyue_reader/tts/tts_events.dart';
import 'package:moyue_reader/tts/tts_service.dart';

typedef _Voice = ({String name, String label, String locale, bool installed});

_Voice _voice(String name, {bool installed = true}) =>
    (name: name, label: name, locale: 'zh-CN', installed: installed);

// 精确停在 handler 的异步边界，不靠网络、插件或固定延时制造竞态。
class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();

  Future<void> wait() {
    if (!entered.isCompleted) entered.complete();
    return release.future;
  }
}

class _StartupHandler extends TtsAudioHandler {
  _StartupHandler() {
    configureSource(SpeechSource.edge);
  }

  _Gate? engineGate;
  _Gate? sourceGate;
  _Gate? layoutGate;
  _Gate? loadGate;
  _Gate? stopGate;
  bool useRealStop = false;
  int engineCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  int playCalls = 0;
  int resumeCalls = 0;
  bool playing = false;
  final requests = <Completer<List<_Voice>>>[];
  final selections = <String>[];
  final starts = <int>[];
  final chapters = <TtsChapterData>[];
  final switches = <SpeechSource>[];
  final startSources = <SpeechSource>[];

  @override
  bool get isPlaying => playing;

  @override
  Future<void> setSource(SpeechSource value) async {
    switches.add(value);
    // 和真实 handler 一样，先异步停下旧播放器，再写入新来源。
    final gate = sourceGate;
    if (gate != null) await gate.wait();
    configureSource(value);
  }

  @override
  Future<void> ensureEngine() async {
    engineCalls++;
    final gate = engineGate;
    if (gate != null) await gate.wait();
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
  Future<void> setVoiceBySegment(Map<int, String> map) async {
    final gate = layoutGate;
    if (gate != null) await gate.wait();
    await super.setVoiceBySegment(map);
  }

  @override
  Future<void> loadChapter(
    TtsChapterData data, {
    int startSegment = 0,
    bool startFine = false,
    bool autoPlay = true,
  }) async {
    starts.add(startSegment);
    chapters.add(data);
    startSources.add(source);
    playing = autoPlay;
    final gate = loadGate;
    if (gate != null) await gate.wait();
  }

  @override
  Future<void> play() async {
    playCalls++;
    playing = true;
  }

  @override
  Future<void> resumeLast() async {
    resumeCalls++;
    playing = true;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    playing = false;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    playing = false;
    final gate = stopGate;
    if (gate != null) await gate.wait();
    if (useRealStop) {
      await super.stop();
      return;
    }
    // 不等 super.stop() 的 idle，保留 stop Future 先于事件送达的时序。
    debugEmit(const TtsStopped());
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

  test('等待引擎时暂停只撤销起播，不废弃共用初始化；随后可重播', () async {
    final gate = handler.engineGate = _Gate();
    final init = tts.init();
    final start = tts.speakAll(['第一段', '第二段'], from: 1);
    await gate.entered.future;
    await tts.pause();
    gate.release.complete();

    expect(await init, isTrue);
    expect(await start, isFalse);
    expect(handler.pauseCalls, 1);
    expect(handler.starts, isEmpty);
    expect(tts.cursor, 0);
    expect(tts.stopped, isFalse);
    expect(await tts.speakAll(['重播']), isTrue);
    expect(handler.engineCalls, 1);
    expect(handler.starts, [0]);
  });

  test('停止尚未回流事件时初始化完成，较早的长按和续听都不能穿透', () async {
    final gate = handler.engineGate = _Gate();
    final stopping = handler.stopGate = _Gate();
    final start = tts.startFromSegment(['甲', '乙'], 1);
    await gate.entered.future;
    await tts.pause();
    final resume = tts.resumeLast();
    final stop = tts.stop();
    await stopping.entered.future;
    gate.release.complete();
    await Future.wait([start, resume]);
    stopping.release.complete();
    await stop;
    expect(tts.ready, isTrue);
    expect(tts.stopped, isTrue);
    expect(handler.stopCalls, 1);
    expect(handler.starts, isEmpty);
    expect(handler.resumeCalls, 0);
    await tts.resumeLast();
    expect(handler.resumeCalls, 1);
    expect(tts.stopped, isFalse);
  });

  test('起播期间再次点播放键按暂停处理，不会误播旧章', () async {
    final gate = handler.engineGate = _Gate();
    final start = tts.speakAll(['新章']);
    await gate.entered.future;
    await tts.togglePlay();
    gate.release.complete();
    expect(await start, isFalse);
    expect(handler.pauseCalls, 1);
    expect(handler.playCalls, 0);
    expect(handler.starts, isEmpty);
  });

  test('等待初始化时多次点播，只有最后的选段和章节信息下发', () async {
    final gate = handler.engineGate = _Gate();
    final old = tts.speakAll(['旧书']);
    await gate.entered.future;
    final latest = tts.startFromSegment(
      ['甲', '乙'],
      1,
      chapterIndex: 4,
      chapterName: '第五章',
      bookId: 'new',
    );
    gate.release.complete();
    expect(await old, isFalse);
    await latest;
    expect(handler.engineCalls, 1);
    expect(handler.starts, [1]);
    final chapter = handler.chapters.single;
    expect(chapter.bookId, 'new');
    expect(chapter.chapterIndex, 4);
    expect(chapter.chapterName, '第五章');
    expect(chapter.segments, ['甲', '乙']);
    expect(tts.cursor, 1);
  });

  test('多角色分派尚未完成时停止，不能装入新章或覆盖续听位置', () async {
    await tts.init();
    await tts.setSpeakerMode(true);
    final gate = handler.layoutGate = _Gate();
    final start = tts.speakAll(['甲说：“你好。”', '乙回答：“好。”'], from: 1);
    await gate.entered.future;
    await tts.stop();
    gate.release.complete();
    expect(await start, isFalse);
    expect(handler.starts, isEmpty);
    expect(tts.cursor, 0);
    expect(tts.stopped, isTrue);
  });

  test('已进入装载时暂停，旧完成回调不再报成功或刷新状态', () async {
    final gate = handler.loadGate = _Gate();
    final start = tts.speakAll(['已进入装载']);
    await gate.entered.future;
    await tts.togglePlay();
    var notifications = 0;
    tts.addListener(() => notifications++);
    gate.release.complete();
    expect(await start, isFalse);
    expect(handler.pauseCalls, 1);
    expect(tts.playing, isFalse);
    expect(notifications, 0);
  });

  test('旧停止事件不能误取消紧跟的新起播', () async {
    await tts.init();
    final gate = handler.stopGate = _Gate();
    final stop = tts.stop();
    await gate.entered.future;
    final next = tts.speakAll(['新章']);
    gate.release.complete();
    await stop;
    expect(await next, isTrue);
    expect(handler.starts, [0]);
    expect(tts.stopped, isFalse);
  });

  test('真实 handler 停止：并发停止只发一次回执，重播等到回执和 idle 收尾', () async {
    await tts.init();
    handler.useRealStop = true;
    final gate = handler.stopGate = _Gate();
    var receipts = 0;
    final sub = handler.events.listen((event) {
      if (event is TtsStopped) {
        receipts++;
        expect(handler.starts, isEmpty);
      }
    });
    addTearDown(sub.cancel);
    final first = tts.stop();
    await gate.entered.future;
    final second = tts.stop();
    final next = tts.speakAll(['重播']);
    gate.release.complete();
    await Future.wait([first, second]);
    expect(await next, isTrue);
    expect(handler.stopCalls, 1);
    expect(receipts, 1);
    expect(handler.starts, [0]);
    expect(tts.playing, isTrue);
    expect(tts.stopped, isFalse);
  });

  test('等待停止回执时销毁，不挂起停止，也不放行排队的重播', () async {
    await tts.init();
    final gate = handler.stopGate = _Gate();
    final stop = tts.stop();
    await gate.entered.future;
    final next = tts.speakAll(['取消']);
    tts.dispose();
    gate.release.complete();
    await stop;
    expect(await next, isFalse);
    expect(handler.starts, isEmpty);
    expect(handler.stopCalls, 1);
  });

  test('外部停止事件同样撤销等待音色校验的首播', () async {
    tts.edgeVoice = '需校验';
    final start = tts.speakAll(['正文']);
    await Future<void>.delayed(Duration.zero);
    handler.debugEmit(const TtsStopped());
    await Future<void>.delayed(Duration.zero);
    expect(tts.stopped, isTrue);
    handler.requests.single.complete([_voice('需校验')]);
    expect(await start, isFalse);
    expect(handler.starts, isEmpty);
    expect(tts.ready, isTrue);
    expect(tts.stopped, isTrue);
  });

  test('初始化失败不下发长按、续听，失败请求清理后能重试', () async {
    final gate = handler.engineGate = _Gate();
    final start = tts.startFromSegment(['正文'], 0);
    await gate.entered.future;
    gate.release.completeError(StateError('不可用'));
    await start;
    expect(tts.ready, isFalse);
    expect(tts.sourceIssue, isNotNull);
    expect(handler.starts, isEmpty);
    await tts.resumeLast();
    expect(handler.resumeCalls, 0);
    handler.engineGate = null;
    expect(await tts.speakAll(['重试']), isTrue);
    expect(tts.sourceIssue, isNull);
    expect(handler.starts, [0]);
  });

  test('普通列表晚于手选返回：只补列表，初始化与首播仍完成', () async {
    tts.edgeVoice = '待校验';
    final start = tts.speakAll(['正文']);
    final init = tts.init();
    await Future<void>.delayed(Duration.zero);
    expect(handler.requests, hasLength(1));
    final chosen = tts.builtInEdgeVoices.first.name;
    await tts.setVoice(chosen);
    handler.requests.single.complete([_voice('旧候选')]);
    expect(await init, isTrue);
    expect(await start, isTrue);
    expect(handler.engineCalls, 1);
    expect(handler.selections, ['待校验', chosen]);
    expect(tts.currentVoice, chosen);
    expect(tts.voices.map((v) => v.name), containsAll(['旧候选', chosen]));
  });

  test('换源尚未落地时并发初始化、面板刷新和选段均等待新源', () async {
    await tts.init();
    final gate = handler.sourceGate = _Gate();
    final change = tts.setSource(SpeechSource.system);
    await gate.entered.future;
    final init = tts.init();
    final panel = tts.loadVoices();
    final start = tts.startFromSegment(['甲', '乙'], 1);
    await Future<void>.delayed(Duration.zero);
    expect(tts.ready, isFalse);
    expect(handler.source, SpeechSource.edge);
    expect(handler.engineCalls, 1);
    expect(handler.requests, hasLength(1));
    expect(handler.starts, isEmpty);

    gate.release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(handler.requests, hasLength(2));
    expect(handler.starts, isEmpty);
    handler.requests.last.complete([_voice('本地')]);
    await Future.wait([change, panel, start]);
    expect(await init, isTrue);
    expect(handler.engineCalls, 2);
    expect(handler.startSources, [SpeechSource.system]);
    expect(handler.starts, [1]);
    expect(tts.currentVoice, '本地');
  });

  test('异步切源未落地即切回，不能被旧 handler.source 短路', () async {
    final gate = handler.sourceGate = _Gate();
    final first = tts.setSource(SpeechSource.system);
    await gate.entered.future;
    final old = tts.speakAll(['旧章']);
    final back = tts.setSource(SpeechSource.edge);
    final latest = tts.speakAll(['新章']);
    expect(handler.switches, [SpeechSource.system]);
    gate.release.complete();
    await Future.wait([first, back]);
    expect(await old, isFalse);
    expect(await latest, isTrue);
    expect(handler.source, SpeechSource.edge);
    expect(handler.switches, [SpeechSource.system, SpeechSource.edge]);
    expect(handler.engineCalls, 1);
    expect(handler.chapters.single.segments, ['新章']);
  });

  test('切源后旧引擎失败不清空新初始化，也不复活旧起播', () async {
    final gate = handler.engineGate = _Gate();
    final start = tts.speakAll(['旧章']);
    await gate.entered.future;
    handler.engineGate = null;
    final change = tts.setSource(SpeechSource.system);
    await Future<void>.delayed(Duration.zero);
    gate.release.completeError(StateError('旧引擎失败'));
    expect(await start, isFalse);
    expect(tts.sourceIssue, isNull);
    final next = tts.init();
    handler.requests.single.complete([_voice('离线')]);
    await change;
    expect(await next, isTrue);
    expect(handler.engineCalls, 2);
    expect(handler.starts, isEmpty);
    expect(tts.currentVoice, '离线');
  });

  test('恢复配置保持冷启动惰性，旧音色结果不能覆盖新配置', () async {
    final gate = handler.engineGate = _Gate();
    final old = tts.speakAll(['正文']);
    await gate.entered.future;
    await tts.restore(rate: 1, pitch: 1, voice: '已保存');
    gate.release.complete();
    expect(await old, isFalse);
    expect(tts.ready, isFalse);
    expect(handler.engineCalls, 1);
    expect(handler.starts, isEmpty);
    expect(handler.requests, isEmpty);
    final retry = tts.init();
    await Future<void>.delayed(Duration.zero);
    handler.requests.single.complete([_voice('已保存')]);
    expect(await retry, isTrue);
    expect(handler.selections, ['已保存']);
  });

  test('销毁时仍在等待切源：不再初始化、取列表、续播或重开服务', () async {
    final gate = handler.sourceGate = _Gate();
    final change = tts.setSource(SpeechSource.system);
    await gate.entered.future;
    final resume = tts.resumeLast();
    final init = tts.init();
    final panel = tts.loadVoices();
    tts.dispose();
    gate.release.complete();
    await Future.wait([change, resume, panel]);
    expect(await init, isFalse);
    expect(await tts.init(), isFalse);
    expect(await tts.speakAll(['销毁后']), isFalse);
    expect(handler.engineCalls, 0);
    expect(handler.requests, isEmpty);
    expect(handler.resumeCalls, 0);
    expect(handler.starts, isEmpty);
  });

  test('销毁后装载和后台列表返回，不再回写或通知', () async {
    final gate = handler.loadGate = _Gate();
    final start = tts.speakAll(['正文']);
    await gate.entered.future;
    final refresh = tts.loadVoices();
    final voices = tts.voices;
    tts.dispose();
    handler.requests.single.complete([_voice('过期列表')]);
    gate.release.complete();
    await refresh;
    expect(await start, isFalse);
    expect(tts.ready, isFalse);
    expect(tts.voices, same(voices));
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
