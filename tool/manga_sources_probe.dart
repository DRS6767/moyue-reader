/// 图源全链路探针：搜索 → 详情 → 章节 → 图片字节。
///
/// 直接用 App 里的类，不复制任何网络逻辑，因此这里通过就代表阅读页
/// 的取图链路也是通的。用法：
/// ```
/// dart run tool/manga_sources_probe.dart            # 全部图源
/// dart run tool/manga_sources_probe.dart kuaikan    # 只测一个
/// ```
library;

import 'dart:io';

import '../lib/data/net.dart';
import '../lib/manga/manga_repository.dart';

const cases = <String, String>{
  'qq': '元尊',
  'baozimh': '进击的巨人',
  'kuaikan': '元尊',
  '1kkk': '元尊',
  'dm5': '进击的BBA',
  'mangadex': 'Solo Leveling',
};

Future<void> main(List<String> args) async {
  final repo = MangaRepository();
  final only = args.isEmpty ? null : args.first;
  var ok = 0;
  var fail = 0;
  for (final entry in cases.entries) {
    if (only != null && only != entry.key) continue;
    stdout.writeln('===== ${entry.key} · 关键词「${entry.value}」=====');
    try {
      await _probe(repo, entry.key, entry.value);
      ok++;
    } catch (e) {
      fail++;
      stdout.writeln('✗ ${entry.key}: $e');
    }
  }
  stdout.writeln('===== 结果：$ok 个可用，$fail 个不可用 =====');
}

Future<void> _probe(MangaRepository repo, String id, String keyword) async {
  final src = repo.sources[id]!;
  final t0 = DateTime.now();
  final list = await src.search(keyword);
  stdout.writeln('搜索 ${list.length} 条，用时 ${_ms(t0)}ms');
  if (list.isEmpty) throw '搜索无结果';
  stdout.writeln('  首条：${list.first.title} (${list.first.id})');

  final detail = await src.detail(list.first);
  stdout.writeln('目录 ${detail.chapters.length} 话，用时 ${_ms(t0)}ms');
  if (detail.chapters.isEmpty) throw '目录为空';

  // 走真实的虚拟章节地址 + 仓库解析 + 图源请求头，和 ComicPage 完全一致
  final ch = detail.chapters.first;
  stdout.writeln('  首话：${ch.name}  ${ch.url}');
  final pages = await repo.pageUrlsByChapterUrl(ch.url);
  stdout.writeln('图片 ${pages.length} 张，用时 ${_ms(t0)}ms');
  if (pages.isEmpty) throw '图片为空';

  final headers = repo.imageHeadersFor(ch.url, pages.first);
  stdout.writeln('  请求头：$headers');
  stdout.writeln('  首图：${pages.first}');
  final bytes = await Net.fetchBytes(pages.first, headers: headers);
  if (bytes == null || bytes.isEmpty) throw '首图下载失败（Referer / UA / 签名）';
  final jpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
  final png = bytes.length > 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;
  final webp = bytes.length > 12 &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP';
  stdout.writeln(
    '  ✓ ${bytes.length} 字节，识别格式：${jpeg
        ? 'JPEG'
        : png
            ? 'PNG'
            : webp
                ? 'WEBP'
                : '未知'}',
  );
  if (!(jpeg || png || webp)) throw '下载到的不是图片';
}

String _ms(DateTime t0) => DateTime.now().difference(t0).inMilliseconds.toString();
