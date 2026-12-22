/// 「这是不是同一本书的页面」的 URL 归属判定（纯逻辑，可离线单测）。
///
/// 【用户原话】「点不进去详情页的就不要进去探索推荐页了，就是 sf 的不要进去
/// 推荐页」「站点还在，但目录一条也没抓到」。
///
/// 这里放三样东西，全部不联网、不碰界面、不依赖 `main.dart`：
///   · [BookUrlScope]：一本书的「URL 归属范围」（host / 路径形状 / 书 ID）；
///   · [OffBookGuard]：一次抓取里的跨书守卫，拒了就记一笔；
///   · [sfTocEntries]：SF（菠萝包）目录页的章节表 —— 站方的卷结构决定的。
library;

import 'package:html/parser.dart' as html_parser;

import '../../data/go_html_native.dart';
import '../search/book_detail.dart';
import '../search/toc_reader.dart';

/// 路径里「装书 ID」的固定词。只有这些词后面的数字才当书 ID 看。
///
/// 【为什么不把 `/c/` 也列进来】SF 的章节是 `/c/8857908/`、书是 `/b/730611/`，
/// `/c/` 后面是**章** ID 不是书 ID。把这类「每章数字都不同」的词当书 ID，
/// 串「下一章」时会把每一章都判成「别的书」全部丢光。
const Set<String> _kBookWords = {
  'novel',
  'novels',
  'book',
  'books',
  'txt',
  'info',
  'xiaoshuo',
  'mulu',
  'catalog',
};

/// SF / 菠萝包：书 ID 藏在 `/b/<id>/`、`/i/<id>/`、`/Novel/<id>/` 里。
///
/// `b` / `i` 这两个单字母词只对 SF 一族生效 —— 别的站上 `b` / `i` 什么都可能
/// 代表，拿来当书 ID 会把正常章节判成别的书。
const Set<String> _kSfBookWords = {'b', 'i', 'novel'};

// 热路径上反复用：OffBookGuard 对每个候选链接都会跑 bookWordIdsOf / shapeOf，
// 旧实现每次现编 3~4 个 RegExp 并重复 Uri.tryParse 2~3 次。
final RegExp _kBookIdDigitsRe = RegExp(r'^[0-9]{1,12}$');
final RegExp _kPageSuffixRe = RegExp(r'_[0-9]+(?=\.[a-z0-9]+$|$)');
final RegExp _kDigitsRe = RegExp(r'[0-9]+');
final RegExp _kWsRe = RegExp(r'\s+');
final RegExp _kSfChapterRe = RegExp(r'/c/([0-9]{3,})');

/// SF / 菠萝包：`book.sfacg.com`、`m.sfacg.com` 这一族。
bool _isSfHostUri(Uri? u) {
  final h = u?.host.toLowerCase() ?? '';
  return h == 'sfacg.com' || h.endsWith('.sfacg.com');
}

bool isSfHost(String url) => _isSfHostUri(Uri.tryParse(url));

/// 一本书的「URL 归属范围」：哪些 host、哪种路径形状、哪个书 ID 算这本书。
///
/// 【为什么要有它】模型自己会去点页面上的「同类好书 / 排行榜」，链式延展也会在
/// 末章顺着「下一章」跳到别的书的详情页。那些页面抽出来是一堆导航文字，白烧
/// 流量、还可能把垃圾串成书。这里在**发请求之前**就判掉。
///
/// 【判据：三条闸，全部从「这本书自己的地址」学出来】
///   1. **host**：目录页、章节页的 host（一本正经的书可能目录在 `book.x`、
///      章节在 `m.x`，两个都算自己的）；[mirrorUrls] 里同一本书的镜像域也算；
///   2. **路径形状**：把数字段归一成 `#`（`/c/8857908/` → `c/#/`，
///      `/book/123/45678.html` → `book/#/#.html`）。只认从这本书自己的目录页 /
///      章节页学到的形状 —— 推荐位 `/rank/`、`/top/` 形状就对不上；
///   3. **书 ID**：路径里「[固定词]/[数字]」（如 `/Novel/730611/`、`/book/123/`）
///      且这个数字是这本书的书 ID。候选链接里同一个词后面跟了**别的数**，
///      就是明确的「别的书」。
///
/// 三条闸的取舍刻意偏「宁可多抓一页」：形状对得上就放行，只有**明确**写了别书
/// 的书 ID 才拦（比如末章的「下一章」指向 `/b/666497/`）。这样既不误伤正常的
/// 章节 / 分页地址，又把推荐位和别书链接挡在发请求之前。
class BookUrlScope {
  BookUrlScope({
    required this.hosts,
    required this.shapes,
    required this.bookWordIds,
  });

  /// 这本书自己的 host（小写，不含端口）。
  final Set<String> hosts;

  /// 从目录页 / 章节页学到的路径形状（数字归一成 `#`）。
  final Set<String> shapes;

  /// 「书 ID 词 → 这本书的书 ID」。词 `b`/`i`/`novel` 在 SF 一族里同源归一成
  /// `novel`，所以 `/i/730611/`（目录）与 `/b/666497/`（别的书详情）比得出来。
  final Map<String, Set<String>> bookWordIds;

  /// 从「目录页 + 这本书已知的章节地址」学出一份归属范围。
  factory BookUrlScope.forBook({
    required String tocUrl,
    required Iterable<String> chapterUrls,
    Iterable<String> mirrorUrls = const [],
  }) {
    final hosts = <String>{};
    final shapes = <String>{};
    void learnHost(String u) {
      final h = Uri.tryParse(u)?.host.toLowerCase() ?? '';
      if (h.isNotEmpty) hosts.add(h);
    }

    void learnShape(String u) {
      final s = shapeOf(u);
      if (s.isNotEmpty) shapes.add(s);
    }

    learnHost(tocUrl);
    learnShape(tocUrl);
    final detail = detailUrlFrom(tocUrl);
    if (detail.isNotEmpty && detail != tocUrl) {
      learnHost(detail);
      learnShape(detail);
    }

    final chapters = chapterUrls
        .where((u) => u.trim().isNotEmpty)
        .toList(growable: false);
    for (final u in chapters) {
      learnHost(u);
      learnShape(u);
    }
    for (final m in mirrorUrls) {
      learnHost(m);
    }
    // 同一本书的官方镜像域：SF 一族（`book.sfacg.com` ↔ `m.sfacg.com`）算同一本，
    // 别把合法的镜像域名当外站拦掉。
    if (hosts.any((h) => h == 'sfacg.com' || h.endsWith('.sfacg.com'))) {
      hosts
        ..add('sfacg.com')
        ..add('book.sfacg.com')
        ..add('m.sfacg.com')
        ..add('www.sfacg.com');
    }
    // 同一主域的 `www.` / 裸域互认（不少站的章节页和详情页就这么跳）。
    for (final h in hosts.toList()) {
      if (h.startsWith('www.')) {
        hosts.add(h.substring(4));
      } else if (!h.contains(':')) {
        hosts.add('www.$h');
      }
    }

    // 书 ID：同源比。来源两处 ——
    //   ① 目录页 / 详情页本身（`/b/730611/`、`/i/730611/`）：**权威**的书 ID，
    //      一有就认；
    //   ② 章节地址：同一个词后面 ≥70% 的章节都一样才算（`/c/<章ID>/` 这类
    //      每章都不同的词永远进不来）。
    final bookWordIds = <String, Set<String>>{};
    void learnId(String u) {
      for (final p in bookWordIdsOf(u)) {
        bookWordIds.putIfAbsent(p.$1, () => <String>{}).add(p.$2);
      }
    }

    learnId(tocUrl);
    learnId(detail);
    final idCounts = <String, Map<String, int>>{};
    for (final u in chapters) {
      for (final p in bookWordIdsOf(u)) {
        final per = idCounts.putIfAbsent(p.$1, () => <String, int>{});
        per[p.$2] = (per[p.$2] ?? 0) + 1;
      }
    }
    if (chapters.isNotEmpty) {
      final threshold = (chapters.length * 7 / 10).ceil();
      idCounts.forEach((word, per) {
        for (final e in per.entries) {
          if (e.value >= threshold) {
            bookWordIds.putIfAbsent(word, () => <String>{}).add(e.key);
          }
        }
      });
    }

    return BookUrlScope(hosts: hosts, shapes: shapes, bookWordIds: bookWordIds);
  }

  /// 这个地址是不是「这本书自己的」页面。
  bool accepts(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return false;
    if (hosts.isNotEmpty && !hosts.contains(u.host.toLowerCase())) return false;

    final pairs = _bookWordIdsOfUri(u);
    for (final p in pairs) {
      final known = bookWordIds[p.$1];
      if (known == null) continue;
      // 同一个词后面写了**别的**书 ID —— 明确的「别的书」，直接拒。
      if (!known.contains(p.$2)) return false;
    }
    // 写了本书的已知书 ID → 放行（哪怕形状因皮肤改版对不上）。
    if (pairs.any((p) => bookWordIds[p.$1]?.contains(p.$2) ?? false)) {
      return true;
    }
    final shape = _shapeOfUri(u);
    return shape.isNotEmpty && shapes.contains(shape);
  }
}

/// 一次抓取里的「跨书链接」守卫：拒了就记一笔，最后摊给用户。
class OffBookGuard {
  OffBookGuard(this.scope);

  /// 归属范围。目录认全之后会换一份更准的（见 [updateScope]），但**已记录的
  /// 跳过数不清零** —— 走链阶段挡下来的也算数。
  BookUrlScope scope;

  /// 被挡下来的链接数（指向别的书 / 推荐位 / 广告）。
  int skipped = 0;

  /// 前几条被挡的地址（报给用户时给样例，最多 3 条）。
  final List<String> samples = <String>[];

  /// 用更准的范围替换（保留已记录的跳过数）。
  void updateScope(BookUrlScope next) => scope = next;

  bool allows(String url) {
    if (scope.accepts(url)) return true;
    skipped++;
    if (samples.length < 3) samples.add(url);
    return false;
  }
}

/// 路径里的「[书 ID 词]/[数字]」对，如 `/Novel/730611/MainIndex/` → `(novel, 730611)`。
///
/// SF 一族的 `b` / `i` / `novel` 都归一到同一个词 `novel`：`/i/730611/`（目录）与
/// `/b/666497/`（别的书详情）是**不同书**，但词必须同源才比得出来。
List<(String, String)> bookWordIdsOf(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return const [];
  return _bookWordIdsOfUri(u);
}

List<(String, String)> _bookWordIdsOfUri(Uri u) {
  final sf = _isSfHostUri(u);
  final segs = u.pathSegments;
  final out = <(String, String)>[];
  for (var i = 0; i + 1 < segs.length; i++) {
    final raw = segs[i].toLowerCase();
    var w = raw;
    if (sf && _kSfBookWords.contains(raw)) {
      w = 'novel';
    } else if (!_kBookWords.contains(raw)) {
      continue;
    }
    final next = segs[i + 1];
    if (_kBookIdDigitsRe.hasMatch(next)) out.add((w, next));
  }
  return out;
}

/// 路径形状：数字归一成 `#`、分页后缀 `_2` 也归一掉。
///
/// `/c/8857908/` → `c/#/`；`/c/8857908_2/` → `c/#/`（原站把一章拆成两页）；
/// `/book/123/45678.html` → `book/#/#.html`。
String shapeOf(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return '';
  return _shapeOfUri(u);
}

String _shapeOfUri(Uri u) {
  final segs = <String>[];
  for (final raw in u.pathSegments) {
    var t = raw.toLowerCase();
    if (t.isEmpty) continue;
    // `12345_2.html` / `12345_2` → 去掉分页后缀再归数字。
    t = t.replaceAll(_kPageSuffixRe, '').replaceAll(_kDigitsRe, '#');
    segs.add(t);
  }
  final tail = u.path.endsWith('/') && segs.isNotEmpty ? '/' : '';
  return '${segs.join('/')}$tail';
}

/// SF 目录页的章节表：`div.mulu`（卷名）+ 紧随的 `ul.mulu_list` 里的全部
/// `<a href="/c/<id>/">`，按 DOM 顺序。
///
/// 【为什么不靠通用分块】SF 的 6 卷各在一个 `ul.mulu_list` 里，章节地址是
/// `/c/<章ID>/` —— **每一章的目录段都不一样**，通用的「同目录才算同一本书」
/// 判据会从中丢掉整卷（实测 765 章只剩 648，第四卷、第六卷全没了）。这里的
/// 形状判据是站方自己给的（`div.mulu` 紧跟卷的 `ul.mulu_list`），不猜。
///
/// 【为什么章节 host 一律改写成 `m.sfacg.com`】这是「目录一条也抓不到」的真因：
/// `book.sfacg.com/Novel/<id>/MainIndex/` 给出的章节是**相对链接** `/c/<id>/`，
/// 解析成 `book.sfacg.com/c/<id>/`；可正文只在 `m.sfacg.com/c/<id>/`。
/// 抓 `book.` 那一支拿到的是「糟糕,页面找不到了」（HTTP 200，正文 107 字），
/// 每一章都这样 → 整本 0 章。App 自己的站点适配器（`_sfToc`）也是把章节地址
/// 统一写成 `https://m.sfacg.com/c/<cid>/`，这里跟它对齐。
List<TocEntry> sfTocEntries(String html, {required String baseUrl}) {
  final out = <TocEntry>[];
  final seen = <String>{};
  const sel = 'ul.mulu_list a[href]';
  final native = GoHtmlNative.query(html, const [
    GoQuery.allAttr(sel, 'href'),
    GoQuery.allText(sel),
  ]);
  if (native != null &&
      native.length == 2 &&
      native[0].length == native[1].length) {
    final hrefs = native[0];
    final texts = native[1];
    for (var i = 0; i < hrefs.length; i++) {
      final href = hrefs[i].trim();
      if (href.isEmpty ||
          href.startsWith('javascript:') ||
          href.startsWith('#')) {
        continue;
      }
      final url = sfChapterUrl(href) ?? absUrl(baseUrl, href);
      if (url.isEmpty || !seen.add(url)) continue;
      final title = texts[i].replaceAll(_kWsRe, ' ').trim();
      if (title.isEmpty) continue;
      out.add(TocEntry(title: title, url: url, index: out.length));
    }
    return out;
  }
  final doc = html_parser.parse(html);
  for (final ul in doc.querySelectorAll('ul.mulu_list')) {
    for (final a in ul.querySelectorAll('a[href]')) {
      final href = (a.attributes['href'] ?? '').trim();
      if (href.isEmpty ||
          href.startsWith('javascript:') ||
          href.startsWith('#')) {
        continue;
      }
      final url = sfChapterUrl(href) ?? absUrl(baseUrl, href);
      if (url.isEmpty || !seen.add(url)) continue;
      final title = a.text.replaceAll(_kWsRe, ' ').trim();
      if (title.isEmpty) continue;
      out.add(TocEntry(title: title, url: url, index: out.length));
    }
  }
  return out;
}

/// SF 章节地址归一：`/c/<id>/`、`https://book.sfacg.com/c/<id>/`、
/// `.../c/<id>_2/` 一律成 `https://m.sfacg.com/c/<id>/`。
///
/// 不是 SF 章节链接就返回 null，让调用方按原样解析。
String? sfChapterUrl(String href) {
  final m = _kSfChapterRe.firstMatch(href);
  if (m == null) return null;
  return 'https://m.sfacg.com/c/${m.group(1)}/';
}

String absUrl(String base, String href) {
  try {
    return Uri.parse(base).resolve(href).toString();
  } catch (_) {
    return '';
  }
}
