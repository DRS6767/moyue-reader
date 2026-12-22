/// `fetch_txt_book` / `parseBytes` / `findDownloadTargets` 的单测 —— 不联网。
///
/// 覆盖用户反馈的那句「网页有 TXT下载 按钮，AI 不会按，下载并导入」：
///  · 纯函数 [findDownloadTargets] 对三种典型 HTML 的判定；
///  · [parseBytes] 用内存字节走完整解析链路（3 章假 TXT）；
///  · 工具层 `fetch_txt_book` 的「拿不到入口」失败文案。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/download_probe.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/tools/txt_fetch_tool.dart';
import 'package:moyue_reader/data/importer.dart';

void main() {
  const base = 'https://book.test/book/8.html';

  group('findDownloadTargets · 三种典型 HTML', () {
    test('<a href="x.txt" download>TXT下载</a> → kind=txt，补绝对地址', () {
      const html = '<a href="x.txt" download>TXT下载</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.length, 1);
      expect(t.single.kind, 'txt');
      expect(t.single.url, 'https://book.test/book/x.txt');
      expect(t.single.usable, isTrue);
    });

    test('<a onclick="download(8)">全本下载</a> → kind=js，拿不到 url', () {
      const html = '<a href="#" onclick="download(8)">全本下载</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'js');
      expect(t.single.url, isEmpty);
      expect(t.single.usable, isFalse);
    });

    test('无下载入口 → 空列表', () {
      const html = '<div id="content"><p>正文一段。</p><p>又一段。</p></div>';
      expect(findDownloadTargets(html, baseUrl: base), isEmpty);
    });

    // 用户报的原案：下载栏写成 `下载：( <a href="/modules/article/txtarticle.php?id=8">TXT</a>, CHM )`。
    // 链接文字只有格式名「TXT」，地址是 .php 接口 —— 旧判据（只认「下载」字样 / .txt 后缀）
    // 完全看不见它，于是「页面明明有 TXT 下载按钮，应用不会按」。
    test('下载栏里只有一个「TXT」的链接 → kind=txt（老站 txtarticle.php）', () {
      const html = '<p>下&nbsp;载：( <a href="/modules/article/txtarticle.php?id=8">TXT</a>,'
          'CHM,UMD,JAR,APK,HTML )</p>';
      final t = findDownloadTargets(html, baseUrl: 'https://xiaoxiaoshuo8.com/0_8/');
      expect(t.length, 1);
      expect(t.single.kind, 'txt');
      expect(t.single.label, 'TXT');
      expect(t.single.url,
          'https://xiaoxiaoshuo8.com/modules/article/txtarticle.php?id=8');
    });

    test('文字是「TXT」但地址普通 → 认得出来，但降级为 page（不自动当直链）', () {
      const html = '<a href="/download/8.html">TXT</a>';
      final t = findDownloadTargets(html, baseUrl: base);
      expect(t.single.kind, 'page');
    });

    test('回归：普通导航链接（关于我们 / 目录）不会被当成下载入口', () {
      const html = '<a href="/about.html">关于我们</a>'
          '<a href="/list/">目录</a>'
          '<a href="/book/8.html">书籍详情</a>';
      expect(findDownloadTargets(html, baseUrl: base), isEmpty);
    });
  });

  group('parseBytes · 内存字节 → 章节', () {
    test('3 章 UTF-8 假 TXT 解析出 3 章', () async {
      // 和抓取器写 TXT 的排版一致：章名独立一行 + 空行 + 几百字正文 + 空行。
      String body(int i) => List.generate(
        6,
        (j) =>
            '这是第$i章的第$j段正文。他抬手挡住风声，脚下的石阶湿得发亮，'
            '远处有人在唤他的名字，青石巷子尽头那盏灯忽然亮了又暗下去。',
      ).join('\n');
      final text = '''
测试之书
墨月

第一章 开端

${body(1)}

第二章 发展

${body(2)}

第三章 结局

${body(3)}
''';
      final bytes = Uint8List.fromList(utf8.encode(text));
      final book = await parseBytes(bytes, 'book.txt');
      expect(book.chapterNames.length, 3);
      expect(book.chapterNames.first, contains('第一章'));
    });
  });

  group('fetch_txt_book 工具', () {
    test('名字 / schema 合法，且已注册进 TxtFetchTools', () {
      final tools = TxtFetchTools.all();
      final names = tools.map((t) => t.name).toList();
      expect(names, contains('fetch_txt_book'));
      final tool = tools.firstWhere((t) => t.name == 'fetch_txt_book');
      expect(tool.parametersSchema['type'], 'object');
      expect((tool.parametersSchema['required'] as List), contains('url'));
      expect(tool.destructive, isFalse);
    });

    test('空地址 → 可读失败文案', () async {
      final tool = TxtFetchTools.all().single;
      final r = await tool.run(const ToolArgs({'url': ''}));
      expect(r.ok, isFalse);
      expect(r.message, contains('哪本书'));
    });
  });

  group('界面直调入口（设置页「网页下载 TXT」用）', () {
    test('fetchFromPage 与工具同一条链：空地址给同一句失败文案', () async {
      final r = await TxtFetchTools.fetchFromPage('');
      expect(r.ok, isFalse);
      expect(r.message, contains('哪本书'));
    });

    test('probeTxtPage 空地址 → failed，且不发起网络请求', () async {
      final p = await probeTxtPage('   ');
      expect(p.failed, isTrue);
      expect(p.error, contains('空'));
      expect(p.hasTxt, isFalse);
    });

    test('TxtFetchProbe 取 txtUrl：跳过 page/js，只认 txt', () {
      const p = TxtFetchProbe(
        url: 'https://book.test/8.html',
        pageTitle: '某书',
        targets: [
          DownloadTarget(url: '', label: '全本下载', kind: 'js'),
          DownloadTarget(url: 'https://book.test/go', label: '下载', kind: 'page'),
          DownloadTarget(url: 'https://book.test/8.txt', label: 'TXT下载', kind: 'txt'),
        ],
      );
      expect(p.hasTxt, isTrue);
      expect(p.txtUrl, 'https://book.test/8.txt');
      expect(p.blocked, isFalse);
    });

    test('TxtFetchProbe 只有 js/page → blocked 为真、没有 txtUrl', () {
      const p = TxtFetchProbe(
        url: 'https://book.test/8.html',
        pageTitle: '某书',
        targets: [
          DownloadTarget(url: '', label: '全本下载', kind: 'js'),
          DownloadTarget(url: 'https://book.test/go', label: '下载', kind: 'page'),
        ],
      );
      expect(p.hasTxt, isFalse);
      expect(p.txtUrl, isNull);
      expect(p.blocked, isTrue);
    });
  });
}
