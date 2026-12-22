// 真实链路探针：拿一个中文书名打全部文献源，看这条链路走不走得通。
//
// 用法：dart run tool/lit_search_probe.dart "恶役少爷怎么可能会是圣女"
//
// 不经过 LitRepo（它依赖 path_provider，纯 Dart VM 起不来），直接打各源的 search。
import 'dart:async';
import 'dart:io';

import 'package:moyue_reader/lit/arxiv_source.dart';
import 'package:moyue_reader/lit/crossref_source.dart';
import 'package:moyue_reader/lit/github_source.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/standard_ebooks_source.dart';

Future<void> main(List<String> args) async {
  final q = args.isNotEmpty ? args.join(' ') : '恶役少爷怎么可能会是圣女';
  stdout.writeln('检索：$q');

  final jobs = <String, Future<List<LitHit>>>{
    'libgen': LibgenSource().search(q),
    'gutenberg': GutenbergSource().search(q),
    'standard': StandardEbooksSource().search(q),
    'arxiv': ArxivSource().search(q),
    'crossref': CrossrefSource().search(q),
    'github': GithubSource().search(q),
  };

  for (final e in jobs.entries) {
    final sw = Stopwatch()..start();
    try {
      final hits = await e.value.timeout(const Duration(seconds: 25));
      stdout.writeln('[${e.key}] ${hits.length} 条 / ${sw.elapsedMilliseconds}ms');
      for (final h in hits.take(5)) {
        stdout.writeln('    · ${h.title}  <${h.ext}>  ${h.author}');
      }
    } on TimeoutException {
      stdout.writeln('[${e.key}] 超时 ${sw.elapsedMilliseconds}ms');
    } catch (err) {
      stdout.writeln('[${e.key}] 失败：$err');
    }
  }
}
