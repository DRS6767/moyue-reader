/// 正文质量判据的 Rust 计数内核原生绑定（`article_quality.dart::judgeArticle`）。
///
/// Rust 入口：`tool/hanmap_rs/src/article_quality.rs` 的 `han_article_quality`，
/// 返回 8 个指标（n/total/short/navHit/punctCount/uniq/adHit/ctrlHit），Dart 仍按
/// 原公式打分并拼问题文案。仅在 Android 惰性加载 `libhanmap.so`；非 Android、
/// 旧 so 缺符号、输入含 NUL、返回异常时返回 null，由原 Dart 实现回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show BytesBuilder;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _QualityC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint64>,
);
typedef _QualityD = int Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint64>,
);

/// `judgeArticle` 的 8 项统计指标（与 Rust 输出逐字段对应）。
class ArticleQualityCounts {
  const ArticleQualityCounts({
    required this.n,
    required this.total,
    required this.short,
    required this.navHit,
    required this.punctCount,
    required this.uniq,
    required this.adHit,
    required this.ctrlHit,
  });

  final int n;
  final int total;
  final int short;
  final int navHit;
  final int punctCount;
  final int uniq;
  final int adHit;
  final int ctrlHit;
}

class _ArticleQualityNativeLib {
  _ArticleQualityNativeLib(this._alloc, this._free, this._judge);

  final _AllocD _alloc;
  final _FreeD _free;
  final _QualityD _judge;

  ArticleQualityCounts? counts(List<String> paragraphs) {
    final builder = BytesBuilder(copy: false);
    for (final p in paragraphs) {
      if (p.contains('\u0000')) return null;
      builder.add(utf8.encode(p));
      builder.addByte(0);
    }
    final bytes = builder.takeBytes();
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (bytes.isNotEmpty) hp.asTypedList(bytes.length).setAll(0, bytes);
    final out = calloc<ffi.Uint64>(8);
    try {
      final ok = _judge(hp, bytes.length, out);
      if (ok != 1) return null;
      final v = out.asTypedList(8);
      return ArticleQualityCounts(
        n: v[0],
        total: v[1],
        short: v[2],
        navHit: v[3],
        punctCount: v[4],
        uniq: v[5],
        adHit: v[6],
        ctrlHit: v[7],
      );
    } catch (_) {
      return null;
    } finally {
      _free(hp, cap);
      calloc.free(out);
    }
  }
}

_ArticleQualityNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ArticleQualityNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_QualityC, _QualityD>('han_article_quality'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 正文质检计数原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class ArticleQualityNative {
  ArticleQualityNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `judgeArticle` 的计数装配路径。
  static ArticleQualityCounts? Function(List<String> paragraphs)?
  debugCountsOverride;

  static ArticleQualityCounts? counts(List<String> paragraphs) {
    final override = debugCountsOverride;
    if (override != null) {
      try {
        return override(paragraphs);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.counts(paragraphs);
    } catch (_) {
      return null;
    }
  }
}