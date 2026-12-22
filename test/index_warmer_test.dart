/// 夜间索引预热：窗口判定 + 「值不值得补」的判据。
///
/// 这两条判错了都不会报错，只会悄悄把一整夜的电和流量浪费掉——
/// 比如天亮了还在扫、或者把一个从没扫过的词当成「补了一半」从头扫全源。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/index_warmer.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';

void main() {
  group('预热窗口', () {
    test('23:00 开始，跨零点，07:00 之前结束', () {
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 3, 22, 59)), isFalse);
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 3, 23, 0)), isTrue);
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 4, 0, 30)), isTrue);
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 4, 3, 0)), isTrue);
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 4, 6, 59)), isTrue);
      expect(IndexWarmer.inWindowAt(DateTime(2026, 12, 4, 7, 0)), isFalse);
    });

    test('白天一律不跑', () {
      for (final h in [8, 12, 15, 19, 21]) {
        expect(
          IndexWarmer.inWindowAt(DateTime(2026, 12, 3, h, 30)),
          isFalse,
          reason: '$h 点不该预热',
        );
      }
    });

    test('参数本身是「深夜到清晨」，不是一句文案', () {
      expect(IndexWarmer.startHour, 23);
      expect(IndexWarmer.endHour, 7);
      expect(IndexWarmer.idleBefore.inSeconds, greaterThanOrEqualTo(60));
    });
  });

  group('插着电就放宽时间窗', () {
    test('没插电：白天不行，深夜才行', () {
      const off = false;
      expect(
        IndexWarmer.allowedAt(DateTime(2026, 12, 3, 14, 0), charging: off),
        isFalse,
      );
      expect(
        IndexWarmer.allowedAt(DateTime(2026, 12, 4, 2, 0), charging: off),
        isTrue,
      );
    });

    test('插着电：任何时刻都行（不啃电池）', () {
      const on = true;
      for (final h in [0, 7, 9, 14, 19, 22, 23]) {
        expect(
          IndexWarmer.allowedAt(DateTime(2026, 12, 3, h, 30), charging: on),
          isTrue,
          reason: '\$h 点插电也该能补',
        );
      }
    });

    test('下一个窗口：今天 23:00 没过就是今天，过了就是明天', () {
      expect(
        IndexWarmer.nextWindowStart(DateTime(2026, 12, 3, 9, 0)),
        DateTime(2026, 12, 3, 23),
      );
      expect(
        IndexWarmer.nextWindowStart(DateTime(2026, 12, 3, 22, 59)),
        DateTime(2026, 12, 3, 23),
      );
      // 23:30 已经在窗口里了，但万一定时器按这个算，也得落到明天而不是今晚 23:00
      expect(
        IndexWarmer.nextWindowStart(DateTime(2026, 12, 3, 23, 30)),
        DateTime(2026, 12, 4, 23),
      );
      // 凌晨 3 点（在窗口内）：下一个窗口是今晚 23:00
      expect(
        IndexWarmer.nextWindowStart(DateTime(2026, 12, 4, 3, 0)),
        DateTime(2026, 12, 4, 23),
      );
    });

    test('窗口外等的是 5 分钟内的一眼，不是 13 小时', () {
      expect(IndexWarmer.wakePoll, const Duration(minutes: 5));
      expect(IndexWarmer.batteryTtl, const Duration(minutes: 5));
    });
  });

  group('值不值得补扫', () {
    const total = 2400;
    int now() => DateTime(2026, 12, 3, 2).millisecondsSinceEpoch;

    test('扫了一半、昨天搜的：补', () {
      expect(
        WebNovelService.worthWarming(
          scanned: 600,
          total: total,
          atMs: now() - const Duration(hours: 20).inMilliseconds,
          nowMs: now(),
        ),
        isTrue,
      );
    });

    test('一个源都没扫过：不补（等于从头扫全源）', () {
      expect(
        WebNovelService.worthWarming(
          scanned: 0,
          total: total,
          atMs: now(),
          nowMs: now(),
        ),
        isFalse,
      );
    });

    test('已经扫满：不补', () {
      expect(
        WebNovelService.worthWarming(
          scanned: total,
          total: total,
          atMs: now(),
          nowMs: now(),
        ),
        isFalse,
      );
      // 源变少了（用户删了几个书源）也算扫满，别反复扫。
      expect(
        WebNovelService.worthWarming(
          scanned: total + 50,
          total: total,
          atMs: now(),
          nowMs: now(),
        ),
        isFalse,
      );
    });

    test('一个月前搜的：用户大概不会再搜，不补', () {
      expect(
        WebNovelService.worthWarming(
          scanned: 600,
          total: total,
          atMs: now() - const Duration(days: 31).inMilliseconds,
          nowMs: now(),
        ),
        isFalse,
      );
    });

    test('刚好两周内：补；刚过两周：不补', () {
      const day = Duration.millisecondsPerDay;
      expect(
        WebNovelService.worthWarming(
          scanned: 600,
          total: total,
          atMs: now() - 14 * day,
          nowMs: now(),
        ),
        isTrue,
      );
      expect(
        WebNovelService.worthWarming(
          scanned: 600,
          total: total,
          atMs: now() - 15 * day,
          nowMs: now(),
        ),
        isFalse,
      );
    });

    test('一个书源都没有时什么都不做', () {
      expect(
        WebNovelService.worthWarming(
          scanned: 0,
          total: 0,
          atMs: now(),
          nowMs: now(),
        ),
        isFalse,
      );
    });
  });
}
