/// Rust 封面缩略图绑定（解码 JPEG/PNG/WebP → 512px → JPEG）+ 后台 isolate。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _ThumbC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Size,
  ffi.Int32,
  ffi.Pointer<ffi.Size>,
);
typedef _ThumbD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _ThumbNative {
  _ThumbNative(this._alloc, this._free, this._thumb);
  final _AllocD _alloc;
  final _FreeD _free;
  final _ThumbD _thumb;

  Uint8List? make(Uint8List src, int maxW, int maxH, int quality) {
    if (src.isEmpty) return null;
    final sp = _alloc(src.length);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      sp.asTypedList(src.length).setAll(0, src);
      final op = _thumb(sp, src.length, maxW, maxH, quality, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        return outLen == 0
            ? null
            : Uint8List.fromList(op.asTypedList(outLen));
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(sp, src.length);
      calloc.free(outLenPtr);
    }
  }
}

_ThumbNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ThumbNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ThumbC, _ThumbD>('han_cover_thumb'),
    );
  } catch (_) {
    _lib = null;
  }
}

bool get coverThumbNativeReady {
  _ensureLoaded();
  return _lib != null;
}

Uint8List? nativeCoverThumb(
  Uint8List src, {
  int maxWidth = 512,
  int maxHeight = 768,
  int quality = 82,
}) {
  _ensureLoaded();
  return _lib?.make(src, maxWidth, maxHeight, quality);
}

/// 后台 isolate 里做解码 + 缩小 + 重编码；不可用或失败返回 null 用原图。
Future<Uint8List?> makeCoverThumb(Uint8List src) async {
  if (src.length < 16 * 1024 || !coverThumbNativeReady) return null;
  try {
    return await Isolate.run(() => _thumbInIsolate(src));
  } catch (_) {
    return null;
  }
}

Uint8List? _thumbInIsolate(Uint8List src) => nativeCoverThumb(src);
