/// C5 遗留 · 「占位 → 真图到位」迟到宽高比的高度差补偿。
///
/// 本地条漫先按未知比例（均值）占位排版，随后某几张图陆续测到真实宽高比。
/// 若这些图在视口锚点上方，自身变高 / 变矮会把锚点顶下去 / 提上来；补偿
/// 量 Δ 只算锚点之前各页 before/after 的高度差（锚点自身、锚点之后都不计）。
///
/// 本文件分两层：
///   1. 纯算术（[strip_layout.dart] 的 [lateAspectDelta]）：锚点之上 / 之下 /
///      锚点本身、多页同变、null/0 → 真实、Δ=0、跨话分隔不计入；
///   2. widget 冒烟：复用既有 resume 用例已验证过的本地缓存夹具，确认补偿
///      接线后的条漫能正常启动、不挂起。迟到比例到位后的锚点偏差属于 widget
///      层行为，在 flutter_test FakeAsync 下难以稳定复现（见 C5-late 报告
///      「未验证项 / 风险」），此处只保留最小启动冒烟。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/comic_page.dart';
import 'package:moyue_reader/ui/manga/strip_layout.dart';

const _w = 100.0;

/// 宽高比 1.0 占位时每张高 100；aspect 0.5 → 200；2.0 → 50。
double _h(double? a) => stripLeafHeight(
      screenWidth: _w,
      averageAspect: 1.0,
      aspect: a,
    );

const _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _TestAppState extends AppState {
  List<File>? cached;
  int cachedIndex = -1;

  @override
  Future<List<File>?> readCachedImages(ShelfItem item, int index) async =>
      index == cachedIndex && cached != null
          ? cached
          : super.readCachedImages(item, index);
}

void main() {
  group('lateAspectDelta 纯算术', () {
    final stream = [
      const StripLeaf(0, 0),
      const StripLeaf(0, 1),
      const StripLeaf(0, 2),
      const StripLeaf(0, 3),
      const StripLeaf(0, 4),
    ];

    test('变化页在锚点之上：Δ = 该页 after - before 高度差', () {
      final delta = lateAspectDelta(
        stream: stream,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [null, null, null, null, null],
        aspectsAfter: const [0.5, null, null, null, null],
        anchorIndex: 2,
      );
      expect(delta, closeTo(_h(0.5) - _h(null), 1e-9));
    });

    test('变化页在锚点之下：不计入，Δ = 0', () {
      final delta = lateAspectDelta(
        stream: stream,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [null, null, null, null, null],
        aspectsAfter: const [null, null, null, 0.5, null],
        anchorIndex: 2,
      );
      expect(delta, 0);
    });

    test('锚点本身比例变化：不移动顶边，Δ = 0', () {
      final delta = lateAspectDelta(
        stream: stream,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [null, null, null, null, null],
        aspectsAfter: const [null, null, 0.5, null, null],
        anchorIndex: 2,
      );
      expect(delta, 0);
    });

    test('多页同时变化：逐页差值累加', () {
      // leaf 0: 0.5 → 200（+100）；leaf 1: 2.0 → 50（-50）；锚点 3。
      final delta = lateAspectDelta(
        stream: stream,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [null, null, null, null, null],
        aspectsAfter: const [0.5, 2.0, null, null, null],
        anchorIndex: 3,
      );
      expect(delta, closeTo((_h(0.5) - _h(null)) + (_h(2.0) - _h(null)), 1e-9));
    });

    test('比例从 null / 0（未知占位）变真实：按均值占位算 before', () {
      // before 记 0（_aspectOfLeaf 未知返回 0），after 0.5；锚点 1。
      final delta = lateAspectDelta(
        stream: stream,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [0.0, null, null, null, null],
        aspectsAfter: const [0.5, null, null, null, null],
        anchorIndex: 1,
      );
      expect(delta, closeTo(_h(0.5) - _h(null), 1e-9));
    });

    test('after 仍为非法比例（0 / 负）：回落均值，Δ = 0', () {
      for (final bad in [0.0, -1.0, double.nan]) {
        final delta = lateAspectDelta(
          stream: stream,
          screenWidth: _w,
          averageAspect: 1.0,
          aspectsBefore: const [null, null, null, null, null],
          aspectsAfter: [bad, null, null, null, null],
          anchorIndex: 2,
        );
        expect(delta, 0, reason: 'aspect=$bad 时不应产生补偿量');
      }
    });

    test('前后比例相同 / 无变化：Δ = 0', () {
      expect(
        lateAspectDelta(
          stream: stream,
          screenWidth: _w,
          averageAspect: 1.0,
          aspectsBefore: const [null, null, null, null, null],
          aspectsAfter: const [null, null, null, null, null],
          anchorIndex: 2,
        ),
        0,
      );
      expect(
        lateAspectDelta(
          stream: stream,
          screenWidth: _w,
          averageAspect: 1.0,
          aspectsBefore: const [0.8, null, null, null, null],
          aspectsAfter: const [0.8, null, null, null, null],
          anchorIndex: 2,
        ),
        0,
      );
    });

    test('跨话分隔条恒定，before/after 抵消，不计入 Δ', () {
      const twoCh = [StripLeaf(0, 0), StripLeaf(1, 0)];
      final delta = lateAspectDelta(
        stream: twoCh,
        screenWidth: _w,
        averageAspect: 1.0,
        aspectsBefore: const [null, null],
        aspectsAfter: const [0.5, null],
        anchorIndex: 1,
      );
      // 只有 leaf 0 的高度差 100；62px 分隔不参与差值。
      expect(delta, closeTo(_h(0.5) - _h(null), 1e-9));
    });

    test('锚点越界 / 屏宽非法：返回 0（不校正）', () {
      expect(
        lateAspectDelta(
          stream: stream,
          screenWidth: _w,
          averageAspect: 1.0,
          aspectsBefore: const [null, null, null, null, null],
          aspectsAfter: const [0.5, null, null, null, null],
          anchorIndex: 99,
        ),
        0,
      );
      expect(
        lateAspectDelta(
          stream: stream,
          screenWidth: 0,
          averageAspect: 1.0,
          aspectsBefore: const [null, null, null, null, null],
          aspectsAfter: const [0.5, null, null, null, null],
          anchorIndex: 2,
        ),
        0,
      );
    });
  });

  group('widget 冒烟（本地缓存条漫启动）', () {
    late Directory dir;
    late _TestAppState state;
    late ShelfItem item;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('moyue_late_');
      state = _TestAppState();
      await state.init(dir);
      await state.prepareComicCache();
      m.app = state;

      final png = base64Decode(_tinyPngBase64);
      final book = const Book(
        name: '测试漫画',
        bookUrl: 'manga:qq:1',
        sourceUrl: 'https://ac.qq.com',
        sourceName: '腾讯漫画',
        mediaType: MediaKind.comic,
      );
      item = ShelfItem(
        book: book,
        chapters: const [Chapter(name: '第1话', url: 'manga:qq:1:c0')],
        chapterIndex: 0,
        pageIndex: 0,
        updatedAt: 1,
      );
      state.shelf.add(item);
      await state.writeCachedImages(item, 0, [png, png, png, png]);
      state.cached = await state.readCachedImages(item, 0);
      state.cachedIndex = 0;
    });

    tearDown(() async {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets('补偿接线后的条漫能正常启动、不挂起', (tester) async {
      await tester.pumpWidget(MaterialApp(home: ComicPage(item: item)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ListView), findsWidgets);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump(const Duration(milliseconds: 300));
    });
  });
}
