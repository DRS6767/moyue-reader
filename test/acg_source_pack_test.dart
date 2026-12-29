/// 实测入库的刺猬猫/SF书源：锁定入库字段、分页合并与正文分段，防止资产重建丢失。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/source_bin.dart';

void main() {
  test('内置索引保留落秋小说网和25中文网，规则按实网页面锁定', () {
    final decoded = decodeSourcesBin(File('assets/sources_bin.bin').readAsBytesSync());
    expect(decoded, isNotNull);
    const expected = <String, String>{
      'http://www.luoqiu8.cc': '落秋小说网',
      'https://www.i25zw.com': '25中文网',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '两条实测源应各保留一条');
    final byUrl = {for (final s in found) s.url: s};
    for (final e in expected.entries) {
      final s = byUrl[e.key];
      expect(s, isNotNull, reason: '内置索引缺少 ${e.key}');
      expect(s!.name, e.value);
      expect(s.group, '实测新增 · 刺猬猫/SF');
      expect(s.enabled, isTrue);
      expect(s.canSearch, isTrue);
      expect(s.searchUrl, contains('{{key}}'));
      expect(s.comment, contains('2026-12-28'));
      expect(s.userAgent, contains('Windows NT 10.0'), reason: '两站规则均按桌面页验证，不能回退到移动页');
      for (final field in ['chapterList', 'chapterName', 'chapterUrl']) {
        expect(s.ruleToc[field]?.trim(), isNotEmpty, reason: '${e.key} ruleToc.$field');
      }
    }
    final luo = byUrl['http://www.luoqiu8.cc']!;
    expect(luo.goSite, isEmpty, reason: '验证的是通用规则，不能误走专用适配器');
    expect(luo.searchUrl, 'http://www.luoqiu8.cc/search0c.html?searchkey={{key}}');
    expect(luo.ruleSearch['bookList'], 'article#main div.item');
    expect(luo.ruleSearch['name'], 'dl dt a@text');
    expect(luo.ruleSearch['author'], 'div.btm a@text');
    expect(luo.ruleSearch['bookUrl'], 'dl dt a@href');
    expect(luo.ruleSearch['intro'], isEmpty, reason: '搜索页简介是站方SEO模板，规则不绑定；实际App兜底仍可能展示');
    expect(luo.ruleBookInfo['name'], 'h1@text');
    expect(luo.ruleBookInfo['intro'], isEmpty, reason: '详情页简介是站方SEO模板，封面是占位图；实际App兜底会展示，不应当真实简介');
    expect(luo.ruleToc['chapterList'], 'div#list dl a:nth-child(n+12)');
    expect(luo.ruleToc['chapterName'], 'text');
    expect(luo.ruleToc['chapterUrl'], 'href');
    expect(luo.ruleContent['content'], r'#booktxt@html##^\s*<p>\s*第[0-9零〇一二三四五六七八九十百千万两]+[章节回卷][^<]{0,140}</p>');
    expect(luo.ruleContent['nextContentUrl'], 'a#next_url@href');
    final sf = byUrl['https://www.i25zw.com']!;
    expect(sf.goSite, isEmpty);
    expect(sf.searchUrl, 'https://www.i25zw.com/search.html?searchkey={{key}}');
    expect(sf.ruleSearch['bookList'], '#alistbox');
    expect(sf.ruleSearch['name'], 'div.title h2 a@text');
    expect(sf.ruleSearch['author'], r'div.title span@text##^\s*作者[：:]\s*');
    expect(sf.ruleSearch['bookUrl'], 'div.title h2 a@href');
    expect(sf.ruleSearch['coverUrl'], 'div.pic img@src');
    expect(sf.ruleBookInfo['name'], '#info h1@text');
    expect(sf.ruleBookInfo['author'], '#info > p:nth-child(2) a@text');
    expect(sf.ruleBookInfo['intro'], r'#intro .introtxt@text##^\s*简介[：:]\s*##^关于[^：:]{1,30}[：:]\s*');
    expect(sf.ruleToc['chapterList'], '#list dl dd:nth-child(n+15):nth-child(-n+1375) a');
    expect(sf.ruleToc['chapterName'], 'text');
    expect(sf.ruleToc['chapterUrl'], 'href');
    expect(sf.ruleContent['content'], '#content p@html', reason: '必须按p保留自然段，不能用会把全章压成一段的p@text');
  });

  test('内置索引保留本轮4条刺猬猫/SF源，规则与目录分页方式锁定', () {
    final decoded = decodeSourcesBin(File('assets/sources_bin.bin').readAsBytesSync());
    expect(decoded, isNotNull);
    const expected = <String, String>{
      'https://www.ttshu8.net': '天天书吧',
      'https://www.ttshuba.cc': '天天书吧（备用）',
      'https://www.qsyj.net': '就爱谈小说网',
      'https://aiquxs8.com': '爱去小说网',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '四条实测源应各保留一条');
    final byUrl = {for (final s in found) s.url: s};
    for (final e in expected.entries) {
      final s = byUrl[e.key]!;
      expect(s.name, e.value);
      expect(s.group, '实测新增 · 刺猬猫/SF');
      expect(s.enabled, isTrue);
      expect(s.canSearch, isTrue);
      expect(s.goSite, isEmpty, reason: '验证的是通用规则，不能误走专用适配器');
      expect(s.comment, contains('2026-12-29'));
      expect(s.userAgent, contains('Windows NT 10.0'));
      for (final field in ['chapterList', 'chapterName', 'chapterUrl']) {
        expect(s.ruleToc[field]?.trim(), isNotEmpty, reason: '${e.key} ruleToc.$field');
      }
      expect(s.ruleContent['content']?.trim(), isNotEmpty);
      expect(s.ruleContent['nextContentUrl'] ?? '', isEmpty,
          reason: '${e.key} 的下一章链接指向新章，不能配 nextContentUrl 防跨章串文');
    }
    expect(decoded!.where((s) => s.url == 'http://www.ttshu8.org'), isEmpty,
        reason: '旧禁用 ttshu8.org 已由 ttshu8.net 替换');
    expect(decoded!.where((s) => s.url == 'http://www.bbqsk.info'), isEmpty,
        reason: 'bbqsk.info 在 App 的 Dart 网络栈下被 Cloudflare 拦截，未通过验收不入库');

    final t1 = byUrl['https://www.ttshu8.net']!;
    expect(t1.searchUrl, 'https://www.ttshu8.net/search.html,{"method":"POST","body":"searchkey={{key}}"}');
    expect(t1.ruleToc['chapterList'], 'dl@dd:nth-child(n+15)');
    expect(t1.ruleContent['content'], '#content p@html');

    final q = byUrl['https://www.qsyj.net']!;
    expect(q.searchUrl, contains('{{keyGBK}}'));
    expect(q.ruleToc['chapterList'], 'css:dl.panel-chapterlist dd.col-md-3');
    expect(q.ruleContent['content'], '#bnovel1@html');
    expect(q.cleanTag, 'script');
    expect(q.cleanTxt, contains('退出阅读模式'));

    final a = byUrl['https://aiquxs8.com']!;
    expect(a.ruleBookInfo['tocUrl'], "a[href*='mulu']@href",
        reason: '详情页只有部分章，必须走独立目录页才能拿全1360章');
    expect(a.ruleToc['chapterList'], 'css:div.grid a[href]');
    expect(a.ruleContent['content'], '#novel-content p@html');
  });
}
