/// arXiv 适配器（官方 Atom API）。
///
/// 境内可直连，但 **API 有速率限制**：短时间多次请求会回 `429 Rate exceeded.`，
/// 所以这里只做"一次检索一次请求"，并且把 429 翻成人话，不重试轰炸。
library;

import 'arxiv_native.dart';
import 'lit_models.dart';
import 'lit_net.dart';

class ArxivSource {
  static const id = 'arxiv';
  static const name = 'arXiv';
  static const host = 'https://export.arxiv.org';

  static final RegExp _kWsRe = RegExp(r'\s+');
  static final RegExp _kPdfReA = RegExp(
    r'<link[^>]*title="pdf"[^>]*href="([^"]+)"',
  );
  static final RegExp _kPdfReB = RegExp(
    r'<link[^>]*href="([^"]+)"[^>]*title="pdf"',
  );
  static final Map<String, RegExp> _kTagReCache = <String, RegExp>{};

  static RegExp _tagRe(String name) => _kTagReCache.putIfAbsent(
    name,
    () => RegExp(
      '<$name[^>]*>(.*?)</$name>',
      dotAll: true,
      caseSensitive: false,
    ),
  );

  Uri searchUri(String query, {int max = 20}) => Uri.parse('$host/api/query')
      .replace(
        queryParameters: {
          'search_query': 'all:"$query"',
          'start': '0',
          'max_results': '$max',
        },
      );

  Future<List<LitHit>> search(String query, {int max = 20}) async {
    final res = await LitNet.getRetry(
      searchUri(query, max: max),
      headers: LitNet.baseHeaders(),
      tries: 2,
      timeout: const Duration(seconds: 25),
    );
    if (res.status == 429) {
      throw LitNetException('arXiv 限流了，等 1 分钟再搜');
    }
    if (!res.ok) throw LitNetException('arXiv 检索失败：HTTP ${res.status}');
    return parseFeed(res.text);
  }

  /// Atom 解析。用正则是刻意的：`package:html` 会把带命名空间的 Atom 当怪异
  /// HTML 处理，条目顺序和 link 属性都会丢。
  static List<LitHit> parseFeed(String xml) {
    final nativeItems = ArxivNative.parse(xml);
    if (nativeItems != null) {
      return [
        for (final it in nativeItems)
          LitHit(
            source: id,
            id: it.id,
            title: it.title,
            author: it.author,
            year: it.year,
            language: 'English',
            summary: it.summary,
            ext: 'pdf',
            size: '',
            detailUrl: 'https://arxiv.org/abs/${it.id}',
            directUrl: it.directUrl,
          ),
      ];
    }
    final out = <LitHit>[];
    for (final chunk in xml.split('<entry>').skip(1)) {
      final entry = chunk.split('</entry>').first;
      final title = _tag(entry, 'title').replaceAll(_kWsRe, ' ').trim();
      if (title.isEmpty) continue;
      final rawId = _tag(entry, 'id').trim();
      final arxivId = rawId.contains('/abs/')
          ? rawId.split('/abs/').last
          : rawId;
      final published = _tag(entry, 'published');
      final year = published.length >= 4 ? published.substring(0, 4) : '';
      final author = _allTags(entry, 'name').firstOrNull?.trim() ?? '';
      final summary = _tag(
        entry,
        'summary',
      ).replaceAll(_kWsRe, ' ').trim();
      final pdf =
          _kPdfReA.firstMatch(entry)?.group(1) ??
          _kPdfReB.firstMatch(entry)?.group(1);
      if (pdf == null) continue;
      out.add(
        LitHit(
          source: id,
          id: arxivId,
          title: title,
          author: author,
          year: year,
          language: 'English',
          summary: summary,
          ext: 'pdf',
          size: '',
          detailUrl: 'https://arxiv.org/abs/$arxivId',
          directUrl: pdf.replaceFirst('http://', 'https://'),
        ),
      );
    }
    return out;
  }

  static String _tag(String s, String name) {
    final m = _tagRe(name).firstMatch(s);
    if (m == null) return '';
    return m
        .group(1)!
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
  }

  static Iterable<String> _allTags(String s, String name) =>
      _tagRe(name).allMatches(s).map(
        (m) => m.group(1)!
            .replaceAll('&amp;', '&')
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>'),
      );
}
