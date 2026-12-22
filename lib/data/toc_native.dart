/// TXT 目录识别（`txt_toc.dart` 的 `scanToc` / `countChapterLikeLines` /
/// `looksLikeTocTitle`）的 Rust 原生绑定 + 自动降级。
///
/// 与 `parse_native.dart` / `split_content_native.dart` 共用 `libhanmap.so`，
/// 独立加载器（惰性打开一次，失败则所有方法返回 null，调用方走原 Dart 路径）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/toc.rs` 的 `han_toc_scan` /
/// `han_toc_scan2` / `han_toc_is_title`。
/// 对拍：`tool/hanmap_rs/gen_toc_golden.dart` + `verify_toc.mjs`（wasm + node）。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Pointer<ffi.Size>,
);
typedef _ScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _Scan2C = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Size>,
);
typedef _Scan2D = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _IsTitleC = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size, ffi.Uint32);
typedef _IsTitleD = int Function(ffi.Pointer<ffi.Uint8>, int, int);

class _TocNativeLib {
  _TocNativeLib(this._alloc, this._free, this._scan, this._scan2, this._isTitle);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ScanD _scan;
  final _Scan2D? _scan2;
  final _IsTitleD _isTitle;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  /// 解码一段 `u32 count + count 个 (u32 line, u32 rule)`，返回 (扁平数组, 新偏移)。
  ({List<int> flat, int next})? _decodeHits(ByteData bd, int p, int outLen) {
    if (p + 4 > outLen) return null;
    final n = bd.getUint32(p, Endian.little);
    final start = p + 4;
    final maxN = (outLen - start) ~/ 8;
    final cnt = n > maxN ? maxN : n;
    final out = List<int>.filled(cnt * 2, 0);
    for (var i = 0; i < cnt; i++) {
      out[i * 2] = bd.getUint32(start + i * 8, Endian.little);
      out[i * 2 + 1] = bd.getUint32(start + i * 8 + 4, Endian.little);
    }
    return (flat: out, next: start + n * 8);
  }

  /// 返回扁平的 `[line, ruleIdx, line, ruleIdx, ...]`；失败返回 null。
  List<int>? scan(List<String> lines, int mask) {
    final text = lines.join('\n');
    final b = utf8.encode(text);
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _scan(p, b.length, mask, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 4) return null;
        final bytes = op.asTypedList(outLen);
        final bd = ByteData.sublistView(bytes);
        return _decodeHits(bd, 0, outLen)?.flat;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      calloc.free(lp);
    }
  }

  /// 双掩码：一次 UTF-8 编码整段文本，返回两组扁平命中的 record；失败 null。
  ({List<int> a, List<int> b})? scanPairText(String text, int maskA, int maskB) {
    final fn = _scan2;
    if (fn == null) return null;
    final b = utf8.encode(text);
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(p, b.length, maskA, maskB, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 8) return null;
        final bytes = op.asTypedList(outLen);
        final bd = ByteData.sublistView(bytes);
        final ra = _decodeHits(bd, 0, outLen);
        if (ra == null) return null;
        final rb = _decodeHits(bd, ra.next, outLen);
        if (rb == null) return null;
        return (a: ra.flat, b: rb.flat);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      calloc.free(lp);
    }
  }

  /// 单行判定：true/false；参数非法返回 null（调用方走 Dart）。
  bool? isTitle(String trimmed, int maxLen) {
    final b = utf8.encode(trimmed);
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    try {
      final r = _isTitle(p, b.length, maxLen);
      if (r < 0) return null;
      return r == 1;
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
    }
  }
}

_TocNativeLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _Scan2D? scan2;
    try {
      scan2 = dylib.lookupFunction<_Scan2C, _Scan2D>('han_toc_scan2');
    } catch (_) {
      scan2 = null;
    }
    _lib = _TocNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScanC, _ScanD>('han_toc_scan'),
      scan2,
      dylib.lookupFunction<_IsTitleC, _IsTitleD>('han_toc_is_title'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// TXT 目录识别原生入口；不可用/失败全部返回 null，由 `txt_toc.dart` 回落。
class TocNative {
  TocNative._();

  static bool get available {
    _ensureLoaded();
    return _lib != null;
  }

  /// 整本扫描：`mask` 的 bit i = `TxtTocRules.builtin[i]` 是否启用。
  /// 返回扁平的 `[line, ruleIdx, ...]`，失败返回 null。
  static List<int>? scanLines(List<String> lines, int mask) {
    _ensureLoaded();
    return _lib?.scan(lines, mask);
  }

  /// 双掩码整本扫描（直接传完整正文，避免 join 再编码一次）：
  /// 返回 `(a, b)` 两组扁平 `[line, ruleIdx, ...]`；不可用/失败返回 null。
  static ({List<int> a, List<int> b})? scanTextPair(
    String text,
    int maskA,
    int maskB,
  ) {
    _ensureLoaded();
    return _lib?.scanPairText(text, maskA, maskB);
  }

  /// 单行 `looksLikeTocTitle`（输入已 trim）；失败返回 null。
  static bool? looksLikeTitle(String trimmed, {int maxLen = 90}) {
    _ensureLoaded();
    return _lib?.isTitle(trimmed, maxLen);
  }
}