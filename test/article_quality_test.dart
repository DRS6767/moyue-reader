import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_quality.dart';

/// 造一段像样的正文：8 段、每段 30 字上下、带标点，总量过 200 字门槛。
List<String> _goodArticle() => const [
  '夜色像一块湿透的黑布，沉甸甸地压在王城的屋脊上，连风都带着凉意。',
  '他站在城门口，手里攥着那封已经皱了边的信，指节因为用力而发白。',
  '「你确定要走这条路？」守门的老兵问，声音沙哑得像磨过砂纸一样。',
  '他没有回答，只是把帽檐往下压了压，抬脚走进了瓢泼的雨里。',
  '石板路上积着水，倒映着两侧店铺里昏黄的灯，还有行人匆忙的影子。',
  '走到第三个路口的时候，他终于停下来，回头看那座已经看不清的城门。',
  '信纸被雨水洇开了一角，上面的字迹糊成一片，只剩一个模糊的印章。',
  '他忽然笑了一声，把信塞进怀里，转身没入了更深、更黑的巷子深处。',
];

void main() {
  group('正文质检：judgeArticle', () {
    test('正常网文 → 干净正文', () {
      final q = judgeArticle(_goodArticle());
      expect(q.score, greaterThanOrEqualTo(85));
      expect(q.looksLikeArticle, isTrue);
      expect(q.suspicious, isFalse);
      expect(q.issues, isEmpty);
      expect(q.verdict, '干净正文');
    });

    test('空段落 / 全是空白 → 0 分', () {
      expect(judgeArticle(const []).score, 0);
      expect(judgeArticle(const ['', '   ', '\n']).score, 0);
      expect(judgeArticle(const []).issues.first, contains('没有抽到'));
    });

    test('导航条（抽到了翻页区）→ 判为不像正文', () {
      final q = judgeArticle(const [
        '上一章',
        '下一章',
        '目录',
        '加入书架',
        '推荐阅读',
        '首页',
        '投推荐票',
        '返回目录',
      ]);
      expect(q.score, lessThan(40));
      expect(q.suspicious, isTrue);
      expect(q.issues.join(), contains('导航'));
    });

    test('章节列表（书名 + 序号，没有正文）→ 可疑或更低', () {
      final q = judgeArticle(const [
        '第1章 开始的地方',
        '第2章 相遇',
        '第3章 分别',
        '第4章 重逢',
        '第5章 结局',
        '第6章 尾声',
        '第7章 番外一',
        '第8章 番外二',
      ]);
      expect(q.score, lessThan(70));
      expect(q.looksLikeArticle, isFalse);
    });

    test('整段重复（水印模板重发）→ 扣分', () {
      final dup = List.filled(8, '请记住本站域名 www.fake-novel.com，一秒记住。');
      final q = judgeArticle(dup);
      expect(q.score, lessThan(60));
      expect(q.issues.join(), anyOf(contains('重复'), contains('广告'), contains('网址')));
    });

    test('正文里出现「下一章」这类词不算导航（长句豁免）', () {
      final text = [
        '他翻到下一章的时候，才发现作者在这里埋了一个很深的伏笔。',
        '这个伏笔要到第三卷才会揭晓，读者当时大概都没有注意到这一点。',
        '所以有人说这本书值得读第二遍，第一遍读的是故事，第二遍读的是结构。',
        '我合上书的时候是凌晨三点，窗外的天已经开始泛出一点灰白色。',
        '那一夜我睡得很少，脑子里一直在想那个反复出现的意象：一扇关着的门。',
        '第二天上班的时候我还在想，同事问我怎么了，我说没事，只是没睡好。',
        '其实我在想的是，如果那扇门真的打开了，故事会不会完全不一样。',
        '这个问题作者没有回答，也许他自己也不知道答案，也许这就是答案。',
      ];
      final q = judgeArticle(text);
      expect(q.looksLikeArticle, isTrue);
      expect(q.issues.join(), isNot(contains('导航')));
    });

    test('整章太短 → 扣分（多半抽到的是简介页）', () {
      final q = judgeArticle(const ['这是一段简介。', '作者：某某。']);
      expect(q.score, lessThan(70));
      expect(q.issues.join(), contains('字'));
    });
  });

  group('批量质检：summarizeQuality', () {
    test('分档统计与最差章', () {
      final b = summarizeQuality(const [
        ('第一章', 90),
        ('第二章', 75),
        ('第三章', 55),
        ('第四章', 30),
        ('第五章', 88),
      ]);
      expect(b.total, 5);
      expect(b.good, 3);
      expect(b.weak, 1);
      expect(b.bad, 1);
      expect(b.worst.first, contains('第四章'));
      expect(b.mostlyBad, isFalse);
      expect(b.note, contains('3 章干净'));
    });

    test('多数不像正文 → mostlyBad（调用方会拒绝入库）', () {
      final b = summarizeQuality(const [
        ('第一章', 20),
        ('第二章', 25),
        ('第三章', 90),
      ]);
      expect(b.mostlyBad, isTrue);
    });

    test('空输入不炸', () {
      final b = summarizeQuality(const []);
      expect(b.total, 0);
      expect(b.note, isEmpty);
      expect(b.mostlyBad, isFalse);
    });
  });
}
