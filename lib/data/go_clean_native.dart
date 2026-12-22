/// Go 站点适配器 `goClean` 的 Rust 原生绑定（长文本用）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/go_clean.rs` 的 `han_go_clean`，
/// 与 Dart `goClean` 逐字等价（NBSP→空格、去 `\r`、Dart trim、ECMAScript
/// `\s+` 折叠、丢空行）。仅 Android 且长文本（≥ 1024 码元）走原生，
/// 短文本 / 非 Android / 失败一律回落 Dart `_goCleanDart`。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _CleanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _CleanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _GoCleanLib {
  _GoCleanLib(this._alloc, this._free, this._clean);

  final _AllocD _alloc;
  final _FreeD _free;
  final _CleanD _clean;

  String? clean(String text) {
    final bytes = utf8.encode(text);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      final op = _clean(p, bytes.length, lp);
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
      _free(p, cap);
      calloc.free(lp);
    }
  }
}

_GoCleanLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _GoCleanLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_CleanC, _CleanD>('han_go_clean'),
    );
  } catch (_) {
    _lib = null;
  }
}

class GoCleanNative {
  GoCleanNative._();

  /// 低于此长度直接走 Dart：FFI 编解码 + 分配对这种短文本不划算。
  static const int minChars = 1024;

  static String? clean(String text) {
    if (text.length < minChars) return null;
    _ensureLoaded();
    return _lib?.clean(text);
  }
}