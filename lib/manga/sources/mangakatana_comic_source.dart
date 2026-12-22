/// MangaKatana（mangakatana.com）图源。
///
/// 链路（实测 2026-12-05）：
///   1. 搜索 `/page/1?search={term}&search_by=book_name` → `#book_list .item`
///      里的 `a[href^="/manga/"]`，封面 `img@src`；
///   2. 详情 `/manga/{slug}.{id}` → `a[href*="/c数字"]` 章节，站点新→旧；
///   3. 章节页里 `data-src', thzq` 给出变量名，同一页 `var thzq=['url1',...]`
///      就是图片数组 —— spec 里说要 literal_eval，这里用「取单引号字面量 +
///      还原 JS 转义」实现，不执行站点 JS。
///
/// 仅供本地个人学习研究。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' show parse;

import '../../data/go_html_native.dart';
import '../manga_models.dart';
import '../manga_scan_native.dart';
import '../manga_source.dart';
import 'rule_comic_source.dart' show decodeLink, encodeLink;

class MangakatanaComicSource extends MangaSource {
  static const base = 'https://mangakatana.com';

  static final RegExp _kSearchIdRe = RegExp(r'/manga/([^/?#]+\.\d+)');
  static final RegExp _kChapterHrefRe = RegExp(
    r'/manga/[^/]+/c([0-9.]+)(?:x\d+)?/?$',
  );
  static final RegExp _kChapterNoRe = RegExp(r'(\d+(?:\.\d+)?)');
  static final RegExp _kDataSrcRe = RegExp(r'''data-src\s*['"],\s*(\w+)''');
  static final RegExp _kLiteralRe = RegExp(r"'((?:\\.|[^'\\])*)'");
  static final Map<String, RegExp> _kVarReCache = <String, RegExp>{};

  @override
  String get id => 'mangakatana';

  @override
  String get name => 'MangaKatana · 英文';

  @override
  String get baseUrl => base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': '$base/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final q = keyword.trim();
    final url = q.isEmpty
        ? '$base/manga/page/1'
        : '$base/page/1?search=${Uri.encodeQueryComponent(q)}&search_by=book_name';
    final r = await fetchHtml(url);
    return parseSearch(r.body);
  }

  static List<MangaBrief> parseSearch(String html) {
    final native = GoHtmlNative.query(html, const [
      GoQuery.allFirstAttr('#book_list .item', 'a[href]', 'href'),
      GoQuery.allFirstText('#book_list .item', 'h3.title a'),
      GoQuery.allFirstText('#book_list .item', 'h3.title'),
      GoQuery.allFirstAttr('#book_list .item', 'img', 'src'),
      GoQuery.allFirstAttr('#book_list .item', 'img', 'data-src'),
      GoQuery.allFirstText('#book_list .item', '.status'),
      GoQuery.allFirstText('#book_list .item', 'a[href]'),
    ]);
    if (native != null && native.length == 7) {
      final out = <MangaBrief>[];
      final seen = <String>{};
      final n = native[0].length;
      for (var i = 0; i < n; i++) {
        final href = native[0][i];
        if (href.isEmpty) continue;
        final m = _kSearchIdRe.firstMatch(href);
        if (m == null || !seen.add(m.group(1)!)) continue;
        var title = MangaSource.plain(native[1][i]);
        if (title.isEmpty) title = MangaSource.plain(native[2][i]);
        if (title.isEmpty) title = MangaSource.plain(native[6][i]);
        if (title.isEmpty) continue;
        var coverRaw = native[3][i].trim();
        if (coverRaw.isEmpty) coverRaw = native[4][i].trim();
        out.add(
          MangaBrief(
            id: m.group(1)!,
            title: title,
            cover: absoluteUrl(base, coverRaw),
            sourceId: 'mangakatana',
            url: absoluteUrl(base, href),
            latest: MangaSource.plain(native[5][i]),
          ),
        );
      }
      return out;
    }
    final doc = parse(html);
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final item in doc.querySelectorAll('#book_list .item')) {
      final a = item.querySelector('a[href]');
      if (a == null) continue;
      final href = a.attributes['href'] ?? '';
      final m = _kSearchIdRe.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final titleEl =
          item.querySelector('h3.title a') ??
          item.querySelector('h3.title') ??
          a;
      final title = MangaSource.plain(titleEl.text);
      if (title.isEmpty) continue;
      final img = item.querySelector('img');
      var coverRaw = img?.attributes['src']?.trim() ?? '';
      if (coverRaw.isEmpty) coverRaw = img?.attributes['data-src']?.trim() ?? '';
      out.add(
        MangaBrief(
          id: m.group(1)!,
          title: title,
          cover: img == null ? '' : absoluteUrl(base, coverRaw),
          sourceId: 'mangakatana',
          url: absoluteUrl(base, href),
          latest: MangaSource.plain(item.querySelector('.status')?.text ?? ''),
        ),
      );
    }
    return out;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final r = await fetchHtml(brief.url, referer: base);
    return parseDetail(r.body, brief);
  }

  static MangaDetail parseDetail(String html, MangaBrief brief) {
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr('a[href]', 'href'),
      GoQuery.allText('a[href]'),
      GoQuery.allText('div'),
      GoQuery.firstText('.summary'),
      GoQuery.firstText('.description'),
      GoQuery.firstText('#book_description'),
      GoQuery.firstText('.info'),
    ]);
    if (native != null &&
        native.length == 7 &&
        native[0].length == native[1].length) {
      final items = <({String id, String name, int no})>[];
      final seen = <String>{};
      final hrefs = native[0];
      final texts = native[1];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i];
        final m = _kChapterHrefRe.firstMatch(href);
        if (m == null || !seen.add(href)) continue;
        final name = MangaSource.plain(texts[i]);
        if (name.isEmpty) continue;
        final encoded = encodeLink(absoluteUrl(base, href));
        items.add((id: encoded, name: name, no: _chapterNo(name)));
      }
      items.sort((a, b) => b.no.compareTo(a.no));
      final chapters = <MangaChapter>[
        for (var i = 0; i < items.length; i++)
          MangaChapter(
            id: items[i].id,
            name: items[i].name,
            url: 'manga:mangakatana:${brief.id}:${items[i].id}',
            index: i,
          ),
      ];
      String? author;
      String? genres;
      String? status;
      for (final raw in native[2]) {
        if (author != null && genres != null && status != null) break;
        final text = MangaSource.plain(raw);
        if (!text.startsWith('Author:') &&
            !text.startsWith('Genres:') &&
            !text.startsWith('Status:')) {
          continue;
        }
        author ??= _labelValue(text, 'Author');
        genres ??= _labelValue(text, 'Genres');
        status ??= _labelValue(text, 'Status');
      }
      var intro = '';
      for (var i = 3; i <= 6; i++) {
        final t = native[i].isNotEmpty
            ? MangaSource.plain(native[i].first)
            : '';
        if (t.length > 20) {
          intro = t;
          break;
        }
      }
      return MangaDetail(
        brief: brief,
        author: author ?? '',
        categories: genres ?? '',
        status: status ?? '',
        intro: intro,
        chapters: chapters,
        lastChapter: chapters.isEmpty ? '' : chapters.first.name,
      );
    }
    final doc = parse(html);
    final items = <({String id, String name, int no})>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = a.attributes['href'] ?? '';
      final m = _kChapterHrefRe.firstMatch(href);
      if (m == null || !seen.add(href)) continue;
      final name = MangaSource.plain(a.text);
      if (name.isEmpty) continue;
      final link = absoluteUrl(base, href);
      final encoded = encodeLink(link);
      items.add((id: encoded, name: name, no: _chapterNo(name)));
    }
    // 站点已是新→旧；按章节号降序兜住目录里偶发的乱序。
    items.sort((a, b) => b.no.compareTo(a.no));
    final chapters = <MangaChapter>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      chapters.add(
        MangaChapter(
          id: it.id,
          name: it.name,
          url: 'manga:mangakatana:${brief.id}:${it.id}',
          index: i,
        ),
      );
    }
    final info = _infos(doc);
    return MangaDetail(
      brief: brief,
      author: info.author,
      categories: info.genres,
      status: info.status,
      intro: _intro(doc),
      chapters: chapters,
      lastChapter: chapters.isEmpty ? '' : chapters.first.name,
    );
  }

  static int _chapterNo(String name) {
    final m = _kChapterNoRe.firstMatch(name);
    if (m == null) return 0;
    return double.tryParse(m.group(1)!)?.round() ?? 0;
  }

  static ({String author, String genres, String status}) _infos(Document doc) {
    String? author;
    String? genres;
    String? status;
    for (final el in doc.querySelectorAll('*')) {
      if (author != null && genres != null && status != null) break;
      if (el.nodes.isEmpty) continue;
      if (el.children.length > 2) continue;
      final text = MangaSource.plain(el.text);
      if (!text.startsWith('Author:') &&
          !text.startsWith('Genres:') &&
          !text.startsWith('Status:')) {
        continue;
      }
      author ??= _labelValue(text, 'Author');
      genres ??= _labelValue(text, 'Genres');
      status ??= _labelValue(text, 'Status');
    }
    return (
      author: author ?? '',
      genres: genres ?? '',
      status: status ?? '',
    );
  }

  static String? _labelValue(String text, String label) {
    final prefix = '$label:';
    if (!text.startsWith(prefix)) return null;
    final rest = text.substring(prefix.length).trim();
    if (rest.isEmpty || rest.length >= 120 || rest.contains('\n')) {
      return null;
    }
    return rest;
  }

  static String _intro(Document doc) {
    for (final sel in [
      '.summary',
      '.description',
      '#book_description',
      '.info',
    ]) {
      final el = doc.querySelector(sel);
      if (el == null) continue;
      final t = MangaSource.plain(el.text);
      if (t.length > 20) return t;
    }
    return '';
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final url = decodeLink(chapter.id);
    final r = await fetchHtml(
      url,
      referer: detail.url.isNotEmpty ? detail.url : base,
    );
    return parsePages(r.body);
  }

  /// 从章节页还原图片数组。
  ///
  /// 实测结构：`data-src', thzq` → `var thzq=['u1','u2',...]`。
  /// spec 里的 `ast.literal_eval` 等价实现：只认单引号字面量并还原 `\\'` / `\\\\`。
  static List<MangaPage> parsePages(String html) {
    final natRaw = MangaScanNative.mangakatanaPages(html);
    if (natRaw != null) {
      final out = <MangaPage>[];
      final seen = <String>{};
      for (final raw in natRaw) {
        final url = absoluteUrl(base, raw);
        if (url.startsWith('http') && seen.add(url)) {
          out.add(MangaPage(url: url));
        }
      }
      return out;
    }
    final name = _kDataSrcRe.firstMatch(html)?.group(1);
    if (name == null || name.isEmpty) return const [];
    final re = _kVarReCache.putIfAbsent(
      name,
      () => RegExp(
        r'var\s+' + RegExp.escape(name) + r'''\s*=\s*\[([\s\S]*?)\]''',
      ),
    );
    final m = re.firstMatch(html);
    if (m == null) return const [];
    final out = <MangaPage>[];
    final seen = <String>{};
    for (final lit in _kLiteralRe.allMatches(m.group(1)!)) {
      var raw = lit.group(1)!;
      raw = raw.replaceAll(r"\'", "'").replaceAll(r'\\', r'\');
      final url = absoluteUrl(base, raw);
      if (url.startsWith('http') && seen.add(url)) {
        out.add(MangaPage(url: url));
      }
    }
    return out;
  }
}
