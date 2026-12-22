/// 生成 `lib/core/t2s_data.dart` 的繁→简词表（一次性脚本，产物已入库）。
///
/// 词表来自 OpenCC（Apache-2.0）：`TSCharacters.txt` + `TSPhrases.txt`。
///
/// 用法：
/// ```
/// git clone --depth 1 https://github.com/BYVoid/OpenCC.git <OpenCC 目录>
/// dart run tool/gen_t2s.dart <OpenCC 目录>/data/dictionary
/// ```
///
/// 注意：`dart run` 在 Flutter SDK 下可能撞上 Tooltip/Banner 的 switch 非穷尽
/// 错误（SDK 自带的 packages 在纯 Dart VM 下编译不过）。跑不了就改用等价脚本
/// （Python / Node 都行）—— **产物格式与下面 `_emit` 一致即可**，引擎正确性
/// 由 `test/t2s_test.dart` 保证，不依赖这个脚本能否运行。
///
/// 生成后再跑一次 `flutter test test/t2s_test.dart`，那里钉住了三条关键行为：
/// 著名/著作 不变成「着名」、乾隆/乾坤 不被「乾:干」误伤、藉 的一对多分流。
library;

import 'dart:io';

/// OpenCC 的 TS 表刻意不收的异体人称 / 异体字，只在本项目补。
const _patchChars = <String, String>{
  '妳': '你',
  '牠': '它',
  '祂': '他',
  '祢': '你',
  '甦': '苏',
  // 著：单字默认给「着」，再由下面的白名单把 著名/著作 那批挡回原文。
  '著': '着',
};

/// `著` 必须保持原字的高频词。这是 Copycopy 缺的那一层：
/// 它 `map['著'] = '着'` 且没有词组表，于是「著名」被转成「着名」。
const _keepPhrases = <String>[
  '著名', '著作', '著者', '著述', '著書', '著錄', '著譯',
  '論著', '原著', '名著', '巨著', '遺著', '專著', '譯著', '拙著',
  '顯著', '卓著', '昭著', '土著', '彰著',
];

/// `藉` 的一对多：借口类转「借」；慰藉 / 狼藉 保持。
const _patchPhrases = <String, String>{
  '藉口': '借口', '憑藉': '凭借', '藉此': '借此', '藉由': '借由',
  '藉故': '借故', '藉着': '借着', '藉機': '借机', '藉助': '借助',
  '慰藉': '慰藉', '狼藉': '狼藉', '蘊藉': '蕴藉',
};

Future<void> main(List<String> args) async {
  final dir = args.isNotEmpty ? args.first : null;
  if (dir == null) {
    stderr.writeln('用法：dart run tool/gen_t2s.dart <OpenCC>/data/dictionary');
    exitCode = 2;
    return;
  }

  final chars = <String, String>{};
  for (final row in _load('$dir/TSCharacters.txt')) {
    final k = row.$1;
    final v = row.$2;
    // 按**码点**判单字，不能按 `String.length`：扩展 B 区字（如 `𧶧`）
    // 在 UTF-16 里是两个 code unit，`length == 1` 会把 66 个字整批漏掉——
    // 而它们恰恰是古籍 / 台版书里最容易撞上的生僻异体。
    if (k.runes.length != 1 || k == v) continue;
    chars[k] = v;
  }
  chars.addAll(_patchChars);

  // 词组表保留 `键:键` 形式的锁定条目 —— 值为原文即「不转换」，
  // 作用是挡住单字表的误转（乾坤 / 乾隆 / 著名 / 慰藉 全靠这一层）。
  final phrases = <String, String>{};
  for (final row in _load('$dir/TSPhrases.txt')) {
    final k = row.$1;
    if (k.length < 2) continue;
    phrases.putIfAbsent(k, () => row.$2);
  }
  for (final k in _keepPhrases) {
    phrases[k] = k;
  }
  phrases.addAll(_patchPhrases);

  final maxPhrase =
      phrases.keys.map((k) => k.length).reduce((a, b) => a > b ? a : b);
  final out = File('lib/core/t2s_data.dart');
  out.writeAsStringSync(_emit(chars, phrases, maxPhrase));

  final locked = phrases.entries.where((e) => e.key == e.value).length;
  stdout.writeln('chars ${chars.length} / phrases ${phrases.length} '
      '（锁定 $locked 条）/ maxPhrase $maxPhrase');
  stdout.writeln('→ ${out.path}');
}

/// 读 OpenCC 的 TSV。格式：`键<TAB>值1 值2 ...`，`#` 开头为注释，行尾可能 CRLF。
/// 多候选值时只取第一个 —— 我们要的是「最常用写法」，不是穷举。
Iterable<(String, String)> _load(String path) sync* {
  final f = File(path);
  if (!f.existsSync()) {
    throw StateError('找不到词表：$path');
  }
  for (final raw in f.readAsLinesSync()) {
    final line = raw.trimRight();
    if (line.isEmpty || line.startsWith('#')) continue;
    final tab = line.indexOf('\t');
    if (tab <= 0) continue;
    final key = line.substring(0, tab).trim();
    final vals = line.substring(tab + 1).trim().split(' ');
    if (key.isEmpty || vals.isEmpty || vals.first.isEmpty) continue;
    yield (key, vals.first);
  }
}

String _emit(
  Map<String, String> chars,
  Map<String, String> phrases,
  int maxPhrase,
) {
  const head = '''// 自动生成，勿手改。来源：OpenCC TSCharacters.txt / TSPhrases.txt（Apache-2.0）+ 本项目补丁。
//
// 三条设计约定，改动前务必读懂：
// 1. 单字表只放「转换后确实不同」的字。一对多字（如 台 / 乾）在 OpenCC 里本就分开处理，
//    不要为了「看起来全」把多音字塞进单字表 —— 那是 Copycopy 把「著名」写成「着名」的成因。
// 2. 词组表里 `键:键` 形式的条目是「锁定」：值等于原文即表示不转换，
//    作用是挡住单字表的误转（乾隆 / 乾坤 / 著名 / 慰藉 都靠这一层）。
//    引擎必须先查词组、再落到单字。
// 3. 手工补丁只补 OpenCC TS 表刻意不收录的：异体人称（妳牠祂）、以及「著」的多音分流。
//
// 重新生成：见 tool/gen_t2s.dart 顶部说明。
''';
  final c = chars.entries.map((e) => '${e.key}:${e.value}').join(',');
  final p = phrases.entries.map((e) => '${e.key}:${e.value}').join(',');
  return '$head'
      '\n/// 繁→简 单字表，`原:简` 以逗号分隔。\n'
      "const String kT2SChars =\n    '$c';\n"
      '\n/// 繁→简 词组表，`原:简` 以逗号分隔；最长 $maxPhrase 字，匹配优先于单字。\n'
      "const String kT2SPhrases =\n    '$p';\n"
      '\n/// 词组表最长词长。\n'
      'const int kT2SMaxPhrase = $maxPhrase;\n';
}