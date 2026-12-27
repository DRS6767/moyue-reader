import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:moyue_reader/tts/playback_advance.dart';
import 'package:moyue_reader/tts/tts_audio_handler.dart';
import 'package:moyue_reader/tts/tts_events.dart';

/// 复刻 Android just_audio 的关键原生语义（ExoPlayer）：
/// - `load()` 的 default 分支会调用 `player.stop()`，把 playWhenReady 置 false；
/// - 如果 Dart 侧 `_player.playing` 仍是 true，后续 `play()` 会直接 return，
///   根本不向平台发 `PlayRequest`，新段装载完却没声音；
/// - 自然播完后 native 发 completed，但 Dart 侧 playing 仍保持 true。
class _FakeJustAudioPlatform extends JustAudioPlatform {
  bool dropCompleted = false;
  Duration segmentDuration = const Duration(milliseconds: 100);

  int loadCount = 0;
  int playRequests = 0;
  int pauseRequests = 0;
  int completedCount = 0;
  final List<int> audibleLoads = [];

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    return _FakeAudioPlayer(this, request.id);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    return DisposeAllPlayersResponse();
  }
}

class _FakeAudioPlayer extends AudioPlayerPlatform {
  _FakeAudioPlayer(this.fake, super.id);

  final _FakeJustAudioPlatform fake;
  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();

  bool nativePlayWhenReady = false;
  ProcessingStateMessage state = ProcessingStateMessage.idle;
  Duration position = Duration.zero;
  Duration? duration;
  int currentLoad = 0;
  Timer? _finishTimer;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      _events.stream;

  void _emit(ProcessingStateMessage next, {Duration? at}) {
    state = next;
    if (at != null) position = at;
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: next,
        updateTime: DateTime.now(),
        updatePosition: position,
        bufferedPosition: duration ?? Duration.zero,
        duration: duration,
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _finishTimer?.cancel();
    _finishTimer = null;
    // ExoPlayer.stop()（just_audio Android AudioPlayer.load 的 default 分支）
    nativePlayWhenReady = false;
    fake.loadCount++;
    currentLoad = fake.loadCount;
    position = Duration.zero;
    duration = fake.segmentDuration;
    _emit(ProcessingStateMessage.ready, at: Duration.zero);
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    fake.playRequests++;
    if (nativePlayWhenReady) {
      // 与 just_audio Dart 的 `if (playing) return;` 等价：没有真正下发播放。
      return PlayResponse();
    }
    nativePlayWhenReady = true;
    fake.audibleLoads.add(currentLoad);
    final left = fake.segmentDuration - position;
    _finishTimer = Timer(
      left <= Duration.zero ? const Duration(milliseconds: 1) : left,
      () {
        position = fake.segmentDuration;
        if (fake.dropCompleted) {
          // 模拟引擎回调丢失：原生不再发 completed，状态仍是 ready；
          // 此时 just_audio 仍按 playing+ready 把 position 外推到时长末尾。
          return;
        }
        fake.completedCount++;
        _emit(ProcessingStateMessage.completed, at: fake.segmentDuration);
      },
    );
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    fake.pauseRequests++;
    final wasPlaying = nativePlayWhenReady;
    nativePlayWhenReady = false;
    _finishTimer?.cancel();
    _finishTimer = null;
    if (wasPlaying && !_events.isClosed) {
      _events.add(
        PlaybackEventMessage(
          processingState: state,
          updateTime: DateTime.now(),
          updatePosition: position,
          bufferedPosition: duration ?? Duration.zero,
          duration: duration,
          icyMetadata: null,
          currentIndex: 0,
          androidAudioSessionId: null,
        ),
      );
    }
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    position = request.position ?? Duration.zero;
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async => SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async => SetAndroidAudioAttributesResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    _finishTimer?.cancel();
    _finishTimer = null;
    await _events.close();
    return DisposeResponse();
  }
}

TtsChapterData _chapter({
  required int index,
  required int segments,
  String name = '第一章',
}) {
  return TtsChapterData(
    chapterIndex: index,
    chapterName: name,
    segments: [for (var i = 0; i < segments; i++) '第${i + 1}段测试文本。'],
    bookName: '朗读回归测试书',
    bookId: 'tts-regression',
  );
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late JustAudioPlatform originalPlatform;
  late _FakeJustAudioPlatform fake;
  late Directory tempDir;
  late TtsAudioHandler handler;

  setUp(() async {
    originalPlatform = JustAudioPlatform.instance;
    fake = _FakeJustAudioPlatform();
    JustAudioPlatform.instance = fake;
    tempDir = await Directory.systemTemp.createTemp('moyue_tts_regression_');
    handler = TtsAudioHandler(
      debugCacheDir: tempDir,
      debugSynthesize: (index, text, dir, {cancelled}) async {
        final f = File('${dir.path}/seg_$index.mp3');
        await f.writeAsBytes(const [0x49, 0x44, 0x33]);
        return f;
      },
      watchdogInterval: const Duration(milliseconds: 40),
    );
    handler.configureSource(SpeechSource.edge);
  });

  tearDown(() async {
    try {
      await handler.disposeHandler();
    } catch (_) {}
    JustAudioPlatform.instance = originalPlatform;
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  test('纯状态机：playing 残留 true 且回调丢失时，位置外推到句尾也必须放行推进', () {
    expect(
      shouldAdvanceSegment(
        desiredPlaying: true,
        pausedByUser: false,
        loadsInFlight: 0,
        advancing: false,
        processingState: ProcessingState.ready,
        duration: const Duration(seconds: 30),
        position: const Duration(seconds: 30),
        atSegmentEnd: false,
      ),
      isTrue,
      reason: '旧逻辑 if (playing && ps != completed) return 会在这里永久卡死',
    );
    expect(
      shouldAdvanceSegment(
        desiredPlaying: true,
        pausedByUser: false,
        loadsInFlight: 1,
        advancing: false,
        processingState: ProcessingState.completed,
        duration: const Duration(seconds: 30),
        position: const Duration(seconds: 30),
        atSegmentEnd: true,
      ),
      isFalse,
    );
    expect(
      shouldAdvanceSegment(
        desiredPlaying: true,
        pausedByUser: false,
        loadsInFlight: 0,
        advancing: false,
        processingState: ProcessingState.ready,
        duration: const Duration(seconds: 30),
        position: const Duration(seconds: 5),
        atSegmentEnd: false,
      ),
      isFalse,
    );
    expect(
      shouldAdvanceSegment(
        desiredPlaying: true,
        pausedByUser: true,
        loadsInFlight: 0,
        advancing: false,
        processingState: ProcessingState.completed,
        duration: const Duration(seconds: 30),
        position: const Duration(seconds: 30),
        atSegmentEnd: true,
      ),
      isFalse,
    );
  });

  test('自然播完必须真正向底层重新发 PlayRequest，连续多段不停读', () async {
    await handler.loadChapter(_chapter(index: 0, segments: 3), autoPlay: true);
    await _waitFor(
      () => fake.audibleLoads.length >= 3,
      timeout: const Duration(seconds: 2),
    );
    expect(
      fake.audibleLoads,
      containsAllInOrder([1, 2, 3]),
      reason: '每一段都要真正进入播放；只在 UI 上换下标不算',
    );
    expect(
      fake.playRequests,
      greaterThanOrEqualTo(3),
      reason: '每段换源后都要发一次真实 play；不能因 playing 标志残留被短路',
    );
    expect(
      fake.pauseRequests,
      greaterThanOrEqualTo(2),
      reason: '换源前先 pause 同步 Dart playing 与原生 playWhenReady',
    );
  });

  test('短段 completed 回调丢失：看门狗按位置外推到句尾推进，不永久停在第一段', () async {
    fake.dropCompleted = true;
    await handler.loadChapter(_chapter(index: 0, segments: 2), autoPlay: true);
    await _waitFor(
      () => fake.audibleLoads.length >= 2,
      timeout: const Duration(seconds: 2),
    );
    expect(fake.audibleLoads, containsAllInOrder([1, 2]));
    expect(handler.segmentIndex, greaterThanOrEqualTo(1));
  });

  test('后台换章期间 playing 不得瞬断为 false（保住前台服务与唤醒锁）', () async {
    final states = <PlaybackState>[];
    final sub = handler.playbackState.listen(states.add);
    addTearDown(sub.cancel);

    handler.chapterLoader = (delta) async {
      if (delta == 1) {
        return _chapter(index: 1, segments: 2, name: '第二章');
      }
      return null;
    };
    await handler.loadChapter(_chapter(index: 0, segments: 2), autoPlay: true);
    await _waitFor(
      () => handler.chapterIndex == 1 && fake.audibleLoads.length >= 3,
      timeout: const Duration(seconds: 2),
    );
    final beforePause = states.toList();
    final firstPlaying = beforePause.indexWhere((s) => s.playing);
    expect(firstPlaying, isNonNegative, reason: '应当开始播放过');
    final transientFalse = beforePause
        .skip(firstPlaying)
        .where((s) => !s.playing)
        .toList();
    expect(
      transientFalse,
      isEmpty,
      reason: '自动换章期间出现 playing:false 会让 audio_service 退出前台/释放唤醒锁',
    );
  });
}