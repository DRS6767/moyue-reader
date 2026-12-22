/// 漫画人（manhuaren.com）图源，和动漫屋同属 dm5 系。
///
/// 链路：
///   1. 搜索 `/search?title=..&language=1`，结果卡 `ul.book-list > li`；
///   2. 详情 `/manhua-slug/`，章节 `a.chapteritem` 指向 `/m<cid>/`；
///   3. 章节页内嵌 packer 脚本（a=62 的自定义字母表），解包后
///      `newImgs` 就是完整图片地址数组；图片 CDN 需要带站点 Referer。
///
/// 仅供本地个人学习研究。
library;

import 'package:html/parser.dart' as html;

import '../../data/go_html_native.dart';
import '../js_packer_native.dart';
import '../manga_models.dart';
import '../manga_scan_native.dart';
import '../manga_source.dart';

class ManhuarenComicSource extends MangaSource {
  static const base = 'https://www.manhuaren.com';
  static const _alphabet36 = '0123456789abcdefghijklmnopqrstuvwxyz';

  static final RegExp _kSpaceRe = RegExp(r'\s+');
  static final RegExp _kChapterUrlCidRe = RegExp(r'/m(\d+)(?:/|[?#]|$)');
  static final RegExp _kDigitsRe = RegExp(r'^\d+$');
  static final RegExp _kAuthorPrefixRe = RegExp(r'^作者[:：]\s*');
  static final RegExp _kChapterHrefRe = RegExp(r'^/m(\d+)/');
  static final RegExp _kNewImgsRe = RegExp(
    r'''var\s+newImgs\s*=\s*\[([\s\S]*?)\]''',
  );
  static final RegExp _kQuotedRe = RegExp(r'''['"]([^'"]+)['"]''');
  static final RegExp _kPackerTailRe = RegExp(
    r"""\}\('(.*?)',\s*(\d+)\s*,\s*(\d+)\s*,\s*'(.*?)'\.split\('\|'\)""",
    dotAll: true,
  );

  @override
  String get id => 'manhuaren';

  @override
  String get name => '漫画人';

  @override
  String get baseUrl => base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) {
    // 图床不只认站点 Referer，而是认具体章节页 /m<cid>/：实测只带站点根
    // 会被 404，带章节页才返回 200 image/jpeg。
    // chapterUrl 可能是虚拟地址 manga:manhuaren:<book>:<cid>，也可能是真实
    // 章节页 https://…/m<cid>/；两种都取出纯数字 cid 再拼章节页 Referer。
    String? cid;
    final real = _kChapterUrlCidRe.firstMatch(chapterUrl);
    if (real != null) {
      cid = real.group(1);
    } else if (chapterUrl.startsWith('manga:manhuaren:')) {
      final parts = chapterUrl.split(':');
      final tail = parts.isEmpty ? '' : parts.last;
      if (_kDigitsRe.hasMatch(tail)) cid = tail;
    }
    final referer = cid == null ? '$base/' : '$base/m$cid/';
    return {
      'User-Agent': kMangaUserAgent,
      'Referer': referer,
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
    };
  }

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final r = await fetchHtml(
      '$base/search?title=${Uri.encodeQueryComponent(kw)}&language=1',
    );
    return parseSearch(r.body);
  }

  static List<MangaBrief> parseSearch(String htmlText) {
    final nr = GoHtmlNative.query(htmlText, const [
      GoQuery.allFirstAttr(
        'ul.book-list li',
        '.book-list-cover a[href^="/manhua-"]',
        'href',
      ),
      GoQuery.allFirstAttr('ul.book-list li', 'a[href^="/manhua-"]', 'href'),
      GoQuery.allFirstText('ul.book-list li', '.book-list-info-title'),
      GoQuery.allFirstAttr(
        'ul.book-list li',
        '.book-list-cover a[href^="/manhua-"]',
        'title',
      ),
      GoQuery.allFirstAttr('ul.book-list li', 'a[href^="/manhua-"]', 'title'),
      GoQuery.allFirstAttr(
        'ul.book-list li',
        'img.book-list-cover-img',
        'src',
      ),
      GoQuery.allFirstAttr(
        'ul.book-list li',
        'img.book-list-cover-img',
        'data-src',
      ),
    ]);
    if (nr != null &&
        nr.length == 7 &&
        nr[0].length == nr[1].length &&
        nr[0].length == nr[2].length &&
        nr[0].length == nr[3].length &&
        nr[0].length == nr[4].length &&
        nr[0].length == nr[5].length &&
        nr[0].length == nr[6].length) {
      final out = <MangaBrief>[];
      final seen = <String>{};
      for (var i = 0; i < nr[0].length; i++) {
        final coverHref = nr[0][i];
        final href = coverHref.isNotEmpty ? coverHref : nr[1][i];
        if (!href.startsWith('/manhua-') || !href.endsWith('/')) continue;
        if (!seen.add(href)) continue;
        var title = _clean(nr[2][i]);
        if (title.isEmpty) {
          title = _clean(coverHref.isNotEmpty ? nr[3][i] : nr[4][i]);
        }
        if (title.isEmpty) continue;
        var cover = nr[5][i].trim();
        if (cover.isEmpty) cover = nr[6][i].trim();
        out.add(
          MangaBrief(
            id: href.substring(8, href.length - 1),
            title: title,
            cover: _abs(cover),
            sourceId: 'manhuaren',
            url: _abs(href),
          ),
        );
      }
      return out;
    }
    final doc = html.parse(htmlText);
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final li in doc.querySelectorAll('ul.book-list li')) {
      final a = li.querySelector('.book-list-cover a[href^="/manhua-"]') ??
          li.querySelector('a[href^="/manhua-"]');
      if (a == null) continue;
      final href = a.attributes['href'] ?? '';
      if (!href.startsWith('/manhua-') || !href.endsWith('/')) continue;
      if (!seen.add(href)) continue;
      var title = _clean(li.querySelector('.book-list-info-title')?.text ?? '');
      if (title.isEmpty) {
        title = _clean(a.attributes['title'] ?? '');
      }
      if (title.isEmpty) continue;
      final img = li.querySelector('img.book-list-cover-img');
      var cover = img?.attributes['src']?.trim() ?? '';
      if (cover.isEmpty) cover = img?.attributes['data-src']?.trim() ?? '';
      out.add(
        MangaBrief(
          id: href.substring(8, href.length - 1),
          title: title,
          cover: _abs(cover),
          sourceId: 'manhuaren',
          url: _abs(href),
        ),
      );
    }
    return out;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final url = brief.url.isNotEmpty ? brief.url : '$base/manhua-${brief.id}/';
    final r = await fetchHtml(url, timeout: const Duration(seconds: 25));
    return parseDetail(r.body, brief);
  }

  static MangaDetail parseDetail(String htmlText, MangaBrief brief) {
    final native = GoHtmlNative.query(htmlText, const [
      GoQuery.firstText('.detail-main-info-title'),
      GoQuery.firstAttr('.detail-main-cover img', 'src'),
      GoQuery.firstText('.detail-main-info-author'),
      GoQuery.firstText('.detail-desc'),
      GoQuery.firstText('.detail-list-title-1'),
      GoQuery.allAttr('a.chapteritem', 'href'),
      GoQuery.allText('a.chapteritem'),
      GoQuery.allText('.detail-main-info-class a'),
    ]);
    if (native != null &&
        native.length == 8 &&
        native[5].length == native[6].length) {
      final title = _nativeClean(_q1(native, 0));
      final nativeCover = _q1(native, 1);
      final cover = nativeCover.isEmpty ? brief.cover : nativeCover;
      final author = _nativeClean(
        _q1(native, 2),
      ).replaceFirst(_kAuthorPrefixRe, '');
      final intro = _nativeClean(_q1(native, 3));
      final status = _nativeClean(_q1(native, 4));
      final items = <({String id, String name})>[];
      final seen = <String>{};
      final hrefs = native[5];
      final texts = native[6];
      for (var i = 0; i < hrefs.length; i++) {
        final m = _kChapterHrefRe.firstMatch(hrefs[i]);
        if (m == null) continue;
        final cid = m.group(1)!;
        if (!seen.add(cid)) continue;
        final name = _nativeClean(texts[i]);
        items.add((
          id: cid,
          name: name.isEmpty ? '第 ${items.length + 1} 话' : name,
        ));
      }
      if (items.isEmpty) {
        throw const MangaException(
          MangaErrorKind.parse,
          '漫画人没有返回目录，可能该作品已下架或站点改版',
        );
      }
      final chapters = <MangaChapter>[];
      for (var i = 0; i < items.length; i++) {
        final it = items[items.length - 1 - i];
        chapters.add(
          MangaChapter(
            id: it.id,
            name: it.name,
            url: 'manga:manhuaren:${brief.id}:${it.id}',
            index: i,
          ),
        );
      }
      return MangaDetail(
        brief: MangaBrief(
          id: brief.id,
          title: title.isEmpty ? brief.title : title,
          cover: _abs(cover),
          latest: chapters.last.name,
          sourceId: 'manhuaren',
          url: brief.url,
        ),
        author: author,
        intro: intro,
        categories: _nativeClean(
          native[7].map(_nativeClean).join(','),
        ),
        status: status,
        lastChapter: chapters.last.name,
        chapters: chapters,
      );
    }
    final doc = html.parse(htmlText);
    final title = _clean(
      doc.querySelector('.detail-main-info-title')?.text ?? brief.title,
    );
    final cover = doc.querySelector('.detail-main-cover img')?.attributes['src'] ?? brief.cover;
    final author = _clean(doc.querySelector('.detail-main-info-author')?.text ?? '')
        .replaceFirst(_kAuthorPrefixRe, '');
    final intro = _clean(doc.querySelector('.detail-desc')?.text ?? '');
    final status = _clean(doc.querySelector('.detail-list-title-1')?.text ?? '');
    final items = <({String id, String name})>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a.chapteritem')) {
      final href = a.attributes['href'] ?? '';
      final m = _kChapterHrefRe.firstMatch(href);
      if (m == null) continue;
      final cid = m.group(1)!;
      if (!seen.add(cid)) continue;
      final name = _clean(a.text);
      items.add((
        id: cid,
        name: name.isEmpty ? '第 ${items.length + 1} 话' : name,
      ));
    }
    if (items.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '漫画人没有返回目录，可能该作品已下架或站点改版',
      );
    }
    // 站点目录是新卷在上（第9卷…第1卷），阅读顺序要翻成第1卷开头。
    final chapters = <MangaChapter>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[items.length - 1 - i];
      chapters.add(
        MangaChapter(
          id: it.id,
          name: it.name,
          url: 'manga:manhuaren:${brief.id}:${it.id}',
          index: i,
        ),
      );
    }
    return MangaDetail(
      brief: MangaBrief(
        id: brief.id,
        title: title.isEmpty ? brief.title : title,
        cover: _abs(cover),
        latest: chapters.last.name,
        sourceId: 'manhuaren',
        url: brief.url,
      ),
      author: author,
      intro: intro,
      categories: _clean(
        doc.querySelectorAll('.detail-main-info-class a').map((e) => e.text).join(','),
      ),
      status: status,
      lastChapter: chapters.last.name,
      chapters: chapters,
    );
  }

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter) async {
    final chapterUrl = '$base/m${chapter.id}/';
    final r = await fetchHtml(chapterUrl, timeout: const Duration(seconds: 20));
    final urls = unpackImages(r.body);
    if (urls.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '漫画人章节页没有解析到图片，可能已下架或站点改版',
      );
    }
    return [for (final u in urls) MangaPage(url: u)];
  }

  /// 解包章节页内嵌的 packer 脚本并提取 newImgs 图片数组。
  static List<String> unpackImages(String pageHtml) {
    final nat = MangaScanNative.manhuarenImages(pageHtml);
    if (nat != null) return nat;
    final start = pageHtml.indexOf('eval(function(p,a,c,k,e,d)');
    if (start < 0) return const [];
    final scriptEnd = pageHtml.indexOf('</script>', start);
    final script = pageHtml.substring(start, scriptEnd < 0 ? pageHtml.length : scriptEnd);
    final js = unpackPacker(script, base: 62);
    if (js == null) return const [];
    final arr = _kNewImgsRe.firstMatch(js)?.group(1);
    if (arr == null) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final m in _kQuotedRe.allMatches(arr)) {
      final u = m.group(1)!.replaceAll(r'\/', '/').trim();
      if (!u.startsWith('http')) continue;
      if (seen.add(u)) out.add(u);
    }
    return out;
  }

  /// 通用 packer 文本还原；[base] 为 36（默认字母表）或 62（漫画人：
  /// 0-9a-zA-Z，其中 36..61 映射为 ASCII 'A'..'Z'）。
  static String? unpackPacker(String script, {int base = 62}) {
    final tail = _kPackerTailRe.firstMatch(script);
    if (tail == null) return null;
    var p = tail.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\"', '"');
    final a = int.tryParse(tail.group(2)!) ?? 0;
    final c = int.tryParse(tail.group(3)!) ?? 0;
    if (a < 2 || c <= 0 || c > 4096) return null;
    final dict = tail.group(4)!;
    final native = base == 62
        ? JsPackerNative.expandBase62(p, dict, a, c)
        : JsPackerNative.expand(p, dict, a, c);
    if (native != null) return native;
    final k = dict.split('|');
    final useBase = base == 62 ? 62 : 36;
    return _unpackPackerDart(p, k, a, c, useBase);
  }

  static String _unpackPackerDart(
    String p,
    List<String> k,
    int a,
    int c,
    int useBase,
  ) {
    final tokens = List<String>.generate(c, (i) => _enc(i, a, useBase));
    for (var i = c - 1; i >= 0; i--) {
      final token = tokens[i];
      final word = (i < k.length && k[i].isNotEmpty) ? k[i] : token;
      if (word == token) continue;
      p = _replaceWord(p, token, word);
    }
    return p;
  }

  static String _enc(int n, int a, int useBase) {
    if (n < a) return _digit(n, useBase);
    return _enc(n ~/ a, a, useBase) + _digit(n % a, useBase);
  }

  static String _digit(int d, int useBase) {
    if (useBase == 62 && d > 35) return String.fromCharCode(d + 29);
    return _alphabet36[d % 36];
  }

  static bool _isWordCode(int c) =>
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95;

  /// 等价于 `\b token \b` 整词替换，避免每轮现编正则。
  static String _replaceWord(String p, String token, String word) {
    final tlen = token.length;
    var search = 0;
    var start = 0;
    StringBuffer? sb;
    while (true) {
      final pos = p.indexOf(token, search);
      if (pos < 0) break;
      final end = pos + tlen;
      final beforeOk = pos == 0 || !_isWordCode(p.codeUnitAt(pos - 1));
      final afterOk = end >= p.length || !_isWordCode(p.codeUnitAt(end));
      if (beforeOk && afterOk) {
        sb ??= StringBuffer();
        sb.write(p.substring(start, pos));
        sb.write(word);
        start = end;
        search = end;
      } else {
        search = pos + 1;
      }
    }
    if (sb == null) return p;
    sb.write(p.substring(start));
    return sb.toString();
  }

  static String _q1(List<List<String>> r, int i) =>
      i < r.length && r[i].isNotEmpty ? r[i].first : '';

  /// 原生查询已解实体/裁剪，这里只补回 `_clean` 的空白折叠。
  static String _nativeClean(String s) =>
      s.replaceAll(_kSpaceRe, ' ').trim();

  static String _clean(String s) => MangaSource.plain(s.replaceAll(_kSpaceRe, ' '));

  static String _abs(String u) {
    final s = u.trim();
    if (s.isEmpty) return '';
    if (s.startsWith('http')) return s;
    if (s.startsWith('//')) return 'https:$s';
    return s.startsWith('/') ? '$base$s' : '$base/$s';
  }
}
