/// 整本逐章映射（`chapter_alias.buildChapterMap`）的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/chapter_alias.rs` 的 `han_chapter_map`；
/// 章号仍由 Dart `chapterOrdinal` 预计算后随标题一起传入，Rust 负责标题清洗、
/// 别名判定与两轮映射，输出顺序与 Dart Map 插入顺序一致。
///
/// 仅 Android 惰性加载 `libhanmap.so`；非 Android / 旧 so / 非法输入 /
/// 返回格式不符合预期时返回 null，由 Dart 原实现回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _MapC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _MapD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef ChapterMapNativeResult = ({
  Map<int, int> pairs,
  List<int> unmapped,
});

const int _kNoOrd = -9223372036854775807 - 1;

void _putU32(Uint8List b, int off, int v) {
  b[off] = v & 0xFF;
  b[off + 1] = (v >> 8) & 0xFF;
  b[off + 2] = (v >> 16) & 0xFF;
  b[off + 3] = (v >> 24) & 0xFF;
}

void _putI64(Uint8List b, int off, int v) {
  final lo = v & 0xFFFFFFFF;
  final hi = (v >> 32) & 0xFFFFFFFF;
  _putU32(b, off, lo);
  _putU32(b, off + 4, hi);
}

int _readU32(Uint8List b, int off) =>
    b[off] |
    (b[off + 1] << 8) |
    (b[off + 2] << 16) |
    (b[off + 3] << 24);

class _ChapterAliasNativeLib {
  _ChapterAliasNativeLib(this._alloc, this._free, this._map);

  final _AllocD _alloc;
  final _FreeD _free;
  final _MapD _map;

  ChapterMapNativeResult? invoke(
    List<String> mineTitles,
    List<String> authority,
    int window,
    List<int?> ordinals,
  ) {
    if (mineTitles.length != ordinals.length) return null;
    if (mineTitles.length > 200000 || authority.length > 200000) return null;
    if (window < -0x80000000 || window > 10000) return null;

    final mineEncoded = <List<int>>[];
    final authEncoded = <List<int>>[];
    var totalLen = 12;
    for (final t in mineTitles) {
      final b = utf8.encode(t);
      if (b.length > 0xFFFFFFFF) return null;
      mineEncoded.add(b);
      totalLen += 12 + b.length;
      if (totalLen > 0x7FFFFFFF) return null;
    }
    for (final t in authority) {
      final b = utf8.encode(t);
      if (b.length > 0xFFFFFFFF) return null;
      authEncoded.add(b);
      totalLen += 4 + b.length;
      if (totalLen > 0x7FFFFFFF) return null;
    }

    final inPtr = _alloc(totalLen);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final dst = inPtr.asTypedList(totalLen);
      _putU32(dst, 0, mineTitles.length);
      _putU32(dst, 4, authority.length);
      _putU32(dst, 8, window & 0xFFFFFFFF);
      var off = 12;
      for (var i = 0; i < mineTitles.length; i++) {
        _putI64(dst, off, ordinals[i] ?? _kNoOrd);
        final b = mineEncoded[i];
        _putU32(dst, off + 8, b.length);
        off += 12;
        if (b.isNotEmpty) {
          dst.setAll(off, b);
          off += b.length;
        }
      }
      for (final b in authEncoded) {
        _putU32(dst, off, b.length);
        off += 4;
        if (b.isNotEmpty) {
          dst.setAll(off, b);
          off += b.length;
        }
      }
      final op = _map(inPtr, totalLen, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < 8 || outLen > 0xFFFFFFFF) return null;
        final v = op.asTypedList(outLen);
        final pairCount = _readU32(v, 0);
        final unmappedCount = _readU32(v, 4);
        if (pairCount > mineTitles.length ||
            unmappedCount > mineTitles.length) {
          return null;
        }
        final expected = 8 + pairCount * 8 + unmappedCount * 4;
        if (expected != outLen) return null;
        var p = 8;
        final pairs = <int, int>{};
        for (var k = 0; k < pairCount; k++) {
          final i = _readU32(v, p);
          final j = _readU32(v, p + 4);
          p += 8;
          if (i >= mineTitles.length || j >= authority.length) return null;
          pairs[i] = j;
        }
        final unmapped = <int>[];
        for (var k = 0; k < unmappedCount; k++) {
          final i = _readU32(v, p);
          p += 4;
          if (i >= mineTitles.length) return null;
          unmapped.add(i);
        }
        if (p != outLen || pairs.length != pairCount) return null;
        return (pairs: pairs, unmapped: unmapped);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inPtr, totalLen);
      calloc.free(outLenPtr);
    }
  }
}

_ChapterAliasNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ChapterAliasNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_MapC, _MapD>('han_chapter_map'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 测试用覆盖：非空时原生映射调用先走它（返回 null / 抛异常验证回落）。
ChapterMapNativeResult? Function(
  List<String> mineTitles,
  List<String> authority,
  int window,
  List<int?> ordinals,
)? debugChapterMapOverride;

ChapterMapNativeResult? nativeChapterMap({
  required List<String> mineTitles,
  required List<String> authority,
  required int window,
  required List<int?> ordinals,
}) {
  final override = debugChapterMapOverride;
  if (override != null) {
    try {
      return override(mineTitles, authority, window, ordinals);
    } catch (_) {
      return null;
    }
  }
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.invoke(mineTitles, authority, window, ordinals);
  } catch (_) {
    return null;
  }
}