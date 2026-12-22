import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/article_native.dart';

void main() {
  tearDown(() {
    ArticleNative.debugPlanOverride = null;
  });

  test('ArticleNative.plan 在非 Android/旧 so 下返回 null 不抛异常', () {
    expect(ArticleNative.plan(''), isNull);
    expect(
      ArticleNative.plan(
        '<html><head><title>t</title></head><body><p>x</p></body></html>',
      ),
      isNull,
    );
    expect(ArticleNative.plan('<div>fragment</div>'), isNull);
  });

  test('原生计划走 Dart 装配：标题兜底 / 提示 / 段落清洗与原实现一致', () {
    ArticleNative.debugPlanOverride = (_) => const ArticlePlanData(
      docTitle: '',
      candidates: [
        ArticlePlanCandidate(
          raw: 500,
          score: 123.5,
          tag: 'div',
          id: 'content',
          className: 'read-content',
          h1: '',
          paragraphs: [
            '第一段正文，主角站在山顶上看着远处的云海，心里想着接下来该往哪里走。',
            '第一段正文，主角站在山顶上看着远处的云海，心里想着接下来该往哪里走。',
            '第二段正文，他转过身继续往前走，山风吹过树林，远处传来一阵钟声。',
            '第三段正文，天边的晚霞渐渐暗下来，路上的行人越来越少，只剩他一个人。',
          ],
        ),
      ],
      more: false,
      bodyRaw: 0,
      bodyH1: '',
      bodyParagraphs: [''],
    );

    final r = extractArticle(
      '<html><head><title>x</title></head><body><p>x</p></body></html>',
      titleHint: '提示标题',
    );
    expect(r.title, '提示标题');
    expect(r.containerHint, 'div#content.read-content');
    expect(r.paragraphs.length, 3);
    expect(r.paragraphs.first, contains('主角站在山顶上'));
    expect(r.score, 123.5);
    expect(r.rawChars, 500);
  });
}