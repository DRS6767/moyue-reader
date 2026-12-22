/// 导出 HTML / EPUB 段落渲染的 Rust 原生绑定 + Dart 兜底。
///
/// Rust 侧入口：`tool/hanmap_rs/src/export_html.rs` 的
/// `han_export_paragraphs`，与 [renderParagraphsDart] 逐字节等价：按 `\n`
/// 分行、按 Dart `String.trim()` 空白集裁两端、丢空行、转义
/// `& < > " '` 并包成 `<p>...</p>\n`。
///
/// 仅 Android 且章节文本 ≥ [minChars] 走原生；非 Android / 旧 so 缺符号 /
/// 返回失败时一律回落 Dart。导出整本 300 章时，原先每行 5 次 `replaceAll`
/// + 数万次 `StringBuffer.writeln` 会在主线程吃掉上百毫秒；原生把逐行
/// trim/转义/拼框收进一次 FFI，同时 `renderExportAsync` 再整体挪到后台 isolate。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _ParagraphsC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ParagraphsD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _ExportHtmlLib {
  _ExportHtmlLib(this._alloc, this._free, this._paragraphs);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ParagraphsD _paragraphs;

  String? render(String text) {
    final bytes = utf8.encode(text);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
      final op = _paragraphs(p, bytes.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return '';
        return utf8.decode(op.asTypedList(outLen));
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

_ExportHtmlLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ExportHtmlLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ParagraphsC, _ParagraphsD>('han_export_paragraphs'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// XML / HTML 转义（单遍扫描，映射与旧版 5 次 `replaceAll` 完全一致）。
String escapeHtml(String s) {
  StringBuffer? out;
  var start = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final rep = switch (c) {
      0x26 => '&amp;',
      0x3c => '&lt;',
      0x3e => '&gt;',
      0x22 => '&quot;',
      0x27 => '&#39;',
      _ => null,
    };
    if (rep == null) continue;
    out ??= StringBuffer();
    if (i > start) out.write(s.substring(start, i));
    out.write(rep);
    start = i + 1;
  }
  if (out == null) return s;
  if (start < s.length) out.write(s.substring(start));
  return out.toString();
}

/// Dart 兜底实现；原生不可用时与旧版逐字节一致。
String renderParagraphsDart(String text) {
  final b = StringBuffer();
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.isEmpty) continue;
    b.writeln('<p>${escapeHtml(t)}</p>');
  }
  return b.toString();
}

class ExportHtmlNative {
  ExportHtmlNative._();

  /// 低于此长度直接走 Dart：FFI 编解码 + 分配对短文本不划算。
  static const int minChars = 128;

  static String? render(String text) {
    if (text.length < minChars) return null;
    _ensureLoaded();
    return _lib?.render(text);
  }
}

/// 渲染一章正文为若干 `<p>...</p>\n`；Android 长章节走 Rust，其余走 Dart。
String renderParagraphs(String text) =>
    ExportHtmlNative.render(text) ?? renderParagraphsDart(text);