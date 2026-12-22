/// 书源实网验收：把候选书源丢进**应用自己的**搜索/目录/正文链路，
/// 用主流平台的付费书当试金石，看每条源到底能不能用。
///
/// 运行（需要联网）：
///   flutter test test/source_verify.manual.dart --reporter expanded --timeout 3600s
///
/// 输入：D:/tmp/new_sources.json（key = host，value = 一条 Legado 源）
/// 输出：tool/verify_retry4.jsonl（一行一条，边跑边写，中断也不丢）
///
/// 判据（刻意只有一条硬的）：
///   · search 命中 → 这条源「能搜到书」，留着；
///   · 目录 / 正文只用来分级（能不能一次扒到底），不决定去留。
///
/// 不进默认测试集合（文件名不是 *_test.dart）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/search/article_quality.dart';
import '../lib/data/models.dart';
import '../lib/data/source_repo.dart';

/// 本机跑测试的环境里 `http_proxy` 指着一个本地代理，而它对本机外的站点
/// 一律回 502（`Proxy failed to establish tunnel`）。验收要的是站点真实
/// 反应，不是代理的脸色，这里强制直连。
class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 12);
}


/// 主流平台的付费书。盗版镜像站对这几本覆盖率最高，拿它们当试金石：
/// 一本都搜不到的源，对用户就是「搜不出来」。
///
/// 选书依据是实网实测（tool/pick_book.py）：txtshuku / qiushu / biqugere /
/// bequ6 四站对下面这几本的收录率都是 8/8，比只押两本更不容易把「站上没
/// 这本」错判成「这站不能搜」。`诡秘之主` 留着 —— 前一轮的验收基线是它，
/// 换了书就没法跟 13 条那个结果对齐。
const List<String> kTitles = [
  '宿命之环',
  '赤心巡天',
  '深空彼岸',
  '万古神帝',
  '诡秘之主',
];

const String kIn = 'tool/salvaged_candidates.json';
const bool kDeep = true;
const String kOut = 'tool/verify_salvaged.jsonl';
const int kWorkers = 32;

/// legado_rule.dart 跑不了的写法：进来只会空转，直接不计。
///
/// 本批 salvaged 源已统计：363 条里在 searchUrl/bookList/bookUrl/
/// chapterList/content 五个关键字段上，@js:/<js>/@JS:/@XPath:/@xpath:/
/// @json:/$. 命中数为 0（仅 ruleBookInfo 等非关键字段有 1 条 @js: 装饰，
/// 不影响搜索/目录/正文链路）。所以这里保持与模板一致的硬判据即可 ——
/// 命中即真跑不了，没命中的必须进候选；实际不会误伤任何一条。
bool _unsupported(String v) {
  if (v.isEmpty) return false;
  final s = v.trim();
  return s.contains('@js:') ||
      s.contains('<js>') ||
      s.contains('@JS:') ||
      s.contains('@XPath:') ||
      s.contains('@xpath:') ||
      s.contains('@json:') ||
      s.startsWith(r'$.') ||
      s.contains(r'$.');
}

/// 自动配源时记下的「这条源自己的样本书名」——挂在候选 JSON 的 `_probe` 上。
/// BookSource 不读 `_probe`（那是工具层旁路数据），所以这里回原始表里取。
final Map<String, String> _samples = {};
final Map<String, String> _tocUrls = {};

String _tocOf(String url) => _tocUrls[_host(url)] ?? '';

String _sampleOf(String url) {
  final h = _host(url);
  return _samples[h] ?? '';
}

String _host(String url) {
  final u = Uri.tryParse(url.trim());
  return u == null ? '' : u.host.toLowerCase();
}

/// 书名是否真的沾边：归一化后互相包含，或者作者对上。
bool _relevant(String title, Book b) {
  String norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s\-—_:：·,，。！？!?（）()《》「」]'), '');
  final t = norm(title);
  final n = norm(b.name);
  if (t.isEmpty || n.isEmpty) return false;
  if (n.contains(t) || t.contains(n)) return true;
  return b.author.trim().isNotEmpty && t.contains(norm(b.author));
}

final SourceRepo _repo = SourceRepo();

Future<Map<String, dynamic>> _probe(BookSource src) async {
  final sw = Stopwatch()..start();
  final row = <String, dynamic>{
    'host': _host(src.url),
    'url': src.url,
    'name': src.name,
    'group': src.group,
  };
  Book? picked;
  String? usedTitle;
  var count = 0;
  // 只能按目录页扒的源（没有 searchUrl）：跳过搜索，直接验目录+正文。
  final scrapeOnly = !src.canSearch;
  if (scrapeOnly) {
    row['stage'] = 'scrape';
    try {
      final tocUrl = _tocOf(src.url);
      if (tocUrl.isEmpty) {
        row['stage'] = 'scrape-empty';
        return row;
      }
      final book = Book(
        name: _sampleOf(src.url),
        bookUrl: tocUrl,
        sourceUrl: src.url,
        sourceName: src.name,
      );
      final toc = await _repo
          .loadToc(book, src)
          .timeout(const Duration(seconds: 60));
      row['toc'] = toc.length;
      if (toc.isEmpty) {
        row['stage'] = 'scrape-empty';
        return row;
      }
      row['first'] = toc.first.name;
      row['last'] = toc.last.name;
      final paras = await _repo
          .loadContent(toc.first, src)
          .timeout(const Duration(seconds: 20));
      final q = judgeArticle(paras);
      row['paras'] = paras.length;
      row['chars'] = paras.fold<int>(0, (a, p) => a + p.length);
      row['score'] = q.score;
      row['sample'] = paras.isEmpty
          ? ''
          : (paras.first.length <= 40
              ? paras.first
              : paras.first.substring(0, 40));
      row['stage'] = 'scrape-ok';
    } catch (e) {
      row['stage'] = 'scrape-error';
      row['error2'] = e.toString().split('\n').first.trim();
    }
    return row;
  }
  // 关键词顺序：先试主流平台的付费书（用户口径里的试金石），再试**这条源
  // 自己的样本书名**。只拿「诡秘之主」去搜，站点没收录这本书就一律判死，
  // 那是把「站上没这本」错当成「这站不能搜」。
  //
  // 判据必须是「搜到了**这本书**」，不是「搜出了结果」：
  //   站点对没收录的书常常不回空页，而是把整站书单/首页甩回来。以前这里写
  //   的是 `picked ??= books.first`，于是「宿命之环」搜出一页推荐书，第一
  //   条被当成命中（书名叫「首页」「星门」），而且当场 break —— 这条源自己
  //   的样本书再也没机会试。现在只有真相关的命中才算数，不相关就继续换词。
  final tryTitles = <String>[
    ...kTitles,
    if (_sampleOf(src.url).isNotEmpty) _sampleOf(src.url),
  ];
  Book? junk; // 搜到了东西但都不是要的那本：留着写进日志，便于区分「空页」
  try {
    for (final t in tryTitles) {
      if (t.trim().isEmpty) continue;
      final books = await _repo
          .searchOne(src, t)
          .timeout(const Duration(seconds: 20));
      if (books.isEmpty) continue;
      Book? good;
      for (final b in books) {
        if (_relevant(t, b)) {
          good = b;
          break;
        }
      }
      if (good == null) {
        junk ??= books.first;
        continue;
      }
      picked = good;
      usedTitle = t;
      count = books.length;
      break;
    }
  } catch (e) {
    row['error'] = e.toString().split('\n').first.trim();
    row['ms'] = sw.elapsedMilliseconds;
    row['stage'] = 'search';
    return row;
  }

  row['ms'] = sw.elapsedMilliseconds;
  if (picked == null) {
    row['stage'] = junk == null ? 'search-empty' : 'search-junk';
    if (junk != null) row['junk'] = junk.name;
    return row;
  }
  row['title'] = usedTitle;
  row['count'] = count;
  row['book'] = picked.name;
  row['author'] = picked.author;
  row['relevant'] = _relevant(usedTitle ?? '', picked);

  // 深度体检（目录 / 首章正文）默认关：818 条源逐条打目录太慢，
  // 第一轮只筛「能不能搜到」，命中的那批再单独跑一遍深度。
  if (!kDeep) {
    row['stage'] = 'search-ok';
    return row;
  }
  try {
    final toc = await _repo
        .loadToc(picked, src)
        .timeout(const Duration(seconds: 60));
    row['toc'] = toc.length;
    if (toc.isEmpty) {
      row['stage'] = 'toc-empty';
      return row;
    }
    row['first'] = toc.first.name;
    row['last'] = toc.last.name;
    final paras = await _repo
        .loadContent(toc.first, src)
        .timeout(const Duration(seconds: 20));
    final q = judgeArticle(paras);
    row['paras'] = paras.length;
    row['chars'] = paras.fold<int>(0, (a, p) => a + p.length);
    row['score'] = q.score;
    row['issues'] = q.issues.take(3).toList();
    row['sample'] = paras.isEmpty
        ? ''
        : (paras.first.length <= 40
            ? paras.first
            : paras.first.substring(0, 40));
    row['stage'] = 'ok';
  } catch (e) {
    row['stage'] = 'depth-error';
    row['error2'] = e.toString().split('\n').first.trim();
  }
  return row;
}

void main() {
  HttpOverrides.global = _Direct();
  test('候选书源实网验收', () async {
    final raw =
        jsonDecode(File(kIn).readAsStringSync()) as Map<String, dynamic>;
    final cands = <BookSource>[];
    var skipped = 0;
    for (final v in raw.values) {
      final BookSource s;
      try {
        s = BookSource.fromJson(Map<String, dynamic>.from(v as Map));
        final probe = (v as Map)['_probe'];
        if (probe is Map && probe['sample'] is String) {
          _samples[_host(s.url)] = probe['sample'] as String;
        }
        if (probe is Map && probe['tocUrl'] is String) {
          _tocUrls[_host(s.url)] = probe['tocUrl'] as String;
        }
      } catch (_) {
        skipped++;
        continue;
      }
      if (s.type != MediaKind.novel) {
        skipped++;
        continue;
      }
      if (!s.canSearch) {
        skipped++;
        continue;
      }
      final tok = s.ruleToc['chapterList'] ?? '';
      final body = s.ruleContent['content'] ?? '';
      if (tok.isEmpty || body.isEmpty) {
        skipped++;
        continue;
      }
      if (_unsupported(s.searchUrl) ||
          _unsupported(s.ruleSearch['bookList'] ?? '') ||
          _unsupported(s.ruleSearch['bookUrl'] ?? '') ||
          _unsupported(tok) ||
          _unsupported(body)) {
        skipped++;
        continue;
      }
      cands.add(s);
    }
    // ignore: avoid_print
    print('候选 ${cands.length} 条（跳过 $skipped 条：漫画/无搜索/规则跑不了）');

    final out = File(kOut).openWrite(mode: FileMode.write);
    var idx = 0;
    var done = 0;
    var hit = 0;
    final t0 = DateTime.now();

    Future<void> worker() async {
      while (true) {
        final i = idx++;
        if (i >= cands.length) return;
        final row = await _probe(cands[i]);
        final st = row['stage'];
        if (st == 'ok' || st == 'search-ok' || st == 'scrape-ok' ||
            row['toc'] is int) {
          hit++;
        }
        out.writeln(jsonEncode(row));
        done++;
        if (done % 25 == 0) {
          final sec = DateTime.now().difference(t0).inSeconds;
          // ignore: avoid_print
          print('[$done/${cands.length}] 可用 $hit 用时 ${sec}s');
        }
      }
    }

    await Future.wait([for (var i = 0; i < kWorkers; i++) worker()]);
    await out.close();
    // ignore: avoid_print
    print('完成 ${cands.length} 条，可用 $hit 条');
  }, timeout: const Timeout(Duration(minutes: 70)));
}
