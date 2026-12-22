/// 目录标题批量分类（`chapterOrdinal` + `isVolumeTitle`）的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/toc_classify.rs` 的 `han_toc_classify`。
/// 一次 FFI 把整页/整本目录的「章号 + 是否卷名」算完；非 Android / 旧 so /
/// 非法输入 / 返回格式异常时返回 null，调用方回落 Dart 原实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ClassifyC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ClassifyD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一条目录标题的分类结果。
typedef TocTitleClass = ({int? ordinal, bool isVolume});

/// 批 111 扩展分类：目录链路使用的 descOrdinal / 章节链接 / 导航词。
typedef TocTitleExt = ({int? descOrdinal, bool chapterLike, bool navWord});

const int _kNoOrd = -9223372036854775808; // i64::MIN

void _putU32(Uint8List b, int off, int v) {
  b[off] = v & 0xFF;
  b[off + 1] = (v >> 8) & 0xFF;
  b[off + 2] = (v >> 16) & 0xFF;
  b[off + 3] = (v >> 24) & 0xFF;
}

Uint8List? _encodeTitles(List<String> titles) {
  if (titles.length > 200000) return null;
  final encoded = <List<int>>[];
  var totalLen = 4;
  for (final t in titles) {
    final b = utf8.encode(t);
    if (b.length > 0xFFFFFFFF) return null;
    encoded.add(b);
    totalLen += 4 + b.length;
    if (totalLen > 0x7FFFFFFF) return null;
  }
  final dst = Uint8List(totalLen);
  _putU32(dst, 0, titles.length);
  var off = 4;
  for (final b in encoded) {
    _putU32(dst, off, b.length);
    off += 4;
    if (b.isNotEmpty) {
      dst.setAll(off, b);
      off += b.length;
    }
  }
  return dst;
}

class _TocClassifyNativeLib {
  _TocClassifyNativeLib(
    this._alloc,
    this._free,
    this._classify,
    this._classifyExt,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ClassifyD _classify;
  final _ClassifyD? _classifyExt;

  Uint8List? _call(_ClassifyD fn, Uint8List input) {
    final inPtr = _alloc(input.length);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      inPtr.asTypedList(input.length).setAll(0, input);
      final op = fn(inPtr, input.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      // 协议固定输出 4 + 12*count；长度异常说明 so 版本不匹配/内存损坏，直接放弃。
      if (outLen < 4 || outLen > 4 + 12 * 200000) return null;
      try {
        return Uint8List.fromList(op.asTypedList(outLen));
      } finally {
        _free(op, outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inPtr, input.length);
      calloc.free(outLenPtr);
    }
  }

  List<TocTitleClass>? invoke(List<String> titles) {
    final input = _encodeTitles(titles);
    if (input == null) return null;
    final bytes = _call(_classify, input);
    if (bytes == null) return null;
    if (bytes.length < 4 || bytes.length > 4 + 12 * titles.length) return null;
    final bd = ByteData.sublistView(bytes);
    final count = bd.getUint32(0, Endian.little);
    if (count != titles.length) return null;
    final expected = 4 + count * 12;
    if (expected != bytes.length) return null;
    final result = <TocTitleClass>[];
    for (var i = 0; i < count; i++) {
      final p = 4 + i * 12;
      final rawOrd = bd.getInt64(p, Endian.little);
      final flags = bd.getUint32(p + 8, Endian.little);
      result.add((
        ordinal: rawOrd == _kNoOrd ? null : rawOrd,
        isVolume: (flags & 1) != 0,
      ));
    }
    return result;
  }

  List<TocTitleExt>? invokeExt(List<String> titles) {
    final fn = _classifyExt;
    if (fn == null) return null;
    final input = _encodeTitles(titles);
    if (input == null) return null;
    final bytes = _call(fn, input);
    if (bytes == null) return null;
    if (bytes.length < 4 || bytes.length > 4 + 12 * titles.length) return null;
    final bd = ByteData.sublistView(bytes);
    final count = bd.getUint32(0, Endian.little);
    if (count != titles.length) return null;
    final expected = 4 + count * 12;
    if (expected != bytes.length) return null;
    final result = <TocTitleExt>[];
    for (var i = 0; i < count; i++) {
      final p = 4 + i * 12;
      final rawOrd = bd.getInt64(p, Endian.little);
      final flags = bd.getUint32(p + 8, Endian.little);
      result.add((
        descOrdinal: rawOrd == _kNoOrd ? null : rawOrd,
        chapterLike: (flags & 1) != 0,
        navWord: (flags & 2) != 0,
      ));
    }
    return result;
  }
}

_TocClassifyNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final classify = dylib.lookupFunction<_ClassifyC, _ClassifyD>(
      'han_toc_classify',
    );
    _ClassifyD? classifyExt;
    try {
      classifyExt = dylib.lookupFunction<_ClassifyC, _ClassifyD>(
        'han_toc_classify_ext',
      );
    } catch (_) {
      classifyExt = null;
    }
    _lib = _TocClassifyNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      classify,
      classifyExt,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 测试用覆盖：非空时原生批量分类先走它（返回 null / 抛异常验证回落）。
List<TocTitleClass>? Function(List<String> titles)? debugTocClassifyOverride;

/// 测试用覆盖：扩展分类（descOrdinal / 章节链接 / 导航词）先走它。
List<TocTitleExt>? Function(List<String> titles)? debugTocClassifyExtOverride;

List<TocTitleClass>? nativeClassifyTocTitles(List<String> titles) {
  final override = debugTocClassifyOverride;
  if (override != null) {
    try {
      return override(titles);
    } catch (_) {
      return null;
    }
  }
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.invoke(titles);
  } catch (_) {
    return null;
  }
}

List<TocTitleExt>? nativeClassifyTocTitlesExt(List<String> titles) {
  final override = debugTocClassifyExtOverride;
  if (override != null) {
    try {
      return override(titles);
    } catch (_) {
      return null;
    }
  }
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.invokeExt(titles);
  } catch (_) {
    return null;
  }
}