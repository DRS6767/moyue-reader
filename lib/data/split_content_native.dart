/// 人人书库正文切段（`RenrenApi.splitContent`）的 Rust 原生绑定 + 自动降级。
///
/// 与 `parse_native.dart` / `textdecode_native.dart` 共用 `libhanmap.so`，
/// 独立加载器（各自惰性打开一次，任一环节失败都回落纯 Dart）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/content_split.rs` 的 `han_split_content`
/// 与 `split_content`，逐字对齐 Dart VM / ECMAScript 口径（水印、网址、
/// UTF-16 码元上限、NBSP/全角空格、trim 空白集）。正确性见
/// `tool/bench_split_content_20261215` 的 golden 比对（Dart 原版输出写入
/// golden，Node 侧 Rust wasm 逐段严格比较）。
///
/// 用法（两选一）：
///   · 直接调用 `splitContent(raw)`：Android 上有 `libhanmap.so` 就走 native，
///     否则/拒绝时自动走 [splitContentDart]；
///   · 原有 `RenrenApi.splitContent` 可改成 `=> SplitContentNative.splitContent(raw)`，
///     行为不变，调用方无需再判空。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);
typedef _SplitC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _SplitD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _SplitNative {
  _SplitNative(this._alloc, this._free, this._split);
  final _AllocD _alloc;
  final _FreeD _free;
  final _SplitD _split;

  /// 返回段落列表；native 无法保证一致时返回 null（宿主走 Dart 兜底）。
  List<String>? split(String raw) {
    final inBytes = utf8.encode(raw);
    final inPtr = _write(inBytes);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final op = _split(inPtr, inBytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen == 0) return const <String>[];
        final joined = utf8.decode(op.asTypedList(outLen), allowMalformed: true);
        // Rust 侧已按 `\n` 拼接；每段非空且已 trim，不会含换行。
        return joined.split('\n');
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(inPtr, inBytes.isEmpty ? 1 : inBytes.length);
      calloc.free(outLenPtr);
    }
  }

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    // 空串也申请 1 字节：nullptr 会被 Rust 当成「参数非法 → 拒绝」。
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }
}

_SplitNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _SplitNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_SplitC, _SplitD>('han_split_content'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// native 是否可用（首次调用时惰性加载 `libhanmap.so`）。
bool get splitContentNativeReady {
  _ensureLoaded();
  return _lib != null;
}

/// 显式尝试 native：不可用 / 拒绝时返回 null，由调用方回落纯 Dart。
List<String>? nativeSplitContent(String raw) {
  _ensureLoaded();
  if (_lib == null) return null;
  return _lib!.split(raw);
}

/// 纯 Dart 原版实现（逐字照抄 `RenrenApi.splitContent`），作为 fallback 与基准基准线。
List<String> splitContentDart(String raw) {
  if (raw.trim().isEmpty) return const [];
  final text = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_kWatermark, '')
      .replaceAll(_kSiteUrl, '');
  final out = <String>[];
  for (final line in text.split('\n')) {
    final s = line.replaceAll('\u00a0', ' ').replaceAll('\u3000', '').trim();
    if (s.isEmpty) continue;
    out.add(s);
  }
  return out;
}

final RegExp _kWatermark = RegExp(r'[\w.\-]{0,32}小说网更新');
final RegExp _kSiteUrl = RegExp(
  r'(?:https?://|www\.)\S{2,40}',
  caseSensitive: false,
);

/// 与 `RenrenApi.splitContent` 同语义：原生可用则走 Rust，否则纯 Dart。
class SplitContentNative {
  const SplitContentNative._();

  /// 自动路由：Android + `libhanmap.so` 可用 → Rust；否则 → [splitContentDart]。
  static List<String> splitContent(String raw) {
    // 空白输入两边都返回 const []；Dart trim 只花一次短串扫描，省一次 FFI 往返。
    if (raw.trim().isEmpty) return const [];
    final n = nativeSplitContent(raw);
    return n ?? splitContentDart(raw);
  }

  /// 纯 Dart 基线（与 [splitContent] 同语义）。
  static List<String> splitContentDart(String raw) => _splitContentDart(raw);
}

List<String> _splitContentDart(String raw) => splitContentDart(raw);
