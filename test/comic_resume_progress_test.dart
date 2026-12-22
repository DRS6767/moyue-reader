/// 漫画退出续读回归：条漫读到后面退出，必须把最新进度通知回书架。
///
/// 旧实现只在 1.2s 防抖定时器「还在跑」时才在 dispose 补写；定时器一旦
/// 触发过，走的是 notify:false 的静默写入，书架（keepAlive）不会重建，
/// 格子仍握着旧的 ShelfItem（chapterIndex 通常还是 0）。退出后马上再点，
/// 就会把 0 当起始章传进去，表现为「读到哪里都不算，重新点跳回第一话」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/comic_page.dart';

const _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

/// 只用内存返回值喂 cached 章节，避免 widget 测试 FakeAsync 里真实文件 IO
/// 一直不完成导致 ComicPage 卡在加载转圈。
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
  late Directory dir;
  late _TestAppState state;
  late Book book;
  late ShelfItem item;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_comic_resume_');
    state = _TestAppState();
    await state.init(dir);
    await state.prepareComicCache();
    m.app = state;

    final png = base64Decode(_tinyPngBase64);
    book = const Book(
      name: '测试漫画',
      bookUrl: 'manga:qq:1',
      sourceUrl: 'https://ac.qq.com',
      sourceName: '腾讯漫画',
      mediaType: MediaKind.comic,
    );
    item = ShelfItem(
      book: book,
      chapters: const [
        Chapter(name: '第1话', url: 'manga:qq:1:c0'),
      ],
      chapterIndex: 0,
      pageIndex: 0,
      updatedAt: 1,
    );
    state.shelf.add(item);
    await state.writeCachedImages(item, 0, [png, png, png, png]);
    state.cached = await state.readCachedImages(item, 0);
    state.cachedIndex = 0;
    expect(state.cached?.length, 4);
  });

  tearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('条漫读到第 2 张后退出：dispose 通知书架最新进度', (tester) async {
    var notified = 0;
    state.addListener(() => notified++);

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: ComicPage(item: item)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(state.find(book), isNotNull);
    expect(find.byType(ListView), findsWidgets);
    final before = notified;
    // 往上拖一屏多，让视口落到第 2 张以后（非 force 的 _touch 路径）。
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pump();
    // 等 1.2s 防抖定时器触发：这一步会静默写盘（notify:false）。
    await tester.pump(const Duration(milliseconds: 1400));
    expect(state.find(book)!.pageIndex, greaterThan(0));

    // 退出阅读页：dispose 必须再 touch 一次（notify:true），书架才会刷新。
    final afterSilent = notified;
    expect(afterSilent, before, reason: '定时器触发的是静默写入，不应重建书架');
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(
      notified,
      greaterThan(afterSilent),
      reason: '退出时必须通知书架，否则书架格子继续握着旧的 chapterIndex=0',
    );
    expect(state.find(book)!.pageIndex, greaterThan(0));
    // 通知写入走 260ms 合并落盘，把定时器跑完，别留给测试框架报 pending timer。
    await tester.pump(const Duration(milliseconds: 300));
  });
}