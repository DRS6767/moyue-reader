/// 目录页分页识别数据（`findTocPages` 用）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/pagelinks.rs` 的 `han_page_toc_scan`，
/// 复用规则引擎的 htmlnorm + tl 建树，一次取出 `<a href>`、`<option value>`
/// 与总页数候选文本；`htmlnorm` 不支持的页面/非 Android/解析失败返回 null，
/// 调用方回落 `package:html` 原实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

import 'page_links_native.dart' show PageLinkInfo;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _TocScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _TocScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一条 `<option value>` 记录。
class PageTocOption {
  const PageTocOption({required this.value, required this.text});

  /// 原始 value 属性值（实体已解码、未 trim）。
  final String value;

  /// `<option>` 的后代文本原文（不含 script/style/noscript）。
  final String text;
}

/// 目录页分页识别需要的原生提取结果。
class PageTocScan {
  const PageTocScan({
    required this.declaredTexts,
    required this.anchors,
    required this.options,
  });

  /// 总页数候选文本（已 `_flat`、长度 ≤24、含 `/` 或 `页`/`頁`，文档顺序）。
  final List<String> declaredTexts;

  /// 所有 `<a href>`（文档顺序）。
  final List<PageLinkInfo> anchors;

  /// 所有 `<option value>`（文档顺序）。
  final List<PageTocOption> options;
}

class _PageTocLib {
  _PageTocLib(this._alloc, this._free, this._scan, this._filtered);

  final _AllocD _alloc;
  final _FreeD _free;
  final _TocScanD _scan;
  final _TocScanD? _filtered;

  PageTocScan? extract(String html) => _extractWith(_scan, html);

  PageTocScan? extractFiltered(String html) {
    final fn = _filtered;
    if (fn == null) return null;
    return _extractWith(fn, html);
  }

  PageTocScan? _extractWith(_TocScanD fn, String html) {
    final bytes = utf8.encode(html);
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return null;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(p, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 12) return null;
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
          if (o + 4 > outLen) return null;
          final dCount = bd.getUint32(o, Endian.little);
          o += 4;
          if (dCount > (outLen - o) ~/ 4) return null;
          final declared = <String>[];
          for (var i = 0; i < dCount; i++) {
            declared.add(readStr());
          }
          if (o + 4 > outLen) return null;
          final aCount = bd.getUint32(o, Endian.little);
          o += 4;
          if (aCount > (outLen - o) ~/ 12) return null;
          final anchors = <PageLinkInfo>[];
          for (var i = 0; i < aCount; i++) {
            final href = readStr();
            final rel = readStr();
            final text = readStr();
            anchors.add(
              PageLinkInfo(isAnchor: true, href: href, rel: rel, text: text),
            );
          }
          if (o + 4 > outLen) return null;
          final oCount = bd.getUint32(o, Endian.little);
          o += 4;
          if (oCount > (outLen - o) ~/ 8) return null;
          final options = <PageTocOption>[];
          for (var i = 0; i < oCount; i++) {
            final value = readStr();
            final text = readStr();
            options.add(PageTocOption(value: value, text: text));
          }
          if (o != outLen) return null;
          return PageTocScan(
            declaredTexts: declared,
            anchors: anchors,
            options: options,
          );
        } on FormatException {
          return null;
        }
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(p, bytes.isEmpty ? 1 : bytes.length);
      calloc.free(lp);
    }
  }
}

_PageTocLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final alloc = dylib.lookupFunction<_AllocC, _AllocD>('han_alloc');
    final free = dylib.lookupFunction<_FreeC, _FreeD>('han_free');
    final scan = dylib.lookupFunction<_TocScanC, _TocScanD>(
      'han_page_toc_scan',
    );
    _TocScanD? filtered;
    try {
      filtered = dylib.lookupFunction<_TocScanC, _TocScanD>(
        'han_page_toc_filtered',
      );
    } catch (_) {
      filtered = null;
    }
    _lib = _PageTocLib(alloc, free, scan, filtered);
  } catch (_) {
    _lib = null;
  }
}

/// 目录页原生提取入口；失败返回 null（调用方回落 `package:html`）。
typedef DebugPageTocOverride = PageTocScan? Function(String html);

class PageTocNative {
  PageTocNative._();

  static DebugPageTocOverride? debugTocOverride;

  static String? _cachedHtml;
  static PageTocScan? _cachedScan;

  static PageTocScan? scan(String html) {
    final override = debugTocOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    _ensureLoaded();
    if (!identical(html, _cachedHtml)) {
      _cachedHtml = html;
      _cachedScan = _lib?.extract(html);
    }
    return _cachedScan;
  }
}

/// 目录页分页预筛入口（`han_page_toc_filtered`）；旧 so 无该符号 / 失败 /
/// `htmlnorm` 不支持时返回 null，调用方回落 `PageTocNative.scan`。
typedef DebugPageTocFilteredOverride = PageTocScan? Function(String html);

class PageTocFilteredNative {
  PageTocFilteredNative._();

  static DebugPageTocFilteredOverride? debugTocFilteredOverride;

  static String? _cachedHtml;
  static PageTocScan? _cachedScan;

  static PageTocScan? scan(String html) {
    final override = debugTocFilteredOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    _ensureLoaded();
    if (!identical(html, _cachedHtml)) {
      _cachedHtml = html;
      _cachedScan = _lib?.extractFiltered(html);
    }
    return _cachedScan;
  }
}
