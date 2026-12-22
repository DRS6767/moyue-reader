/// AI 助手 · 工具集热补丁的「正文抽取核心」（纯 Dart，无 Flutter 依赖）
///
/// 这里只放**不碰 UI / 不碰插件**的纯函数：给一段 HTML + 一个 CSS 选择器，
/// 把目标节点抽出来、剃掉脚本样式、按行清洗，返回纯文本 / 属性。
///
/// 【为什么单独拆成一个文件】
/// `tool_patch.dart` 顶部 import 了 `package:flutter/foundation.dart`（为了
/// `ChangeNotifier`）。那会把 `dart:ui` 拉进来，于是 `dart run tool/xxx.dart`
/// 这种纯命令行环境**加载不了**那个文件。而端到端扒书脚本要复用「AI 自造
/// 的 extract 工具」的抽取逻辑，又必须在命令行里跑（没有 Flutter 引擎）。
///
/// 所以把抽取核心抽到本文件：它只 import `package:html` 和另一个纯函数文件
/// `clean_rule.dart`。`tool_patch.dart` 里 `export` 它（对外 API 不变），e2e
/// 脚本也 import 它 —— 两条路走的是**同一份抽取代码**，不是两套实现。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/clean_rule.dart' show userCleanRules;
import '../search/article_extractor.dart' show cleanBodyLines;
import 'extract_core_native.dart';

/// 一次 CSS 抽取的结果（纯数据，便于单测与脚本复用）。
class ExtractOutcome {
  const ExtractOutcome({required this.text, required this.matched});
  final String text;

  /// 匹配到的节点数（all=false 时最多 1）。
  final int matched;
}

/// **核心抽取函数**（无网络、纯函数，可单测 / 可被脚本复用）。
///
/// 步骤：解析 HTML → 按 [strip] 删节点 → 用 [selector] 选中节点 →
/// 按 [attr] 取值 → 纯文本走 [cleanBodyLines] 剃广告 / 合并空白。
///
/// [attr]：
///   · `text`（默认）：节点的纯文本；`all=true` 时多个节点各取文本再按 [join] 拼。
///   · `html`：节点内部 HTML（保留标签，适合再交给结构化处理）。
///   · `href` / `src`：节点（若是 `<a>`/`<img>` 就取自身，否则找其内第一个）
///     的属性值，并**解析成绝对地址**（基于 [baseUrl]）。目录工具用它批量拿链接。
ExtractOutcome extractFromHtml(
  String html, {
  String selector = '',
  String attr = 'text',
  List<String> strip = const <String>[],
  bool all = false,
  String join = '',
  String baseUrl = '',
}) {
  // 批 106：无用户清洗规则时优先走 Rust 原生（build_doc 树 + CSS 匹配 + innerHtml
  // 序列化 + 原生 _tidy）；原生不可用 / 伪类不在白名单 / 建树闸门不过时落回下面的
  // package:html 实现。
  if (userCleanRules.isEmpty) {
    final native = ExtractCoreNative.extract(
      html: html,
      selector: selector,
      attr: attr,
      strip: strip,
      all: all,
      join: join,
      baseUrl: baseUrl,
    );
    if (native != null) {
      return ExtractOutcome(text: native.text, matched: native.matched);
    }
  }
  final doc = html_parser.parse(html);
  final root = doc.body ?? doc.documentElement;

  // 1) 先剃噪声节点 —— 用户给的 + 永远该剃的脚本样式。
  final stripSels = <String>[
    'script',
    'style',
    'noscript',
    for (final s in strip)
      if (s.trim().isNotEmpty) s.trim(),
  ];
  for (final sel in stripSels) {
    List<dom.Element> hit;
    try {
      hit = (root ?? doc).querySelectorAll(sel);
    } catch (_) {
      continue; // 选择器写坏了不该让整次抽取崩掉
    }
    for (final n in hit) {
      n.remove();
    }
  }

  if (root == null) return const ExtractOutcome(text: '', matched: 0);

  // 2) 选中节点。
  List<dom.Element> nodes;
  if (selector.trim().isEmpty) {
    nodes = [root];
  } else {
    try {
      nodes = root.querySelectorAll(selector.trim());
    } catch (_) {
      return const ExtractOutcome(text: '', matched: 0);
    }
  }
  if (nodes.isEmpty) return const ExtractOutcome(text: '', matched: 0);

  final use = all ? nodes : [nodes.first];
  final a = attr.trim().toLowerCase();

  // 3) 按 attr 抽值。
  final parts = <String>[];
  for (final el in use) {
    switch (a) {
      case 'html':
        final v = el.innerHtml.trim();
        if (v.isNotEmpty) parts.add(v);
        break;
      case 'href':
      case 'src':
        final target =
            (el.localName == 'a' && a == 'href') ||
                (el.localName == 'img' && a == 'src')
            ? el
            : (a == 'href'
                  ? el.querySelector('a[href]')
                  : el.querySelector('img[src],source[src]'));
        final raw = target?.attributes[a] ?? el.attributes[a] ?? '';
        final v = (baseUrl.isNotEmpty && raw.isNotEmpty)
            ? (Uri.tryParse(baseUrl)?.resolve(raw).toString() ?? raw)
            : raw;
        if (v.trim().isNotEmpty) parts.add(v.trim());
        break;
      default: // text
        // 【关键】不直接用 `el.text` —— 那会把 <br> 分隔的每个自然段压成一整段、
        // 丢掉分段。改取内部 HTML 交给 `cleanBodyLines`：它按 <br>/<p> 切段、
        // 合并空白、再逐行剃广告 / 重复段。这正是 App 里 `scrape_book` 抽正文
        // 用的同一条清洗链，保证「AI 造的工具扒的书」和原生扒的书读起来一个味。
        final v = el.innerHtml.trim();
        if (v.isNotEmpty) parts.add(v);
    }
  }
  if (parts.isEmpty) return ExtractOutcome(text: '', matched: use.length);

  // 4) text 走 cleanBodyLines 分段+剃广告；html / 属性类不剃（会破坏结构 / 链接）。
  String out;
  if (a == 'text') {
    final lines = cleanBodyLines(parts.join('\n'));
    out = lines.isEmpty
        ? parts
              .map((e) => e.replaceAll(RegExp(r'<[^>]+>'), ' ').trim())
              .join('\n')
              .trim()
        : lines.join('\n');
  } else {
    out = parts.join(join.isNotEmpty ? join : '\n');
  }
  return ExtractOutcome(text: out, matched: use.length);
}

/// 粗查 CSS 选择器语法：用 `html` 包的解析器试选一次，抛异常就是写坏了。
/// 返回 null=能解析，否则是给人看的提示。给 `validatePatch` 用，故为公开函数。
String? selectorSyntaxProblem(String selector) {
  try {
    html_parser.parse('<div></div>').querySelectorAll(selector);
    return null;
  } catch (e) {
    return 'selector 语法有问题，html 解析器读不懂「$selector」：$e';
  }
}
