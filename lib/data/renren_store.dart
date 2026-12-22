/// 人人书库「书城 / 发现」数据仓库。
///
/// 只做三件事：拉 /v1 的公开发现接口、把 JSON 翻成 [Book]、落盘缓存。
/// 阅读链路（搜索 / 详情 / 目录 / 正文）不走这里 —— 那是 GoSiteAdapters
/// 按 `goSite == 'renren'` 分派给 RenrenApi 的活。
///
/// 【为什么单独一层】
///   · 首页四区块 / 五张榜 / 34 分类 / 标签，字段完全同构（BookItem），
///     统一成 [RenrenBlock] 后 UI 只写一种卡片；
///   · 探索页首屏不能等网络：缓存到 files/renren_store.json，冷启动先出旧数据；
///   · 业务错误全在 HTTP 200 的 body.code 里，异常翻译统一在这里做。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';
import 'models.dart';
import 'renren_api.dart';

/// 首页四区块的标题（键与 /v1/home 的 data 键一致）。
const Map<String, String> kRenrenHomeTitles = {
  'daily': '每日更新',
  'moregood': '好评新书',
  'finish': '本本完结',
  'guess': '猜你喜欢',
};

/// 五张榜的标题。
const Map<String, String> kRenrenRankTitles = {
  'day': '日榜',
  'week': '周榜',
  'month': '月榜',
  'all': '总榜',
  'vote': '推荐榜',
};

/// 标签墙：人人书库的 tag 是自由文本，这里放实测有量的常用词。
const List<String> kRenrenTags = [
  '玄幻',
  '仙侠',
  '都市',
  '历史',
  '科幻',
  '游戏',
  '悬疑',
  '军事',
  '体育',
  '言情',
  '穿越',
  '系统',
  '重生',
  '无限流',
];

/// 一个可展示的书单区块。
class RenrenBlock {
  RenrenBlock({
    required this.key,
    required this.title,
    this.hint = '',
    this.books = const [],
    this.page = 1,
    this.total = 0,
    this.hasMore = false,
    this.kind = '',
    this.arg = '',
  });

  /// 稳定标识（home:daily / rank:week / cat:1 / tag:玄幻），缓存与去重用。
  final String key;
  final String title;
  final String hint;

  List<Book> books;
  int page;
  int total;
  bool hasMore;

  /// home 区块名 / 榜单类型 / 分类 id / 标签名。
  final String kind;
  final String arg;

  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title,
    'hint': hint,
    'books': [for (final b in books) b.toJson()],
    'page': page,
    'total': total,
    'hasMore': hasMore,
    'kind': kind,
    'arg': arg,
  };

  static RenrenBlock? fromJson(Map<String, dynamic> j) {
    final key = (j['key'] ?? '').toString();
    if (key.isEmpty) return null;
    final raw = j['books'];
    return RenrenBlock(
      key: key,
      title: (j['title'] ?? '').toString(),
      hint: (j['hint'] ?? '').toString(),
      books: [
        for (final e in (raw is List ? raw : const <Object?>[]))
          if (e is Map) Book.fromJson(e.cast<String, dynamic>()),
      ],
      page: (j['page'] as num?)?.toInt() ?? 1,
      total: (j['total'] as num?)?.toInt() ?? 0,
      hasMore: j['hasMore'] == true,
      kind: (j['kind'] ?? '').toString(),
      arg: (j['arg'] ?? '').toString(),
    );
  }
}

/// 分类项（/v1/categories）。
class RenrenCategory {
  const RenrenCategory({
    required this.id,
    required this.name,
    required this.shortName,
    required this.channel,
    required this.count,
  });

  final int id;
  final String name;
  final String shortName;
  final int channel;
  final int count;

  /// channel 1 男频 / 2 女频（实测 34 条：男 20 + 女 14）。
  bool get isMale => channel != 2;

  static RenrenCategory? fromMap(Map<String, dynamic> j) {
    final id = (j['category_id'] as num?)?.toInt() ?? 0;
    final name = (j['name'] ?? '').toString().trim();
    if (id == 0 || name.isEmpty) return null;
    return RenrenCategory(
      id: id,
      name: name,
      shortName: (j['short_name'] ?? '').toString().trim(),
      channel: (j['channel'] as num?)?.toInt() ?? 1,
      count: (j['count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 单例仓库。UI 通过 [instance] 用，启动时 [init] 一次。
class RenrenStore extends ChangeNotifier {
  RenrenStore._();

  static final RenrenStore instance = RenrenStore._();

  File? _file;
  DateTime? _at;

  bool loading = false;
  String? error;
  List<RenrenBlock> blocks = const [];
  List<RenrenCategory> categories = const [];

  /// 缓存 8 小时内不重拉：首页/榜单变化没那么快，别每次进页面都打一遍。
  static const Duration _ttl = Duration(hours: 8);

  DateTime? get updatedAt => _at;

  bool get isEmpty => blocks.isEmpty;

  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/renren_store.json');
    try {
      final f = _file;
      if (f == null || !await f.exists()) return;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return;
      _at = DateTime.fromMillisecondsSinceEpoch(
        (decoded['at'] as num?)?.toInt() ?? 0,
      );
      final raw = decoded['blocks'];
      if (raw is List) {
        final parsed = <RenrenBlock>[];
        for (final e in raw) {
          if (e is! Map) continue;
          final b = RenrenBlock.fromJson(e.cast<String, dynamic>());
          if (b != null) parsed.add(b);
        }
        blocks = parsed;
      }
      final cats = decoded['categories'];
      if (cats is List) {
        final parsed = <RenrenCategory>[];
        for (final e in cats) {
          if (e is! Map) continue;
          final c = RenrenCategory.fromMap(e.cast<String, dynamic>());
          if (c != null) parsed.add(c);
        }
        categories = parsed;
      }
    } catch (_) {
      // 缓存坏了当没有：下一次 ensureFresh() 会重新拉。
    }
  }

  /// 首屏调用：缓存还新鲜就直接用，否则后台换新。
  Future<void> ensureFresh() async {
    final at = _at;
    if (blocks.isNotEmpty &&
        at != null &&
        DateTime.now().difference(at) < _ttl) {
      return;
    }
    await refresh();
  }

  /// 重新拉「发现」首页：四区块 + 周榜 + 分类，一次并发拿全。
  Future<void> refresh() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      final results = await Future.wait<Object>([
        RenrenApi.instance.home(),
        RenrenApi.instance.rank(type: 'week'),
        RenrenApi.instance.categories(),
      ]);
      final home = results[0] as Map<String, List<Map<String, dynamic>>>;
      final week = results[1] as RenrenPage;
      final cats = results[2] as List<Map<String, dynamic>>;

      final out = <RenrenBlock>[];
      for (final entry in kRenrenHomeTitles.entries) {
        final list = home[entry.key] ?? const <Map<String, dynamic>>[];
        if (list.isEmpty) continue;
        out.add(
          RenrenBlock(
            key: 'home:${entry.key}',
            title: entry.value,
            hint: '人人书库',
            books: booksOf(list),
            kind: 'home',
            arg: entry.key,
          ),
        );
      }
      if (week.list.isNotEmpty) {
        out.add(
          RenrenBlock(
            key: 'rank:week',
            title: kRenrenRankTitles['week']!,
            hint: '每周更新',
            books: booksOf(week.list),
            page: week.page,
            total: week.total,
            hasMore: week.hasMore,
            kind: 'rank',
            arg: 'week',
          ),
        );
      }
      blocks = out;
      if (cats.isNotEmpty) {
        final parsed = <RenrenCategory>[];
        for (final j in cats) {
          final c = RenrenCategory.fromMap(j);
          if (c != null) parsed.add(c);
        }
        if (parsed.isNotEmpty) categories = parsed;
      }
      _at = DateTime.now();
      await _save();
      error = null;
    } catch (e) {
      error = _msg(e);
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// 拉一张榜（day / week / month / all / vote）。
  Future<RenrenBlock?> loadRank(String type) async {
    final p = await RenrenApi.instance.rank(type: type);
    if (p.list.isEmpty) return null;
    return RenrenBlock(
      key: 'rank:$type',
      title: kRenrenRankTitles[type] ?? type,
      hint: '人人书库',
      books: booksOf(p.list),
      page: p.page,
      total: p.total,
      hasMore: p.hasMore,
      kind: 'rank',
      arg: type,
    );
  }

  /// 拉一个分类的书库（sortid = category_id）。
  Future<RenrenBlock?> loadCategory(
    RenrenCategory c, {
    String order = 'day',
    int status = 0,
  }) async {
    final p = await RenrenApi.instance.books(
      sortid: c.id,
      order: order,
      status: status,
    );
    if (p.list.isEmpty) return null;
    return RenrenBlock(
      key: 'cat:${c.id}:$order',
      title: c.name,
      hint: '共 ${c.count} 本',
      books: booksOf(p.list),
      page: p.page,
      total: p.total,
      hasMore: p.hasMore,
      kind: 'cat',
      arg: c.id.toString(),
    );
  }

  /// 拉一个标签（sort: hot / new / words / full）。
  Future<RenrenBlock?> loadTag(String tag, {String sort = 'hot'}) async {
    final p = await RenrenApi.instance.tagBooks(tag, sort: sort);
    if (p.list.isEmpty) return null;
    return RenrenBlock(
      key: 'tag:$tag:$sort',
      title: tag,
      hint: '标签',
      books: booksOf(p.list),
      page: p.page,
      total: p.total,
      hasMore: p.hasMore,
      kind: 'tag',
      arg: tag,
    );
  }

  /// 区块「加载更多」：按 kind 回到对应接口翻下一页，追加到 b.books。
  Future<void> loadMore(RenrenBlock b) async {
    final next = b.page + 1;
    final RenrenPage p;
    if (b.kind == 'home') {
      p = await RenrenApi.instance.homeMore(block: b.arg, page: next);
    } else if (b.kind == 'rank') {
      p = await RenrenApi.instance.rank(type: b.arg, page: next);
    } else if (b.kind == 'cat') {
      p = await RenrenApi.instance.books(
        sortid: int.tryParse(b.arg) ?? 1,
        page: next,
      );
    } else if (b.kind == 'tag') {
      p = await RenrenApi.instance.tagBooks(b.arg, page: next);
    } else {
      return;
    }
    b.books = [...b.books, ...booksOf(p.list)];
    b.page = p.page;
    b.total = p.total;
    b.hasMore = p.hasMore;
    notifyListeners();
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode({
          'at': (_at ?? DateTime.now()).millisecondsSinceEpoch,
          'blocks': [for (final b in blocks) b.toJson()],
          'categories': [
            for (final c in categories)
              {
                'category_id': c.id,
                'name': c.name,
                'short_name': c.shortName,
                'channel': c.channel,
                'count': c.count,
              },
          ],
        }),
      );
    } catch (_) {
      // 缓存写失败不影响使用。
    }
  }

  /// BookItem → Book。字段与 go_site_adapters 里的 _renrenSearch 保持一致。
  /// 把人人书库的书籍 JSON 映射成通用 [Book]（作者页 / 书评页也要用）。
  static Book bookOf(Map<String, dynamic> j) {
    final src = RenrenApi.instance.bookSource();
    final id = (j['book_id'] as num?)?.toInt() ?? 0;
    final readers = (j['readers'] as num?)?.toInt() ?? 0;
    final tags = j['tags'];
    final tagText = tags is List
        ? tags
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .join(',')
        : '';
    return Book(
      name: (j['title'] ?? '').toString().trim(),
      author: (j['author'] ?? '').toString().trim(),
      coverUrl: (j['cover'] ?? '').toString().trim(),
      intro: _intro(j['intro']),
      lastChapter: (j['last_chapter'] ?? '').toString().trim(),
      bookUrl: RenrenApi.bookUrl(id),
      sourceUrl: src.url,
      sourceName: src.name,
      mediaType: src.type,
      wordCount: (j['word_count_text'] ?? '').toString().trim(),
      status: j['is_finished'] == true ? '完结' : '连载中',
      heat: readers > 0 ? '$readers 人在读' : '',
      tags: tagText,
    );
  }

  static List<Book> booksOf(List<Map<String, dynamic>> list) => [
    for (final j in list)
      if (((j['book_id'] as num?)?.toInt() ?? 0) > 0) bookOf(j),
  ];

  /// 简介：源站用 \r\n 分段、段首四个空格；压成纯文本换行。
  static String _intro(Object? raw) {
    final text = (raw ?? '').toString();
    if (text.trim().isEmpty) return '';
    return text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((l) => l.replaceAll('\u3000', ' ').trim())
        .where((l) => l.isNotEmpty)
        .join('\n');
  }

  static String _msg(Object e) =>
      e is RenrenException ? '人人书库：${e.message}' : '人人书库：$e';
}