import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/audio_concat.dart';

// 造 CBR MPEG-2 24kHz 单声道 MP3 帧（144 字节/帧，576 采样=24ms）
Uint8List synthMp3(int frames) {
  final frameLen = 144;
  final b = Uint8List(frameLen * frames);
  for (var i = 0; i < frames; i++) {
    final o = i * frameLen;
    // MPEG-2 (version=10), Layer III (01), no CRC(1), bitrate idx, sr idx 22050? 需 mpeg2
    // 0xFF 0xFD: 11111111 111111 01(ver2) 11(layer3) 1(noCRC)
    b[o] = 0xFF; b[o+1] = 0xF3; // MPEG2 layer3
    b[o+2] = 0x64; // bitrate idx=6(48kbps @mpeg2?), sr idx=0(22050)? 
    b[o+3] = 0x00;
    for (var k = 4; k < frameLen; k++) b[o+k] = (i*7+k*13)&0xFF;
  }
  return b;
}

void main() {
  test('bench mp3Frames parse', () {
    final data = synthMp3(700); // ~700 帧 ≈ 一段
    print('bytes=${data.length}');
    var sw = Stopwatch()..start();
    var n = 0;
    for (var i = 0; i < 500; i++) { n = AudioConcat.mp3Frames(data).length; }
    sw.stop();
    print('[mp3Frames 500次 × ${data.length}B] ${sw.elapsedMilliseconds}ms (单次 ${sw.elapsedMicroseconds/500}µs, frames=$n)');
    // 整章 ~ 60 段
    sw..reset()..start();
    for (var i = 0; i < 60; i++) { AudioConcat.mp3Frames(data); }
    sw.stop();
    print('[整章 60 段] ${sw.elapsedMilliseconds}ms');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
