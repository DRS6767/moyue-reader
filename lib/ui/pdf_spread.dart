/// PDF 双页排布：把「绝对页号」映射成「摊」（spread）。
///
/// 【为什么锚定页号，而不是按当前页取左右】
/// 最直觉的写法是「当前页和它的下一页拼一摊」。但那样一翻页就错位：从
/// (2,3) 翻到下一摊变成 (3,4)，第 3 页被看了两遍，再往回翻又只剩 (2,3)——
/// 用户会觉得「翻页总是少一页 / 多一页」。改成 `页号 → 摊` 的纯函数后，
/// 同一页永远落在同一摊，前进、后退、退出重开都不散。
///
/// 配对规则：第 0 页（封面）单独一摊，其后 (1,2)、(3,4)… 封面不跟正文拼，
/// 否则跨页的图会被撕成两半还不知道哪半是封面。
///
/// 纯函数，可离线单测（见 `test/pdf_spread_test.dart`）。
library;

/// 双页模式下一共有几摊。
///
/// 页数为 0 时返回 0（打不开的文件），其余按「封面 1 摊 + 每 2 页 1 摊」。
int pdfSpreadCount(int pageCount) {
  if (pageCount <= 0) return 0;
  return pageCount ~/ 2 + 1;
}

/// 第 [page] 页属于第几摊（0 基）。
int pdfSpreadOfPage(int page) => page <= 0 ? 0 : (page + 1) ~/ 2;

/// 第 [spread] 摊的第一页（0 基页号）。
int pdfFirstPageOfSpread(int spread) => spread <= 0 ? 0 : spread * 2 - 1;

/// 第 [spread] 摊包含哪些页。最后一摊可能只有一页（总页数为奇数时）。
List<int> pdfPagesOfSpread(int spread, int pageCount) {
  if (pageCount <= 0) return const [];
  if (spread <= 0) return const [0];
  final a = spread * 2 - 1;
  if (a >= pageCount) return const [];
  final b = a + 1;
  return b < pageCount ? [a, b] : [a];
}

/// 页码标签：单页时是「12」，双页时是「12-13」。用于顶栏与进度条。
String pdfPageLabel(int spread, int pageCount, {required bool twoUp}) {
  final pages = twoUp ? pdfPagesOfSpread(spread, pageCount) : [spread];
  if (pages.isEmpty) return '';
  final first = pages.first + 1;
  if (pages.length == 1) return '$first';
  return '$first-${pages.last + 1}';
}
