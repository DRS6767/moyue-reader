/// 实网复核：**目录截断**两本（v1.26.10x 修完后跑一次）。
///
/// 体检（`test/source_open_probe.manual.dart` 的 shortToc 阶段）逮到两本书
/// 「章数只有页面声明的一小截」，原因是 `findTocPages` 的分页判据：
///
///   1. `m.douyinxs.com` — 目录页在 `m.*`，6 组页码全指向 `tie-e.ddyyxs.cc`，
///      同域判据把候选全拒 → 页面声明 101 章，`loadToc` 只拿到 20 章。
///   2. `www.16kbook.net` — 组 A 只认出 `[2,3]` 就提前 return，没走到认 `»` 的
///      组 B；这一本页面声明 514 章，`loadToc` 只拿到 100 章。
///
/// 本脚本对这两本书真跑 `SourceRepo().loadToc`，断言章数回到实测量级。
/// 失败隔 2 秒重试一次（站点偶发 502，重试一次就正常）。
///
/// 运行（需要联网）：
///   cd D:\NovelApp && flutter test test/toc_truncation_verify.manual.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// 本机 `http_proxy` 指着一个本地代理，对外站一律 502 —— 体检要站点真实反应，
/// 强制直连（与 test/source_open_probe.manual.dart 同一套做法）。
class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super
      .createHttpClient(context)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 15);
}

const String kSources = 'assets/sources_live.json';
const String kEvidence = 'tool/source_open_probe_shorttoc.jsonl';

/// 要复核的两本书：[host, 取证里的关键词, 兜底搜索词, 期望最少章数]。
const List<(String host, String word, String fallbackWord, int minChapters)>
    kBooks = [
  ('m.douyinxs.com', 'v2书页', '凡人', 101),
  ('www.16kbook.net', '斗破', '斗破', 500),
];

final SourceRepo _repo = SourceRepo();

/// 从体检取证里取 bookUrl（`tocTruncated` 那几行才是被截断的那本）。
String? _bookUrlFromEvidence(String host, String word) {
  final f = File(kEvidence);
  if (!f.existsSync()) return null;
  for (final line in f.readAsLinesSync()) {
    final s = line.trim();
    if (s.isEmpty) continue;
    Map<String, dynamic> j;
    try {
      j = jsonDecode(s) as Map<String, dynamic>;
    } catch (_) {
      continue;
    }
    if ((j['host'] ?? '') != host) continue;
    if ((j['word'] ?? '') != word) continue;
    final u = (j['bookUrl'] ?? '') as String;
    if (u.isEmpty) continue;
    return u;
  }
  return null;
}

Future<List<Chapter>> _loadTocWithRetry(BookSource src, Book book) async {
  try {
    return await _repo
        .loadToc(book, src)
        .timeout(const Duration(seconds: 90));
  } catch (_) {
    await Future<void>.delayed(const Duration(seconds: 2));
    return _repo.loadToc(book, src).timeout(const Duration(seconds: 90));
  }
}

void main() {
  HttpOverrides.global = _Direct();

  test('目录截断复核：douyinxs 101 章 / 16kbook 514 章', () async {
    final raw = jsonDecode(File(kSources).readAsStringSync()) as List;
    final srcs = <BookSource>[];
    for (final j in raw) {
      final s = BookSource.fromJson(Map<String, dynamic>.from(j as Map));
      if (s.url.isEmpty || s.type != MediaKind.novel) continue;
      srcs.add(s);
    }
    await _repo.init(Directory.systemTemp.createTempSync('toc_verify_srcs'));
    // ignore: avoid_print
    print('源池 ${srcs.length} 条（$kSources），注册表 ${_repo.all.length} 条');

    for (final (host, word, fallbackWord, minChapters) in kBooks) {
      final hits = srcs
          .where((s) => (Uri.tryParse(s.url)?.host.toLowerCase() ?? '') == host)
          .toList();
      expect(hits, isNotEmpty, reason: '源池里找不到 $host');
      final src = hits.first;

      var bookUrl = _bookUrlFromEvidence(host, word);
      if (bookUrl == null || bookUrl.isEmpty) {
        final books = await _repo.searchOne(src, fallbackWord);
        expect(books, isNotEmpty, reason: '$host 搜索「$fallbackWord」0 条');
        bookUrl = books.first.bookUrl;
      }
      final book = Book(
        name: '截断复核：$host',
        bookUrl: bookUrl,
        sourceUrl: src.url,
        sourceName: src.name,
      );

      final sw = Stopwatch()..start();
      final toc = await _loadTocWithRetry(src, book);
      sw.stop();
      // ignore: avoid_print
      print('[$host] $bookUrl → ${toc.length} 章（期望 ≥$minChapters，'
          '${sw.elapsedMilliseconds}ms）'
          '${toc.isEmpty ? '' : '，首章「${toc.first.name}」末章「${toc.last.name}」'}');

      expect(
        toc.length,
        greaterThanOrEqualTo(minChapters),
        reason: '$host 目录仍被截断：只拿到 ${toc.length} 章，期望 ≥$minChapters',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 15)));
}
