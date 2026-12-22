// 流式检索：慢源不能拖住快源。
//
// 用户报的现象：「文献库搜索全部一直在转圈，被其他慢的源影响了」。
// 根因是 `LitRepo.search` 用 `Future.wait` 等**全部**源才返回 —— 古登堡
// 一两秒就回来了，但要等在 Libgen（常常 6~20 秒）或 Sci-Hub 之后，界面
// 整屏空白。
//
// 这里的做法是：给 `channel` 传几个可控的 `Completer`，一个源一个源地
// 放行，逐帧断言「已放行的源的结果已经能看见了」。全部用 `Future.value`
// 会全部在同一次微任务里完成，测不出顺序。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/arxiv_source.dart';
import 'package:moyue_reader/lit/crossref_source.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/lit/scihub_source.dart';

LitHit _hit(String source, String id, String title) => LitHit(
  source: source,
  id: id,
  title: title,
  author: 'A',
  ext: 'epub',
  directUrl: null,
);

void main() {
  test('快源先回就先出结果，不等慢源', () async {
    // 古登堡快、Libgen 慢 —— 正是线上的真实次序。
    final fast = Completer<List<LitHit>>();
    final slow = Completer<List<LitHit>>();

    final snapshots = <({String source, int count})>[];
    final done = LitRepo.channel(
      <String, Future<List<LitHit>>>{
        LibgenSource.id: slow.future,
        GutenbergSource.id: fast.future,
      },
      onPartial: (source, hits, errors) {
        snapshots.add((source: source, count: hits.length));
      },
    );

    // 慢源还没回，什么也不该发生。
    await Future<void>.delayed(Duration.zero);
    expect(snapshots, isEmpty);

    // 快源先落地：立刻就有 3 条，尽管慢源还在飞。
    fast.complete(<LitHit>[
      _hit(GutenbergSource.id, '1', 'One'),
      _hit(GutenbergSource.id, '2', 'Two'),
      _hit(GutenbergSource.id, '3', 'Three'),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.length, 1);
    expect(snapshots.single.source, GutenbergSource.id);
    expect(snapshots.single.count, 3);

    // 慢源后到：结果追加，并且**排在前面**（`allSources` 里 Libgen 第一）。
    slow.complete(<LitHit>[_hit(LibgenSource.id, 'x', 'Libgen Book')]);
    final r = await done;
    expect(snapshots.length, 2);
    expect(r.hits.length, 4);
    expect(r.hits.first.source, LibgenSource.id, reason: '合并顺序固定按 allSources');
    expect(r.errors, isEmpty);
  });

  test('某源报错不掐断其它源', () async {
    final ok = Completer<List<LitHit>>();
    final bad = Completer<List<LitHit>>();

    final done = LitRepo.channel(<String, Future<List<LitHit>>>{
      CrossrefSource.id: ok.future,
      ArxivSource.id: bad.future,
    });

    bad.completeError(StateError('connection reset'));
    ok.complete(<LitHit>[_hit(CrossrefSource.id, '10.1/x', 'Paper')]);

    final r = await done;
    expect(r.hits.length, 1);
    expect(r.errors.length, 1);
    expect(r.errors.single, startsWith('${ArxivSource.name}：'));
    expect(r.errors.single, contains('connection reset'));
  });

  test('顺序固定按 allSources，不按到达先后', () async {
    // 故意让 Sci-Hub 第一个回、Libgen 最后回 —— 合并结果仍须是源顺序。
    final completers = <String, Completer<List<LitHit>>>{
      for (final id in LitRepo.allSources)
        id: Completer<List<LitHit>>(),
    };

    final done = LitRepo.channel(
      <String, Future<List<LitHit>>>{
        for (final e in completers.entries) e.key: e.value.future,
      },
    );

    // 倒序完成。
    for (final id in completers.keys.toList().reversed) {
      completers[id]!.complete(<LitHit>[_hit(id, id, 'title-$id')]);
      await Future<void>.delayed(Duration.zero);
    }

    final r = await done;
    expect(r.hits.map((h) => h.source).toList(), LitRepo.allSources);
  });

  test('正常返回 0 条的源也必须算「已落地」', () async {
    // Sci-Hub 没 DOI 时返回空 list —— 不是错误，但界面必须能把它从
    // 「还在等」里划掉，否则永远显示「还在等 Sci-Hub」。
    final landed = <String>[];
    final done = LitRepo.channel(
      <String, Future<List<LitHit>>>{
        LibgenSource.id: Future<List<LitHit>>.value(const <LitHit>[]),
        SciHubSource.id: Future<List<LitHit>>.value(const <LitHit>[]),
      },
      onPartial: (source, _, _) => landed.add(source),
    );
    await done;
    expect(landed.toSet(), <String>{LibgenSource.id, SciHubSource.id});
  });

  test('慢源超预算就放弃等待，不让整轮拖下去', () async {
    // 实网测到的次序（dickens，境内无代理）：Crossref 987ms、Libgen 5.3s、
    // 古登堡 **77s**（Cloudflare 首连 000，8s×8 重试串起来）。
    // 流式已经救不了「总时长」—— 用户会盯着「还在等 古登堡」77 秒。
    final fast = Completer<List<LitHit>>();
    final never = Completer<List<LitHit>>(); // 永不完成，模拟重试链

    final sw = Stopwatch()..start();
    final done = LitRepo.channel(
      <String, Future<List<LitHit>>>{
        CrossrefSource.id: fast.future,
        GutenbergSource.id: never.future,
      },
      sourceBudget: const Duration(milliseconds: 80),
    );

    fast.complete(<LitHit>[_hit(CrossrefSource.id, '10.1/x', 'Paper')]);

    final r = await done;
    expect(sw.elapsedMilliseconds, lessThan(2000), reason: '不能被永不完成的源拖住');
    expect(r.hits.length, 1);
    expect(r.errors.length, 1);
    expect(r.errors.single, startsWith('${GutenbergSource.name}：'));
    expect(r.errors.single, contains('超过'));
    // 不能让 never 悬着变成未捕获异步错误（测试框架会报）。
    never.complete(const <LitHit>[]);
  });

  test('超时的源不吞掉它自己已经拿到的结果 —— 落在预算内就正常收', () async {
    final ok = Completer<List<LitHit>>();
    final late = Completer<List<LitHit>>();

    final done = LitRepo.channel(
      <String, Future<List<LitHit>>>{
        LibgenSource.id: ok.future,
        ArxivSource.id: late.future,
      },
      sourceBudget: const Duration(milliseconds: 120),
    );

    ok.complete(<LitHit>[_hit(LibgenSource.id, 'a', 'A')]);
    // 在预算内完成 → 应当被收下，不是超时。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    late.complete(<LitHit>[_hit(ArxivSource.id, 'b', 'B')]);

    final r = await done;
    expect(r.errors, isEmpty);
    expect(r.hits.length, 2);
    expect(r.hits.map((h) => h.source), <String>[
      LibgenSource.id,
      ArxivSource.id,
    ]);
  });

  test('nameOf 覆盖全部源，拼错会在界面上露 id', () {
    for (final id in LitRepo.allSources) {
      expect(
        LitRepo.nameOf(id),
        isNot(id),
        reason: '源 $id 没有中文名，界面会把裸 id 显示给用户',
      );
    }
    // 未知 id 原样返回，不抛异常（插件式扩展源的托底）。
    expect(LitRepo.nameOf('unknown-source'), 'unknown-source');
  });
}