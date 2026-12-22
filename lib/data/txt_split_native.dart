/// 本地 TXT 整本切章的 Rust 原生绑定（`han_txt_split`）+ 自动降级。
///
/// 与 `toc_native.dart` / `parse_native.dart` 共用 `libhanmap.so`，独立加载器：
/// 旧 so 缺少 `han_txt_split` / 非 Android / 异常时返回 null，由
/// `txt_split.dart` 的 `splitTxtChaptersDart` 回落原 Dart 实现。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

import 'txt_split.dart';
import 'txt_toc.dart';

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _SplitC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Size>,
);
typedef _SplitD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  int,
  ffi.Pointer<ffi.Size>,
);

class _TxtSplitNativeLib {
  _TxtSplitNativeLib(this._alloc, this._free, this._split);

  final _AllocD _alloc;
  final _FreeD _free;
  final _SplitD _split;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  TxtSplitResult? split(String text, int strongMask, int allMask) {
    final b = utf8.encode(text);
    final p = _write(b);
    if (p == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _split(p, b.length, strongMask, allMask, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 48) return null;
        final bytes = op.asTypedList(outLen);
        return _decodePayload(bytes);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(p, b.isEmpty ? 1 : b.length);
      calloc.free(lp);
    }
  }
}

TxtSplitResult? _decodePayload(Uint8List bytes) {
  final outLen = bytes.length;
  final bd = ByteData.sublistView(bytes);
  if (bd.getUint32(0, Endian.little) != 0x54585331) return null;
  final ok = bd.getUint32(4, Endian.little) != 0;
  final weak = bd.getUint32(8, Endian.little) != 0;
  final chapterCount = bd.getUint32(12, Endian.little);
  final volumeCount = bd.getUint32(16, Endian.little);
  final headingsLength = bd.getUint32(20, Endian.little);
  final hits = bd.getUint32(24, Endian.little);
  final closeHits = bd.getUint32(28, Endian.little);
  final likeCount = bd.getUint32(32, Endian.little);
  final ruleBits = bd.getUint32(36, Endian.little);
  final dropped = bd.getUint32(40, Endian.little);
  final n = bd.getUint32(44, Endian.little);
  if (n > (outLen - 48) ~/ 8) return null;

  final names = <String>[];
  final bodies = <String>[];
  var off = 48;
  for (var i = 0; i < n; i++) {
    if (off + 4 > outLen) return null;
    final nl = bd.getUint32(off, Endian.little);
    off += 4;
    if (nl > outLen - off) return null;
    final name = utf8.decode(Uint8List.sublistView(bytes, off, off + nl));
    off += nl;
    if (off + 4 > outLen) return null;
    final bl = bd.getUint32(off, Endian.little);
    off += 4;
    if (bl > outLen - off) return null;
    final body = utf8.decode(Uint8List.sublistView(bytes, off, off + bl));
    off += bl;
    names.add(name);
    bodies.add(body);
  }
  if (off != outLen) return null;

  final rules = <String>[];
  for (var i = 0; i < TxtTocRules.builtin.length; i++) {
    if ((ruleBits >> i) & 1 != 0) rules.add(TxtTocRules.builtin[i].id);
  }
  rules.sort();
  final note = !ok
      ? '没认出章节标题：整本按 6000 字切块'
      : weak
      ? '强规则没命中，改用弱规则认出 $chapterCount 个章标题'
      : null;

  return TxtSplitResult(
    ok: ok,
    weakUsed: weak,
    chapterCount: chapterCount,
    volumeCount: volumeCount,
    headingsLength: headingsLength,
    hits: hits,
    closeHits: closeHits,
    likeCount: likeCount,
    ruleIds: rules,
    note: note,
    dropped: dropped,
    names: names,
    bodies: bodies,
  );
}

_TxtSplitNativeLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _TxtSplitNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_SplitC, _SplitD>('han_txt_split'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生整本切章；不可用/旧 so/失败/异常返回 null，调用方回落 Dart。
TxtSplitResult? splitTxtChaptersNative(
  String text, {
  required Set<String> disabledIds,
}) {
  _ensureLoaded();
  final lib = _lib;
  if (lib == null) return null;
  try {
    final strongMask = tocRuleMask(disabledIds: disabledIds, strongOnly: true);
    final allMask = tocRuleMask(disabledIds: disabledIds);
    final r = lib.split(text, strongMask, allMask);
    if (r == null) return null;
    if (r.names.length != r.bodies.length) return null;
    return r;
  } catch (_) {
    return null;
  }
}