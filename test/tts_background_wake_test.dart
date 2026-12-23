import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/tts_audio_handler.dart';
import 'package:moyue_reader/tts/tts_service.dart';

class _IdleHandler extends TtsAudioHandler {
  bool playing = false;

  @override
  bool get isPlaying => playing;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('前台播放才刷新进度，退后台后 250ms 心跳必须停掉', () async {
    final binding = TestWidgetsFlutterBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final handler = _IdleHandler();
    final tts = TtsService.test(handler);
    addTearDown(tts.dispose);

    var notifications = 0;
    tts.addListener(() => notifications++);

    handler.playing = true;
    handler.playbackState.add(
      PlaybackState(
        playing: true,
        processingState: AudioProcessingState.ready,
        speed: 1.0,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));

    notifications = 0;
    await Future<void>.delayed(const Duration(milliseconds: 620));
    expect(
      notifications,
      greaterThanOrEqualTo(2),
      reason: '前台播放时进度心跳应该正常刷新界面',
    );

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    notifications = 0;
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(notifications, 0, reason: '退后台听书时不应再每 250ms 唤醒 Dart');

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(notifications, greaterThanOrEqualTo(1), reason: '回前台应立即补一帧');
    await Future<void>.delayed(const Duration(milliseconds: 560));
    expect(notifications, greaterThanOrEqualTo(3), reason: '回前台心跳应恢复');
  });
}