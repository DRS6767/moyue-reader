/// 条漫连读时「往头部前插上一话」的纯计算部分。
///
/// 【为什么抽出来】
/// `_prependPrev` 里有一半是网络与 setState，另一半是**纯算术**：
///   1. 这条流还能不能往头部长（[_canPrepend]）；
///   2. 前插之后滚动位置要补多少（[_prependShift]）。
/// 第 2 条错了的表现是「往上滑结果画面往下跳」，属于最难靠肉眼复现、
/// 最容易在重构时改坏的 bug —— 所以算在这里，用单测钉住。
///
/// 【为什么补偿量 = 新插入部分的总高度】
/// 头部插入 N 张图后，列表里原有内容整体下移了这 N 张图的高度。
/// 用户手指没动，他看到的内容就应当还是原来那一张，所以 scroll 偏移
/// 必须同步 +N 张的高度。换话处的分隔标题也要算进去（与列表项一致）。
library;

/// 条漫连读图片的解码宽度档位（物理像素）。
///
/// 条漫是 `fitWidth` 撑满屏宽的，显示宽度就是屏宽。原图常见 1200×1800 甚至
/// 更长，按原图全尺寸解成 RGBA 一张就 8MB+，一屏两三张、缓存几十张就是几百
/// MB，滚动时反复解码 / 驱逐 —— 这正是「翻漫画卡一下」的根因。
///
/// 按屏宽向上取档解码：手机 360~430dp × dpr 2~3 ≈ 720~1290px，落进档位里
/// 就是 720~1440，位图内存降到原来的 1/4 上下。平板 / 折叠屏取更大档。
/// 档位而不是精确像素：转屏 / 换设备时同一批图仍共用 imageCache 条目。
const List<int> kComicStripDecodeSteps = <int>[
  720,
  960,
  1080,
  1200,
  1440,
  1920,
  2560,
];

/// 条漫连读的解码宽度：屏宽逻辑像素 × dpr，向上取档。
///
/// 结果直接作为 `Image.memory/file` 的 `cacheWidth`。翻页 / 双页模式有缩放，
/// 不走这个函数（传 null 保留原图）。
int comicStripDecodeWidth(double logicalWidth, double devicePixelRatio) {
  final px = logicalWidth * devicePixelRatio;
  for (final s in kComicStripDecodeSteps) {
    if (px <= s) return s;
  }
  return kComicStripDecodeSteps.last;
}

/// 连读流里一个「图位」（与 comic_page 的 `_Leaf` 同构，只是不依赖 UI）
class StripLeaf {
  const StripLeaf(this.chapter, this.page);
  final int chapter;
  final int page;

  @override
  bool operator ==(Object other) =>
      other is StripLeaf && other.chapter == chapter && other.page == page;

  @override
  int get hashCode => Object.hash(chapter, page);

  @override
  String toString() => 'StripLeaf($chapter,$page)';
}

/// 换话处那条分隔标题的粗估高度（与 comic_page 里列表项用的同一个值）
const double kStripChapterDividerHeight = 62;

/// 流还能不能往头部长。
///
/// [busy] = 已有一次前插在跑；[ended] = 上一话取图失败过（等用户点重试）；
/// [loading] = 整章正在装载（此时流还没建好，插进去会错位）。
bool canPrepend({
  required int headChapter,
  required bool busy,
  required bool ended,
  required bool loading,
  required bool prependBusy,
}) {
  if (loading || prependBusy || busy) return false;
  if (ended) return false;
  return headChapter > 0;
}

/// 前插的补偿量：这批叶子在流里占的总高度（含换话分隔）。
///
/// [aspectOf] 返回某一张图的宽高比（宽/高），拿不到时传 null 表示用均值。
double prependShift({
  required List<StripLeaf> head,
  required double screenWidth,
  required double averageAspect,
  required double Function(StripLeaf leaf) aspectOf,
}) {
  if (screenWidth <= 0) return 0;
  if (head.isEmpty) return 0;
  var h = 0.0;
  int? last;
  for (final leaf in head) {
    if (last != null && last != leaf.chapter) h += kStripChapterDividerHeight;
    last = leaf.chapter;
    final a = aspectOf(leaf);
    h += screenWidth / ((a > 0.05 && a < 20) ? a : averageAspect);
  }
  return h;
}

/// 生成某一话的全部图位
List<StripLeaf> leavesOf(int chapter, int pageCount) => [
  for (var i = 0; i < pageCount; i++) StripLeaf(chapter, i),
];

/// 把新的一话插到流头部，返回**新的**列表（不改原列表，方便测试与回滚）
List<StripLeaf> prependLeaves(List<StripLeaf> stream, List<StripLeaf> head) => [
  ...head,
  ...stream,
];

/// 往流尾部追加一话
List<StripLeaf> appendLeaves(List<StripLeaf> stream, List<StripLeaf> tail) => [
  ...stream,
  ...tail,
];

/// 头部占位块的高度（「正在接上一话 / 上一话没加载出来」）。
///
/// 与 comic_page 的 `_stripHeader` 保持一致：90+36 上下 padding、
/// 20 转圈、14 间距、一行 12.5 字 ≈ 16。
const double kStripHeaderSlotHeight = 176;

/// 有上一话可接时才占位（否则第一话顶部会白一块）
double headerSlotHeight({required int headChapter}) =>
    headChapter > 0 ? kStripHeaderSlotHeight : 0;

/// 前插上一话后滚动位置要补的总量。
///
/// 不只是新插入图片的高度：头插到第 1 话时 [headChapter] 会从 1 变成 0，
/// 顶部「正在接上一话」占位块同时消失（少 176px），漏掉这 176px 画面会
/// 在接上第一话时突然往上窜一下。
double prependCompensation({
  required double contentHeight,
  required int oldHeadChapter,
  required int newHeadChapter,
}) =>
    contentHeight +
    headerSlotHeight(headChapter: newHeadChapter) -
    headerSlotHeight(headChapter: oldHeadChapter);

/// 前插前记录的阅读锚点：可见图位 + 图内相对偏移（从该图顶部起算的 px）。
///
/// 头部前插 N 张图后，旧内容整体下移；比起「按估算高度补差量」，直接钉住
/// 原来可见的那张图、以及手指在图内的相对位置更可靠。锚点图若已不在流里
/// （换话 / 重建），调用方退回原有的高度差补偿。
class StripAnchor {
  const StripAnchor({required this.leaf, required this.relY});

  final StripLeaf leaf;

  /// 从锚点图顶部起算的纵向偏移（px）。
  final double relY;
}

/// 前插 / 占位变真图之后，按锚点重算应落在的滚动偏移。
///
/// [bottoms] 与 [stream] 一一对应：`bottoms[i]` 是第 i 张图的底边 y 坐标。
/// 找到锚点图在新流里的位置，目标偏移 = 该图新顶边 + 图内相对偏移。
/// 锚点图已不在流里返回 null，调用方保留原补偿路径。
double? anchorTargetOffset({
  required List<StripLeaf> stream,
  required List<double> bottoms,
  required StripAnchor anchor,
}) {
  if (stream.isEmpty || bottoms.length != stream.length) return null;
  var idx = -1;
  for (var i = 0; i < stream.length; i++) {
    if (stream[i] == anchor.leaf) {
      idx = i;
      break;
    }
  }
  if (idx < 0) return null;
  final top = idx == 0 ? 0.0 : bottoms[idx - 1];
  return top + anchor.relY;
}

/// 每张图「底边」在连读流里的 y 坐标（**不含**下一张的分隔条），
/// 单调递增，可直接二分。
///
/// 【为什么单独算一张表】
/// 定位「视口顶部是第几张」在滚动回调里每帧都要做一次。以前是每帧从
/// 第 0 张开始逐张累加高度：一话几十张、连读十几话就是上千次除法，
/// 120Hz 下等于每秒十几万次算术 + 每张未知宽高比再去遍历一遍全局宽高比
/// 表（O(张数 × 宽高比数)）。改成「缓存一张底边表 + 二分」后，稳定帧
/// 只剩一次 O(log n)。
///
/// 与 `comic_page._firstVisibleIndex()` 的旧算法**逐字等价**：
/// 换话处先加一条分隔（[kStripChapterDividerHeight]），再累加这一张的
/// 高度；判定条件 `底边(i) > 偏移` 即「第 i 张的下沿已越过视口顶部」，
/// 第一张满足的就是视口最上面那张。
List<double> stripBottoms({
  required List<StripLeaf> stream,
  required double screenWidth,
  required double averageAspect,
  required double Function(StripLeaf leaf) aspectOf,
}) {
  if (screenWidth <= 0 || stream.isEmpty) return const [];
  final out = <double>[];
  var bottom = 0.0;
  int? last;
  for (final leaf in stream) {
    if (last != null && last != leaf.chapter) {
      bottom += kStripChapterDividerHeight;
    }
    last = leaf.chapter;
    final a = aspectOf(leaf);
    // 与旧 `_firstVisibleIndex()` 完全一致：拿到有效正数就用它，否则用均值。
    bottom += screenWidth / ((a.isFinite && a > 0) ? a : averageAspect);
    out.add(bottom);
  }
  return out;
}

/// 单张图在某比例下的流内高度（与 [stripBottoms] 同一口径）。
///
/// 宽高比为有效正数才用它；null / 0 / 负数 / 非有限值一律按 [averageAspect]
/// 占位，和列表项占位高度、底边表定位两处口径保持一致，避免补偿量按
/// 另一套比例算出来跟实际布局对不上。
double stripLeafHeight({
  required double screenWidth,
  required double averageAspect,
  required double? aspect,
}) {
  if (screenWidth <= 0) return 0;
  final a =
      (aspect != null && aspect.isFinite && aspect > 0) ? aspect : averageAspect;
  return screenWidth / a;
}

/// 「占位 → 真图到位」后，锚点以上内容的高度变化 Δ（px）。
///
/// 场景：本地条漫先按未知比例（均值）占位排版，随后某几张图陆续测到真实
/// 宽高比。若这些图在视口锚点**上方**，自身变高/变矮会把锚点顶下去/提上来；
/// 用户手指没动，滚动偏移必须同步补 Δ，才能钉住原来可见的那张图及其图内
/// 位置。
///
/// [aspectsBefore] / [aspectsAfter] 与 [stream] 一一对应：改造前 / 改造后
/// 每张图的宽高比（null 表示当时未知，按 [averageAspect] 占位）。只累加
/// 锚点下标之前的页：
///   - 锚点图自身比例变化不移动它的顶边（目标偏移 = 顶边 + 图内偏移），
///     故不计入；
///   - 锚点之后的页在视口下方，变化不影响当前可见位置，不计入。
///
/// 换话分隔条高度恒定（[kStripChapterDividerHeight]），before/after 两相
/// 抵消，无需参与差值。锚点下标越界 / 屏宽非法时返回 0（不校正）。
double lateAspectDelta({
  required List<StripLeaf> stream,
  required double screenWidth,
  required double averageAspect,
  required List<double?> aspectsBefore,
  required List<double?> aspectsAfter,
  required int anchorIndex,
}) {
  if (screenWidth <= 0 || stream.isEmpty) return 0;
  if (anchorIndex < 0 || anchorIndex >= stream.length) return 0;
  var delta = 0.0;
  for (var i = 0; i < anchorIndex; i++) {
    final before = stripLeafHeight(
      screenWidth: screenWidth,
      averageAspect: averageAspect,
      aspect: i < aspectsBefore.length ? aspectsBefore[i] : null,
    );
    final after = stripLeafHeight(
      screenWidth: screenWidth,
      averageAspect: averageAspect,
      aspect: i < aspectsAfter.length ? aspectsAfter[i] : null,
    );
    delta += after - before;
  }
  return delta;
}

/// 在 [stripBottoms] 的结果上二分，返回视口顶部对应的那张图下标。
///
/// 偏移越过全部图时返回最后一张（与旧算法「循环走完返回 length-1」一致）；
/// 空表返回 -1。
int visibleLeafIndex(List<double> bottoms, double offset) {
  if (bottoms.isEmpty) return -1;
  if (bottoms.last <= offset) return bottoms.length - 1;
  var lo = 0;
  var hi = bottoms.length - 1;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (bottoms[mid] > offset) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}
