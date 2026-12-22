/// 站点 API 正文解密/清洗的 Rust 原生绑定（七猫 / 刺猬猫 / 菠萝包）。
///
/// 与其它 `*_native.dart` 共用 `libhanmap.so`，独立加载器。仅 Android 惰性加载；
/// 旧版本 so 缺符号、非 Android、参数非法或返回数据不合预期时一律返回 null，
/// 调用方回落原有 Dart 实现并保持原本的异常语义。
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

typedef _QmC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _QmD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _BodyC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _BodyD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _ContentC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ContentD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _SetDictC = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _SetDictD = int Function(ffi.Pointer<ffi.Uint8>, int);

class _ApiContentNative {
  _ApiContentNative(
    this._alloc,
    this._free,
    this._qm,
    this._cwmEnvelope,
    this._cwmContent,
    this._sfSetDict,
    this._sfDecode,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _QmD _qm;
  final _BodyD _cwmEnvelope;
  final _ContentD _cwmContent;
  final _SetDictD _sfSetDict;
  final _BodyD _sfDecode;

  ffi.Pointer<ffi.Uint8> _write(Uint8List bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  String? _readString(ffi.Pointer<ffi.Uint8> op, int outLen) {
    try {
      if (outLen == 0) return '';
      try {
        return utf8.decode(op.asTypedList(outLen), allowMalformed: false);
      } catch (_) {
        return null;
      }
    } finally {
      _free(op, outLen == 0 ? 1 : outLen);
    }
  }

  /// 七猫正文解密 + 清洗，返回换行拼接后的段文本；失败返回 null。
  String? qmDecrypt(String raw, Uint8List key) {
    final rb = Uint8List.fromList(utf8.encode(raw));
    final rp = _write(rb);
    if (rp == ffi.nullptr) return null;
    final kp = _write(key);
    if (kp == ffi.nullptr) {
      _free(rp, rb.isEmpty ? 1 : rb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _qm(rp, rb.length, kp, key.length, lp);
      if (op == ffi.nullptr) return null;
      return _readString(op, lp.value);
    } finally {
      _free(rp, rb.isEmpty ? 1 : rb.length);
      _free(kp, key.isEmpty ? 1 : key.length);
      calloc.free(lp);
    }
  }

  /// 刺猬猫外层响应解密；失败返回 null。
  String? envelope(String body) {
    final b = Uint8List.fromList(utf8.encode(body));
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _cwmEnvelope(p, b.length, lp);
      if (op == ffi.nullptr) return null;
      return _readString(op, lp.value);
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      calloc.free(lp);
    }
  }

  /// 刺猬猫正文解密；失败返回 null。
  String? content(String body, String command) {
    final b = Uint8List.fromList(utf8.encode(body));
    final cmdb = Uint8List.fromList(utf8.encode(command));
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final cp = _write(cmdb);
    if (cp == ffi.nullptr) {
      _free(p, b.isEmpty ? 1 : b.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _cwmContent(p, b.length, cp, cmdb.length, lp);
      if (op == ffi.nullptr) return null;
      return _readString(op, lp.value);
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      _free(cp, cmdb.isEmpty ? 1 : cmdb.length);
      calloc.free(lp);
    }
  }

  /// 装载菠萝包单字映射；失败返回 false。
  bool setDict(Map<String, String> dict) {
    if (dict.isEmpty) return false;
    final bd = ByteData(dict.length * 8);
    var off = 0;
    for (final e in dict.entries) {
      if (e.key.isEmpty || e.value.isEmpty) return false;
      bd.setUint32(off, e.key.codeUnitAt(0), Endian.little);
      bd.setUint32(off + 4, e.value.codeUnitAt(0), Endian.little);
      off += 8;
    }
    final bytes = bd.buffer.asUint8List(0, off);
    final p = _write(bytes);
    if (p == ffi.nullptr) return false;
    try {
      return _sfSetDict(p, bytes.length) == 1;
    } finally {
      _free(p, bytes.isEmpty ? 1 : bytes.length);
    }
  }

  /// 菠萝包字典解码 + 分段；失败返回 null。
  List<String>? sfDecodeLines(String text) {
    final b = Uint8List.fromList(utf8.encode(text));
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _sfDecode(p, b.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      if (outLen == 0) {
        _free(op, 1);
        return const <String>[];
      }
      try {
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        return raw.split('\n');
      } catch (_) {
        return null;
      } finally {
        _free(op, outLen);
      }
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      calloc.free(lp);
    }
  }
}

_ApiContentNative? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ApiContentNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_QmC, _QmD>('han_qm_decrypt'),
      dylib.lookupFunction<_BodyC, _BodyD>('han_cwm_envelope'),
      dylib.lookupFunction<_ContentC, _ContentD>('han_cwm_content'),
      dylib.lookupFunction<_SetDictC, _SetDictD>('han_sf_set_dict'),
      dylib.lookupFunction<_BodyC, _BodyD>('han_sf_decode_lines'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 七猫正文解密（返回按 '\n' 拼接的分段文本）；不可用/失败返回 null。
String? nativeQmDecrypt(String raw, Uint8List key) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.qmDecrypt(raw, key);
  } catch (_) {
    return null;
  }
}

/// 刺猬猫外层响应解密；不可用/失败返回 null。
String? nativeCwmDecryptEnvelope(String body) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.envelope(body);
  } catch (_) {
    return null;
  }
}

/// 刺猬猫正文解密；不可用/失败返回 null。
String? nativeCwmDecryptContent(String body, String command) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.content(body, command);
  } catch (_) {
    return null;
  }
}

/// 装载菠萝包字典原生映射；不可用/失败返回 false。
bool nativeSfSetDict(Map<String, String> dict) {
  if (!_ensureLoaded()) return false;
  try {
    return _lib!.setDict(dict);
  } catch (_) {
    return false;
  }
}

/// 菠萝包字典解码 + 分段；不可用/失败返回 null。
List<String>? nativeSfDecodeLines(String text) {
  if (!_ensureLoaded()) return null;
  try {
    return _lib!.sfDecodeLines(text);
  } catch (_) {
    return null;
  }
}