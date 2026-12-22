/// AI 助手 · Z-Library 适配器
///
/// 两条路并存，**EAPI 优先、HTML 兜底**：
///
///  1. **EAPI**（参照开源项目 `heartleo/zlib`）：`/eapi/book/search` 返回结构化
///     JSON，字段全（标题/作者/年份/语言/大小/简介/格式），且结果 id 是
///     `id:hash` —— 登录后能直接换下载直链。这是「去 zlibry 拿数据」的主路径。
///     匿名也能搜（下载才强制登录）。
///  2. **HTML 公开检索页**（旧实现，保留）：EAPI 域名全挂时抓 `/s/{query}`
///     的 `z-bookcard` / `resItemBox`。这条只能搜不能下（下载要登录/额度）。
///
/// 任何一步失败都不抛栈：EAPI 失败自动退 HTML；两条都空才给可读错误。
library;

import 'package:html/parser.dart' as html;

import '../../data/go_html_native.dart';
import '../../lit/lit_models.dart';
import '../../lit/lit_net.dart';
import 'zlib_account.dart';
import 'zlib_eapi.dart';

final RegExp _kBookPathRe = RegExp(r'/book/(\d+)/([A-Za-z0-9]+)');
final RegExp _kWsRe = RegExp(r'\s+');

class ZlibSource {
  static const id = 'zlib';
  static const name = 'Z-Library';

  /// HTML 兜底用的镜像（顺序即尝试顺序）。
  static const hosts = <String>[
    'https://zh.z-lib.gs',
    'https://z-lib.gs',
    'https://z-lib.fm',
    'https://singlelogin.re',
  ];

  /// 构造一个带当前账号凭证的 EAPI 客户端。
  static ZlibEapi eapiClient() {
    final acc = ZlibAccount.instance;
    return ZlibEapi(
      domain: acc.domain,
      userId: acc.userId,
      userKey: acc.userKey,
    );
  }

  /// 检索。EAPI 优先，失败退 HTML。
  Future<List<LitHit>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];

    Object? eapiErr;
    try {
      final hits = await eapiClient().search(q);
      if (hits.isNotEmpty) return hits;
    } catch (e) {
      eapiErr = e;
    }

    Object? htmlErr;
    try {
      final hits = await _searchHtml(q);
      if (hits.isNotEmpty) return hits;
    } catch (e) {
      htmlErr = e;
    }

    throw LitNetException(
      'Z-Library 检索失败（EAPI：${eapiErr ?? '无结果'}；网页：${htmlErr ?? '无结果'}）',
    );
  }

  /// HTML 公开检索页（旧实现）。返回空列表 = 该镜像没解析到结果。
  Future<List<LitHit>> _searchHtml(String q) async {
    Object? last;
    for (final host in hosts) {
      try {
        final uri = Uri.parse('$host/s/${Uri.encodeComponent(q)}');
        final res = await LitNet.getRetry(uri, tries: 1);
        if (!res.ok) {
          last = 'HTTP ${res.status}';
          continue;
        }
        final hits = _parse(res.text, host);
        if (hits.isNotEmpty) return hits;
        last = '页面结构已变，未解析到结果';
      } catch (e) {
        last = e;
      }
    }
    throw LitNetException('Z-Library 网页检索失败（$last）');
  }

  /// 解析结果页。Z-Library 新版用 `z-bookcard` 自定义元素 / `resItemBox` 老版。
  static List<LitHit> _parse(String source, String host) {
    final nr = GoHtmlNative.query(source, const [
      GoQuery.allAttrPresent('z-bookcard', 'href\u001fdata-href'),
      GoQuery.allAttrOrText('z-bookcard', 'title', '[slot="title"]'),
      GoQuery.allAttrOrText('z-bookcard', 'author', '[slot="author"]'),
      GoQuery.allAttr('z-bookcard', 'extension'),
      GoQuery.allAttr('z-bookcard', 'filesize'),
      GoQuery.allAttr('z-bookcard', 'language'),
      GoQuery.allFirstAttr(
        'div.resItemBox, div.book-item',
        'h3 a, a[href*="/book/"]',
        'href',
      ),
      GoQuery.allFirstText(
        'div.resItemBox, div.book-item',
        'h3 a, a[href*="/book/"]',
      ),
      GoQuery.allFirstText(
        'div.resItemBox, div.book-item',
        '.authors, .color1',
      ),
    ]);
    if (nr != null &&
        nr.length == 9 &&
        nr[0].length == nr[1].length &&
        nr[0].length == nr[2].length &&
        nr[0].length == nr[3].length &&
        nr[0].length == nr[4].length &&
        nr[0].length == nr[5].length &&
        nr[6].length == nr[7].length &&
        nr[6].length == nr[8].length) {
      final out = <LitHit>[];
      for (var i = 0; i < nr[0].length; i++) {
        final href = nr[0][i];
        final m = _kBookPathRe.firstMatch(href);
        if (m == null) continue;
        final bookId = '${m.group(1)}/${m.group(2)}';
        final title = nr[1][i].trim();
        if (title.isEmpty) continue;
        final author = nr[2][i].trim();
        out.add(
          LitHit(
            source: id,
            id: bookId,
            title: _squash(title),
            author: _squash(author),
            ext: nr[3][i].trim().toLowerCase(),
            size: nr[4][i].trim(),
            language: nr[5][i].trim(),
            detailUrl: href.startsWith('http') ? href : '$host$href',
          ),
        );
      }
      if (out.isNotEmpty) return out;
      for (var i = 0; i < nr[6].length; i++) {
        final href = nr[6][i];
        final m = _kBookPathRe.firstMatch(href);
        if (m == null) continue;
        final title = _squash(nr[7][i]);
        if (title.isEmpty) continue;
        out.add(
          LitHit(
            source: id,
            id: '${m.group(1)}/${m.group(2)}',
            title: title,
            author: _squash(nr[8][i]),
            detailUrl: href.startsWith('http') ? href : '$host$href',
          ),
        );
      }
      return out;
    }
    final doc = html.parse(source);
    final out = <LitHit>[];

    // 方案 1：新版 `<z-bookcard>`，属性里有 href/title/author
    final cards = doc.querySelectorAll('z-bookcard');
    for (final c in cards) {
      final href = c.attributes['href'] ?? c.attributes['data-href'] ?? '';
      final m = _kBookPathRe.firstMatch(href);
      if (m == null) continue;
      // HTML 路径拿不到 hash 之外的稳定引用，仍用 `id/hash` 冒号外的斜杠形式，
      // 下载走详情页；EAPI 命中则是 `id:hash`，两条互不混淆。
      final bookId = '${m.group(1)}/${m.group(2)}';
      final title =
          (c.attributes['title'] ??
                  c.querySelector('[slot="title"]')?.text ??
                  '')
              .trim();
      if (title.isEmpty) continue;
      final author =
          (c.attributes['author'] ??
                  c.querySelector('[slot="author"]')?.text ??
                  '')
              .trim();
      final ext = (c.attributes['extension'] ?? '').trim().toLowerCase();
      final size = (c.attributes['filesize'] ?? '').trim();
      final lang = (c.attributes['language'] ?? '').trim();
      out.add(
        LitHit(
          source: id,
          id: bookId,
          title: _squash(title),
          author: _squash(author),
          ext: ext,
          size: size,
          language: lang,
          detailUrl: href.startsWith('http') ? href : '$host$href',
        ),
      );
    }
    if (out.isNotEmpty) return out;

    // 方案 2：老版 `div.resItemBox` + `h3 a` 链接
    for (final box in doc.querySelectorAll('div.resItemBox, div.book-item')) {
      final a = box.querySelector('h3 a, a[href*="/book/"]');
      final href = a?.attributes['href'] ?? '';
      final m = _kBookPathRe.firstMatch(href);
      if (m == null) continue;
      final title = _squash(a?.text ?? '');
      if (title.isEmpty) continue;
      final author = _squash(
        box.querySelector('.authors, .color1')?.text ?? '',
      );
      out.add(
        LitHit(
          source: id,
          id: '${m.group(1)}/${m.group(2)}',
          title: title,
          author: author,
          detailUrl: href.startsWith('http') ? href : '$host$href',
        ),
      );
    }
    return out;
  }

  static String _squash(String s) => s.replaceAll(_kWsRe, ' ').trim();
}
