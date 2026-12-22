/// 文库书籍与本地书架之间的转换。
///
/// 设计取舍：**不另造一套阅读器**。文库书以 `sourceUrl == 'wenku'` 的身份进入
/// 现有书架，章节 url 里塞进 `bookId:groupId:chapterId`，阅读页遇到这个 sourceUrl
/// 就改走 [WenkuRepository] 取正文。这样书签、听书、缓存、深色模式全部自动复用。
library;

import '../data/models.dart';
import 'wenku_models.dart';

class WenkuBinder {
  WenkuBinder._();

  static const sourceUrl = 'wenku';
  static const sourceName = '轻小说文库';

  /// 章节 url 的编码格式：`wenku:{bookId}:{groupId}:{chapterId}`
  static String chapterUrl(int bookId, int groupId, int chapterId) =>
      '$sourceUrl:$bookId:$groupId:$chapterId';

  /// 解析章节 url，失败返回 null
  static ({int bookId, int groupId, int chapterId})? parseChapterUrl(
    String url,
  ) {
    final parts = url.split(':');
    if (parts.length != 4 || parts[0] != sourceUrl) return null;
    final bid = int.tryParse(parts[1]);
    final gid = int.tryParse(parts[2]);
    final cid = int.tryParse(parts[3]);
    if (bid == null || gid == null || cid == null) return null;
    return (bookId: bid, groupId: gid, chapterId: cid);
  }

  /// 文库书 → 书架条目
  static ({Book book, List<Chapter> chapters}) toShelf(
    WenkuBook b,
    List<WenkuChapter> chapters,
  ) {
    // 目录分组 id（URL 第二段）与书籍 id（`/book/{id}.htm` 的那个 id）**不是同一个数**。
    // 详情页给不出时按站点规则 `bookId ~/ 1000` 算（例如 1523 → 1），
    // 至少为 1。绝不能拿 bid 顶替 gid：那样每一章的地址都是
    // `/novel/{bid}/{bid}/{cid}.htm`，站点常常照样返回一页——只不过是**别的书**，
    // 于是「点进去没有这本书」。gid 会随章节 url 一起写进书架，错了就一直错。
    final gid = b.groupId ?? (b.id ~/ 1000).clamp(1, 1 << 30);
    final book = Book(
      name: b.name,
      author: b.author,
      coverUrl: b.cover ?? '',
      intro: b.intro,
      kind: b.category,
      lastChapter: chapters.isEmpty ? '' : chapters.last.name,
      updateTime: b.lastUpdate,
      status: b.status,
      wordCount: b.wordCount,
      bookUrl: 'https://www.wenku8.cc/book/${b.id}.htm',
      sourceUrl: sourceUrl,
      sourceName: sourceName,
    );
    final list = [
      for (final c in chapters)
        Chapter(
          name: c.name,
          url: chapterUrl(b.id, gid, c.id),
          volume: c.volume,
        ),
    ];
    return (book: book, chapters: list);
  }

  /// 从书架条目反查文库 bookId
  static int? bookIdOf(Book b) {
    final m = RegExp(r'/book/(\d+)\.htm').firstMatch(b.bookUrl);
    return int.tryParse(m?.group(1) ?? '');
  }

  static bool isWenku(Book b) => b.sourceUrl == sourceUrl;
}
