/// 整章音频拼接的回归测试。
///
/// 这里的字节都是**构造出来的**（不是录音），因为要验证的是帧解析与时间轴，
/// 不是音质：MPEG-2 Layer III / 24 kHz / 48 kbps 的帧长恒为 144 字节、
/// 每帧 576 采样 = 24 ms，正好可以拿来做精确断言。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/audio_concat.dart';

/// 造 [count] 帧 MPEG-2 Layer III（48 kbps / 24 kHz → 每帧 144 字节）。
Uint8List mp3(int count, {bool withXing = false}) {
  final b = Uint8List(count * 144);
  for (var i = 0; i < count; i++) {
    final o = i * 144;
    b[o] = 0xFF;
    b[o + 1] = 0xF3; // MPEG-2, Layer III
    b[o + 2] = 0x64; // brIndex=6 → 48 kbps，srIndex=1 → 24 kHz
    b[o + 3] = 0xC4;
  }
  if (withXing) {
    const tag = 'Xing';
    for (var i = 0; i < 4; i++) {
      b[36 + i] = tag.codeUnitAt(i);
    }
  }
  return b;
}

/// 造 [ms] 毫秒的 16 bit 单声道 WAV
Uint8List wav(int ms, {int sampleRate = 24000}) {
  final frames = sampleRate * ms ~/ 1000;
  return AudioConcat.buildWav(
    sampleRate: sampleRate,
    channels: 1,
    bitsPerSample: 16,
    pcm: Uint8List(frames * 2),
  );
}

void main() {
  group('MP3 帧解析', () {
    test('144 字节 / 24 kHz / 24 ms', () {
      final f = Mp3Frame.parse(mp3(1), 0)!;
      expect(f.length, 144);
      expect(f.sampleRate, 24000);
      expect(f.samplesPerFrame, 576);
      expect(f.durationMs, closeTo(24, 0.001));
      expect(f.isMetadata, isFalse);
    });

    test('Xing/Info 信息帧会被识别并跳过', () {
      final bytes = mp3(5, withXing: true);
      final all = <Mp3Frame>[];
      var i = 0;
      while (i + 4 <= bytes.length) {
        final f = Mp3Frame.parse(bytes, i);
        if (f == null) {
          i++;
          continue;
        }
        all.add(f);
        i = f.offset + f.length;
      }
      expect(all.length, 5);
      expect(all.first.isMetadata, isTrue, reason: '第一帧是编码器信息帧');
      final audio = AudioConcat.mp3Frames(bytes);
      expect(audio.length, 4, reason: '信息帧不算音频');
      expect(AudioConcat.durationMsOf(bytes), 96, reason: '4 帧 × 24 ms');
    });

    test('垃圾字节不会让扫描器错位', () {
      final junk = Uint8List.fromList([0, 1, 2, 3, 4, 5]);
      final bytes = Uint8List.fromList([...junk, ...mp3(3)]);
      expect(AudioConcat.mp3Frames(bytes).length, 3);
      expect(AudioConcat.durationMsOf(bytes), 72);
    });
  });

  group('WAV', () {
    test('头里写的数据长度与实际一致', () {
      final bytes = wav(1000);
      final info = AudioConcat.parseWav(bytes)!;
      expect(info.sampleRate, 24000);
      expect(info.channels, 1);
      expect(info.bitsPerSample, 16);
      expect(info.durationMs, 1000);
      expect(info.dataOffset + info.dataLength, bytes.length);
    });

    test('非 WAV 返回 null', () {
      expect(AudioConcat.parseWav(mp3(1)), isNull);
    });
  });

  group('整章拼接', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('moyue_audio'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('MP3：时间轴按帧累计，段落下标可以跳号', () async {
      final parts = <({int segment, File file})>[];
      for (final (i, seg) in [(0, 0), (1, 2), (2, 5)]) {
        final f = File('${dir.path}/p$i.mp3')..writeAsBytesSync(mp3(10));
        parts.add((segment: seg, file: f));
      }
      final out = File('${dir.path}/chapter.mp3');
      final build = await ChapterAudioBuilder.build(parts: parts, output: out);
      final t = build.track;

      expect(t.format, AudioContainer.mp3);
      expect(t.sampleRate, 24000);
      expect(t.totalMs, 720); // 3 × 10 帧 × 24 ms
      expect(t.spans.map((s) => s.segment).toList(), [0, 2, 5]);
      expect(t.spans.map((s) => s.startMs).toList(), [0, 240, 480]);
      expect(t.spans.map((s) => s.durationMs).toList(), [240, 240, 240]);

      // 位置 → 句子
      expect(t.segmentAt(0), 0);
      expect(t.segmentAt(239), 0);
      expect(t.segmentAt(240), 2);
      expect(t.segmentAt(479), 2);
      expect(t.segmentAt(480), 5);
      expect(t.segmentAt(99999), 5, reason: '越界时停在最后一句');

      // 拼出来的文件能被重新解析：3 段 × 10 帧
      final merged = out.readAsBytesSync();
      expect(AudioConcat.mp3Frames(merged).length, 30);
      expect(merged.length, 30 * 144);
    });

    test('MP3：跳过每段的信息帧，不额外制造静音', () async {
      final parts = <({int segment, File file})>[
        (segment: 0, file: File('${dir.path}/a.mp3')..writeAsBytesSync(mp3(5, withXing: true))),
        (segment: 1, file: File('${dir.path}/b.mp3')..writeAsBytesSync(mp3(5, withXing: true))),
      ];
      final build = await ChapterAudioBuilder.build(
        parts: parts,
        output: File('${dir.path}/c.mp3'),
      );
      expect(build.track.totalMs, 8 * 24);
      expect(build.track.spans[1].startMs, 4 * 24);
    });

    test('WAV：重写头，时长等于两段之和', () async {
      final parts = <({int segment, File file})>[
        (segment: 0, file: File('${dir.path}/a.wav')..writeAsBytesSync(wav(500))),
        (segment: 1, file: File('${dir.path}/b.wav')..writeAsBytesSync(wav(750))),
      ];
      final build = await ChapterAudioBuilder.build(
        parts: parts,
        output: File('${dir.path}/c.wav'),
      );
      final t = build.track;
      expect(t.format, AudioContainer.wav);
      expect(t.totalMs, 1250);
      expect(t.spans[1].startMs, 500);

      final merged = File(t.path).readAsBytesSync();
      final info = AudioConcat.parseWav(merged)!;
      expect(info.durationMs, 1250);
      expect(merged.length, 44 + info.dataLength);
    });

    test('WAV：采样率不一致直接报错，而不是拼出怪声', () async {
      final parts = <({int segment, File file})>[
        (segment: 0, file: File('${dir.path}/a.wav')..writeAsBytesSync(wav(200))),
        (
          segment: 1,
          file: File('${dir.path}/b.wav')
            ..writeAsBytesSync(wav(200, sampleRate: 16000)),
        ),
      ];
      expect(
        () => ChapterAudioBuilder.build(
          parts: parts,
          output: File('${dir.path}/c.wav'),
        ),
        throwsA(isA<AudioConcatException>()),
      );
    });
  });

  group('缓存清单', () {
    test('toJson / fromJson 往返', () {
      const track = ChapterAudioTrack(
        path: '/tmp/a.mp3',
        format: AudioContainer.mp3,
        sampleRate: 24000,
        totalMs: 5000,
        bytes: 1000,
        spans: [
          SegmentSpan(segment: 0, startMs: 0, durationMs: 2000),
          SegmentSpan(segment: 3, startMs: 2000, durationMs: 3000),
        ],
      );
      final back = ChapterAudioTrack.fromJson(track.toJson(), '/tmp/a.mp3')!;
      expect(back.totalMs, 5000);
      expect(back.spans.length, 2);
      expect(back.segmentAt(2500), 3);
      expect(back.format, AudioContainer.mp3);
    });

    test('清单内容损坏时返回 null（当作没有缓存）', () {
      expect(ChapterAudioTrack.fromJson({'format': 'ogg'}, '/x'), isNull);
      expect(
        ChapterAudioTrack.fromJson({'format': 'mp3', 'spans': []}, '/x'),
        isNull,
      );
    });
  });
}
