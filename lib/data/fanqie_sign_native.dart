/// 番茄请求签名的 Rust 原生绑定（`tool/hanmap_rs/src/fanqie.rs` 的
/// `han_fq_sign`）。
///
/// **为什么值得**：`FqSign.signRequest` 每发一次番茄接口请求都要跑一遍
/// 查询编码 + SM3 分支 + gorgon/helios/medusa，纯 Dart 版实测 POST 平均
/// 6.4ms、GET 2.3ms（桌面 VM；手机 ARM64 更慢）。Rust 版把整套流程一次
/// FFI 算完，逐字节结果已对拍 39 组固定/随机向量（wasm）。
///
/// 降级契约：仅 Android 且 so 加载成功才返回结果；非 Android / 符号缺失 /
/// 输入非法 / 解析失败一律返回 null，由 [FqSign] 回落原 Dart 实现，行为不变。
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
typedef _SignC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _SignD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 原生签名返回的原始字段（headers 由 [FqSign] 按原顺序拼装）。
class FqNativeSignData {
  const FqNativeSignData({
    required this.query,
    required this.ticket,
    required this.khronos,
    required this.ladon,
    required this.argus,
    required this.gorgon,
    required this.helios,
    required this.medusa,
    required this.stub,
  });

  final String query;
  final String ticket;
  final String khronos;
  final String ladon;
  final String argus;
  final String gorgon;
  final String helios;
  final String medusa;
  final String stub;
}

class _FqSignLib {
  _FqSignLib(this._alloc, this._free, this._sign);

  final _AllocD _alloc;
  final _FreeD _free;
  final _SignD _sign;

  static void _addU32(BytesBuilder b, int v) {
    final bd = ByteData(4)..setUint32(0, v & 0xffffffff, Endian.little);
    b.add(bd.buffer.asUint8List(0, 4));
  }

  static void _addI64(BytesBuilder b, int v) {
    final bd = ByteData(8)..setInt64(0, v, Endian.little);
    b.add(bd.buffer.asUint8List(0, 8));
  }

  static void _addRaw(BytesBuilder b, List<int> raw) {
    _addU32(b, raw.length);
    b.add(raw);
  }

  static void _addStr(BytesBuilder b, String s) {
    _addRaw(b, utf8.encode(s));
  }

  static Uint8List _packInput({
    required String path,
    required List<List<String>> pairs,
    required int nowMillis,
    required String deviceId,
    required String versionName,
    required List<int>? body,
    required Map<String, int> entropy,
  }) {
    final b = BytesBuilder(copy: false);
    _addI64(b, nowMillis);
    for (final k in const <String>[
      'EnvLaunch',
      'EnvPID',
      'NowSecs',
      'MessageRandom',
      'Random',
      'PackedRandom',
      'GorgonRandom',
      'HeliosRandom',
    ]) {
      _addI64(b, entropy[k] ?? 0);
    }
    _addStr(b, path);
    _addStr(b, deviceId);
    _addStr(b, versionName);
    _addU32(b, pairs.length);
    for (final p in pairs) {
      _addStr(b, p[0]);
      _addStr(b, p[1]);
    }
    final hasBody = body != null;
    b.addByte(hasBody ? 1 : 0);
    _addRaw(b, body ?? const <int>[]);
    return b.toBytes();
  }

  static FqNativeSignData? _parseOutput(Uint8List bytes) {
    if (bytes.length < 4) return null;
    final bd = ByteData.sublistView(bytes);
    var off = 0;
    int u32() {
      if (off + 4 > bytes.length) throw const FormatException();
      final v = bd.getUint32(off, Endian.little);
      off += 4;
      return v;
    }

    final count = u32();
    if (count != 9) return null;
    final fields = <String>[];
    for (var i = 0; i < count; i++) {
      final n = u32();
      if (off + n > bytes.length) return null;
      fields.add(utf8.decode(Uint8List.sublistView(bytes, off, off + n)));
      off += n;
    }
    if (off != bytes.length) return null;
    return FqNativeSignData(
      query: fields[0],
      ticket: fields[1],
      khronos: fields[2],
      ladon: fields[3],
      argus: fields[4],
      gorgon: fields[5],
      helios: fields[6],
      medusa: fields[7],
      stub: fields[8],
    );
  }

  FqNativeSignData? sign({
    required String path,
    required List<List<String>> pairs,
    required int nowMillis,
    required String deviceId,
    required String versionName,
    required List<int>? body,
    required Map<String, int> entropy,
  }) {
    try {
      final bytes = _packInput(
        path: path,
        pairs: pairs,
        nowMillis: nowMillis,
        deviceId: deviceId,
        versionName: versionName,
        body: body,
        entropy: entropy,
      );
      final cap = bytes.isEmpty ? 1 : bytes.length;
      final inp = _alloc(cap);
      if (inp == ffi.nullptr) return null;
      final outLenPtr = calloc<ffi.Size>(1);
      try {
        if (bytes.isNotEmpty) inp.asTypedList(bytes.length).setAll(0, bytes);
        final outPtr = _sign(inp, bytes.length, outLenPtr);
        if (outPtr == ffi.nullptr) return null;
        final outLen = outLenPtr.value;
        try {
          if (outLen == 0) return null;
          final out = Uint8List.fromList(outPtr.asTypedList(outLen));
          return _parseOutput(out);
        } finally {
          _free(outPtr, outLen == 0 ? 1 : outLen);
        }
      } finally {
        _free(inp, cap);
        calloc.free(outLenPtr);
      }
    } catch (_) {
      return null;
    }
  }
}

_FqSignLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _FqSignLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_SignC, _SignD>('han_fq_sign'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 番茄请求签名原生入口；不可用/失败返回 null（调用方回落 Dart）。
class FqSignNative {
  FqSignNative._();

  /// 原生 so 是否已成功加载（诊断/测试探针用）。
  static bool get ready {
    _ensureLoaded();
    return _lib != null;
  }

  static FqNativeSignData? signRequest({
    required String path,
    required List<List<String>> pairs,
    required int nowMillis,
    required String deviceId,
    required String versionName,
    List<int>? body,
    required Map<String, int> entropy,
  }) {
    _ensureLoaded();
    final lib = _lib;
    if (lib == null) return null;
    return lib.sign(
      path: path,
      pairs: pairs,
      nowMillis: nowMillis,
      deviceId: deviceId,
      versionName: versionName,
      body: body,
      entropy: entropy,
    );
  }
}