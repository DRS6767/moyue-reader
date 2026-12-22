/// 「章级别名 + 整本逐章映射」：把对照从「抽查 5 处」升级到「每一章都有归宿」。
///
/// 【为什么需要这一层】
/// `chapter_compare.dart` 只做**抽样**：按比例取 5 个位置比标题，够判「这本书
/// 是不是挂错了」，但不够定位。用户真正的诉求是「第 37 章这个站是错的/缺的，
/// 换一个站补上」—— 抽样回答不了「第 37 章对应另一个站的哪一章」。
///
/// 参考实现：`ma6254/FictionDown`（Go）的 `matching.TitleAlias()` +
/// `download.go` 里的 `Tmap` 双路校对。它给每一章维护一串**跨站候选 URL**
/// （`Chapter.TURL`），抓失败就换下一条，直到全站用完才认输。这套东西比
/// 「同一地址重试两次」强的地方在于：**失败的粒度是章，不是整本**。
///
/// 本文件把它拆成三件可独立验证的事：
///   1. [cleanChapterTitle] / [titleAliases] —— 章名清洗与别名生成；
///   2. [aliasHit] —— 双向包含判定（FictionDown 的 `Name1 == Name2` /
///      `Contains` 两条，加上我们自己的字面重合兜底）；
///   3. [buildChapterMap] —— 整本逐章映射，本章第 i 章 → 权威源第 j 章。
///
/// 与参考实现的三处**有意不同**（它那三处是缺陷，不是特性）：
///   · `TitleAlias` 的多段正则 `^([第]?...)([^ （）\(\)]+).*$` 对
///     「第67章 第四层 上」返回空 —— 多段标题直接没有别名。这里保留整段。
///   · 它的清洗把 `。` 也删掉，于是「第3章 走。了」和「第3章 走了」混为一谈；
///     这里只删**分隔与装饰**标点，句读保留（正文标题里 `.` 多半是分隔符，
///     但 `。` 出现代表句子，删了会误合并）。
///   · 它按 `Name1 == Name2` 判等，**章号也算在串里**，于是「第12章 X」和
///     「第十二章 X」对不上。这里先用 [chapterOrdinal] 把章号归一，再比标题。
library;

import 'chapter_alias_native.dart';
import 'toc_reader.dart';

/// 括号补充说明：`（6万月票加更）` / `(END)` / `【第一更】`。
///
/// 这类尾巴是**发布备注**，不是标题的一部分。两个站对同一章，一个写了加更
/// 说明、一个没写，按原文比会判成「对不上」—— 误杀掉一整章。
final RegExp _kNoteInBrackets = RegExp(r'[（(【\[][^）)】\]]{0,40}[）)】\]]');

/// 章首序号：`第123章` / `第 123 节` / `第十二回` / `第3卷`，带可选分隔符。
final RegExp _kLeadingOrdinal = RegExp(
  r'^\s*第\s*[0-9０-９零一二三四五六七八九十百千万两]{1,12}\s*[章回节卷话篇集]\s*[、,，.。:：\-—\s]*',
);

/// 裸序号开头：`462 飞升` / `3~术魂契合度` / `12. 出发`。
final RegExp _kBareOrdinal = RegExp(r'^\s*[0-9]{1,6}\s*[、,，.。:：~～\-—\s]+');

/// 装饰性标点。**不含** `。？！` —— 那是句读，删了会把不同的句子合成一句。
final RegExp _kDecoration = RegExp(
  r'[\s\u3000•·、,，;；:：\-—_~～/\\|*#=+"“”‘’「」『』《》<>]',
);

/// 括号残留 / 括号备注本身：`（）()【】[]`。
final RegExp _kBracketCharsRe = RegExp(r'[（）()\[\]【】]');

/// 片段级内容校对按句读切分（`contentAgreement` 热路径）。
final RegExp _kSentenceSplitRe = RegExp(r'[。！？；\n]|\.{3,}|…+');

/// 章名清洗：剥发布备注 → 剥章首序号 → 剥装饰标点 → 压空格。
///
/// 返回**纯标题**（不含章号）。两站对同一章，只要纯标题一致就算对上，章号
/// 交给 [chapterOrdinal] 单独比 —— 它认得中文数字和全角数字。
String cleanChapterTitle(String s) {
  var t = s.replaceAll(_kNoteInBrackets, '');
  t = t.replaceFirst(_kLeadingOrdinal, '');
  t = t.replaceFirst(_kBareOrdinal, '');
  t = t.replaceAll(_kDecoration, '');
  // 全角括号残留（备注被删了一半的场合）
  t = t.replaceAll(_kBracketCharsRe, '');
  return t.trim();
}

/// 生成别名：纯标题 + 括号内的备注 + 原文（去重、去空、去掉与原文相同的）。
///
/// 别名不是给人看的，是给 [aliasHit] 用的：`（END）` 这种括号内容在有的站
/// 是「本章完」，在有的站是「大结局」，留着当别名能救回末章的对齐。
List<String> titleAliases(String s) {
  final out = <String>[];
  void add(String v) {
    final t = v.trim();
    if (t.isEmpty) return;
    if (t == s) return;
    if (out.contains(t)) return;
    out.add(t);
  }

  final cleaned = cleanChapterTitle(s);
  add(cleaned);

  // 括号内备注本身也当一条别名
  for (final m in _kNoteInBrackets.allMatches(s)) {
    add(m.group(0)!.replaceAll(_kBracketCharsRe, ''));
  }

  // 章号 + 纯标题之间常隔一个空格；有的站用 `-` `、`，把分隔也算一种别名，
  // 但不把「第12章」单独当别名（那会把全书 100 章都判成同一章）。
  // （`cleaned` 已在上面 add 过；旧实现这里又 clean 了一次、结果被 out 去重
  // 直接丢掉，纯属重复计算，现已去掉。）

  return out;
}

/// 两章的标题是否算同一章。
///
/// 判定顺序（命中即返回 true）：
///   1. 清洗后完全相等；
///   2. 一方包含另一方（FictionDown 的双向 `Contains`）—— 但要求被包含的
///      那一方至少 2 字，否则「上」「下」这种单字会把全书串起来；
///   3. 字面重合度：短串的字有 80% 出现在长串里，且长串不长于短串 3 倍。
///      这一条救「教廷的反应」vs「教廷反应」这种断字差异。
bool aliasHit(String a, String b) =>
    _aliasHitCleaned(cleanChapterTitle(a), cleanChapterTitle(b));

/// 已清洗标题的判定（`buildChapterMap` 预清洗后逐对复用，避免每对重复跑正则）。
bool _aliasHitCleaned(String x, String y) {
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;

  final short = x.length <= y.length ? x : y;
  final long = x.length <= y.length ? y : x;
  if (short.length >= 2 && long.contains(short)) {
    // 「上架感言」包含「上架」—— 2 字短串仍可能误命中，加一条：短串必须
    // 占长串的 40% 以上。上架感言(4)/上架(2) = 50%，还是会中，但真正需要
    // 拦的是「第 1 章 上」vs「第 1 章 上架感言」这种，靠 [buildChapterMap]
    // 的章号约束兜底，这里不重复设卡。
    if (short.length * 2 >= long.length || long.length - short.length <= 2) {
      return true;
    }
  }

  if (short.length < 3) return false;
  // 用 UTF-16 码元集合代替 `split('')` + 单字符 String 集合：旧实现对每个
  // 命中对都分配 2×(短串长度+长串长度) 个小字符串；码元集合与 `split('')`
  // 的「一个 UTF-16 码元一项」口径完全一致（重复字符仍按出现次数计入）。
  final longChars = long.codeUnits.toSet();
  var same = 0;
  for (final c in short.codeUnits) {
    if (longChars.contains(c)) same++;
  }
  return same / short.length >= 0.8 && long.length <= short.length * 3;
}

/// 整本逐章映射的结果。
class ChapterMap {
  const ChapterMap(this.pairs, {this.unmapped = const []});

  /// 本章下标（0 起）→ 权威源下标（0 起）。
  final Map<int, int> pairs;

  /// 没找到对应章的本章下标。这些章在权威源里没有对应项 —— 要么是本站
  /// 多出来的（抢先章 / 广告章），要么是标题被改写得太狠。
  final List<int> unmapped;

  int get aligned => pairs.length;

  /// 对齐率。低于 60% 说明两边根本不是同一本书，或者有一边目录整体错位。
  double ratio(int total) => total == 0 ? 0 : pairs.length / total;

  /// 权威源里有、但本站**没有对应章**的位置（0 起下标）。
  ///
  /// 这是「换源补章」真正需要的那张清单：用户看到「本站 500 章、原站 700 章」
  /// 只知道自己缺了 200 章；这里给出缺的是第 501~700 章。传入
  /// [authorityLength] 才能算出末尾那一批（映射表里没有它们，只能靠长度）。
  List<int> missingInAuthority(int authorityLength) {
    final taken = pairs.values.toSet();
    return [
      for (var j = 0; j < authorityLength; j++)
        if (!taken.contains(j)) j,
    ];
  }

  /// 把一串下标压成人话：「第 501~700 章」/「第 12、37、88 章」。
  static String describeMissing(List<int> idx, {int limit = 3}) {
    if (idx.isEmpty) return '';
    final runs = <String>[];
    var start = idx.first;
    var prev = idx.first;
    for (final x in idx.skip(1)) {
      if (x == prev + 1) {
        prev = x;
        continue;
      }
      runs.add(
        start == prev ? '第 ${start + 1} 章' : '第 ${start + 1}~${prev + 1} 章',
      );
      start = x;
      prev = x;
    }
    runs.add(
      start == prev ? '第 ${start + 1} 章' : '第 ${start + 1}~${prev + 1} 章',
    );
    if (runs.length <= limit) return runs.join('、');
    return '${runs.take(limit).join('、')} 等 ${runs.length} 段';
  }

  Map<String, dynamic> toJson() => {
    'aligned': pairs.length,
    'unmapped': unmapped.take(20).toList(),
  };
}

/// 把本章目录逐章对到权威源的目录上。
///
/// 为什么不能「按比例折算出下标就完事」：盗版站会多出「抢先章」「上架感言」，
/// 权威源会多出「番外」，两边**不是等长平移**。折算法在第 200 章之后误差会
/// 累积到十几章，映射全错，换源补章就补到别人身上去了。
///
/// 做法是「章号定位 + 窗口内标题核对」：
///   · 本章有章号、权威源同章号位置标题也对得上 → 直接锁死；
///   · 对不上 → 在 ±[window] 范围内找标题最像的（容忍一两条多出来的章）；
///   · 本章没章号（序章 / 番外）→ 按已建立的映射估算位置，再在窗口内找。
///
/// [window] 默认 4。设大只会变慢、不会变错（每一格都要标题过 [aliasHit]），
/// 但超过 8 就没有意义了 —— 那说明两边目录已经错位到不能用。
ChapterMap buildChapterMap(
  List<TocEntry> mine,
  List<String> authority, {
  int window = 4,
}) {
  // 章号识别由 Rust 批量算（原生不可用时自动回落 Dart 原实现）；
  // 原生映射只接已算好的章号。
  final ordinals = tocOrdinals([for (final e in mine) e.title]);

  // 原生优先：标题清洗 + 两轮映射在 Rust 里跑；失败/非 Android 回落原实现。
  final native = nativeChapterMap(
    mineTitles: [for (final e in mine) e.title],
    authority: authority,
    window: window,
    ordinals: ordinals,
  );
  if (native != null) {
    return ChapterMap(native.pairs, unmapped: native.unmapped);
  }

  final pairs = <int, int>{};
  final used = <int>{};
  final unmapped = <int>[];

  // 整本逐章对齐会做上千次 aliasHit（每对都要清洗两边标题）。标题清洗是
  // 好几次正则替换，这里一次性预清洗整张目录，之后只在纯标题上比较。
  final mineClean = [
    for (final e in mine) cleanChapterTitle(e.title),
  ];
  final authClean = [
    for (final t in authority) cleanChapterTitle(t),
  ];

  // 第一轮：有章号的章，按章号直接定位。这一步能锁死 90% 以上的章。
  final pending = <int>[];
  for (var i = 0; i < mine.length; i++) {
    final ord = ordinals[i];
    if (ord == null) {
      pending.add(i);
      continue;
    }
    var hit = -1;
    for (final d in const [0, -1, 1, -2, 2, -3, 3, -4, 4]) {
      final j = ord - 1 + d;
      if (j < 0 || j >= authority.length) continue;
      if (used.contains(j)) continue;
      if (_aliasHitCleaned(mineClean[i], authClean[j])) {
        hit = j;
        break;
      }
    }
    if (hit >= 0) {
      pairs[i] = hit;
      used.add(hit);
    } else {
      // 章号位置被占了或标题不像 —— 交给第二轮按标题找
      pending.add(i);
    }
  }

  // 第二轮：没章号的（序章/番外/卷首），按标题在**未占用**的位置里找。
  for (final i in pending) {
    var hit = -1;
    // 从已确定的邻居推断大致位置，先近后远
    final guess = _guessIndex(i, pairs, mine.length, authority.length);
    for (var d = 0; d <= window; d++) {
      for (final j in [guess + d, guess - d]) {
        if (j < 0 || j >= authority.length) continue;
        if (used.contains(j)) continue;
        if (_aliasHitCleaned(mineClean[i], authClean[j])) {
          hit = j;
          break;
        }
      }
      if (hit >= 0) break;
    }
    if (hit >= 0) {
      pairs[i] = hit;
      used.add(hit);
    } else {
      unmapped.add(i);
    }
  }

  return ChapterMap(pairs, unmapped: unmapped);
}

int _guessIndex(int i, Map<int, int> pairs, int mineLen, int authLen) {
  for (var d = 1; d <= 8; d++) {
    final prev = pairs[i - d];
    if (prev != null) return (prev + d).clamp(0, authLen - 1);
  }
  for (var d = 1; d <= 8; d++) {
    final next = pairs[i + d];
    if (next != null) return (next - d).clamp(0, authLen - 1);
  }
  // 没有邻居：按位置比例估
  return ((i / (mineLen == 0 ? 1 : mineLen)) * authLen).round().clamp(
    0,
    authLen == 0 ? 0 : authLen - 1,
  );
}

/// 片段级内容校对：本章抽到的正文，和另一路拿到的样本对得上多少。
///
/// 参考 `FictionDown` 的 `verify()`：把样本按句读切碎，逐片看是否出现在本章
/// 正文里，返回命中比例。低于 0.4 就换下一个源 —— 这条比「字数够不够」硬：
/// 挂错书的两章可能都有一千多字，但一句都对不上。
///
/// 与参考实现的两处修正：
///   · 它先把两边**整段拼成一个大串**再 `Contains`，于是短样本会被长正文
///     全量包含而恒返回 1.0；这里按片段逐条比，且要求片段 ≥[minFragment] 字。
///   · 它把 `[` `]` `!` `！` 当分隔符，英文书名/感叹句会被切得过碎；这里只
///     用句读级分隔符。
double contentAgreement(
  List<String> mine,
  List<String> sample, {
  int minFragment = 8,
}) {
  if (mine.isEmpty || sample.isEmpty) return 0;
  final body = mine.join('\n');
  if (body.isEmpty) return 0;

  final fragments = <String>[];
  for (final line in sample) {
    for (final f in line.split(_kSentenceSplitRe)) {
      final t = f.trim();
      if (t.length >= minFragment) fragments.add(t);
    }
  }
  if (fragments.isEmpty) return 0;

  var ok = 0;
  for (final f in fragments) {
    if (body.contains(f)) {
      ok++;
    } else {
      // 长片段常被站方加了「本章未完」之类的尾巴，退一步看前半
      final head = f.substring(0, (f.length * 0.6).ceil());
      if (head.length >= minFragment && body.contains(head)) ok++;
    }
  }
  return ok / fragments.length;
}
