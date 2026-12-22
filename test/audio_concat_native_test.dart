/// 听书音频拼接原生绑定的回落/采用路径回归。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/audio_concat.dart';
import 'package:moyue_reader/tts/audio_concat_native.dart';

Uint8List _wav(int ms, {int sampleRate = 24000}) {
  final frames = sampleRate * ms ~/ 1000;
  return AudioConcat.buildWav(
    sampleRate: sampleRate,
    channels: 1,
    bitsPerSample: 16,
    pcm: Uint8List(frames * 2),
  );
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('moyue_audio_native_');
    debugAudioConcatOverride = null;
  });

  tearDown(() {
    debugAudioConcatOverride = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  List<({int segment, File file})> parts() => [
    (segment: 0, file: File('${dir.path}/a.wav')..writeAsBytesSync(_wav(120))),
    (segment: 3, file: File('${dir.path}/b.wav')..writeAsBytesSync(_wav(240))),
  ];

  test('非 Android 原生返回 null（走回落）', () {
    if (Platform.isAndroid) return;
    expect(nativeConcatWav([(segment: 0, bytes: _wav(60))]), isNull);
    expect(nativeConcatMp3([(segment: 0, bytes: Uint8List(10))]), isNull);
  });

  test('override 抛异常 → 回落 Dart，结果与基线一致', () async {
    final baseline = await ChapterAudioBuilder.build(
      parts: parts(),
      output: File('${dir.path}/base.wav'),
    );
    debugAudioConcatOverride = (_, {required wav}) => throw StateError('boom');
    final fallback = await ChapterAudioBuilder.build(
      parts: parts(),
      output: File('${dir.path}/fallback.wav'),
    );
    expect(fallback.track.totalMs, baseline.track.totalMs);
    expect(fallback.track.spans.length, baseline.track.spans.length);
    expect(
      File(fallback.track.path).readAsBytesSync(),
      File(baseline.track.path).readAsBytesSync(),
    );
  });

  test('override 返回 null → 回落 Dart 且异常文案保持', () async {
    debugAudioConcatOverride = (_, {required wav}) => null;
    final mixed = [
      (segment: 0, file: File('${dir.path}/x.wav')..writeAsBytesSync(_wav(60))),
      (
        segment: 1,
        file: File('${dir.path}/y.wav')
          ..writeAsBytesSync(_wav(60, sampleRate: 16000)),
      ),
    ];
    await expectLater(
      ChapterAudioBuilder.build(
        parts: mixed,
        output: File('${dir.path}/mix.wav'),
      ),
      throwsA(isA<AudioConcatException>()),
    );
  });

  test('override 返回合法结果 → 直接落盘并采用其 spans/totalMs', () async {
    List<({int segment, Uint8List bytes})>? seen;
    bool? seenWav;
    final audio = _wav(80);
    debugAudioConcatOverride = (p, {required wav}) {
      seen = p;
      seenWav = wav;
      return AudioConcatNativeResult(
        audio: audio,
        sampleRate: 24000,
        totalMs: 777,
        spans: const [
          (segment: 0, startMs: 0, durationMs: 111),
          (segment: 3, startMs: 111, durationMs: 666),
        ],
        mismatched: const [9],
      );
    };
    final build = await ChapterAudioBuilder.build(
      parts: parts(),
      output: File('${dir.path}/native.wav'),
    );
    expect(seenWav, isTrue);
    expect(seen!.map((e) => e.segment).toList(), [0, 3]);
    expect(seen![0].bytes.length, _wav(120).length);
    expect(build.track.totalMs, 777);
    expect(build.track.sampleRate, 24000);
    expect(build.track.spans.map((s) => s.startMs).toList(), [0, 111]);
    expect(build.track.mismatched, [9]);
    expect(build.segmentCount, 2);
    expect(File(build.track.path).readAsBytesSync(), audio);
    expect(build.track.bytes, audio.length);
  });
}