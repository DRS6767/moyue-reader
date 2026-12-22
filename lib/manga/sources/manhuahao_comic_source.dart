/// 漫画号（manhuahao.com）内置图源。
///
/// 搜索/详情/章节页都是静态 HTML；章节页内联的 `params` 是
/// Base64(16 字节 IV + AES-128-CBC/PKCS#7 密文)，密钥固定，
/// 解密后 images_hosts[0] + chapter_local_images[i] 拼出图片地址。
/// 复用 manwa_aes.dart 的最小 AES 解密实现。
library;

import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

import '../../data/go_html_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'manwa_aes.dart';

const String _kBase = 'https://www.manhuahao.com';
const String _kManhuahaoAesKey = '5V&RoR%Jf@pJPydF';

final RegExp _kManhuahaoSpaceRe = RegExp(r'\s+');
final RegExp _kManhuahaoSlashTrimRe = RegExp(r'^/+|/+$');
final RegExp _kManhuahaoUpdatePrefixRe = RegExp(r'^更新至[:：]\s*');

String _clean(String? s) =>
    (s ?? '').replaceAll(_kManhuahaoSpaceRe, ' ').trim();

String _resolve(String raw) {
  final u = raw.trim();
  if (u.startsWith('http')) return u;
  if (u.startsWith('//')) return 'https:$u';
  return '$_kBase${u.startsWith('/') ? '' : '/'}$u';
}

String _slugOf(String raw) {
  var u = raw.trim();
  u = u.split('?').first.split('#').first;
  if (u.startsWith('http')) {
    try {
      u = Uri.parse(u).path;
    } catch (_) {}
  }
  return u.replaceAll(_kManhuahaoSlashTrimRe, '');
}

/// JS 字符串反转义：\\uXXXX、\\xXX、\\/、\\'、\\" 等。
String jsUnescape(String s) {
  if (!s.contains('\\')) return s;
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c != 0x5c || i + 1 >= s.length) {
      out.writeCharCode(c);
      i++;
      continue;
    }
    final n = s[i + 1];
    if (n == 'u' && i + 5 < s.length) {
      final v = int.tryParse(s.substring(i + 2, i + 6), radix: 16);
      if (v != null) {
        out.writeCharCode(v);
        i += 6;
        continue;
      }
    }
    if (n == 'x' && i + 3 < s.length) {
      final v = int.tryParse(s.substring(i + 2, i + 4), radix: 16);
      if (v != null) {
        out.writeCharCode(v);
        i += 4;
        continue;
      }
    }
    i += 2;
    switch (n) {
      case 'n':
        out.writeCharCode(10);
      case 'r':
        out.writeCharCode(13);
      case 't':
        out.writeCharCode(9);
      case 'b':
        out.writeCharCode(8);
      case 'f':
        out.writeCharCode(12);
      default:
        out.write(n);
    }
  }
  return out.toString();
}

bool _isManhuahaoJsIdentUnit(int c) =>
    (c >= 0x30 && c <= 0x39) ||
    (c >= 0x41 && c <= 0x5a) ||
    (c >= 0x61 && c <= 0x7a) ||
    c == 0x5f ||
    c == 0x24;

bool _isManhuahaoJsSpaceUnit(int c) =>
    c == 0x20 || c == 0x0a || c == 0x0d || c == 0x09;

/// 从章节页 HTML 中取出 `params = '…'` 的原始字符串（未反转义）。
///
/// 【批 121 修复】以前直接取全文第一个 `indexOf('params')`，再找它后面的
/// 第一个 `=`：页面里只要先出现 `paramsFoo = 1`、`data-params=...` 或在
/// 注释/字符串里出现 `params`，就会从错误位置找引号并直接返回 null，
/// 整话解析失败。现在按标识符边界逐个找真正的 `params = '…'` 赋值，跳过
/// `paramsFoo`、`my_params`、`params == 'x'` 这类假命中。
String? extractManhuahaoParams(String html) {
  var from = 0;
  while (true) {
    final idx = html.indexOf('params', from);
    if (idx < 0) return null;
    from = idx + 6;
    if (idx > 0 && _isManhuahaoJsIdentUnit(html.codeUnitAt(idx - 1))) {
      continue;
    }
    if (from < html.length && _isManhuahaoJsIdentUnit(html.codeUnitAt(from))) {
      continue;
    }
    var j = from;
    while (j < html.length && _isManhuahaoJsSpaceUnit(html.codeUnitAt(j))) {
      j++;
    }
    if (j >= html.length || html.codeUnitAt(j) != 0x3d) continue;
    j++;
    // `params == ...` / `params === ...` 不是赋值。
    if (j < html.length && html.codeUnitAt(j) == 0x3d) continue;
    while (j < html.length && _isManhuahaoJsSpaceUnit(html.codeUnitAt(j))) {
      j++;
    }
    if (j >= html.length) continue;
    final q = html[j];
    if (q != "'" && q != '"') continue;
    final buf = StringBuffer();
    for (var k = j + 1; k < html.length; k++) {
      final ch = html[k];
      if (ch == '\\') {
        if (k + 1 < html.length) {
          buf.write(ch);
          buf.write(html[k + 1]);
          k++;
        }
        continue;
      }
      if (ch == q) return buf.toString();
      buf.write(ch);
    }
    return null;
  }
}

/// 解密章节 params 并拼出图片地址列表（纯函数，便于离线测试）。
List<MangaPage> decodeManhuahaoChapterImages(
  String rawParams, {
  String expectedHost = 'www.manhuahao.com',
}) {
  final b64 = jsUnescape(rawParams).trim();
  final bytes = base64.decode(base64.normalize(b64));
  if (bytes.length <= 16 || (bytes.length - 16) % 16 != 0) {
    throw const FormatException('chapter params too short or misaligned');
  }
  final iv = bytes.sublist(0, 16);
  final data = bytes.sublist(16);
  final plain = aes128CbcDecryptPkcs7(utf8.encode(_kManhuahaoAesKey), iv, data);
  final root = jsonDecode(utf8.decode(plain));
  if (root is! Map) {
    throw const FormatException('decrypted params is not an object');
  }
  final host = (root['host'] ?? '').toString().trim();
  if (host != expectedHost) {
    throw FormatException('unexpected host: $host');
  }
  final hosts = root['images_hosts'];
  final locals = root['chapter_local_images'];
  if (hosts is! List || hosts.isEmpty || locals is! List) {
    throw const FormatException('missing image hosts or chapter images');
  }
  var prefix = hosts.first.toString().trim();
  while (prefix.endsWith('/')) {
    prefix = prefix.substring(0, prefix.length - 1);
  }
  if (prefix.isEmpty) throw const FormatException('empty image host');
  final out = <MangaPage>[];
  for (final item in locals) {
    final p = item.toString().trim();
    if (p.isEmpty) continue;
    if (p.startsWith('http')) {
      out.add(MangaPage(url: p));
    } else {
      out.add(MangaPage(url: '$prefix${p.startsWith('/') ? '' : '/'}$p'));
    }
  }
  return out;
}

/// 解析搜索结果页 HTML（纯函数，便于离线测试）。
List<MangaBrief> parseManhuahaoSearchHtml(String body) {
  final out = <MangaBrief>[];
  final seen = <String>{};
  final native = GoHtmlNative.query(body, const [
    GoQuery.allFirstAttrPriority(
      'article.comic-card',
      'a.comic-cover|h3 a',
      'href',
    ),
    GoQuery.allFirstText('article.comic-card', 'h3'),
    GoQuery.allFirstAttrPriority(
      'article.comic-card',
      'a.comic-cover|h3 a',
      'title',
    ),
    GoQuery.allFirstAttr('article.comic-card', 'img', 'src'),
    GoQuery.allFirstAttr('article.comic-card', 'img', 'data-src'),
    GoQuery.allFirstText('article.comic-card', 'p'),
  ]);
  if (native != null &&
      native.length == 6 &&
      native[0].length == native[1].length &&
      native[0].length == native[2].length &&
      native[0].length == native[3].length &&
      native[0].length == native[4].length &&
      native[0].length == native[5].length) {
    for (var i = 0; i < native[0].length; i++) {
      final href = native[0][i].trim();
      final titleElText = _clean(native[1][i]);
      var title = titleElText;
      if (title.isEmpty) title = _clean(native[2][i]);
      if (href.isEmpty || title.isEmpty) continue;
      final slug = _slugOf(href);
      if (slug.isEmpty || !seen.add(slug)) continue;
      var coverRaw = native[3][i].trim();
      if (coverRaw.isEmpty) coverRaw = native[4][i].trim();
      final latest = _clean(native[5][i])
          .replaceFirst(_kManhuahaoUpdatePrefixRe, '');
      out.add(
        MangaBrief(
          id: slug,
          title: title,
          cover: _resolve(coverRaw),
          latest: latest,
          sourceId: 'manhuahao',
          url: _resolve(href),
        ),
      );
    }
    return out;
  }
  final doc = html_parser.parse(body);
  for (final art in doc.querySelectorAll('article.comic-card')) {
    final a = art.querySelector('a.comic-cover') ?? art.querySelector('h3 a');
    final href = (a?.attributes['href'] ?? '').trim();
    final titleElText = _clean(art.querySelector('h3')?.text);
    var title = titleElText;
    if (title.isEmpty) title = _clean(a?.attributes['title']);
    if (href.isEmpty || title.isEmpty) continue;
    final slug = _slugOf(href);
    if (slug.isEmpty || !seen.add(slug)) continue;
    final img = art.querySelector('img');
    var coverRaw = img?.attributes['src']?.trim() ?? '';
    if (coverRaw.isEmpty) coverRaw = img?.attributes['data-src']?.trim() ?? '';
    final cover = _resolve(coverRaw);
    final latest = _clean(art.querySelector('p')?.text)
        .replaceFirst(_kManhuahaoUpdatePrefixRe, '');
    out.add(
      MangaBrief(
        id: slug,
        title: title,
        cover: cover,
        latest: latest,
        sourceId: 'manhuahao',
        url: _resolve(href),
      ),
    );
  }
  return out;
}

/// 解析详情页 HTML（纯函数，便于离线测试）。
MangaDetail parseManhuahaoDetailHtml(String body, MangaBrief brief) {
  final slug = brief.id.isNotEmpty ? brief.id : _slugOf(brief.url);
  final re = RegExp(
    '^/${RegExp.escape(slug)}/'
    r'(\d+)\.html$',
  );
  final raw = <({int num, String href, String name})>[];
  final seenHref = <String>{};
  late String title;
  late String cover;
  late String author;
  late String status;
  late String intro;
  final native = GoHtmlNative.query(body, const [
    GoQuery.firstText('h1'),
    GoQuery.firstAttr('.detail-cover img', 'src'),
    GoQuery.firstAttr('.detail-cover img', 'data-src'),
    GoQuery.firstNextSiblingText('dl dt', '作者', 'dd'),
    GoQuery.firstNextSiblingText('dl dt', '状态', 'dd'),
    GoQuery.firstText('.comic-content'),
    GoQuery.allAttr('div.chapter-grid a[href]', 'href'),
    GoQuery.allText('div.chapter-grid a[href]'),
  ]);
  if (native != null &&
      native.length == 8 &&
      native[6].length == native[7].length) {
    String q(int i) =>
        i < native.length && native[i].isNotEmpty ? native[i].first : '';
    String cleanNative(String s) =>
        s.replaceAll(_kManhuahaoSpaceRe, ' ').trim();
    final h1Text = cleanNative(q(0));
    title = h1Text.isNotEmpty ? h1Text : brief.title;
    var coverRaw = q(1).trim();
    if (coverRaw.isEmpty) coverRaw = q(2).trim();
    if (coverRaw.isEmpty) coverRaw = brief.cover;
    cover = _resolve(coverRaw);
    author = cleanNative(q(3));
    status = cleanNative(q(4));
    intro = cleanNative(q(5));
    final hrefs = native[6];
    final names = native[7];
    for (var i = 0; i < hrefs.length; i++) {
      final href = hrefs[i].trim();
      final m = re.firstMatch(href);
      if (m == null || !seenHref.add(href)) continue;
      final num = int.tryParse(m.group(1)!) ?? 0;
      if (num <= 0) continue;
      final name = cleanNative(names[i]);
      raw.add((num: num, href: href, name: name.isEmpty ? '第$num话' : name));
    }
  } else {
    final doc = html_parser.parse(body);
    final h1Text = _clean(doc.querySelector('h1')?.text);
    title = h1Text.isNotEmpty ? h1Text : brief.title;
    final img = doc.querySelector('.detail-cover img');
    var coverRaw = img?.attributes['src']?.trim() ?? '';
    if (coverRaw.isEmpty) coverRaw = img?.attributes['data-src']?.trim() ?? '';
    if (coverRaw.isEmpty) coverRaw = brief.cover;
    cover = _resolve(coverRaw);
    author = '';
    status = '';
    for (final dt in doc.querySelectorAll('dl dt')) {
      final key = _clean(dt.text);
      final val = _clean(dt.nextElementSibling?.text);
      if (key == '作者') author = val;
      if (key == '状态') status = val;
    }
    intro = _clean(doc.querySelector('.comic-content')?.text);
    for (final a in doc.querySelectorAll('div.chapter-grid a[href]')) {
      final href = (a.attributes['href'] ?? '').trim();
      final m = re.firstMatch(href);
      if (m == null || !seenHref.add(href)) continue;
      final num = int.tryParse(m.group(1)!) ?? 0;
      if (num <= 0) continue;
      final name = _clean(a.text);
      raw.add((num: num, href: href, name: name.isEmpty ? '第$num话' : name));
    }
  }
  raw.sort((x, y) => x.num.compareTo(y.num));
  final resolved = <({String abs, String name})>[
    for (final c in raw) (abs: _resolve(c.href), name: c.name),
  ];
  final chapters = <MangaChapter>[
    for (var i = 0; i < resolved.length; i++)
      MangaChapter(
        id: resolved[i].abs,
        name: resolved[i].name,
        url: resolved[i].abs,
        index: i,
      ),
  ];
  final latest = chapters.isNotEmpty ? chapters.last.name : brief.latest;
  final b = MangaBrief(
    id: slug,
    title: title,
    cover: cover,
    latest: latest,
    sourceId: 'manhuahao',
    url: brief.url.isNotEmpty ? brief.url : '$_kBase/$slug',
  );
  return MangaDetail(
    brief: b,
    author: author,
    intro: intro,
    status: status,
    lastChapter: latest,
    chapters: chapters,
  );
}

class ManhuahaoComicSource extends MangaSource {
  @override
  String get id => 'manhuahao';

  @override
  String get name => '漫画号';

  @override
  String get baseUrl => _kBase;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final url = Uri.https('www.manhuahao.com', '/search', {'q': kw}).toString();
    final r = await fetchHtml(url, referer: '$_kBase/');
    return parseManhuahaoSearchHtml(r.body);
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final slug = brief.id.isNotEmpty ? brief.id : _slugOf(brief.url);
    if (slug.isEmpty) {
      throw const MangaException(MangaErrorKind.parse, '漫画号条目 id 无法识别');
    }
    final url = brief.url.isNotEmpty ? brief.url : '$_kBase/$slug';
    final r = await fetchHtml(url, referer: '$_kBase/');
    final b = MangaBrief(
      id: slug,
      title: brief.title,
      cover: brief.cover,
      latest: brief.latest,
      sourceId: 'manhuahao',
      url: url,
    );
    return parseManhuahaoDetailHtml(r.body, b);
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final link = chapter.id.trim().startsWith('http')
        ? chapter.id.trim()
        : chapter.url.trim();
    final r = await fetchHtml(link, referer: '$_kBase/');
    final raw = extractManhuahaoParams(r.body);
    if (raw == null) {
      throw const MangaException(MangaErrorKind.parse, '漫画号章节页没有找到图片参数');
    }
    try {
      final pages = decodeManhuahaoChapterImages(raw);
      if (pages.isEmpty) {
        throw const MangaException(MangaErrorKind.parse, '这一话没有解析出图片');
      }
      return pages;
    } on MangaException {
      rethrow;
    } catch (e) {
      throw MangaException(MangaErrorKind.parse, '漫画号章节图片解密失败', '$e');
    }
  }
}
