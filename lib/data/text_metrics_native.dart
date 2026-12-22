/// AI 上下文 token 粗估（Rust `han_estimate_tokens`）的 FFI 绑定。
///
/// 与 Dart `ContextCompactor.estimateTokens` 口径完全一致：宽字符记 1，
/// 其余码点按 3.6 字符 ≈ 1 token 向上取整。仅对较长字符串走原生，
/// 短串/非 Android/缺符号/失败一律返回 null，由调用方回落 Dart 实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

/// 低于这个长度（UTF-16 码元）直接走 Dart：FFI 编码/拷贝的固定开销
/// 在短串上不划算，历史里大量短消息/工具名会频繁命中。
const int kNativeTokensMinChars = 256;

typedef _EstimateC = ffi.Int64 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _EstimateD = int Function(ffi.Pointer<ffi.Uint8>, int);

class _TokenNative {
  _TokenNative(this._estimate);
  final _EstimateD _estimate;

  int? estimate(String input) {
    final bytes = utf8.encode(input);
    final n = bytes.length;
    if (n == 0) return 0;
    final p = calloc<ffi.Uint8>(n);
    if (p == ffi.nullptr) return null;
    try {
      p.asTypedList(n).setAll(0, bytes);
      final r = _estimate(p, n);
      return r < 0 ? null : r;
    } finally {
      calloc.free(p);
    }
  }
}

_TokenNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _TokenNative(
      dylib.lookupFunction<_EstimateC, _EstimateD>('han_estimate_tokens'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生 token 粗估；短串 / 原生不可用 / 失败返回 null，调用方回落 Dart。
int? nativeEstimateTokens(String input) {
  if (input.length < kNativeTokensMinChars) return null;
  _ensureLoaded();
  return _lib?.estimate(input);
}