/// Standard Ebooks 适配器（公有领域精校书）。
///
/// 境内可直连。检索是普通 HTML 列表；下载要注意：第一次请求 `.epub` 会回
/// 一个「Your Download Has Started!」的跳转页，真正文件在 `?source=download`。
library;

import 'package:html/parser.dart' as html;

import '../data/go_html_native.dart';
import 'lit_models.dart';
import 'lit_net.dart';

class StandardEbooksSource {
  static const id = 'se';
  static const name = '标准电子书';
  static const host = 'https://standardebooks.org';

  Uri searchUri(String query) =>
      Uri.parse('$host/ebooks').replace(queryParameters: {'query': query});

  Future<List<LitHit>> search(String query) async {
    final res = await LitNet.getRetry(searchUri(query), tries: 2);
    if (!res.ok) throw LitNetException('标准电子书检索失败：HTTP ${res.status}');
    return parseSearch(res.text);
  }

  static final RegExp _kWsRe = RegExp(r'\s+');

  /// 解析检索结果。结果页里同一本书会出现两次（封面链接 + 标题链接），去重。
  static List<LitHit> parseSearch(String source) {
    const sel = 'a[property="schema:url"]';
    final out = <LitHit>[];
    final seen = <String>{};
    void consume(String rawHref, String rawTitle) {
      final href = rawHref;
      if (!href.startsWith('/ebooks/')) return;
      final segs = href.split('/').where((s) => s.isNotEmpty).toList();
      if (segs.length != 3) return; // ebooks / author / slug
      final authorSeg = segs[1];
      final slug = segs[2];
      final title = rawTitle.replaceAll(_kWsRe, ' ').trim();
      // 先确认拿到书名再判重：封面的那个 <a> 里没有 schema:name，
      // 如果先 add 进 seen，后面真正带标题的同 href 会被自己挡掉。
      if (title.isEmpty) return;
      if (!seen.add(href)) return;
      out.add(
        LitHit(
          source: id,
          id: '$authorSeg/$slug',
          title: title,
          author: authorSeg,
          language: 'English',
          ext: 'epub',
          size: '',
          detailUrl: '$host$href',
          directUrl: epubUrlFor(authorSeg, slug),
        ),
      );
    }

    final native = GoHtmlNative.query(source, const [
      GoQuery.allAttr(sel, 'href'),
      GoQuery.allText(sel),
      GoQuery.allFirstText(sel, '[property="schema:name"]'),
      GoQuery.allFirstAttr(sel, '[property="schema:name"]', 'property'),
    ]);
    if (native != null &&
        native.length == 4 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length &&
        native[0].length == native[3].length) {
      final hrefs = native[0];
      final outerTexts = native[1];
      final innerTexts = native[2];
      final innerAttrs = native[3];
      for (var i = 0; i < hrefs.length; i++) {
        // innerAttrs 非空说明确实存在 schema:name 节点，此时即使文本为空
        // 也按旧逻辑取空串，不能回退到外层文本。
        final rawTitle = innerAttrs[i].isNotEmpty
            ? innerTexts[i]
            : outerTexts[i];
        consume(hrefs[i], rawTitle);
      }
      return out;
    }
    final doc = html.parse(source);
    for (final a in doc.querySelectorAll('a[property="schema:url"]')) {
      final href = a.attributes['href'] ?? '';
      final nameEl = a.querySelector('[property="schema:name"]');
      consume(href, nameEl?.text ?? a.text);
    }
    return out;
  }

  /// 直链。少了 `?source=download` 会拿到跳转页而不是文件。
  static String epubUrlFor(String authorSeg, String slug) =>
      '$host/ebooks/$authorSeg/$slug/downloads/${authorSeg}_$slug.epub?source=download';

  /// 固定直链，下载时直接给 `LitNet.download` 用。
  Uri downloadUri(LitHit hit) {
    final parts = hit.id.split('/');
    if (parts.length == 2) return Uri.parse(epubUrlFor(parts[0], parts[1]));
    return Uri.parse(hit.directUrl ?? hit.detailUrl);
  }
}
