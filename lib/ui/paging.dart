/// 文本分页：把一章正文按可视区域切成若干页
///
/// 【为什么重写】旧算法每切一页都对「剩余全文」做一次完整 TextPainter.layout，
/// 一章 N 字 P 页的总代价是 O(N·P) ≈ O(N²)——几万字的章就能冻结 UI 数秒，
/// 导入的书若没被正确切章更是一整本一个「章」，直接卡死。
///
/// 新算法全文只排一次版 O(N)，之后按**行框**（[TextPainter.computeLineMetrics]）
/// 的几何把行分到页里：
///   1. 对全文做一次 TextPainter.layout；
///   2. 拿到每一行的顶/底（baseline ± ascent/descent）；
///   3. 一页只收「整行都放得下」的行——末行跨在页底上就整行推到下一页；
///   4. 页与页首尾相接，无重叠、无遗漏。
///
/// 【为什么不用 getOffsetForCaret 估页底】
/// 老实现用 `caretY = getOffsetForCaret(start).dy` 当行顶、
/// `getOffsetForCaret(y + h)` 反查页尾。可 `getOffsetForCaret` 返回的是**光标矩形**
/// 的顶边，它比行框顶边低「半个行距」：(lineHeight - 字号) / 2。
/// 字号 23 / 行距 1.5 时就是 5.75px，于是每页都多算 5.75px 的容量，
/// 最后一行刚好落在这一截里 —— 表现为「最下面一行被挡掉半截」（23 号、21 号最明显）。
/// 改用行框几何后，容量按「整行放得下」判定，物理上不可能再压到页底。
///
/// 【为什么还要留「墨迹安全边」】
/// 行框几何只保证**排版框**不压页底，可手写体 / 行楷这类字体的笔画
/// （尤其捺、钩）会画到字体 ascent/descent 度量之外。页底那一行的墨迹
/// 越过正文区底边，被 [Text] 默认的 `TextOverflow.clip` 齐着切掉半截
/// ——黑体 / 宋体墨迹都在度量内，模拟器上永远测不出来，真机换了
/// 全局手写体就会复现。按有效字号留出安全边，压线的**整行**推到下一页，
/// 正是「最后一行不显示，那一行排到下一页」。
library;

import 'package:flutter/material.dart';

import 'listen_detach.dart' show firstLineAtOffset;

/// 一页的内容与它在原文里的起始字符偏移。
///
/// [start] 是「这一页从全文第几个字符开始」，边听边读靠它把
/// 「第几句」映射到「第几页」——比在页文本里找前缀稳得多
/// （段落跨页时前缀查找会两头都找不到）。
class PageSlice {
  const PageSlice(this.text, this.start);
  final String text;
  final int start;
}

/// 把 [text] 按 [size] 切页，返回每页文本
List<String> paginateText({
  required String text,
  required TextStyle style,
  required Size size,
  TextDirection direction = TextDirection.ltr,
  TextScaler textScaler = TextScaler.noScaling,
}) => [
  for (final s in paginateSlices(
    text: text,
    style: style,
    size: size,
    direction: direction,
    textScaler: textScaler,
  ))
    s.text,
];

/// 同 [paginateText]，但每页带原文起始偏移。
///
/// [textScaler] 必须传**实际渲染用的那一个**（`MediaQuery.textScalerOf(context)`）：
/// 系统字体放大时 `Text` 按放大后的字号排版，分页却按原始字号算，
/// 结果就是每页末尾溢出若干行。
/// [firstPageInset] 是「第一页顶部被别的东西占掉的高度」（章节标题 + 间距）。
/// 只有第 0 页按 `height - firstPageInset` 收行，其余页仍是满高：
/// 这样标题只挤掉第一页的容量，不会让后面每一页都少几行（那会显得每页
/// 都短一截）。行度量取自全文一次排版，行号与偏移换算不受影响。
List<PageSlice> paginateSlices({
  required String text,
  required TextStyle style,
  required Size size,
  TextDirection direction = TextDirection.ltr,
  TextScaler textScaler = TextScaler.noScaling,
  double firstPageInset = 0,
}) {
  final w = size.width;
  final h = size.height;
  if (w <= 0 || h <= 0) return [PageSlice(text, 0)];

  // 只去右侧空白就能判空，避免因段首缩进而复制整章。排版仍用原文。
  final tail = text.trimRight();
  if (tail.isEmpty) return [PageSlice(text, 0)];

  // O(N)：全文只排一次版
  final tp = TextPainter(
    textDirection: direction,
    maxLines: null,
    textScaler: textScaler,
  );
  tp
    ..text = TextSpan(text: text, style: style)
    ..layout(maxWidth: w);

  // 第一页的可收行高度：扣掉标题占位。标题比整页还高时退回整页高度，
  // 否则 firstH <= 0 会让首行都放不下、直接死循环。
  final firstH = firstPageInset > 0 && h - firstPageInset > 0
      ? h - firstPageInset
      : h;

  // 不足一页直接返回
  if (tp.height <= firstH) {
    tp.dispose();
    return [PageSlice(tail, 0)];
  }

  final metrics = tp.computeLineMetrics();
  if (metrics.isEmpty) {
    tp.dispose();
    return [PageSlice(text, 0)];
  }

  // 行框顶边 / 底边（全文坐标）。ascent 是「行顶到 baseline」的距离，
  // 带 lineHeight 倍率时 leading 会被均分进 ascent/descent，所以能直接相加。
  double topOf(int i) => metrics[i].baseline - metrics[i].ascent;
  double bottomOf(int i) => metrics[i].baseline + metrics[i].descent;

  /// 第 i 行的行首字符偏移
  int startOfLine(int i) {
    final y = topOf(i) + metrics[i].height * 0.5;
    final off = tp.getPositionForOffset(Offset(0, y)).offset;
    return off.clamp(0, text.length);
  }

  final pages = <PageSlice>[];
  var line = 0;
  int? cachedStart;
  var guard = 0;

  // 墨迹安全边：字形实际画出的范围比 ascent/descent 深，手写体尤甚。
  // 按**有效**字号（系统放大后）取 0.55em，页底留出这一截空隙，
  // 宁可把压线的行整行挤到下一页，也不让半截字被裁。
  final inkSafe = textScaler.scale(style.fontSize ?? 16.0) * 0.55;

  while (line < metrics.length && guard++ < 20000) {
    // 第一页顶部要放章节标题，容量从这一页扣掉；后续页仍是整页高度
    final capacity = pages.isEmpty ? firstH : h;
    final limit = topOf(line) + capacity;
    var last = line;
    // 只收「整行连墨迹都放得下」的行：末行压线就整行推给下一页
    while (last + 1 < metrics.length &&
        bottomOf(last + 1) + inkSafe <= limit + 0.01) {
      last++;
    }
    // 页尾就是下一页的行首，复用裁掉尾部空白前的原文偏移，空白页也要推进。
    final start = cachedStart ?? startOfLine(line);
    var end = last + 1 < metrics.length ? startOfLine(last + 1) : text.length;
    if (end <= start) {
      // 度量异常时只前进一行，兜底的 end 不是真实行首，下轮重新查。
      end = start + 1;
      last = line;
      cachedStart = null;
    } else {
      cachedStart = end;
    }
    if (end > text.length) end = text.length;

    final page = text.substring(start, end).trimRight();
    if (page.isNotEmpty) pages.add(PageSlice(page, start));
    line = last + 1;
  }

  tp.dispose();
  return pages.isEmpty ? [PageSlice(text, 0)] : pages;
}

/// 音量键 / 滚轮在**滚动模式**下的一屏步进量（v1.26.37）。
///
/// 只前进 0.94 屏而不是整屏：整屏会让上一屏的最后一行正好压在屏幕顶端
/// 被裁掉一半，读者会下意识以为「漏字了」。留 6% 的重叠区，视觉上连续。
const double kKeyScrollScreenRatio = 0.94;

/// 按一屏视口算下一次停靠的滚动偏移。
///
/// [dir] 的约定是**原生侧给的方向**：`+1` = 音量减 = 往下（下一页），
/// `-1` = 音量加 = 往上（上一页）。翻页模式的调用方要自己取反
/// （`_turn(-dir)`），因为 PageView 的「下一页」是索引 +1，与滚动方向相反。
double keyScrollTarget({
  required double offset,
  required double viewport,
  required double maxExtent,
  required int dir,
}) {
  final target = offset + dir * viewport * kKeyScrollScreenRatio;
  if (target < 0) return 0;
  if (target > maxExtent) return maxExtent;
  return target;
}

/// 翻页模式下要预取哪些图（v1.26.37）。
///
/// [from] 是**本屏最后一张**的下标，不是本屏第一张：
/// 双页时一屏占 `perPage = 2` 张，若从本屏第一张算起，`n` 张里会浪费一张
/// 在本屏已有的图上，真正为下一屏准备的少一张 —— 表现为「翻过去头一张白」。
///
/// 返回值只含存在且在当前话内的下标，不会越章（跨话由 `_prefetchNeighbors` 单独处理）。
List<int> prefetchIndices({required int from, required int total, int n = 3}) {
  if (total <= 0 || n <= 0) return const [];
  final out = <int>[];
  for (var k = 1; k <= n; k++) {
    final i = from + k;
    if (i < 0 || i >= total) break;
    out.add(i);
  }
  return out;
}

/// 下一批要预取的章号（默认往后 3 章）。
///
/// 【为什么要单独抽出来】预取是「读第 i 章时把 i+1..i+3 拉进缓存」，翻过去
/// 就是本地读、不转圈。这里只负责**选哪些章**，纯函数好单测；真正的取内容
/// 与并发限制在阅读页里（要碰网络和缓存）。
///
/// [skip] 是「已经在缓存里 / 正在拉的」章号 —— 双重去重的第二层。
/// 第一层是调用方自己在缓存命中时直接返回（见 `_prefetchChapter`），
/// 因为「盘上有没有」只能异步问，不能塞进这个纯函数。
List<int> prefetchChapterIndices({
  required int current,
  required int total,
  int ahead = 3,
  Set<int> skip = const <int>{},
}) {
  if (total <= 0 || ahead <= 0) return const [];
  final out = <int>[];
  for (var k = 1; k <= ahead; k++) {
    final i = current + k;
    if (i < 0) continue;
    if (i >= total) break;
    if (skip.contains(i)) continue;
    out.add(i);
  }
  return out;
}

/// 距章末只剩不到 [lines] 行 → 该提前把下一章捞下来了。
///
/// 只管「预取内容」，不负责预显示：滚动模式下 `maxScrollExtent - pixels`
/// 不足两行时，用户再往下拨两下就见底了，此刻把下一章拉进缓存，到边界
/// 换章就是瞬开。`remaining` 允许为负（回弹期间会短暂过冲），照样算「已经在末端」。
bool nearChapterEnd({
  required double remaining,
  required double lineHeight,
  int lines = 2,
}) {
  if (lineHeight <= 0) return false;
  return remaining < lines * lineHeight;
}

/// 全文偏移 → 页码：最后一个「页起点 <= offset」的页就是它。
///
/// 【用途】改字号 / 行距 / 边距后要停在**同一句话**，而不是同一个页号：
/// 旧页号在新字号下对应的内容完全变了，用户看到的是「翻着翻着跳到别处」。
/// 排版前记下当前页的字符偏移，重排后用它找回新页号。
int pageIndexForOffset(List<int> pageStarts, int offset) =>
    firstLineAtOffset(pageStarts, offset);

/// 估算「第 [line] 段顶部」在滚动正文里的纵向偏移（像素）。
///
/// 【用途】跳跃定位。上下滚动模式下正文是一个 `ListView(children: [...])`，
/// 只有视口附近的段落挂载了 RenderObject。从第 3 段跳到第 280 段时目标段落
/// 还没挂载，`ensureVisible` 无从下手；先按这个估算跳过去，目标进了
/// cacheExtent，下一帧再精确对齐。
///
/// 【为什么按字符数估】中文字宽约等于字号，段高 ≈「行数 × 行高 + 段间距」，
/// 行数 = ⌈(字数+缩进) ÷ 每行字数⌉。误差主要来自标点挤位与西文变宽，实测
/// 一屏以内，后面还会逐屏逼近，估歪了不影响最终落点。
///
/// [contentWidth] 是**去掉左右边距后**的正文宽度；传入 ≤0（首帧还拿不到
/// 宽度）时直接返回 [topInset] —— 宁可留在原地，也不要按「每行一个字」
/// 把偏移放大十倍。
double estimateParagraphOffset({
  required List<String> lines,
  required int line,
  required double fontSize,
  required double lineHeight,
  required double contentWidth,
  double topInset = 0,
  double gapRatio = 0.62,
}) {
  // 宽度拿不到就别估了：按「每行 1 个字」算会把偏移放大十倍，跳到一个
  // 根本不存在的深度，比留在原地更糟。
  if (lines.isEmpty || fontSize <= 0 || contentWidth <= 0) return topInset;
  final perLine = (contentWidth / fontSize).floor().clamp(1, 999);
  final lineH = fontSize * lineHeight;
  final gap = fontSize * gapRatio;

  var y = topInset;
  final end = line.clamp(0, lines.length);
  for (var i = 0; i < end; i++) {
    // +2 是段首两个全角缩进，与渲染时 `\u3000\u3000$line` 一致
    final chars = lines[i].length + 2;
    final rows = ((chars + perLine - 1) ~/ perLine).clamp(1, 9999);
    y += rows * lineH + gap;
  }
  return y;
}
