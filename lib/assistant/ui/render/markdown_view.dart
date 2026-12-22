/// AI 助手 · 富文本渲染（Markdown + 数学公式 + Mermaid）
///
/// 借鉴 `deepseek-ai/chat-demo` 的渲染能力，但按移动端的代价重做：
///
///  | 能力 | chat-demo（浏览器） | 这里（Flutter / Android） |
///  |---|---|---|
///  | Markdown | marked / markdown-it | `package:markdown` 解析 AST → 原生 Widget |
///  | 公式 | KaTeX（JS + 1.2MB 字体） | `flutter_math_fork`（纯 Dart 排版，零网络零字体） |
///  | 图表 | mermaid（JS） | 官方 mermaid.min.js 装进 assets，单个只读 WebView 渲染 |
///
/// 为什么公式不用 KaTeX 本体：KaTeX 要带 60 个字体文件（1.2MB）且必须跑在 JS 引擎里，
/// 而 `flutter_math_fork` 逐条实现了 KaTeX 的排版规则，输出的是真 Flutter Widget
/// —— 可选中、可跟随主题、可随字号缩放，代价是 0 体积。
///
/// 为什么图表必须用 mermaid 本体：mermaid 的布局引擎（dagre / elk）没有 Dart 等价物，
/// 自己重写不现实，所以只在「确实有 ```mermaid 代码块」时才加载那个 WebView。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_math_fork/flutter_math.dart' as fmath;
import 'package:markdown/markdown.dart' as md;

import '../../../core/theme.dart';
import '../../../core/url_text.dart';
import '../../../ui/ios27/icons.dart';
import '../chat_theme.dart';
import '../web_view_page.dart' show InAppWebPage;
import 'mermaid_block.dart';

/// 链接点击识别器的注册表（挂在 [_AssistantMarkdownState] 上）。
///
/// 【为什么要单独管】`TextSpan` 上的 `TapGestureRecognizer` 必须 dispose，
/// 否则泄漏。而 Markdown 正文在流式时约 120ms 重建一次，每次重建都会生成
/// 新的 span —— 如果每次 new 一个 recognizer 又不回收，一次长回答能漏几百个。
/// 这里每帧 build 前 `reset()`（dispose 上一帧的），组件销毁时 `dispose()`。
class LinkTapRegistry {
  LinkTapRegistry(this.onTap);
  final void Function(String url) onTap;
  final List<TapGestureRecognizer> _all = <TapGestureRecognizer>[];

  TapGestureRecognizer make(String url) {
    final r = TapGestureRecognizer()..onTap = () => onTap(url);
    _all.add(r);
    return r;
  }

  void reset() {
    for (final r in _all) {
      r.dispose();
    }
    _all.clear();
  }

  void dispose() => reset();
}

/// 把模型输出的一段 Markdown 渲染成 Widget。
///
/// - 流式过程中按 120ms 节流重排，避免每个 delta 都重建整棵语法树；
/// - 整体包一层 `SelectionArea`，长按可选中复制（替代原来的 SelectableText）；
/// - 解析失败任何一块都只跳过那一块，不连累整条消息（与 v1.26.2 的逐条兜底同口径）。
class AssistantMarkdown extends StatefulWidget {
  final String text;
  final bool streaming;

  const AssistantMarkdown({
    super.key,
    required this.text,
    this.streaming = false,
  });

  @override
  State<AssistantMarkdown> createState() => _AssistantMarkdownState();
}

class _AssistantMarkdownState extends State<AssistantMarkdown> {
  String _shown = '';
  Timer? _throttle;
  static const _interval = Duration(milliseconds: 120);

  /// 链接点击（含裸 URL）统一进应用内浏览器，不打断阅读上下文。
  late final LinkTapRegistry _linkTaps = LinkTapRegistry(_openUrl);

  void _openUrl(String url) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return;
    if (!mounted) return;
    final text = url.length > 80 ? '${url.substring(0, 80)}…' : url;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InAppWebPage(url: url, title: text),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _shown = widget.text;
  }

  @override
  void didUpdateWidget(covariant AssistantMarkdown old) {
    super.didUpdateWidget(old);
    if (widget.text == _shown) return;
    // 流式中节流：最后一次变更后补一帧，保证结束时一定是最新文本
    if (!widget.streaming) {
      _throttle?.cancel();
      _shown = widget.text;
      return;
    }
    if (_throttle?.isActive ?? false) return;
    _throttle = Timer(_interval, () {
      if (!mounted) return;
      setState(() => _shown = widget.text);
    });
  }

  @override
  void dispose() {
    _throttle?.cancel();
    _linkTaps.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 【v1.26.60】SelectionArea 上移到 _aiBubble：整条回答（思考过程 + 正文
    // + 代码块）要能一次长按选中。这里再包一层会形成两个 selection registrar，
    // 选区跨不过去 —— 用户看到的就是「选中一段，旁边那段选不进」。
    // 【v1.26.65】每次 build 前回收上一帧的链接识别器（流式会频繁重建）。
    _linkTaps.reset();
    return _MarkdownBody(
      source: _shown,
      streaming: widget.streaming,
      linkTaps: _linkTaps,
    );
  }
}

/// 有没有「超长无分隔串」——这种输入会让 markdown 的行内解析退化成二次复杂度。
///
/// 实测（同一台机器、`md.Document(gitHubFlavored)`）：4KB 单串 880ms、
/// 8KB 3.5s、100KB 直接把进程跑死。触发条件是**一段连续的 ASCII 可见字符**：
/// 长 URL、一长串 hex、整段没标点的英文都算。中文因为逐字是宽字符，同样长度
/// 只要几十毫秒，不是问题。
///
/// 命中时按纯文本渲染（见 `_MarkdownBody.build`）：内容一字不差、秒出，
/// 代价是这条消息没有标题/列表/代码块样式 —— 而一个四五千字符不分隔的
/// token 本来也没什么 Markdown 可言。
///
/// 含 ` ``` ` 的整条消息跳过这个判断：围栏代码块里的长行解析是正常的
/// （实测 4KB 18ms），为了它把整块代码降级成纯文本不划算。
bool hasHugeUnbrokenRun(String source, {int limit = 4000}) {
  if (source.contains('```')) return false;
  var run = 0;
  for (var i = 0; i < source.length; i++) {
    final c = source.codeUnitAt(i);
    if (c > 32 && c < 127) {
      if (++run > limit) return true;
    } else {
      run = 0;
    }
  }
  return false;
}

/// `hasHugeUnbrokenRun` 的结果缓存。
///
/// 历史消息每次重建都会重新走 `_MarkdownBody.build`（输入框每打一个字都会
/// setState），原实现每次都把整条回答从头扫一遍；长会话一百条消息就是每帧
/// 几万到几十万次码元判断。结果只跟源文本有关，按源文本记住即可；预算与
/// 条数封顶和解析缓存同思路，避免把大段历史一直留在内存里。
final Map<String, bool> _hugeRunCache = <String, bool>{};
int _hugeRunCacheChars = 0;
const int _kHugeRunCacheMax = 64;
const int _kHugeRunCacheBudget = 256 * 1024;

bool hasHugeUnbrokenRunCached(String source, {int limit = 4000}) {
  // 自定义 limit 的测试/调用不缓存，避免和默认口径串结果。
  if (limit != 4000 || source.length > _kHugeRunCacheBudget) {
    return hasHugeUnbrokenRun(source, limit: limit);
  }
  final hit = _hugeRunCache[source];
  if (hit != null) return hit;
  final v = hasHugeUnbrokenRun(source, limit: limit);
  while (_hugeRunCache.isNotEmpty &&
      (_hugeRunCache.length >= _kHugeRunCacheMax ||
          _hugeRunCacheChars + source.length > _kHugeRunCacheBudget)) {
    final k = _hugeRunCache.keys.first;
    _hugeRunCache.remove(k);
    _hugeRunCacheChars -= k.length;
  }
  _hugeRunCache[source] = v;
  _hugeRunCacheChars += source.length;
  return v;
}

/// 解析结果的缓存（按源文本）。
///
/// 【v1.26.58】为什么必须有这一层：`_MarkdownBody.build` 原来**每次重建都重新
/// 解析整棵语法树**。对话页任何一个 `setState` 都会让整列消息重建 —— 包括
/// 「输入框里打一个字」（`_onInput` 为了换发送键配色就 setState）和流式期间
/// 每 120ms 的节流上屏。一百条消息的老会话里，打一个字要重解析一百份
/// Markdown（其中还有几份带公式/代码块），大文档单份就要几毫秒。
///
/// 缓存键是源文本本身：同一段文字只解析一次，流式阶段每个新片段各一条，
/// 收到上限就把最早的那批整批丢掉（FIFO）。不做 LRU 是故意的 —— 聊天的
/// 访问模式是「尾巴一直在变、历史一直不动」，FIFO 淘汰掉的永远是早就
/// 不在屏幕上的流式中间态。
///
/// 只缓存 AST（`md.Node`），不缓存 Widget：颜色/字号要通过 `T` / `AppColors`
/// 在 build 里取，缓存 Widget 会让切主题后还挂着旧颜色。
const int kMarkdownCacheMax = 24;

/// 缓存里源文本的总字符上限。
///
/// 条数封顶不够：模型写长文时一条回答就能有几十 KB，24 条这样的 AST 合起来
/// 是几十兆 —— 手机上是会真被系统杀掉的。所以再加一道「字符预算」，
/// 超了就从头开始丢。512K 字符大约装得下 24 条 20KB 的回答，
/// 或者 8 条 60KB 的长文。
const int kMarkdownCacheBudget = 512 * 1024;

final Map<String, List<md.Node>> _parseCache = <String, List<md.Node>>{};
int _cacheChars = 0;

/// 仅测试用：累计真正发生的解析次数（命中缓存不增加）。
int debugMarkdownParseCount = 0;

/// 仅测试用：当前缓存条目数。
int get debugMarkdownCacheSize => _parseCache.length;

/// 仅测试用：当前缓存占用的源文本字符数。
int get debugMarkdownCacheChars => _cacheChars;

List<md.Node> parseMarkdownCached(String source) {
  final hit = _parseCache[source];
  if (hit != null) return hit;
  final nodes = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  ).parse(source);
  debugMarkdownParseCount++;
  // 淘汰：条数超了或总字符超了都从头丢。一次至少丢 1/4，避免「每来一条新的
  // 就淘汰一条」把 Map 翻来覆去地重排。
  if (_parseCache.length >= kMarkdownCacheMax ||
      _cacheChars + source.length > kMarkdownCacheBudget) {
    final minDrop = _parseCache.length >= kMarkdownCacheMax
        ? kMarkdownCacheMax ~/ 4
        : 1;
    var dropped = 0;
    for (final k in _parseCache.keys.toList()) {
      if (dropped >= minDrop &&
          _cacheChars + source.length <= kMarkdownCacheBudget) {
        break;
      }
      _parseCache.remove(k);
      _cacheChars -= k.length;
      dropped++;
    }
    // 只装这一条就已经超预算（单条比预算还大）：不缓存，免得把别的全挤死
    // 又占着几十兆 —— 这种消息本来就是极少数。
    if (source.length > kMarkdownCacheBudget) return nodes;
  }
  _parseCache[source] = nodes;
  _cacheChars += source.length;
  return nodes;
}

/// 切主题/改字号后不需要清缓存（缓存的是 AST，不是样式），
/// 但**换会话**时清一下更省内存：老会话的 AST 拉着整本正文。
void clearMarkdownCache() {
  _parseCache.clear();
  _cacheChars = 0;
}

class _MarkdownBody extends StatelessWidget {
  final String source;
  final bool streaming;
  final LinkTapRegistry? linkTaps;
  const _MarkdownBody({
    required this.source,
    required this.streaming,
    this.linkTaps,
  });

  static final RegExp _kLangClassRe = RegExp(r'(?:language|lang)-([\w+-]+)');
  static final RegExp _kBlockMathRe = RegExp(
    r'^\$\$([\s\S]+)\$\$$|^\\\[([\s\S]+)\\\]$',
  );
  static final RegExp _kHttpRe = RegExp('http', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    List<md.Node>? nodes;
    try {
      if (hasHugeUnbrokenRunCached(source)) {
        // 见 [hasHugeUnbrokenRun]：这种文本解析一次要几秒，直接画纯文本。
        return SelectableText(
          source,
          style: TextStyle(fontSize: 15.7, height: 26 / 15.7, color: DsColors.bodyText),
        );
      }
      nodes = parseMarkdownCached(source);
    } catch (_) {
      // 解析不了就当纯文本，别让整条消息消失
      return SelectableText(
        source,
        style: TextStyle(fontSize: 15.7, height: 26 / 15.7, color: DsColors.bodyText),
      );
    }
    final blocks = <Widget>[];
    for (final n in nodes) {
      final w = _block(n);
      if (w != null) blocks.add(w);
    }
    if (blocks.isEmpty) {
      return Text('', style: TextStyle(color: AppColors.ink));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: blocks,
    );
  }

  /// 统一的行间距：段与段之间留 10.7（对齐 Demo 的正文段距）。
  Widget _pad(Widget child, {double top = 0, double bottom = 10.7}) => Padding(
    padding: EdgeInsets.only(top: top, bottom: bottom),
    child: child,
  );

  Widget? _block(md.Node n) {
    if (n is md.Text) {
      final t = n.text.trim();
      if (t.isEmpty) return null;
      return _pad(_inlineText(n.text));
    }
    if (n is! md.Element) return null;
    final tag = n.tag;
    switch (tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final lvl = int.tryParse(tag.substring(1)) ?? 2;
        final size = switch (lvl) {
          1 => 20.0,
          2 => 18.0,
          3 => 16.5,
          4 => 15.7,
          _ => 15.7,
        };
        return _pad(
          _inlineText(
            n.textContent,
            base: TextStyle(
              fontSize: size,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: DsColors.labelPrimary,
            ),
          ),
          top: lvl <= 2 ? 8 : 6,
          bottom: 6,
        );
      case 'p':
        // 独立的块级公式：$$...$$ / \[...\]
        final raw = n.textContent.trim();
        final math = _asBlockMath(raw);
        if (math != null) {
          return _pad(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: _formula(math, display: true),
            ),
          );
        }
        return _pad(_inlineChildren(n));
      case 'ul':
      case 'ol':
        return _pad(_list(n, ordered: tag == 'ol'));
      case 'blockquote':
        return _pad(
          Container(
            padding: const EdgeInsets.fromLTRB(10, 4, 8, 4),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: DsColors.brand.withValues(alpha: 0.45),
                  width: 2.5,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final c in n.children ?? const <md.Node>[])
                  if (_block(c) case final w?) w,
              ],
            ),
          ),
        );
      case 'pre':
        return _pad(_codeBlock(n));
      case 'hr':
        return _pad(
          Container(height: 0.7, color: DsColors.borderL1),
          top: 4,
          bottom: 10,
        );
      case 'table':
        return _pad(_table(n));
      default:
        return _pad(_inlineChildren(n));
    }
  }

  // ---------------- 代码块 ----------------

  Widget _codeBlock(md.Element pre) {
    var lang = '';
    var code = pre.textContent;
    final kids = pre.children ?? const <md.Node>[];
    if (kids.isNotEmpty && kids.first is md.Element) {
      final c = kids.first as md.Element;
      if (c.tag == 'code') {
        code = c.textContent;
        final cls = c.attributes['class'] ?? '';
        // 语法高亮命名习惯：language-dart / lang-dart
        final m = _kLangClassRe.firstMatch(cls);
        lang = (m?.group(1) ?? '').toLowerCase();
      }
    }
    final trimmed = code.endsWith('\n')
        ? code.substring(0, code.length - 1)
        : code;

    if (lang == 'mermaid' || lang == 'mmd') {
      return MermaidBlock(code: trimmed);
    }
    if (lang == 'math' || lang == 'latex' || lang == 'tex') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: _formula(trimmed, display: true),
      );
    }
    return _PlainCodeBlock(code: trimmed, lang: lang);
  }

  // ---------------- 列表 ----------------

  Widget _list(md.Element el, {required bool ordered}) {
    final items = <Widget>[];
    var i = 1;
    for (final c in el.children ?? const <md.Node>[]) {
      if (c is! md.Element || c.tag != 'li') continue;
      final marker = ordered ? '${i++}.' : '•';
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: ordered ? 20 : 14,
                child: Text(
                  marker,
                  style: TextStyle(
                    fontSize: 15.7,
                    height: 26 / 15.7,
                    color: DsColors.labelSecondary,
                  ),
                ),
              ),
              Expanded(child: _inlineChildren(c)),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: items,
    );
  }

  // ---------------- 表格 ----------------

  Widget _table(md.Element el) {
    final rows = <TableRow>[];
    var isHeader = true;
    for (final sec in el.children ?? const <md.Node>[]) {
      if (sec is! md.Element) continue;
      final trs = sec.tag == 'thead'
          ? (sec.children ?? const <md.Node>[])
          : (sec.children ?? const <md.Node>[]);
      for (final tr in trs) {
        if (tr is! md.Element || tr.tag != 'tr') continue;
        final cells = <Widget>[];
        for (final td in tr.children ?? const <md.Node>[]) {
          if (td is! md.Element) continue;
          cells.add(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: _inlineChildren(
                td,
                base: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  fontWeight: isHeader ? FontWeight.w600 : FontWeight.w400,
                  color: DsColors.labelPrimary,
                ),
              ),
            ),
          );
        }
        if (cells.isEmpty) continue;
        rows.add(
          TableRow(
            decoration: isHeader
                ? BoxDecoration(color: DsColors.bgLayer2)
                : null,
            children: [for (final c in cells) c],
          ),
        );
        isHeader = false;
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    // 【v1.26.92】窄屏 / 弹层里表格会横向溢出（黄黑条），尤其是这种源站清单：
    // 三列中文 + 长域名，按内容宽度排一定顶破边界。给一层横向滚动，
    // 宁可让用户左右拉，也不要把字挤出屏幕外看不见。
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: DsColors.borderL1, width: 0.6),
          borderRadius: BorderRadius.circular(8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Table(
          border: TableBorder.symmetric(
            inside: BorderSide(color: DsColors.borderL1, width: 0.5),
          ),
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: rows,
        ),
      ),
    );
  }

  // ---------------- 行内 ----------------

  Widget _inlineChildren(md.Node node, {TextStyle? base}) {
    final spans = <InlineSpan>[];
    _collect(node, spans, _baseStyle(base), base != null);
    return Text.rich(
      TextSpan(children: spans, style: _baseStyle(base)),
      style: _baseStyle(base),
    );
  }

  Widget _inlineText(String text, {TextStyle? base}) {
    final b = _baseStyle(base);
    return Text.rich(
      TextSpan(children: _splitMath(text, b), style: b),
      style: b,
    );
  }

  TextStyle _baseStyle(TextStyle? base) =>
      base ?? TextStyle(fontSize: 15.7, height: 26 / 15.7, color: DsColors.bodyText);

  void _collect(
    md.Node node,
    List<InlineSpan> out,
    TextStyle style,
    bool textOnly, {
    bool inLink = false,
  }) {
    if (node is md.Text) {
      out.addAll(_splitMath(node.text, style, link: !inLink));
      return;
    }
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'strong':
        final s = style.copyWith(fontWeight: FontWeight.w600);
        for (final c in node.children ?? const <md.Node>[]) {
          _collect(c, out, s, textOnly, inLink: inLink);
        }
      case 'em':
        final s = style.copyWith(fontStyle: FontStyle.italic);
        for (final c in node.children ?? const <md.Node>[]) {
          _collect(c, out, s, textOnly, inLink: inLink);
        }
      case 'del':
        final s = style.copyWith(decoration: TextDecoration.lineThrough);
        for (final c in node.children ?? const <md.Node>[]) {
          _collect(c, out, s, textOnly, inLink: inLink);
        }
      case 'code':
        out.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _InlineCode(text: node.textContent),
          ),
        );
      case 'a':
        final href = node.attributes['href'] ?? '';
        final s = style.copyWith(
          color: DsColors.brand,
          decoration: TextDecoration.underline,
          decorationColor: DsColors.brand.withValues(alpha: 0.4),
        );
        // 【v1.26.65】链接要能点：进应用内浏览器。以前只染成蓝色带下划线、
        // 没有手势，用户点了没反应。
        final rec = (href.isNotEmpty && _isHttpUrl(href))
            ? linkTaps?.make(href)
            : null;
        for (final c in node.children ?? const <md.Node>[]) {
          final before = out.length;
          _collect(c, out, s, textOnly, inLink: true);
          if (rec != null) _attachRecognizer(out, before, rec);
        }
        if (href.isNotEmpty) {
          out.add(
            TextSpan(
              text: ' ↗',
              style: style.copyWith(color: DsColors.labelTertiary, fontSize: 11),
            ),
          );
        }
      case 'br':
        out.add(const TextSpan(text: '\n'));
      case 'img':
        final alt = node.attributes['alt'] ?? '';
        out.add(
          TextSpan(
            text: alt.isEmpty ? '[图片]' : '[图片:$alt]',
            style: style.copyWith(color: DsColors.labelTertiary),
          ),
        );
      default:
        for (final c in node.children ?? const <md.Node>[]) {
          _collect(c, out, style, textOnly, inLink: inLink);
        }
    }
  }

  /// 是不是一个可以点开的 http(s) 链接。
  static bool _isHttpUrl(String s) {
    final u = s.toLowerCase();
    return u.startsWith('http://') || u.startsWith('https://');
  }

  /// 把 [from, out.length) 区间里、还没手势的 TextSpan 挂上同一个点击回调。
  /// 链接文字含 `code` 之类的 WidgetSpan 时跳过它（WidgetSpan 不接收 TextSpan 手势）。
  static void _attachRecognizer(
    List<InlineSpan> out,
    int from,
    TapGestureRecognizer rec,
  ) {
    for (var i = from; i < out.length; i++) {
      final span = out[i];
      if (span is TextSpan && span.recognizer == null) {
        out[i] = TextSpan(
          text: span.text,
          children: span.children,
          style: span.style,
          recognizer: rec,
        );
      }
    }
  }

  /// 把一段文本按数学定界符切开：`$..$` `$$..$$` `\(..\)` `\[..\]`
  ///
  /// [link] 为真时，顺带把正文里**裸写的 http(s) URL** 也切成可点的蓝色链接
  /// —— 模型常直接贴 `https://…` 而不写成 Markdown 链接，用户点了要有反应。
  static final _mathRe = RegExp(
    r'\$\$([\s\S]+?)\$\$|\$([^\$\n]+?)\$|\\\(([\s\S]+?)\\\)|\\\[([\s\S]+?)\\\]',
  );

  List<InlineSpan> _splitMath(
    String text,
    TextStyle style, {
    bool link = true,
  }) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _mathRe.allMatches(text)) {
      if (m.start > last) {
        spans.addAll(
          _splitBareUrls(text.substring(last, m.start), style, link),
        );
      }
      final body = m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? '';
      final display = m.group(1) != null || m.group(4) != null;
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _formula(body, display: display, fallbackStyle: style),
        ),
      );
      last = m.end;
    }
    if (last < text.length) {
      spans.addAll(_splitBareUrls(text.substring(last), style, link));
    }
    if (spans.isEmpty) spans.add(TextSpan(text: text));
    return spans;
  }

  /// 裸 URL：复用顶层的 [splitUrlSegments]（同一套规则，单测覆盖）。
  /// 这里只把切出来的片段翻译成带手势的 InlineSpan。
  List<InlineSpan> _splitBareUrls(String text, TextStyle style, bool link) {
    if (!link || text.isEmpty || !_kHttpRe.hasMatch(text)) {
      return [TextSpan(text: text)];
    }
    final out = <InlineSpan>[];
    for (final seg in splitUrlSegments(text)) {
      if (!seg.isLink) {
        out.add(TextSpan(text: seg.text));
        continue;
      }
      out.add(
        TextSpan(
          text: seg.text,
          style: style.copyWith(
            color: DsColors.brand,
            decoration: TextDecoration.underline,
            decorationColor: DsColors.brand.withValues(alpha: 0.4),
          ),
          recognizer: linkTaps?.make(seg.text),
        ),
      );
    }
    return out.isEmpty ? [TextSpan(text: text)] : out;
  }

  String? _asBlockMath(String raw) {
    final m = _kBlockMathRe.firstMatch(raw);
    if (m == null) return null;
    return m.group(1) ?? m.group(2);
  }

  Widget _formula(
    String tex, {
    required bool display,
    TextStyle? fallbackStyle,
  }) {
    try {
      return fmath.Math.tex(
        tex.trim(),
        mathStyle: display ? fmath.MathStyle.display : fmath.MathStyle.text,
        textStyle: (fallbackStyle ?? const TextStyle(fontSize: 15.7)).copyWith(
          color: DsColors.bodyText,
        ),
        onErrorFallback: (err) => Text(
          tex.trim(),
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            color: DsColors.error,
          ),
        ),
      );
    } catch (_) {
      return Text(
        tex.trim(),
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          color: DsColors.labelSecondary,
        ),
      );
    }
  }
}

/// 行内代码：淡底 + 等宽字体，不换行时尽量贴住基线。
class _InlineCode extends StatelessWidget {
  final String text;
  const _InlineCode({required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: DsColors.bgLayer2,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: DsColors.borderL1, width: 0.5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          color: DsColors.bodyText,
        ),
      ),
    );
  }
}

/// 代码块：头部一行「语言 + 复制」，正文等宽可横向滚动。
class _PlainCodeBlock extends StatefulWidget {
  final String code;
  final String lang;
  const _PlainCodeBlock({required this.code, required this.lang});

  @override
  State<_PlainCodeBlock> createState() => _PlainCodeBlockState();
}

class _PlainCodeBlockState extends State<_PlainCodeBlock> {
  bool _copied = false;

  Future<void> _copy() async {
    await _copyToClipboard(widget.code);
    if (!mounted) return;
    setState(() => _copied = true);
    Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: DsColors.bgLayer2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: DsColors.borderL1, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: DsColors.borderL1, width: 0.5),
              ),
            ),
            child: Row(
              children: [
                Text(
                  widget.lang.isEmpty ? 'code' : widget.lang,
                  style: TextStyle(
                    fontSize: 11,
                    color: DsColors.labelTertiary,
                    fontFamily: 'monospace',
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied
                              ? IosIcons.check_rounded
                              : IosIcons.copy_rounded,
                          size: 12,
                          color: _copied
                              ? DsColors.brand
                              : DsColors.labelTertiary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          _copied ? '已复制' : '复制',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: _copied
                                ? DsColors.brand
                                : DsColors.labelTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: SelectableText(
              widget.code,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
                height: 1.5,
                color: DsColors.bodyText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 复制到剪贴板（单独抽出来，方便以后换实现/单测替换）。
Future<void> _copyToClipboard(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
}

/// 给外部（例如「复制整条回答」按钮）用。
Future<void> copyAssistantText(String text) => _copyToClipboard(text);

/// 调试用：把 Markdown 里所有代码块的语言抽出来（测试用）。
List<String> debugCodeLangs(String source) {
  final out = <String>[];
  try {
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parse(source);
    void walk(List<md.Node> ns) {
      for (final n in ns) {
        if (n is md.Element) {
          if (n.tag == 'pre') {
            final kids = n.children ?? const <md.Node>[];
            if (kids.isNotEmpty && kids.first is md.Element) {
              final cls = (kids.first as md.Element).attributes['class'] ?? '';
              final m = _MarkdownBody._kLangClassRe.firstMatch(cls);
              out.add((m?.group(1) ?? '').toLowerCase());
            } else {
              out.add('');
            }
          }
          walk(n.children ?? const <md.Node>[]);
        }
      }
    }

    walk(nodes);
  } catch (_) {}
  return out;
}

/// 供测试使用：把一个字符串按数学定界符切成「文本 / 公式」片段。
List<({String? tex, String? text})> debugSplitMath(String text) {
  final re = RegExp(
    r'\$\$([\s\S]+?)\$\$|\$([^\$\n]+?)\$|\\\(([\s\S]+?)\\\)|\\\[([\s\S]+?)\\\]',
  );
  final out = <({String? tex, String? text})>[];
  var last = 0;
  for (final m in re.allMatches(text)) {
    if (m.start > last) {
      out.add((tex: null, text: text.substring(last, m.start)));
    }
    out.add((
      tex: m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? '',
      text: null,
    ));
    last = m.end;
  }
  if (last < text.length) out.add((tex: null, text: text.substring(last)));
  return out;
}

/// 让 jsonEncode 在 mermaid 传参时不转义中文（可读性无影响，纯粹省体积）。
String jsonEncodeCompact(Object? o) => jsonEncode(o);
