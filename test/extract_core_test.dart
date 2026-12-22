/// 抽取核心（`extractFromHtml`）针对真实镜像站的回归测试。
///
/// 这里用一份**按 biqugere.net 真实结构抓下来的章节页 fixture**，钉死「AI 为
/// 元尊这本书自造的 extract 工具」用的那套选择器（`.content` + strip script/style）
/// 确实能把正文抽出来、把导航/广告/脚本剃干净。离线可跑，不依赖网络。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/extract_core.dart';

void main() {
  final html = File('test/fixtures/biqugere_chapter.html').readAsStringSync();

  test('元尊章节页：.content + text 抽到正文，分段保留、广告/脚本剃净', () {
    final r = extractFromHtml(
      html,
      selector: '.content',
      attr: 'text',
      strip: const ['script', 'style'],
    );
    expect(r.matched, 1);
    expect(r.text, contains('灯火通明的内殿之中'));
    expect(r.text, contains('周元望着坐在身旁的周擎'));
    // 分段：三段正文应保留为多行
    expect(r.text.split('\n').length, greaterThanOrEqualTo(3));
    // 导航 / 广告 / 脚本不该混进正文
    expect(r.text, isNot(contains('首页')));
    expect(r.text, isNot(contains('下一章')));
    expect(r.text, isNot(contains('var ad')));
  });

  test('目录选择器 #list a + href + all：批量拿链接并解析为绝对地址', () {
    const tocHtml = '''
    <div id="list"><dl>
      <dd><a href="/biquge/75208/1.html">第一章 蟒雀吞龙</a></dd>
      <dd><a href="/biquge/75208/2.html">第二章 源纹</a></dd>
    </dl></div>''';
    final r = extractFromHtml(
      tocHtml,
      selector: '#list a',
      attr: 'href',
      all: true,
      baseUrl: 'http://www.biqugere.net/biquge/75208/',
    );
    expect(r.matched, 2);
    expect(r.text.split('\n'), [
      'http://www.biqugere.net/biquge/75208/1.html',
      'http://www.biqugere.net/biquge/75208/2.html',
    ]);
  });
}
