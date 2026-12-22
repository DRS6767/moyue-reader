/// 文档 / 网页标签剥离（Rust `han_markup_text`）的 FFI 绑定。
///
/// 单遍扫描替代 `_stripHtml` 的 4 条正则 + 7 次实体替换 + 空行折叠，
/// 供 AI 附件读取（HTML / XML / EPUB / DOCX）使用；任何异常返回 null，
/// 调用方回落 Dart 旧实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _MarkupC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _MarkupD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _MarkupNative {
  _MarkupNative(this._alloc, this._free, this._strip);
  final _AllocD _alloc;
  final _FreeD _free;
  final _MarkupD _strip;

  String? strip(String input) {
    final bytes = utf8.encode(input);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      final op = _strip(p, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return '';
        return utf8.decode(op.asTypedList(outLen), allowMalformed: false);
      } catch (_) {
        return null;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(p, cap);
      calloc.free(lp);
    }
  }
}

_MarkupNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _MarkupNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_MarkupC, _MarkupD>('han_markup_text'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 标签剥离；原生不可用 / 失败返回 null，调用方回落 Dart 实现。
String? nativeMarkupText(String input) {
  if (input.isEmpty) return '';
  _ensureLoaded();
  return _lib?.strip(input);
}