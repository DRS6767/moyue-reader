/// Sci-Hub 适配器：按 DOI / 文章页地址取 PDF。
///
/// Sci-Hub 没有"关键词检索"，它是解析器：给它 DOI，它给你 PDF。所以这里的
/// 命中项是"一篇文献"，只有查询串看起来像 DOI 时才参与检索。
///
/// 实测：`sci-hub.st` / `sci-hub.ru` 境内可直连，302 跳到 `sci-net.xyz`，
/// PDF 地址在页面里的 `<iframe src>` 或 `href="/storage/....pdf"`。
library;

import 'lit_models.dart';
import 'lit_net.dart';

class SciHubSource {
  static const id = 'scihub';
  static const name = 'Sci-Hub';

  /// 镜像按顺序试。
  static const hosts = <String>['https://sci-hub.st', 'https://sci-hub.ru'];

  static final _doiRe = RegExp(
    r'(10\.\d{4,9}/[-._;()/:a-zA-Z0-9]+)',
    caseSensitive: false,
  );
  static final RegExp _doiTailRe = RegExp(r'[.,;)]+$');
  static final List<RegExp> _pdfPatterns = <RegExp>[
    RegExp(
      r'''<(?:iframe|embed)[^>]*src\s*=\s*["']([^"']+?\.pdf[^"']*)["']''',
      caseSensitive: false,
    ),
    RegExp(
      r'''(?:href|src)\s*=\s*["']([^"']*/storage/[^"']+?\.pdf[^"']*)["']''',
      caseSensitive: false,
    ),
    RegExp(
      r'''["'](https?://[^"']+?\.pdf[^"']*)["']''',
      caseSensitive: false,
    ),
  ];
  static final RegExp _titleRe = RegExp(
    r'<title>(.*?)</title>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _sciHubPrefixRe = RegExp(
    r'^Sci-?Hub\.?\s*',
    caseSensitive: false,
  );
  static final RegExp _yearRe = RegExp(r'(\d{4})\s*$');
  static final RegExp _tailTrimRe = RegExp(r'[/,]\s*$');

  /// 查询里有没有 DOI。`https://doi.org/10.x/y`、`doi:10.x/y`、纯 DOI 都认。
  static String? doiOf(String query) {
    final q = query.trim();
    if (!q.toLowerCase().contains('10.')) return null;
    final m = _doiRe.firstMatch(q);
    if (m == null) return null;
    // 去掉行尾标点，避免把句号当 DOI 的一部分。
    return m.group(1)!.replaceAll(_doiTailRe, '');
  }

  /// 把 DOI 变成一条可下载的命中。取不到 PDF 就返回空列表。
  Future<List<LitHit>> lookup(String query) async {
    final doi = doiOf(query);
    if (doi == null) return const [];
    Ctx? ctx;
    Object? last;
    for (final host in hosts) {
      try {
        ctx = await _probe(host, doi);
        if (ctx != null) break;
      } catch (e) {
        last = e;
      }
    }
    if (ctx == null) {
      if (last != null) throw LitNetException('Sci-Hub 查询失败（$last）');
      return const [];
    }
    return [
      LitHit(
        source: id,
        id: doi,
        title: ctx.title.isEmpty ? doi : ctx.title,
        year: ctx.year,
        language: '',
        ext: 'pdf',
        detailUrl: 'https://doi.org/$doi',
        directUrl: ctx.pdfUrl,
      ),
    ];
  }

  static Future<Ctx?> _probe(String host, String doi) async {
    // 1) 先不跟随重定向，拿到真正的落地页域名（sci-net.xyz）
    var res = await LitNet.getRetry(
      Uri.parse('$host/$doi'),
      follow: false,
      headers: LitNet.baseHeaders(),
      tries: 2,
    );
    var base = host;
    if (res.location != null && res.location!.isNotEmpty) {
      final landed = Uri.parse(res.location!);
      base = '${landed.scheme}://${landed.host}';
      res = await LitNet.getRetry(
        landed,
        headers: LitNet.baseHeaders(referer: host),
        tries: 2,
      );
    }
    if (!res.ok) return null;
    final htmlText = res.text;
    if (_looksBlocked(htmlText)) return null;
    final pdf = parsePdfUrl(htmlText, base);
    if (pdf == null) return null;
    final meta = parseMeta(htmlText);
    return Ctx(pdfUrl: pdf, title: meta.title, year: meta.year);
  }

  /// 站点被墙/被封时回的是挑战页或空壳，别把它的标题当结果。
  static bool _looksBlocked(String s) {
    final low = s.toLowerCase();
    return low.contains('captcha') ||
        low.contains('ddos-guard') ||
        low.contains('cloudflare');
  }

  /// 从落地页里抠 PDF 地址。两种形态都见过：
  /// `<iframe src = "/storage/2024/.../x.pdf#view=FitH">` 与
  /// `href = "/storage/2024/.../x.pdf"`（等号两侧带空格）。
  static String? parsePdfUrl(String source, String base) {
    for (final re in _pdfPatterns) {
      final m = re.firstMatch(source);
      if (m == null) continue;
      // 去掉 `#view=FitH&navpanes=0` 这类阅读器参数。
      var raw = m.group(1)!.split('#').first.trim();
      if (raw.isEmpty) continue;
      if (raw.startsWith('//')) raw = 'https:$raw';
      if (raw.startsWith('http')) return raw;
      if (raw.startsWith('/')) return '$base$raw';
      return '$base/$raw';
    }
    return null;
  }

  /// `<title>` 里是「Sci-Hub. 文章名 / 期刊, 年份」。
  static ({String title, String year}) parseMeta(String source) {
    final t = _titleRe.firstMatch(source)?.group(1);
    if (t == null) return (title: '', year: '');
    var s = t.replaceAll(_wsRe, ' ').trim();
    s = s.replaceFirst(_sciHubPrefixRe, '');
    var year = '';
    final y = _yearRe.firstMatch(s);
    if (y != null) {
      year = y.group(1)!;
      s = s.substring(0, y.start).trim();
    }
    // 「文章名 / 期刊, 年份」——取斜杠前那段当标题，期刊名不混进来。
    final slash = s.indexOf(' / ');
    if (slash > 0) s = s.substring(0, slash).trim();
    s = s.replaceAll(_tailTrimRe, '').trim();
    return (title: s, year: year);
  }
}

class Ctx {
  final String pdfUrl;
  final String title;
  final String year;
  const Ctx({required this.pdfUrl, required this.title, required this.year});
}
