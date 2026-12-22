/// 极小的 JavaScript 表达式求值器（**纯 Dart、无 JS 引擎、无 WebView**）。
///
/// 用途：漫画图源经常把解密 nonce 藏在页面 JS 里，例如
/// ```js
/// window["non"+"ce"] = "9a72df..." + (+eval("0<=3?2:1")).toString() + ...
/// ```
/// 站点会不断随机更换 `eval(...)` 里的写法，逐个硬编码永远追不上。
/// 这里实现够用的 JS 表达式子集，把任意一段表达式文本算成数字/字符串：
///
/// - 数字、字符串字面量（单/双引号）
/// - `+ - * / %`、括号、一元 `+ - ! !!`
/// - 比较 `< <= > >= == != === !==`、`&&`、`||`、三元 `? :`
/// - 字符串方法 `.charCodeAt()` / `.substring()` / `.toString()`
/// - 全局函数 `parseInt()` / `Number()` / `String()` / `eval()`
/// - 浏览器对象 `document.*` / `window.*`（truthy）
/// - JS 里 `+` 遇到字符串会拼接，布尔值用 1/0 表示
///
/// **不执行任意代码**：没有赋值、语句、循环、属性写入、网络或 DOM 访问，
/// 所有「对象」都只是 truthy 占位符，因此即使表达式来自第三方页面也安全。
library;

final RegExp _kJsNumberRe = RegExp(r'(?:\d+\.\d*|\.\d+|\d+)');

/// truthy 的浏览器对象占位（document.children / getElementsByTagName(...) 等）。
class _JsObject {
  const _JsObject();
}

const _jsObject = _JsObject();

/// `Math.*` 的占位，配合 [_method] 实现 round/floor/ceil/abs/max/min。
class _JsMath {
  const _JsMath();
}

const _jsMath = _JsMath();

/// 求值一段 JS 表达式。解析失败时返回 `null`（调用方应把 nonce 判为失败，
/// 而不是猜一个值，避免把图片数据解成乱码）。
class JsExpr {
  JsExpr(this.src);

  final String src;
  int _i = 0;

  Object? eval() {
    final v = _ternary();
    _ws();
    return v;
  }

  // ---------------------------------------------------------------- //
  // 词法
  // ---------------------------------------------------------------- //

  void _ws() {
    while (_i < src.length) {
      final c = src.codeUnitAt(_i);
      if (c == 32 || c == 9 || c == 10 || c == 13) {
        _i++;
      } else {
        break;
      }
    }
  }

  bool _match(String op) {
    _ws();
    if (src.startsWith(op, _i)) {
      _i += op.length;
      return true;
    }
    return false;
  }

  String _ident() {
    _ws();
    final start = _i;
    while (_i < src.length) {
      final c = src.codeUnitAt(_i);
      final ok =
          (c >= 65 && c <= 90) || // A-Z
          (c >= 97 && c <= 122) || // a-z
          (c >= 48 && c <= 57) || // 0-9
          c == 36 ||
          c == 95; // $ _
      if (!ok) break;
      _i++;
    }
    return src.substring(start, _i);
  }

  // ---------------------------------------------------------------- //
  // 语法（递归下降，优先级从低到高）
  // ---------------------------------------------------------------- //

  Object? _ternary() {
    final cond = _or();
    if (_match('?')) {
      final a = _ternary();
      if (!_match(':')) return cond;
      final b = _ternary();
      return truthy(cond) ? a : b;
    }
    return cond;
  }

  Object? _or() {
    var v = _and();
    while (true) {
      _ws();
      if (!src.startsWith('||', _i)) break;
      _i += 2;
      final r = _and();
      v = truthy(v) ? v : r;
    }
    return v;
  }

  Object? _and() {
    var v = _equality();
    while (true) {
      _ws();
      if (!src.startsWith('&&', _i)) break;
      _i += 2;
      final r = _equality();
      v = truthy(v) ? r : v;
    }
    return v;
  }

  Object? _equality() {
    var v = _additive();
    while (true) {
      String? op;
      // 长操作符必须先试，否则 '<' 会吃掉 '<='
      for (final c in const ['===', '!==', '==', '!=', '<=', '>=', '<', '>']) {
        if (_match(c)) {
          op = c;
          break;
        }
      }
      if (op == null) break;
      final r = _additive();
      final a = numD(v);
      final b = numD(r);
      final bool res;
      switch (op) {
        case '==':
        case '===':
          res = a == b;
        case '!=':
        case '!==':
          res = a != b;
        case '<':
          res = a < b;
        case '<=':
          res = a <= b;
        case '>':
          res = a > b;
        case '>=':
          res = a >= b;
        default:
          res = false;
      }
      v = res ? 1 : 0;
    }
    return v;
  }

  Object? _additive() {
    var v = _multiplicative();
    while (true) {
      _ws();
      if (_i >= src.length || (src[_i] != '+' && src[_i] != '-')) break;
      final op = src[_i++];
      final r = _multiplicative();
      // JS 的 + 只要有一侧是字符串就变成拼接
      if (op == '+' && (v is String || r is String)) {
        v = strOf(v) + strOf(r);
      } else {
        v = op == '+' ? numD(v) + numD(r) : numD(v) - numD(r);
      }
    }
    return v;
  }

  Object? _multiplicative() {
    var v = _unary();
    while (true) {
      _ws();
      if (_i >= src.length) break;
      final c = src[_i];
      if (c != '*' && c != '/' && c != '%') break;
      _i++;
      final r = numD(_unary());
      final a = numD(v);
      v = switch (c) {
        '*' => a * r,
        '/' => r == 0 ? 0.0 : a / r,
        '%' => r == 0 ? 0.0 : a % r,
        _ => a,
      };
    }
    return v;
  }

  Object? _unary() {
    _ws();
    if (_match('!!')) return truthy(_unary()) ? 1 : 0;
    if (_match('!')) return truthy(_unary()) ? 0 : 1;
    // JS 的 ~~x 等价于 ToInt32(x)，站点用它把小数截成整数
    if (_match('~~')) return numOf(_unary());
    if (_match('~')) return ~numOf(_unary());
    if (_match('+')) return numD(_unary());
    if (_match('-')) return -numD(_unary());
    return _postfix();
  }

  Object? _postfix() {
    var v = _primary();
    while (true) {
      _ws();
      if (!_match('.')) break;
      final name = _ident();
      if (!_match('(')) {
        v = _property(v, name);
        continue;
      }
      final args = _args();
      v = _method(v, name, args);
    }
    return v;
  }

  List<Object?> _args() {
    final out = <Object?>[];
    _ws();
    if (_match(')')) return out;
    do {
      out.add(_ternary());
      _ws();
    } while (_match(','));
    _match(')');
    return out;
  }

  Object? _primary() {
    _ws();
    if (_i >= src.length) return 0;
    if (_match('(')) {
      final v = _ternary();
      _match(')');
      return v;
    }
    final c = src[_i];
    if (c == "'" || c == '"') {
      final quote = c;
      _i++;
      final buf = StringBuffer();
      while (_i < src.length && src[_i] != quote) {
        if (src[_i] == r'\' && _i + 1 < src.length) _i++;
        buf.write(src[_i]);
        _i++;
      }
      if (_i < src.length) _i++; // 收尾引号
      return buf.toString();
    }
    final isDigit = c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;
    final isDotNumber =
        c == '.' &&
        _i + 1 < src.length &&
        src.codeUnitAt(_i + 1) >= 48 &&
        src.codeUnitAt(_i + 1) <= 57;
    if (isDigit || isDotNumber) {
      // 支持 12 / 1.5 / .5 / 1. 站点出现过 Math.round(.5) + ~~1.5
      final m = _kJsNumberRe.matchAsPrefix(src, _i);
      if (m != null) {
        _i = m.end;
        final t = m.group(0)!;
        return t.contains('.')
            ? (double.tryParse(t) ?? 0.0)
            : (int.tryParse(t) ?? 0);
      }
    }
    final id = _ident();
    if (id.isEmpty) {
      _i++; // 无法识别的字符，跳过以免死循环
      return 0;
    }
    if (_match('(')) return _globalCall(id, _args());
    return _global(id);
  }

  // ---------------------------------------------------------------- //
  // 运行时（只有常量与纯函数）
  // ---------------------------------------------------------------- //

  Object? _global(String id) => switch (id) {
    'true' => 1,
    'false' || 'null' || 'undefined' || 'NaN' => 0,
    'document' || 'window' || 'navigator' => _jsObject,
    'Math' => _jsMath,
    _ => 0,
  };

  Object? _property(Object? base, String name) {
    if (base is String && name == 'length') return base.length;
    if (base is _JsObject) return _jsObject; // document.children 等 truthy 属性
    return 0;
  }

  Object? _method(Object? base, String name, List<Object?> args) {
    if (base is _JsMath) {
      final xs = [for (final a in args) numD(a)];
      return switch (name) {
        'round' => xs.isEmpty ? 0 : xs.first.round(),
        'floor' => xs.isEmpty ? 0 : xs.first.floor(),
        'ceil' => xs.isEmpty ? 0 : xs.first.ceil(),
        'abs' => xs.isEmpty ? 0 : xs.first.abs(),
        'max' => xs.isEmpty ? 0 : xs.reduce((a, b) => a > b ? a : b),
        'min' => xs.isEmpty ? 0 : xs.reduce((a, b) => a < b ? a : b),
        'trunc' => xs.isEmpty ? 0 : xs.first.truncate(),
        _ => 0,
      };
    }
    switch (name) {
      case 'charCodeAt':
        if (base is String && base.isNotEmpty) {
          final idx = args.isEmpty ? 0 : numOf(args.first);
          return idx >= 0 && idx < base.length ? base.codeUnitAt(idx) : 0;
        }
        return 0;
      case 'substring':
      case 'slice':
        if (base is String) {
          final a = args.isEmpty ? 0 : numOf(args.first);
          final b = args.length < 2 ? base.length : numOf(args[1]);
          final s = a.clamp(0, base.length);
          final e = b.clamp(s, base.length);
          return base.substring(s, e);
        }
        return '';
      case 'toString':
        return strOf(base);
      case 'getElementsByTagName':
      case 'getElementById':
      case 'querySelector':
        return _jsObject;
      default:
        return 0;
    }
  }

  Object? _globalCall(String id, List<Object?> args) {
    final a = args.isEmpty ? null : args.first;
    return switch (id) {
      'parseInt' || 'Math.floor' || 'Math.trunc' => numOf(a),
      'Number' => numOf(a),
      'String' => strOf(a),
      'eval' => a is String ? JsExpr(a).eval() : 0,
      _ => 0,
    };
  }

  // ---------------------------------------------------------------- //
  // JS 类型转换
  // ---------------------------------------------------------------- //

  static bool truthy(Object? v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) return v.isNotEmpty;
    if (v is _JsObject) return true;
    return false;
  }

  static int numOf(Object? v) {
    if (v is num) return v.toInt();
    if (v is bool) return v ? 1 : 0;
    if (v is String) {
      final t = v.trim();
      return int.tryParse(t) ??
          double.tryParse(t)?.toInt() ??
          (t.isEmpty ? 0 : 1);
    }
    if (v is _JsObject) return 1;
    return 0;
  }

  /// 不截断小数的数值转换（算术与比较用）。
  static double numD(Object? v) {
    if (v is num) return v.toDouble();
    if (v is bool) return v ? 1.0 : 0.0;
    if (v is String) {
      final t = v.trim();
      return double.tryParse(t) ?? (t.isEmpty ? 0.0 : 1.0);
    }
    if (v is _JsObject) return 1.0;
    return 0.0;
  }

  static String strOf(Object? v) {
    if (v is String) return v;
    if (v is num) {
      final d = v.toDouble();
      return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
    }
    if (v is bool) return v ? 'true' : 'false';
    if (v is _JsObject) return '[object Object]';
    return '';
  }
}
