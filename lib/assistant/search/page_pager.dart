/// 翻页识别：**正文页的「下一页」** 与 **目录页的分页**。
///
/// 【为什么单独一个文件】
/// 这两件事看着像，判据却几乎相反：
///   · 正文页的「下一页」是**同一章的后半段**，必须与当前页同模板、页码 +1；
///   · 目录页的「下一页」是**下一批章节**，可以是一串页码（`2 3 4 … 60`），
///     也可以只有一个「下一页」链。
/// 混在一起写最容易出的错是：把「下一章」当成「下一页」抓进来 —— 结果一章
/// 正文里塞着下一章开头，读者看到重复剧情；或者反过来，把目录第 2 页当正文
/// 抓，抽出一堆章节标题当正文。
///
/// 【判据：同模板 + 页码相邻】
/// 光看链接文字不够（大量站写「下一页」用于**下一章**）。所以再加两条硬条件：
///   1. **同模板**：把 path 里的数字与 `_ - .` 全部剃掉后必须完全一致
///      （`/1/12345.html` 与 `/1/12345_2.html` → 都是 `/` + `html`）；
///   2. **页码相邻**：从 URL 里取出页码（query 的 `page/p/pn` 优先，否则取
///      path 最后一组数字），后一页必须恰好等于前一页 +1。
/// 两条都过才认。跳跃的（`_2` → `_5`）一律拒绝 —— 那不是翻页，是跳章。
library;

import 'package:html/dom.dart' show Document;
import 'package:html/parser.dart' as html_parser;

import 'page_links_native.dart';
import 'page_toc_native.dart';

/// 目录页的分页方案。
class TocPagePlan {
  const TocPagePlan({
    required this.pages,
    required this.mode,
    this.totalPages = 0,
  });

  /// 首页**之后**还要抓的页地址，按页码升序。
  final List<String> pages;

  /// `page-links`：一次给全（`2 3 4 …`）；`next-link`：只能顺着一页页走；
  /// `range-links`：按「1-100章 / 101-200章」区间给；`none`：没有分页。
  final String mode;

  /// 页面**自报**的总页数（含首页），`0` 表示页面没给线索。
  ///
  /// 只有 `1/6`、`共6页`、`第1/6页` 这类明确写法才算数 —— 认不全页数时宁可为 0，
  /// 因为调用方会拿它去拼页码地址，猜错了就是一堆 404。
  final int totalPages;

  bool get isPaged => pages.isNotEmpty;

  static const TocPagePlan none = TocPagePlan(pages: [], mode: 'none');
}

/// 正文页里找「这一章的后半段」。
///
/// 返回 `null` 表示这页已经是整章（绝大多数站）。返回非空时，调用方应继续抓
/// 并把正文拼在后面。
///
/// [currentUrl] 必须是**这一页实际所在的地址**（跟随重定向之后的），否则同模板
/// 判定会失效。
String? findContentNextPage(String html, {required String currentUrl}) {
  final filtered = PageNextNative.links(html);
  if (filtered != null) {
    final links = <PageLinkInfo>[];
    final anchors = <PageLinkInfo>[];
    for (final l in filtered) {
      if (l.isAnchor) {
        anchors.add(l);
      } else {
        links.add(l);
      }
    }
    return _findContentNextPageFromLinks(
      links,
      anchors,
      html: html,
      currentUrl: currentUrl,
    );
  }
  final native = PageLinksNative.links(html);
  if (native != null) {
    final links = <PageLinkInfo>[];
    final anchors = <PageLinkInfo>[];
    for (final l in native) {
      if (l.isAnchor) {
        anchors.add(l);
      } else {
        links.add(l);
      }
    }
    return _findContentNextPageFromLinks(
      links,
      anchors,
      html: html,
      currentUrl: currentUrl,
    );
  }

  final root = html_parser.parse(html);
  for (final sel in const ['script', 'style', 'noscript']) {
    for (final n in root.querySelectorAll(sel)) {
      n.remove();
    }
  }
  final links = <PageLinkInfo>[
    for (final l in root.querySelectorAll('link[rel]'))
      PageLinkInfo(
        isAnchor: false,
        href: l.attributes['href'] ?? '',
        rel: l.attributes['rel'] ?? '',
        text: '',
      ),
  ];
  final anchors = <PageLinkInfo>[
    for (final a in root.querySelectorAll('a[href]'))
      PageLinkInfo(
        isAnchor: true,
        href: a.attributes['href'] ?? '',
        rel: a.attributes['rel'] ?? '',
        text: a.text,
      ),
  ];
  return _findContentNextPageFromLinks(
    links,
    anchors,
    html: html,
    currentUrl: currentUrl,
  );
}

String? _findContentNextPageFromLinks(
  List<PageLinkInfo> links,
  List<PageLinkInfo> anchors, {
  required String html,
  required String currentUrl,
}) {
  final cur = Uri.tryParse(currentUrl);
  if (cur == null) return null;
  final curPage = _pageNumber(cur);
  bool? hasMultiPage;

  // `<link rel="next">` 比可见链接更可信（作者显式声明），先看它。
  for (final l in links) {
    final rel = l.rel.toLowerCase();
    if (!rel.contains('next')) continue;
    final url = _abs(currentUrl, l.href);
    if (url.isEmpty) continue;
    if (_acceptNext(url, currentUrl, curPage, requireText: false)) return url;
  }

  for (final a in anchors) {
    final href = a.href.trim();
    if (href.isEmpty ||
        href.startsWith('javascript:') ||
        href.startsWith('#')) {
      continue;
    }
    final text = _flat(a.text);
    final rel = a.rel.toLowerCase();
    final looksPage = _nextText.hasMatch(text);
    final hasChapterWord = _chapterWords.hasMatch(text);
    final looksNext = looksPage || rel.contains('next') || hasChapterWord;
    if (!looksNext) continue;
    final url = _abs(currentUrl, href);
    if (url.isEmpty) continue;

    // 【v1.26.100】一大票笔趣阁模板（biqu5200 / tshu8 / hunhun / zzdushu /
    // dtxsw / ygzww / kuuai / 7kbook / xsabc …）把**同章分页**的链接也写成
    // 「下一章」，但它的 href 是同一文件的 `_2.html` / `_3.html`（不是下一章的
    // `448301.html`）。旧实现只认 `_nextText`（下一页/下页/箭头）作候选，纯
    // 「下一章」连候选都进不来，于是只抓到第 (1/N) 页的页脚 —— 一章 1331 字。
    //
    // 但「下一章」不能一概当翻页：真·下一章要么是章号 +1（`448300.html` →
    // `448301.html`），要么直接指回目录。两条安全闸门同时成立才认：
    //   1) 页面明确标注「第 (x/y) 页」且 y>1（正文确实被拆成多页）；
    //   2) href 是**同一文件的 `_N` 后缀页序**（`_2 → _3`），不是章号 +1。
    // 任一不满足就当它是真的换章 —— 交给 findNextChapterLink，绝不拼进本章。
    if (hasChapterWord && !looksPage && !rel.contains('next')) {
      // 这种「下一章」只可能是同文件 `_N` 后缀页序（suffixOnly），
      // href 连 `_N` 都没有时 [_acceptNext] 必拒：先便宜跳过，
      // 别让几十条推荐「第N章」逐条走同模板/页码解析，也别为它们整页找多页标记。
      if (_suffixPage(_parse(url).path) == null) continue;
      if (!(hasMultiPage ??= _hasMultiPageMarker(html))) continue;
      if (_acceptNext(
        url,
        currentUrl,
        curPage,
        requireText: true,
        suffixOnly: true,
      )) {
        return url;
      }
      continue;
    }
    if (_acceptNext(url, currentUrl, curPage, requireText: true)) return url;
  }
  return null;
}

/// 正文页里找**下一章**在哪。
///
/// 【为什么要这个】目录页不一定给全。有的站把目录做成滚动加载、只渲染前
/// 几十条（真站反例：SF 的 `MainIndex/` 只给 63 章，实际 809 章），目录页
/// 源码里根本找不到剩下 700 章的入口 —— 但**正文页**上每一章都有一个
/// 「下一章」。抓住这条相邻关系，从目录的最后一章开始往下串，就能把整本
/// 串出来。这是目录之外的**第二条路**，不依赖任何站点结构。
///
/// 【和 [findContentNextPage] 的分工】两者判据相反，不能混：
///   · 「下一页 / 下页」是同一章的后半段 → 拼进本章正文；
///   · 「下一章 / 下回 / 下一篇」是另一章 → 当作新的目录条目。
/// 出现「章回节話话篇集卷」这些字的一律走这里，绝不拼进正文。
///
/// 返回 `null` 表示这页没有「下一章」（通常是全书最后一章）。
String? findNextChapterLink(String html, {required String currentUrl}) {
  final native = PageLinksNative.links(html);
  if (native != null) {
    return _findNextChapterLinkFromAnchors([
      for (final l in native)
        if (l.isAnchor) l,
    ], currentUrl: currentUrl);
  }

  final root = html_parser.parse(html);
  for (final sel in const ['script', 'style', 'noscript']) {
    for (final n in root.querySelectorAll(sel)) {
      n.remove();
    }
  }
  return _findNextChapterLinkFromAnchors([
    for (final a in root.querySelectorAll('a[href]'))
      PageLinkInfo(
        isAnchor: true,
        href: a.attributes['href'] ?? '',
        rel: a.attributes['rel'] ?? '',
        text: a.text,
      ),
  ], currentUrl: currentUrl);
}

String? _findNextChapterLinkFromAnchors(
  List<PageLinkInfo> anchors, {
  required String currentUrl,
}) {
  Uri? cur;
  var curParsed = false;
  for (final a in anchors) {
    final href = a.href.trim();
    if (href.isEmpty ||
        href.startsWith('javascript:') ||
        href.startsWith('#')) {
      continue;
    }
    final text = _flat(a.text);
    final rel = a.rel.toLowerCase();
    // 只拦**纯中文**的「下一页 / 下页」：这两个词明确指同章后半段。
    // 不能拦 `→ » ›` 这些图标 —— 图标站常用它表示「下一章」，一拦就把
    // 链式补全的唯一入口堵死了。
    final looksPage = _pureNextPageText.hasMatch(text);
    if (looksPage) continue;
    // 三种写法都收：文字带「下一章」、文字带「下」+ 章回节这类字、
    // 作者用 `rel="next"` 显式声明（图标箭头站只能靠它）。
    final isChapterNext =
        _chapterWords.hasMatch(text) &&
        (text.contains('下') || _nextChapterText.hasMatch(text));
    if (!isChapterNext && !rel.contains('next')) continue;
    final url = _abs(currentUrl, href);
    if (url.isEmpty || url == currentUrl) continue;
    // 同站才算 —— 「下一章」指到别站的多半是友链。
    if (!curParsed) {
      cur = Uri.tryParse(currentUrl);
      curParsed = true;
    }
    final nxt = Uri.tryParse(url);
    if (cur != null &&
        nxt != null &&
        cur.host.isNotEmpty &&
        nxt.host.isNotEmpty) {
      if (cur.host != nxt.host) continue;
    }
    return url;
  }
  return null;
}

/// 目录页里找「下一批章节」在哪。
///
/// 优先级：页码组（`2 3 4 …`）> 单条「下一页」。页码组更值钱——一次就能拿到
/// 全部分页，不用一页页试探；只有站点把页码做成 JS 时才会退到单链模式。
TocPagePlan findTocPages(String html, {required String baseUrl, int max = 60}) {
  final filtered = PageTocFilteredNative.scan(html);
  late final List<PageLinkInfo> anchors;
  late final List<PageTocOption> options;
  late final int? declared;
  if (filtered != null) {
    anchors = filtered.anchors;
    options = filtered.options;
    declared = _declaredTotalPagesFromTexts(filtered.declaredTexts);
  } else {
    final native = PageTocNative.scan(html);
    if (native != null) {
      anchors = native.anchors;
      options = native.options;
      declared = _declaredTotalPagesFromTexts(native.declaredTexts);
    } else {
      final root = html_parser.parse(html);
      for (final sel in const ['script', 'style', 'noscript']) {
        for (final n in root.querySelectorAll(sel)) {
          n.remove();
        }
      }
      anchors = <PageLinkInfo>[
        for (final a in root.querySelectorAll('a[href]'))
          PageLinkInfo(
            isAnchor: true,
            href: a.attributes['href'] ?? '',
            rel: a.attributes['rel'] ?? '',
            text: a.text,
          ),
      ];
      options = <PageTocOption>[
        for (final o in root.querySelectorAll('option[value]'))
          PageTocOption(value: o.attributes['value'] ?? '', text: o.text),
      ];
      // 页面自报的总页数（`1/6` / `共6页` / `第1/6页`）。旧实现只数「链接里有几
      // 个页码」，于是 `1/2` 这种「当前页/总页数」形态因为只数出 1 个页码而被判
      // 失败 —— 明明页面上写着还有第 2 页，书却只做到第一页的章数。
      declared = _declaredTotalPages(root);
    }
  }

  final base = Uri.tryParse(baseUrl);
  final baseHost = base?.host ?? '';
  // 批 112：同一 anchor / option 的折叠文本在组 A / 组 C / 组 B 三个循环里
  // 各算一次 `_flat`（两次 replaceAll + 正则 + trim），整页目录预计算一遍。
  final anchorTexts = List<String>.generate(
    anchors.length,
    (i) => _flat(anchors[i].text),
    growable: false,
  );
  final optionTexts = List<String>.generate(
    options.length,
    (i) => _flat(options[i].text),
    growable: false,
  );

  // ---- 组 A：页码 ----
  // `<a>` 文本是纯数字，或 `<select><option value=…>`。两者都收：Vue 时代
  // 之后下拉跳页在盗版站反而更常见（省流量）。
  final numbered = <int, String>{};
  for (var ai = 0; ai < anchors.length; ai++) {
    final a = anchors[ai];
    final t = anchorTexts[ai];
    if (!_pureNumber.hasMatch(t)) continue;
    final n = int.tryParse(t);
    if (n == null || n < 2 || n > 999) continue;
    final url = _abs(baseUrl, a.href);
    if (url.isEmpty) continue;
    if (!_pagingAllowed(url, baseUrl, text: t)) continue;
    numbered.putIfAbsent(n, () => url);
  }
  for (var oi = 0; oi < options.length; oi++) {
    final o = options[oi];
    final t = optionTexts[oi];
    if (!_pureNumber.hasMatch(t)) continue;
    final n = int.tryParse(t);
    if (n == null || n < 2 || n > 999) continue;
    final v = o.value.trim();
    // value 有的是 `2`，有的是整条地址，有的干脆是空——空的话退回文本数字
    // 拼不出地址，放弃这一项（不做脑补，猜错了会抓一堆 404）。
    if (v.isEmpty || v == '$n') continue;
    final url = _abs(baseUrl, v);
    if (url.isEmpty) continue;
    if (!_pagingAllowed(url, baseUrl, text: t)) continue;
    numbered.putIfAbsent(n, () => url);
  }

  // ---- 组 C：区间文本（`1-100章` / `101-200` / `801~900章`）----
  //
  // 【v1.26.86】中文站的目录分页很爱写成区间，而不是页码：
  //   `<a href="?page=2">101-200章</a>`
  // 这类一条 `\d+` 都进不了组 A（文本不是纯数字），也没有「下一页」——
  // 于是旧实现认定「没有分页」，只拿到第一页的 100 章，做出来的书永远残缺
  // （实测 822 章的书只认出 201 条，就是这么来的）。
  //
  // 判据：文本是「数字-数字(章/话/节)」，且链接和当前页在同一个 URL 目录。
  // 至少两条才认（一条区间只是筛选按钮）。
  final ranges = <int, String>{};
  for (var ai = 0; ai < anchors.length; ai++) {
    final a = anchors[ai];
    final t = anchorTexts[ai];
    final m = _rangeText.firstMatch(t);
    if (m == null) continue;
    final lo = int.tryParse(m.group(1)!);
    final hi = int.tryParse(m.group(2)!);
    // `hi == lo` 是「最后一页只剩一章」（`101 - 101章`），那是**真分页**，
    // m.douyinxs 的最后一组就长这样 —— 旧判据把它当非区间丢掉，全书少 1 章。
    if (lo == null || hi == null || hi < lo) continue;
    final url = _abs(baseUrl, a.href);
    if (url.isEmpty || url == baseUrl) continue;
    if (!_pagingAllowed(url, baseUrl, text: t)) continue;
    if (!_sameDirPath(_parse(url), _parse(baseUrl))) continue;
    ranges.putIfAbsent(lo, () => url);
  }

  // 【m.douyinxs.com 实测】区间分页常写在 `<select>` 里，而 `<option value>`
  // 指向的是**另一个域**（`tie-e.ddyyxs.cc`，镜像/CDN），旧实现只扫 `<a>` 且
  // 要求同域，于是 101 章的书只拿到首屏 20 章。这里把下拉里的区间也收进来。
  //
  // 第 1 段（`1 - 20章`）就是当前页 —— 跳过。它指向的往往是镜像域上的同一页，
  // 章节地址会落到镜像 host 上（`tie-e.yyddxs.cc`），抓回来就和首屏那 20 章
  // 「同章不同 URL」，去重去不掉，目录里会重复 20 章。
  final optRanges = <int, String>{};
  for (var oi = 0; oi < options.length; oi++) {
    final o = options[oi];
    final t = optionTexts[oi];
    final m = _rangeText.firstMatch(t);
    if (m == null) continue;
    final lo = int.tryParse(m.group(1)!);
    final hi = int.tryParse(m.group(2)!);
    // 同上：`101 - 101章` 是最后一页，`hi == lo` 也得收。
    if (lo == null || hi == null || hi < lo) continue;
    if (lo <= 1) continue;
    final v = o.value.trim();
    if (v.isEmpty || v == '$lo') continue;
    final url = _abs(baseUrl, v);
    if (url.isEmpty || url == baseUrl) continue;
    if (!_pagingAllowed(url, baseUrl, text: t)) continue;
    optRanges.putIfAbsent(lo, () => url);
  }

  // ---- 组 B：单条「下一页 / »」----
  //
  // 【www.16kbook.net 实测】页码组只认出 `[2,3]` 就 return，最后一页的 `»`
  // （组 B 才认）根本没走到，514 章的书只抓了 100 章。所以这里**只取不返回**：
  // 先把「下一页」找出来，后面并进页码组，再决定用哪种方案。
  String? nextUrl;
  for (var ai = 0; ai < anchors.length; ai++) {
    final a = anchors[ai];
    final href = a.href.trim();
    if (href.isEmpty ||
        href.startsWith('javascript:') ||
        href.startsWith('#')) {
      continue;
    }
    final text = anchorTexts[ai];
    final rel = a.rel.toLowerCase();
    if (!_nextText.hasMatch(text) && !rel.contains('next')) continue;
    if (_chapterWords.hasMatch(text)) continue;
    final url = _abs(baseUrl, href);
    if (url.isEmpty || url == baseUrl) continue;
    if (!_pagingAllowed(url, baseUrl, text: text)) continue;
    if (_sameHost(url, baseHost)) {
      // 目录的「下一页」不要求页码 +1（很多站首页 URL 里没有页码，比如
      // `/Novel/1/` → `/Novel/1/index_2.html`），但必须同目录或同模板，
      // 否则可能是「返回书页」被当成翻页。
      if (!_sameTemplate(url, baseUrl) && !_sameDir(url, baseUrl)) continue;
    }
    nextUrl = url;
    break;
  }

  // ---- 组装页码组（组 A + 组 B 合并）----
  //
  // 页码要过「同模板」：目录页 `/book/1/` 与页码 `/book/1/index_2.html`
  // 模板并不相同（首页 URL 里没有页码），所以基准取**页码自己**里最小的那个，
  // 让 `index_2 / index_3 / … / index_40` 互相印证，而不是拿首页硬套。
  // 另外要求出现过连续两个页码 —— 单本只有「2」一个数字链接的多半是章节名；
  // 但页面明确写了总页数（`1/2`）时，一个页码也是真分页。
  final byPage = <int, String>{...numbered};
  final numsA = numbered.keys.toList()..sort();
  var seriesOk = false;
  if (numsA.isNotEmpty) {
    if (_hasRun(numsA) || (declared != null && declared >= 2)) {
      seriesOk = true;
    } else {
      // 只认出一个页码也要认的情形：它的地址本身带页序号
      // （`index_2.html` / `/book/1/2_2/`）。`/book/1/2.html` 这种「纯数字章号」
      // 不算 —— 那多半是章节链接。
      final only = Uri.tryParse(numbered[numsA.first]!);
      if (only != null && _pageSuffixAtEnd(only.path)) seriesOk = true;
    }
  }

  if (seriesOk && nextUrl != null) {
    final np = _pageNumberOf(nextUrl);
    final nu = nextUrl;
    if (np != null && np >= 2) byPage.putIfAbsent(np, () => nu);
  }

  // 页面自报了总页数、但页码组没覆盖到（`[2,3]` vs `1/6`）→ 按模板补中间页。
  // 只在「自报总页数」存在时才补：没有这个线索就宁可少抓，也不猜地址。
  if (seriesOk && declared != null && declared > 1) {
    _extendPagesByTemplate(byPage, declared, max);
  }

  if (seriesOk && byPage.isNotEmpty) {
    final keys = byPage.keys.toList()..sort();
    final anchor = byPage[keys.first]!;
    final pages = <String>[];
    for (final n in keys) {
      if (pages.length >= max) break;
      final url = byPage[n]!;
      if (!_samePageSeries(url, anchor)) continue;
      pages.add(url);
    }
    if (pages.isNotEmpty) {
      return TocPagePlan(
        pages: pages,
        mode: 'page-links',
        totalPages: _maxInt(declared ?? 0, pages.length + 1),
      );
    }
  }

  // ---- 区间式（`<a>` 优先，`<option>` 下拉补位）----
  final starts = <int, String>{...ranges};
  for (final e in optRanges.entries) {
    starts.putIfAbsent(e.key, () => e.value);
  }
  if (starts.length >= 2) {
    final keys = starts.keys.toList()..sort();
    final pages = <String>[];
    final seenUrl = <String>{};
    for (final s in keys) {
      final url = starts[s]!;
      if (!seenUrl.add(url)) continue;
      pages.add(url);
    }
    return TocPagePlan(
      pages: pages,
      mode: 'range-links',
      totalPages: pages.length + 1,
    );
  }

  if (nextUrl != null) {
    return TocPagePlan(
      pages: [nextUrl],
      mode: 'next-link',
      totalPages: declared ?? 0,
    );
  }

  return TocPagePlan.none;
}

/// 从 URL 里取页码。query 的 [_pageKeys] 优先，否则取 path 里最后一组数字。
int? _pageNumber(Uri u) {
  for (final k in _pageKeys) {
    final v = u.queryParameters[k];
    if (v == null) continue;
    final n = int.tryParse(_digitsRe.firstMatch(v)?.group(0) ?? '');
    if (n != null) return n;
  }
  final m = _lastDigitsRe.firstMatch(u.path);
  if (m != null) return int.tryParse(m.group(1)!);
  return null;
}

/// 下一页候选的验收：同模板 + 页码相邻 + 不是自己。
bool _acceptNext(
  String url,
  String currentUrl,
  int? curPage, {
  required bool requireText,
  bool suffixOnly = false,
}) {
  if (url == currentUrl) return false;
  final n = Uri.tryParse(url);
  final c = Uri.tryParse(currentUrl);
  if (n == null || c == null) return false;
  if (n.host.isNotEmpty && c.host.isNotEmpty && n.host != c.host) return false;
  if (!_sameTemplate(url, currentUrl)) return false;

  // 【后缀页序优先】最常见的拆章写法是 `12345.html` → `12345_2.html` →
  // `12345_3.html`。这里的 `_2` 是**页序号**，不是章节号 —— 如果用通用
  // 的 [_pageNumber] 去取，第一页的 12345 与第二页的 2 永远对不上，判据
  // 会把合法的第二页拒掉，一章只抓到前一半、而且不报错。
  //
  // 所以先按「去掉末尾 `_数字` 后是否同一个文件」来认：首段无后缀 → `_2`，
  // `_2` → `_3`。跨章（`_2` → `_5`）照样拒。
  final baseC = _stripSuffixPage(c.path);
  final baseN = _stripSuffixPage(n.path);
  if (baseC == baseN && baseC.isNotEmpty) {
    final pc = _suffixPage(c.path);
    final pn = _suffixPage(n.path);
    // 两边都没有后缀页序号（`?page=2` 这种 query 型分页）→ 落回下面的
    // 通用页码判据，别在这里一刀切返回 false。
    if (pn != null || pc != null) {
      if (pn == null) return false; // 回到了首页 → 不是翻页
      if (pc == null ? pn == 2 : pn == pc + 1) return true;
      return false; // 同模板但页序跳了 → 不是翻页
    }
  }

  // suffixOnly：只信「同一文件的 `_N` 后缀页序」，不落通用页码判据。
  // 用于文字写着「下一章」但 href 可能是真·下一章（章号 +1）的情况 —— 这里
  // 只放过 `_2 → _3` 这种同文件续页，宁可漏掉别的分页写法，也绝不把下一章
  // 拼进本章正文。
  if (suffixOnly) return false;

  final nextPage = _pageNumber(n);
  // 当前页有页码、下一页也有页码：必须严格 +1。
  // 有些站用 `_1.html` 表示第 2 页（0 基），那也满足 +1，不影响。
  if (curPage != null && nextPage != null && nextPage != curPage + 1) {
    return false;
  }
  // 当前页没页码（`/chapter/abc.html`），下一页有 → 也接受，这是「首段无编号」
  // 的写法。反过来（当前有、下一页没有）已经被上面那条拦掉了。
  return true;
}

/// 去掉 path 末尾的 `_数字` / `-数字` 页序号（以及 `.html` 之外的后缀不动）。
String _stripSuffixPage(String path) => path.replaceFirst(_suffix3Re, '');

/// 取 path 末尾 `_数字` / `-数字` 里的页序号。没有则 null。
int? _suffixPage(String path) {
  final m = _suffix3CapRe.firstMatch(path);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// 同模板：host 相同，且 path + query 键去掉数字与 `_ - . /` 之后完全一致。
///
/// `/1/12345.html` 与 `/1/12345_2.html` → `html` == `html` ✓
/// `/1/12345.html` 与 `/2/67890.html` → `html` == `html` ✓（目录不同也算同模板，
/// 但页码 +1 那条会把跳书拦掉）
/// `/book/` 与 `/book/2/` → 不同 ✓
bool _sameTemplate(String a, String b) {
  final ua = Uri.tryParse(a);
  final ub = Uri.tryParse(b);
  if (ua == null || ub == null) return false;
  if (ua.host != ub.host) return false;
  String stamp(String path) => path.replaceAll(_urlStampRe, '');
  if (stamp(ua.path) != stamp(ub.path)) return false;
  final ka = ua.queryParameters.keys.toList()..sort();
  final kb = ub.queryParameters.keys.toList()..sort();
  if (ka.join(',') != kb.join(',')) return false;
  // query 值也要同模板（`?page=2` → `#`，与 `?page=3` → `#`）
  for (final k in ka) {
    final va = ua.queryParameters[k] ?? '';
    final vb = ub.queryParameters[k] ?? '';
    if (va.replaceAll(_digitsRe, '#') != vb.replaceAll(_digitsRe, '#')) {
      return false;
    }
  }
  return true;
}

bool _sameHost(String url, String host) {
  if (host.isEmpty) return true;
  final u = Uri.tryParse(url);
  return u == null || u.host.isEmpty || u.host == host;
}

Uri _parse(String url) => Uri.tryParse(url) ?? Uri(path: '');

/// 分页候选的「归属」检查：先看域，再看是不是同一本书的同一目录。
///
///   · 同域（或 host 为空）：放行 —— 具体形态由调用方按组判（旧判据不变）；
///   · 跨域：只有 [_crossHostPageOk] 认可才放行。
///
/// 分页链接挂在**别的域名**是常态（镜像站、`tie-e.*` 这类 CDN、静态资源域），
/// 用「host 必须相同」一刀切会让整本目录只剩首屏 —— m.douyinxs.com 的目录页
/// 在 `m.douyinxs.com`，6 组页码全指向 `tie-e.ddyyxs.cc`，旧判据把候选全拒了，
/// 101 章的书只拿到 20 章。但也不能反过来「host 不同就放行」，否则页面上的
/// 友链、同类推荐、书架入口都会变成「分页」。所以跨域另立一条**具体**判据。
bool _pagingAllowed(String url, String baseUrl, {String? text}) {
  final u = Uri.tryParse(url);
  final b = Uri.tryParse(baseUrl);
  if (u == null || b == null) return false;
  if (b.host.isEmpty || u.host.isEmpty || u.host == b.host) return true;
  return _crossHostPageOk(u, b, text: text);
}

/// 跨域分页判据 —— **同一本书的同一目录，只差页码**。两条同时成立才认：
///
/// 1. **目录同构**：两边 path 的目录部分一样（`/book/1/` ↔ `/book/1/index_2.html`），
///    或只是末尾多了个页序号（`/bqg/1357560/` ↔ `/bqg/1357560_2/`）。host 不看。
/// 2. **页码形态明确**：地址末尾是「分隔符 + 数字」的页序号（`index_2.html` /
///    `_2` / `-2`）、或 query 里有 `page/p/pn/…`、或链接文本本身就是页码词
///    （`下一页` / `»` / `2` / `第2页`）。
///
/// 这样镜像/CDN 域的分页认得出；友链 `/bqg/1357614/`（不同的书）、同类推荐、
/// 「返回书页」`/bqg/`（上一级目录）、「加入书架」（`javascript:`）都不同目录，
/// 一个也进不来。
bool _crossHostPageOk(Uri u, Uri b, {String? text}) {
  final queryPage = _pageKeys.any(u.queryParameters.containsKey);
  // path 一模一样、也没有 query 页码 → 只是镜像了**同一页**，不是分页。
  if (!queryPage && u.path == b.path) return false;
  if (!_sameDirPath(u, b) && !_samePathFamily(u, b)) return false;
  if (_pageSuffixAtEnd(u.path)) return true;
  if (queryPage) return true;
  if (text != null && _pageWordText.hasMatch(text)) return true;
  return false;
}

/// 同目录（**不比 host**）：都在同一个 path 目录下，`a` 不是 `b` 自己。
///
/// 根目录一律不认 —— `/` 相同会把整站任意链接都算进来。
bool _sameDirPath(Uri a, Uri b) {
  String dirOf(String p) {
    final i = p.lastIndexOf('/');
    return i < 0 ? '/' : p.substring(0, i + 1);
  }

  final db = b.path.endsWith('/') ? b.path : dirOf(b.path);
  if (db.isEmpty || db == '/') return false;
  return a.path.startsWith(db);
}

/// 同一「路径家族」：去掉末尾 `_N` / `-N` 页序号（和尾斜杠）后 path 完全一样。
///
/// `/bqg/1357560/` 与 `/bqg/1357560_2/` → 都是 `/bqg/1357560` ✓
/// `/bqg/1357560/` 与 `/bqg/1357614/` → 不同的书 ✗
bool _samePathFamily(Uri a, Uri b) {
  String norm(String p) {
    var s = p;
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  String noSuffix(String p) => p.replaceFirst(_suffix4Re, '');

  final rawA = norm(a.path);
  final rawB = norm(b.path);
  if (rawA.isEmpty || rawB.isEmpty || rawA == '/' || rawB == '/') return false;
  // 原始 path 一样（只是换了 host）= 镜像了**同一页**，不是分页：抓回来是同一
  // 批章节，host 不同还去不掉重，必须排掉。
  if (rawA == rawB) return false;
  final pa = noSuffix(rawA);
  final pb = noSuffix(rawB);
  return pa.isNotEmpty && pa == pb;
}

/// path 末尾是不是「分隔符 + 数字」的页序号（`index_2.html` / `_2` / `-2`）。
bool _pageSuffixAtEnd(String path) => _suffix4AtEndRe.hasMatch(path);

/// 同一「页序族」：同域走 [_sameTemplate]；跨域只比 path/query 形状。
///
/// 页码组内部互相印证要用它 —— 跨域那几个页挂在镜像域上，host 必然不同。
bool _samePageSeries(String a, String b) {
  if (_sameTemplate(a, b)) return true;
  final ua = Uri.tryParse(a);
  final ub = Uri.tryParse(b);
  if (ua == null || ub == null) return false;
  String stamp(String path) => path.replaceAll(_urlStampRe, '');
  if (stamp(ua.path) != stamp(ub.path)) return false;
  final ka = ua.queryParameters.keys.toList()..sort();
  final kb = ub.queryParameters.keys.toList()..sort();
  if (ka.join(',') != kb.join(',')) return false;
  for (final k in ka) {
    final va = ua.queryParameters[k] ?? '';
    final vb = ub.queryParameters[k] ?? '';
    if (va.replaceAll(_digitsRe, '#') != vb.replaceAll(_digitsRe, '#')) {
      return false;
    }
  }
  return true;
}

int _maxInt(int a, int b) => a > b ? a : b;

/// 从地址里取页码（与 [_pageNumber] 同源，多一层 null 兜底）。
int? _pageNumberOf(String url) {
  final u = Uri.tryParse(url);
  return u == null ? null : _pageNumber(u);
}

/// 从一条页码地址反推「页码模板」：把页码所在的那一处数字换成 `%d`。
///
/// 只认两种明确形态，别的一律 null（宁可不生成，也不猜地址）：
///   · query 页码：`?page=2` / `?p=2`（键在 [_pageKeys] 里）；
///   · path 末尾的页序号：`index_2.html` / `1357560_2/`（`_` 或 `-` 分隔）。
String? _pageUrlTemplate(String url, int page) {
  final u = Uri.tryParse(url);
  if (u == null) return null;
  for (final k in _pageKeys) {
    final v = u.queryParameters[k];
    if (v == null) continue;
    final numText = _digitsRe.firstMatch(v)?.group(0);
    if (numText == null || int.tryParse(numText) != page) continue;
    final keyVal = '$k=$v';
    final i = url.indexOf(keyVal);
    if (i < 0) return null;
    return url.replaceRange(i, i + keyVal.length, '$k=%d');
  }
  // path 末尾的纯数字页段：`/book/1457508/2/` → `/book/1457508/%d/`。
  // 【xinxs.la 实测】页码是独立路径段、没有 `_2` 后缀；旧实现只认 query 与
  // `_N`/`-N` 后缀，即使页面自报「第 1 / 15 页」也补不出 11..15 页。
  // 只在「尾段恰好等于当前页码」时生成，避免把书号段误当页码。
  if (page >= 2) {
    final rawPath = u.path;
    final trimmedPath =
        rawPath.endsWith('/') ? rawPath.substring(0, rawPath.length - 1) : rawPath;
    final slash = trimmedPath.lastIndexOf('/');
    if (slash >= 0 && trimmedPath.substring(slash + 1) == '$page') {
      final newPath =
          '${trimmedPath.substring(0, slash + 1)}%d${rawPath.endsWith('/') ? '/' : ''}';
      final i = url.indexOf(rawPath);
      if (i >= 0) return url.replaceRange(i, i + rawPath.length, newPath);
    }
  }
  final path = u.path;
  final m = _suffix4CapRe.firstMatch(path);
  if (m == null || int.tryParse(m.group(1)!) != page) return null;
  final sep = path[m.start];
  final newPath = path.replaceRange(m.start, m.end, '$sep%d');
  final i = url.indexOf(path);
  if (i < 0) return null;
  return url.replaceRange(i, i + path.length, newPath);
}

/// 按模板把缺的页码补进 [byPage]（`[2,3] + 1/6` → 补 4、5、6）。
///
/// 只在页面**自报**总页数时调用；模板拼不出来就什么都不做。
void _extendPagesByTemplate(Map<int, String> byPage, int total, int max) {
  if (total < 2 || byPage.isEmpty) return;
  final keys = byPage.keys.toList()..sort();
  final anchorNo = keys.first;
  final tpl = _pageUrlTemplate(byPage[anchorNo]!, anchorNo);
  if (tpl == null) return;
  for (var n = anchorNo; n <= total; n++) {
    if (byPage.length + 1 >= max) break;
    if (byPage.containsKey(n)) continue;
    byPage.putIfAbsent(n, () => tpl.replaceFirst('%d', '$n'));
  }
}

/// 页面自报的总页数：`1/2`、`1 / 2`、`第1/2页`、`（1/2）`、`共2页`。
///
/// 【为什么必须认】`1/2` 这种形态只解析出**一个**页码（当前页就是 1），旧判据
/// 「页码组至少两个页码」直接把它判成失败 —— 页面明明写着还有第 2 页。返回
/// null 表示没有线索（调用方不补页）。
int? _declaredTotalPages(Document root) {
  final texts = <String>[];
  for (final el in root.querySelectorAll(
    'a, span, b, em, i, strong, font, label, button, li, option',
  )) {
    final t = _flat(el.text);
    if (t.isEmpty || t.length > 24) continue;
    texts.add(t);
  }
  return _declaredTotalPagesFromTexts(texts);
}

int? _declaredTotalPagesFromTexts(Iterable<String> texts) {
  var best = 0;
  for (final t in texts) {
    if (t.isEmpty || t.length > 24) continue;
    final m1 = _declaredPairRe.firstMatch(t);
    if (m1 != null) {
      final cur = int.tryParse(m1.group(1)!);
      final tot = int.tryParse(m1.group(2)!);
      if (tot != null && tot >= 2 && tot <= 999) {
        if (cur == null || (cur >= 1 && cur <= tot)) {
          best = _maxInt(best, tot);
        }
      }
      continue;
    }
    final m2 = _declaredTotalOnlyRe.firstMatch(t);
    if (m2 != null) {
      final tot = int.tryParse(m2.group(1)!);
      if (tot != null && tot >= 2 && tot <= 999) best = _maxInt(best, tot);
    }
  }
  return best >= 2 ? best : null;
}

final RegExp _declaredPairRe = RegExp(
  // 【xinxs.la 实测】页尾写成「第 1 / 15 页 · 共 1445 章」——页码对后面还跟着
  // 「· 共 N 章」的补充说明。旧正则要求整串恰好在「页」字收尾，`firstMatch`
  // 一个都匹配不到 → declared 为 null → 只识别出可见的 2..10 九个页码链接，
  // 11..15 页（第 1001~1445 章）整段丢失。这里允许「页」后跟 `· / • / |` 开头的
  // 尾注；不在尾注里的文本（如「第1/2页 上一页 下一页」）仍不会被误判。
  r'^[\(（\[【]?\s*第?\s*(\d{1,4})\s*/\s*(\d{1,4})\s*[\)）\]】]?\s*[页頁]?(?:\s*[·•|].*)?$',
);
final RegExp _declaredTotalOnlyRe = RegExp(r'^(?:共|总共|总)\s*(\d{1,4})\s*[页頁]$');

// 翻页判据热路径：每章 findContentNextPage 都会走 _pageNumber/_sameTemplate，
// 原先这些 RegExp 在每次调用（每个候选链接）里现编，全部提成顶层预编译。
final RegExp _digitsRe = RegExp(r'\d+');
final RegExp _lastDigitsRe = RegExp(r'(\d+)(?!.*\d)');
final RegExp _suffix3Re = RegExp(r'[_-]\d{1,3}(?=(\.\w+)?$)');
final RegExp _suffix3CapRe = RegExp(r'[_-](\d{1,3})(?=(\.\w+)?$)');
final RegExp _suffix4Re = RegExp(r'[_-]\d{1,4}(?=(?:\.\w+)?$)');
final RegExp _suffix4CapRe = RegExp(r'[_-](\d{1,4})(?=(?:\.\w+)?/*$)');
final RegExp _suffix4AtEndRe = RegExp(r'[_-]\d{1,4}(?:\.\w+)?/*$');
final RegExp _urlStampRe = RegExp(r'[\d_\-.]');

/// 同目录：host 相同，且都在同一个 path 目录下。
///
/// 用于目录翻页 —— 首页 `/Novel/1/` 与第 2 页 `/Novel/1/index_2.html`
/// 模板不同但目录相同；而「返回书页」`/Novel/` 是上一级目录，会被排掉。
bool _sameDir(String a, String b) {
  final ua = Uri.tryParse(a);
  final ub = Uri.tryParse(b);
  if (ua == null || ub == null) return false;
  if (ua.host != ub.host) return false;
  String dirOf(String p) {
    final i = p.lastIndexOf('/');
    return i < 0 ? '/' : p.substring(0, i + 1);
  }

  final db = ub.path.endsWith('/') ? ub.path : dirOf(ub.path);
  if (db.isEmpty || db == '/') return false;
  return ua.path.startsWith(db);
}

/// 页码里是否出现过连续两个（2,3 或 5,6）。用来把「章节名恰好是数字」排掉。
bool _hasRun(List<int> sorted) {
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i] == sorted[i - 1] + 1) return true;
  }
  return false;
}

String _flat(String s) => s
    .replaceAll('\u00a0', ' ')
    .replaceAll('\u3000', ' ')
    .replaceAll(_wsRunRe, ' ')
    .trim();

final RegExp _wsRunRe = RegExp(r'\s+');
final RegExp _multiPageMarkerRe = RegExp(
  r'第\s*[\(（]?\s*(\d+)\s*/\s*(\d+)\s*[\)）]?\s*页',
);
final RegExp _pureNextPageText = RegExp(r'^(下一页|下一頁|下页|下頁)$');

/// 页面是否明确标注「正文被拆成多页」，如 `第(1/3)页` / `第 2 / 3 页` /
/// `（1/3）`。要求分母 y>1（`第(1/1)页` 不算）。
///
/// 用它给「下一章」型的分页链加一道闸：只有页面自报多页时，才允许把
/// 「下一章」链接里**同一文件的 `_N` 后缀页**当成本章后半段。真·下一章页面
/// 不会带这个页码标记，于是天然被排除，不会把新章误拼进本章。
bool _hasMultiPageMarker(String html) {
  for (final m in _multiPageMarkerRe.allMatches(html)) {
    final total = int.tryParse(m.group(2) ?? '');
    if (total != null && total > 1) return true;
  }
  return false;
}

String _abs(String base, String href) {
  final h = href.trim();
  if (h.isEmpty) return '';
  try {
    return Uri.parse(base).resolve(h).toString();
  } catch (_) {
    return '';
  }
}

/// 「下一页」的各种写法。「下一章」不在里面——它归 [_chapterWords]。
final RegExp _nextText = RegExp(
  r'^(下一?[页頁]|下一页|下一頁|下頁|next|more|继续阅读|繼續閱讀|»|›|>|→|≫)',
  caseSensitive: false,
);

/// 出现这些字就是**换章**，不是翻页。
final RegExp _chapterWords = RegExp(r'[章回节節話话篇集卷]');

/// 「下一章 / 下回 / 下一篇 / 下一节」的各种写法。
final RegExp _nextChapterText = RegExp(
  r'^(下一?[章回節节話话篇集卷]|下篇|next chapter|nextchapter)',
  caseSensitive: false,
);

final RegExp _pureNumber = RegExp(r'^\d{1,4}$');

/// 分页地址里表示页码的 query 键。
const List<String> _pageKeys = [
  'page',
  'p',
  'pn',
  'pageno',
  'pagenum',
  'pageindex',
];

/// 链接文本本身就指明「这是页码」时用它（跨域判据的第 2 条兜底）。
final RegExp _pageWordText = RegExp(
  r'^(下一页|下一頁|下页|下頁|上一页|上一頁|首页|首頁|尾页|尾頁|末页|末頁|'
  r'第\s*\d{1,4}\s*页|第\s*\d{1,4}\s*頁|\d{1,4}|»|›|>|→|≫)$',
  caseSensitive: false,
);

/// 区间式分页文本：`1-100章` / `101-200` / `801 ~ 900 章` / `第1-100章`。
final RegExp _rangeText = RegExp(
  r'^第?\s*(\d{1,5})\s*[-~～—–－至]\s*(\d{1,5})\s*[章话节節頁页]?$',
);

/// 给 AI 看的「这页是不是分页」摘要（写进工具结果里）。
///
/// [fetched] 是实际抓回来的页数（含首页）。给了就用它，因为 `max_chapters`
/// 早停时计划页数会虚高。
String describeTocPlan(TocPagePlan plan, {int fetched = 0}) {
  if (!plan.isPaged) return '';
  final n = fetched > 0 ? fetched : plan.pages.length + 1;
  if (plan.mode == 'page-links') {
    return '目录分 $n 页，已按页码抓回合并';
  }
  if (plan.mode == 'range-links') {
    return '目录按「1-100章 / 101-200章」这种区间分了 $n 页，已按区间顺序抓回合并';
  }
  return '目录是「下一页」式的，已顺链翻 $n 页';
}

/// 从上次抓的 TXT 里切出「章名 → 正文」，用于重抓时跳过已抓过的章。
///
/// 【格式约定】写入时是 `章名\n\n正文\n\n`（见 run 里的拼书段），所以用
/// `\n章名\n\n` 当锚点就能唯一定位。用**完整章名行**而不是「第X章」前缀，
/// 是因为同一个「第3章」在不同书里指不同内容，前缀匹配会串。
///
/// 【校验为什么这么严】错位一章的代价是把 A 章正文塞进 B 章位置，读者看的
/// 是错乱剧情。所以只要有一处对不上（章名找不到、正文太短）就整本不使用
/// 缓存、全量重抓 —— 慢一点总比做出一本错书强。
///
/// 找不到任何锚点时返回 null（表示「没有可用缓存」）。
Map<String, String>? readChapterCache(String old, List<String> names) {
  if (old.isEmpty || names.isEmpty) return null;
  final at = <int, String>{};
  var cursor = 0;
  for (final n in names) {
    if (n.isEmpty) continue;
    final key = '\n$n\n\n';
    final i = old.indexOf(key, cursor);
    if (i < 0) continue;
    at[i] = n;
    cursor = i + key.length; // 从上一章之后找，天然保证顺序
  }
  if (at.isEmpty) return null;
  final ordered = at.keys.toList()..sort();
  final out = <String, String>{};
  for (var k = 0; k < ordered.length; k++) {
    final pos = ordered[k];
    final name = at[pos]!;
    final bodyStart = pos + ('\n$name\n\n').length;
    final bodyEnd = k + 1 < ordered.length ? ordered[k + 1] : old.length;
    final body = old.substring(bodyStart, bodyEnd).trim();
    // 太短的多半是锚点误命中（正文里恰好出现过章名），不认。
    if (body.length < 100) continue;
    out[name] = body;
  }
  return out.isEmpty ? null : out;
}
