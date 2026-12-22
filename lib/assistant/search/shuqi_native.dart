/// 书旗小说搜索 / 详情 / 目录解析的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/shuqi.rs` 的 `han_shuqi_search` /
/// `han_shuqi_detail` / `han_shuqi_toc`（批 107 目录 + 批 110 搜索/详情）。
/// 搜索输出二进制（小端）：`u32 count` + count × 6 串
/// (id, cover, name, author, kind, intro)；
/// 详情输出：`u32 status`（0=页面无书名，1=有结果）+ status=1 时 10 串
/// (name, cover, author, intro, kind, status, wordCount, heat, tags, updateTime)；
/// 目录输出：`u32 count` + count × (cid, name)。
/// 非 Android、旧 so 缺符号、返回畸形或抛异常时返回 null，调用方回落 Dart 实现。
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

typedef _TocC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _TocD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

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

/// 一条目录条目：站内 cid + 清洗后的章节名。
class ShuqiTocEntry {
  const ShuqiTocEntry({required this.cid, required this.name});
  final String cid;
  final String name;
}

/// 一条搜索结果（字段已清洗 / 封面已补全为绝对地址）。
class ShuqiSearchEntry {
  const ShuqiSearchEntry({
    required this.id,
    required this.cover,
    required this.name,
    required this.author,
    required this.kind,
    required this.intro,
  });
  final String id;
  final String cover;
  final String name;
  final String author;
  final String kind;
  final String intro;
}

/// 详情页解析结果（字段已清洗 / 封面已补全）。
class ShuqiDetailData {
  const ShuqiDetailData({
    required this.found,
    this.name = '',
    this.cover = '',
    this.author = '',
    this.intro = '',
    this.kind = '',
    this.status = '',
    this.wordCount = '',
    this.heat = '',
    this.tags = '',
    this.updateTime = '',
  });

  /// false 表示页面没有 `span.bname`，`_parseDetail` 应返回 null。
  final bool found;
  final String name;
  final String cover;
  final String author;
  final String intro;
  final String kind;
  final String status;
  final String wordCount;
  final String heat;
  final String tags;
  final String updateTime;

  static const notFound = ShuqiDetailData(found: false);
}

class _Cur {
  _Cur(this.pos);
  int pos;
}

class _ShuqiNativeLib {
  _ShuqiNativeLib(
    this._alloc,
    this._free,
    this._toc,
    this._search,
    this._detail,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _TocD _toc;
  final _HtmlD? _search;
  final _HtmlD? _detail;

  Uint8List? _invokeHtml(_HtmlD fn, String html) {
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

  List<ShuqiSearchEntry>? parseSearch(String html) {
    final fn = _search;
    if (fn == null) return null;
    final bytes = _invokeHtml(fn, html);
    if (bytes == null) return null;
    try {
      final data = ByteData.sublistView(bytes);
      final len = bytes.length;
      if (len < 4) return null;
      final count = data.getUint32(0, Endian.little);
      if (count > len ~/ 8) return null;
      final cur = _Cur(4);
      final out = <ShuqiSearchEntry>[];
      for (var i = 0; i < count; i++) {
        final id = _readStr(data, cur, len);
        final cover = _readStr(data, cur, len);
        final name = _readStr(data, cur, len);
        final author = _readStr(data, cur, len);
        final kind = _readStr(data, cur, len);
        final intro = _readStr(data, cur, len);
        out.add(
          ShuqiSearchEntry(
            id: id,
            cover: cover,
            name: name,
            author: author,
            kind: kind,
            intro: intro,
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

  ShuqiDetailData? parseDetail(String html) {
    final fn = _detail;
    if (fn == null) return null;
    final bytes = _invokeHtml(fn, html);
    if (bytes == null) return null;
    try {
      final data = ByteData.sublistView(bytes);
      final len = bytes.length;
      if (len < 4) return null;
      final status = data.getUint32(0, Endian.little);
      if (status == 0) {
        if (len != 4) return null;
        return ShuqiDetailData.notFound;
      }
      if (status != 1) return null;
      final cur = _Cur(4);
      final name = _readStr(data, cur, len);
      final cover = _readStr(data, cur, len);
      final author = _readStr(data, cur, len);
      final intro = _readStr(data, cur, len);
      final kind = _readStr(data, cur, len);
      final state = _readStr(data, cur, len);
      final wordCount = _readStr(data, cur, len);
      final heat = _readStr(data, cur, len);
      final tags = _readStr(data, cur, len);
      final updateTime = _readStr(data, cur, len);
      if (cur.pos != len) return null;
      return ShuqiDetailData(
        found: true,
        name: name,
        cover: cover,
        author: author,
        intro: intro,
        kind: kind,
        status: state,
        wordCount: wordCount,
        heat: heat,
        tags: tags,
        updateTime: updateTime,
      );
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
  }

  List<ShuqiTocEntry>? parseToc(String html, String id) {
    if (id.isEmpty) return null;
    final htmlBytes = utf8.encode(html);
    final idBytes = utf8.encode(id);
    final hpCap = htmlBytes.isEmpty ? 1 : htmlBytes.length;
    final hp = _alloc(hpCap);
    if (hp == ffi.nullptr) return null;
    final ip = _alloc(idBytes.length);
    if (ip == ffi.nullptr) {
      _free(hp, hpCap);
      return null;
    }
    if (htmlBytes.isNotEmpty) {
      hp.asTypedList(htmlBytes.length).setAll(0, htmlBytes);
    }
    ip.asTypedList(idBytes.length).setAll(0, idBytes);
    final outLenPtr = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = _toc(hp, htmlBytes.length, ip, idBytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      outLen = outLenPtr.value;
      if (outLen < 4) return null;
      final data = ByteData.sublistView(op.asTypedList(outLen));
      final count = data.getUint32(0, Endian.little);
      if (count > outLen ~/ 8) return null;
      final cur = _Cur(4);
      final out = <ShuqiTocEntry>[];
      for (var i = 0; i < count; i++) {
        final cid = _readStr(data, cur, outLen);
        final name = _readStr(data, cur, outLen);
        out.add(ShuqiTocEntry(cid: cid, name: name));
      }
      if (cur.pos != outLen) return null;
      return out;
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    } finally {
      _free(hp, hpCap);
      _free(ip, idBytes.length);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(outLenPtr);
    }
  }
}

_ShuqiNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _HtmlD? search;
    _HtmlD? detail;
    try {
      search = dylib.lookupFunction<_HtmlC, _HtmlD>('han_shuqi_search');
    } catch (_) {
      search = null;
    }
    try {
      detail = dylib.lookupFunction<_HtmlC, _HtmlD>('han_shuqi_detail');
    } catch (_) {
      detail = null;
    }
    _lib = _ShuqiNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_TocC, _TocD>('han_shuqi_toc'),
      search,
      detail,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugShuqiTocOverride =
    List<ShuqiTocEntry>? Function({required String html, required String id});
typedef DebugShuqiSearchOverride =
    List<ShuqiSearchEntry>? Function({required String html});
typedef DebugShuqiDetailOverride =
    ShuqiDetailData? Function({required String html});

/// 书旗解析原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class ShuqiNative {
  ShuqiNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `_parseToc` 的装配 / 回落路径。
  static DebugShuqiTocOverride? debugTocOverride;

  /// 仅测试注入：验证 `_parseSearch` 的装配 / 回落路径。
  static DebugShuqiSearchOverride? debugSearchOverride;

  /// 仅测试注入：验证 `_parseDetail` 的装配 / 回落路径。
  static DebugShuqiDetailOverride? debugDetailOverride;

  static List<ShuqiTocEntry>? parseToc({
    required String html,
    required String id,
  }) {
    final override = debugTocOverride;
    if (override != null) {
      try {
        return override(html: html, id: id);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseToc(html, id);
    } catch (_) {
      return null;
    }
  }

  static List<ShuqiSearchEntry>? parseSearch({required String html}) {
    final override = debugSearchOverride;
    if (override != null) {
      try {
        return override(html: html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseSearch(html);
    } catch (_) {
      return null;
    }
  }

  static ShuqiDetailData? parseDetail({required String html}) {
    final override = debugDetailOverride;
    if (override != null) {
      try {
        return override(html: html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseDetail(html);
    } catch (_) {
      return null;
    }
  }
}
