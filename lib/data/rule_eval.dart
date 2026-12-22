/// 规则求值总入口：把 HTML 选择器、JSONPath、JS 脚本三种规则统一成一套异步 API。
///
/// 旧链路只有 [LegadoRule]（纯 HTML、同步），JSON 接口源与带脚本的源一律判
/// unsupported。这里在它外面加一层「分发」：
///
///   规则以 `$` 开头          → JSONPath，作用于接口返回的 JSON 文本
///   规则以 `<js>` 开头       → JS 脚本，`result` = 当前文本
///   规则中段出现 `@js:`       → 前半段先求值，结果绑给 `result` 再跑脚本
///   其余                     → 走 [LegadoRule] 的 HTML 选择器
///
/// `||`（或）、`&&`（并）、`##正则##替换`（净化）三层结构与 Legado 一致，
/// 分发只发生在单条子表达式内部，所以「HTML 取不到就换 JSONPath」这种混合写法
/// 也能正确回落。
library;

import 'dart:async';
import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import 'js_engine.dart';
import 'json_path.dart';
import 'legado_rule.dart';
import 'net.dart';
import 'rule_native.dart';
import 'url_util.dart';

// 求值热路径上反复用的正则：Dart 每次 `RegExp(pattern)` 都是一次现编，
// 这些串在聚合搜索里每个源、每个字段都会走到，提出静态常量免掉重复编译。
final RegExp _wsRe = RegExp(r'\s+');
final RegExp _trailingSlashRe = RegExp(r'/+$');
final RegExp _tplVarRe = RegExp(r'\{\{([^{}]*)\}\}');
final RegExp _tplTagRe = RegExp(r'<([^<>]*)>');
final RegExp _tplLeftRe = RegExp(r'\{\{[^{}]*\}\}');
final RegExp _groupRefRe = RegExp(r'\$(\d+)');
final RegExp _httpPrefixRe = RegExp(r'^https?://', caseSensitive: false);
final RegExp _nlRe = RegExp(r'[\n]+');

/// `##正则##替换` 里的净化正则按 pattern 缓存（非法 pattern 缓存为 null）。
final Map<String, RegExp?> _cleanReCache = <String, RegExp?>{};

RegExp? _cleanRegExp(String pattern) {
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

/// 一页响应：HTML 文档 + 原始文本 + 基础地址 + 模板变量。
class RuleDoc {
  RuleDoc({
    required this.raw,
    required this.baseUrl,
    Document? doc,
    Map<String, String> vars = const {},
    this.prelude = '',
  }) : _doc = doc,
       vars = Map.unmodifiable(vars);

  final String raw;
  final String baseUrl;
  final Map<String, String> vars;

  /// 源级 JS 预置库（BookSource.jsLib），跑脚本前先求值一遍。
  final String prelude;

  Document? _doc;

  /// 懒解析的 HTML 根。
  ///
  /// 以前构造 RuleDoc 时立刻 `html_parser.parse(raw)`：JSON 接口源、`fillTemplate`
  /// 里的临时 RuleDoc 根本用不到 DOM，却都为一份 50~100KB 的响应白付一次几十
  /// 毫秒的纯 Dart HTML 解析；聚合搜索时几百个源叠加就是肉眼可见的掉帧。
  /// 现在首次访问才解析；`withVars` 透传已解析的缓存，不会重复解析。
  Document get doc => _doc ??= html_parser.parse(raw.isEmpty ? '<html></html>' : raw);

  Object? _json;
  bool _jsonParsed = false;

  /// 懒解析的 JSON 根。解析失败返回 null（规则照旧返回空，不抛）。
  Object? get json {
    if (!_jsonParsed) {
      _jsonParsed = true;
      _json = null;
      final t = raw.trim();
      if (t.startsWith('{') || t.startsWith('[')) {
        try {
          _json = jsonDecode(t);
        } catch (_) {
          _json = null;
        }
      }
    }
    return _json;
  }

  RuleDoc withVars(Map<String, String> extra) => RuleDoc(
    raw: raw,
    baseUrl: baseUrl,
    doc: _doc,
    vars: {...vars, ...extra},
    prelude: prelude,
  );

  /// Rust 文档句柄：-2 未尝试、0 不可用（走 Dart）、>0 可用。
  ///
  /// 只在「还没解析过 Dart DOM」且原文够大时才打开（解析几十 KB 的小页面
  /// 省不了多少，反而不值一次 FFI 往返）；打开后由 [Finalizer] 负责释放。
  int _native = -2;
  static final Finalizer<int> _nativeFinalizer = Finalizer<int>(
    (id) => RuleNative.close(id),
  );

  int get nativeHandle {
    final cached = _native;
    if (cached != -2) return cached;
    var h = 0;
    if (_doc == null && raw.length >= 96 && RuleNative.available) {
      final id = RuleNative.open(raw);
      if (id > 0) {
        h = id;
        _nativeFinalizer.attach(this, id, detach: this);
      }
    }
    _native = h;
    return h;
  }
}

/// 列表里的一项：要么是 HTML 节点，要么是 JSON 值。
class RuleItem {
  RuleItem.html(Node this._node, this.doc, {this.pageLevel = false})
    : _nativeNode = null,
      _listRule = null,
      _listIndex = -1,
      json = null;

  /// 原生节点项：不立即持有 Dart [Node]，只在真正需要（回落、JS 取 DOM）
  /// 时才按 [listRule]/[listIndex] 重新选中物化。
  RuleItem.htmlNative(
    this.doc,
    this._nativeNode, {
    this.pageLevel = false,
    String? listRule,
    int listIndex = -1,
  }) : _node = null,
       _listRule = listRule,
       _listIndex = listIndex,
       json = null;

  RuleItem.json(Object? this.json, this.doc)
    : _node = null,
      _nativeNode = null,
      _listRule = null,
      _listIndex = -1,
      pageLevel = false;

  final Node? _node;
  final int? _nativeNode;
  final String? _listRule;
  final int _listIndex;
  final Object? json;
  final RuleDoc doc;

  /// 页面级条目：`result` 绑的是整页原文（`<js>` 里常要自己 match 页面）。
  final bool pageLevel;

  bool _triedMaterialize = false;
  Node? _materialized;

  /// 是否为 HTML 节点项（含尚未物化的原生节点）。
  bool get isHtml => _node != null || _nativeNode != null;

  /// 是否持有原生节点号。
  bool get hasNative => _nativeNode != null;

  /// 原生节点号（仅 [hasNative] 时有意义；`kRuleDocRootNode` 表示整页根）。
  int get nativeNode => _nativeNode ?? 0;

  /// Dart 节点；原生项首次访问时才回落 `package:html` 解析物化。
  Node? get node {
    final direct = _node;
    if (direct != null) return direct;
    if (_nativeNode == null) return null;
    if (_triedMaterialize) return _materialized;
    _triedMaterialize = true;
    final d = doc.doc;
    Node? n;
    if (_nativeNode == kRuleDocRootNode) {
      n = d.documentElement ?? d;
    } else if (_listRule != null && _listIndex >= 0) {
      final nodes = LegadoRule.selectNodes(_listRule, d, doc.baseUrl);
      if (_listIndex < nodes.length) n = nodes[_listIndex];
    }
    _materialized = n;
    return n;
  }

  /// 该项的纯文本（给 JS 当 `result` 用）。
  ///
  /// 页面级条目返回**原始响应**——Legado 里 `<js>` 拿到的 `result` 就是整页源码，
  /// 脚本常对它做 `result.match(...)`；给成剥过标签的正文，这类脚本会全部空转。
  String get text {
    if (pageLevel) return doc.raw;
    final native = _nativeNode;
    if (native != null && native != kRuleDocRootNode && _node == null) {
      final h = doc.nativeHandle;
      if (h > 0) {
        final v = RuleNative.eval(h, native, 'text');
        if (v != null) return v.replaceAll(_wsRe, ' ').trim();
      }
    }
    final n = node;
    if (n is Element) {
      return n.text.replaceAll(_wsRe, ' ').trim();
    }
    if (n != null) return (n.text ?? '').trim();
    return JsonPath.asText(json);
  }

  /// 取元素属性原始值（未 trim）。原生项直接走 FFI；缺失/失效回落判空。
  String? attr(String name) {
    final native = _nativeNode;
    if (native != null && native != kRuleDocRootNode && _node == null) {
      final h = doc.nativeHandle;
      if (h > 0) {
        final v = RuleNative.attr(h, native, name);
        if (v != null) return v;
        // null 既可能是「没有这个属性」，也可能是句柄被 LRU 淘汰了：
        // 用空规则探活，还活着就直接当缺属性返回，避免为了一个缺失属性
        // 白触发整页 Dart 解析。
        if (RuleNative.eval(h, 0, '') != null) return null;
      }
    }
    final n = node;
    if (n is Element) return n.attributes[name];
    return null;
  }
}

/// 一条 `RuleEval.str` 规则的预解析结果。
class _ParsedStrRule {
  _ParsedStrRule(this.orParts, this.cleanParts)
    : hasJs = orParts.any((e) {
        final t = e.trim();
        return t.startsWith('<js>') || RuleEval._topLevelJsIndex(t) >= 0;
      });
  final List<String> orParts;
  final List<String> cleanParts;
  final bool hasJs;
}

class RuleEval {
  RuleEval._();

  // 规则串在列表里每项都会重复求值（搜索/目录几十到上千项 × 多字段）。
  // 解析结果（stripHeader、## 净化切分、|| 或分支切分）按原始规则串缓存；
  // JSON 源没有原生网格可用时，这一步省掉每格重复扫描规则串。
  static const int _ruleCacheMax = 1024;
  static final Map<String, _ParsedStrRule?> _strRuleCache =
      <String, _ParsedStrRule?>{};

  static _ParsedStrRule? _parsedStr(String rule) {
    if (_strRuleCache.containsKey(rule)) return _strRuleCache[rule];
    final r = LegadoRule.stripHeader(rule.trim());
    _ParsedStrRule? parsed;
    if (r.isNotEmpty) {
      final parts = _splitClean(r);
      parsed = _ParsedStrRule(_splitOr(parts[0]), parts);
    }
    if (_strRuleCache.length >= _ruleCacheMax) _strRuleCache.clear();
    _strRuleCache[rule] = parsed;
    return parsed;
  }

  /// 当前源的基础地址（JS 的 `baseUrl`、相对地址补全都用它）。
  static Future<List<RuleItem>> list(String rule, RuleDoc doc) async {
    final r = LegadoRule.stripHeader(rule.trim());
    if (r.isEmpty) return const [];
    if (r.startsWith(':_')) return const [];

    for (final alt in _splitOr(r)) {
      final items = await _listOne(alt, doc);
      if (items.isNotEmpty) return items;
    }
    return const [];
  }

  /// 单值求值。规则写多个 `||` 时取第一个非空。
  static Future<String> str(String rule, RuleItem item) async {
    final sync = _tryEvalStrSync(rule, item);
    if (sync != null) return sync;
    return _strAsync(rule, item);
  }

  /// 同步求值快路径：不含 JS 的规则（HTML/JSONPath/净化）直接算完，
  /// 免掉 [str] / [_evalOrParts] / [_evalAlt] / [_evalPlain] 四层 async
  /// 在列表 × 多字段场景下的成千上万次 Future 调度。
  /// 返回 null 表示规则含 JS，交给 [_strAsync]。
  static String? _tryEvalStrSync(String rule, RuleItem item) {
    final parsed = _parsedStr(rule);
    if (parsed == null) return '';
    if (parsed.hasJs) return null;

    var text = '';
    for (final alt in parsed.orParts) {
      final t = alt.trim();
      if (t.isEmpty) continue;
      String v;
      if (t.startsWith('\$')) {
        final root = item.json ?? item.doc.json;
        v = root == null ? '' : JsonPath.firstString(root, t);
      } else if (item.isHtml) {
        v = '';
        if (item.hasNative) {
          final h = item.doc.nativeHandle;
          if (h > 0) {
            final raw = RuleNative.eval(h, item.nativeNode, t);
            if (raw != null) {
              if (raw.isNotEmpty) {
                text = raw;
                break;
              }
              continue;
            }
          }
        }
        final n = item.node;
        if (n == null) continue;
        v = LegadoRule.evaluate(t, n, item.doc.baseUrl).value;
      } else {
        v = JsonPath.asText(item.json);
      }
      if (v.isNotEmpty) {
        text = v;
        break;
      }
    }
    return _applyClean(text, parsed.cleanParts).trim();
  }

  static String _applyClean(String text, List<String> parts) {
    // 与 LegadoRule.evaluate 同一套链式净化：`a##pattern##repl##p2##r2`。
    // 以前这里的循环条件是 `i + 1 < parts.length`，规则只写「##正则」不写
    // 替换串（Legado 里等价于删掉匹配，很常见）时整段净化被直接跳过——
    // 同一条规则走 HTML 分支会净化、走 RuleEval 分支不净化，两边结果不一致。
    for (var i = 1; i < parts.length; i += 2) {
      final pattern = parts[i];
      if (pattern.isEmpty) continue;
      final repl = i + 1 < parts.length ? parts[i + 1] : '';
      try {
        final re = _cleanRegExp(pattern);
        if (re == null) continue;
        text = text.replaceAllMapped(re, (m) => _expandGroups(repl, m));
      } catch (_) {}
    }
    return text;
  }

  static Future<String> _strAsync(String rule, RuleItem item) async {
    final parsed = _parsedStr(rule);
    if (parsed == null) return '';

    final parts = parsed.cleanParts;
    var text = await _evalOrParts(parsed.orParts, item);
    return _applyClean(text, parts).trim();
  }

  /// 页面级单值（正文规则用：`result` 是整页原文）。
  static Future<String> strOfDoc(String rule, RuleDoc doc) =>
      str(rule, _docItem(doc));

  /// 页面级条目（整页根），给 [strGrid] 批量求多字段用。
  static RuleItem docItem(RuleDoc doc) => _docItem(doc);

  /// 批量网格求值：`items × rules` 矩阵，每格与 `await str(rules[j], items[i])` 完全一致。
  ///
  /// 原生句柄可用且列表项全是同一 doc 的原生节点（含整页根
  /// [kRuleDocRootNode]）时，用一次 FFI 网格算完多节点 × 多字段
  /// （目录几百章 × 2 字段、搜索几十条 × 13 字段、详情页一次 12 字段），
  /// 不再逐格跨 FFI；单格原生不支持（`##` 净化 / JS / JSONPath / 项被物化）
  /// 再逐格回落 [str]。
  static Future<List<List<String>>> strGrid(
    List<RuleItem> items,
    List<String> rules,
  ) async {
    if (items.isEmpty) return const [];
    final out = List<List<String>>.generate(
      items.length,
      (_) => List<String>.filled(rules.length, ''),
    );
    if (rules.isEmpty) return out;
    final doc = items.first.doc;
    final h = doc.nativeHandle;
    List<List<String?>>? grid;
    if (h > 0 &&
        items.every((it) => it.hasNative && identical(it.doc, doc))) {
      grid = RuleNative.evalGrid(
        h,
        [for (final it in items) it.nativeNode],
        rules,
      );
    }
    for (var i = 0; i < items.length; i++) {
      for (var j = 0; j < rules.length; j++) {
        final v = grid == null ? null : grid[i][j];
        if (v != null) {
          out[i][j] = v;
          continue;
        }
        final sync = _tryEvalStrSync(rules[j], items[i]);
        out[i][j] = sync ?? await _strAsync(rules[j], items[i]);
      }
    }
    return out;
  }

  static RuleItem _docItem(RuleDoc doc) {
    if (doc.nativeHandle > 0) {
      return RuleItem.htmlNative(doc, kRuleDocRootNode, pageLevel: true);
    }
    return RuleItem.html(doc.doc.documentElement ?? doc.doc, doc, pageLevel: true);
  }

  // ---------------- 地址模板 ----------------

  /// 展开搜索地址模板，并**执行其中的 JS 表达式**。
  ///
  /// Legado 的地址模板里除了 `{{key}}` / `{{page}}` 还允许写任意 JS：
  /// `{{new Date().getTime()}}`、`{{(page-1)*20}}`、`{{java.md5Encode(key)}}`。
  /// 旧实现把认不出的 `{{...}}` 直接删掉，URL 就少一段参数——站方返回首页，
  /// 表现成「搜索无结果」，很难看出是模板没展开。
  static Future<String> fillTemplate(
    String tpl, {
    required String key,
    String page = '1',
    String baseUrl = '',
  }) async {
    if (tpl.isEmpty) return '';
    final k = Uri.encodeQueryComponent(key);
    final base = baseUrl.replaceAll(_trailingSlashRe, '');
    final host = Uri.tryParse(baseUrl)?.host ?? '';

    // 1) 已知占位符先同步替换（这一步不可能失败）。
    //    `{{source.key}}` 是 Legado 的源地址写法，等价于 baseUrl。
    var out = tpl
        .replaceAll('{{source.key}}', base)
        .replaceAll('{{source.url}}', base)
        .replaceAll('{{key}}', k)
        .replaceAll('{{searchKey}}', k)
        .replaceAll('{{page}}', page)
        .replaceAll('{{baseUrl}}', base)
        .replaceAll('{{host}}', host)
        .replaceAll('%s', k);

    // 2) 剩下的 {{...}} 是 JS 表达式，逐个子求值
    final matches = _tplVarRe.allMatches(out).toList();
    if (matches.isNotEmpty) {
      final doc = RuleDoc(raw: '', baseUrl: baseUrl);
      // page 必须是数字：Legado 模板里大量 `(page-1)*20` 这种算式，
      // 字符串会拼成 '11' 而不是 20，分页地址直接错。
      final vars = <String, Object?>{
        'result': '',
        'baseUrl': baseUrl,
        'key': key,
        'page': int.tryParse(page) ?? double.tryParse(page) ?? page,
        'host': host,
      };
      for (final m in matches) {
        final expr = m.group(1)!.trim();
        if (expr.isEmpty) continue;
        if (!_jsEnabled) continue; // 关掉引擎 = 算不出来，留着让可选段丢弃
        final r = await JsEngine.instance.run(
          expr,
          vars: vars,
          prelude: doc.prelude,
          host: (name, args) => _host(name, args, doc),
        );
        // 只在求值成功时替换；失败要把 `{{...}}` 留着，
        // 可选段 `<...>` 才能据此判断「展不开」并整段丢掉（见第 3 步）。
        if (r.ok) out = out.replaceAll(m.group(0)!, r.value);
      }
    }

    // 3) 可选段 `<,&p={{page}}>`：尖括号本身要丢掉；
    //    内部还有没展开的表达式说明这段依赖的东西不存在，整段丢弃，
    //    否则会拼出 `,&p=` 这种畸形参数。
    out = out.replaceAllMapped(_tplTagRe, (m) {
      final inner = m.group(1) ?? '';
      return inner.contains('{{') ? '' : inner;
    });

    // 兜底：不留任何 {{}} 在 URL 里
    return out.replaceAll(_tplLeftRe, '');
  }

  // ---------------- 内部 ----------------

  static Future<String> _evalOrParts(
    List<String> alternatives,
    RuleItem item,
  ) async {
    for (final alt in alternatives) {
      final v = await _evalAlt(alt, item);
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static Future<String> _evalAlt(String alt, RuleItem item) async {
    final t = alt.trim();
    if (t.isEmpty) return '';

    // `<js>...</js>`：脚本块整体就是一个表达式
    if (t.startsWith('<js>')) {
      final end = t.lastIndexOf('</js>');
      final src = end > 4 ? t.substring(4, end) : t.substring(4);
      return _runJs(src, item, seed: item.text);
    }

    // `前缀@js:脚本`：前缀的结果作为 `result`
    final jsAt = _topLevelJsIndex(t);
    if (jsAt >= 0) {
      final prefix = t.substring(0, jsAt);
      final src = t.substring(jsAt + 4);
      final seed = prefix.trim().isEmpty
          ? item.text
          : await _evalAlt(prefix, item);
      return _runJs(src, item, seed: seed);
    }

    return _evalPlain(t, item);
  }

  static Future<String> _evalPlain(String t, RuleItem item) async {
    // JSONPath
    if (t.startsWith('\$')) {
      final root = item.json ?? item.doc.json;
      if (root == null) return '';
      return JsonPath.firstString(root, t);
    }
    // HTML
    if (item.isHtml) {
      if (item.hasNative) {
        final h = item.doc.nativeHandle;
        if (h > 0) {
          final v = RuleNative.eval(h, item.nativeNode, t);
          if (v != null) return v;
        }
      }
      final n = item.node;
      if (n == null) return '';
      return LegadoRule.evaluate(t, n, item.doc.baseUrl).value;
    }
    // JSON 项上的非 JSONPath 规则（如净化、正则）：作用在值本身
    return JsonPath.asText(item.json);
  }

  static Future<List<RuleItem>> _listOne(String alt, RuleDoc doc) async {
    final t = alt.trim();
    if (t.isEmpty) return const [];

    if (t.startsWith('<js>')) {
      final end = t.lastIndexOf('</js>');
      final src = end > 4 ? t.substring(4, end) : t.substring(4);
      final out = await _runJs(
        src,
        RuleItem.html(doc.doc, doc, pageLevel: true),
        seed: doc.raw,
      );
      return _fromText(out, doc);
    }

    final jsAt = _topLevelJsIndex(t);
    if (jsAt >= 0) {
      final prefix = t.substring(0, jsAt).trim();
      final src = t.substring(jsAt + 4);
      if (prefix.isEmpty) {
        final out = await _runJs(
          src,
          RuleItem.html(doc.doc, doc, pageLevel: true),
          seed: doc.raw,
        );
        return _fromText(out, doc);
      }
      final base = await _listOne(prefix, doc);
      if (base.isEmpty) {
        final out = await _runJs(
          src,
          RuleItem.html(doc.doc, doc, pageLevel: true),
          seed: doc.raw,
        );
        return _fromText(out, doc);
      }
      final out = <RuleItem>[];
      for (final it in base) {
        final v = await _runJs(src, it, seed: it.text);
        out.addAll(_fromText(v, doc));
      }
      return out;
    }

    if (t.startsWith('\$')) {
      final root = doc.json;
      if (root == null) return const [];
      final vals = JsonPath.query(root, t);
      return [for (final v in vals) RuleItem.json(v, doc)];
    }

    final h = doc.nativeHandle;
    if (h > 0) {
      final ids = RuleNative.list(h, t);
      if (ids != null) {
        return [
          for (var i = 0; i < ids.length; i++)
            RuleItem.htmlNative(doc, ids[i], listRule: t, listIndex: i),
        ];
      }
    }

    final nodes = LegadoRule.selectNodes(t, doc.doc, doc.baseUrl);
    return [for (final n in nodes) RuleItem.html(n, doc)];
  }

  /// 脚本结果 → 列表项。
  ///
  /// 支持三种返回形态：JSON 数组（接口类源最常见）、换行/逗号分隔、单个地址。
  static List<RuleItem> _fromText(String out, RuleDoc doc) {
    final t = out.trim();
    if (t.isEmpty) return const [];

    if (t.startsWith('[') || t.startsWith('{')) {
      try {
        final v = jsonDecode(t);
        if (v is List) {
          return [for (final e in v) RuleItem.json(e, doc)];
        }
        if (v is Map) return [RuleItem.json(v, doc)];
      } catch (_) {}
    }

    final lines = t
        .split(_nlRe)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.length > 1) {
      return [for (final l in lines) RuleItem.json(l, doc)];
    }
    return [RuleItem.json(t, doc)];
  }

  /// 找到顶层（不在括号/引号内）的 `@js:` 位置。
  static int _topLevelJsIndex(String s) {
    var depth = 0;
    var inQuote = false;
    String? q;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (inQuote) {
        if (c == q) inQuote = false;
        continue;
      }
      if (c == '"' || c == "'") {
        inQuote = true;
        q = c;
        continue;
      }
      if (c == '(' || c == '[') depth++;
      if (c == ')' || c == ']') depth--;
      if (depth == 0 && s.startsWith('@js:', i)) {
        return i;
      }
    }
    return -1;
  }

  static List<String> _splitOr(String s) {
    final out = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    var inQuote = false;
    String? q;
    var inJsBlock = false;
    var jsTail = false;
    var i = 0;

    while (i < s.length) {
      final c = s[i];

      // 进入 `@js:` 之后整段都是脚本，里面的 `||` 是逻辑或，绝不能切开
      if (jsTail) {
        buf.write(c);
        i++;
        continue;
      }
      if (inJsBlock) {
        if (s.startsWith('</js>', i)) {
          buf.write('</js>');
          i += 5;
          inJsBlock = false;
          continue;
        }
        buf.write(c);
        i++;
        continue;
      }
      if (s.startsWith('<js>', i)) {
        buf.write('<js>');
        i += 4;
        inJsBlock = true;
        continue;
      }
      if (inQuote) {
        if (c == q) inQuote = false;
        buf.write(c);
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        inQuote = true;
        q = c;
        buf.write(c);
        i++;
        continue;
      }
      if (c == '(' || c == '[') depth++;
      if (c == ')' || c == ']') depth--;
      if (depth == 0 && s.startsWith('@js:', i)) {
        jsTail = true;
        buf.write('@js:');
        i += 4;
        continue;
      }
      if (depth == 0 && s.startsWith('||', i)) {
        out.add(buf.toString());
        buf.clear();
        i += 2;
        continue;
      }
      // 单竖线是异次元的「或」：`id.a@tag.img@src|class.b@tag.img@src`
      if (depth == 0 && c == '|') {
        out.add(buf.toString());
        buf.clear();
        i++;
        continue;
      }
      buf.write(c);
      i++;
    }
    out.add(buf.toString());

    final res = <String>[];
    for (final e in out) {
      final t = e.trim();
      if (t.isNotEmpty) res.add(t);
    }
    return res.isEmpty ? <String>[s] : res;
  }

  static List<String> _splitClean(String r) {
    if (r.contains('##')) return r.split('##');
    final at = r.lastIndexOf('@');
    if (at < 0) return [r];
    final hash = r.indexOf('#', at + 1);
    if (hash < 0) return [r];
    return [r.substring(0, hash), r.substring(hash + 1)];
  }

  static String _expandGroups(String repl, Match m) {
    if (!repl.contains('\$')) return repl;
    return repl.replaceAllMapped(_groupRefRe, (x) {
      final i = int.tryParse(x.group(1)!) ?? 0;
      if (i <= 0 || i > m.groupCount) return '';
      return m.group(i) ?? '';
    });
  }

  // ---------------- JS ----------------

  static Future<String> _runJs(
    String script,
    RuleItem item, {
    required String seed,
  }) async {
    if (!_jsEnabled) return '';
    final doc = item.doc;
    final pageRaw = doc.vars['page'] ?? '1';
    final res = await JsEngine.instance.run(
      script,
      vars: {
        'result': seed,
        'baseUrl': doc.baseUrl,
        'key': doc.vars['key'] ?? '',
        // page 要是数字：脚本里 (page-1)*20 这类算式才对
        'page': int.tryParse(pageRaw) ?? double.tryParse(pageRaw) ?? pageRaw,
        'bookName': doc.vars['bookName'] ?? '',
        'bookAuthor': doc.vars['bookAuthor'] ?? '',
        'title': doc.vars['title'] ?? '',
        'src': doc.baseUrl,
        'host': Uri.tryParse(doc.baseUrl)?.host ?? '',
      },
      prelude: doc.prelude,
      host: (name, args) => _host(name, args, doc),
    );
    return res.ok ? res.value : '';
  }

  /// JS 开关：关掉后所有脚本规则直接返回空，行为和旧版本一致。
  static bool _jsEnabled = true;
  static bool get jsEnabled => _jsEnabled;
  static set jsEnabled(bool v) => _jsEnabled = v;

  static Future<Object?> _host(
    String name,
    List<Object?> args,
    RuleDoc doc,
  ) async {
    switch (name) {
      case 'ajax':
      case 'connect':
      case 'head':
        final url = _abs('${args.isEmpty ? '' : args[0]}', doc.baseUrl);
        if (url.isEmpty) return '';
        final opts = _jsonMap(args.length > 1 ? args[1] : null);
        try {
          final res = await Net.get(
            url,
            method: '${opts['method'] ?? 'GET'}',
            body: opts['body']?.toString(),
            headers: _headers(opts['headers']),
            referer: doc.baseUrl,
            timeout: const Duration(seconds: 16),
          );
          return res.body;
        } catch (_) {
          return '';
        }

      case 'post':
        final url = _abs('${args.isEmpty ? '' : args[0]}', doc.baseUrl);
        if (url.isEmpty) return '';
        final body = '${args.length > 1 ? args[1] ?? '' : ''}';
        final hdrs = _headers(_jsonMap(args.length > 2 ? args[2] : null));
        try {
          final res = await Net.get(
            url,
            method: 'POST',
            body: body,
            headers: hdrs,
            referer: doc.baseUrl,
            timeout: const Duration(seconds: 16),
          );
          return res.body;
        } catch (_) {
          return '';
        }

      case 'ajaxAll':
        final raw = '${args.isEmpty ? '[]' : args[0]}';
        final urls = <String>[];
        try {
          final v = jsonDecode(raw);
          if (v is List) {
            for (final e in v) {
              final u = _abs('$e', doc.baseUrl);
              if (u.isNotEmpty) urls.add(u);
            }
          }
        } catch (_) {}
        if (urls.isEmpty) return const <String>[];
        final out = await Future.wait(
          urls.map((u) async {
            try {
              final r = await Net.get(u, referer: doc.baseUrl);
              return r.body;
            } catch (_) {
              return '';
            }
          }),
        );
        return out;

      case 'getString':
      case 'getStringList':
      case 'getElement':
      case 'getElements':
        final rule = '${args.isEmpty ? '' : args[0]}';
        final html = '${args.length > 1 ? args[1] ?? '' : ''}';
        return _cssHost(name, rule, html, doc);

      case 'aes':
      case 'webView':
      case 'importScript':
        return JsEngine.unsupportedHost;
    }
    return '';
  }

  static Object _cssHost(String name, String rule, String html, RuleDoc doc) {
    if (rule.trim().isEmpty) {
      return name == 'getElements' || name == 'getStringList'
          ? const <String>[]
          : '';
    }
    final d = html.trim().isEmpty ? doc.doc : html_parser.parse(html);
    final base = doc.baseUrl;

    if (name == 'getString') {
      return LegadoRule.extract(rule, d, base);
    }
    if (name == 'getElement') {
      final nodes = LegadoRule.selectNodes(rule, d, base);
      return nodes.isEmpty ? '' : nodes.first.outerHtml;
    }
    if (name == 'getElements') {
      final nodes = LegadoRule.selectNodes(rule, d, base);
      return [for (final n in nodes) n.outerHtml];
    }
    // getStringList：先按节点取文本，取不到再按行切
    final nodes = LegadoRule.selectNodes(rule, d, base);
    if (nodes.isNotEmpty) {
      final out = <String>[];
      for (final n in nodes) {
        final v = LegadoRule.extract('text', n, base).trim();
        if (v.isNotEmpty) out.add(v);
      }
      if (out.isNotEmpty) return out;
    }
    final one = LegadoRule.extract(rule, d, base);
    return one
        .split(_nlRe)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static Map<String, Object?> _jsonMap(Object? raw) {
    if (raw == null) return const {};
    if (raw is Map) return raw.cast<String, Object?>();
    final s = '$raw';
    if (!s.trim().startsWith('{')) return const {};
    try {
      final v = jsonDecode(s);
      return v is Map ? v.cast<String, Object?>() : const {};
    } catch (_) {
      return const {};
    }
  }

  static Map<String, String>? _headers(Object? raw) {
    final m = _jsonMap(raw);
    if (m.isEmpty) return null;
    return {for (final e in m.entries) '${e.key}': '${e.value}'};
  }

  static String _abs(String url, String base) {
    final u = url.trim();
    if (u.isEmpty) return '';
    if (_httpPrefixRe.hasMatch(u)) return u;
    try {
      final baseUri = parseBaseUriCached(base);
      if (baseUri == null) return u;
      return baseUri.resolve(u).toString();
    } catch (_) {
      return u;
    }
  }
}
