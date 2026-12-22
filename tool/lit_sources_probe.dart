// 新源的真实链路探针：古登堡 / Crossref。
//
// 单测只证明「解析对不对」，这个脚本证明「网是通的、文件真能落盘」。
// 用法：
//   dart run tool/lit_sources_probe.dart gutenberg "dickens"
//   dart run tool/lit_sources_probe.dart gutenberg zh      # 中文目录
//   dart run tool/lit_sources_probe.dart crossref "thinking fast and slow"
import 'dart:io';

import 'package:moyue_reader/lit/crossref_source.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/lit_net.dart';

Future<void> main(List<String> args) async {
  final which = args.isNotEmpty ? args[0] : 'gutenberg';
  final query = args.length > 1 ? args[1] : 'dickens';
  final outDir = Directory('D:/NovelApp/.tmp/lit')..createSync(recursive: true);

  switch (which) {
    case 'gutenberg':
      await _gutenberg(query, outDir);
    case 'crossref':
      await _crossref(query);
    default:
      stdout.writeln('用法：lit_sources_probe.dart <gutenberg|crossref> [query]');
  }
}

Future<void> _gutenberg(String query, Directory outDir) async {
  final src = GutenbergSource();
  final hits = query == 'zh'
      ? await src.browse(language: 'zh')
      : await src.search(query);
  stdout.writeln('古登堡「$query」命中 ${hits.length} 条');
  for (final h in hits.take(5)) {
    stdout.writeln('  [${h.ext}] ${h.id}  ${h.title}  — ${h.author}');
  }
  if (hits.isEmpty) return;

  final hit = hits.first;
  final resolved = await GutenbergSource.resolve(hit);
  stdout.writeln('解析：${resolved.uri}  (ext=${resolved.ext})');

  final out = File('${outDir.path}/gut_${hit.id}.${resolved.ext}');
  var step = -1;
  await LitNet.download(
    resolved.uri,
    out,
    headers: LitNet.baseHeaders(),
    retries: 2,
    onProgress: (got, total) {
      final pct = total > 0 ? got * 100 ~/ total : -1;
      if (pct != step) {
        step = pct;
        stdout.writeln(total > 0 ? '  $pct%' : '  $got B');
      }
    },
  );
  final size = await out.length();
  stdout.writeln('完成：${out.path}（$size 字节）');
  if (size < 1024) {
    stdout.writeln('！文件过小，可能是个错误页');
    exitCode = 1;
  }
}

Future<void> _crossref(String query) async {
  final src = CrossrefSource();
  final hits = await src.search(query);
  stdout.writeln('Crossref「$query」命中 ${hits.length} 条');
  for (final h in hits.take(5)) {
    stdout.writeln('  ${h.id}');
    stdout.writeln('    ${h.title}');
    stdout.writeln('    ${h.author.isEmpty ? '(无作者)' : h.author}'
        '${h.year.isEmpty ? '' : ' · ${h.year}'} · ${h.publisher}');
    final s = h.summary.replaceAll('\n', ' ⏎ ');
    stdout.writeln('    ${s.length > 140 ? '${s.substring(0, 140)}…' : s}');
  }
}