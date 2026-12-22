/// 逐章核对：判断「这一段抓下来的东西」是不是**一章完整可入库的正文**。
///
/// 【为什么需要它】
/// 用户实测的故障原话：「扒着扒着就断了，第一卷正常，后面每卷只进几章就停，
/// 最后入库一本残书」。根因不在抓取器抽不动，而在**判据太松**：
/// `ArticleResult.ok` 只要「有段落 && ≥60 字」，而一页「本章未完，请点击下一页
/// 继续阅读」再加几行导航，随便就超过 60 字 —— 它被判成功、写进书里，后面
/// 串行还会顺着它页脚的「下一章」继续走，可那一章是半截的。
///
/// 用户的要求：「每扒一章，就核对一章，核对字数，再进行下一章」。所以这里是
/// 一条**能算的**验收线，而不是「看着像正文」。
///
/// 【为什么默认 200 字而不是 60】
/// 60 是「抽取器抽到了点东西」的底线（`ArticleResult.ok`），不是「这一章完整」
/// 的底线。网文最短的正章也在千字上下；上架感言、终幕这类特殊章也有几百字。
/// 200 已经宽到不会误伤，又能把「只剩一句提示语的半截页」挡在外面。
///
/// 【为什么水印词只在「整章很短」时才判不合格】
/// 「请记住本站域名」这类水印在不少站长章里也会出现在段中（站方插在正文之间）。
/// 一章 3000 字里出现一次水印，它仍然是完整的一章；但一章 300 字里出现水印，
/// 那多半是「只抓到页脚提示 + 一行水印」的空壳。所以给水印判定配一条
/// [kResidueShortChars] 的长度闸，只对短章生效。
library;

import 'package:html/parser.dart' as html_parser;

import 'chapter_verify_native.dart';
import 'page_links_native.dart';

/// 一章「完整」的字数底线。调用方可以按站点松紧调，但不许调到 60。
const int kChapterMinChars = 200;

/// 水印/续读提示词出现在**短于这个字数**的章节里时，判为残章。
const int kResidueShortChars = 600;

/// 「这一章抓下来能不能入库」的结论。
class ChapterVerdict {
  const ChapterVerdict({
    required this.ok,
    required this.chars,
    required this.reason,
  });

  /// 是否是一章完整可入库的正文。
  final bool ok;

  /// 真实字数（口径同 [countChapterChars]：去掉所有空白与水印行）。
  final int chars;

  /// 不合格时给人看的一句话；合格时为 `''`。
  final String reason;

  @override
  String toString() => ok ? '合格（$chars 字）' : '不合格（$reason）';
}

/// 残章 / 续读提示 / 付费墙的特征词。
///
/// 这些词出现在**短章**里，说明抓到的不是正文、而是「本章还没放出来 / 得点
/// 下一页 / 得订阅」的那一屏。逐条对应的真实形态：
///   · `本章未完` / `请点下一页` / `点击下一页继续` / `继续阅读请`：一章被拆页，
///     这是第 (1/N) 页的页脚 —— 单独一页不是完整章；
///   · `本章尚未完结`：站方把一章切成若干「小节」，只放了一节；
///   · `订阅后阅读` / `VIP章节` / `购买后` / `登录后阅读`：付费墙 / 登录墙；
///   · `请支持作者`：盗版站的求票页 / 下架页；
///   · `章节内容加载中` / `正在手打中`：JS 还没把正文渲染出来（抓早了）；
///   · `请记住本站`：站方水印，短章里出现基本等于「只剩页脚」。
const List<String> kResidueWords = [
  '本章未完',
  '请点下一页',
  '点击下一页继续',
  '继续阅读请',
  '本章尚未完结',
  '订阅后阅读',
  'VIP章节',
  '请支持作者',
  '购买后',
  '登录后阅读',
  '章节内容加载中',
  '正在手打中',
  '请记住本站',
];

/// 空白折叠与去空白热路径复用的静态正则。
final RegExp _kWsRe = RegExp(r'\s+');

/// Dart `String.trim()` 认定的空白码元（与 Rust `chapter_verify.rs` /
/// `go_clean.rs` 同集合：含 U+0085，含 U+FEFF）。
bool _isDartSpaceCode(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0D) ||
    c == 0x85 ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000 ||
    c == 0xFEFF;

/// ECMAScript `\s` 空白码元（Dart RegExp 实测：不含 U+0085）。
bool _isJsSpaceCode(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0D) ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000 ||
    c == 0xFEFF;

/// 等价于 `_squeeze(s).length`：去掉 ECMAScript `\s` 后的 UTF-16 码元数。
int _nonWsLen(String s) {
  var n = 0;
  for (var i = 0; i < s.length; i++) {
    if (!_isJsSpaceCode(s.codeUnitAt(i))) n++;
  }
  return n;
}

/// 已 trim 的行是不是「水印/广告行」——短、且命中 [kResidueWords]。
///
/// 只对**短行**判：正文长句里出现「购买后」是正常的（「他购买后才明白…」），
/// 水印行则一定很短。
bool _isResidueTrimmed(String t) {
  if (t.isEmpty || t.length > 40) return false;
  for (final w in kResidueWords) {
    if (t.contains(w)) return true;
  }
  return false;
}

/// 一次扫描的中间结果：口径与 Rust `han_chapter_scan` 完全一致。
class _ChapterScan {
  const _ChapterScan({
    required this.chars,
    required this.plainLen,
    required this.paras,
    required this.residueWord,
  });

  final int chars;
  final int plainLen;
  final int paras;
  final String? residueWord;
}

_ChapterScan _scanChapterDart(String text) {
  final plainLen = _nonWsLen(text);
  var chars = 0;
  var paras = 0;
  final n = text.length;
  var i = 0;
  while (i < n) {
    // 跳过连续 \r/\n（等价于 split(RegExp(r'[\r\n]+')) 的分隔符）。
    while (i < n) {
      final c = text.codeUnitAt(i);
      if (c == 13 || c == 10) {
        i++;
      } else {
        break;
      }
    }
    if (i >= n) break;
    final start = i;
    while (i < n) {
      final c = text.codeUnitAt(i);
      if (c == 13 || c == 10) break;
      i++;
    }
    final end = i;
    // 按 Dart trim 的空白集裁两端。
    var a = start;
    var b = end;
    while (a < b && _isDartSpaceCode(text.codeUnitAt(a))) {
      a++;
    }
    while (b > a && _isDartSpaceCode(text.codeUnitAt(b - 1))) {
      b--;
    }
    if (a == b) continue;
    if (b - a <= 40 && _isResidueTrimmed(text.substring(a, b))) continue;
    paras++;
    for (var j = start; j < end; j++) {
      if (!_isJsSpaceCode(text.codeUnitAt(j))) chars++;
    }
  }
  String? residueWord;
  if (plainLen < kResidueShortChars) {
    for (final w in kResidueWords) {
      if (text.contains(w)) {
        residueWord = w;
        break;
      }
    }
  }
  return _ChapterScan(
    chars: chars,
    plainLen: plainLen,
    paras: paras,
    residueWord: residueWord,
  );
}

_ChapterScan _scanChapter(String text) {
  final native = ChapterScanNative.scan(text);
  if (native != null) {
    final idx = native.residueIndex;
    if (idx >= kResidueWords.length) return _scanChapterDart(text);
    return _ChapterScan(
      chars: native.chars,
      plainLen: native.plainLen,
      paras: native.paras,
      residueWord: idx < 0 ? null : kResidueWords[idx],
    );
  }
  return _scanChapterDart(text);
}

/// 从「已经抽出来的正文」里数真实字数（去掉所有空白与常见水印行）。
///
/// 用于「核对字数」与进度展示：[verifyChapter] 的 `chars` 就是它算的，
/// 两处口径必须一致，否则用户看到「核对 900 字」而库里的章节只有 700 字。
int countChapterChars(String text) {
  if (text.isEmpty) return 0;
  final native = ChapterScanNative.scan(text);
  if (native != null) return native.chars;
  return _scanChapterDart(text).chars;
}

/// 判断「这一章抓下来的正文」是否是一章**完整可入库**的正文。
///
/// [text] 已合并同章多页后的正文；[titleHint] 章节名（可空，仅用于说明文字）；
/// [minChars] 字数底线（默认 [kChapterMinChars] = 200，可由调用方调）。
///
/// 判据（任意一条不满足就判不合格，`reason` 写清是哪一条）：
///   1. 去空白后 `< minChars` → 拿到的不是一章（多半只抓到页脚 / JS 空壳）；
///   2. 命中 [kResidueWords] 且整章去空白后 `< kResidueShortChars`（600）→
///      残章 / 付费墙 / 半截页（长章里出现一次水印不算，见文件头）；
///   3. 只有 1 段且 `< kResidueShortChars` → 一整块没分段的多半是导航 / 版权页，
///      小说正文不会整章一段到底。
ChapterVerdict verifyChapter(
  String text, {
  String? titleHint,
  int minChars = kChapterMinChars,
}) {
  final who = (titleHint ?? '').trim();
  final prefix = who.isEmpty ? '' : '「$who」';
  final scan = _scanChapter(text);
  final chars = scan.chars;
  if (scan.plainLen == 0) {
    return ChapterVerdict(ok: false, chars: 0, reason: '$prefix一点正文都没抽到');
  }
  if (chars < minChars) {
    return ChapterVerdict(
      ok: false,
      chars: chars,
      reason: '$prefix只有 $chars 字（低于 $minChars 字的下限）',
    );
  }
  if (scan.plainLen < kResidueShortChars) {
    final w = scan.residueWord;
    if (w != null) {
      return ChapterVerdict(
        ok: false,
        chars: chars,
        reason: '$prefix只有 $chars 字且含「$w」，是残章/续读提示页',
      );
    }
  }
  if (scan.paras < 2 && chars < kResidueShortChars) {
    return ChapterVerdict(
      ok: false,
      chars: chars,
      reason: '$prefix只有 $chars 字且整章没有分段，像导航/版权页',
    );
  }
  return ChapterVerdict(ok: true, chars: chars, reason: '');
}

/// 目录里的一条（[pickChapterUrl] 用）。刻意不用 `toc_reader.TocEntry`：
/// 这里要能被单测直接构造，不牵扯 HTML 解析。
class TocPick {
  const TocPick(this.title, this.url);
  final String title;
  final String url;
}

/// 从（重新读到的）目录里按**章序号**定位第 [index] 章的正文地址（0 基）。
///
/// 【为什么要按序号而不是按页脚「下一章」】跨卷时「下一章」是站方给的相邻
/// 关系，经常指到「下一卷的索引页」；唯一可靠的定位办法是回详情页/目录页，
/// 按**章序号**重新取这一章的链接。
///
/// 命中顺序：序号命中的那条若章名对得上（或没给章名）就认；否则按章名
/// **精确匹配**兜底（目录可能比上次多/少了几条，序号会整体偏移）。
/// 都找不到返回 null —— 由调用方决定「这章算失败」而不是硬塞一页垃圾。
String? pickChapterUrl(
  List<TocPick> entries, {
  required int index,
  String? titleHint,
}) {
  if (entries.isEmpty) return null;
  final want = _stripWs(titleHint ?? '');
  if (index >= 0 && index < entries.length) {
    final hit = entries[index];
    final got = _stripWs(hit.title);
    if (want.isEmpty ||
        got == want ||
        got.contains(want) ||
        want.contains(got)) {
      return hit.url;
    }
  }
  if (want.isEmpty) return null;
  for (final e in entries) {
    final got = _stripWs(e.title);
    if (got == want) return e.url;
  }
  return null;
}

String _stripWs(String s) => s.replaceAll(_kWsRe, '').trim();

/// 一行/一条像不像「目录里的一条章节」。
///
/// 三种写法都要认，因为站点的章名格式差别很大：
///   · `第 12 章 xxx` / `第一百三十回` —— 最通用（数字与量词之间允许空格：
///     目录常写「第 12 章」，正文里则是「第12章」）；
///   · `1~德行？血脉觉醒？？」` 这种「序号 + 分隔符 + 标题」 —— 实测
///     `m.kxdsw.com` / `book.sfacg.com` 的章名全是这个形状，一条「第N章」都没有；
///   · `序章` / `番外` / `终幕` —— 无序号的特章。
final RegExp _indexishLabel = RegExp(
  r'第\s*[0-9０-９零一二三四五六七八九十百千两]{1,6}\s*[章节回话篇]'
  r'|^(\s*)(序章|楔子|尾声|终章|番外|外传|后记|序言|引言|终幕)'
  r'|^[0-9]{1,5}\s*[~～\-—–.、:：]\s*\S',
);

/// 判定「这一页的内容根本不是一章正文」—— 分卷索引 / 目录 / 导航页。
///
/// 【场景】页脚的「下一章」跨卷时指向「下一卷的索引页」；那一页几十条
/// 「第N章 xxx」的短行，抽取器会把它当正文抽出来（甚至会通过 60 字的口径）。
/// 判据看**形状**，不看语义：
///   · 有 ≥[minIndexLines] 行（或条目）形如章节标题 —— 正文不会成片出现
///     「第 12 章」「第 13 章」这种行；
///   · 且这些「章节标题行」占**短行**（≤30 字）的比例 ≥ 40% —— 真小说的一章
///     里可能偶尔引一句话提到「第三章」，但绝不会占 4 成。
///
/// [text] 是已抽出的正文（按行/段切好、含 `\n\n` 的都行；是否为空均可）。
bool looksLikeChapterIndex(String? text, {int minIndexLines = 5}) {
  final body = text ?? '';
  if (body.trim().isEmpty) return false;
  // 【必须数完整个数组】早先这里「数到 5 条就 break」，于是比例恒被算成
  // 5/lines.length —— 654 段的 SF 目录（6557 字）比例只有 0.7%，判不出来，
  // 整页 654 条章名被当成「一章正文」抓走。要么数完，要么别用比例判。
  var hit = 0;
  var short = 0;
  final n = body.length;
  var i = 0;
  while (i < n) {
    while (i < n) {
      final c = body.codeUnitAt(i);
      if (c == 13 || c == 10) {
        i++;
      } else {
        break;
      }
    }
    if (i >= n) break;
    final start = i;
    while (i < n) {
      final c = body.codeUnitAt(i);
      if (c == 13 || c == 10) break;
      i++;
    }
    var a = start;
    var b = i;
    while (a < b && _isDartSpaceCode(body.codeUnitAt(a))) {
      a++;
    }
    while (b > a && _isDartSpaceCode(body.codeUnitAt(b - 1))) {
      b--;
    }
    if (a == b) continue;
    // 目录行通常很短（「第 12 章 假面」一条一行）；正文长句里的「第三章」不算。
    if (b - a > 30) continue;
    short++;
    if (_indexishLabel.hasMatch(body.substring(a, b))) hit++;
  }
  if (hit < minIndexLines) return false;
  // 分母用**短行**而不是全部行：真小说里偶尔引一句「第三章」不会命中成片，
  // 而目录页的短行几乎全是章名。
  return hit * 10 >= short * 4;
}

/// 非空行数（按 Dart trim 口径），等价于旧实现 `paras.length`。
int _countNonEmptyLines(String text) {
  var count = 0;
  final n = text.length;
  var i = 0;
  while (i < n) {
    while (i < n) {
      final c = text.codeUnitAt(i);
      if (c == 13 || c == 10) {
        i++;
      } else {
        break;
      }
    }
    if (i >= n) break;
    final start = i;
    while (i < n) {
      final c = text.codeUnitAt(i);
      if (c == 13 || c == 10) break;
      i++;
    }
    var a = start;
    var b = i;
    while (a < b && _isDartSpaceCode(text.codeUnitAt(a))) {
      a++;
    }
    while (b > a && _isDartSpaceCode(text.codeUnitAt(b - 1))) {
      b--;
    }
    if (a < b) count++;
  }
  return count;
}

/// 链接文字/地址像不像「目录里的一条章节」—— href 是 `/c/<章ID>/` 的 SF 一族
/// 也认（[looksLikeIndexPage] 用）。
const String _kSfChapterHref = '/c/';

/// 这一页是不是「分卷索引 / 目录」页 —— 不是正文。
///
/// 【为什么单独判】页脚的「下一章」在**跨卷**时经常指到「下一卷的索引页」。
/// 那一页有标题、有几十条章节链接，抽取器能把它们当正文抽出来（一堆「第N章
/// xxx」的短行），`ArticleResult.ok` 甚至会判它通过。把它拼进正文，读者看到的
/// 就是「第 200 章正文 = 200 条目录」。所以宁可判它「不是正文」，让上层回详情页
/// 按章序号重新定位这一章。
///
/// [html] 原始页面；[text] 已抽出的正文（可空）；[minChapterLinks] 至少几条
/// 章节形链接才算索引页。
bool looksLikeIndexPage(String? html, {String? text, int minChapterLinks = 5}) {
  final body = html ?? '';
  var links = 0;
  if (body.isNotEmpty) {
    // 优先复用 Rust `han_page_links`：同一页 `_fetchChapter` 里刚被
    // findNextChapterLink / findContentNextPage 扫过，有单条缓存，省掉一次
    // 整页 `package:html` DOM 解析（实测 4~5ms/页）。不支持/解析失败再回落。
    final native = PageLinksNative.links(body);
    if (native != null) {
      final seen = <String>{};
      for (final l in native) {
        if (!l.isAnchor) continue;
        final href = l.href.trim();
        if (href.isEmpty ||
            href.startsWith('javascript:') ||
            href.startsWith('#')) {
          continue;
        }
        final label = l.text.replaceAll(_kWsRe, '');
        final chapterish =
            _indexishLabel.hasMatch(label) ||
            href.contains(_kSfChapterHref);
        if (!chapterish) continue;
        if (!seen.add(href)) continue;
        links++;
        // 数到 40 就够判了：真目录页动辄几百条，没必要全走一遍。
        if (links >= 40) break;
      }
    } else {
      final doc = html_parser.parse(body);
      final seen = <String>{};
      for (final a in doc.querySelectorAll('a[href]')) {
        final href = (a.attributes['href'] ?? '').trim();
        if (href.isEmpty ||
            href.startsWith('javascript:') ||
            href.startsWith('#')) {
          continue;
        }
        final label = a.text.replaceAll(_kWsRe, '');
        final chapterish =
            _indexishLabel.hasMatch(label) ||
            href.contains(_kSfChapterHref);
        if (!chapterish) continue;
        if (!seen.add(href)) continue;
        links++;
        // 数到 40 就够判了：真目录页动辄几百条，没必要全走一遍。
        if (links >= 40) break;
      }
    }
  }
  if (links < minChapterLinks) return false;
  if (text == null) return true;
  // 四种形态都算索引页：
  //   · 抽出来的东西只有一两段 —— 正文区就是那串链接；
  //   · 抽出来成片是「第N章」条目 —— 抽取器把每个链接拆成一段；
  //   · 页面上 ≥20 条章节形链接、抽出来的正文还不到 600 字 —— 一本书的目录/详情页
  //     （实测 `m.kxdsw.com/book/<id>`：572 条章节链接，正文区只抽出 452 字的简介
  //     加推荐语，旧代码会拿它当「一章正文」）。正文页即便侧栏带目录，正文也在
  //     600 字以上，所以这条不会误伤。
  if (_countNonEmptyLines(text) < 2 || looksLikeChapterIndex(text)) return true;
  return links >= 20 && countChapterChars(text) < kResidueShortChars;
}
