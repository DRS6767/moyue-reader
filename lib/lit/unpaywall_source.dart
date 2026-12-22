/// Unpaywall 适配器：给一个 DOI，告诉你「这篇论文有没有合法的开放获取全文」，
/// 有则给出可直接下载的 URL。
///
/// 【为什么必须排在 Sci-Hub 前面】
/// Sci-Hub 是绕过付费墙的灰色渠道；Unpaywall 索引的是出版社自己放出来的
/// OA 版本（CC 协议、机构库、PMC、arXiv accepted version…）。同一篇论文，
/// 先问 Unpaywall 能拿到合法全文时就没有任何理由去走灰色链路。
/// 所以下载链改成：**Unpaywall → Sci-Hub**，而不是原来的「Crossref → Sci-Hub」。
///
/// 【不要 key，但要一个邮箱】
/// `api.unpaywall.org/v2/{doi}?email=` 的 email 是使用协议要求的联系标识，
/// 不是账号、不做鉴权、不校验真实性（实测任意格式都能通）。放在 query 里
/// 是为了让对方在异常流量时能联系到使用者，这是它唯一的用途。
///
/// 实测（2026-12，境内无代理直连）：`api.unpaywall.org` **200**，无需代理。
/// 同一批实测里 `api.openalex.org` / `openlibrary.org` / `gutendex.com` /
/// `europepmc.org` / `core.ac.uk` / `library.oapen.org` 全部 000 不可达 ——
/// 所以本文件只接 Unpaywall，不要被那些「十个免 key 源」的宣传误导。
library;

import 'dart:convert';

import 'lit_models.dart';
import 'lit_net.dart';

class UnpaywallSource {
  static const id = 'unpaywall';
  static const name = 'Unpaywall';

  static const api = 'https://api.unpaywall.org/v2';

  /// 联系邮箱。Unpaywall 的使用条款要求带一个，不做鉴权。
  /// 用户可在设置里换成自己的（见 [emailOf]），默认给项目邮箱。
  static const defaultEmail = 'reader@moyue.app';

  /// 允许调用方传入自己的邮箱（将来接设置页时用得到）。
  static String emailOf(String? override) {
    final e = (override ?? '').trim();
    return e.isEmpty ? defaultEmail : e;
  }

  static final _doiRe = RegExp(
    r'(10\.\d{4,9}/[-._;()/:a-zA-Z0-9]+)',
    caseSensitive: false,
  );
  static final RegExp _doiTailRe = RegExp(r'[.,;)]+$');

  /// 从任意查询串 / URL 里挖出 DOI；没有返回 null。
  static String? doiOf(String query) {
    final q = query.trim();
    if (!q.toLowerCase().contains('10.')) return null;
    final m = _doiRe.firstMatch(q);
    if (m == null) return null;
    return m.group(1)!.replaceAll(_doiTailRe, '');
  }

  /// 查一个 DOI 的 OA 情况。**永不抛异常**：拿不到就返回 null。
  ///
  /// 两条分支都会给出结果：
  ///  · 能直接下 PDF → `directUrl` 有值，点下载就走直链；
  ///  · 有合法 OA 但要人点一下（PMC / 机构库落地页）→ `directUrl` 为 null，
  ///    结果照样列出来，详情页给「去原文页读」入口。
  /// 返回 null 只有两种情况：查询里没有 DOI，或这个 DOI 确实没有免费全文。
  ///
  /// 为什么吞异常：这条链路是「下载前的加分项」，它挂了应该退回 Sci-Hub，
  /// 而不是让整次下载失败。
  Future<LitHit?> lookup(String query, {String? email}) async {
    final doi = doiOf(query);
    if (doi == null) return null;
    try {
      final uri = Uri.parse('$api/${Uri.encodeComponent(doi)}')
          .replace(queryParameters: {'email': emailOf(email)});
      final res = await LitNet.getRetry(
        uri,
        headers: LitNet.baseHeaders()..['Accept'] = 'application/json',
        tries: 1,
        timeout: const Duration(seconds: 15),
      );
      if (!res.ok) return null;
      return parse(res.text, doi) ?? probeLanding(res.text, doi);
    } catch (_) {
      return null;
    }
  }

  /// 解析 `/v2/{doi}` 的返回。抽成静态以便离线单测。
  ///
  /// **只有「能直接下 PDF」才算命中** —— `is_oa` 为真但只有落地页的情况很常见
  /// （实测 `10.1038/nature12373`：6 个 location 里 1 个给 arXiv PDF、其余是
  /// PMC / Zenodo 落地页），这时返回 null，由 [probeLanding] 走「有免费全文但
  /// 要人点一下」的分支，文案与「查无 OA」分开。
  static LitHit? parse(String body, String doi) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
    final oa = j['is_oa'];
    if (oa is! bool || !oa) return null;

    final pdf = bestPdfUrl(j);
    if (pdf == null) return null;

    return _hitOf(j, doi, directUrl: pdf);
  }

  /// 「有合法 OA 但拿不到 PDF 直链」时返回的那些元信息 + 落地页。
  ///
  /// 用 [parse] 判断有没有直链（null 不代表没有 OA），再用它区分两件事：
  /// ① 查无 OA；② 有免费全文、只是要人点一下。
  static LitHit? probeLanding(String body, String doi) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
    if (j['is_oa'] != true) return null;
    final landing = landingUrl(j);
    if (landing == null) return null;
    // 已经有 PDF 直链的走 [parse]，这里只管「没直链」的情况。
    if (bestPdfUrl(j) != null) return null;
    return _hitOf(j, doi, directUrl: null, landing: landing);
  }

  /// 「这条命中只给了原文落地页，没有可下的直链」。
  ///
  /// 为什么这个判定必须放在源这一侧、而不是让界面看 `directUrl == null`：
  /// Libgen 的 `directUrl` 也常常是 null，但那只是「还没去换票据」，下载链路
  /// 是通的。两者的 null 长得一样、含义相反 —— 界面自己判就会把 Libgen 的
  /// 正常条目也锁死成「不能下载」。
  ///
  /// 抽成静态函数是为了可测：界面上的按钮是否可点，靠的就是这一条。
  static bool isLandingOnly(LitHit hit) {
    if (hit.source != id) return false;
    if ((hit.directUrl ?? '').isNotEmpty) return false;
    return hit.detailUrl.toLowerCase().startsWith('http');
  }

  static LitHit _hitOf(
    Map<String, dynamic> j,
    String doi, {
    required String? directUrl,
    String? landing,
  }) {
    return LitHit(
      source: id,
      id: doi,
      title: (j['title']?.toString() ?? '').trim().isEmpty
          ? doi
          : j['title'].toString().trim(),
      author: _authors(j['z_authors']),
      year: j['year']?.toString() ?? '',
      language: '',
      publisher: (j['journal_name'] ?? j['publisher'])?.toString() ?? '',
      // 摘要字段是 `abstract`，Unpaywall 默认不返回（要 `?format=raw` 且不稳定），
      // 这里不编内容，留空。
      summary: '',
      ext: 'pdf',
      // detailUrl 优先给「能读全文的页面」，没有就给 doi.org
      detailUrl:
          landing ??
          ((j['doi_url']?.toString().isNotEmpty ?? false)
              ? j['doi_url'].toString()
              : 'https://doi.org/$doi'),
      directUrl: directUrl,
    );
  }

  /// 找一条能直接下 PDF 的地址：先 `best_oa_location`，再遍历 `oa_locations`。
  ///
  /// 只看 `url_for_pdf`：`url` 通常是落地页，`someUrlForPdf` 不存在这个字段。
  static String? bestPdfUrl(Map<String, dynamic> j) {
    final best = (j['best_oa_location'] as Map?)?.cast<String, dynamic>();
    final fromBest = _pdfOf(best);
    if (fromBest != null) return fromBest;
    for (final e in (j['oa_locations'] as List? ?? const [])) {
      final loc = (e as Map?)?.cast<String, dynamic>();
      final u = _pdfOf(loc);
      if (u != null) return u;
    }
    return null;
  }

  /// 没有 PDF 时的「合法 OA 落地页」。
  ///
  /// 为什么需要它：实测很多论文 `is_oa == true` 但**所有 location 的
  /// `url_for_pdf` 都是 null**，只有一个 PMC 文章页（`10.1038/nature12373`
  /// 就是典型）。这时给用户的正确回答不是「没有开放获取版本」——那是错的，
  /// 明明有合法免费全文，只是要人点一下。所以把落地页带出去，让详情页给一个
  /// 「去原文页读」的入口。
  static String? landingUrl(Map<String, dynamic> j) {
    String? ok(Object? raw) {
      final u = raw?.toString().trim() ?? '';
      if (u.isEmpty) return null;
      if (!u.startsWith('http://') && !u.startsWith('https://')) return null;
      return u;
    }

    final best = (j['best_oa_location'] as Map?)?.cast<String, dynamic>();
    final fromBest = ok(best?['url']);
    if (fromBest != null) return fromBest;
    for (final e in (j['oa_locations'] as List? ?? const [])) {
      final loc = (e as Map?)?.cast<String, dynamic>();
      final u = ok(loc?['url']);
      if (u != null) return u;
    }
    return ok(j['doi_url']);
  }

  static String? _pdfOf(Map<String, dynamic>? loc) {
    if (loc == null) return null;
    final u = loc['url_for_pdf']?.toString().trim() ?? '';
    if (u.isEmpty) return null;
    // 只接受 http(s)：出现过 `ftp://` 与协议相对地址，下载器处理不了
    if (!u.startsWith('http://') && !u.startsWith('https://')) return null;
    return u;
  }

  /// 从 `z_authors` 拼作者串。
  ///
  /// **必须同时认 `raw_author_name`**：实测（2026-12）`/v2/{doi}` 返回的作者项
  /// 长这样 —— `{"author_position":"first","raw_author_name":"G. Kucsko", …}`，
  /// **没有 `given` / `family`**。只读那两个字段的话，详情页作者永远是空。
  static String _authors(Object? raw) {
    final list = (raw as List? ?? const []);
    final names = <String>[];
    for (final e in list) {
      // 少数情况下是纯字符串
      if (e is String) {
        final s = e.trim();
        if (s.isNotEmpty) names.add(s);
        continue;
      }
      final m = (e as Map?)?.cast<String, dynamic>();
      if (m == null) continue;
      final family = m['family']?.toString().trim() ?? '';
      final given = m['given']?.toString().trim() ?? '';
      if (family.isNotEmpty || given.isNotEmpty) {
        names.add(given.isEmpty ? family : '$given $family');
        continue;
      }
      final rawName = (m['raw_author_name'] ?? m['name'] ?? m['author'] ?? '')
          .toString()
          .trim();
      if (rawName.isNotEmpty) names.add(rawName);
    }
    return names.join(', ');
  }
}
