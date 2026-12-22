/// 听书语段切分的 Rust 原生绑定（`split.dart` 的 `speechRanges` 用）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/speech.rs` 的 `han_speech_ranges`，
/// 与 Dart `speechRanges`（含 `_lengthRanges` / `_languageRanges` /
/// `_sentenceSlices` / `detectSpeechLang` / `isSpeakable`）逐条等价，
/// 直接输出 UTF-16 `(start, end)` 区间，不再在 Dart 侧反复切子串/跑 runes。
/// 非 Android、加载失败、返回 null 一律回落原 Dart 实现。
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

typedef _RangesC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Size>,
);
typedef _RangesD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _SpeechRangesLib {
  _SpeechRangesLib(this._alloc, this._free, this._ranges);

  final _AllocD _alloc;
  final _FreeD _free;
  final _RangesD _ranges;

  List<(int, int)>? ranges(String text, int minimum, int maximum) {
    final bytes = utf8.encode(text);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      final op = _ranges(p, bytes.length, minimum, maximum, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 4) return null;
        final raw = Uint8List.fromList(op.asTypedList(outLen));
        final bd = ByteData.sublistView(raw);
        final count = bd.getUint32(0, Endian.little);
        if (count > (outLen - 4) ~/ 8) return null;
        final out = <(int, int)>[];
        var o = 4;
        for (var i = 0; i < count; i++) {
          final s = bd.getUint32(o, Endian.little);
          final e = bd.getUint32(o + 4, Endian.little);
          o += 8;
          if (e < s) return null;
          out.add((s, e));
        }
        return out;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(p, cap);
      calloc.free(lp);
    }
  }
}

_SpeechRangesLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _SpeechRangesLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_RangesC, _RangesD>('han_speech_ranges'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 听书语段原生切分；不可用/失败返回 null（调用方回落 Dart `speechRanges`）。
class SpeechRangesNative {
  SpeechRangesNative._();

  static String? _cachedText;
  static int _cachedMin = -1;
  static int _cachedMax = -1;
  static List<(int, int)>? _cachedRanges;

  static List<(int, int)>? ranges(
    String text, {
    required int minimum,
    required int maximum,
  }) {
    _ensureLoaded();
    final lib = _lib;
    if (lib == null) return null;
    // 边听边读时同一行的 speechRanges 会被排版/高亮/重建索引反复问，
    // 单条缓存直接复用上次区间；调用方只读迭代，不改 list。
    if (identical(text, _cachedText) &&
        minimum == _cachedMin &&
        maximum == _cachedMax &&
        _cachedRanges != null) {
      return _cachedRanges;
    }
    final r = lib.ranges(text, minimum, maximum);
    if (r == null) return null;
    _cachedText = text;
    _cachedMin = minimum;
    _cachedMax = maximum;
    _cachedRanges = r;
    return r;
  }
}