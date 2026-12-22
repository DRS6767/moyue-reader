/// 抽取核心（`extract_core.dart::extractFromHtml`）的 Rust 原生绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/extract_core.rs` 的 `han_extract_core`。
/// 请求字段（UTF-8，NUL 分隔）：`attr \0 selector \0 all("1"/"0") \0 join \0 strip...`；
/// HTML 原文单独按 `(ptr, len)` 传（可含 NUL）。
/// 输出二进制（小端）：`u32 matched` + `u32 kind`（0=最终文本 / 1=原始属性值序列）；
/// kind=0 跟 `u32 len + UTF-8`；kind=1 跟 `u32 count + count × (u32 len + UTF-8)`。
/// href/src 的 Uri.resolve / trim / join 在下面 `_ExtractCoreNativeLib.extract` 里做
/// （与 Dart 原实现逐行一致）；其它（text 走原生 walk + 原生 _tidy、html 走原生
/// innerHtml 序列化）由 Rust 直接给出最终文本。
/// 非 Android、旧 so 缺符号、请求字段含 NUL、返回畸形或抛异常时返回 null，调用方
/// 回落 Dart 实现。`userCleanRules` 非空时调用方不走这里（用户清洗规则只在 Dart）。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, BytesBuilder, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ExtractC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ExtractD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 原生抽取的结果（纯数据：最终文本 + 命中节点数）。
class ExtractNativeResult {
  const ExtractNativeResult({required this.text, required this.matched});
  final String text;
  final int matched;
}

class _ExtractCoreNativeLib {
  _ExtractCoreNativeLib(this._alloc, this._free, this._extract);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ExtractD _extract;

  ExtractNativeResult? extract({
    required String html,
    required String selector,
    required String attr,
    required List<String> strip,
    required bool all,
    required String join,
    required String baseUrl,
  }) {
    // 请求靠 NUL 分隔字段：任一字段含 NUL 就回落 Dart。
    if (selector.contains('\u0000') ||
        attr.contains('\u0000') ||
        join.contains('\u0000')) {
      return null;
    }
    for (final s in strip) {
      if (s.contains('\u0000')) return null;
    }
    final htmlBytes = utf8.encode(html);
    final reqBuilder = BytesBuilder(copy: false);
    void field(String s) {
      reqBuilder.add(utf8.encode(s));
      reqBuilder.addByte(0);
    }

    field(attr);
    field(selector);
    field(all ? '1' : '0');
    field(join);
    for (final s in strip) {
      field(s);
    }
    final reqBytes = reqBuilder.takeBytes();

    final hpCap = htmlBytes.isEmpty ? 1 : htmlBytes.length;
    final rpCap = reqBytes.isEmpty ? 1 : reqBytes.length;
    final hp = _alloc(hpCap);
    if (hp == ffi.nullptr) return null;
    final rp = _alloc(rpCap);
    if (rp == ffi.nullptr) {
      _free(hp, hpCap);
      return null;
    }
    if (htmlBytes.isNotEmpty) {
      hp.asTypedList(htmlBytes.length).setAll(0, htmlBytes);
    }
    if (reqBytes.isNotEmpty) {
      rp.asTypedList(reqBytes.length).setAll(0, reqBytes);
    }
    final outLenPtr = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = _extract(hp, htmlBytes.length, rp, reqBytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      outLen = outLenPtr.value;
      if (outLen < 12) return null;
      final data = ByteData.sublistView(op.asTypedList(outLen));
      final matched = data.getUint32(0, Endian.little);
      final kind = data.getUint32(4, Endian.little);
      if (kind == 0) {
        final n = data.getUint32(8, Endian.little);
        if (12 + n != outLen) return null;
        final text = utf8.decode(Uint8List.sublistView(data, 12, 12 + n));
        return ExtractNativeResult(text: text, matched: matched);
      }
      if (kind == 1) {
        var pos = 8;
        if (pos + 4 > outLen) return null;
        final count = data.getUint32(pos, Endian.little);
        pos += 4;
        final parts = <String>[];
        for (var i = 0; i < count; i++) {
          if (pos + 4 > outLen) return null;
          final n = data.getUint32(pos, Endian.little);
          pos += 4;
          if (pos + n > outLen) return null;
          final raw = utf8.decode(Uint8List.sublistView(data, pos, pos + n));
          pos += n;
          final v = (baseUrl.isNotEmpty && raw.isNotEmpty)
              ? (Uri.tryParse(baseUrl)?.resolve(raw).toString() ?? raw)
              : raw;
          if (v.trim().isNotEmpty) parts.add(v.trim());
        }
        if (pos != outLen) return null;
        final sep = join.isNotEmpty ? join : '\n';
        return ExtractNativeResult(text: parts.join(sep), matched: matched);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      _free(hp, hpCap);
      _free(rp, rpCap);
      if (op != ffi.nullptr && outLen > 0) _free(op, outLen);
      calloc.free(outLenPtr);
    }
  }
}

_ExtractCoreNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ExtractCoreNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ExtractC, _ExtractD>('han_extract_core'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

typedef DebugExtractOverride =
    ExtractNativeResult? Function({
      required String html,
      required String selector,
      required String attr,
      required List<String> strip,
      required bool all,
      required String join,
      required String baseUrl,
    });

/// 抽取核心原生入口。不可用或失败返回 null，调用方走 Dart 实现。
class ExtractCoreNative {
  ExtractCoreNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `extractFromHtml` 的装配 / 回落路径。
  static DebugExtractOverride? debugExtractOverride;

  static ExtractNativeResult? extract({
    required String html,
    required String selector,
    required String attr,
    required List<String> strip,
    required bool all,
    required String join,
    required String baseUrl,
  }) {
    final override = debugExtractOverride;
    if (override != null) {
      try {
        return override(
          html: html,
          selector: selector,
          attr: attr,
          strip: strip,
          all: all,
          join: join,
          baseUrl: baseUrl,
        );
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.extract(
        html: html,
        selector: selector,
        attr: attr,
        strip: strip,
        all: all,
        join: join,
        baseUrl: baseUrl,
      );
    } catch (_) {
      return null;
    }
  }
}