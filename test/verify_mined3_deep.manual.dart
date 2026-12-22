/// 第三轮验收「正文抽样复核」：对 verify_mined3.jsonl 里 stage=='ok' 的源，
/// 重新跑一遍搜索→目录→正文，抓**首章**和**中间一章**的完整正文，
/// 落地到 tool/mined3_deep.jsonl，供逐条人工/脚本判真伪。
///
/// 运行：flutter test test/verify_mined3_deep.manual.dart --reporter expanded --timeout 3600s
///
/// 判据只看正文本身：chars、是否含占位/导航/JS 水印。ok 不等于可用。
library;

import 'dart:async';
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
        ..connectionTimeout = const Duration(seconds: 12);
}

const String kSrcIn = 'tool/mined_sources3.json';
const String kVerifyIn = 'tool/verify_mined3.jsonl';
const String kOut = 'tool/mined3_deep.jsonl';

final SourceRepo _repo = SourceRepo();

String _host(String url) {
  final u = Uri.tryParse(url.trim());
  return u == null ? '' : u.host.toLowerCase();
}

/// 与验收脚本一致的归一化相关度判断。
bool _relevant(String title, Book b) {
  String norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\-—_:：·,，。！？!?（）()《》「」]'), '');
  final t = norm(title);
  final n = norm(b.name);
  if (t.isEmpty || n.isEmpty) return false;
  if (n.contains(t) || t.contains(n)) return true;
  return b.author.trim().isNotEmpty && t.contains(norm(b.author));
}

Future<Map<String, dynamic>> _deep(BookSource src, String title) async {
  final row = <String, dynamic>{'host': _host(src.url), 'title': title};
  Book? picked;
  try {
    final books =
        await _repo.searchOne(src, title).timeout(const Duration(seconds: 20));
    for (final b in books) {
      if (_relevant(title, b)) {
        picked = b;
        break;
      }
    }
    if (picked == null) {
      row['err'] = 'search-miss';
      return row;
    }
    row['book'] = picked.name;
    row['author'] = picked.author;
    row['bookUrl'] = picked.bookUrl;
  } catch (e) {
    row['err'] = 'search:${e.toString().split('\n').first.trim()}';
    return row;
  }
  List<Chapter> toc;
  try {
    toc = await _repo
        .loadToc(picked, src)
        .timeout(const Duration(seconds: 60));
  } catch (e) {
    row['err'] = 'toc:${e.toString().split('\n').first.trim()}';
    return row;
  }
  row['toc'] = toc.length;
  if (toc.isEmpty) {
    row['err'] = 'toc-empty';
    return row;
  }
  final midIdx = toc.length ~/ 2;
  Future<Map<String, dynamic>> grab(int i) async {
    final ch = toc[i];
    try {
      final paras =
          await _repo.loadContent(ch, src).timeout(const Duration(seconds: 25));
      final chars = paras.fold<int>(0, (a, p) => a + p.length);
      final joined = paras.join('\n');
      return {
        'idx': i,
        'name': ch.name,
        'paras': paras.length,
        'chars': chars,
        'text2k': joined.length <= 2000 ? joined : joined.substring(0, 2000),
      };
    } catch (e) {
      return {
        'idx': i,
        'name': ch.name,
        'err': e.toString().split('\n').first.trim(),
      };
    }
  }

  final first = await grab(0);
  final mid = await grab(midIdx);
  row['first'] = first;
  row['mid'] = mid;
  return row;
}

void main() {
  HttpOverrides.global = _Direct();
  test('第三轮配源正文抽样复核', () async {
    final raw =
        jsonDecode(File(kSrcIn).readAsStringSync()) as Map<String, dynamic>;
    final srcByHost = <String, BookSource>{};
    for (final v in raw.values) {
      try {
        final s = BookSource.fromJson(Map<String, dynamic>.from(v as Map));
        srcByHost.putIfAbsent(_host(s.url), () => s);
      } catch (_) {}
    }
    // verify 里存在「裸域 + www 域」两条指向同一站，mined_sources3 的 key 各不相同，
    // 用 host 映射即可（www. 与不带 www 的 host 各自独立）。
    final oks = <Map<String, dynamic>>[
      for (final l in File(kVerifyIn).readAsLinesSync())
        if (l.trim().isNotEmpty)
          (() {
            final m = jsonDecode(l) as Map<String, dynamic>;
            return m;
          })()
    ].where((m) => m['stage'] == 'ok').toList();

    // ignore: avoid_print
    print('待复核 ok 源 ${oks.length} 条');

    final out = File(kOut).openWrite(mode: FileMode.write);
    var idx = 0;
    var done = 0;
    Future<void> worker() async {
      while (true) {
        final i = idx++;
        if (i >= oks.length) return;
        final meta = oks[i];
        final host = meta['host'] as String;
        final src = srcByHost[host];
        Map<String, dynamic> row;
        if (src == null) {
          row = {'host': host, 'err': 'src-not-found'};
        } else {
          try {
            row = await _deep(src, meta['title'] as String? ?? '');
          } catch (e) {
            row = {
              'host': host,
              'err': e.toString().split('\n').first.trim()
            };
          }
        }
        out.writeln(jsonEncode(row));
        done++;
      }
    }

    await Future.wait([for (var i = 0; i < 16; i++) worker()]);
    await out.close();
    // ignore: avoid_print
    print('复核完成 ${oks.length} 条 → $kOut');
  }, timeout: const Timeout(Duration(minutes: 60)));
}
