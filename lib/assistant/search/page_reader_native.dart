/// 页面摘要（`page_reader.dart::digestHtml`）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/page_digest.rs` 的 `han_page_digest`，
/// 与规则引擎共用 htmlnorm + tl 解析。仅在 Android 惰性加载 `libhanmap.so`；
/// 非 Android、旧 so 缺符号、解析不支持、返回数据不合预期时一律返回 null，
/// 由 `digestHtml` 原来的 `package:html` 实现回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _DigestC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _DigestD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 原生抽取出的原始链接候选（未做绝对化/去重/截断）。
class PageDigestRawLink {
  const PageDigestRawLink({required this.href, required this.text});

  final String href;
  final String text;
}

/// 原生抽取出的表单字段。
class PageDigestRawField {
  const PageDigestRawField({required this.name, required this.value});

  final String name;
  final String value;
}

/// 原生抽取出的表单（action/method 尚未做绝对化与大小写转换）。
class PageDigestRawForm {
  const PageDigestRawForm({
    required this.action,
    required this.methodPresent,
    required this.methodRaw,
    required this.fields,
  });

  final String action;
  final bool methodPresent;
  final String methodRaw;
  final List<PageDigestRawField> fields;
}

/// 原生页面摘要结果（text 为完整清洗后文本，未做 maxChars 截断）。
class PageDigestRawData {
  const PageDigestRawData({
    required this.title,
    required this.charset,
    required this.text,
    required this.links,
    required this.forms,
  });

  final String title;
  final String charset;
  final String text;
  final List<PageDigestRawLink> links;
  final List<PageDigestRawForm> forms;
}

PageDigestRawData? _parsePageDigest(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 6 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() => f[i++];
  final title = take();
  final charset = take();
  final text = take();
  final linkCount = int.tryParse(take());
  if (linkCount == null || linkCount < 0) return null;
  if (linkCount > (f.length - 1 - i - 1) ~/ 2) return null;
  final links = <PageDigestRawLink>[];
  for (var k = 0; k < linkCount; k++) {
    final href = take();
    final label = take();
    links.add(PageDigestRawLink(href: href, text: label));
  }
  final formCount = int.tryParse(take());
  if (formCount == null || formCount < 0) return null;
  final forms = <PageDigestRawForm>[];
  for (var k = 0; k < formCount; k++) {
    if (f.length - 1 - i < 4) return null;
    final action = take();
    final methodPresentRaw = take();
    if (methodPresentRaw != '0' && methodPresentRaw != '1') return null;
    final methodRaw = take();
    final fieldCount = int.tryParse(take());
    if (fieldCount == null || fieldCount < 0) return null;
    if (fieldCount > (f.length - 1 - i) ~/ 2) return null;
    final fields = <PageDigestRawField>[];
    for (var j = 0; j < fieldCount; j++) {
      final name = take();
      final value = take();
      fields.add(PageDigestRawField(name: name, value: value));
    }
    forms.add(
      PageDigestRawForm(
        action: action,
        methodPresent: methodPresentRaw == '1',
        methodRaw: methodRaw,
        fields: fields,
      ),
    );
  }
  if (i != f.length - 1) return null;
  return PageDigestRawData(
    title: title,
    charset: charset,
    text: text,
    links: links,
    forms: forms,
  );
}

class _PageReaderNativeLib {
  _PageReaderNativeLib(this._alloc, this._free, this._digest);

  final _AllocD _alloc;
  final _FreeD _free;
  final _DigestD _digest;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  PageDigestRawData? digest(String html) {
    final hb = utf8.encode(html);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _digest(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return null;
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        return _parsePageDigest(raw);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      calloc.free(lp);
    }
  }
}

_PageReaderNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _PageReaderNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_DigestC, _DigestD>('han_page_digest'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 页面摘要原生抽取。不可用或失败返回 null，调用方走原 DOM 实现。
class PageReaderNative {
  PageReaderNative._();

  static PageDigestRawData? digest(String html) {
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.digest(html);
    } catch (_) {
      return null;
    }
  }
}