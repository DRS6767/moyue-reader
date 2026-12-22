/// AI 助手 · 书卡 → 详情页 → 入书架 链路回归（不联网）
///
/// 需求：「搜到的书的卡片点进去之后就是详情页跟调用的东西正常搜书一样，
/// 详情页，入书架」。
///
/// 要做到这点，卡片背后的 [BookHitView] 必须能还原成一条完整的 [LitHit]
/// （详情页、下载、入书架全走原生产链路）。这里验证：
///  1. LitHit JSON 往返不丢字段（含 detailUrl / directUrl）；
///  2. 书卡 JSON 里内嵌 hit 时能当场还原；
///  3. 没内嵌 hit 时按 key 反查登记表还原；
///  4. 都拿不到时 hit 为 null（UI 会给出可读提示，而不是白点）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/book_search_service.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/lit/lit_models.dart';

LitHit _sample() => const LitHit(
  source: 'libgen',
  id: 'abc123def456',
  title: '置身事内',
  author: '兰小欢',
  year: '2021',
  language: '中文',
  publisher: '上海人民出版社',
  pages: '336',
  summary: '中国政府与经济发展。',
  ext: 'epub',
  size: '2.1 MB',
  detailUrl: 'https://libgen.example/ads.php?md5=abc123def456',
  directUrl: 'https://cdn.example/abc.epub',
);

void main() {
  group('LitHit JSON 往返', () {
    test('关键字段一个不丢（详情页/下载都靠它）', () {
      final h = _sample();
      final back = LitHit.fromJson(h.toJson());
      expect(back.source, h.source);
      expect(back.id, h.id);
      expect(back.key, h.key);
      expect(back.title, h.title);
      expect(back.author, h.author);
      expect(back.publisher, h.publisher);
      expect(back.pages, h.pages);
      expect(back.summary, h.summary);
      expect(back.ext, h.ext);
      expect(back.size, h.size);
      expect(back.detailUrl, h.detailUrl);
      expect(back.directUrl, h.directUrl);
    });

    test('directUrl 为空时往返仍为空（不写脏值）', () {
      const h = LitHit(source: 'se', id: 'x', title: 'T');
      final back = LitHit.fromJson(h.toJson());
      expect(back.directUrl, isNull);
    });
  });

  group('BookHitView → LitHit 还原', () {
    test('卡片 JSON 内嵌 hit → 当场还原为完整命中', () {
      final h = _sample();
      final view = BookHitView.fromJson({
        'key': h.key,
        'title': h.title,
        'author': h.author,
        'ext': h.ext,
        'size': h.size,
        'source': h.source,
        'year': h.year,
        'language': h.language,
        'hit': h.toJson(),
      });
      expect(view, isNotNull);
      expect(view!.hit, isNotNull);
      expect(view.hit!.key, h.key);
      expect(view.hit!.detailUrl, h.detailUrl);
    });

    test('没内嵌 hit → 按 key 反查登记表还原', () {
      final h = _sample();
      BookSearchService.instance.register(h);
      final view = BookHitView.fromJson({
        'key': h.key,
        'title': h.title,
        'source': h.source,
        'ext': h.ext,
      });
      expect(view?.hit?.key, h.key);
    });

    test('既没内嵌、登记表也没有 → hit 为 null（UI 走可读提示）', () {
      final view = BookHitView.fromJson({
        'key': 'nowhere:missing',
        'title': '过期的一条',
        'source': 'nowhere',
        'ext': 'epub',
      });
      expect(view, isNotNull);
      expect(view!.hit, isNull);
    });

    test('书卡往返：toJson 再 fromJson 仍带得回完整命中', () {
      final h = _sample();
      final v1 = BookHitView.fromJson({
        'key': h.key,
        'title': h.title,
        'hit': h.toJson(),
      })!;
      final v2 = BookHitView.fromJson(v1.toJson())!;
      expect(v2.hit?.detailUrl, h.detailUrl);
      expect(v2.title, h.title);
    });
  });
}
