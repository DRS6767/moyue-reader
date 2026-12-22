/// 文献链路的实网冒烟：不连代理，直接跑真实站点。
///
/// 用法：`dart run tool/lit_smoke.dart`
/// 做了什么：Libgen 检索 → 换票据 → 绕过 CDN 的 TLS 阻断下载 → 校验文件头；
/// Sci-Hub 按 DOI 取 PDF 地址；标准电子书取 EPUB 直链。
library;

import 'dart:io';

import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/lit_net.dart';
import 'package:moyue_reader/lit/scihub_source.dart';
import 'package:moyue_reader/lit/standard_ebooks_source.dart';

Future<void> main(List<String> args) async {
  final q = args.isEmpty ? 'deep learning' : args.first;
  final out = Directory.systemTemp.createTempSync('lit_smoke');

  // 1) Libgen 检索
  final libgen = LibgenSource();
  final hits = await libgen.search(q);
  stdout.writeln('[libgen] "$q" → ${hits.length} 条');
  for (final h in hits.take(3)) {
    stdout.writeln('  ${h.displayExt} ${h.size} ${h.year} ${h.title}');
  }

  // 2) 换票据 + 下载
  if (hits.isNotEmpty) {
    final hit = hits.first;
    final uri = await libgen.resolveDownload(hit);
    stdout.writeln('[libgen] 直链 → $uri');
    final f = File('${out.path}/probe.${hit.ext.isEmpty ? 'bin' : hit.ext}');
    await LitNet.download(uri, f);
    final head = await f.openRead(0, 8).first;
    stdout.writeln(
      '[libgen] 落盘 ${await f.length()} 字节，文件头 '
      '${String.fromCharCodes(head.where((b) => b >= 32 && b < 127))}',
    );
  }

  // 3) Sci-Hub：只要 DOI
  final sci = SciHubSource();
  const doi = '10.1038/nature14539';
  final sciHits = await sci.lookup(doi);
  stdout.writeln(
    '[scihub] $doi → ${sciHits.isEmpty ? "无" : sciHits.first.directUrl}',
  );

  // 4) 标准电子书
  final se = StandardEbooksSource();
  final seHits = await se.search('pride and prejudice');
  stdout.writeln('[se] → ${seHits.length} 条');
  if (seHits.isNotEmpty) {
    final f = File('${out.path}/se.epub');
    await LitNet.download(se.downloadUri(seHits.first), f);
    stdout.writeln('[se] ${await f.length()} 字节 ${seHits.first.title}');
  }

  out.deleteSync(recursive: true);
}
