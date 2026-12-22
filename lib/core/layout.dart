/// 尺寸自适应：手机 / 平板 / 大屏的分档与定宽规则。
///
/// 这里只放**纯函数**，不依赖 BuildContext，页面与单测共用同一套判据。
/// 页面里读屏幕尺寸统一走 [Layout.of] / [Layout.isTabletSize]，
/// 不允许各自 `MediaQuery.sizeOf(context).width > 600` 硬编码。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 大厂（iPad / Android 平板）通行的三档断点。
///
/// 判据用**短边**而不是宽度：iPad 横屏 1180×820 与竖屏 820×1180 的短边都是
/// 820，两边都该进平板档；如果按 `width >= 600` 判，竖屏 820 算平板、横屏
/// 反而更"宽"也算平板，看着没问题，但手机横屏（844×390）宽度 844 会被误判
/// 成平板——短边 390 就挡住了。这是 Material 3 window size class 的口径。
enum LayoutClass {
  /// 手机竖屏 / 手机横屏：短边 < 600
  compact,

  /// 小平板、折叠屏展开：600 ≤ 短边 < 840
  medium,

  /// 大平板、桌面：短边 ≥ 840
  expanded,
}

class Layout {
  const Layout._();

  /// 平板起始短边（Material 3 / iPad 7.9" 都是 600dp）。
  static const double mediumShortSide = 600;
  static const double expandedShortSide = 840;

  static LayoutClass classOf(Size size) {
    final s = size.shortestSide;
    if (s >= expandedShortSide) return LayoutClass.expanded;
    if (s >= mediumShortSide) return LayoutClass.medium;
    return LayoutClass.compact;
  }

  static bool isTabletSize(Size size) => size.shortestSide >= mediumShortSide;

  static LayoutClass of(BuildContext context) =>
      classOf(MediaQuery.sizeOf(context));

  static bool isTablet(BuildContext context) =>
      isTabletSize(MediaQuery.sizeOf(context));

  /// 平板**横屏**：短边 ≥600 且 宽 > 高。
  ///
  /// 双窗格（设置页的「左分类 + 右详情」）只在横屏生效：竖屏平板比如
  /// 800×1280，扣掉 248 的左栏，右栏只剩 550 左右，一行标题加一段值就换行，
  /// 反而不如单列。手机横屏（844×390）短边 390，不算平板，也会走单列。
  static bool isTabletLandscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return isTabletSize(size) && size.width > size.height;
  }

  // ---------- Dock ----------

  /// Dock 单格最小宽度（dp）。
  ///
  /// 取 demo 的值：`FloatingBottomBarItem(modifier = Modifier.widthIn(min = 76.dp))`。
  /// demo 的胶囊是 `width(IntrinsicSize.Min)` —— **宽度由内容撑开**，
  /// 3 格 × 76 + 内边距 8 = 236dp，只占 960dp 屏宽的 24.6%，浮在中间。
  /// 我们之前是「屏宽 − 32」，几乎横贯整屏，这就是「dock 大小太难看」的主因。
  static const double dockTabMinWidth = 76;

  /// Dock 胶囊的**内容宽度**：格数 × 单格最小宽 + 两侧内边距（各 4dp）。
  ///
  /// 可用宽度不够时收紧到可用宽度（小屏 320dp：4 格只能各 70）。
  static double dockWidthFor(double available, {int tabs = 4}) {
    final want = tabs * dockTabMinWidth + 8;
    return math.min(available, want);
  }

  /// 平板上的绝对上限：4 格按 76 撑开后 312dp，再宽就该横移手指了。
  static const double dockMaxWidth = 400;

  // ---------- 阅读区 ----------

  /// 正文单行最大宽度。
  ///
  /// 这是排版常识题不是审美题：18pt 正文一行超过约 38 个汉字，眼睛从行尾
  /// 折返到下一行行首时找不到起点，读三行就累。Kindle / 微信读书 / iBooks
  /// 在 iPad 上都是定宽居中，两侧留白，而不是把字拉到 11 寸屏的两端。
  static const double readingMaxWidth = 660;

  /// 正文两侧还要再各让出多少，才能把文本列压到 [readingMaxWidth] 以内。
  ///
  /// 返回 0 表示不用额外让（手机、或屏宽本来就不够）。
  static double readingExtraInset({
    required double available,
    required double marginX,
    bool tablet = true,
    double maxWidth = readingMaxWidth,
  }) {
    if (!tablet) return 0;
    final spare = available - marginX * 2 - maxWidth;
    return spare > 0 ? spare / 2 : 0;
  }

  // ---------- 列表 / 设置 ----------

  /// 设置、文献库这类单列列表的最大宽度。
  ///
  /// 平板上把 iOS 分组列表拉到 1200 宽，一行「书源管理」两端隔了半个屏，
  /// 阅读动线断掉。系统「设置」在 iPad 上也是定宽居中。
  static const double listMaxWidth = 720;

  /// 给定可用宽度返回该用的单列最大宽度（手机返回 `null` = 不限）。
  ///
  /// 用 `null` 而不是 `double.infinity`：`ConstrainedBox(maxWidth: infinity)`
  /// 在 Flutter 里等于没约束，但传下去会让人以为"有约束"，语义更容易读错。
  static double? listWidthFor(double available, {bool tablet = true}) =>
      tablet && available > listMaxWidth ? listMaxWidth : null;

  /// 内容区（可能是网格，也可能是两三行的卡片流）在平板上的宽度上限。
  ///
  /// 【v1.26.35】原来「找书」页按分段各写一个值：小说 720、漫画不限 ——
  /// 平板上小说那半边挤在中间一条、漫画又拉到两端，同一个页面的两个分段
  /// 看起来像两个应用。这里用一个**随屏宽温和增长**的上限统一：
  ///
  /// - 手机（<600）返回 `null`（满宽即可）；
  /// - 600–840 用 [listMaxWidth]（720，单列列表舒适）；
  /// - 再往上是网格，给到 1120：三列 × 约 340 的卡片正好，再宽就该换列数
  ///   而不是继续拉宽单格。
  ///
  /// `dense` 表示内容本身是网格（漫画封面）：这类横向可以更宽一点，
  /// 因为格子等分、不会出现「一行两端隔半个屏」的扫读断点。
  static double? contentMaxWidthFor(
    double screenWidth, {
    bool dense = false,
    bool tablet = true,
  }) {
    // 先用短边判设备：只传宽度无法区分「手机横屏 844×390」与「平板 844 宽」，
    // 前者短边 390 不该触发任何收窄（用户要求「只有识别到平板才触发」）。
    if (!tablet || screenWidth < mediumShortSide) return null;
    if (screenWidth < expandedShortSide) {
      return dense ? 900 : listMaxWidth;
    }
    return dense ? contentTypeDenseMaxWidth : contentTypeMaxWidth;
  }

  /// 按整块屏幕尺寸算内容上限：**先判短边是否够平板**，够再看宽度给多宽。
  ///
  /// 这是页面该用的入口 —— 只传 `screenWidth` 的旧重载留着给「已经确定
  /// 在平板分支里」或纯算术的单测用；页面直接用它会把手机横屏 844 当成
  /// 平板去算出 1000 的上限（虽然当前 cap > 屏宽时等于没生效，但契约上
  /// 就该先判设备，别指望「算大了也看不出来」）。
  static double? contentMaxWidthForSize(
    Size size, {
    bool dense = false,
    bool tablet = true,
  }) {
    if (!tablet || !isTabletSize(size)) return null;
    return contentMaxWidthFor(size.width, dense: dense, tablet: true);
  }

  /// 平板大屏上网格内容的上限（列会在这个宽度里按 minCell 再分）。
  static const double contentTypeDenseMaxWidth = 1120;

  /// 平板大屏上非网格内容（卡片流 / 三列书卡）的上限。
  static const double contentTypeMaxWidth = 1000;

  // ---------- 网格 ----------

  /// 按「一格至少多宽」反推列数，比手写 `crossAxisCount: 3` 稳。
  ///
  /// 手机 360-32=328 → 3 列；小平板 600-32=568 → 5 列；
  /// 大平板 1024-32=992 → 8 列（到 [max] 封顶）。断点不再是魔法数字，
  /// 换 padding 或换屏宽都不会突然跳成 2 列或 20 列。
  static int gridColumnsFor(
    double contentWidth, {
    required double minCell,
    int min = 2,
    int max = 8,
  }) {
    if (contentWidth <= 0 || minCell <= 0) return min;
    return (contentWidth / minCell).floor().clamp(min, max);
  }

  // ---------- 找书结果网格 ----------

  /// 找书结果的单格最小宽度（v1.26.36）。
  ///
  /// 这个数字是从「封面 3:4 看起来还像一本书」倒推的：100 宽 → 133 高的封面，
  /// 比详情页的 92×128 略大，是封面能认出来的下限。再窄书名一行只剩七八个字。
  static const double bookCellMinWidth = 100;

  /// 单格舒适宽度上限：再宽封面就开始像海报、一行书名也空得慌。
  static const double bookCellMaxWidth = 180;

  /// 找书结果的**手机**列数：用户点名的「3 横 × n 竖」。
  static const int bookCellColumnsPhone = 3;

  /// 找书结果在指定内容宽度下的列数。
  ///
  /// 【v1.26.36】原来是「写死 3 列」，平板上内容区 720~1000 宽时每格到 325，
  /// 而格高由 `childAspectRatio` 跟格宽等比（≈ 格宽 / 0.58）—— 封面被拉成
  /// 一条瘦长竖条，比原来的列表还难看。
  ///
  /// 现在取「让格宽不超过 [bookCellMaxWidth] 的**最小**列数」：
  /// 手机 328 宽 → 3 列（101 宽，正是用户要的样子）；
  /// 600 屏 → 4 列（133）；1024 屏 → 6 列（151）。列数单调增长、一次只加一列，
  /// 不会出现「3 列直接跳 6 列」那种突变。
  ///
  /// 必须计入 [gap]，不能拿 `content / minCell` 直接取整：8 列 × 12 间隙
  /// 会吃掉 84，实测 868 宽算出「8 列 × 98 宽」，比下限还窄，最后一列被裁。
  static int bookGridColumnsFor(
    double contentWidth, {
    double gap = 12,
    double maxCell = bookCellMaxWidth,
  }) {
    if (contentWidth <= 0 || gap < 0 || maxCell <= 0) {
      return bookCellColumnsPhone;
    }
    for (var c = bookCellColumnsPhone; c <= 8; c++) {
      final cell = (contentWidth - (c - 1) * gap) / c;
      if (cell <= maxCell) return c;
    }
    return 8;
  }

  /// 计入列间隙的列数推算（封面网格用）。
  ///
  /// 老的 [gridColumnsFor] 用 `content / minCell` 取整，忽略了 `(cols-1)*gap`
  /// 的开销 —— 列数越多低估越严重（8 列时误差约 84dp，正好把每格压到下限
  /// 之下，最后一列被 `ClipRect` 裁掉半个）。
  ///
  /// 这里按 `(content + gap) / (minCell + gap)` 求解，误差为 0。
  ///
  /// 但**求出来的值要向下「容忍一点点」再取整**：328 宽、minCell 104、gap 12
  /// 的精确解是 2.93，直接 `floor()` 得 2 —— 而老的算法给的是 3，手机上
  /// 3 列 101 宽的封面一直是能看的（差 3dp 的下限在视觉上完全看不出来）。
  /// 所以留 5% 容差，328 能回到 3 列；真正的容量不足（如 868 宽要 8 列）
  /// 仍然会被挡下来。
  static int gridColumnsForGaps(
    double contentWidth, {
    required double minCell,
    double gap = 12,
    int min = 2,
    int max = 8,
    double tolerance = 0.05,
  }) {
    if (contentWidth <= 0 || minCell <= 0) return min;
    final per = minCell * (1 - tolerance) + gap;
    final c = ((contentWidth + gap) / per).floor();
    return c.clamp(min, max);
  }
}
