/// 轻小说文库的数据模型。
///
/// 只做数据承载，不含任何网络或解析逻辑，便于单测与替换。
library;

/// 搜索结果 / 列表页里的一本书（信息不完整，详情需另取）
class WenkuBookBrief {
  const WenkuBookBrief({
    required this.id,
    required this.name,
    this.cover,
    this.lastUpdate = '',
    this.rating = '',
  });

  final int id;
  final String name;
  final String? cover;

  /// 搜索结果通常拿不到；精确命中详情时会带回来，供排序使用。
  final String lastUpdate;
  final String rating;

  @override
  String toString() => 'WenkuBookBrief($id, $name)';
}

/// 详情页解析出的完整书籍信息
class WenkuBook {
  const WenkuBook({
    required this.id,
    required this.name,
    this.author = '',
    this.category = '',
    this.status = '',
    this.lastUpdate = '',
    this.wordCount = '',
    this.intro = '',
    this.cover,
    this.groupId,
    this.tags = const [],
  });

  final int id;
  final String name;
  final String author;
  final String category;
  final String status;
  final String lastUpdate;
  final String wordCount;
  final String intro;
  final String? cover;

  /// 目录地址需要 `/novel/{groupId}/{bookId}/`，groupId 与 bookId 不同，
  /// 必须从详情页反推，拿不到时由仓库层再抓一次目录链接。
  final int? groupId;

  final List<String> tags;

  WenkuBook copyWith({int? groupId}) => WenkuBook(
    id: id,
    name: name,
    author: author,
    category: category,
    status: status,
    lastUpdate: lastUpdate,
    wordCount: wordCount,
    intro: intro,
    cover: cover,
    groupId: groupId ?? this.groupId,
    tags: tags,
  );
}

/// 目录里的一个章节
class WenkuChapter {
  const WenkuChapter({required this.id, required this.name, this.volume = ''});

  final int id;
  final String name;
  final String volume;

  /// 目录页内唯一的键（章节 id 在同一本书内唯一）
  String get key => '$id';
}

/// 目录的一卷
class WenkuVolume {
  const WenkuVolume({required this.name, required this.chapters});

  final String name;
  final List<WenkuChapter> chapters;
}

/// 章节正文
class WenkuChapterContent {
  const WenkuChapterContent({
    required this.title,
    required this.text,
    this.images = const [],
  });

  final String title;
  final String text;

  /// 插图地址（已归一化为 https 绝对地址）
  final List<String> images;
}

/// 在线书架条目
class WenkuShelfItem {
  const WenkuShelfItem({
    required this.aid,
    required this.bid,
    required this.name,
    this.latestChapter,
    this.latestChapterId,
  });

  final int aid;

  /// 移出书架时站点需要的记录 id
  final int bid;
  final String name;
  final String? latestChapter;
  final String? latestChapterId;
}
