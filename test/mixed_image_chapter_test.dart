/// 混排章节（文字 + 插图）的落盘链路。
///
/// 以前 `AppState.writeCached` 只认「整章只有一行 `image://`」的纯图片章，
/// 轻小说文库 / EPUB 那种「文字里夹插图」的章节，图永远不会落盘 ——
/// 阅读页拿不到文件，只能显示「插图缺失」。这组用例锁住新行为。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/chapter_images.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  late Directory dir;

  /// 造一段「像图」的字节：PNG 魔数 + 填充，长度正好 [n]。
  /// v1.26.27 起 `writeChapterImages` 会按魔数过滤，纯填充会被当垃圾丢掉。
  List<int> png(int n, [int fill = 1]) =>
      [0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(n - 4, fill)];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_mixed_');
    PendingChapterImages.clear();
  });

  tearDown(() async {
    PendingChapterImages.clear();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<(AppState, ShelfItem)> makeApp() async {
    final app = AppState();
    await app.init(dir);
    await app.prepareCache();
    await app.prepareImageCache();
    final b = Book(
      name: '混排书',
      bookUrl: 'http://x/mixed',
      sourceUrl: 'http://s',
      sourceName: 's',
    );
    await app.addToShelf(b, chapterCount: 2);
    return (app, app.find(b)!);
  }

  test('混排章节：图按出现顺序落盘，正文引用行保留', () async {
    final (app, item) = await makeApp();
    PendingChapterImages.put('wk1234_567', [
      png(300, 1),
      png(400, 2),
    ]);

    final lines = [
      '第一段',
      'image://wk1234_567:0',
      '第二段',
      'image://wk1234_567:1',
      '第三段',
    ];
    expect(await app.writeCached(item, 0, lines), isTrue);

    // 正文原样保留（引用行不能丢，否则阅读页不知道图在哪一段之后）
    expect(await app.readCached(item, 0), lines);

    final files = await app.readChapterImages(item, 0);
    expect(files, isNotNull);
    expect(files!.length, 2);
    // 文件名数字序 == 正文出现序
    expect(files[0].path.endsWith('0.png'), isTrue);
    expect(files[1].path.endsWith('1.png'), isTrue);
    expect(await files[0].length(), 300);
    expect(await files[1].length(), 400);
  });

  test('纯图片章的老行为不变', () async {
    final (app, item) = await makeApp();
    PendingChapterImages.put('107297359', [
      png(1024, 7),
    ]);
    expect(
      await app.writeCached(item, 1, [imageLine('107297359')]),
      isTrue,
    );
    final files = await app.readChapterImages(item, 1);
    expect(files!.single.path.endsWith('0.png'), isTrue);
  });

  test('取图失败的混排章：没有暂存图且盘上没图 → 写入失败', () async {
    final (app, item) = await makeApp();
    // 站点图床挂了：正文里有引用行，但中转站是空的
    final lines = ['正文', 'image://wk9_1:0'];
    // 不能写成功——否则 `.txt` 存在、`hasCached` 认它已下载，读出来是空白
    expect(await app.writeCached(item, 0, lines), isFalse);
  });

  test('重复写同一章：中转站空了就沿用盘上的图，不会写坏', () async {
    final (app, item) = await makeApp();
    PendingChapterImages.put('wk1_1', [png(300, 1)]);
    final lines = ['甲', 'image://wk1_1:0', '乙'];
    expect(await app.writeCached(item, 0, lines), isTrue);
    final first = await app.readChapterImages(item, 0);

    // 第二次（阅读页预取 + 下载并发时的正常重写）：中转站已空，
    // 必须认「盘上已有图」而不是把这一章判失败
    expect(await app.writeCached(item, 0, lines), isTrue);
    final again = await app.readChapterImages(item, 0);
    expect(again!.single.path, first!.single.path);
    expect(await again.single.length(), 300);
  });

  test('同一章多张图共用一个中转键，只取一次', () async {
    final (app, item) = await makeApp();
    PendingChapterImages.put('wk7_3', [
      png(200, 1),
      png(201, 2),
      png(202, 3),
    ]);
    final lines = [
      'image://wk7_3:0',
      '图间文字',
      'image://wk7_3:1',
      'image://wk7_3:2',
    ];
    expect(await app.writeCached(item, 0, lines), isTrue);
    expect((await app.readChapterImages(item, 0))!.length, 3);
    // 取完即删：不允许残留导致下一章误用这一章的字
    expect(PendingChapterImages.pendingCount, 0);
  });

  test('JPEG 插图按 .jpg 落盘，后缀与实际字节一致', () async {
    final (app, item) = await makeApp();
    // 文库的插图是 JPEG；一律存 .png 会让导出/分享按后缀给出的 MIME 出错
    final jpeg = [0xFF, 0xD8, 0xFF, ...List<int>.filled(300, 0x22)];
    PendingChapterImages.put('wk5_2', [jpeg]);
    expect(
      await app.writeCached(item, 0, ['正文', 'image://wk5_2:0']),
      isTrue,
    );
    final files = await app.readChapterImages(item, 0);
    expect(files!.single.path.endsWith('0.jpg'), isTrue);
    final bytes = await files.single.readAsBytes();
    expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
  });

  test('同一序号换了格式重下：旧文件被清掉，不留重复页', () async {
    final (app, item) = await makeApp();
    PendingChapterImages.put('k1', [
      [0x89, 0x50, 0x4E, 0x47, ...List<int>.filled(100, 1)],
    ]);
    await app.writeCached(item, 0, ['image://k1:0']);
    expect((await app.readChapterImages(item, 0))!.single.path.endsWith('.png'), isTrue);

    // 换源后同一章同一页变成 JPEG
    PendingChapterImages.put('k1', [
      [0xFF, 0xD8, 0xFF, ...List<int>.filled(100, 2)],
    ]);
    await app.writeCached(item, 0, ['image://k1:0']);
    final after = await app.readChapterImages(item, 0);
    expect(after!.length, 1, reason: '同序号的两份不能同时留着');
    expect(after.single.path.endsWith('.jpg'), isTrue);
  });

  group('v1.26.27 · 图片字节校验（HTML 错误页不许当插图落盘）', () {
    final html = '<html><body>404 Not Found</body></html>'.codeUnits;

    test('全是 HTML 的图：writeChapterImages 直接失败，磁盘一张不留', () async {
      final (app, item) = await makeApp();
      final ok = await app.writeChapterImages(item, 0, [
        [...html, ...List<int>.filled(200, 0x20)],
      ]);
      expect(ok, isFalse);
      expect(await app.readChapterImages(item, 0), isNull);
    });

    test('混排章里夹一张 HTML：真图照存，HTML 丢掉，编号保持密集', () async {
      final (app, item) = await makeApp();
      PendingChapterImages.put('wk9_9', [
        png(300, 1),
        [...html, ...List<int>.filled(200, 0x20)],
        png(320, 2),
      ]);
      expect(
        await app.writeCached(item, 0, ['image://wk9_9:0', 'image://wk9_9:2']),
        isTrue,
      );
      final files = await app.readChapterImages(item, 0);
      // 只有两张是真图；阅读页按下标取图（files[idx]），所以文件名必须
      // 重新紧密编号成 0 / 1，不能留洞
      expect(files!.length, 2);
      expect(files[0].path.endsWith('0.png'), isTrue);
      expect(files[1].path.endsWith('1.png'), isTrue);
      expect(await files[0].length(), 300);
      expect(await files[1].length(), 320);
    });

    test('旧版本落下的脏文件：读取时自愈删除，返回 null', () async {
      final (app, item) = await makeApp();
      await app.writeChapterImages(item, 0, [png(300, 1)]);
      final real = (await app.readChapterImages(item, 0))!;
      // 手动造一个「后缀是 .png、内容其实是 HTML」的脏文件（模拟老版本落下的）
      final dirty = File('${real.single.parent.path}/7.png');
      await dirty.writeAsBytes([...html, ...List<int>.filled(200, 0x20)]);

      final files = await app.readChapterImages(item, 0);
      expect(files!.length, 1, reason: '脏文件必须被剔除');
      expect(files.single.path, real.single.path);
      expect(await dirty.exists(), isFalse, reason: '脏文件应被当场删掉');
    });

    test('漫画：writeCachedImages 过滤非图片字节', () async {
      final app = AppState();
      await app.init(dir);
      await app.prepareComicCache();
      final b = Book(
        name: '漫',
        bookUrl: 'http://x/comic',
        sourceUrl: 'http://s',
        sourceName: 's',
      );
      await app.addToShelf(b, chapterCount: 1);
      final item = app.find(b)!;
      await app.writeCachedImages(item, 0, [
        png(300, 1),
        [...html, ...List<int>.filled(200, 0x20)],
      ]);
      final files = await app.readCachedImages(item, 0);
      expect(files!.length, 1);
      expect(await files.single.length(), 300);
    });

    test('漫画：importComic 直接接收 Uint8List 图片', () async {
      final app = AppState();
      await app.init(dir);
      await app.prepareLocalBooks();
      await app.prepareComicCache();
      final book = await app.importComic(
        title: '漫',
        chapterNames: ['一话'],
        chapterImages: [
          [Uint8List.fromList(png(300, 1))],
        ],
      );
      final item = ShelfItem(
        book: book,
        chapters: [Chapter(name: '一话', url: 'local://0')],
      );
      final files = await app.readCachedImages(item, 0);
      expect(await files!.single.length(), 300);
    });
  });
}