/// 通用「JSON 规则图源」——对应 Mihon 的扩展 / Cimoc 的自定义图源。
///
/// 内置图源是写死解析器的 Dart 类；但用户想加新站点时不应该改代码。
/// 这个源把「搜索 / 详情 / 目录 / 图片」四步全部用 CSS 选择器描述，
/// 一段 JSON 就能注册一个新图源，导入后和内置源完全一样可搜、可看、可下载。
///
/// 规则示例（可直接粘到「漫画书城 → 导入图源」里）：
/// ```json
/// {
///   "id": "demo", "name": "示例图源", "baseUrl": "https://example.com",
///   "searchUrl": "https://example.com/search?kw={keyword}",
///   "searchItem": ".book-item",
///   "searchTitle": "a.title", "searchCover": "img@data-src|src",
///   "searchLink": "a@href",
///   "detailIntro": ".intro", "detailAuthor": ".author",
///   "detailStatus": ".status", "detailCover": "img.cover@src",
///   "chapterItem": ".chapter-list a",
///   "pageImage": "#viewer img@data-src|src"
/// }
/// ```
/// - `xxx@attr` 取子元素的属性（多个属性用 `|` 依次回退）；
/// - 不带 `@` 取子元素的文本；`@href` 取当前元素自身的属性；
/// - `{keyword}` / `{url}` 是占位符。
///
/// 章节真实链接用 base64url 编进 `cid`（字符集不含 `:`，不会破坏
/// `manga:{源}:{书}:{话}` 的虚拟地址格式），取图时再解回来。
library;

import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' show parse;

import '../../data/go_html_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';

final RegExp _kRuleTrailingSlashRe = RegExp(r'/+$');

/// 一条规则的最小必需字段。缺字段不报错，只让对应能力返回空结果。
class MangaSourceRule {
  MangaSourceRule.fromJson(Map<String, dynamic> j)
    : id = asStr(j['id']).trim(),
      name = asStr(j['name']).trim(),
      baseUrl = asStr(j['baseUrl']).trim().replaceAll(_kRuleTrailingSlashRe, ''),
      searchUrl = asStr(j['searchUrl']),
      searchItem = asStr(j['searchItem']),
      searchTitle = asStr(j['searchTitle']),
      searchCover = asStr(j['searchCover']),
      searchLink = asStr(j['searchLink']),
      detailIntro = asStr(j['detailIntro']),
      detailAuthor = asStr(j['detailAuthor']),
      detailStatus = asStr(j['detailStatus']),
      detailCover = asStr(j['detailCover']),
      chapterItem = asStr(j['chapterItem']),
      pageUrl = asStr(j['pageUrl']),
      pageImage = asStr(j['pageImage']),
      extraHeaders = {
        for (final e
            in (j['extraHeaders'] is Map
                ? (j['extraHeaders'] as Map).entries
                : const <MapEntry<String, dynamic>>[]))
          e.key.toString(): e.value.toString(),
      };

  final String id, name, baseUrl;
  final String searchUrl, searchItem, searchTitle, searchCover, searchLink;
  final String detailIntro, detailAuthor, detailStatus, detailCover;
  final String chapterItem, pageUrl, pageImage;
  final Map<String, String> extraHeaders;

  bool get valid =>
      id.isNotEmpty &&
      name.isNotEmpty &&
      baseUrl.startsWith('http') &&
      searchUrl.isNotEmpty &&
      searchItem.isNotEmpty &&
      chapterItem.isNotEmpty &&
      pageImage.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'searchUrl': searchUrl,
    'searchItem': searchItem,
    'searchTitle': searchTitle,
    'searchCover': searchCover,
    'searchLink': searchLink,
    'detailIntro': detailIntro,
    'detailAuthor': detailAuthor,
    'detailStatus': detailStatus,
    'detailCover': detailCover,
    'chapterItem': chapterItem,
    'pageUrl': pageUrl,
    'pageImage': pageImage,
    if (extraHeaders.isNotEmpty) 'extraHeaders': extraHeaders,
  };
}

/// 把任意链接编成不破坏虚拟地址格式的短 id。
String encodeLink(String url) =>
    base64Url.encode(utf8.encode(url)).replaceAll('=', '');

String decodeLink(String id) {
  try {
    final padded = id + '=' * ((4 - id.length % 4) % 4);
    return utf8.decode(base64Url.decode(padded));
  } catch (_) {
    return id; // 兼容用户手写规则里直接给数字 id 的情况
  }
}

/// 选择器 + 属性：返回第一个匹配值。
String pickValue(Element scope, String rule) {
  final r = rule.trim();
  if (r.isEmpty) return MangaSource.plain(scope.text);
  if (r.startsWith('@')) {
    return _attr(scope, r.substring(1));
  }
  final i = r.indexOf('@');
  final sel = i < 0 ? r : r.substring(0, i);
  final attrs = i < 0 ? '' : r.substring(i + 1);
  final Element? target;
  if (sel.isEmpty || sel == '.' || sel == 'self') {
    target = scope;
  } else {
    target = scope.querySelector(sel);
  }
  if (target == null) return '';
  return attrs.isEmpty ? MangaSource.plain(target.text) : _attr(target, attrs);
}

String _attr(Element e, String names) {
  for (final n in names.split('|')) {
    final v = e.attributes[n.trim().toLowerCase()];
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  return '';
}

class RuleComicSource extends MangaSource {
  RuleComicSource(this.rule);

  final MangaSourceRule rule;

  @override
  String get id => rule.id;

  @override
  String get name => rule.name;

  @override
  String get baseUrl => rule.baseUrl;

  @override
  bool get canSearch => rule.searchUrl.isNotEmpty;

  @override
  Map<String, String> headers(String pageUrl) => {
    ...super.headers(pageUrl),
    ...rule.extraHeaders,
  };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    if (!canSearch) return const [];
    final url = rule.searchUrl.replaceAll(
      '{keyword}',
      Uri.encodeComponent(keyword),
    );
    final r = await fetchHtml(url);
    return parseSearchHtml(r.body, rule);
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final link = brief.url.isNotEmpty ? brief.url : decodeLink(brief.id);
    final r = await fetchHtml(link, referer: baseUrl);
    return parseDetailHtml(r.body, rule, brief);
  }

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter ch) async {
    final link = decodeLink(ch.id);
    final url = rule.pageUrl.isEmpty
        ? link
        : rule.pageUrl
              .replaceAll('{url}', link)
              .replaceAll('{id}', detail.id)
              .replaceAll('{cid}', ch.id);
    final r = await fetchHtml(
      url,
      referer: detail.url.isNotEmpty ? detail.url : baseUrl,
    );
    return parsePageHtml(r.body, rule, url);
  }
}

/// ---------- 纯函数解析（可离线单测） ----------

/// 一条 `xxx@attr1|attr2` / `@attr` 规则拆成原生查询能用的形态。
///
/// 语义对齐 [pickValue]：`isSelf` 表示查当前元素自身（空选择器 / `.` /
/// `self` / `@attr`）；`attrs` 为空表示取文本，否则按顺序取首个非空属性。
class _RulePickSpec {
  const _RulePickSpec(this.isSelf, this.selector, this.attrs);

  final bool isSelf;
  final String selector;
  final List<String> attrs;
}

List<String> _splitRuleAttrs(String raw) {
  if (raw.isEmpty) return const <String>[];
  return raw
      .split('|')
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList(growable: false);
}

_RulePickSpec _rulePickSpec(String rule) {
  final r = rule.trim();
  if (r.startsWith('@')) {
    final attrs = _splitRuleAttrs(r.substring(1));
    // 与旧 pickValue('@') 一致：属性名空也走属性模式（恒为空串），不回退文本。
    return _RulePickSpec(true, '', attrs.isEmpty ? const [''] : attrs);
  }
  final i = r.indexOf('@');
  final rawSel = (i < 0 ? r : r.substring(0, i)).trim();
  final attrs = i < 0 ? const <String>[] : _splitRuleAttrs(r.substring(i + 1));
  final isSelf = rawSel.isEmpty || rawSel == '.' || rawSel == 'self';
  return _RulePickSpec(isSelf, isSelf ? '' : rawSel, attrs);
}

/// 通用规则搜索页原生解析；原生不可用 / 选择器不匹配任何条目 / 协议异常
/// 返回 null，由 [parseSearchHtml] 走原 DOM 实现。
List<MangaBrief>? _parseSearchNative(String html, MangaSourceRule rule) {
  final specs = <_RulePickSpec>[
    _rulePickSpec(rule.searchTitle),
    _rulePickSpec(rule.searchLink.isEmpty ? '@href' : rule.searchLink),
    _rulePickSpec(rule.searchCover),
  ];
  final qs = <GoQuery>[];
  final starts = <int>[];
  final attrCounts = <int>[];
  for (final sp in specs) {
    final inner = sp.isSelf ? '' : sp.selector;
    starts.add(qs.length);
    attrCounts.add(sp.attrs.length);
    if (sp.attrs.isEmpty) {
      qs.add(GoQuery.allFirstText(rule.searchItem, inner));
    } else {
      for (final a in sp.attrs) {
        qs.add(GoQuery.allFirstAttr(rule.searchItem, inner, a));
      }
    }
  }
  final raw = GoHtmlNative.query(html, qs);
  if (raw == null || raw.length != qs.length) return null;
  final n = raw[0].length;
  for (final arr in raw) {
    if (arr.length != n) return null;
  }
  if (n == 0) return null;

  List<String> pickAt(int idx) {
    final start = starts[idx];
    final cnt = attrCounts[idx];
    if (cnt == 0) return raw[start];
    final vals = List<String>.filled(n, '');
    for (var i = 0; i < n; i++) {
      for (var k = 0; k < cnt; k++) {
        final v = raw[start + k][i];
        if (v.isNotEmpty) {
          vals[i] = v;
          break;
        }
      }
    }
    return vals;
  }

  final titles = pickAt(0);
  final links = pickAt(1);
  final covers = pickAt(2);
  final out = <MangaBrief>[];
  final seen = <String>{};
  for (var i = 0; i < n; i++) {
    final title = titles[i];
    var link = links[i];
    if (title.isEmpty && link.isEmpty) continue;
    link = absoluteUrl(rule.baseUrl, link);
    final id = encodeLink(link.isNotEmpty ? link : title);
    if (!seen.add(id)) continue;
    final cover = absoluteUrl(rule.baseUrl, covers[i]);
    out.add(
      MangaBrief(
        id: id,
        title: title.isEmpty ? '未命名' : title,
        cover: cover,
        sourceId: rule.id,
        url: link,
      ),
    );
  }
  return out;
}

/// 通用规则详情页原生解析；不可用 / 特殊自指规则 / 协议异常返回 null 回落 DOM。
MangaDetail? _parseDetailNative(
  String html,
  MangaSourceRule rule,
  MangaBrief brief,
) {
  final qs = <GoQuery>[];
  int? authorAt;
  int? introAt;
  int? statusAt;
  final authorSel = rule.detailAuthor.trim();
  if (authorSel.isNotEmpty) {
    authorAt = qs.length;
    qs.add(GoQuery.firstText(authorSel));
  }
  final introSel = rule.detailIntro.trim();
  if (introSel.isNotEmpty) {
    introAt = qs.length;
    qs.add(GoQuery.firstText(introSel));
  }
  final statusSel = rule.detailStatus.trim();
  if (statusSel.isNotEmpty) {
    statusAt = qs.length;
    qs.add(GoQuery.firstText(statusSel));
  }

  int? coverTextAt;
  List<int> coverAttrAts = const [];
  final coverRule = rule.detailCover.trim();
  if (coverRule.isNotEmpty) {
    final sp = _rulePickSpec(coverRule);
    if (sp.isSelf) return null;
    if (sp.attrs.isEmpty) {
      coverTextAt = qs.length;
      qs.add(GoQuery.firstText(sp.selector));
    } else {
      final ats = <int>[];
      for (final a in sp.attrs) {
        ats.add(qs.length);
        qs.add(GoQuery.firstAttr(sp.selector, a));
      }
      coverAttrAts = ats;
    }
  }

  final chapterSel = rule.chapterItem.trim();
  if (chapterSel.isEmpty) return null;
  final chapterTextAt = qs.length;
  qs.add(GoQuery.allText(chapterSel));
  final chapterHrefAt = qs.length;
  qs.add(GoQuery.allAttr(chapterSel, 'href'));

  final raw = GoHtmlNative.query(html, qs);
  if (raw == null || raw.length != qs.length) return null;
  for (var i = 0; i < raw.length; i++) {
    if (i == chapterTextAt || i == chapterHrefAt) continue;
    if (raw[i].length > 1) return null;
  }
  final texts = raw[chapterTextAt];
  final hrefs = raw[chapterHrefAt];
  if (texts.length != hrefs.length || texts.isEmpty) return null;

  String firstAt(int? idx) {
    if (idx == null) return '';
    final a = raw[idx];
    return a.isEmpty ? '' : a[0];
  }

  var cover = '';
  if (coverTextAt != null) {
    cover = firstAt(coverTextAt);
  } else if (coverAttrAts.isNotEmpty) {
    for (final idx in coverAttrAts) {
      final a = raw[idx];
      if (a.isEmpty) continue;
      if (a[0].isNotEmpty) {
        cover = a[0];
        break;
      }
    }
  }

  final chapters = <MangaChapter>[];
  final seen = <String>{};
  for (var i = 0; i < texts.length; i++) {
    final name = MangaSource.plain(texts[i]);
    final rawHref = hrefs[i];
    if (rawHref.trim().isEmpty) continue;
    final link = absoluteUrl(rule.baseUrl, rawHref);
    final cid = encodeLink(link);
    if (!seen.add(cid)) continue;
    chapters.add(
      MangaChapter(
        id: cid,
        name: name.isEmpty ? '第 ${chapters.length + 1} 话' : name,
        url: 'manga:${rule.id}:${brief.id}:$cid',
        index: chapters.length,
      ),
    );
  }
  if (chapters.isEmpty) {
    throw const MangaException(
      MangaErrorKind.parse,
      '这个图源没解析出章节，请检查 chapterItem 选择器',
    );
  }
  return MangaDetail(
    brief: MangaBrief(
      id: brief.id,
      title: brief.title,
      cover: cover.isNotEmpty ? absoluteUrl(rule.baseUrl, cover) : brief.cover,
      sourceId: rule.id,
      url: brief.url,
      latest: chapters.last.name,
    ),
    author: firstAt(authorAt),
    intro: firstAt(introAt),
    status: firstAt(statusAt),
    categories: '',
    lastChapter: chapters.last.name,
    chapters: chapters,
  );
}

/// 通用规则章节页图片原生解析；不可用 / 无有效结果返回 null，由
/// [parsePageHtml] 回落原 DOM（含空结果时抛出原解析异常）。
List<MangaPage>? _parsePageNative(
  String html,
  String sel,
  String attrsRaw,
  String pageUrl,
) {
  final attrs = _splitRuleAttrs(attrsRaw);
  if (attrs.isEmpty) return null;
  final qs = <GoQuery>[
    for (final a in attrs) GoQuery.allAttr(sel, a),
    GoQuery.allAttr(sel, 'width'),
    GoQuery.allAttr(sel, 'height'),
  ];
  final raw = GoHtmlNative.query(html, qs);
  if (raw == null || raw.length != qs.length) return null;
  final n = raw[0].length;
  for (final arr in raw) {
    if (arr.length != n) return null;
  }
  if (n == 0) return null;
  final widthAt = attrs.length;
  final heightAt = widthAt + 1;
  final out = <MangaPage>[];
  final seen = <String>{};
  for (var i = 0; i < n; i++) {
    var u = '';
    for (var k = 0; k < attrs.length; k++) {
      final v = raw[k][i];
      if (v.isNotEmpty) {
        u = v;
        break;
      }
    }
    if (u.isEmpty) continue;
    u = absoluteUrl(pageUrl, u);
    if (!seen.add(u)) continue;
    out.add(
      MangaPage(
        url: u,
        width: int.tryParse(raw[widthAt][i]) ?? 0,
        height: int.tryParse(raw[heightAt][i]) ?? 0,
      ),
    );
  }
  if (out.isEmpty) return null;
  return out;
}

List<MangaBrief> parseSearchHtml(String html, MangaSourceRule rule) {
  if (html.isEmpty || rule.searchItem.isEmpty) return const [];
  final native = _parseSearchNative(html, rule);
  if (native != null) return native;
  final doc = parse(html);
  final out = <MangaBrief>[];
  final seen = <String>{};
  for (final item in doc.querySelectorAll(rule.searchItem)) {
    final title = pickValue(item, rule.searchTitle);
    var link = pickValue(
      item,
      rule.searchLink.isEmpty ? '@href' : rule.searchLink,
    );
    if (title.isEmpty && link.isEmpty) continue;
    link = absoluteUrl(rule.baseUrl, link);
    final id = encodeLink(link.isNotEmpty ? link : title);
    if (!seen.add(id)) continue;
    final cover = absoluteUrl(rule.baseUrl, pickValue(item, rule.searchCover));
    out.add(
      MangaBrief(
        id: id,
        title: title.isEmpty ? '未命名' : title,
        cover: cover,
        sourceId: rule.id,
        url: link,
      ),
    );
  }
  return out;
}

MangaDetail parseDetailHtml(
  String html,
  MangaSourceRule rule,
  MangaBrief brief,
) {
  final native = _parseDetailNative(html, rule, brief);
  if (native != null) return native;
  final doc = parse(html);
  final root = doc.body ?? doc.documentElement;
  String text(String sel) =>
      sel.isEmpty ? '' : MangaSource.plain(doc.querySelector(sel)?.text ?? '');
  String attr(String sel) =>
      (sel.isEmpty || root == null) ? '' : pickValue(root, sel);

  final chapters = <MangaChapter>[];
  final seen = <String>{};
  for (final e in doc.querySelectorAll(rule.chapterItem)) {
    final name = MangaSource.plain(e.text);
    final raw = e.attributes['href'] ?? pickValue(e, '@href');
    if (raw.trim().isEmpty) continue;
    final link = absoluteUrl(rule.baseUrl, raw);
    final cid = encodeLink(link);
    if (!seen.add(cid)) continue;
    chapters.add(
      MangaChapter(
        id: cid,
        name: name.isEmpty ? '第 ${chapters.length + 1} 话' : name,
        url: 'manga:${rule.id}:${brief.id}:$cid',
        index: chapters.length,
      ),
    );
  }
  if (chapters.isEmpty) {
    throw const MangaException(
      MangaErrorKind.parse,
      '这个图源没解析出章节，请检查 chapterItem 选择器',
    );
  }
  final cover = attr(rule.detailCover);
  return MangaDetail(
    brief: MangaBrief(
      id: brief.id,
      title: brief.title,
      cover: cover.isNotEmpty ? absoluteUrl(rule.baseUrl, cover) : brief.cover,
      sourceId: rule.id,
      url: brief.url,
      latest: chapters.last.name,
    ),
    author: text(rule.detailAuthor),
    intro: text(rule.detailIntro),
    status: text(rule.detailStatus),
    categories: '',
    lastChapter: chapters.last.name,
    chapters: chapters,
  );
}

List<MangaPage> parsePageHtml(
  String html,
  MangaSourceRule rule,
  String pageUrl,
) {
  final parts = rule.pageImage.split('@');
  final sel = parts[0].trim();
  final attrs = parts.length > 1 ? parts[1] : 'src';
  if (sel.isEmpty) return const [];
  final native = _parsePageNative(html, sel, attrs, pageUrl);
  if (native != null) return native;
  final doc = parse(html);
  final out = <MangaPage>[];
  final seen = <String>{};
  for (final e in doc.querySelectorAll(sel)) {
    var u = _attr(e, attrs);
    if (u.isEmpty) continue;
    u = absoluteUrl(pageUrl, u);
    if (!seen.add(u)) continue;
    out.add(
      MangaPage(
        url: u,
        width: int.tryParse(e.attributes['width'] ?? '') ?? 0,
        height: int.tryParse(e.attributes['height'] ?? '') ?? 0,
      ),
    );
  }
  if (out.isEmpty) {
    throw MangaException(
      MangaErrorKind.parse,
      '这一话没解析出图片，请检查 pageImage 选择器',
      pageUrl,
    );
  }
  return out;
}
