/// 实网误判体检：`looksLikeIndexPage` / `looksLikeChapterIndex` 会不会把**正常章节**
/// 判成索引页（那会导致每章都白跑一次「回详情页重定位」）。
/// 运行：flutter test test/chapter_verify_fp.manual.dart --reporter expanded --timeout 240s
library;
// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/chapter_verify.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/data/net.dart';

const String _kUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

const List<String> kTocs = [
  'https://m.kxdsw.com/book/3562656668',
  'https://m.52xxs.com/book/283893/',
];

Future<String?> get(String url, {String? referer}) async {
  try {
    final r = await Net.get(
      url,
      timeout: const Duration(seconds: 20),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
      referer: referer,
    );
    if (r.status >= 400) return null;
    return r.body;
  } catch (_) {
    return null;
  }
}

void main() {
  test('实网 · 正常章节不会被判成索引页', () async {
    var ok = 0;
    var bad = 0;
    for (final toc in kTocs) {
      final body = await get(toc);
      if (body == null) {
        print('$toc 打不开，跳过');
        continue;
      }
      final e = readToc(body, baseUrl: toc);
      print('$toc 目录 ${e.length} 章');
      for (var i = 0; i < 4 && i < e.length; i++) {
        final html = await get(e[i].url, referer: toc);
        if (html == null) continue;
        final art = extractArticle(html, titleHint: e[i].title);
        final isIdxPage = looksLikeIndexPage(html, text: art.text);
        final isIdxText = looksLikeChapterIndex(art.text);
        final v = verifyChapter(art.text, titleHint: e[i].title);
        print('  「${e[i].title}」${art.chars} 字 · 索引页=$isIdxPage · 索引文本=$isIdxText · '
            '${v.ok ? '合格' : '不合格(${v.reason})'}');
        if (isIdxPage || isIdxText || !v.ok) {
          bad++;
        } else {
          ok++;
        }
      }
    }
    print('正常 $ok 章 / 误判 $bad 章');
  }, timeout: const Timeout(Duration(minutes: 4)));
}