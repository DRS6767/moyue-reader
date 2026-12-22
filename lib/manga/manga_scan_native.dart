/// 漫画章节页整页扫描的 Rust 原生绑定（批 120）。
///
/// Rust 入口（`tool/hanmap_rs/src/manga_scan.rs`）：
///   * `han_comicabc_big`：ComicABC `findBigString`；
///   * `han_mangakatana_pages`：MangaKatana 单引号字面量提取 + JS 反转义；
///   * `han_manhuaren_images`：漫画人 `unpackImages`（packer 展开 + newImgs 取图）。
///
/// 非 Android、旧 so 缺符号、返回畸形或异常时一律返回 null，调用方回落 Dart。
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

class ComicabcBigNativeResult {
  const ComicabcBigNativeResult({required this.found, required this.value});
  final bool found;
  final String value;
}

class _Reader {
  _Reader(this.data) : bd = ByteData.sublistView(data);
  final Uint8List data;
  final ByteData bd;
  int pos = 0;

  int u8() {
    if (pos + 1 > data.length) throw const FormatException('truncated');
    final v = data[pos];
    pos += 1;
    return v;
  }

  int u32() {
    if (pos + 4 > data.length) throw const FormatException('truncated');
    final v = bd.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  String str() {
    final n = u32();
    if (n > data.length - pos) throw const FormatException('truncated');
    final v = utf8.decode(Uint8List.sublistView(data, pos, pos + n));
    pos += n;
    return v;
  }

  bool get done => pos == data.length;
}

ComicabcBigNativeResult? _decodeComicabcBig(Uint8List data) {
  try {
    final r = _Reader(data);
    final flag = r.u8();
    if (flag > 1) return null;
    if (flag == 0) {
      if (!r.done) return null;
      return const ComicabcBigNativeResult(found: false, value: '');
    }
    final s = r.str();
    if (!r.done) return null;
    return ComicabcBigNativeResult(found: true, value: s);
  } catch (_) {
    return null;
  }
}

List<String>? _decodeStrList(Uint8List data) {
  try {
    final r = _Reader(data);
    final count = r.u32();
    if (count > (data.length - r.pos) ~/ 4) return null;
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      out.add(r.str());
    }
    if (!r.done) return null;
    return out;
  } catch (_) {
    return null;
  }
}

class _MangaScanNativeLib {
  _MangaScanNativeLib(
    this._alloc,
    this._free,
    this._comicabc,
    this._mangakatana,
    this._manhuaren,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD? _comicabc;
  final _ParseD? _mangakatana;
  final _ParseD? _manhuaren;

  Uint8List? _call(_ParseD? fn, String html) {
    if (fn == null) return null;
    final bytes = utf8.encode(html);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
      op = fn(hp, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen < 1) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(lp);
    }
  }

  ComicabcBigNativeResult? comicabcFindBig(String html) {
    final data = _call(_comicabc, html);
    if (data == null) return null;
    return _decodeComicabcBig(data);
  }

  List<String>? mangakatanaPages(String html) {
    final data = _call(_mangakatana, html);
    if (data == null) return null;
    return _decodeStrList(data);
  }

  List<String>? manhuarenImages(String html) {
    final data = _call(_manhuaren, html);
    if (data == null) return null;
    return _decodeStrList(data);
  }
}

_MangaScanNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _ParseD? optional(String name) {
      try {
        return dylib.lookupFunction<_ParseC, _ParseD>(name);
      } catch (_) {
        return null;
      }
    }

    final alloc = dylib.lookupFunction<_AllocC, _AllocD>('han_alloc');
    final free = dylib.lookupFunction<_FreeC, _FreeD>('han_free');
    final lib = _MangaScanNativeLib(
      alloc,
      free,
      optional('han_comicabc_big'),
      optional('han_mangakatana_pages'),
      optional('han_manhuaren_images'),
    );
    if (lib._comicabc == null &&
        lib._mangakatana == null &&
        lib._manhuaren == null) {
      return false;
    }
    _lib = lib;
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugComicabcBigOverride =
    ComicabcBigNativeResult? Function(String html);
typedef DebugMangakatanaPagesOverride = List<String>? Function(String html);
typedef DebugManhuarenImagesOverride = List<String>? Function(String html);

/// 漫画章节页扫描原生入口；不可用 / 失败返回 null，调用方回落 Dart。
class MangaScanNative {
  MangaScanNative._();

  static DebugComicabcBigOverride? debugComicabcBigOverride;
  static DebugMangakatanaPagesOverride? debugMangakatanaPagesOverride;
  static DebugManhuarenImagesOverride? debugManhuarenImagesOverride;

  static ComicabcBigNativeResult? comicabcFindBig(String html) {
    final override = debugComicabcBigOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.comicabcFindBig(html);
    } catch (_) {
      return null;
    }
  }

  static List<String>? mangakatanaPages(String html) {
    final override = debugMangakatanaPagesOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.mangakatanaPages(html);
    } catch (_) {
      return null;
    }
  }

  static List<String>? manhuarenImages(String html) {
    final override = debugManhuarenImagesOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.manhuarenImages(html);
    } catch (_) {
      return null;
    }
  }

  static ComicabcBigNativeResult? debugParseComicabcBig(Uint8List data) =>
      _decodeComicabcBig(data);

  static List<String>? debugParseStrList(Uint8List data) => _decodeStrList(data);
}