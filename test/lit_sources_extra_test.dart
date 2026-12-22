// 新增两个源的解析回归：古登堡（gutendex JSON）与 Crossref（work-list JSON）。
//
// 样本都是 2026-11-20 境内无代理直连抓的真实响应：
// - gutendex_search.json：`https://gutendex.com/books/?search=dickens`
// - gutendex_zh.json：`https://gutendex.com/books/?languages=zh`
// - crossref_search.json：`https://api.crossref.org/works?query.bibliographic=thinking+fast+and+slow`
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/crossref_source.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/lit/scihub_source.dart';
import 'package:moyue_reader/lit/unpaywall_source.dart';

String _fixture(String name) =>
    File('test/fixtures/lit/$name').readAsStringSync();

void main() {
  group('古登堡（gutendex）', () {
    test('检索结果解析出书名、作者、语言', () {
      final hits = GutenbergSource.parse(_fixture('gutendex_search.json'));
      expect(hits.length, 32);
      final first = hits.first;
      expect(first.source, 'gutenberg');
      expect(first.id, '98');
      expect(first.title, 'A Tale of Two Cities');
      expect(first.author, 'Dickens, Charles');
      expect(first.language, 'English');
      // 详情页指向官方书目页，不是 JSON 索引。
      expect(first.detailUrl, 'https://www.gutenberg.org/ebooks/98');
    });

    test('有 epub 就给 epub，只有纯文本才给 txt', () {
      final hits = GutenbergSource.parse(_fixture('gutendex_search.json'));
      // 这本书的 formats 里 epub 与 text/plain 都有，应当优先 epub
      // （排版好、能进内置阅读器）。
      expect(hits.first.ext, 'epub');
      for (final h in hits) {
        expect(h.ext == 'epub' || h.ext == 'txt', isTrue,
            reason: '${h.title} 的扩展名不该是 ${h.ext}');
      }
    });

    test('检索结果不给 directUrl —— www.gutenberg.org 在境内 503', () {
      final hits = GutenbergSource.parse(_fixture('gutendex_search.json'));
      // formats 里的地址全是 www.gutenberg.org，用不了；真链由 resolve 现拼。
      for (final h in hits) {
        expect(h.directUrl, isNull);
      }
    });

    test('中文目录里的繁体书目能被解析（简体搜不到时的兜底入口）', () {
      final hits = GutenbergSource.parse(_fixture('gutendex_zh.json'));
      expect(hits, isNotEmpty);
      expect(hits.any((h) => h.title == '紅樓夢'), isTrue);
      expect(hits.any((h) => h.title == '西遊記'), isTrue);
      final hong = hits.firstWhere((h) => h.title == '紅樓夢');
      expect(hong.language, '中文');
      // 语言码 zh 必须翻成中文，别拿 'zh' 直接显示。
      for (final h in hits) {
        expect(h.language, isNot('zh'));
      }
    });

    test('坏 JSON / 空结果一律返回空表，不抛', () {
      expect(GutenbergSource.parse('not json'), isEmpty);
      expect(GutenbergSource.parse('{"results": null}'), isEmpty);
      expect(GutenbergSource.parse('{"results": []}'), isEmpty);
      // 缺 id 或标题的条目要被跳过，不能塞一条空壳进列表。
      expect(
        GutenbergSource.parse(
          '{"results":[{"title":"x"},{"id":"not-int","title":"y"},'
          '{"id":1,"title":"","formats":{"application/epub+zip":"u"}},'
          '{"id":2,"title":"ok","formats":{"application/pdf":"u"}}]}',
        ),
        isEmpty,
      );
    });

    test('格式判定：只有 epub 时 ext=epub，只有 txt 时 ext=txt', () {
      final onlyTxt = GutenbergSource.parse(
        '{"results":[{"id":7,"title":"T","languages":["en"],'
        '"formats":{"text/plain; charset=us-ascii":"u"}}]}',
      );
      expect(onlyTxt.single.ext, 'txt');

      final onlyEpub = GutenbergSource.parse(
        '{"results":[{"id":8,"title":"E","languages":["en"],'
        '"formats":{"application/epub+zip":"u"}}]}',
      );
      expect(onlyEpub.single.ext, 'epub');
    });

    test('检索地址是 /books/（带斜杠）—— 少斜杠会被 301 且跟随常失败', () {
      final u = GutenbergSource().searchUri('dickens');
      expect(u.path, '/books/');
      expect(u.queryParameters['search'], 'dickens');
      expect(u.queryParameters['page'], '1');
    });

    test('目录地址带 languages 参数', () {
      final u = GutenbergSource().browseUri(language: 'zh');
      expect(u.path, '/books/');
      expect(u.queryParameters['languages'], 'zh');
    });

    test('下载镜像只有一个且是 pglaf（www 站不可达）', () {
      expect(GutenbergSource.fileHosts.first, 'https://gutenberg.pglaf.org');
      expect(
        GutenbergSource.fileHosts.any((h) => h.contains('www.gutenberg.org')),
        isFalse,
      );
    });
  });

  group('Crossref', () {
    test('解析出 DOI、标题、作者、年份、出版方', () {
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));
      expect(hits.length, 5);

      final kahneman = hits.first;
      expect(kahneman.source, 'crossref');
      expect(kahneman.id, '10.4324/9781912453207');
      expect(kahneman.title, "Daniel Kahneman's Thinking, Fast and Slow");
      expect(kahneman.year, '2018');
      expect(kahneman.publisher, 'Macat Library');
      expect(kahneman.detailUrl, 'https://doi.org/10.4324/9781912453207');
      // 元数据源没有文件，直链必须为空 —— 否则 UI 会当它是可下直链。
      expect(kahneman.directUrl, isNull);
    });

    test('作者按 given + family 拼，超过 6 个就截断', () {
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));
      final sauer = hits.firstWhere((h) => h.id == '10.4324/9781315467498');
      expect(sauer.author, 'Hanno Sauer');

      final barnard = hits.firstWhere(
        (h) => h.id == '10.1093/oso/9780199896042.003.0003',
      );
      expect(barnard.author, startsWith('Robert Barnard, Joseph Ulatowski'));
      // 这条实际有 4 位作者，全都要带上（上限是 6，不是 2）。
      expect(barnard.author.split(', ').length, 4);
    });

    test('摘要里的 JATS 标签被剥掉，换成纯文本', () {
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));
      final withAbs = hits.firstWhere(
        (h) => h.id == '10.1093/oso/9780199896042.003.0003',
      );
      expect(withAbs.summary, isNotEmpty);
      expect(withAbs.summary.contains('<jats'), isFalse);
      expect(withAbs.summary.contains('<'), isFalse);
    });

    test('简介尾部补一行「类型 · 出处 · 出版方」，没有摘要时只留这一行', () {
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));

      final chapter = hits.firstWhere(
        (h) => h.id == '10.1145/3731333.3731338',
      );
      // 这条没有摘要也没有作者，简介就只剩出处。
      expect(chapter.summary, '书章 · Thinking about Programs · ACM');

      final withAbs = hits.firstWhere(
        (h) => h.id == '10.1093/oso/9780199896042.003.0003',
      );
      // 有摘要的在后面追加出处，用空行隔开。这条 type 是 edited-book → 编著。
      expect(withAbs.summary.contains('\n\n'), isTrue);
      expect(withAbs.summary.split('\n\n').last, '编著 · Oxford Scholarship Online · Oxford University Press');
    });

    test('发行类型翻成中文，认不出的原样保留', () {
      // 样本里出现过 edited-book —— 早期漏映射，简介里直接露英文原值。
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));
      final types = hits.map((h) => h.summary.split('\n\n').last.split(' · ').first).toSet();
      expect(types, containsAll(<String>['专著', '书章', '编著']));
      for (final t in types) {
        expect(RegExp(r'^[a-z-]+$').hasMatch(t), isFalse, reason: '未映射的类型：$t');
      }
    });

    test('缺 DOI 或标题的条目被跳过', () {
      final hits = CrossrefSource.parse(
        '{"message":{"items":['
        '{"title":["无 DOI"]},'
        '{"DOI":"10.1/x"},'
        '{"DOI":"10.1/ok","title":["有"]}]}}',
      );
      expect(hits.length, 1);
      expect(hits.single.id, '10.1/ok');
    });

    test('坏响应不抛，返回空表', () {
      expect(CrossrefSource.parse('nope'), isEmpty);
      expect(CrossrefSource.parse('{}'), isEmpty);
      expect(CrossrefSource.parse('{"message":{}}'), isEmpty);
      expect(CrossrefSource.parse('{"message":{"items":[]}}'), isEmpty);
    });

    test('检索地址带 polite pool 的 mailto 与 select 白名单', () {
      final u = CrossrefSource().searchUri('thinking fast and slow');
      expect(u.host, 'api.crossref.org');
      expect(u.path, '/works');
      expect(u.queryParameters['query.bibliographic'], 'thinking fast and slow');
      expect(u.queryParameters['mailto'], CrossrefSource.mailto);
      // select 是白名单：不限定的话单条响应能到几十 KB，列表页只需要这几项。
      expect(u.queryParameters['select'], contains('DOI'));
      expect(u.queryParameters['select'], contains('abstract'));
    });

    test('命中项的 ext 标 pdf —— 全文由 DOI 换，交给 Sci-Hub', () {
      final hits = CrossrefSource.parse(_fixture('crossref_search.json'));
      for (final h in hits) {
        expect(h.ext, 'pdf');
        expect(h.readableInApp, isFalse, reason: 'PDF 不在应用内解析');
        expect(h.needsExternalApp, isTrue);
      }
    });
  });

  group('新源接进统一检索', () {
    test('allSources 覆盖八个源且不含重复', () {
      final all = LitRepo.allSources;
      expect(all.toSet().length, all.length);
      expect(all, containsAll(<String>['libgen', 'gutenberg', 'se', 'arxiv', 'crossref', 'scihub']));
      // v1.26.9 新增 Unpaywall：给 DOI 查合法 OA 全文，必须排在 Sci-Hub 前面。
      expect(all, contains(UnpaywallSource.id));
      // v1.26.40 新增 GitHub 书库（作者自托管书稿 / 开源手册）。
      expect(all, contains('github'));
      expect(all.length, 8);
      expect(
        all.indexOf(UnpaywallSource.id) < all.indexOf(SciHubSource.id),
        isTrue,
        reason: '合法 OA 优先于灰色渠道',
      );
    });
  });
}