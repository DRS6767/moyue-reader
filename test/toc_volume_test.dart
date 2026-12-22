/// 分卷目录展开的离线单测（不联网）。
///
/// 对应 bug：「某些网站的目录是分卷结构，AI 只抓到第一卷就停了」。
/// 根因有两处，都在判据/上限上，与抓取无关：
///   1. 旧判据 `volumes.length * 2 >= entries.length`：目录页只渲染了第一卷
///      章节时（卷标题 3 个 + 章节 50 条），3*2 < 53 → 不认作分卷目录 → 不展开；
///   2. 旧循环 `volumes.take(24)`：第 25 卷之后静默消失。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/search/toc_reader.dart';
import '../lib/assistant/tools/volume_expand.dart';

TocEntry _e(String title, String url) => TocEntry(title: title, url: url);

List<TocEntry> _chapters(String vol, int from, int count) => [
  for (var i = 0; i < count; i++)
    _e('第 ${from + i} 章', 'https://x.test/$vol/${from + i}.html'),
];

void main() {
  test('3 卷、每卷 5 章 → 展开出 15 章且顺序正确', () {
    final entries = [
      _e('第一卷 龙城', 'https://x.test/v1/'),
      _e('第二卷 雪原', 'https://x.test/v2/'),
      _e('第三卷 归途', 'https://x.test/v3/'),
    ];
    final plan = planVolumeExpansion(entries);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.volumesToExpand.length, 3);
    expect(plan.truncated, isFalse);

    final merged = mergeVolumeExpansion(entries, plan, {
      'https://x.test/v1/': _chapters('v1', 1, 5),
      'https://x.test/v2/': _chapters('v2', 6, 5),
      'https://x.test/v3/': _chapters('v3', 11, 5),
    });
    expect(merged.length, 15);
    expect(
      [for (final e in merged) e.title],
      [for (var i = 1; i <= 15; i++) '第 $i 章'],
    );
    // index 必须重排成连续下标，否则模型看到的是「第 0 章 / 第 40 章」这种矛盾数字。
    expect([for (var i = 0; i < merged.length; i++) merged[i].index], [
      for (var i = 0; i < 15; i++) i,
    ]);
  });

  test('卷顺序倒序（新卷在上）→ 仍按正序输出', () {
    final entries = [
      _e('第三卷 归途', 'https://x.test/v3/'),
      _e('第二卷 雪原', 'https://x.test/v2/'),
      _e('第一卷 龙城', 'https://x.test/v1/'),
    ];
    final plan = planVolumeExpansion(entries);
    expect(
      [for (final v in plan.volumesToExpand) v.title],
      ['第一卷 龙城', '第二卷 雪原', '第三卷 归途'],
    );
    final merged = mergeVolumeExpansion(entries, plan, {
      'https://x.test/v1/': _chapters('v1', 1, 3),
      'https://x.test/v2/': _chapters('v2', 4, 3),
      'https://x.test/v3/': _chapters('v3', 7, 3),
    });
    expect(
      [for (final e in merged) e.title],
      [for (var i = 1; i <= 9; i++) '第 $i 章'],
    );
  });

  test('卷页里混有卷名链接 → 不递归、不当章节', () {
    final entries = [
      _e('第一卷 龙城', 'https://x.test/v1/'),
      _e('第二卷 雪原', 'https://x.test/v2/'),
    ];
    final plan = planVolumeExpansion(entries);
    final merged = mergeVolumeExpansion(entries, plan, {
      'https://x.test/v1/': [
        _e('第一卷 龙城', 'https://x.test/v1/'),
        ..._chapters('v1', 1, 3),
        _e('第二卷 雪原', 'https://x.test/v2/'),
      ],
      'https://x.test/v2/': _chapters('v2', 4, 3),
    });
    expect(merged.length, 6);
    expect(merged.any((e) => isVolumeTitle(e.title)), isFalse);
    expect(merged.map((e) => e.url).toSet().length, merged.length);
  });

  test('30 卷 → 不再被 24 卷截断', () {
    final entries = [
      for (var i = 1; i <= 30; i++) _e('第$i卷 卷名$i', 'https://x.test/v$i/'),
    ];
    final plan = planVolumeExpansion(entries);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.volumesToExpand.length, 30);
    expect(plan.truncated, isFalse);
    final merged = mergeVolumeExpansion(entries, plan, {
      for (var i = 1; i <= 30; i++)
        'https://x.test/v$i/': _chapters('v$i', (i - 1) * 5 + 1, 5),
    });
    expect(merged.length, 150);
    expect(merged.last.title, '第 150 章');
  });

  test('目录页只渲染了第一卷的章节 → 仍认作分卷目录（原 bug 的核心场景）', () {
    final entries = [
      _e('第一卷 龙城', 'https://x.test/v1/'),
      ..._chapters('v1', 1, 50),
      _e('第二卷 雪原', 'https://x.test/v2/'),
      _e('第三卷 归途', 'https://x.test/v3/'),
    ];
    // 旧判据：3 * 2 >= 53 不成立 → 直接不展开，书里只剩 50 章。
    final plan = planVolumeExpansion(entries);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.volumesToExpand.length, 3);

    final merged = mergeVolumeExpansion(entries, plan, {
      'https://x.test/v1/': _chapters('v1', 1, 50),
      'https://x.test/v2/': _chapters('v2', 51, 50),
      'https://x.test/v3/': _chapters('v3', 101, 50),
    });
    expect(merged.length, 150);
    expect(merged[50].title, '第 51 章');
  });

  test('每卷都自带章节的完整混排目录 → 不展开（不做无谓的卷页抓取）', () {
    final entries = [
      _e('第一卷 龙城', 'https://x.test/v1/'),
      ..._chapters('v1', 1, 20),
      _e('第二卷 雪原', 'https://x.test/v2/'),
      ..._chapters('v2', 21, 20),
    ];
    expect(planVolumeExpansion(entries).isVolumeToc, isFalse);
  });

  test('卷数超过上限 → 如实标记 truncated，并保留未展开卷的现成章节', () {
    final entries = [
      for (var i = 1; i <= 250; i++) _e('第$i卷 卷名$i', 'https://x.test/v$i/'),
      _e('第 1 章', 'https://x.test/last/1.html'),
    ];
    final plan = planVolumeExpansion(entries);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.volumesToExpand.length, 200);
    expect(plan.totalVolumes, 250);
    expect(plan.truncated, isTrue);
  });

  test('卷页没抓到 → 返回原目录，不清空（不让一本书变成空目录）', () {
    final entries = [
      _e('第一卷 龙城', 'https://x.test/v1/'),
      ..._chapters('v1', 1, 5),
      _e('第二卷 雪原', 'https://x.test/v2/'),
    ];
    final plan = planVolumeExpansion(entries);
    final merged = mergeVolumeExpansion(entries, plan, const {});
    expect(identical(merged, entries), isTrue);
  });
}
