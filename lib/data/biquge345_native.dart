/// 笔趣阁 345 搜索结果解析原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/biquge.rs` 的 `han_biquge345_search`，输出二进制：
/// `u32 count` + count×(`str id` + `str name` + `str author` + `str latest`)，`str` 为
/// `u32 字节长度 + UTF-8`。仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so
/// 缺符号、输入非法、返回数据不合预期时返回 null，由 Dart DOM 实现回落。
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

typedef _SearchC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _SearchD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef Biquge345NativeHit = ({
  String id,
  String name,
  String author,
  String latest,
});

class _BinReader {
  _BinReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int pos = 0;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw const FormatException('biquge345 bin: short');
    }
  }

  int u32() {
    _need(4);
    final v = data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  String str() {
    final n = u32();
    _need(n);
    final s = utf8.decode(Uint8List.sublistView(bytes, pos, pos + n));
    pos += n;
    return s;
  }
}

List<Biquge345NativeHit>? _parseSearchBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    // 每条最小 4 个空字符串长度字段 = 16B。
    if (count > (bytes.length - r.pos) ~/ 16) return null;
    final out = <Biquge345NativeHit>[];
    for (var i = 0; i < count; i++) {
      final id = r.str();
      final name = r.str();
      final author = r.str();
      final latest = r.str();
      out.add((id: id, name: name, author: author, latest: latest));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

class _Biquge345NativeLib {
  _Biquge345NativeLib(this.alloc, this.free, this.search);

  final _AllocD alloc;
  final _FreeD free;
  final _SearchD search;

  Uint8List? invoke(String input) {
    final hb = utf8.encode(input);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = search(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      free(hp, cap);
      if (op != ffi.nullptr) free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }
}

_Biquge345NativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _Biquge345NativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_SearchC, _SearchD>('han_biquge345_search'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 笔趣阁 345 搜索解析原生入口；不可用或失败返回 null，调用方走 Dart DOM 实现。
class Biquge345Native {
  Biquge345Native._();

  /// 仅测试注入：绕过 Android 动态库，验证 `_biquge345Search` 的原生装配。
  static List<Biquge345NativeHit>? Function(String html)? debugSearchOverride;

  /// 仅测试/对拍入口：直接校验二进制载荷。
  static List<Biquge345NativeHit>? debugParseBytes(Uint8List bytes) =>
      _parseSearchBytes(bytes);

  static List<Biquge345NativeHit>? search(String html) {
    final ov = debugSearchOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final bytes = _lib!.invoke(html);
    if (bytes == null) return null;
    return _parseSearchBytes(bytes);
  }
}