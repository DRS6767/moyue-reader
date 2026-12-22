import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/cbz_stream_writer.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

List<int> png(int seed, [int size = 2048]) => <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  for (var i = 0; i < size - 8; i++) (seed * 31 + i * 7) & 0xFF,
];

List<int> jpg(int seed, [int size = 1500]) => <int>[
  0xFF, 0xD8, 0xFF, 0xE0,
  for (var i = 0; i < size - 4; i++) (seed * 17 + i * 3) & 0xFF,
];

late Directory root;

void main() {
  late AppState app;
  late ShelfItem item;
  final pageBytes = <String, List<int>>{};

  setUp(() async {
    AppState.debugCbzProbe = null;
    AppState.debugCbzFailStreamAtPage = null;
    AppState.debugForceCbzFallback = false;
    LitRepo.debugListFiles = () async => const <LitFile>[];
    root = await Directory.systemTemp.createTemp('maodie_cbz_');
    app = AppState();
    await app.init(root);
    await app.prepareCache();
    await app.prepareImageCache();
    await app.prepareComicCache();
    final book = Book(
      name: '长漫:测试/书',
      author: '作者',
      bookUrl: 'https://example.com/comic/cbz',
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
      mediaType: MediaKind.comic,
    );
    await app.addToShelf(book, chapters: const [
      Chapter(name: '第1话', url: 'c0'),
      Chapter(name: '第2话', url: 'c1'),
      Chapter(name: '第3话', url: 'c2'),
    ]);
    item = app.find(book)!;

    // 500 页：第 0 话 300 张 PNG、第 1 话 150 张 PNG、第 2 话 50 张 JPG
    pageBytes.clear();
    var pageNo = 1;
    for (final (chapter, count, isJpg) in [(0, 300, false), (1, 150, false), (2, 50, true)]) {
      final imgs = <List<int>>[];
      for (var k = 0; k < count; k++) {
        final b = isJpg ? jpg(pageNo) : png(pageNo);
        imgs.add(b);
        final ext = isJpg ? '.jpg' : '.png';
        final name =
            '${chapter.toString().padLeft(4, '0')}_'
            '${pageNo.toString().padLeft(4, '0')}$ext';
        pageBytes[name] = b;
        pageNo++;
      }
      await app.writeCachedImages(item, chapter, imgs);
    }
    expect(pageBytes.length, 500);
  });

  tearDown(() async {
    AppState.debugCbzProbe = null;
    AppState.debugCbzFailStreamAtPage = null;
    AppState.debugForceCbzFallback = false;
    LitRepo.debugListFiles = null;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } catch (_) {}
  });

  Future<Map<String, List<int>>> unzip(File f) async {
    final arc = ZipDecoder().decodeBytes(await f.readAsBytes());
    final out = <String, List<int>>{};
    for (final e in arc) {
      if (!e.isFile) continue;
      out[e.name] = e.content as List<int>;
    }
    return out;
  }

  test('500 页逐页流式导出：顺序/扩展名/内容与期望一致，校验后发布且无残留临时文件', () async {
    final streamHeld = <int, int>{};
    final modes = <String>{};
    AppState.debugCbzProbe = (mode, held, page) {
      modes.add(mode);
      streamHeld[page] = held;
    };

    final file = await app.exportComicCbz(item, [2, 0, 1]);
    expect(file, isNotNull);
    expect(modes, {'stream'});
    expect(file!.path.endsWith('.cbz'), isTrue);
    // 文件名里的非法字符被替换
    expect(file.path, contains('长漫_测试_书.cbz'));

    final got = await unzip(file);
    expect(got.keys.toList(), pageBytes.keys.toList(), reason: '页序与扩展名一致');
    for (final name in pageBytes.keys) {
      expect(got[name], pageBytes[name], reason: '解包内容逐字节一致: $name');
    }

    // 峰值：任意时刻只持有一页（与 500 页总字节对照）
    final sumBytes = pageBytes.values.fold<int>(0, (s, b) => s + b.length);
    final maxPage = pageBytes.values.map((b) => b.length).reduce((a, b) => a > b ? a : b);
    final peak = streamHeld.values.reduce((a, b) => a > b ? a : b);
    expect(peak, maxPage, reason: '流式峰值 = 最大单页字节');
    expect(sumBytes, greaterThan(peak * 100), reason: '旧方案同时持有全部 500 页');

    // 不残留 .part
    final share = Directory('${root.path}/share');
    expect(
      share.listSync().where((e) => e.path.endsWith('.part')).toList(),
      isEmpty,
    );
  });

  test('旧整包路径（回退）产物与流式产物内容一致，但峰值随页数线性增长', () async {
    final streamFile = await app.exportComicCbz(item, [0, 1, 2]);
    expect(streamFile, isNotNull);
    final streamGot = await unzip(streamFile!);

    var memPeak = 0;
    final modes = <String>{};
    AppState.debugCbzProbe = (mode, held, page) {
      modes.add(mode);
      if (held > memPeak) memPeak = held;
    };
    AppState.debugForceCbzFallback = true;
    final memFile = await app.exportComicCbz(item, [0, 1, 2]);
    expect(memFile, isNotNull);
    expect(modes, {'memory'});
    final memGot = await unzip(memFile!);
    expect(memGot.keys.toList(), streamGot.keys.toList());
    for (final k in streamGot.keys) {
      expect(memGot[k], streamGot[k]);
    }
    final sumBytes = pageBytes.values.fold<int>(0, (s, b) => s + b.length);
    expect(memPeak, sumBytes, reason: '旧路径同时持有全部页字节');
  });

  test('流式写到第 3 页失败：清理临时文件并回退成功，内容不变', () async {
    final modes = <String>{};
    AppState.debugCbzProbe = (mode, held, page) => modes.add(mode);
    AppState.debugCbzFailStreamAtPage = 3;

    final file = await app.exportComicCbz(item, [0, 1, 2]);
    expect(file, isNotNull);
    expect(modes, containsAll(['stream', 'memory']), reason: '先流式，失败后回退');

    final got = await unzip(file!);
    expect(got.keys.toList(), pageBytes.keys.toList());
    for (final name in pageBytes.keys) {
      expect(got[name], pageBytes[name], reason: '回退产物逐字节一致');
    }
    final share = Directory('${root.path}/share');
    expect(
      share.listSync().where((e) => e.path.endsWith('.part')).toList(),
      isEmpty,
      reason: '失败的临时归档要删掉',
    );
  });

  test('没有任何可导出的页：返回 null 且不留下空包 / 临时文件', () async {
    final file = await app.exportComicCbz(item, [99]);
    expect(file, isNull);
    final share = Directory('${root.path}/share');
    if (share.existsSync()) {
      expect(share.listSync(), isEmpty);
    }
  });

  test('ZipVerify：正常归档通过；文件名不符 / EOCD 损坏 / 截断都拒绝发布', () async {
    final dir = Directory('${root.path}/verify')..createSync(recursive: true);
    final f = File('${dir.path}/t.zip');
    final w = await CbzStreamWriter.open(f);
    await w.addPage('0000_0001.png', png(1, 512));
    await w.addPage('0000_0002.png', png(2, 512));
    await w.finish();
    expect(f.existsSync(), isTrue);

    expect(
      await ZipVerify.verify(f, expectedNames: ['0000_0001.png', '0000_0002.png']),
      isTrue,
    );
    expect(
      await ZipVerify.verify(f, expectedNames: ['0000_0001.png', '0000_0003.png']),
      isFalse,
    );
    expect(
      await ZipVerify.verify(f, expectedNames: ['0000_0001.png']),
      isFalse,
    );

    // 标准解压器能读
    final arc = ZipDecoder().decodeBytes(f.readAsBytesSync());
    expect(arc.files.map((e) => e.name).toList(), ['0000_0001.png', '0000_0002.png']);
    expect(arc.files.first.content, png(1, 512));

    // 损坏 EOCD
    final bytes = f.readAsBytesSync();
    bytes[bytes.length - 22] ^= 0xFF;
    final bad = File('${dir.path}/bad.zip')..writeAsBytesSync(bytes);
    expect(
      await ZipVerify.verify(bad, expectedNames: ['0000_0001.png', '0000_0002.png']),
      isFalse,
    );

    // 截断
    final cut = File('${dir.path}/cut.zip')
      ..writeAsBytesSync(f.readAsBytesSync().sublist(0, 10));
    expect(
      await ZipVerify.verify(cut, expectedNames: ['0000_0001.png', '0000_0002.png']),
      isFalse,
    );
  });
}