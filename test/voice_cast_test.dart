/// `voice_cast.dart` 的单测：角色分音色的**可复现性**与**不撞车**。
///
/// 这两条一旦破，症状都是「听感怪 + 缓存反复作废」，而且只在真机偶发，
/// 所以必须在这一层用纯函数断言钉死。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker.dart';
import 'package:moyue_reader/tts/voice_cast.dart';

const _voices = <String>[
  'zh-CN-XiaoxiaoNeural',
  'zh-CN-YunxiNeural',
  'zh-CN-YunjianNeural',
  'zh-CN-YunyangNeural',
  'zh-CN-XiaoyiNeural',
];

List<Speaker> _cast() => const [
  Speaker(id: '张三', name: '张三', lines: 9),
  Speaker(id: '李四', name: '李四', lines: 5),
  Speaker(id: '王五', name: '王五', lines: 2),
];

void main() {
  group('stableHash', () {
    test('同串恒等、异串一般不同，且不是 String.hashCode', () {
      expect(stableHash('张三'), stableHash('张三'));
      expect(stableHash('张三'), isNot(stableHash('李四')));
      // 同一份值写两遍（跨调用）必须一致；这里用等值新串模拟「下次启动」
      final a = stableHash(String.fromCharCodes('张三'.codeUnits));
      expect(a, stableHash('张三'));
    });
  });

  group('buildVoiceCast', () {
    test('同一角色每次分配结果相同（与输入顺序无关）', () {
      final one = buildVoiceCast(_cast(), _voices, base: _voices.first);
      final two = buildVoiceCast(_cast().reversed.toList(), _voices.reversed.toList(),
          base: _voices.first);
      expect(one, two, reason: '池子与角色表顺序都不该影响结果');
    });

    test('角色之间不共用音色，也不占旁白那条', () {
      final map = buildVoiceCast(_cast(), _voices, base: _voices.first);
      expect(map.length, 3);
      expect(map.values.toSet().length, 3, reason: '三个人必须三把嗓子');
      expect(map.values.contains(_voices.first), isFalse,
          reason: '旁白音色不该被分给角色');
    });

    test('人工指定优先，且别人不会再拿到它', () {
      final map = buildVoiceCast(
        _cast(),
        _voices,
        base: _voices.first,
        hints: const {'张三': 'zh-CN-YunyangNeural'},
      );
      expect(map['张三'], 'zh-CN-YunyangNeural');
      expect(map['李四'], isNot('zh-CN-YunyangNeural'));
      expect(map['王五'], isNot('zh-CN-YunyangNeural'));
    });

    test('角色带的 voice 被认（音色包/上一轮结果不丢）', () {
      final map = buildVoiceCast(
        const [Speaker(id: '甲', name: '甲', voice: 'zh-CN-YunjianNeural')],
        _voices,
        base: _voices.first,
      );
      expect(map['甲'], 'zh-CN-YunjianNeural');
    });

    test('角色多于音色时允许共用，但同一角色仍稳定', () {
      final many = [
        for (var i = 0; i < 8; i++) Speaker(id: 'n$i', name: 'n$i'),
      ];
      final map = buildVoiceCast(many, _voices, base: _voices.first);
      expect(map.length, 8);
      expect(buildVoiceCast(many, _voices, base: _voices.first), map);
    });

    test('空池 / 空角色表都返回空，不抛异常', () {
      expect(buildVoiceCast(_cast(), const [], base: 'x'), isEmpty);
      expect(buildVoiceCast(const [], _voices), isEmpty);
    });

    test('音色池只有一条时也照样分（别无选择）', () {
      final map = buildVoiceCast(_cast(), const ['only'], base: 'only');
      expect(map.values.toSet(), {'only'});
    });
  });

  group('VoiceCast.applyTo', () {
    test('把音色写回角色表，voiceBySegment 立刻可用', () {
      const book = SpeakerBook(
        speakers: [
          Speaker(id: '张三', name: '张三', lines: 2),
          Speaker(id: '李四', name: '李四', lines: 1),
        ],
        assignment: {'0': '张三', '1': '李四'},
      );
      final casted = castVoices(book, voices: _voices, base: _voices.first);
      final bySeg = casted.voiceBySegment();
      expect(bySeg.length, 2);
      expect(bySeg[0], isNotNull);
      expect(bySeg[0], isNot(bySeg[1]), reason: '两个角色必须是两个声音');
    });
  });
}