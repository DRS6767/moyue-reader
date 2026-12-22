/// 「有合法 OA 全文、但只有落地页、没有 PDF 直链」这条路的单测（不联网）。
///
/// 这条路的坑不在解析，而在**判定归属**：
///  · `directUrl == null` 在 Unpaywall 是「只有页面」，在 Libgen 是「还没换票据」；
///  · 界面若自己按 null 判，会把 Libgen 的正常条目也锁死成不能下载。
/// 所以判定必须收在源这一侧、并且能被单测直接钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_net.dart';
import 'package:moyue_reader/lit/unpaywall_source.dart';

void main() {
  group('isLandingOnly（底部主键该说「下载」还是「打开原文页」）', () {
    LitHit hit({
      required String source,
      String? directUrl,
      String detailUrl = '',
    }) => LitHit(
      source: source,
      id: '10.1/x',
      title: 't',
      ext: 'pdf',
      detailUrl: detailUrl,
      directUrl: directUrl,
    );

    test('Unpaywall + 无直链 + 有落地页 → 只给页面', () {
      expect(
        UnpaywallSource.isLandingOnly(
          hit(
            source: UnpaywallSource.id,
            detailUrl: 'https://pmc.ncbi.nlm.nih.gov/articles/PMC123/',
          ),
        ),
        isTrue,
      );
    });

    test('Unpaywall 有直链 → 能下载，不是 landingOnly', () {
      expect(
        UnpaywallSource.isLandingOnly(
          hit(
            source: UnpaywallSource.id,
            directUrl: 'https://x.org/a.pdf',
            detailUrl: 'https://x.org/a',
          ),
        ),
        isFalse,
      );
    });

    test('落地页不是 http(s)（空 / doi:）→ 不当成可打开', () {
      expect(
        UnpaywallSource.isLandingOnly(hit(source: UnpaywallSource.id)),
        isFalse,
      );
      expect(
        UnpaywallSource.isLandingOnly(
          hit(source: UnpaywallSource.id, detailUrl: 'doi:10.1/x'),
        ),
        isFalse,
      );
    });

    test('Libgen 的 directUrl == null 不能被误判（它只是还没换票据）', () {
      expect(
        UnpaywallSource.isLandingOnly(
          hit(
            source: 'libgen',
            detailUrl: 'https://libgen.is/ads.php?md5=abc',
          ),
        ),
        isFalse,
        reason: 'Libgen 现换票据就能下，锁死等于把正常条目废掉',
      );
    });

    test('其它源同样不参与这个判定', () {
      for (final s in <String>['scihub', 'crossref', 'arxiv', 'se', 'gutenberg']) {
        expect(
          UnpaywallSource.isLandingOnly(
            hit(source: s, detailUrl: 'https://example.org/p'),
          ),
          isFalse,
          reason: s,
        );
      }
    });
  });

  group('LitNetException.landingUrl（横幅上那个按钮的数据来源）', () {
    test('链接走独立字段，不从文案里抠', () {
      final e = LitNetException(
        '没取到全文。',
        landingUrl: 'https://pmc.ncbi.nlm.nih.gov/articles/PMC1/',
      );
      expect(e.landingUrl, 'https://pmc.ncbi.nlm.nih.gov/articles/PMC1/');
      // 文案里**不再**拼一遍 URL：文案改词不该让按钮失效。
      expect(e.toString(), isNot(contains('http')));
    });

    test('没有可去的页面时 landingUrl 为 null（横幅只给「重试」）', () {
      expect(LitNetException('超时').landingUrl, isNull);
      expect(LitNetException('超时').toString(), '超时');
    });
  });
}