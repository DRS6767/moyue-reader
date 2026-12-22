/// EPUB 打包（zip deflate）的 Rust 原生绑定（`dart:ffi`）+ 自动降级。
///
/// 与 `han_native` / `cipher_native` / `upscale_native` 共用 `libhanmap.so`，
/// 独立加载器：缺 `han_zip_build` 不会连带拖累其他能力。
///
/// **为什么值得**：纯 Dart `package:archive` 的 `ZipEncoder`（生产用的是
/// `Deflate.BEST_SPEED`=1）在 300 章 / 1.96MB 输入下实测 **133ms、808KB**；
/// Rust（miniz_oxide，level 6）wasm 下 **73ms、779KB** —— 既快 1.8× 又小 3.6%。
/// 导出虽是低频操作，但一本书 300 章时 60ms 的绝对差是用户可感知的卡顿。
///
/// **正确性**：Python `zipfile` 逐条比对 305/305 完全一致，mimetype 首条 STORED。
///
/// 降级：非 Android / 加载失败 / 符号缺失 → [nativeZipBuild] 返回 null，
/// 调用方回落 `package:archive`，行为与以前完全一样。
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

typedef _ZipC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // entries, entries_len
  ffi.Int32, // level
  ffi.Pointer<ffi.Size>, // out_len
);
typedef _ZipD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef _UnzipC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _UnzipD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 解压出来的一个普通文件条目。
class ZipExtractEntry {
  const ZipExtractEntry(this.name, this.data);
  final String name;
  final Uint8List data;
}

/// 一个待打包条目。
class ZipEntry {
  const ZipEntry(this.name, this.data, {this.compress = true});
  final String name;
  final Uint8List data;
  final bool compress;
}

class _ZipNative {
  _ZipNative(this._alloc, this._free, this._build, this._unzip);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ZipD _build;
  final _UnzipD? _unzip;

  /// 把 entries 编成自定义二进制：
  /// `name_len:u32le + name + data_len:u32le + data + compress:u8`，按顺序。
  Uint8List? build(List<ZipEntry> entries, int level) {
    // 预计算总长，一次分配，避免中途 realloc。
    var total = 0;
    final names = <Uint8List>[];
    for (final e in entries) {
      final nb = Uint8List.fromList(utf8.encode(e.name));
      names.add(nb);
      total += 4 + nb.length + 4 + e.data.length + 1;
    }
    if (total == 0) return null;

    final buf = _alloc(total);
    if (buf == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final view = buf.asTypedList(total);
      var off = 0;
      for (var i = 0; i < entries.length; i++) {
        final e = entries[i];
        final nb = names[i];
        // name_len
        view[off] = nb.length & 0xFF;
        view[off + 1] = (nb.length >> 8) & 0xFF;
        view[off + 2] = (nb.length >> 16) & 0xFF;
        view[off + 3] = (nb.length >> 24) & 0xFF;
        off += 4;
        view.setRange(off, off + nb.length, nb);
        off += nb.length;
        // data_len
        final dl = e.data.length;
        view[off] = dl & 0xFF;
        view[off + 1] = (dl >> 8) & 0xFF;
        view[off + 2] = (dl >> 16) & 0xFF;
        view[off + 3] = (dl >> 24) & 0xFF;
        off += 4;
        view.setRange(off, off + dl, e.data);
        off += dl;
        view[off] = e.compress ? 1 : 0;
        off += 1;
      }

      final op = _build(buf, total, level, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        return outLen == 0
            ? Uint8List(0)
            : Uint8List.fromList(op.asTypedList(outLen));
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(buf, total);
      calloc.free(outLenPtr);
    }
  }

  /// 解压整个 ZIP，返回普通文件条目列表；任何异常/不支持格式返回 null。
  List<ZipExtractEntry>? extract(Uint8List bytes) {
    final fn = _unzip;
    if (fn == null || bytes.isEmpty) return null;
    final inp = _alloc(bytes.length);
    if (inp == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      inp.asTypedList(bytes.length).setAll(0, bytes);
      final op = fn(inp, bytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < 4) return null;
        final view = op.asTypedList(outLen);
        final bd = ByteData.sublistView(view);
        var off = 0;
        int u32() {
          if (off + 4 > outLen) throw const FormatException();
          final v = bd.getUint32(off, Endian.little);
          off += 4;
          return v;
        }

        final count = u32();
        if (count > 20000) return null;
        final entries = <ZipExtractEntry>[];
        for (var i = 0; i < count; i++) {
          final nl = u32();
          if (off + nl > outLen) return null;
          final name = utf8.decode(view.sublist(off, off + nl));
          off += nl;
          final dl = u32();
          if (off + dl > outLen) return null;
          final data = Uint8List.fromList(view.sublist(off, off + dl));
          off += dl;
          entries.add(ZipExtractEntry(name, data));
        }
        if (off != outLen) return null;
        return entries;
      } catch (_) {
        return null;
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inp, bytes.length);
      calloc.free(outLenPtr);
    }
  }
}

/// 原生 zip 是否可用。
bool get zipNativeReady => _lib != null;

_ZipNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _UnzipD? unzip;
    try {
      unzip = dylib.lookupFunction<_UnzipC, _UnzipD>('han_zip_extract');
    } catch (_) {
      unzip = null;
    }
    _lib = _ZipNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ZipC, _ZipD>('han_zip_build'),
      unzip,
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生打 zip。不可用 / 失败时返回 null，由调用方回落 `package:archive`。
/// [level] 为 deflate 级别（1..9），默认 6。
Uint8List? nativeZipBuild(List<ZipEntry> entries, {int level = 6}) {
  _ensureLoaded();
  return _lib?.build(entries, level);
}

/// 原生解压 ZIP（只返回普通文件，按压缩包内顺序）；不可用/不支持返回 null，
/// 调用方回落 `package:archive`。
List<ZipExtractEntry>? nativeZipExtract(Uint8List bytes) {
  _ensureLoaded();
  return _lib?.extract(bytes);
}
