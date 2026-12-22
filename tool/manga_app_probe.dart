/// 模拟 App 内真实取图链路：ComicPage → SourceRepo.loadComicPages
///   → MangaRepository.pageUrlsByChapterUrl → 图源 pages() → Net.fetchBytes。
///
/// 与 manga_probe.dart 的区别：后者用「真实章节对象」直连图源，
/// 这里走的是书架里保存的虚拟地址 `manga:{源}:{书}:{话}`，更贴近用户实际操作。
library;

import 'dart:io';

import '../lib/data/net.dart';
import '../lib/manga/manga_repository.dart';

Future<void> main(List<String> args) async {
  final comicId = args.isNotEmpty ? args[0] : '505430';
  final cid = args.length > 1 ? args[1] : '1';
  final repo = MangaRepository();
  final dir = Directory('D:/NovelApp/.probe');
  if (!await dir.exists()) await dir.create(recursive: true);
  await repo.init(dir);

  final chapterUrl = 'manga:qq:$comicId:$cid';
  stdout.writeln('输入章节地址: $chapterUrl');
  stdout.writeln('图源: ${repo.active.name} (${repo.active.baseUrl})');

  try {
    final urls = await repo.pageUrlsByChapterUrl(chapterUrl);
    stdout.writeln('解析出图片: ${urls.length} 张');
    if (urls.isEmpty) {
      stdout.writeln('✗ 链路在「章节数据解析」处断了');
      return;
    }
    stdout.writeln('首图: ${urls.first}');
    final bytes = await Net.fetchBytes(
      urls.first,
      referer: 'https://ac.qq.com/ComicView/index/id/$comicId/cid/$cid',
    );
    if (bytes == null) {
      stdout.writeln('✗ Net.fetchBytes 返回 null（HTTP 错误或超时）');
    } else {
      final jpeg = bytes.length > 2 &&
          bytes[0] == 0xFF &&
          bytes[1] == 0xD8;
      stdout.writeln('✓ ${bytes.length} 字节, JPEG=$jpeg');
    }
  } catch (e) {
    stdout.writeln('✗ 异常: $e');
  }
}
