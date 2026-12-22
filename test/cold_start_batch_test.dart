/// 冷启动文献入库：批量写盘回归。
///
/// `syncLitShelf()` 原来对每本文献走 `addLitEntry → addToShelf → save()`，
/// N 本文献 = N 次完整 state.json 编码 + 原子写 + 全库 toc 遍历。实测
/// 200 本 / 500 库：200 次 save ≈ 3799ms，批量 1 次 save ≈ 28ms（135×）。
/// 这是「每次进应用要重新加载很久」的真凶之一。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_batch_');
  });

  tearDown(() async {
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('批量入库：20 本文献只触发 1 次 save（通知计数）', () async {
    final app = AppState();
    await app.init(dir);

    // save() 每次都 notifyListeners()；批量入库路径里没有别的通知源，
    // 所以通知次数 == save 次数。逐本实现这里会是 20。
    var saveCount = 0;
    app.addListener(() => saveCount++);

    await app.addLitEntriesBatch([
      for (var i = 0; i < 20; i++)
        (path: '/data/lit/$i.pdf', title: '文献$i', author: '', ext: 'pdf'),
    ]);

    expect(app.shelf.length, 20);
    expect(saveCount, 1, reason: '20 本必须只 save 一次，而不是逐本 20 次');

    final reread = AppState();
    await reread.init(dir);
    expect(reread.shelf.length, 20, reason: '批量入库后必须一次性落盘');
  });

  test('批量入库跳过已在架的文献，不重复添加', () async {
    final app = AppState();
    await app.init(dir);

    final entries = [
      for (var i = 0; i < 10; i++)
        (path: '/data/lit/$i.pdf', title: '文献$i', author: '', ext: 'pdf'),
    ];
    await app.addLitEntriesBatch(entries);
    expect(app.shelf.length, 10);

    // 再来一次，全重复
    await app.addLitEntriesBatch(entries);
    expect(app.shelf.length, 10, reason: '重复文献不能顶出第二条');
  });

  test('hasLitEntrySet：O(1) 判定与线性版口径一致', () async {
    final app = AppState();
    await app.init(dir);
    await app.addLitEntriesBatch([
      (path: '/data/lit/a.pdf', title: 'A', author: '', ext: 'pdf'),
      (path: '/data/lit/b.pdf', title: 'B', author: '', ext: 'pdf'),
    ]);

    final known = app.litPathSet();
    expect(known.contains('/data/lit/a.pdf'), isTrue);
    expect(known.contains('/data/lit/b.pdf'), isTrue);
    expect(known.contains('/data/lit/c.pdf'), isFalse);

    // 与公开 API 口径一致
    expect(app.hasLitEntry('/data/lit/a.pdf'), isTrue);
    expect(app.hasLitEntry('/data/lit/c.pdf'), isFalse);
  });
}
