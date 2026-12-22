/// 流式检索的实网探针：证明「慢源不拖住快源」在真实站点上成立。
///
/// 不进默认套件（要连外网、且依赖本机私有目录）。
/// 用法：
///   cd /d/NovelApp
///   unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
///   export NO_PROXY=127.0.0.1,localhost
///   flutter test tool/lit_stream_probe_test.dart
///
/// 判定标准写在断言里，不靠肉眼看日志：
/// ① 第一个源落地的时刻必须明显早于全部收完（快源不被慢源拖住）；
/// ② 合并后的源顺序必须等于 allSources，不是到达顺序。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

void main() {
  test('六源并发：快源先落地，合并顺序固定', () async {
    final repo = LitRepo.instance;
    final sw = Stopwatch()..start();
    String ago() => '${sw.elapsedMilliseconds}ms'.padLeft(7);

    final landings = <(int ms, String name, int mine, int total)>[];
    var firstAt = -1;

    final r = await repo.search(
      'dickens',
      onPartial: (source, hits, errors) {
        final mine = hits.where((h) => h.source == source).length;
        final name = LitRepo.nameOf(source);
        final failed = errors.any((e) => e.startsWith('$name：'));
        final ms = sw.elapsedMilliseconds;
        if (firstAt < 0) firstAt = ms;
        landings.add((ms, name, mine, hits.length));
        stdout.writeln(
          '${ago()}  ${failed ? '✗' : '✓'} $name  '
          '${failed ? errors.firstWhere((e) => e.startsWith('$name：')) : '$mine 条（累计 ${hits.length}）'}',
        );
      },
    );
    final allAt = sw.elapsedMilliseconds;

    stdout
      ..writeln('\n[stream] 第一家落地 $firstAt ms，全部收完 $allAt ms')
      ..writeln('[stream] 合计 ${r.hits.length} 条，${r.errors.length} 家失败');
    for (final e in r.errors) {
      stdout.writeln('  - $e');
    }

    final order = <String>[];
    for (final h in r.hits) {
      if (order.isEmpty || order.last != h.source) order.add(h.source);
    }
    final want = <String>[ // 注意：不能叫 expect，会遮住匹配器
      for (final s in LitRepo.allSources)
        if (order.contains(s)) s,
    ];
    stdout.writeln('[stream] 合并后的源顺序：${order.join(' → ')}');

    // ① 快源必须真的先到。
    expect(landings.length, greaterThanOrEqualTo(2), reason: '至少要有两家回话');
    expect(firstAt, greaterThanOrEqualTo(0));
    expect(
      firstAt,
      lessThan(allAt),
      reason: '第一家落地时刻必须早于全部收完 —— 否则还是"等齐才返回"',
    );

    // ② 顺序固定按 allSources。
    expect(order, want, reason: '合并顺序必须按源顺序，不能按到达顺序');

    // ③ 至少真拿到东西（证明这轮不是全网失败导致"秒回"）。
    expect(r.hits, isNotEmpty, reason: '实网探针应当真拿到结果');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
