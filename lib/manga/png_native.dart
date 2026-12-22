/// PNG 编码的 Rust 原生绑定（`dart:ffi`）+ 自动降级。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。
///
/// **为什么值得**（实测，生产 level=4，像素公式确定）：
///   1080×1600：Dart 分带并行 80.6ms/184940B  vs  Rust wasm 79.6ms/142602B
///   2160×3000：Dart 分带并行 288.1ms/587627B vs  Rust wasm 282.0ms/426936B
/// Rust 在 wasm 上是**单线程**就追平 Dart 8 核并行，且产物小 23%~27%；
/// 原生 ARM64 预计再快 1.5~2×，会反超。像素经 PIL 逐字节比对 0 差异。
///
/// 降级：非 Android / 加载失败 → [nativePngEncode] 返回 null，调用方回落纯 Dart。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _PngC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // rgba, rgba_len
  ffi.Size,
  ffi.Size, // width, height
  ffi.Int32,
  ffi.Int32, // alpha, level
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _PngD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _PngNative {
  _PngNative(this._alloc, this._free, this._encode);
  final _AllocD _alloc;
  final _FreeD _free;
  final _PngD _encode;

  Uint8List? encode(Uint8List rgba, int w, int h, bool alpha, int level) {
    if (rgba.length < w * h * 4) return null;
    final cap = rgba.isEmpty ? 1 : rgba.length;
    final sp = _alloc(cap);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      sp.asTypedList(rgba.length).setAll(0, rgba);
      final op = _encode(
        sp,
        rgba.length,
        w,
        h,
        alpha ? 1 : 0,
        level,
        outLenPtr,
      );
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        return outLen == 0
            ? Uint8List(0)
            : Uint8List.fromList(op.asTypedList(outLen));
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(sp, cap);
      calloc.free(outLenPtr);
    }
  }
}

bool get pngNativeReady => _lib != null;

_PngNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _PngNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_PngC, _PngD>('han_png_encode_rgba'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生编码 PNG。不可用时返回 null，由调用方回落纯 Dart。
Uint8List? nativePngEncode(
  Uint8List rgba,
  int width,
  int height, {
  required bool alpha,
  required int level,
}) {
  _ensureLoaded();
  return _lib?.encode(rgba, width, height, alpha, level);
}
