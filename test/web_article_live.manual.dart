/// 【手工运行·不进常规轮次】`web_article` 抽取器实网验证。
///
/// 真发网络请求：先抓一个**真实书页/目录页**，从里面找出章节链接（这就是 AI
/// 手工扒书的真实第一步），再抓第一章、用 `extractArticle` 抽正文，打印字数、
/// 质量分、首 200 字。用来证明「一页一页手工扒」时 `web_article` 真能干净地
/// 把正文抠出来（不是只有单测里的固定 HTML）。
///
/// 跑法（手动）：flutter test test/web_article_live.manual.dart
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import '../lib/assistant/search/article_extractor.dart';
import '../lib/data/net.dart';

/// 有些环境走系统代理反而连不上这些站，强制直连（与 _debug_content.manual 一致）。
class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 15);
}

/// 直接给**章节正文页**的种子（这些站是静态 HTML，正文在源码里，抽取器能命中）。
/// 加两条「书页→章节链接」的种子来验证真实跟链流程。一个挂了不影响其它。
const List<(String, String, bool)> _seeds = [
  // (标签, 地址, 是否已是章节页)
  ('2kxs·章节页', 'http://2kxs.me/bqg/302/999.html', true),
  ('书趣阁·章节页1', 'http://shuquzw.la/0/9/9881/3080978.html', true),
  ('书趣阁·章节页2', 'http://shuquzw.la/0/9/9881/3087728.html', true),
  ('轩辕长歌·书页→章节', 'https://biquger.cc/book/76596', false),
  ('顶点·章节页', 'https://www.23wxw.cc/book/0/1.html', true),
];

/// 从书页 HTML 里找像「章节正文页」的链接（最多 [max] 条）。
List<String> _chapterLinks(String html, String baseUrl, {int max = 3}) {
  final root = html_parser.parse(html);
  final base = Uri.tryParse(baseUrl);
  final out = <String>[];
  for (final a in root.querySelectorAll('a')) {
    if (out.length >= max) break;
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty || href.startsWith('javascript')) continue;
    final text = a.text.trim();
    Uri? abs;
    try {
      abs = base?.resolveUri(Uri.parse(href));
    } catch (_) {}
    if (abs == null || (abs.scheme != 'http' && abs.scheme != 'https')) {
      continue;
    }
    final u = abs.toString();
    final looksChapter = RegExp(r'第.{1,8}[章话节]').hasMatch(text) ||
        RegExp(r'/\d+(_\d+)?\.html?$').hasMatch(u) ||
        RegExp(r'chapter', caseSensitive: false).hasMatch(u);
    if (looksChapter && !out.contains(u)) out.add(u);
  }
  return out;
}

Future<void> _extract(String label, String chapterUrl) async {
  // ignore: avoid_print
  print('\n---------- $label ----------\n章节页: $chapterUrl');
  try {
    final res = await Net.get(
      chapterUrl,
      timeout: const Duration(seconds: 25),
      headers: const {'Accept': 'text/html,application/xhtml+xml,*/*'},
    );
    // ignore: avoid_print
    print('HTTP ${res.status}  bytes=${res.body.length}  finalUrl=${res.finalUrl}');
    if (res.status >= 400) {
      // ignore: avoid_print
      print('>> 失效，跳过');
      return;
    }
    final art = extractArticle(res.body);
    final q = art.quality;
    // ignore: avoid_print
    print('抽到: ${art.chars} 字  质量=${q.score}(${q.verdict})  '
        '容器=${art.containerHint}  试了 ${art.containersTried} 个容器  '
        '标题="${art.title}"');
    if (q.issues.isNotEmpty) {
      // ignore: avoid_print
      print('质检问题: ${q.issues.join(' / ')}');
    }
    final head =
        art.text.length > 200 ? art.text.substring(0, 200) : art.text;
    // ignore: avoid_print
    print('首 200 字:\n$head');
  } catch (e) {
    // ignore: avoid_print
    print('>> 抓取失败: $e');
  }
}

Future<void> _probe(String label, String seed, bool isChapter) async {
  // ignore: avoid_print
  print('\n========== 种子：$label ==========\nseed: $seed');
  String body;
  String finalUrl;
  try {
    final res = await Net.get(
      seed,
      timeout: const Duration(seconds: 25),
      headers: const {'Accept': 'text/html,application/xhtml+xml,*/*'},
    );
    // ignore: avoid_print
    print('种子页 HTTP ${res.status}  bytes=${res.body.length}');
    if (res.status >= 400) {
      // ignore: avoid_print
      print('>> 种子页失效，跳过本组');
      return;
    }
    body = res.body;
    finalUrl = res.finalUrl.isEmpty ? seed : res.finalUrl;
  } catch (e) {
    // ignore: avoid_print
    print('>> 种子页抓取失败: $e');
    return;
  }

  if (isChapter) {
    // 直接当章节页抽（不重复请求）
    final art = extractArticle(body);
    _printResult(art);
    return;
  }

  final links = _chapterLinks(body, finalUrl);
  if (links.isEmpty) {
    // ignore: avoid_print
    print('>> 种子里没找到章节链接，直接把种子当章节页抽');
    _printResult(extractArticle(body));
    return;
  }
  for (var i = 0; i < links.length; i++) {
    await _extract('$label · 第${i + 1}个章节链接', links[i]);
  }
}

void _printResult(ArticleResult art) {
  final q = art.quality;
  // ignore: avoid_print
  print('抽到: ${art.chars} 字  质量=${q.score}(${q.verdict})  '
      '容器=${art.containerHint}  试了 ${art.containersTried} 个容器  '
      '标题="${art.title}"');
  if (q.issues.isNotEmpty) {
    // ignore: avoid_print
    print('质检问题: ${q.issues.join(' / ')}');
  }
  final head = art.text.length > 200 ? art.text.substring(0, 200) : art.text;
  // ignore: avoid_print
  print('首 200 字:\n$head');
}

void main() {
  HttpOverrides.global = _Direct();
  test('实网：章节页 / 书页→章节页 → extractArticle 抽正文', () async {
    for (final s in _seeds) {
      await _probe(s.$1, s.$2, s.$3);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
