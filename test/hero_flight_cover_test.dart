/// 回归：Hero 飞行图和落地图必须是**同一张已解好的纹理**。
///
/// 事故形态：「封面已经飞到了，停在那里又闪一下」。
///
/// 根因有两条腿，缺一条都还闪：
///
/// ① **飞行图和落地图的 imageCache key 不同**。
///    落地后的 `Cover` 用 `cacheWidth: coverDecodeWidth(w, dpr)` 解码
///    （详情页 92dp × dpr3 → 288 档），而飞行图早期版本画的是**裸**
///    `MemoryImage`（key = 原始字节）。两个 key 不同 → 落地那一帧仍要现解
///    一张 288 档，闪动只是从「飞行中」挪到了「落地后」。
///    所以飞行图必须按**目标侧同一档位**取宽 —— 见下方第一、二、四条断言。
///
/// ② **落地那一帧的 `Cover` 还在排队**。
///    详情页的 `Cover` 是在 Hero 落地那一帧才第一次 build 的（飞行期间
///    目标侧 child 不建，见 `_HeroState.build` 的 `showPlaceholder`）。
///    它默认要过 `CoverFlowGate`「一次只出一张」的队列，落地瞬间屏幕上是
///    灰底占位 + 首字，几帧后图才顶上来。
///    所以详情页那张封面传 `immediate: true` —— 独占大图，直接上屏。
///    第五条断言锁这一条。
@TestOn('vm')
library;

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

/// 1×1 真 PNG：假字节解码失败会走 errorBuilder，`Image` 就不在树里了。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

const String _url = 'https://example.com/flight-cover.jpg';
const double _dpr = 3;

Widget _host(Widget child) => MediaQuery(
  data: const MediaQueryData(devicePixelRatio: _dpr),
  child: MaterialApp(home: Scaffold(body: Center(child: child))),
);

/// 落地后 `Cover` 会用的解码宽度 —— 断言和它比，不写死数字。
int _landingWidth(double coverWidth) => coverDecodeWidth(coverWidth, _dpr);

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hero_flight_cover_test_');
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

  Future<void> seed(WidgetTester tester, {String url = _url}) async {
    await tester.runAsync(() async {
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(_tinyPng);
      await CoverStore.instance.load(url);
    });
  }

  testWidgets('飞行图用的就是落地后那一档（同一 imageCache key）', (tester) async {
    await seed(tester);
    await tester.pumpWidget(
      _host(
        Hero(
          tag: 'h',
          child: const Cover(url: _url, title: '书', width: 92, height: 128),
        ),
      ),
    );
    final heroCtx = tester.element(find.byType(Hero));
    final shuttle = heroFlightCover(
      heroCtx,
      const AlwaysStoppedAnimation<double>(0.5),
      HeroFlightDirection.push,
      heroCtx,
      heroCtx,
    );
    await tester.pumpWidget(_host(shuttle));

    final img = tester.widget<Image>(find.byType(Image));
    // 关键：必须是带**目标档位**的 ResizeImage，且宽等于落地那档。
    // 裸 MemoryImage 会让两侧各解一遍（旧的错误做法，闪在落地后）；
    // 档位对不上同样各解一遍，所以必须比数值。
    expect(img.image, isA<ResizeImage>());
    expect((img.image as ResizeImage).width, _landingWidth(92));
    expect(img.fit, BoxFit.cover); // Rect 比例与 3:4 不一致时不能拉扁
  });

  testWidgets('内存里没有字节时原样交回 hero.child，不硬造占位', (tester) async {
    await tester.pumpWidget(
      _host(
        Hero(
          tag: 'h',
          child: const Cover(
            url: 'https://example.com/not-seeded.jpg',
            title: '书',
            width: 92,
            height: 128,
          ),
        ),
      ),
    );
    final heroCtx = tester.element(find.byType(Hero));
    final shuttle = heroFlightCover(
      heroCtx,
      const AlwaysStoppedAnimation<double>(0.5),
      HeroFlightDirection.push,
      heroCtx,
      heroCtx,
    );
    expect(shuttle, same((heroCtx.widget as Hero).child));
  });

  testWidgets('Hero → ClipRRect → Cover：拆得出封面，档位一致，圆角保留', (tester) async {
    await seed(tester);
    await tester.pumpWidget(
      _host(
        Hero(
          tag: 'h',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: const Cover(url: _url, title: '书', width: 104, height: 146),
          ),
        ),
      ),
    );
    final heroCtx = tester.element(find.byType(Hero));
    final shuttle = heroFlightCover(
      heroCtx,
      const AlwaysStoppedAnimation<double>(0.5),
      HeroFlightDirection.push,
      heroCtx,
      heroCtx,
    );
    await tester.pumpWidget(_host(shuttle));

    final img = tester.widget<Image>(find.byType(Image));
    expect((img.image as ResizeImage).width, _landingWidth(104));
    expect(find.byType(ClipRRect), findsOneWidget); // 圆角必须还在
  });

  testWidgets('详情页那种 Hero → Pressable → Cover 也要拆得到', (tester) async {
    // 详情页的封面可点（点一下换封面候选），中间隔着一层 Pressable。
    // 早期实现只认 `Hero → Cover` / `Hero → ClipRRect → Cover`，这里落空后
    // 直接 `return hero.child` —— 飞行期间画的还是详情页自己那张 Cover，
    // 于是「同 key」这件事根本没发生，落地照样闪。
    await seed(tester);
    await tester.pumpWidget(
      _host(
        Hero(
          tag: 'h',
          child: Pressable(
            onTap: () {},
            child: const Cover(url: _url, title: '书', width: 92, height: 128),
          ),
        ),
      ),
    );
    final heroCtx = tester.element(find.byType(Hero));
    final shuttle = heroFlightCover(
      heroCtx,
      const AlwaysStoppedAnimation<double>(0.5),
      HeroFlightDirection.push,
      heroCtx,
      heroCtx,
    );
    await tester.pumpWidget(_host(shuttle));

    final img = tester.widget<Image>(find.byType(Image));
    expect((img.image as ResizeImage).width, _landingWidth(92));
  });

  testWidgets('Cover(immediate: true) 命中内存时首帧即图，不等队列', (tester) async {
    // 落地那一帧 `Cover` 才第一次 build；若它还去 `CoverFlowGate` 排队，
    // 屏幕上会先出现灰底占位再顶图 —— 用户看到的就是「到了又闪」。
    await seed(tester);
    await tester.pumpWidget(
      _host(
        const Cover(
          url: _url,
          title: '书',
          width: 92,
          height: 128,
          immediate: true,
        ),
      ),
    );
    // 只 pump 一帧：没有任何异步等待，图应该已经在了。
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
  });
}