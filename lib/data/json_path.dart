/// JSONPath 子集引擎（纯 Dart，无依赖）。
///
/// Legado 书源里 `$` 开头的规则走 JSONPath，作用对象是**接口返回的 JSON 文本**
/// 而不是 HTML。这批规则在旧引擎里被整体判成 unsupported，表现为「搜索无结果」
/// 或「目录为空」，但站点其实是好的 —— 只是返回的是 JSON。
///
/// 支持（覆盖实测源包里出现的全部写法）：
///   `$`                    整个文档
///   `$.a.b`                逐层取字段
///   `$['a']["b"]`          带引号的字段（字段名含点/减号时必须用这种）
///   `$..name`              递归下降取所有同名键
///   `$..*`                 递归下降取所有值
///   `$.list[*]`            数组全部元素
///   `$.list[0]` `[-1]`     下标（支持负数，-1 为最后一个）
///   `$.list[0,2]`          联合下标
///   `$.list[1:3]`          切片（含头不含尾，`[:2]` / `[1:]` 也支持）
///   `$.list[?(@.name=='x')]` 过滤：== != > >= < <= =~ 与 && ||，`@` 指当前元素
///
/// 不支持的写法（遇到按空处理，绝不抛异常）：
///   `@XPath:`、脚本型 JSONPath（`$..[(@.length-1)]`）、函数调用。
///
/// 返回的永远是「扁平的结果列表」：取到单个值时长度 1，取不到时为空。
/// 调用方用 [firstString] 拿单值，用 [strings] 拿列表。
library;

/// 一个 JSONPath 求值器。
///
/// 只做纯计算：不读文件、不发请求、不改入参。因此可以放心喂第三方规则。
class JsonPath {
  const JsonPath._();

  // 求值热路径：同一条路径规则会在列表每一项上重复执行成百上千次，
  // 编译结果（分段 + 过滤表达式）按路径串缓存，正则全部静态预编译。
  static final RegExp _quotedNameRe = RegExp(r'''["']([^"']*)["']''');
  static final RegExp _numberRe = RegExp(
    r'-?\d+(\.\d+)?([eE][+-]?\d+)?',
  );
  static final RegExp _cmpRe = RegExp(
    r'''^\s*@(?:\.([\w\u4e00-\u9fa5\-\$]+(?:\.[\w\u4e00-\u9fa5\-\$]+)*))?\s*(==|!=|>=|<=|=~|>|<)\s*(.+?)\s*$''',
  );
  static final RegExp _onlyFieldRe = RegExp(
    r'''^\s*@(?:\.([\w\-.$\u4e00-\u9fa5]+))?\s*$''',
  );
  static const int _parseCacheMax = 256;
  static final Map<String, List<_Seg>?> _parseCache = <String, List<_Seg>?>{};

  static List<_Seg>? _parseCached(String src) {
    final hit = _parseCache[src];
    if (hit != null) return hit;
    if (_parseCache.containsKey(src)) return null;
    final parsed = _parse(src);
    if (_parseCache.length >= _parseCacheMax) _parseCache.clear();
    _parseCache[src] = parsed;
    return parsed;
  }

  /// 求值入口。[root] 应该是 `jsonDecode` 之后的 Map/List；
  /// 如果传的是 String，会先尝试按 JSON 解析（解析失败就当普通标量）。
  static List<Object?> query(Object? root, String path) {
    final p = path.trim();
    if (p.isEmpty) return const [];

    var current = <Object?>[_coerce(root)];
    final src = p.startsWith('\$') ? p.substring(1) : p;
    final segs = _parseCached(src);
    if (segs == null) return const [];

    for (final seg in segs) {
      if (current.isEmpty) return const [];
      final next = <Object?>[];
      for (final v in current) {
        next.addAll(seg.apply(v));
      }
      current = next;
    }
    return current;
  }

  /// 取第一个非空值的字符串形式（数字/布尔转字面量，对象转 JSON）。
  static String firstString(Object? root, String path) {
    for (final v in query(root, path)) {
      final s = asText(v);
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  /// 全部结果转字符串（去掉空串）。
  static List<String> strings(Object? root, String path) {
    final out = <String>[];
    for (final v in query(root, path)) {
      final s = asText(v);
      if (s.isNotEmpty) out.add(s);
    }
    return out;
  }

  /// JSON 值 → 文本。对象/数组转 JSON，`null` 转空串。
  static String asText(Object? v) {
    if (v == null) return '';
    if (v is String) return v;
    if (v is num || v is bool) return '$v';
    if (v is Map || v is List) {
      try {
        return _jsonEncode(v);
      } catch (_) {
        return '';
      }
    }
    return '$v';
  }

  static Object? _coerce(Object? root) {
    if (root is! String) return root;
    final t = root.trim();
    if (t.isEmpty) return root;
    if (!(t.startsWith('{') || t.startsWith('['))) return root;
    try {
      return _jsonDecode(t);
    } catch (_) {
      return root;
    }
  }

  // ---------------- 解析 ----------------

  static List<_Seg>? _parse(String s) {
    final out = <_Seg>[];
    var i = 0;

    while (i < s.length) {
      // 递归下降：`..name` / `..*` / `..[...]`
      if (s.startsWith('..', i)) {
        i += 2;
        if (i >= s.length) return null;
        final c = s[i];
        if (c == '*') {
          out.add(const _Wildcard(recursive: true));
          i++;
        } else if (c == '[') {
          final r = _parseBracket(s, i);
          if (r == null) return null;
          out.add(_Recursive(r.$1));
          i = r.$2;
        } else {
          final name = _readName(s, i);
          if (name.isEmpty) return null;
          out.add(_Field(name, recursive: true));
          i += name.length;
        }
        continue;
      }

      final c = s[i];
      if (c == '.') {
        i++;
        if (i >= s.length) break;
        if (s[i] == '*') {
          out.add(const _Wildcard(recursive: false));
          i++;
          continue;
        }
        if (s[i] == '[') continue; // `.[0]` 视同 `[0]`
        final name = _readName(s, i);
        if (name.isEmpty) return null;
        out.add(_Field(name, recursive: false));
        i += name.length;
        continue;
      }

      if (c == '[') {
        final r = _parseBracket(s, i);
        if (r == null) return null;
        out.add(r.$1);
        i = r.$2;
        continue;
      }

      // 开头的裸字段（规则写成 `data.name` 而不是 `$.data.name`）
      final name = _readName(s, i);
      if (name.isEmpty) return null;
      out.add(_Field(name, recursive: false));
      i += name.length;
    }
    return out;
  }

  /// 读字段名，遇到 `.` `[` 结束。允许中文、`-`、`_`、`$`。
  static String _readName(String s, int start) {
    var i = start;
    while (i < s.length) {
      final c = s[i];
      if (c == '.' || c == '[') break;
      i++;
    }
    return s.substring(start, i).trim();
  }

  /// 解析 `[...]`，返回（段，下一个位置）。
  static (_Seg, int)? _parseBracket(String s, int start) {
    // 找到配对的中括号（过滤表达式里可能嵌套括号/字符串）
    var depth = 0;
    var inStr = false;
    String? quote;
    var end = -1;
    for (var i = start; i < s.length; i++) {
      final c = s[i];
      if (inStr) {
        if (c == quote) inStr = false;
        continue;
      }
      if (c == '"' || c == "'") {
        inStr = true;
        quote = c;
      } else if (c == '[') {
        depth++;
      } else if (c == ']') {
        depth--;
        if (depth == 0) {
          end = i;
          break;
        }
      }
    }
    if (end < 0) return null;

    final body = s.substring(start + 1, end).trim();
    final next = end + 1;

    if (body == '*') return (const _Wildcard(recursive: false), next);

    // 过滤
    if (body.startsWith('?')) {
      return (_Filter(body.substring(1).trim()), next);
    }

    // 带引号的字段名，可逗号联合：['a','b']
    if (body.startsWith('"') || body.startsWith("'")) {
      final names = <String>[];
      for (final m in _quotedNameRe.allMatches(body)) {
        names.add(m.group(1)!);
      }
      if (names.isEmpty) return null;
      return (_UnionFields(names), next);
    }

    // 切片 1:3
    if (body.contains(':')) {
      final parts = body.split(':');
      final a = parts[0].trim().isEmpty ? null : int.tryParse(parts[0].trim());
      final b = parts.length > 1 && parts[1].trim().isNotEmpty
          ? int.tryParse(parts[1].trim())
          : null;
      return (_Slice(a, b), next);
    }

    // 下标联合 0,2 / 单个 0
    final idx = <int>[];
    for (final piece in body.split(',')) {
      final v = int.tryParse(piece.trim());
      if (v == null) {
        // 不带引号的字段名（`[name]`），宽容处理
        final name = piece.trim();
        if (name.isEmpty) return null;
        return (_Field(name, recursive: false), next);
      }
      idx.add(v);
    }
    if (idx.isEmpty) return null;
    return (_Indices(idx), next);
  }

  // ---------------- 极简 JSON ----------------

  static Object? _jsonDecode(String s) => _JsonReader(s).read();

  static String _jsonEncode(Object? v) {
    if (v == null) return 'null';
    if (v is String) {
      final b = StringBuffer('"');
      for (final c in v.codeUnits) {
        switch (c) {
          case 0x22:
            b.write(r'\"');
            break;
          case 0x5C:
            b.write(r'\\');
            break;
          case 0x0A:
            b.write(r'\n');
            break;
          case 0x0D:
            b.write(r'\r');
            break;
          case 0x09:
            b.write(r'\t');
            break;
          default:
            if (c < 0x20) {
              b.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
            } else {
              b.writeCharCode(c);
            }
        }
      }
      b.write('"');
      return b.toString();
    }
    if (v is num || v is bool) return '$v';
    if (v is List) return '[${v.map(_jsonEncode).join(',')}]';
    if (v is Map) {
      return '{${v.entries.map((e) => '${_jsonEncode('${e.key}')}:${_jsonEncode(e.value)}').join(',')}}';
    }
    return '"$v"';
  }
}

/// 递归下降解析 JSON。比 `jsonDecode` 宽容：允许首尾杂质与未加引号的键。
class _JsonReader {
  _JsonReader(this.s);
  final String s;
  int i = 0;

  Object? read() {
    _ws();
    if (i >= s.length) return null;
    final c = s[i];
    if (c == '{') return _object();
    if (c == '[') return _array();
    if (c == '"' || c == "'") return _string();
    final m = JsonPath._numberRe.matchAsPrefix(s, i);
    if (m != null) {
      i = m.end;
      final t = m.group(0)!;
      return t.contains('.') || t.contains('e') || t.contains('E')
          ? double.tryParse(t)
          : int.tryParse(t);
    }
    if (s.startsWith('true', i)) {
      i += 4;
      return true;
    }
    if (s.startsWith('false', i)) {
      i += 5;
      return false;
    }
    if (s.startsWith('null', i)) {
      i += 4;
      return null;
    }
    return null;
  }

  void _ws() {
    while (i < s.length) {
      final c = s[i];
      if (c == ' ' || c == '\n' || c == '\r' || c == '\t' || c == '\uFEFF') {
        i++;
      } else {
        break;
      }
    }
  }

  Map<String, Object?> _object() {
    final out = <String, Object?>{};
    i++; // {
    _ws();
    if (i < s.length && s[i] == '}') {
      i++;
      return out;
    }
    while (i < s.length) {
      _ws();
      String key;
      if (s[i] == '"' || s[i] == "'") {
        key = _string();
      } else {
        final start = i;
        while (i < s.length && s[i] != ':' && s[i] != '}') {
          i++;
        }
        key = s.substring(start, i).trim();
      }
      _ws();
      if (i < s.length && s[i] == ':') i++;
      _ws();
      out[key] = read();
      _ws();
      if (i < s.length && s[i] == ',') {
        i++;
        _ws();
        if (i < s.length && s[i] == '}') {
          i++;
          break;
        }
        continue;
      }
      if (i < s.length && s[i] == '}') {
        i++;
        break;
      }
      break;
    }
    return out;
  }

  List<Object?> _array() {
    final out = <Object?>[];
    i++; // [
    _ws();
    if (i < s.length && s[i] == ']') {
      i++;
      return out;
    }
    while (i < s.length) {
      out.add(read());
      _ws();
      if (i < s.length && s[i] == ',') {
        i++;
        _ws();
        if (i < s.length && s[i] == ']') {
          i++;
          break;
        }
        continue;
      }
      if (i < s.length && s[i] == ']') {
        i++;
        break;
      }
      break;
    }
    return out;
  }

  String _string() {
    final quote = s[i];
    i++;
    final b = StringBuffer();
    while (i < s.length) {
      final c = s[i];
      if (c == '\\') {
        i++;
        if (i >= s.length) break;
        final n = s[i];
        switch (n) {
          case 'n':
            b.write('\n');
            break;
          case 't':
            b.write('\t');
            break;
          case 'r':
            b.write('\r');
            break;
          case 'b':
            b.write('\b');
            break;
          case 'f':
            b.write('\f');
            break;
          case 'u':
            if (i + 4 < s.length) {
              final hex = s.substring(i + 1, i + 5);
              final code = int.tryParse(hex, radix: 16);
              if (code != null) b.writeCharCode(code);
              i += 4;
            }
            break;
          default:
            b.write(n);
        }
        i++;
        continue;
      }
      if (c == quote) {
        i++;
        break;
      }
      b.write(c);
      i++;
    }
    return b.toString();
  }
}

// ---------------- 段 ----------------

sealed class _Seg {
  const _Seg();
  List<Object?> apply(Object? v);
}

class _Field extends _Seg {
  const _Field(this.name, {required this.recursive});
  final String name;
  final bool recursive;

  @override
  List<Object?> apply(Object? v) {
    if (recursive) {
      final out = <Object?>[];
      _descend(v, out, (node) {
        final r = _pick(node, name);
        if (r != null) out.add(r);
      });
      return out;
    }
    final r = _pick(v, name);
    return r == null ? const [] : [r];
  }

  Object? _pick(Object? node, String key) {
    if (node is Map) return node[key];
    if (node is List) {
      final idx = int.tryParse(key);
      if (idx == null) return null;
      final i = idx < 0 ? node.length + idx : idx;
      if (i < 0 || i >= node.length) return null;
      return node[i];
    }
    return null;
  }
}

class _Wildcard extends _Seg {
  const _Wildcard({required this.recursive});
  final bool recursive;

  @override
  List<Object?> apply(Object? v) {
    if (recursive) {
      final out = <Object?>[];
      _descend(v, out, (node) {
        if (node is Map) {
          out.addAll(node.values);
        } else if (node is List) {
          out.addAll(node);
        } else {
          out.add(node);
        }
      });
      return out;
    }
    if (v is Map) return v.values.toList();
    if (v is List) return v.toList();
    return const [];
  }
}

class _Indices extends _Seg {
  const _Indices(this.idx);
  final List<int> idx;

  @override
  List<Object?> apply(Object? v) {
    if (v is! List) return const [];
    final out = <Object?>[];
    for (final raw in idx) {
      final i = raw < 0 ? v.length + raw : raw;
      if (i >= 0 && i < v.length) out.add(v[i]);
    }
    return out;
  }
}

class _UnionFields extends _Seg {
  const _UnionFields(this.names);
  final List<String> names;

  @override
  List<Object?> apply(Object? v) {
    if (v is! Map) return const [];
    final out = <Object?>[];
    for (final n in names) {
      if (v.containsKey(n)) out.add(v[n]);
    }
    return out;
  }
}

class _Slice extends _Seg {
  const _Slice(this.start, this.end);
  final int? start;
  final int? end;

  @override
  List<Object?> apply(Object? v) {
    if (v is! List) return const [];
    var a = start ?? 0;
    var b = end ?? v.length;
    if (a < 0) a = v.length + a;
    if (b < 0) b = v.length + b;
    if (a < 0) a = 0;
    if (b > v.length) b = v.length;
    if (a >= b) return const [];
    return v.sublist(a, b);
  }
}

class _Recursive extends _Seg {
  const _Recursive(this.inner);
  final _Seg inner;

  @override
  List<Object?> apply(Object? v) {
    final out = <Object?>[];
    _descend(v, out, (node) {
      out.addAll(inner.apply(node));
    });
    return out;
  }
}

/// 过滤段：表达式在构造时一次性编译，列表几百项共用一份编译结果。
///
/// 旧实现每条数据都重新 `_splitLogic` 扫描字符串并现编比较/正则；现在
/// `apply` 只做字段取值与比较，行为与旧实现逐字等价。
class _Filter extends _Seg {
  _Filter(String expr) : _or = _compileOr(expr);

  final List<List<_FilterCmp>> _or;

  @override
  List<Object?> apply(Object? v) {
    if (v is List) return v.where(_match).toList();
    if (v is Map) return v.values.where(_match).toList();
    return const [];
  }

  bool _match(Object? item) {
    for (final group in _or) {
      var ok = true;
      for (final cmp in group) {
        if (!cmp.match(item)) {
          ok = false;
          break;
        }
      }
      if (ok) return true;
    }
    return false;
  }

  static List<List<_FilterCmp>> _compileOr(String raw) {
    var e = raw.trim();
    if (e.startsWith('(') && e.endsWith(')')) {
      e = e.substring(1, e.length - 1).trim();
    }
    final out = <List<_FilterCmp>>[];
    // || 优先级最低
    for (final part in _splitLogic(e, '||')) {
      final ands = <_FilterCmp>[];
      final andParts = _splitLogic(part, '&&');
      for (final sub in andParts) {
        ands.add(_FilterCmp.parse(sub));
      }
      // 旧实现：一个 && 子表达式都没切出来时算真。
      if (andParts.isEmpty) ands.add(const _FilterCmp.alwaysTrue());
      out.add(ands);
    }
    return out;
  }

  static List<String> _splitLogic(String s, String op) {
    final out = <String>[];
    var inStr = false;
    String? q;
    var depth = 0;
    var start = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (inStr) {
        if (c == q) inStr = false;
        continue;
      }
      if (c == '"' || c == "'") {
        inStr = true;
        q = c;
        continue;
      }
      if (c == '(') depth++;
      if (c == ')') depth--;
      if (depth == 0 && s.startsWith(op, i)) {
        out.add(s.substring(start, i));
        i += op.length - 1;
        start = i + 1;
      }
    }
    out.add(s.substring(start));
    return out.where((e) => e.trim().isNotEmpty).toList();
  }
}

class _FilterCmp {
  const _FilterCmp._({
    this.path,
    this.op = '',
    this.rhs = '',
    this.rhsText = '',
    this.rhsNum,
    this.regex,
    this.invalidRegex = false,
    this.always = 0,
  });

  const _FilterCmp.alwaysTrue() : this._(always: 1);
  const _FilterCmp.alwaysFalse() : this._(always: -1);

  final List<String>? path;
  final String op;
  final String rhs;
  final String rhsText;
  final num? rhsNum;
  final RegExp? regex;
  final bool invalidRegex;
  final int always;

  static _FilterCmp parse(String raw) {
    final e = raw.trim();
    final m = JsonPath._cmpRe.firstMatch(e);
    if (m == null) {
      // 只有 `@.field` —— 判真值
      final only = JsonPath._onlyFieldRe.firstMatch(e);
      if (only == null) return const _FilterCmp.alwaysFalse();
      final field = only.group(1);
      return _FilterCmp._(
        path: field == null || field.isEmpty ? null : field.split('.'),
        op: '@',
      );
    }
    final field = m.group(1);
    final op = m.group(2)!;
    var rhs = m.group(3)!.trim();
    if ((rhs.startsWith('"') && rhs.endsWith('"')) ||
        (rhs.startsWith("'") && rhs.endsWith("'"))) {
      rhs = rhs.substring(1, rhs.length - 1);
    }
    final path = field == null || field.isEmpty ? null : field.split('.');
    if (op == '=~') {
      try {
        return _FilterCmp._(
          path: path,
          op: op,
          rhs: rhs,
          regex: RegExp(rhs.replaceAll('/', '')),
        );
      } catch (_) {
        return _FilterCmp._(path: path, op: op, rhs: rhs, invalidRegex: true);
      }
    }
    final lit = _literal(rhs);
    if (op == '==' || op == '!=') {
      return _FilterCmp._(
        path: path,
        op: op,
        rhs: rhs,
        rhsText: _text(lit),
      );
    }
    final rhsNum = lit is num ? lit : num.tryParse(rhs);
    return _FilterCmp._(path: path, op: op, rhs: rhs, rhsNum: rhsNum);
  }

  bool match(Object? item) {
    if (always != 0) return always > 0;
    final left = _pick(item, path);
    if (op == '@') return _truthy(left);
    if (op == '=~') {
      if (invalidRegex || regex == null) return false;
      return regex!.hasMatch('$left');
    }
    if (op == '==' || op == '!=') {
      final eq = _text(left) == rhsText;
      return op == '==' ? eq : !eq;
    }
    final a = left is num ? left : num.tryParse('$left');
    final b = rhsNum;
    if (a == null || b == null) {
      final sa = '$left';
      final sb = rhs;
      switch (op) {
        case '>':
          return sa.compareTo(sb) > 0;
        case '<':
          return sa.compareTo(sb) < 0;
        case '>=':
          return sa.compareTo(sb) >= 0;
        case '<=':
          return sa.compareTo(sb) <= 0;
      }
      return false;
    }
    switch (op) {
      case '>':
        return a > b;
      case '<':
        return a < b;
      case '>=':
        return a >= b;
      case '<=':
        return a <= b;
    }
    return false;
  }

  static Object? _pick(Object? item, List<String>? path) {
    if (path == null || path.isEmpty) return item;
    var cur = item;
    for (final k in path) {
      if (cur is Map && cur.containsKey(k)) {
        cur = cur[k];
      } else if (cur is List) {
        final i = int.tryParse(k);
        if (i == null) return null;
        final j = i < 0 ? cur.length + i : i;
        if (j < 0 || j >= cur.length) return null;
        cur = cur[j];
      } else {
        return null;
      }
    }
    return cur;
  }

  static Object? _literal(String s) {
    final t = s.trim();
    if (t == 'true') return true;
    if (t == 'false') return false;
    if (t == 'null') return null;
    final n = num.tryParse(t);
    return n ?? t;
  }

  static String _text(Object? v) => v == null ? '' : '$v';

  static bool _truthy(Object? v) {
    if (v == null) return false;
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) return v.isNotEmpty;
    if (v is List) return v.isNotEmpty;
    if (v is Map) return v.isNotEmpty;
    return true;
  }
}

/// 深度优先遍历：先访问自身，再进子节点。带环路防御（JSON 不会有环，
/// 但调用方可能传来自建结构）。
void _descend(
  Object? node,
  List<Object?> sink,
  void Function(Object?) visit, [
  int depth = 0,
]) {
  if (depth > 64) return;
  visit(node);
  if (node is Map) {
    for (final v in node.values) {
      _descend(v, sink, visit, depth + 1);
    }
  } else if (node is List) {
    for (final v in node) {
      _descend(v, sink, visit, depth + 1);
    }
  }
}
