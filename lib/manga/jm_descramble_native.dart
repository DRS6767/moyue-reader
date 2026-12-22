/// 禁漫条带反混淆的 Rust 原生绑定（`dart:ffi`）+ 自动降级。
///
/// 与 `upscale_native` / `png_native` 共用 `libhanmap.so`。
/// 输入是 Flutter 解码后的 RGBA8888 原始像素，Rust 只做行条带重排（纯内存
/// 拷贝，主线程毫秒级），随后直接接 `nativePngEncode` 出 PNG，替代原先
/// 「Dart 逐行 setRange + Flutter ImageDescriptor 二次编码」的卡顿路径。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _JmC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // src, src_len
  ffi.Size,
  ffi.Size,
  ffi.Size, // w, h, num
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _JmD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _JmNative {
  _JmNative(this._alloc, this._free, this._descramble);
  final _AllocD _alloc;
  final _FreeD _free;
  final _JmD _descramble;

  Uint8List? run(Uint8List rgba, int w, int h, int num) {
    final need = w * h * 4;
    if (rgba.length < need || w <= 0 || h <= 0 || num <= 1) return null;
    final cap = need == 0 ? 1 : need;
    final sp = _alloc(cap);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      sp.asTypedList(need).setAll(0, rgba);
      final op = _descramble(sp, need, w, h, num, outLenPtr);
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

bool get jmDescrambleNativeReady => _lib != null;

_JmNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _JmNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_JmC, _JmD>('han_jm_descramble_rgba'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生反混淆重排。不可用 / 参数非法时返回 null，由调用方走纯 Dart。
Uint8List? nativeJmDescramble(Uint8List rgba, int width, int height, int num) {
  _ensureLoaded();
  return _lib?.run(rgba, width, height, num);
}
