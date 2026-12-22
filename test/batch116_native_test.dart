// 批 116：笔趣阁 345 搜索与 AI 下载入口探测原生化（二进制解码、注入/回落、空书名 bug）。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/download_probe.dart';
import 'package:moyue_reader/assistant/tools/download_probe_native.dart';
import 'package:moyue_reader/data/biquge345_native.dart';
import 'package:moyue_reader/data/go_site_adapters.dart';
import 'package:moyue_reader/data/models.dart';

class _Bin {
  final BytesBuilder _b = BytesBuilder();

  void u8(int v) => _b.addByte(v & 0xff);

  void u32(int v) => _b.add([
    v & 0xff,
    (v >> 8) & 0xff,
    (v >> 16) & 0xff,
    (v >> 24) & 0xff,
  ]);

  void str(String s) {
    final u = utf8.encode(s);
    u32(u.length);
    _b.add(u);
  }

  void raw(List<int> v) => _b.add(v);

  Uint8List bytes() => _b.toBytes();
}

const String _searchHtml = '''
<html><head><title>搜索</title></head><body>
<ul class="search">
  <li class="fen">表头</li>
  <li><div class="name"><a href="/book/101/"><img src="cover.jpg"/></a>
      <a href="/book/101/">斗破 苍穹</a></div>
      <div class="zuo"><a>作者：天蚕</a></div>
      <div class="jie"><a>第10章 新</a></div></li>
  <li><div class="name"><a href="/book/101/">重复</a></div></li>
  <li><div class="name"><a href="/book/102/?x=1"> &nbsp; </a></div></li>
  <li><div class="name"><a href="/book/102/?x=1">第二本</a></div>
      <div class="zuo"><a> 作者乙 </a></div>
      <div class="jie"><a>第2章</a></div></li>
</ul></body></html>
''';

void main() {
  tearDown(() {
    Biquge345Native.debugSearchOverride = null;
    DownloadProbeNative.debugScanOverride = null;
  });

  group('笔趣阁 345 搜索原生化与回落', () {
    test('debugSearchOverride 映射为 Book（url 由 id 拼出）', () {
      final src = BookSource(name: '笔趣阁345', url: 'https://www.xbiquge345.com');
      Biquge345Native.debugSearchOverride = (html) {
        expect(html, 'RAW_SEARCH');
        return const [
          (id: '42', name: '原生书名', author: '作者A', latest: '第9章'),
        ];
      };
      final out = biquge345ParseSearch(src, 'RAW_SEARCH');
      expect(out.length, 1);
      expect(out.single.name, '原生书名');
      expect(out.single.author, '作者A');
      expect(out.single.lastChapter, '第9章');
      expect(out.single.bookUrl, 'https://www.xbiquge345.com/book/42/');
      expect(out.single.sourceUrl, 'https://www.xbiquge345.com');
    });

    test('原生返回空列表不回落；返回 null 回落 Dart 解析', () {
      final src = BookSource(name: '笔趣阁345', url: 'https://www.xbiquge345.com');
      Biquge345Native.debugSearchOverride = (_) => const [];
      expect(biquge345ParseSearch(src, _searchHtml), isEmpty);

      Biquge345Native.debugSearchOverride = (_) => null;
      final out = biquge345ParseSearch(src, _searchHtml);
      // 空书名（封面链接 / 空白）不再占 id，也不产出空卡。
      expect(out.map((e) => e.name).toList(), ['斗破 苍穹', '第二本']);
      expect(out[0].author, '作者：天蚕');
      expect(out[0].lastChapter, '第10章 新');
      expect(out[1].author, '作者乙');
      expect(out[1].lastChapter, '第2章');
      expect(out[1].bookUrl, 'https://www.xbiquge345.com/book/102/');
    });

    test('二进制解码正常/空列表/异常载荷', () {
      final b = _Bin()
        ..u32(2)
        ..str('7')
        ..str('书 & 😀')
        ..str('甲')
        ..str('最新')
        ..str('8')
        ..str('')
        ..str('')
        ..str('');
      final got = Biquge345Native.debugParseBytes(b.bytes())!;
      expect(got.length, 2);
      expect(got[0].id, '7');
      expect(got[0].name, '书 & 😀');
      expect(got[0].latest, '最新');
      expect(got[1].author, '');

      expect(Biquge345Native.debugParseBytes(Uint8List.fromList([0, 0, 0, 0])), isEmpty);
      // count 越界
      expect(Biquge345Native.debugParseBytes(Uint8List.fromList([2, 0, 0, 0])), isNull);
      // 截断字符串
      final trunc = _Bin()
        ..u32(1)
        ..u32(99);
      expect(Biquge345Native.debugParseBytes(trunc.bytes()), isNull);
      // 非法 UTF-8
      final badUtf = _Bin()
        ..u32(1)
        ..u32(1)
        ..raw([0xff])
        ..str('n')
        ..str('a')
        ..str('l');
      expect(Biquge345Native.debugParseBytes(badUtf.bytes()), isNull);
      // 尾字节
      final tail = _Bin()..u32(0)..u8(1);
      expect(Biquge345Native.debugParseBytes(tail.bytes()), isNull);
    });
  });

  group('下载入口探测原生化与回落', () {
    test('二进制解码 title/elements/forms 与异常载荷', () {
      final b = _Bin()
        ..str(' 页面 标题 ')
        ..u32(1)
        ..str('a')
        ..str('/a.txt')
        ..str('')
        ..u8(1)
        ..str('TXT下载')
        ..u32(1)
        ..str('/dl.php')
        ..str('post')
        ..str('打包下载');
      final got = DownloadProbeNative.debugParseBytes(b.bytes())!;
      expect(got.title, ' 页面 标题 ');
      expect(got.elements.single.tag, 'a');
      expect(got.elements.single.href, '/a.txt');
      expect(got.elements.single.hasDownload, isTrue);
      expect(got.elements.single.label, 'TXT下载');
      expect(got.forms.single.action, '/dl.php');
      expect(got.forms.single.method, 'post');
      expect(got.forms.single.said, '打包下载');

      // flag 非法
      final badFlag = _Bin()
        ..str('')
        ..u32(1)
        ..str('a')
        ..str('')
        ..str('')
        ..u8(2)
        ..str('')
        ..u32(0);
      expect(DownloadProbeNative.debugParseBytes(badFlag.bytes()), isNull);
      // elem_count 越界
      final huge = _Bin()
        ..str('')
        ..u32(100);
      expect(DownloadProbeNative.debugParseBytes(huge.bytes()), isNull);
      // 截断
      final trunc = _Bin()
        ..str('')
        ..u32(1)
        ..str('a');
      expect(DownloadProbeNative.debugParseBytes(trunc.bytes()), isNull);
      // 尾字节
      final tail = _Bin()
        ..str('')
        ..u32(0)
        ..u32(0)
        ..u8(9);
      expect(DownloadProbeNative.debugParseBytes(tail.bytes()), isNull);
    });

    test('原生扫描注入生效（title/URL 解析/去重排序共用 Dart 判定）', () {
      DownloadProbeNative.debugScanOverride = (html) {
        expect(html, 'RAW_PROBE');
        return (
          title: '原生标题',
          elements: [
            (
              tag: 'a',
              href: '/download.php',
              onclick: '',
              hasDownload: false,
              label: '下载',
            ),
            (
              tag: 'a',
              href: '/a.TXT?x=1',
              onclick: '',
              hasDownload: false,
              label: 'TXT',
            ),
            (
              tag: 'a',
              href: 'javascript:dl(1)',
              onclick: 'dl(1)',
              hasDownload: false,
              label: '下载本章',
            ),
          ],
          forms: [
            (action: '/dl.php', method: 'post', said: '打包下载'),
          ],
        );
      };
      final page = probeDownloadPage('RAW_PROBE', baseUrl: 'https://x.test/book/1');
      expect(page.title, '原生标题');
      expect(page.targets.map((e) => e.kind).toList(), ['txt', 'page', 'page', 'js']);
      expect(page.targets[0].url, 'https://x.test/a.TXT?x=1');
    });

    test('无原生库/override 返回 null 时走 DOM 回落且标题同次复用', () {
      final html = '''
<html><head><title> 资源 &amp; 下载\n 页 </title></head><body>
<a href="/a.txt">TXT下载</a>
<a href="/app/download/1">下载APP</a>
<a href="/download/1">下载</a>
<form action="/download.php" method="POST"><input value="1"><button>打包下载</button></form>
</body></html>''';
      final page = probeDownloadPage(html, baseUrl: 'https://x.test');
      expect(page.title, '资源 & 下载 页');
      expect(page.targets.map((e) => '${e.kind}:${e.label}').toList(), [
        'txt:TXT下载',
        'page:下载',
        'page:1打包下载',
      ]);
      expect(page.title, probePageTitle(html));
    });
  });
}