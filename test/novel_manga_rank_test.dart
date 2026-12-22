/// 小说 / 漫画搜索结果的「相关性排序」。
///
/// 起因：用户要求「AI 找书相关性高的排前面」。文献那一路在 v1.26.31 已改
/// （`BookSearchService.rankByRelevance`），但小说（`WebNovelService.search`）
/// 与漫画（`MangaRepository.searchAll`）还是老口径：
///   · 小说缺「前缀」这一档，前缀命中只能靠长度加分勉强靠前；
///   · 漫画只有 3/2/1/0 的粗打分，且「书名是关键词片段」直接当推荐位丢掉；
///   · 两者的 `List.sort` 都不稳定，同分条目每次顺序可能不同。
/// 这里锁住升级后的一致口径：全等 > 前缀 > 包含 > 反包含 > 沾边，同分保序。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';

WebNovelHit novel(String title, {String author = '', int i = 0}) => WebNovelHit(
  sourceName: '源$i',
  sourceUrl: 'https://s$i.example',
  bookUrl: 'https://s$i.example/b$i',
  title: title,
  author: author,
);

MangaBrief comic(String title, {int i = 0}) => MangaBrief(
  id: 'c$i',
  title: title,
  cover: '',
  sourceId: 'src$i',
  url: 'https://m$i.example/c$i',
);

List<String> novelTitles(List<WebNovelHit> h) => [for (final x in h) x.title];
List<String> comicTitles(List<MangaBrief> h) => [for (final x in h) x.title];

void main() {
  group('小说搜索相关性排序', () {
    test('全等 > 前缀 > 包含 > 反包含 > 沾边', () {
      final hits = [
        novel('无关的书', i: 0),
        novel('我的三体笔记', i: 1), // 包含（非开头）
        novel('三体全集', i: 2), // 以「三体」开头 → 前缀档
        novel('三体', i: 3), // 完全一致
      ];
      WebNovelService.sortHitsByRelevance(hits, '三体');
      expect(novelTitles(hits).first, '三体');
      expect(novelTitles(hits)[1], '三体全集');
      expect(novelTitles(hits)[2], '我的三体笔记');
      expect(novelTitles(hits).last, '无关的书');
    });

    test('前缀命中要压过更长的「包含」命中（旧口径会排错）', () {
      // 「三体」搜出来：前缀的《三体全集》 vs 包含且更长的《某某三体某某某某某某》
      // 旧的「600 + 命中长度加分」会给后者更高分，把正主压下去；新口径前缀 760 直接胜出。
      final hits = [
        novel('一个很长很长的关于三体的读书笔记合集', i: 0),
        novel('三体全集', i: 1),
      ];
      WebNovelService.sortHitsByRelevance(hits, '三体');
      expect(novelTitles(hits).first, '三体全集');
    });

    test('书名是关键词的子串（用户多打了副标题）也要排到前档', () {
      final hits = [
        novel('无关', i: 0),
        novel('三体', i: 1), // 书名 2 个字，是「三体黑暗森林」的子串
      ];
      WebNovelService.sortHitsByRelevance(hits, '三体黑暗森林');
      expect(novelTitles(hits).first, '三体');
    });

    test('同分保持原有到达顺序（稳定排序）', () {
      final hits = [
        novel('三体', i: 0),
        novel('三体', i: 1),
        novel('三体', i: 2),
      ];
      WebNovelService.sortHitsByRelevance(hits, '三体');
      // 三条完全同分，源顺序不能被打乱
      expect([for (final h in hits) h.sourceUrl], [
        'https://s0.example',
        'https://s1.example',
        'https://s2.example',
      ]);
    });

    test('有作者的条目在同档内排更前', () {
      final hits = [novel('三体', i: 0), novel('三体', author: '刘慈欣', i: 1)];
      WebNovelService.sortHitsByRelevance(hits, '三体');
      expect(hits.first.author, '刘慈欣');
    });

    test('空关键词不改变顺序、不崩', () {
      final hits = [novel('甲', i: 0), novel('乙', i: 1)];
      WebNovelService.sortHitsByRelevance(hits, '   ');
      expect(novelTitles(hits), ['甲', '乙']);
    });
  });

  group('漫画搜索相关性排序', () {
    test('全等 > 前缀 > 包含 > 片段 > 沾边', () {
      final list = [
        comic('无关漫画', i: 0),
        comic('进击的巨人 最终季', i: 1), // 前缀
        comic('进击的巨人', i: 2), // 全等
        comic('我的进击的巨人笔记', i: 3), // 包含
      ];
      final out = MangaRepository.rankBriefsByRelevance(list, '进击的巨人');
      expect(comicTitles(out).first, '进击的巨人');
      expect(comicTitles(out)[1], '进击的巨人 最终季');
      expect(comicTitles(out)[2], '我的进击的巨人笔记');
      expect(comicTitles(out).last, '无关漫画');
    });

    test('书名是关键词片段（用户多打卷号/副标题）不能当推荐位丢掉', () {
      final list = [comic('进击的巨人', i: 0)];
      final out = MangaRepository.rankBriefsByRelevance(list, '进击的巨人 最终季');
      expect(out.length, 1);
      expect(out.first.title, '进击的巨人');
    });

    test('同分保持原有顺序（稳定）', () {
      final list = [comic('巨人', i: 0), comic('巨人', i: 1), comic('巨人', i: 2)];
      final out = MangaRepository.rankBriefsByRelevance(list, '巨人');
      expect([for (final b in out) b.sourceId], ['src0', 'src1', 'src2']);
    });

    test('空关键词原样返回、空列表不崩', () {
      expect(MangaRepository.rankBriefsByRelevance(const [], '巨人'), isEmpty);
      final list = [comic('甲', i: 0), comic('乙', i: 1)];
      expect(comicTitles(MangaRepository.rankBriefsByRelevance(list, '')),
          ['甲', '乙']);
    });
  });
}
