/// TXT 目录（章节标题）识别引擎。
///
/// 设计移植自 Lumi_Books（Apache-2.0）的 `util/parser/TxtTocRules.kt`。
/// 原来这里只有**一条**正则（`importer.dart` 的 `_chapterRe`），覆盖的是
/// 「第X章 / 序章 / Chapter N / 1~标题」这四种写法。实测下来缺口很硬：
///
///   * `12. 林中小屋`（阿拉伯数字 + 点号）—— 完全不认，整本书变一章
///   * `十二、晨光`（中文数字 + 顿号）—— 不认
///   * `第十二話 新しい朝`（日文「話」）—— 不认
///   * `제12장 아침`（韩文）—— 不认
///   * `【远行】` / `◆ 星光`（符号标题）—— 不认
///
/// 一旦一个都认不出来，落库就是「第 1 部分 / 第 2 部分 ……」一串 6000 字
/// 一块的碎片，目录直接消失，而用户看不出哪里错了。
///
/// Lumi 的做法值得照抄的三点：
///
/// 1. **规则是数据**：正则 + 示例 + 开关 + 顺序，不是散在代码里的 if。
///    新增一种写法 = 往表里加一行，不用改解析器。
/// 2. **强/弱分层**：`第X章`、`序章`、`Chapter N` 这类几乎不会误判的，单独
///    一轮先跑；`12. 标题`、`【标题】` 这类容易把正文吞进来的，只有当强
///    规则一个都认不出时才启用。两层都空才退到按字数切块。
/// 3. **间隔去重**（`_quality`）：两个真标题之间必然隔着正文。所以相邻两次
///    命中如果只隔几十个字，那是正文里提到「第三章」而不是标题 —— 这种
///    近距命中要单独计数，命中数不足以压倒近距命中时，这条规则不可信。
library;

import 'toc_native.dart';

/// 标题在目录里的角色。
enum TocRole {
  /// 章：会切出一章正文。
  chapter,

  /// 卷：只有章节数 ≥2 时才承认它是「卷」并剥掉这行；
  /// 否则（全书只有「第一卷 / 第二卷」这种）降级当章用。
  volume,
}

/// 一行被认成标题之后的结果。
class TocHeading {
  const TocHeading({
    required this.role,
    required this.title,
    required this.line,
    required this.ruleId,
    this.number,
  });

  final TocRole role;

  /// 标题文本（已 trim）。
  final String title;

  /// 在 `text.split('\n')` 里的行号。
  final int line;

  /// 认出这一行的规则 id（诊断用：告诉用户是哪条规则干的）。
  final String ruleId;

  /// 从标题里抠出来的序号（阿拉伯数字优先，其次简单中文数字）。
  ///
  /// 只用于诊断与排序判断，不参与切章。认不出就是 null。
  final int? number;

  @override
  String toString() => '${role.name}[$ruleId]#$number@$line $title';
}

/// 单行长度上限（**单行判定**用：抓取器决定「原样写」还是「补 第 N 章 前缀」）。
///
/// Lumi 用 90。超过这个长度的行大概率是一段正文 —— 提前挡掉能让单行判定
/// 保守一点：多补一次前缀最多让目录丑一点，漏补则整本书变碎片。
const int kTocMaxLineLength = 90;

/// 整本扫描时的标题候选行长度上限。
///
/// 【为什么比 [kTocMaxLineLength] 宽】
/// 对应 `test/import_toc_scale_test.dart` 第 2 组红灯：AI 抓下来的章名常常
/// 很长（站点把整句当章名，`第207章 他说……` 一百多字很常见），而 AI 拼的
/// TXT 里章名是**独立一行**。用 90 判的话这些行全部被跳过，700 章的书
/// 直接退化成「第 1 部分 / 第 2 部分」（实测 57 块），用户看到的就是
/// 「入库只剩一卷 / 目录没了」。
///
/// 【为什么放宽不会把正文判成标题】
///  1. 每条标题规则的正则都以 `第…章`、`Chapter N`、`12.` 这类**前缀**锚定
///     （`^…$` 整行匹配），普通正文段落开头是「他抬手…」，根本进不来；
///  2. 正文段落通常 200 字以上，160 仍然拦得住绝大多数；
///  3. 整本扫描还有两道闸：间隔评分（两个标题之间必须隔着正文）与
///     「hits ≥ closeHits × 3」。
const int kTocMaxTitleLineLength = 160;

/// 两次命中之间小于这个距离，记为「近距命中」（章节号密集出现 = 不是标题）。
///
/// Lumi 版用 1000 字判「独立标题」，这里收紧到 100：真标题之间至少隔一段
/// 正文，而「顶部的最新章节列表」是十几行标题紧排，行距只有几个字符 ——
/// 100 足够把这两种情况分开，同时不会把每章只有几百字的短篇集判死
/// （1000 的门槛会让短章的中段命中既不算 hits 也不算 closeHits，白丢）。
const int kTocNearLength = 100;

/// 一条目录规则。
///
/// 正则一律按**整行**匹配（`^...$`），不接受行内片段 —— 这是防误判的第一道闸：
/// 「他说：第三章讲的是这个」只要不以「第」开头就进不来。
class TxtTocRule {
  TxtTocRule({
    required this.id,
    required this.name,
    required this.pattern,
    required this.example,
    this.role = TocRole.chapter,
    this.strong = true,
    this.enabledByDefault = true,
    this.caseInsensitive = false,
    this.singleLineSafe = true,
  });

  /// 稳定 id：设置页开关、落盘都用它做键，改名字不影响用户配置。
  final String id;

  /// 给人看的名字（设置页列表标题）。
  final String name;

  /// 整行匹配的正则源串。
  final String pattern;

  /// 设置页里展示的示例，让用户一眼知道这条规则管什么格式。
  final String example;

  final TocRole role;

  /// 强规则：误判率极低，独自一轮就能定案。
  ///
  /// 弱规则只有在强规则**零命中或命中不足**时才参与第二轮 —— 否则一本正常
  /// 的中文书会被 `12. xxx` 这类规则多切出几十个假章。
  final bool strong;

  /// 默认是否启用。默认关的规则用户可以在设置页手动打开。
  final bool enabledByDefault;

  final bool caseInsensitive;

  /// 单行判定（[looksLikeTocTitle]）时算不算数。
  ///
  /// 抓取器拿单行判定决定「原样写进 TXT」还是「补一个 第 N 章 前缀」。
  /// `【远行】` / `◆ 星光` 这种符号标题在单行上看与正文无异（正文里也常出现
  /// 带装饰符的句子），而补前缀是**可逆**的：多补一次前缀最多让目录丑一点，
  /// 漏认则会让整本书变碎片。所以这两条只参与整本扫描，不参与单行判定。
  final bool singleLineSafe;

  RegExp get regex => _reCache.putIfAbsent(
    '$caseInsensitive/$pattern',
    () => RegExp(pattern, caseSensitive: !caseInsensitive, multiLine: false),
  );

  /// 整行命中则返回匹配（供取序号用），否则 null。
  ///
  /// [maxLength] 默认是单行判定的 [kTocMaxLineLength]（90）；整本扫描
  /// 传 [kTocMaxTitleLineLength]（160），理由见那个常量的注释。
  RegExpMatch? match(String trimmedLine, {int maxLength = kTocMaxLineLength}) {
    if (trimmedLine.isEmpty || trimmedLine.length > maxLength) {
      return null;
    }
    final m = regex.firstMatch(trimmedLine);
    if (m == null || m.start != 0 || m.end != trimmedLine.length) return null;
    return m;
  }
}

final Map<String, RegExp> _reCache = {};

/// 数字字符类：阿拉伯（半角 + 全角）+ 中文数字。
const String _kDigits = '0-9０-９零〇一二三四五六七八九十百千万两';

/// 缩进类：半角空格 / Tab / 全角空格。
///
/// Lumi 用的是 Java 的 `\p{Zs}`。Dart 的 RegExp 是 ECMAScript 方言，没有
/// `\p{...}`，这里显式列出 —— 中文 TXT 的段首缩进绝大多数是两个全角空格
/// （U+3000），漏掉它等于漏掉所有中文书的标题。
const String _kIndent = r' \t\u3000';

/// 内置规则表。
///
/// 顺序即优先级：卷在章前面（否则「第二卷 星河」会被 `cn_chapter` 当章），
/// 强规则在弱规则前面（同一条行被两条规则同时命中时，取靠前的那条）。
class TxtTocRules {
  const TxtTocRules._();

  /// 出厂默认关掉的规则 id。
  ///
  /// 只有「独立数字章节」：整行一个数字，页码、年份、数据行都会中。
  /// 用户可以在设置页把它打开 —— 扫描时 `disabledIds` 里没有它就启用。
  static const Set<String> defaultDisabled = {'bare_number'};

  static final List<TxtTocRule> builtin = [
    // ---------------- 强规则 ----------------
    TxtTocRule(
      id: 'cn_volume',
      name: '中文分卷',
      role: TocRole.volume,
      pattern:
          '^[$_kIndent]*(?:第[$_kIndent]*[$_kDigits]{1,12}[$_kIndent]*[卷部篇集]'
          '|[卷部篇][$_kIndent]*[$_kDigits]{1,12})[^\\n]{0,140}\$',
      example: '第二卷 星河',
    ),
    TxtTocRule(
      id: 'cn_chapter',
      name: '中文章节',
      // 【节后不能紧跟「课」】真实书里大量出现句子「第一节课是诗词课，老师……」
      // 「第一节课就当着所有学员的面说……」。`节` 作为章节标记本来合法
      // （`第一百零五节 终局`），但 `第一节课` 是量词+名词，不是章节号。
      // 实测一本 3.8MB 的书里 `第一节课…` 命中 3 次，每次都把正文里的一章
      // **劈成两半**（前半落成假章、后半顶替真章），目录多出 3 章、真章少 1 半。
      // 用 `节(?!课)` 排掉它，其余 `节` 写法（后接空格/标点/行尾）照旧。
      pattern:
          '^[$_kIndent]*第[$_kIndent]*[$_kDigits]{1,12}[$_kIndent]*'
          '(?:[章回話话節]|节(?!课))[^\\n]{0,140}\$',
      example: '第一章 山间来信',
    ),
    TxtTocRule(
      id: 'prologue',
      name: '序与后记',
      pattern:
          '^[$_kIndent]*(?:序言|序章|序幕|前言|引子|楔子|终章|终幕|尾声|尾聲'
          '|后记|後記|跋|番外)[：:、.\\-$_kIndent]?[^\\n]{0,140}\$',
      example: '序章 启程',
    ),
    // 抓书站特产：「1~前世今生」「30～觉醒」。只认 `~ ～ 、`，不认 `.`，
    // 否则「3.5米高的墙」会被当成章节。
    TxtTocRule(
      id: 'num_sep',
      name: '编号加分隔符',
      pattern: '^[0-9]{1,4}[ \\t]*[~～、][ \\t]*[^\\n]{1,140}\$',
      example: '1~前世今生',
    ),
    TxtTocRule(
      id: 'en_chapter',
      name: '英文章节',
      caseInsensitive: true,
      pattern:
          '^[ \\t]*(?:chapter|section|episode)[ \\t]+(?:[0-9]+|[ivxlcdm]+)'
          '(?:\\b[^\\n]{0,140})\$',
      example: 'Chapter IV A New Day',
    ),
    TxtTocRule(
      id: 'en_volume',
      name: '英文分卷',
      role: TocRole.volume,
      caseInsensitive: true,
      pattern:
          '^[ \\t]*(?:part|book|volume|vol\\.)[ \\t]+(?:[0-9]+|[ivxlcdm]+)'
          '(?:\\b[^\\n]{0,140})\$',
      example: 'Part II The Journey',
    ),

    // ---------------- 弱规则 ----------------
    // 点号后面紧跟数字的一律不认：「3.5米」是正文，「2024. 春天」才是标题。
    TxtTocRule(
      id: 'ar_dot',
      name: '阿拉伯数字标题',
      strong: false,
      pattern:
          '^[$_kIndent]*[0-9０-９]{1,6}[$_kIndent]*[.．、:：](?![0-9０-９])'
          '[$_kIndent]*\\S[^\\n]{0,140}\$',
      example: '12. 林中小屋',
    ),
    TxtTocRule(
      id: 'cn_dun',
      name: '中文数字标题',
      strong: false,
      pattern:
          '^[$_kIndent]*[0-9０-９零〇一二三四五六七八九十百千万两]{1,8}'
          '[$_kIndent]*[、．.：:](?![0-9０-９])[$_kIndent]*\\S[^\\n]{0,140}\$',
      example: '十二、晨光',
    ),
    TxtTocRule(
      id: 'ko_chapter',
      name: '韩文章节',
      strong: false,
      pattern:
          '^[$_kIndent]*제[$_kIndent]*[0-9]{1,6}[$_kIndent]*[장화권]'
          '[^\\n]{0,140}\$',
      example: '제12장 아침',
    ),
    TxtTocRule(
      id: 'bracket',
      name: '方括号标题',
      strong: false,
      singleLineSafe: false,
      pattern:
          '^[$_kIndent]*(?:【[^【】\\n]{1,70}】|\\[[^\\[\\]\\n]{1,70}\\])'
          '[$_kIndent]*\$',
      example: '【远行】',
    ),
    TxtTocRule(
      id: 'symbol',
      name: '符号标题',
      strong: false,
      singleLineSafe: false,
      pattern: '^[$_kIndent]*[◆◇★☆●○■□▲△][$_kIndent]+\\S[^\\n]{0,140}\$',
      example: '◆ 星光',
    ),
    // 整行只有一个数字 —— 误判率太高（页码、年份、数据行都会中），默认关。
    TxtTocRule(
      id: 'bare_number',
      name: '独立数字章节',
      strong: false,
      enabledByDefault: false,
      pattern: '^[ \\t]*[0-9]{1,6}[ \\t]*\$',
      example: '12',
    ),
  ];

  static List<TxtTocRule> byId(String id) =>
      builtin.where((r) => r.id == id).toList();
}

/// 一次整本扫描的结果。
class TocScan {
  const TocScan({
    required this.headings,
    required this.ruleIds,
    required this.hits,
    required this.closeHits,
    required this.weakUsed,
    this.note,
  });

  const TocScan.failed(String this.note)
    : headings = const [],
      ruleIds = const [],
      hits = 0,
      closeHits = 0,
      weakUsed = false;

  final List<TocHeading> headings;
  final List<String> ruleIds;

  /// 间隔合格的命中数（真正的标题个数）。
  final int hits;

  /// 近距命中数（正文里的「第三章」）。
  final int closeHits;

  /// 是否动用了弱规则（意味着结果置信度更低）。
  final bool weakUsed;

  /// 给用户看的结论：为什么认出 / 为什么没认出。
  final String? note;

  int get chapterCount =>
      headings.where((h) => h.role == TocRole.chapter).length;

  int get volumeCount => headings.where((h) => h.role == TocRole.volume).length;

  /// 有没有切出可用目录。
  bool get ok => headings.isNotEmpty;
}

/// 扫一遍整本文本，挑出章节标题行。
///
/// [disabledIds] 是用户在设置页关掉的规则 id（`ReaderSettings.txtTocDisabled`）。
/// 默认值只关掉 `bare_number`（整行一个数字，页码和数据行都会中）。
///
/// 策略（两轮）：
///  1. 强规则一轮。命中数达成就收工 —— 绝大多数中文书走这条，结果最干净。
///  2. 强 + 弱一轮。要求命中 ≥8 且「间隔合格率」过关，否则视为不可信。
///  3. 两轮都不过 → 返回空，调用方按 6000 字切块（并保留说明）。
/// 排序后的启用规则（卷优先 → 强规则优先 → 表内顺序）。
List<TxtTocRule> _orderedActiveRules(Set<String> disabledIds) {
  final ordered = [...TxtTocRules.builtin]
    ..sort((a, b) {
      // 卷优先，然后强规则优先，最后按表内顺序。
      if (a.role != b.role) return a.role == TocRole.volume ? -1 : 1;
      if (a.strong != b.strong) return a.strong ? -1 : 1;
      return TxtTocRules.builtin.indexOf(a) - TxtTocRules.builtin.indexOf(b);
    });
  return ordered
      .where((r) => !disabledIds.contains(r.id))
      .toList(growable: false);
}

TocScan scanToc(List<String> lines, {Set<String> disabledIds = const {}}) {
  final active = _orderedActiveRules(disabledIds);

  final strong = active.where((r) => r.strong).toList(growable: false);
  final rounds = <(List<TxtTocRule>, bool)>[(strong, false), (active, true)];

  TocScan? best;
  for (final (rules, weak) in rounds) {
    if (rules.isEmpty) continue;
    final headings = _scanLines(lines, rules);
    final q = _quality(lines, headings);
    final chapters = headings.where((h) => h.role == TocRole.chapter).length;
    final volumes = headings.where((h) => h.role == TocRole.volume).length;
    // 纯分卷的书（全书只有「第一卷 / 第二卷」）也得能用，所以卷也算数。
    final primary = chapters >= 2 ? chapters : volumes;
    final ok =
        primary >= 2 &&
        q.hits >= 2 &&
        q.hits >= q.closeHits * 3 &&
        (!weak || q.hits >= 8);
    if (!ok) continue;

    final scan = TocScan(
      headings: headings,
      ruleIds: {for (final h in headings) h.ruleId}.toList()..sort(),
      hits: q.hits,
      closeHits: q.closeHits,
      weakUsed: weak,
      note: weak ? '强规则没命中，改用弱规则认出 $chapters 个章标题' : null,
    );
    if (best == null || scan.headings.length > best.headings.length) {
      best = scan;
    }
    // 强规则已经认出 ≥8 个，没必要再试弱规则（弱规则只会多切假章）。
    if (!weak && q.hits >= 8) break;
  }
  return best ?? const TocScan.failed('没认出章节标题：整本按 6000 字切块');
}

/// TXT 导入用：一次分析同时得到 [scanToc] 结果与 [countChapterLikeLines]。
///
/// 原生可用且给了 [text]（必须等于 `lines.join('\n')`）时，只做一次
/// `han_toc_scan2`：整段文本只 UTF-8 编码一次，强规则/全规则两个掩码
/// 在 Rust 里同一遍遍历完成。原生不可用或失败则回落 Dart 两次扫描。
({TocScan scan, int likeCount}) analyzeToc(
  List<String> lines, {
  String? text,
  Set<String> disabledIds = const {},
}) {
  final active = _orderedActiveRules(disabledIds);
  final strong = active.where((r) => r.strong).toList(growable: false);
  List<TocHeading> strongHeadings;
  List<TocHeading> allHeadings;
  if (text != null && TocNative.available) {
    final pair = TocNative.scanTextPair(
      text,
      _ruleMask(strong),
      _ruleMask(active),
    );
    if (pair != null) {
      strongHeadings = strong.isEmpty
          ? const <TocHeading>[]
          : _headingsFromFlatHits(lines, pair.a);
      allHeadings = active.isEmpty
          ? const <TocHeading>[]
          : _headingsFromFlatHits(lines, pair.b);
      return _combineToc(
        lines,
        strongHeadings: strongHeadings,
        allHeadings: allHeadings,
        hasStrong: strong.isNotEmpty,
        hasActive: active.isNotEmpty,
      );
    }
  }
  strongHeadings = strong.isEmpty ? const [] : _scanLines(lines, strong);
  allHeadings = active.isEmpty ? const [] : _scanLines(lines, active);
  return _combineToc(
    lines,
    strongHeadings: strongHeadings,
    allHeadings: allHeadings,
    hasStrong: strong.isNotEmpty,
    hasActive: active.isNotEmpty,
  );
}

({TocScan scan, int hits})? _evaluateTocRound(
  List<String> lines,
  List<TocHeading> headings,
  bool weak,
) {
  final q = _quality(lines, headings);
  final chapters = headings.where((h) => h.role == TocRole.chapter).length;
  final volumes = headings.where((h) => h.role == TocRole.volume).length;
  final primary = chapters >= 2 ? chapters : volumes;
  final ok =
      primary >= 2 &&
      q.hits >= 2 &&
      q.hits >= q.closeHits * 3 &&
      (!weak || q.hits >= 8);
  if (!ok) return null;
  final scan = TocScan(
    headings: headings,
    ruleIds: {for (final h in headings) h.ruleId}.toList()..sort(),
    hits: q.hits,
    closeHits: q.closeHits,
    weakUsed: weak,
    note: weak ? '强规则没命中，改用弱规则认出 $chapters 个章标题' : null,
  );
  return (scan: scan, hits: q.hits);
}

({TocScan scan, int likeCount}) _combineToc(
  List<String> lines, {
  required List<TocHeading> strongHeadings,
  required List<TocHeading> allHeadings,
  required bool hasStrong,
  required bool hasActive,
}) {
  final likeCount = allHeadings
      .where((h) => h.role == TocRole.chapter)
      .length;
  TocScan? best;
  if (hasStrong) {
    final r = _evaluateTocRound(lines, strongHeadings, false);
    if (r != null) {
      best = r.scan;
      if (r.hits >= 8) return (scan: best, likeCount: likeCount);
    }
  }
  if (hasActive) {
    final r = _evaluateTocRound(lines, allHeadings, true);
    if (r != null &&
        (best == null || r.scan.headings.length > best.headings.length)) {
      best = r.scan;
    }
  }
  return (
    scan: best ?? const TocScan.failed('没认出章节标题：整本按 6000 字切块'),
    likeCount: likeCount,
  );
}

/// 卷前缀：`第五卷 ` / `第 5 卷` / `卷五 ` / `卷 12`。
///
/// 只用于「卷/章混排反检」：把 `第五卷 207~院长的亲笔信` 的卷前缀剥掉，
/// 再看剩下的部分能不能按章规则命中。**不参与任何标题判定本身**。
final RegExp _volumePrefixRe = RegExp(
  '^[$_kIndent]*(?:第[$_kIndent]*[$_kDigits]{1,12}[$_kIndent]*[卷部篇集]'
  '|[卷部篇][$_kIndent]*[$_kDigits]{1,12})[$_kIndent]*',
);

/// 给原生 `han_txt_split` 用的规则掩码：bit i = `TxtTocRules.builtin[i]` 启用
///（`strongOnly` 时只保留强规则）。与 `_ruleMask` 口径一致，供
/// `txt_split_native.dart` 计算强/全两套 mask。
int tocRuleMask({required Set<String> disabledIds, bool strongOnly = false}) {
  var mask = 0;
  for (var i = 0; i < TxtTocRules.builtin.length; i++) {
    final r = TxtTocRules.builtin[i];
    if (disabledIds.contains(r.id)) continue;
    if (strongOnly && !r.strong) continue;
    mask |= 1 << i;
  }
  return mask;
}

/// 把规则列表映射成 Rust `han_toc_scan` 的掩码（bit i = builtin[i]）。
int _ruleMask(List<TxtTocRule> rules) {
  var mask = 0;
  for (final r in rules) {
    final i = TxtTocRules.builtin.indexOf(r);
    if (i >= 0) mask |= 1 << i;
  }
  return mask;
}

/// 原生返回的扁平 `[line, ruleIdx, ...]` → `TocHeading` 列表。
List<TocHeading> _headingsFromFlatHits(List<String> lines, List<int> hits) {
  final out = <TocHeading>[];
  for (var k = 0; k + 1 < hits.length; k += 2) {
    final li = hits[k];
    final ri = hits[k + 1];
    if (li < 0 || li >= lines.length) continue;
    if (ri < 0 || ri >= TxtTocRules.builtin.length) continue;
    final r = TxtTocRules.builtin[ri];
    final line = lines[li].trim();
    out.add(
      TocHeading(
        role: r.role,
        title: line,
        line: li,
        ruleId: r.id,
        number: _numberOf(line),
      ),
    );
  }
  return out;
}

List<TocHeading> _scanLines(List<String> lines, List<TxtTocRule> rules) {
  if (rules.isNotEmpty && TocNative.available) {
    final hits = TocNative.scanLines(lines, _ruleMask(rules));
    if (hits != null) return _headingsFromFlatHits(lines, hits);
  }
  final out = <TocHeading>[];
  for (var i = 0; i < lines.length; i++) {
    final raw = lines[i];
    // 快筛：绝大多数行是长段落，先按长度砍掉，别进正则
    // （这里是整本扫描，用放宽后的 kTocMaxTitleLineLength，不是单行判定的 90）。
    if (raw.length > kTocMaxTitleLineLength) continue;
    final line = raw.trim();
    if (line.isEmpty) continue;
    for (final r in rules) {
      if (r.match(line, maxLength: kTocMaxTitleLineLength) != null) {
        // 【卷/章混排反检】对应 `test/import_toc_scale_test.dart` 第 3 组红灯：
        // 站点把章名写成「第五卷 207~院长的亲笔信」—— 一条行同时带卷号和章/节号。
        // `cn_volume` 排在 `cn_chapter` 前面（卷优先排序），这种行会被整行判成
        // 卷 → 被 `_parseTxt` 的 `where(role == chapter)` 全剥掉。实测 6 卷 700 章
        // 只剩第一卷那 120 章。
        //
        // 改法：卷规则命中后再拿章规则反检一次。这条行**同时**满足「第N章」
        // 或「N~标题」的形态时，说明它其实是一章，归章不归卷。真卷标题
        // （`第二卷 星河`）不满足章规则的 `[章节回話话節节]` 关键字符，
        // 也不会命中 `num_sep`，所以不会被误抢。
        var chosen = r;
        if (r.role == TocRole.volume) {
          // 先剥掉卷前缀（「第五卷 」/「第5卷」/「卷5 」），再看剩下的是不是
          // 一个章名 —— 「第五卷 207~院长的亲笔信」剥完是「207~院长的亲笔信」，
          // 命中 `num_sep`；「第五卷 第207章 标题」剥完命中 `cn_chapter`。
          final rest = line.replaceFirst(_volumePrefixRe, '').trim();
          if (rest.isNotEmpty && rest != line.trim()) {
            for (final c in rules) {
              if (c.role != TocRole.chapter) continue;
              if (c.match(rest, maxLength: kTocMaxTitleLineLength) != null) {
                chosen = c;
                break;
              }
            }
          }
        }
        out.add(
          TocHeading(
            role: chosen.role,
            title: line,
            line: i,
            ruleId: chosen.id,
            number: _numberOf(line),
          ),
        );
        break;
      }
    }
  }
  return out;
}

/// 有多少行「看着像章节标题」（形状统计，**不过**间隔评分与两轮门槛）。
///
/// 只给导入层做**核对**用：入库章数如果远小于这个数，说明丢章了，必须
/// 在 message 里报出来（对应任务 3 的硬闸）。卷/章混排的反检与
/// [scanToc] 一致，否则核对的两端口径不同，比出来的差值是假的。
int countChapterLikeLines(
  List<String> lines, {
  Set<String> disabledIds = const {},
}) {
  final active = TxtTocRules.builtin
      .where((r) => !disabledIds.contains(r.id))
      .toList(growable: false);
  return _scanLines(
    lines,
    active,
  ).where((h) => h.role == TocRole.chapter).length;
}

/// 间隔评分：把「正文里提到的章节号」从命中数里刨掉。
///
/// 相邻两次命中如果只隔几十个字符，那是同一段里反复冒出来的章节号、
/// 或者是顶部「最新章节」预览块的紧排标题 —— 这种记 closeHits，
/// 命中数压不压倒它，就是这条规则可不可信的判据。
///
/// **只对「章」评分**：卷标题天然紧贴在下一章前面（「第二卷 江湖」下一行
/// 就是「第三章 酒楼」，中间最多一个空行），把它算进来会让 closeHits
/// 虚增、把一本正常的书判死。只有全书一个章都没有（纯分卷的书）时，
/// 才退化成对卷评分。
///
/// 【v1.28.0】判据从「纯字符距离」补成「字符距离 **或** 中间隔着空行」。
///
/// 对应 `test/import_toc_scale_test.dart` 第 4 组红灯：AI 抓下来的书里
/// 章节正文可能只有 30 字（防盗页余量、短篇集、站点的「作者说」占位），
/// 相邻两章标题的字符距离不到 [kTocNearLength] = 100。旧判据把它们全记成
/// closeHits → 700 章的书写成 `hits=1 / closeHits=699` → 整本判死 →
/// 退化成 5 个 6000 字碎块（实测）。
///
/// 但「字符距离近」不等于假标题。真标题的形状是**独立成段**：前面有空行
/// （或就是文件开头的第一行）。假命中（正文里反复出现的章号、顶部「最新章节」
/// 紧排预览块）是**连排的**，相邻两条之间没有空行 —— 这正是
/// `txt_toc_test.dart` 里「顶部预览块不该被当成目录」那一条要保住的行为，
/// 用空行判据它照样是 closeHits。
///
/// 所以这里取两者之**或**：隔着空行算真标题；没有空行仍回到旧的字符距离，
/// 别把「整本正文没有空行」的排版（EPUB 抽平、老 TXT）退化成碎片。
({int hits, int closeHits}) _quality(
  List<String> lines,
  List<TocHeading> headings,
) {
  final chapters = headings.where((h) => h.role == TocRole.chapter).toList();
  final scored = chapters.length >= 2 ? chapters : headings;
  if (scored.isEmpty) return (hits: 0, closeHits: 0);

  var offset = 0;
  var cursor = 0;
  var lastHitOffset = -1;
  var hits = 0;
  var closeHits = 0;
  for (var i = 0; i < lines.length && cursor < scored.length; i++) {
    if (scored[cursor].line == i) {
      final distance = lastHitOffset < 0 ? 1 << 30 : offset - lastHitOffset;
      // 独立成段 → 真标题，不做距离判据（见上面的注释与第 4 组红灯）。
      if (distance >= kTocNearLength || _standsAlone(lines, i)) {
        hits++;
      } else {
        closeHits++;
      }
      lastHitOffset = offset;
      cursor++;
    }
    offset += lines[i].length + 1;
  }
  return (hits: hits, closeHits: closeHits);
}

/// 标题行是不是**独立成段**：上下一行都是空行（或是文件的首/末行）。
///
/// 抓取器/下载 TXT 的排版正是「空行 / 章名 / 空行」；正文里冒出来的
/// 「第三章讲的是这个」上下都是正文，判不成独立成段。
bool _standsAlone(List<String> lines, int i) {
  final before = i == 0 || lines[i - 1].trim().isEmpty;
  final after = i == lines.length - 1 || lines[i + 1].trim().isEmpty;
  return before && after;
}

final RegExp _arNumRe = RegExp(r'[0-9]{1,6}');
final RegExp _cnNumRe = RegExp(r'[零〇一二三四五六七八九十百千万两]{1,8}');
final RegExp _cnUnitRe = RegExp(r'[十百千万]');

/// 从标题里抠序号。阿拉伯数字优先，其次「十/十二/二十三」这种。
int? _numberOf(String title) {
  final ar = _arNumRe.firstMatch(title);
  if (ar != null) return int.tryParse(ar.group(0)!);

  final cn = _cnNumRe.firstMatch(title);
  if (cn == null) return null;
  return cnNumber(cn.group(0)!);
}

const Map<String, int> _cnDigit = {
  '零': 0,
  '〇': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

/// 中文数字转整数，只处理到「万」为止（章节号不会更大）。
///
/// 覆盖「十二 → 12」「二十三 → 23」「一百零五 → 105」「两千三百 → 2300」。
int? cnNumber(String s) {
  if (s.isEmpty) return null;
  // 纯数字串（「一二三」）按位读。
  if (!_cnUnitRe.hasMatch(s)) {
    if (s.length == 1) return _cnDigit[s];
    var acc = 0;
    for (final ch in s.split('')) {
      final d = _cnDigit[ch];
      if (d == null) return null;
      acc = acc * 10 + d;
    }
    return acc;
  }
  var total = 0;
  var section = 0;
  var number = 0;
  for (final ch in s.split('')) {
    final d = _cnDigit[ch];
    if (d != null) {
      number = d;
      continue;
    }
    switch (ch) {
      case '十':
        section += (number == 0 ? 1 : number) * 10;
        number = 0;
      case '百':
        section += (number == 0 ? 1 : number) * 100;
        number = 0;
      case '千':
        section += (number == 0 ? 1 : number) * 1000;
        number = 0;
      case '万':
        total += (section + number) * 10000;
        section = 0;
        number = 0;
      default:
        return null;
    }
  }
  return total + section + number;
}

/// 单独一行能否被当成章节标题。
///
/// 抓取器（`web_novel_service.dart`）在拼 TXT 时靠它决定「原样写」还是
/// 「补一个 第 N 章 前缀」—— 认不出来就会给每个章节名硬塞前缀，目录变丑。
///
/// 这里**不区分强/弱规则**：单行判定没有上下文，只看这一行的形状；
/// 弱规则的误判风险靠「整本扫描」那一层控制，不靠这里。
bool looksLikeTocTitle(String line) {
  final t = line.trim();
  if (t.isEmpty || t.length > kTocMaxLineLength) return false;
  final native = TocNative.looksLikeTitle(t, maxLen: kTocMaxLineLength);
  if (native != null) return native;
  for (final r in TxtTocRules.builtin) {
    if (!r.enabledByDefault || !r.singleLineSafe) continue;
    if (r.match(t) != null) return true;
  }
  return false;
}
