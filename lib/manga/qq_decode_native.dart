/// QQ 漫画章节数据解码的 Rust 原生绑定（`decodeChapterData` 纯计算段）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/qq_comic.rs` 的 `han_qq_decode`。
/// 输入 base64 脏串 + nonce，输出解码后的 JSON 文本；仅 Android 且长度达到
/// 阈值时走原生，非 Android / 短串 / 任何异常返回 null 回落 Dart 原实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _QqDecodeC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _QqDecodeD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _QqDecodeLib {
  _QqDecodeLib(this._alloc, this._free, this._decode);

  final _AllocD _alloc;
  final _FreeD _free;
  final _QqDecodeD _decode;

  String? decode(String data, String nonce) {
    final db = utf8.encode(data);
    final nb = utf8.encode(nonce);
    final dCap = db.isEmpty ? 1 : db.length;
    final nCap = nb.isEmpty ? 1 : nb.length;
    final dp = _alloc(dCap);
    if (dp == ffi.nullptr) return null;
    final np = _alloc(nCap);
    if (np == ffi.nullptr) {
      _free(dp, dCap);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      if (db.isNotEmpty) dp.asTypedList(db.length).setAll(0, db);
      if (nb.isNotEmpty) np.asTypedList(nb.length).setAll(0, nb);
      final op = _decode(dp, db.length, np, nb.length, lp);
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
      _free(dp, dCap);
      _free(np, nCap);
      calloc.free(lp);
    }
  }
}

_QqDecodeLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _QqDecodeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_QqDecodeC, _QqDecodeD>('han_qq_decode'),
    );
  } catch (_) {
    _lib = null;
  }
}

class QqDecodeNative {
  QqDecodeNative._();

  /// 低于此长度直接走 Dart：短串 `split('')` 很便宜，不值一次 FFI。
  static const int minChars = 512;

  /// 返回解码出的 JSON 文本；不可用或失败返回 null（调用方走 Dart 原实现）。
  static String? decodeJson(String data, String nonce) {
    if (data.length < minChars || nonce.isEmpty) return null;
    _ensureLoaded();
    return _lib?.decode(data, nonce);
  }
}