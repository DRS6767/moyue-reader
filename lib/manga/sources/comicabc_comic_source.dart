/// ComicABC（comicabc.com）图源。
///
/// 链路按 Yukina v2.4.1 规格实现（本机到该站返回 403，解析函数离线单测）：
///   1. 搜索 `/member/search.aspx?key={term}&page={n}` → `a.comicpic_col6`；
///      标题含「登入觀看 / 登录观看」的是登录墙作品，**剔除**；
///   2. 作品页 `onclick="cview('{bookId}-{cid}.html')"` → 章节；
///      阅读地址 `https://articles.onemoreplace.tw/online/new-{bookId}.html?ch={cid}`；
///   3. 阅读页脚本里最长的字符串字面量是 47 字符一条的定长记录：
///      `[0:2]页数 [2:42]cipher [42:44]章节号 [44:46]folder [46]分部号`。
///      再配合末尾 6 位 hex 还原主机，拼出 `*.8comic.com` 图片地址。
///
/// 不执行站点 JS，只做纯字符串运算。仅供本地个人学习研究。
library;

import 'package:html/parser.dart' show parse;

import '../../data/go_html_native.dart';
import '../manga_models.dart';
import '../manga_scan_native.dart';
import '../manga_source.dart';
import 'rule_comic_source.dart' show decodeLink, encodeLink;

class ComicabcComicSource extends MangaSource {
  static const base = 'https://www.comicabc.com';
  static const reader = 'https://articles.onemoreplace.tw';

  @override
  String get id => 'comicabc';

  @override
  String get name => 'ComicABC · 中文公开作品';

  @override
  String get baseUrl => base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': '$reader/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final q = keyword.trim();
    final url = q.isEmpty
        ? '$base/comic/h-1.html'
        : '$base/member/search.aspx?key=${Uri.encodeQueryComponent(q)}&page=1';
    final r = await fetchHtml(url);
    return parseSearch(r.body);
  }

  static final _loginWall = RegExp(r'登入觀看|登录观看');
  static final RegExp _kSearchHrefRe = RegExp(r'/html/(\d+)\.html');
  static final RegExp _kCviewRe = RegExp(
    r'''cview\(\s*['"](\d+)-(\d+)\.html['"]\s*\)''',
  );
  static final RegExp _kChapterNoRe = RegExp(r'(\d+)');
  static final RegExp _kBigLiteralRe = RegExp(
    "'([^']{1000,})'|\"([^\"]{1000,})\"",
  );
  static final RegExp _kBigMarkerRe = RegExp(r'\.length-47-\w+\*6');
  static final RegExp _kBigCountRe = RegExp(
    r'for\s*\(\s*var\s+i\s*=\s*0\s*;\s*i\s*<\s*(\d+)',
  );
  static final RegExp _kBigTiRe = RegExp(r'var\s+ti\s*=\s*(\d+)');

  static List<MangaBrief> parseSearch(String html) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    const sel = 'a[href][class*="comicpic_col6"]';
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr(sel, 'href'),
      GoQuery.allAttr(sel, 'title'),
      GoQuery.allText(sel),
      GoQuery.allFirstAttr(sel, 'img', 'data-src'),
      GoQuery.allFirstAttr(sel, 'img', 'src'),
    ]);
    if (native != null &&
        native.length == 5 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length &&
        native[0].length == native[3].length &&
        native[0].length == native[4].length) {
      final hrefs = native[0];
      final titles = native[1];
      final texts = native[2];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i];
        final m = _kSearchHrefRe.firstMatch(href);
        if (m == null || !seen.add(m.group(1)!)) continue;
        final attrTitle = titles[i].trim();
        final title = attrTitle.isNotEmpty ? attrTitle : texts[i].trim();
        // 登录墙作品：没有 API key 也取不到图，列出来只会让人白点。
        if (title.isEmpty || _loginWall.hasMatch(title)) continue;
        var rawCover = native[3][i];
        if (rawCover.isEmpty) rawCover = native[4][i];
        out.add(
          MangaBrief(
            id: m.group(1)!,
            title: title,
            cover: absoluteUrl(base, rawCover),
            sourceId: 'comicabc',
            url: absoluteUrl(base, href),
          ),
        );
      }
      return out;
    }
    final doc = parse(html);
    for (final a in doc.querySelectorAll('a[href]')) {
      final cls = a.attributes['class'] ?? '';
      if (!cls.contains('comicpic_col6')) continue;
      final href = a.attributes['href'] ?? '';
      final m = _kSearchHrefRe.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final attrTitle = a.attributes['title']?.trim() ?? '';
      final title = attrTitle.isNotEmpty
          ? attrTitle
          : MangaSource.plain(a.text);
      // 登录墙作品：没有 API key 也取不到图，列出来只会让人白点。
      if (title.isEmpty || _loginWall.hasMatch(title)) continue;
      final img = a.querySelector('img');
      var rawCover = img?.attributes['data-src']?.trim() ?? '';
      if (rawCover.isEmpty) rawCover = img?.attributes['src']?.trim() ?? '';
      out.add(
        MangaBrief(
          id: m.group(1)!,
          title: title,
          cover: absoluteUrl(base, rawCover),
          sourceId: 'comicabc',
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
    final items = <({String id, String name, int no})>[];
    final seen = <String>{};
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr('a, [onclick]', 'onclick'),
      GoQuery.allText('a, [onclick]'),
    ]);
    if (native != null &&
        native.length == 2 &&
        native[0].length == native[1].length) {
      final onclicks = native[0];
      final texts = native[1];
      for (var i = 0; i < onclicks.length; i++) {
        final m = _kCviewRe.firstMatch(onclicks[i]);
        if (m == null || !seen.add(m.group(2)!)) continue;
        final name = _plainDecoded(texts[i]);
        if (name.isEmpty) continue;
        final link = '$reader/online/new-${m.group(1)}.html?ch=${m.group(2)}';
        items.add((id: encodeLink(link), name: name, no: _chapterNo(name)));
      }
    } else {
      final doc = parse(html);
      for (final el in doc.querySelectorAll('a, [onclick]')) {
        final onclick = el.attributes['onclick'] ?? '';
        final m = _kCviewRe.firstMatch(onclick);
        if (m == null || !seen.add(m.group(2)!)) continue;
        final name = MangaSource.plain(el.text);
        if (name.isEmpty) continue;
        final link = '$reader/online/new-${m.group(1)}.html?ch=${m.group(2)}';
        items.add((id: encodeLink(link), name: name, no: _chapterNo(name)));
      }
    }
    items.sort((a, b) => b.no.compareTo(a.no));
    final chapters = <MangaChapter>[
      for (var i = 0; i < items.length; i++)
        MangaChapter(
          id: items[i].id,
          name: items[i].name,
          url: 'manga:comicabc:${brief.id}:${items[i].id}',
          index: i,
        ),
    ];
    return MangaDetail(
      brief: brief,
      intro: '',
      chapters: chapters,
      lastChapter: chapters.isEmpty ? '' : chapters.first.name,
    );
  }

  static String _plainDecoded(String s) =>
      s.split('\n').map((e) => e.trim()).join('\n').trim();

  static int _chapterNo(String name) {
    final m = _kChapterNoRe.firstMatch(name);
    return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final url = decodeLink(chapter.id);
    final r = await fetchHtml(url, referer: reader);
    return parsePages(r.body);
  }

  /// 取脚本里最长的、含 `.length-47-\w+\*6` 的字符串字面量。
  static String? findBigString(String html) {
    final nat = MangaScanNative.comicabcFindBig(html);
    if (nat != null) return nat.found ? nat.value : null;
    String? best;
    for (final m in _kBigLiteralRe.allMatches(html)) {
      final s = m.group(1) ?? m.group(2) ?? '';
      if (!_kBigMarkerRe.hasMatch(s)) continue;
      if (best == null || s.length > best.length) best = s;
    }
    return best;
  }

  /// 两位字母 → 数字：`Z` 开头是 `8000 + idx(第二位)`，
  /// 否则 `idx(第一位)*52 + idx(第二位)`。
  static int? decodeNo(String two) {
    if (two.length != 2) return null;
    const lower = 'abcdefghijklmnopqrstuvwxyz';
    const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    int idx(String c) {
      final a = lower.indexOf(c);
      if (a >= 0) return a;
      final b = upper.indexOf(c);
      if (b >= 0) return b + 26;
      return -1;
    }

    final a = idx(two[0]);
    final b = idx(two[1]);
    if (a < 0 || b < 0) return null;
    return two[0] == 'Z' ? 8000 + b : a * 52 + b;
  }

  /// 从定长串还原图片 URL 列表。
  static List<MangaPage> parsePagesFromBig(String big) {
    final countM = _kBigCountRe.firstMatch(big);
    final tiM = _kBigTiRe.firstMatch(big);
    if (countM == null || tiM == null) return const [];
    final count = int.tryParse(countM.group(1)!) ?? 0;
    final ti = int.tryParse(tiM.group(1)!) ?? 0;
    if (count <= 0 || count > 10000) return const [];

    // 末尾 4 组 6 位 hex → ASCII，按 spec 的 n=1..4 从后往前取。
    final tails = <String>[];
    var pos = big.length;
    for (var n = 1; n <= 4; n++) {
      final end = pos - 6;
      if (end < 0) return const [];
      final hex = big.substring(end, pos);
      try {
        tails.add(
          String.fromCharCodes([
            for (var i = 0; i < hex.length; i += 2)
              int.parse(hex.substring(i, i + 2), radix: 16),
          ]),
        );
      } catch (_) {
        return const [];
      }
      pos = end;
    }
    // tails[0] = n=4 的一段，对应 spec 的 tail(4)
    final tail1 = tails[3];
    final tail2 = tails[2];
    final tail3 = tails[1];
    final tail4 = tails[0];
    final host = '$tail4${tail1[0]}.8$tail3$tail2$tail3';
    if (!host.endsWith('.8comic.com')) return const [];

    // 47 字符记录从串首开始（spec 里 big 的前部就是记录区）。
    final out = <MangaPage>[];
    for (var j = 1; j <= count; j++) {
      final start = (j - 1) * 47;
      if (start + 47 > big.length) break;
      final rec = big.substring(start, start + 47);
      final pages = int.tryParse(rec.substring(0, 2)) ?? 0;
      final cipher = rec.substring(2, 42);
      final cid = decodeNo(rec.substring(42, 44));
      final folder = rec.substring(44, 46);
      final part = rec[46];
      if (cid == null || pages <= 0 || pages > 10000) continue;
      final prefix =
          'https://$host/$folder/$ti/$cid${part == '0' ? '' : part}/';
      final offset = (((j - 1) ~/ 10) % 10) + ((j - 1) % 10) * 3;
      if (offset + 3 > cipher.length) continue;
      final name =
          '${j.toString().padLeft(3, '0')}_${cipher.substring(offset, offset + 3)}.$tail1';
      out.add(MangaPage(url: '$prefix$name'));
    }
    return out;
  }

  static List<MangaPage> parsePages(String html) {
    final big = findBigString(html);
    if (big == null) {
      throw const MangaException(
        MangaErrorKind.parse,
        'ComicABC 章节页取图数据无法还原，可能是站点改版或付费章节',
      );
    }
    final pages = parsePagesFromBig(big);
    if (pages.isEmpty) {
      throw const MangaException(MangaErrorKind.parse, 'ComicABC 章节没有可读取的页');
    }
    return pages;
  }
}
