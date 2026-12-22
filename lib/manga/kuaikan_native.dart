/// 快看漫画 Nuxt SSR 载荷解析的原生绑定（批 110）。
///
/// Rust 入口：`tool/hanmap_rs/src/kuaikan.rs` 的 `han_kuaikan_entries` /
/// `han_kuaikan_pages`。二进制输出均为小端：`u32 count` + count ×（`u32 len` +
/// UTF-8 串）。entries 为 (id, title) 去重列表；pages 为按 pageKey 去重、
/// url1280 覆盖 url、空则兜底 `<img>` 后的最终图片地址列表。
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

typedef _HtmlC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _HtmlD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class KuaikanNativeEntry {
  const KuaikanNativeEntry({required this.id, required this.title});
  final String id;
  final String title;
}

class _Cur {
  _Cur(this.pos);
  int pos;
}

class _KuaikanNativeLib {
  _KuaikanNativeLib(this._alloc, this._free, this._entries, this._pages);

  final _AllocD _alloc;
  final _FreeD _free;
  final _HtmlD? _entries;
  final _HtmlD? _pages;

  Uint8List? _invoke(_HtmlD fn, String html) {
    final hb = utf8.encode(html);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = fn(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      if (op != ffi.nullptr) _free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }

  static String _readStr(ByteData data, _Cur c, int len) {
    if (c.pos + 4 > len) throw const FormatException('truncated');
    final n = data.getUint32(c.pos, Endian.little);
    c.pos += 4;
    if (n > len - c.pos) throw const FormatException('truncated');
    final s = utf8.decode(Uint8List.sublistView(data, c.pos, c.pos + n));
    c.pos += n;
    return s;
  }

  List<KuaikanNativeEntry>? parseEntries(String html) {
    final fn = _entries;
    if (fn == null) return null;
    final bytes = _invoke(fn, html);
    if (bytes == null) return null;
    try {
      final data = ByteData.sublistView(bytes);
      final len = bytes.length;
      if (len < 4) return null;
      final count = data.getUint32(0, Endian.little);
      if (count > len ~/ 8) return null;
      final cur = _Cur(4);
      final out = <KuaikanNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final id = _readStr(data, cur, len);
        final title = _readStr(data, cur, len);
        out.add(KuaikanNativeEntry(id: id, title: title));
      }
      if (cur.pos != len) return null;
      return out;
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
  }

  List<String>? parsePages(String html) {
    final fn = _pages;
    if (fn == null) return null;
    final bytes = _invoke(fn, html);
    if (bytes == null) return null;
    try {
      final data = ByteData.sublistView(bytes);
      final len = bytes.length;
      if (len < 4) return null;
      final count = data.getUint32(0, Endian.little);
      if (count > len ~/ 4) return null;
      final cur = _Cur(4);
      final out = <String>[];
      for (var i = 0; i < count; i++) {
        out.add(_readStr(data, cur, len));
      }
      if (cur.pos != len) return null;
      return out;
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
  }
}

_KuaikanNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _HtmlD? entries;
    _HtmlD? pages;
    try {
      entries = dylib.lookupFunction<_HtmlC, _HtmlD>('han_kuaikan_entries');
    } catch (_) {
      entries = null;
    }
    try {
      pages = dylib.lookupFunction<_HtmlC, _HtmlD>('han_kuaikan_pages');
    } catch (_) {
      pages = null;
    }
    _lib = _KuaikanNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      entries,
      pages,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugKuaikanEntriesOverride =
    List<KuaikanNativeEntry>? Function(String html);
typedef DebugKuaikanPagesOverride = List<String>? Function(String html);

/// 快看 Nuxt 解析原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class KuaikanNative {
  KuaikanNative._();

  /// 仅测试注入：验证 `detail()` 的原生装配 / 回落。
  static DebugKuaikanEntriesOverride? debugEntriesOverride;

  /// 仅测试注入：验证 `pages()` 的原生装配 / 回落。
  static DebugKuaikanPagesOverride? debugPagesOverride;

  static List<KuaikanNativeEntry>? entries(String html) {
    final override = debugEntriesOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseEntries(html);
    } catch (_) {
      return null;
    }
  }

  static List<String>? pages(String html) {
    final override = debugPagesOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parsePages(html);
    } catch (_) {
      return null;
    }
  }
}