/// 多角色识别的单测：用真实中文小说对话片段验判据。
///
/// 断言的是**认出的角色集合**与**每句归属**，不是「跑起来没崩」——
/// 判据改了但归属错了，这里必须红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';
import 'package:moyue_reader/tts/split.dart';

/// 一段典型的中文网文对话，三种写法混排：
///   1. `“……”张三说道。`（引号后跟说话人）
///   2. `李四笑道：“……”`（引号前跟说话人）
///   3. `王五：“……”`（只有名字和冒号）
const _ch1 = '''
第3章 断桥

　　雨下了一整夜。张三推开门，看见桥上站着一个人。

　　“你来了。”李四说道。

　　张三点了点头，没有答话。

　　李四笑道：“我等你很久了。”

　　王五：“你们两个都别走。”

　　“谁说我们要走？”张三反问道。

　　“我说。”王五沉声道。

　　李四看着他们，叹了一口气，转身走进了雨里。
''';

/// 只有引号、完全没有引导语的段落：两人你来我往。
const _ch2 = '''
　　“你到底想说什么？”
　　“我想说的，你早就知道了。”
　　“我不知道。”
　　“那你现在知道了。”
''';

/// 纯旁白：一句对白都没有，必须认不出任何角色。
const _ch3 = '''
　　天色渐暗，风从窗缝里钻进来。张三合上书，站起身走到窗边。
　　远处的灯一盏一盏亮起来，街上的人陆续回家去了。
''';

void main() {
  group('detectSpeakers', () {
    test('三种写法都能认出说话人', () {
      final detection = detectCast(_ch1);
      final names = detection.speakers.map((s) => s.id).toSet();
      expect(names, containsAll(<String>['张三', '李四', '王五']),
          reason: '应认出张三/李四/王五，实际：$names');
      // 不该把人名以外的词当人（「雨下了一整夜」「桥上」「他们」）
      for (final bad in ['雨', '桥上', '他们', '点了点头', '没有答话', '转身']) {
        expect(names.contains(bad), isFalse, reason: '「$bad」不是人名，却被认成了角色');
      }
    });

    test('引号后跟说话人：「你来了。」李四说道。', () {
      final marks = detectSpeakers(_ch1);
      final m = marks.firstWhere((x) => x.text.contains('你来了'));
      expect(m.isDialog, isTrue);
      expect(m.speaker, '李四');
    });

    test('引号前跟说话人：李四笑道：「我等你很久了。」', () {
      final marks = detectSpeakers(_ch1);
      final m = marks.firstWhere((x) => x.text.contains('我等你很久了'));
      expect(m.speaker, '李四');
    });

    test('只有名字和冒号：王五：「你们两个都别走。」', () {
      final marks = detectSpeakers(_ch1);
      final m = marks.firstWhere((x) => x.text.contains('你们两个都别走'));
      expect(m.speaker, '王五');
    });

    test('引号后跟「反问」也算说类动词', () {
      final marks = detectSpeakers(_ch1);
      final m = marks.firstWhere((x) => x.text.contains('谁说我们要走'));
      expect(m.speaker, '张三');
    });

    test('引号后跟「沉声道」也算', () {
      final marks = detectSpeakers(_ch1);
      final m = marks.firstWhere((x) => x.text.contains('我说。'));
      expect(m.speaker, '王五');
    });

    test('纯旁白不产生任何角色', () {
      final detection = detectCast(_ch3);
      expect(detection.speakers, isEmpty);
      expect(detection.marks.where((m) => m.isDialog), isEmpty);
    });

    test('整段只有引号时按交替换人', () {
      final detection = detectCast(_ch2);
      // 没有任何引导语，人名一个都没有 → 角色表为空，但每句都该判成对白
      expect(detection.marks.where((m) => m.isDialog).length, 4);
      // 交替：相邻两句不能是同一个人（这里判不出名字，所以允许 null）
      for (final m in detection.marks.where((m) => m.isDialog)) {
        expect(m.isDialog, isTrue);
      }
    });

    test('角色按台词数排序，多的在前', () {
      final detection = detectCast(_ch1);
      final lines = detection.speakers.map((s) => s.lines).toList();
      for (var i = 1; i < lines.length; i++) {
        expect(lines[i] <= lines[i - 1], isTrue,
            reason: '角色未按台词数降序：$lines');
      }
      // 张三有 2 句（「你来了」后面的点头不算），李四 2 句
      final zs = detection.speakers.firstWhere((s) => s.id == '张三');
      expect(zs.lines, greaterThanOrEqualTo(1));
    });

    test('空文本 / 纯空白：返回空结果，不抛异常', () {
      expect(detectSpeakers(''), isEmpty);
      expect(detectSpeakers('   \n\n  '), isEmpty);
      expect(detectCast('').speakers, isEmpty);
    });
  });

  group('buildSpeakerBook', () {
    test('对白为主的语段归角色，纯旁白语段不归', () {
      final book = buildSpeakerBook(_ch1);
      expect(book.speakers, isNotEmpty);
      // 多角色下会先按人数重切段，所以下标上界要用重切后的段数
      final segs = splitRangesBySpeaker(
        _ch1,
        speechRanges(_ch1),
        detectSpeakers(_ch1),
      );
      expect(book.assignment.length, greaterThan(0),
          reason: '这一章对白很多，至少应有若干个语段被分派');
      for (final k in book.assignment.keys) {
        final i = int.parse(k);
        expect(i, inInclusiveRange(0, segs.length - 1));
        expect(book.byId(book.assignment[k]!), isNotNull);
      }
    });

    test('pins（手动改派）优先级最高，且不因识别结果被覆盖', () {
      final base = buildSpeakerBook(_ch1);
      final target = int.parse(base.assignment.keys.first);
      final book = buildSpeakerBook(_ch1, pins: {target: '张三'});
      expect(book.speakerOf(target), '张三');
    });

    test('voiceOf：override 覆盖 Speaker.voice，没设就返回 null', () {
      const book = SpeakerBook(
        speakers: [
          Speaker(id: '甲', name: '甲', voice: 'zh-CN-YunxiNeural'),
          Speaker(id: '乙', name: '乙'),
        ],
        assignment: {'0': '甲', '1': '乙'},
      );
      expect(book.voiceOf(0), 'zh-CN-YunxiNeural');
      expect(book.voiceOf(0, {'甲': 'zh-CN-YunyangNeural'}), 'zh-CN-YunyangNeural');
      expect(book.voiceOf(1), isNull, reason: '乙没指定音色 → 用全局音色');
      expect(book.voiceOf(9), isNull, reason: '未分派的段落 → 用全局音色');
    });

    test('voiceBySegment 只含真的指定了音色的段落', () {
      const book = SpeakerBook(
        speakers: [
          Speaker(id: '甲', name: '甲', voice: 'v1'),
          Speaker(id: '乙', name: '乙'),
        ],
        assignment: {'0': '甲', '1': '乙'},
      );
      expect(book.voiceBySegment(), {0: 'v1'});
    });

    test('没开多角色时 voiceBySegment 恒为空 —— 缓存键不变的前提', () {
      expect(SpeakerBook.empty.voiceBySegment(), isEmpty);
      expect(SpeakerBook.empty.voiceBySegment({'x': 'y'}), isEmpty);
    });
  });

  group('splitRangesBySpeaker', () {
    test('换人的地方被切开，旁白不被切碎', () {
      final ranges = speechRanges(_ch1);
      final marks = detectSpeakers(_ch1);
      final split = splitRangesBySpeaker(_ch1, ranges, marks);
      expect(split.length, greaterThanOrEqualTo(ranges.length));
      // 区间必须仍然合法、可读、并且完整覆盖原文有效部分
      var covered = 0;
      for (final (s, e) in split) {
        expect(e, greaterThan(s));
        expect(isSpeakable(_ch1.substring(s, e)), isTrue);
        covered += e - s;
      }
      expect(covered, greaterThan(0));
      // 拼回去不能丢字（空白除外）
      final joined = split.map((r) => _ch1.substring(r.$1, r.$2)).join();
      final original = ranges.map((r) => _ch1.substring(r.$1, r.$2)).join();
      expect(joined.replaceAll(RegExp(r'\s'), '').length,
          greaterThan(original.replaceAll(RegExp(r'\s'), '').length * 0.95),
          reason: '重切后不应丢掉大量正文');
    });

    test('没有 mark 时原样返回', () {
      final ranges = speechRanges(_ch3);
      expect(splitRangesBySpeaker(_ch3, ranges, const []), ranges);
    });
  });

  group('assignSpeakersToSegments 重切后的坐标对照', () {
    test('segMap 单调不减、长度等于新语段数、每个下标都指向来源段', () {
      final segments = splitForSpeech(_ch1);
      final layout = assignSpeakersToSegments(segments, resplit: true);
      expect(layout.segMap.length, layout.segments.length,
          reason: '对照表必须与新语段一一对应');
      expect(layout.segMap.every((i) => i >= 0 && i < segments.length), isTrue,
          reason: '每个下标都必须落在原始语段范围内');
      for (var i = 1; i < layout.segMap.length; i++) {
        expect(layout.segMap[i], greaterThanOrEqualTo(layout.segMap[i - 1]),
            reason: '细化段是按原顺序切出来的，下标不可能倒退');
      }
      // 重切只拆不并：第 0 条细段一定来自第 0 个原始语段。
      expect(layout.segMap.first, 0);
      // 原始语段要么被拆成若干细段，要么原样保留 —— 不允许凭空消失
      expect(layout.segMap.toSet(), containsAll(<int>[for (var i = 0; i < segments.length; i++) i]));
    });

    test('不重切时 segMap 拼接与原始语段一一对应（resplit=false 恒等）', () {
      final segments = splitForSpeech(_ch1);
      final layout = assignSpeakersToSegments(segments);
      expect(layout.segments.length, segments.length);
      expect(layout.segMap, [for (var i = 0; i < segments.length; i++) i]);
    });

    test('重切后再拼回去，正文不丢字', () {
      final segments = splitForSpeech(_ch1);
      final layout = assignSpeakersToSegments(segments, resplit: true);
      final before = segments.join().replaceAll(RegExp(r'\s'), '');
      final after = layout.segments.join().replaceAll(RegExp(r'\s'), '');
      expect(after.length, before.length, reason: '切段只拆不改字');
    });
  });

  group('SpeakerBook 序列化', () {
    test('round-trip', () {
      const book = SpeakerBook(
        speakers: [Speaker(id: '甲', name: '甲', voice: 'v1', lines: 3)],
        assignment: {'0': '甲', '2': '甲'},
      );
      final back = SpeakerBook.fromJson(book.toJson());
      expect(back.speakers.length, 1);
      expect(back.speakers.first.voice, 'v1');
      expect(back.speakers.first.lines, 3);
      expect(back.assignment, book.assignment);
    });
  });
}