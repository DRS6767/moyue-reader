/// 离线复现 loadContent：把 tool/fixdump 里的真 HTML 喂给 App 的规则引擎，
/// 看 paras / chars 到底是多少。不联网，纯 fixture。
///
/// 运行:
///   flutter test test/pager_fixture.manual.dart --reporter expanded
///
/// 每个 host 跑三件事：
///   1. page_pager.findContentNextPage 在第一页上能不能认出「后半段」；
///   2. 当前 content 规则（tool/batch1_candidates.json）在第一页上的 paras/chars；
///   3. 候选规则（tool/pager_candidate_rules.json）在多页拼接后的 paras/chars。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import '../lib/assistant/search/content_pager.dart';
import '../lib/assistant/search/page_pager.dart';
import '../lib/data/rule_engine.dart';
import '../lib/data/rule_eval.dart';

/// host -> 页地址（第 1..N 页），用于同模板判定的 currentUrl。
final Map<String, List<String>> kPages = {
  'www.biqu5200.com': [
    'https://www.biqu5200.com/0/107/119756.html',
    'https://www.biqu5200.com/0/107/119756_2.html',
    'https://www.biqu5200.com/0/107/119756_3.html',
  ],
  'www.xiguaks.com': [
    'https://www.xiguaks.com/segment/260868/1.html',
    'https://www.xiguaks.com/segment/260868/1.html?page=2',
    'https://www.xiguaks.com/segment/260868/1.html?page=3',
  ],
  'm.qudushu.com': [
    'http://m.quduwx.net/html/1068261/138693767/',
    'http://m.quduwx.net/html/1068261/138693767_2/',
    'http://m.quduwx.net/html/1068261/138693767_3/',
  ],
  'm.wsskw.com': [
    'http://m.4020xs.com/read/137099/83321556.html',
    'http://m.4020xs.com/read/137099/83321556_2.html',
    'http://m.4020xs.com/read/137099/83321556_3.html',
  ],
  'www.fushubook.com': [
    'http://www.fushubook.com/furead/bthdhG/ctdhIbE.html',
    'http://www.fushubook.com/furead/bthdhG/ctdhIbE_2.html',
  ],
  'www.biqusk.com': ['http://www.biqusk.info/107_107585/42901769.html'],
  'www.biquw.com': ['http://www.ibiquw.org/book/166988/63961893.html'],
  'www.xs5200.com': ['http://www.sh5300.com/15_15649/43607446.html'],
  'www.yunxs.info': ['http://www.yunxs.la/canzhiling/36319730.html'],
  'www.weilaitianwang.com': [
    'http://www.weilaitianwang.cc/73_73821/58280811.html',
  ],
};

const List<String> kPlaceholders = [
  '作者大大正努力存稿中',
  '请关闭浏览器',
  '天才一秒记住本站地址',
  '最新网址',
  '一秒记住',
  '正在手打中',
  '本章未完',
  '欢迎收藏',
  'getCookie',
];

String _read(String p) {
  final f = File(p);
  return f.existsSync() ? f.readAsStringSync() : '';
}

/// 模拟 loadContent 的拼接：把每页 <body> 内 HTML 串起来（避免多份 <html>
/// 混在一起被解析器丢掉后几页）。
String _concatBodies(List<String> bodies) {
  final buf = StringBuffer();
  for (final b in bodies) {
    final doc = html_parser.parse(b);
    final body = doc.body;
    if (body == null) continue;
    buf.writeln(body.innerHtml);
    buf.writeln('<hr/>');
  }
  return buf.toString();
}

void main() {
  final cands =
      jsonDecode(_read('tool/batch1_candidates.json')) as Map<String, dynamic>;
  final proposals = File('tool/pager_fixed_sources.json').existsSync()
      ? jsonDecode(_read('tool/pager_fixed_sources.json'))
            as Map<String, dynamic>
      : <String, dynamic>{};

  for (final host in kPages.keys) {
    test(host, () async {
      final urls = kPages[host]!;
      final bodies = <String>[];
      for (var i = 0; i < urls.length; i++) {
        final h = _read('tool/fixdump/${host}_p${i + 1}.html');
        if (h.isEmpty) break;
        bodies.add(h);
      }
      if (bodies.isEmpty) {
        // ignore: avoid_print
        print('$host: 没有 fixture，跳过');
        return;
      }

      // 1) 翻页识别
      if (bodies.length > 1) {
        final next = findContentNextPage(bodies[0], currentUrl: urls[0]);
        // ignore: avoid_print
        print('$host  findContentNextPage -> ${next ?? "null"}');
      }

      // 1b) 复刻 loadContent 的循环：page_pager 认不出时退到 nextContentUrl，
      //     再由 chapterKey 保证「不出本章」。走不通的页码就是不该拼进来的页。
      final chainRule =
          ((proposals[host] as Map?)?['ruleContent'] as Map?)?['nextContentUrl']
              as String?;
      if (chainRule != null && chainRule.isNotEmpty) {
        final walk = <String>[urls[0]];
        var curUrl = urls[0];
        for (var i = 0; i < bodies.length - 1; i++) {
          var next = findContentNextPage(bodies[i], currentUrl: curUrl);
          if (next != null &&
              !samePageSeries(next, curUrl) &&
              !pageSaysMultiPage(bodies[i])) {
            next = null;
          }
          next ??= await nextSamePageUrl(
            bodies[i],
            currentUrl: curUrl,
            rule: chainRule,
          );
          if (next == null) break;
          final idx = urls.indexOf(next);
          // ignore: avoid_print
          print('$host  step${i + 1} -> $next  (fixture idx=${idx < 0 ? "无" : idx})');
          if (idx < 0) break;
          walk.add(next);
          curUrl = next;
        }
        // ignore: avoid_print
        print('$host  拼接页数=${walk.length}/${bodies.length}');
      }

      final src = cands[host] as Map<String, dynamic>?;
      final ruleContent = (src?['ruleContent'] as Map?) ?? {};
      final curRule = (ruleContent['content'] as String?) ?? '';
      final cleanTxt = (src?['cleanTxt'] as String?) ?? '';
      final cleanTag = (src?['cleanTag'] as String?) ?? '';
      final prop = (proposals[host] as Map?) ?? {};
      final propContent = (prop['ruleContent'] as Map?) ?? {};
      final newRule = (propContent['content'] as String?) ?? curRule;
      final newCleanTxt = (prop['cleanTxt'] as String?) ?? cleanTxt;
      final newCleanTag = (prop['cleanTag'] as String?) ?? cleanTag;

      Future<List<String>> run(String rule, String ct, String ctag,
          {bool merge = true}) async {
        final raw = merge ? _concatBodies(bodies) : bodies.first;
        final page = RuleDoc(raw: raw, baseUrl: urls.first);
        final html = await RuleEval.strOfDoc(rule, page);
        return RuleEngine.parseContent(html, page.doc,
            cleanTxt: ct, cleanTag: ctag);
      }

      Future<void> report(String label, List<String> paras) async {
        final chars = paras.fold<int>(0, (a, b) => a + b.length);
        final bad = <String>[
          for (final p in kPlaceholders)
            if (paras.any((l) => l.contains(p))) p,
        ];
        // ignore: avoid_print
        print('$host  [$label] paras=${paras.length} chars=$chars '
            'placeholder=$bad head="${paras.isEmpty ? "" : paras.first.substring(0, paras.first.length.clamp(0, 40))}"');
      }

      await report('before/当前规则', await run(curRule, cleanTxt, cleanTag));
      if (newRule != curRule ||
          newCleanTxt != cleanTxt ||
          newCleanTag != cleanTag) {
        await report('after/候选规则', await run(newRule, newCleanTxt, newCleanTag));
      }
    });
  }
}