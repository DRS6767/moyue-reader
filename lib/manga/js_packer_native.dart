/// 动漫之家系（dm5 / 1kkk）`chapterfun.ashx` packer 展开的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/js_packer.rs` 的 `han_js_packer_expand`。
/// 仅 Android 且模板达到阈值时走原生，非 Android / 短串 / 非法参数 /
/// 异常一律返回 null 回落 Dart 原实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _ExpandC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ExpandD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _JsPackerLib {
  _JsPackerLib(this._alloc, this._free, this._expand, this._expandBase62);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ExpandD _expand;
  final _ExpandD _expandBase62;

  String? expand(String template, String dict, int a, int c, {bool base62 = false}) {
    final tb = utf8.encode(template);
    final db = utf8.encode(dict);
    final tCap = tb.isEmpty ? 1 : tb.length;
    final dCap = db.isEmpty ? 1 : db.length;
    final tp = _alloc(tCap);
    if (tp == ffi.nullptr) return null;
    final dp = _alloc(dCap);
    if (dp == ffi.nullptr) {
      _free(tp, tCap);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      if (tb.isNotEmpty) tp.asTypedList(tb.length).setAll(0, tb);
      if (db.isNotEmpty) dp.asTypedList(db.length).setAll(0, db);
      final op = (base62 ? _expandBase62 : _expand)(tp, tb.length, a, c, dp, db.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return '';
        return utf8.decode(op.asTypedList(outLen));
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(tp, tCap);
      _free(dp, dCap);
      calloc.free(lp);
    }
  }
}

_JsPackerLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _JsPackerLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ExpandC, _ExpandD>('han_js_packer_expand'),
      dylib.lookupFunction<_ExpandC, _ExpandD>('han_manhuaren_expand'),
    );
  } catch (_) {
    _lib = null;
  }
}

class JsPackerNative {
  JsPackerNative._();

  /// 低于此长度直接走 Dart：小模板很快，不值一次 FFI。
  static const int minChars = 512;

  /// 返回展开结果；不可用或失败返回 null（调用方走 Dart 原实现）。
  static String? expand(String template, String dict, int a, int c) {
    if (template.length < minChars) return null;
    if (a < 2 || a > 36 || c <= 0 || c > 4096) return null;
    _ensureLoaded();
    return _lib?.expand(template, dict, a, c);
  }

  /// 漫画人 base62 变体（字母表 `0-9a-zA-Z`）。
  static String? expandBase62(String template, String dict, int a, int c) {
    if (template.length < minChars) return null;
    if (a < 2 || a > 62 || c <= 0 || c > 4096) return null;
    _ensureLoaded();
    return _lib?.expand(template, dict, a, c, base62: true);
  }
}