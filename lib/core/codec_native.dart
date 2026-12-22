/// 通用编解码 Rust 原生绑定（`tool/hanmap_rs/src/codec.rs`）：
///   - `han_b64_decode`：严格 Base64 解码（标准/URL 字母表，4 字节对齐）
///   - `han_gzip_decompress`：单 member gzip 解压（含 CRC32/ISIZE 校验）
///
/// 降级契约：仅 Android 且 so 加载成功才返回结果；非 Android / 输入非法 /
/// 解压或校验失败一律返回 null，调用方回落 `dart:convert` / `dart:io`，
/// 行为与异常语义保持完全一致。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, BytesBuilder, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _OpC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _OpD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _CodecLib {
  _CodecLib(this._alloc, this._free, this._b64, this._gunzip, this._sort);

  final _AllocD _alloc;
  final _FreeD _free;
  final _OpD _b64;
  final _OpD _gunzip;
  final _OpD _sort;

  Uint8List? _call(_OpD fn, List<int> input) {
    final cap = input.isEmpty ? 1 : input.length;
    final inp = _alloc(cap);
    if (inp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (input.isNotEmpty) {
        inp.asTypedList(input.length).setAll(0, input);
      }
      final outPtr = fn(inp, input.length, outLenPtr);
      if (outPtr == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen == 0) return Uint8List(0);
        return Uint8List.fromList(outPtr.asTypedList(outLen));
      } finally {
        _free(outPtr, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inp, cap);
      calloc.free(outLenPtr);
    }
  }

  Uint8List? b64Decode(String s) => _call(_b64, utf8.encode(s));
  Uint8List? gzipDecode(List<int> data) => _call(_gunzip, data);

  List<int>? naturalSort(List<String> names) {
    final b = BytesBuilder(copy: false);
    final bd = ByteData(4)..setUint32(0, names.length, Endian.little);
    b.add(bd.buffer.asUint8List(0, 4));
    for (final name in names) {
      final nb = utf8.encode(name);
      final h = ByteData(4)..setUint32(0, nb.length, Endian.little);
      b.add(h.buffer.asUint8List(0, 4));
      b.add(nb);
    }
    final out = _call(_sort, b.toBytes());
    if (out == null || out.length < 4) return null;
    final view = ByteData.sublistView(out);
    final count = view.getUint32(0, Endian.little);
    if (count != names.length || out.length != 4 + count * 4) return null;
    final order = List<int>.generate(
      count,
      (i) => view.getUint32(4 + i * 4, Endian.little),
      growable: false,
    );
    // 校验是合法排列，避免损坏数据把 UI 排序成乱序。
    final seen = List<bool>.filled(count, false);
    for (final idx in order) {
      if (idx < 0 || idx >= count || seen[idx]) return null;
      seen[idx] = true;
    }
    return order;
  }
}

_CodecLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _CodecLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_OpC, _OpD>('han_b64_decode'),
      dylib.lookupFunction<_OpC, _OpD>('han_gzip_decompress'),
      dylib.lookupFunction<_OpC, _OpD>('han_natural_sort'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生编解码库是否可用（诊断/测试探针用）。
bool get codecNativeReady {
  _ensureLoaded();
  return _lib != null;
}

/// 严格 Base64 解码；非法输入 / 不可用返回 null（调用方回落 `base64Decode`）。
Uint8List? nativeBase64Decode(String s) {
  _ensureLoaded();
  return _lib?.b64Decode(s);
}

/// 单 member gzip 解压；损坏 / 不可用返回 null（调用方回落 `gzip.decode`）。
Uint8List? nativeGzipDecompress(List<int> data) {
  _ensureLoaded();
  return _lib?.gzipDecode(data);
}

/// 文件名批量自然排序；返回排好序的原始下标；不可用返回 null（调用方回落
/// Dart `_naturalCompare`）。
List<int>? nativeNaturalSort(List<String> names) {
  _ensureLoaded();
  return _lib?.naturalSort(names);
}