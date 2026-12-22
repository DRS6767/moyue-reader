/// 按书名搜漫画：看哪个图源真的有这本书、目录多少话、首话能不能取图。
///
/// ```
/// dart run tool/manga_title_probe.dart 血姬与骑士
/// dart run tool/manga_title_probe.dart 血姬与骑士 qq
/// ```
library;

import 'dart:io';

import '../lib/manga/manga_repository.dart';

Future<void> main(List<String> args) async {
  final kw = args.isEmpty ? '血姬与骑士' : args[0];
  final only = args.length > 1 ? args[1] : null;
  final repo = MangaRepository();
  if (only == 'all') {
    final list = await repo.searchAll(kw);
    stdout.writeln('全部图源合并：${list.length} 条');
    for (final b in list) {
      stdout.writeln('  · ${b.title} | ${b.sourceId} | ${b.id}');
    }
    return;
  }
  for (final src in repo.all) {
    if (only != null && src.id != only) continue;
    stdout.writeln('===== ${src.id} · ${src.name} =====');
    try {
      final sw = Stopwatch()..start();
      final list = await src.search(kw);
      stdout.writeln('搜索 ${list.length} 条，${sw.elapsedMilliseconds}ms');
      for (final b in list.take(4)) {
        stdout.writeln('  · ${b.title} | ${b.id} | ${b.latest}');
      }
      final exact = list.where((b) => b.title.contains(kw)).toList();
      if (exact.isEmpty) {
        stdout.writeln('  ✗ 没有书名命中的结果');
        continue;
      }
      final b = exact.first;
      final d = await src.detail(b);
      stdout.writeln('  → ${d.brief.title}：${d.chapters.length} 话');
      if (d.chapters.isEmpty) {
        stdout.writeln('  ✗ 目录为空');
        continue;
      }
      if (src.id == 'baozimh') {
        stdout.writeln(
          '    目录头尾：${d.chapters.take(6).map((c) => c.name).join(' / ')}'
          ' … ${d.chapters.skip(d.chapters.length - 6).map((c) => c.name).join(' / ')}',
        );
      }
      stdout.writeln('    首话 ${d.chapters.first.name} ${d.chapters.first.url}');
      final pages = await repo.pageUrlsByChapterUrl(d.chapters.first.url);
      stdout.writeln('    首话图片 ${pages.length} 张');
    } catch (e) {
      stdout.writeln('  ✗ $e');
    }
  }
}
