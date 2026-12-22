/// 动漫屋（dm5.com）/ 极速漫画（1kkk.com）解析的 Rust 原生绑定（批 109）。
///
/// Rust 入口：`tool/hanmap_rs/src/dm5.rs` 的
/// `han_dm5_search` / `han_kkk_search` / `han_dm5_detail` / `han_kkk_detail`。
/// 章节页取图参数（6 个小正则）实测 Rust/wasm 反而慢于 Dart 原生正则，故仍留 Dart。
/// 原生只返回原始捕获字段，`MangaSource.plain`、去重、章节名兜底等装配仍由 Dart
/// 完成；非 Android、旧 so 缺符号、返回畸形或抛异常时返回 null，调用方回落 Dart
/// 正则实现。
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

class Dm5SearchNativeEntry {
  const Dm5SearchNativeEntry({required this.path, required this.title});
  final String path;
  final String title;
}

class KkkSearchNativeEntry {
  const KkkSearchNativeEntry({required this.id, required this.title});
  final String id;
  final String title;
}

class Dm5ChapterNativeEntry {
  const Dm5ChapterNativeEntry({required this.cid, required this.raw});
  final String cid;
  final String raw;
}

class Dm5DetailNativeData {
  const Dm5DetailNativeData({required this.desc, required this.chapters});
  final String desc;
  final List<Dm5ChapterNativeEntry> chapters;
}

class KkkChapterNativeEntry {
  const KkkChapterNativeEntry({
    required this.num,
    required this.cid,
    required this.title,
  });
  final String num;
  final String cid;
  final String title;
}

class KkkDetailNativeData {
  const KkkDetailNativeData({required this.desc, required this.chapters});
  final String desc;
  final List<KkkChapterNativeEntry> chapters;
}

class _Reader {
  _Reader(this.data) : bd = ByteData.sublistView(data);
  final Uint8List data;
  final ByteData bd;
  int pos = 0;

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

class _Dm5NativeLib {
  _Dm5NativeLib(
    this._alloc,
    this._free,
    this._dm5Search,
    this._kkkSearch,
    this._dm5Detail,
    this._kkkDetail,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD? _dm5Search;
  final _ParseD? _kkkSearch;
  final _ParseD? _dm5Detail;
  final _ParseD? _kkkDetail;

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
      if (outLen < 4) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(lp);
    }
  }

  List<Dm5SearchNativeEntry>? parseDm5Search(String html) {
    final data = _call(_dm5Search, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final count = r.u32();
      if (count > data.length) return null;
      final out = <Dm5SearchNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final path = r.str();
        final title = r.str();
        out.add(Dm5SearchNativeEntry(path: path, title: title));
      }
      return r.done ? out : null;
    } catch (_) {
      return null;
    }
  }

  List<KkkSearchNativeEntry>? parseKkkSearch(String html) {
    final data = _call(_kkkSearch, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final count = r.u32();
      if (count > data.length) return null;
      final out = <KkkSearchNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final id = r.str();
        final title = r.str();
        out.add(KkkSearchNativeEntry(id: id, title: title));
      }
      return r.done ? out : null;
    } catch (_) {
      return null;
    }
  }

  Dm5DetailNativeData? parseDm5Detail(String html) {
    final data = _call(_dm5Detail, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final desc = r.str();
      final count = r.u32();
      if (count > data.length) return null;
      final chapters = <Dm5ChapterNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final cid = r.str();
        final raw = r.str();
        chapters.add(Dm5ChapterNativeEntry(cid: cid, raw: raw));
      }
      return r.done
          ? Dm5DetailNativeData(desc: desc, chapters: chapters)
          : null;
    } catch (_) {
      return null;
    }
  }

  KkkDetailNativeData? parseKkkDetail(String html) {
    final data = _call(_kkkDetail, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final desc = r.str();
      final count = r.u32();
      if (count > data.length) return null;
      final chapters = <KkkChapterNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final num = r.str();
        final cid = r.str();
        final title = r.str();
        chapters.add(
          KkkChapterNativeEntry(num: num, cid: cid, title: title),
        );
      }
      return r.done
          ? KkkDetailNativeData(desc: desc, chapters: chapters)
          : null;
    } catch (_) {
      return null;
    }
  }
}

_Dm5NativeLib? _lib;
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
    final lib = _Dm5NativeLib(
      alloc,
      free,
      optional('han_dm5_search'),
      optional('han_kkk_search'),
      optional('han_dm5_detail'),
      optional('han_kkk_detail'),
    );
    if (lib._dm5Search == null &&
        lib._kkkSearch == null &&
        lib._dm5Detail == null &&
        lib._kkkDetail == null) {
      return false;
    }
    _lib = lib;
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugDm5SearchOverride =
    List<Dm5SearchNativeEntry>? Function(String html);
typedef DebugKkkSearchOverride =
    List<KkkSearchNativeEntry>? Function(String html);
typedef DebugDm5DetailOverride = Dm5DetailNativeData? Function(String html);
typedef DebugKkkDetailOverride = KkkDetailNativeData? Function(String html);

/// 动漫屋 / 极速漫画解析原生入口；不可用或失败返回 null，调用方走 Dart 正则。
class Dm5Native {
  Dm5Native._();

  static DebugDm5SearchOverride? debugDm5SearchOverride;
  static DebugKkkSearchOverride? debugKkkSearchOverride;
  static DebugDm5DetailOverride? debugDm5DetailOverride;
  static DebugKkkDetailOverride? debugKkkDetailOverride;

  static List<Dm5SearchNativeEntry>? parseDm5Search(String html) {
    final override = debugDm5SearchOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseDm5Search(html);
    } catch (_) {
      return null;
    }
  }

  static List<KkkSearchNativeEntry>? parseKkkSearch(String html) {
    final override = debugKkkSearchOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseKkkSearch(html);
    } catch (_) {
      return null;
    }
  }

  static Dm5DetailNativeData? parseDm5Detail(String html) {
    final override = debugDm5DetailOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseDm5Detail(html);
    } catch (_) {
      return null;
    }
  }

  static KkkDetailNativeData? parseKkkDetail(String html) {
    final override = debugKkkDetailOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseKkkDetail(html);
    } catch (_) {
      return null;
    }
  }
}