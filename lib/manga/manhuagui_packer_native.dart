/// 漫画柜（manhuagui）章节页 packer 展开的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/mhg.rs` 的 `han_mhg_expand`。
/// 与 Dart `expandPacker` 逐字等价；仅 Android 且 payload 达到阈值时走原生，
/// 非 Android / 短串 / 非法输入 / 溢出一律返回 null 回落 Dart 原实现。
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
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Int32,
  ffi.Pointer<ffi.Size>,
);
typedef _ExpandD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _MhgPackerLib {
  _MhgPackerLib(this._alloc, this._free, this._expand);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ExpandD _expand;

  String? expand(String payload, String dict, int radix) {
    final pb = utf8.encode(payload);
    final db = utf8.encode(dict);
    final pCap = pb.isEmpty ? 1 : pb.length;
    final dCap = db.isEmpty ? 1 : db.length;
    final pp = _alloc(pCap);
    if (pp == ffi.nullptr) return null;
    final dp = _alloc(dCap);
    if (dp == ffi.nullptr) {
      _free(pp, pCap);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      if (pb.isNotEmpty) pp.asTypedList(pb.length).setAll(0, pb);
      if (db.isNotEmpty) dp.asTypedList(db.length).setAll(0, db);
      final op = _expand(pp, pb.length, dp, db.length, radix, lp);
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
      _free(pp, pCap);
      _free(dp, dCap);
      calloc.free(lp);
    }
  }
}

_MhgPackerLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _MhgPackerLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ExpandC, _ExpandD>('han_mhg_expand'),
    );
  } catch (_) {
    _lib = null;
  }
}

class MhgPackerNative {
  MhgPackerNative._();

  /// 低于此长度直接走 Dart：小 payload 很快，不值一次 FFI。
  static const int minChars = 512;

  /// 返回展开结果；不可用或失败返回 null（调用方走 Dart 原实现）。
  static String? expand(String payload, String dict, int radix) {
    if (payload.length < minChars || radix <= 0 || radix > 0x7fffffff) {
      return null;
    }
    _ensureLoaded();
    return _lib?.expand(payload, dict, radix);
  }
}