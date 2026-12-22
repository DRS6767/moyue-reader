/// MangaPill（mangapill.com）图源。
///
/// 链路（实测 2026-12-05）：
///   1. 搜索 `/search?q={term}` → `a[href^="/manga/"]` 卡片，封面在 `img@data-src`；
///   2. 详情 `/manga/{id}/{slug}` → `a[href^="/chapters/"]` 章节，站点已是新→旧；
///   3. 章节页 `<img class="js-page" data-src="...">` 就是图，无 JS 质询。
///
/// 仅供本地个人学习研究。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' show parse;

import '../../data/go_html_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'rule_comic_source.dart' show decodeLink, encodeLink;

class MangapillComicSource extends MangaSource {
  static const base = 'https://mangapill.com';

  static final RegExp _kSearchHrefRe = RegExp(r'^/manga/(\d+)/([^/?#]+)');
  static final RegExp _kChapterHrefRe = RegExp(
    r'^/chapters/([^/?#]+)/([^/?#]+)',
  );
  static final RegExp _kChapterNoRe = RegExp(r'(\d+)');
  static final RegExp _kChapterPrefixRe = RegExp(r'^Chapter\s*');

  @override
  String get id => 'mangapill';

  @override
  String get name => 'MangaPill · 英文';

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
    if (q.isEmpty) return const [];
    final r = await fetchHtml('$base/search?q=${Uri.encodeQueryComponent(q)}');
    return parseSearch(r.body);
  }

  static List<MangaBrief> parseSearch(String html) {
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr('a[href]', 'href'),
      GoQuery.allText('a[href]'),
      GoQuery.allFirstNearAttr('a[href]', 'img', 'data-src'),
      GoQuery.allFirstNearAttr('a[href]', 'img', 'src'),
    ]);
    if (native != null &&
        native.length == 4 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length &&
        native[0].length == native[3].length) {
      final out = <MangaBrief>[];
      final seen = <String>{};
      final hrefs = native[0];
      final texts = native[1];
      final dataSrcs = native[2];
      final srcs = native[3];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i];
        final m = _kSearchHrefRe.firstMatch(href);
        if (m == null) continue;
        final title = MangaSource.plain(texts[i]);
        if (title.isEmpty || !seen.add(href)) continue;
        var raw = dataSrcs[i].trim();
        if (raw.isEmpty) raw = srcs[i].trim();
        out.add(
          MangaBrief(
            id: m.group(1)!,
            title: title,
            cover: absoluteUrl(base, raw),
            sourceId: 'mangapill',
            url: absoluteUrl(base, href),
          ),
        );
      }
      return out;
    }
    final doc = parse(html);
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = a.attributes['href'] ?? '';
      final m = _kSearchHrefRe.firstMatch(href);
      if (m == null) continue;
      // 卡片是「封面链接 + 标题链接」两张 a：标题取子 div。
      // seen 必须在确认有标题之后再加 —— 否则封面那张空 a 先占了 id，
      // 真正带标题的 a 反而被当成重复丢掉。
      final title = MangaSource.plain(a.text);
      if (title.isEmpty || !seen.add(href)) continue;
      var cover = '';
      // 卡片结构是「封面 a(有 img) + 标题 a(有文字)」两个兄弟，
      // 标题 a 自己没 img，要从父容器回查。
      final img = a.querySelector('img') ?? a.parent?.querySelector('img');
      if (img != null) {
        var raw = img.attributes['data-src']?.trim() ?? '';
        if (raw.isEmpty) raw = img.attributes['src']?.trim() ?? '';
        cover = absoluteUrl(base, raw);
      }
      out.add(
        MangaBrief(
          id: m.group(1)!,
          title: title,
          cover: cover,
          sourceId: 'mangapill',
          url: absoluteUrl(base, href),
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
      GoQuery.allAttr('a[href]', 'title'),
      GoQuery.allText('a[href]'),
      GoQuery.meta('description'),
      GoQuery.metaName('description'),
      GoQuery.meta('author'),
      GoQuery.metaName('author'),
      GoQuery.allText('div[class*="bg-card"]'),
      GoQuery.allText(
        'div[class*="bg-green-500"], div[class*="bg-red-500"]',
      ),
      GoQuery.allFirstAttr('div[class*="bg-card"]', 'a', 'href'),
    ]);
    if (native != null &&
        native.length == 10 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length) {
      final items = <({String id, String name, int no})>[];
      final seen = <String>{};
      final hrefs = native[0];
      final attrTitles = native[1];
      final texts = native[2];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i];
        final m = _kChapterHrefRe.firstMatch(href);
        if (m == null || !seen.add(href)) continue;
        final attrTitle = attrTitles[i].trim();
        final title = attrTitle.isNotEmpty
            ? attrTitle
            : MangaSource.plain(texts[i]);
        if (title.isEmpty) continue;
        final encoded = encodeLink(absoluteUrl(base, href));
        final name =
            '${title.replaceFirst(_kChapterPrefixRe, '第 ').trim()} 话';
        items.add((id: encoded, name: name, no: _chapterNo(name)));
      }
      items.sort((a, b) => b.no.compareTo(a.no));
      final chapters = <MangaChapter>[
        for (var i = 0; i < items.length; i++)
          MangaChapter(
            id: items[i].id,
            name: items[i].name,
            url: 'manga:mangapill:${brief.id}:${items[i].id}',
            index: i,
          ),
      ];
      String metaVal(int propIdx, int nameIdx) {
        final p = native[propIdx].isNotEmpty
            ? MangaSource.plain(native[propIdx].first)
            : '';
        if (p.isNotEmpty) return p;
        return native[nameIdx].isNotEmpty
            ? MangaSource.plain(native[nameIdx].first)
            : '';
      }

      final chipOut = <String>[];
      final chipLinks = native[9];
      for (var i = 0; i < native[7].length; i++) {
        if (i < chipLinks.length && chipLinks[i].isNotEmpty) continue;
        final t = MangaSource.plain(native[7][i]);
        if (t.isNotEmpty && t.length < 24 && !chipOut.contains(t)) {
          chipOut.add(t);
        }
      }
      var status = '';
      for (final raw in native[8]) {
        final t = MangaSource.plain(raw);
        if (t.isNotEmpty) {
          status = t;
          break;
        }
      }
      return MangaDetail(
        brief: brief,
        intro: metaVal(3, 4),
        author: metaVal(5, 6),
        categories: chipOut.take(6).join('、'),
        status: status,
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
      final attrTitle = a.attributes['title']?.trim() ?? '';
      final title = attrTitle.isNotEmpty
          ? attrTitle
          : MangaSource.plain(a.text);
      if (title.isEmpty) continue;
      final encoded = encodeLink(absoluteUrl(base, href));
      final name =
          '${title.replaceFirst(_kChapterPrefixRe, '第 ').trim()} 话';
      items.add((id: encoded, name: name, no: _chapterNo(name)));
    }
    // 站点已是新→旧，但求稳：按章节号降序，保证「开始阅读」落到最新话。
    items.sort((a, b) => b.no.compareTo(a.no));
    final chapters = <MangaChapter>[
      for (var i = 0; i < items.length; i++)
        MangaChapter(
          id: items[i].id,
          name: items[i].name,
          url: 'manga:mangapill:${brief.id}:${items[i].id}',
          index: i,
        ),
    ];
    final intro = _meta(doc, 'description');
    return MangaDetail(
      brief: brief,
      intro: intro,
      author: _meta(doc, 'author'),
      categories: _chips(doc),
      status: _status(doc),
      chapters: chapters,
      lastChapter: chapters.isEmpty ? '' : chapters.first.name,
    );
  }

  static int _chapterNo(String name) {
    final m = _kChapterNoRe.firstMatch(name);
    return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
  }

  static String _meta(Document doc, String prop) {
    final propLower = prop.toLowerCase();
    for (final m in doc.querySelectorAll('meta')) {
      final key = m.attributes['property'] ?? m.attributes['name'] ?? '';
      if (key.toLowerCase() == propLower) {
        return MangaSource.plain(m.attributes['content'] ?? '');
      }
    }
    return '';
  }

  static String _chips(Document doc) {
    final out = <String>[];
    for (final d in doc.querySelectorAll('div')) {
      final cls = d.attributes['class'] ?? '';
      if (!cls.contains('bg-card') || d.querySelector('a') != null) continue;
      final t = MangaSource.plain(d.text);
      if (t.isNotEmpty && t.length < 24 && !out.contains(t)) out.add(t);
    }
    return out.take(6).join('、');
  }

  static String _status(Document doc) {
    for (final d in doc.querySelectorAll('div')) {
      final cls = d.attributes['class'] ?? '';
      if (cls.contains('bg-green-500') || cls.contains('bg-red-500')) {
        final t = MangaSource.plain(d.text);
        if (t.isNotEmpty) return t;
      }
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

  static List<MangaPage> parsePages(String html) {
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr('img.js-page, img[data-src]', 'data-src'),
      GoQuery.allAttr('img.js-page, img[data-src]', 'src'),
      GoQuery.allAttr('img.js-page, img[data-src]', 'width'),
      GoQuery.allAttr('img.js-page, img[data-src]', 'height'),
    ]);
    if (native != null &&
        native.length == 4 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length &&
        native[0].length == native[3].length) {
      final out = <MangaPage>[];
      final seen = <String>{};
      final dataSrcs = native[0];
      final srcs = native[1];
      final widths = native[2];
      final heights = native[3];
      for (var i = 0; i < dataSrcs.length; i++) {
        var raw = dataSrcs[i].trim();
        if (raw.isEmpty) raw = srcs[i].trim();
        final url = absoluteUrl(base, raw);
        if (!url.startsWith('http') || !seen.add(url)) continue;
        final w = int.tryParse(widths[i]) ?? 0;
        final h = int.tryParse(heights[i]) ?? 0;
        out.add(MangaPage(url: url, width: w, height: h));
      }
      return out;
    }
    final doc = parse(html);
    final out = <MangaPage>[];
    final seen = <String>{};
    for (final img in doc.querySelectorAll('img.js-page, img[data-src]')) {
      var raw = img.attributes['data-src']?.trim() ?? '';
      if (raw.isEmpty) raw = img.attributes['src']?.trim() ?? '';
      final url = absoluteUrl(base, raw);
      if (!url.startsWith('http') || !seen.add(url)) continue;
      final w = int.tryParse(img.attributes['width'] ?? '') ?? 0;
      final h = int.tryParse(img.attributes['height'] ?? '') ?? 0;
      out.add(MangaPage(url: url, width: w, height: h));
    }
    return out;
  }
}
