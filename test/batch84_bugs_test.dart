import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/reading_stats.dart';

void main() {
  late Directory dir;

  setUp(() async {
    await ReadingStats.instance.resetForTest();
    dir = await Directory.systemTemp.createTemp('rs_b84');
  });

  tearDown(() async {
    await ReadingStats.instance.resetForTest();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('addSeconds at: 可把时长记到指定日期，不污染今天', () async {
    final stats = ReadingStats.instance;
    await stats.init(dir);
    stats.addSeconds(90, book: '旧书', chapters: 1, at: DateTime(2025, 3, 1, 12));
    expect(stats.secondsOn(DateTime(2025, 3, 1)), 90);
    expect(stats.todaySeconds, 0);
    expect(stats.totalSeconds, 90);
    expect(stats.bookSeconds('旧书'), 90);
  });

  test('addSpan 跨零点按自然日拆开记账', () async {
    final stats = ReadingStats.instance;
    await stats.init(dir);
    stats.addSpan(
      DateTime(2026, 12, 17, 23, 59, 50),
      DateTime(2026, 12, 18, 0, 0, 20),
      book: '跨夜书',
      chapters: 1,
    );
    expect(stats.secondsOn(DateTime(2026, 12, 17)), 10);
    expect(stats.secondsOn(DateTime(2026, 12, 18)), 20);
    expect(stats.totalSeconds, 30);
    expect(stats.bookSeconds('跨夜书'), 30);
    expect(stats.bookChapters('跨夜书'), 1);
    expect(stats.lastReadOf('跨夜书'), DateTime(2026, 12, 18, 0, 0, 20).millisecondsSinceEpoch);
  });

  test('addSpan 同一天、零长度和跨多月都正确', () async {
    final stats = ReadingStats.instance;
    await stats.init(dir);
    stats.addSpan(DateTime(2026, 12, 18, 10), DateTime(2026, 12, 18, 10, 0, 7));
    expect(stats.secondsOn(DateTime(2026, 12, 18)), 7);
    stats.addSpan(DateTime(2026, 12, 18, 10), DateTime(2026, 12, 18, 10));
    expect(stats.totalSeconds, 7);
    // 月末 23:59:30 → 次日 00:00:15，跨月
    stats.addSpan(DateTime(2026, 1, 31, 23, 59, 30), DateTime(2026, 2, 1, 0, 0, 15));
    expect(stats.secondsOn(DateTime(2026, 1, 31)), 30);
    expect(stats.secondsOn(DateTime(2026, 2, 1)), 15);
    expect(stats.totalSeconds, 52);
  });

  test('运行期新增日期超过 keepDays 也会裁剪最老日期', () async {
    final stats = ReadingStats.instance;
    final days = <String, int>{};
    final base = DateTime(2024, 1, 1);
    for (var i = 0; i < ReadingStats.keepDays; i++) {
      days[ReadingStats.dayKey(base.add(Duration(days: i)))] = 60;
    }
    await File('${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}')
        .writeAsString(jsonEncode({'total': ReadingStats.keepDays * 60, 'days': days}));
    await stats.init(dir);
    expect(stats.activeDays, ReadingStats.keepDays);
    final next = base.add(Duration(days: ReadingStats.keepDays));
    stats.addSeconds(60, at: next);
    await stats.flush();
    final decoded = jsonDecode(
      await File('${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}')
          .readAsString(),
    ) as Map<String, dynamic>;
    final stored = decoded['days'] as Map;
    expect(stored.length, ReadingStats.keepDays);
    expect(stored.containsKey(ReadingStats.dayKey(base)), isFalse);
    expect(stored.containsKey(ReadingStats.dayKey(next)), isTrue);
    expect(stats.activeDays, ReadingStats.keepDays);
  });
}