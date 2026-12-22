/// 图片章缓存占用统计（设置页「下载」一行要对得上下载管理页）。
///
/// 以前设置页只数 `.txt` + 漫画 + 文献，图片章（刺猬猫 VIP 章整页 PNG）
/// 落在 `chapters/img/<key>_<i>/` 里完全没算，两个页面的「下载占用」对不上。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_imgstat_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('没有图片章目录时返回 0，不抛', () async {
    final app = AppState();
    await app.init(dir);
    final s = await app.chapterImageCacheStat();
    expect(s.count, 0);
    expect(s.bytes, 0);
  });

  test('写入两章的正文图后：章数按目录数，字节数按 PNG 总和', () async {
    final app = AppState();
    await app.init(dir);
    await app.prepareImageCache();
    final b = Book(
      name: '图片书',
      bookUrl: 'http://x/img',
      sourceUrl: 'http://s',
      sourceName: 's',
    );
    await app.addToShelf(b, chapterCount: 2);
    final item = app.find(b)!;

    // 第 0 章两张 1KB 页，第 1 章一张 2KB 页 → count=2 章，bytes=4096
    // 字节必须带图片魔数：v1.26.27 起 writeChapterImages 会过滤非图片字节
    List<int> png(int n, int fill) =>
        [0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(n - 4, fill)];
    await app.writeChapterImages(item, 0, [png(1024, 7), png(1024, 8)]);
    await app.writeChapterImages(item, 1, [png(2048, 9)]);

    final s = await app.chapterImageCacheStat();
    expect(s.count, 2);
    expect(s.bytes, 4096);
  });
}
