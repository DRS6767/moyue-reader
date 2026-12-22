/// 繁简转换的 **Rust 原生实现** 绑定（`dart:ffi`）+ 自动降级。
///
/// 设计要点：
///   1. **可选加速，不是唯一路径**。`libhanmap.so` 只在 Android 打包进来；
///      iOS / 桌面 / `flutter test` 上根本加载不到，此时 `nativeReady == false`，
///      调用方（[T2S] / [S2T]）继续走纯 Dart，行为与以前一模一样。
///   2. 加载失败**绝不抛**：任何异常都吞掉并保持 `_lib == null`，这样即便某个
///      ABI 版本对不上，也只是「没加速」，不会把「看书」这件事搞崩。
///   3. 只暴露两个热路径：`convert`（繁↔简）与 `mayContain`（全文搜索粗筛）。
///      词表在 `.so` 里 `OnceLock` 解析一次，跨调用复用。
///
/// 内存约定（与 Rust `han_alloc/han_free` 对齐）：
///   - 输入：`han_alloc(len)` 拿一块可写缓冲 → 写 UTF-8 → 传指针；
///   - 输出：`han_convert` 返回新指针 + 长度，读完立刻 `han_free`；
///   - `han_convert` 返回 null 表示「未改变」，直接用原文，省一次拷贝。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

/// 方向常量，与 Rust 侧 `dir` 参数一致。
const int _kDirT2S = 0;
const int _kDirS2T = 1;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _ConvertC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Int32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ConvertD = ffi.Pointer<ffi.Uint8> Function(
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);
typedef _MayC = ffi.Int32 Function(ffi.Int32, ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _MayD = int Function(int, ffi.Pointer<ffi.Uint8>, int);
typedef _VariantLinesC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Int32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _VariantLinesD = ffi.Pointer<ffi.Uint8> Function(
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 批 123：一行转换结果（[index] 是原列表下标）。
class VariantLineEdit {
  const VariantLineEdit(this.index, this.text);
  final int index;
  final String text;
}

class _HanNative {
  _HanNative(
    this._alloc,
    this._free,
    this._convert,
    this._may,
    this._variantLines,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ConvertD _convert;
  final _MayD _may;

  /// 旧 `.so` 没有这个符号时为 null（只影响整章按行转换，回落 Dart）。
  final _VariantLinesD? _variantLines;

  bool get hasVariantLines => _variantLines != null;

  /// 转换；未改变返回 `null`（等价 Dart 侧 `identical(text, out)` 为真）。
  String? convert(int dir, String text) {
    final src = utf8.encode(text);
    final n = src.length;
    final cap = n == 0 ? 1 : n;
    final inPtr = _alloc(cap);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      inPtr.asTypedList(cap).setAll(0, src);
      final outPtr = _convert(dir, inPtr, n, outLenPtr);
      final outLen = outLenPtr.value;
      if (outPtr == ffi.nullptr || outLen == 0) return null;
      try {
        return utf8.decode(outPtr.asTypedList(outLen));
      } finally {
        _free(outPtr, outLen);
      }
    } finally {
      _free(inPtr, cap);
      calloc.free(outLenPtr);
    }
  }

  bool mayContain(int dir, String text) {
    final src = utf8.encode(text);
    final n = src.length;
    final cap = n == 0 ? 1 : n;
    final inPtr = _alloc(cap);
    try {
      inPtr.asTypedList(cap).setAll(0, src);
      return _may(dir, inPtr, n) != 0;
    } finally {
      _free(inPtr, cap);
    }
  }

  /// 调用 `han_variant_lines`；返回打包字节（调用方解析）。
  Uint8List? variantLines(
    List<String> lines, {
    required bool traditional,
    required Uint8List skipMask,
  }) {
    final fn = _variantLines;
    if (fn == null) return null;
    final joined = lines.join('\n');
    final src = utf8.encode(joined);
    final n = src.length;
    final cap = n == 0 ? 1 : n;
    final inPtr = _alloc(cap);
    final skipLen = skipMask.length;
    final skipCap = skipLen == 0 ? 1 : skipLen;
    final skipPtr = _alloc(skipCap);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      inPtr.asTypedList(cap).setAll(0, src);
      skipPtr.asTypedList(skipCap).setAll(0, skipMask);
      final outPtr = fn(
        traditional ? 1 : 0,
        inPtr,
        n,
        skipPtr,
        skipLen,
        outLenPtr,
      );
      if (outPtr == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < 4 || outLen > 64 * 1024 * 1024) return null;
        return Uint8List.fromList(outPtr.asTypedList(outLen));
      } finally {
        _free(outPtr, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(inPtr, cap);
      _free(skipPtr, skipCap);
      calloc.free(outLenPtr);
    }
  }
}

/// 原生库是否可用（`.so` 成功加载且符号齐全）。
bool get nativeReady => _lib != null;

_HanNative? _lib;
bool _tried = false;

/// 惰性加载一次。任何失败都静默吞掉（只降级，不抛）。
void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return; // 只有 Android 打包了 .so
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _VariantLinesD? variantLines;
    try {
      variantLines = dylib.lookupFunction<_VariantLinesC, _VariantLinesD>(
        'han_variant_lines',
      );
    } catch (_) {
      variantLines = null;
    }
    _lib = _HanNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ConvertC, _ConvertD>('han_convert'),
      dylib.lookupFunction<_MayC, _MayD>('han_may_contain'),
      variantLines,
    );
  } catch (_) {
    _lib = null;
  }
}

/// 繁→简（原生）。不可用或未改变时返回 `null`。
String? nativeT2SConvert(String text) {
  _ensureLoaded();
  return _lib?.convert(_kDirT2S, text);
}

/// 简→繁（原生）。不可用或未改变时返回 `null`。
String? nativeS2TConvert(String text) {
  _ensureLoaded();
  return _lib?.convert(_kDirS2T, text);
}

/// 粗筛（原生）。不可用时返回 `null`，让调用方走 Dart。
bool? nativeT2SMayContain(String text) {
  _ensureLoaded();
  return _lib?.mayContain(_kDirT2S, text);
}

/// 预热原生词表（避免首屏那次解析计入耗时）。不可用时无操作。
void nativeWarmUp() {
  _ensureLoaded();
  final l = _lib;
  if (l == null) return;
  l.convert(_kDirT2S, '');
  l.convert(_kDirS2T, '');
}

/// 测试用覆盖：非空时整章按行转换先走它（返回 null / 抛异常验证回落）。
List<VariantLineEdit>? Function(
  List<String> lines,
  bool traditional,
  List<int> skipMask,
)?
debugVariantLinesOverride;

/// 严格解析 `han_variant_lines` 输出：`u32 count + count × [u32 index, u32 len, utf8]`。
List<VariantLineEdit>? parseVariantLineEdits(Uint8List bytes, int lineCount) {
  if (bytes.length < 4) return null;
  final bd = ByteData.sublistView(bytes);
  var pos = 0;
  int u32() {
    if (pos + 4 > bytes.length) throw RangeError('short');
    final v = bd.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  try {
    final count = u32();
    if (count > lineCount) return null;
    if (count > (bytes.length - pos) ~/ 8) return null;
    final out = <VariantLineEdit>[];
    var lastIndex = -1;
    for (var i = 0; i < count; i++) {
      final index = u32();
      final len = u32();
      if (index >= lineCount || index <= lastIndex) return null;
      if (len > bytes.length - pos) return null;
      final text = utf8.decode(bytes.sublist(pos, pos + len));
      pos += len;
      out.add(VariantLineEdit(index, text));
      lastIndex = index;
    }
    if (pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

/// 整章按行目标字形转换（原生）。不可用 / 旧 so / 输入异常 / 数据非法返回 null。
///
/// 返回空列表表示无需改动（调用方应保持原列表对象）；非空为按行下标递增的编辑表。
List<VariantLineEdit>? nativeVariantLines(
  List<String> lines, {
  required bool traditional,
  required Uint8List skipMask,
}) {
  if (lines.isEmpty || skipMask.length != lines.length) return null;
  final override = debugVariantLinesOverride;
  if (override != null) {
    try {
      return override(lines, traditional, skipMask);
    } catch (_) {
      return null;
    }
  }
  _ensureLoaded();
  final l = _lib;
  if (l == null || !l.hasVariantLines) return null;
  try {
    final packed = l.variantLines(
      lines,
      traditional: traditional,
      skipMask: skipMask,
    );
    if (packed == null) return null;
    return parseVariantLineEdits(packed, lines.length);
  } catch (_) {
    return null;
  }
}
