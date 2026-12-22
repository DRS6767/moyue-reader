/// 生成 `detectCast` 的端到端 golden，供 Rust 移植逐条比对。
///
/// 输出 `tool/hanmap_rs/speaker_golden.json`：每个样本记录完整 marks
/// （start/end/isDialog/speaker）+ speakers 表（id/lines）。Rust 侧只要
/// 这三项全等，行为就等价 —— 因为 `buildSpeakerBook` 的剩余部分（按语段
/// 汇总、切段）是纯算术，也一并搬，但它的正确性由 marks 保证。
///
/// 样本 = 现有单测的三段真实对话 + 一批随机合成章节（覆盖长章、纯旁白、
/// 引号不配对、单双引号混用、称呼类、拟声）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';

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

const _ch2 = '''
　　“你到底想说什么？”
　　“我想说的，你早就知道了。”
　　“我不知道。”
　　“那你现在知道了。”
''';

const _ch3 = '''
　　天色渐暗，风从窗缝里钻进来。张三合上书，站起身走到窗边。
　　远处的灯一盏一盏亮起来，街上的人陆续回家去了。
''';

/// 引号不配对、单双引号混用、称呼类、拟声都塞进来。
const _edge = '''
第9章 夜谈

　　将军沉默良久，忽然开口：“此去凶险，你可知晓？”

　　少年拱手：“属下明白。”

　　“唉……”老者长叹一声，目光望向远方。

　　「你说什么？」她低声问道。

　　『我听不清。』他答道。

　　掌柜的搓着手，笑道：“客官里边请。”

　　门口的风铃叮当作响。“哈！”有人笑了一声。
''';

String makeChapter(int seed) {
  final r = Random(seed);
  const narr = [
    '夜色渐深，山风从窗缝里钻进来，吹得烛火摇摇晃晃。',
    '他握紧了手中的剑，指节因为用力而泛白。',
    '远处传来一阵马蹄声，由远及近，像是踏在人的心上。',
    '掌柜的抬起头，目光在两人身上来回打量了几遍，才缓缓开口。',
    '窗外的雨越下越大，打在青石板上，溅起细碎的水花。',
    '她低着头，手指无意识地绞着衣角，嘴唇动了动，却没有出声。',
  ];
  const names = ['张三', '李四', '王五', '赵六', '林月', '沈风'];
  const verbs = ['说道', '笑道', '沉声道', '低声道', '反问道', '叹道'];
  final sb = StringBuffer();
  while (sb.length < 1500) {
    final roll = r.nextInt(10);
    if (roll < 5) {
      sb.write('\u3000\u3000${narr[r.nextInt(narr.length)]}\n\n');
    } else {
      final who = names[r.nextInt(names.length)];
      final v = verbs[r.nextInt(verbs.length)];
      final line = '第${r.nextInt(99)}句话，你可听清楚了？';
      switch (r.nextInt(3)) {
        case 0:
          sb.write('\u3000\u3000“$line”$who$v。\n\n');
          break;
        case 1:
          sb.write('\u3000\u3000$who$v：“$line”\n\n');
          break;
        default:
          sb.write('\u3000\u3000$who：“$line”\n\n');
      }
    }
  }
  return sb.toString();
}

Map<String, dynamic> dump(String text) {
  final d = detectCast(text);
  return {
    'text': text,
    'names': learnCandidateNamesForTest(text),
    'marks': [
      for (final m in d.marks)
        {
          's': m.start,
          'e': m.end,
          'd': m.isDialog,
          if (m.speaker != null) 'sp': m.speaker,
        }
    ],
    'speakers': [
      for (final s in d.speakers) {'id': s.id, 'lines': s.lines}
    ],
  };
}

void main() {
  test('gen speaker golden', () {
    final samples = <Map<String, dynamic>>[
      {'name': 'ch1', ...dump(_ch1)},
      {'name': 'ch2', ...dump(_ch2)},
      {'name': 'ch3', ...dump(_ch3)},
      {'name': 'edge', ...dump(_edge)},
      for (var i = 0; i < 6; i++)
        {'name': 'rand$i', ...dump(makeChapter(i))},
    ];
    var totalMarks = 0;
    var totalSpeakers = 0;
    for (final s in samples) {
      totalMarks += (s['marks'] as List).length;
      totalSpeakers += (s['speakers'] as List).length;
    }
    File('tool/hanmap_rs/speaker_golden.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(samples));
    // ignore: avoid_print
    print('wrote ${samples.length} samples, marks=$totalMarks, speakers=$totalSpeakers');
  });
}