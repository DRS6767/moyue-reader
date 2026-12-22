/// 逐章核对扫描（`chapter_verify.dart` 的 `countChapterChars` /
/// `verifyChapter` 用）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/chapter_verify.rs` 的 `han_chapter_scan`，
/// 单次扫描同时给出字数、去空白长度、有效行数与残章词下标；仅 Android 且
/// 长文本（≥ [minChars] 码元）走原生，短文本 / 非 Android / 失败一律回落
/// Dart `_scanChapterDart`，保证结果与旧行为逐字一致。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _ScanC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint32>,
);
typedef _ScanD = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint32>,
);

/// 原生扫描结果；字段口径与 Rust `ChapterScan` 一致。
class ChapterScanData {
  const ChapterScanData({
    required this.chars,
    required this.plainLen,
    required this.paras,
    required this.residueIndex,
  });

  /// `countChapterChars(text)`。
  final int chars;

  /// `_squeeze(text).length`。
  final int plainLen;

  /// 非空且非残章行的行数。
  final int paras;

  /// `kResidueWords` 第一个命中词下标（0 基）；-1 = 未命中。
  final int residueIndex;
}

class _ChapterScanLib {
  _ChapterScanLib(this._alloc, this._free, this._scan);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ScanD _scan;

  ChapterScanData? scan(String text) {
    final bytes = utf8.encode(text);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    final outp = calloc<ffi.Uint32>(4);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      final ok = _scan(p, bytes.length, outp);
      if (ok == 0) return null;
      final chars = outp.value;
      final plainLen = (outp + 1).value;
      final paras = (outp + 2).value;
      final residue = (outp + 3).value;
      return ChapterScanData(
        chars: chars,
        plainLen: plainLen,
        paras: paras,
        residueIndex: residue == 0 ? -1 : residue - 1,
      );
    } catch (_) {
      return null;
    } finally {
      _free(p, cap);
      calloc.free(outp);
    }
  }
}

_ChapterScanLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ChapterScanLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScanC, _ScanD>('han_chapter_scan'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 逐章核对原生扫描入口；失败返回 null（调用方回落 Dart 实现）。
class ChapterScanNative {
  ChapterScanNative._();

  /// 低于此长度（码元）直接走 Dart：FFI 编解码 + 分配对短文本不划算。
  static const int minChars = 256;

  static ChapterScanData? scan(String text) {
    if (text.length < minChars) return null;
    _ensureLoaded();
    return _lib?.scan(text);
  }
}