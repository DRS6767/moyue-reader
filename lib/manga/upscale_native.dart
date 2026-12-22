/// 漫画超分卷积的 Rust 原生绑定（`dart:ffi`）+ 自动降级。
///
/// 与 `han_native` / `cipher_native` 共用同一个 `libhanmap.so`，独立加载器
/// 的好处同前：缺 `han_ups_scale_rgba` 不会连带拖累繁简 / 加密。
///
/// **为什么值得**：纯 Dart 那套可分离两趟卷积 + unsharp，实测单张
/// 1080×1600→1620×2400 要 **1337ms**；现有的「分带多 isolate」在本机反而
/// 只有 0.59x（15MB 浮点输入/输出的跨 isolate 拷贝把并行收益吃光）。
/// Rust 版单线程无拷贝，wasm 下 515ms（保守下界），原生 ARM64 更快。
///
/// **正确性**：已用 64 组 golden（8 尺寸 × 4 核 × 2 锐化，含透明图）逐像素
/// 验证，nearest/bilinear 零差异，Lanczos/CatmullRom 容许 maxDiff<=1
/// （sin 的 libm ULP 差异，放大后不可见）。
///
/// 降级：非 Android / 加载失败 / 符号缺失 → `nativeScaleRgba` 返回 null，
/// 调用方回落纯 Dart，行为与以前完全一样。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ScaleC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // src, src_len
  ffi.Size,
  ffi.Size,
  ffi.Size,
  ffi.Size, // sw, sh, dw, dh
  ffi.Int32,
  ffi.Double, // kernel_id, sharpen
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Int32>, // out_len, out_has_alpha
);
typedef _ScaleD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  int,
  int,
  int,
  double,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Int32>,
);

class _UpscaleNative {
  _UpscaleNative(this._alloc, this._free, this._scale);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ScaleD _scale;

  /// 返回 `(rgba, hasAlpha)`；Rust 侧失败返回 null。
  (Uint8List, bool)? scale(
    Uint8List src,
    int sw,
    int sh,
    int dw,
    int dh,
    int kernelId,
    double sharpen,
  ) {
    final srcLen = sw * sh * 4;
    if (src.length < srcLen) return null;
    final cap = srcLen == 0 ? 1 : srcLen;
    final sp = _alloc(cap);
    final outLenPtr = calloc<ffi.Size>(1);
    final hasAlphaPtr = calloc<ffi.Int32>(1);
    try {
      sp.asTypedList(srcLen).setAll(0, src);
      final op = _scale(
        sp,
        srcLen,
        sw,
        sh,
        dw,
        dh,
        kernelId,
        sharpen,
        outLenPtr,
        hasAlphaPtr,
      );
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        final out = outLen == 0
            ? Uint8List(0)
            : Uint8List.fromList(op.asTypedList(outLen));
        return (out, hasAlphaPtr.value != 0);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(sp, cap);
      calloc.free(outLenPtr);
      calloc.free(hasAlphaPtr);
    }
  }
}

/// 原生超分是否可用。
bool get upscaleNativeReady => _lib != null;

_UpscaleNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _UpscaleNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScaleC, _ScaleD>('han_ups_scale_rgba'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生超分。不可用 / 参数非法时返回 null，由调用方走纯 Dart。
(Uint8List, bool)? nativeScaleRgba(
  Uint8List src,
  int sw,
  int sh,
  int dw,
  int dh,
  int kernelId,
  double sharpen,
) {
  _ensureLoaded();
  return _lib?.scale(src, sw, sh, dw, dh, kernelId, sharpen);
}
