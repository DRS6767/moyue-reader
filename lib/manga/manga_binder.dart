/// 漫画 → 现有书架模型的适配层。
///
/// 关键决定：**不新建漫画书架、不新建阅读器**。
/// 把漫画包装成 `Book(mediaType: comic)` + `Chapter` 放进现有书架后，
/// shelf_page 会自动路由到已有的 ComicPage，历史、进度、离线缓存、
/// 章节下载、书签全部原样复用（见 shelf_page.dart:101）。
library;

import '../data/models.dart';
import 'manga_models.dart';
import 'manga_source.dart';

class MangaBinder {
  MangaBinder._();

  /// 每个图源一个虚拟书源，`url` 用该图源自己的根地址。
  /// 以前所有漫画共用 `https://ac.qq.com`，多图源后会让 A 源的书
  /// 带上 B 源的 Referer，图片 CDN 直接拒绝 —— 这正是「只有一个源还看不了」
  /// 的一个根因。
  static BookSource bookSource(MangaSource s) => BookSource(
    name: s.name,
    url: s.baseUrl,
    group: '漫画',
    comment: '内置漫画图源（解析在 lib/manga），仅供本地个人学习研究',
    enabled: true,
    type: MediaKind.comic,
  );

  static Book toBook(MangaDetail d, MangaSource s) => Book(
    name: d.title,
    author: d.author,
    coverUrl: d.cover,
    intro: d.intro,
    kind: d.categories,
    lastChapter: d.lastChapter,
    status: d.status,
    wordCount: '${d.chapters.length} 话',
    bookUrl: d.url.isEmpty ? '${s.baseUrl}/comic/${d.id}' : d.url,
    sourceUrl: s.baseUrl,
    sourceName: s.name,
    mediaType: MediaKind.comic,
  );

  /// 章节 url 用虚拟协议 `manga:{源id}:{漫画id}:{话id}`，
  /// 由 SourceRepo.comicPageResolver 接管，不走通用 HTML 规则引擎。
  /// 阅读页还能从这个地址反推出图源，得到正确的图片请求头。
  static List<Chapter> toChapters(MangaDetail d) => [
    for (final c in d.chapters) Chapter(name: c.name, url: c.url),
  ];

  static ShelfItem toShelf(MangaDetail d, MangaSource s) => ShelfItem(
    book: toBook(d, s),
    chapters: toChapters(d),
    updatedAt: DateTime.now().millisecondsSinceEpoch,
  );
}
