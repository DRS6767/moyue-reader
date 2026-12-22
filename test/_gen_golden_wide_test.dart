// 生成「宽覆盖」golden，用于 Rust↔Dart 繁简转换的更严格等价性验证。
//
// 产物：tool/hanmap_rs/golden/golden_wide.json
// 跑法：flutter test test/_gen_golden_wide_test.dart
//
// 覆盖策略（只产样本，不改任何生产代码）：
//   1. UTF-8 字节宽度覆盖：单字符真实最大 4 字节（U+10FFFF），
//      故覆盖 1/2/3/4 字节字符，并用短串凑出 1~8 字节总长度；
//      扩展 B 区（U+20000 𠀀 … U+2A6A5 𪚥）系统性抽样 +
//      “在词表里出现过的扩展 B 字”全收。
//   2. 全角标点、emoji（U+1F600 等非 BMP）、纯 ASCII、空串、30k 超长段落。
//   3. 词组键 100% 覆盖：t2s_data / s2t_data 里**每一条词组的键**都当一条样本。
//      （顺带把每条单字键也当样本，扩大单字覆盖率。）
//   4. ≥500 条随机混排（按 runes 取字，绝不切断代理对）。
//
// 期望值全部由 Dart 的 T2S.convert / S2T.convert 产出。
// 注意：S2T 没有 mayContain，s2tMay 用 (convert(s) != s) 近似，
//       verify 里**不对 s2tMay 做严格断言**（Dart 非 BMP 保守处理，已知差异）。
//       t2sMay 用 T2S.mayContain，可严格断言。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/t2s.dart';
import 'package:moyue_reader/core/s2t.dart';
import 'package:moyue_reader/core/t2s_data.dart';
import 'package:moyue_reader/core/s2t_data.dart';

/// 与 HanMap._parse 完全一致，用于从词表常量里取出所有键。
Map<String, String> _parse(String raw) {
  final out = <String, String>{};
  if (raw.isEmpty) return out;
  var start = 0;
  final n = raw.length;
  for (var i = 0; i <= n; i++) {
    if (i == n || raw.codeUnitAt(i) == 0x2C) {
      final colon = raw.indexOf(':', start);
      if (colon > start && colon < i - 1) {
        out[raw.substring(start, colon)] = raw.substring(colon + 1, i);
      }
      start = i + 1;
    }
  }
  return out;
}

void main() {
  test('gen wide golden for rust parity', () async {
    T2S.warmUp();
    S2T.warmUp();

    final samples = <String>[];
    void add(String s) => samples.add(s);

    // ---- 0. 空串 / 纯 ASCII / 纯空白 ----
    add('');
    add(' ');
    add('   \t\n');
    add('hello world 123');
    add('The quick brown fox jumps over the lazy dog. 0123456789');
    add('a');
    add('~!@#\$%^&*()_+-=[]{}|;:"<>,.?/');

    // ---- 1. UTF-8 字节宽度：1/2/3/4 字节单字符抽样 ----
    // 1 字节：U+0000..U+007F
    for (var cp = 0x20; cp <= 0x7E; cp += 7) {
      add(String.fromCharCode(cp));
    }
    // 2 字节：U+0080..U+07FF（拉丁补充、希腊、西里尔）
    for (var cp = 0xA0; cp <= 0x7FF; cp += 37) {
      add(String.fromCharCode(cp));
    }
    // 3 字节：U+0800..U+FFFF（CJK 统一表意、全角标点等）
    for (var cp = 0x4E00; cp <= 0x9FFF; cp += 53) {
      add(String.fromCharCode(cp));
    }
    // 4 字节：U+10000..U+10FFFF（扩展 B 区等）
    for (var cp = 0x10000; cp <= 0x10FFFF; cp += 4099) {
      add(String.fromCharCode(cp));
    }

    // 用短串显式覆盖「总 UTF-8 字节长度 1~8」的样本
    for (var total = 1; total <= 8; total++) {
      // 用 ASCII 'a' 恰好凑 total 字节；再混入一个多字节字
      add('a' * total);
    }
    add('a'); // 1
    add('é'); // 2
    add('中'); // 3
    add('😀'); // 4
    add('a中'); // 1+3=4
    add('a中b'); // 5
    add('中中'); // 6
    add('é中a'); // 2+3+1=6
    add('中😀'); // 3+4=7
    add('😀😀'); // 8

    // ---- 2. 全角标点 ----
    add('，。！？；：、（）【】《》「」『』〈〉～·…—－');
    add('＂＇｀＠＃＄％＾＆＊＋＝｜＼＜＞［］｛｝');
    add('“你来了。”李四说道：“这本书很好看！”');
    add('（一）《测试》；【重点】——正确。');
    add('１２３４５６７８９０ＡＢＣａｂｃ');

    // ---- 3. emoji / 非 BMP（U+1F600 等） ----
    for (final cp in [0x1F600, 0x1F601, 0x1F602, 0x1F603, 0x1F44D, 0x1F680, 0x1F1E8, 0x1F3FB]) {
      add(String.fromCharCode(cp));
    }
    add('😀😃😄😁😆');
    add('👨‍👩‍👧‍👦'); // ZWJ family
    add('👍🏽'); // skin tone
    add('🇨🇳🇺🇸'); // flags (regional indicators)
    add('文字😀混杂繁體𠀀');

    // ---- 4. 扩展 B 区抽样：𠀀(U+20000) … 𪚥(U+2A6A5) ----
    for (var cp = 0x20000; cp <= 0x2A6A5; cp += 1237) {
      add(String.fromCharCode(cp));
    }

    // ---- 5. 典型难点（一对多/锁定/生僻/混合繁简） ----
    add('乾隆皇帝下江南，乾坤未定。');
    add('他头发很长，干乾淨淨。');
    add('著名作家著称于世。');
    add('慰藉 蕴藉 狼藉');
    add('𧶧𠵾𡞱 扩展B区生僻字');
    add('台風來了，台灣的颱風假。');
    add('发 發 髮 干 幹 乾 只 隻 里 裡');
    add('简体正文夹杂繁体字：這個東西很好。');
    add('繁体正文夹杂简体：这个东西很好。');
    add('著錄 著譯 土著 顯著 卓著');
    add('皇后 之後 后来');

    // ---- 6. 词组键 100% 覆盖（t2s + s2t），顺带单字键 ----
    final t2sPhrases = _parse(kT2SPhrases);
    final s2tPhrases = _parse(kS2TPhrases);
    final t2sChars = _parse(kT2SChars);
    final s2tChars = _parse(kS2TChars);
    for (final k in t2sPhrases.keys) {
      add(k);
    }
    for (final k in s2tPhrases.keys) {
      add(k);
    }
    for (final k in t2sChars.keys) {
      add(k);
    }
    for (final k in s2tChars.keys) {
      add(k);
    }
    // 词表里出现过的扩展 B 字全部补采（词组/单字键里含非 BMP 的）
    final extBSeen = <int>{};
    for (final k in [
      ...t2sPhrases.keys,
      ...s2tPhrases.keys,
      ...t2sChars.keys,
      ...s2tChars.keys,
    ]) {
      for (final r in k.runes) {
        if (r > 0xFFFF) extBSeen.add(r);
      }
    }
    for (final cp in extBSeen) {
      add(String.fromCharCode(cp));
    }

    // ---- 7. 30k 超长段落 ----
    final seedPara = '第1章 測試章節標題\r\n'
        '這是繁體中文的正文內容，用于验证本地导入解析是否正确。'
        '乾隆皇帝下江南，乾坤未定；他头发很长，干乾淨淨。'
        '“你来了。”李四说道：“這個東西很好！”'
        '简体夹杂：这个东西很好，台风来了。'
        '生僻字：𧶧𠵾𡞱 。\r\n'
        '这是简体中文的正文内容，用于验证本地导入解析是否正确。'
        '著名作家著称于世，慰藉 蕴藉 狼藉。'
        'emoji😀和非BMP😃也不能切坏。\r\n';
    final longSb = StringBuffer();
    while (longSb.length < 30000) {
      longSb.write(seedPara);
    }
    final longText = longSb.toString();
    add(longText);
    print('30k 段落实际长度=${longText.length} (码点=${longText.runes.length})');

    // ---- 8. 随机混排 ≥500 条（按 runes 取字，绝不切断代理对） ----
    final pool = <int>{
      ...'的一是不了人我在有他这为之大来以个中上们到说国和地也子时道出而要于就下得可你年生自会那后能对着事其里所去行过家十用发天如然作方成者多日都三小军二无同么经法当起与好看学进种将还分此心前面又定见只主没公从'
          .runes,
      ...'繁體臺灣颱風乾淨頭髮乾隆乾坤著名慰藉狼藉著錄顯著'
          .runes,
      ...'𧶧𠵾𡞱𠀀𪚥'.runes,
      ...'😀😃😄👍🇨'.runes,
      ...'，。！？；：“”（）《》、'.runes,
      ...'abcdefXYZ0129 .,!?-_'.runes,
    }.toList();
    final rnd = Random(20261211);
    for (var i = 0; i < 600; i++) {
      final len = 1 + rnd.nextInt(200);
      final sb = StringBuffer();
      for (var j = 0; j < len; j++) {
        sb.writeCharCode(pool[rnd.nextInt(pool.length)]);
      }
      add(sb.toString());
    }

    // ---- 生成 golden ----
    final out = <Map<String, dynamic>>[];
    for (final s in samples) {
      final t2s = T2S.convert(s);
      final s2t = S2T.convert(s);
      out.add({
        'in': s,
        't2s': t2s,
        's2t': s2t,
        't2sChanged': !identical(t2s, s),
        's2tChanged': !identical(s2t, s),
        't2sMay': T2S.mayContain(s),
        's2tMay': S2T.convert(s) != s, // 近似，不做严格断言
        // 往返（锦上添花）：转换后再转回来，验证 Rust 组合行为与 Dart 一致
        'rtT2SofS2T': T2S.convert(s2t), // s2t 之后再 t2s
        'rtS2TofT2S': S2T.convert(t2s), // t2s 之后再 s2t
      });
    }

    final path = 'tool/hanmap_rs/golden/golden_wide.json';
    File(path).writeAsStringSync(jsonEncode(out));
    final bytes = File(path).lengthSync();
    final t2sCh = out.where((e) => e['t2sChanged'] == true).length;
    final s2tCh = out.where((e) => e['s2tChanged'] == true).length;
    print('golden_wide samples=${out.length} file bytes=$bytes '
        't2sChanged=$t2sCh s2tChanged=$s2tCh '
        'phraseKeys(t2s=${t2sPhrases.length},s2t=${s2tPhrases.length}) '
        'charKeys(t2s=${t2sChars.length},s2t=${s2tChars.length}) '
        'extBSeen=${extBSeen.length}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
