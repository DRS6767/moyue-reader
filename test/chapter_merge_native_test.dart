/// 智能合章 Rust 原生化（`han_chapter_merge`）+ 人人书库切段接入 Rust 的测试。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_merge.dart';
import 'package:moyue_reader/assistant/search/chapter_merge_native.dart';
import 'package:moyue_reader/data/renren_api.dart';
import 'package:moyue_reader/data/split_content_native.dart';

List<String?> _bodies(List<int> lens) =>
    [for (final l in lens) l < 0 ? null : '字' * l];

void main() {
  tearDown(() => debugChapterMergeOverride = null);

  test('非 Android 原生返回 null', () {
    expect(nativeChapterMergeStarts(const ['第1章', '第2章'], const [100, 100]), isNull);
  });

  test('原生不可用时回落 Dart，结果与旧算法一致', () {
    final names = ['第1章 起点', '第2章 抵达', '第2章 抵达（2/2）', '第3章 喝茶'];
    final bodies = _bodies([1000, 500, 80, 600]);
    final r = ChapterMerger.run(names, bodies);
    expect(r.names, ['第1章 起点', '第2章 抵达', '第3章 喝茶']);
    expect(r.merged, 1);
    expect(r.bodies[1], '${'字' * 500}\n\n${'字' * 80}');
  });

  test('override 被采用：传参正确且按分组起点合并', () {
    List<String>? gotNames;
    List<int>? gotLens;
    debugChapterMergeOverride = (n, l) {
      gotNames = n;
      gotLens = l;
      return const [0, 2];
    };
    final names = ['甲', '乙', '丙', '丁'];
    final bodies = <String?>['a', null, 'c', 'd'];
    final r = ChapterMerger.run(names, bodies);
    expect(gotNames, names);
    expect(gotLens, [1, -1, 1, 1]); // null 传 -1，其余传 UTF-16 长度
    expect(r.names, ['甲', '丙']);
    expect(r.bodies, ['a\n\n', 'c\n\nd']);
    expect(r.merged, 2);
  });

  test('override 返回非法起点/数量/乱序/抛异常 → 一律回落', () {
    final names = ['第1章', '第2章', '第2章（2/2）'];
    final bodies = _bodies([500, 500, 80]);
    final baseline = ChapterMerger.run(names, bodies);
    final bads = <List<int>?>[
      const [],
      const [1, 2],
      const [0, 99],
      const [0, 1, 1],
      const [0, 2, 1],
      const [0, 1, 2, 3],
      null,
    ];
    for (final bad in bads) {
      debugChapterMergeOverride = (_, _) => bad;
      final r = ChapterMerger.run(names, bodies);
      expect(r.merged, baseline.merged, reason: '$bad');
      expect(r.names, baseline.names, reason: '$bad');
    }
    debugChapterMergeOverride = (_, _) => throw StateError('boom');
    expect(ChapterMerger.run(names, bodies).names, baseline.names);
  });

  test('人人书库切段已接入原生路由：回落实现与旧输出逐字一致', () {
    const raw =
        '第一段。\r\r\n\u3000\u3000第二段\u00a0尾巴 16kbook小说网更新\r\n\r\n'
        '看 https://Example.COM/a?b=1 和 WWW.test.cn/x 完\n\u3000';
    final got = RenrenApi.splitContent(raw);
    final base = splitContentDart(raw);
    expect(got, base);
    expect(got, ['第一段。', '第二段 尾巴', '看  和  完']);
  });

  test('空/纯空白输入直接返回空列表', () {
    expect(RenrenApi.splitContent('  \u3000\u00a0\r\n '), isEmpty);
    expect(RenrenApi.splitContent(''), isEmpty);
  });
}