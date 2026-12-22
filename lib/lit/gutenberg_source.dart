/// Project Gutenberg 适配器（公版书，7 万余种）。
///
/// 检索与下载是**两个不同的域**，这一点必须分开处理：
///   · 检索走 `gutendex.com`（第三方 JSON 索引，包了 Gutenberg 全量目录）；
///   · 下载走 `gutenberg.pglaf.org` 镜像 —— **`www.gutenberg.org` 在境内直连
///     回 503**，而 pglaf 镜像实测 200 且支持 `Range` + `ETag`，正好喂给
///     [LitNet.download] 的断点续传。
///
/// 【为什么不能用 gutendex 返回的 formats 直链】
/// formats 里的地址全是 `www.gutenberg.org/ebooks/<id>.epub` 这种，563 一开就
/// 503。它们只能用来判断「这本书有没有 epub」，真正的 URL 要用 id 自己拼。
///
/// 【gutendex 的三个坑（都实测过）】
///   1. 路径必须是 `/books/`（带斜杠）。少一个斜杠它会 301 到带斜杠的地址，
///      而 curl/Dart 跟随这条 301 后经常直接连接失败 —— 直接写对省一次跳。
///   2. 它前面挂着 Cloudflare，**首次连接常被拒**（`000`）。同一个地址隔 3 秒
///      重试就能通，所以 [LitNet.getRetry] 的 `tries` 要给到 4。
///   3. 它按 title + author 的**原文**匹配，中文书目在目录里是繁体（《紅樓夢》），
///      搜简体「红楼梦」得 0 条。这是它的数据形态，不是 bug，这里不做转换。
library;

import 'dart:convert';

import 'lit_models.dart';
import 'lit_net.dart';

class GutenbergSource {
  static const id = 'gutenberg';
  static const name = '古登堡';

  /// 检索索引（JSON）。
  static const api = 'https://gutendex.com';

  /// 文件镜像。按顺序试：第一个不通就换下一个。
  static const fileHosts = <String>['https://gutenberg.pglaf.org'];

  /// 对外的书目页（只作元信息展示，不从这儿下文件）。
  static const catalogHost = 'https://www.gutenberg.org';

  Uri searchUri(String query, {int page = 1}) =>
      Uri.parse('$api/books/')
          .replace(queryParameters: {'search': query, 'page': '$page'});

  Uri browseUri({String? language, int page = 1}) =>
      Uri.parse('$api/books/')
          .replace(queryParameters: {'languages': ?language, 'page': '$page'});

  /// gutendex 前面是 Cloudflare，**连接阶段常被直接掐断**（`000`，不是 403）。
  ///
  /// 实测规律非常稳定：连续失败 2 次，第 3 次必通（换 curl、换 Dart 都一样）。
  /// 所以这里不能用「长超时 × 少次数」—— 一次 25s 超时会把用户干等 75s
  /// 才发现失败。改成**短超时 × 多次**：8s 一次，最多 8 次，多数情况 1~2 秒内
  /// 就拿到，最坏也只等 ~64s。
  static Future<LitRes> _get(Uri uri, {int tries = 8}) =>
      LitNet.getRetry(uri, tries: tries, timeout: const Duration(seconds: 8));

  Future<List<LitHit>> search(String query, {int page = 1}) async {
    final res = await _get(searchUri(query, page: page));
    if (!res.ok) throw LitNetException('古登堡检索失败：HTTP ${res.status}');
    return parse(res.text);
  }

  /// 目录浏览（按语言）。中文 400+ 条，是搜简体搜不到时的兜底入口。
  Future<List<LitHit>> browse({String language = 'zh', int page = 1}) async {
    final res = await _get(browseUri(language: language, page: page));
    if (!res.ok) throw LitNetException('古登堡目录失败：HTTP ${res.status}');
    return parse(res.text);
  }

  /// 解析 gutendex 的 `{count, next, previous, results: [...]}`。
  static List<LitHit> parse(String source) {
    final Object? root;
    try {
      root = jsonDecode(source);
    } catch (_) {
      return const [];
    }
    if (root is! Map) return const [];
    final list = root['results'];
    if (list is! List) return const [];

    final out = <LitHit>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final hit = _hitOf(raw);
      if (hit != null) out.add(hit);
    }
    return out;
  }

  static LitHit? _hitOf(Map raw) {
    final id = raw['id'];
    if (id is! int) return null;
    final title = (raw['title'] as String? ?? '').trim();
    if (title.isEmpty) return null;

    final formats = (raw['formats'] as Map?) ?? const {};
    // formats 的 key 是 MIME；有 epub 就给 epub（排版好、能进内置阅读器），
    // 只有纯文本时才退回 txt。
    final hasEpub = formats.keys.any((k) => '$k'.contains('epub'));
    final hasText = formats.keys.any((k) => '$k'.startsWith('text/plain'));
    if (!hasEpub && !hasText) return null;
    final ext = hasEpub ? 'epub' : 'txt';

    final langs = (raw['languages'] as List?) ?? const [];
    // 必须写 `${langs.first}`：`'$langs.first'` 会先插值整个 list 再拼上
    // 字面量 `.first`，结果是 `[en].first`（踩过）。
    final lang = langs.isEmpty ? '' : '${langs.first}';

    final authors = (raw['authors'] as List?) ?? const [];
    final author = authors
        .whereType<Map>()
        .map((a) => (a['name'] as String? ?? '').trim())
        .where((s) => s.isNotEmpty)
        .join('; ');

    final subjects = (raw['subjects'] as List?) ?? const [];
    final summary = subjects
        .whereType<String>()
        .take(4)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join('\n');

    // 下载次数当热度，放在 pages 里没意义（那是页码字段），改放 size 之后
    // 也没意义 —— 这里只在详情页用 subjects 当简介，不伪造页数。
    return LitHit(
      source: GutenbergSource.id,
      id: '$id',
      title: title,
      author: author,
      language: _langName(lang),
      summary: summary,
      ext: ext,
      detailUrl: '$catalogHost/ebooks/$id',
      // 真链要 probe 才知道 epub/txt 哪个在，见 [resolve]。
      directUrl: null,
    );
  }

  static String _langName(String code) {
    switch (code) {
      case 'en':
        return 'English';
      case 'zh':
        return '中文';
      case 'fr':
        return 'Français';
      case 'de':
        return 'Deutsch';
      case 'es':
        return 'Español';
      case 'ru':
        return 'Русский';
      case 'ja':
        return '日本語';
      case '':
        return '';
      default:
        return code;
    }
  }

  /// 真正的下载地址 + 实际扩展名。
  ///
  /// pglaf 是普通静态镜像（**票据不是一次性的**），所以可以放心先 `probe`
  /// 再看哪个格式存在；不存在就换下一个。这一点与 Libgen 正相反，那里
  /// `probe` 一次就把票据烧掉了。
  static Future<({Uri uri, String ext})> resolve(LitHit hit) async {
    for (final host in fileHosts) {
      for (final ext in const ['epub', 'txt']) {
        final u = Uri.parse('$host/cache/epub/${hit.id}/pg${hit.id}.$ext');
        if (await _has(u)) return (uri: u, ext: ext);
      }
    }
    throw LitNetException('古登堡没有这本书的文件（#${hit.id}）');
  }

  static Future<bool> _has(Uri u) async {
    try {
      final r = await LitNet.probe(u, headers: LitNet.baseHeaders());
      // pglaf 对小文件也可能回 200 + 空体；长度 0 视作不存在。
      return r.ok && r.length != 0;
    } catch (_) {
      return false;
    }
  }
}
