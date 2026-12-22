/// 禁漫（JM）接口响应 AES-256-ECB 解密的 Rust 原生绑定。
///
/// 与其它 `*_native.dart` 共用 `libhanmap.so`，独立加载器。仅 Android 惰性加载；
/// 旧版本 so 缺符号、非 Android、输入非法或原生失败时返回 null，调用方回落
/// 原纯 Dart 实现并保留原本的异常语义。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _JmDecryptC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Int64,
  ffi.Pointer<ffi.Size>,
);
typedef _JmDecryptD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);
typedef _JmScrambleC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Int64,
  ffi.Int64,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _JmScrambleD = ffi.Pointer<ffi.Uint8> Function(
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _JmNative {
  _JmNative(
    this._alloc,
    this._free,
    this._decrypt,
    this._scramble,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _JmDecryptD _decrypt;
  final _JmScrambleD? _scramble;

  /// 批量算条带数；旧 so 缺符号/失败返回 null。
  Uint8List? scrambleNums(int scrambleId, int aid, List<String> names) {
    final fn = _scramble;
    if (fn == null || names.isEmpty) return null;
    final b = BytesBuilder(copy: false);
    for (final name in names) {
      final nb = utf8.encode(name);
      final n = nb.length;
      b.addByte(n & 0xff);
      b.addByte((n >> 8) & 0xff);
      b.addByte((n >> 16) & 0xff);
      b.addByte((n >> 24) & 0xff);
      b.add(nb);
    }
    final bytes = b.toBytes();
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(aid, scrambleId, p, bytes.length, names.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      if (outLen != names.length) {
        _free(op, outLen == 0 ? 1 : outLen);
        return null;
      }
      try {
        return Uint8List.fromList(op.asTypedList(outLen));
      } finally {
        _free(op, outLen);
      }
    } finally {
      _free(p, cap);
      calloc.free(lp);
    }
  }

  /// 解密 base64 密文并返回 UTF-8 文本；失败（非法 base64/密文）返回 null。
  String? decrypt(String data, int ts) {
    final bytes = Uint8List.fromList(utf8.encode(data));
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _decrypt(p, bytes.length, ts, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      if (outLen == 0) {
        _free(op, 1);
        return '';
      }
      try {
        return utf8.decode(op.asTypedList(outLen), allowMalformed: true);
      } finally {
        _free(op, outLen);
      }
    } finally {
      _free(p, cap);
      calloc.free(lp);
    }
  }
}

_JmNative? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _JmScrambleD? scramble;
    try {
      scramble = dylib.lookupFunction<_JmScrambleC, _JmScrambleD>(
        'han_jm_scramble_nums',
      );
    } catch (_) {
      scramble = null; // 旧 so 缺符号：条带数走纯 Dart 逐张 MD5
    }
    _lib = _JmNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_JmDecryptC, _JmDecryptD>('han_jm_decrypt'),
      scramble,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 禁漫接口 data 解密（UTF-8 文本）；不可用/失败返回 null。
String? nativeJmDecryptData(String data, int ts) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.decrypt(data, ts);
  } catch (_) {
    return null;
  }
}

/// 批量计算章内所有图片的条带数；不可用/失败返回 null，调用方逐张回落。
Uint8List? nativeJmScrambleNums(
  int scrambleId,
  int aid,
  List<String> filenames,
) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.scrambleNums(scrambleId, aid, filenames);
  } catch (_) {
    return null;
  }
}