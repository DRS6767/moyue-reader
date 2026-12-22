/// Unpaywall 实网冒烟：DOI → 合法 OA 全文直链 → 真下几个字节看文件头。
///
/// 用法：`dart run tool/unpaywall_probe.dart [doi ...]`
///
/// 为什么要有它：Unpaywall 的价值全在「`url_for_pdf` 拿到的真的是 PDF」。
/// 单测只能钉住解析规则，钉不住「这个字段当前还在、还能下」——
/// 这类接口漂移只有打真实网络才看得出来。
library;

import 'dart:io';

import 'package:moyue_reader/lit/lit_net.dart';
import 'package:moyue_reader/lit/unpaywall_source.dart';

Future<void> main(List<String> args) async {
  final dois = args.isEmpty
      ? const <String>[
          // 有 OA 的 Nature 论文：best 只有落地页，PDF 在 oa_locations 里的 arXiv
          '10.1038/nature12373',
          // 老牌开放获取，PMC 直给 PDF
          '10.1371/journal.pmed.0020124',
        ]
      : args;

  final src = UnpaywallSource();
  var ok = 0;
  for (final raw in dois) {
    final doi = UnpaywallSource.doiOf(raw);
    if (doi == null) {
      stdout.writeln('[skip] "$raw" 里没有 DOI');
      continue;
    }
    final hit = await src.lookup(doi);
    if (hit == null) {
      stdout.writeln('[oa] $doi → 没有可直下的 OA PDF');
      continue;
    }
    stdout.writeln(
      '[oa] $doi → ${hit.title}\n'
      '     ${hit.year} · ${hit.publisher} · ${hit.author}',
    );
    stdout.writeln('     pdf: ${hit.directUrl}');

    // 真下前 4KB，看是不是 %PDF
    try {
      final res = await LitNet.get(
        Uri.parse(hit.directUrl!),
        headers: LitNet.baseHeaders()..['Range'] = 'bytes=0-4095',
        timeout: const Duration(seconds: 25),
      );
      final head = String.fromCharCodes(
        res.body.take(5).where((b) => b >= 32 && b < 127),
      );
      final isPdf = head.startsWith('%PDF');
      stdout.writeln(
        '     HTTP ${res.status} · ${res.contentType} · '
        '${res.body.length} 字节 · 头 "$head" ${isPdf ? "✓ PDF" : "✗ 不是 PDF"}',
      );
      if (isPdf) ok++;
    } catch (e) {
      stdout.writeln('     下载探测失败：$e');
    }
  }
  stdout.writeln('\n结果：$ok / ${dois.length} 条拿到了真 PDF');
  if (ok == 0) exitCode = 1;
}
