import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_quality.dart';
import 'package:moyue_reader/assistant/search/article_quality_native.dart';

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
  tearDown(() {
    ArticleQualityNative.debugCountsOverride = null;
  });

  group('ArticleQualityNative 安全回落', () {
    test('非 Android 下 counts 返回 null，不抛异常', () {
      expect(ArticleQualityNative.counts(_goodArticle()), isNull);
    });

    test('debugCountsOverride 抛异常或返回 null 时回落 Dart 实现', () {
      final expected = judgeArticle(_goodArticle());
      ArticleQualityNative.debugCountsOverride = (_) =>
          throw StateError('boom');
      final a = judgeArticle(_goodArticle());
      expect(a.score, expected.score);
      expect(a.issues, expected.issues);

      ArticleQualityNative.debugCountsOverride = (_) => null;
      final b = judgeArticle(_goodArticle());
      expect(b.score, expected.score);
      expect(b.verdict, '干净正文');
    });

    test('debugCountsOverride 非空时 judgeArticle 采用原生计数打分', () {
      var called = false;
      ArticleQualityNative.debugCountsOverride = (paras) {
        called = true;
        return const ArticleQualityCounts(
          n: 8,
          total: 240,
          short: 0,
          navHit: 0,
          punctCount: 20,
          uniq: 8,
          adHit: 0,
          ctrlHit: 0,
        );
      };
      final q = judgeArticle(const ['这里的内容不重要']);
      expect(called, isTrue);
      expect(q.score, 100);
      expect(q.issues, isEmpty);
      expect(q.verdict, '干净正文');
    });
  });

  group('judgeArticleFromCounts 打分与文案对齐', () {
    test('导航/短行/无标点/平均段长 罚分与文案', () {
      final q = judgeArticleFromCounts(
        const ArticleQualityCounts(
          n: 4,
          total: 20,
          short: 4,
          navHit: 4,
          punctCount: 0,
          uniq: 2,
          adHit: 0,
          ctrlHit: 0,
        ),
      );
      expect(q.score, 0);
      expect(q.issues, [
        '4 段里有 4 段只有几个字，像导航或目录',
        '有 4 行是「上一章 / 目录 / 加入书架」这类站内导航',
        '几乎不带标点（每百字 0.0 个），不像叙事文字',
        '平均每段只有 5.0 字，像链接列表',
      ]);
    });

    test('广告与控件残留扣分', () {
      final q = judgeArticleFromCounts(
        const ArticleQualityCounts(
          n: 10,
          total: 200,
          short: 0,
          navHit: 0,
          punctCount: 10,
          uniq: 10,
          adHit: 2,
          ctrlHit: 2,
        ),
      );
      expect(q.score, 55);
      expect(q.issues, [
        '仍残留 2 行广告 / 网址，说明选中的容器包含了推荐位',
        '2 行是「字体 / 颜色 / 滚屏」这类阅读设置控件，抽错容器了',
      ]);
    });

    test('n=0 返回空正文结果', () {
      final q = judgeArticleFromCounts(
        const ArticleQualityCounts(
          n: 0,
          total: 0,
          short: 0,
          navHit: 0,
          punctCount: 0,
          uniq: 0,
          adHit: 0,
          ctrlHit: 0,
        ),
      );
      expect(q.score, 0);
      expect(q.issues, ['一段正文都没有抽到']);
    });
  });
}