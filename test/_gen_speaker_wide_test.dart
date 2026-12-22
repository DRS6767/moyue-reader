import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';

// 更宽的人名/动词/写法组合，尽量覆盖判据的每个分支。
const names = ['张三','李四','王五','赵六','林月','沈风','叶孤城','西门吹雪','陆小凤','花满楼','楚留香','苏蓉蓉'];
const verbs = ['说道','笑道','沉声道','低声道','反问道','叹道','冷笑道','喃喃自语','开口问道','解释道','回答道','接口道','轻声道','怒道','喝道','答道'];
const advs = ['冷冷','淡淡','缓缓','轻轻','默默','沉声','低声','忽然','顿时',''];

String gen(int seed) {
  final r = Random(seed);
  final sb = StringBuffer();
  final n = 20 + r.nextInt(80); // 20~100 段
  for (var i = 0; i < n; i++) {
    final kind = r.nextInt(12);
    final a = names[r.nextInt(names.length)];
    final b = names[r.nextInt(names.length)];
    final v = verbs[r.nextInt(verbs.length)];
    final adv = advs[r.nextInt(advs.length)];
    final line = ['嗯。','好。','我知道了。','走吧。','你是谁？','原来是故人。','第${r.nextInt(50)}句台词。'][r.nextInt(7)];
    switch (kind) {
      case 0: sb.write('\u3000\u3000“$line”$a$v。\n\n'); break;
      case 1: sb.write('\u3000\u3000$a$v：“$line”\n\n'); break;
      case 2: sb.write('\u3000\u3000$a：“$line”\n\n'); break;
      case 3: sb.write('\u3000\u3000$a$adv$v：“$line”\n\n'); break;
      case 4: sb.write('\u3000\u3000「$line」$a$v。\n\n'); break;
      case 5: sb.write('\u3000\u3000『$line』$a$v。\n\n'); break;
      case 6: sb.write('\u3000\u3000将军沉默片刻，$v：“$line”\n\n'); break;
      case 7: sb.write('\u3000\u3000$a推开门，看见$b站在桥上。\n\n'); break;
      case 8: sb.write('\u3000\u3000$a看着他，叹了一口气，转身走进了雨里。\n\n'); break;
      case 9: sb.write('\u3000\u3000“$line”\n\n'); break;
      case 10: sb.write('\u3000\u3000$a：“$line”$b$v：“$line”\n\n'); break;
      default: sb.write('\u3000\u3000窗外雨声渐大，烛火摇晃，$a沉默不语。\n\n'); break;
    }
  }
  return sb.toString();
}

void main() {
  test('gen wide speaker golden', () {
    final out = <Map<String, dynamic>>[];
    var totalNames = 0;
    for (var i = 0; i < 300; i++) {
      final text = gen(i);
      final ns = learnCandidateNamesForTest(text);
      totalNames += ns.length;
      out.add({'seed': i, 'text': text, 'names': ns});
    }
    File('tool/hanmap_rs/speaker_wide.json')
        .writeAsStringSync(const JsonEncoder().convert(out));
    print('wrote 300 wide samples, totalNames=$totalNames');
  });
}
