/// 腾讯动漫图源（ac.qq.com）。
///
/// 【为什么选它】本机实测：copymanga / mangabz / manhuagui 等主流站点
/// TCP 层不可达，ac.qq.com 正常 200，且搜索、详情、章节、图片 CDN
/// 都无需登录即可读取，适合本地个人学习研究。
///
/// 【参考的开源思路】
///   - Mihon：Source 接口把「搜索 / 详情 / 章节 / 页面」拆成四个独立调用；
///   - Kotatsu：解析器用纯函数，方便离线样本回归；
///   - Cimoc：每个图源一个文件、独立可插拔。
/// 本文件因此把所有规则收进 [QqRules]，把解析写成顶层纯函数，
/// 只有 [QqComicSource] 负责发请求。
///
/// 【站点反爬点（实测 2026-11-10）】
///   1. 章节页的图片地址不是明文，藏在 `var DATA = '...'`。
///      它是一段被插入了若干垃圾字符的 base64 JSON。
///   2. 同一页里另有 `window["non"+"ce"] = ...`，用两位 JS eval 常量拼出
///      一个「插入位置表」。按表倒序删掉垃圾字符 → 标准 base64 → JSON。
///      算法来自站点自己的 `ac.page.chapter.view_v2.7.0.js`（Dean Edwards
///      packer 压缩），展开后等价于下面 [decodeChapterData]。
///   3. 图片 CDN 目前不强制校验 Referer，但所有请求都带浏览器 UA +
///      章节页 Referer，站点收紧规则时也不会立刻全挂。
///
/// 仅供本地个人学习研究，请勿用于分发或商业用途。
library;

import 'dart:convert';

import '../manga_models.dart';
import '../manga_source.dart';
import '../qq_comic_native.dart';
import '../qq_decode_native.dart';
import 'js_expr.dart';

/// ---------- 站点规则集中区：改版只改这里 ----------
class QqRules {
  QqRules._();

  static const base = 'https://ac.qq.com';
  static const imageHost = 'manhua.acimg.cn';

  static String search(String keyword) =>
      '$base/Comic/searchList/search/${Uri.encodeComponent(keyword)}';

  static String detail(String comicId) => '$base/Comic/comicInfo/id/$comicId';

  static String chapter(String comicId, String cid) =>
      '$base/ComicView/index/id/$comicId/cid/$cid';

  /// 搜索结果卡片
  static final searchItem = RegExp(
    r'<li>\s*<a[^>]*class="mod_book_cover[^"]*"[^>]*>(.*?)</a>',
    dotAll: true,
  );
  static final comicIdInHref = RegExp(r'/Comic/comicInfo/id/(\d+)');

  /// 精确命中时站点会 302 到详情页，从最终地址里取 id
  static final comicIdInUrl = RegExp(r'/Comic/comicInfo/id/(\d+)');
  // 注意：Dart 的原始字符串里 \" 不会转义引号，会提前结束字符串。
  // 同时匹配单/双引号属性必须用三引号形式的 raw string。
  static final dataOriginal = RegExp(r'''data-original=['"]([^'"]+)['"]''');
  static final updateText = RegExp(r'mod_book_update[^>]*>([^<]+)<');

  /// 详情
  static final worksCover = RegExp(
    r'<div class="works-cover[^"]*">.*?<img[^>]*src="([^"]+)"',
    dotAll: true,
  );
  static final introTitle = RegExp(
    r'<h1 class="works-intro-title[^"]*">\s*<strong>([^<]+)</strong>',
  );
  static final introStatus = RegExp(
    r'class="works-intro-status"[^>]*>([^<]+)<',
  );
  static final introAuthor = RegExp(r'作者：<em[^>]*>([^<]+)');
  static final introShort = RegExp(
    r'<p class="works-intro-short[^"]*">(.*?)</p>',
    dotAll: true,
  );
  static final metaKeywords = RegExp(
    r'<meta name="Keywords" content="([^"]*)"',
    caseSensitive: false,
  );

  /// 全部章节列表（实测长篇《航海王》一页给全 1198 话，无需翻页）
  static final allChapterBlock = RegExp(
    r'<ol class="chapter-page-all[^"]*">(.*?)</ol>',
    dotAll: true,
  );
  static final anchorTag = RegExp(r'<a\b[^>]*>', dotAll: true);
  static final attrTitle = RegExp(r'''title=["']([^"']*)["']''');
  static final attrHref = RegExp(r'''href=["']([^"']*)["']''');
  static final cidInHref = RegExp(r'/cid/(\d+)');

  /// 章节页 DATA / nonce。
  /// 站点同一页会写好几个 `window["..."+"..."] = ...`，只有 key 拼成
  /// 「nonce」的那些与解码有关，且**最后一个**才是真正生效的。
  static final dataLiteral = RegExp(
    r"var\s+DATA\s*=\s*'([^']+)'",
    dotAll: true,
  );
  static final nonceAssign = RegExp(
    r'window\[([^\]]+)\]\s*=\s*(.*?);',
    dotAll: true,
  );
  static final quotedChunk = RegExp(r'''["']([^"']*)["']''');

  /// 右侧表达式的 token：eval(...) 整段优先，其次普通字符串字面量。
  /// 这样 eval 参数里的引号不会被误当成 nonce 片段。
  static final nonceToken = RegExp(
    r'''eval\((?:"([^"]*)"|'([^']*)')\)|'([^']*)'|"([^"]*)"''',
  );
  static final noncePair = RegExp(r'\d+[a-zA-Z]+');
  static final leadingDigits = RegExp(r'^\d+');
  static final simpleArith = RegExp(r'\d+|[+\-]');
  static final intDiv = RegExp(r'(\d+)\s*/\s*(\d+)');

  // decodeChapterData 兜底路径（原生不可用 / 失败时）复用的静态正则。
  static final digitsOnly = RegExp(r'\d+');
  static final nonBase64 = RegExp(r'[^A-Za-z0-9+/=]');
  static final trailingEq = RegExp(r'=+$');

  // 榜单页解析（每页扫几十条，不再每条现编）。
  static final rankItem = RegExp(
    r'<li class="mod-rank[^"]*">(.*?)</li>',
    dotAll: true,
  );
  static final rankCover = RegExp(r'''<img[^>]*src=['"]([^'"]+)['"]''');
  static final rankAuthor = RegExp(r'<dd class="text-overflow">([^<]+)</dd>');
  static final rankLatest = RegExp(r'更新到\s*<em>(\d+)</em>\s*话');
  static final gridItem = RegExp(
    r'<li>\s*<a class="mod-cover-list-thumb[^"]*"[\s\S]*?</li>',
    dotAll: true,
  );
  static final gridHref = RegExp(r'/Comic/ComicInfo/id/(\d+)');
  static final gridCover = RegExp(r'''data-original=['"]([^'"]+)['"]''');
  static final gridName = RegExp(
    r'class="mod-cover-list-name"[\s\S]{0,200}?>\s*([^<]+)</a>',
    dotAll: true,
  );
  static final gridLatest = RegExp(
    r'mod-cover-list-text">\s*([^<]*)</span>',
    dotAll: true,
  );
  static final gridTitleAttr = RegExp(r'''title="([^"]+)"''');
  static final gridTitlePrefix = RegExp(r'^腾讯动漫[-－]');
  static final keywordSplit = RegExp(r'[,，]');
}

/// ---------- 纯函数解析（可离线单测） ----------

/// 搜索结果 → 统一漫画列表。
List<MangaBrief> parseSearchResults(String html) {
  final native = QqComicNative.parseSearch(html);
  if (native != null) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final e in native) {
      final id = e.id;
      if (id.isEmpty || !seen.add(id)) continue;
      final title = e.title.trim();
      if (title.isEmpty) continue;
      out.add(
        MangaBrief(
          id: id,
          title: title,
          cover: absoluteUrl(QqRules.base, e.cover),
          latest: MangaSource.plain(e.latest),
          sourceId: 'qq',
          url: QqRules.detail(id),
        ),
      );
    }
    return out;
  }
  final out = <MangaBrief>[];
  final seen = <String>{};
  for (final m in QqRules.searchItem.allMatches(html)) {
    final tag = m.group(0) ?? '';
    final body = m.group(1) ?? '';
    final id = QqRules.comicIdInHref.firstMatch(tag)?.group(1);
    if (id == null || !seen.add(id)) continue;

    // title 在 a 标签属性里；封面在懒加载属性 data-original 里
    final title = QqRules.attrTitle.firstMatch(tag)?.group(1)?.trim() ?? '';
    if (title.isEmpty) continue;
    final cover = absoluteUrl(
      QqRules.base,
      QqRules.dataOriginal.firstMatch(body)?.group(1) ?? '',
    );
    final latest = MangaSource.plain(
      QqRules.updateText.firstMatch(body)?.group(1) ?? '',
    );
    out.add(
      MangaBrief(
        id: id,
        title: title,
        cover: cover,
        latest: latest,
        sourceId: 'qq',
        url: QqRules.detail(id),
      ),
    );
  }
  return out;
}

/// 详情页 → 详情 + 章节列表。
MangaDetail parseDetail(String html, String comicId) {
  final native = QqComicNative.parseDetail(html);
  if (native != null) {
    final title = native.title.trim();
    if (title.isEmpty) {
      throw const MangaException(MangaErrorKind.parse, '没解析出漫画详情，站点可能改版或该作品已下架');
    }
    final cover = absoluteUrl(QqRules.base, native.cover);
    final author = MangaSource.plain(native.author);
    final intro = MangaSource.plain(native.intro);
    final status = native.status.trim();
    final categories = native.keywords
        .split(QqRules.keywordSplit)
        .map((e) => e.trim())
        .where(
          (e) =>
              e.isNotEmpty &&
              !e.contains(title) &&
              !e.contains('在线阅读') &&
              !e.contains('免费') &&
              !e.contains('腾讯动漫'),
        )
        .take(4)
        .join(' · ');
    final chapters = <MangaChapter>[];
    final seenCid = <String>{};
    for (final ch in native.chapters) {
      final cid = ch.cid;
      if (cid.isEmpty || !seenCid.add(cid)) continue;
      var name = ch.title.trim();
      if (name.startsWith('$title：') || name.startsWith('$title:')) {
        name = name.substring(title.length + 1).trim();
      }
      if (name.isEmpty) name = '第 ${chapters.length + 1} 话';
      chapters.add(
        MangaChapter(
          id: cid,
          name: name,
          url: 'manga:qq:$comicId:$cid',
          index: chapters.length,
        ),
      );
    }
    return MangaDetail(
      brief: MangaBrief(
        id: comicId,
        title: title,
        cover: cover,
        sourceId: 'qq',
        url: QqRules.detail(comicId),
      ),
      author: author,
      intro: intro,
      categories: categories,
      status: status,
      lastChapter: chapters.isEmpty ? '' : chapters.last.name,
      chapters: chapters,
    );
  }
  final title = (QqRules.introTitle.firstMatch(html)?.group(1) ?? '').trim();
  if (title.isEmpty) {
    throw const MangaException(MangaErrorKind.parse, '没解析出漫画详情，站点可能改版或该作品已下架');
  }

  final cover = absoluteUrl(
    QqRules.base,
    QqRules.worksCover.firstMatch(html)?.group(1) ?? '',
  );
  final author = MangaSource.plain(
    QqRules.introAuthor.firstMatch(html)?.group(1) ?? '',
  );
  final intro = MangaSource.plain(
    QqRules.introShort.firstMatch(html)?.group(1) ?? '',
  );
  final status = (QqRules.introStatus.firstMatch(html)?.group(1) ?? '').trim();
  final keywords = QqRules.metaKeywords.firstMatch(html)?.group(1) ?? '';
  final categories = keywords
      .split(QqRules.keywordSplit)
      .map((e) => e.trim())
      .where(
        (e) =>
            e.isNotEmpty &&
            !e.contains(title) &&
            !e.contains('在线阅读') &&
            !e.contains('免费') &&
            !e.contains('腾讯动漫'),
      )
      .take(4)
      .join(' · ');

  // 章节：只取 chapter-page-all 这一个 ol，避免把「最新话」「热门推荐」混进来
  final block = QqRules.allChapterBlock.firstMatch(html)?.group(1) ?? '';
  final chapters = <MangaChapter>[];
  final seenCid = <String>{};
  for (final a in QqRules.anchorTag.allMatches(block)) {
    final tag = a.group(0) ?? '';
    final href = QqRules.attrHref.firstMatch(tag)?.group(1) ?? '';
    if (!href.contains('/ComicView/index/id/')) continue;
    final cid = QqRules.cidInHref.firstMatch(href)?.group(1);
    if (cid == null || !seenCid.add(cid)) continue;
    var name = (QqRules.attrTitle.firstMatch(tag)?.group(1) ?? '').trim();
    // title 常带「书名：」前缀，目录里显示纯章节名更清爽
    if (name.startsWith('$title：') || name.startsWith('$title:')) {
      name = name.substring(title.length + 1).trim();
    }
    if (name.isEmpty) name = '第 ${chapters.length + 1} 话';
    chapters.add(
      MangaChapter(
        id: cid,
        name: name,
        url: 'manga:qq:$comicId:$cid',
        index: chapters.length,
      ),
    );
  }

  return MangaDetail(
    brief: MangaBrief(
      id: comicId,
      title: title,
      cover: cover,
      sourceId: 'qq',
      url: QqRules.detail(comicId),
    ),
    author: author,
    intro: intro,
    categories: categories,
    status: status,
    lastChapter: chapters.isEmpty ? '' : chapters.last.name,
    chapters: chapters,
  );
}

/// 站点 JS 里 `(+eval("表达式")).toString()` 的值。
///
/// 站点每次请求都会**随机换混淆写法**，实测同一天就出现过：
/// `1 - !!document.children`、`'123'.substring(2)`、`parseInt(7/3)`、
/// `5-1+1`、`9 * 0`、`!!1*5`、`'1'.charCodeAt() - 45`、
/// `!!document.getElementsByTagName('html')`、`!!1+!1+!!2+!!2+1`、
/// `0<=3?2:1`。逐个硬编码追不上，所以交给 [JsExpr] 求值 JS 表达式子集。
///
/// 求值不了时返回空串 → 该 nonce 候选解码失败 → [decodeChapterAuto]
/// 自动换下一个候选，不会把图片数据误读成乱码。
String _evalValue(String raw) {
  final e = raw.trim();
  if (e.isEmpty) return '';
  final v = JsExpr(e).eval();
  if (v == null) return '';
  if (v is String) return v;
  if (v is bool) return v ? '1' : '0';
  if (v is num) return JsExpr.strOf(v);
  return '';
}

/// 从章节页提取所有 nonce 候选（按「最可能生效」排序：后出现的优先）。
///
/// 站点改版时常换 key 的拼法（`"non"+"ce"` / `"no" + "nce"` /
/// `"n"+"once"`）和 eval 表达式，这里不写死任何一种。
List<String> extractNonces(String html) {
  final out = <String>[];
  for (final m in QqRules.nonceAssign.allMatches(html)) {
    final key = [
      for (final q in QqRules.quotedChunk.allMatches(m.group(1) ?? ''))
        q.group(1)!,
    ].join();
    if (key.toLowerCase() != 'nonce') continue;
    final rhs = m.group(2) ?? '';
    final sb = StringBuffer();
    for (final t in QqRules.nonceToken.allMatches(rhs)) {
      final e1 = t.group(1);
      final e2 = t.group(2);
      if (e1 != null || e2 != null) {
        sb.write(_evalValue(e1 ?? e2 ?? ''));
      } else {
        sb.write(t.group(3) ?? t.group(4) ?? '');
      }
    }
    final n = sb.toString();
    if (n.isNotEmpty) out.add(n);
  }
  return out.reversed.toList();
}

/// 兼容旧调用：取最可能的那个候选。
String extractNonce(String html) {
  final list = extractNonces(html);
  return list.isEmpty ? '' : list.first;
}

/// 逐个试 nonce 候选，返回第一个能解出 JSON 的。
/// 页面里通常有 1 个干扰 nonce + 1 个真 nonce，站点以后再加干扰也不怕。
Map<String, dynamic> decodeChapterAuto(String data, List<String> nonces) {
  if (data.isEmpty) {
    throw const MangaException(MangaErrorKind.parse, '章节里没有找到图片数据，站点可能改版');
  }
  MangaException? last;
  for (final n in nonces) {
    try {
      return decodeChapterData(data, n);
    } on MangaException catch (e) {
      last = e;
    } catch (_) {
      // 单个候选失败继续试
    }
  }
  throw last ?? const MangaException(MangaErrorKind.parse, '章节数据不完整，站点可能改版');
}

/// 还原被插入垃圾字符的 base64，返回章节 JSON。
///
/// 与站点 JS 等价：对 nonce 里的每一组「数字+字母」倒序执行
/// `chars.splice(parseInt(数字) & 255, 字母个数)`，再 base64+UTF8 解码。
Map<String, dynamic> decodeChapterData(String data, String nonce) {
  if (data.isEmpty || nonce.isEmpty) {
    throw const MangaException(MangaErrorKind.parse, '章节数据不完整，站点可能改版');
  }
  // 原生先把「去垃圾 + 滤 base64 + 解码」一次算完（180KB 数据 Dart 原实现
  // 要 45~50ms），拿不到结果再走下面的纯 Dart 原路径，语义与异常不变。
  final nativeJson = QqDecodeNative.decodeJson(data, nonce);
  if (nativeJson != null) {
    try {
      final obj = jsonDecode(nativeJson);
      if (obj is! Map) {
        throw const FormatException('章节数据不是 JSON 对象');
      }
      return obj.map((k, v) => MapEntry(k.toString(), v));
    } on FormatException catch (e) {
      throw MangaException(MangaErrorKind.parse, '章节数据解码失败，站点可能换了混淆规则', '$e');
    }
  }
  final chars = data.split('');
  final pairs = [
    for (final m in QqRules.noncePair.allMatches(nonce)) m.group(0)!,
  ];
  for (final pair in pairs.reversed) {
    final num = QqRules.leadingDigits.firstMatch(pair)?.group(0) ?? '0';
    final locate = (int.tryParse(num) ?? 0) & 255;
    final letters = pair.replaceAll(QqRules.digitsOnly, '');
    if (letters.isEmpty) continue;
    final start = locate.clamp(0, chars.length);
    final end = (start + letters.length).clamp(start, chars.length);
    if (start == end) continue;
    chars.removeRange(start, end);
  }

  // 站点 JS 的 Base.decode 先过滤非 base64 字符，再按 4 字节一组解。
  // DATA 结尾可能已经自带 = 填充，必须先去掉再按长度补齐，
  // 否则会出现 "fX0===" 这种非法串（FormatException）。
  var cleaned = chars
      .join()
      .replaceAll(QqRules.nonBase64, '')
      .replaceAll(QqRules.trailingEq, '');
  final rem = cleaned.length % 4;
  // 长度模 4 余 1 是非法 base64，说明这个 nonce 删错了字符，换下一个候选
  if (rem == 1) {
    throw const MangaException(MangaErrorKind.parse, '章节数据解码失败，站点可能换了混淆规则');
  }
  final b64 = cleaned + '=' * ((4 - rem) % 4);
  try {
    final json = utf8.decode(base64.decode(b64));
    final obj = jsonDecode(json);
    if (obj is! Map) {
      throw const FormatException('章节数据不是 JSON 对象');
    }
    return obj.map((k, v) => MapEntry(k.toString(), v));
  } on FormatException catch (e) {
    throw MangaException(MangaErrorKind.parse, '章节数据解码失败，站点可能换了混淆规则', '$e');
  }
}

/// 章节 JSON → 图片地址数组（保留宽高，条漫占位用）
List<MangaPage> parsePages(Map<String, dynamic> obj) {
  final raw = obj['picture'];
  if (raw is! List) return const [];
  final out = <MangaPage>[];
  for (final e in raw) {
    if (e is! Map) continue;
    final url = absoluteUrl(QqRules.base, asStr(e['url']));
    if (url.isEmpty || !url.startsWith('http')) continue;
    out.add(
      MangaPage(url: url, width: asInt(e['width']), height: asInt(e['height'])),
    );
  }
  return out;
}

/// 榜单页 → 漫画列表。移动版 rank/index 一次给 6 个编辑推荐位，
/// 每个 `<li class="mod-rank-*">` 里带封面、书名、作者、更新话数。
List<MangaBrief> parseRanking(String html) {
  final native = QqComicNative.parseRank(html);
  if (native != null) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final e in native) {
      final id = e.id;
      if (id.isEmpty || !seen.add(id)) continue;
      final title = e.title.trim();
      if (title.isEmpty) continue;
      final pages = e.pages;
      final by = e.by.trim();
      out.add(
        MangaBrief(
          id: id,
          title: title,
          cover: absoluteUrl(QqRules.base, e.cover),
          latest: pages.isEmpty ? by : '更新至$pages话${by.isEmpty ? '' : ' · $by'}',
          sourceId: 'qq',
          url: QqRules.detail(id),
        ),
      );
    }
    return out;
  }
  final out = <MangaBrief>[];
  final seen = <String>{};
  final item = QqRules.rankItem;
  final cover = QqRules.rankCover;
  final author = QqRules.rankAuthor;
  final latest = QqRules.rankLatest;
  for (final m in item.allMatches(html)) {
    final body = m.group(1) ?? '';
    final id = QqRules.comicIdInHref.firstMatch(body)?.group(1);
    if (id == null || !seen.add(id)) continue;
    final title = QqRules.attrTitle.firstMatch(body)?.group(1)?.trim() ?? '';
    if (title.isEmpty) continue;
    final coverUrl = absoluteUrl(
      QqRules.base,
      cover.firstMatch(body)?.group(1) ?? '',
    );
    final pages = latest.firstMatch(body)?.group(1) ?? '';
    final by = author.firstMatch(body)?.group(1)?.trim() ?? '';
    out.add(
      MangaBrief(
        id: id,
        title: title,
        cover: coverUrl,
        latest: pages.isEmpty ? by : '更新至$pages话${by.isEmpty ? '' : ' · $by'}',
        sourceId: 'qq',
        url: QqRules.detail(id),
      ),
    );
  }
  return out;
}

/// 桌面版榜单页里的 `mod-cover-list` 封面网格，一次给三十多条，
/// 每条都带 id、封面、更新话数。标题在网格里会被截到 10 个字，
/// 需要完整书名时再由 [QqComicSource.ranking] 开详情页补。
List<MangaBrief> parseRankingGrid(String html) {
  final native = QqComicNative.parseRankGrid(html);
  if (native != null) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final e in native) {
      final id = e.id;
      if (id.isEmpty || !seen.add(id)) continue;
      var title = e.name.trim();
      if (title.isEmpty) {
        title = e.titleAttr.replaceFirst(QqRules.gridTitlePrefix, '').trim();
      }
      if (title.isEmpty) continue;
      out.add(
        MangaBrief(
          id: id,
          title: title,
          cover: absoluteUrl(QqRules.base, e.cover),
          latest: e.latest.trim(),
          sourceId: 'qq',
          url: QqRules.detail(id),
        ),
      );
    }
    return out;
  }
  final out = <MangaBrief>[];
  final seen = <String>{};
  final item = QqRules.gridItem;
  final href = QqRules.gridHref;
  final cover = QqRules.gridCover;
  final name = QqRules.gridName;
  final latest = QqRules.gridLatest;
  final titleAttr = QqRules.gridTitleAttr;
  for (final m in item.allMatches(html)) {
    final body = m.group(0) ?? '';
    final id = href.firstMatch(body)?.group(1);
    if (id == null || !seen.add(id)) continue;
    var title = (name.firstMatch(body)?.group(1) ?? '').trim();
    if (title.isEmpty) {
      title = (titleAttr.firstMatch(body)?.group(1) ?? '')
          .replaceFirst(QqRules.gridTitlePrefix, '')
          .trim();
    }
    if (title.isEmpty) continue;
    final coverUrl = absoluteUrl(
      QqRules.base,
      cover.firstMatch(body)?.group(1) ?? '',
    );
    final update = (latest.firstMatch(body)?.group(1) ?? '').trim();
    out.add(
      MangaBrief(
        id: id,
        title: title,
        cover: coverUrl,
        latest: update,
        sourceId: 'qq',
        url: QqRules.detail(id),
      ),
    );
  }
  return out;
}

class QqComicSource extends MangaSource {
  @override
  String get id => 'qq';

  @override
  String get name => '腾讯动漫';

  @override
  String get baseUrl => QqRules.base;

  @override
  Map<String, String> headers(String pageUrl) => {
    ...super.headers(pageUrl),
    // 章节页要带详情页 Referer，图片 CDN 要带章节页 Referer，
    // 这里统一给站点根域，已足够通过现有校验
    'Referer': pageUrl.startsWith(QqRules.imageHost) ? pageUrl : QqRules.base,
  };

  /// 图片 CDN 的 Referer 精确到章节页（本机实测通过）。
  /// 虚拟章节地址 `manga:qq:{漫画id}:{话id}` 里能还原出这两个 id。
  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) {
    final parts = chapterUrl.split(':');
    final referer = (parts.length == 4 && parts[0] == 'manga')
        ? QqRules.chapter(parts[2], parts[3])
        : QqRules.base;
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
    final r = await fetchHtml(QqRules.search(kw));
    var list = parseSearchResults(r.body);

    // 站点对「书名精确命中」会直接 302 到详情页，此时列表为空。
    // 把详情页当成唯一搜索结果，用户点进去仍能看到完整目录。
    if (list.isEmpty) {
      final id = QqRules.comicIdInUrl.firstMatch(r.finalUrl)?.group(1);
      if (id != null) {
        String title = kw;
        String cover = '';
        try {
          final d = parseDetail(r.body, id);
          title = d.title;
          cover = d.cover;
        } catch (_) {
          // 重定向后不是详情页也没关系，detail() 会再抓一次补齐
        }
        list = [
          MangaBrief(
            id: id,
            title: title,
            cover: cover,
            sourceId: 'qq',
            url: QqRules.detail(id),
          ),
        ];
      }
    }
    if (list.isEmpty) {
      throw const MangaException(MangaErrorKind.notFound, '没有搜到结果，换个关键词试试');
    }
    return list;
  }

  @override
  Future<List<MangaBrief>> ranking() async {
    final out = <MangaBrief>[];
    final seen = <String>{};

    void add(MangaBrief b) {
      if (b.id.isEmpty || !seen.add(b.id)) return;
      out.add(b);
    }

    // 移动版首页的编辑推荐位，带封面和更新话数。
    try {
      final r = await fetchHtml('https://m.ac.qq.com/rank/index');
      for (final b in parseRanking(r.body)) {
        add(b);
      }
    } catch (_) {}

    // 桌面版四个榜单的封面网格，一次能凑 80+ 条候选；标题可能被截到
    // 10 个字，这里先不逐本开详情，等仓库选出 16 本再补。
    const types = ['top', 'male', 'female', 'new'];
    final grids = await Future.wait([for (final t in types) _gridOf(t)]);
    for (final list in grids) {
      for (final b in list) {
        add(b);
      }
    }
    return out;
  }

  Future<List<MangaBrief>> _gridOf(String type) async {
    try {
      final r = await fetchHtml(
        'https://m.ac.qq.com/Rank/comicRank/type/$type',
        timeout: const Duration(seconds: 20),
      );
      return parseRankingGrid(r.body);
    } catch (_) {
      return const [];
    }
  }

  /// 给仓库选中的 16 本补完整书名 / 封面，4 本一批，避免并发过高。
  Future<List<MangaBrief>> enrich(List<MangaBrief> briefs) async {
    final out = <MangaBrief>[];
    for (var i = 0; i < briefs.length; i += 4) {
      final batch = briefs.sublist(
        i,
        i + 4 > briefs.length ? briefs.length : i + 4,
      );
      out.addAll(await Future.wait(batch.map(_withFullTitle)));
    }
    return out;
  }

  /// 榜单网格把书名截到 10 个字，开详情页拿完整书名和封面。
  Future<MangaBrief> _withFullTitle(MangaBrief b) async {
    try {
      final html = (await fetchHtml(
        QqRules.detail(b.id),
        timeout: const Duration(seconds: 20),
      )).body;
      final title = (QqRules.introTitle.firstMatch(html)?.group(1) ?? '')
          .trim();
      final cover = (QqRules.worksCover.firstMatch(html)?.group(1) ?? '')
          .trim();
      final latest = (QqRules.updateText.firstMatch(html)?.group(1) ?? '')
          .trim();
      return MangaBrief(
        id: b.id,
        title: title.isEmpty ? b.title : title,
        cover: cover.isEmpty ? b.cover : absoluteUrl(QqRules.base, cover),
        latest: latest.isEmpty ? b.latest : latest,
        sourceId: 'qq',
        url: QqRules.detail(b.id),
      );
    } catch (_) {
      return b;
    }
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final html = (await fetchHtml(QqRules.detail(brief.id))).body;
    return parseDetail(html, brief.id).copyCoverFrom(brief);
  }

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter ch) async {
    final url = QqRules.chapter(detail.id, ch.id);
    MangaException? last;
    // 站点每次请求都会重新随机化 DATA / nonce / eval 表达式。
    // 万一碰到求值器还没覆盖的写法，换一份页面通常就能解出来，
    // 比直接把「站点改版」甩给用户更实用。
    for (var attempt = 0; attempt < 3; attempt++) {
      final html = (await fetchHtml(url, referer: detail.url)).body;
      // 批 111：整页找 `var DATA = '...'` 由 Rust 单遍扫描；旧 so / 非 Android
      // 返回 null 时回落原正则，语义不变。
      final data =
          QqComicNative.chapterData(html) ??
          QqRules.dataLiteral.firstMatch(html)?.group(1) ??
          '';
      try {
        final obj = decodeChapterAuto(data, extractNonces(html));
        final list = parsePages(obj);
        if (list.isEmpty) {
          throw const MangaException(
            MangaErrorKind.parse,
            '这一话没有取到图片，可能是付费章节或站点限制',
          );
        }
        return list;
      } on MangaException catch (e) {
        last = e;
        if (attempt == 2) break;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    throw last ?? const MangaException(MangaErrorKind.parse, '章节数据解码失败，站点可能改版');
  }
}

extension on MangaDetail {
  /// 搜索页拿到的封面更清晰（/420），详情页也给了就用详情页的，
  /// 详情页没给则保留搜索结果里的，避免列表有图、详情无图。
  MangaDetail copyCoverFrom(MangaBrief brief) {
    if (this.brief.cover.isNotEmpty) return this;
    return MangaDetail(
      brief: MangaBrief(
        id: brief.id,
        title: brief.title,
        cover: brief.cover,
        sourceId: brief.sourceId,
        url: brief.url,
        latest: brief.latest,
      ),
      author: author,
      intro: intro,
      categories: categories,
      status: status,
      lastChapter: lastChapter,
      chapters: chapters,
    );
  }
}
