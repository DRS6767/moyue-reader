/// arXiv Atom 检索结果解析的原生绑定（批 114）。
///
/// Rust 入口：`tool/hanmap_rs/src/arxiv.rs` 的 `han_arxiv_feed`，与
/// `ArxivSource.parseFeed` 逐字段等价。输出小端二进制：`u32 count` +
/// count × 6 个 `str`（`u32 len` + UTF-8）：id/title/author/year/summary/directUrl。
/// 非 Android、旧 so 缺符号、返回畸形或抛异常时返回 null，调用方回落 Dart。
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

typedef _FeedC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _FeedD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 原生解析的一条 arXiv 命中（字段与 `ArxivSource.parseFeed` 对应）。
class ArxivNativeItem {
  const ArxivNativeItem({
    required this.id,
    required this.title,
    required this.author,
    required this.year,
    required this.summary,
    required this.directUrl,
  });

  final String id;
  final String title;
  final String author;
  final String year;
  final String summary;
  final String directUrl;
}

class _Cur {
  _Cur(this.pos);
  int pos;
}

List<ArxivNativeItem>? _parseFeedBytes(Uint8List bytes) {
  try {
    final data = ByteData.sublistView(bytes);
    final len = bytes.length;
    if (len < 4) return null;
    final count = data.getUint32(0, Endian.little);
    if (count > len ~/ 24) return null;
    final cur = _Cur(4);
    String readStr() {
      if (cur.pos + 4 > len) throw const FormatException('arxiv: short');
      final n = data.getUint32(cur.pos, Endian.little);
      cur.pos += 4;
      if (n > len - cur.pos) throw const FormatException('arxiv: len');
      final s = utf8.decode(Uint8List.sublistView(data, cur.pos, cur.pos + n));
      cur.pos += n;
      return s;
    }

    final out = <ArxivNativeItem>[];
    for (var i = 0; i < count; i++) {
      final id = readStr();
      final title = readStr();
      final author = readStr();
      final year = readStr();
      final summary = readStr();
      final directUrl = readStr();
      out.add(
        ArxivNativeItem(
          id: id,
          title: title,
          author: author,
          year: year,
          summary: summary,
          directUrl: directUrl,
        ),
      );
    }
    if (cur.pos != len) return null;
    return out;
  } on FormatException {
    return null;
  } catch (_) {
    return null;
  }
}

class _ArxivNativeLib {
  _ArxivNativeLib(this._alloc, this._free, this._feed);

  final _AllocD _alloc;
  final _FreeD _free;
  final _FeedD _feed;

  List<ArxivNativeItem>? parse(String xml) {
    final utf = utf8.encode(xml);
    final cap = utf.isEmpty ? 1 : utf.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (utf.isNotEmpty) hp.asTypedList(utf.length).setAll(0, utf);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = _feed(hp, utf.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return null;
      final bytes = Uint8List.fromList(op.asTypedList(outLen));
      return _parseFeedBytes(bytes);
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr) _free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }
}

_ArxivNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ArxivNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_FeedC, _FeedD>('han_arxiv_feed'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugArxivOverride = List<ArxivNativeItem>? Function(String xml);

/// arXiv Atom 解析原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class ArxivNative {
  ArxivNative._();

  /// 仅测试注入：验证 `parseFeed` 的原生装配 / 回落。
  static DebugArxivOverride? debugOverride;

  static List<ArxivNativeItem>? parse(String xml) {
    final override = debugOverride;
    if (override != null) {
      try {
        return override(xml);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parse(xml);
    } catch (_) {
      return null;
    }
  }

  /// 仅测试：直接校验二进制解码的边界检查（截断/越界/非法 UTF-8/尾字节）。
  static List<ArxivNativeItem>? debugParseBytes(Uint8List bytes) =>
      _parseFeedBytes(bytes);
}