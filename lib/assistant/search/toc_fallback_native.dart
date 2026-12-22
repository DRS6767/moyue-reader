/// 兜底目录选择器扫描（`toc_reader.dart` 的 `selectorFallbackToc` 用）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/pagelinks.rs` 的 `han_toc_fallback_scan`，
/// 复用规则引擎的 htmlnorm + tl 建树，在「删掉 script/style/noscript/header/
/// footer/nav 后的文档」里按给定 CSS 选择器收集 `<a href>`；`htmlnorm` 不支持的
/// 页面 / 非 Android / 解析失败返回 null，调用方回落原 `package:html` 实现。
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

typedef _TocFallbackScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _TocFallbackScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 兜底目录扫描的一条 `<a href>` 记录。
class TocFallbackAnchor {
  const TocFallbackAnchor({required this.href, required this.text});

  /// 原始 href 属性值（实体已解码、未 trim）。
  final String href;

  /// 后代文本原文（entity 解码；不含 script/style/noscript/header/footer/nav）。
  final String text;
}

class _TocFallbackLib {
  _TocFallbackLib(this._alloc, this._free, this._scan);

  final _AllocD _alloc;
  final _FreeD _free;
  final _TocFallbackScanD _scan;

  List<List<TocFallbackAnchor>>? extract(
    String html,
    List<String> selectors,
  ) {
    final bytes = utf8.encode(html);
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return null;

    final encoded = [for (final s in selectors) utf8.encode(s)];
    var selTotal = 4;
    for (final e in encoded) {
      selTotal += 4 + e.length;
    }
    final selBytes = Uint8List(selTotal);
    final sbd = ByteData.sublistView(selBytes);
    var so = 0;
    sbd.setUint32(so, selectors.length, Endian.little);
    so += 4;
    for (final e in encoded) {
      sbd.setUint32(so, e.length, Endian.little);
      so += 4;
      selBytes.setRange(so, so + e.length, e);
      so += e.length;
    }
    final sp = _alloc(selTotal);
    if (sp == ffi.nullptr) {
      _free(p, n);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      sp.asTypedList(selTotal).setAll(0, selBytes);
      final op = _scan(p, bytes.length, sp, selTotal, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 4) return null;
        final raw = Uint8List.fromList(op.asTypedList(outLen));
        final bd = ByteData.sublistView(raw);
        var o = 0;
        String readStr() {
          if (o + 4 > outLen) throw const FormatException('truncated');
          final len = bd.getUint32(o, Endian.little);
          o += 4;
          if (len > outLen - o) throw const FormatException('truncated');
          final s = utf8.decode(raw.sublist(o, o + len));
          o += len;
          return s;
        }

        try {
          final groupCount = bd.getUint32(o, Endian.little);
          o += 4;
          if (groupCount > (outLen - o) ~/ 4) return null;
          final groups = <List<TocFallbackAnchor>>[];
          for (var g = 0; g < groupCount; g++) {
            if (o + 4 > outLen) return null;
            final aCount = bd.getUint32(o, Endian.little);
            o += 4;
            if (aCount > (outLen - o) ~/ 8) return null;
            final anchors = <TocFallbackAnchor>[];
            for (var i = 0; i < aCount; i++) {
              final href = readStr();
              final text = readStr();
              anchors.add(TocFallbackAnchor(href: href, text: text));
            }
            groups.add(anchors);
          }
          return groups;
        } on FormatException {
          return null;
        }
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(p, n);
      _free(sp, selTotal);
      calloc.free(lp);
    }
  }
}

_TocFallbackLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _TocFallbackLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_TocFallbackScanC, _TocFallbackScanD>(
        'han_toc_fallback_scan',
      ),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 兜底目录原生扫描入口；失败返回 null（调用方回落原 `package:html` 路径）。
class TocFallbackNative {
  TocFallbackNative._();

  static String? _cachedHtml;
  static List<String>? _cachedSelectors;
  static List<List<TocFallbackAnchor>>? _cachedResult;

  static bool _sameSelectors(List<String> a, List<String>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static List<List<TocFallbackAnchor>>? scan(
    String html,
    List<String> selectors,
  ) {
    _ensureLoaded();
    if (!identical(html, _cachedHtml) || !_sameSelectors(selectors, _cachedSelectors)) {
      _cachedHtml = html;
      _cachedSelectors = List<String>.unmodifiable(selectors);
      _cachedResult = _lib?.extract(html, selectors);
    }
    return _cachedResult;
  }
}