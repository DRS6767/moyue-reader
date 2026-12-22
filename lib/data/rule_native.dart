/// Legado 规则引擎（DOM 建树 + CSS 匹配 + 规则求值）的 Rust 原生绑定。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。对应 Rust
/// `tool/hanmap_rs/src/rule.rs` 的 `han_rule_open/close/list/eval/attr`。
///
/// **为什么值得**：`package:html` 的解析与 CSS 匹配全是纯 Dart，搜索页
/// 60~110KB 解析一次 40~53ms，目录 70KB 也要 41ms；而且每条字段规则都要
/// 各自遍历 DOM 回溯祖先。Rust 侧用 `tl` 建树、一次性把所有规则求值搬进
/// 原生，语义与 Dart `LegadoRule` / `RuleEval` 逐条对齐（对拍见
/// `tool/hanmap_rs/verify_rule.mjs`）。
///
/// 降级契约：规则含 JS / JSONPath / 净化（`##`、单 `#` 段）等 Rust 不处理
/// 的写法时，对应接口返回 null，由 `RuleEval` / `LegadoRule` 回落原 Dart
/// 路径；非 Android、加载失败、句柄失效同样返回 null/0。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

/// 传给原生 `han_rule_eval` 的哨兵：表示「Document 根」（等价 documentElement）。
///
/// Rust 里的 `NODE_DOC_ROOT = u32::MAX`，与 `han_rule_list` 返回的真实节点号
/// （从 0 起且小于节点数）不冲突。
const int kRuleDocRootNode = 0xFFFFFFFF;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _OpenC = ffi.Uint64 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _OpenD = int Function(ffi.Pointer<ffi.Uint8>, int);

typedef _CloseC = ffi.Void Function(ffi.Uint64);
typedef _CloseD = void Function(int);

typedef _ListC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Uint64,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ListD = ffi.Pointer<ffi.Uint8> Function(
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _EvalC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Uint64,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _EvalD = ffi.Pointer<ffi.Uint8> Function(
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _AttrC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Uint64,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _AttrD = ffi.Pointer<ffi.Uint8> Function(
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _GridC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Uint64,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _GridD = ffi.Pointer<ffi.Uint8> Function(
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

void _putU32(List<int> out, int offset, int value) {
  out[offset] = value & 0xff;
  out[offset + 1] = (value >> 8) & 0xff;
  out[offset + 2] = (value >> 16) & 0xff;
  out[offset + 3] = (value >> 24) & 0xff;
}

class _RuleNativeLib {
  _RuleNativeLib(
    this._alloc,
    this._free,
    this._open,
    this._close,
    this._list,
    this._eval,
    this._attr,
    this._grid,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _OpenD _open;
  final _CloseD _close;
  final _ListD _list;
  final _EvalD _eval;
  final _AttrD _attr;
  final _GridD? _grid;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  int open(String html) {
    final b = utf8.encode(html);
    final p = _write(b);
    if (p == ffi.nullptr) return 0;
    try {
      return _open(p, b.length);
    } finally {
      _free(p, b.length == 0 ? 1 : b.length);
    }
  }

  void close(int id) {
    if (id > 0) _close(id);
  }

  List<int>? list(int docId, String rule) {
    final rb = utf8.encode(rule);
    final rp = _write(rb);
    if (rp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _list(docId, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 4) return const <int>[];
        final data = op.asTypedList(outLen);
        int u32(int o) =>
            data[o] |
            (data[o + 1] << 8) |
            (data[o + 2] << 16) |
            (data[o + 3] << 24);
        final n = u32(0);
        final maxN = (outLen - 4) ~/ 4;
        final cnt = n > maxN ? maxN : n;
        final out = List<int>.generate(cnt, (i) => u32(4 + i * 4));
        return out;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }

  String? eval(int docId, int nodeId, String rule) {
    final rb = utf8.encode(rule);
    final rp = _write(rb);
    if (rp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _eval(docId, nodeId, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return '';
        return utf8.decode(op.asTypedList(outLen), allowMalformed: true);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }

  String? attr(int docId, int nodeId, String name) {
    final nb = utf8.encode(name);
    final np = _write(nb);
    if (np == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _attr(docId, nodeId, np, nb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return '';
        return utf8.decode(op.asTypedList(outLen), allowMalformed: true);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(np, nb.isEmpty ? 1 : nb.length);
      calloc.free(lp);
    }
  }

  /// 网格批量求值：nodes 外层 × rules 内层；单格 null = 该格回落 Dart。
  /// 整批失败（参数/内存/旧 so 无符号）返回 null。
  List<List<String?>>? evalGrid(int docId, List<int> nodeIds, List<String> rules) {
    final grid = _grid;
    if (grid == null || docId <= 0 || nodeIds.isEmpty || rules.isEmpty) {
      return null;
    }
    // 规则二进制：u32 count + count × (u32 len + utf8)
    final encoded = <List<int>>[for (final r in rules) utf8.encode(r)];
    var rulesSize = 4;
    for (final b in encoded) {
      rulesSize += 4 + b.length;
    }
    var nodesSize = 4 + nodeIds.length * 4;
    final rp = _alloc(rulesSize);
    if (rp == ffi.nullptr) return null;
    final np = _alloc(nodesSize);
    if (np == ffi.nullptr) {
      _free(rp, rulesSize);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final rb = rp.asTypedList(rulesSize);
      _putU32(rb, 0, rules.length);
      var off = 4;
      for (final b in encoded) {
        _putU32(rb, off, b.length);
        off += 4;
        if (b.isNotEmpty) rb.setRange(off, off + b.length, b);
        off += b.length;
      }
      final nb = np.asTypedList(nodesSize);
      _putU32(nb, 0, nodeIds.length);
      for (var i = 0; i < nodeIds.length; i++) {
        _putU32(nb, 4 + i * 4, nodeIds[i]);
      }
      final op = grid(docId, rp, rulesSize, np, nodesSize, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 8) return null;
        final data = op.asTypedList(outLen);
        int u32(int o) =>
            data[o] |
            (data[o + 1] << 8) |
            (data[o + 2] << 16) |
            (data[o + 3] << 24);
        final nc = u32(0);
        final rc = u32(4);
        if (nc != nodeIds.length || rc != rules.length) return null;
        var pos = 8;
        final rows = <List<String?>>[];
        for (var i = 0; i < nc; i++) {
          final row = <String?>[];
          for (var j = 0; j < rc; j++) {
            if (pos >= outLen) return null;
            final ok = data[pos++];
            if (ok == 0) {
              row.add(null);
              continue;
            }
            if (ok != 1 || pos + 4 > outLen) return null;
            final len = u32(pos);
            pos += 4;
            if (len < 0 || pos + len > outLen) return null;
            row.add(
              len == 0
                  ? ''
                  : utf8.decode(
                      data.sublist(pos, pos + len),
                      allowMalformed: true,
                    ),
            );
            pos += len;
          }
          rows.add(row);
        }
        if (pos != outLen) return null;
        return rows;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(rp, rulesSize);
      _free(np, nodesSize);
      calloc.free(lp);
    }
  }
}

_RuleNativeLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    // 网格接口是批 51 新增的；旧 so 缺符号时只降级网格，不连累单值/列表求值。
    _GridD? grid;
    try {
      grid = dylib.lookupFunction<_GridC, _GridD>('han_rule_eval_grid');
    } catch (_) {
      grid = null;
    }
    _lib = _RuleNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_OpenC, _OpenD>('han_rule_open'),
      dylib.lookupFunction<_CloseC, _CloseD>('han_rule_close'),
      dylib.lookupFunction<_ListC, _ListD>('han_rule_list'),
      dylib.lookupFunction<_EvalC, _EvalD>('han_rule_eval'),
      dylib.lookupFunction<_AttrC, _AttrD>('han_rule_attr'),
      grid,
    );
  } catch (_) {
    _lib = null;
  }
}

/// Rust 规则引擎原生入口。全部方法在不可用时返回安全空值（0 / null）。
class RuleNative {
  RuleNative._();

  static bool get available {
    _ensureLoaded();
    return _lib != null;
  }

  /// 打开一份 HTML 文档，返回句柄（0 = 不可用或失败）。
  static int open(String html) {
    _ensureLoaded();
    return _lib?.open(html) ?? 0;
  }

  /// 关闭文档句柄（幂等）。
  static void close(int docId) {
    _lib?.close(docId);
  }

  /// `RuleEval.list` 的 HTML 分支。null = 规则不支持，交回 Dart。
  static List<int>? list(int docId, String rule) {
    _ensureLoaded();
    return _lib?.list(docId, rule);
  }

  /// 单值求值（[nodeId] 为 `kRuleDocRootNode` 表示整页根）。null = 交回 Dart。
  static String? eval(int docId, int nodeId, String rule) {
    _ensureLoaded();
    return _lib?.eval(docId, nodeId, rule);
  }

  /// 取元素原始属性值（未 trim、已解实体）。null = 无此属性 / 不可用。
  static String? attr(int docId, int nodeId, String name) {
    _ensureLoaded();
    return _lib?.attr(docId, nodeId, name);
  }

  /// 批量网格求值：`nodes × rules`，单格 null = 该格原生不支持。
  /// 整批 null = 不可用/参数失败；调用方逐格回落 `RuleEval.str`。
  static List<List<String?>>? evalGrid(
    int docId,
    List<int> nodeIds,
    List<String> rules,
  ) {
    _ensureLoaded();
    return _lib?.evalGrid(docId, nodeIds, rules);
  }
}