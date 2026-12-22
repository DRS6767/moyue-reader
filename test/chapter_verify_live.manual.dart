/// 实网体检：用真站验证「逐章核对」的结论。
/// 运行：flutter test test/chapter_verify_live.manual.dart --reporter expanded --timeout 240s
/// 不进默认测试集合（只有 `*_test.dart` 才会被 `flutter test` 收走）。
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
  test('实网 · 前 3 章逐章核对', () async {
    const tocUrl = 'https://m.kxdsw.com/book/3562656668';
    final body = await get(tocUrl);
    expect(body, isNotNull, reason: '目录页打不开');
    final entries = readToc(body!, baseUrl: tocUrl);
    print('目录 ${entries.length} 章，前三条：'
        '${entries.take(3).map((e) => '${e.title} → ${e.url}').join(' | ')}');
    expect(entries, isNotEmpty);
    for (var i = 0; i < 3 && i < entries.length; i++) {
      final html = await get(entries[i].url, referer: tocUrl);
      if (html == null) {
        print('第 ${i + 1} 章「${entries[i].title}」 → 页面打不开');
        continue;
      }
      final art = extractArticle(html, titleHint: entries[i].title);
      final v = verifyChapter(art.text, titleHint: entries[i].title);
      final idx = looksLikeChapterIndex(art.text);
      print('第 ${i + 1} 章「${entries[i].title}」 · 抽取 ${art.chars} 字/${art.paragraphs.length} 段 · '
          '核对 ${v.ok ? '合格' : '不合格'} · 字数 ${v.chars}'
          '${v.reason.isEmpty ? '' : ' · ${v.reason}'} · 像索引页=$idx');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}