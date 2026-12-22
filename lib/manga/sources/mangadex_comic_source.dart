/// MangaDex 图源（官方公开 REST API）。
///
/// 【为什么可靠】搜索 / 详情 / 章节 / 图片全是官方 JSON 接口，
/// 没有 HTML 抓取、没有 JS 质询，站点改版不影响解析；中译本约 700+ 部，
/// 图片由官方 `at-home` 节点分发，实测可直接取回 JPEG。
///
/// 【重要反爬细节（实测 2026-11-10）】`api.mangadex.org` 前置了一层
/// Anubis 质询，**浏览器型 User-Agent 会拿到 2KB 的 challenge HTML**，
/// 而普通客户端 UA 直接返回 JSON。因此本源全程使用 `moyue/<ver>`，
/// 不能复用 [kMangaUserAgent]。图片 CDN 同样使用这个 UA。
///
/// 仅供本地个人学习研究。
library;

import 'dart:convert';

import '../../data/net.dart';
import '../manga_models.dart';
import '../manga_source.dart';

class MangadexRules {
  MangadexRules._();

  static const api = 'https://api.mangadex.org';
  static const site = 'https://mangadex.org';
  static const covers = 'https://uploads.mangadex.org/covers';

  /// 刻意不用浏览器 UA：见文件头说明
  static const userAgent = 'moyue/1.6';

  static String search(String keyword) {
    final q = Uri.encodeQueryComponent(keyword.trim());
    final base =
        '$api/manga?limit=24&includes[]=cover_art'
        '&contentRating[]=safe&contentRating[]=suggestive';
    // 关键词搜索时**不要**加 availableTranslatedLanguage[]=zh：
    // 实测会把绝大多数原名标题直接过滤成 0 条（Solo Leveling 即如此）。
    // 只有空关键词「浏览」才按中译最新章节排序。
    if (q.isEmpty) {
      return '$base&availableTranslatedLanguage[]=zh'
          '&order[latestUploadedChapter]=desc';
    }
    return '$base&title=$q';
  }

  static String manga(String id) => '$api/manga/$id?includes[]=cover_art';

  static String feed(String id, int offset, {bool zhOnly = true}) =>
      '$api/manga/$id/feed?limit=500&offset=$offset'
      '${zhOnly ? '&translatedLanguage[]=zh&translatedLanguage[]=zh-hk' : ''}'
      '&order[chapter]=asc';

  static String atHome(String chapterId) => '$api/at-home/server/$chapterId';

  static String cover(String mangaId, String fileName) =>
      '$covers/$mangaId/$fileName.512.jpg';
}

class MangadexComicSource extends MangaSource {
  @override
  String get id => 'mangadex';

  @override
  String get name => 'MangaDex · 中译';

  @override
  String get baseUrl => MangadexRules.site;

  /// 图片 CDN 不接受浏览器 UA；也不要伪造 Referer（部分节点会拒绝）。
  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': MangadexRules.userAgent,
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Map<String, String> headers(String pageUrl) => {
    'User-Agent': MangadexRules.userAgent,
    'Accept': 'application/json',
  };

  Future<Map<String, dynamic>> _json(String url) async {
    final r = await Net.get(
      url,
      headers: headers(url),
      timeout: const Duration(seconds: 25),
    );
    if (r.status >= 400) {
      throw MangaException(
        MangaErrorKind.http,
        'MangaDex 返回 HTTP ${r.status}',
        url,
      );
    }
    if (!r.body.trimLeft().startsWith('{')) {
      throw const MangaException(
        MangaErrorKind.parse,
        'MangaDex 返回了质询页而不是数据，请稍后重试或换一个图源',
      );
    }
    final j = jsonDecode(r.body);
    if (j is! Map) {
      throw const MangaException(MangaErrorKind.parse, 'MangaDex 数据格式异常');
    }
    if (j['result'] != 'ok' && j['result'] != null) {
      throw MangaException(MangaErrorKind.parse, 'MangaDex 返回 ${j['result']}');
    }
    return asMap(j);
  }

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final j = await _json(MangadexRules.search(keyword));
    final list = j['data'];
    if (list is! List) return const [];
    return [for (final e in list) _brief(asMap(e))]
        .where((b) => b.id.isNotEmpty)
        .toList();
  }

  MangaBrief _brief(Map<String, dynamic> d) {
    final id = asStr(d['id']);
    final attr = asMap(d['attributes']);
    final rel = d['relationships'];
    var cover = '';
    if (rel is List) {
      for (final r in rel) {
        final m = asMap(r);
        if (m['type'] == 'cover_art') {
          cover = MangadexRules.cover(
            id,
            asStr(asMap(m['attributes'])['fileName']),
          );
          break;
        }
      }
    }
    return MangaBrief(
      id: id,
      title: pickTitle(attr),
      cover: cover,
      sourceId: this.id,
      url: '${MangadexRules.site}/title/$id',
      latest: asStr(attr['status']),
    );
  }

  static String tagName(Object? e) =>
      asStr(asMap(asMap(asMap(e)['attributes'])['name'])['en']);

  /// 优先中文标题，其次任意语言原名。
  static String pickTitle(Map<String, dynamic> attr) {
    final titles = asMap(attr['title']);
    for (final k in ['zh', 'zh-hk', 'zh-ro', 'ja-ro', 'en']) {
      final v = asStr(titles[k]);
      if (v.isNotEmpty) return v;
    }
    for (final v in titles.values) {
      if (asStr(v).isNotEmpty) return asStr(v);
    }
    final alt = attr['altTitles'];
    if (alt is List) {
      for (final a in alt) {
        final m = asMap(a);
        for (final k in ['zh', 'zh-hk']) {
          if (asStr(m[k]).isNotEmpty) return asStr(m[k]);
        }
      }
    }
    return '未命名';
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final j = await _json(MangadexRules.manga(brief.id));
    final attr = asMap(asMap(j['data'])['attributes']);
    final desc = asMap(attr['description']);
    final intro = asStr(desc['zh']).isNotEmpty
        ? asStr(desc['zh'])
        : (asStr(desc['en']).isNotEmpty
              ? asStr(desc['en'])
              : (desc.values.isEmpty ? '' : asStr(desc.values.first)));

    Future<List<(String cid, String label)>> collect(bool zhOnly) async {
      final raw = <(String, String)>[];
      final seen = <String>{};
      for (var offset = 0; offset < 1500; offset += 500) {
        final feed = await _json(
          MangadexRules.feed(brief.id, offset, zhOnly: zhOnly),
        );
        final data = feed['data'];
        if (data is! List || data.isEmpty) break;
        for (final e in data) {
          final d = asMap(e);
          final cid = asStr(d['id']);
          if (cid.isEmpty || !seen.add(cid)) continue;
          final a = asMap(d['attributes']);
          final num = asStr(a['chapter']);
          final title = asStr(a['title']);
          raw.add((cid, title.isEmpty ? '第 $num 话' : '第 $num 话 · $title'));
        }
        final total = asInt(feed['total']);
        if (offset + 500 >= total || data.length < 500) break;
      }
      return raw;
    }

    var raw = await collect(true);
    // 没有中译章节时退回全语言，别让「搜到了却一本都打不开」。
    if (raw.isEmpty) raw = await collect(false);
    final chapters = [
      for (var i = 0; i < raw.length; i++)
        MangaChapter(
          id: raw[i].$1,
          name: raw[i].$2,
          url: 'manga:mangadex:${brief.id}:${raw[i].$1}',
          index: i,
        ),
    ];
    return MangaDetail(
      brief: brief,
      intro: MangaSource.plain(intro),
      categories: (attr['tags'] is List)
          ? (attr['tags'] as List)
                .map(tagName)
                .where((e) => e.isNotEmpty)
                .take(6)
                .join('、')
          : '',
      status: asStr(attr['status']),
      chapters: chapters,
      lastChapter: chapters.isEmpty ? '' : chapters.last.name,
    );
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final j = await _json(MangadexRules.atHome(chapter.id));
    final base = asStr(j['baseUrl']);
    final ch = asMap(j['chapter']);
    final hash = asStr(ch['hash']);
    final data = ch['data'];
    if (base.isEmpty || hash.isEmpty || data is! List) {
      throw const MangaException(
        MangaErrorKind.parse,
        'MangaDex 没有返回可读章节（可能是尚未发布或已下架）',
      );
    }
    return [
      for (final f in data) MangaPage(url: '$base/data/$hash/${asStr(f)}'),
    ];
  }
}
