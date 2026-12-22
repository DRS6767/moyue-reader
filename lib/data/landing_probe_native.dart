/// 搜索落地页书页判定探针的 Rust 原生绑定（批 121）。
///
/// Rust 入口 `tool/hanmap_rs/src/landing.rs::han_landing_probe`：一次原生 DOM
/// 解析拿到 h1/title/目录链接计数/目录容器/作者/封面原始值，替掉
/// `SourceRepo.landingBook` 里的整页 `html_parser.parse`。
///
/// 仅 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺符号、返回畸形或
/// 建树闸门拒绝时返回 null，调用方回落原 DOM 实现。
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

class LandingProbeResult {
  const LandingProbeResult({
    required this.h1,
    required this.title,
    required this.tocLike,
    required this.hasTocContainer,
    required this.author,
    required this.cover,
  });

  final String h1;
  final String title;
  final int tocLike;
  final bool hasTocContainer;
  final String author;
  final String cover;
}

LandingProbeResult? _decodeProbe(Uint8List data) {
  try {
    final bd = ByteData.sublistView(data);
    var pos = 0;
    int u32() {
      if (pos + 4 > data.length) throw const FormatException('truncated');
      final v = bd.getUint32(pos, Endian.little);
      pos += 4;
      return v;
    }

    String str() {
      final n = u32();
      if (n > data.length - pos) throw const FormatException('truncated');
      final s = utf8.decode(Uint8List.sublistView(data, pos, pos + n));
      pos += n;
      return s;
    }

    final h1 = str();
    final title = str();
    final tocLike = u32();
    if (pos + 1 > data.length) return null;
    final flag = data[pos++];
    if (flag > 1) return null;
    final author = str();
    final cover = str();
    if (pos != data.length) return null;
    return LandingProbeResult(
      h1: h1,
      title: title,
      tocLike: tocLike,
      hasTocContainer: flag == 1,
      author: author,
      cover: cover,
    );
  } catch (_) {
    return null;
  }
}

class _LandingProbeNativeLib {
  _LandingProbeNativeLib(this._alloc, this._free, this._probe);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD _probe;

  LandingProbeResult? probe(String html) {
    final bytes = utf8.encode(html);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
      op = _probe(hp, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen < 4) return null;
      return _decodeProbe(Uint8List.fromList(op.asTypedList(outLen)));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(lp);
    }
  }
}

_LandingProbeNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final fn = dylib.lookupFunction<_ParseC, _ParseD>('han_landing_probe');
    _lib = _LandingProbeNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      fn,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugLandingProbeOverride = LandingProbeResult? Function(String html);

/// 落地页原生探针入口；不可用 / 失败返回 null，调用方回落 DOM 实现。
class LandingProbeNative {
  LandingProbeNative._();

  static DebugLandingProbeOverride? debugProbeOverride;

  static LandingProbeResult? probe(String html) {
    final override = debugProbeOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.probe(html);
    } catch (_) {
      return null;
    }
  }

  static LandingProbeResult? debugParse(Uint8List data) => _decodeProbe(data);
}
