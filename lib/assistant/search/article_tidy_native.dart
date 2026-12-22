/// 正文段落清洗（`article_extractor.dart::_tidy`）的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/article_tidy.rs` 的 `han_article_tidy`。
/// 输入：段落列表，逐项 `utf8 + 0x00` 拼接；输出：`u32 count` + count ×
/// (`u32 len` + UTF-8 字节)。仅在 Android 惰性加载 `libhanmap.so`；非 Android、
/// 旧 so 缺符号、某段含 NUL、返回异常或解析失败时返回 null，由原 Dart 实现回落。
/// 注意：用户清洗规则 `applyUserCleanRules` 仍在 Dart 侧执行 —— 调用方只在
/// `userCleanRules` 为空时才走这里。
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

typedef _TidyC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _TidyD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _ArticleTidyNativeLib {
  _ArticleTidyNativeLib(this._alloc, this._free, this._tidy, this._cleanLines);

  final _AllocD _alloc;
  final _FreeD _free;
  final _TidyD _tidy;
  final _TidyD? _cleanLines;

  List<String>? tidy(List<String> paragraphs) {
    // 空列表：Rust 会 split 出单个空串 → 清洗为空 → 输出空列表；直接短路。
    if (paragraphs.isEmpty) return const <String>[];
    final builder = BytesBuilder(copy: false);
    for (final p in paragraphs) {
      if (p.contains('\u0000')) return null;
      builder.add(utf8.encode(p));
      builder.addByte(0);
    }
    final bytes = builder.takeBytes();
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
    final outLenPtr = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = _tidy(hp, bytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      outLen = outLenPtr.value;
      if (outLen < 4) return null;
      final data = ByteData.sublistView(op.asTypedList(outLen));
      final count = data.getUint32(0, Endian.little);
      var pos = 4;
      final out = <String>[];
      for (var i = 0; i < count; i++) {
        if (pos + 4 > outLen) return null;
        final n = data.getUint32(pos, Endian.little);
        pos += 4;
        if (pos + n > outLen) return null;
        out.add(utf8.decode(Uint8List.sublistView(data, pos, pos + n)));
        pos += n;
      }
      if (pos != outLen) return null;
      return out;
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(outLenPtr);
    }
  }

  List<String>? cleanBodyLines(String raw) {
    final fn = _cleanLines;
    if (fn == null) return null;
    final bytes = utf8.encode(raw);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
    final outLenPtr = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = fn(hp, bytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      outLen = outLenPtr.value;
      if (outLen < 4) return null;
      final data = ByteData.sublistView(op.asTypedList(outLen));
      final count = data.getUint32(0, Endian.little);
      var pos = 4;
      if (count > (outLen - pos) ~/ 4) return null;
      final out = <String>[];
      for (var i = 0; i < count; i++) {
        if (pos + 4 > outLen) return null;
        final n = data.getUint32(pos, Endian.little);
        pos += 4;
        if (pos + n > outLen) return null;
        out.add(utf8.decode(Uint8List.sublistView(data, pos, pos + n)));
        pos += n;
      }
      if (pos != outLen) return null;
      return out;
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(outLenPtr);
    }
  }
}

_ArticleTidyNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _TidyD? optional(String name) {
      try {
        return dylib.lookupFunction<_TidyC, _TidyD>(name);
      } catch (_) {
        return null;
      }
    }

    _lib = _ArticleTidyNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_TidyC, _TidyD>('han_article_tidy'),
      optional('han_clean_body_lines'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 正文清洗原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class ArticleTidyNative {
  ArticleTidyNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `_tidy` 的装配 / 回落路径。
  static List<String>? Function(List<String> paragraphs)? debugTidyOverride;

  /// 仅测试注入：验证 `cleanBodyLines` 全链路原生的装配 / 回落路径。
  static List<String>? Function(String raw)? debugCleanBodyLinesOverride;

  static List<String>? tidy(List<String> paragraphs) {
    final override = debugTidyOverride;
    if (override != null) {
      try {
        return override(paragraphs);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.tidy(paragraphs);
    } catch (_) {
      return null;
    }
  }

  static List<String>? cleanBodyLines(String raw) {
    final override = debugCleanBodyLinesOverride;
    if (override != null) {
      try {
        return override(raw);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.cleanBodyLines(raw);
    } catch (_) {
      return null;
    }
  }
}
