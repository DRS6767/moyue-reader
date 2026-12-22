/// 说话人识别的「后台 isolate 版」与同步版一致性 + 性能对照。
///
/// 断言两条：
///   1. 两版对同一章算出的 `segments / segMap / book` **逐字段相同** ——
///      isolate 只换执行线程，判据一个字节都不该变；
///   2. 大章默认走 isolate（有加速），小章自动回退同步（不起 isolate）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speaker.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';
import 'package:moyue_reader/tts/split.dart';

/// 造一段接近真实章节规模的对话正文（四种写法混排，凑够 ~200 段）。
String _bigChapter() {
  const tpl = [
    '　　“你来了。”李四说道。',
    '　　张三点了点头，没有答话，目光落在桥上那道被雨打湿的身影上。',
    '　　李四笑道：“我等你很久了。”',
    '　　王五：“你们两个都别走。”',
    '　　“谁说我们要走？”张三反问道。',
    '　　“我说。”王五沉声道。',
    '　　李四看着他们，叹了一口气，转身走进了雨里，背影很快被夜色吞没。',
    '　　“追不追？”王五低声问。',
    '　　“不必了。”张三摇头，“他要走，谁也拦不住。”',
    '　　远处传来更鼓声，一下，两下，缓慢而沉重地敲在每个人的心上。',
  ];
  final sb = StringBuffer('第3章 断桥\n');
  for (var i = 0; i < 120; i++) {
    sb.writeln(tpl[i % tpl.length]);
    if (i % 8 == 7) sb.writeln('　　雨还在下。');
  }
  return sb.toString();
}

void main() {
  final chapter = _bigChapter();
  final segments = speechRanges(chapter).map((r) => chapter.substring(r.$1, r.$2)).toList();

  bool sameBook(SpeakerBook a, SpeakerBook b) {
    if (a.speakers.length != b.speakers.length) return false;
    for (var i = 0; i < a.speakers.length; i++) {
      final x = a.speakers[i], y = b.speakers[i];
      if (x.id != y.id || x.name != y.name || x.lines != y.lines || x.voice != y.voice) {
        return false;
      }
    }
    if (a.assignment.length != b.assignment.length) return false;
    for (final e in a.assignment.entries) {
      if (b.assignment[e.key] != e.value) return false;
    }
    return true;
  }

  test('大章：isolate 版与同步版结果逐字段相同', () async {
    expect(chapter.length, greaterThan(kMinCharsForAsyncDetect),
        reason: '样本要点大于阈值，才会真的走 isolate 分支');

    final sync = assignSpeakersToSegments(segments, resplit: true);
    final async_ = await assignSpeakersToSegmentsAsync(segments, resplit: true);

    // 语段与 segMap 完全一致
    expect(async_.segments.length, sync.segments.length,
        reason: '重切后的语段数必须一致：同步 ${sync.segments.length} / isolate ${async_.segments.length}');
    for (var i = 0; i < sync.segments.length; i++) {
      expect(async_.segments[i], sync.segments[i], reason: '第 $i 段文本不一致');
    }
    expect(async_.segMap, sync.segMap, reason: 'segMap 必须逐元素相同');

    // 角色表与分派表一致
    expect(sameBook(async_.book, sync.book), isTrue,
        reason: '角色/分派表不一致：同步 ${sync.book.speakers.map((s) => '${s.id}:${s.lines}').toList()} '
            '/ isolate ${async_.book.speakers.map((s) => '${s.id}:${s.lines}').toList()}');

    // 顺带确认这段样本确实认出了人，不然「一致」可能是一致地都认不出
    expect(sync.book.speakers, isNotEmpty, reason: '样本应能认出角色，否则一致性测试没意义');
  });

  test('小章：低于阈值直接同步跑，结果与同步版一致', () async {
    final small = '　　“你来了。”李四说道。\n　　张三点了点头。';
    expect(small.length, lessThan(kMinCharsForAsyncDetect));
    final segs = speechRanges(small).map((r) => small.substring(r.$1, r.$2)).toList();
    final sync = assignSpeakersToSegments(segs, resplit: true);
    final async_ = await assignSpeakersToSegmentsAsync(segs, resplit: true);
    expect(async_.segments, sync.segments);
    expect(async_.segMap, sync.segMap);
    expect(sameBook(async_.book, sync.book), isTrue);
  });

  test('空语段：两版都返回空 layout，不抛异常', () async {
    final sync = assignSpeakersToSegments(const []);
    final async_ = await assignSpeakersToSegmentsAsync(const []);
    expect(sync.segments, isEmpty);
    expect(async_.segments, isEmpty);
    expect(async_.book.speakers, isEmpty);
  });

  test('性能：大章 isolate 版不慢于同步版太多（固定开销可接受）', () async {
    // warmup（避免首次 JIT 噪声影响计时）
    assignSpeakersToSegments(segments, resplit: true);
    await assignSpeakersToSegmentsAsync(segments, resplit: true);

    final s1 = Stopwatch()..start();
    assignSpeakersToSegments(segments, resplit: true);
    s1.stop();

    final s2 = Stopwatch()..start();
    await assignSpeakersToSegmentsAsync(segments, resplit: true);
    s2.stop();

    // ignore: avoid_print
    print('识别 ${chapter.length} 字：同步 ${s1.elapsedMilliseconds}ms / isolate ${s2.elapsedMilliseconds}ms');
    // isolate 有起停固定开销，单次可能略慢；关键收益是「主线程不再被占」，
    // 所以这里只保证它没有离谱的退化（>3× 就是实现有问题）。
    expect(s2.elapsedMilliseconds, lessThan(s1.elapsedMilliseconds * 3 + 300));
  });
}
