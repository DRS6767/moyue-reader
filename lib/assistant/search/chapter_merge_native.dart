/// 智能合章分组起点（`ChapterMerger`）的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/chapter_merge.rs` 的 `han_chapter_merge`。
/// 一次 FFI 返回每个合并组的起始目录下标；正文本身不搬进原生，只传长度。
/// 非 Android / 旧 so / 非法输入 / 返回格式异常时返回 null，调用方回落
/// `ChapterMerger` 的 Dart 原实现。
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

typedef _MergeC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _MergeD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

void _putU32(Uint8List b, int off, int v) {
  b[off] = v & 0xFF;
  b[off + 1] = (v >> 8) & 0xFF;
  b[off + 2] = (v >> 16) & 0xFF;
  b[off + 3] = (v >> 24) & 0xFF;
}

class _ChapterMergeNativeLib {
  _ChapterMergeNativeLib(this._alloc, this._free, this._merge);

  final _AllocD _alloc;
  final _FreeD _free;
  final _MergeD _merge;

  List<int>? invoke(List<String> names, List<int> bodyLens) {
    final n = names.length;
    if (n == 0 || n != bodyLens.length || n > 200000) return null;
    final encoded = <List<int>>[];
    var totalLen = 4;
    for (final name in names) {
      final b = utf8.encode(name);
      if (b.length > 0xFFFFFFFF) return null;
      encoded.add(b);
      totalLen += 4 + b.length + 4;
      if (totalLen > 0x7FFFFFFF) return null;
    }
    final inPtr = _alloc(totalLen);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final dst = inPtr.asTypedList(totalLen);
      _putU32(dst, 0, n);
      var off = 4;
      for (var i = 0; i < n; i++) {
        final b = encoded[i];
        _putU32(dst, off, b.length);
        off += 4;
        if (b.isNotEmpty) {
          dst.setAll(off, b);
          off += b.length;
        }
        _putU32(dst, off, bodyLens[i]);
        off += 4;
      }
      final op = _merge(inPtr, totalLen, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      if (outLen < 4 || outLen > 4 + 4 * n) {
        // 输出长度异常：不按 outLen 归还，避免错误长度传给 han_free。
        return null;
      }
      try {
        final v = op.asTypedList(outLen);
        final raw = Uint8List.fromList(v);
        final count = raw[0] | (raw[1] << 8) | (raw[2] << 16) | (raw[3] << 24);
        if (count < 1 || count > n || 4 + count * 4 != outLen) return null;
        final starts = <int>[];
        var prev = -1;
        for (var i = 0; i < count; i++) {
          final p = 4 + i * 4;
          final s = raw[p] | (raw[p + 1] << 8) | (raw[p + 2] << 16) |
              (raw[p + 3] << 24);
          if (s < 0 || s >= n || s <= prev) return null;
          if (i == 0 && s != 0) return null;
          prev = s;
          starts.add(s);
        }
        return starts;
      } finally {
        _free(op, outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inPtr, totalLen);
      calloc.free(outLenPtr);
    }
  }
}

_ChapterMergeNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ChapterMergeNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_MergeC, _MergeD>('han_chapter_merge'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 测试用覆盖：非空时先走它（返回 null / 异常 / 非法列表验证回落）。
List<int>? Function(List<String> names, List<int> bodyLens)?
debugChapterMergeOverride;

/// 原生计算合章分组起点；不可用或结果异常返回 null。
List<int>? nativeChapterMergeStarts(List<String> names, List<int> bodyLens) {
  final override = debugChapterMergeOverride;
  if (override != null) {
    try {
      return override(names, bodyLens);
    } catch (_) {
      return null;
    }
  }
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.invoke(names, bodyLens);
  } catch (_) {
    return null;
  }
}