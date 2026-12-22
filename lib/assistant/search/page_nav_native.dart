/// 章节页 / 详情页导航扫描（`toc_reader.dart` 的 `readChapterPage` / `find*`）原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/page_nav.rs` 的 `han_page_nav_scan`，与规则
/// 引擎共用 htmlnorm + tl 解析，一趟输出第一个 h1 / title 的原始后代文本与全部
/// `<a href>`（原始 href + 后代文本）；空白折叠、长度过滤、URL 解析与正则判定
/// 仍在 Dart 完成。同一份 html 连续多次扫描（`scrape_tools` 会对同一 body 调
/// 多次 readChapterPage / find*）复用单条缓存结果。
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺符号、解析不支持、
/// 返回数据不合预期时一律返回 null，由原 `package:html` 实现回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一条导航扫描到的 `<a href>`。
class PageNavAnchor {
  const PageNavAnchor({required this.href, required this.text});

  /// 原始 href（实体已解码、未 trim）。
  final String href;

  /// 后代文本原文（含所有子树、不含注释，未折叠空白）。
  final String text;
}

/// 原生导航扫描结果。
class PageNavScan {
  const PageNavScan({
    required this.h1,
    required this.title,
    required this.anchors,
  });

  final String h1;
  final String title;
  final List<PageNavAnchor> anchors;
}

PageNavScan? _parsePageNavScan(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 4 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() {
    if (i >= f.length - 1) throw const FormatException('page nav: short');
    return f[i++];
  }

  try {
    final h1 = take();
    final title = take();
    final countRaw = take();
    final count = int.tryParse(countRaw);
    if (count == null || count < 0 || count > 200000) return null;
    if (count * 2 > f.length - 1 - i) return null;
    final anchors = <PageNavAnchor>[];
    for (var k = 0; k < count; k++) {
      final href = take();
      final text = take();
      anchors.add(PageNavAnchor(href: href, text: text));
    }
    if (i != f.length - 1) return null;
    return PageNavScan(h1: h1, title: title, anchors: anchors);
  } on FormatException {
    return null;
  }
}

class _PageNavNativeLib {
  _PageNavNativeLib(this._alloc, this._free, this._scan);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ScanD _scan;

  PageNavScan? scan(String html) {
    final hb = utf8.encode(html);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = _alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _scan(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return null;
        final raw = utf8.decode(
          op.asTypedList(outLen),
          allowMalformed: false,
        );
        return _parsePageNavScan(raw);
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
}

_PageNavNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _PageNavNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScanC, _ScanD>('han_page_nav_scan'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

// 单条缓存：同一 html 对象（identical）连续扫描直接复用结果。
String? _cacheHtml;
PageNavScan? _cacheScan;
bool _cacheValid = false;

/// 导航扫描原生入口。不可用或失败返回 null，调用方走原 DOM 实现。
class PageNavNative {
  PageNavNative._();

  /// 仅测试注入：绕过 Android 动态库，用给定扫描结果验证 Dart 装配路径。
  static PageNavScan? Function(String html)? debugScanOverride;

  static PageNavScan? scan(String html) {
    final override = debugScanOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (_cacheValid && identical(html, _cacheHtml)) return _cacheScan;
    PageNavScan? result;
    if (_ensureLoaded()) {
      try {
        result = _lib!.scan(html);
      } catch (_) {
        result = null;
      }
    }
    _cacheValid = true;
    _cacheHtml = html;
    _cacheScan = result;
    return result;
  }

  /// 测试用：清掉单条缓存（正常业务不需要调用）。
  static void debugClearCache() {
    _cacheValid = false;
    _cacheHtml = null;
    _cacheScan = null;
  }
}