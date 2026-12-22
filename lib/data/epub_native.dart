/// EPUB 单章抽取（`package:html` DOM walk → 文本/图片片段）的 Rust 绑定。
///
/// 与其它 `*_native.dart` 共用 `libhanmap.so`，独立加载器；任何异常/不保证
/// 一致情形返回 null，由调用方回落 `importer.dart` 里的原 Dart walk。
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
typedef _ChapterC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ChapterD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 输出片段：普通文本或待解析的图片 src。
sealed class EpubNativeChunk {
  const EpubNativeChunk();
}

class EpubNativeText extends EpubNativeChunk {
  const EpubNativeText(this.text);
  final String text;
}

class EpubNativeImage extends EpubNativeChunk {
  const EpubNativeImage(this.src);
  final String src;
}

class EpubNativeChapter {
  const EpubNativeChapter(this.title, this.chunks);
  final String title;
  final List<EpubNativeChunk> chunks;
}

class _EpubNative {
  _EpubNative(this._alloc, this._free, this._chapter);
  final _AllocD _alloc;
  final _FreeD _free;
  final _ChapterD _chapter;

  EpubNativeChapter? extract(String html) {
    final bytes = utf8.encode(html);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final inp = _alloc(cap);
    if (inp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) inp.asTypedList(bytes.length).setAll(0, bytes);
      final op = _chapter(inp, bytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < 8) return null;
        final view = op.asTypedList(outLen);
        final bd = ByteData.sublistView(view);
        var off = 0;
        int u32() {
          if (off + 4 > outLen) throw const FormatException();
          final v = bd.getUint32(off, Endian.little);
          off += 4;
          return v;
        }

        String str(int len) {
          if (len < 0 || off + len > outLen) {
            throw const FormatException();
          }
          final s = utf8.decode(
            Uint8List.sublistView(view, off, off + len),
            allowMalformed: false,
          );
          off += len;
          return s;
        }

        final title = str(u32());
        final count = u32();
        if (count > 1000000) return null;
        final chunks = <EpubNativeChunk>[];
        for (var i = 0; i < count; i++) {
          if (off + 1 > outLen) return null;
          final kind = view[off++];
          final len = u32();
          if (kind == 0) {
            chunks.add(EpubNativeText(str(len)));
          } else if (kind == 1) {
            chunks.add(EpubNativeImage(str(len)));
          } else {
            return null;
          }
        }
        if (off != outLen) return null;
        return EpubNativeChapter(title, chunks);
      } catch (_) {
        return null;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(inp, cap);
      calloc.free(outLenPtr);
    }
  }
}

_EpubNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _EpubNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ChapterC, _ChapterD>('han_epub_chapter'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// EPUB 单章原生抽取；不可用 / 无法保证一致时返回 null，调用方回落 Dart。
EpubNativeChapter? nativeEpubChapter(String html) {
  _ensureLoaded();
  return _lib?.extract(html);
}