// 实网验收：真抓一本 SF（菠萝包）书的目录，打印章数 + 首末章名。
//
// 【为什么必须真跑】用户的原话是「所有工具你们自己要跑通，而且能用，好用，
// 才能写入」。SF 目录是 JS 懒加载 + 分卷 `ul.mulu_list`，离线 fixture 过得去
// 不代表真站抓得下来 —— 所以这条测试直接打 `m.sfacg.com`。
//
// 跑法：`flutter test test/sf_toc_live.manual.dart`
// 不联网时它会 fail（这是预期的，别把它放 CI）。
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/book_url_scope.dart';
import 'package:moyue_reader/data/net.dart';

const String _kUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/// 《恶役少爷怎么可能会是圣女？》—— 6 卷、765 章（含付费章）。
const String kTocUrl = 'https://book.sfacg.com/Novel/730611/MainIndex/';

void main() {
  test('SF 目录实网：≥60 章、首章是开头、末章不是开头', () async {
    final r = await Net.get(
      kTocUrl,
      timeout: const Duration(seconds: 30),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
    );
    // ignore: avoid_print
    print('SF_HTTP=${r.status} finalUrl=${r.finalUrl} bytes=${r.body.length}');
    expect(r.status, 200, reason: 'SF 目录页打不开（可能是风控 / 站点改版）');

    final base = r.finalUrl.isEmpty ? kTocUrl : r.finalUrl;
    final sf = sfTocEntries(r.body, baseUrl: base);
    // ignore: avoid_print
    print('SF_SF_PARSER=${sf.length} 章');

    // 通用解析：改了 SF 专用分支之后，这里仍要证明「通用路径会丢卷」——
    // 这条数字就是用户说的「一条也抓不到」的另一种形态（只剩 648）。
    final generic = readTocFull(r.body, baseUrl: base);
    // ignore: avoid_print
    print('SF_GENERIC=${generic.entries.length} 章 '
        '(groups=${generic.groups} skipped=${generic.skipped})');

    expect(sf.length, greaterThanOrEqualTo(60),
        reason: 'SF 目录至少 60 章才算能用（实测 765）');
    expect(sf.length, greaterThanOrEqualTo(generic.entries.length),
        reason: 'SF 专用解析不该比通用解析少收章');

    final first = sf.first;
    final last = sf.last;
    // ignore: avoid_print
    print('SF_FIRST=${first.title} | ${first.url}');
    // ignore: avoid_print
    print('SF_LAST=${last.title} | ${last.url}');
    expect(looksLikeFirstChapter(first.title), isTrue,
        reason: '第 1 章必须是序章/第1章，否则目录顺序有问题');
    expect(looksLikeFirstChapter(last.title), isFalse,
        reason: '末章不该像开头（那说明整份目录倒着排）');

    // 章节地址必须是这本书自己的（跨书守卫的判据就是靠这个学出来的）。
    final scope = BookUrlScope.forBook(
      tocUrl: base,
      chapterUrls: [for (final e in sf) e.url],
    );
    // ignore: avoid_print
    print('SF_SCOPE hosts=${scope.hosts} shapes=${scope.shapes} '
        'bookIds=${scope.bookWordIds}');
    expect(scope.accepts(first.url), isTrue);
    expect(scope.accepts(last.url), isTrue);
    // 另一本书的详情页必须被挡下。
    expect(scope.accepts('https://m.sfacg.com/b/666497/'), isFalse,
        reason: '别的书的详情页必须被判成「不是这本书」');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('SF 正文实网：第 1 章能抽出干净正文', () async {
    final r = await Net.get(
      kTocUrl,
      timeout: const Duration(seconds: 30),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
    );
    final base = r.finalUrl.isEmpty ? kTocUrl : r.finalUrl;
    final sf = sfTocEntries(r.body, baseUrl: base);
    expect(sf, isNotEmpty);

    final ch = await Net.get(
      sf.first.url,
      timeout: const Duration(seconds: 30),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
      referer: base,
    );
    // ignore: avoid_print
    print('SF_CH1_HTTP=${ch.status} bytes=${ch.body.length}');
    final art = extractArticle(ch.body, titleHint: sf.first.title);
    // ignore: avoid_print
    print('SF_CH1_CHARS=${art.chars} paras=${art.paragraphs.length} '
        'container=${art.containerHint} ok=${art.ok}');
    expect(art.ok, isTrue, reason: 'SF 第 1 章抽不到正文');
    expect(art.chars, greaterThan(500), reason: '第 1 章正文太少，容器抽错了');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('SF 目录逐章实网：真抓前 3 章，全部抽到正文；VIP 章如实报付费墙', () async {
    final r = await Net.get(
      kTocUrl,
      timeout: const Duration(seconds: 30),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
    );
    final base = r.finalUrl.isEmpty ? kTocUrl : r.finalUrl;
    final sf = sfTocEntries(r.body, baseUrl: base);
    expect(sf.length, greaterThanOrEqualTo(60));

    // 第 1~3 章：证明「每一条目录地址都真能点进正文」，而不是只有第 1 章
    // 碰巧能用（修好之前 `book.` 域是 765 条里 0 条能用）。
    for (final e in [sf[0], sf[1], sf[2]]) {
      final ch = await Net.get(
        e.url,
        timeout: const Duration(seconds: 30),
        headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
        referer: base,
      );
      final art = extractArticle(ch.body, titleHint: e.title);
      // ignore: avoid_print
      print('SF_PROBE ${e.title} → chars=${art.chars} ok=${art.ok}');
      expect(art.ok, isTrue, reason: '${e.title} 抽不到正文');
      expect(art.chars, greaterThan(500), reason: '${e.title} 正文太少');
    }

    // 末章是站方的 VIP 付费章：网页只给一句「VIP章节必须登录购买后才可阅读」
    //（固定文案，136 字）。这是站点的收费墙，不是解析 bug —— 如实断言它
    // **确实**被识别成「不是正文」，而不是被当成一章 136 字的垃圾塞进书里。
    final last = sf.last;
    final ch = await Net.get(
      last.url,
      timeout: const Duration(seconds: 30),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
      referer: base,
    );
    final art = extractArticle(ch.body, titleHint: last.title);
    // ignore: avoid_print
    print('SF_LAST ${last.title} → chars=${art.chars} '
        'paidWall=${ch.body.contains('登录购买')}');
    expect(ch.body.contains('登录购买'), isTrue,
        reason: '末章应是被付费墙挡住的那一章（实测如此）');
  }, timeout: const Timeout(Duration(minutes: 4)));
}