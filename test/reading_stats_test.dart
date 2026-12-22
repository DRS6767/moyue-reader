import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/reading_stats.dart';

void main() {
  test('reading stats: accumulate, streak, persist', () async {
    final dir = await Directory.systemTemp.createTemp('rs_test');
    final stats = ReadingStats.instance;
    await stats.init(dir);

    expect(stats.todaySeconds, 0);
    expect(stats.streakDays, 0);

    stats.addSeconds(90, book: '测试书', chapters: 1);
    expect(stats.todaySeconds, 90);
    expect(stats.totalSeconds, 90);
    expect(stats.streakDays, 1);
    expect(stats.bookSeconds('测试书'), 90);
    expect(stats.bookChapters('测试书'), 1);
    expect(stats.lastDays(7).last, 90);
    expect(stats.lastDays(7).length, 7);

    stats.addSeconds(120, book: '测试书', chapters: 2);
    expect(stats.todaySeconds, 210);
    expect(stats.totalSeconds, 210);
    expect(stats.bookChapters('测试书'), 3);
    expect(stats.topBooks().first.key, '测试书');

    // 0 秒只加章数（退出结算用）
    stats.addSeconds(0, book: '测试书', chapters: 1);
    expect(stats.bookChapters('测试书'), 4);
    expect(stats.todaySeconds, 210);

    await stats.flush();
    final f = File('${dir.path}${Platform.pathSeparator}${ReadingStats.fileName}');
    expect(await f.exists(), isTrue);
    final decoded = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    expect(decoded['total'], 210);
    expect((decoded['days'] as Map).length, 1);
    expect((decoded['bookLast'] as Map)['测试书'], greaterThan(0));
    expect(stats.recentBooks().first.key, '测试书');
    expect(stats.lastReadOf('测试书'), greaterThan(0));
    expect(stats.lastReadOf('没读过的书'), 0);

    expect(ReadingStats.human(45), '45 秒');
    expect(ReadingStats.human(90), '1 分钟');
    expect(ReadingStats.human(3600), '1 小时');
    expect(ReadingStats.human(3720), '1 小时 2 分');
    expect(ReadingStats.short(30), '<1m');
    expect(ReadingStats.short(600), '10m');
    expect(ReadingStats.short(7500), '2h5m');
    await dir.delete(recursive: true);
  });

  test('dayKey pads month and day', () {
    expect(ReadingStats.dayKey(DateTime(2026, 12, 5)), '2026-12-05');
    expect(ReadingStats.dayKey(DateTime(2026, 1, 31)), '2026-01-31');
  });

  test('goal: clamp, ratio, met and left seconds', () async {
    final stats = ReadingStats.instance;
    // 上一个用例已累计今天 210 秒
    expect(stats.todaySeconds, 210);

    await stats.setGoal(5);
    expect(stats.goalMin, 5);
    expect(stats.goalSeconds, 300);
    expect(stats.goalMet, isFalse);
    expect(stats.goalLeftSeconds, 90);
    expect(stats.todayGoalRatio, closeTo(0.7, 0.001));

    // 超出范围会被夹住
    await stats.setGoal(1);
    expect(stats.goalMin, 5);
    await stats.setGoal(9999);
    expect(stats.goalMin, 480);

    // 补满目标
    await stats.setGoal(5);
    stats.addSeconds(90);
    expect(stats.todaySeconds, 300);
    expect(stats.goalMet, isTrue);
    expect(stats.goalLeftSeconds, 0);
    expect(stats.todayGoalRatio, 1.0);

    await stats.setGoal(30);
    expect(stats.goalMin, 30);
    expect(stats.goalMet, isFalse);
  });
}