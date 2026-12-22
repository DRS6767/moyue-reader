/// AI 助手 · 下载入口探测（`probe_downloads`）的纯解析单测 —— 不联网。
///
/// 覆盖用户反馈的那句「有些网站有下载按钮，AI 不会点」：
///  · 各种按钮形态（`/down/1.html`、`.txt` 直链、`javascript:`、`onclick`、表单）；
///  · 误报防护（「下载APP」「下载客户端」「全本阅读」不能被当成书籍下载）；
///  · 工具层：`probe_downloads` 传 `html` 时不联网，且挂在 `WebTools.fetch()` 里。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/download_probe.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/tools/web_tools.dart';

void main() {
  const base = 'https://book.test/read/1.html';

  group('findDownloadTargets · 认得出下载入口', () {
    test('相对路径的 TXT 直链 → kind=txt，补成绝对地址', () {
      const html = '''
<html><body>
<h1>第一章</h1>
<a href="/files/123.txt">TXT下载</a>
</body></html>
''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 1);
      expect(t.single.kind, 'txt');
      expect(t.single.url, 'https://book.test/files/123.txt');
      expect(t.single.label, 'TXT下载');
      expect(t.single.usable, isTrue);
    });

    test('「下载」指向中间页 → kind=page', () {
      const html = '<a href="/down/12345.html">下载</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'page');
      expect(t.single.url, 'https://book.test/down/12345.html');
    });

    test('「全本下载 / 下载本章」这类文字也算入口', () {
      const html = '<a href="/down/all/9.html">全本下载</a>'
          '<a href="/down/this/9.html">下载本章</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 2);
      expect(t.every((e) => e.kind == 'page'), isTrue);
    });

    test('javascript:download(...) → kind=js 且没有 url', () {
      const html = r'''<a href="javascript:download(123)">下载</a>''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'js');
      expect(t.single.url, isEmpty);
      expect(t.single.usable, isFalse);
      expect(t.single.note, contains('直链'));
    });

    test('onclick 触发、href 是 # → kind=js', () {
      const html = '<a href="#" onclick="download(\'9\')">点此下载</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'js');
      expect(t.single.url, isEmpty);
    });

    test('带 download 属性的链接（文字里没有「下载」）也算', () {
      const html = '<a href="/get/9" download>全书</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 1);
      expect(t.single.kind, 'page');
      expect(t.single.url, 'https://book.test/get/9');
    });

    test('光秃秃的 .epub 直链（没有按钮文字）也认', () {
      const html = '<a href="books/9.epub"></a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'epub');
      expect(t.single.url, 'https://book.test/read/books/9.epub');
      expect(t.single.label, isNotEmpty);
    });

    test('纯图标的下载按钮从 img alt 取文字', () {
      const html = '<a href="/d/9.html"><img alt="下载TXT"></a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.label, contains('下载'));
      expect(t.single.kind, 'page');
    });

    test('POST 下载表单 → kind=page，并注明提交不了', () {
      const html = '''
<form method="post" action="/dl.php">
  <input type="hidden" name="id" value="9">
  <input type="submit" value="全本下载">
</form>
''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 1);
      expect(t.single.kind, 'page');
      expect(t.single.url, 'https://book.test/dl.php');
      expect(t.single.note, contains('POST'));
    });

    test('同类入口去重，且 TXT 直链排在 js 前面', () {
      const html = '''
<a href="javascript:download(1)">下载</a>
<a href="/a.txt">下载</a>
<a href="/a.txt">下载</a>
''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 2);
      expect(t.first.kind, 'txt');
      expect(t.last.kind, 'js');
    });

    test('空页面 / 没有下载按钮的正文页 → 空列表', () {
      expect(findDownloadTargets('', baseUrl: base), isEmpty);
      const html = '<div id="content"><p>正文一段。</p><p>又一段。</p></div>';
      expect(findDownloadTargets(html, baseUrl: base), isEmpty);
    });
  });

  group('findDownloadTargets · 误报防护', () {
    test('「下载APP」/「下载客户端」不算书籍下载', () {
      const html = '''
<a href="/app">下载APP</a>
<a href="/client/">下载客户端</a>
<a href="/down/app.html">下载手机版</a>
<a href="/static/novel.apk">下载安卓版</a>
''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t, isEmpty);
    });

    test('「全本阅读」这类读者入口不算下载', () {
      const html = '<a href="/book/9/">全本阅读</a><a href="/offline">离线缓存</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t, isEmpty);
    });

    test('正文里的广告文字「请下载APP阅读」不产生入口', () {
      const html = '''
<div id="content">
  <p>本章未完，请下载APP阅读后续章节。</p>
  <p>请记住本站域名 book.test</p>
</div>
<footer><a href="/app/">APP下载</a></footer>
''';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t, isEmpty);
    });
  });

  group('probe_downloads 工具', () {
    test('挂在 WebTools.fetch() 里，名字与 schema 合法', () {
      final tools = WebTools.fetch();
      final names = tools.map((t) => t.name).toList();
      expect(names, contains('web_fetch'));
      expect(names, contains('probe_downloads'));
      final probe = tools.firstWhere((t) => t.name == 'probe_downloads');
      expect(probe.parametersSchema['type'], 'object');
      expect((probe.parametersSchema['required'] as List), contains('url'));
      expect(probe.destructive, isFalse);
      expect(RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(probe.name), isTrue);
    });

    test('传 html 时不联网，直接列出入口', () async {
      final probe = DownloadProbeTools.all().single;
      const html = '<title>第九本书</title>'
          '<a href="/files/9.txt">TXT下载</a>'
          '<a href="javascript:download(9)">下载</a>';
      final r = await probe.run(
        ToolArgs({'url': 'https://book.test/read/9.html', 'html': html}),
      );
      expect(r.ok, isTrue);
      expect(r.message, contains('第九本书'));
      expect(r.message, contains('https://book.test/files/9.txt'));
      expect(r.message, contains('js'));
      expect(r.data!['count'], 2);
      expect((r.data!['targets'] as List).length, 2);
    });

    test('没有下载入口时如实说「没有」，不编造', () async {
      final probe = DownloadProbeTools.all().single;
      final r = await probe.run(
        ToolArgs({
          'url': 'https://book.test/read/9.html',
          'html': '<div id="content"><p>正文就在这一页。</p></div>',
        }),
      );
      expect(r.ok, isTrue);
      expect(r.message, contains('没有'));
      expect(r.data!['count'], 0);
    });

    test('地址本身就是 txt 文件 → 说明不用再找入口', () async {
      final probe = DownloadProbeTools.all().single;
      final r = await probe.run(
        ToolArgs({
          'url': 'https://book.test/files/9.txt',
          'html': '第一章 开始\n正文正文正文……',
        }),
      );
      expect(r.ok, isTrue);
      expect(r.message, contains('web_fetch'));
      expect(r.data!['file'], isTrue);
    });
  });
}
