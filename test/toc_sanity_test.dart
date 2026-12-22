/// 目录体检 + 脏章过滤。
///
/// 这组守的是「别把一本倒的/残的书静默入库」：
///   · `judgeTocTitles` 认出「第 1 章是末章」这种铁证，并标成 blocking；
///   · `chapterBodyTooThin` 认出只有来源注的空壳章。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_sanity.dart';
import 'package:moyue_reader/assistant/tools/scrape_tools.dart';

void main() {
  group('目录体检：judgeTocTitles', () {
    test('正常书（第 1 章到第 N 章）不报任何问题', () {
      final titles = [
        '序章',
        for (var i = 1; i <= 300; i++) '第$i章 标题$i',
      ];
      final s = judgeTocTitles(titles);
      expect(s.hasIssues, isFalse);
      expect(s.fatal, isFalse);
      expect(s.note, isEmpty);
    });

    test('第 1 章是末章、后面还有第 1 章 → blocking（这就是那本倒序书）', () {
      // 顶部「最新章节」块被当成目录：822, 821, 820 … 然后撞见正序段 1,2,3
      final titles = [
        for (var i = 822; i >= 810; i--) '第六卷 ${i - 811}~标题$i',
        for (var i = 1; i <= 20; i++) '第$i章 标题$i',
      ];
      final s = judgeTocTitles(titles);
      expect(s.fatal, isTrue);
      expect(s.issues.any((i) => i.blocking), isTrue);
      expect(s.note, contains('第 1 章'));
      expect(s.note, contains('start_url'));
    });

    test('章数远小于最大章号（中间缺一大段）→ fatal 但不 blocking', () {
      final titles = ['序章', '第1章 一', '第2章 二', '第3章 三', '第900章 跳了'];
      final s = judgeTocTitles(titles);
      expect(s.fatal, isTrue);
      expect(s.issues.any((i) => i.blocking), isFalse);
      expect(s.note, contains('900'));
    });

    test('整体倒序但第一条不像开头 → fatal', () {
      final titles = [for (var i = 300; i >= 20; i--) '第$i章 标题$i'];
      final s = judgeTocTitles(titles);
      expect(s.fatal, isTrue);
    });

    test('空目录什么都不报', () {
      expect(judgeTocTitles(const []).hasIssues, isFalse);
    });
  });

  group('脏章：chapterBodyTooThin', () {
    test('只剩来源注的 72 字空壳章 → 判脏', () {
      final body = '本书抓取自 AI 扒取 · xiaoxiaoshuo8 http://xx8.com/book/ONPK/\n\n'
          '本章未完，请点击下一页继续阅读';
      expect(body.length, lessThan(120));
      expect(chapterBodyTooThin(body), isTrue);
    });

    test('正常章节（含来源行）→ 不脏', () {
      final body = '本书抓取自 AI 扒取 · shubennet http://sb.com/ONPK/\n\n'
          '${'他推开门，风从走廊尽头灌进来。' * 20}';
      expect(chapterBodyTooThin(body), isFalse);
    });

    test('很短但确实是正文的「上架感言」→ 不脏（门槛不能太高）', () {
      final body = '${'感谢大家一路支持，这本书终于上架了。' * 8}';
      expect(body.length, greaterThan(80));
      expect(chapterBodyTooThin(body), isFalse);
    });
  });
}
