import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/ui/widgets.dart';

String _diskName(String url) =>
    sha1.convert(utf8.encode(url)).toString().substring(0, 32);

/// 1×1 真 PNG：假字节解码失败，precacheImage 不会往 imageCache 里放东西。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

const String _url = 'https://example.com/hero-prefetch.jpg';

Widget _host(Widget child) => MediaQuery(
  data: const MediaQueryData(devicePixelRatio: 3),
  child: MaterialApp(home: Scaffold(body: Center(child: child))),
);

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hero_prefetch_test_');
    await CoverStore.instance.init(dir);
    imageCache.clear();
  });

  tearDown(() async {
    imageCache.clear();
    CoverStore.instance.evictAll();
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> seed(WidgetTester tester) async {
    await tester.runAsync(() async {
      await File('${dir.path}/${_diskName(_url)}').writeAsBytes(_tinyPng);
      await CoverStore.instance.load(_url);
    });
  }

  Future<Object> cacheKeyFor(double width) async {
    final bytes = CoverStore.instance.peek(_url)!;
    return ResizeImage(
      MemoryImage(bytes),
      width: coverDecodeWidth(width, 3),
    ).obtainKey(ImageConfiguration.empty);
  }

  testWidgets('有字节时把详情页档位解好，名额一圈下来不漏', (tester) async {
    await seed(tester);
    await tester.pumpWidget(_host(const SizedBox(key: Key('host'))));
    final ctx = tester.element(find.byKey(const Key('host')));

    await tester.runAsync(
      () => prefetchHeroCover(ctx, _url, kBookDetailCoverWidth),
    );

    final key = await cacheKeyFor(kBookDetailCoverWidth);
    expect(imageCache.containsKey(key), isTrue);
  });

  testWidgets('小说与预解档位共用常量：预的就是详情页那一档', (tester) async {
    await seed(tester);
    await tester.pumpWidget(_host(const SizedBox(key: Key('host'))));
    final ctx = tester.element(find.byKey(const Key('host')));

    await tester.runAsync(
      () => prefetchHeroCover(ctx, _url, kBookDetailCoverWidth),
    );

    // 列表 62dp 在 dpr=3 下是 192 档，详情页 92dp 是 288 档；
    // 若预解仍按列表档位做，这两个判断会一真一假。
    expect(
      imageCache.containsKey(await cacheKeyFor(kBookDetailCoverWidth)),
      isTrue,
    );
    expect(
      imageCache.containsKey(await cacheKeyFor(62)),
      isFalse,
    );
  });

  testWidgets('内存里没有字节时不下载、不占名额', (tester) async {
    await tester.pumpWidget(_host(const SizedBox(key: Key('host'))));
    final ctx = tester.element(find.byKey(const Key('host')));

    await tester.runAsync(
      () => prefetchHeroCover(ctx, 'https://example.com/not-seeded.jpg', 92),
    );

    expect(imageCache.currentSize, 0);
  });

  testWidgets('空 url 与本地文件直接跳过', (tester) async {
    await tester.pumpWidget(_host(const SizedBox(key: Key('host'))));
    final ctx = tester.element(find.byKey(const Key('host')));

    await tester.runAsync(() async {
      await prefetchHeroCover(ctx, '   ', 92);
      await prefetchHeroCover(ctx, 'file:///tmp/cover.png', 92);
    });

    expect(imageCache.currentSize, 0);
  });

}
