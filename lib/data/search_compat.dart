/// 全量书源搜索/解析的通用兼容层（纯 Dart，无网络、无 UI）。
///
/// 各书源暴露出来的问题很像：书名带 `<em>` 高亮标签或 HTML 实体、接口字段
/// 在 `title/book_name/bookName` 之间摇摆、旧书名只留在别名里、作者字段
/// 缺失或带「作者：」前缀、广告/空项混进结果、标题精确命中被前缀/包含压住。
/// 这里把这些判断收敛成一套可复用逻辑，源层解析完统一过一遍：
///   · [cleanSearchText] / [cleanSearchAuthor]：标签、实体、零宽字符、空白清洗；
///   · [extractAliasesFromText] / [aliasesFromJson]：曾用名/别名提取；
///   · [firstJsonString]：常见字段名兜底（蛇形/驼峰/大小写不敏感）；
///   · [searchMatchRank] / [authorMatchesKeyword]：统一相关性分档；
///   · [prepareSearchBooks]：去空/去广告/去重、别名标注、作者匹配标注。
///
/// 原则：只清洗与补充已返回的数据，不凭空造书、不伪造不存在的接口。
library;

import 'book_query.dart';
import 'models.dart';

/// 归一化搜索键：先清标签/实体/空白，再走全站统一的标点/全半角归一化。
String normalizeSearchKey(String raw) =>
    normalizeBookText(cleanSearchText(raw));

const Map<String, String> _kNamedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'ensp': ' ',
  'emsp': ' ',
  'thinsp': ' ',
  'middot': '·',
  'bull': '•',
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'laquo': '«',
  'raquo': '»',
  'copy': '©',
  'reg': '®',
  'trade': '™',
  'times': '×',
  'divide': '÷',
  'deg': '°',
  'plusmn': '±',
  'frac12': '½',
  'sup2': '²',
  'sup3': '³',
  'micro': 'µ',
  'para': '¶',
  'sect': '§',
  'yen': '¥',
  'euro': '€',
  'pound': '£',
  'cent': '¢',
  'larr': '←',
  'rarr': '→',
  'uarr': '↑',
  'darr': '↓',
  'harr': '↔',
  'hearts': '♥',
  'spades': '♠',
  'clubs': '♣',
  'diams': '♦',
};

final RegExp _kZeroWidthRe = RegExp(r'[\uFEFF\u200B-\u200D\u2060]');
final RegExp _kBrRe = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _kBlockBreakRe = RegExp(
  r'</?(?:p|div|li|tr|h[1-6])(?:\s[^<>]*)?>',
  caseSensitive: false,
);
final RegExp _kTagRe = RegExp(r'</?[a-zA-Z][^<>]{0,160}>');
final RegExp _kEntityRe = RegExp(
  r'&(#[xX][0-9a-fA-F]{1,8}|#[0-9]{1,8}|[a-zA-Z][a-zA-Z0-9]{1,12});',
);
final RegExp _kUnicodeSpaceRe = RegExp(
  r'[\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]',
);
final RegExp _kRunSpaceRe = RegExp(r'\s+');
final RegExp _kAuthorPrefixRe = RegExp(r'^\s*作\s*者\s*[:：]?\s*');

/// 清掉 HTML 高亮标签、HTML 实体、零宽字符并折叠空白。
///
/// 站点搜索接口很常见把书名返回成 `<em>诡秘</em>之主` 或
/// `诡秘&amp;之主`、`&#39759;秘`；不清洗时书名既不能精确匹配，展示也带标签。
String cleanSearchText(String raw) {
  if (raw.isEmpty) return '';
  var s = raw.replaceAll(_kZeroWidthRe, '');
  s = s.replaceAll(_kBrRe, ' ').replaceAll(_kBlockBreakRe, ' ');
  // 某些接口甚至把高亮标签再实体转义一次（&lt;em&gt;）；解两轮足够。
  for (var i = 0; i < 2; i++) {
    final next = _decodeEntities(s);
    if (next == s) break;
    s = next;
  }
  s = s.replaceAll(_kTagRe, '');
  s = s.replaceAll(_kUnicodeSpaceRe, ' ');
  s = s.replaceAll(_kRunSpaceRe, ' ');
  return s.trim();
}

/// 作者字段清洗：在 [cleanSearchText] 基础上去掉「作者：」前缀。
///
/// 注意不要顺手剥掉末尾「著」：站内作者字段有的是「江南」，有的是「江南著」，
/// 它们应保持为不同的相关性档位（精确 vs 包含），也避免误伤名字本身带「著」。
String cleanSearchAuthor(String raw) {
  var s = cleanSearchText(raw);
  if (s.isEmpty) return '';
  s = s.replaceFirst(_kAuthorPrefixRe, '');
  return s.trim();
}

String _decodeEntities(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(_kEntityRe, (m) {
    final body = m.group(1) ?? '';
    if (body.startsWith('#')) {
      final hex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
      final cp = int.tryParse(
        hex ? body.substring(2) : body.substring(1),
        radix: hex ? 16 : 10,
      );
      if (cp == null || cp <= 0 || cp > 0x10FFFF) return m.group(0)!;
      if (cp >= 0xD800 && cp <= 0xDFFF) return m.group(0)!;
      return String.fromCharCode(cp);
    }
    return _kNamedEntities[body.toLowerCase()] ?? m.group(0)!;
  });
}

/// 是否像空项/广告位（标题清洗后为空或本身就是广告占位）。
///
/// 调用方若已经做过 [cleanSearchText]（如 [prepareSearchBooks]），请改用
/// [isJunkCleanName]，避免把同一批 8 条清洗规则再完整跑一遍。
bool isJunkSearchName(String raw) {
  if (raw.isEmpty) return true;
  return isJunkCleanName(cleanSearchText(raw));
}

/// [isJunkSearchName] 的「已清洗」版本：入参必须是 [cleanSearchText] 的结果。
bool isJunkCleanName(String s) {
  if (s.isEmpty) return true;
  final n = normalizeBookText(s);
  if (n.isEmpty) return true;
  const junk = <String>{'广告', '推广', '赞助', '赞助商', '热门推荐', '猜你喜欢', '为你推荐'};
  if (junk.contains(s) || n == 'ad' || n == 'null' || n == 'undefined') {
    return true;
  }
  return false;
}

/// 判定「已经过一次 [cleanSearchText] 的书名」是否为空项/广告。
///
/// [cleanSearchText] 并非严格幂等：解码实体可能产生零宽字符或新的实体，
/// 解码出的标签/空白也还要靠后续步骤清除。这类名字再洗一次仍会变化，
/// 必须按旧口径 [isJunkSearchName] 再判，否则 `&#8203;`、三层实体编码的
/// `广告` 等会被当成正常书名保留。常态书名只多两次廉价匹配，不再全文重洗。
bool _isJunkPreparedName(String name) {
  if (_kZeroWidthRe.hasMatch(name) || _kEntityRe.hasMatch(name)) {
    return isJunkSearchName(name);
  }
  return isJunkCleanName(name);
}

/// 地址是否是可以交给详情页的有效书页地址。
bool isUsableBookUrl(String url) {
  final s = url.trim();
  if (s.isEmpty) return false;
  final lower = s.toLowerCase();
  if (lower == '#' ||
      lower == 'null' ||
      lower == 'undefined' ||
      lower.startsWith('javascript:') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('tel:')) {
    return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// 别名 / 曾用名
// ---------------------------------------------------------------------------

const String _kAliasLabel =
    r'(?:原名|曾用名|旧名|别名|又名|原书名|曾用书名|旧书名)';
final RegExp _kBracketAliasRe = RegExp(
  '[（(\\[【]\\s*$_kAliasLabel\\s*[:：]?\\s*([^）)\\]】]{1,160})[）)\\]】]',
);
final RegExp _kPlainAliasRe = RegExp(
  '(?:$_kAliasLabel)\\s*[:：]\\s*([^\\s，,。；;|/\\n]{1,100})',
);

/// 从标题/简介里的「原名：xxx」「（曾用名：xxx）」「又名 xxx」提取曾用名。
List<String> extractAliasesFromText(String raw) {
  final s = cleanSearchText(raw);
  if (s.isEmpty) return const <String>[];
  final out = <String>[];
  final seen = <String>{};
  void addCaptured(String? v) {
    if (v == null) return;
    // 同一括号里可能写「旧名A / 旧名B」；按顿号/斜杠/竖线拆开。
    // 不要按逗号拆：「封印邪神，代价是变成魔女眷属」这种书名本身就带逗号。
    for (final part in v.split(RegExp(r'[、/|]'))) {
      final alias = cleanSearchText(part).replaceAll(
        RegExp(r'^等+$|^等'),
        '',
      );
      if (alias.isEmpty) continue;
      final k = normalizeBookText(alias);
      if (k.isEmpty || !seen.add(k)) continue;
      out.add(alias);
    }
  }

  for (final m in _kBracketAliasRe.allMatches(s)) {
    addCaptured(m.group(1));
  }
  for (final m in _kPlainAliasRe.allMatches(s)) {
    addCaptured(m.group(1));
  }
  return out;
}

const Set<String> _kAliasJsonKeys = <String>{
  'alias',
  'aliases',
  'aliaslist',
  'aliaseslist',
  'aliasname',
  'aliasnames',
  'originalbookname',
  'originalname',
  'originaltitle',
  'formername',
  'formertitle',
  'oldname',
  'oldtitle',
  'othername',
  'othertitle',
  'aka',
  'akas',
  'alsoknownas',
  'cellcontentrawalias',
};

const Set<String> _kTitleJsonKeys = <String>{
  'title',
  'bookname',
  'booktitle',
  'name',
  'novelname',
  'articlename',
  'seriesname',
};

const Set<String> _kNestedBookKeys = <String>{
  'bookinfo',
  'book',
  'data',
  'item',
  'info',
  'extra',
};

String _jsonKeyNorm(String key) =>
    key.toLowerCase().replaceAll(RegExp(r'[_\-\s]'), '');

void _collectJsonAliases(
  Object? raw,
  String primaryNorm,
  List<String> out,
  Set<String> seen, {
  int depth = 0,
}) {
  if (raw == null || depth > 2) return;
  if (raw is String || raw is num) {
    final alias = cleanSearchText('$raw');
    final k = normalizeBookText(alias);
    if (alias.isNotEmpty && k != primaryNorm && seen.add(k)) out.add(alias);
    return;
  }
  if (raw is List) {
    for (final e in raw.take(12)) {
      if (e is String || e is num) {
        final alias = cleanSearchText('$e');
        final k = normalizeBookText(alias);
        if (alias.isNotEmpty && k != primaryNorm && seen.add(k)) out.add(alias);
      } else {
        _collectJsonAliases(e, primaryNorm, out, seen, depth: depth + 1);
      }
    }
    return;
  }
  if (raw is! Map) return;
  for (final entry in raw.entries) {
    final key = _jsonKeyNorm('${entry.key}');
    final value = entry.value;
    if (_kAliasJsonKeys.contains(key)) {
      _collectJsonAliases(value, primaryNorm, out, seen, depth: depth + 1);
      continue;
    }
    // 同一本书在不同接口版本里可能同时给 title 与 book_name；主名之外的
    // 另一个标题通常就是旧名/展示名，收作别名候选，不覆盖主书名。
    if (_kTitleJsonKeys.contains(key) && value is String) {
      final title = cleanSearchText(value);
      final k = normalizeBookText(title);
      if (title.isNotEmpty && k != primaryNorm && seen.add(k)) out.add(title);
      continue;
    }
    if (depth < 2 && _kNestedBookKeys.contains(key) && value is Map) {
      _collectJsonAliases(value, primaryNorm, out, seen, depth: depth + 1);
    }
  }
}

/// 从接口条目的 JSON 字段里提取曾用名/别名（字段名兼容蛇形与驼峰）。
List<String> aliasesFromJson(Object? raw, {String primary = ''}) {
  final out = <String>[];
  final seen = <String>{};
  final primaryNorm = normalizeBookText(cleanSearchText(primary));
  _collectJsonAliases(raw, primaryNorm, out, seen);
  return out;
}

// ---------------------------------------------------------------------------
// 字段名兜底（JSON 接口源）
// ---------------------------------------------------------------------------

Object? _lookupLoose(Map<dynamic, dynamic> m, String key, {int depth = 0}) {
  if (m.containsKey(key)) return m[key];
  final target = _jsonKeyNorm(key);
  for (final entry in m.entries) {
    if (_jsonKeyNorm('${entry.key}') == target) return entry.value;
  }
  if (depth < 1) {
    for (final entry in m.entries) {
      final k = _jsonKeyNorm('${entry.key}');
      if (!_kNestedBookKeys.contains(k)) continue;
      final v = entry.value;
      if (v is Map) {
        final got = _lookupLoose(v, key, depth: depth + 1);
        if (got != null) return got;
      }
    }
  }
  return null;
}

String _jsonScalarToString(Object? v) {
  if (v == null) return '';
  if (v is String) return cleanSearchText(v);
  if (v is num || v is bool) return '$v';
  if (v is List) {
    for (final e in v) {
      if (e is String || e is num) {
        final s = _jsonScalarToString(e);
        if (s.isNotEmpty) return s;
      }
    }
  }
  return '';
}

/// 按候选字段顺序从 JSON 条目里取第一个非空字符串（兼容蛇形/驼峰/大小写）。
String firstJsonString(Object? raw, List<String> keys) {
  if (raw is! Map) return '';
  for (final key in keys) {
    final s = _jsonScalarToString(_lookupLoose(raw, key));
    if (s.isNotEmpty) return s;
  }
  return '';
}

const List<String> kJsonBookNameKeys = <String>[
  'book_name',
  'bookName',
  'bookname',
  'title',
  'book_title',
  'bookTitle',
  'name',
  'novel_name',
  'novelName',
  'articlename',
  'series_name',
  'seriesName',
];

const List<String> kJsonAuthorKeys = <String>[
  'author',
  'author_name',
  'authorName',
  'author_pen_name',
  'authorPenName',
  'pen_name',
  'penName',
  'writer',
  'writer_name',
  'writerName',
  'original_author',
  'originalAuthor',
];

const List<String> kJsonBookUrlKeys = <String>[
  'book_url',
  'bookUrl',
  'book_link',
  'bookLink',
  'detail_url',
  'detailUrl',
  'url',
  'link',
  'href',
];

const List<String> kJsonCoverKeys = <String>[
  'cover',
  'cover_url',
  'coverUrl',
  'cover_img',
  'coverImg',
  'image_link',
  'imageLink',
  'image',
  'img',
  'pic',
  'pic_url',
  'picUrl',
  'thumb',
  'thumb_url',
  'thumbUrl',
];

String jsonBookName(Object? raw) => firstJsonString(raw, kJsonBookNameKeys);
String jsonAuthor(Object? raw) =>
    cleanSearchAuthor(firstJsonString(raw, kJsonAuthorKeys));
String jsonBookUrl(Object? raw) =>
    firstJsonString(raw, kJsonBookUrlKeys).trim();
String jsonCover(Object? raw) => firstJsonString(raw, kJsonCoverKeys).trim();

String jsonLastChapter(Object? raw) => firstJsonString(raw, const <String>[
  'last_chapter',
  'last_chapter_title',
  'lastChapter',
  'lastChapterTitle',
  'latest_chapter_title',
  'latestChapterTitle',
  'recent_chapter',
  'recentChapter',
]);

String jsonWordCount(Object? raw) => firstJsonString(raw, const <String>[
  'word_count',
  'wordCount',
  'word_number',
  'wordNumber',
  'words_num',
  'wordsNum',
]);

String jsonIntro(Object? raw) => firstJsonString(raw, const <String>[
  'intro',
  'introduction',
  'description',
  'abstract',
  'summary',
  'book_intro',
  'bookIntro',
]);

String jsonId(Object? raw) => firstJsonString(raw, const <String>[
  'book_id',
  'bookId',
  'bookID',
  'id',
  'bid',
  'novel_id',
  'novelId',
  'series_id',
  'seriesId',
]);

// ---------------------------------------------------------------------------
// 作者匹配 / 统一分档
// ---------------------------------------------------------------------------

/// 搜索结果作者栏是否算「命中了作者名」。
///
/// 完整作者名精确匹配，或用户输入了至少 3 个字的作者名前缀（例如
/// 「杀虫队」→「杀虫队队员」）时算命中；不拿一两个字的模糊包含去乱标。
bool authorMatchesKeyword(String author, String keyword) {
  final an = normalizeSearchKey(author);
  final qn = normalizeSearchKey(keyword);
  if (an.isEmpty || qn.isEmpty) return false;
  if (an == qn) return true;
  return qn.length >= 3 && an.startsWith(qn);
}

/// 统一搜索分档：0 书名/别名精确，1 作者精确，2 书名前缀，3 包含，4 其它。
int searchMatchRank(
  String query, {
  required String title,
  String author = '',
  Iterable<String> aliases = const <String>[],
  bool authorMatched = false,
}) {
  final qn = normalizeSearchKey(query);
  if (qn.isEmpty) return 4;
  final names = <String>{
    normalizeSearchKey(title),
    for (final a in aliases) normalizeSearchKey(a),
  }..removeWhere((s) => s.isEmpty);
  if (names.any((n) => n == qn)) return 0;
  final an = normalizeSearchKey(author);
  if (authorMatched || (an.isNotEmpty && an == qn)) return 1;
  if (names.any((n) => n.startsWith(qn))) return 2;
  if (names.any((n) => n.contains(qn))) return 3;
  if (an.isNotEmpty && an.contains(qn)) return 3;
  return 4;
}

// ---------------------------------------------------------------------------
// 统一收口：清洗 / 去空去广告去重 / 别名与作者标注
// ---------------------------------------------------------------------------

/// 把一批原始搜索结果收口成统一、可直接展示的 [Book]。
///
/// 幂等：对已经处理过的结果再走一遍不会重复追加「（原名：…）」。
List<Book> prepareSearchBooks(Iterable<Book> books, String keyword) {
  final qn = normalizeSearchKey(keyword);
  final out = <Book>[];
  final seen = <String>{};
  for (final raw in books) {
    final name = cleanSearchText(raw.name);
    final url = raw.bookUrl.trim();
    // name 已清洗：常态直接走「已清洗」判定，仅对清洗后仍会变化的名字回落二次判定。
    if (_isJunkPreparedName(name) || !isUsableBookUrl(url)) continue;
    final author = cleanSearchAuthor(raw.author);
    final aliases = <String>[
      for (final a in raw.aliases) cleanSearchText(a),
      ...extractAliasesFromText(raw.name),
      ...extractAliasesFromText(raw.intro),
    ];
    final uniqueAliases = <String>[];
    final aliasSeen = <String>{normalizeBookText(name)};
    for (final a in aliases) {
      if (a.isEmpty) continue;
      final k = normalizeBookText(a);
      if (k.isEmpty || !aliasSeen.add(k)) continue;
      uniqueAliases.add(a);
    }

    var displayName = name;
    var authorMatched = raw.authorMatched;
    if (qn.isNotEmpty) {
      String? exactAlias;
      for (final a in uniqueAliases) {
        if (normalizeSearchKey(a) == qn) {
          exactAlias = a;
          break;
        }
      }
      if (exactAlias != null &&
          normalizeSearchKey(displayName) != qn &&
          !displayName.contains(exactAlias)) {
        displayName = '$displayName（原名：$exactAlias）';
      }
      if (authorMatchesKeyword(author, keyword)) authorMatched = true;
    }

    final cleaned = raw.copyWith(
      name: displayName,
      author: author,
      aliases: uniqueAliases,
      authorMatched: authorMatched,
      lastChapter: cleanSearchText(raw.lastChapter),
      kind: cleanSearchText(raw.kind),
      status: cleanSearchText(raw.status),
    );
    // 同源结果去重：归一化主书名+作者（展示后缀「（原名：…）」不能破坏去重）；
    // 同名同作者只留先到的那条。
    final dedupeKey =
        '${normalizeBookText(name)}|${normalizeBookText(author)}';
    if (!seen.add(dedupeKey)) continue;
    out.add(cleaned);
  }
  return out;
}
