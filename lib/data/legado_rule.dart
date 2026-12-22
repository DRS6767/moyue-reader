/// Legado(阅读) / 异次元 书源规则解析器。
///
/// 与 [RuleEngine] 的区别是 **`@` 的语义**：
///   - RuleEngine：`a@href` 的 `@` 是「取属性」，`@` 只出现一次；
///   - Legado：`@` 是「逐层下钻」，`class.list_ul@tag.li` 表示先取 .list_ul
///     再取它下面的 li。字段级规则最后一段才是提取器（text / href / html）。
///
/// 支持语法：
///   `class.名称`            类选择器（多个类用空格分隔，视为同时满足）
///   `id.名称`               id 选择器
///   `tag.标签`              标签名
///   `选择器.0` / `!0`       索引（0 起始，支持负数，-1 为最后一个）
///   `@css:选择器`           显式 CSS
///   `text` `textNodes` `html` `all` `ownText`   文本/结构提取
///   `href` `src` `content` 等                   属性提取
///   `&&` 合并   `||` 取第一个非空   `##正则##替换` 净化
///   `children`             取全部子元素
///
/// 明确不支持（返回 [unsupported]）：
///   `@js:` / `<js>`、`@XPath:`、`@json:`、`$..` JSONPath、`:regex`。
///   这些需要 JS 运行时或 XPath 引擎，缺了就会静默返回空串，
///   所以调用方必须先判断 [unsupported] 再决定要不要用这个源。
library;

import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/dom.dart';

import 'css_matcher.dart';

/// 一段规则求值后的状态，供体检/导入时判断「这个字段到底能不能用」。
enum RuleStatus { ok, empty, unsupported }

class RuleResult {
  const RuleResult(this.value, this.status);
  final String value;
  final RuleStatus status;

  static const RuleResult none = RuleResult('', RuleStatus.empty);
  static const RuleResult unsupported = RuleResult('', RuleStatus.unsupported);
}

/// 提取器：这些词出现在某一段时代表「从当前节点取值」，不再往下选。
const Set<String> _extractors = {
  'text',
  'textnodes',
  'owntext',
  'html',
  'all',
  'ownhtml',
};

/// 属性取值：出现在某一段时直接读属性。
const Set<String> _attrNames = {
  'href',
  'src',
  'content',
  'title',
  'alt',
  'value',
  'onclick',
  'data-src',
  'data-original',
  'data-lazy-src',
  'data-echo',
  'data-url',
  'data-id',
  'class',
  'id',
  'style',
  'name',
  'datetime',
  'poster',
};

/// HTML 标签名：出现在 `@` 之后时按「下级选择器」而不是「属性名」处理。
const Set<String> _htmlTags = {
  'a',
  'abbr',
  'address',
  'article',
  'aside',
  'audio',
  'b',
  'blockquote',
  'body',
  'br',
  'button',
  'canvas',
  'caption',
  'center',
  'code',
  'col',
  'dd',
  'del',
  'details',
  'div',
  'dl',
  'dt',
  'em',
  'fieldset',
  'figcaption',
  'figure',
  'font',
  'footer',
  'form',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'head',
  'header',
  'hr',
  'html',
  'i',
  'iframe',
  'img',
  'input',
  'label',
  'legend',
  'li',
  'link',
  'main',
  'map',
  'meta',
  'nav',
  'noscript',
  'object',
  'ol',
  'option',
  'p',
  'param',
  'pre',
  'q',
  's',
  'script',
  'section',
  'select',
  'small',
  'source',
  'span',
  'strong',
  'style',
  'sub',
  'summary',
  'sup',
  'svg',
  'table',
  'tbody',
  'td',
  'textarea',
  'tfoot',
  'th',
  'thead',
  'title',
  'tr',
  'u',
  'ul',
  'video',
  'amp-img',
  'amp-carousel',
  'picture',
  'path',
};

class LegadoRule {
  LegadoRule._();

  /// 去掉规则尾部的 `@Header:{Referer:host}`。
  ///
  /// 异次元的图片/封面规则大量写成
  /// `class.item@tag.img@data-src@Header:{Referer:"http://zcymh.com/"}`，
  /// 这一段是**请求头指令**而不是选择器。不剥掉的话 `@` 分段会多出一段
  /// `Header:{...}`，被当成属性名或选择器，整条规则取不到值。
  static String stripHeader(String rule) {
    final i = rule.indexOf('@Header:');
    if (i < 0) return rule;
    var rest = rule.substring(i + 8).trim();
    if (rest.startsWith('{')) {
      var depth = 0;
      var end = -1;
      for (var j = 0; j < rest.length; j++) {
        if (rest[j] == '{') {
          depth++;
        } else if (rest[j] == '}') {
          depth--;
          if (depth == 0) {
            end = j;
            break;
          }
        }
      }
      rest = end >= 0 ? rest.substring(end + 1) : '';
    } else {
      rest = '';
    }
    return (rule.substring(0, i) + rest).trim();
  }

  /// 取出规则里的请求头指令，例如 `{'Referer': 'http://zcymh.com/'}`。
  ///
  /// 值里可以写 `host` / `baseUrl` 占位，分别替换成站点域名与站点根地址。
  static Map<String, String> headersOf(String rule, {String baseUrl = ''}) {
    final out = <String, String>{};
    final i = rule.indexOf('@Header:');
    if (i < 0) return out;
    var rest = rule.substring(i + 8).trim();
    if (!rest.startsWith('{')) return out;
    final end = rest.indexOf('}');
    if (end < 0) return out;
    final body = rest.substring(1, end);

    final host = Uri.tryParse(baseUrl)?.host ?? '';
    final hostVal = host.isEmpty ? baseUrl : host;
    final baseVal = baseUrl.replaceAll(_kTrailingSlashRe, '');
    for (final item in body.split(',')) {
      final colon = item.indexOf(':');
      if (colon <= 0) continue;
      var k = item.substring(0, colon).trim();
      var v = item.substring(colon + 1).trim();
      if (k.length >= 2 &&
          ((k.startsWith('"') && k.endsWith('"')) ||
              (k.startsWith("'") && k.endsWith("'")))) {
        k = k.substring(1, k.length - 1);
      }
      if (v.length >= 2 &&
          ((v.startsWith('"') && v.endsWith('"')) ||
              (v.startsWith("'") && v.endsWith("'")))) {
        v = v.substring(1, v.length - 1);
      }
      if (k.isEmpty || v.isEmpty) continue;
      v = v
          .replaceAll('host', hostVal)
          .replaceAll('baseUrl', baseVal);
      out[k] = v;
    }
    return out;
  }

  // 热路径上反复用的正则：Dart 每次 `RegExp(pattern)` 都要现编一遍。
  // 聚合搜索一轮里，同一本书源的字段规则会对每个结果项各 evaluate 一次，
  // 以前一次 evaluate 要现编 5~6 个正则 + 解析一遍规则串。
  static final RegExp _jsPrefixRe = RegExp(r'^(var|let|const|function)\s');
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _identRe = RegExp(r'^[a-zA-Z][\w-]*$');
  static final RegExp _bangRe = RegExp(r'!(-?\d+)$');
  static final RegExp _dotRe = RegExp(r'\.(-?\d+)$');
  static final RegExp _escapeRe = RegExp(r'([^\w\-\u4e00-\u9fa5])');
  static final RegExp _groupRe = RegExp(r'\$(\d+)');
  static final RegExp _kOptionalRe = RegExp(r'<([^<>]*)>');
  static final RegExp _kUnresolvedRe = RegExp(r'\{\{[^{}]*\}\}');
  static final RegExp _kTrailingSlashRe = RegExp(r'/+$');
  static final RegExp _kTplPlaceholderRe = RegExp(r'\{(\w+)\}');
  static final RegExp _kLeftoverBraceRe = RegExp(r'\{\w+\}');
  static final RegExp _kOnclickCallRe = RegExp(
    '([A-Za-z_\$][\\w\$]*)\\s*\\(\\s*[\'"]?(\\d+)[\'"]?\\s*\\)',
  );
  static final RegExp _kReadRewriteRe = RegExp(
    'read_rewrite\\s*=\\s*[\'"]([^\'"]*\\{cid\\}[^\'"]*)[\'"]',
  );
  static final RegExp _kAnyTplRe = RegExp('[\'"]([^\'"]*\\{cid\\}[^\'"]*)[\'"]');
  static final RegExp _kVarAssignRe = RegExp(
    '([A-Za-z_\$][\\w\$.]*)\\s*=\\s*[\'"]([\\w-]+)[\'"]',
  );

  /// 页面级 onclick 脚本上下文缓存（按根节点身份）。一章目录页上千个
  /// `onclick=read_tz(...)` 链接共享同一份 `<script>`，旧实现每个链接都把
  /// 所有脚本文本取出来扫两遍正则、再 join 扫变量表，1448 章就是上千次
  /// 全页脚本扫描。模板/变量表只取决于根节点，按根节点缓存即可。
  static final Expando<_OnclickScripts> _onclickCache =
      Expando<_OnclickScripts>('legado-onclick');

  static _OnclickScripts _onclickScripts(Element scope) {
    final hit = _onclickCache[scope];
    if (hit != null) return hit;
    final texts = <String>[];
    for (final s in scope.querySelectorAll('script')) {
      final js = s.text;
      if (js.isNotEmpty) texts.add(js);
    }
    String? tpl;
    for (final js in texts) {
      tpl ??= _kReadRewriteRe.firstMatch(js)?.group(1);
      if (tpl != null) break;
    }
    if (tpl == null) {
      for (final js in texts) {
        final m = _kAnyTplRe.firstMatch(js);
        if (m != null) {
          tpl = m.group(1);
          break;
        }
      }
    }
    if (tpl == null || tpl.isEmpty) {
      final empty = _OnclickScripts(null, const {});
      _onclickCache[scope] = empty;
      return empty;
    }
    final vars = <String, String>{};
    for (final m in _kVarAssignRe.allMatches(texts.join('\n'))) {
      vars[m.group(1)!] = m.group(2)!;
      final short = m.group(1)!.split('.').last;
      vars.putIfAbsent(short, () => m.group(2)!);
    }
    final info = _OnclickScripts(tpl, vars);
    _onclickCache[scope] = info;
    return info;
  }

  /// 搜索关键词的 URL 编码缓存：一次聚合搜索会给几百个书源逐个 fillTemplate，
  /// 同一个关键词的 UTF-8 / GBK 编码以前每次现算（含 fast_gbk 编码），很浪费。
  static final Map<String, (String, String)> _queryCache = {};
  static (String, String) _queryParts(String key) {
    final hit = _queryCache[key];
    if (hit != null) return hit;
    final parts = (Uri.encodeQueryComponent(key), _gbkQuery(key));
    if (_queryCache.length >= 32) _queryCache.clear();
    _queryCache[key] = parts;
    return parts;
  }

  /// 同上：`unsupported` 也是纯函数，且每次 `evaluate` 都要先问一遍
  /// （实测一次约 3.7µs，大部分花在 `RegExp.hasMatch` 的固定开销上）。
  static final Map<String, bool> _unsupportedCache = <String, bool>{};

  /// 规则是否依赖本引擎无法执行的能力。
  static bool unsupported(String rule) {
    final cached = _unsupportedCache[rule];
    if (cached != null) return cached;
    final out = _unsupportedUncached(rule);
    if (_unsupportedCache.length >= 1024) _unsupportedCache.clear();
    _unsupportedCache[rule] = out;
    return out;
  }

  static bool _unsupportedUncached(String rule) {
    final r = stripHeader(rule.trim());
    if (r.isEmpty) return false;
    if (r.startsWith('\$') || r.contains('\$.')) return true;
    // 异次元把规则整体加密成 `:_H006_<base64>`，没有它的私钥解不开，
    // 只能当不支持处理（这类源通常只有「目录/图片」两步被加密）。
    if (r.startsWith(':_')) return true;
    // 裸 JS 片段：有些源直接把 `var text = result.match(...)` 写进规则
    if (_jsPrefixRe.hasMatch(r)) return true;
    if (r.contains('result.match(') ||
        r.contains('result.replace(') ||
        r.contains('java.')) {
      return true;
    }
    // 包括混在规则中段的脚本：前面部分虽然能解析，但少了脚本加工，
    // 结果会不完整（典型是「列表取到了但名字拼错」），一律按不支持处理。
    if (r.contains('@js:') || r.contains('<js>')) return true;
    if (r.contains('@XPath:') || r.contains('@json:')) return true;
    return false;
  }

  /// 取元素列表（bookList / chapterList）。
  ///
  /// [baseUrl] 只为调用方签名一致保留，列表本身不解析链接。
  static List<Element> selectNodes(String rule, Node? ctx, [String? baseUrl]) {
    if (ctx == null) return const [];
    final r = stripHeader(rule.trim());
    if (r.isEmpty || unsupported(r)) return const [];

    for (final alt in _splitOr(r)) {
      final nodes = _selectOne(alt, ctx);
      if (nodes.isNotEmpty) return nodes;
    }
    return const [];
  }

  /// 取单个字符串（书名 / 作者 / 链接 / 正文）。
  static String extract(String rule, Node? ctx, String baseUrl) =>
      evaluate(rule, ctx, baseUrl).value;

  /// 和 [extract] 一样，但把「不支持 / 空」也带出来。
  static RuleResult evaluate(String rule, Node? ctx, String baseUrl) {
    if (ctx == null) return RuleResult.none;
    final r = stripHeader(rule.trim());
    if (r.isEmpty) return RuleResult.none;
    if (unsupported(r)) return RuleResult.unsupported;

    // 1) 净化和取值分开：## 之后是正则替换
    final hashParts = _splitClean(r);
    final body = hashParts[0];

    var text = _evalOr(body, ctx);
    var sawUnsupported = text == _unsupportedSentinel;
    if (sawUnsupported) text = '';

    // 2) 链式净化 ##pattern##replacement##
    for (var i = 1; i < hashParts.length; i += 2) {
      final pattern = hashParts[i];
      final repl = (i + 1 < hashParts.length) ? hashParts[i + 1] : '';
      if (pattern.isEmpty) continue;
      try {
        final re = _cleanRegExp(pattern);
        if (re == null) continue;
        text = text.replaceAllMapped(re, (m) => _expandGroups(repl, m));
      } catch (_) {}
    }

    text = text.trim();
    if (sawUnsupported && text.isEmpty) return RuleResult.unsupported;
    return RuleResult(text, text.isEmpty ? RuleStatus.empty : RuleStatus.ok);
  }

  static const String _unsupportedSentinel = '\u0000unsupported';

  /// `##正则##替换` 里的净化正则按 pattern 缓存编译结果（非法 pattern 缓存为 null）。
  static final Map<String, RegExp?> _cleanReCache = <String, RegExp?>{};

  static RegExp? _cleanRegExp(String pattern) {
    if (_cleanReCache.containsKey(pattern)) return _cleanReCache[pattern];
    RegExp? re;
    try {
      re = RegExp(pattern, multiLine: true);
    } catch (_) {
      re = null;
    }
    if (_cleanReCache.length >= 256) _cleanReCache.clear();
    _cleanReCache[pattern] = re;
    return re;
  }

  /// 净化替换串里的 `$1` / `$2`：Dart 的 replaceAll 不认组引用，
  /// 而 Legado 规则里大量用它拼封面地址。
  static String _expandGroups(String repl, Match m) {
    if (!repl.contains('\$')) return repl;
    return repl.replaceAllMapped(_groupRe, (x) {
      final i = int.tryParse(x.group(1)!) ?? 0;
      if (i <= 0 || i > m.groupCount) return '';
      return m.group(i) ?? '';
    });
  }

  /// 展开搜索地址模板。
  ///
  /// Legado 的模板除了 `{{key}}` 还有两种特殊写法：
  ///   `<,&p={{page}}>`  可选段，尖括号本身要丢掉
  ///   `{{page}}`         页码，本引擎只搜第一页，恒为 1
  /// 尖括号如果原样拼进 URL，请求会直接变成畸形地址（服务器返回错误页），
  /// 搜出来就是「无结果」，很容易被误判成源失效。
  static String fillTemplate(
    String tpl, {
    required String key,
    String page = '1',
    String baseUrl = '',
  }) {
    var out = tpl;
    // 可选段：能展开就保留内容，展不开整段丢掉
    out = out.replaceAllMapped(_kOptionalRe, (m) {
      final inner = m.group(1) ?? '';
      final expanded = _fillVars(inner, key, page, baseUrl);
      return expanded.contains('{{') ? '' : expanded;
    });
    out = _fillVars(out, key, page, baseUrl);
    // 剩下的 {{...}} 都是 JS 表达式（{{new Date()}} 之类），没有运行时，
    // 留着会把 URL 写坏，直接剔除。
    return out.replaceAll(_kUnresolvedRe, '');
  }

  static String _fillVars(String s, String key, String page, String baseUrl) {
    // GBK 站（杰奇系 `search.php?searchkey=` 最常见）：关键词必须按 GBK 转成
    // `%B6%F1...`，发 UTF-8 的 `%E6%81%B6...` 它认不出来 —— 表现为「搜不到」，
    // 不是「站坏了」。所以多给一个 `{{keyGBK}}`，源里想用就写它。
    final (k, gbkKey) = _queryParts(key);
    return s
        .replaceAll('{{keyGBK}}', gbkKey)
        .replaceAll('{{key}}', k)
        .replaceAll('{{searchKey}}', k)
        .replaceAll('searchKey', k)
        .replaceAll('%s', k)
        .replaceAll('{{page}}', page)
        .replaceAll('{{baseUrl}}', baseUrl.replaceAll(_kTrailingSlashRe, ''))
        .replaceAll('{{host}}', Uri.tryParse(baseUrl)?.host ?? '');
  }

  /// 把关键词按 GBK 编码成百分号转义串；编不了（生僻 emoji 等）退回 UTF-8。
  static String _gbkQuery(String key) {
    try {
      final bytes = gbk.encode(key);
      final sb = StringBuffer();
      for (final b in bytes) {
        sb
          ..write('%')
          ..write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
      return sb.toString();
    } catch (_) {
      return Uri.encodeQueryComponent(key);
    }
  }

  /// 切出「取值规则 | 净化正则 | 替换文本」。
  ///
  /// Legado 用 `##`，异次元用单个 `#`：`class.update-time@text#^.*?更新至\s*`。
  /// 单个 `#` 不能无脑切 —— `#content@html` 里的 `#` 是 id 选择器，
  /// 所以只在「最后一个 @ 之后」才认它是净化分隔符。
  static List<String> _splitClean(String r) {
    if (r.contains('##')) return r.split('##');
    final at = r.lastIndexOf('@');
    if (at < 0) return [r];
    final hash = r.indexOf('#', at + 1);
    if (hash < 0) return [r];
    return [r.substring(0, hash), r.substring(hash + 1)];
  }

  static String _evalOr(String body, Node ctx) {
    for (final alt in _splitOr(body)) {
      final v = _evalAnd(alt, ctx);
      if (v.isEmpty) continue;
      if (v == _unsupportedSentinel) return v;
      return v;
    }
    return '';
  }

  /// 按「或」切分，同时认 `||`（Legado）和单 `|`（异次元）。
  ///
  /// 单竖线是异次元的写法：`id.big-pic@tag.img@src|class.imgcont@tag.p@tag.img@src`。
  /// 先按 `||` 切可以保证 `||` 不会被单竖线拆成两个空段。
  static List<String> _splitOr(String s) {
    final out = <String>[];
    for (final a in _splitTop(s, '||')) {
      for (final b in _splitTop(a, '|')) {
        final t = b.trim();
        if (t.isNotEmpty) out.add(t);
      }
    }
    return out.isEmpty ? <String>[s] : out;
  }

  static String _evalAnd(String body, Node ctx) {
    final parts = _splitTop(body, '&&');
    if (parts.length == 1) return _evalAt(parts[0], ctx);
    final buf = StringBuffer();
    for (final p in parts) {
      final v = _evalAt(p, ctx);
      if (v.isEmpty) continue;
      if (v == _unsupportedSentinel) continue;
      if (buf.isNotEmpty) buf.write('\n');
      buf.write(v);
    }
    return buf.toString();
  }

  static String _evalAt(String part, Node ctx) {
    final steps = _parse(part);
    if (steps.isEmpty) return '';
    if (steps.first.unsupported) return _unsupportedSentinel;

    var nodes = <Element>[];
    final root = _asElement(ctx);
    if (root != null) nodes.add(root);

    for (final st in steps) {
      if (st.textOf != null) {
        final picked = _selectByText(nodes, st.textOf!);
        if (picked.isEmpty) return '';
        nodes = picked;
        continue;
      }
      if (st.extract != null || st.attribute != null) {
        // 文本类提取要把多个节点拼起来（一个 #content 下常有多个 <p>），
        // 属性类只取第一个非空（多节点的 href 拼起来没有意义）。
        final isText =
            st.extract == 'text' ||
            st.extract == 'textnodes' ||
            st.extract == 'owntext';
        final isHtml =
            st.extract == 'html' ||
            st.extract == 'all' ||
            st.extract == 'ownhtml';
        final buf = StringBuffer();
        for (final n in nodes) {
          final v = st.extract != null
              ? _extractValue(n, st.extract!)
              : _attrValue(n, st.attribute!);
          final t = v.trim();
          if (t.isEmpty) continue;
          if (!isText && !isHtml) return t;
          if (buf.isNotEmpty) buf.write(isHtml ? '\n' : ' ');
          buf.write(t);
        }
        return buf.toString();
      }

      final next = <Element>[];
      if (st.children) {
        for (final n in nodes) {
          next.addAll(n.children);
        }
      } else if (st.selector.isEmpty) {
        next.addAll(nodes);
      } else {
        for (final n in nodes) {
          try {
            next.addAll(CssMatcher.selectAll(n, st.selector));
          } catch (_) {}
        }
      }
      if (st.index != null) {
        if (next.isEmpty) return '';
        final i = st.index! < 0 ? next.length + st.index! : st.index!;
        if (i < 0 || i >= next.length) return '';
        nodes = [next[i]];
      } else {
        nodes = next;
      }
      if (nodes.isEmpty) return '';
    }

    for (final n in nodes) {
      final t = _extractValue(n, 'text');
      if (t.trim().isNotEmpty) return t.trim();
    }
    return '';
  }

  /// `text.关键词` 的求值：在 [scopes] 的后代里找**可见文本包含关键词**的元素，
  /// 只保留最深的那些（父节点整段文本也含关键词，但它只是容器）。
  ///
  /// 为什么取最深的：书页上「点击阅读」这个文案，`<div id="BasicOperation">`
  /// 的整段文本也包含它，`<a href="/Novel/400498/MainIndex/">` 也包含。要的是
  /// 那个 `a` —— 只有它带 `href`。取最深就是这个语义，不需要额外猜层级。
  static List<Element> _selectByText(Iterable<Element> scopes, String keyword) {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];

    Element? exact;
    Element? loose;

    /// 返回本节点子树里是否有命中；命中且子节点都不命中 -> 本节点最内层。
    bool walk(Element e) {
      if (exact != null) return true;
      var childHit = false;
      for (final c in e.children) {
        if (walk(c)) childHit = true;
        if (exact != null) return true;
      }
      // 后代已命中时本节点不会成为候选（判据是 hit && !childHit），
      // 也不用再拼一次本节点整段文本。
      if (childHit) return true;
      final own = e.text.replaceAll(_wsRe, ' ').trim();
      if (own == kw) {
        exact = e;
        return true;
      }
      if (own.contains(kw)) {
        loose ??= e;
        return true;
      }
      return false;
    }

    for (final s in scopes) {
      walk(s);
      if (exact != null) break;
    }

    // 文本全等优先，其次才退化到包含。取**第一条** —— 与 Legado 的
    // `selectElementByText` 语义一致：它就是「找第一个文本符合的元素」。
    //
    // 不能把所有命中都返回：书页上「点击阅读」既是目录按钮，也可能出现在
    // 「继续阅读」区块，全都返回时属性提取取到的是靠前那条章节链接，
    // 目录地址就求成了某一章的地址（实测 sfacg 求成 `/c/4771109/`）。
    final hitEl = exact ?? loose;
    if (hitEl == null) return const [];

    // 连同祖先链一起返回，由内向外排列。
    //
    // 为什么要带祖先：`<a href="/x"><span>下一页</span></a>` 这种结构里，文本
    // 落在 `span` 上，可 `href` 长在 `a` 上。只给最内层那个，属性提取就落空。
    // 带链之后：文本提取取最内层（正确），属性提取取第一个带该属性的祖先
    // （也正确）—— 两条路都不用额外猜。
    final out = <Element>[];
    Node? cur = hitEl;
    while (cur is Element) {
      out.add(cur);
      cur = cur.parent;
    }
    return out;
  }

  /// 列表场景：忽略最后一段提取器，返回选中的元素。
  static List<Element> _selectOne(String rule, Node ctx) {
    final steps = _parse(rule.trim());
    if (steps.isEmpty) return const [];
    if (steps.first.unsupported) return const [];

    var nodes = <Element>[];
    final root = _asElement(ctx);
    if (root != null) nodes.add(root);

    for (final st in steps) {
      if (st.textOf != null) {
        final picked = _selectByText(nodes, st.textOf!);
        if (picked.isEmpty) return const [];
        nodes = picked;
        continue;
      }
      if (st.extract != null || st.attribute != null) break;
      final next = <Element>[];
      if (st.children) {
        for (final n in nodes) {
          next.addAll(n.children);
        }
      } else if (st.selector.isEmpty) {
        next.addAll(nodes);
      } else {
        for (final n in nodes) {
          try {
            next.addAll(CssMatcher.selectAll(n, st.selector));
          } catch (_) {}
        }
      }
      if (st.index != null) {
        if (next.isEmpty) return const [];
        final i = st.index! < 0 ? next.length + st.index! : st.index!;
        if (i < 0 || i >= next.length) return const [];
        nodes = [next[i]];
      } else {
        nodes = next;
      }
      if (nodes.isEmpty) return const [];
    }
    return nodes;
  }

  // ---------------- 分段解析 ----------------

  /// `_parse` 的结果只取决于规则串，缓存住（上限 512 条，满了整体清空重来）。
  ///
  /// 【为什么】聚合搜索会对几百个书源、每个结果项 × 每个字段各调一次
  /// `evaluate`；同一串规则会被原样重复解析几百遍，每次都现编 4~5 个正则、
  /// 切一遍字符串。缓存后只剩一次 Map 查表。
  /// 规则串由书源/用户提供，长度有界；512 条封顶避免被异常输入撑爆内存。
  static final Map<String, List<_Step>> _parseCache = <String, List<_Step>>{};

  static List<_Step> _parse(String raw) {
    final hit = _parseCache[raw];
    if (hit != null) return hit;
    final steps = _parseUncached(raw) ?? const <_Step>[];
    if (_parseCache.length >= 512) _parseCache.clear();
    _parseCache[raw] = steps;
    return steps;
  }

  static List<_Step>? _parseUncached(String raw) {
    var r = stripHeader(raw.trim());
    if (r.isEmpty) return const [];

    if (r.startsWith('@css:')) {
      r = r.substring(5).trim();
      return [_Step.selector(r)];
    }
    if (r.startsWith('css:')) {
      r = r.substring(4).trim();
      return [_Step.selector(r)];
    }
    if (r.startsWith('@XPath:') ||
        r.startsWith('@json:') ||
        r.startsWith('@js:')) {
      return [_unsupportedStep];
    }
    if (r.startsWith('<js>')) return [_unsupportedStep];

    // @ 是层级分隔；遇到 @js: / @XPath: 就地截断（后面的脚本不执行）
    final segs = <String>[];
    final buf = StringBuffer();
    for (var i = 0; i < r.length; i++) {
      if (r[i] == '@') {
        final rest = r.substring(i);
        if (rest.startsWith('@js:') ||
            rest.startsWith('@XPath:') ||
            rest.startsWith('@json:') ||
            rest.startsWith('@css:')) {
          break;
        }
        segs.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.write(r[i]);
    }
    segs.add(buf.toString());

    final steps = <_Step>[];
    for (final seg in segs) {
      final st = _parseSegment(seg);
      if (st == null) continue;
      if (st.unsupported) return [_unsupportedStep];
      steps.add(st);
    }
    return steps;
  }

  static _Step? _parseSegment(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;

    // `text.关键词`：按可见文本定位元素。必须排在提取器判断之前 ——
    // `text` 是提取器，`text.xxx` 是选择器，两者只差一个点。
    if (s.length > 5 && s.substring(0, 5).toLowerCase() == 'text.') {
      final kw = s.substring(5).trim();
      if (kw.isEmpty) return null;
      return _Step.textOfFilter(kw);
    }

    final lower = s.toLowerCase();
    if (_extractors.contains(lower)) {
      return _Step.extract(lower);
    }
    if (lower == 'children') return _childrenStep;
    if (_attrNames.contains(lower)) {
      return _Step.attribute(lower);
    }

    // 纯标识符优先当属性名：漫画源的图片地址常写成
    // `tag.a@data-hreflink`、`class.lazy@data-src`，小说源也有整条规则
    // 只写 `data-href` 的（追书神器）。这类自定义属性名不可能预先枚举完。
    // 排除 HTML 标签名，否则 `div`、`a`、`@h1` 会被当成属性而选不到元素。
    if (_identRe.hasMatch(s) && !_htmlTags.contains(lower)) {
      return _Step.attribute(lower);
    }

    // 去掉末尾索引：.0 / !0 / .-1
    int? index;
    final bang = _bangRe.firstMatch(s);
    if (bang != null) {
      index = int.tryParse(bang.group(1)!);
      s = s.substring(0, bang.start).trim();
    } else {
      final dot = _dotRe.firstMatch(s);
      // 只有「剩余部分不是纯小数/类名」时才当索引：
      // .pure-u-1-1 这种类选择器末尾的数字前面不是 '.'，不会被误判
      if (dot != null) {
        index = int.tryParse(dot.group(1)!);
        s = s.substring(0, dot.start).trim();
      }
    }

    if (s.isEmpty) {
      // 只有索引：在当前节点集合里挑第 n 个
      return _Step.self(index);
    }

    // 异次元偶有 `tag.p.` / `class.list.` 这种尾部多一个点的写法，
    // 不去掉会拼出 `p.` 这类无效选择器，整条规则直接取不到值。
    while (s.endsWith('.') && s.length > 1) {
      s = s.substring(0, s.length - 1).trim();
    }
    if (s.endsWith('.')) return null;

    String sel;
    if (s.startsWith('class.')) {
      final rest = s.substring(6).trim();
      final classes = rest
          .split(_wsRe)
          .where((e) => e.isNotEmpty)
          .map((e) => '.${_escapeClass(e)}')
          .join();
      if (classes.isEmpty) return null;
      sel = classes;
    } else if (s.startsWith('id.')) {
      final rest = s.substring(3).trim();
      if (rest.isEmpty) return null;
      sel = '#${_escapeClass(rest.split(_wsRe).first)}';
    } else if (s.startsWith('tag.')) {
      final rest = s.substring(4).trim();
      final name = rest.split(_wsRe).first;
      if (name.isEmpty) return null;
      sel = _escapeClass(name);
    } else {
      sel = s;
    }

    return _Step.selector(sel, index: index);
  }

  static String _escapeClass(String s) =>
      s.replaceAll(_escapeRe, r'\$1');

  /// 顶层切分：跳过括号内的分隔符，避免把 `:contains(a||b)` 拆开。
  static List<String> _splitTop(String s, String sep) {
    final out = <String>[];
    var depth = 0;
    var inQuote = false;
    var start = 0;
    final sepLen = sep.length;
    final sep0 = sep.codeUnitAt(0);
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0x22 || c == 0x27) inQuote = !inQuote;
      if (inQuote) continue;
      if (c == 0x28 || c == 0x5B) depth++;
      if (c == 0x29 || c == 0x5D) depth--;
      if (depth == 0 && c == sep0 && (sepLen == 1 || s.startsWith(sep, i))) {
        out.add(s.substring(start, i));
        i += sepLen - 1;
        start = i + 1;
      }
    }
    out.add(s.substring(start));
    return out;
  }

  static Element? _asElement(Node? ctx) {
    if (ctx is Element) return ctx;
    if (ctx is Document) return ctx.body ?? ctx.documentElement;
    if (ctx is DocumentFragment) {
      for (final n in ctx.nodes) {
        if (n is Element) return n;
      }
    }
    return null;
  }

  static String _extractValue(Element e, String kind) {
    switch (kind) {
      case 'text':
      case 'textnodes':
        return e.text.replaceAll(_wsRe, ' ').trim();
      case 'owntext':
        return e.nodes
            .whereType<Text>()
            .map((t) => t.text)
            .join()
            .replaceAll(_wsRe, ' ')
            .trim();
      case 'html':
      case 'all':
      case 'ownhtml':
        return e.innerHtml;
      default:
        return e.text;
    }
  }

  static String _attrValue(Element e, String name) {
    if (name == 'content') {
      final c = e.attributes['content'];
      return (c ?? e.text).replaceAll(_wsRe, ' ').trim();
    }
    final v = e.attributes[name];
    if (v != null) return v.trim();
    if (name == 'src') {
      return (e.attributes['data-src'] ??
              e.attributes['data-original'] ??
              e.attributes['data-lazy-src'] ??
              '')
          .trim();
    }
    // ---- href 缺失时的 JS 兜底 ----
    //
    // 【为什么必须有】一整族笔趣阁模板把章节地址做成 JS 调用：
    //   `<li><a onclick="read_tz(26751809);" class="s">第一千四百四十八章 …</a></li>`
    // 标签上**没有 href**，地址由页面头部的脚本拼：
    //   `var read_aid='43215'; var read_bid='43';
    //    var read_rewrite='/{bid}/{aid}/{cid}.html';`
    // 实测 bqg89.com：书页第一屏 100 章是普通 `<a href>`，从第 2 页起
    // （`/43/43215/b1/` … `/b14/`）全都是 `onclick`。只认 `href` 的话，
    // 这条源装进 App 后全书只能看到前 100 章 —— 1448 章的书交付 100 章，
    // 而且验证器还会判它「通过」（首屏 100 章够过 5 章的合格线）。
    //
    // 判据顺序：先看 `read_rewrite`（最常见的变量名），再退到「页面里任何
    // 带 `{cid}` 的字符串模板」。只认 **同一页面内** 的模板，不猜地址规则。
    if (name == 'href') {
      final fromJs = _hrefFromOnclick(e);
      if (fromJs.isNotEmpty) return fromJs;
    }
    return '';
  }

  /// 从 `onclick="read_tz(123)"` + 页面脚本里的地址模板拼出章节地址。
  ///
  /// 例：`read_rewrite='/{bid}/{aid}/{cid}.html'`、`read_aid='43215'`、
  /// `read_bid='43'`、`read_tz(26751809)` → `/43/43215/26751809.html`。
  ///
  /// 找不到模板或取不到 id 时返回空串（**不猜**：猜错会造出一堆 404 章节）。
  static String _hrefFromOnclick(Element e) {
    final onclick = (e.attributes['onclick'] ?? '').trim();
    if (onclick.isEmpty) return '';

    // `read_tz(26751809)` / `read_url('123')` —— 取调用名和第一个参数。
    final call = _kOnclickCallRe.firstMatch(onclick);
    if (call == null) return '';
    final fn = call.group(1)!;
    final cid = call.group(2)!;
    if (fn.isEmpty || cid.isEmpty) return '';

    // 脚本只可能在本页（<script> 或 <head> 里），从根节点往上找。
    Element? root = e;
    while (root?.parent is Element) {
      root = root!.parent as Element;
    }
    final scope = root ?? e;

    final info = _onclickScripts(scope);
    final tpl = info.tpl;
    if (tpl == null) return '';
    final vars = info.vars;

    // 【占位符名和变量名常常不是一个拼法】实测 bqg89：
    // 模板写 `{bid}` / `{aid}`，变量却叫 `read_bid` / `read_aid`。
    // 严格按同名查会全部落空 —— 上面那版就是这样，拼出来永远是空串。
    // 所以再补一层：按「后缀」找唯一匹配（`read_bid` 的 `_` 之后就是 `bid`）。
    // 只在**唯一**命中时才用；多个候选说明这个站的名字有歧义，宁可放弃。
    String? lookup(String key) {
      final direct = vars[key];
      if (direct != null && direct.isNotEmpty) return direct;
      String? hit;
      for (final e in vars.entries) {
        final tail = e.key.contains('_')
            ? e.key.substring(e.key.lastIndexOf('_') + 1)
            : e.key;
        if (tail != key) continue;
        if (hit != null && hit != e.value) return null; // 歧义，放弃
        hit = e.value;
      }
      return hit;
    }

    var out = tpl;
    for (final m in _kTplPlaceholderRe.allMatches(tpl)) {
      final k = m.group(1)!;
      final v = k == 'cid' ? cid : lookup(k);
      if (v == null || v.isEmpty) return '';
      out = out.replaceAll('{$k}', v);
    }
    // 模板里还剩没替换的占位符 → 拼不完整，不返回半截地址。
    if (_kLeftoverBraceRe.hasMatch(out)) return '';
    return out;
  }
}

const _Step _childrenStep = _Step(children: true);
const _Step _unsupportedStep = _Step(unsupported: true);

class _OnclickScripts {
  const _OnclickScripts(this.tpl, this.vars);
  final String? tpl;
  final Map<String, String> vars;
}

class _Step {
  const _Step({
    this.selector = '',
    this.index,
    this.extract,
    this.attribute,
    this.textOf,
    this.children = false,
    this.unsupported = false,
  });

  factory _Step.selector(String sel, {int? index}) =>
      _Step(selector: sel, index: index);

  factory _Step.self(int? index) => _Step(index: index);

  factory _Step.extract(String kind) => _Step(extract: kind);

  factory _Step.attribute(String name) => _Step(attribute: name);

  /// 【v1.30.5】`text.点击阅读` —— 按**可见文本**定位元素，取最深的那一个。
  ///
  /// 这是 Legado 的一种独立写法，不是 `text` 提取器：`ruleBookInfo.tocUrl` 里
  /// 常见 `text.点击阅读@href`、`text.开始阅读@href`、`nextContentUrl` 里的
  /// `text.下一页@href`。内置 1288 个源里 535 个用到它，以前整段被当成
  /// 无效选择器丢掉 —— 目录地址求值为空，于是回落到「直接在书页上抓目录」，
  /// 书页上本来就没有章节列表，结果就是「目录一条也抓不到」。
  factory _Step.textOfFilter(String keyword) => _Step(textOf: keyword);

  final String selector;
  final int? index;
  final String? extract;
  final String? attribute;

  /// 非空时：在当前节点集的**后代**里按可见文本过滤，只保留最深的命中。
  final String? textOf;
  final bool children;
  final bool unsupported;
}
