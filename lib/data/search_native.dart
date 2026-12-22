/// 全书搜索的逐行匹配原生绑定 + 自动降级（`han_search_text`，见 Rust `src/search.rs`）。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。
///
/// **为什么值得**：`book_search.dart` 里每个「候选章 / 命中章」要逐行套
/// `_findAll`（原文 `indexOf` → 不中再 `T2S.convert(line)`）。以前每一行都是
/// 一次 FFI：`utf8.encode` ×2 分配 → `han_alloc` 拷贝 → `han_convert`（Rust 里
/// 再摊 `Vec<char>`、建 String）→ `utf8.decode`。繁体书搜简体词时全书每章都过
/// 粗筛，3000 章 × 120 行 = **36 万次 FFI**，光跨语言与编解码就吃掉一秒多。
/// 搬进 Rust 后整章只过一次 FFI：Rust 逐行套同一套判据（与 Dart `_findAll`
/// 逐条对齐，见 `verify_search.mjs` 的 1998 条对拍），Dart 只截片段、数条数。
///
/// 降级：非 Android / 加载失败 / 入参非法 UTF-8 → [nativeSearchLines] 返回 null，
/// 调用方回落原来的纯 Dart 循环（结果完全一致）。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _SearchC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // text
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // query
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // folded
  ffi.Int32, // skip_empty
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _SearchD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一条正文命中：[line] 段落下标，[start] 行内 UTF-16 起点，[len] UTF-16 长度。
class SearchLineHit {
  const SearchLineHit(this.line, this.start, this.len);
  final int line;
  final int start;
  final int len;
}

/// `han_search_chapter` 的结果：[maybe] 与 Dart 粗筛口径一致，[hits] 是逐行命中。
class SearchChapterResult {
  const SearchChapterResult(this.maybe, this.hits);
  final bool maybe;
  final List<SearchLineHit> hits;
}

typedef _ChapterC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // text
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // query
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // folded
  ffi.Int32, // skip_empty
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _ChapterD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _SearchNative {
  _SearchNative(this._alloc, this._free, this._search, this._chapter);
  final _AllocD _alloc;
  final _FreeD _free;
  final _SearchD _search;
  final _ChapterD? _chapter;

  /// 返回每命中 12 字节（3 个小端 u32：行号, 起点, 长度）的结果。
  /// 返回 null = 原生不可用/编码失败（调用方回落）；空列表 = 这一章没有命中。
  List<SearchLineHit>? search(
    String text,
    String query,
    String folded,
    bool skipEmpty,
  ) {
    final tb = utf8.encode(text);
    final qb = utf8.encode(query);
    final fb = utf8.encode(folded);
    final tp = _writeBytes(tb);
    final qp = _writeBytes(qb);
    final fp = _writeBytes(fb);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (tp == ffi.nullptr || qp == ffi.nullptr || fp == ffi.nullptr) {
        return null;
      }
      final op = _search(
        tp,
        tb.length,
        qp,
        qb.length,
        fp,
        fb.length,
        skipEmpty ? 1 : 0,
        outLenPtr,
      );
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        final n = outLen ~/ 12;
        if (n == 0) return const <SearchLineHit>[];
        // 逐字节读小端 u32：Rust 的分配只要 1 字节对齐，不能假设 4 字节对齐。
        final data = op.asTypedList(outLen);
        int u32(int o) =>
            data[o] | (data[o + 1] << 8) | (data[o + 2] << 16) | (data[o + 3] << 24);
        final out = <SearchLineHit>[];
        for (var i = 0; i < n; i++) {
          final o = i * 12;
          out.add(SearchLineHit(u32(o), u32(o + 4), u32(o + 8)));
        }
        return out;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      if (tp != ffi.nullptr) _free(tp, tb.isEmpty ? 1 : tb.length);
      if (qp != ffi.nullptr) _free(qp, qb.isEmpty ? 1 : qb.length);
      if (fp != ffi.nullptr) _free(fp, fb.isEmpty ? 1 : fb.length);
      calloc.free(outLenPtr);
    }
  }

  /// 整章「粗筛 + 逐行匹配」一次 FFI（`han_search_chapter`）。
  /// 返回 null = 旧 so 没有该符号 / 分配失败；空 hits + maybe=false = 粗筛未过。
  SearchChapterResult? searchChapter(
    String text,
    String query,
    String folded,
    bool skipEmpty,
  ) {
    final fn = _chapter;
    if (fn == null) return null;
    final tb = utf8.encode(text);
    final qb = utf8.encode(query);
    final fb = utf8.encode(folded);
    final tp = _writeBytes(tb);
    final qp = _writeBytes(qb);
    final fp = _writeBytes(fb);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (tp == ffi.nullptr || qp == ffi.nullptr || fp == ffi.nullptr) {
        return null;
      }
      final op = fn(
        tp,
        tb.length,
        qp,
        qb.length,
        fp,
        fb.length,
        skipEmpty ? 1 : 0,
        outLenPtr,
      );
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < 8) return null;
        final data = op.asTypedList(outLen);
        int u32(int o) =>
            data[o] | (data[o + 1] << 8) | (data[o + 2] << 16) | (data[o + 3] << 24);
        final maybe = (u32(0) & 1) != 0;
        final n = u32(4);
        if (outLen != 8 + n * 12) return null;
        final hits = <SearchLineHit>[];
        for (var i = 0; i < n; i++) {
          final o = 8 + i * 12;
          hits.add(SearchLineHit(u32(o), u32(o + 4), u32(o + 8)));
        }
        return SearchChapterResult(maybe, hits);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      if (tp != ffi.nullptr) _free(tp, tb.isEmpty ? 1 : tb.length);
      if (qp != ffi.nullptr) _free(qp, qb.isEmpty ? 1 : qb.length);
      if (fp != ffi.nullptr) _free(fp, fb.isEmpty ? 1 : fb.length);
      calloc.free(outLenPtr);
    }
  }

  /// 分配并把字节拷进去；空串也分配 1 字节（Rust 的 `han_free(ptr, len||1)` 约定）。
  ffi.Pointer<ffi.Uint8> _writeBytes(Uint8List bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return p;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }
}

bool get searchNativeReady => _lib != null;

_SearchNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _ChapterD? chapter;
    try {
      chapter = dylib.lookupFunction<_ChapterC, _ChapterD>('han_search_chapter');
    } catch (_) {
      chapter = null;
    }
    _lib = _SearchNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_SearchC, _SearchD>('han_search_text'),
      chapter,
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生逐行匹配。不可用时返回 null，由调用方回落纯 Dart 的 `_findAll` 循环。
///
/// [skipEmpty] 为 true 时跳过 `trim()` 后为空的行（本地书段落下标口径），
/// 行号按跳过后的列表编号 —— 与 `readLocalChapter` 一致。
List<SearchLineHit>? nativeSearchLines(
  String text,
  String query,
  String folded, {
  required bool skipEmpty,
}) {
  _ensureLoaded();
  final lib = _lib;
  if (lib == null) return null;
  return lib.search(text, query, folded, skipEmpty);
}

/// 原生整章粗筛 + 逐行匹配（一次 FFI）。旧 so / 非 Android / 异常返回 null，
/// 调用方回落 `T2S.mayContain` + [nativeSearchLines]（或纯 Dart 循环）。
SearchChapterResult? nativeSearchChapter(
  String text,
  String query,
  String folded, {
  required bool skipEmpty,
}) {
  _ensureLoaded();
  final lib = _lib;
  if (lib == null) return null;
  try {
    return lib.searchChapter(text, query, folded, skipEmpty);
  } catch (_) {
    return null;
  }
}