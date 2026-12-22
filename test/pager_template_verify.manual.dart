/// 手工验收：正文分页（「下一章 = 同章后半段」型笔趣阁模板）修复效果。
///
/// 运行（需要联网，强制直连）：
///   flutter test test/pager_template_verify.manual.dart --reporter expanded --timeout 600s
///
/// 对每个站：search → toc → 在目录里找**一个确实被拆页的章节**（正文带
/// `第(1/N)页` 标记、N>1），然后
///   · before = 只抓第一页（旧行为）；
///   · after  = 用 findContentNextPage 循环拼页（新行为）。
/// 正文抽取按这些站真实书源的 `font_max` 容器（`article.font_max` +
/// 去掉 `第(1/3)页` 行），打印 chars/paras/首段，确认 after 明显 > before。
///
/// 为什么不固定取「目录第一条」：很多站目录第一条是公告/最新章节（未拆页），
/// 拆页发生在正文较长的章里。验收要复现「分页只抓第一页」这个 bug，就必须
/// 选真正拆页的章，否则测不到。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/search/page_pager.dart';

class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 12);
}

const String kTitle = '诡秘之主';
const List<String> kHosts = [
  'www.biqu5200.com',
  'www.tshu8.com',
  'www.hunhun.cc',
  'www.zzdushu.com',
  'www.dtxsw.com',
  'www.ygzww.com',
  'www.kuuai.com',
  'www.7kbook.com',
  'www.xsabc.com',
];

Future<String?> _get(String url) async {
  try {
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set('User-Agent',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36');
    req.followRedirects = true;
    final res = await req.close();
    if (res.statusCode < 200 || res.statusCode >= 300) return null;
    final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
    client.close();
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return latin1.decode(bytes, allowInvalid: true);
    }
  } catch (_) {
    return null;
  }
}

/// 仿真实书源：取 `class="font_max"` 的 <article>,<div> 内容，<br>→换行，
/// 去标签，去掉 `第(1/3)页` 标记行，切段。
final _fontMaxOpen = RegExp(
    r'''<(article|div)\b[^>]*class="[^"]*font_max[^"]*"[^>]*>''',
    caseSensitive: false);
const int _maxInner = 12000;

List<String> _bodyLines(String html) {
  final m = _fontMaxOpen.firstMatch(html);
  if (m == null) return const [];
  var inner = html.substring(m.end);
  // 截到下一个 </article> / </div>（粗略即可，够剪样本用）
  final end = inner.indexOf('</article>');
  final end2 = inner.indexOf('</div>');
  final cut = [if (end >= 0) end, if (end2 >= 0) end2];
  if (cut.isNotEmpty) {
    cut.sort();
    inner = inner.substring(0, cut.first);
  }
  if (inner.length > _maxInner) inner = inner.substring(0, _maxInner);
  inner = inner
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<(script|style)[^>]*>.*?</\1>',
          caseSensitive: false, dotAll: true), '')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll(RegExp(r'第\s*[\(（]?\s*\d+\s*/\s*\d+\s*[\)）]?\s*页'), '');
  return inner
      .split(RegExp(r'\n+'))
      .map((s) => s.replaceAll('\u00a0', ' ').trim())
      .where((s) => s.isNotEmpty)
      .toList();
}

String _joined(List<String> paras) => paras.join('\n');

final _tocRe = RegExp(r'href="([^"]*?/\d+/\d+/)"');
final _chapRe = RegExp(r'href="([^"]*?/\d+/\d+/\d+\.html)"');

void main() {
  HttpOverrides.global = _Direct();

  test('正文分页模板修复验收', () async {
    for (final host in kHosts) {
      // 找到能通的 base（http/https）
      String? base;
      String? search;
      for (final scheme in const ['https://', 'http://']) {
        final b = '$scheme$host';
        final s =
            await _get('$b/search.php?q=${Uri.encodeQueryComponent(kTitle)}');
        if (s != null && _tocRe.hasMatch(s)) {
          base = b;
          search = s;
          break;
        }
      }
      if (base == null || search == null) {
        // ignore: avoid_print
        print('## $host  [搜索链路未验证]（search/toc 入口抓不到）');
        continue;
      }
      final tocUrl = _tocRe.firstMatch(search)!.group(1)!;
      final tocHtml = await _get(Uri.parse(base).resolve(tocUrl).toString());
      if (tocHtml == null) {
        // ignore: avoid_print
        print('## $host  [目录抓取失败]');
        continue;
      }
      final chapRels = _chapRe
          .allMatches(tocHtml)
          .map((m) => m.group(1)!)
          .toSet()
          .toList();

      // 在目录里找**真正被拆页**的章节（正文含 第(x/y)页 且 y>1），
      // 取「首页正文最长」的那一个作为样本 —— 长章更能体现「只抓第一页
      // 会丢多少」，也避免恰好抽到一条很短的公告章。
      String? pickedRel;
      String? p1;
      var bestLen = -1;
      for (final rel in chapRels.take(12)) {
        final u = Uri.parse(base).resolve(rel).toString();
        final h = await _get(u);
        if (h == null) continue;
        final flag =
            RegExp(r'第\s*[\(（]?\s*\d+\s*/\s*(\d+)\s*[\)）]?\s*页')
                .firstMatch(h);
        final total = int.tryParse(flag?.group(1) ?? '') ?? 0;
        if (total > 1 && findContentNextPage(h, currentUrl: u) != null) {
          final len = _joined(_bodyLines(h)).length;
          if (len > bestLen) {
            bestLen = len;
            pickedRel = u;
            p1 = h;
          }
        }
      }
      if (pickedRel == null || p1 == null) {
        // 该站这本书没有拆页章：不算 bug，照实报。
        // ignore: avoid_print
        print('## $host  [未找到拆页章节]（该书样本全部整章一页，无分页可验）');
        continue;
      }

      // before：只第一页
      final beforeParas = _bodyLines(p1);
      // after：循环拼页
      final allParas = <String>[...beforeParas];
      var body = p1;
      var pageUrl = pickedRel;
      var pages = 1;
      for (var i = 0; i < 8; i++) {
        final next = findContentNextPage(body, currentUrl: pageUrl);
        if (next == null || next.isEmpty) break;
        final r2 = await _get(next);
        if (r2 == null) break;
        allParas.addAll(_bodyLines(r2));
        body = r2;
        pageUrl = next;
        pages++;
      }
      final beforeChars = _joined(beforeParas).length;
      final afterChars = _joined(allParas).length;
      final head = allParas.isEmpty
          ? ''
          : allParas.first.replaceAll('\n', ' ').trim();
      final headShow = head.length <= 26 ? head : head.substring(0, 26);
      // ignore: avoid_print
      print('## $host  pages=$pages  before=$beforeChars  after=$afterChars  '
          'paras=${allParas.length}  首段="$headShow"');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
