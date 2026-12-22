/// 漫画柜（manhuagui.com）图源。
///
/// 链路按 Yukina v2.4.1 规格实现（本机到该站网络不通，解析函数全部离线单测）：
///   1. 搜索 `/s/{term}_p{page}.html` → `a[href^="/comic/数字/"]`；
///   2. 详情 `/comic/{id}/` → 只认 class 含 `status0` 的 `{id}/{章节}.html`
///      链接（兼容旧的 `{id}{章节}.html`；`status0` 是可读章节标记，缺它会把付费章也列出来）；
///   3. 章节页的 `}('payload', radix, count, 'dict'...` 用字典还原成 JSON，
///      图片 = `https://i.hamreus.com` + path + urlEncode(files[i]) + `?e=&m=`。
///
/// 字典可能是明文 `|` 分隔，也可能是 LZ-string（后面紧跟 `[` 时）。
/// 这里不执行站点 JS，只做纯字符串还原。
///
/// 仅供本地个人学习研究。
library;

import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' show parse;

import '../../data/go_html_native.dart';
import '../manhuagui_packer_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'rule_comic_source.dart' show decodeLink, encodeLink;

final RegExp _kMhgSearchHrefRe = RegExp(r'^/?comic/(\d+)/?');
final RegExp _kMhgChapterNoRe = RegExp(r'(\d+)');
final RegExp _kMhgPackerRe = RegExp(
  "\\}\\s*\\(\\s*'([^']*)'\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*'([^']*)'",
);
final RegExp _kMhgLzDictRe = RegExp(r'^\s*\[');
final RegExp _kMhgTokenRe = RegExp(r'\b[0-9A-Za-z]+\b');

const String _kMhgAlphabet =
    '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

/// 字符码 → alphabet 下标查找表（ASCII 128 项），避免每个 token 字符
/// `alphabet.indexOf(1 字符子串)` 的线性扫描 + 分配。
final List<int> _kMhgAlphabetIdx = () {
  final t = List<int>.filled(128, -1);
  for (var i = 0; i < _kMhgAlphabet.length; i++) {
    t[_kMhgAlphabet.codeUnitAt(i)] = i;
  }
  return t;
}();

/// LZ-string 输入字符码 → 6bit 值查找表（`=` 映射 64，非法字符 -1）。
final List<int> _kMhgLzKeyIdx = () {
  const key =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
  final t = List<int>.filled(128, -1);
  for (var i = 0; i < key.length; i++) {
    t[key.codeUnitAt(i)] = i;
  }
  return t;
}();

class ManhuaguiComicSource extends MangaSource {
  static const base = 'https://www.manhuagui.com';
  static const imgHost = 'https://i.hamreus.com';

  @override
  String get id => 'manhuagui';

  @override
  String get name => '漫画柜 · 中文';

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
        ? '$base/list/view_p1.html'
        : '$base/s/${Uri.encodeComponent(q)}_p1.html';
    final r = await fetchHtml(url);
    return parseSearch(r.body);
  }

  static List<MangaBrief> parseSearch(String html) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr('a[href]', 'href'),
      GoQuery.allAttr('a[href]', 'title'),
      GoQuery.allText('a[href]'),
      GoQuery.allFirstAttr('a[href]', 'img', 'data-src'),
      GoQuery.allFirstAttr('a[href]', 'img', 'data-original'),
      GoQuery.allFirstAttr('a[href]', 'img', 'src'),
    ]);
    if (native != null &&
        native.length == 6 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length &&
        native[0].length == native[3].length &&
        native[0].length == native[4].length &&
        native[0].length == native[5].length) {
      final hrefs = native[0];
      final titles = native[1];
      final texts = native[2];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i].replaceAll(r'\', '');
        final m = _kMhgSearchHrefRe.firstMatch(href);
        if (m == null || !seen.add(m.group(1)!)) continue;
        final attrTitle = titles[i].trim();
        final title = attrTitle.isNotEmpty ? attrTitle : texts[i].trim();
        if (title.isEmpty) continue;
        var rawCover = native[3][i];
        if (rawCover.isEmpty) rawCover = native[4][i];
        if (rawCover.isEmpty) rawCover = native[5][i];
        out.add(
          MangaBrief(
            id: m.group(1)!,
            title: title,
            cover: absoluteUrl(base, rawCover),
            sourceId: 'manhuagui',
            url: '$base/comic/${m.group(1)}/',
          ),
        );
      }
      return out;
    }
    final doc = parse(html);
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = (a.attributes['href'] ?? '').replaceAll(r'\', '');
      final m = _kMhgSearchHrefRe.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final attrTitle = a.attributes['title']?.trim() ?? '';
      final title = attrTitle.isNotEmpty ? attrTitle : MangaSource.plain(a.text);
      if (title.isEmpty) continue;
      final img = a.querySelector('img');
      var rawCover = img?.attributes['data-src']?.trim() ?? '';
      if (rawCover.isEmpty) rawCover = img?.attributes['data-original']?.trim() ?? '';
      if (rawCover.isEmpty) rawCover = img?.attributes['src']?.trim() ?? '';
      out.add(
        MangaBrief(
          id: m.group(1)!,
          title: title,
          cover: absoluteUrl(base, rawCover),
          sourceId: 'manhuagui',
          url: '$base/comic/${m.group(1)}/',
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

  static const String _kStatusLinkSelector =
      'a[href][class*="status0"], *[class*="status0"] > a[href]';

  static MangaDetail parseDetail(String html, MangaBrief brief) {
    // 同一本书的 id 固定：章节匹配正则只编一次，不再每个 <a> 现编一次。
    final chapterHrefRe = RegExp(
      r'^/?comic/' + RegExp.escape(brief.id) + r'/?(\d+)\.html',
    );
    final items = <({String id, String name, String url, int no})>[];
    final seen = <String>{};
    final native = GoHtmlNative.query(html, const [
      GoQuery.allAttr(_kStatusLinkSelector, 'href'),
      GoQuery.allText(_kStatusLinkSelector),
      GoQuery.firstText('#intro, .comic-info .intro'),
      GoQuery.allText('li, dt, span'),
    ]);
    String intro = '';
    String author = '';
    String categories = '';
    String status = '';
    if (native != null &&
        native.length == 4 &&
        native[0].length == native[1].length) {
      final hrefs = native[0];
      final texts = native[1];
      for (var i = 0; i < hrefs.length; i++) {
        final href = hrefs[i].replaceAll(r'\', '');
        final m = chapterHrefRe.firstMatch(href);
        if (m == null || !seen.add(href)) continue;
        final name = texts[i].trim();
        if (name.isEmpty) continue;
        final link = absoluteUrl(base, href);
        items.add((
          id: encodeLink(link),
          name: name,
          url: 'manga:manhuagui:${brief.id}:${encodeLink(link)}',
          no: _chapterNo(name),
        ));
      }
      intro = native[2].isEmpty ? '' : native[2].first.trim();
      final labels = native[3];
      String label(String key) {
        final colon = key.length + 1;
        for (final t in labels) {
          if (t.startsWith('$key：') || t.startsWith('$key:')) {
            return t.length > colon ? t.substring(colon).trim() : '';
          }
        }
        return '';
      }
      author = label('作者');
      categories = label('类别');
      status = label('状态');
    } else {
      final doc = parse(html);
      for (final a in doc.querySelectorAll('a[href]')) {
        final cls =
            '${a.attributes['class'] ?? ''} ${a.parent?.attributes['class'] ?? ''}';
        if (!cls.contains('status0')) continue;
        final href = (a.attributes['href'] ?? '').replaceAll(r'\', '');
        final m = chapterHrefRe.firstMatch(href);
        if (m == null || !seen.add(href)) continue;
        final name = MangaSource.plain(a.text);
        if (name.isEmpty) continue;
        final link = absoluteUrl(base, href);
        items.add((
          id: encodeLink(link),
          name: name,
          url: 'manga:manhuagui:${brief.id}:${encodeLink(link)}',
          no: _chapterNo(name),
        ));
      }
      final introEl = doc.querySelector('#intro, .comic-info .intro');
      intro = introEl == null ? '' : MangaSource.plain(introEl.text);
      author = _label(doc, '作者');
      categories = _label(doc, '类别');
      status = _label(doc, '状态');
    }
    // 按标题数字升序（第 1 话在前）。章号在解析时算好，比较器只比 int：
    // 旧实现在 sort 比较器里现编 RegExp（800 章 1.6 万次比较 × 2），
    // 排序后还整表重建了一遍 MangaChapter 以重排 index。
    items.sort((a, b) => a.no.compareTo(b.no));
    final chapters = <MangaChapter>[
      for (var i = 0; i < items.length; i++)
        MangaChapter(
          id: items[i].id,
          name: items[i].name,
          url: items[i].url,
          index: i,
        ),
    ];
    return MangaDetail(
      brief: brief,
      intro: intro,
      author: author,
      categories: categories,
      status: status,
      chapters: chapters,
      lastChapter: chapters.isEmpty ? '' : chapters.last.name,
    );
  }

  static int _chapterNo(String name) {
    final m = _kMhgChapterNoRe.firstMatch(name);
    return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
  }

  static String _label(Document doc, String key) {
    for (final el in doc.querySelectorAll('li, dt, span')) {
      final t = MangaSource.plain(el.text);
      if (t.startsWith('$key：') || t.startsWith('$key:')) {
        return t.substring(key.length + 1).trim();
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

  /// packer 展开：把 payload 里的 base-[radix] token 换成字典词。
  /// 独立出来是为了离线单测这条链 —— 站点不通时也能验证解码顺序。
  static String expandPacker(String payload, List<String> words, int radix) {
    if (payload.length >= MhgPackerNative.minChars) {
      final native = MhgPackerNative.expand(payload, words.join('|'), radix);
      if (native != null) return native;
    }
    return _expandPackerDart(payload, words, radix);
  }

  static String _expandPackerDart(
    String payload,
    List<String> words,
    int radix,
  ) {
    return payload.replaceAllMapped(_kMhgTokenRe, (hit) {
      final token = hit.group(0)!;
      final idx = _radixParse(token, radix);
      if (idx == null || idx < 0 || idx >= words.length || words[idx].isEmpty) {
        return token;
      }
      return words[idx];
    });
  }

  /// 字典还原。返回 `null` = 页面里没有可识别的 packer 段（站点改版/付费章）。
  static Map<String, dynamic>? decodeCookie(String html) {
    final m = _kMhgPackerRe.firstMatch(html);
    if (m == null) return null;
    // 匹配位置后 200 字符内以 `[` 开头 → dict 是 LZ-string 压缩串
    final tail = html.substring(m.end, (m.end + 200).clamp(0, html.length));
    return _decodeCookieParts(
      m.group(1)!,
      m.group(2)!,
      m.group(3)!,
      m.group(4)!,
      _kMhgLzDictRe.hasMatch(tail),
    );
  }

  static Map<String, dynamic>? _decodeCookieParts(
    String payload,
    String radixText,
    String countText,
    String dictRaw,
    bool dictIsLz,
  ) {
    final radix = int.tryParse(radixText) ?? 0;
    final count = int.tryParse(countText) ?? 0;
    if (radix < 2 || radix > 62 || count <= 0 || count > 10000) return null;
    final dict = dictIsLz ? lzStringDecompress(dictRaw) : dictRaw;
    final words = dict.split('|');
    if (words.length < count) return null;
    var out =
        MhgPackerNative.expand(payload, dict, radix) ??
        _expandPackerDart(payload, words, radix);
    final brace = out.indexOf('{');
    if (brace < 0) return null;
    out = out.substring(brace);
    // packer 展开后常常是 `{"files":[...],...}` 后面跟无关脚本，
    // 用一个「括号配平」的扫描取出完整 JSON 对象。
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (var i = 0; i < out.length; i++) {
      final c = out.codeUnitAt(i);
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (c == 0x5C) {
          esc = true;
        } else if (c == 0x22) {
          inStr = false;
        }
        continue;
      }
      if (c == 0x22) inStr = true;
      if (c == 0x7B) depth++;
      if (c == 0x7D) {
        depth--;
        if (depth == 0) {
          try {
            final j = jsonDecode(out.substring(0, i + 1));
            return j is Map ? j.cast<String, dynamic>() : null;
          } catch (_) {
            return null;
          }
        }
      }
    }
    return null;
  }

  static int? _radixParse(String s, int radix) {
    var n = 0;
    for (var i = 0; i < s.length; i++) {
      final u = s.codeUnitAt(i);
      final idx = u < 128 ? _kMhgAlphabetIdx[u] : -1;
      if (idx < 0 || idx >= radix) return null;
      n = n * radix + idx;
    }
    return n;
  }

  static List<MangaPage> parsePages(String html) {
    final j = decodeCookie(html);
    if (j == null) {
      throw const MangaException(
        MangaErrorKind.parse,
        '漫画柜章节页取图数据无法还原，可能是站点改版或付费章节',
      );
    }
    final path = (j['path'] ?? '').toString();
    final files = j['files'];
    final sl = asMap(j['sl']);
    final e = asStr(sl['e']);
    final m = asStr(sl['m']);
    if (files is! List || files.isEmpty) {
      throw const MangaException(MangaErrorKind.parse, '漫画柜章节没有可读取的页');
    }
    return [
      for (final f in files)
        MangaPage(
          url: '$imgHost$path${Uri.encodeComponent(asStr(f))}?e=$e&m=$m',
        ),
    ];
  }

  /// LZ-string（base64 变体）解压的极简实现。只覆盖 Yukina 规格里字典串用到的
  /// 两条指令：普通字符与 back-reference；不认识的指令返回空串由调用方报错。
  static String lzStringDecompress(String input) {
    final out = <String>[];
    var val = input;
    var resetValue = 0;
    var dic = <String>[];
    var enlargeIn = 4;
    // 原版 lz-string 的 `dictSize` 在**解码**路径只自增、从不读，这里照旧
    // 不保留（少一个每次解码都会写的无用变量）。
    var numBits = 3;
    var entry = '';
    var i = 0;
    var c = '';
    var w = '';
    var bits = 0;
    int read() {
      if (i >= val.length) return -1;
      final cu = val.codeUnitAt(i);
      i++;
      return cu < 128 ? _kMhgLzKeyIdx[cu] : -1;
    }

    void next() {
      if (resetValue > 0) {
        for (var k = 0; k < 3; k++) {
          final b = read();
          if (b < 0) return;
          bits = (bits << 6) | b;
        }
        val = String.fromCharCodes([
          (bits >> 16) & 0xFF,
          (bits >> 8) & 0xFF,
          bits & 0xFF,
        ]);
        bits = 0;
        resetValue = 0;
      }
    }

    while (i < val.length) {
      next();
      final b = read();
      if (b < 0) break;
      if (b == 0 || b == 1) {
        final ch = read();
        if (ch < 0) return '';
        c = String.fromCharCode(ch);
        dic.add(c);
        out.add(c);
      } else if (b == 2) {
        break;
      } else {
        final cc = b - enlargeIn;
        if (cc >= 0 && cc < dic.length) {
          entry = dic[cc];
        } else if (cc == dic.length && w.isNotEmpty) {
          entry = w + w[0];
        } else {
          return '';
        }
        out.add(entry);
        dic.add(w + entry[0]);
        enlargeIn--;
        if (enlargeIn == 0) {
          enlargeIn = 1 << numBits;
          numBits++;
        }
        w = entry;
      }
    }
    return out.join();
  }
}
