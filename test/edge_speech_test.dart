/// 在线语音（Edge 协议）的离线回归测试。
///
/// 全部是纯函数，不联网、不需要模拟器。真实联网合成请用
/// `dart run tool/edge_tts_probe.dart`。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_protocol.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/tts_service.dart';

void main() {
  group('SSML 构造', () {
    test('XML 特殊字符全部转义，避免注入破坏 SSML', () {
      expect(
        EdgeSpeechClient.escapeXml('A&B <b>"x"</b> \'y\''),
        'A&amp;B &lt;b&gt;&quot;x&quot;&lt;/b&gt; &apos;y&apos;',
      );
    });

    test('默认语速音调是 +0% / +0Hz，且带正确的命名空间', () {
      final s = EdgeSpeechClient.buildSsml(
        '你好',
        voice: 'zh-CN-XiaoxiaoNeural',
        locale: 'zh-CN',
      );
      expect(s, contains('xmlns="http://www.w3.org/2001/10/synthesis"'));
      expect(s, contains('xml:lang="zh-CN"'));
      expect(s, contains('name="zh-CN-XiaoxiaoNeural"'));
      expect(s, contains('rate="+0%"'));
      expect(s, contains('pitch="+0Hz"'));
    });

    test('倍速与音调映射进 prosody', () {
      final p = EdgeSpeechClient.prosody(2.0, 0.5);
      expect(p.rateText, '+100%');
      // v1.17.3 起音调系数 20 → 60，降低幅度明显变大
      expect(p.pitchText, '-30Hz');
      final s = EdgeSpeechClient.buildSsml(
        '文本',
        voice: 'zh-CN-YunxiNeural',
        locale: 'zh-CN',
        rate: 2.0,
        pitch: 0.5,
      );
      expect(s, contains('rate="+100%"'));
      expect(s, contains('pitch="-30Hz"'));
    });

    test('极速 4× 与两端音调都落在新的宽范围里', () {
      expect(EdgeSpeechClient.prosody(4.0, 1.0).rateText, '+300%');
      expect(EdgeSpeechClient.prosody(1.0, 0.2).pitchText, '-48Hz');
      expect(EdgeSpeechClient.prosody(1.0, 2.2).pitchText, '+72Hz');
    });

    test('超出范围的参数被夹住，不会生成服务端拒收的 SSML', () {
      expect(EdgeSpeechClient.prosody(0.1, 9.0).rate, -50);
      expect(EdgeSpeechClient.prosody(9.0, 0.1).rate, 300);
      expect(EdgeSpeechClient.prosody(1.0, 9.0).pitch, 90);
      expect(EdgeSpeechClient.prosody(1.0, -9.0).pitch, -90);
    });

    test('正文里的尖括号被转义，音色名仍完整保留', () {
      final s = EdgeSpeechClient.buildSsml(
        '他说<你好>&再见',
        voice: 'zh-CN-XiaoxiaoNeural',
        locale: 'zh-CN',
      );
      expect(s, contains('他说&lt;你好&gt;&amp;再见'));
      expect(s, isNot(contains('<你好>')));
    });
  });

  group('音频二进制帧', () {
    Uint8List frame(String path, List<int> audio) {
      final header = utf8.encode('X-RequestId:abc\r\nPath:$path\r\n\r\n');
      return Uint8List.fromList([
        (header.length >> 8) & 0xff,
        header.length & 0xff,
        ...header,
        ...audio,
      ]);
    }

    test('正常解析出 Path 与 MP3 数据', () {
      final r = EdgeSpeechClient.parseAudioFrame(frame('audio', [0xff, 0xfb, 0x01]));
      expect(r.path, 'audio');
      expect(r.audio, [0xff, 0xfb, 0x01]);
    });

    test('非 audio 帧也能识别出 path，交给上层忽略', () {
      final r = EdgeSpeechClient.parseAudioFrame(frame('turn.start', [1, 2]));
      expect(r.path, 'turn.start');
    });

    test('长度不足 / 头部越界时抛可读异常', () {
      expect(
        () => EdgeSpeechClient.parseAudioFrame([1]),
        throwsA(isA<EdgeSpeechException>()),
      );
      expect(
        () => EdgeSpeechClient.parseAudioFrame([0, 99, 1, 2]),
        throwsA(isA<EdgeSpeechException>()),
      );
    });

    test('turn.end 文本帧能被识别', () {
      expect(
        EdgeSpeechClient.isTurnEndMessage('X-RequestId:x\r\nPath:turn.end\r\n\r\n'),
        isTrue,
      );
      expect(
        EdgeSpeechClient.isTurnEndMessage('Path:audio.metadata\r\n'),
        isFalse,
      );
    });
  });

  group('Sec-MS-GEC 时间校验和', () {
    test('同一 5 分钟窗口内结果稳定', () {
      final a = DateTime.utc(2026, 11, 10, 12, 2);
      final b = DateTime.utc(2026, 11, 10, 12, 4);
      expect(EdgeProtocol.timeProof(a), EdgeProtocol.timeProof(b));
    });

    test('跨 5 分钟窗口结果不同，格式是大写十六进制的两段', () {
      final a = DateTime.utc(2026, 11, 10, 12, 4, 59);
      final b = DateTime.utc(2026, 11, 10, 12, 5, 1);
      final p = EdgeProtocol.timeProof(a);
      expect(p, isNot(EdgeProtocol.timeProof(b)));
      expect(p, matches(RegExp(r'^[0-9A-F]+-[0-9A-F]+$')));
      expect(EdgeProtocol.version, startsWith('2-'));
    });
  });

  group('长文本切段', () {
    test('短段落合并成一个语段（v1.22.4 起不再一句一段）', () {
      final segs = splitForSpeech('第一句。第二句！第三句？');
      expect(segs, ['第一句。第二句！第三句？']);
    });

    test('无标点的超长段落按 180 字硬上限切开', () {
      final segs = splitForSpeech('啊' * 1350);
      expect(segs.length, 8);
      expect(segs[0].length, 180);
      expect(segs.last.length, 90);
      // 每段 XML 转义后都远低于服务端的 3500 字节上限
      for (final s in segs) {
        expect(utf8.encode(EdgeSpeechClient.escapeXml(s)).length, lessThan(3500));
      }
    });
  });

  test('内置中文音色至少两个，默认值在列表里', () {
    expect(kEdgeVoices.length, greaterThanOrEqualTo(2));
    expect(kEdgeVoices.any((v) => v.id == kDefaultEdgeVoice), isTrue);
  });
}
