/// 网文索引的往返：候选从索引里重建之后，**key 必须不变**。
///
/// 这条错了的表现极其隐蔽：书能搜到、卡片能点，但「抓整本」会说
/// 「这条结果已过期」。因为下载是按 `key` 去 registry 反查的，而 key 是
/// `web:<sourceUrl>#<bookUrl>` —— 只要重建时少了一个字段，key 就变了。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';

void main() {
  group('索引里的候选可以原样还原', () {
    const hit = WebNovelHit(
      sourceName: '某站',
      sourceUrl: 'https://a.example',
      bookUrl: 'https://a.example/book/42',
      title: '遭银龙王女变成幼龙姬的我',
      author: '某作者',
      coverUrl: 'https://a.example/c.jpg',
      intro: '简介文字',
      lastChapter: '第300章',
    );

    test('toJson → hitFromJson 之后 key 完全一致', () {
      final back = hitFromJson(hit.toJson());
      expect(back.key, hit.key);
      expect(back.sourceUrl, hit.sourceUrl);
      expect(back.bookUrl, hit.bookUrl);
    });

    test('书名/作者/来源这些展示字段也一个不少', () {
      final back = hitFromJson(hit.toJson());
      expect(back.title, hit.title);
      expect(back.author, hit.author);
      expect(back.sourceName, hit.sourceName);
      expect(back.coverUrl, hit.coverUrl);
      expect(back.intro, hit.intro);
      expect(back.lastChapter, hit.lastChapter);
    });

    test('缺字段的旧索引不会炸（退化成空串，key 仍可用）', () {
      final back = hitFromJson({
        'sourceUrl': 'https://a.example',
        'bookUrl': 'https://a.example/book/1',
      });
      expect(back.title, '');
      expect(back.author, '');
      expect(back.key, 'web:https://a.example#https://a.example/book/1');
    });
  });

  group('NovelSearchResult 的默认值', () {
    test('默认没有缓存命中也也没有后台任务', () {
      const r = NovelSearchResult(hits: [], landed: 0, failed: 0, pending: 0);
      expect(r.cached, 0);
      expect(r.bgTotal, 0);
      expect(r.hits, isEmpty);
    });
  });
}
