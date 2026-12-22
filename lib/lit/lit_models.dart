/// 文献检索的公共模型。
library;

/// 一个检索命中。
///
/// 只描述"这条结果是什么、去哪里拿"，不掺下载状态；下载态由 UI 自己维护，
/// 这样同一本书从两个源同时出来也不会互相踩。
class LitHit {
  /// 源 id：`libgen` / `scihub` / `se` / `arxiv`。
  final String source;

  /// 结果在源内的唯一键（Libgen 是 md5，arXiv 是 id，SE 是 slug）。
  final String id;
  final String title;
  final String author;
  final String year;
  final String language;

  /// 出版社（Libgen 有，其它源一般空）。
  final String publisher;

  /// 页数（Libgen 有）。
  final String pages;

  /// 摘要 / 简介。arXiv 直接给摘要，标准电子书要进详情页抓，
  /// Libgen 没有简介——那种情况详情页只显示元信息，不编内容。
  final String summary;

  /// 小写扩展名，不带点。
  final String ext;

  /// 人能读的大小，例如 `1 MB`；未知为空。
  final String size;

  /// 详情页（点开可以看简介、镜像）。
  final String detailUrl;

  /// 已知直链（arXiv / SE 有，Libgen 要现解析）。
  final String? directUrl;

  const LitHit({
    required this.source,
    required this.id,
    required this.title,
    this.author = '',
    this.year = '',
    this.language = '',
    this.publisher = '',
    this.pages = '',
    this.summary = '',
    this.ext = '',
    this.size = '',
    this.detailUrl = '',
    this.directUrl,
  });

  String get key => '$source:$id';

  /// 序列化为 JSON。用于「AI 书单卡片」持久化：卡片存进会话文件后，
  /// 之后（包括重启）点卡片还能还原成一条完整的 [LitHit] 去走详情页 / 下载。
  Map<String, dynamic> toJson() => {
    'source': source,
    'id': id,
    'title': title,
    'author': author,
    'year': year,
    'language': language,
    'publisher': publisher,
    'pages': pages,
    'summary': summary,
    'ext': ext,
    'size': size,
    'detailUrl': detailUrl,
    if (directUrl != null) 'directUrl': directUrl,
  };

  factory LitHit.fromJson(Map<String, dynamic> j) => LitHit(
    source: j['source']?.toString() ?? '',
    id: j['id']?.toString() ?? '',
    title: j['title']?.toString() ?? '',
    author: j['author']?.toString() ?? '',
    year: j['year']?.toString() ?? '',
    language: j['language']?.toString() ?? '',
    publisher: j['publisher']?.toString() ?? '',
    pages: j['pages']?.toString() ?? '',
    summary: j['summary']?.toString() ?? '',
    ext: j['ext']?.toString() ?? '',
    size: j['size']?.toString() ?? '',
    detailUrl: j['detailUrl']?.toString() ?? '',
    directUrl: j['directUrl']?.toString(),
  );

  /// 能不能进内置阅读器（TXT / EPUB）。
  bool get readableInApp => ext == 'epub' || ext == 'txt';

  /// 内部解析不了的格式，只能交给系统里的其他应用。
  bool get needsExternalApp =>
      !readableInApp &&
      (ext == 'pdf' ||
          ext == 'doc' ||
          ext == 'docx' ||
          ext == 'caj' ||
          ext == 'djvu' ||
          ext == 'mobi' ||
          ext == 'azw3');

  String get mime => litMimeOf(ext);

  String get displayExt => ext.isEmpty ? '?' : ext.toUpperCase();
}

String litMimeOf(String ext) {
  switch (ext.toLowerCase()) {
    case 'pdf':
      return 'application/pdf';
    case 'epub':
      return 'application/epub+zip';
    case 'txt':
      return 'text/plain';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'caj':
      return 'application/caj';
    case 'djvu':
      return 'image/vnd.djvu';
    case 'mobi':
      return 'application/x-mobipocket-ebook';
    case 'azw3':
      return 'application/vnd.amazon.ebook';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}

/// 本地已下载的一个文献文件（下载管理页用）。
class LitFile {
  final String path;
  final String filename;
  final int bytes;
  final String title;
  final String author;
  final String source;

  /// 小写扩展名
  final String ext;

  /// 文件修改时间（毫秒）。下载管理页按「最近下载」倒序排就用它，
  /// 不另外存一份元数据：文件时间本身就是事实。0 表示取不到。
  final int modifiedAt;

  const LitFile({
    required this.path,
    required this.filename,
    required this.bytes,
    required this.title,
    this.author = '',
    this.source = '',
    this.ext = '',
    this.modifiedAt = 0,
  });

  String get mime =>
      LitHit(source: source, id: '', title: title, ext: ext).mime;

  bool get readableInApp => ext == 'epub' || ext == 'txt';
}

/// 下载得到的一个本地文件。
class LitDownload {
  final String path;
  final String filename;
  final int bytes;

  const LitDownload({
    required this.path,
    required this.filename,
    required this.bytes,
  });
}

/// 源返回没有结果时给用户看的话（比如 Sci-Hub 要 DOI）。
class LitSourceHint {
  final String source;
  final String message;
  const LitSourceHint(this.source, this.message);
}
