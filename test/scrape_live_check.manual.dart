/// 实网体检：用**应用自己的**抓书零件（Net → readTocFull → extractArticle →
/// judgeArticle）去跑真实站点，看每个站能不能扒下来、断在哪一步。
///
/// 运行（需要联网）：
///   flutter test test/scrape_live_check.manual.dart --reporter expanded --timeout 240s
///
/// 结果同时写到 tool/scrape_live_report.json。
/// 不进默认测试集合（只有 `*_test.dart` 才会被 `flutter test` 收走）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import '../lib/assistant/search/article_extractor.dart';
import '../lib/assistant/search/article_quality.dart';
import '../lib/assistant/search/toc_reader.dart';
import '../lib/data/legado_rule.dart';
import '../lib/data/net.dart';
import '../lib/data/rule_engine.dart';

class Site {
  final String name;
  final String bookUrl; // 详情页 / 目录页
  final String firstUrl; // 指定第一章（目录倒序或认不准的站用它）
  const Site(this.name, this.bookUrl, {this.firstUrl = ''});
}

const List<Site> kSites = [
  // 《恶役少爷怎么可能会是圣女？》——用户点名的那本书
  Site('kxdsw', 'https://m.kxdsw.com/book/3562656668'),
  Site('52xxs', 'https://m.52xxs.com/book/283893/'),
  Site('xintuody', 'https://www.xintuody.com/book/igiisf.shtml'),
  Site('noveltri', 'https://www.noveltri.com/zh-cn/book/2aaa8090a01bd706.html'),
  Site('qula9', 'https://www.qula9.com/bb/195006'),
  Site('byesky', 'https://www.byesky.net/book/102553'),
  Site('molinxs', 'https://www.molinxs.me/book/110376'),
  Site('banruyun', 'https://www.banruyun.com/tyuou.html'),
  // 用户点名的站点（目录倒序 / 无搜索，走「第一章 → 下一章」）
  Site('xiaoxiaoshuo8', 'https://xiaoxiaoshuo8.com/0_8/'),
  Site('mopbook', 'https://www.mopbook.com/book/08XJ.html',
      firstUrl: 'https://www.mopbook.com/book/08XJ-1.html'),
  Site('shubennet', 'https://www.shubennet.com/book/029X.html',
      firstUrl: 'https://www.shubennet.com/book/029X-1.html'),
];

const String _ua =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

Future<FetchResult> _get(String url, {String? referer}) => Net.get(
      url,
      referer: referer,
      timeout: const Duration(seconds: 25),
      headers: {'User-Agent': _ua},
    );

Map<String, dynamic> _probe(String url, String titleHint, String html) {
  final art = extractArticle(html, titleHint: titleHint);
  final q = judgeArticle(art.paragraphs);
  final chars = art.paragraphs.fold<int>(0, (a, b) => a + b.length);
  final head = art.paragraphs.isEmpty ? '' : art.paragraphs.first;
  return {
    'container': art.containerHint,
    'paras': art.paragraphs.length,
    'chars': chars,
    'score': q.score,
    'verdict': q.verdict,
    'issues': q.issues,
    'sample': head.length > 40 ? head.substring(0, 40) : head,
  };
}

void main() {
  final rows = <Map<String, dynamic>>[];

  // ➓ 内置书源实测：完全按 assets/sources_live.json 里写的那条走一遍
  //   搜索（GBK 关键词，命中即 302）→ 目录选择器 → 正文选择器。
  test('书源 · 千白羽（xiaoxiaoshuo8）', () async {
    final row = <String, dynamic>{'site': 'source:xiaoxiaoshuo8'};
    rows.add(row);

    final u = LegadoRule.fillTemplate(
      'https://www.xiaoxiaoshuo8.com/modules/article/search.php?searchkey={{keyGBK}}',
      key: '恶役少爷',
    );
    row['searchUrl'] = u;
    final res = await _get(u);
    row['status'] = res.status;
    row['finalUrl'] = res.finalUrl;
    // 命中即跳转：最终地址应该已经离开 search.php
    row['redirected'] = !res.finalUrl.contains('search.php');
    row['hitBookPage'] = res.body.contains('恶役少爷');

    final doc = html_parser.parse(res.body);
    final links = doc.querySelectorAll('.catalog-grid a.catalog-chapter');
    row['chapters'] = links.length;
    row['first3'] = links.take(3).map((a) => a.text.trim()).toList();
    row['last3'] = links.reversed.take(3).map((a) => a.text.trim()).toList();

    if (links.isEmpty) {
      row['stage'] = 'ruleToc';
      return;
    }
    final first = links.first.attributes['href'] ?? '';
    final node = doc.querySelector('#content');
    row['hasContentNodeOnTocPage'] = node != null;

    final p = await _get(RuleEngine.resolveUrl(res.finalUrl, first),
        referer: res.finalUrl);
    final art = extractArticle(p.body, titleHint: links.first.text.trim());
    final q = judgeArticle(art.paragraphs);
    row['ch1'] = {
      'container': art.containerHint,
      'paras': art.paragraphs.length,
      'score': q.score,
      'first': art.paragraphs.isEmpty ? '' : art.paragraphs.first,
    };
    final ok = (row['hitBookPage'] == true) &&
        (row['chapters'] as int) > 100 &&
        q.score >= 85 &&
        !(art.paragraphs.isEmpty) &&
        !art.paragraphs.first.contains('千白羽');
    row['stage'] = ok ? 'ok' : 'check';
  }, timeout: const Timeout(Duration(minutes: 4)));

  for (final s in kSites) {
    test('扒 ${s.name}', () async {
      final row = <String, dynamic>{'site': s.name, 'bookUrl': s.bookUrl};
      rows.add(row);

      // ① 详情页 / 目录页
      FetchResult toc;
      try {
        toc = await _get(s.bookUrl);
      } catch (e) {
        row['stage'] = 'fetch_book_page';
        row['error'] = '$e';
        return;
      }
      row['status'] = toc.status;
      row['finalUrl'] = toc.finalUrl;
      row['bytes'] = toc.body.length;
      if (toc.status != 200) {
        row['stage'] = 'fetch_book_page';
        return;
      }

      // ② 认目录
      final read = readTocFull(toc.body, baseUrl: toc.finalUrl, max: 4000);
      final entries = read.entries;
      row['chapters'] = entries.length;
      row['groups'] = read.groups;
      row['skippedPreviewBlocks'] = read.skipped;
      row['trusted'] = read.trusted;
      row['hasFirstUrl'] = s.firstUrl.isNotEmpty;

      final probes = <Map<String, dynamic>>[];
      if (s.firstUrl.isNotEmpty) {
        // 目录倒序 / 页面无第一章 → 直接指定第一章，再取下一章
        row['first3'] = [s.firstUrl];
        for (final u in [s.firstUrl, s.firstUrl.replaceFirst('-1.html', '-2.html')]) {
          try {
            final p = await _get(u, referer: toc.finalUrl);
            probes.add({'url': u, 'status': p.status, ..._probe(u, '', p.body)});
          } catch (err) {
            probes.add({'url': u, 'error': '$err'});
          }
        }
      } else if (entries.length >= 3) {
        row['first3'] = entries.take(3).map((e) => e.title).toList();
        row['last3'] = entries.reversed.take(3).map((e) => e.title).toList();
        row['orderLooksForward'] = entries.first.title.contains('序') ||
            entries.first.title.startsWith('1');
        for (final e in entries.take(2)) {
          try {
            final p = await _get(e.url, referer: toc.finalUrl);
            probes.add({'title': e.title, 'url': e.url, ..._probe(e.url, e.title, p.body)});
          } catch (err) {
            probes.add({'title': e.title, 'url': e.url, 'error': '$err'});
          }
        }
      } else {
        row['stage'] = 'read_toc';
        final plain = toc.body.replaceAll(RegExp(r'<[^>]*>'), ' ').trim();
        row['headText'] = plain.length > 200 ? plain.substring(0, 200) : plain;
        return;
      }

      row['chaptersProbe'] = probes;
      final good = probes.where((p) => (p['score'] as int? ?? 0) >= 70).length;
      final distinct = probes.length == 2 && probes[0]['sample'] != probes[1]['sample'];
      row['goodChapters'] = good;
      row['orderDistinct'] = distinct;
      row['stage'] = good == probes.length && distinct ? 'ok' : 'content';
    }, timeout: const Timeout(Duration(minutes: 4)));
  }

  tearDownAll(() {
    File('tool/scrape_live_report.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(rows));
    stdout.writeln('\n=== 抓书体检 ===');
    for (final r in rows) {
      stdout.writeln('${r['site']}\t${r['stage']}\t章数=${r['chapters'] ?? '-'}'
          '\t正序=${r['orderLooksForward'] ?? (r['hasFirstUrl'] == true ? '指定首章' : '-')}'
          '\t正文=${r['goodChapters'] ?? '-'}/2'
          '\tHTTP=${r['status'] ?? '-'}');
    }
  });
}
