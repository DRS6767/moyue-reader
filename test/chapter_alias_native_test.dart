/// 整本逐章映射原生绑定的回落/采用路径回归。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_alias.dart';
import 'package:moyue_reader/assistant/search/chapter_alias_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

TocEntry _e(String title, int i) =>
    TocEntry(title: title, url: 'https://a.com/$i', index: i);

void main() {
  setUp(() => debugChapterMapOverride = null);
  tearDown(() => debugChapterMapOverride = null);

  final mine = [
    _e('第1章 出发', 0),
    _e('第2章 归来', 1),
    _e('番外 某天', 2),
  ];
  final auth = ['第1章 出发', '第2章 归来'];

  test('非 Android 原生返回 null', () {
    expect(
      nativeChapterMap(
        mineTitles: const ['第1章 出发'],
        authority: const ['第1章 出发'],
        window: 4,
        ordinals: const [1],
      ),
      isNull,
    );
  });

  test('override 抛异常 → 回落 Dart 且结果与基线一致', () {
    final baseline = buildChapterMap(mine, auth);
    debugChapterMapOverride = (m, a, w, o) => throw StateError('boom');
    final fallback = buildChapterMap(mine, auth);
    expect(fallback.pairs, baseline.pairs);
    expect(fallback.unmapped, baseline.unmapped);
  });

  test('override 收到预计算 ordinals 与正确参数', () {
    List<int?>? seenOrd;
    int? seenWindow;
    List<String>? seenMine;
    List<String>? seenAuth;
    debugChapterMapOverride = (m, a, w, o) {
      seenMine = m;
      seenAuth = a;
      seenWindow = w;
      seenOrd = o;
      return null; // 回落
    };
    buildChapterMap(mine, auth, window: 7);
    expect(seenMine, ['第1章 出发', '第2章 归来', '番外 某天']);
    expect(seenAuth, auth);
    expect(seenWindow, 7);
    expect(
      seenOrd,
      [for (final e in mine) chapterOrdinal(e.title)],
    );
    expect(seenOrd!.last, isNull, reason: '无章号传 null');
  });

  test('override 返回非空 → 采用其 pairs/unmapped', () {
    debugChapterMapOverride = (m, a, w, o) => (
      pairs: {0: 1, 1: 0},
      unmapped: [2],
    );
    final m = buildChapterMap(mine, auth);
    expect(m.pairs, {0: 1, 1: 0});
    expect(m.unmapped, [2]);
    expect(m.aligned, 2);
  });
}