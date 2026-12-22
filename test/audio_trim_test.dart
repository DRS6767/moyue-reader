import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/audio_concat.dart';

/// 造一段 16 位单声道 WAV：[lead] 静音 + [loud] 有声 + [tail] 静音。
Uint8List _wav(int lead, int loud, int tail, {int rate = 24000, int amp = 20000}) {
  final total = lead + loud + tail;
  final pcm = Uint8List(total * 2);
  final d = ByteData.view(pcm.buffer);
  for (var i = 0; i < total; i++) {
    final v = i >= lead && i < lead + loud ? amp : 0;
    d.setInt16(i * 2, v, Endian.little);
  }
  return AudioConcat.buildWav(
    sampleRate: rate,
    channels: 1,
    bitsPerSample: 16,
    pcm: pcm,
  );
}

/// 造 N 个 MP3 帧：24kHz / 48kbps / MPEG-2 Layer III，每帧 144 字节 24ms。
Uint8List _mp3Frames(int silent, int real) {
  const frameLen = 144;
  final n = silent + real;
  final b = Uint8List(n * frameLen);
  for (var i = 0; i < n; i++) {
    final o = i * frameLen;
    b[o] = 0xFF;
    b[o + 1] = 0xF3; // MPEG-2 / Layer III
    b[o + 2] = 0x64; // 码率表下标 6 = 48 kbps，采样率下标 1 = 24 kHz
    b[o + 3] = 0x00;
    if (i >= silent) {
      // 有声帧：字节分布散开，零字节占比为 0
      for (var k = 4; k < frameLen; k++) {
        b[o + k] = 0xFF;
      }
    }
  }
  return b;
}

void main() {
  group('WAV 静音裁剪', () {
    test('句首留 24ms、句尾留 72ms，中间一个字都不动', () {
      final bytes = _wav(2400, 24000, 2400); // 100ms + 1s + 100ms
      final info = AudioConcat.parseWav(bytes)!;
      final (start, len) = AudioConcat.trimWavSilence(bytes, info);
      // 24000Hz：24ms = 576 帧，72ms = 1728 帧，每帧 2 字节
      expect(start, (2400 - 576) * 2);
      expect(len, ((2401 + 23999 + 1728) - (2400 - 576)) * 2);
      // 剪掉的应该接近两头那 100ms 静音的总和，而不是把句子剪短
      expect(len, lessThan(info.dataLength));
    });

    test('整段静音原样返回（纯标点句不能剪成 0 字节）', () {
      final bytes = _wav(0, 0, 4800);
      final info = AudioConcat.parseWav(bytes)!;
      expect(AudioConcat.trimWavSilence(bytes, info), (0, info.dataLength));
    });

    test('两侧最多剪 40%：长停顿是真的停顿，不能吃掉整句', () {
      final bytes = _wav(14000, 1, 14000);
      final info = AudioConcat.parseWav(bytes)!;
      final (start, len) = AudioConcat.trimWavSilence(bytes, info);
      final frames = info.dataLength ~/ 2;
      expect(start ~/ 2, lessThanOrEqualTo(frames * 4 ~/ 10));
      expect(len ~/ 2, lessThanOrEqualTo(frames));
      expect(len, greaterThan(0));
    });

    test('立体声里只有一声道有声，不算静音', () {
      const rate = 24000;
      final pcm = Uint8List(3000 * 4);
      final d = ByteData.view(pcm.buffer);
      for (var i = 0; i < 3000; i++) {
        // 左声道一直安静，右声道中间 1000 帧有声
        final v = i >= 1000 && i < 2000 ? 18000 : 0;
        d.setInt16(i * 4, 0, Endian.little);
        d.setInt16(i * 4 + 2, v, Endian.little);
      }
      final bytes = AudioConcat.buildWav(
        sampleRate: rate,
        channels: 2,
        bitsPerSample: 16,
        pcm: pcm,
      );
      final info = AudioConcat.parseWav(bytes)!;
      final (start, len) = AudioConcat.trimWavSilence(bytes, info);
      expect(start, (1000 - 576) * 4);
      // 尾部的 72ms 余量比这段音频剩下的还长，只能留到文件尾
      expect(len, (3000 - (1000 - 576)) * 4);
    });
  });

  group('MP3 静音裁剪', () {
    test('句首句尾的连续静音帧被去掉，有声帧全部保留', () {
      final bytes = _mp3Frames(10, 20);
      final frames = AudioConcat.mp3Frames(bytes);
      expect(frames.length, 30);
      final (start, end) = AudioConcat.trimMp3Silence(bytes, frames);
      // 句首留 1 帧、句尾留 3 帧
      expect(start, 9);
      expect(end, 30);
    });

    test('边界只有 1 帧静音时不动手（可能是弱起音）', () {
      final bytes = _mp3Frames(1, 20);
      final frames = AudioConcat.mp3Frames(bytes);
      expect(AudioConcat.trimMp3Silence(bytes, frames), (0, frames.length));
    });

    test('整段静音原样返回', () {
      final bytes = _mp3Frames(12, 0);
      final frames = AudioConcat.mp3Frames(bytes);
      expect(AudioConcat.trimMp3Silence(bytes, frames), (0, frames.length));
    });

    test('太短的段落不碰', () {
      final bytes = _mp3Frames(3, 1);
      final frames = AudioConcat.mp3Frames(bytes);
      expect(AudioConcat.trimMp3Silence(bytes, frames), (0, frames.length));
    });
  });

  group('拼接后时间轴', () {
    test('两段拼起来：起点相接、总长等于各段之和', () async {
      final dir = await Directory.systemTemp.createTemp('concat_test');
      addTearDown(() => dir.delete(recursive: true));
      final a = File('${dir.path}/a.mp3');
      final b = File('${dir.path}/b.mp3');
      await a.writeAsBytes(_mp3Frames(5, 20));
      await b.writeAsBytes(_mp3Frames(5, 20));
      final out = File('${dir.path}/out.mp3');

      final build = await ChapterAudioBuilder.build(
        parts: [(segment: 0, file: a), (segment: 1, file: b)],
        output: out,
      );
      final track = build.track;
      expect(track.spans.length, 2);
      expect(track.spans.first.startMs, 0);
      // 剪过之后每段 = 1 帧余量 + 20 帧有声 = 21 帧 × 24ms
      expect(track.spans.first.durationMs, 21 * 24);
      expect(track.spans[1].startMs, track.spans.first.endMs);
      expect(track.totalMs, track.spans.first.durationMs * 2);
      expect(track.totalMs, lessThan(50 * 24));
      // 时间轴里的句子下标要能反查回去
      expect(track.segmentAt(0), 0);
      expect(track.segmentAt(track.spans[1].startMs), 1);
    });
  });
}
