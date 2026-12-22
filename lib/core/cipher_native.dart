/// AES-CBC / SM3 的 Rust 原生绑定（`dart:ffi`）+ 自动降级。
///
/// 与 `han_native.dart` 共用同一个 `libhanmap.so`（同一 crate、同一次打包），
/// 但单独开一个加载器，好处是：繁简那边的代码一行不用动，且任一模块符号
/// 缺失都只影响自己 —— 缺 `han_aes_cbc_decrypt` 不会让繁简转换跟着降级。
///
/// **为什么值得移植**：`_StdAES` 是手写纯 Dart 实现，实测 2.66ms/KB；一章
/// 正文 16KB 就是 42.5ms，全卡在主 isolate 上，用户能明显感到翻章一顿。
/// Rust 版实测 0.064ms/KB（wasm，原生 ARM64 更快）；一章 16KB 从 42.5ms
/// 降到 ~1ms。四个书源（番茄 / 七猫 / 刺猬猫 / go_site）都走这条路径。
///
/// 契约：**结果必须与 Dart 版逐字节一致**，包括 Dart 式宽松去填充（只看
/// 末字节、不校验中间填充字节）。已用 387 条 golden 向量逐字节验证。
///
/// 降级：非 Android / 加载失败 / 符号缺失 → 所有 `native*` 返回 null，
/// 调用方回落纯 Dart，行为与以前完全一样。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _AesC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // key, key_len
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // iv, iv_len
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // data, data_len
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _AesD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _Sm3C = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _Sm3D = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _CipherNative {
  _CipherNative(
    this._alloc,
    this._free,
    this._aesDec,
    this._aesDecStrict,
    this._aesEnc,
    this._sm3,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _AesD _aesDec;
  final _AesD? _aesDecStrict;
  final _AesD _aesEnc;
  final _Sm3D _sm3;

  /// 把 [data] 拷进原生堆，回调里用完由调用方释放。
  (ffi.Pointer<ffi.Uint8>, int) _put(Uint8List data) {
    final cap = data.isEmpty ? 1 : data.length;
    final p = _alloc(cap);
    if (data.isNotEmpty) p.asTypedList(data.length).setAll(0, data);
    return (p, data.length);
  }

  /// 读回结果并立刻 `han_free`。返回 null 表示 Rust 侧失败（指针为空）。
  Uint8List? _readOut(
    ffi.Pointer<ffi.Uint8> outPtr,
    ffi.Pointer<ffi.Size> outLenPtr,
  ) {
    if (outPtr == ffi.nullptr) return null;
    final len = outLenPtr.value;
    try {
      // len==0 是合法结果（空明文），按空数组返回，不能当成失败。
      return len == 0
          ? Uint8List(0)
          : Uint8List.fromList(outPtr.asTypedList(len));
    } finally {
      // 空结果时 Rust 仍分配了 1 字节，用 1 释放避免泄漏。
      _free(outPtr, len == 0 ? 1 : len);
    }
  }

  Uint8List? _aesCall(_AesD fn, Uint8List key, Uint8List iv, Uint8List ct) {
    final (kp, kl) = _put(key);
    final (vp, vl) = _put(iv);
    final (cp, cl) = _put(ct);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final outPtr = fn(kp, kl, vp, vl, cp, cl, outLenPtr);
      return _readOut(outPtr, outLenPtr);
    } finally {
      _free(kp, kl == 0 ? 1 : kl);
      _free(vp, vl == 0 ? 1 : vl);
      _free(cp, cl == 0 ? 1 : cl);
      calloc.free(outLenPtr);
    }
  }

  Uint8List? aesCbcDecrypt(Uint8List key, Uint8List iv, Uint8List ct) =>
      _aesCall(_aesDec, key, iv, ct);

  Uint8List? aesCbcDecryptStrict(Uint8List key, Uint8List iv, Uint8List ct) {
    final fn = _aesDecStrict;
    return fn == null ? null : _aesCall(fn, key, iv, ct);
  }

  Uint8List? aesCbcEncrypt(Uint8List key, Uint8List iv, Uint8List pt) {
    final (kp, kl) = _put(key);
    final (vp, vl) = _put(iv);
    final (pp, pl) = _put(pt);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final outPtr = _aesEnc(kp, kl, vp, vl, pp, pl, outLenPtr);
      return _readOut(outPtr, outLenPtr);
    } finally {
      _free(kp, kl == 0 ? 1 : kl);
      _free(vp, vl == 0 ? 1 : vl);
      _free(pp, pl == 0 ? 1 : pl);
      calloc.free(outLenPtr);
    }
  }

  Uint8List? sm3(Uint8List msg) {
    final (mp, ml) = _put(msg);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final outPtr = _sm3(mp, ml, outLenPtr);
      return _readOut(outPtr, outLenPtr);
    } finally {
      _free(mp, ml == 0 ? 1 : ml);
      calloc.free(outLenPtr);
    }
  }
}

/// 原生加密库是否可用。
bool get cipherNativeReady => _lib != null;

_CipherNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _AesD? aesDecStrict;
    try {
      aesDecStrict =
          dylib.lookupFunction<_AesC, _AesD>('han_aes_cbc_decrypt_strict');
    } catch (_) {
      aesDecStrict = null;
    }
    _lib = _CipherNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_AesC, _AesD>('han_aes_cbc_decrypt'),
      aesDecStrict,
      dylib.lookupFunction<_AesC, _AesD>('han_aes_cbc_encrypt'),
      dylib.lookupFunction<_Sm3C, _Sm3D>('han_sm3'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// AES-CBC 解密（原生）。不可用 / 长度非法时返回 null，由调用方走 Dart。
Uint8List? nativeAesCbcDecrypt(Uint8List key, Uint8List iv, Uint8List ct) {
  _ensureLoaded();
  return _lib?.aesCbcDecrypt(key, iv, ct);
}

/// 严格 PKCS#7 的 AES-128-CBC 解密（原生）。仅在完整校验通过时返回明文；
/// 不可用、参数非法、填充非法都返回 null，由调用方回落 Dart 原实现。
Uint8List? nativeAesCbcDecryptStrict(
  Uint8List key,
  Uint8List iv,
  Uint8List ct,
) {
  _ensureLoaded();
  return _lib?.aesCbcDecryptStrict(key, iv, ct);
}

/// AES-CBC 加密（原生，PKCS#7 补齐）。不可用时返回 null。
Uint8List? nativeAesCbcEncrypt(Uint8List key, Uint8List iv, Uint8List pt) {
  _ensureLoaded();
  return _lib?.aesCbcEncrypt(key, iv, pt);
}

/// SM3 摘要（原生，32 字节）。不可用时返回 null。
Uint8List? nativeSm3(Uint8List msg) {
  _ensureLoaded();
  return _lib?.sm3(msg);
}
