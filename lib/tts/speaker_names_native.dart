/// 「候选人名识别」的 Rust 原生绑定 + 自动降级。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。
///
/// **为什么值得**：`detectCast` 单章 77ms，全是 `_learnNames` 的 70 个正则全文
/// 扫描占的（其余判定链只占 ~8ms）。这一层搬进 Rust 后，同形状章节实测：
///
/// | 口径 | Dart `_learnNames` | Rust `learn_names` | 加速 |
/// |---|---|---|---|
/// | 单章 | 166ms | 2.47ms | **67×** |
/// | 300 章 | 49.9s | 0.74s | 67× |
///
/// 300 章宽样本 3053 个人名**逐条 + 顺序**一致（`verify_speaker.cjs`）。
///
/// **只搬这一层的理由**：`_learnNames` 输入纯文本、输出纯字符串列表，不含任何
/// 字符下标；后面的 `_speakerOf` 十二层判定链留在 Dart 一个字节不改，彻底规避
/// UTF-16 下标对齐风险。下游只用 `.keys` 遍历（分数值从不读），故只传名字。
///
/// 降级：非 Android / 加载失败 / 返回 null → [nativeLearnNames] 返回 null，
/// `_Scanner` 回落原 `_learnNames`。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _LearnC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // text, text_len
  ffi.Pointer<ffi.Size>, //           out_len
);
typedef _LearnD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _LearnNative {
  _LearnNative(this._alloc, this._free, this._learn);
  final _AllocD _alloc;
  final _FreeD _free;
  final _LearnD _learn;

  /// 返回人名列表（顺序与 Dart `_learnNames` 的 keys 一致）；
  /// native 不可用/入参非法时返回 null。
  List<String>? learn(String text) {
    final bytes = utf8.encode(text);
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final inPtr = _alloc(cap);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      if (bytes.isNotEmpty) inPtr.asTypedList(bytes.length).setAll(0, bytes);
      final op = _learn(inPtr, bytes.length, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen == 0) return const <String>[];
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: true);
        return raw.split('\n');
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(inPtr, cap);
      calloc.free(outLenPtr);
    }
  }
}

bool get speakerNativeReady => _lib != null;

_LearnNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _LearnNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_LearnC, _LearnD>('han_learn_names'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生候选人名识别。不可用时返回 null，由 `_Scanner` 回落原 `_learnNames`。
List<String>? nativeLearnNames(String text) {
  _ensureLoaded();
  if (_lib == null) return null;
  return _lib!.learn(text);
}
