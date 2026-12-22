import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/offline.dart';
import 'package:moyue_reader/ui/download_sheet.dart';

void main() {
  group('下载进度', () {
    OfflineProgress at({
      required int chapter,
      required int chapters,
      int done = 0,
      int total = 0,
      String phase = '下载正文',
      bool finished = false,
    }) => OfflineProgress(
      title: '测试书',
      chapter: chapter,
      chapters: chapters,
      doneInChapter: done,
      totalInChapter: total,
      phase: phase,
      finished: finished,
    );

    test('一章还没下完时按章内比例折算，不会一下子跳到 100%', () {
      final p = at(chapter: 2, chapters: 4, done: 2, total: 4);
      // 第 1 章已完成 + 第 2 章一半，共 4 章
      expect(p.ratio, closeTo(0.375, 1e-9));
    });

    test('章内总数未知时按整章算，进度只增不减', () {
      final first = at(chapter: 1, chapters: 2);
      final second = at(chapter: 2, chapters: 2);
      expect(first.ratio, 0);
      expect(second.ratio, 0.5);
      expect(second.ratio, greaterThan(first.ratio));
    });

    test('最后一章最后一段正好是 100%', () {
      final p = at(chapter: 3, chapters: 3, done: 10, total: 10);
      expect(p.ratio, 1.0);
    });

    test('章节数为 0 不除零', () {
      expect(at(chapter: 1, chapters: 0).ratio, 0);
    });

    test('章内进度超过总数会被夹住（重试后计数可能重复）', () {
      final p = at(chapter: 1, chapters: 1, done: 99, total: 10);
      expect(p.ratio, 1.0);
    });

    test('阶段文字包含第几章与当前动作', () {
      expect(
        at(chapter: 2, chapters: 5, done: 3, total: 9, phase: '合成音频').detail,
        '第 2/5 章 · 合成音频 3/9',
      );
      // 总数未知时不显示后面的 x/y，避免出现「0/0」
      expect(at(chapter: 1, chapters: 5).detail, '第 1/5 章 · 下载正文');
    });
  });

  group('下载范围', () {
    test('含端点计数', () {
      const r = DownloadRange(from: 3, to: 7, label: '一段');
      expect(r.count, 5);
    });

    test('单章范围计数为 1', () {
      const r = DownloadRange(from: 4, to: 4, label: '本章');
      expect(r.count, 1);
    });

    test('目录里勾选的章节优先于起止范围', () {
      const r = DownloadRange(
        from: 2,
        to: 99,
        indexes: [2, 5, 7],
        label: '已选 3 章',
      );
      expect(r.targets, [2, 5, 7]);
      expect(r.count, 3);
    });

    test('没有勾选时退回整段范围', () {
      const r = DownloadRange(from: 3, to: 5, label: '一段');
      expect(r.targets, [3, 4, 5]);
    });
  });
}
