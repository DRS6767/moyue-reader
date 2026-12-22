/// 自建 CSS 选择器引擎。
///
/// 为什么不用 package:html 自带的 querySelectorAll：
/// 它不支持 `:nth-of-type()` / `:not()` / `:first-of-type`，
/// 而 so-novel 的书源规则大量依赖这些，直接调用会抛 UnimplementedError。
///
/// 支持：tag / #id / .class / [attr] / [attr=v] / [attr^=v] 等、
/// 后代(空格) / 子(>) / 相邻兄弟(+) / 一般兄弟(~)、分组(,)、
/// :first-child / :last-child / :only-child / :nth-child() / :nth-last-child() /
/// :first-of-type / :last-of-type / :nth-of-type() / :not() / :empty /
/// :contains()（Legado 扩展）
library;

import 'package:html/dom.dart';

class CssMatcher {
  static final Map<String, List<List<_Step>>> _cache = {};

  // 解析期反复用的正则（以前每遇到一个 # / . / 伪类 / 标签都现编一个）。
  static final RegExp _idRe = RegExp(r'#([\w\-\u00a0-\uffff]+)');
  static final RegExp _classRe = RegExp(r'\.([\w\-\u00a0-\uffff]+)');
  static final RegExp _pseudoNameRe = RegExp(r'[\w\-]+');
  static final RegExp _tagRe = RegExp(r'[\w\-\u00a0-\uffff]+');
  static final RegExp _nthRe = RegExp(r'^([+-]?\d*)n([+-]\d+)?$');

  /// 选出 root 下所有匹配的元素（深度优先、文档顺序）
  static List<Element> selectAll(Node root, String selector) {
    final groups = _parse(selector);
    if (groups == null) return const [];
    final out = <Element>[];
    _collectAll(root, groups, out);
    return out;
  }

  /// 只取第一个匹配元素（深度优先、文档顺序），命中即停，不扫完整棵 DOM。
  static Element? selectFirst(Node root, String selector) {
    final groups = _parse(selector);
    if (groups == null) return null;
    return _collectFirst(root, groups);
  }

  static void _collectAll(
    Node root,
    List<List<_Step>> groups,
    List<Element> out,
  ) {
    for (final n in root.nodes) {
      if (n is Element) {
        for (final g in groups) {
          if (_matchSteps(n, g, g.length - 1)) {
            out.add(n);
            break;
          }
        }
        _collectAll(n, groups, out);
      }
    }
  }

  static Element? _collectFirst(Node root, List<List<_Step>> groups) {
    for (final n in root.nodes) {
      if (n is Element) {
        for (final g in groups) {
          if (_matchSteps(n, g, g.length - 1)) return n;
        }
        final hit = _collectFirst(n, groups);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  static bool matches(Element el, String selector) {
    final groups = _parse(selector);
    if (groups == null) return false;
    for (final g in groups) {
      if (_matchSteps(el, g, g.length - 1)) return true;
    }
    return false;
  }

  /// `class` 属性里是否含独立 token [cls]。
  ///
  /// 以前 `el.classes.contains(cls)` 每次都会 new 一个 ElementCssClassSet 并重新
  /// split 整个 class 串；适配器 / 规则匹配对每个候选元素都要查一遍。改成
  /// 先 `indexOf` 快速排除（绝大多数不命中），命中再查两侧是否空白边界。
  static bool hasClass(Element el, String cls) {
    final raw = el.attributes['class'];
    return raw != null && _hasClassToken(raw, cls);
  }

  static bool _hasClassToken(String raw, String cls) {
    if (raw.isEmpty || cls.isEmpty) return false;
    for (var i = 0; i < cls.length; i++) {
      if (_isJsSpace(cls.codeUnitAt(i))) return false;
    }
    var at = raw.indexOf(cls);
    if (at < 0) return false;
    final n = raw.length;
    final m = cls.length;
    while (at >= 0) {
      final before = at == 0 || _isJsSpace(raw.codeUnitAt(at - 1));
      final end = at + m;
      final after = end == n || _isJsSpace(raw.codeUnitAt(end));
      if (before && after) return true;
      at = raw.indexOf(cls, at + 1);
    }
    return false;
  }

  // ---------------- 解析 ----------------

  static List<List<_Step>>? _parse(String selector) {
    final key = selector.trim();
    if (key.isEmpty) return null;
    final cached = _cache[key];
    if (cached != null) return cached;

    final groups = <List<_Step>>[];
    for (final part in _splitTopLevel(key, ',')) {
      final steps = _parseGroup(part);
      if (steps == null || steps.isEmpty) return null;
      groups.add(steps);
    }
    if (groups.isEmpty) return null;
    if (_cache.length > 400) _cache.clear();
    _cache[key] = groups;
    return groups;
  }

  /// 按分隔符切分，忽略 [] () "" '' 内部的字符
  static List<String> _splitTopLevel(String s, String sep) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        buf.write(c);
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        buf.write(c);
        continue;
      }
      if (c == '[' || c == '(') depth++;
      if (c == ']' || c == ')') depth--;
      if (c == sep && depth == 0) {
        out.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.write(c);
    }
    out.add(buf.toString());
    return out;
  }

  static List<_Step>? _parseGroup(String raw) {
    final steps = <_Step>[];
    var i = 0;
    final s = raw.trim();
    var pendingCombinator = ' ';
    final comp = _Compound();

    void flush() {
      if (comp.isEmpty) return;
      steps.add(_Step(comp.copy(), steps.isEmpty ? '' : pendingCombinator));
      comp.clear();
    }

    while (i < s.length) {
      final c = s[i];
      if (c == ' ' || c == '\t' || c == '\n') {
        // 只结束当前复合选择器，不能覆盖已设置的关系符（> + ~）
        flush();
        i++;
        continue;
      }
      if (c == '>' || c == '+' || c == '~') {
        flush();
        pendingCombinator = c;
        i++;
        continue;
      }
      if (c == '#') {
        final m = _idRe.matchAsPrefix(s, i);
        if (m == null) return null;
        comp.id = m.group(1);
        i = m.end;
        continue;
      }
      if (c == '.') {
        final m = _classRe.matchAsPrefix(s, i);
        if (m == null) return null;
        comp.classes.add(m.group(1)!);
        i = m.end;
        continue;
      }
      if (c == '[') {
        final end = _findClose(s, i, '[', ']');
        if (end < 0) return null;
        // 选择器解析结果本身有 400 条缓存，属性表达式在这里就解析好并保住，
        // 匹配阶段每个元素不再 query 一次 _attrCache / 做 trim。
        comp.attrs.add(_parseAttrExpr(s.substring(i + 1, end).trim()));
        i = end + 1;
        continue;
      }
      if (c == ':') {
        var j = i + 1;
        if (j < s.length && s[j] == ':') j++; // ::before 之类
        final m = _pseudoNameRe.matchAsPrefix(s, j);
        if (m == null) return null;
        var name = m.group(0)!;
        j = m.end;
        if (j < s.length && s[j] == '(') {
          final end = _findClose(s, j, '(', ')');
          if (end < 0) return null;
          name += s.substring(j, end + 1);
          j = end + 1;
        }
        comp.pseudos.add(name);
        i = j;
        continue;
      }
      if (c == '*') {
        comp.tag = '*';
        i++;
        continue;
      }
      final m = _tagRe.matchAsPrefix(s, i);
      if (m != null) {
        comp.tag = m.group(0)!.toLowerCase();
        i = m.end;
        continue;
      }
      return null;
    }
    flush();
    return steps;
  }

  static int _findClose(String s, int start, String open, String close) {
    var depth = 0;
    String? quote;
    for (var i = start; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        continue;
      }
      if (c == open) depth++;
      if (c == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  // ---------------- 匹配 ----------------

  static bool _matchSteps(Element el, List<_Step> steps, int i) {
    if (i < 0) return true;
    if (!_matchCompound(el, steps[i].compound)) return false;
    if (i == 0) return true;

    switch (steps[i].combinator) {
      case '>':
        final p = el.parent;
        return p is Element && _matchSteps(p, steps, i - 1);
      case '+':
        final prev = _prevElement(el);
        return prev != null && _matchSteps(prev, steps, i - 1);
      case '~':
        var prev = _prevElement(el);
        while (prev != null) {
          if (_matchSteps(prev, steps, i - 1)) return true;
          prev = _prevElement(prev);
        }
        return false;
      default: // 后代
        Element? p = el.parent;
        while (p != null) {
          if (_matchSteps(p, steps, i - 1)) return true;
          p = p.parent;
        }
        return false;
    }
  }

  static Element? _prevElement(Element el) {
    final p = el.parent;
    if (p == null) return null;
    Element? found;
    for (final n in p.nodes) {
      if (n == el) return found;
      if (n is Element) found = n;
    }
    return null;
  }

  static bool _matchCompound(Element el, _Compound c) {
    if (c.tag != null && c.tag != '*' && el.localName != c.tag) return false;
    if (c.id != null && el.id != c.id) return false;
    for (final cls in c.classes) {
      if (!hasClass(el, cls)) return false;
    }
    for (final a in c.attrs) {
      if (a == null || !_matchAttrExpr(el, a)) return false;
    }
    for (final p in c.pseudos) {
      if (!_matchPseudo(el, p)) return false;
    }
    return true;
  }

  // `[attr=value]` 表达式解析结果缓存：`_matchAttr` 是对**每个元素每个属性选择器**
  // 调用一次的，以前每次都现编一个正则再裁引号。key 是去空格后的表达式原文。
  static final Map<String, _AttrExpr?> _attrCache = {};
  static final RegExp _attrRe = RegExp(
    r'^([\w\-:]+)\s*(?:([~^$*|]?=)\s*(.+?))?\s*(?:[iI])?$',
  );
  static final RegExp _wsRe = RegExp(r'\s+');

  static _AttrExpr? _parseAttrExpr(String key) {
    if (_attrCache.containsKey(key)) return _attrCache[key];
    final m = _attrRe.firstMatch(key);
    _AttrExpr? out;
    if (m != null) {
      var raw = m.group(3)?.trim();
      if (raw != null) {
        if ((raw.startsWith('"') && raw.endsWith('"')) ||
            (raw.startsWith("'") && raw.endsWith("'"))) {
          raw = raw.substring(1, raw.length - 1);
        }
      }
      out = _AttrExpr(m.group(1)!.toLowerCase(), m.group(2), raw);
    }
    if (_attrCache.length >= 512) _attrCache.clear();
    _attrCache[key] = out;
    return out;
  }

  static bool _matchAttrExpr(Element el, _AttrExpr e) {
    final v = el.attributes[e.name];
    if (v == null) return false;
    final op = e.op;
    final raw = e.raw;
    if (op == null || raw == null) return true;
    switch (op) {
      case '=':
        return v == raw;
      case '~=':
        return v.split(_wsRe).contains(raw);
      case '^=':
        return v.startsWith(raw);
      case r'$=':
        return v.endsWith(raw);
      case '*=':
        return v.contains(raw);
      case '|=':
        return v == raw || v.startsWith('$raw-');
    }
    return false;
  }

  static bool _matchPseudo(Element el, String p) {
    if (p.startsWith('not(')) {
      final inner = p.substring(4, p.length - 1).trim();
      // :not() 里可能还是复合选择器
      final groups = _parse(inner);
      if (groups == null) return false;
      for (final g in groups) {
        if (_matchSteps(el, g, g.length - 1)) return false;
      }
      return true;
    }
    if (p.startsWith('contains(')) {
      var arg = p.substring(9, p.length - 1).trim();
      if ((arg.startsWith('"') && arg.endsWith('"')) ||
          (arg.startsWith("'") && arg.endsWith("'"))) {
        arg = arg.substring(1, arg.length - 1);
      }
      return el.text.contains(arg);
    }

    final name = p.split('(').first;
    final arg = p.contains('(')
        ? p.substring(p.indexOf('(') + 1, p.length - 1).trim()
        : null;

    switch (name) {
      case 'first-child':
        return _indexAmongSiblings(el) == 0;
      case 'last-child':
        return _indexAmongSiblings(el) == _siblingCount(el) - 1;
      case 'only-child':
        return _siblingCount(el) == 1;
      case 'nth-child':
        if (arg == null) return false;
        return _nthMatch(arg, _indexAmongSiblings(el) + 1);
      case 'nth-last-child':
        if (arg == null) return false;
        return _nthMatch(arg, _siblingCount(el) - _indexAmongSiblings(el));
      case 'first-of-type':
        return _indexAmongType(el) == 0;
      case 'last-of-type':
        return _indexAmongType(el) == _typeCount(el) - 1;
      case 'nth-of-type':
        if (arg == null) return false;
        return _nthMatch(arg, _indexAmongType(el) + 1);
      case 'nth-last-of-type':
        if (arg == null) return false;
        return _nthMatch(arg, _typeCount(el) - _indexAmongType(el));
      case 'empty':
        return el.nodes.isEmpty;
      case 'root':
        return el.parent is Document;
      case 'link':
      case 'visited':
        return el.localName == 'a' && el.attributes.containsKey('href');
      default:
        // 未知伪类：宁可不匹配，也不错误匹配
        return false;
    }
  }

  static int _indexAmongSiblings(Element el) {
    final p = el.parent;
    if (p == null) return 0;
    var i = 0;
    for (final n in p.nodes) {
      if (n is! Element) continue;
      if (n == el) return i;
      i++;
    }
    return i;
  }

  static int _siblingCount(Element el) =>
      el.parent?.nodes.whereType<Element>().length ?? 1;

  static int _indexAmongType(Element el) {
    final p = el.parent;
    if (p == null) return 0;
    var i = 0;
    for (final n in p.nodes) {
      if (n is! Element || n.localName != el.localName) continue;
      if (n == el) return i;
      i++;
    }
    return i;
  }

  static int _typeCount(Element el) {
    final p = el.parent;
    if (p == null) return 1;
    return p.nodes
        .whereType<Element>()
        .where((e) => e.localName == el.localName)
        .length;
  }

  /// 解析 an+b：2 / odd / even / 2n+1 / -n+3
  static bool _nthMatch(String expr, int index) {
    final e = expr.replaceAll(' ', '').toLowerCase();
    if (e == 'odd') return index % 2 == 1;
    if (e == 'even') return index % 2 == 0;
    final plain = int.tryParse(e);
    if (plain != null) return index == plain;

    final m = _nthRe.firstMatch(e);
    if (m == null) return false;
    final aStr = m.group(1)!;
    var a = 1;
    if (aStr == '-') {
      a = -1;
    } else if (aStr.isNotEmpty && aStr != '+') {
      a = int.tryParse(aStr) ?? 1;
    }
    final b = int.tryParse(m.group(2) ?? '0') ?? 0;
    if (a == 0) return index == b;
    final n = (index - b) / a;
    return n >= 0 && n == n.roundToDouble();
  }
}

class _AttrExpr {
  const _AttrExpr(this.name, this.op, this.raw);
  final String name;
  final String? op;
  final String? raw;
}

/// ECMAScript `\s`（Dart RegExp 实测：不含 U+0085）。
bool _isJsSpace(int u) =>
    (u >= 0x09 && u <= 0x0D) ||
    u == 0x20 ||
    u == 0xA0 ||
    u == 0x1680 ||
    (u >= 0x2000 && u <= 0x200A) ||
    u == 0x2028 ||
    u == 0x2029 ||
    u == 0x202F ||
    u == 0x205F ||
    u == 0x3000 ||
    u == 0xFEFF;

class _Step {
  final _Compound compound;
  final String combinator; // '' | ' ' | '>' | '+' | '~'
  _Step(this.compound, this.combinator);
}

class _Compound {
  String? tag;
  String? id;
  final List<String> classes = [];
  final List<_AttrExpr?> attrs = [];
  final List<String> pseudos = [];

  bool get isEmpty =>
      tag == null &&
      id == null &&
      classes.isEmpty &&
      attrs.isEmpty &&
      pseudos.isEmpty;

  void clear() {
    tag = null;
    id = null;
    classes.clear();
    attrs.clear();
    pseudos.clear();
  }

  _Compound copy() {
    final c = _Compound()
      ..tag = tag
      ..id = id;
    c.classes.addAll(classes);
    c.attrs.addAll(attrs);
    c.pseudos.addAll(pseudos);
    return c;
  }
}
