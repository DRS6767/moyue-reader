/// 目录「验货」：认出来的这一串章，到底是不是从头到尾的一本书？
///
/// 【为什么单独一个文件】这是 `dry_run` 的**硬校验**，不是建议。
/// 真事：某站的目录页顶部挂着「最新章节」倒序块，工具把它当成了目录 ——
/// 于是第 1 章 = 全书最后一章（822），章数只有 201。全书 822 章，抓了 201 章
/// 还全反着，而工具**一声不吭**，用户读到第 2 章就发现剧情接不上，回头返工。
///
/// 这类失败有明确的形状：**第一条不是开头**，或者**章数远小于最大章号**。
/// 判出来就把话说在前面，别等入库之后再让用户发现。
library;

import 'toc_reader.dart';

/// 一条验货结论。
class TocIssue {
  const TocIssue(this.text, {this.fatal = false, this.blocking = false});
  final String text;

  /// true = 基本可以断定这一版目录是错的，别急着全量。
  final bool fatal;

  /// true = 连全量都不该跑：这么抓下去必然做出一本倒的/残的书，入库只是
  /// 制造返工。只有「第 1 章是末章、后面还有第 1 章」这种铁证才配这一条。
  final bool blocking;
}

/// 目录体检报告。
class TocSanity {
  const TocSanity(this.issues);

  final List<TocIssue> issues;

  bool get hasIssues => issues.isNotEmpty;
  bool get fatal => issues.any((i) => i.fatal);

  /// 给模型/用户看的一段话（没有问题时返回空串）。
  String get note {
    if (issues.isEmpty) return '';
    final head = fatal ? '⚠️ 这份目录大概率是错的，别急着全量：' : 'ℹ️ 目录有几处可疑：';
    return '$head\n${issues.map((i) => '  · ${i.text}').join('\n')}';
  }

  static const TocSanity clean = TocSanity([]);
}

/// 体检。[titles] 是按当前顺序认出来的章名，[declaredTotal] 是「这本书号称
/// 有多少章」（知道就传，比如站点上写的「共 822 章」，不知道传 0）。
TocSanity judgeTocTitles(List<String> titles, {int declaredTotal = 0}) {
  if (titles.isEmpty) return TocSanity.clean;
  final issues = <TocIssue>[];

  final ords = tocOrdinals(titles);
  final known = ords.whereType<int>().toList();
  final first = titles.first;
  final startsRight = looksLikeFirstChapter(first);
  // 覆盖率：多少个章名能取出序号。混排站（序章 / 1~xx / 第五卷 207~xx /
  // 上架感言）覆盖率天然低，那种情况不能拿序号当判据。
  final covered = known.length * 10 >= titles.length * 5;

  if (known.isNotEmpty) {
    // ---- 第 1 章校验 ----
    // 判据不看「第一条序号有多大」，只看**它比后面最小的大多少**：混排站
    // 的第 1 条可能是「第六卷 11~…」（序号才 11），但后面紧跟着「第六卷 1~…」
    // 和「第1章」—— 这就够说明位置和章号对不上了。
    final minLater = _minOf(known.skip(1));
    final firstOrd = ords.first;
    if (!startsRight &&
        firstOrd != null &&
        minLater != null &&
        firstOrd - minLater >= 5) {
      issues.add(
        TocIssue(
          '第 1 章是「$first」（第 $firstOrd 章），可后面还有第 $minLater 章 —— '
          '顺序多半是反的，或者抓到的是页面顶部的「最新章节」块。'
          '先别全量：核对一下目录页，或改用 `start_url` 从第一章顺「下一章」串。',
          fatal: true,
          blocking: true,
        ),
      );
    } else if (!startsRight && firstOrd != null && firstOrd >= 40 && covered) {
      issues.add(
        TocIssue(
          '第 1 章是「$first」（第 $firstOrd 章），不像全书开头。'
          '若这本书前面还有内容，说明目录没找全或用错了块。',
        ),
      );
    }

    // ---- 章数校验 ----
    // 认到的章数远小于最大章号：中间缺了一大段（常见于「分页目录只抓到
    // 第一页」）。分两档：不到一半是硬伤，四分之三以下是提醒。
    final maxOrd = known.reduce((a, b) => a > b ? a : b);
    if (maxOrd >= 40 && titles.length * 2 < maxOrd) {
      issues.add(
        TocIssue(
          '目录里最大到第 $maxOrd 章，但只有 ${titles.length} 条 —— '
          '中间缺了一大段。多半是目录分页没抓全（`1-100章 / 101-200章` 这类），'
          '或者这页只渲染了一部分。',
          fatal: true,
        ),
      );
    } else if (maxOrd >= 40 && titles.length * 4 < maxOrd * 3) {
      issues.add(
        TocIssue('目录里最大到第 $maxOrd 章，只有 ${titles.length} 条，可能漏了分页里的章。'),
      );
    }
    // ---- 顺序校验 ----
    if (covered && !startsRight) {
      var desc = 0;
      for (var i = 1; i < known.length; i++) {
        if (known[i] < known[i - 1]) desc++;
      }
      if (desc * 10 >= known.length * 7) {
        issues.add(TocIssue('章号从大到小排了 $desc 次 —— 目录整体是倒序的。', fatal: true));
      }
    }
  }

  if (declaredTotal > 0 && titles.length * 10 < declaredTotal * 6) {
    issues.add(TocIssue('站点上说共 $declaredTotal 章，这里只认到 ${titles.length} 条。'));
  }

  return TocSanity(issues);
}

int? _minOf(Iterable<int> xs) {
  int? best;
  for (final x in xs) {
    if (best == null || x < best) best = x;
  }
  return best;
}

/// 兜底选择器可能圈到的「导航 / 菜单」词。整条就是这些词的，不是章节。
final RegExp _fallbackNavWord = RegExp(
  r'^\s*(上一页|下一页|上一頁|下一頁|首页|首頁|尾页|末页|尾頁|末頁'
  r'|目录|章节目录|章節目錄|返回目录|返回书页|返回書頁|书架|書架'
  r'|登录|登錄|注册|註冊|排行|排行榜|搜索|搜尋|更多|展开|展開'
  r'|上一章|下一章|上一节|下一节|上一節|下一節)\s*$',
);

/// 兜底选择器命中后的一串候选章名 —— 值不值得采用。
///
/// 【为什么单独判一次】兜底是在「规则 + 通用启发都抓不到」时才跑的最后一手，
/// 一旦用错就是把侧栏菜单 / 整站推荐当成目录，比抓不到更糟。宁可漏用。
///
/// 判据（同时成立才通过）：
///   1. 至少 3 条 —— 目录不可能比这更短；
///   2. 不像导航：一半以上都是「上一页/下一页/目录/登录」这类词 → 否；
///   3. **短**块且是「倒着的预览块」（第一条就是末章、后面还有第 1 章，见
///      [judgeTocTitles] 的 blocking 判据）→ 否。这是详情页顶部的「最新章节」，
///      不是目录。闸门只拦「短」块：几十上百条、整份倒排的**真目录**照样放行
///      （方向交给调用方翻转，不能因为它是倒序就把它当预览丢掉）。
bool fallbackTitlesLookSane(List<String> titles) {
  if (titles.length < 3) return false;

  var nav = 0;
  for (final t in titles) {
    if (_fallbackNavWord.hasMatch(t)) nav++;
  }
  if (nav * 2 >= titles.length) return false;

  if (titles.length < 30) {
    final sanity = judgeTocTitles(titles);
    if (sanity.issues.any((i) => i.blocking)) return false;
  }

  return true;
}
