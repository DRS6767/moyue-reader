/// 目录标题批量分类（Rust `han_toc_classify`）的回落 / 采用 / 回归测试。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_classify_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/volume_expand.dart';

TocEntry _e(String title, int i, {String? url}) =>
    TocEntry(title: title, url: url ?? 'https://a.com/$i', index: i);

void main() {
  setUp(() => debugTocClassifyOverride = null);
  tearDown(() => debugTocClassifyOverride = null);

  const sample = [
    '第一卷 龙城',
    '第1章 出发',
    '第2章 归来',
    '番外 某天',
    '卷 12 123-标题',
    'Volume 3 Side',
    '第三卷 第一百九十三章 敌友之分',
  ];

  test('非 Android 原生返回 null', () {
    expect(nativeClassifyTocTitles(const ['第1章 出发']), isNull);
  });

  test('非 Android 回落结果与 Dart 原实现逐条一致', () {
    final cls = classifyTocTitles(sample);
    expect(cls.length, sample.length);
    for (var i = 0; i < sample.length; i++) {
      expect(cls[i].ordinal, chapterOrdinal(sample[i]), reason: sample[i]);
      expect(cls[i].isVolume, isVolumeTitle(sample[i]), reason: sample[i]);
    }
    expect(tocOrdinals(sample), [for (final t in sample) chapterOrdinal(t)]);
  });

  test('空列表不打原生，直接返回空', () {
    var called = false;
    debugTocClassifyOverride = (_) {
      called = true;
      return const [];
    };
    expect(classifyTocTitles(const []), isEmpty);
    expect(tocOrdinals(const []), isEmpty);
    expect(called, isFalse);
  });

  test('override 抛异常 → 回落 Dart 且结果与基线一致', () {
    final baseline = classifyTocTitles(sample);
    debugTocClassifyOverride = (_) => throw StateError('boom');
    expect(classifyTocTitles(sample), baseline);
    debugTocClassifyOverride = (t) => [
      for (final _ in t) (ordinal: 999, isVolume: true),
    ].sublist(1); // 数量对不上 → 回落
    expect(classifyTocTitles(sample), baseline);
  });

  test('override 采用路径：结果原样透传给调用方', () {
    List<String>? seen;
    debugTocClassifyOverride = (t) {
      seen = t;
      return [
        for (var i = 0; i < t.length; i++)
          (ordinal: i == 0 ? 7 : null, isVolume: i != 1),
      ];
    };
    final cls = classifyTocTitles(const ['甲', '乙']);
    expect(seen, ['甲', '乙']);
    expect(cls[0], (ordinal: 7, isVolume: true));
    expect(cls[1], (ordinal: null, isVolume: false));
    expect(tocOrdinals(const ['甲', '乙']), [7, null]);
  });

  test('chapter_alias 走批量章号：override 收到整本标题', () {
    // 直接验证 tocOrdinals 供下游使用（chapter_alias 内部调用点由全量测试兜底）。
    debugTocClassifyOverride = (t) => [
      for (final _ in t) (ordinal: 42, isVolume: false),
    ];
    expect(tocOrdinals(const ['任意一', '任意二']), [42, 42]);
  });

  test('planVolumeExpansion 整页只调一次批量分类', () {
    var calls = 0;
    final titles = [
      '第一卷 卷名',
      for (var i = 1; i <= 10; i++) '第$i章 标题$i',
      '第二卷 卷名',
      '第三卷 卷名',
    ];
    final entries = [
      for (var i = 0; i < titles.length; i++)
        i == 0
            ? _e(titles[i], i, url: 'https://a.com/v1/')
            : i <= 10
                ? _e(titles[i], i, url: 'https://a.com/v1/$i.html')
                : _e(titles[i], i, url: 'https://a.com/v${i - 9}/'),
    ];
    debugTocClassifyOverride = (t) {
      calls++;
      return [
        for (final s in t)
          (ordinal: chapterOrdinal(s), isVolume: isVolumeTitle(s)),
      ];
    };
    final plan = planVolumeExpansion(entries);
    expect(calls, 1);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.totalVolumes, 3);
  });

  test('回归：同名卷重复印满整页（只有卷名）也应认成分卷目录', () {
    // 旧判据 `entries.length == volumes.length`：同名卷去重后 1 != 4，
    // 且 volume 占比 1*2 < 4，被判成「不是分卷目录」，整本一页都扒不到。
    final entries = [
      _e('第一卷 龙城', 0, url: 'https://a.com/v1a'),
      _e('第一卷 龙城', 1, url: 'https://a.com/v1b'),
      _e('第一卷 龙城', 2, url: 'https://a.com/v1c'),
      _e('第一卷 龙城', 3, url: 'https://a.com/v1d'),
    ];
    final plan = planVolumeExpansion(entries);
    expect(plan.isVolumeToc, isTrue);
    expect(plan.volumesToExpand.map((e) => e.url), ['https://a.com/v1a']);
  });

  test('卷页里混入卷名链接在合并时被过滤', () {
    final vol = _e('第一卷 龙城', 0, url: 'https://a.com/v1');
    final plan = planVolumeExpansion([vol]);
    expect(plan.isVolumeToc, isTrue);
    final merged = mergeVolumeExpansion(
      [vol],
      plan,
      {
        vol.url: [
          _e('第一卷 龙城', 0, url: 'https://a.com/loop'),
          _e('第1章 出发', 1, url: 'https://a.com/1'),
          _e('第2章 归来', 2, url: 'https://a.com/2'),
        ],
      },
    );
    expect(merged.map((e) => e.title), ['第1章 出发', '第2章 归来']);
    expect(merged.map((e) => e.index), [0, 1]);
  });
}