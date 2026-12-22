import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;
  List<int> png(int n, [int fill = 1]) =>
      [0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(n - 4, fill)];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_stale_img_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<(AppState, ShelfItem)> makeApp() async {
    final app = AppState();
    await app.init(dir);
    await app.prepareCache();
    await app.prepareImageCache();
    await app.prepareComicCache();
    final b = Book(
      name: '图册',
      bookUrl: 'http://x/stale',
      sourceUrl: 'http://s',
      sourceName: 's',
    );
    await app.addToShelf(b, chapterCount: 2);
    return (app, app.find(b)!);
  }

  test('正文插图重下页数变少：旧的高序号图被清掉', () async {
    final (app, item) = await makeApp();
    expect(
      await app.writeChapterImages(item, 0, [
        png(300, 1),
        png(310, 2),
        png(320, 3),
      ]),
      isTrue,
    );
    expect((await app.readChapterImages(item, 0))!.length, 3);

    expect(await app.writeChapterImages(item, 0, [png(250, 9)]), isTrue);
    final files = await app.readChapterImages(item, 0);
    expect(files, isNotNull);
    expect(files!.length, 1);
    expect(files.single.path.endsWith('0.png'), isTrue);
    expect(await files.single.length(), 250);
  });

  test('漫画缓存重下：过滤废图后紧密编号且清掉旧页', () async {
    final (app, item) = await makeApp();
    await app.writeCachedImages(item, 0, [
      png(300, 1),
      png(310, 2),
      png(320, 3),
      png(330, 4),
    ]);
    expect((await app.readCachedImages(item, 0))!.length, 4);

    // 中间夹一张 HTML 伪图：应被过滤，后一张紧接编号 1
    await app.writeCachedImages(item, 0, [
      png(240, 5),
      '<html>not an image</html>'.codeUnits,
      png(260, 6),
    ]);
    final files = await app.readCachedImages(item, 0);
    expect(files, isNotNull);
    expect(files!.length, 2);
    expect(files[0].uri.pathSegments.last, '0');
    expect(files[1].uri.pathSegments.last, '1');
    expect(await files[0].length(), 240);
    expect(await files[1].length(), 260);

    // 再重下只剩一张：旧的 1 号页不能残留
    await app.writeCachedImages(item, 0, [png(210, 7)]);
    final one = await app.readCachedImages(item, 0);
    expect(one!.length, 1);
    expect(await one.single.length(), 210);
  });
}