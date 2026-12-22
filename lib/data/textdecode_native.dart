/// 文本编码识别（UTF-16 / UTF-8 / GBK）的 Rust 原生绑定 + 自动降级。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。
///
/// **为什么值得**：`decodeText` 是导入 TXT / 读附件的必经之路。GBK 0.8MB
/// 实测 Rust wasm 34.8ms vs 纯 Dart（fast_gbk）78ms，约 2.2×；大书 3~5MB
/// 时省 100~200ms，是用户点「导入」后能感知的等待。导出 13/13 逐字符一致。
///
/// 降级：非 Android / 加载失败 → [nativeDecodeText] 返回 null，回落纯 Dart。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _DecodeC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // bytes, bytes_len
  ffi.Pointer<ffi.Size>, // out_len
  ffi.Pointer<ffi.Int32>, // out_encoding
);
typedef _DecodeD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Int32>,
);

typedef _DecodeCleanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // bytes, bytes_len
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _DecodeCleanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _WebDecodeC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // bytes, bytes_len
  ffi.Int32, // mode
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _WebDecodeD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _DecodeNative {
  _DecodeNative(this._alloc, this._free, this._decode, this._clean, this._web);
  final _AllocD _alloc;
  final _FreeD _free;
  final _DecodeD _decode;
  final _DecodeCleanD? _clean;
  final _WebDecodeD? _web;

  /// 返回解码后的字符串；失败返回 null。encoding: 0=utf16le,1=utf16be,
  /// 2=utf8,3=gbk,4=utf8_malformed。
  String? decode(Uint8List bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final sp = _alloc(cap);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    final encPtr = calloc<ffi.Int32>(1);
    try {
      if (bytes.isNotEmpty) sp.asTypedList(bytes.length).setAll(0, bytes);
      final op = _decode(sp, bytes.length, outLenPtr, encPtr);
      return _readAndFree(op, outLenPtr);
    } finally {
      _free(sp, cap);
      calloc.free(outLenPtr);
      calloc.free(encPtr);
    }
  }

  /// 解码 + 统一换行/删 BOM 一次 FFI 完成；旧 so 缺符号时返回 null。
  String? decodeClean(Uint8List bytes) {
    final fn = _clean;
    if (fn == null) return null;
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final sp = _alloc(cap);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) sp.asTypedList(bytes.length).setAll(0, bytes);
      final op = fn(sp, bytes.length, outLenPtr);
      return _readAndFree(op, outLenPtr);
    } finally {
      _free(sp, cap);
      calloc.free(outLenPtr);
    }
  }

  /// 网页/文库 GBK 解码；mode 0=声明 GBK（失败回落 UTF-8 lossy），
  /// mode 1=严格 GBK（失败返回 null）。旧 so 缺符号时返回 null。
  String? decodeWeb(Uint8List bytes, int mode) {
    final fn = _web;
    if (fn == null) return null;
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final sp = _alloc(cap);
    if (sp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) sp.asTypedList(bytes.length).setAll(0, bytes);
      final op = fn(sp, bytes.length, mode, outLenPtr);
      return _readAndFree(op, outLenPtr);
    } finally {
      _free(sp, cap);
      calloc.free(outLenPtr);
    }
  }

  String? _readAndFree(
    ffi.Pointer<ffi.Uint8> op,
    ffi.Pointer<ffi.Size> outLenPtr,
  ) {
    if (op == ffi.nullptr) return null;
    final outLen = outLenPtr.value;
    try {
      if (outLen == 0) return '';
      return utf8.decode(op.asTypedList(outLen), allowMalformed: true);
    } finally {
      _free(op, outLen == 0 ? 1 : outLen);
    }
  }
}

bool get decodeNativeReady => _lib != null;

_DecodeNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _DecodeCleanD? clean;
    try {
      clean = dylib.lookupFunction<_DecodeCleanC, _DecodeCleanD>(
        'han_decode_text_clean',
      );
    } catch (_) {
      clean = null; // 旧 so 缺符号：只影响导入清洗加速，其余解码照旧
    }
    _WebDecodeD? web;
    try {
      web = dylib.lookupFunction<_WebDecodeC, _WebDecodeD>('han_decode_web');
    } catch (_) {
      web = null; // 旧 so 缺符号：网页 GBK 走纯 Dart 回落
    }
    _lib = _DecodeNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_DecodeC, _DecodeD>('han_decode_text'),
      clean,
      web,
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生解码。不可用时返回 null，由调用方回落纯 Dart `decodeText`。
String? nativeDecodeText(List<int> bytes) {
  _ensureLoaded();
  if (_lib == null) return null;
  final u8 = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return _lib!.decode(u8);
}

/// 原生解码 + 统一换行/删 BOM（TXT 导入专用）。
/// 旧 so 缺 `han_decode_text_clean` 或非 Android 时返回 null，由调用方回落。
String? nativeDecodeCleanText(List<int> bytes) {
  _ensureLoaded();
  if (_lib == null || _lib!._clean == null) return null;
  final u8 = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return _lib!.decodeClean(u8);
}

/// 网页/文库文本解码：mode 0=声明 GBK（严格 GBK，失败回落 UTF-8 lossy），
/// mode 1=严格 GBK（非法/分配失败/旧 so 返回 null，调用方自行回落 Dart）。
String? nativeDecodeWebText(List<int> bytes, int mode) {
  _ensureLoaded();
  if (_lib == null || _lib!._web == null) return null;
  final u8 = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return _lib!.decodeWeb(u8, mode);
}
