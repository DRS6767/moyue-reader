/// QQ 漫画搜索 / 详情 / 榜单解析的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/qq_comic.rs` 的
/// `han_qq_search` / `han_qq_detail` / `han_qq_rank` / `han_qq_rank_grid`。
/// 原生只做整页正则扫描并返回原始捕获字段；trim、`MangaSource.plain`、
/// `absoluteUrl`、章节名前缀与「第 N 话」兜底仍由 `qq_comic_source.dart` 原逻辑
/// 装配。非 Android、旧 so 缺符号、返回畸形或抛异常时返回 null，调用方回落 Dart。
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

class QqSearchNativeEntry {
  const QqSearchNativeEntry({
    required this.id,
    required this.title,
    required this.cover,
    required this.latest,
  });
  final String id;
  final String title;
  final String cover;
  final String latest;
}

class QqDetailNativeChapter {
  const QqDetailNativeChapter({required this.cid, required this.title});
  final String cid;
  final String title;
}

class QqDetailNativeData {
  const QqDetailNativeData({
    required this.title,
    required this.cover,
    required this.author,
    required this.intro,
    required this.status,
    required this.keywords,
    required this.chapters,
  });
  final String title;
  final String cover;
  final String author;
  final String intro;
  final String status;
  final String keywords;
  final List<QqDetailNativeChapter> chapters;
}

/// 榜单页（移动列表）原始字段；未 trim、未去重、未过滤空标题。
class QqRankNativeEntry {
  const QqRankNativeEntry({
    required this.id,
    required this.title,
    required this.cover,
    required this.pages,
    required this.by,
  });
  final String id;
  final String title;
  final String cover;
  final String pages;
  final String by;
}

/// 榜单网格页（桌面）原始字段；未 trim、未去重、未过滤空名称。
class QqRankGridNativeEntry {
  const QqRankGridNativeEntry({
    required this.id,
    required this.name,
    required this.titleAttr,
    required this.cover,
    required this.latest,
  });
  final String id;
  final String name;
  final String titleAttr;
  final String cover;
  final String latest;
}

class _QqComicNativeLib {
  _QqComicNativeLib(
    this._alloc,
    this._free,
    this._search,
    this._detail,
    this._rank,
    this._rankGrid,
    this._chapterData,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD? _search;
  final _ParseD? _detail;
  final _ParseD? _rank;
  final _ParseD? _rankGrid;
  final _ParseD? _chapterData;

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

  List<QqSearchNativeEntry>? parseSearch(String html) {
    final data = _call(_search, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final count = r.u32();
      final out = <QqSearchNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final id = r.str();
        final title = r.str();
        final cover = r.str();
        final latest = r.str();
        out.add(
          QqSearchNativeEntry(
            id: id,
            title: title,
            cover: cover,
            latest: latest,
          ),
        );
      }
      if (!r.done) return null;
      return out;
    } catch (_) {
      return null;
    }
  }

  QqDetailNativeData? parseDetail(String html) {
    final data = _call(_detail, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final title = r.str();
      final cover = r.str();
      final author = r.str();
      final intro = r.str();
      final status = r.str();
      final keywords = r.str();
      final count = r.u32();
      if (count > data.length) return null;
      final chapters = <QqDetailNativeChapter>[];
      for (var i = 0; i < count; i++) {
        final cid = r.str();
        final name = r.str();
        chapters.add(QqDetailNativeChapter(cid: cid, title: name));
      }
      if (!r.done) return null;
      return QqDetailNativeData(
        title: title,
        cover: cover,
        author: author,
        intro: intro,
        status: status,
        keywords: keywords,
        chapters: chapters,
      );
    } catch (_) {
      return null;
    }
  }

  List<QqRankNativeEntry>? parseRank(String html) {
    final data = _call(_rank, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final count = r.u32();
      if (count > data.length) return null;
      final out = <QqRankNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final id = r.str();
        final title = r.str();
        final cover = r.str();
        final pages = r.str();
        final by = r.str();
        out.add(
          QqRankNativeEntry(
            id: id,
            title: title,
            cover: cover,
            pages: pages,
            by: by,
          ),
        );
      }
      if (!r.done) return null;
      return out;
    } catch (_) {
      return null;
    }
  }

  /// 章节页 `var DATA = '...'` 原始抓取；无匹配返回空串（区别于符号不可用 null）。
  String? chapterData(String html) {
    final data = _call(_chapterData, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final s = r.str();
      if (!r.done) return null;
      return s;
    } catch (_) {
      return null;
    }
  }

  List<QqRankGridNativeEntry>? parseRankGrid(String html) {
    final data = _call(_rankGrid, html);
    if (data == null) return null;
    try {
      final r = _Reader(data);
      final count = r.u32();
      if (count > data.length) return null;
      final out = <QqRankGridNativeEntry>[];
      for (var i = 0; i < count; i++) {
        final id = r.str();
        final name = r.str();
        final titleAttr = r.str();
        final cover = r.str();
        final latest = r.str();
        out.add(
          QqRankGridNativeEntry(
            id: id,
            name: name,
            titleAttr: titleAttr,
            cover: cover,
            latest: latest,
          ),
        );
      }
      if (!r.done) return null;
      return out;
    } catch (_) {
      return null;
    }
  }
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

_QqComicNativeLib? _lib;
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
    final lib = _QqComicNativeLib(
      alloc,
      free,
      optional('han_qq_search'),
      optional('han_qq_detail'),
      optional('han_qq_rank'),
      optional('han_qq_rank_grid'),
      optional('han_qq_chapter_data'),
    );
    // 一个 QQ 原生符号都没有时视为不可用，避免白白走 FFI 分配。
    if (lib._search == null &&
        lib._detail == null &&
        lib._rank == null &&
        lib._rankGrid == null &&
        lib._chapterData == null) {
      return false;
    }
    _lib = lib;
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugQqSearchOverride =
    List<QqSearchNativeEntry>? Function(String html);
typedef DebugQqDetailOverride = QqDetailNativeData? Function(String html);
typedef DebugQqRankOverride = List<QqRankNativeEntry>? Function(String html);
typedef DebugQqRankGridOverride =
    List<QqRankGridNativeEntry>? Function(String html);
typedef DebugQqChapterDataOverride = String? Function(String html);

/// QQ 漫画解析原生入口；不可用或失败返回 null，调用方走 Dart 实现。
class QqComicNative {
  QqComicNative._();

  /// 仅测试注入：验证 `parseSearchResults` 的原生装配 / 回落路径。
  static DebugQqSearchOverride? debugSearchOverride;

  /// 仅测试注入：验证 `parseDetail` 的原生装配 / 回落路径。
  static DebugQqDetailOverride? debugDetailOverride;

  /// 仅测试注入：验证 `parseRanking` 的原生装配 / 回落路径。
  static DebugQqRankOverride? debugRankOverride;

  /// 仅测试注入：验证 `parseRankingGrid` 的原生装配 / 回落路径。
  static DebugQqRankGridOverride? debugRankGridOverride;

  /// 仅测试注入：验证章节 DATA 原生抽取 / 回落路径。
  static DebugQqChapterDataOverride? debugChapterDataOverride;

  static List<QqSearchNativeEntry>? parseSearch(String html) {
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
      return _lib!.parseSearch(html);
    } catch (_) {
      return null;
    }
  }

  static QqDetailNativeData? parseDetail(String html) {
    final override = debugDetailOverride;
    if (override != null) {
      try {
        return override(html);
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

  static List<QqRankNativeEntry>? parseRank(String html) {
    final override = debugRankOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseRank(html);
    } catch (_) {
      return null;
    }
  }

  static List<QqRankGridNativeEntry>? parseRankGrid(String html) {
    final override = debugRankGridOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.parseRankGrid(html);
    } catch (_) {
      return null;
    }
  }

  static String? chapterData(String html) {
    final override = debugChapterDataOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.chapterData(html);
    } catch (_) {
      return null;
    }
  }
}