/// 轻小说文库章节正文解析（`WenkuParser.parseChapter`）原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/wenku.rs` 的 `han_wenku_chapter`，与 Dart
/// `_parseChapterDart` 逐行等价（标题/正文/插图地址，UTF-8 NUL 分隔协议）。
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺符号、输入非法、
/// 返回数据不合预期时返回 null，由 Dart 实现回落。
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
typedef _BookInfoC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Int64,
  ffi.Pointer<ffi.Size>,
);
typedef _BookInfoD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 原生解析结果（字段与 `WenkuParser.parseChapter` 一一对应）。
typedef WenkuNativeChapter = ({String title, String text, List<String> images});

/// 原生书籍简报（字段与 `WenkuBookBrief` 对应；cover 可为 null）。
typedef WenkuNativeBrief = ({int id, String name, String? cover});

/// 原生目录解析结果（字段与 `WenkuParser.parseToc` 一一对应）。
typedef WenkuNativeTocChapter = ({int id, String name});
typedef WenkuNativeTocVolume = ({
  String name,
  List<WenkuNativeTocChapter> chapters,
});

/// 原生在线书架条目（字段与 `WenkuShelfItem` 对应）。
typedef WenkuNativeShelfItem = ({
  int aid,
  int bid,
  String name,
  String? latestChapter,
  String? latestChapterId,
});

/// 原生的详情页解析结果（字段与 `WenkuBook` 对应，id 由调用方持有）。
typedef WenkuNativeBookInfo = ({
  String name,
  String author,
  String category,
  String status,
  String lastUpdate,
  String wordCount,
  String intro,
  String? cover,
  int? groupId,
  List<String> tags,
});

class _WenkuBinReader {
  _WenkuBinReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int pos = 0;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw const FormatException('wenku bin: short');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u32() {
    _need(4);
    final v = data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i64() {
    _need(8);
    final v = data.getInt64(pos, Endian.little);
    pos += 8;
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

List<WenkuNativeShelfItem>? _parseWenkuShelfBytes(Uint8List bytes) {
  try {
    final r = _WenkuBinReader(bytes);
    final count = r.u32();
    // 每条至少 i64 aid + i64 bid + u32 name_len + 2 个 flag = 22B。
    if (count > (bytes.length - r.pos) ~/ 22) return null;
    final out = <WenkuNativeShelfItem>[];
    for (var i = 0; i < count; i++) {
      final aid = r.i64();
      final bid = r.i64();
      final name = r.str();
      final hasLatest = r.u8();
      if (hasLatest > 1) return null;
      final latest = hasLatest == 1 ? r.str() : null;
      final hasCid = r.u8();
      if (hasCid > 1) return null;
      final cid = hasCid == 1 ? r.str() : null;
      out.add((
        aid: aid,
        bid: bid,
        name: name,
        latestChapter: latest,
        latestChapterId: cid,
      ));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } on FormatException {
    return null;
  } catch (_) {
    return null;
  }
}

WenkuNativeBookInfo? _parseWenkuBookInfoBytes(Uint8List bytes) {
  try {
    final r = _WenkuBinReader(bytes);
    final name = r.str();
    final author = r.str();
    final category = r.str();
    final status = r.str();
    final lastUpdate = r.str();
    final wordCount = r.str();
    final intro = r.str();
    final hasCover = r.u8();
    if (hasCover > 1) return null;
    final cover = hasCover == 1 ? r.str() : null;
    final hasGroup = r.u8();
    if (hasGroup > 1) return null;
    final groupId = hasGroup == 1 ? r.i64() : null;
    final tagCount = r.u32();
    if (tagCount > (bytes.length - r.pos) ~/ 4) return null;
    final tags = <String>[];
    for (var i = 0; i < tagCount; i++) {
      tags.add(r.str());
    }
    if (r.pos != bytes.length) return null;
    return (
      name: name,
      author: author,
      category: category,
      status: status,
      lastUpdate: lastUpdate,
      wordCount: wordCount,
      intro: intro,
      cover: cover,
      groupId: groupId,
      tags: tags,
    );
  } on FormatException {
    return null;
  } catch (_) {
    return null;
  }
}

WenkuNativeChapter? _parseWenkuChapter(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 4 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() {
    if (i >= f.length - 1) throw const FormatException('wenku: short');
    return f[i++];
  }

  try {
    final title = take();
    final text = take();
    final countRaw = take();
    final count = int.tryParse(countRaw);
    if (count == null || count < 0 || count > 10000) return null;
    if (count > f.length - 1 - i) return null;
    final images = <String>[];
    for (var k = 0; k < count; k++) {
      images.add(take());
    }
    if (i != f.length - 1) return null;
    return (title: title, text: text, images: images);
  } on FormatException {
    return null;
  }
}

List<WenkuNativeTocVolume>? _parseWenkuToc(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 2 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() {
    if (i >= f.length - 1) throw const FormatException('wenku toc: short');
    return f[i++];
  }

  try {
    final volCount = int.tryParse(take());
    if (volCount == null || volCount < 0 || volCount > 100000) return null;
    final volumes = <WenkuNativeTocVolume>[];
    var totalChapters = 0;
    for (var v = 0; v < volCount; v++) {
      final name = take();
      final chapterCount = int.tryParse(take());
      if (chapterCount == null || chapterCount < 0) return null;
      totalChapters += chapterCount;
      if (totalChapters > 500000) return null;
      if (chapterCount > f.length - 1 - i) return null;
      final chapters = <WenkuNativeTocChapter>[];
      for (var k = 0; k < chapterCount; k++) {
        final idRaw = take();
        final id = int.tryParse(idRaw);
        if (id == null) return null;
        final chapterName = take();
        chapters.add((id: id, name: chapterName));
      }
      volumes.add((name: name, chapters: chapters));
    }
    if (i != f.length - 1) return null;
    return volumes;
  } on FormatException {
    return null;
  }
}

List<int>? _parseWenkuBookIds(String raw) {
  if (raw.isEmpty) return const <int>[];
  final f = raw.split('\u0000');
  if (f.length < 2 || f.last.isNotEmpty) return null;
  final out = <int>[];
  for (var i = 0; i < f.length - 1; i++) {
    final id = int.tryParse(f[i]);
    if (id == null) return null;
    out.add(id);
  }
  return out;
}

List<WenkuNativeBrief>? _parseWenkuBriefs(Uint8List bytes) {
  try {
    final data = ByteData.sublistView(bytes);
    final len = bytes.length;
    if (len < 4) return null;
    final count = data.getUint32(0, Endian.little);
    if (count > len ~/ 8) return null;
    var pos = 4;
    String readStr() {
      if (pos + 4 > len) throw const FormatException('wenku brief: short');
      final n = data.getUint32(pos, Endian.little);
      pos += 4;
      if (n > len - pos) throw const FormatException('wenku brief: len');
      final s = utf8.decode(Uint8List.sublistView(data, pos, pos + n));
      pos += n;
      return s;
    }

    final out = <WenkuNativeBrief>[];
    for (var i = 0; i < count; i++) {
      final id = int.tryParse(readStr());
      if (id == null) return null;
      final name = readStr();
      if (pos >= len) return null;
      final flag = data.getUint8(pos);
      pos++;
      String? cover;
      if (flag == 1) {
        cover = readStr();
      } else if (flag != 0) {
        return null;
      }
      out.add((id: id, name: name, cover: cover));
    }
    if (pos != len) return null;
    return out;
  } on FormatException {
    return null;
  } catch (_) {
    return null;
  }
}

class _WenkuNativeLib {
  _WenkuNativeLib(
    this._alloc,
    this._free,
    this._parseChapter,
    this._parseToc,
    this._bookIds,
    this._searchBooks,
    this._bookList,
    this._shelf,
    this._bookInfo,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD _parseChapter;
  final _ParseD _parseToc;
  final _ParseD _bookIds;
  final _ParseD? _searchBooks;
  final _ParseD? _bookList;
  final _ParseD? _shelf;
  final _BookInfoD? _bookInfo;

  Uint8List? _invokeBytes(_ParseD fn, String input) {
    final hb = utf8.encode(input);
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

  Uint8List? _invokeBookInfo(_BookInfoD fn, String input, int bookId) {
    final hb = utf8.encode(input);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = fn(hp, hb.length, bookId, lp);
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

  List<WenkuNativeBrief>? searchBooks(String html) {
    final fn = _searchBooks;
    if (fn == null) return null;
    final bytes = _invokeBytes(fn, html);
    if (bytes == null) return null;
    return _parseWenkuBriefs(bytes);
  }

  List<WenkuNativeBrief>? bookList(String html) {
    final fn = _bookList;
    if (fn == null) return null;
    final bytes = _invokeBytes(fn, html);
    if (bytes == null) return null;
    return _parseWenkuBriefs(bytes);
  }

  List<WenkuNativeShelfItem>? shelf(String html) {
    final fn = _shelf;
    if (fn == null) return null;
    final bytes = _invokeBytes(fn, html);
    if (bytes == null) return null;
    return _parseWenkuShelfBytes(bytes);
  }

  WenkuNativeBookInfo? bookInfo(String html, int bookId) {
    final fn = _bookInfo;
    if (fn == null) return null;
    final bytes = _invokeBookInfo(fn, html, bookId);
    if (bytes == null) return null;
    return _parseWenkuBookInfoBytes(bytes);
  }

  String? _invoke(_ParseD fn, String input, {bool allowEmpty = false}) {
    final hb = utf8.encode(input);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return allowEmpty ? '' : null;
        return utf8.decode(op.asTypedList(outLen), allowMalformed: false);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      calloc.free(lp);
    }
  }

  WenkuNativeChapter? parse(String html) {
    final raw = _invoke(_parseChapter, html);
    if (raw == null) return null;
    return _parseWenkuChapter(raw);
  }

  List<WenkuNativeTocVolume>? parseToc(String html) {
    final raw = _invoke(_parseToc, html);
    if (raw == null) return null;
    return _parseWenkuToc(raw);
  }

  List<int>? bookIds(String html) {
    final raw = _invoke(_bookIds, html, allowEmpty: true);
    if (raw == null) return null;
    return _parseWenkuBookIds(raw);
  }
}

_WenkuNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _ParseD? searchBooks;
    _ParseD? bookList;
    _ParseD? shelf;
    _BookInfoD? bookInfo;
    try {
      searchBooks =
          dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_search');
    } catch (_) {
      searchBooks = null;
    }
    try {
      bookList =
          dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_book_list');
    } catch (_) {
      bookList = null;
    }
    try {
      shelf = dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_shelf');
    } catch (_) {
      shelf = null;
    }
    try {
      bookInfo = dylib.lookupFunction<_BookInfoC, _BookInfoD>(
        'han_wenku_book_info',
      );
    } catch (_) {
      bookInfo = null;
    }
    _lib = _WenkuNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_chapter'),
      dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_toc'),
      dylib.lookupFunction<_ParseC, _ParseD>('han_wenku_book_ids'),
      searchBooks,
      bookList,
      shelf,
      bookInfo,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 章节正文解析原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class WenkuNative {
  WenkuNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `WenkuParser.parseChapter` 的原生装配。
  static WenkuNativeChapter? Function(String html)? debugParseOverride;

  /// 仅测试注入：绕过 Android 动态库，验证 `WenkuParser.parseToc` 的原生装配。
  static List<WenkuNativeTocVolume>? Function(String html)? debugTocOverride;

  /// 仅测试注入：绕过 Android 动态库，验证 `WenkuParser.bookIdsIn` 的原生装配。
  static List<int>? Function(String html)? debugBookIdsOverride;

  /// 仅测试注入：验证 `WenkuParser.parseSearchResults` 的原生装配。
  static List<WenkuNativeBrief>? Function(String html)? debugSearchOverride;

  /// 仅测试注入：验证 `WenkuParser.parseBookList` 的原生装配。
  static List<WenkuNativeBrief>? Function(String html)? debugBookListOverride;

  /// 仅测试注入：验证 `WenkuParser.parseShelf` 的原生装配。
  static List<WenkuNativeShelfItem>? Function(String html)?
  debugShelfOverride;

  /// 仅测试注入：验证 `WenkuParser.parseBookInfo` 的原生装配。
  static WenkuNativeBookInfo? Function(String html, int id)?
  debugBookInfoOverride;

  /// 仅测试/对拍入口：直接校验在线书架二进制载荷。
  static List<WenkuNativeShelfItem>? debugParseShelfBytes(Uint8List bytes) =>
      _parseWenkuShelfBytes(bytes);

  /// 仅测试/对拍入口：直接校验详情页二进制载荷。
  static WenkuNativeBookInfo? debugParseBookInfoBytes(Uint8List bytes) =>
      _parseWenkuBookInfoBytes(bytes);

  static List<WenkuNativeShelfItem>? parseShelf(String html) {
    final override = debugShelfOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.shelf(html);
    } catch (_) {
      return null;
    }
  }

  static WenkuNativeBookInfo? parseBookInfo(String html, int id) {
    final override = debugBookInfoOverride;
    if (override != null) {
      try {
        return override(html, id);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.bookInfo(html, id);
    } catch (_) {
      return null;
    }
  }

  static List<WenkuNativeBrief>? parseSearchResults(String html) {
    final override = debugSearchOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.searchBooks(html);
    } catch (_) {
      return null;
    }
  }

  static List<WenkuNativeBrief>? parseBookList(String html) {
    final override = debugBookListOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.bookList(html);
    } catch (_) {
      return null;
    }
  }

  static WenkuNativeChapter? parseChapter(String html) {
    final override = debugParseOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parse(html);
    } catch (_) {
      return null;
    }
  }

  static List<WenkuNativeTocVolume>? parseToc(String html) {
    final override = debugTocOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseToc(html);
    } catch (_) {
      return null;
    }
  }

  static List<int>? bookIds(String html) {
    final override = debugBookIdsOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.bookIds(html);
    } catch (_) {
      return null;
    }
  }
}