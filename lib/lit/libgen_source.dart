/// Libgen 适配器。
///
/// 实测结论（2026-11，境内无代理直连）：
/// - `libgen.is/.rs/.st/.la/.li/.gs/.lc` 全部不可达；
///   `libgen.ru/.co/.top` 虽回 200 但是停放页（检索页里一个 md5 都没有），
///   不能当镜像；**只有 `libgen.bz` 与 `libgen.gl` 是真镜像**；
/// - 下载链是 `ads.php?md5=` → `get.php?md5=&key=` → 307 → `cdnN.booksdl.lc`，
///   而 **该 CDN 的 HTTPS 被 SNI 阻断、HTTP 正常**，所以跳转要改写成 http
///   （`https://cdn5.booksdl.lc/...` 直接连会 TLS 断开）；
/// - **票据是一次性的**：对 `get.php?key=` 发过任何请求（连只读响应头也算）
///   之后再下就是 500，详情见 [ticketOf]。
library;

import 'package:html/parser.dart' as html;

import '../data/go_html_native.dart';
import 'lit_models.dart';
import 'lit_net.dart';

class LibgenSource {
  static const id = 'libgen';
  static const name = 'Libgen';

  static final RegExp _kWsRe = RegExp(r'\s+');
  static final RegExp _kMd5Re = RegExp(r'md5=([a-f0-9]{32})');
  static final RegExp _kDlPathRe = RegExp(
    r'''href\s*=\s*["']([^"']*get\.php\?md5=[a-f0-9]{32}&(?:amp;)?key=[A-Z0-9]+)''',
  );
  static final RegExp _kLeadingSlashRe = RegExp(r'^/+');

  /// 镜像按顺序试，第一个通了就用。
  static const hosts = <String>['https://libgen.bz', 'https://libgen.gl'];

  Uri searchUri(String query, {int page = 1, int perPage = 25}) =>
      Uri.parse('${hosts.first}/index.php').replace(
        queryParameters: {
          'req': query,
          'open': '0',
          'res': '$perPage',
          'view': 'simple',
          'phrase': '1',
          'column': 'def',
          if (page > 1) 'page': '$page',
        },
      );

  Future<List<LitHit>> search(String query, {int page = 1}) async {
    Object? last;
    for (final host in hosts) {
      try {
        final uri = Uri.parse('$host/index.php').replace(
          queryParameters: {
            'req': query,
            'open': '0',
            'res': '25',
            'view': 'simple',
            'phrase': '1',
            'column': 'def',
            if (page > 1) 'page': '$page',
          },
        );
        final res = await LitNet.getRetry(uri, tries: 2);
        if (!res.ok) {
          last = 'HTTP ${res.status}';
          continue;
        }
        return parseSearch(res.text, host: host);
      } catch (e) {
        last = e;
      }
    }
    throw LitNetException('Libgen 检索失败（$last）');
  }

  /// 解析 `view=simple` 的结果表。
  ///
  /// 列序：标题(+版次链接) / 作者 / 出版社 / 年份 / 语言 / 页数 / 大小 / 格式 / 镜像。
  static List<LitHit> parseSearch(String source, {String host = ''}) {
    final nat = GoHtmlNative.query(source, const [
      GoQuery.allAttrJoin(
        '#tablelibgen tbody tr',
        'td:nth-child(9) a[href*="md5="]',
        'href',
      ),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(9)'),
      GoQuery.allFirstText('#tablelibgen tbody tr', 'td:nth-child(1) b'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(1)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(2)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(3)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(4)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(5)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(6)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(7)'),
      GoQuery.allTextJoin('#tablelibgen tbody tr', 'td:nth-child(8)'),
    ]);
    if (nat != null &&
        nat.length == 11 &&
        nat.every((c) => c.length == nat[0].length)) {
      final out = <LitHit>[];
      for (var i = 0; i < nat[0].length; i++) {
        if (nat[0][i].isEmpty && nat[1][i].isEmpty) continue;
        final md5 = _kMd5Re.firstMatch(nat[0][i])?.group(1);
        if (md5 == null) continue;
        final bold = nat[2][i].trim();
        var title = bold.isNotEmpty ? bold : nat[3][i].trim();
        title = title.replaceAll(_kWsRe, ' ').trim();
        if (title.isEmpty) continue;
        String cell(int j) => nat[j][i].replaceAll(_kWsRe, ' ').trim();
        out.add(
          LitHit(
            source: id,
            id: md5,
            title: title,
            author: cell(4),
            year: cell(6),
            language: cell(7),
            publisher: cell(5),
            pages: cell(8),
            ext: nat[10][i].trim().toLowerCase(),
            size: cell(9),
            detailUrl: '$host/ads.php?md5=$md5',
          ),
        );
      }
      return out;
    }
    final doc = html.parse(source);
    final table = doc.querySelector('#tablelibgen');
    if (table == null) return const [];
    final out = <LitHit>[];
    for (final tr in table.querySelectorAll('tbody tr')) {
      final tds = tr.querySelectorAll('td');
      if (tds.length < 9) continue;

      final md5 = _kMd5Re.firstMatch(tds[8].outerHtml)?.group(1);
      if (md5 == null) continue;

      // 标题列第一行是书名；后面可能跟着「版次/副标题」链接。
      final titleEl = tds[0].querySelector('b');
      var title = (titleEl?.text ?? '').trim();
      if (title.isEmpty) title = tds[0].text.trim();
      // 换行与多余空白压成单空格，列表里才不会跳行。
      title = title.replaceAll(_kWsRe, ' ').trim();
      if (title.isEmpty) continue;

      String cell(int i) => tds[i].text.replaceAll(_kWsRe, ' ').trim();
      final author = cell(1);
      final publisher = cell(2);
      final year = cell(3);
      final language = cell(4);
      final pages = cell(5);
      final size = cell(6);
      final ext = tds[7].text.trim().toLowerCase();

      out.add(
        LitHit(
          source: id,
          id: md5,
          title: title,
          author: author,
          year: year,
          language: language,
          publisher: publisher,
          pages: pages,
          ext: ext,
          size: size,
          detailUrl: '$host/ads.php?md5=$md5',
        ),
      );
    }
    return out;
  }

  /// 从 `ads.php` 页面取下载票据（`get.php?md5=..&key=..`）。
  static String? parseDownloadPath(String source) {
    final m = _kDlPathRe.firstMatch(source);
    return m?.group(1);
  }

  /// 取下载票据（`get.php?md5=..&key=..`），**只请求 ads.php**。
  ///
  /// 这里绝不能顺手 probe 一下 get.php：那张票据是**一次性**的，
  /// 只要对 `get.php?key=` 发过任何请求（连只读响应头的 HEAD/GET 也算），
  /// 后续真正下载就会拿到 500 或一张 638 字节的 nginx 欢迎页。
  /// 所以把票据原样交给 [LitNet.download]，由它一次请求走到底。
  ///
  /// 返回 null = 这个镜像没给出票据（该换镜像 / 换结果）。
  Future<Uri?> ticketOf(LitHit hit, {String? host}) async {
    final h = host ?? hosts.first;
    final md5 = hit.id;
    final ads = await LitNet.getRetry(
      Uri.parse('$h/ads.php?md5=$md5'),
      headers: LitNet.baseHeaders(referer: '$h/'),
      tries: 2,
    );
    if (!ads.ok) return null;
    final rel = parseDownloadPath(ads.text);
    if (rel == null) return null;
    final u = Uri.parse(rel.replaceAll('&amp;', '&'));
    return u.hasScheme
        ? u
        : Uri.parse('$h/${u.toString().replaceFirst(_kLeadingSlashRe, '')}');
  }

  /// 兼容旧调用：现在只等价于「拿到票据」，不再预先解析最终 CDN 地址。
  ///
  /// 之所以保留这个入口，是因为调用方要的语义是「一个可下载的 URI」，
  /// 而票据本身就是可下载的——它会 302 到 CDN，`LitNet.download` 带着
  /// [LibgenSource.rewriteHop] 手动跟跳，把 https 换成 http。
  Future<Uri> resolveDownload(LitHit hit) async {
    Object? last;
    for (final host in hosts) {
      try {
        final ticket = await ticketOf(hit, host: host);
        if (ticket != null) return ticket;
        last = '取不到下载票据';
      } catch (e) {
        last = e;
      }
    }
    throw LitNetException('Libgen 取直链失败（$last）');
  }

  /// 手动跟跳时的改写：CDN 的 HTTPS 被 SNI 阻断，落到 storage 域就降明文。
  static Uri rewriteHop(Uri next) => forcePlainHttp(next);

  /// CDN 的 TLS 被阻断时退到明文 HTTP。
  ///
  /// 只对 `booksdl.lc` / `libgen` 自家的存储域生效，别的 https 不降级——
  /// 无脑降级会把本来正常的站点也拖到明文。
  static Uri forcePlainHttp(Uri u) {
    if (u.scheme != 'https') return u;
    final h = u.host.toLowerCase();
    const downgradable = [
      'booksdl.lc',
      'libgen.rocks',
      'libgen.li',
      'libgen.bz',
    ];
    final ok = downgradable.any((d) => h == d || h.endsWith('.$d'));
    return ok ? u.replace(scheme: 'http') : u;
  }
}
