/// 正文抽取（HTML → 段落列表）的 Rust 原生绑定 + 自动降级。
///
/// 与其余 `*_native.dart` 共用 `libhanmap.so`，独立加载器。
///
/// **为什么值得**：`RuleEngine.parseContent` 是每章正文的必经之路，
/// 也是整条链上最大的单点。实测（同机、同口径、300 章 / 661K 字符 HTML）：
///
/// | 口径 | Dart | Rust | 加速 |
/// |---|---|---|---|
/// | cleanTag 空 | 598ms | 75.0ms | 7.98× |
/// | cleanTag 非空 | 897ms | 79.2ms | 11.33× |
/// | 800 章 cleanTag 空 | 1595ms | 181.0ms | 8.81× |
/// | 800 章 cleanTag 非空 | 2393ms | 204.6ms | 11.69× |
///
/// 单章 0.226ms vs Dart 1.994ms。18 样本 / 170 段严格比对全部一致
/// （`tool/hanmap_rs/verify_parse.cjs`）。
///
/// **为什么 Dart 那边 cleanTag 那么贵**：`package:html` 的
/// `querySelectorAll` 是纯 Dart 实现的 CSS 匹配，每个选择器都要遍历整棵树
/// 并沿线回溯祖先；Rust 侧 `tl` 的匹配器是预编译选择器树，且只走一遍。
///
/// **降级契约**（比其它 native 模块多一档）：
/// Rust 侧有些情形**主动拒绝**，返回 null 让 Dart 走原实现 —— 因为宁可慢，
/// 也不能给出和原实现不同的正文文本：
///   · cleanTag 里出现 `tl` 解析不了的选择器（伪类 `:first-child`、
///     `:not()`、`+`/`~` 兄弟组合子等）；
///   · cleanTxt 在 Dart 里能编译、但 Rust `regex` 不支持（lookaround
///     `(?=)`/`(?<=)`、反向引用 `\1`）；
///   · 用户自定义清洗规则同上。
///
/// 空正文是**合法结果**：返回空列表而不是 null，调用方不必区分。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ParseC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // html, html_len
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // clean_tag, tag_len
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // clean_txt, txt_len
  ffi.Int32, //                        txt_valid
  ffi.Pointer<ffi.Uint8>,
  ffi.Size, // user_rules (\n 分隔), rules_len
  ffi.Pointer<ffi.Size>, //            out_len
);
typedef _ParseD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

class _ParseNative {
  _ParseNative(this._alloc, this._free, this._parse);
  final _AllocD _alloc;
  final _FreeD _free;
  final _ParseD _parse;

  /// 返回段落列表；native 无法保证一致时返回 null。
  List<String>? parse(
    String html,
    String cleanTag,
    String cleanTxt,
    bool cleanTxtValid,
    List<String> userRules,
  ) {
    final htmlBytes = utf8.encode(html);
    // 空串也传 1 字节，避免 nullptr 被误判成「参数非法」而白跑一趟降级。
    final tagBytes = cleanTag.isEmpty ? null : utf8.encode(cleanTag);
    final txtBytes = cleanTxt.isEmpty ? null : utf8.encode(cleanTxt);
    final rulesBytes = userRules.isEmpty
        ? null
        : utf8.encode(userRules.join('\n'));

    final htmlPtr = _write(htmlBytes);
    if (htmlPtr == ffi.nullptr) return null;
    final tagPtr = tagBytes == null ? ffi.nullptr : _write(tagBytes);
    final txtPtr = txtBytes == null ? ffi.nullptr : _write(txtBytes);
    final rulesPtr = rulesBytes == null ? ffi.nullptr : _write(rulesBytes);
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      final op = _parse(
        htmlPtr,
        htmlBytes.length,
        tagPtr,
        tagBytes?.length ?? 0,
        txtPtr,
        txtBytes?.length ?? 0,
        cleanTxtValid ? 1 : 0,
        rulesPtr,
        rulesBytes?.length ?? 0,
        outLenPtr,
      );
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen == 0) return const <String>[];
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: true);
        // Rust 侧已按 `\n` 拼接；这里 split 出来的每段都是非空、已 trim 的。
        return raw.split('\n');
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } finally {
      _free(htmlPtr, htmlBytes.isEmpty ? 1 : htmlBytes.length);
      if (tagPtr != ffi.nullptr) {
        _free(tagPtr, tagBytes!.length);
      }
      if (txtPtr != ffi.nullptr) {
        _free(txtPtr, txtBytes!.length);
      }
      if (rulesPtr != ffi.nullptr) {
        _free(rulesPtr, rulesBytes!.length);
      }
      calloc.free(outLenPtr);
    }
  }

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(n);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }
}

bool get parseNativeReady => _lib != null;

_ParseNative? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _ParseNative(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ParseC, _ParseD>('han_parse_content'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生正文抽取。不可用 / 无法保证一致时返回 null，由调用方回落纯 Dart。
///
/// [cleanTxtValid] 必须传 **Dart 侧 cleanTxt 是否成功编译** 的结果：Rust
/// 不支持 lookaround 之类的语法，只有当 Dart 也用得上这条正则时才让 Rust 接，
/// 否则 Rust 会漏做清洗而给出更「脏」的正文。
List<String>? nativeParseContent(
  String html, {
  String cleanTag = '',
  String cleanTxt = '',
  bool cleanTxtValid = true,
  List<String> userRules = const <String>[],
}) {
  _ensureLoaded();
  if (_lib == null) return null;
  return _lib!.parse(html, cleanTag, cleanTxt, cleanTxtValid, userRules);
}
