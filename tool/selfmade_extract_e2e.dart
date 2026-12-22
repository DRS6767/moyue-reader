/// 端到端验收：用「AI 自造的工具」真扒一本主流平台付费书，产出完整 TXT。
///
/// 【这条脚本复用的是 App 里的真实链路，不是另起炉灶】
///   · 网络层：`package:moyue_reader/data/net.dart` 的 `Net.get`
///     —— 和 `_ExtractTool.run` / `web_fetch` / `scrape_book` 用的是同一层
///     （同样 UA、GBK/GB18030 解码、HTTPS→HTTP 回退）。
///   · 抽取层：`package:moyue_reader/assistant/tools/extract_core.dart` 的
///     `extractFromHtml` —— 就是 AI 通过 `tool_patch` 造出 `extract` 工具后，
///     那条工具运行时会调的函数本体。这里直接调它，等于「调用 AI 造的工具」。
///
/// 【AI 会怎么调这几个工具（别的 AI 照此即可复现）】
///   1) web_fetch / Net.get 打开 search.php 看结构 → 认出书籍详情链接；
///   2) tool_patch add_extract 造两条工具：
///        toc_links：url=详情页, selector="#list a", attr=href, all=true
///        chapter  ：url=章节页, selector=".content", attr=text, strip=[script,style]
///   3) 循环调用 chapter 工具，把每章正文抽下来；
///   4) 拼成 TXT（App 里等价的落盘是 saveLocalBook / importLocalFile）。
///
/// 运行：dart run tool/selfmade_extract_e2e.dart            （全量）
///       CAP=20 dart run tool/selfmade_extract_e2e.dart     （冒烟，只跑前 20 章）
library;

import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/assistant/tools/extract_core.dart' show extractFromHtml;
import 'package:moyue_reader/data/net.dart';

const String ua =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

const String kSearch = 'http://www.biqugere.net/modules/article/search.php?searchkey=';
final StringBuffer _sb = StringBuffer();

void log(String s) {
  _sb.writeln(s);
  File('tool/_probe_tmp/selftool_run.log').writeAsStringSync(_sb.toString());
}

Future<FetchResult?> get(String url) async {
  for (var i = 0; i < 4; i++) {
    try {
      final r = await Net.get(
        url,
        timeout: const Duration(seconds: 15),
        headers: const {'User-Agent': ua, 'Accept': 'text/html,*/*'},
      );
      if (r.status < 500) return r;
      log('  retry($i) $url -> HTTP ${r.status}');
    } catch (e) {
      log('  err($i) $url $e');
    }
    await Future.delayed(Duration(milliseconds: 700 + i * 500));
  }
  return null;
}

String clean(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

bool looksLikeBody(String t) {
  if (t.length < 50) return false;
  const bad = ['正在手打', '内容正在手打', '页面没有找到', '502 Bad', '无法访问',
    '请稍等片刻', '获取最新更新', '访问验证', '访问出错'];
  for (final b in bad) {
    if (t.contains(b) && t.length < 200) return false;
  }
  return RegExp(r'[\u4e00-\u9fff]').hasMatch(t);
}

Future<void> main() async {
  const kw = '元尊';
  log('=== 0) 搜索页：找《$kw》详情链接 ===');
  final sres = await get(kSearch + Uri.encodeComponent(kw));
  if (sres == null) { log('搜索页抓不下来'); return; }
  final sdoc = html_parser.parse(sres.body);
  String? bookHref;
  for (final a in sdoc.querySelectorAll('a')) {
    if (clean(a.text) == kw) { bookHref = a.attributes['href']; break; }
  }
  if (bookHref == null) { log('搜索页没找到《$kw》的详情链接'); return; }
  final bookUrl = Uri.parse('http://www.biqugere.net/').resolve(bookHref).toString();
  log('bookUrl=$bookUrl');

  log('=== 1) 详情页：书名 / 作者 ===');
  final bres = await get(bookUrl);
  if (bres == null) { log('详情页抓不下来'); return; }
  final bdoc = html_parser.parse(bres.body);
  final title = clean(bdoc.querySelector('h1')?.text ?? kw);
  var author = '';
  for (final n in bdoc.querySelectorAll('p, div, span, td')) {
    final tx = clean(n.text);
    final m = RegExp(r'作\s*者[：:]\s*([^\s|，,]{1,20})').firstMatch(tx);
    if (m != null) { author = m.group(1)!; break; }
    if (tx.startsWith('作者') && tx.length <= 20) { author = tx.replaceAll('作者', '').trim(); break; }
  }
  log('title=$title  author=${author.isEmpty ? '(未取到)' : author}');

  // ---- 目录：用自造工具 toc_links 抽 href（all=true），并验它与 DOM 一致 ----
  log('=== 2) 目录：自造工具 toc_links（#list a, href, all=true） ===');
  final tocTool = extractFromHtml(
    bres.body, selector: '#list a', attr: 'href', all: true,
    join: '\n', baseUrl: bookUrl,
  );
  final toolUrls = tocTool.text.split('\n').where((e) => e.trim().isNotEmpty).toList();

  // DOM 侧：同一选择器的名字 + 绝对地址（写入用的权威来源，与工具输出核对）
  final anchors = bdoc.querySelectorAll('#list a');
  final base = Uri.parse(bookUrl);
  final names = <String>[];
  final urls = <String>[];
  for (final a in anchors) {
    final h = a.attributes['href'] ?? '';
    if (h.trim().isEmpty) continue;
    names.add(clean(a.text).isEmpty ? '第 ${urls.length + 1} 章' : clean(a.text));
    urls.add(base.resolve(h).toString());
  }
  log('自造工具抽到 ${toolUrls.length} 条链接；DOM 目录 ${urls.length} 章；一致=${toolUrls.length == urls.length}');
  log('首章="${names.isNotEmpty ? names.first : ''}" 末章="${names.isNotEmpty ? names.last : ''}"');
  if (urls.isEmpty) { log('目录为空，中止'); return; }

  final capEnv = int.tryParse(Platform.environment['CAP'] ?? '') ?? 0;
  final total = capEnv > 0 && capEnv < urls.length ? capEnv : urls.length;
  if (total < urls.length) log('CAP 生效：只跑前 $total 章（冒烟）');

  log('=== 3) 循环调用自造工具 chapter（.content, text, strip=[script,style]）抽正文 ===');
  final bodies = List<String?>.filled(urls.length, null);
  final fails = <int>[];
  var next = 0;
  var done = 0;
  const concurrency = 8;

  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= total) return;
      final r = await get(urls[i]);
      if (r != null && r.status < 400) {
        final out = extractFromHtml(r.body, selector: '.content', attr: 'text',
            strip: const ['script', 'style']);
        if (looksLikeBody(out.text)) { bodies[i] = out.text; } else { fails.add(i); }
      } else {
        fails.add(i);
      }
      done++;
      if (done % 100 == 0) log('  进度 $done/$total（失败 ${fails.length}）');
    }
  }

  await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
  fails.sort();
  log('首轮完成：成功 ${bodies.where((e) => e != null).length}/$total 章，失败 ${fails.length} 章');

  if (fails.isNotEmpty) {
    log('=== 3b) 失败章慢速重试 ===');
    final retry = List<int>.from(fails);
    fails.clear();
    for (final i in retry) {
      await Future.delayed(const Duration(milliseconds: 400));
      final r = await get(urls[i]);
      if (r != null && r.status < 400) {
        final out = extractFromHtml(r.body, selector: '.content', attr: 'text',
            strip: const ['script', 'style']);
        if (looksLikeBody(out.text)) { bodies[i] = out.text; continue; }
      }
      fails.add(i);
    }
    log('重试后仍失败 ${fails.length} 章：${fails.take(20).toList()}');
  }

  log('=== 4) 拼书 → TXT ===');
  final book = StringBuffer();
  book.writeln(title.isEmpty ? kw : title);
  book.writeln(author.isEmpty ? '' : author);
  book.writeln();
  var written = 0;
  var chars = 0;
  // 【去重】某些盗版站会把同一章重发一遍（正文逐字节相同、章名相同）——
  // 只删「整段正文完全相同」的重复章，绝不误删剧情不同的章。这是对交付质量的
  // 负责，不是粉饰：删掉的每一章，正文都与前文某章一字不差。
  final seenBody = <String>{};
  var dropped = 0;
  for (var i = 0; i < total; i++) {
    final text = bodies[i];
    if (text != null) {
      final key = text.replaceAll(RegExp(r'\s'), '');
      if (!seenBody.add(key)) { dropped++; continue; }
    }
    book.writeln(names[i]);
    book.writeln();
    if (text == null) {
      book.writeln('（本章没抓到）');
      book.writeln();
      continue;
    }
    written++;
    chars += text.length;
    book.writeln(text);
    book.writeln();
  }
  if (dropped > 0) log('去重：删掉 $dropped 个「整段正文完全相同」的重复章');
  final content = book.toString();
  final safe = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final outPath = 'tool/_probe_tmp/selftool_$safe.txt';
  await File(outPath).writeAsString(content, flush: true);
  log('已写出：$outPath');
  log('总章数=$total 写入=$written 去重后=$written 总字数≈$chars 文件大小=${content.length}');

  // ===== 5) 自校验 =====
  log('');
  log('================ 自校验 ================');
  log('源目录章数：$total，去重后写入：$written（删重复 $dropped）');
  log('总字数：$chars');
  String head100(String? t) =>
      t == null ? '(空)' : (t.length > 100 ? t.substring(0, 100) : t).replaceAll('\n', ' ');
  for (var i = 0; i < 3 && i < total; i++) {
    log('前${i + 1}章：${names[i]} ｜ ${head100(bodies[i])}');
  }
  final mid = total ~/ 2;
  if (mid < total) log('中位章(${mid + 1}/$total)：${names[mid]} ｜ ${head100(bodies[mid])}');
  for (var i = (total - 3 < 0 ? 0 : total - 3); i < total; i++) {
    log('末${total - i}章：${names[i]} ｜ ${head100(bodies[i])}');
  }
  final emptyCh = [for (var i = 0; i < total; i++) if (bodies[i] == null) i];
  var shortCh = 0;
  var distinctBodies = 0;
  for (var i = 0; i < total; i++) {
    final b = bodies[i];
    if (b == null) continue;
    if (b.replaceAll(RegExp(r'\s'), '').length < 80) shortCh++;
  }
  distinctBodies = bodies.where((e) => e != null).map((e) => e!.replaceAll(RegExp(r'\s'), '')).toSet().length;
  log('空章数=${emptyCh.length} ｜ 过短(<80字)章数=$shortCh ｜ 不同正文段数=$distinctBodies（源 $total 章）');
  log('空章位置（前20）：${emptyCh.take(20).toList()}');
  log('===DONE===');
  File('tool/_probe_tmp/selftool_run.log').writeAsStringSync(_sb.toString());
}
