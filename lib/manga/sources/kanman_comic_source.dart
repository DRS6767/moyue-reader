/// 看漫网（kanman.com）内置图源。
///
/// 搜索与章节图都是 JSON API，详情/目录是静态 HTML：
///   · 搜索 GET /api/getsortlist/?search_key=…（参数名必须是 search_key）；
///   · 详情 GET `/<comic_id>/`，章节链接形如 `/<comic_id>/<chapter_newid>.html`；
///   · 章节图 GET /api/getchapterinfov2?comic_id=…&chapter_newid=…，
///     返回 data.current_chapter.chapter_img_list 绝对地址数组。
library;

import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

import '../../data/go_html_native.dart';
import '../../data/net.dart';
import '../manga_models.dart';
import '../manga_source.dart';

String _httpsUrl(String raw) {
  final u = raw.trim();
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('http://')) return 'https://${u.substring(7)}';
  return u;
}

final RegExp _kKanmanWsRe = RegExp(r'\s+');
final RegExp _kKanmanDigitsRe = RegExp(r'^\d+$');
final RegExp _kKanmanIdUrlRe = RegExp(r'/(\d+)/?(?:[?#].*)?$');
final RegExp _kKanmanChapterUrlRe = RegExp(r'/(\d+)/(\d+)\.html');

String _cleanText(String? s) => (s ?? '').replaceAll(_kKanmanWsRe, ' ').trim();

/// 解析搜索接口 JSON（纯函数，便于离线测试）。
List<MangaBrief> parseKanmanSearchJson(String body) {
  final root = jsonDecode(body);
  if (root is! Map || root['status'] != 0) return const [];
  final data = root['data'];
  if (data is! List) return const [];
  final out = <MangaBrief>[];
  final seen = <String>{};
  for (final item in data) {
    if (item is! Map) continue;
    final idNum = int.tryParse('${item['comic_id'] ?? ''}'.trim());
    if (idNum == null || idNum <= 0) continue;
    final id = '$idNum';
    final title = _cleanText('${item['comic_name'] ?? ''}');
    if (title.isEmpty || !seen.add(id)) continue;
    out.add(
      MangaBrief(
        id: id,
        title: title,
        cover: _httpsUrl('${item['cover_img'] ?? ''}'),
        latest: _cleanText('${item['last_chapter_name'] ?? ''}'),
        sourceId: 'kanman',
        url: 'https://www.kanman.com/$id/',
      ),
    );
  }
  return out;
}

/// 解析详情页 HTML（纯函数，便于离线测试）。
MangaDetail parseKanmanDetailHtml(String body, MangaBrief brief) {
  final id = brief.id;
  final linkRe = RegExp('^/$id/' r'(\d+)\.html$');
  final chapters = <MangaChapter>[];
  final seen = <String>{};
  late String title;
  late String cover;
  late String author;
  late String status;
  late String intro;
  late String categories;
  final native = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.meta('og:novel:author'),
    GoQuery.meta('og:novel:status'),
    GoQuery.meta('og:novel:category'),
    GoQuery.firstText('h1'),
    GoQuery.firstAttr('.frontcover-container img.frontcover', 'data-src'),
    GoQuery.firstAttr('.frontcover-container img.frontcover', 'src'),
    GoQuery.firstText('.introduce .desc-box .content|.acgn-model-detail-introduce'),
    GoQuery.allAttr('a[href]', 'href'),
    GoQuery.allText('a[href]'),
  ]);
  if (native != null &&
      native.length == 10 &&
      native[8].length == native[9].length) {
    String q(int i) => i < native.length && native[i].isNotEmpty
        ? native[i].first
        : '';
    String cleanNative(String s) =>
        s.replaceAll(_kKanmanWsRe, ' ').trim();
    final pageTitle = cleanNative(q(0));
    title = pageTitle.isNotEmpty
        ? pageTitle
        : (brief.title.isNotEmpty ? brief.title : cleanNative(q(4)));
    var coverRaw = q(5).trim();
    if (coverRaw.isEmpty) coverRaw = q(6).trim();
    final resolvedCover = _httpsUrl(coverRaw);
    cover = resolvedCover.isNotEmpty ? resolvedCover : brief.cover;
    author = cleanNative(q(1));
    status = cleanNative(q(2));
    categories = cleanNative(q(3));
    intro = cleanNative(q(7));
    final hrefs = native[8];
    final texts = native[9];
    for (var i = 0; i < hrefs.length; i++) {
      final href = hrefs[i].trim();
      if (!linkRe.hasMatch(href) || !seen.add(href)) continue;
      final name = cleanNative(texts[i]);
      if (name.isEmpty) continue;
      final abs = 'https://www.kanman.com$href';
      chapters.add(
        MangaChapter(
          id: abs,
          name: name,
          url: abs,
          index: chapters.length,
        ),
      );
    }
  } else {
    final doc = html_parser.parse(body);
    String meta(String property) =>
        _cleanText(doc.querySelector('meta[property="$property"]')?.attributes['content']);
    final pageTitle = meta('og:novel:book_name');
    title = pageTitle.isNotEmpty
        ? pageTitle
        : (brief.title.isNotEmpty ? brief.title : _cleanText(doc.querySelector('h1')?.text));
    final img = doc.querySelector('.frontcover-container img.frontcover');
    var coverRaw = img?.attributes['data-src']?.trim() ?? '';
    if (coverRaw.isEmpty) coverRaw = img?.attributes['src']?.trim() ?? '';
    final resolvedCover = _httpsUrl(coverRaw);
    cover = resolvedCover.isNotEmpty ? resolvedCover : brief.cover;
    author = meta('og:novel:author');
    status = meta('og:novel:status');
    categories = meta('og:novel:category');
    intro = _cleanText(
      doc.querySelector('.introduce .desc-box .content')?.text ??
          doc.querySelector('.acgn-model-detail-introduce')?.text,
    );
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = (a.attributes['href'] ?? '').trim();
      if (!linkRe.hasMatch(href) || !seen.add(href)) continue;
      final name = _cleanText(a.text);
      if (name.isEmpty) continue;
      final abs = 'https://www.kanman.com$href';
      chapters.add(
        MangaChapter(
          id: abs,
          name: name,
          url: abs,
          index: chapters.length,
        ),
      );
    }
  }
  final latest = chapters.isNotEmpty ? chapters.last.name : brief.latest;
  final b = MangaBrief(
    id: brief.id,
    title: title,
    cover: cover,
    sourceId: 'kanman',
    url: brief.url.isNotEmpty ? brief.url : 'https://www.kanman.com/$id/',
    latest: latest,
  );
  return MangaDetail(
    brief: b,
    author: author,
    intro: intro,
    categories: categories,
    status: status,
    lastChapter: latest,
    chapters: chapters,
  );
}

/// 解析章节图接口 JSON（纯函数，便于离线测试）。
List<MangaPage> parseKanmanChapterJson(String body) {
  final root = jsonDecode(body);
  if (root is! Map || root['status'] != 0) return const [];
  final data = root['data'];
  if (data is! Map) return const [];
  final cur = data['current_chapter'];
  if (cur is! Map) return const [];
  final list = cur['chapter_img_list'];
  if (list is! List) return const [];
  final out = <MangaPage>[];
  for (final item in list) {
    if (item is! String) continue;
    final u = item.trim();
    if (u.startsWith('http')) out.add(MangaPage(url: u));
  }
  return out;
}

class KanmanComicSource extends MangaSource {
  static const String _base = 'https://www.kanman.com';

  @override
  String get id => 'kanman';

  @override
  String get name => '看漫网';

  @override
  String get baseUrl => _base;

  Map<String, String> _apiHeaders(String referer) => {
    'User-Agent': kMangaUserAgent,
    'Accept': 'application/json, text/javascript, */*; q=0.01',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
    'Referer': referer,
    'X-Requested-With': 'XMLHttpRequest',
  };

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) => {
    'User-Agent': kMangaUserAgent,
    'Referer': _base,
    'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
  };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final url = Uri.https('www.kanman.com', '/api/getsortlist/', {
      'search_key': kw,
      'pageno': '1',
      'pagesize': '20',
    }).toString();
    try {
      final r = await Net.get(
        url,
        headers: _apiHeaders('$_base/'),
        referer: '$_base/',
        timeout: const Duration(seconds: 15),
      );
      if (r.status >= 400) {
        throw MangaException(
          MangaErrorKind.http,
          '看漫返回 ${r.status}，可能触发了访问限制',
          r.finalUrl,
        );
      }
      if (r.body.isEmpty) return const [];
      return parseKanmanSearchJson(r.body);
    } on MangaException {
      rethrow;
    } on FormatException catch (e) {
      throw MangaException(MangaErrorKind.parse, '看漫搜索数据解析失败', '$e');
    } catch (e) {
      final s = '$e';
      if (s.contains('TimeoutException') || s.contains('超时')) {
        throw const MangaException(MangaErrorKind.timeout, '连接看漫超时，检查网络或换一个图源');
      }
      throw MangaException(MangaErrorKind.network, '看漫搜索失败', s);
    }
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    var id = brief.id.trim();
    if (!_kKanmanDigitsRe.hasMatch(id)) {
      final m = _kKanmanIdUrlRe.firstMatch(brief.url);
      if (m != null) id = m.group(1)!;
    }
    if (!_kKanmanDigitsRe.hasMatch(id)) {
      throw const MangaException(MangaErrorKind.parse, '看漫条目 id 无法识别');
    }
    final url = '$_base/$id/';
    final r = await fetchHtml(url, referer: '$_base/');
    final b = MangaBrief(
      id: id,
      title: brief.title,
      cover: brief.cover,
      sourceId: 'kanman',
      url: url,
      latest: brief.latest,
    );
    return parseKanmanDetailHtml(r.body, b);
  }

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter) async {
    final link = chapter.id.trim().startsWith('http') ? chapter.id.trim() : chapter.url.trim();
    final m = _kKanmanChapterUrlRe.firstMatch(link);
    if (m == null) {
      throw MangaException(MangaErrorKind.parse, '看漫章节地址无法识别', chapter.id);
    }
    final comicId = m.group(1)!;
    final newId = m.group(2)!;
    final url = Uri.https('www.kanman.com', '/api/getchapterinfov2', {
      'comic_id': comicId,
      'chapter_newid': newId,
      'isWebp': '0',
      'quality': 'low',
    }).toString();
    try {
      final r = await Net.get(
        url,
        headers: _apiHeaders(link),
        referer: link,
        timeout: const Duration(seconds: 15),
      );
      if (r.status >= 400) {
        throw MangaException(
          MangaErrorKind.http,
          '看漫章节接口返回 ${r.status}',
          r.finalUrl,
        );
      }
      final pages = parseKanmanChapterJson(r.body);
      if (pages.isEmpty) {
        throw const MangaException(MangaErrorKind.parse, '这一话没有解析出图片');
      }
      return pages;
    } on MangaException {
      rethrow;
    } on FormatException catch (e) {
      throw MangaException(MangaErrorKind.parse, '看漫章节数据解析失败', '$e');
    } catch (e) {
      final s = '$e';
      if (s.contains('TimeoutException') || s.contains('超时')) {
        throw const MangaException(MangaErrorKind.timeout, '看漫章节加载超时');
      }
      throw MangaException(MangaErrorKind.network, '看漫章节加载失败', s);
    }
  }
}
