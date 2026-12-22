/// 【loadtoc-fix 实网验收】对比修复前/后的目录加载。
///
/// 修复前逻辑（_oldLoadToc）原样复制自 source_repo.dart.bak-loadtoc，
/// 只读顶层 tocUrl、只抓首屏、不跳垃圾首项；修复后走 repo.loadToc。
///
/// 运行：flutter test test/verify_loadtoc.manual.dart --reporter expanded --timeout 1200s
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/article_quality.dart';
import 'package:moyue_reader/data/legado_rule.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/rule_engine.dart';
import 'package:moyue_reader/data/rule_eval.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// 强制直连（本机代理会对站外一律 502）。
class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 12);
}

/// 修复前的 loadToc 逻辑（只读顶层 tocUrl、只抓首屏、不跳垃圾）。
Future<List<Chapter>> _oldLoadToc(Book book, BookSource src) async {
  var target = book.bookUrl;
  if (src.tocUrl.isNotEmpty) {
    var id = '';
    if (src.tocIdPattern.isNotEmpty) {
      try {
        id = RegExp(src.tocIdPattern).firstMatch(book.bookUrl)?.group(1) ?? '';
      } catch (_) {}
    }
    if (id.isNotEmpty || !src.tocUrl.contains('%s')) {
      target = RuleEngine.resolveUrl(book.bookUrl, src.tocUrl.replaceAll('%s', id));
    }
  }
  final tocRule = src.ruleToc['chapterList'] ?? '';
  final tocHeaders = LegadoRule.headersOf(tocRule, baseUrl: src.effectiveUrl);
  final fetchTarget = SourceRepo.applyMirror(target, src);
  final res = await Net.get(fetchTarget,
      referer: src.effectiveUrl,
      headers: tocHeaders.isEmpty ? null : tocHeaders);
  final page = RuleDoc(
    raw: res.body,
    baseUrl: fetchTarget,
    vars: {'bookName': book.name, 'bookAuthor': book.author},
    prelude: src.jsLib,
  );
  final items = await RuleEval.list(tocRule, page);
  final chapters = <Chapter>[];
  final seen = <String>{};
  for (final n in items) {
    final name = await RuleEval.str(src.ruleToc['chapterName'] ?? 'text', n);
    final href = await RuleEval.str(src.ruleToc['chapterUrl'] ?? 'href', n);
    if (href.trim().isEmpty) continue;
    final u = RuleEngine.resolveUrl(fetchTarget, href);
    if (name.isEmpty || u.isEmpty) continue;
    if (!seen.add(u)) continue;
    chapters.add(Chapter(name: name, url: u));
  }
  if (src.ruleToc['isDesc'] == 'true' || src.ruleToc['isDesc'] == '1') {
    return chapters.reversed.toList();
  }
  return chapters;
}

final SourceRepo _repo = SourceRepo();
const _hosts = [
  'www.16kbook.net', // 多页目录（1/2 分页），旧实现只取第 1 页
  'm.bbiquge8.net', // 顶层 tocUrl 空、ruleBookInfo.tocUrl=查看目录；且目录多页
  'www.yeshuyuan.com', // 顶层 tocUrl 空、ruleBookInfo.tocUrl = text.点击阅读@href
];

Map<String, dynamic> _loadAll() {
  final out = <String, dynamic>{};
  for (final fn in [
    'tool/final_available.json',
    'tool/fixed_sources.json',
    'assets/sources_extra.json',
    'assets/sources.json',
  ]) {
    final f = File(fn);
    if (!f.existsSync()) continue;
    final d = jsonDecode(f.readAsStringSync());
    final vals = d is Map ? d.values : (d as List);
    for (final v in vals) {
      if (v is! Map) continue;
      final u = (v['bookSourceUrl'] ?? '').toString();
      final host = Uri.tryParse(u)?.host.toLowerCase() ?? '';
      if (host.isNotEmpty && !out.containsKey(host)) {
        out[host] = Map<String, dynamic>.from(v);
      }
    }
  }
  return out;
}

const _kw = ['诡秘之主', '斗破苍穹', '元尊', '夜的命名术', '大奉打更人'];

Future<Book?> _findBook(BookSource src) async {
  for (final k in _kw) {
    try {
      final bs = await _repo.searchOne(src, k).timeout(const Duration(seconds: 25));
      if (bs.isNotEmpty) return bs.first;
    } catch (_) {}
  }
  return null;
}

Future<(int toc, int chars, String first)> _measure(
    List<Chapter> toc, BookSource src) async {
  if (toc.isEmpty) return (0, 0, '');
  var chars = 0;
  try {
    final paras = await _repo.loadContent(toc.first, src).timeout(const Duration(seconds: 25));
    chars = paras.fold<int>(0, (a, p) => a + p.length);
  } catch (_) {}
  return (toc.length, chars, toc.first.name);
}

void main() {
  HttpOverrides.global = _Direct();
  test('loadToc 修复前后对比（实网）', () async {
    final raw = _loadAll();
    for (final host in _hosts) {
      final v = raw[host];
      if (v == null) {
        // ignore: avoid_print
        print('[$host] 数据缺失，跳过');
        continue;
      }
      final src = BookSource.fromJson(Map<String, dynamic>.from(v as Map));
      Book? book;
      try {
        book = await _findBook(src);
      } catch (e) {
        // ignore: avoid_print
        print('[$host] 搜索异常: $e');
        continue;
      }
      if (book == null) {
        // ignore: avoid_print
        print('[$host] 搜不到书，无法对比（网络/站点问题）');
        continue;
      }
      // 修复前
      (int, int, String) old;
      try {
        final ot = await _oldLoadToc(book, src).timeout(const Duration(seconds: 60));
        old = await _measure(ot, src);
      } catch (e) {
        old = (-1, -1, 'ERR:${e.toString().split("\n").first}');
      }
      // 修复后
      (int, int, String) neu;
      try {
        final nt = await _repo.loadToc(book, src).timeout(const Duration(seconds: 90));
        neu = await _measure(nt, src);
      } catch (e) {
        neu = (-1, -1, 'ERR:${e.toString().split("\n").first}');
      }
      // ignore: avoid_print
      print('===== [$host] 书: ${book.name} (${book.bookUrl})');
      // ignore: avoid_print
      print('  修复前: toc=${old.$1} 首章chars=${old.$2} 首章=<${old.$3}>');
      // ignore: avoid_print
      print('  修复后: toc=${neu.$1} 首章chars=${neu.$2} 首章=<${neu.$3}>');
      // ignore: avoid_print
      print('  变化:   toc ${old.$1} -> ${neu.$1}  chars ${old.$2} -> ${neu.$2}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
