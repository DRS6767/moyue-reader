/// 快看漫画图源（官方搜索接口 + Nuxt SSR 首屏数据）。
///
/// 【实测链路 2026-11-10】
///   1. 搜索：`/v1/search/topic?q=..&f=3` 或 m 站
///      `/search/mini/topic/title_and_author` → JSON，国内网络 200。
///   2. 目录：`/web/topic/{id}/` 的 `window.__NUXT__` 里
///      `comics:[{id:i,title:gy,...}]`；真实值藏在 IIFE 结尾实参，
///      由 [NuxtPayload] 做变量映射（实测还原出 1325 话及其标题）。
///   3. 图片：`/web/comic/{话id}` 的 `comic_images:[{url,url1280}]`，
///      带签名；用 `Referer: https://www.kuaikanmanhua.com/` 可取回 JPEG。
///
/// 该站 `/v2/pweb/*` 接口在本机一律 403 / 3504，因此不走那条私有 API。
/// 仅供本地个人学习研究。
library;

import 'dart:convert';

import '../../data/net.dart';
import '../kuaikan_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'nuxt_payload.dart';

class KuaikanRules {
  KuaikanRules._();

  static const base = 'https://www.kuaikanmanhua.com';
  static const mobile = 'https://m.kuaikanmanhua.com';
  static const imageHost = 'v3mh.com';

  static String miniSearch(String keyword) =>
      '$mobile/search/mini/topic/title_and_author?page=1&size=24'
      '&q=${Uri.encodeQueryComponent(keyword.trim())}';

  static String webSearch(String keyword) =>
      '$base/v1/search/topic?q=${Uri.encodeQueryComponent(keyword.trim())}&f=3';

  static String topic(String id) => '$base/web/topic/$id/';

  static String comic(String id) => '$base/web/comic/$id';
}

class KuaikanComicSource extends MangaSource {
  static final RegExp _kMetaDescRe = RegExp(
    r'''<meta\s+name="description"\s+content="([^"]*)"''',
    caseSensitive: false,
  );
  static final RegExp _kFallbackImgRe = RegExp(
    r'''https://[a-z0-9.-]*v3mh\.com/image/c[^"'\s]+''',
  );

  @override
  String get id => 'kuaikan';

  @override
  String get name => '快看漫画';

  @override
  String get baseUrl => KuaikanRules.base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': '${KuaikanRules.base}/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  Future<Map<String, dynamic>> _json(String url) async {
    final r = await Net.get(
      url,
      headers: headers(url),
      referer: KuaikanRules.base,
      timeout: const Duration(seconds: 20),
    );
    if (r.status >= 400) {
      throw MangaException(MangaErrorKind.http, '快看返回 HTTP ${r.status}', url);
    }
    final j = jsonDecode(r.body);
    if (j is! Map) {
      throw const MangaException(MangaErrorKind.parse, '快看返回的不是 JSON');
    }
    return asMap(j);
  }

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    List<Object?> hits = const [];
    try {
      final j = await _json(KuaikanRules.miniSearch(kw));
      final h = j['hits'];
      if (h is List) hits = h;
    } catch (_) {}
    if (hits.isEmpty) {
      final j = await _json(KuaikanRules.webSearch(kw));
      final d = asMap(j['data']);
      final h = d['hit'];
      if (h is List) hits = h;
    }
    final out = <MangaBrief>[];
    for (final e in hits) {
      final m = asMap(e);
      final id = asStr(m['id']).isNotEmpty
          ? asStr(m['id'])
          : asStr(m['topic_id']);
      if (id.isEmpty) continue;
      final cover = asStr(m['vertical_image_url']).isNotEmpty
          ? asStr(m['vertical_image_url'])
          : asStr(m['cover_image_url']);
      final cats = m['category'];
      out.add(
        MangaBrief(
          id: id,
          title: asStr(m['title']),
          cover: cover,
          sourceId: this.id,
          url: KuaikanRules.topic(id),
          latest: asStr(m['latest_comic_title']).isNotEmpty
              ? asStr(m['latest_comic_title'])
              : (cats is List ? cats.take(3).map(asStr).join('、') : ''),
        ),
      );
    }
    return out;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final r = await fetchHtml(
      KuaikanRules.topic(brief.id),
      timeout: const Duration(seconds: 30),
    );
    return parseDetailHtml(brief, r.body);
  }

  /// 目录页 HTML 装配（供 `detail()` 与离线测试共用）。
  /// 原生优先：1325 话的 Nuxt 载荷整段变量映射 + 对象数组正则很吃主 isolate。
  static MangaDetail parseDetailHtml(MangaBrief brief, String html) {
    final nativeEntries = KuaikanNative.entries(html);
    final entries = nativeEntries != null
        ? [for (final e in nativeEntries) NuxtEntry(e.id, e.title)]
        : (NuxtPayload.parse(html)?.entries('comics') ?? const <NuxtEntry>[]);
    if (entries.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '快看漫画目录结构已变化，暂时读不到章节（可在别的时间重试）',
      );
    }
    final chapters = <MangaChapter>[
      for (var i = 0; i < entries.length; i++)
        MangaChapter(
          id: entries[i].id,
          name: entries[i].title.isEmpty ? '第 ${i + 1} 话' : entries[i].title,
          url: 'manga:kuaikan:${brief.id}:${entries[i].id}',
          index: i,
        ),
    ];
    final desc = _kMetaDescRe.firstMatch(html)?.group(1);
    return MangaDetail(
      brief: brief,
      intro: MangaSource.plain(desc ?? ''),
      chapters: chapters,
      lastChapter: chapters.last.name,
      status: '连载',
    );
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final r = await fetchHtml(
      KuaikanRules.comic(chapter.id),
      timeout: const Duration(seconds: 30),
    );
    return parsePagesHtml(r.body);
  }

  /// 章节页 HTML 解析（供 `pages()` 与离线测试共用）。
  /// 原生优先：解析 IIFE 变量映射 + 扫描 comic_images 数组 + pageKey 去重/覆盖/兜底。
  static List<MangaPage> parsePagesHtml(String html) {
    final native = KuaikanNative.pages(html);
    if (native != null) {
      if (native.isEmpty) {
        throw const MangaException(
          MangaErrorKind.parse,
          '这一话没有取到图片（可能是付费/会员章节，或图源结构变化）',
        );
      }
      return [for (final u in native) MangaPage(url: u)];
    }
    final payload = NuxtPayload.parse(html);
    final low = payload?.urlValues('comic_images', attr: 'url') ?? const [];
    final high =
        payload?.urlValues('comic_images', attr: 'url1280') ?? const [];
    final byPage = <String, String>{};
    for (final u in low) {
      byPage[pageKey(u)] = u;
    }
    for (final u in high) {
      byPage[pageKey(u)] = u; // 有高清就覆盖
    }
    if (byPage.isEmpty) {
      // 兜底：页面里直接写出的 <img src="https://...v3mh.com/image/c...">
      for (final m in _kFallbackImgRe.allMatches(html)) {
        final u = m.group(0)!.replaceAll('&amp;', '&');
        byPage[pageKey(u)] = u;
      }
    }
    if (byPage.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '这一话没有取到图片（可能是付费/会员章节，或图源结构变化）',
      );
    }
    return [for (final u in byPage.values) MangaPage(url: u)];
  }

  /// 同一张图的 w640 / w1280 是同一页，用去掉尺寸与签名的路径做 key。
  static String pageKey(String url) {
    final q = url.indexOf('?');
    final path = q < 0 ? url : url.substring(0, q);
    return path.replaceAll('.w1280.jpg', '.jpg').replaceAll('.w640.jpg', '.jpg');
  }
}
