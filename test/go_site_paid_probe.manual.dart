/// go 源「全本是否免费」体检：对搜索/目录可用的源，按目录位置抽 5 章，
/// 看有没有付费/登录墙。只回答一件事——哪些源能匿名把整本下完。
///
/// 运行：
///   flutter test test/go_site_paid_probe_test.dart --reporter expanded
/// 结果写到 tool/go_site_paid_probe.json。不进默认测试集合。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/go_site_adapters.dart';
import '../lib/data/models.dart';

const List<String> kSites = [
  'biquge5', 'ciweimao', 'ciyuanji', 'esjzone', 'faloo',
  'ltxswu', 'n17k', 'qidian', 'qqreader', 'ruochu',
];

const List<String> kLockMarkers = [
  '请登录', '請登入', '登录后', '登入後', '需要登录', '需要登入',
  'VIP章节', 'VIP 章节', '订阅后', '訂閱後', '订阅本章', '购买本章',
  '購買本章', '有料', '購入', '解锁', '解鎖', '章节付费', '本章需付费',
  'authStatus', '未购买', '未購買', '试读', '試讀',
];

Future<Map<String, dynamic>> _timed(Future<dynamic> Function() run) async {
  final sw = Stopwatch()..start();
  try {
    final v = await run().timeout(const Duration(seconds: 25));
    sw.stop();
    return {'ok': true, 'ms': sw.elapsedMilliseconds, 'value': v};
  } catch (e) {
    sw.stop();
    return {
      'ok': false,
      'ms': sw.elapsedMilliseconds,
      'error': e.toString().replaceFirst('Exception: ', ''),
    };
  }
}

Future<Map<String, dynamic>> _probe(String key) async {
  final out = <String, dynamic>{'key': key, 'chapters': []};
  final src = BookSource.fromJson({
    'bookSourceName': key,
    'bookSourceUrl': kGoSiteBases[key] ?? '',
    'goSite': key,
  });
  final s = await _timed(() => GoSiteAdapters.search(src, '重生'));
  final books = s['value'];
  if (s['ok'] != true || books is! List || books.isEmpty) {
    out['verdict'] = 'SEARCH_FAIL';
    return out;
  }
  Book book = books.first as Book;
  final d = await _timed(() => GoSiteAdapters.detail(src, book));
  if (d['ok'] == true && d['value'] is Book) book = d['value'] as Book;
  final t = await _timed(() => GoSiteAdapters.toc(src, book));
  final chapters = (t['ok'] == true && t['value'] is List)
      ? (t['value'] as List).cast<Chapter>()
      : <Chapter>[];
  out['book'] = {'name': book.name, 'url': book.bookUrl};
  out['tocCount'] = chapters.length;
  if (chapters.isEmpty) {
    out['verdict'] = 'TOC_FAIL';
    return out;
  }

  final n = chapters.length;
  final picks = <int>{
    0,
    if (n > 1) 1,
    if (n > 4) n ~/ 4,
    if (n > 8) n ~/ 2,
    n - 1,
  }.toList()..sort();

  var okCount = 0;
  var lockedCount = 0;
  var failCount = 0;
  for (final i in picks) {
    final ch = chapters[i];
    final c = await _timed(() => GoSiteAdapters.content(src, ch));
    final rec = <String, dynamic>{
      'index': i,
      'name': ch.name,
      'ms': c['ms'],
    };
    if (c['ok'] == true && c['value'] is List<String>) {
      final text = (c['value'] as List<String>).join('\n');
      final hits = kLockMarkers.where(text.contains).toList();
      rec['paras'] = (c['value'] as List<String>).length;
      rec['chars'] = text.length;
      rec['locks'] = hits;
      rec['sample'] = text.substring(0, text.length.clamp(0, 90));
      if (rec['paras'] == 0) {
        failCount++;
      } else if (hits.isNotEmpty && text.length < 400) {
        lockedCount++;
      } else {
        okCount++;
      }
    } else {
      rec['error'] = c['error'];
      failCount++;
    }
    (out['chapters'] as List).add(rec);
  }
  out['okCount'] = okCount;
  out['lockedCount'] = lockedCount;
  out['failCount'] = failCount;
  out['verdict'] = failCount == 0 && lockedCount == 0
      ? 'ALL_FREE'
      : (okCount == 0 ? 'ALL_LOCKED' : 'PARTIAL');
  return out;
}

dynamic _jsonable(dynamic v) {
  if (v == null || v is String || v is num || v is bool) return v;
  if (v is Map) return {for (final e in v.entries) e.key.toString(): _jsonable(e.value)};
  if (v is Iterable) return v.map(_jsonable).toList();
  try {
    return _jsonable((v as dynamic).toJson());
  } catch (_) {
    return v.toString();
  }
}

void main() {
  test('go 源付费墙抽样', () async {
    final results = <Map<String, dynamic>>[];
    for (final key in kSites) {
      final r = await _probe(key).timeout(const Duration(minutes: 4));
      results.add(r);
      // ignore: avoid_print
      print('[$key] ${r['verdict']} toc=${r['tocCount'] ?? '-'} '
          'ok=${r['okCount'] ?? '-'} locked=${r['lockedCount'] ?? '-'} '
          'fail=${r['failCount'] ?? '-'}');
    }
    final file = File('tool/go_site_paid_probe.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(_jsonable({'at': DateTime.now().toIso8601String(), 'results': results})),
      encoding: utf8,
    );
    // ignore: avoid_print
    print('WROTE ${file.path}');
    expect(results.length, kSites.length);
  }, timeout: const Timeout(Duration(minutes: 60)));
}
