/// 目录页解析：从任意站点的目录/详情页里认出「哪些链接是章节」。
///
/// 【难在哪】
/// 盗版站的目录页什么样都有：`<dl><dd><a>` 的、`<ul><li>` 的、带
/// 「最新章节」两段的、把正文页链接塞在 `<option>` 里的。没有通用选择器。
///
/// 【怎么认】
/// 先按**文字特征**筛：中文网文的章节名有极强的模式（「第 12 章」「第
/// 一百三十回」「序章」「番外」）。命中数够了就只留这些，噪声（上一页、
/// 排行、推荐）自然掉光。命中不够（比如日文/英文站）再退回「同一路径
/// 前缀下的一串链接」——目录页的章节链接通常在同一个目录里。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'page_nav_native.dart';
import 'toc_classify_native.dart';
import 'toc_fallback_native.dart';
import 'toc_page_native.dart';
import 'toc_sanity.dart';

/// 目录里的一章。
class TocEntry {
  const TocEntry({required this.title, required this.url, this.index = 0});
  final String title;
  final String url;

  /// 在原页面里的出现顺序（抓取时按它排，绝不按 URL 排）。
  final int index;

  Map<String, dynamic> toJson() => {'title': title, 'url': url};
}

/// 章节名的强特征：`第X章/回/节/卷/话`、`序章`、`番外`、`楔子`、`尾声`，
/// 以及「序号 + 分隔符 + 标题」——SF、刺猬猫这类站写 `3~术魂契合度`。
final RegExp _chapterPattern = RegExp(
  r'(第\s*[0-9０-９零一二三四五六七八九十百千万两]+\s*[章回节卷话篇集])'
  r'|^[\s　]*(序章|序言|楔子|前言|引子|尾声|终章|后记|番外|外传|间章)'
  r'|^[\s　]*[0-9]{1,5}\s*[~～\-—–.、:：]\s*\S',
);

// 热路径上反复用的正则：目录解析每章/每链接都会跑，不能在里面现编 RegExp。
// 空白折叠改走 [_flatWs] 手写扫描：ECMAScript `\s+` 正则在大目录（700+ 链接）
// 上每次 replaceAll 都要几毫秒，这里按 UTF-16 码元单遍折叠，口径逐字符一致。
final RegExp _ordChapterRe = RegExp(r'第\s*([0-9]{1,5})\s*[章回节话]');
final RegExp _ordBareRe = RegExp(r'([0-9]{1,5})\s*[~～\-—–.、:：]');
final RegExp _volArabicRe = RegExp(r'第\s*([0-9０-９]{1,5})\s*[章回节卷话篇集]');
final RegExp _volInVolumeRe = RegExp(
  r'第\s*\S{1,6}\s*[卷部]\s*([0-9０-９]{1,5})\s*[~～\-—–.、:：]',
);
final RegExp _volChineseRe = RegExp(
  r'第\s*([零一二三四五六七八九十百千万两]{1,10})\s*[章回节卷话篇集]',
);
final RegExp _volBareRe = RegExp(r'^\s*([0-9]{1,5})\s*[~～\-—–.、:：]');
final RegExp _tildeRe = RegExp(r'[~～〜﹏]');
final RegExp _chapterSubtitleHintRe = RegExp(
  r'序章|序言|楔子|引子|终幕|尾声|尾聲|后记|後記|番外|外传|外傳'
  r'|请假条|請假條|道歉|声明|聲明|上架|感言|休更|停更|断更|斷更'
  r'|完本|完结|完結|新书|新書|推荐票|月票',
);
final RegExp _wordCountParenRe = RegExp(r'[（(]\s*[0-9]{1,6}\s*字?\s*[)）]');
final RegExp _subtitleMarkedRe = RegExp(
  r'第?\s*([0-9０-９零一二三四五六七八九十百千万两]{1,12})\s*[章回节话篇集]',
);
final RegExp _subtitleArabicRe = RegExp(
  r'(?<![0-9０-９])([0-9０-９]{3,5})(?![0-9０-９])',
);
final RegExp _subtitleCnRe = RegExp(r'[零一二三四五六七八九十百千万]{3,}');
final RegExp _tocWordsRe = RegExp(
  r'^(返回目录|回目录|目录|章节目录|返回书页|书页|章节列表|返回章节列表|查看目录)$',
);
final RegExp _firstWordsRe = RegExp(
  r'^(开始阅读|从头开始|从第一章开始|回到第一章|重头开始|阅读本书|从头阅读)$',
);
final RegExp _chapterStepRe = RegExp(r'^(上一章|下一章|上一节|下一节|上章|下章)');
final RegExp _prevStepRe = RegExp(r'^(上一章|上一节|上章|上一回|上页章)');
final RegExp _bookExactRe = RegExp(
  r'^\s*(返回)?(书籍|作品|小说|书本)?(详情|介绍|主页|书页|首页)\s*$',
);
final RegExp _bookLooseRe = RegExp(r'(书籍|作品|小说|书本)(详情|介绍|主页|书页)|返回书页|返回书籍');
final RegExp _firstChapterExactRe = RegExp(
  r'^\s*(开始阅读|立即阅读|从头开始|从头阅读|点击阅读|免费阅读|第一章|第1章)\s*$',
);
final RegExp _firstChapterLooseRe = RegExp(r'(开始阅读|从头开始|从第一章|立即阅读)');
final RegExp _tocEntryExactRe = RegExp(
  r'^\s*(查看)?(完整|全部|详细|所有)?\s*(章节目录|目录|章节列表|全部章节|所有章节|章节总览)\s*$',
);
final RegExp _tocEntryLooseRe = RegExp(r'(完整目录|全部章节|章节列表|章节目录|查看目录)');
final RegExp _watermarkRe = RegExp(
  r'[_\|]\s*[^\s_|]{2,12}(网|阁|吧|书屋|文学|小说)$',
);
final RegExp _numericOnlyRe = RegExp(r'^\s*[0-9０-９]{1,5}\s*$');
final RegExp _chapterLikeUrlRe = RegExp(r'/\d+\.html?$');

/// 一次目录解析的结果：章节表 + 「这次怎么认出来的」。
///
/// 【为什么要带这些】`readToc` 只回章节表，调用方看不出「这页上有两块章节
/// 列表，我丢了顶部的『最新章节』」—— 而这块丢没丢，正是书抓出来是正序还是
/// 从末章开始的分水岭。把这些摆在结果里，工具就能如实告诉用户/模型。
class TocRead {
  const TocRead({
    required this.entries,
    this.groups = 0,
    this.skipped = 0,
    this.overrodeSelector = false,
    this.trusted = false,
    this.reversed = false,
    this.usedFallback = false,
  });

  final List<TocEntry> entries;

  /// 页面上认出几块**独立的**章节列表。正常目录 1 块；详情页常见 2 块
  /// （顶部「最新章节」+ 下面完整目录）。
  final int groups;

  /// 被判定为「重复预览块」（顶部的「最新章节」）而丢掉的块数。
  final int skipped;

  /// 用户给的 `chapter_selector` 只圈到预览短块，已改用页面上的完整目录。
  final bool overrodeSelector;

  /// 顺序是「正确目录容器」的 DOM 顺序（已经最终确定，调用方不要再翻转）。
  final bool trusted;

  /// 站方把整份目录倒着排（最新 → 最早），这里已翻回正序。
  ///
  /// 工具该如实告诉用户这件事：不是我们排错，是这个站的目录本来就倒着。
  final bool reversed;

  /// 这一串是**兜底选择器**抓回来的（规则 / 通用启发都没抓到）。
  ///
  /// 调用方据此提示用户「这个源 ruleToc 可能写偏/改版了，已用通用兜底选择器
  /// 抓到，建议核对」。为 false 时行为与旧版本完全一致。
  final bool usedFallback;
}

/// 页面上的一个候选链接（还没决定要不要当章节）。
class _Link {
  _Link(
    this.anchor,
    this.title,
    this.url,
    this.inSelector, {
    this.nativeId,
    this.nativeAncestors,
  });

  /// 主路径（整页 DOM）持有的锚点元素；原生计划路径为 null。
  final dom.Element? anchor;

  /// 原生计划路径的节点 id 与祖先链（直接父元素 → 根）；DOM 路径为 null。
  final int? nativeId;
  final List<int>? nativeAncestors;

  /// 批 111：原生批量分类结果（章节强特征 / 导航词 / 倒序序号）。
  TocTitleExt? ext;

  final String title;
  final String url;
  final bool inSelector;

  /// 聚类 / 展开时的节点身份：DOM 用元素本身，原生路径用节点 id。
  Object get anchorKey => anchor ?? nativeId!;
}

/// 候选链接分块的结果。
class _Split {
  _Split(this.kept, this.keys, this.groups, this.skipped);

  /// 保留下来的块（每块里的链接按 DOM 顺序）。
  final List<List<_Link>> kept;

  /// 与 [kept] 一一对应的容器节点（DOM 元素或原生节点 id） —— 用来把块
  /// 「展开成容器里的全部链接」。
  final List<Object> keys;

  /// 分块之前有几块。
  final int groups;

  /// 被丢掉几块（重复预览 / 别的书）。
  final int skipped;
}

/// 解析目录。只要章节表时用它；想同时知道「怎么认出来的」用 [readTocFull]。
///
/// [selector] 给了就优先只在这个选择器命中的节点里找链接（AI 用 `web_fetch`
/// 看过结构之后应该给一个 —— 自动识别在奇葩站点上会漏章）。但如果它圈到的
/// 是一条「最新章节」短块，而页面上另有完整目录，会改用完整目录（见
/// [TocRead.overrodeSelector]）—— 一个选择器根本圈不到「分页目录的全貌」，
/// 卡死在短块上做出来的就是一本从末章开始的书。
///
/// [max] 是硬上限，防止把「全站链接」当目录一次抓几千页。
List<TocEntry> readToc(
  String html, {
  required String baseUrl,
  String? selector,
  int max = 3000,
}) => readTocFull(html, baseUrl: baseUrl, selector: selector, max: max).entries;

TocRead readTocFull(
  String html, {
  required String baseUrl,
  String? selector,
  int max = 3000,
}) {
  final sel = selector?.trim() ?? '';
  final plan = TocPageNative.plan(html, sel);
  if (plan != null) {
    try {
      return _readTocFullNative(plan, html, baseUrl, sel, max);
    } catch (_) {
      // 原生计划解析异常：整条回落原 DOM 实现，保证行为一致。
    }
  }
  return _readTocFullDart(html, baseUrl: baseUrl, selector: selector, max: max);
}

/// 原生计划路径：链接表与选择器命中来自 Rust，分块 / 展开 / 排序仍在 Dart。
/// 兜底路径复用同一份 html（与旧实现复用已清理 DOM 等价）。
TocRead _readTocFullNative(
  TocPagePlan plan,
  String html,
  String baseUrl,
  String sel,
  int max,
) {
  final all = _linksFromNative(plan, baseUrl);
  if (all.isEmpty) return const TocRead(entries: []);

  // 批 111：整页标题一次 FFI 算出强特征 / 导航词 / 倒序序号，后面分块、展开、
  // 倒序检测不再逐条跑 Dart 正则。失败或数量不匹配时 ext 保持 null，走原实现。
  final ext = nativeClassifyTocTitlesExt([for (final l in all) l.title]);
  final hasExt = ext != null && ext.length == all.length;
  if (hasExt) {
    for (var i = 0; i < all.length; i++) {
      all[i].ext = ext[i];
    }
  }

  TocRead fallback() =>
      (tocFallbackEnabled
          ? selectorFallbackToc(
              html,
              baseUrl: baseUrl,
              selector: sel.isEmpty ? null : sel,
              max: max,
            )
          : null) ??
      const TocRead(entries: []);

  final strong = [
    for (final l in all)
      if (_linkIsChapter(l)) l,
  ];

  if (strong.length < 3) {
    final pool = sel.isNotEmpty
        ? [
            for (final l in all)
              if (l.inSelector) l,
          ]
        : all;
    final picked = _byPrefix(_dedupe(pool));
    if (picked.isEmpty) return fallback();
    return TocRead(
      entries: _reindex(normalizeTocOrder(picked))
          .take(max)
          .toList(growable: false),
    );
  }

  var work = strong;
  if (sel.isNotEmpty) {
    final inSel = [
      for (final l in strong)
        if (l.inSelector) l,
    ];
    if (inSel.isNotEmpty) work = inSel;
  }

  var split = _splitClusters(work);
  var overrode = false;
  if (sel.isNotEmpty && _countOf(split.kept) < 30) {
    final whole = _splitClusters(strong);
    final big = _largestGroup(whole.kept);
    final cur = _largestGroup(split.kept);
    if (big != null &&
        cur != null &&
        big.length > cur.length * 3 &&
        _dirOf(big.first.url) == _dirOf(cur.first.url)) {
      split = whole;
      overrode = true;
    }
  }

  final byAnchor = {for (final l in all) l.anchorKey: l};
  final expanded = [
    for (var i = 0; i < split.kept.length; i++)
      ..._expandGroup(split.keys[i], byAnchor, split.kept[i], plan),
  ];
  final ded = _dedupeWithDesc(expanded);
  final entries = ded.entries.take(max).toList(growable: false);
  if (entries.isEmpty) return fallback();

  final trusted =
      entries.length >= 30 || looksLikeFirstChapter(entries.first.title);
  var ordered = trusted ? entries : normalizeTocOrder(entries);
  var reversed = false;
  final descOrds = hasExt
      ? ded.descOrds.take(entries.length).toList(growable: false)
      : null;
  if (trusted && _looksDescending(ordered, descOrds)) {
    ordered = _reindex(ordered.reversed.toList(growable: false));
    reversed = true;
  }
  return TocRead(
    entries: ordered,
    groups: split.groups,
    skipped: split.skipped,
    overrodeSelector: overrode,
    trusted: trusted,
    reversed: reversed,
  );
}

TocRead _readTocFullDart(
  String html, {
  required String baseUrl,
  String? selector,
  int max = 3000,
}) {
  final root = _tocDocument(html);
  final sel = selector?.trim() ?? '';
  final selected = sel.isEmpty
      ? const <dom.Element>{}
      : _anchors(root.querySelectorAll(sel)).toSet();
  final all = _links(root.querySelectorAll('a[href]'), baseUrl, selected);
  if (all.isEmpty) return const TocRead(entries: []);

  // 主路径已经解析并清理过 DOM，兜底时直接复用。
  TocRead fallback() =>
      (tocFallbackEnabled ? _fallback(root, baseUrl, sel, max) : null) ??
      const TocRead(entries: []);

  // 强特征优先。命中 ≥3 条才敢用它筛：只有 1~2 条命中，说明这站命名
  // 不合中文习惯（或目录名是「1」「2」这种），筛了反而全丢。
  final strong = [
    for (final l in all)
      if (_isChapterLink(l.title)) l,
  ];

  if (strong.length < 3) {
    // 兜底路径：同一前缀下的一串链接。只在「没有强特征」时用，避免把
    // 目录页里同前缀的推荐位也收进来。
    final pool = sel.isNotEmpty
        ? [
            for (final l in all)
              if (l.inSelector) l,
          ]
        : all;
    final picked = _byPrefix(_dedupe(pool));
    if (picked.isEmpty) return fallback();
    return TocRead(
      entries: _reindex(normalizeTocOrder(picked))
          .take(max)
          .toList(growable: false),
    );
  }

  var work = strong;
  if (sel.isNotEmpty) {
    final inSel = [
      for (final l in strong)
        if (l.inSelector) l,
    ];
    if (inSel.isNotEmpty) work = inSel;
  }

  var split = _splitClusters(work);
  var overrode = false;
  // 选择器只圈到一条短块（「最新章节」十来条），而页面上另有完整目录 ——
  // 用它。判据要求两边在同一个 URL 目录下，免得把「别的书的目录」抓来。
  if (sel.isNotEmpty && _countOf(split.kept) < 30) {
    final whole = _splitClusters(strong);
    final big = _largestGroup(whole.kept);
    final cur = _largestGroup(split.kept);
    if (big != null &&
        cur != null &&
        big.length > cur.length * 3 &&
        _dirOf(big.first.url) == _dirOf(cur.first.url)) {
      split = whole;
      overrode = true;
    }
  }

  // 容器里的每一条都是章节 —— 把「上架感言 / 终幕」这类不含「第X章」的
  // 章名也收回来（它们本来就排在目录里，不该因为名字不像而丢掉）。
  final byAnchor = {for (final l in all) l.anchor!: l};
  final expanded = [
    for (var i = 0; i < split.kept.length; i++)
      ..._expandGroup(split.keys[i], byAnchor, split.kept[i]),
  ];
  final entries = _dedupe(expanded).take(max).toList(growable: false);
  if (entries.isEmpty) return fallback();

  // 【v1.26.86】多大才敢「完全信 DOM 顺序」：一页里认出几十上百章，说明
  // 找对了目录容器，它是站方排的，比任何序号解析都可靠 —— 这书的章名混了
  // 「序章 / 1~xx / 第五卷 207~xx / 第66章 / 上架感言」，序号根本定不出
  // 谁是第一章，硬按数字翻只会越翻越乱。
  // 章数少（十来条）时留一条后路：若第一条就自称开头，也信 DOM。
  final trusted =
      entries.length >= 30 || looksLikeFirstChapter(entries.first.title);
  var ordered = trusted ? entries : normalizeTocOrder(entries);
  // 【v1.26.93】整份目录倒着排：站方自己就按「最新 → 最早」列出，几十上百
  // 条，`trusted` 于是把这一整串倒序当成真相。抓下来就是一本从末章开始的
  // 书，用户读到第 2 章才发现接不上。判据要窄（首条不像开头 + 末条像开头 +
  // 序号一路递减），宁可漏判也不要把正序的书翻过来。
  var reversed = false;
  if (trusted && _looksDescending(ordered, _nativeDescOrds(ordered))) {
    ordered = _reindex(ordered.reversed.toList(growable: false));
    reversed = true;
  }
  return TocRead(
    entries: ordered,
    groups: split.groups,
    skipped: split.skipped,
    overrodeSelector: overrode,
    trusted: trusted,
    reversed: reversed,
  );
}

// ───────────────────────── 兜底选择器回退 ─────────────────────────

/// 兜底开关。关掉后 [selectorFallbackToc] 永远返回 null，行为与旧版本一致。
///
/// 只在「规则 / 通用启发一条都抓不到」时才走它 —— 正常源不碰，无额外网络请求。
bool tocFallbackEnabled = true;

/// 通用番茄 / 笔趣阁系常见的目录列表选择器，按命中概率从高到低排。
///
/// 【为什么是这些】`#list dd a` / `.listmain dd a` 是笔趣阁模板的招牌结构；
/// `.chapter-list a` / `.catalog-list li a` 是较新皮肤的写法；`#chapterlist a`
/// / `.mulu a` 覆盖一批老站。规则写偏或站点改版时，这些多半还能兜住。
const List<String> kTocFallbackSelectors = [
  '#list dd a',
  '#list a',
  '.listmain dd a',
  '.chapter-list a',
  '.catalog-list li a',
  '.zjlist dd a',
  'dl dd a',
  '.book-list a',
  '.directory a',
  '#chapterlist a',
  '.mulu a',
  '.volume-wrap a',
];

/// 当规则 / 通用启发都抓不到时，依次试 [kTocFallbackSelectors]，第一个
/// 「过合理性校验」的选择器胜出。
///
/// 三条硬约束，保证「纯增益、不改原有成功路径」：
///   · [tocFallbackEnabled] 为 false → 直接 null；
///   · 只在该页原本就是空的时才被调用（见 [readTocFull] 的入口）—— 成功的源
///     根本不会进到这里，不会多一次选择器遍历，更不会多一次网络请求；
///   · 抓到的候选要过 [fallbackTitlesLookSane]（≥3 章、不像导航、不像倒序
///     预览块），不过就当没抓到、返回 null —— 宁可漏用，不可用错。
///
/// 返回的 [TocRead.usedFallback] 为 true，[TocRead.trusted] 为 true（兜底抓到
/// 的已是站方在目录容器里的真实顺序，不再按序号硬翻）。
TocRead? selectorFallbackToc(
  String html, {
  required String baseUrl,
  String? selector,
  int max = 3000,
}) {
  if (!tocFallbackEnabled) return null;
  if (html.trim().isEmpty) return null;

  final sel = selector?.trim() ?? '';
  final ordered = <String>{
    if (sel.isNotEmpty) sel,
    ...kTocFallbackSelectors,
  }.toList(growable: false);
  // 原生只接「标签 / #id / .class 以空格分隔」的简单选择器（兜底列表全是），
  // 复杂的 ruleSelector 仍走 package:html，保证选择器语义零偏差。
  if (_allSimpleCssSelectors(ordered)) {
    final native = TocFallbackNative.scan(html, ordered);
    if (native != null) return _fallbackFromNative(native, baseUrl, max);
  }
  return _fallback(_tocDocument(html), baseUrl, sel, max);
}

/// 本文件会对任意 ruleSelector 调 querySelectorAll；原生 CSS 匹配器只承诺
/// 简单选择器与 package:html 等价，超出范围就整次回落 DOM 路径。
final RegExp _simpleCssRe = RegExp(
  r'^[A-Za-z0-9_#.\-]+(?:\s+[A-Za-z0-9_#.\-]+)*$',
);

bool _allSimpleCssSelectors(List<String> sels) {
  for (final s in sels) {
    if (!_simpleCssRe.hasMatch(s.trim())) return false;
  }
  return true;
}

/// 原生兜底扫描结果 → 与原 `_fallback` 完全相同的逐选择器判定。
TocRead? _fallbackFromNative(
  List<List<TocFallbackAnchor>> groups,
  String baseUrl,
  int max,
) {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return null;
  for (final anchors in groups) {
    final links = <_Link>[];
    for (final a in anchors) {
      final url = _sameSiteUrlRaw(a.href, base, baseUrl);
      if (url == null || url == '$baseUrl/') continue;
      final title = _cleanTitle(a.text);
      if (title.isNotEmpty) links.add(_Link(null, title, url, false));
    }
    final picked = _fallbackPick(_dedupe(links), max);
    if (picked != null) return picked;
  }
  return null;
}

dom.Document _tocDocument(String html) {
  final root = html_parser.parse(html);
  for (final node in root.querySelectorAll(
    'script,style,noscript,header,footer,nav',
  )) {
    node.remove();
  }
  return root;
}

Iterable<dom.Element> _anchors(Iterable<dom.Element> nodes) sync* {
  for (final node in nodes) {
    if (node.localName == 'a') {
      yield node;
    } else {
      yield* node.querySelectorAll('a[href]');
    }
  }
}

/// 主路径和兜底走相同的站内链接筛选及章名清洗。
List<_Link> _links(
  Iterable<dom.Element> anchors,
  String baseUrl, [
  Set<dom.Element> selected = const {},
]) {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return [];
  final links = <_Link>[];
  for (final a in anchors) {
    final url = _sameSiteUrl(a, base, baseUrl);
    if (url == null || url == '$baseUrl/') continue;
    final title = _cleanTitle(a.text);
    if (title.isNotEmpty) links.add(_Link(a, title, url, selected.contains(a)));
  }
  return links;
}

/// 原生计划 → 站内候选链接（与 [_links] 的过滤 / 清洗规则逐条一致）。
List<_Link> _linksFromNative(TocPagePlan plan, String baseUrl) {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return [];
  // 批 111：站内绝对路径 href（绝大多数目录链接）直接拼规范化 origin，
  // 免去每条链接一次 Uri.resolve；复杂 href 仍走原实现。
  final origin =
      base.host.isNotEmpty &&
          base.userInfo.isEmpty &&
          (base.scheme == 'http' || base.scheme == 'https')
      ? base.origin
      : null;
  final links = <_Link>[];
  for (final a in plan.anchors) {
    final url = _sameSiteUrlRaw(a.href, base, baseUrl, origin);
    if (url == null || url == '$baseUrl/') continue;
    final title = _cleanTitle(a.text);
    if (title.isEmpty) continue;
    links.add(
      _Link(
        null,
        title,
        url,
        a.inSelector,
        nativeId: a.id,
        nativeAncestors: a.ancestors,
      ),
    );
  }
  return links;
}

TocRead? _fallbackPick(List<TocEntry> out, int max) {
  if (out.length < 3) return null;
  // 【关键闸】光看「条数够、不像导航」还不够 —— 详情页侧栏的「推荐书」块
  // 也能凑出十几条同站链接（实测 xxsy.net 的 `dl dd a` 就圈到 18 条别的书）。
  // 章链接必有特征：标题像「第X章」，或 URL 落在章节路径（/chapter/、/read/、
  // 纯数字 html）。低于一半是章链接的，直接当「不是目录」跳过。
  final ext = nativeClassifyTocTitlesExt([for (final e in out) e.title]);
  final hasExt = ext != null && ext.length == out.length;
  var chapterLike = 0;
  for (var i = 0; i < out.length; i++) {
    final e = out[i];
    final isChapter = hasExt ? ext[i].chapterLike : _isChapterLink(e.title);
    if (isChapter || _chapterLikeUrl(e.url)) chapterLike++;
  }
  if (chapterLike * 2 < out.length) return null;
  if (!fallbackTitlesLookSane([for (final e in out) e.title])) return null;

  // 方向：先把「整份倒排」翻正；再信 DOM 顺序（目录容器里的顺序就是站方排的）。
  // 与 readTocFull 主路径同一套判据，避免兜底把倒着的目录原样交出去。
  final normalized = normalizeTocOrder(out);
  final trusted =
      normalized.length >= 30 || looksLikeFirstChapter(normalized.first.title);
  var ordered = normalized;
  var reversed = false;
  List<int?>? descOrds;
  if (hasExt) {
    final byUrl = <String, int?>{};
    for (var i = 0; i < out.length; i++) {
      byUrl.putIfAbsent(out[i].url, () => ext[i].descOrdinal);
    }
    descOrds = [for (final e in ordered) byUrl[e.url]];
  }
  if (trusted && _looksDescending(ordered, descOrds)) {
    ordered = ordered.reversed.toList(growable: false);
    reversed = true;
  }

  return TocRead(
    entries: _reindex(ordered).take(max).toList(growable: false),
    groups: 1,
    trusted: true,
    reversed: reversed,
    usedFallback: true,
  );
}

TocRead? _fallback(dom.Document root, String baseUrl, String sel, int max) {
  final ordered = <String>{if (sel.isNotEmpty) sel, ...kTocFallbackSelectors};
  for (final css in ordered) {
    List<dom.Element> nodes;
    try {
      nodes = root.querySelectorAll(css);
    } catch (_) {
      continue; // 非法 / 引擎不认的选择器 —— 静默跳过。
    }
    if (nodes.isEmpty) continue;

    final out = _dedupe(_links(_anchors(nodes), baseUrl));
    final picked = _fallbackPick(out, max);
    if (picked != null) return picked;
  }
  return null;
}

/// 供**规则路径**（ruleToc.chapterList）在结果为空时调用的同款兜底。
///
/// `source_repo.dart` 走的是 Legado 规则引擎，不经过 [readTocFull]；它的
/// chapterList 抓空时直接返回空 list（表现为 toc-empty）。本函数把「那一页的
/// 原始 HTML + 同一个选择器」重新过一遍通用兜底，等价于给规则路径补上回退。
///
/// 传进来的 `ruleSelector` 仅用于「尊重调用方」地优先试一次；通用列表照常兜。
TocRead? fallbackTocForRule(
  String html, {
  required String baseUrl,
  String? ruleSelector,
  int max = 3000,
}) => selectorFallbackToc(
  html,
  baseUrl: baseUrl,
  selector: ruleSelector,
  max: max,
);

/// 「开头」的形状：序章 / 楔子 / 引子 / 第 1 章 / `1~标题`。
final RegExp _firstPattern = RegExp(
  r'(序章|序言|楔子|引子|前言)|第\s*0?1\s*[章回节话]|^\s*0?1\s*[~～\-—–.、:：]',
);

/// 这份目录是不是整体倒序。三个条件必须同时成立 —— 少一条都可能把一本
/// 正序的书翻成倒的，那比不翻更糟。
bool _linkIsChapter(_Link l) => l.ext?.chapterLike ?? _isChapterLink(l.title);

bool _linkIsNav(_Link l) => l.ext?.navWord ?? _navWord.hasMatch(l.title);

List<int?>? _nativeDescOrds(List<TocEntry> es) {
  if (es.isEmpty) return const [];
  final ext = nativeClassifyTocTitlesExt([for (final e in es) e.title]);
  if (ext == null || ext.length != es.length) return null;
  return [for (final x in ext) x.descOrdinal];
}

bool _looksDescending(List<TocEntry> es, [List<int?>? nativeOrds]) {
  if (es.length < 20) return false;
  if (_firstPattern.hasMatch(es.first.title)) return false;
  final ords = <int>[];
  if (nativeOrds != null && nativeOrds.length == es.length) {
    for (final o in nativeOrds) {
      if (o != null) ords.add(o);
    }
  } else {
    for (final e in es) {
      final o = _ordinalOf(e.title);
      if (o != null) ords.add(o);
    }
  }
  if (ords.length < 20) return false;
  final firstO = ords.first;
  final lastO = ords.last;
  final lastIsFirst =
      (lastO >= 1 && lastO <= 3) || _firstPattern.hasMatch(es.last.title);
  if (firstO < 20 || !lastIsFirst) return false;
  var pairs = 0;
  var down = 0;
  for (var i = 1; i < ords.length; i++) {
    if (ords[i] == ords[i - 1]) continue;
    pairs++;
    if (ords[i] < ords[i - 1]) down++;
  }
  return pairs >= 10 && down * 10 >= pairs * 6;
}

/// 从章名里取序号：`第12章` / `12~标题` / `第五卷 12~标题`（取最后一个数字）。
int? _ordinalOf(String t) {
  // 两条正则都只认 ASCII 数字：中文序号标题（`第一千三百章`）直接跳过，
  // 不用让引擎全文跑两遍。
  var hasDigit = false;
  for (var i = 0; i < t.length; i++) {
    final c = t.codeUnitAt(i);
    if (c >= 0x30 && c <= 0x39) {
      hasDigit = true;
      break;
    }
  }
  if (!hasDigit) return null;
  final m1 = _ordChapterRe.firstMatch(t);
  if (m1 != null) return int.tryParse(m1.group(1)!);
  final m2 = _ordBareRe.firstMatch(t);
  if (m2 != null) return int.tryParse(m2.group(1)!);
  return null;
}

bool _isChapterLink(String title) =>
    _chapterPattern.hasMatch(title) || _looksNumeric(title);

List<TocEntry> _dedupe(List<_Link> links) {
  final seen = <String>{};
  final out = <TocEntry>[];
  for (final l in links) {
    if (!seen.add(l.url)) continue;
    out.add(TocEntry(title: l.title, url: l.url, index: out.length));
  }
  return out;
}

/// 原生计划路径用：去重同时保留每条链接的倒序检测序号（与 entries 对齐）。
({List<TocEntry> entries, List<int?> descOrds}) _dedupeWithDesc(
  List<_Link> links,
) {
  final seen = <String>{};
  final out = <TocEntry>[];
  final ords = <int?>[];
  for (final l in links) {
    if (!seen.add(l.url)) continue;
    out.add(TocEntry(title: l.title, url: l.url, index: out.length));
    ords.add(l.ext?.descOrdinal);
  }
  return (entries: out, descOrds: ords);
}

int _countOf(List<List<_Link>> groups) =>
    groups.fold<int>(0, (s, g) => s + g.length);

List<_Link>? _largestGroup(List<List<_Link>> groups) {
  if (groups.isEmpty) return null;
  var best = groups.first;
  for (final g in groups) {
    if (g.length > best.length) best = g;
  }
  return best;
}

/// 把候选链接按「它们共同所属的最深容器」分块。
///
/// 【为什么必须分块】真实的目录页（`shubennet` 的 `ONPK.html`）上有**两簇**
/// 章节链接：顶部「最新章节」十来条、**倒序**；下面「章节目录」是全书目录、
/// **正序**。旧实现把两簇混成一条按 DOM 顺序排的表 → 第 1 章成了「第六卷
/// 11」，也就是本该最后的一章。分块之后丢掉预览块，剩下的就是正序全书。
///
/// 判据用「最深的一个包含 ≥2 条候选的上层元素」当块身份：`<dl><dd><a>`
/// 会归到 `dl`，`<div class="vol"><ul><li><a>` 会归到各自的 `ul` —— 两个
/// 独立块天然分开，同一块内的卷内列表也不会被拆散。
_Split _splitClusters(List<_Link> links) {
  if (links.isEmpty) return _Split(const [], const [], 0, 0);

  // 批 113：原生计划路径单独走 int → int / int → List 的特化 Map，
  // 避免 DOM 路径的 Object 键装箱与类型分支。
  if (links.first.anchor == null) {
    final counts = <int, int>{};
    for (final l in links) {
      final ids = l.nativeAncestors;
      if (ids == null) continue;
      for (var i = 0; i < ids.length; i++) {
        final p = ids[i];
        counts[p] = (counts[p] ?? 0) + 1;
      }
    }
    final groups = <int, List<_Link>>{};
    for (final l in links) {
      var key = l.nativeId!;
      final ids = l.nativeAncestors;
      if (ids != null) {
        for (var i = 0; i < ids.length; i++) {
          final p = ids[i];
          if ((counts[p] ?? 0) >= 2) {
            key = p;
            break;
          }
        }
      }
      (groups[key] ??= <_Link>[]).add(l);
    }
    return _finishSplitClusters(groups);
  }

  // 每个节点子树里有多少候选链接（只看祖先链，O(n·深度)）。
  final counts = <Object, int>{};
  for (final l in links) {
    final a = l.anchor!;
    var p = a.parent;
    while (p != null) {
      counts[p] = (counts[p] ?? 0) + 1;
      p = p.parent;
    }
  }

  final groups = <Object, List<_Link>>{};
  for (final l in links) {
    final a = l.anchor!;
    var key = a;
    var p = a.parent;
    while (p != null) {
      if ((counts[p] ?? 0) >= 2) {
        key = p;
        break;
      }
      p = p.parent;
    }
    (groups[key] ??= <_Link>[]).add(l);
  }
  return _finishSplitClusters(groups);
}

_Split _finishSplitClusters<K extends Object>(Map<K, List<_Link>> groups) {
  // Map 按首次插入顺序迭代，正好是每块首条链接的 DOM 顺序。
  var list = groups.entries.toList();
  final total = list.length;
  if (total > 1) {
    // 「重复预览块」：这一块的链接全都在另一块里（同 URL）→ 它是顶部那块
    // 「最新章节」，不是目录。这是最硬的判据：预览块的每一条都必然出现在
    // 完整目录里，而真目录的两个分卷之间不会互相包含。
    final urlsByGroup = {
      for (final g in list) g.key: {for (final link in g.value) link.url},
    };
    final kept = <MapEntry<K, List<_Link>>>[];
    for (final g in list) {
      final urls = urlsByGroup[g.key]!;
      final dup = list.any(
        (h) =>
            h.value.length > g.value.length &&
            urls.every(urlsByGroup[h.key]!.contains),
      );
      if (!dup) kept.add(g);
    }
    if (kept.isNotEmpty) list = kept;
  }
  if (list.length > 1) {
    // 同一本书的章节都在同一个 URL 目录下。混进来的「同站别的书的最新章」
    // 目录不同、条数又明显少 → 排掉。
    var largest = list.first.value;
    for (final e in list) {
      if (e.value.length > largest.length) largest = e.value;
    }
    final dir = _dirOf(largest.first.url);
    final same = <MapEntry<K, List<_Link>>>[];
    for (final e in list) {
      if (_dirOf(e.value.first.url) == dir ||
          e.value.length * 2 >= largest.length) {
        same.add(e);
      }
    }
    if (same.isNotEmpty) list = same;
  }

  return _Split(
    [for (final e in list) e.value],
    [for (final e in list) e.key],
    total,
    total - list.length,
  );
}

/// 把一块展开成「这个容器里的全部链接」。
///
/// 【为什么要展开】强特征只认「第X章 / 序章 / 1~」这类名字，可真实的目录里
/// 一定有「上架感言」「终幕」「请假条」—— 它们同样是这一章，漏掉就是缺章。
/// 判对了容器之后，容器里的每一条都是章节，不该再按名字筛一遍。
///
/// 两条闸：容器是 body/html 时不展开（那种「容器」等于整页，一展开就把导航
/// 全收进来）；容器里的链接数超过已认到章数的三倍时也不展开（那不是目录，
/// 是整块页面）。
List<_Link> _expandGroup(
  Object container,
  Map<Object, _Link> byAnchor,
  List<_Link> group, [
  TocPagePlan? plan,
]) {
  if (group.isEmpty) return group;
  if (container is dom.Element) {
    if (container.localName == 'body' || container.localName == 'html') {
      return group;
    }
    final anchors = container.querySelectorAll('a[href]');
    if (anchors.length > group.length * 3) return group;
    final out = <_Link>[];
    final seen = <dom.Element>{};
    for (final a in anchors) {
      final l = byAnchor[a];
      if (l == null || !seen.add(a)) continue;
      if (_linkIsNav(l)) continue;
      out.add(l);
    }
    return out.length >= group.length ? out : group;
  }
  // 原生计划路径：容器身份是节点 id，锚点子树按祖先链判定。
  final id = container as int;
  if (plan != null && (id == plan.bodyId || id == plan.htmlId)) return group;
  if (plan == null) return group;
  final limit = group.length * 3;
  final out = <_Link>[];
  final seen = <Object>{};
  var rawCount = 0;
  for (final a in plan.anchors) {
    final anc = a.ancestors;
    var hit = false;
    for (var i = 0; i < anc.length; i++) {
      if (anc[i] == id) {
        hit = true;
        break;
      }
    }
    if (!hit) continue;
    rawCount++;
    if (rawCount > limit) return group;
    final l = byAnchor[a.id];
    if (l == null) continue;
    if (!seen.add(l.anchorKey)) continue;
    if (_linkIsNav(l)) continue;
    out.add(l);
  }
  return out.length >= group.length ? out : group;
}

/// 目录容器里可能混着的翻页 / 导航链接，展开时排掉。
final RegExp _navWord = RegExp(
  r'^\s*(上一页|下一页|上一頁|下一頁|首页|尾页|末页|上一章|下一章|返回目录|目录|章节目录|查看全部)$',
);

String _dirOf(String url) {
  final p = Uri.tryParse(url)?.path ?? '';
  final i = p.lastIndexOf('/');
  return i < 0 ? '' : p.substring(0, i + 1);
}

/// 把目录方向纠正成「从第一章往后」。
///
/// 【为什么需要】两种真实形态都会让扒出来的书从结尾开始：
///   · 详情页只挂「最新章节」那一段（十来条，最新在前）；
///   · 目录页本身就是倒序（新章在顶部，老章翻到底）。
///
/// 【为什么只整体翻转、不全量排序】番外 / 序章 / 楔子没有序号，按序号排序
/// 会把它们扔到全书最前面或最后面。整体翻转不改变任何两章的相对关系，
/// 只把方向正过来 —— 对「页面上本来就是正序但序号有跳号」的站也不会造成
/// 破坏（那种站 desc 不占优，直接原样返回）。
///
/// 判据用「相邻比较的递减次数占优」而不是只看首尾：目录中间夹着「番外」
/// 这类无序章时首尾比较会误判。
///
/// 【两条硬闸】
///   · 第一条就自称开头（`序章` / `第1章` / `1~`）→ 绝不翻。书名再乱，
///     「序章」不会变成别的；这一条比任何统计都硬。
///   · 序号覆盖率不到八成 → 不翻。混着「第五卷 207~xx / 上架感言 / 终幕」
///     的书，序号根本定不出谁在前，按它翻只会把正序翻成倒序。
List<TocEntry> normalizeTocOrder(List<TocEntry> entries) {
  if (entries.length < 3) return entries;
  if (looksLikeFirstChapter(entries.first.title)) return entries;
  final ords = tocOrdinals([for (final e in entries) e.title]);
  final known = ords.whereType<int>().toList();
  if (known.length * 10 < entries.length * 8) return entries;

  var desc = 0;
  var asc = 0;
  for (var i = 1; i < known.length; i++) {
    if (known[i] < known[i - 1]) {
      desc++;
    } else if (known[i] > known[i - 1]) {
      asc++;
    }
  }
  // 递减要「压倒性」才算倒序：正常目录里也会因为番外/插叙出现个别递减。
  if (desc <= asc * 3 || desc * 10 < known.length * 7) return entries;
  return _reindex(entries.reversed.toList(growable: false));
}

/// 这一章看起来是不是**全书开头**。
///
/// 用于两件事：不再把「第一条就是序章」的目录翻成倒的；以及 dry_run 时
/// 判断「我说这是第 1 章，它真的是开头吗」。
final RegExp _firstChapterPattern = RegExp(
  r'^\s*(序章|序言|序幕|楔子|引子|前言|引言|卷首'
  r'|第\s*[0０]\s*[章回节話话]'
  r'|第\s*[1１一]\s*[章回节話话]'
  r'|0{0,3}1\s*[~～\-—–.、:：]'
  r'|Chapter\s*0*1\b)',
  caseSensitive: false,
);

bool looksLikeFirstChapter(String title) =>
    _firstChapterPattern.hasMatch(title.trim());

/// 翻转 / 合并之后 index 已经不代表位置了，重排一遍。
///
/// 抓取时按 `toc[i]` 取章，不看 index；但 index 会进 [TocEntry.toJson] 给
/// 模型看，留着旧值会让「第 0 章 / 第 808 章」这种矛盾数字混进工具结果。
List<TocEntry> _reindex(List<TocEntry> entries) => [
  for (var i = 0; i < entries.length; i++)
    TocEntry(title: entries[i].title, url: entries[i].url, index: i),
];

/// 「第X卷 [卷副题] 第Y章」—— group(1)=卷号，group(2)=章号。
///
/// 卷副题可有可无（`第三卷 第193章` / `第四卷 风起海外 第364章`），
/// 所以中间用惰性吞掉，取到的是**第一个**「第…章」，不是卷副题里的数字。
final RegExp _mixedVolumeChapter = RegExp(
  r'^\s*第\s*([0-9０-９零一二三四五六七八九十百千两]{1,6})\s*[卷部]'
  r'[\s\S]*?第\s*([0-9０-９零一二三四五六七八九十百千万两]{1,10})\s*[章回节话篇集]',
  caseSensitive: false,
);

/// 从章节名里取序号（阿拉伯 / 全角 / 中文数字都认）。取不到返回 null。
int? chapterOrdinal(String title) {
  // 【v1.29.2】先看「第X卷 第Y章」混排（readnovel 实测 2714 条里 2253 条长这样）。
  // 必须排在通用「第N章/卷」前面 —— 否则「第一卷 第193章」会被下面第一条正则
  // 拿「第一卷」里的 1 当章号，几千章全被排成 1/2/3。
  final mixed = _mixedVolumeChapter.firstMatch(title);
  if (mixed != null) {
    final ch = (mixed.group(2) ?? '').trim();
    return chineseToInt(ch) ?? int.tryParse(_toHalfWidth(ch));
  }
  // 「副题里带章号」的写法（`第四卷 风起海外 第四百八十八 宝鼎再现`、
  // `第十卷 魔界之战 一千八百零五章 …`）—— 同样要取章号，不能取卷号。
  final vs = _volumeWithSubtitle.firstMatch(title.trim());
  if (vs != null) {
    final n = _subtitleChapterNumber((vs.group(2) ?? '').trim());
    if (n != null) return n;
  }
  final arabic = _volArabicRe.firstMatch(title);
  if (arabic != null) {
    return int.tryParse(_toHalfWidth(arabic.group(1)!));
  }
  // 【v1.26.86】「第五卷 207~院长的亲笔信」：先取卷内那个序号，别把「五」当章号。
  // 混排站点（卷名与章节名写成一条）全靠这一条，否则这一章会被排到第 5 位。
  final inVolume = _volInVolumeRe.firstMatch(title);
  if (inVolume != null) {
    return int.tryParse(_toHalfWidth(inVolume.group(1)!));
  }
  final chinese = _volChineseRe.firstMatch(title);
  if (chinese != null) return chineseToInt(chinese.group(1)!);
  final bare = _volBareRe.firstMatch(title);
  if (bare != null) return int.tryParse(bare.group(1)!);
  return null;
}

String _toHalfWidth(String s) {
  final sb = StringBuffer();
  for (final r in s.runes) {
    if (r >= 0xFF10 && r <= 0xFF19) {
      sb.writeCharCode(r - 0xFF10 + 0x30);
    } else {
      sb.writeCharCode(r);
    }
  }
  return sb.toString();
}

/// 中文数字转整数。只处理章节号会出现的范围（1 ~ 99999）。
///
/// 「一百三十」→130，「两千零五」→2005，「十」→10。不做「零」的位权运算
/// 以外的特殊处理 —— 章节名里不会出现「一百零五万」这种。
int? chineseToInt(String s) {
  if (s.isEmpty) return null;
  const digits = {
    '零': 0,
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
  const units = {'十': 10, '百': 100, '千': 1000, '万': 10000};

  var total = 0;
  var section = 0; // 「万」之前的累计
  var num = 0;
  for (final ch in s.split('')) {
    final d = digits[ch];
    if (d != null) {
      num = d;
      continue;
    }
    final u = units[ch];
    if (u == null) return null;
    if (u == 10000) {
      section = (section + (num == 0 && section == 0 ? 1 : num)) * u;
      total += section;
      section = 0;
      num = 0;
    } else {
      // 「十五」= 10 + 5：十前面没有数字时按 1 算。
      section += (num == 0 ? 1 : num) * u;
      num = 0;
    }
  }
  return total + section + num;
}

/// 这个链接是不是「卷」而不是「章」。
///
/// 老站（尤其是出版向的）目录分两层：目录页只列「第一卷 / 第二卷 / 卷三」，
/// 章节在各自的卷页里。只读目录页，认出来的是几个卷名 —— 照它扒，一章正文
/// 都抽不到；用户看到的就是「扒不下来」。
///
/// 判据收得紧：必须**整条就是卷名**（可以带副标题），不能是「第三卷 第三章」
/// 这种把章写进卷里的。宁可漏判（当章抓、失败跳过），也别把真章误当卷。
///
/// 【v1.26.86】再加一条：卷名后面跟「数字 + 分隔符 + 标题」的不是卷，是章
/// （`第五卷 207~院长的亲笔信`）。判成卷的代价不只是少一章 —— 调用方会把
/// 它当卷页去「展开」，拿一章的正文页当目录解析，抓回来一堆导航链接。
final RegExp _volumeTitle = RegExp(
  r'^\s*(第\s*[0-9０-９零一二三四五六七八九十百千两]+\s*[卷部]'
  r'|卷\s*[0-9０-９零一二三四五六七八九十]+'
  r'|Volume\s*\d+)'
  r'(\s*[:：\-_—·]?\s*(?![0-9０-９]{1,5}\s*[~～\-—–.、:：])\S.{0,30})?$',
  caseSensitive: false,
);

/// 批量分类目录标题：`ordinal` = [chapterOrdinal]，`isVolume` = [isVolumeTitle]。
///
/// 原生（Rust `han_toc_classify`）可用时一次 FFI 算完整页/整本目录；
/// 非 Android / 旧 so / 返回异常 / 数量对不上时回落 Dart 原实现。
List<TocTitleClass> classifyTocTitles(List<String> titles) {
  if (titles.isEmpty) return const <TocTitleClass>[];
  final native = nativeClassifyTocTitles(titles);
  if (native != null && native.length == titles.length) return native;
  return [
    for (final t in titles) (ordinal: chapterOrdinal(t), isVolume: isVolumeTitle(t)),
  ];
}

/// 批量取章号（`chapterOrdinal`）。原生批量优先，失败回落 Dart。
List<int?> tocOrdinals(List<String> titles) {
  if (titles.isEmpty) return const <int?>[];
  final native = nativeClassifyTocTitles(titles);
  if (native != null && native.length == titles.length) {
    return [for (final c in native) c.ordinal];
  }
  return [for (final t in titles) chapterOrdinal(t)];
}

bool isVolumeTitle(String title) {
  final t = title.trim();
  if (!_volumeTitle.hasMatch(t)) return false;
  // 【v1.29.2】「卷号 + 章号」混排的一条**章**不是卷。
  //
  // 真站实证（readnovel.com《凡人修仙传》目录，2714 条链接里 2253 条长这样）：
  //   `第三卷 第一百九十三章 敌友之分（求月票了）`
  // 站方把每一章都写成「第X卷 第Y章 章名」。旧判据把 2253 条全判成卷 →
  // `planVolumeExpansion` 认成「近 2700 个卷名、一个章节都没有」→ 逐条去抓
  // 「卷页」（其实是正文页）、把「上一章/下一章」当目录收回来，整本目录作废。
  // 用户在书架上看到的就是「扒了 700 多章，入库只剩第一卷」。
  //
  // 判据：卷号后面跟着一个**更大的**章号 → 这是卷内章节的混排写法，不是卷。
  // （章号 ≤ 卷号的「第三卷 第三章 相遇」维持旧判定：宁可漏判成章，也不要把
  //  真卷名误判成章而放弃展开 —— 那是「扒不下一章」的老毛病。）
  final mc = _mixedVolumeChapter.firstMatch(t);
  if (mc != null) {
    final rawVol = (mc.group(1) ?? '').trim();
    final rawCh = (mc.group(2) ?? '').trim();
    final vol = chineseToInt(rawVol) ?? int.tryParse(_toHalfWidth(rawVol));
    final ch = chineseToInt(rawCh) ?? int.tryParse(_toHalfWidth(rawCh));
    if (vol == null || ch == null || ch > vol) return false;
  }
  // 【v1.29.2·补】同一站还有这几种写法（实测 17 条）：
  //   `第四卷 风起海外 第四百八十八 宝鼎再现`（卷副题 + 章号 + 章名，没有「章」字）
  //   `第十卷 魔界之战 一千八百零五章 一抓，一拳，一掌`（章号前没有「第」）
  // 它们同样是「卷内的一章」。判据：卷副题里出现三位以上的数字（阿拉伯或中文）
  // 就按章处理 —— 真卷名的副题是「风起海外 / 魔界之战 / 龙城」这种，不带数字。
  // 方向仍是**宁可漏判成卷**：漏判只损失一次卷展开，误判会把整本目录搞坏。
  final vs = _volumeWithSubtitle.firstMatch(t);
  if (vs != null) {
    final rawVol = (vs.group(1) ?? '').trim();
    final vol = chineseToInt(rawVol) ?? int.tryParse(_toHalfWidth(rawVol));
    final ch = _subtitleChapterNumber((vs.group(2) ?? '').trim());
    if (ch != null && (vol == null || ch > vol)) return false;
  }
  // 【v1.29.3】章名自带「第N卷」前缀时，靠章的特征认回它是章。
  //
  // 真站实证（用户的 771 章目录页）：章名长成
  //   `第二卷 序章` / `第三卷 请假条` / `第四卷 序章（4600字）` / `第五卷 终幕`
  // 一共 11 条。它们全都是**章**，只是站方在章名前重复印了一次卷号。
  // 旧判据把 11 条判成卷 → `planVolumeExpansion` 看到「11 卷里 7 卷有章」→
  // 判为分卷目录 → 调用方拿章节正文页地址当卷页去抓 → 整份目录作废，
  // 用户在书架上看到「扒了 763 章、只剩 154 章」。
  //
  // 放在所有既有判据之后、`return true` 之前：`_volumeTitle` 已经先筛过
  // 「长得像卷名」才会走到这里，所以这道闸不会伤到正常章名。
  if (_looksLikeChapterSubtitle(t)) return false;
  return true;
}

/// 「长得像卷名、其实是章名」的判据（任一命中即认为是章）。
///
/// 只看**卷号后面那一截**——卷号本身（`第二卷`）不能作为判据，否则真卷名
/// `第二卷 星河` 也会被误判。
bool _looksLikeChapterSubtitle(String t) {
  // ① 波浪号是章副标题的分隔符（`终幕~假期结束`）。卷名不这么写。
  if (_tildeRe.hasMatch(t)) return true;
  // ② 作者的话、卷首卷尾的独立篇 —— 它们永远是章，不是卷。
  //
  // 【为什么不放「终章」】`第六卷 终章` 是真卷名（很多站用「终章」表示终卷，
  // 那一卷的名字就叫终章）。而 `终幕 / 序章` 作为**卷名**几乎不存在，
  // 只会是章名。判据要往「宁可漏判成卷」这一侧偏：漏判只损失一次卷展开，
  // 误判会把整份目录搞坏。
  if (_chapterSubtitleHintRe.hasMatch(t)) {
    return true;
  }
  // ③ 括号里的字数（`（4600字）`）：卷名不带字数。
  if (_wordCountParenRe.hasMatch(t)) return true;
  // 【为什么不在这里判「卷号后面跟着章号」】那件事已经由上面
  // `_mixedVolumeChapter` / `_volumeWithSubtitle` 做了，而且它们刻意守着
  // 「章号 ≤ 卷号的维持旧判定」——`第三卷 第三章 相遇` 是真卷名的可能性
  // 更大，判成章会让那次卷展开丢掉。这里再判一遍就会推翻那个约定。
  // 本函数只处理「卷号 + 非章号特征」的那一类（序章 / 请假条 / 波浪号 /
  // 字数括号），也就是上面三条。
  return false;
}

/// `第X卷 副题…` —— group(1)=卷号，group(2)=卷名之后的所有内容。
final RegExp _volumeWithSubtitle = RegExp(
  r'^\s*第\s*([0-9０-９零一二三四五六七八九十百千两]{1,6})\s*[卷部]\s*([\s\S]*)$',
  caseSensitive: false,
);

/// 从「卷副题」里找章号：先找带「章/回/节/话/篇/集」的，再找三位以上数字。
int? _subtitleChapterNumber(String sub) {
  final marked = _subtitleMarkedRe.firstMatch(sub);
  if (marked != null) {
    final n = marked.group(1)!;
    return chineseToInt(n) ?? int.tryParse(_toHalfWidth(n));
  }
  final arabic = _subtitleArabicRe.firstMatch(sub);
  if (arabic != null) return int.tryParse(_toHalfWidth(arabic.group(1)!));
  final cn = _subtitleCnRe.firstMatch(sub);
  if (cn != null) {
    final v = chineseToInt(cn.group(0)!);
    if (v != null && v >= 100) return v;
  }
  return null;
}

/// 「这一页是某一章的正文」的识别结果，以及从它回到目录 / 第一章的路。
class ChapterPageHint {
  const ChapterPageHint({
    required this.isChapterPage,
    this.tocUrl,
    this.firstUrl,
    this.prevUrl,
  });

  /// 这页看起来是**一章正文**（不是目录、不是详情页）。
  final bool isChapterPage;

  /// 页面上「返回目录 / 目录 / 章节列表」指向的地址。
  final String? tocUrl;

  /// 页面上「开始阅读 / 从头开始 / 第一章」指向的地址。
  final String? firstUrl;

  /// 页面上「上一章」指向的地址。为 null 往往意味着**这就是第一章** ——
  /// 抓书时它是「从这一页开始顺『下一章』」的合法起点。
  final String? prevUrl;

  bool get hasWayBack => tocUrl != null || firstUrl != null;
}

/// 识别「这一页是不是某一章的正文」，并顺手找出回到目录的两个入口。
///
/// 【为什么必须做】
/// 用户（和模型）拿到的链接经常是「随便点开的一章」：搜索结果点进去、
/// 排行榜点进去、别人分享的「第 237 章」。拿这个地址当目录抓，`readToc`
/// 会把页面上的「上一章 / 下一章」当成章节，做出来的书从第 237 章开始、
/// 只有两三章 —— 而且工具不会报错。
///
/// 章节页本身一定带着站内导航：「上一章 / 下一章」成对出现，「返回目录」
/// 指向真目录。顺着它回去，才能真正从第一章开始。
///
/// 【判据为什么要分两种】
/// 只数「上一章 / 下一章」不够：有些站的目录页也放「上一页 / 下一页」。
/// 所以主判据是「有上一章/下一章（章，不是页）」，副判据是「标题是章名
/// **并且**有目录入口」—— 后者覆盖那些把导航做成图标、文字里没有「上一章」
/// 的站。
ChapterPageHint readChapterPage(String html, {required String baseUrl}) {
  final scan = PageNavNative.scan(html);
  if (scan != null) {
    if (_hintCacheValid &&
        identical(scan, _hintCacheScan) &&
        identical(html, _hintCacheHtml) &&
        baseUrl == _hintCacheBaseUrl) {
      return _hintCacheValue!;
    }
    final result = _nativeChapterHint(scan, baseUrl);
    _hintCacheValid = true;
    _hintCacheScan = scan;
    _hintCacheHtml = html;
    _hintCacheBaseUrl = baseUrl;
    _hintCacheValue = result;
    return result;
  }
  final root = html_parser.parse(html);
  return _buildChapterHint(
    _navigationLinks(root, baseUrl, 12),
    root.querySelector('h1')?.text ?? '',
    root.querySelector('title')?.text ?? '',
  );
}

// readChapterPage 的同页缓存：`scrape_tools` 会对同一 body 连续调 2~3 次。
// 键同时校验 scan/html 对象与 baseUrl，不同页面或测试注入的新 scan 自动失效。
bool _hintCacheValid = false;
PageNavScan? _hintCacheScan;
String? _hintCacheHtml;
String? _hintCacheBaseUrl;
ChapterPageHint? _hintCacheValue;

/// 原生扫描版：**先按链接文字筛，再做 URL 解析**。
///
/// 目录页动辄 700+ 条章节链接，旧实现先把每个 `<a>` 都 `Uri.resolve` 一遍、
/// 生成 700+ 条链接记录，再靠正则丢掉 99%。判定只看文字，所以先跑正则，
/// 只有命中的少数几条才解析 URL，语义与 [_buildChapterHint] 完全一致。
ChapterPageHint _nativeChapterHint(PageNavScan scan, String baseUrl) {
  var chapterSteps = 0;
  String? tocUrl;
  String? firstUrl;
  String? prevUrl;
  final base = Uri.tryParse(baseUrl);
  if (base != null) {
    for (final a in scan.anchors) {
      final text = _flatWs(a.text).trim();
      if (text.isEmpty || text.length > 12) continue;
      final isStep = _chapterStepRe.hasMatch(text);
      final isToc = !isStep && _tocWordsRe.hasMatch(text);
      final isFirst = !isStep && !isToc && _firstWordsRe.hasMatch(text);
      if (!isStep && !isToc && !isFirst) continue;
      final url = _sameSiteUrlRaw(a.href, base, baseUrl);
      if (url == null) continue;
      if (isStep) {
        chapterSteps++;
        if (_prevStepRe.hasMatch(text)) prevUrl ??= url;
      } else if (isToc) {
        tocUrl ??= url;
      } else {
        firstUrl ??= url;
      }
    }
  }
  return _finishChapterHint(chapterSteps, tocUrl, firstUrl, prevUrl, scan.h1, scan.title);
}

ChapterPageHint _buildChapterHint(
  Iterable<(String, String)> links,
  String h1RawText,
  String titleRawText,
) {
  var chapterSteps = 0;
  String? tocUrl;
  String? firstUrl;
  String? prevUrl;

  for (final (text, url) in links) {
    if (_chapterStepRe.hasMatch(text)) {
      chapterSteps++;
      if (_prevStepRe.hasMatch(text)) prevUrl ??= url;
    } else if (_tocWordsRe.hasMatch(text)) {
      tocUrl ??= url;
    } else if (_firstWordsRe.hasMatch(text)) {
      firstUrl ??= url;
    }
  }
  return _finishChapterHint(chapterSteps, tocUrl, firstUrl, prevUrl, h1RawText, titleRawText);
}

ChapterPageHint _finishChapterHint(
  int chapterSteps,
  String? tocUrl,
  String? firstUrl,
  String? prevUrl,
  String h1RawText,
  String titleRawText,
) {
  // 标题里的章序号：`<h1>第237章 …</h1>` 或 `<title>第237章 …_站名</title>`
  // 空/纯空白的 `<h1>` 不能屏蔽 `<title>`（有些站 h1 里只放图标或占位）。
  final h1Text = h1RawText.trim();
  final heading = h1Text.isNotEmpty ? h1RawText : titleRawText;
  final hasOrdinal =
      chapterOrdinal(_flatWs(heading).trim()) != null;

  final isChapterPage = chapterSteps > 0 || (hasOrdinal && tocUrl != null);
  return ChapterPageHint(
    isChapterPage: isChapterPage,
    tocUrl: tocUrl,
    firstUrl: firstUrl,
    prevUrl: prevUrl,
  );
}

/// 在章节页里找「这本书的详情页 / 书页」。
///
/// 【为什么需要】用户（和模型）常常只能给到一章的地址：搜索结果点进去、
/// 别人分享的「第 237 章」。有的站章节页上没有「返回目录」这四个字，导航
/// 只有一个「书籍详情 / 作品详情 / 返回书页」—— 那是唯一能回到「完整目录」
/// 的路：章节页 → 书籍详情页 → 详情页上的「查看完整目录」→ 第 1 章。
///
/// 只在链接文字**基本就是**详情词时才算，避免把正文里「详情见下」这类
/// 句子当成入口。
String? findBookPageLink(String html, {required String baseUrl}) {
  return _findNavigationLink(html, baseUrl, 14, _bookExactRe, _bookLooseRe);
}

/// 在详情页里找「开始阅读 / 第一章」——拿到第一章的正文地址。
///
/// 【用途】有的站详情页上根本没有「完整目录」这个链接（目录在 JS 里滚出来），
/// 但有「开始阅读」按钮。那条路同样能抓全：第一章 → 顺「下一章」串到底，
/// 天然正序、天然完整，比硬拆详情页上那十来条「最新章节」靠谱得多。
String? findFirstChapterLink(String html, {required String baseUrl}) {
  return _findNavigationLink(
    html,
    baseUrl,
    12,
    _firstChapterExactRe,
    _firstChapterLooseRe,
  );
}

/// 在页面里找「完整目录」的入口。
///
/// 详情页往往只挂十来条最新章节（还常常是倒序），真正的目录在另一个地址。
/// 页面上那个「查看完整目录 / 章节目录 / 全部章节」的链接就是钥匙 ——
/// 抓它，才能从第一章开始。
///
/// 只在链接文字**基本就是**目录词时才算，避免把「目录」二字出现在正文里的
/// 链接误判（如书评「这本书的目录」）。
String? findTocEntryLink(String html, {required String baseUrl}) {
  return _findNavigationLink(
    html,
    baseUrl,
    14,
    _tocEntryExactRe,
    _tocEntryLooseRe,
  );
}

/// ECMAScript `\s` 集合（`RegExp(r'\s+')` 的实际口径，不含 U+0085）。
bool _isEcmaWs(int c) =>
    (c >= 0x09 && c <= 0x0D) ||
    c == 0x20 ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000 ||
    c == 0xFEFF;

/// 手工把 `\s+` 折叠成单个空格；没有空白时直接返回原串，不分配。
String _flatWs(String raw) {
  final n = raw.length;
  // 批 113 快速路径：绝大多数标题只有普通单空格，直接返回原串省掉 StringBuffer。
  var fast = true;
  var prevWs = false;
  for (var i = 0; i < n; i++) {
    final c = raw.codeUnitAt(i);
    if (c == 0x20) {
      if (i == 0 || i == n - 1 || prevWs) {
        fast = false;
        break;
      }
      prevWs = true;
    } else if (_isEcmaWs(c)) {
      fast = false;
      break;
    } else {
      prevWs = false;
    }
  }
  if (fast) return raw;
  var i = 0;
  while (i < n && !_isEcmaWs(raw.codeUnitAt(i))) {
    i++;
  }
  if (i == n) return raw;
  final sb = StringBuffer();
  var start = 0;
  while (i < n) {
    if (_isEcmaWs(raw.codeUnitAt(i))) {
      if (i > start) sb.write(raw.substring(start, i));
      sb.writeCharCode(0x20);
      i++;
      while (i < n && _isEcmaWs(raw.codeUnitAt(i))) {
        i++;
      }
      start = i;
    } else {
      i++;
    }
  }
  if (start < n) sb.write(raw.substring(start));
  return sb.toString();
}

String _cleanTitle(String raw) {
  // 批 113 快速路径：无首尾空白、只有单个内部 ASCII 空格时原串即清洗结果。
  final n = raw.length;
  var clean = n > 0;
  if (clean) {
    var prevWs = false;
    for (var i = 0; i < n; i++) {
      final c = raw.codeUnitAt(i);
      if (c == 0x20) {
        if (i == 0 || i == n - 1 || prevWs) {
          clean = false;
          break;
        }
        prevWs = true;
      } else if (_isEcmaWs(c)) {
        clean = false;
        break;
      } else {
        prevWs = false;
      }
    }
  }
  var t = clean ? raw : _flatWs(raw).trim();
  // 章节名尾巴上的站名水印：「第一章 xxx_笔趣阁」。
  // 无水印分隔符时直接跳过正则，目录页 700+ 链接能省掉绝大多数匹配。
  if (t.contains('_') || t.contains('|')) {
    final m = _watermarkRe.firstMatch(t);
    if (m != null) t = t.substring(0, m.start).trim();
  }
  if (t.length > 80) {
    // 不在代理对中间截断，避免留下孤立高代理字符。
    var end = 80;
    if (end < t.length &&
        (t.codeUnitAt(end - 1) & 0xFC00) == 0xD800 &&
        (t.codeUnitAt(end) & 0xFC00) == 0xDC00) {
      end = 79;
    }
    t = t.substring(0, end);
  }
  return t;
}

bool _looksNumeric(String s) => _numericOnlyRe.hasMatch(s);

/// URL 看起来像不像「一章正文页」：章节路径或「数字.html」结尾。
///
/// 用于兜底校验时给「书名不像第X章」的站补一条旁证 —— 章节链接通常落在
/// `/chapter/…`、`/read/…`、`/nchapter/…` 之类的路径，或 `12345.html` 这种
/// 纯数字文件名。侧栏「推荐书」链接一般是 `/book/123`，不会被这条命中。
bool _chapterLikeUrl(String url) {
  final p = (Uri.tryParse(url)?.path ?? '').toLowerCase();
  if (p.isEmpty) return false;
  if (p.contains('/chapter') ||
      p.contains('/read') ||
      p.contains('/nchapter')) {
    return true;
  }
  return _chapterLikeUrlRe.hasMatch(p);
}

/// 同一「路径目录」下的链接算一章。
///
/// 目录页的章节链接通常是 `/book/123/45678.html`，共同前缀是
/// `/book/123/`。用「最长公共目录前缀」把推荐位（`/book/999/...`）排掉。
///
/// 【占比门槛是硬的】命中不到一半就返回空。真实反例：SF 的目录页只渲染出
/// 十几章（其余靠分页），页面里同时还挂着整站的新书推荐 —— 这时候「同前缀」
/// 会指向 `/Novel/`，把别的书当章节收进来。宁可返回空、让调用方去要一个
/// `chapter_selector`，也不能拿一整站的链接去拼书。
List<TocEntry> _byPrefix(List<TocEntry> items) {
  if (items.length <= 3) return items;
  final dirs = <String, List<TocEntry>>{};
  for (final e in items) {
    final p = Uri.tryParse(e.url)?.path ?? '';
    final i = p.lastIndexOf('/');
    // i<=0：`/x.html` 这种根下的文件没有「目录」可言，不进候选。
    final dir = i <= 0 ? '' : p.substring(0, i + 1);
    if (dir.isEmpty) continue;
    dirs.putIfAbsent(dir, () => <TocEntry>[]).add(e);
  }
  if (dirs.isEmpty) return items;
  final ranked = dirs.entries.toList()
    ..sort((a, b) {
      final c = b.value.length.compareTo(a.value.length);
      if (c != 0) return c;
      // 条数并列时取更深的目录：同一本书的章节都挤在一个子目录里。
      return b.key.length.compareTo(a.key.length);
    });
  final best = ranked.first;
  if (best.value.length * 2 < items.length) return const [];
  return best.value;
}

String? _sameSiteUrl(dom.Element a, Uri base, String baseUrl) =>
    _sameSiteUrlRaw(a.attributes['href'] ?? '', base, baseUrl);

String? _sameSiteUrlRaw(
  String rawHref,
  Uri base,
  String baseUrl, [
  String? origin,
]) {
  final href = rawHref.trim();
  if (href.isEmpty || href.startsWith('javascript:') || href.startsWith('#')) {
    return null;
  }
  // 批 111 快速路径：`/...` 形式的纯 ASCII 安全路径直接拼 origin。
  // 批 113：把 `%`/`\`/`#`/`/.`/`..` 检查合并进同一次字符扫描，省掉 6 次 contains。
  if (origin != null &&
      href.length > 1 &&
      href.codeUnitAt(0) == 0x2F &&
      href.codeUnitAt(1) != 0x2F) {
    var safe = true;
    for (var i = 1; i < href.length; i++) {
      final c = href.codeUnitAt(i);
      final ok =
          (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A) ||
          c == 0x2D || // -
          c == 0x2E || // .
          c == 0x5F || // _
          c == 0x7E || // ~
          c == 0x2F || // /
          c == 0x3A || // :
          c == 0x40 || // @
          c == 0x21 || // !
          c == 0x24 || // $
          c == 0x26 || // &
          c == 0x27 || // '
          c == 0x28 || // (
          c == 0x29 || // )
          c == 0x2A || // *
          c == 0x2B || // +
          c == 0x2C || // ,
          c == 0x3B || // ;
          c == 0x3D || // =
          c == 0x3F; // ?
      if (!ok) {
        safe = false;
        break;
      }
      if (c == 0x2E) {
        final prev = href.codeUnitAt(i - 1);
        if (prev == 0x2E || prev == 0x2F) {
          safe = false;
          break;
        }
      }
    }
    if (safe) {
      final url = '$origin$href';
      return url.isEmpty || url == baseUrl ? null : url;
    }
  }
  try {
    final target = base.resolve(href);
    if (base.host.isNotEmpty &&
        target.host.isNotEmpty &&
        target.host != base.host) {
      return null;
    }
    final url = target.toString();
    return url.isEmpty || url == baseUrl ? null : url;
  } catch (_) {
    return null;
  }
}

Iterable<(String, String)> _navigationLinks(
  dom.Document root,
  String baseUrl,
  int maxLength,
) sync* {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return;
  for (final a in root.querySelectorAll('a[href]')) {
    final text = _flatWs(a.text).trim();
    if (text.isEmpty || text.length > maxLength) continue;
    final url = _sameSiteUrl(a, base, baseUrl);
    if (url != null) yield (text, url);
  }
}

/// 原生扫描版 find*：同样**先按文字筛，再做 URL 解析**。
///
/// 只有 exact / loose 命中的链接才 `Uri.resolve`；non-exact 在已有 loose 候选
/// 后直接跳过，不解析 URL。与 [_pickNavigationLink] 的“exact 绝对优先、否则
/// 首个有效 loose”语义一致（URL 解析失败或跨站的链接仍视作未命中）。
String? _pickNativeNavigationLink(
  List<PageNavAnchor> anchors,
  String baseUrl,
  int maxLength,
  RegExp exact,
  RegExp loose,
) {
  final base = Uri.tryParse(baseUrl);
  if (base == null) return null;
  String? looseHit;
  for (final a in anchors) {
    final text = _flatWs(a.text).trim();
    if (text.isEmpty || text.length > maxLength) continue;
    final isExact = exact.hasMatch(text);
    if (!isExact && (looseHit != null || !loose.hasMatch(text))) continue;
    final url = _sameSiteUrlRaw(a.href, base, baseUrl);
    if (url == null) continue;
    if (isExact) return url;
    looseHit ??= url;
  }
  return looseHit;
}

String? _pickNavigationLink(
  Iterable<(String, String)> links,
  RegExp exact,
  RegExp loose,
) {
  String? looseHit;
  for (final (text, url) in links) {
    if (exact.hasMatch(text)) return url;
    if (looseHit == null && loose.hasMatch(text)) looseHit = url;
  }
  return looseHit;
}

String? _findNavigationLink(
  String html,
  String baseUrl,
  int maxLength,
  RegExp exact,
  RegExp loose,
) {
  final scan = PageNavNative.scan(html);
  if (scan != null) {
    return _pickNativeNavigationLink(
      scan.anchors,
      baseUrl,
      maxLength,
      exact,
      loose,
    );
  }
  return _pickNavigationLink(
    _navigationLinks(html_parser.parse(html), baseUrl, maxLength),
    exact,
    loose,
  );
}
