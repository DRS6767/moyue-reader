/// 漫画图源体检工具（纯 Dart，不需要模拟器）。
///
/// 用法：
///   dart run tool/manga_probe.dart [关键词]
///
/// 依次验证 搜索 → 详情/目录 → 章节 DATA 解码 → 图片可取，
/// 站点改版时第一步就能看出来坏在哪一环。仅供本地个人学习研究。
library;

import 'dart:io';

import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/manga/sources/qq_comic_source.dart';

Future<void> main(List<String> args) async {
  final kw = args.isEmpty ? '航海王' : args.join(' ');
  final src = QqComicSource();

  stdout.writeln('图源: ${src.name}  (${src.baseUrl})');
  stdout.writeln('UA  : ${src.headers(src.baseUrl)['User-Agent']}');
  stdout.writeln('搜索: $kw');

  final list = await src.search(kw);
  stdout.writeln('  → ${list.length} 条结果');
  for (final b in list.take(3)) {
    stdout.writeln('    ${b.id}  ${b.title}  ${b.latest}  ${b.cover}');
  }
  if (list.isEmpty) {
    stderr.writeln('搜索无结果，停止');
    exitCode = 1;
    return;
  }

  final brief = list.firstWhere(
    (b) => b.title.contains(kw),
    orElse: () => list.first,
  );
  stdout.writeln('详情: ${brief.title} (${brief.id})');
  final d = await src.detail(brief);
  stdout.writeln('  作者=${d.author}  状态=${d.status}  分类=${d.categories}');
  stdout.writeln('  简介=${d.intro.replaceAll('\n', ' ').substring(0, d.intro.length.clamp(0, 60))}');
  stdout.writeln('  封面=${d.cover}');
  stdout.writeln('  目录=${d.chapters.length} 话，首=${d.chapters.first.name}, 末=${d.chapters.last.name}');
  if (d.chapters.isEmpty) {
    stderr.writeln('目录为空，停止');
    exitCode = 1;
    return;
  }

  final ch = d.chapters.first;
  final chapterUrl = QqRules.chapter(d.id, ch.id);
  stdout.writeln('章节: ${ch.name}  $chapterUrl');
  final html = (await src.fetchHtml(chapterUrl, referer: d.url)).body;
  // 站点每次请求都会重新随机化 DATA 与 nonce，调试时先把同一份页面落盘，
  // 避免「抓一次分析一次」对不上。仅供本地排错。
  File('.probe/chapter_live.html').writeAsStringSync(html);
  for (final m in QqRules.nonceAssign.allMatches(html)) {
    stdout.writeln('  [assign] ${m.group(0)!.replaceAll('\n', ' ').substring(0, m.group(0)!.length.clamp(0, 220))}');
  }
  final data = QqRules.dataLiteral.firstMatch(html)?.group(1) ?? '';
  final nonces = extractNonces(html);
  stdout.writeln('  DATA ${data.length} 字符, nonce 候选 ${nonces.length} 个: ${nonces.take(2).join(" / ")}');
  final obj = decodeChapterAuto(data, nonces);
  stdout.writeln('  解码成功，JSON keys=${obj.keys.toList()}');
  final pages = parsePages(obj);
  stdout.writeln('  图片 ${pages.length} 页，首图 ${pages.first.width}x${pages.first.height}');
  stdout.writeln('    ${pages.first.url}');

  stdout.writeln('取图: 带 UA + Referer 拉取第一页…');
  final bytes = await Net.fetchBytes(pages.first.url, referer: chapterUrl);
  if (bytes == null || bytes.length < 1024) {
    stderr.writeln('  ✗ 图片拉取失败（可能是防盗链或代理问题）');
    exitCode = 1;
    return;
  }
  stdout.writeln('  ✓ ${bytes.length} 字节, JPEG=${bytes[0] == 0xFF && bytes[1] == 0xD8}');
  stdout.writeln('\n全部环节通过。');
}
