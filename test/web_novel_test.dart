/// 网络小说源的纯逻辑部分：章节标题识别、标题行补全、候选键。
///
/// 全部离线，不碰网络 —— 这几条坏掉的表现都很"安静"：书能下下来、也能打开，
/// 只是目录变成一串「第 N 部分」，用户根本猜不到是哪里出的问题。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';
import 'package:moyue_reader/data/importer.dart' show looksLikeChapterTitle;

void main() {
  group('章节标题识别', () {
    test('常见的正规章节名都认', () {
      for (final s in [
        '第一章 初入异界',
        '第12章 龙女',
        '第1024话 终',
        '序章',
        '序章~羊驼式惊喜',
        '楔子',
        '番外 后继有人',
        '尾声',
        'Chapter 7',
      ]) {
        expect(looksLikeChapterTitle(s), isTrue, reason: s);
      }
    });

    test('编号加分隔符的写法也认（sfacg 那种）', () {
      expect(looksLikeChapterTitle('1~前世今生'), isTrue);
      expect(looksLikeChapterTitle('30～觉醒'), isTrue);
      expect(looksLikeChapterTitle('7、雨夜'), isTrue);
    });

    test('正文行不能被误认成章节', () {
      // 「3.5米」是最典型的误伤：小数点和编号分隔符长得像，
      // 一旦把 `.` 也算分隔符，正文里所有以数字开头的句子都会变成章节。
      expect(looksLikeChapterTitle('3.5米高的墙'), isFalse);
      expect(looksLikeChapterTitle('他说：第三章讲的是这个'), isFalse);
      expect(looksLikeChapterTitle('她走了。'), isFalse);
      expect(looksLikeChapterTitle(''), isFalse);
      expect(looksLikeChapterTitle('   '), isFalse);
    });
  });

  group('拼 TXT 时的标题行', () {
    test('认得出的标题原样保留', () {
      expect(WebNovelService.headingOfForTest('第一章 初入异界', 0), '第一章 初入异界');
      expect(WebNovelService.headingOfForTest('1~前世今生', 11), '1~前世今生');
      // 前后空白要收掉，否则写进 TXT 会多一行空格（导入时切章靠行首匹配）
      expect(WebNovelService.headingOfForTest('  番外 后继有人  ', 3), '番外 后继有人');
    });

    test('认不出来就补第 N 章前缀，而不是让它变成「第 N 部分」', () {
      expect(WebNovelService.headingOfForTest('☆ 序', 0), '第 1 章 ☆ 序');
      expect(WebNovelService.headingOfForTest('正文', 4), '第 5 章 正文');
      expect(WebNovelService.headingOfForTest('上架感言', 9), '第 10 章 上架感言');
    });

    test('空标题只留编号，不留尾随空格', () {
      expect(WebNovelService.headingOfForTest('   ', 2), '第 3 章');
    });
  });

  group('候选键', () {
    test('同一本书在不同源上是不同的 key（下载要按源反查）', () {
      const a = WebNovelHit(
        sourceName: 'A站',
        sourceUrl: 'https://a.example',
        bookUrl: 'https://a.example/book/1',
        title: '某书',
      );
      const b = WebNovelHit(
        sourceName: 'B站',
        sourceUrl: 'https://b.example',
        bookUrl: 'https://b.example/book/1',
        title: '某书',
      );
      expect(a.key, isNot(b.key));
      expect(a.key, 'web:https://a.example#https://a.example/book/1');
    });

    test('toJson 里 key 与 registry 用的键一致（否则 fetch 永远查不到）', () {
      const h = WebNovelHit(
        sourceName: 'A站',
        sourceUrl: 'https://a.example',
        bookUrl: 'https://a.example/book/9',
        title: '某书',
        author: '某人',
        intro: '简介',
        lastChapter: '第9章',
      );
      final j = h.toJson();
      expect(j['key'], h.key);
      expect(j['title'], '某书');
      expect(j['author'], '某人');
      expect(j['lastChapter'], '第9章');
      expect(j['source'], 'A站');
      // 【v1.26.31】卡片兜底重建依赖这两个字段也进了 JSON（重启/换会话后还能点开）
      expect(j['sourceUrl'], 'https://a.example');
      expect(j['bookUrl'], 'https://a.example/book/9');
    });

    test('register 之后 hitByKey 能查到（卡片重建后抓取才找得到）', () {
      const h = WebNovelHit(
        sourceName: 'A站',
        sourceUrl: 'https://a.example',
        bookUrl: 'https://a.example/book/77',
        title: '某书',
      );
      // 先清掉可能来自别的用例的残留：用一个独立 key 断言即可
      WebNovelService.instance.register(h);
      expect(WebNovelService.instance.hitByKey(h.key)?.title, '某书');
    });

    test('registry 超过上限时按插入顺序淘汰，但一定保留刚登记的那条', () {
      final svc = WebNovelService.instance;
      // 灌到超过上限：多塞 30 条
      final over = WebNovelService.maxRegistry + 30;
      for (var i = 0; i < over; i++) {
        svc.register(
          WebNovelHit(
            sourceName: 'S',
            sourceUrl: 'https://s.example/$i',
            bookUrl: 'https://s.example/b/$i',
            title: '书$i',
          ),
        );
      }
      // 刚登记的（最后一条）必须还在 —— 不能「刚搜到就说已过期」
      final last = WebNovelHit(
        sourceName: 'S',
        sourceUrl: 'https://s.example/last',
        bookUrl: 'https://s.example/b/last',
        title: '最后一本',
      );
      svc.register(last);
      expect(svc.hitByKey(last.key)?.title, '最后一本');
      // 最早那条已被淘汰（FIFO），查不到
      final firstKey = 'web:https://s.example/0#https://s.example/b/0';
      expect(svc.hitByKey(firstKey), isNull);
    });
  });
}
