/// 漫蛙章节参数提取与 JS 转义还原的 Rust 原生绑定（批 115）。
///
/// Rust 入口：`tool/hanmap_rs/src/manwa.rs` 的 `han_manwa_params`，等价
/// Dart `extractManwaParams` + `manwaUnescapeJsString` + 去 ECMAScript `\s` 空白，
/// 输出清理后的 Base64 UTF-8；未匹配/空捕获/非法转义/非法 UTF-8 返回 null，
/// 调用方回落到 Dart 原实现。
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
typedef _ParamsC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ParamsD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _ManwaNativeLib {
  _ManwaNativeLib(this._alloc, this._free, this._params);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParamsD _params;

  String? extractClean(String html) {
    final hb = utf8.encode(html);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = _params(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return '';
      return utf8.decode(Uint8List.fromList(op.asTypedList(outLen)));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr) _free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }
}

_ManwaNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ManwaNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ParamsC, _ParamsD>('han_manwa_params'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 漫蛙章节参数原生入口。不可用/失败返回 null，调用方走 Dart 原实现。
class ManwaNative {
  ManwaNative._();

  /// 仅测试注入：验证 `decryptManwaChapterHtml` 的原生装配与回落。
  static String? Function(String html)? debugParamsOverride;

  /// 清理后的 Base64 字符串（已还原 JS 转义并去掉 JS 空白）。
  /// 返回 null 表示不可用/未匹配/异常，调用方回落 Dart。
  static String? cleanParams(String html) {
    final override = debugParamsOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.extractClean(html);
    } catch (_) {
      return null;
    }
  }
}