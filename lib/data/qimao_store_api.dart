/// 七猫书城数据层：热搜词、榜单、分类树、分类书籍（只读匿名接口）。
///
/// 接口来自 2026-12-27 实测与 GitHub/Gitee 参考项目（shing-yu/swiftcat、
/// icode_isky/mu-read）交叉核对：
///   - 热搜词 `GET /api/v1/search/hot-word`
///   - 榜单类型/书籍 `GET /api/v1/leader-board`（每榜 Top50，page=2 实测重复）
///   - 分类树 `GET /api/v5/category/index`
///   - 分类书籍 `GET /api/v5/category/get-list`（每页 10 本，翻页有效）
///
/// 账号登录 / 云端书架 / 阅读进度 / 划线：匿名可验证接口不存在，参考项目
/// 也未实现，因此本文件不伪造账号能力；本地书架与进度继续走原链路。
library;

import 'dart:convert';

import 'models.dart';
import 'qimao_client.dart';

/// 七猫热搜词。
class QimaoHotWord {
  const QimaoHotWord({required this.title, this.id = ''});

  final String id;
  final String title;

  factory QimaoHotWord.fromJson(Map<String, dynamic> m) => QimaoHotWord(
    id: _s(m['id']).isEmpty ? _s(m['mark']) : _s(m['id']),
    title: cleanQimaoTitle(_s(m['title'])),
  );

  static String _s(Object? v) => v == null ? '' : '$v'.trim();
}

/// 榜单类型（必读榜/推荐榜/大热榜…）。
class QimaoRankType {
  const QimaoRankType({required this.type, required this.title});

  final String type;
  final String title;

  factory QimaoRankType.fromJson(Map<String, dynamic> m) => QimaoRankType(
    type: '${m['type'] ?? ''}'.trim(),
    title: '${m['title'] ?? ''}'.trim(),
  );
}

/// 书城/榜单/分类卡片里的一本书；字段比详情少，点进详情后由原详情链路补全。
class QimaoBookItem {
  const QimaoBookItem({
    required this.id,
    required this.name,
    this.author = '',
    this.intro = '',
    this.coverUrl = '',
    this.subTitle = '',
    this.score = '',
    this.heat = '',
    this.tags = '',
    this.updateTime = '',
    this.status = '',
    this.wordCount = '',
    this.kind = '',
    this.lastChapter = '',
  });

  final String id;
  final String name;
  final String author;
  final String intro;
  final String coverUrl;

  /// 榜单/分类给出的展示副标题，如 `扮猪吃虎・连载・1704万字`。
  final String subTitle;
  final String score;

  /// 榜单热度文案，如 `必读指数97.5` 或 `当月902.4万次阅读`。
  final String heat;
  final String tags;
  final String updateTime;
  final String status;
  final String wordCount;
  final String kind;
  final String lastChapter;

  bool get isEmptyId => id.isEmpty;

  factory QimaoBookItem.fromJson(Map<String, dynamic> m) {
    final id = _s(m['id']);
    final title = _s(m['original_title']).isEmpty
        ? cleanQimaoTitle(_s(m['title']))
        : _s(m['original_title']);
    final sub = _s(m['sub_title']);
    final parts = sub.split('・').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    String pick(bool Function(String) test) {
      for (final p in parts) {
        if (test(p)) return p;
      }
      return '';
    }

    var status = _status(m['is_over']);
    if (status.isEmpty) {
      status = pick((p) => p == '完结' || p == '连载' || p == '连载中');
      if (status == '连载') status = '连载中';
    }
    final wordText = _s(m['words_num']).isNotEmpty
        ? _s(m['words_num'])
        : pick((p) => p.endsWith('万字') || p.endsWith('字'));
    final readTags = m['read_tags'];
    var heat = _s(m['heat_number']);
    if (heat.isEmpty && readTags is List) {
      heat = readTags.map(_s).where((e) => e.isNotEmpty).take(2).join(' · ');
    }
    if (heat.isEmpty) {
      heat = _s(m['heat']).isEmpty ? _s(m['read_cnt_text']) : _s(m['heat']);
    }
    final tagList = m['book_tag_list'];
    final tags = <String>[];
    if (tagList is List) {
      tags.addAll(tagList.map(_s).where((e) => e.isNotEmpty));
    }
    if (sub.isNotEmpty) {
      // 分类卡片没有 book_tag_list，副标题分段可当标签。
      tags.addAll(
        parts.where(
          (p) =>
              p != status &&
              p != '连载' &&
              p != '连载中' &&
              p != '完结' &&
              p != wordText,
        ),
      );
    }
    for (final key in const <String>['category2_name', 'category1_name']) {
      final v = _s(m[key]);
      if (v.isNotEmpty) tags.add(v);
    }
    final seen = <String>{};
    final tagText = tags.where(seen.add).take(6).join(',');
    return QimaoBookItem(
      id: id,
      name: title,
      author: _s(m['original_author']).isEmpty
          ? _s(m['author'])
          : _s(m['original_author']),
      intro: _s(m['intro']),
      coverUrl: _s(m['image_link']),
      subTitle: sub,
      score: _s(m['score']),
      heat: heat,
      tags: tagText,
      updateTime: QimaoRepository.formatTime(m['update_time']),
      status: status,
      wordCount: wordText,
      kind: _s(m['category2_name']).isEmpty
          ? _s(m['category1_name']).isEmpty
                ? (parts.isEmpty ? '' : parts.first)
                : _s(m['category1_name'])
          : _s(m['category2_name']),
      lastChapter: _s(m['latest_chapter_title']),
    );
  }

  Book toBook() => Book(
    name: name,
    author: author,
    coverUrl: coverUrl,
    intro: intro,
    kind: kind,
    lastChapter: lastChapter,
    updateTime: updateTime,
    status: status,
    wordCount: wordCount,
    rating: score,
    heat: heat,
    tags: tags,
    bookUrl: '$kQimaoSourceUrl/book/$id/',
    sourceUrl: kQimaoSourceUrl,
    sourceName: kQimaoSourceName,
  );

  static String _s(Object? v) => v == null ? '' : '$v'.trim();

  static String _status(Object? raw) {
    final v = _s(raw).toLowerCase();
    if (v.isEmpty) return '';
    return v == '1' || v == 'true' || v == '完结' ? '完结' : '连载中';
  }
}

/// 分类树分组（热门 / 题材 / 情节 / 角色 / 风格）。
class QimaoCategoryGroup {
  const QimaoCategoryGroup({required this.title, required this.items});

  final String title;
  final List<QimaoCategory> items;
}

/// 单个分类标签。
class QimaoCategory {
  const QimaoCategory({
    required this.id,
    required this.type,
    required this.title,
    this.corner = '',
  });

  final String id;
  final String type;
  final String title;
  final String corner;

  factory QimaoCategory.fromJson(Map<String, dynamic> m) => QimaoCategory(
    id: '${m['category_id'] ?? ''}'.trim(),
    type: '${m['category_type'] ?? ''}'.trim().isEmpty
        ? '2'
        : '${m['category_type'] ?? ''}'.trim(),
    title: '${m['title'] ?? ''}'.trim(),
    corner: '${m['corner_tag'] ?? ''}'.trim(),
  );
}

/// 分类下的一页书籍。
class QimaoCategoryPage {
  const QimaoCategoryPage({
    required this.title,
    required this.annotation,
    required this.books,
    required this.page,
    required this.hasMore,
  });

  final String title;
  final String annotation;
  final List<QimaoBookItem> books;
  final int page;

  /// 是否可能还有下一页。`meta.total_pages=1000` 是服务端占位值，
  /// 因此以「本页拿满 10 本」作为保守的还有更多，空/不满即到底。
  final bool hasMore;
}

/// 榜单结果：类型列表 + 当前榜的书籍。
class QimaoRankBoard {
  const QimaoRankBoard({required this.types, required this.books});

  final List<QimaoRankType> types;
  final List<QimaoBookItem> books;
}

/// 七猫书城仓库：解析各只读接口，失败时抛出异常由 UI 展示重试。
class QimaoStoreApi {
  QimaoStoreApi({QimaoClient? client}) : _client = client ?? QimaoClient();

  final QimaoClient _client;

  static const int categoryPageSize = 10;
  static const int webCategoryPageSize = 30;

  /// 榜单里明确不想要或匿名不可用的类型（与参考实现一致，防服务端改版）。
  static const Set<String> _hiddenRankTypes = <String>{
    'secondary-story-store',
    'character_list',
    'hot_search_list', // 匿名实测 401，热词改走 search/hot-word
  };

  /// 默认展示的榜单：必读 / 推荐 / 大热 / 新书 / 完结 / 飙升 / 好评。
  static const List<String> defaultRankTypes = <String>[
    'must_read_list',
    'rec_list',
    'hot_list',
    'new_list',
    'end_list',
    'up_list',
    'good_comment_list',
  ];

  Future<List<QimaoHotWord>> hotWords() async {
    final data = await _client.hotWords();
    final list = data['list'];
    if (list is! List) return const <QimaoHotWord>[];
    return <QimaoHotWord>[
      for (final e in list.whereType<Map>())
        if ('${e['title'] ?? ''}'.trim().isNotEmpty)
          QimaoHotWord.fromJson(e.cast<String, dynamic>()),
    ];
  }

  /// 拉榜单：一次请求同时返回类型列表和该榜书籍。
  Future<QimaoRankBoard> rankBoard({
    String rankType = 'must_read_list',
    int genderTab = 1,
  }) async {
    final data = await _client.leaderBoard(
      rankType: rankType,
      genderTab: genderTab,
    );
    final rawTypes = data['rank_list'];
    final types = <QimaoRankType>[];
    if (rawTypes is List) {
      for (final e in rawTypes.whereType<Map>()) {
        final t = QimaoRankType.fromJson(e.cast<String, dynamic>());
        if (t.type.isEmpty || t.title.isEmpty) continue;
        if (_hiddenRankTypes.contains(t.type)) continue;
        types.add(t);
      }
    }
    final books = _parseBooks(data['books']);
    return QimaoRankBoard(types: types, books: books);
  }

  /// 分类树（男频 1 / 女频 2 / 出版 3）。
  ///
  /// 优先使用 App 分类树（分组更细、与分类书籍接口配套）；仅当 App 分类
  /// 为空/失败时，回退到网页端 `/api/classify/select-option` 的一级分类。
  Future<List<QimaoCategoryGroup>> categoryGroups({int genderTab = 1}) async {
    Object? appError;
    try {
      final data = await _client.categoryIndex(genderTab: genderTab);
      final raw = data['category_list'];
      if (raw is List) {
        final groups = <QimaoCategoryGroup>[];
        for (final g in raw.whereType<Map>()) {
          final gm = g.cast<String, dynamic>();
          final itemsRaw = gm['list'];
          final items = <QimaoCategory>[];
          if (itemsRaw is List) {
            for (final it in itemsRaw.whereType<Map>()) {
              final c = QimaoCategory.fromJson(it.cast<String, dynamic>());
              if (c.id.isEmpty || c.title.isEmpty) continue;
              items.add(c);
            }
          }
          final title = '${gm['title'] ?? ''}'.trim();
          if (title.isEmpty || items.isEmpty) continue;
          groups.add(QimaoCategoryGroup(title: title, items: items));
        }
        if (groups.isNotEmpty) return groups;
      }
    } catch (e) {
      appError = e;
    }
    try {
      final data = await _client.webClassifyOptions();
      final list = data['category'];
      final items = <QimaoCategory>[];
      if (list is List) {
        for (final e in list.whereType<Map>()) {
          final m = e.cast<String, dynamic>();
          final id = '${m['id'] ?? ''}'.trim();
          final title = '${m['name'] ?? ''}'.trim();
          if (id.isEmpty || id == 'a' || title.isEmpty || title == '全部') {
            continue;
          }
          items.add(QimaoCategory(id: id, type: 'web', title: title));
        }
      }
      if (items.isNotEmpty) {
        return <QimaoCategoryGroup>[
          QimaoCategoryGroup(title: '网页分类', items: items),
        ];
      }
    } catch (e) {
      appError ??= e;
    }
    if (appError != null) throw appError;
    return const <QimaoCategoryGroup>[];
  }

  /// 分类下的书籍（App 10 本/页；网页端回退 30 本/页）。
  Future<QimaoCategoryPage> categoryBooks({
    required int genderTab,
    required String categoryId,
    String categoryType = '2',
    int page = 1,
  }) async {
    if (categoryType == 'web') {
      final html = await _client.webClassifyHtml(
        categoryId: categoryId,
        page: page,
      );
      final books = parseClassifyHtml(html);
      return QimaoCategoryPage(
        title: '',
        annotation: '',
        books: books,
        page: page,
        hasMore: books.length >= webCategoryPageSize,
      );
    }
    final data = await _client.categoryBooks(
      genderTab: genderTab,
      categoryId: categoryId,
      categoryType: categoryType,
      page: page,
    );
    final books = _parseBooks(data['books']);
    final meta = data['meta'];
    final rawPage = meta is Map ? int.tryParse('${meta['page'] ?? ''}') : null;
    final hasMore = books.length >= categoryPageSize;
    return QimaoCategoryPage(
      title: '${data['title'] ?? ''}'.trim(),
      annotation: '${data['annotation'] ?? ''}'.trim(),
      books: books,
      page: rawPage ?? page,
      hasMore: hasMore,
    );
  }

  /// 解析网页分类页 HTML 中的 `bookList:[{...}]`。
  ///
  /// 网页数据是 JS 字面量而非严格 JSON：部分字段是变量引用（如 `is_over_txt:i`），
  /// 这里只取字符串/数字字面量，变量引用留空，由 [QimaoBookItem] 兜底。
  static List<QimaoBookItem> parseClassifyHtml(String html) {
    final start = html.indexOf('bookList');
    if (start < 0) return const <QimaoBookItem>[];
    final bracket = html.indexOf('[', start);
    if (bracket < 0) return const <QimaoBookItem>[];
    final arrayEnd = _balancedEnd(html, bracket, '[', ']');
    if (arrayEnd < 0) return const <QimaoBookItem>[];
    final arr = html.substring(bracket + 1, arrayEnd);
    final out = <QimaoBookItem>[];
    final seen = <String>{};
    var i = 0;
    while (i < arr.length) {
      if (arr[i] != '{') {
        i++;
        continue;
      }
      final end = _balancedEnd(arr, i, '{', '}');
      if (end < 0) break;
      final fields = _parseJsFields(arr.substring(i + 1, end));
      final id = '${fields['book_id'] ?? ''}'.trim();
      final title = '${fields['title'] ?? ''}'.trim();
      if (id.isNotEmpty && title.isNotEmpty) {
        final m = <String, dynamic>{
          ...fields,
          'id': id,
          'is_over': fields['is_over_txt'],
          'update_time': fields['update_time_txt'],
          'latest_chapter_title': fields['latest_chapter_title'],
        };
        final item = QimaoBookItem.fromJson(m);
        if (item.name.isNotEmpty && seen.add(item.id)) out.add(item);
      }
      i = end + 1;
    }
    return out;
  }

  static Map<String, dynamic> _parseJsFields(String obj) {
    final re = RegExp(
      r'''([A-Za-z_$][\w$]*)\s*:\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)'|([^,}]+))''',
    );
    final out = <String, dynamic>{};
    for (final m in re.allMatches(obj)) {
      final key = m.group(1);
      if (key == null) continue;
      if (m.group(2) != null) {
        try {
          out[key] = jsonDecode('"${m.group(2)}"');
        } catch (_) {
          out[key] = m.group(2);
        }
      } else if (m.group(3) != null) {
        out[key] = m.group(3)!
            .replaceAll(r"\'", "'")
            .replaceAll(r'\\', '\\');
      } else {
        final t = (m.group(4) ?? '').trim();
        if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(t)) out[key] = t;
      }
    }
    return out;
  }

  static int _balancedEnd(String s, int openIdx, String open, String close) {
    var depth = 0;
    String? quote;
    var escaped = false;
    for (var i = openIdx; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (escaped) {
          escaped = false;
          continue;
        }
        if (c == r'\') {
          escaped = true;
          continue;
        }
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'" || c == '`') {
        quote = c;
        continue;
      }
      if (c == open) {
        depth++;
      } else if (c == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  /// 供搜索/详情里快速查分页（复用原 QimaoRepository 的签名与解析）。
  static List<QimaoBookItem> parseSearchBooks(List<dynamic>? books) {
    if (books == null) return const <QimaoBookItem>[];
    return <QimaoBookItem>[
      for (final e in books.whereType<Map>())
        if ('${e['id'] ?? ''}'.trim().isNotEmpty &&
            '${e['is_audio'] ?? ''}' != '1' &&
            '${e['data_type'] ?? ''}' != 'album')
          QimaoBookItem.fromJson(e.cast<String, dynamic>()),
    ];
  }

  List<QimaoBookItem> _parseBooks(Object? raw) {
    if (raw is! List) return const <QimaoBookItem>[];
    final out = <QimaoBookItem>[];
    final seen = <String>{};
    for (final e in raw.whereType<Map>()) {
      final item = QimaoBookItem.fromJson(e.cast<String, dynamic>());
      if (item.id.isEmpty || item.name.isEmpty) continue;
      if (seen.add(item.id)) out.add(item);
    }
    return out;
  }
}