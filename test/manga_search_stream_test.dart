/// A1：漫画多源搜索「先回来的先展示」。
///
/// 用可手动放行的假图源复现「第一部漫画早就回来了却要等最慢的源」。
/// 最终返回值对照一份按旧算法照搬的参照（oracle），证明流式化没有改变
/// 去重、标题过滤、相关性排序与错误语义。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/t2s.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_rating.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/manga_source.dart';

const _kw = '航海王';

MangaBrief _brief(String source, String id, String title) => MangaBrief(
  id: id,
  title: title,
  cover: '',
  sourceId: source,
  url: 'https://example.com/$source/$id',
);

class _FakeSource extends MangaSource {
  _FakeSource(this.id, {this.hits = const [], this.error});

  @override
  final String id;
  final List<MangaBrief> hits;
  final MangaException? error;

  final gate = Completer<void>();
  int calls = 0;
  static int active = 0;
  static int peak = 0;

  @override
  String get name => '源$id';

  @override
  String get baseUrl => 'https://example.com';

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    calls++;
    active++;
    if (active > peak) peak = active;
    try {
      await gate.future;
    } finally {
      active--;
    }
    if (error != null) throw error!;
    return hits;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) =>
      throw UnimplementedError();

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter) =>
      throw UnimplementedError();
}

class _AdultSource extends _FakeSource {
  _AdultSource(super.id, {super.hits});

  @override
  MangaAgeRating get ageRating => MangaAgeRating.adult;
}

class _Round {
  _Round(this.repo, this.sources);

  final MangaRepository repo;
  final List<_FakeSource> sources;
  final progress = <(List<MangaBrief>, int, int)>[];
  late final Future<List<MangaBrief>> future;

  void finish(_FakeSource s) => s.gate.complete();

  void run({bool Function()? isLive}) {
    for (final s in sources) {
      repo.sources[s.id] = s;
    }
    future = repo.searchAllLive(
      _kw,
      isLive: isLive,
      onProgress: (list, done, total) => progress.add((list, done, total)),
    );
  }
}

MangaRepository _repo() => MangaRepository()..sources.clear();

/// 按旧版 `searchAll` 的写法照搬的参照：槽位顺序合并 → 去重 → 标题过滤 →
/// 按相关性排序。流式版的最终返回值必须与它逐项一致。
List<MangaBrief> _oracle(List<_FakeSource> sources) {
  final out = <MangaBrief>[];
  for (final s in sources) {
    out.addAll(s.hits);
  }
  const noTitleFilter = {'mangadex', 'mangapill', 'mangakatana', 'jm'};
  final kwLower = T2S.convert(_kw).toLowerCase();
  final seen = <String>{};
  final deduped = <MangaBrief>[];
  for (final b in out) {
    final t = b.title.trim();
    if (t.isEmpty) continue;
    final lower = T2S.convert(t).toLowerCase();
    if (!seen.add('${b.sourceId}:$lower')) continue;
    if (noTitleFilter.contains(b.sourceId) ||
        lower.contains(kwLower) ||
        (kwLower.contains(lower) && lower.length >= 2)) {
      deduped.add(b);
    }
  }
  return MangaRepository.rankBriefsByRelevance(deduped, _kw);
}

List<String> _ids(List<MangaBrief> list) =>
    [for (final b in list) '${b.sourceId}:${b.id}'];

/// 一批带各种边界的样本：同名去重、繁体、推荐位、书名是关键词片段、空标题。
List<MangaBrief> _batch(int n) => [
  _brief('s$n', 'a$n', '航海王'),
  _brief('s$n', 'b$n', '航海王 線上'), // 繁体
  _brief('s$n', 'c$n', '航海王'), // 同名不同 id：同源只留一条
  _brief('s$n', 'd$n', '热血推荐'), // 推荐位：不含关键词，丢
  _brief('s$n', 'e$n', '航海'), // 书名是关键词片段，保留
  _brief('s$n', 'f$n', '   '), // 空标题，丢
];

void main() {
  setUp(() {
    _FakeSource.active = 0;
    _FakeSource.peak = 0;
  });

  testWidgets('快源 50ms 就回调，慢源未完成时结果已经可展示', (tester) async {
    final sources = [
      _FakeSource('s0', hits: [_brief('s0', 'a', '航海王')]),
      _FakeSource('s1'),
      _FakeSource('s2'),
      _FakeSource('s3'),
      _FakeSource('s4'),
      _FakeSource('s5', hits: [_brief('s5', 'z', '航海王')]),
    ];
    final r = _Round(_repo(), sources);
    var settled = false;
    r.run();
    unawaited(r.future.then((_) => settled = true));
    await tester.pump();

    // 源 0 在 50ms 回来，四个源返回空，最后一个一直不动
    r.finish(sources[0]);
    await tester.pump(const Duration(milliseconds: 50));
    for (final i in [1, 2, 3, 4]) {
      r.finish(sources[i]);
    }
    await tester.pump(const Duration(milliseconds: 50));

    expect(settled, isFalse, reason: '最慢的源还没回来，整轮不该结束');
    final last = r.progress.last;
    expect(_ids(last.$1), ['s0:a'], reason: '50ms 时已经有一条可展示结果');
    expect(last.$2, 5, reason: '已结算 5 个源');
    expect(last.$3, 6);

    r.finish(sources[5]);
    await tester.pump();
    expect(settled, isTrue);
    expect(_ids(await r.future), ['s0:a', 's5:z']);
    expect(_ids(r.progress.last.$1), ['s0:a', 's5:z']);
    expect(r.progress.last.$2, 6);
  });

  testWidgets('首个可点结果不用等慢源：50ms 命中，收尾要等两轮 10 秒超时', (tester) async {
    final sources = [
      _FakeSource('s0', hits: [_brief('s0', 'a', '航海王')]),
      for (var i = 1; i < 13; i++) _FakeSource('s$i'),
    ];
    final r = _Round(_repo(), sources);
    var settled = false;
    r.run();
    unawaited(r.future.then((_) => settled = true));
    await tester.pump();

    r.finish(sources[0]);
    await tester.pump(const Duration(milliseconds: 50));
    expect(r.progress, hasLength(1));
    expect(_ids(r.progress.single.$1), ['s0:a']);

    // 6 并发：s1~s5 加上补位的 s6 先超时，s7~s12 要再等一轮
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(settled, isFalse);
    expect(_ids(r.progress.last.$1), ['s0:a'], reason: '超时只是结算，不改变已有结果');
    expect(r.progress.last.$2, 7);

    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(settled, isTrue);
    expect(_ids(await r.future), ['s0:a']);
    expect(r.progress.last.$2, 13);
    expect(r.progress.last.$3, 13);
  });

  for (final n in [0, 1, 6, 13]) {
    testWidgets('$n 个源打乱完成顺序：每一步与最终结果都和旧算法一致', (tester) async {
      final sources = [
        for (var i = 0; i < n; i++) _FakeSource('s$i', hits: _batch(i)),
      ];
      final r = _Round(_repo(), sources);
      r.run();
      await tester.pump();

      // 倒序放行：后编号的源先回来
      for (var i = n - 1; i >= 0; i--) {
        r.finish(sources[i]);
        await tester.pump();
      }
      final list = await r.future;
      expect(_ids(list), _ids(_oracle(sources)));
      if (n == 0) {
        expect(r.progress, isEmpty);
        return;
      }
      expect(r.progress, hasLength(n));
      expect(_ids(r.progress.last.$1), _ids(list));
      expect(r.progress.last.$2, n);
      // 每一步都是「已结算的源按槽位顺序」的旧算法结果，且是最终结果的子集
      final finalIds = _ids(list).toSet();
      for (final p in r.progress) {
        for (final id in _ids(p.$1)) {
          expect(finalIds, contains(id));
        }
        expect(p.$3, n);
      }
      expect([for (final p in r.progress) p.$2], List<int>.generate(n, (i) => i + 1));
    });
  }

  testWidgets('13 个源同帧全部到达：每批各结算一次，已结算数逐个递增', (tester) async {
    final sources = [
      for (var i = 0; i < 13; i++) _FakeSource('s$i', hits: _batch(i)),
    ];
    final r = _Round(_repo(), sources);
    r.run();
    await tester.pump();
    for (final s in sources) {
      s.gate.complete();
    }
    await tester.pump();
    await r.future;
    expect([for (final p in r.progress) p.$2], List<int>.generate(13, (i) => i + 1));
    expect(_ids(r.progress.last.$1), _ids(_oracle(sources)));
  });

  testWidgets('并发不超过 6，空出位子立刻补下一个', (tester) async {
    final sources = [for (var i = 0; i < 13; i++) _FakeSource('s$i')];
    final r = _Round(_repo(), sources);
    r.run();
    await tester.pump();
    expect(_FakeSource.peak, 6);
    expect(sources.take(6).every((s) => s.calls == 1), isTrue);
    expect(sources.skip(6).every((s) => s.calls == 0), isTrue);

    r.finish(sources[2]);
    await tester.pump();
    expect(sources[6].calls, 1);
    expect(_FakeSource.peak, 6);
    for (final s in sources) {
      if (!s.gate.isCompleted) s.gate.complete();
    }
    await tester.pump();
    await r.future;
  });

  testWidgets('换词后不再领新任务，已发出的迟到结果丢弃', (tester) async {
    final sources = [
      for (var i = 0; i < 13; i++) _FakeSource('s$i', hits: _batch(i)),
    ];
    final r = _Round(_repo(), sources);
    var live = true;
    r.run(isLive: () => live);
    await tester.pump();

    live = false;
    // 在途的 6 个源这时候才回来：结果不该再回调，也不记入最终值
    for (final s in sources.take(6)) {
      s.gate.complete();
    }
    await tester.pump();
    expect(r.progress, isEmpty);
    expect(await r.future, isEmpty);
    expect(sources.skip(6).every((s) => s.calls == 0), isTrue);

    // 收尾：放行剩下的源，让在途搜索的 10 秒超时定时器落地
    for (final s in sources) {
      if (!s.gate.isCompleted) s.gate.complete();
    }
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(r.progress, isEmpty, reason: '作废的轮次之后再没有任何回调');
  });

  testWidgets('全空且有错误时沿用原来的来源顺序选错', (tester) async {
    final sources = [
      _FakeSource('s0', error: const MangaException(MangaErrorKind.network, '源0挂了')),
      _FakeSource('s1', error: const MangaException(MangaErrorKind.unknown, '源1挂了')),
      _FakeSource('s2'),
    ];
    final r = _Round(_repo(), sources);
    Object? thrown;
    r.run();
    unawaited(
      r.future.then<Object?>(
        (_) => null,
        onError: (Object e) {
          thrown = e;
          return null;
        },
      ),
    );
    await tester.pump();
    // 源 1 先失败、源 0 后失败：报的仍然是槽位靠前的源 0
    r.finish(sources[1]);
    r.finish(sources[2]);
    await tester.pump();
    r.finish(sources[0]);
    await tester.pump();
    expect(thrown, isA<MangaException>());
    expect((thrown as MangaException).message, '源0挂了');
    expect(r.progress, hasLength(3));
    expect(r.progress.every((p) => p.$1.isEmpty), isTrue);
  });

  testWidgets('有结果时不抛错，失败的源只计入已结算', (tester) async {
    final sources = [
      _FakeSource('s0', error: const MangaException(MangaErrorKind.network, '源0挂了')),
      _FakeSource('s1', hits: [_brief('s1', 'a', '航海王')]),
    ];
    final r = _Round(_repo(), sources);
    r.run();
    await tester.pump();
    r.finish(sources[1]);
    r.finish(sources[0]);
    await tester.pump();
    expect(_ids(await r.future), ['s1:a']);
    expect(r.progress.last.$2, 2);
  });

  testWidgets('searchAll 旧调用方式不变，返回值与旧算法一致', (tester) async {
    final sources = [
      for (var i = 0; i < 6; i++) _FakeSource('s$i', hits: _batch(i)),
    ];
    final repo = _repo();
    for (final s in sources) {
      repo.sources[s.id] = s;
    }
    final future = repo.searchAll(_kw);
    await tester.pump();
    for (final s in sources) {
      s.gate.complete();
    }
    await tester.pump();
    expect(_ids(await future), _ids(_oracle(sources)));
  });

  testWidgets('空关键词不回调也不联网', (tester) async {
    final sources = [_FakeSource('s0', hits: [_brief('s0', 'a', '航海王')])];
    final repo = _repo();
    repo.sources[sources.single.id] = sources.single;
    var called = false;
    final list = await repo.searchAllLive(
      '   ',
      onProgress: (_, _, _) => called = true,
    );
    expect(list, isEmpty);
    expect(called, isFalse);
    expect(sources.single.calls, 0);
  });

  testWidgets('搜到一半关掉成人模式：成人源的迟到结果不再展示', (tester) async {
    final adult = _AdultSource('jm', hits: [_brief('jm', 'x', '航海王')]);
    final normal = _FakeSource('qq', hits: [_brief('qq', 'a', '航海王')]);
    final repo = _repo();
    await repo.setAdultUnlocked(true);
    repo.sources
      ..[adult.id] = adult
      ..[normal.id] = normal;
    final progress = <List<MangaBrief>>[];
    final future = repo.searchAllLive(
      _kw,
      onProgress: (list, _, _) => progress.add(list),
    );
    await tester.pump();
    expect(repo.visibleSources.map((s) => s.id), containsAll(['jm', 'qq']));

    await repo.setAdultUnlocked(false);
    adult.gate.complete();
    normal.gate.complete();
    await tester.pump();
    expect(_ids(await future), ['qq:a']);
    for (final list in progress) {
      expect(_ids(list), isNot(contains('jm:x')));
    }
  });
}
