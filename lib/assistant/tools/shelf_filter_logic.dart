/// AI 助手 · 书架「状态筛选」的纯逻辑（独立出来好测）
///
/// 关键词搜索回答不了「我哪些书还没封面 / 有哪些漫画 / 哪几本读完了」——
/// 那是**状态**，不是书名里的字。这里把判断抽成纯函数，`AppBridge.filterShelf`
/// 和单测共用同一份实现，避免「工具里一套、测试里另一套」。
library;

import '../../data/models.dart' show ShelfItem;

/// 阅读状态分桶：一本书只可能落进三者之一，互不重叠。
enum ShelfReadBucket { finished, reading, unread }

/// 按「总章数 + 当前章」判定一本书属于哪个阅读桶。
///
/// 【v1.26.78】抽出来是因为原来 `readingStats` 用三个各自独立的 `if` 统计，
/// 导致单章书（总1章、读到第0章）会 `chapterIndex>=n-1` 即 `0>=0` 成立，
/// 同时被计入「读完」和「没翻过」——四宫格相加比书架总数还多。互斥分桶后，
/// finished + reading + unread 恒等于总数。判据与 [shelfMatchesFilter] 一致：
///   · finished：有目录，且已读到最后一章（chapterIndex >= n-1）；
///   · unread  ：一章都没翻过（chapterIndex == 0）；
///   · reading ：其余（翻过但没到最后一章）。
ShelfReadBucket shelfReadBucket({
  required int chapterCount,
  required int chapterIndex,
}) {
  final done = chapterCount > 0 && chapterIndex >= chapterCount - 1;
  if (done) return ShelfReadBucket.finished;
  if (chapterIndex == 0) return ShelfReadBucket.unread;
  return ShelfReadBucket.reading;
}

/// 规整筛选词：去空白、转小写。
String normalizeShelfFilter(String raw) => raw.trim().toLowerCase();

/// 这本书是否符合筛选条件。`null` 表示筛选词不认识（调用方据此报错）。
bool? shelfMatchesFilter(ShelfItem it, String filter) {
  final f = normalizeShelfFilter(filter);
  final b = it.book;
  return switch (f) {
    // 没封面：coverUrl 空。file:// 和 http 都算「有」。
    'no_cover' || '无封面' || '没封面' || 'nocover' => b.coverUrl.trim().isEmpty,
    'comic' || '漫画' => b.isComic,
    'novel' || '小说' => !b.isComic && !b.isLocal,
    'local' || '本地' || '本地书' => b.isLocal,
    // 读完：有目录，且已读到最后一章。
    'finished' ||
    '已读完' ||
    '读完' => it.totalChapters > 0 && it.chapterIndex >= it.totalChapters - 1,
    // 在读：翻过，但还没到最后一章（目录缺失时只看「翻过」）。
    'reading' || '在读' =>
      it.chapterIndex > 0 &&
          (it.totalChapters == 0 || it.chapterIndex < it.totalChapters - 1),
    'unread' || '没翻过' || '未读' => it.chapterIndex == 0,
    _ => null,
  };
}

/// 筛选词 → 给人看的名字。不认识返回 null。
String? shelfFilterLabel(String filter) =>
    switch (normalizeShelfFilter(filter)) {
      'no_cover' || '无封面' || '没封面' || 'nocover' => '没有封面',
      'comic' || '漫画' => '漫画',
      'novel' || '小说' => '小说',
      'local' || '本地' || '本地书' => '本地书',
      'finished' || '已读完' || '读完' => '已读完',
      'reading' || '在读' => '在读',
      'unread' || '没翻过' || '未读' => '没翻过',
      _ => null,
    };

/// 阅读纸张词 → 索引（0 纸白 / 1 牛皮 / 2 夜间 / 3 纯黑）。不认识返回 null。
int? paperThemeIndexOf(String raw) => switch (raw.trim().toLowerCase()) {
  'paper' || '白' || '纸白' || '白色' || 'light' => 0,
  'sepia' || '牛皮' || '米黄' || '暖黄' || 'yellow' => 1,
  'night' || '夜间' || '夜蓝' || 'blue' => 2,
  'black' || '纯黑' || '黑' || 'dark' => 3,
  _ => null,
};

/// 纸张索引 → 名字。
String paperThemeLabel(int i) => switch (i) {
  0 => '纸白',
  1 => '牛皮',
  2 => '夜间',
  _ => '纯黑',
};
