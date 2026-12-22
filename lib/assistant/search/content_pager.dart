/// 正文分页的「规则版」续抓：`ruleContent.nextContentUrl` 的落地实现。
///
/// 【为什么不能只靠 page_pager】
/// `page_pager.findContentNextPage` 的判据是「文字像下一页 + 同模板 + 页码 +1」，
/// 这套判据对 `12345_2.html` / `?page=2` 都够用，但有一类站过不去：
///
///   · 笔趣阁系（biqu5200 / 4020xs / fushubook 等）把**后半页**的链接字面上写成
///     「下一章」，href 才是 `119756_2.html`；
///   · page_pager 见到「下一章」三个字一律拒绝（硬规则：不把真·下一章拼进正文），
///     于是只抓到 `第(1/3)页` 那一小段，一章正文只剩 1/3。
///   · 还有 `m.qudushu.com` 这种页码写法是 `138693767_2/` 且同样标「下一章」的。
///
/// 这类站只能由**书源自己**声明后半页在哪 —— 正是 Legado 的
/// `ruleContent.nextContentUrl` 的用途。本文件只负责两件事：按规则取地址，
/// 再用「章节基址」判据确认它确实是同一章的后半段（而不是下一章）。
library;

import '../../data/rule_eval.dart';

/// 一页的「章节基址」：同基址的页属于同一章的不同分页。
///
///   `/0/107/119756.html`      → `/0/107/119756.html`
///   `/0/107/119756_2.html`    → `/0/107/119756.html`
///   `/html/1068261/138693767_3/` → `/html/1068261/138693767/`
///   `/segment/260868/1.html?page=3` → `/segment/260868/1.html`
///
/// 分页参数（page/p/pn/pageno/pagenum/pageindex）整条丢掉；其它 query 原样保留 ——
/// 有些站靠 `?cid=123` 区分书，剃光了会指到别的书。
///
/// 【末段纯数字为什么不剥】`www.biquw.com` 的章节地址是
/// `/book/166988/63961893.html` —— 末段数字是**章号本身**。若把它也当页码剃掉
/// （`63961893` / `63961894` 归一成同一个），相邻两章就会被判成同一章。
/// 防「把下一章当下一页」要靠 [pageSaysMultiPage]，不能靠这里动刀。
final RegExp _chapterSuffix3Re = RegExp(r'[_-]\d{1,3}(?=(/|\.\w+)?$)');
final RegExp _samePageSuffix4Re = RegExp(r'[_-]\d{1,4}(?=(/|\.\w+)?$)');
final RegExp _totalPagesRe = RegExp(
  r'[（(]?\s*第\s*[（(]?\s*\d+\s*[/／]\s*(\d+)\s*[)）]?\s*页',
);

String chapterKey(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null) return url.trim();
  var path = u.path.replaceAll(_chapterSuffix3Re, '');
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final keep = <String, String>{};
  for (final e in u.queryParameters.entries) {
    final k = e.key.toLowerCase();
    if (k == 'page' ||
        k == 'p' ||
        k == 'pn' ||
        k == 'pageno' ||
        k == 'pagenum' ||
        k == 'pageindex') {
      continue;
    }
    keep[e.key] = e.value;
  }
  final q = keep.isEmpty
      ? ''
      : '?${keep.entries.map((e) => '${e.key}=${e.value}').join('&')}';
  return '${u.host}$path$q';
}

/// 页面是否**自报多页**（`第(1/3)页` 且分母 > 1）。
///
/// 【为什么需要这道闸】`page_pager.findContentNextPage` 的同模板+页码 +1 判据
/// 对「同章分页」和「相邻两章」是分不开的：`www.biquw.com` 的章节地址是
/// `/book/166988/63961893.html`，下一章就是 `63961894.html` —— 同模板、页码
/// 恰好 +1，于是一路串下去，一章变成 1060 段 / 3 万字（实测）。
///
/// 真正的分页一定会在页面上**自报**「第 x/y 页」。没有这个标记的页面，
/// `findContentNextPage` 的结果只可能是下一章，必须弃用。
bool pageSaysMultiPage(String html) {
  final t = totalPagesOf(html);
  return t != null && t > 1;
}

/// 页脚里 `(第2/3页)` / `第(2/3)页` 的总页数。取不到返回 null。
///
/// 用来在**末页**收手：有的站末页的链接仍写「下一章」且基址碰巧不变，
/// 但页码已经 `(第3/3页)`，看到它就该停。
int? totalPagesOf(String html) {
  final m = _totalPagesRe.firstMatch(html);
  if (m == null) return null;
  return int.tryParse(m.group(1) ?? '');
}

/// [nextUrl] 是否与本页属于**同一页码序列**（同文件 `_N` 后缀页 / `?page=N`）。
///
/// 【为什么要这道闸】`page_pager.findContentNextPage` 的判据是「像下一页 +
/// 同模板 + 页码 +1」，这对 `_2` 后缀页够用，但分不清「同章第 2 页」与
/// 「下一章」：`www.biquw.com` 的章节地址是 `/book/166988/63961893.html`，
/// 下一章正好是 `63961894.html` —— 同模板、页码 +1，于是一路串下去，实测
/// 一章被拼成 1060 段 / 30089 字（把后面几十章都并进来了）。
///
/// 同页码序列只有两种合法写法：同文件 `_N` 后缀（`155234112_2.html`），
/// 或纯分页 query（`?page=2`）。章号本身变了（`63961893` → `63961894`）就
/// 必须另有「第 x/y 页」自报标记才肯认，见 [pageSaysMultiPage]。
bool samePageSeries(String nextUrl, String currentUrl) {
  final a = Uri.tryParse(nextUrl.trim());
  final b = Uri.tryParse(currentUrl.trim());
  if (a == null || b == null) return false;
  if (a.host != b.host) return false;
  String norm(Uri u) {
    var p = u.path.replaceAll(_samePageSuffix4Re, '');
    if (p.length > 1 && p.endsWith('/')) p = p.substring(0, p.length - 1);
    final keep = <String>[];
    for (final e in u.queryParameters.entries) {
      final k = e.key.toLowerCase();
      if (k == 'page' ||
          k == 'p' ||
          k == 'pn' ||
          k == 'pageno' ||
          k == 'pagenum' ||
          k == 'pageindex') {
        continue;
      }
      keep.add('${e.key}=${e.value}');
    }
    keep.sort();
    return '$p?${keep.join('&')}';
  }

  return norm(a) == norm(b);
}

/// 用 `nextContentUrl` 规则找本章下一页。
///
/// 返回 `null` = 本章到此为止（规则取不到、或推出的地址属于别章）。
Future<String?> nextSamePageUrl(
  String html, {
  required String currentUrl,
  required String rule,
}) async {
  final r = rule.trim();
  if (r.isEmpty) return null;
  final String href;
  try {
    final doc = RuleDoc(raw: html, baseUrl: currentUrl);
    href = (await RuleEval.strOfDoc(r, doc)).trim();
  } catch (_) {
    return null;
  }
  if (href.isEmpty) return null;
  if (href.startsWith('javascript:') || href.startsWith('#')) return null;

  final String url;
  try {
    url = Uri.parse(currentUrl).resolve(href).toString();
  } catch (_) {
    return null;
  }
  if (url == currentUrl) return null;
  // 同章判据：基址一致才是后半段；`119756_2` → `119757` 这种一律不认。
  if (chapterKey(url) != chapterKey(currentUrl)) return null;
  return url;
}
