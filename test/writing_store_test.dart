/// 写作模块 · 存储层（真落盘到临时目录）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/writing/models.dart';
import 'package:moyue_reader/writing/store.dart';

void main() {
  late Directory dir;
  late WritingStore store;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('writing_store_test');
    store = WritingStore(root: dir);
    await store.loadAll();
  });

  tearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('建作品 → 建 3 章 → 读回：章名 / 顺序 / 正文都对', () async {
    final w = await store.createWork(
      title: '长夜行者',
      genre: '都市异能',
      plannedChapterCount: 5,
      synopsis: '找自己。',
      worldContext: '第三人称限知。',
    );
    expect(w.plannedChapterCount, 5);

    final c1 = await store.createChapter(w.id, '第 1 章 落雪');
    final c2 = await store.createChapter(w.id, '第 2 章 归人');
    final c3 = await store.createChapter(w.id, '第 3 章 长夜');
    await store.updateChapter(
      store.chapter(w.id, c1.id)!
        ..body = '第一段。\n\n第二段。'
        ..card = '本章计划：主角出场。',
    );

    expect(Directory('${dir.path}/${w.id}').existsSync(), isTrue);
    expect(File('${dir.path}/${w.id}/work.json').existsSync(), isTrue);
    expect(File('${dir.path}/${w.id}/${c1.id}.json').existsSync(), isTrue);

    // 模拟「杀掉进程后重启」：内存全清，重新 loadAll
    store.resetMemoryForTest();
    await store.loadAll();

    final back = store.findWork('长夜行者');
    expect(back, isNotNull);
    expect(back!.plannedChapterCount, 5);
    expect(back.worldContext, '第三人称限知。');

    final list = store.chapters(back.id);
    expect(list.map((c) => c.title).toList(), ['第 1 章 落雪', '第 2 章 归人', '第 3 章 长夜']);
    expect(list.map((c) => c.order).toList(), [0, 1, 2]);
    expect(list.first.body, '第一段。\n\n第二段。');
    expect(list.first.card, '本章计划：主角出场。');
    expect([c1.id, c2.id, c3.id], containsAll(list.map((c) => c.id)));
  });

  test('插在中间：afterOrder 之后的章序自动后移', () async {
    final w = await store.createWork(title: 'T');
    await store.createChapter(w.id, 'A');
    await store.createChapter(w.id, 'B');
    await store.createChapter(w.id, 'C');
    await store.createChapter(w.id, '插在 A 后面', afterOrder: 0);

    store.resetMemoryForTest();
    await store.loadAll();
    final list = store.chapters(w.id);
    expect(list.map((c) => c.title).toList(), ['A', '插在 A 后面', 'B', 'C']);
    expect(list.map((c) => c.order).toList(), [0, 1, 2, 3]);
  });

  test('updateChapter 带错误 baseRevision → 抛 StaleRevisionException，且不写盘', () async {
    final w = await store.createWork(title: 'T');
    final c = await store.createChapter(w.id, '第 1 章');
    final loaded = store.chapter(w.id, c.id)!;
    expect(loaded.revision, 1);

    // 第一次正常改，版本变 2
    await store.updateChapter(loaded..body = 'v1');
    expect(store.chapter(w.id, c.id)!.revision, 2);

    // 拿着旧版本（1）再写 → 冲突
    final stale = Chapter(
      id: loaded.id,
      workId: w.id,
      title: loaded.title,
      order: loaded.order,
      body: 'AI 覆盖',
      revision: 1,
    );
    await expectLater(
      store.updateChapter(stale, baseRevision: 1),
      throwsA(isA<StaleRevisionException>()),
    );
    // 盘上仍是 v1 —— 冲突那次一个字都没写进去
    expect(store.chapter(w.id, c.id)!.body, 'v1');

    store.resetMemoryForTest();
    await store.loadAll();
    expect(store.chapter(w.id, c.id)!.body, 'v1');

    // 带上正确版本（2）就过了
    final ok = Chapter(
      id: loaded.id,
      workId: w.id,
      title: loaded.title,
      order: loaded.order,
      body: 'v2',
      revision: 2,
    );
    await store.updateChapter(ok, baseRevision: 2);
    expect(store.chapter(w.id, c.id)!.body, 'v2');
  });

  test('删中间一章 → 后面的章序前移；reorderChapters 生效', () async {
    final w = await store.createWork(title: 'T');
    final a = await store.createChapter(w.id, 'A');
    final b = await store.createChapter(w.id, 'B');
    final c = await store.createChapter(w.id, 'C');

    expect(await store.deleteChapter(w.id, b.id), isTrue);
    expect(store.chapters(w.id).map((e) => e.title).toList(), ['A', 'C']);
    expect(store.chapters(w.id).map((e) => e.order).toList(), [0, 1]);
    expect(File('${dir.path}/${w.id}/${b.id}.json').existsSync(), isFalse);

    store.resetMemoryForTest();
    await store.loadAll();
    expect(store.chapters(w.id).map((e) => e.title).toList(), ['A', 'C']);

    // 倒过来
    await store.reorderChapters(w.id, [c.id, a.id]);
    expect(store.chapters(w.id).map((e) => e.title).toList(), ['C', 'A']);
    expect(store.chapters(w.id).map((e) => e.order).toList(), [0, 1]);

    store.resetMemoryForTest();
    await store.loadAll();
    expect(store.chapters(w.id).map((e) => e.title).toList(), ['C', 'A']);
    expect(store.chapters(w.id).map((e) => e.order).toList(), [0, 1]);
  });

  test('reorderChapters 漏掉的章按原次序补在后面', () async {
    final w = await store.createWork(title: 'T');
    final a = await store.createChapter(w.id, 'A');
    await store.createChapter(w.id, 'B');
    await store.createChapter(w.id, 'C');
    await store.reorderChapters(w.id, [store.chapters(w.id)[2].id]);
    // C 提到最前，A/B 顺序不变跟在后面
    expect(store.chapters(w.id).map((e) => e.title).toList(), ['C', 'A', 'B']);
    expect(store.chapter(w.id, a.id)!.order, 1);
  });

  test('人物卡落盘后能读回', () async {
    final w = await store.createWork(title: 'T');
    await store.saveCharacters(w.id, [
      WritingCharacter(
        id: 'p1',
        workId: w.id,
        name: '林昭',
        role: '主角',
        profile: '冷淡',
        aliases: ['昭子'],
      ),
    ]);
    store.resetMemoryForTest();
    await store.loadAll();
    final ps = store.characters(w.id);
    expect(ps.length, 1);
    expect(ps.first.name, '林昭');
    expect(ps.first.aliases, ['昭子']);
  });

  test('没有 .tmp 残留（验证走的是 atomicWriteString）', () async {
    final w = await store.createWork(title: 'T');
    await store.createChapter(w.id, 'A');
    final tmps = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.tmp'))
        .toList();
    expect(tmps, isEmpty);
  });

  test('删作品连目录一起删掉', () async {
    final w = await store.createWork(title: 'T');
    await store.createChapter(w.id, 'A');
    expect(await store.deleteWork(w.id), isTrue);
    expect(store.listWorks(), isEmpty);
    expect(Directory('${dir.path}/${w.id}').existsSync(), isFalse);
  });

  test('findWork / findChapter 的宽容定位', () async {
    final w = await store.createWork(title: '长夜行者');
    await store.createChapter(w.id, '第 1 章 落雪');
    await store.createChapter(w.id, '第 2 章 归人');

    expect(store.findWork('长夜行者')?.id, w.id);
    expect(store.findWork('长夜')?.id, w.id);
    expect(store.findWork(w.id)?.id, w.id);
    expect(store.findWork('不存在'), isNull);

    expect(store.findChapter(w.id, '1')?.title, '第 1 章 落雪');
    expect(store.findChapter(w.id, '2')?.title, '第 2 章 归人');
    expect(store.findChapter(w.id, '归人')?.title, '第 2 章 归人');
    // 章序越界夹到最近的一章，不让模型卡死
    expect(store.findChapter(w.id, '99')?.title, '第 2 章 归人');
  });
}