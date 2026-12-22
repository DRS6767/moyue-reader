/// 文献落盘指纹 / 源调度判据的纯函数单测（不联网）。
///
/// 这两块都是「错了不报错、只是结果变错」的类型，必须钉死：
///  · 指纹撞车 → 后下的论文静默覆盖先下的；
///  · 源调度与界面判据不一致 → 界面永远显示「还在等某源」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/book_search_service.dart';
import 'package:moyue_reader/lit/lit_fingerprint.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/lit/unpaywall_source.dart';

void main() {
  group('文献落盘指纹', () {
    test('DOI 相近编号不再撞车（旧算法全部变成 101016jcell2）', () {
      final a = litFingerprint('10.1016/j.cell.2020.01.001');
      final b = litFingerprint('10.1016/j.cell.2020.01.002');
      final c = litFingerprint('10.1038/nature12373');
      final d = litFingerprint('10.1038/nature12374');
      expect(a, isNot(b));
      expect(c, isNot(d));
      // 旧实现的实际输出，留作对照，防止有人「优化」回去
      expect(a, isNot('101016jcell2'));
    });

    test('Libgen 的 md5 保持前 12 位（旧文件仍能被认出来）', () {
      const md5 = '0123456789abcdef0123456789abcdef';
      expect(litFingerprint(md5), '0123456789ab');
    });

    test('定长 12 位小写十六进制', () {
      for (final id in <String>[
        '10.1016/j.cell.2020.01.001',
        'some/author/slug',
        '2003.12345',
        'a',
        '  带空格 的 id  ',
      ]) {
        final fp = litFingerprint(id);
        expect(fp.length, 12, reason: id);
        expect(RegExp(r'^[0-9a-f]{12}$').hasMatch(fp), isTrue, reason: id);
      }
    });

    test('同一条 id 永远同一个指纹；不同 id 不同（1000 条抽样）', () {
      final seen = <String, String>{};
      for (var i = 0; i < 1000; i++) {
        final id = '10.1000/test.$i';
        final fp = litFingerprint(id);
        expect(litFingerprint(id), fp);
        final prev = seen[fp];
        expect(prev, isNull, reason: '碰撞：$prev 与 $id → $fp');
        seen[fp] = id;
      }
    });
  });


  group("Anna's / Z-Library 详情页下载链接提取", () {
    const base = 'https://annas-archive.gl/md5/0123456789abcdef0123456789abcdef';

    test('认 /slow_download/ 与 /fast_download/（旧正则一个都匹配不到）', () {
      const page = '''
<div>
  <a href="/slow_download/0123456789abcdef0123456789abcdef/0/abc">🐢 慢速下载</a>
  <a href="/fast_download/0123456789abcdef0123456789abcdef/0/def">🐇 快速下载</a>
</div>
''';
      final link = BookSearchService.pickDownloadLinkForTest(page, base);
      expect(link, isNotNull);
      // 两个都是 100 分，稳定取先出现的那个
      expect(link, contains('/slow_download/'));
      expect(link, startsWith('https://annas-archive.gl/'));
    });

    test('相关推荐的 .pdf 不能压过真下载端点', () {
      const page = '''
<a href="https://covers.example.com/some-book.pdf"><img src="x"></a>
<a href="/fast_download/0123456789abcdef0123456789abcdef/0/def">快速下载</a>
''';
      final link = BookSearchService.pickDownloadLinkForTest(page, base)!;
      expect(link, contains('/fast_download/'));
    });

    test('只有裸文件后缀时也能用（降到最低分但仍是候选）', () {
      expect(
        BookSearchService.pickDownloadLinkForTest(
          '<a href="/files/book.epub">下载</a>',
          base,
        ),
        'https://annas-archive.gl/files/book.epub',
      );
    });

    test('get.php / /dl/ 这类老站点路径仍认（不能把 Libgen/Zlib 弄坏）', () {
      expect(
        BookSearchService.pickDownloadLinkForTest(
          '<a href="get.php?md5=abc&key=1">GET</a>',
          'https://libgen.bz/ads.php?md5=abc',
        ),
        contains('get.php?md5=abc'),
      );
      expect(
        BookSearchService.pickDownloadLinkForTest(
          '<a href="/dl/1234/abc">DL</a>',
          'https://z-lib.gd/book/1/a',
        ),
        'https://z-lib.gd/dl/1234/abc',
      );
    });

    test('一个像下载的都没有 → null（上层据此给出可读原因）', () {
      expect(
        BookSearchService.pickDownloadLinkForTest(
          '<a href="/donate">捐赠</a><a href="#">#</a>',
          base,
        ),
        isNull,
      );
    });
  });

  group('LitRepo.sourcesFor（界面「还在等谁」的唯一判据）', () {
    test('不带 DOI：Unpaywall 不参与，不列进 pending', () {
      final s = LitRepo.sourcesFor('三体 刘慈欣');
      expect(s, containsAll(<String>['libgen', 'gutenberg', 'arxiv']));
      expect(s, isNot(contains(UnpaywallSource.id)));
      // 不变量：sourcesFor 必须始终是 allSources 的子序列
      for (final id in s) {
        expect(LitRepo.allSources, contains(id));
      }
    });

    test('带 DOI：Unpaywall 参与，且排在 Sci-Hub 之前', () {
      final s = LitRepo.sourcesFor('10.1038/nature12373');
      expect(s, contains(UnpaywallSource.id));
      expect(
        s.indexOf(UnpaywallSource.id) < s.indexOf('scihub'),
        isTrue,
        reason: '合法 OA 优先于灰色渠道',
      );
    });

    test('doi.org 链接也认', () {
      expect(
        LitRepo.sourcesFor('https://doi.org/10.1016/j.cell.2020.01.001'),
        contains(UnpaywallSource.id),
      );
    });

    test('只选 Unpaywall 且没 DOI → 空（它确实不会发请求）', () {
      expect(
        LitRepo.sourcesFor('三体', only: {UnpaywallSource.id}),
        isEmpty,
      );
    });

    test('指定 only 时只回该源', () {
      expect(LitRepo.sourcesFor('x', only: {'libgen'}), <String>['libgen']);
    });
  });
}
