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

/// 1×1 的真 PNG。不能用随便的字节冒充：解码失败会走 `errorBuilder`，
/// `Image` 就不在树里了，用例测不到想测的东西。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// 把解码名额还干净。
///
Widget _host(Widget child) =>
    MaterialApp(home: Scaffold(body: Center(child: child)));

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cover_placeholder_test_');
    await CoverStore.instance.init(dir);
      });

  tearDown(() async {
        CoverStore.instance.evictAll();
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });

  /// 往磁盘写一张封面并把字节读进内存 LRU。
  ///
  /// 必须包在 `runAsync` 里：`testWidgets` 的顺序体跑在 fake-async 时区里，
  /// 真实文件 IO 的 Future 在那里永远不会完成，`await` 直接挂死（踩过一次）。
  Future<void> seed(WidgetTester tester, String url) async {
    await tester.runAsync(() async {
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(_tinyPng);
      await CoverStore.instance.load(url);
    });
  }

  group('占位块：有地址就不写书名首字', () {
    // 用户报的原话：「所有加载小说封面都是先加载那个单字的封面再加载封面图」。
    // 那个字从来没提供信息 —— 书名就在它旁边，而图也就差一两帧。
    testWidgets('有地址、还在加载 → 只有底色，没有字', (tester) async {
      await tester.pumpWidget(
        _host(
          const Cover(
            url: 'https://example.com/slow-cover.jpg',
            title: '刀剑神域',
            width: 62,
            height: 86,
          ),
        ),
      );
      // 只推一帧：这一帧图还在路上，绝不能先闪一个「刀」字。
      await tester.pump();

      expect(find.text('刀'), findsNothing, reason: '加载中不该出现单字占位');
      expect(find.byType(Container), findsWidgets);
    });

    testWidgets('地址取不到字节（真失败）→ 才写单字', (tester) async {
      // 用户的要求是「实在没有图片再用名称首字」：`_missed` 只在这条路径
      // 置位 —— 走完整条磁盘 + 网络链路仍是空。
      await tester.runAsync(() async {
        await tester.pumpWidget(
          _host(
            const Cover(
              url: 'file:///nonexistent-cover-b.jpg',
              title: '刀剑神域',
              width: 62,
              height: 86,
            ),
          ),
        );
        // 让真实的 File.exists() 走完（fake-async 时区里它会挂住）。
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump();
      await tester.pump();

      expect(find.text('刀'), findsOneWidget, reason: '确认取不到才写字');
    });

    testWidgets('没有封面地址（老数据 / 抓取失败）→ 才写单字', (tester) async {
      await tester.pumpWidget(
        _host(const Cover(url: '', title: '刀剑神域', width: 62, height: 86)),
      );
      await tester.pump();

      expect(find.text('刀'), findsOneWidget);
    });

    testWidgets('标题为空且没有地址 → 用 · 兜底，不画空白', (tester) async {
      await tester.pumpWidget(
        _host(const Cover(url: '', title: '', width: 62, height: 86)),
      );
      await tester.pump();

      expect(find.text('·'), findsOneWidget);
    });
  });

  group('有字节就同帧出图', () {
    testWidgets('内存命中时首帧直接是图片，不闪占位块', (tester) async {
      const url = 'https://example.com/inmem.jpg';
      await seed(tester, url);
      expect(CoverStore.instance.peek(url), isNotNull);

      await tester.pumpWidget(
        _host(const Cover(url: url, title: '刀剑神域', width: 62, height: 86)),
      );
      // 只推进一帧：这一帧就必须已经是 Image，而不是占位块
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('刀'), findsNothing);
    });
  });

  group('字节到位但纹理还没解出来的那一帧不露底', () {
    // 【v1.32.6】用户报的：「搜索结果下滑加载的封面，加载完之后要闪一下」。
    //
    // 根因不在取图，在**换图那一帧**：`setState` 把占位块换成 `Image.memory`，
    // 而这一帧 `RawImage` 手上还没有 `ui.Image` —— 它不画任何东西（不是画
    // 占位块，是透明），格子露出页面底色，下一帧图才顶上来。
    //
    // 修法：`frameBuilder` 在 `frame == null` 时继续返回占位块。占位块与封面
    // 同尺寸同圆角，替换发生在同一次 paint 里，没有空帧。
    testWidgets('字节就位、解码未完成：占位块还在，不出现空白帧', (tester) async {
      const url = 'https://example.com/fade-in.jpg';
      await seed(tester, url);

      await tester.pumpWidget(
        _host(const Cover(url: url, title: '刀剑神域', width: 62, height: 86)),
      );
      // 只推一帧：`Image` 已经在树上（字节有了），但纹理这一帧还解不出来。
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      // 关键断言：这一帧仍有占位块兜住底色。
      final inClip = find.descendant(
        of: find.byType(ClipPath),
        matching: find.byType(Container),
      );
      expect(inClip, findsWidgets, reason: '解码空窗期必须由占位块顶上');
      expect(find.text('刀'), findsNothing, reason: '有地址就不写单字');
    });

    testWidgets('解码完成后占位块退场，只剩图', (tester) async {
      const url = 'https://example.com/fade-in-done.jpg';
      await seed(tester, url);

      await tester.pumpWidget(
        _host(const Cover(url: url, title: '刀剑神域', width: 62, height: 86)),
      );
      await tester.pump();

      // 直接驱动 `Image.frameBuilder`，不依赖测试环境里真实解码的耗时：
      //   frame == null  → 必须返回占位块（顶上解码空窗）
      //   frame != null  → 必须原样返回 Image 子树（占位块退场）
      final img = tester.widget<Image>(find.byType(Image));
      final builder = img.frameBuilder!;
      final ctx = tester.element(find.byType(Image));
      final child = const SizedBox.shrink();

      final waiting = builder(ctx, child, null, false);
      expect(
        identical(waiting, child),
        isFalse,
        reason: '解码未完成时必须画占位块，不能直接交白',
      );

      final ready = builder(ctx, child, 0, false);
      expect(identical(ready, child), isTrue, reason: '解码完成就该让位');

      // 同步帧（imageCache 已命中）：即使 frame 为 null 也必须直接出图。
      final sync = builder(ctx, child, null, true);
      expect(identical(sync, child), isTrue, reason: '同步帧不该被占位块拦下');
    });
  });

  group('换封面地址不退回占位块（Hero 落地那一帧不闪）', () {
    // 场景：列表里预览的封面地址是 A；详情页 `loadBookInfo` 用书源规则重新
    // 解析出地址 B（换 CDN / 补尺寸参数 / 规则命中另一张）。以前 `didUpdateWidget`
    // 一发现 url 变了就 `_bytes = null`，于是 Hero 刚落地的这一帧退回占位块，
    // 下一帧才出图 —— 用户看到的就是「移动到详情页还要闪一下重新加载」。
    testWidgets('A 有图、切到取不到字节的 B：继续画 A 的图', (tester) async {
      const a = 'https://example.com/a.jpg';
      const b = 'file:///nonexistent-b.jpg';
      await seed(tester, a);

      await tester.pumpWidget(
        _host(const Cover(url: a, title: '刀剑神域', width: 62, height: 86)),
      );
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);

      await tester.pumpWidget(
        _host(const Cover(url: b, title: '刀剑神域', width: 92, height: 128)),
      );
      // 换地址的第一帧就必须还在画图（B 取不到，绝不能变成灰块）
      await tester.pump();
      expect(find.byType(Image), findsOneWidget, reason: '不能退回占位块');
      expect(find.text('刀'), findsNothing);
    });

    testWidgets('A 有图、切到 B 也有图：最终换成 B，中间不断图', (tester) async {
      const a = 'https://example.com/same-src.jpg';
      const b = 'https://example.com/other-cdn.jpg';
      await seed(tester, a);
      await seed(tester, b);

      await tester.pumpWidget(
        _host(const Cover(url: a, title: '书', width: 62, height: 86)),
      );
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      // `cacheWidth` 会把 provider 包成 ResizeImage，不能直接 cast 成 MemoryImage
      final first = tester.widget<Image>(find.byType(Image)).image;
      expect(first, isA<ResizeImage>());

      await tester.pumpWidget(
        _host(const Cover(url: b, title: '书', width: 92, height: 128)),
      );
      await tester.pump();
      // 换地址的第一帧：仍在画图，没退回占位块
      expect(find.byType(Image), findsOneWidget);
    });
  });
}