// 「逐章核对 → 不合格 → 回详情页按章序重定位 → 再抓再核」的端到端回归。
//
// 全离线：本地起一个 loopback HTTP 服务当「站」，跑**真正的** `scrape_book` 工具。
// 这是唯一能钉住这两件事的测法：
//   1. 空壳页（「正在为您转码……」）必须被判不合格，**不能**写成正文；
//   2. 不合格时要重新读一次目录页、按章序号重取地址，并且新地址**不受**
//      「旧路径形状」判据的拦截（站方改版后 `/c/3.html` → `/c/3-fixed.html`，
//      形状变了，旧实现会在这里静默失败 —— 表现就是「每卷进几章就停」）。
//
// 同时钉两条「不该发生」：正常章不许被多抓一次；不许因为补抓而把全本判失败。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/tools/scrape_tools.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;

/// 14 段、约 700 字。每段内容不同（抽取器会把完全重复的段落当水印剃掉）。
String _bodyHtml() => [
  for (var i = 0; i < 14; i++)
    '<p>第$i段：风从窗缝里钻进来，他把手里那封信折好，塞进了口袋，'
        '然后抬头看了一眼还算亮着的天，什么也没说。</p>',
].join();

String _chapterPage(String title) => '''
<html><head><title>${title}_测试书_示例站</title></head><body>
<div class="bookname"><h1>$title</h1></div>
<div id="content">${_bodyHtml()}</div>
<div class="page"><a href="/book/1/index.html">目录</a></div>
</body></html>''';

/// 空壳页：只有标题和一句「正在为您转码……」（实测 `molinxs.me` 的形态）。
String _shellPage(String title) => '''
<html><head><title>$title</title></head><body>
<div id="content"><p>$title</p><p>正在为您转码……</p><p>本站系基于互联网搜索引擎技术提供检索服务。</p></div>
</body></html>''';

/// 目录页。第 3 章第一次给**坏地址**，之后给修好的地址。
String _tocPage({required bool fixed}) => '''
<html><head><title>示例书 目录</title></head><body>
<div id="list"><dl>
  <dd><a href="/c/1.html">第1章 开头</a></dd>
  <dd><a href="/c/2.html">第2章 起风</a></dd>
  <dd><a href="/c/3${fixed ? '-fixed' : ''}.html">第3章 空壳</a></dd>
  <dd><a href="/c/4.html">第4章 转弯</a></dd>
  <dd><a href="/c/5.html">第5章 收尾</a></dd>
</dl></div>
</body></html>''';

void main() {
  late HttpServer server;
  late String base;
  var tocReads = 0;
  final hits = <String, int>{};

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final path = req.uri.path;
      hits[path] = (hits[path] ?? 0) + 1;
      String html;
      if (path == '/book/1/index.html') {
        tocReads++; // 第一次给坏地址，之后给修好的 —— 模拟站点改过章节链接
        html = _tocPage(fixed: tocReads > 1);
      } else if (path == '/c/3.html') {
        html = _shellPage('第3章 空壳');
      } else if (RegExp(r'^/c/[1-5](-fixed)?\.html$').hasMatch(path)) {
        final n = RegExp(r'[0-9]').firstMatch(path)!.group(0)!;
        html = _chapterPage('第$n章');
      } else {
        html = '<html><body>404</body></html>';
      }
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(html);
      await req.response.close();
    });

    final dir = Directory.systemTemp.createTempSync('scrape_refind_');
    m.app = AppState();
    m.sources = SourceRepo();
    await m.app.init(dir);
  });

  tearDownAll(() async => server.close(force: true));

  test('空壳章 → 判不合格 → 回目录页按章序重定位 → 抓到完整正文', () async {
    final tool = ScrapeTools.all().firstWhere((t) => t.name == 'scrape_book');
    final progress = <String>[];
    final r = await tool.run(
      ToolArgs(
        {
          'toc_url': '$base/book/1/index.html',
          'max_chapters': 5,
          'skip_compare': true,
          'restart': true,
          'title': '回归本地书',
        },
        onProgress: progress.add,
      ),
    );
    final pass = progress.where((p) => p.contains('核对通过')).toList();
    final bad = progress.where((p) => p.contains('回详情页重新定位')).toList();
    final refind = progress.where((p) => p.contains('已按目录第')).toList();

    // ① 5 章全部核对通过（含被补抓的第 3 章）。
    expect(pass.length, 5, reason: '每章都要有一条「核对通过」：$progress');
    expect(pass.first, contains('第 1 章核对通过'));
    expect(pass.last, contains('第 5 章核对通过'));
    // ② 第 3 章确实被判不合格并走了重定位。
    expect(bad.length, 1);
    expect(bad.first, contains('第 3 章正文不合格'));
    expect(refind.length, 1);
    expect(refind.first, contains('/c/3-fixed.html'));
    // ③ 目录页被重新读了；新地址被真的抓了。
    expect(tocReads, 2, reason: '不合格时必须重新读目录页拿权威地址');
    expect(hits['/c/3-fixed.html'], 1);
    // ④ 正常章一次不多抓（补抓不传染）。
    expect(hits['/c/1.html'], 1);
    expect(hits['/c/4.html'], 1);
    // ⑤ 抓取侧全成功（入库那一步在测试环境里没有本地书目录，允许失败）。
    expect(r.data?['badChapters'], isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}