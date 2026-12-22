/// 漫蛙漫画（manwamh5.com）内置图源。
///
/// 站点结构特殊，不能只靠 JSON 规则：
///   · 搜索是带会话 Cookie 的 POST /search（form: q=...），连续搜会 429；
///   · 详情页章节同时有「最新 24 话」和「全部目录」两份，需要去重后按章节 id 升序；
///   · 章节页图片地址藏在 AES-128-CBC 加密的 var params 里，见 manwa_params.dart。
library;

import 'dart:async';
import 'dart:convert';

import '../../data/net.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'manwa_params.dart';
import 'rule_comic_source.dart';

final RegExp _kManwaChapterIdRe = RegExp(r'/([0-9]+)(?:[/?#].*)?$');

/// 漫蛙详情页会重复列出「最新话」和「全部目录」，解析阶段已按 cid 去重；
/// 这里再按章节 URL 末尾数字（章节自增 id）升序稳定排序，并重排 index。
List<MangaChapter> sortManwaChapters(List<MangaChapter> input) {
  int idOf(MangaChapter ch) {
    final link = decodeLink(ch.id);
    final m = _kManwaChapterIdRe.firstMatch(link);
    return m == null ? -1 : (int.tryParse(m.group(1)!) ?? -1);
  }

  final keyed = <(int, int, MangaChapter)>[
    for (var i = 0; i < input.length; i++) (idOf(input[i]), i, input[i]),
  ];
  keyed.sort((a, b) {
    final ca = a.$1, cb = b.$1;
    if (ca >= 0 && cb >= 0 && ca != cb) return ca.compareTo(cb);
    if (ca >= 0 && cb < 0) return -1;
    if (ca < 0 && cb >= 0) return 1;
    return a.$2.compareTo(b.$2);
  });
  return <MangaChapter>[
    for (var i = 0; i < keyed.length; i++)
      MangaChapter(
        id: keyed[i].$3.id,
        name: keyed[i].$3.name,
        url: keyed[i].$3.url,
        index: i,
      ),
  ];
}


class ManwaComicSource extends RuleComicSource {
  ManwaComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'manwamh',
          'name': '漫蛙漫画',
          'baseUrl': 'https://www.manwamh5.com',
          'searchUrl': 'https://www.manwamh5.com/search',
          // 搜索、取图由本类覆写；下面字段只负责详情/目录走通用解析。
          'searchItem': '.comics-card',
          'detailCover': '.de-info__box img@src',
          'detailAuthor': '.comics-detail__author',
          'detailIntro': '.comics-detail__desc',
          'detailStatus': '.tag-list',
          'chapterItem': '.comics-chapters__item',
          'pageImage': 'img@src',
        }),
      );

  static const String _base = 'https://www.manwamh5.com';
  static const Duration _minSearchGap = Duration(milliseconds: 2300);
  static DateTime? _lastSearchAt;

  static Map<String, String> _browserHeaders(String referer) => {
    'User-Agent': kMangaUserAgent,
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
    'Referer': referer,
  };

  Future<void> _waitSearchSlot() async {
    final last = _lastSearchAt;
    if (last != null) {
      final elapsed = DateTime.now().difference(last);
      if (elapsed < _minSearchGap) {
        await Future<void>.delayed(_minSearchGap - elapsed);
      }
    }
    _lastSearchAt = DateTime.now();
  }

  Future<void> _openSearchSession() async {
    final r = await Net.get(
      '$_base/',
      headers: _browserHeaders('$_base/'),
      timeout: const Duration(seconds: 18),
    );
    if (r.status >= 400) {
      throw MangaException(
        MangaErrorKind.http,
        '漫蛙主页返回 ${r.status}，可能触发了访问限制',
        _base,
      );
    }
  }

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const <MangaBrief>[];
    var lastErr = '';
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await _openSearchSession();
        await _waitSearchSlot();
        // 2026-12-16 实测：POST /search 会被 openresty 对 Dart 客户端回 403，
        // 而 GET /search?q=...（带 XHR 头）稳定返回同一份 JSON 结果，直接走 GET。
        final r = await Net.get(
          '$_base/search?q=${Uri.encodeQueryComponent(kw)}',
          cookies: true,
          timeout: const Duration(seconds: 18),
          headers: const {
            'User-Agent': kMangaUserAgent,
            'Referer': '$_base/',
            'X-Requested-With': 'XMLHttpRequest',
            'Accept': '*/*',
            'Accept-Language': 'zh-CN,zh;q=0.9',
          },
        );
        if (r.status == 429) {
          lastErr =
              '429 ${r.body.length > 160 ? r.body.substring(0, 160) : r.body}';
          var waitMs = 2300;
          try {
            final j = asMap(jsonDecode(r.body));
            final retry = double.tryParse(asStr(j['retry_after'])) ?? 2.0;
            waitMs = (retry * 1000).round() + 300;
          } catch (_) {}
          await Future<void>.delayed(Duration(milliseconds: waitMs));
          continue;
        }
        if (r.status >= 400) {
          throw MangaException(
            MangaErrorKind.http,
            '漫蛙搜索返回 ${r.status}，可能触发了访问限制',
            _base,
          );
        }
        late final Object? decoded;
        try {
          decoded = jsonDecode(r.body);
        } catch (e) {
          final snippet = r.body.length > 160
              ? r.body.substring(0, 160)
              : r.body;
          throw MangaException(
            MangaErrorKind.parse,
            '漫蛙搜索返回的不是 JSON',
            '$e | $snippet',
          );
        }
        final j = asMap(decoded);
        final rows = j['rows'];
        if (rows is! List) {
          final err = asStr(j['error']);
          if (err.isNotEmpty) {
            lastErr = err;
            await Future<void>.delayed(const Duration(milliseconds: 1200));
            continue;
          }
          return const <MangaBrief>[];
        }
        final out = <MangaBrief>[];
        final seen = <String>{};
        for (final e in rows) {
          if (e is! Map) continue;
          final m = asMap(e);
          final title = asStr(m['name']).trim();
          var link = asStr(m['url']).trim();
          if (title.isEmpty && link.isEmpty) continue;
          link = absoluteUrl(_base, link);
          final id = encodeLink(link.isNotEmpty ? link : title);
          if (!seen.add(id)) continue;
          final cover = absoluteUrl(_base, asStr(m['image']).trim());
          final latestMap = m['latestchapter'] is Map
              ? asMap(m['latestchapter'])
              : const <String, dynamic>{};
          final latest = asStr(latestMap['title']).trim();
          out.add(
            MangaBrief(
              id: id,
              title: title.isEmpty ? '未命名' : title,
              cover: cover,
              latest: latest,
              sourceId: this.id,
              url: link,
            ),
          );
        }
        return out;
      } on MangaException catch (e) {
        lastErr = e.message;
        if (attempt == 2) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 600));
      } catch (e) {
        lastErr = '$e';
        if (attempt == 2) {
          throw MangaException(MangaErrorKind.network, '漫蛙搜索失败', lastErr);
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
    throw MangaException(
      MangaErrorKind.network,
      '漫蛙搜索失败（多次限流或网络异常）',
      lastErr,
    );
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final link = brief.url.isNotEmpty ? brief.url : decodeLink(brief.id);
    final r = await fetchHtml(link, referer: baseUrl);
    if (r.body.contains('empty_chapters_tips')) {
      throw const MangaException(
        MangaErrorKind.notFound,
        '该漫画已下架，请换一部',
      );
    }
    final d = parseDetailHtml(r.body, rule, brief);
    final chapters = sortManwaChapters(d.chapters);
    return MangaDetail(
      brief: d.brief,
      author: d.author,
      intro: d.intro,
      categories: d.categories,
      status: d.status,
      lastChapter: chapters.isEmpty ? d.lastChapter : chapters.last.name,
      chapters: chapters,
    );
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter ch,
  ) async {
    final link = decodeLink(ch.id);
    if (!link.startsWith('http')) {
      throw MangaException(
        MangaErrorKind.parse,
        '漫蛙章节地址无法识别',
        ch.id,
      );
    }
    final r = await fetchHtml(
      link,
      referer: detail.url.isNotEmpty ? detail.url : _base,
    );
    final data = decryptManwaChapterHtml(r.body, baseUrl: _base);
    if (data.images.isEmpty) {
      throw const MangaException(
        MangaErrorKind.notFound,
        '这一话没有解析出图片',
      );
    }
    return [
      for (final u in data.images) MangaPage(url: u, width: 0, height: 0),
    ];
  }

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) {
    return const <String, String>{
      'User-Agent': kMangaUserAgent,
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      // 图床 six.mhpic.net 有防盗链：不带漫蛙站内 Referer 会返回 403 HTML 页。
      'Referer': '$_base/',
    };
  }
}
