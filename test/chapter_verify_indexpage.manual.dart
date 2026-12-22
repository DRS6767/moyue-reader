/// 实网正例体检：真实的**目录/分卷索引页**会不会被 `looksLikeIndexPage` 认出来。
/// 运行：flutter test test/chapter_verify_indexpage.manual.dart --reporter expanded --timeout 240s
library;
// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/chapter_verify.dart';
import 'package:moyue_reader/data/net.dart';

const String _kUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

const List<String> kIndexPages = [
  'https://m.kxdsw.com/book/3562656668',
  'https://m.52xxs.com/book/283893/',
];

Future<String?> get(String url) async {
  try {
    final r = await Net.get(
      url,
      timeout: const Duration(seconds: 20),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
    );
    if (r.status >= 400) return null;
    return r.body;
  } catch (_) {
    return null;
  }
}

void main() {
  test('实网 · 真目录页被认成索引页', () async {
    for (final u in kIndexPages) {
      final html = await get(u);
      if (html == null) {
        print('$u 打不开，跳过');
        continue;
      }
      final art = extractArticle(html);
      final hit = looksLikeIndexPage(html, text: art.text);
      final v = verifyChapter(art.text);
      print('$u · 抽出 ${art.chars} 字/${art.paragraphs.length} 段 · '
          '索引页=$hit · 核对${v.ok ? '误判为合格' : '不合格'}');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}