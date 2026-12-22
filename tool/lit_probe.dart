// 真实链路探针：检索 → 取票据 → 一次请求走到底落盘。
//
// 用来验证 Libgen 的一次性票据修复在真网络上确实能下到书，而不是只靠单测。
// 用法：dart run tool/lit_probe.dart "thinking fast and slow" [输出目录]
import 'dart:io';

import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/lit_net.dart';

Future<void> main(List<String> args) async {
  final query = args.isNotEmpty ? args[0] : 'thinking fast and slow';
  final dir = args.length > 1 ? args[1] : 'D:/NovelApp/.tmp/lit';
  final outDir = Directory(dir)..createSync(recursive: true);

  final libgen = LibgenSource();
  stdout.writeln('检索：$query');
  final hits = await libgen.search(query);
  stdout.writeln('命中 ${hits.length} 条');
  final hit = hits.firstWhere(
    (h) => h.ext == 'epub' || h.ext == 'pdf' || h.ext == 'mobi',
    orElse: () => hits.first,
  );
  stdout.writeln('选中：${hit.title} [${hit.ext}] ${hit.size} md5=${hit.id}');

  final ticket = await libgen.resolveDownload(hit);
  stdout.writeln('票据：$ticket');

  final out = File(
    '${outDir.path}/${hit.id}.${hit.ext.isEmpty ? 'bin' : hit.ext}',
  );
  var lastPct = -1;
  await LitNet.download(
    ticket,
    out,
    headers: LitNet.baseHeaders(
      referer: '${LibgenSource.hosts.first}/ads.php?md5=${hit.id}',
    ),
    rewriteRedirect: LibgenSource.rewriteHop,
    onProgress: (got, total) {
      final pct = total > 0 ? (got * 100 ~/ total) : -1;
      if (pct != lastPct) {
        lastPct = pct;
        stdout.writeln('  $got / $total 字节${total > 0 ? '（$pct%）' : ''}');
      }
    },
  );
  final len = await out.length();
  stdout.writeln('完成：${out.path}（$len 字节）');
}