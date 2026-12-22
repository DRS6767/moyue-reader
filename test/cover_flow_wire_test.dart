/// 封面出图闸门 × `Cover` 的行为级接线测试（v1.26.5）。
///
/// `cover_flow_gate_test.dart` 钉纯决策逻辑；这一组钉「接线是否真的生效」：
/// 用户口径是「书架图片可以一张张的加载，加载的慢也可以，但是要有顺序一张张
/// 加载，不要一下子全部加载出来」。
///
/// 关键点：**内存命中也要排队**。冷启动 `warmFromDisk` 会把整架封面搬进内存，
/// 旧实现里 `peek` 一命中就 setState → 一帧冒出几十张 `Image`，正是「一下子
/// 全部加载出来」。现在命中只代表「字节有了」，出图仍按票号一张张来。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/ui/cover_flow_gate.dart';
import 'package:moyue_reader/ui/widgets.dart';

String _diskName(String url) =>
    sha1.convert(utf8.encode(url)).toString().substring(0, 32);

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Widget _host(List<Widget> children) => MaterialApp(
  home: Scaffold(
    body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: children)),
  ),
);

void main() {
  late Directory dir;

  setUp(() async {
    CoverFlowGate.reset();
    dir = await Directory.systemTemp.createTemp('cover_flow_wire_test_');
    await CoverStore.instance.init(dir);
  });

  tearDown(() async {
    CoverFlowGate.reset();
    CoverStore.instance.evictAll();
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });

  /// 把封面字节写进磁盘 + 内存 LRU（模拟 `warmFromDisk` 之后的冷启动状态）。
  Future<void> seed(WidgetTester tester, String url) async {
    await tester.runAsync(() async {
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(_tinyPng);
      await CoverStore.instance.load(url);
    });
  }

  const a = 'https://example.com/a.jpg';
  const b = 'https://example.com/b.jpg';
  const c = 'https://example.com/c.jpg';

  testWidgets('三张封面内存全命中，也只出第一张', (tester) async {
    await seed(tester, a);
    await seed(tester, b);
    await seed(tester, c);
    expect(CoverStore.instance.peek(a), isNotNull, reason: '前提：字节都在内存里');
    expect(CoverStore.instance.peek(b), isNotNull);
    expect(CoverStore.instance.peek(c), isNotNull);

    await tester.pumpWidget(
      _host(const [
        Cover(url: a, title: '甲', width: 62, height: 86, order: 0),
        Cover(url: b, title: '乙', width: 62, height: 86, order: 1),
        Cover(url: c, title: '丙', width: 62, height: 86, order: 2),
      ]),
    );
    await tester.pump();

    expect(find.byType(Image), findsOneWidget,
        reason: '一次只出一张，不能一下子全部加载出来');

    // 队列状态：1 张在出、2 张排队。
    expect(CoverFlowGate.active, 1);
    expect(CoverFlowGate.queued, 2, reason: '后两张仍在排队，没有一起冒出来');
    expect(CoverFlowGate.headId, 1, reason: '排在队首的是第二张（order 1）');
  });

  testWidgets('滚动中新建封面一张都不出，停稳后才开始', (tester) async {
    await seed(tester, a);
    await seed(tester, b);

    CoverFlowGate.setScrolling(true);
    await tester.pumpWidget(
      _host(const [
        Cover(url: a, title: '甲', width: 62, height: 86),
        Cover(url: b, title: '乙', width: 62, height: 86),
      ]),
    );
    await tester.pump();

    expect(find.byType(Image), findsNothing, reason: '滚动期一张都不出');
    expect(CoverFlowGate.active, 0);
    expect(CoverFlowGate.queued, 2, reason: '两张都在排队，一张没放行');

    // 停稳：闸门打开，队列自动续上（仍然只放第一张）。
    await tester.runAsync(() async {
      CoverFlowGate.setScrolling(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    await tester.pump();

    expect(find.byType(Image), findsOneWidget, reason: '停稳后仍是一次一张');
    expect(CoverFlowGate.queued, 1, reason: '第二张还在排队');
  });

  testWidgets('没有封面地址的格子不堵队列', (tester) async {
    await seed(tester, a);

    await tester.pumpWidget(
      _host(const [
        // 第一张无地址：它永不出图，票必须当场作废。
        Cover(url: '', title: '空', width: 62, height: 86),
        Cover(url: a, title: '甲', width: 62, height: 86),
      ]),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(Image), findsOneWidget, reason: '后面那张不能被队首卡住');
  });
}