/// 番茄正文 markup → 段落列表的 Rust 原生绑定（批 121）。
///
/// Rust 入口 `tool/hanmap_rs/src/fanqie_markup.rs::han_fanqie_markup`，与
/// `FqBookCrypto.markupToText` 逐字对齐。仅 Android 惰性加载 `libhanmap.so`；
/// 非 Android、旧 so 缺符号、返回畸形或含孤立代理时返回 null，调用方回落 Dart。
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
typedef _ParseC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ParseD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

List<String>? _decodeStrList(Uint8List data) {
  try {
    final bd = ByteData.sublistView(data);
    var pos = 0;
    int u32() {
      if (pos + 4 > data.length) throw const FormatException('truncated');
      final v = bd.getUint32(pos, Endian.little);
      pos += 4;
      return v;
    }

    final count = u32();
    if (count > (data.length - pos) ~/ 4) return null;
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      final n = u32();
      if (n > data.length - pos) return null;
      out.add(utf8.decode(Uint8List.sublistView(data, pos, pos + n)));
      pos += n;
    }
    if (pos != data.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

class _FanqieMarkupNativeLib {
  _FanqieMarkupNativeLib(this._alloc, this._free, this._markup);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD _markup;

  List<String>? markupToText(String markup) {
    final bytes = utf8.encode(markup);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
      op = _markup(hp, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen < 4) return null;
      return _decodeStrList(Uint8List.fromList(op.asTypedList(outLen)));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(lp);
    }
  }
}

_FanqieMarkupNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final fn = dylib.lookupFunction<_ParseC, _ParseD>('han_fanqie_markup');
    _lib = _FanqieMarkupNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      fn,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugFanqieMarkupOverride = List<String>? Function(String markup);

/// 番茄正文 markup 原生入口；不可用 / 失败返回 null，调用方回落 Dart。
class FanqieMarkupNative {
  FanqieMarkupNative._();

  static DebugFanqieMarkupOverride? debugMarkupOverride;

  static List<String>? markupToText(String markup) {
    final override = debugMarkupOverride;
    if (override != null) {
      try {
        return override(markup);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.markupToText(markup);
    } catch (_) {
      return null;
    }
  }

  static List<String>? debugParseStrList(Uint8List data) =>
      _decodeStrList(data);
}
