/// 漫画统一数据结构。
///
/// 设计上与小说侧的 Book / Chapter / ShelfItem 字段一一对应，
/// 方便通过 [MangaBinder] 直接转成书架条目，复用现有书架、历史、
/// 离线缓存、ComicPage 阅读器，而不改动任何小说业务代码。
///
///   MangaBrief   ≈ 搜索结果            → Book(简略)
///   MangaDetail  ≈ 书籍详情 + 目录     → Book + List<Chapter>
///   MangaChapter ≈ Chapter
///   MangaPage    ≈ 正文里的一「页图片」→ ComicPage 的 _pages
library;

/// 搜索/列表里的一条漫画。
class MangaBrief {
  /// 图源内部 id（腾讯动漫是数字 comicId）
  final String id;
  final String title;
  final String cover;
  final String latest;
  final String sourceId;

  /// 详情页绝对地址
  final String url;

  /// 搜索结果里能拿到的更新时间（如禁漫接口的 update_at）与评分文案。
  /// 多数图源没有这两项，留空时搜索排序会把它们稳定排在已知项后面。
  final int updateAt;
  final String rating;

  const MangaBrief({
    required this.id,
    required this.title,
    required this.cover,
    required this.sourceId,
    required this.url,
    this.latest = '',
    this.updateAt = 0,
    this.rating = '',
  });

  MangaBrief copyWith({String? title}) => MangaBrief(
    id: id,
    title: title ?? this.title,
    cover: cover,
    latest: latest,
    sourceId: sourceId,
    url: url,
    updateAt: updateAt,
    rating: rating,
  );
}

/// 详情页：封面、标题、简介、分类、章节列表。
class MangaDetail {
  final MangaBrief brief;
  final String author;
  final String intro;

  /// 分类/标签，逗号分隔（对齐小说 Book.kind）
  final String categories;

  /// 独立标签列表（禁漫 JM 用来做可点击标签；其它图源为空）
  final List<String> tags;
  final String status;
  final String lastChapter;
  final List<MangaChapter> chapters;

  /// 详情页附加互动数据（JM 等支持账号互动的图源使用；其它源为默认值）
  final int likeCount;
  final int commentCount;
  final bool liked;
  final bool isFavorite;
  final String seriesId;

  const MangaDetail({
    required this.brief,
    this.author = '',
    this.intro = '',
    this.categories = '',
    this.tags = const <String>[],
    this.status = '',
    this.lastChapter = '',
    this.chapters = const [],
    this.likeCount = 0,
    this.commentCount = 0,
    this.liked = false,
    this.isFavorite = false,
    this.seriesId = '',
  });

  String get id => brief.id;
  String get title => brief.title;
  String get cover => brief.cover;
  String get url => brief.url;
}

/// 一话（章节）。url 是项目内部约定的虚拟地址，不直接请求。
class MangaChapter {
  final String id;
  final String name;
  final String url;

  /// 在目录里的序号，用于显示与排序
  final int index;

  const MangaChapter({
    required this.id,
    required this.name,
    required this.url,
    required this.index,
  });
}

/// 一页图片。带宽高是为了让阅读器在图片加载前就能算出占位高度，
/// 条漫模式下不会「加载完一张就跳一下」。
class MangaPage {
  final String url;
  final int width;
  final int height;

  const MangaPage({required this.url, this.width = 0, this.height = 0});

  double get aspect => width > 0 && height > 0 ? width / height : 0.7;
}

/// 图源出问题的统一错误类型（对齐 wenku 侧的 WenkuException）。
enum MangaErrorKind { network, timeout, http, parse, notFound, unknown }

class MangaException implements Exception {
  final MangaErrorKind kind;
  final String message;
  final String detail;

  const MangaException(this.kind, this.message, [this.detail = '']);

  @override
  String toString() => detail.isEmpty ? message : '$message\n$detail';
}
