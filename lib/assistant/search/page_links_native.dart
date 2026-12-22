/// 页面链接提取的 Rust 原生绑定（`page_pager.dart` 的翻页识别用）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/pagelinks.rs` 的 `han_page_links`，
/// 复用规则引擎的 htmlnorm + tl 建树，只取页面里的 `<a href>` / `<link rel>`。
/// 不可用、`htmlnorm` 不支持的页面、解析失败一律返回 null，调用方回落
/// `package:html` 原实现，保证结果与旧行为一致。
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

typedef _LinksC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _LinksD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一条 `<a href>` 或 `<link rel>` 记录。
class PageLinkInfo {
  const PageLinkInfo({
    required this.isAnchor,
    required this.href,
    required this.rel,
    required this.text,
  });

  /// true = `<a href>`；false = `<link rel>`。
  final bool isAnchor;

  /// 原始属性值（实体已解码、未 trim）。
  final String href;

  /// 原始 rel 属性值（未转小写）。
  final String rel;

  /// `<a>` 的后代文本原文（不含 script/style/noscript，未折叠空白）。
  final String text;
}

class _PageLinksLib {
  _PageLinksLib(this._alloc, this._free, this._links, this._next);

  final _AllocD _alloc;
  final _FreeD _free;
  final _LinksD _links;
  final _LinksD? _next;

  List<PageLinkInfo>? extract(String html) => _extractWith(_links, html);

  List<PageLinkInfo>? extractNext(String html) {
    final fn = _next;
    if (fn == null) return null;
    return _extractWith(fn, html);
  }

  List<PageLinkInfo>? _extractWith(_LinksD fn, String html) {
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
        if (outLen < 4) return null;
        final raw = Uint8List.fromList(op.asTypedList(outLen));
        final bd = ByteData.sublistView(raw);
        var o = 0;
        final count = bd.getUint32(o, Endian.little);
        o += 4;
        if (count > (outLen - 4) ~/ 16) return null;
        final out = <PageLinkInfo>[];
        String readStr() {
          if (o + 4 > outLen) throw const FormatException('truncated');
          final len = bd.getUint32(o, Endian.little);
          o += 4;
          if (o + len > outLen) throw const FormatException('truncated');
          final s = utf8.decode(raw.sublist(o, o + len));
          o += len;
          return s;
        }

        try {
          for (var i = 0; i < count; i++) {
            if (o + 4 > outLen) return null;
            final kind = bd.getUint32(o, Endian.little);
            o += 4;
            final href = readStr();
            final rel = readStr();
            final text = readStr();
            out.add(
              PageLinkInfo(
                isAnchor: kind == 1,
                href: href,
                rel: rel,
                text: text,
              ),
            );
          }
        } on FormatException {
          return null;
        }
        if (o != outLen) return null;
        return out;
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

_PageLinksLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final alloc = dylib.lookupFunction<_AllocC, _AllocD>('han_alloc');
    final free = dylib.lookupFunction<_FreeC, _FreeD>('han_free');
    final links = dylib.lookupFunction<_LinksC, _LinksD>('han_page_links');
    _LinksD? next;
    try {
      next = dylib.lookupFunction<_LinksC, _LinksD>('han_content_next_links');
    } catch (_) {
      next = null;
    }
    _lib = _PageLinksLib(alloc, free, links, next);
  } catch (_) {
    _lib = null;
  }
}

/// 页面链接原生提取入口；失败返回 null（调用方回落 `package:html`）。
typedef DebugPageLinksOverride = List<PageLinkInfo>? Function(String html);

class PageLinksNative {
  PageLinksNative._();

  static DebugPageLinksOverride? debugLinksOverride;

  static String? _cachedHtml;
  static List<PageLinkInfo>? _cachedLinks;

  static List<PageLinkInfo>? links(String html) {
    final override = debugLinksOverride;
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
      _cachedLinks = _lib?.extract(html);
    }
    return _cachedLinks;
  }
}

/// 正文翻页候选预筛入口（`han_content_next_links`）；旧 so 无该符号 / 失败 /
/// `htmlnorm` 不支持时返回 null，调用方回落 `PageLinksNative.links`。
typedef DebugPageNextOverride = List<PageLinkInfo>? Function(String html);

class PageNextNative {
  PageNextNative._();

  static DebugPageNextOverride? debugNextOverride;

  static String? _cachedHtml;
  static List<PageLinkInfo>? _cachedLinks;

  static List<PageLinkInfo>? links(String html) {
    final override = debugNextOverride;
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
      _cachedLinks = _lib?.extractNext(html);
    }
    return _cachedLinks;
  }
}
