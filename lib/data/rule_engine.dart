/// Legado(阅读) 规则引擎的一个可靠子集。
///
/// 支持语法：
///   CSS 选择器                    `#list > dl > dd > a`
///   @属性                         `a@text` / `a@href` / `div@html`
///   纯属性                        `text` / `href`（作用于当前节点）
///   索引                          `a[0]` / `a[-1]`
///   && 合并                       `a@text&&b@text`
///   || 取第一个非空                `a@text||b@text`
///   ## 净化                       `a@text##\s+## `
/// 不支持 @js: / @json: — 这类规则由站点特定脚本实现，遇到直接跳过。
library;

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import 'css_matcher.dart';
import 'content_cleaner.dart';
import 'parse_native.dart' as pn;
import 'url_util.dart';

const Set<String> _attrNames = {
  'text',
  'href',
  'src',
  'html',
  'content',
  'title',
  'alt',
  'value',
  'onclick',
  'data-src',
  'data-original',
  'data-id',
  'class',
  'id',
};

class RuleEngine {
  static final RegExp _kIndexSuffixRe = RegExp(r'\[(-?\d+)\]$');
  static final RegExp _kGroupRefRe = RegExp(r'\$(\d+)');

  /// `##正则##替换` 的编译缓存：以前每次 extract 都现编 RegExp，规则字段
  /// 一多就反复付编译成本。非法 pattern 缓存为 null，避免每轮抛异常。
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

  /// Legado 的 `##pattern##replacement` 支持 `$1` 组引用；Dart 的 replaceAll
  /// 只认字面量，必须用 replaceAllMapped 自己展开。
  static String _expandGroups(String repl, Match m) {
    if (!repl.contains('\$')) return repl;
    return repl.replaceAllMapped(_kGroupRefRe, (x) {
      final i = int.tryParse(x.group(1)!) ?? 0;
      if (i <= 0 || i > m.groupCount) return '';
      return m.group(i) ?? '';
    });
  }

  /// 判断规则里是否含不支持的脚本段
  static bool hasScript(String rule) =>
      rule.contains('@js:') || rule.contains('@json:');

  /// 取元素列表（用于 bookList / chapterList）
  static List<Element> selectList(String rule, Node? ctx, String baseUrl) {
    if (rule.trim().isEmpty) return const [];
    final cleaned = rule.trim();

    // 列表规则里也允许 || 兜底
    for (final alt in cleaned.split('||')) {
      final nodes = _selectOne(alt.trim(), ctx);
      if (nodes.isNotEmpty) return nodes;
    }
    return const [];
  }

  static List<Element> _selectOne(String rule, Node? ctx) {
    if (rule.isEmpty) return const [];
    // 去掉 ## 之后的部分
    var r = rule;
    final hash = r.indexOf('##');
    if (hash >= 0) r = r.substring(0, hash);
    // 去掉 @ 之后的部分
    final at = r.indexOf('@');
    if (at >= 0) r = r.substring(0, at);
    r = r.trim();
    if (r.isEmpty) {
      final e = _asElement(ctx);
      return e == null ? const [] : [e];
    }

    // 索引 a[0]
    int? index;
    final m = _kIndexSuffixRe.firstMatch(r);
    if (m != null) {
      index = int.tryParse(m.group(1)!);
      r = r.substring(0, m.start).trim();
    }

    List<Element> out;
    if (r.isEmpty) {
      final e = _asElement(ctx);
      out = e == null ? const [] : [e];
    } else {
      try {
        out = _qsa(ctx, r);
      } catch (_) {
        return const [];
      }
    }
    if (index != null) {
      if (out.isEmpty) return const [];
      final i = index < 0 ? out.length + index : index;
      if (i < 0 || i >= out.length) return const [];
      return [out[i]];
    }
    return out;
  }

  /// 取单个字符串
  static String extract(String rule, Node? ctx, String baseUrl) {
    if (rule.trim().isEmpty) return '';
    final segs = rule.split('##');
    var body = segs[0];
    var text = _evalOr(body, ctx);

    // 链式净化：##pattern##replacement（支持 $1 组引用，与 LegadoRule /
    // RuleEval 口径一致）
    for (var i = 1; i < segs.length; i += 2) {
      final pattern = segs[i];
      final repl = (i + 1 < segs.length) ? segs[i + 1] : '';
      if (pattern.isEmpty) continue;
      try {
        final re = _cleanRegExp(pattern);
        if (re == null) continue;
        text = text.replaceAllMapped(re, (m) => _expandGroups(repl, m));
      } catch (_) {}
    }
    return text.trim();
  }

  static String _evalOr(String body, Node? ctx) {
    for (final alt in body.split('||')) {
      final r = _evalAnd(alt, ctx);
      if (r.trim().isNotEmpty) return r;
    }
    return '';
  }

  static String _evalAnd(String body, Node? ctx) {
    final parts = body.split('&&');
    if (parts.length == 1) return _evalAt(parts[0].trim(), ctx);
    final buf = StringBuffer();
    for (final p in parts) {
      final r = _evalAt(p.trim(), ctx);
      if (r.isNotEmpty) {
        if (buf.isNotEmpty) buf.write('\n');
        buf.write(r);
      }
    }
    return buf.toString();
  }

  static String _evalAt(String part, Node? ctx) {
    if (part.isEmpty) return '';
    if (_attrNames.contains(part)) {
      final e = _asElement(ctx);
      return e == null ? '' : _attr(e, part);
    }
    final ats = part.split('@');
    var nodes = _selectOne(ats[0].trim(), ctx);
    if (nodes.isEmpty) return '';

    for (var i = 1; i < ats.length; i++) {
      final seg = ats[i].trim();
      if (seg.isEmpty) continue;
      if (seg.startsWith('js:') || seg.startsWith('json:')) return '';
      if (_attrNames.contains(seg)) {
        // 单值字段（书名/作者/链接/正文）只取第一个非空，避免多节点被拼成换行串
        for (final n in nodes) {
          final v = _attr(n, seg);
          if (v.isNotEmpty) return v;
        }
        return '';
      }
      // 子选择器
      final next = <Element>[];
      for (final n in nodes) {
        next.addAll(_selectOne(seg, n));
      }
      nodes = next;
      if (nodes.isEmpty) return '';
    }
    for (final n in nodes) {
      final t = n.text.replaceAll(_wsRe, ' ').trim();
      if (t.isNotEmpty) return t;
    }
    return '';
  }

  static List<Element> _qsa(Node? ctx, String sel) {
    if (ctx == null || sel.trim().isEmpty) return const [];
    return CssMatcher.selectAll(ctx, sel);
  }

  static Element? _asElement(Node? ctx) {
    if (ctx is Element) return ctx;
    if (ctx is Document) return ctx.body ?? ctx.documentElement;
    return null;
  }

  static String _attr(Element n, String name) {
    switch (name) {
      case 'text':
        return n.text.replaceAll(_wsRe, ' ').trim();
      case 'html':
        return n.innerHtml;
      case 'content':
        final c = n.attributes['content'];
        return (c ?? n.text).replaceAll(_wsRe, ' ').trim();
      case 'title':
        return (n.attributes['title'] ?? n.querySelector('title')?.text ?? '')
            .trim();
      default:
        final v = n.attributes[name];
        if (v != null) return v.trim();
        // 部分站点把图片地址放在 data-src
        if (name == 'src') {
          return (n.attributes['data-src'] ??
                  n.attributes['data-original'] ??
                  '')
              .trim();
        }
        return '';
    }
  }

  // ---------- URL ----------

  static String resolveUrl(String base, String href) {
    final h = href.trim();
    if (h.isEmpty) return base;
    if (h.startsWith('http://') || h.startsWith('https://')) return h;
    if (h.startsWith('//')) return 'https:$h';
    if (h.startsWith('javascript:')) return '';
    try {
      final baseUri = parseBaseUriCached(base);
      if (baseUri == null) return h;
      return baseUri.resolve(h).toString();
    } catch (_) {
      return h;
    }
  }

  // ---------- 正文 ----------

  static final RegExp _blockEnd = RegExp(
    r'</(p|div|h[1-6]|li|section|article|tr)>',
    caseSensitive: false,
  );
  static final RegExp _brTag = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _spanRe = RegExp(
    r'</?span[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _fallbackTagRe = RegExp(r'<[^>]+>');
  static final RegExp _spaceTabRe = RegExp(r'[ \t]+');

  /// Dart 侧这条 cleanTxt 是否**真的能用**（编译得过）。
  ///
  /// 只给 [parseContent] 的 native 前置判断用：Rust `regex` 的语法是 Dart
  /// 的子集（缺 lookaround、反向引用、`\G`），所以「Dart 编得过」是
  /// 「Rust 也编得过」的必要条件。这里如实回报，编不过就返回 false，
  /// 让 native 侧放弃这一步、整体回落 Dart。
  ///
  /// 缓存编译后的 RegExp 本身：同一本书每章都拿同一串 cleanTxt，几十万字
  /// 下来不重编。null 表示编译失败（同样缓存，避免每章重复抛异常）。
  static final Map<String, RegExp?> _cleanTxtRegexCache =
      <String, RegExp?>{};

  static RegExp? _cleanTxtRegex(String cleanTxt) {
    if (cleanTxt.trim().isEmpty) return null;
    if (_cleanTxtRegexCache.containsKey(cleanTxt)) {
      return _cleanTxtRegexCache[cleanTxt];
    }
    RegExp? re;
    try {
      re = RegExp(cleanTxt, multiLine: true);
    } catch (_) {
      re = null;
    }
    // 书源的 cleanTxt 通常是有限几种；上限兜一下，防止某个源每章拼一条新串。
    if (_cleanTxtRegexCache.length >= 64) _cleanTxtRegexCache.clear();
    _cleanTxtRegexCache[cleanTxt] = re;
    return re;
  }

  static bool _cleanTxtCompiles(String cleanTxt) {
    if (cleanTxt.trim().isEmpty) return true;
    return _cleanTxtRegex(cleanTxt) != null;
  }

  /// 把一章的 HTML 变成干净的段落列表
  static List<String> parseContent(
    String rawHtml,
    Document? scope, {
    String cleanTxt = '',
    String cleanTag = '',
  }) {
    // 0) native 优先。Rust 侧用 `tl` 建树，与 `package:html` 在畸形 HTML 上
    //    的容错行为已用 18 样本 / 170 段严格对齐；拿不到结果（非 Android、
    //    没有 .so、或 Rust 主动判定「无法保证一致」）就整条回落下面的 Dart 管线。
    //
    //    `cleanTxtValid` 必须传真结果而不是 true：Rust 的 `regex` 不支持
    //    lookaround / 反向引用，若书源写了 `(?!…)` 而这里谎报可用，
    //    Rust 会漏掉这一步清洗，正文里就会留下本该剃掉的广告。
    if (rawHtml.isNotEmpty) {
      final fast = pn.nativeParseContent(
        rawHtml,
        cleanTag: cleanTag,
        cleanTxt: cleanTxt,
        cleanTxtValid: _cleanTxtCompiles(cleanTxt),
        userRules: ContentCleaner.validUserRules,
      );
      if (fast != null) return fast;
    }

    var s = rawHtml;

    // 1) 删除干扰元素（按 CSS 选择器）
    if (cleanTag.trim().isNotEmpty) {
      try {
        final frag = html_parser.parseFragment(s);
        for (final sel in cleanTag.split(',')) {
          final q = sel.trim();
          if (q.isEmpty) continue;
          try {
            for (final e in frag.querySelectorAll(q)) {
              e.remove();
            }
          } catch (_) {}
        }
        s = frag.outerHtml;
      } catch (_) {}
    }

    // 2) 保留段落结构
    s = s
        .replaceAll(_brTag, '\n')
        .replaceAll(_blockEnd, '\n')
        .replaceAll(_spanRe, '');

    String plain;
    try {
      plain = html_parser.parseFragment(s).text ?? '';
    } catch (_) {
      plain = s.replaceAll(_fallbackTagRe, '');
    }

    // 3) 广告/水印清理
    if (cleanTxt.trim().isNotEmpty) {
      final re = _cleanTxtRegex(cleanTxt);
      if (re != null) plain = plain.replaceAll(re, '');
    }

    // 4) 统一空白、切段
    plain = plain
        .replaceAll('\u00a0', ' ')
        .replaceAll('\u3000', '  ')
        .replaceAll(_spaceTabRe, ' ');

    final lines = <String>[];
    for (var line in plain.split('\n')) {
      line = line.trim();
      if (line.isEmpty) continue;
      // 3.5) 与源无关的兜底清洗：整行推广 + 行内裸露网址。
      // 书源自带的 cleanTxt 只覆盖它自己那个站，换个镜像就漏；这一层
      // 专门收「正文中间冒出 www.xxx.com」「一秒记住本站」这类东西。
      if (ContentCleaner.isPromoLine(line)) continue;
      // 用户自己在设置里加的规则（诊断某个站的特有广告用）。
      if (ContentCleaner.matchesUser(line)) continue;
      line = ContentCleaner.stripUrls(line);
      if (line.isEmpty) continue;
      lines.add(line);
    }
    return lines;
  }
}
