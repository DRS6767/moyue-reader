/// 页面抽取器：把任意网页压成「AI 能读的三样东西」。
///
/// 【为什么需要】
/// 书源规则是「搜索地址 + 四条 CSS 规则」，要凭空给一个陌生站点写规则，
/// 得先看见它的 HTML：搜索结果列表长什么样、条目里的书名链接是哪个属性、
/// 站内搜索走哪个 form、翻页参数叫什么。以前 AI 手里只有 `web_search`
/// （返回标题+摘要），够回答问题，不够写规则——这就是「只能在我预置的
/// 那堆源里找」的根因。
///
/// 【抽什么】
///  * [PageDigest.text]：正文文本。去 `script/style/noscript`，块级元素之间
///    补换行，超预算时**头尾各留一段**（表单常在页面底部，只截头会看不到）；
///  * [PageDigest.links]：页内链接（绝对化、去重、带文本）。搜到一本书的
///    详情页链接，就能顺着抓目录和正文；
///  * [PageDigest.forms]：表单的 `action` / `method` / 字段名。**这是写
///    `searchUrl` 的捷径**：`/search.html?keyword={{key}}` 这种模板，几乎
///    都能从搜索框的那个 form 直接读出来。
///
/// 【为什么放在 assistant/search 而不是 lit】
/// 它不认任何一家站点，也不进缓存；只服务「AI 现场看页面」这一个用途。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'page_reader_native.dart';

/// 页面文本收空白热路径的静态正则（每个节点/每行都会调用）。
final RegExp _kSpaceTabRe = RegExp(r'[ \t\f\v]+');
final RegExp _kWsRe = RegExp(r'\s+');

/// 页内一条链接。
class PageLink {
  const PageLink({required this.text, required this.url});
  final String text;
  final String url;

  Map<String, dynamic> toJson() => {'text': text, 'url': url};
}

/// 页面里的一个表单（搜索框通常在 `GET` 表单里）。
class PageForm {
  const PageForm({
    required this.action,
    required this.method,
    required this.fields,
  });
  final String action;
  final String method;

  /// 字段名 → 预填值。`value` 为空的也留着 —— 空值恰恰是留给关键词填的。
  final Map<String, String> fields;

  Map<String, dynamic> toJson() => {
    'action': action,
    'method': method,
    'fields': fields,
  };
}

/// 一次抓取的摘要。
class PageDigest {
  const PageDigest({
    required this.url,
    required this.finalUrl,
    required this.title,
    required this.text,
    required this.links,
    required this.forms,
    required this.bytes,
    required this.charset,
    required this.truncated,
  });

  final String url;
  final String finalUrl;
  final String title;
  final String text;
  final List<PageLink> links;
  final List<PageForm> forms;
  final int bytes;

  /// 服务端声明的编码（从 `Content-Type` 或 `<meta charset>` 猜），便于
  /// AI 判断「页面是乱码还是本来就这样」。
  final String charset;
  final bool truncated;

  Map<String, dynamic> toJson() => {
    'url': url,
    'finalUrl': finalUrl,
    'title': title,
    'text': text,
    'links': [for (final l in links) l.toJson()],
    'forms': [for (final f in forms) f.toJson()],
    'bytes': bytes,
    'charset': charset,
    'truncated': truncated,
  };
}

/// 把 HTML 压成 [PageDigest]。
///
/// [baseUrl] 用于把相对链接补成绝对地址（传 `Net.get` 返回的 `finalUrl`，
/// 有跳转时才是对的）。
/// [maxChars] 是文本预算：模型上下文有限，整页塞进去只会把有用的那段挤掉。
PageDigest digestHtml(
  String html, {
  required String baseUrl,
  String? finalUrl,
  int maxChars = 8000,
  int maxLinks = 60,
}) {
  final native = PageReaderNative.digest(html);
  if (native != null) {
    return _digestFromNative(
      html: html,
      baseUrl: baseUrl,
      finalUrl: finalUrl,
      maxChars: maxChars,
      maxLinks: maxLinks,
      n: native,
    );
  }
  final root = html_parser.parse(html);
  // 先取 charset：原实现放在后面，但此时 head > meta 已被移除，
  // 标准 <head><meta charset="utf-8"> 永远取不到（charset 恒为空）。
  final charset =
      root.querySelector('meta[charset]')?.attributes['charset']?.trim() ?? '';
  // 这些标签里的文本一律不是给人读的：脚本、样式、内联 SVG 路径、
  // 模板占位。留着只会把预算吃光。
  for (final n in root.querySelectorAll(
    'script, style, noscript, svg, iframe, template, head > meta',
  )) {
    n.remove();
  }

  final title = _squash(
    root.querySelector('title')?.text ?? '',
  );
  final raw = StringBuffer();
  final body = root.body ?? root.documentElement;
  if (body != null) _walk(body, raw);
  var text = _clean(raw.toString());

  final clipped = _clipText(text, maxChars);
  text = clipped.text;
  final truncated = clipped.truncated;

  final links = <PageLink>[];
  final seen = <String>{};
  for (final a in root.querySelectorAll('a[href]')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty || href.startsWith('javascript:') || href == '#') {
      continue;
    }
    final abs = resolveUrl(baseUrl, href);
    if (abs.isEmpty || !seen.add(abs)) continue;
    final label = _squash(a.text);
    // 没文字的链接（纯图标按钮）对 AI 毫无信息量，只会挤掉有文字的。
    if (label.isEmpty) continue;
    links.add(
      PageLink(
        text: label.length > 80 ? label.substring(0, 80) : label,
        url: abs,
      ),
    );
    if (links.length >= maxLinks) break;
  }

  final forms = <PageForm>[];
  for (final f in root.querySelectorAll('form')) {
    final fields = <String, String>{};
    for (final inp in f.querySelectorAll('input, select, textarea')) {
      final name = (inp.attributes['name'] ?? '').trim();
      if (name.isEmpty) continue;
      final type = (inp.attributes['type'] ?? '').toLowerCase();
      if (type == 'submit' || type == 'button' || type == 'image') continue;
      fields[name] = (inp.attributes['value'] ?? '').trim();
    }
    if (fields.isEmpty) continue;
    forms.add(
      PageForm(
        action: resolveUrl(baseUrl, (f.attributes['action'] ?? '').trim()),
        method: (f.attributes['method'] ?? 'get').toUpperCase(),
        fields: fields,
      ),
    );
    if (forms.length >= 6) break;
  }

  return PageDigest(
    url: baseUrl,
    finalUrl: finalUrl ?? baseUrl,
    title: title,
    text: text,
    links: links,
    forms: forms,
    bytes: html.length,
    charset: charset,
    truncated: truncated,
  );
}

/// 按 maxChars 预算做「头 55% + 尾 45%」截断。
({String text, bool truncated}) _clipText(String text, int maxChars) {
  if (text.length <= maxChars) return (text: text, truncated: false);
  // 头 55% + 尾 45%：搜索表单和翻页常压在页面最下面。
  final headLen = (maxChars * 0.55).round();
  final tailLen = maxChars - headLen;
  final dropped = text.length - maxChars;
  return (
    text:
        '${text.substring(0, headLen)}\n'
        '…（中间省略 $dropped 字）…\n'
        '${text.substring(text.length - tailLen)}',
    truncated: true,
  );
}

PageDigest _digestFromNative({
  required String html,
  required String baseUrl,
  required String? finalUrl,
  required int maxChars,
  required int maxLinks,
  required PageDigestRawData n,
}) {
  final clipped = _clipText(n.text, maxChars);
  final links = <PageLink>[];
  final seen = <String>{};
  for (final raw in n.links) {
    final abs = resolveUrl(baseUrl, raw.href);
    if (abs.isEmpty || !seen.add(abs)) continue;
    final label = raw.text;
    if (label.isEmpty) continue;
    links.add(
      PageLink(
        text: label.length > 80 ? label.substring(0, 80) : label,
        url: abs,
      ),
    );
    if (links.length >= maxLinks) break;
  }
  final forms = <PageForm>[];
  for (final f in n.forms) {
    final fields = <String, String>{};
    for (final field in f.fields) {
      fields[field.name] = field.value;
    }
    if (fields.isEmpty) continue;
    forms.add(
      PageForm(
        action: resolveUrl(baseUrl, f.action),
        method: f.methodPresent ? f.methodRaw.toUpperCase() : 'GET',
        fields: fields,
      ),
    );
    if (forms.length >= 6) break;
  }
  return PageDigest(
    url: baseUrl,
    finalUrl: finalUrl ?? baseUrl,
    title: n.title,
    text: clipped.text,
    links: links,
    forms: forms,
    bytes: html.length,
    charset: n.charset,
    truncated: clipped.truncated,
  );
}

/// 把相对地址补成绝对地址；非法地址原样返回（宁可给个坏链，也别吞掉）。
String resolveUrl(String base, String href) {
  final h = href.trim();
  if (h.isEmpty) return base;
  try {
    return Uri.parse(base).resolve(h).toString();
  } catch (_) {
    return h;
  }
}

const Set<String> _blockTags = {
  'address',
  'article',
  'aside',
  'blockquote',
  'br',
  'dd',
  'div',
  'dl',
  'dt',
  'fieldset',
  'figcaption',
  'figure',
  'footer',
  'form',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hr',
  'li',
  'main',
  'nav',
  'ol',
  'p',
  'pre',
  'section',
  'table',
  'tbody',
  'tr',
  'ul',
};

void _walk(dom.Node node, StringBuffer out) {
  if (node is dom.Text) {
    out.write(node.text);
    return;
  }
  if (node is dom.Element) {
    final tag = node.localName ?? '';
    // 表格的单元格不进 [_blockTags]：一行拆成多行反而看不出哪列是哪列。
    final block = _blockTags.contains(tag);
    if (block) out.write('\n');
    for (final c in node.nodes) {
      _walk(c, out);
    }
    if (block) out.write('\n');
    return;
  }
  for (final c in node.nodes) {
    _walk(c, out);
  }
}

/// 收空白：`&nbsp;` → 空格，连续空白压一个，行首尾 trim，空行最多一行。
String _clean(String s) {
  var t = s.replaceAll('\u00a0', ' ').replaceAll('\r', '');
  t = t.replaceAll(_kSpaceTabRe, ' ');
  final lines = <String>[];
  for (final line in t.split('\n')) {
    final v = line.trim();
    if (v.isEmpty) {
      if (lines.isNotEmpty && lines.last.isNotEmpty) lines.add('');
      continue;
    }
    lines.add(v);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

/// 单行收口（标题 / 链接文字用）。
String _squash(String s) =>
    s.replaceAll('\u00a0', ' ').replaceAll(_kWsRe, ' ').trim();
