import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_alias.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

TocEntry _e(String title, [int i = 0]) =>
    TocEntry(title: title, url: 'https://a.com/$i', index: i);

void main() {
  group('章名清洗', () {
    test('剥掉发布备注，保留标题', () {
      expect(cleanChapterTitle('第二百二十四章 那个男人（6万月票加更）'), '那个男人');
      expect(cleanChapterTitle('第1章 神奇的时代【第一更】'), '神奇的时代');
      expect(cleanChapterTitle('465 宇宙如卵，大千如池(END)'), '宇宙如卵大千如池');
    });

    test('句读不删 —— 删了会把不同句子合成一句', () {
      expect(cleanChapterTitle('第3章 走。了'), '走。了');
      expect(cleanChapterTitle('第3章 走了'), '走了');
      // 两者清洗后不相等，这是对的
      expect(
        cleanChapterTitle('第3章 走。了') == cleanChapterTitle('第3章 走了'),
        isFalse,
      );
    });

    test('多段标题不被截断（FictionDown 在这里返回空别名）', () {
      // 中间的空格被压掉（比较时不该因为多一个空格就判成两章），但**段没被丢**
      expect(cleanChapterTitle('第67章 第四层 上'), '第四层上');
      expect(cleanChapterTitle('第十二回 云深不知处 第二段'), '云深不知处第二段');
      // 关键差异：FictionDown 的 `([^ （）\(\)]+)` 遇到空格就截断，
      // 只剩「第四层」；这里第二段仍在
      expect(cleanChapterTitle('第67章 第四层 上').contains('上'), isTrue);
    });
  });

  group('标题判定', () {
    test('中文数字章号 vs 阿拉伯数字章号，纯标题一致就算对上', () {
      expect(aliasHit('第12章 教廷的反应', '第十二章 教廷的反应'), isTrue);
    });

    test('序号分隔符不同也算对上', () {
      expect(aliasHit('3~德行？血脉觉醒', '第3章 德行？血脉觉醒'), isTrue);
      expect(aliasHit('462 飞升', '第462章 飞升'), isTrue);
    });

    test('括号备注不同不影响', () {
      expect(aliasHit('第9章 出发（第一更）', '第9章 出发'), isTrue);
      expect(aliasHit('第9章 出发(END)', '第9章 出发'), isTrue);
    });

    test('完全不同的两章不算对上', () {
      expect(aliasHit('第一章 出发', '第1章 归来'), isFalse);
      expect(aliasHit('教廷的反应', '王都的夜'), isFalse);
    });

    test('单字短串不靠包含判（否则全书串成一条）', () {
      expect(aliasHit('第一章 上', '第一章 下'), isFalse);
    });

    test('断字差异靠字面重合度救回', () {
      expect(aliasHit('第5章 教廷反应', '第5章 教廷的反应'), isTrue);
    });
  });

  group('整本映射', () {
    test('两边等长同序 → 全部对齐', () {
      final mine = [for (var i = 0; i < 100; i++) _e('第${i + 1}章 标题$i', i)];
      final auth = [for (var i = 0; i < 100; i++) '第${i + 1}章 标题$i'];
      final m = buildChapterMap(mine, auth);
      expect(m.aligned, 100);
      expect(m.unmapped, isEmpty);
      expect(m.pairs[37], 37);
    });

    test('本站多出 3 个抢先章 → 后续仍然对齐，不整体错位', () {
      // 本站前 3 章是幻雨抢先章，权威源从「第1章」才开始
      final mine = <TocEntry>[
        _e('幻雨抢先章一', 0),
        _e('幻雨抢先章二', 1),
        _e('幻雨抢先章三', 2),
        for (var i = 0; i < 100; i++) _e('第${i + 1}章 标题$i', i + 3),
      ];
      final auth = [for (var i = 0; i < 100; i++) '第${i + 1}章 标题$i'];
      final m = buildChapterMap(mine, auth);
      // 抢鲜章对不上，进 unmapped
      expect(m.unmapped, containsAll([0, 1, 2]));
      // 关键：第 3 章（下标 3）对应权威源第 0 位，没有整体错位 3 格
      expect(m.pairs[3], 0);
      expect(m.pairs[50], 47);
      expect(m.aligned, 100);
    });

    test('权威源多出番外 → 映射跳过它继续对齐', () {
      final mine = [for (var i = 0; i < 50; i++) _e('第${i + 1}章 标题$i', i)];
      final auth = <String>[
        '第1章 标题0',
        '第2章 标题1',
        '番外 某人的一天',
        for (var i = 2; i < 50; i++) '第${i + 1}章 标题$i',
      ];
      final m = buildChapterMap(mine, auth);
      expect(m.pairs[1], 1);
      expect(m.pairs[2], 3); // 跳过番外
      expect(m.pairs[10], 11);
    });

    test('标题被改写太狠 → 进 unmapped，不瞎配', () {
      final mine = <TocEntry>[_e('第1章 甲乙丙丁戊', 0)];
      final auth = ['第1章 子丑寅卯辰'];
      final m = buildChapterMap(mine, auth);
      expect(m.pairs, isEmpty);
      expect(m.unmapped, [0]);
    });

    test('两边根本不是同一本书 → 对齐率很低', () {
      final mine = [
        for (var i = 0; i < 80; i++) _e('第${i + 1}章 甲部内容$i', i),
      ];
      final auth = [for (var i = 0; i < 80; i++) '第${i + 1}章 乙部故事$i'];
      final m = buildChapterMap(mine, auth);
      expect(m.ratio(80), lessThan(0.6));
    });

    test('缺章清单：本站只到 500 章，原站 700 章 → 缺 501~700', () {
      final mine = [for (var i = 0; i < 500; i++) _e('第${i + 1}章 标题$i', i)];
      final auth = [for (var i = 0; i < 700; i++) '第${i + 1}章 标题$i'];
      final m = buildChapterMap(mine, auth);
      final miss = m.missingInAuthority(700);
      expect(miss.length, 200);
      expect(miss.first, 500);
      expect(miss.last, 699);
      // 压成人话时合并成一段
      expect(ChapterMap.describeMissing(miss), '第 501~700 章');
    });

    test('缺章清单：中间断了几章 → 说具体是哪几章', () {
      final mine = [
        for (var i = 0; i < 50; i++)
          if (i != 11 && i != 36) _e('第${i + 1}章 标题$i', i),
      ];
      final auth = [for (var i = 0; i < 50; i++) '第${i + 1}章 标题$i'];
      final m = buildChapterMap(mine, auth);
      final miss = m.missingInAuthority(50);
      expect(miss, [11, 36]);
      expect(ChapterMap.describeMissing(miss), '第 12 章、第 37 章');
    });
  });

  group('片段级正文校对', () {
    test('正文确实来自同一章 → 高分', () {
      final body = [
        '他站在山巅，看着远处的云海翻涌。',
        '这一刻他等了整整十年，终于等到了。',
        '风从山谷里吹上来，带着松脂的气味。',
      ];
      final sample = [
        '他站在山巅，看着远处的云海翻涌。这一刻他等了整整十年，终于等到了。',
        '风从山谷里吹上来，带着松脂的气味。',
      ];
      expect(contentAgreement(body, sample), greaterThan(0.8));
    });

    test('挂错书：字数够但一句都对不上 → 低分', () {
      final body = [
        '他站在山巅，看着远处的云海翻涌。',
        '这一刻他等了整整十年，终于等到了。',
      ];
      final sample = [
        '舰队跃出超空间的那一刻，全舰警报同时响起。',
        '舰长盯着战术屏幕，手指微微发抖。',
      ];
      expect(contentAgreement(body, sample), lessThan(0.2));
    });

    test('短片段不进判据（否则恒被长正文包含）', () {
      final body = ['他说好。'];
      // 「他说好」只有 3 字，低于 minFragment，不算片段
      expect(contentAgreement(body, ['他说好。'], minFragment: 8), 0);
    });
  });
}