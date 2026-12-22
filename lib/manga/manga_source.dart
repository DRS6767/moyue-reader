/// 图源抽象层：每个图源一个实现类，解析规则各自独立。
///
/// 借鉴 Mihon / Kotatsu / Cimoc 的分层：
///   Source（站点能力） → Http（UA/Referer/代理） → Parser（纯函数）
/// 三者互不依赖，新增图源只要实现 [MangaSource] 并在
/// `MangaRepository.sources` 里注册一行，不用碰 UI 和阅读器。
library;

import 'dart:convert';

import '../data/net.dart';
import 'manga_models.dart';
import 'manga_rating.dart';

/// 所有图源共用的 UA。防盗链第一道：必须是常见浏览器 UA。
///
/// 注意这里刻意用**桌面** UA：ac.qq.com 会根据移动 UA 把搜索页 302 到
/// `m.ac.qq.com/search/index`，那是 JS 动态渲染的空壳页，HTML 里没有结果；
/// 桌面 UA 才返回含 `mod_book_cover` 的静态结果列表（实测 2026-11-10）。
/// 图片 CDN 不认 UA，所以阅读页用移动端 UA 取图不受影响。
const String kMangaUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';

abstract class MangaSource {
  /// 稳定短 id，会写进章节虚拟 url（不要随意改，改了旧书架会失联）
  String get id;

  String get name;

  /// 站点根地址。同时用作图片请求的 Referer（ComicPage 传的正是这个）。
  String get baseUrl;

  /// 是否支持搜索；不支持的源只出现在切换列表里
  bool get canSearch => true;

  /// 内容分级。默认普通向；成人站源覆写为 adult，默认不出现在搜索里。
  MangaAgeRating get ageRating => MangaAgeRating.general;

  /// 搜索
  Future<List<MangaBrief>> search(String keyword);

  /// 站点榜单（可选）。推荐页只挑有榜单的稳定源，默认不支持。
  Future<List<MangaBrief>> ranking() async => const [];

  /// 详情 + 章节列表
  Future<MangaDetail> detail(MangaBrief brief);

  /// 一话的图片地址数组
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter);

  /// **图片**请求头。多图源的关键：防盗链 Referer 必须按图源区分，
  /// 不能由阅读器拿一个写死的地址。默认给站点根地址，
  /// 具体图源可覆写为「章节页地址 / 精确 Referer / 特定 UA / 不带 Referer」。
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': baseUrl,
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  /// 统一请求头：UA + Referer + 站点要求的额外头。
  /// 子类可覆写（例如某些站要 Cookie、要 Origin）。
  Map<String, String> headers(String pageUrl) => {
    'User-Agent': kMangaUserAgent,
    'Referer': baseUrl,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
  };

  /// 抓取 HTML 及最终地址（站点可能把「精确命中」直接 302 到详情页）。
  /// 统一超时、状态码、异常 → 中文可读提示。
  Future<({String body, String finalUrl})> fetchHtml(
    String url, {
    String? referer,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    try {
      final r = await Net.get(
        url,
        headers: headers(url),
        referer: referer ?? baseUrl,
        timeout: timeout,
      );
      if (r.status >= 400) {
        throw MangaException(
          MangaErrorKind.http,
          '图源返回 ${r.status}，可能触发了访问限制',
          r.finalUrl,
        );
      }
      if (r.body.isEmpty) {
        throw MangaException(MangaErrorKind.parse, '图源返回了空页面，稍后再试', url);
      }
      return (body: r.body, finalUrl: r.finalUrl);
    } on MangaException {
      rethrow;
    } on FormatException catch (e) {
      throw MangaException(MangaErrorKind.parse, '页面编码解析失败', '$e');
    } catch (e) {
      final s = '$e';
      if (s.contains('TimeoutException') || s.contains('超时')) {
        throw MangaException(MangaErrorKind.timeout, '连接图源超时，检查网络或换一个图源', url);
      }
      throw MangaException(MangaErrorKind.network, '连不上图源，检查网络', s);
    }
  }

  /// 图片代理。规则：
  ///   - 模板含 `{url}` → 用原始 URL 替换（自动 urlEncode）；
  ///   - 否则当作「前缀 + 编码后的 URL」拼接；
  ///   - 空模板 → 原样返回。
  /// 只用来改图片地址，不影响 HTML 请求。
  static String applyProxy(String imageUrl, String proxyTemplate) {
    final t = proxyTemplate.trim();
    if (t.isEmpty) return imageUrl;
    final encoded = Uri.encodeComponent(imageUrl);
    if (t.contains('{url}')) {
      return t.replaceAll('{url}', encoded);
    }
    // 模板已经写了 url= 参数（通常以 = 结尾），直接把编码值接上即可，
    // 不能再补 &，否则会变成 "url=&xxxx" 这种无效地址。
    if (t.contains('url=')) return '$t$encoded';
    final sep = t.contains('?')
        ? (t.endsWith('?') || t.endsWith('&') ? '' : '&')
        : '?';
    return '$t${sep}url=$encoded';
  }

  static final RegExp _kPlainBrRe = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _kPlainPRe = RegExp(r'</p>', caseSensitive: false);
  static final RegExp _kPlainTagRe = RegExp(r'<[^>]+>');

  /// 去掉 HTML 实体与标签，供各源解析函数复用。
  static String plain(String html) {
    // 绝大多数标题/属性文本既没有标签也没有实体；旧实现每次都做 3 次正则
    // 全串替换 + 7 次实体替换 + split/map/join；这里直接 trim 快跳（结果等价）。
    if (!html.contains('<') && !html.contains('&') && !html.contains('\n')) {
      return html.trim();
    }
    var s = html
        .replaceAll(_kPlainBrRe, '\n')
        .replaceAll(_kPlainPRe, '\n')
        .replaceAll(_kPlainTagRe, '');
    s = s
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&hellip;', '…');
    return s.split('\n').map((e) => e.trim()).join('\n').trim();
  }
}

/// 纯函数工具：把 JSON 里的 `\/` 等转义交给 jsonDecode 即可，
/// 这里只做「HTML 属性里取绝对地址」的归一化。
String absoluteUrl(String base, String raw) {
  var u = raw.trim().replaceAll('&amp;', '&');
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('http://')) return 'https://${u.substring(7)}';
  if (u.startsWith('https://')) return u;
  if (u.startsWith('/')) {
    final uri = Uri.tryParse(base);
    return uri == null ? u : '${uri.scheme}://${uri.host}$u';
  }
  return u;
}

/// 供离线单测使用：把 jsonDecode 的结果取成 Map，避免 dynamic 传播。
Map<String, dynamic> asMap(Object? v) =>
    v is Map ? v.map((k, e) => MapEntry(k.toString(), e)) : <String, dynamic>{};

String asStr(Object? v) => v == null ? '' : v.toString();

int asInt(Object? v) => v is int ? v : int.tryParse('$v') ?? 0;

String jsonString(Object? v) => const JsonEncoder().convert(v);
