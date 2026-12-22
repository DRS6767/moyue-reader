/// 选择器修复批（selector-repair 专用）：用应用自己的 loadToc + loadContent
/// 链路实网复验修好规则的源。只跑 tool/_all_candidates.json。
///
/// 运行：flutter test test/_verify_fixsel_repair.manual.dart --reporter expanded --timeout 1800s
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';
import '../lib/data/source_repo.dart';

class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 15);
}

const String kIn = 'tool/_all_candidates.json';
const String kOut = 'tool/_all_result.jsonl';

/// 每源已知的详情/目录页（直接验目录+正文，绕开搜索波动）。
const Map<String, String> kToc = {
  'zzs5.net': 'http://zzs5.net/book/156533/',
  'bqg139.com': 'https://bqg139.com/xuanhuan/10865',
  'xiaoshuo59.com': 'https://xiaoshuo59.com/book/0_233/',
  'yeshuyuan.net': 'https://yeshuyuan.net/book/0_662/',
  'www.biqugere.net': 'http://www.biqugere.net/biquge/25300/',
  'dawenxue.xyz': 'https://dawenxue.xyz/book/0_136/',
  'bqg22.org': 'https://bqg22.org/386/386109/',
  'bqg25.org': 'https://bqg25.org/240345/',
  'biquge345.com': 'https://biquge345.com/book/31507/',
  'biqubao9.com': 'http://biqubao9.com/book/22783/',
  'biqugere.net': 'http://biqugere.net/biquge/67619/',
  'biqudu.com': 'https://biqudu.com/72_72401/',
  'shuquzw.la': 'http://shuquzw.la/0/9/9881/',
  '2kxs.me': 'http://2kxs.me/bqg/302/',
  '2kxs.tv': 'http://2kxs.tv/bqg/352/',
};

final RegExp _chapterRe =
    RegExp(r'第\s*[0-9零一二三四五六七八九十百千两]+\s*[章节回]');

final SourceRepo _repo = SourceRepo();

Future<Map<String, dynamic>> _probe(String host, BookSource src,
    {String? tocOverride}) async {
  final row = <String, dynamic>{'host': host, 'name': src.name};
  final tocUrl = (tocOverride != null && tocOverride.isNotEmpty)
      ? tocOverride
      : (kToc[host] ?? '');
  if (tocUrl.isEmpty) {
    row['stage'] = 'no-toc';
    return row;
  }
  try {
    final book = Book(
      name: src.name,
      bookUrl: tocUrl,
      sourceUrl: src.url,
      sourceName: src.name,
    );
    final toc = await _repo.loadToc(book, src).timeout(const Duration(seconds: 70));
    row['toc'] = toc.length;
    if (toc.isEmpty) {
      row['stage'] = 'toc-empty';
      return row;
    }
    // 只挑「真章节」（名字含 第X章/节/回），避开目录首部作者公告/占位。
    final real = <int>[
      for (var i = 0; i < toc.length; i++)
        if (_chapterRe.hasMatch(toc[i].name)) i,
    ];
    final idxs = real.isNotEmpty
        ? <int>[real[0], if (real.length > 2) real[2]]
        : <int>[0, if (toc.length > 2) 2];
    row['first'] = toc[idxs.first].name;
    row['firstUrl'] = toc[idxs.first].url;

    final charsList = <int>[];
    String sample = '';
    for (var k = 0; k < idxs.length; k++) {
      final ch = toc[idxs[k]];
      var paras = await _repo
          .loadContent(ch, src)
          .timeout(const Duration(seconds: 25));
      var chars = paras.fold<int>(0, (a, p) => a + p.length);
      if (chars < 50) {
        // 偶发风控/限流给空页：退避后重试一次
        await Future<void>.delayed(const Duration(seconds: 2));
        paras = await _repo.loadContent(ch, src).timeout(const Duration(seconds: 25));
        chars = paras.fold<int>(0, (a, p) => a + p.length);
      }
      charsList.add(chars);
      if (k == 0) {
        final p0 = paras.where((p) => p.trim().length > 1).toList();
        sample = p0.isEmpty
            ? ''
            : (p0.first.length <= 50 ? p0.first : p0.first.substring(0, 50));
        row['paras'] = paras.length;
        row['chapName'] = ch.name;
      }
    }
    row['chars'] = charsList;
    row['charsMax'] = charsList.reduce((a, b) => a > b ? a : b);
    row['sample'] = sample;
    row['stage'] = 'ok';
  } catch (e) {
    row['stage'] = 'error';
    row['error'] = e.toString().split('\n').first.trim();
  }
  return row;
}

void main() {
  HttpOverrides.global = _Direct();
  test('选择器修复批实网复验', () async {
    final raw = jsonDecode(File(kIn).readAsStringSync()) as Map<String, dynamic>;
    final out = File(kOut).openWrite(mode: FileMode.write);
    var pass = 0;
    var total = 0;
    for (final entry in raw.entries) {
      final host = entry.key;
      final BookSource src;
      try {
        src = BookSource.fromJson(Map<String, dynamic>.from(entry.value as Map));
      } catch (e) {
        out.writeln(jsonEncode({'host': host, 'stage': 'parse-error', 'error': '$e'}));
        continue;
      }
      total++;
      final row = await _probe(
        host,
        src,
        tocOverride: (entry.value as Map)['_toc'] as String?,
      );
      final okChars = (row['charsMax'] is int) && (row['charsMax'] as int) > 500;
      row['PASS'] = row['stage'] == 'ok' && okChars;
      if (row['PASS'] == true) pass++;
      // ignore: avoid_print
      print('[${row['PASS'] == true ? 'PASS' : 'FAIL'}] $host '
          'stage=${row['stage']} toc=${row['toc']} chars=${row['chars']} '
          'chap=${row['chapName']} sample=${row['sample']}');
      out.writeln(jsonEncode(row));
    }
    await out.close();
    // ignore: avoid_print
    print('总计 $total，通过 $pass');
  }, timeout: const Timeout(Duration(minutes: 30)));
}
