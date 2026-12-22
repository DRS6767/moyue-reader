/// Go 站点适配器剩余主路径（aaa 搜索 / 17K 详情与目录 / 文库8 正文 /
/// 刺猬猫正文 / 布谷正文分页）的原生绑定（批 117）。
///
/// Rust 入口：`tool/hanmap_rs/src/go_extra.rs` 的 6 个导出，二进制布局见该文件头注释。
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺单个符号、输入非法、
/// 输出畸形时返回 null，由 Dart 原 DOM 实现回落。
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

typedef _SearchC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _SearchD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef AaatxtNativeHit = ({
  String id,
  String name,
  String author,
  String intro,
  String cover,
});
typedef N17kNativeDetail = ({String name, String intro, String cover});
typedef N17kNativeLink = ({String href, String name, String volume});

class Wenku8NativeItem {
  const Wenku8NativeItem({required this.isImage, required this.text});
  final bool isImage;
  final String text;
}

class BuguxsNativePage {
  const BuguxsNativePage({
    required this.hasBox,
    required this.lines,
    required this.nextRaw,
  });
  final bool hasBox;
  final List<String> lines;
  final String? nextRaw;
}

typedef N8NativePlan = ({String seed, String txtDir});

class N8ContentNativeItem {
  const N8ContentNativeItem({required this.isImage, required this.text});
  final bool isImage;
  final String text;
}

typedef SfacgWebTocNativeEntry = ({String cid, String name, String volume});

class SfacgWebPageNative {
  const SfacgWebPageNative({
    required this.pageTitle,
    required this.hasBox,
    required this.lines,
  });
  final String pageTitle;
  final bool hasBox;
  final List<String> lines;
}

class _BinReader {
  _BinReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int pos = 0;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw const FormatException('go_extra bin: short');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u32() {
    _need(4);
    final v = data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  String str() {
    final n = u32();
    _need(n);
    final s = utf8.decode(Uint8List.sublistView(bytes, pos, pos + n));
    pos += n;
    return s;
  }
}

List<AaatxtNativeHit>? _parseAaatxtBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    // 每条最少 5 个空字符串长度字段 = 20B。
    if (count > (bytes.length - r.pos) ~/ 20) return null;
    final out = <AaatxtNativeHit>[];
    for (var i = 0; i < count; i++) {
      out.add((
        id: r.str(),
        name: r.str(),
        author: r.str(),
        intro: r.str(),
        cover: r.str(),
      ));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

N17kNativeDetail? _parseN17kDetailBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final name = r.str();
    final intro = r.str();
    final cover = r.str();
    if (r.pos != bytes.length) return null;
    return (name: name, intro: intro, cover: cover);
  } catch (_) {
    return null;
  }
}

List<N17kNativeLink>? _parseN17kTocBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    if (count > (bytes.length - r.pos) ~/ 12) return null;
    final out = <N17kNativeLink>[];
    for (var i = 0; i < count; i++) {
      out.add((href: r.str(), name: r.str(), volume: r.str()));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

List<Wenku8NativeItem>? _parseWenku8Bytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    // 每项最少 1B 类型 + 4B 空串长度 = 5B。
    if (count > (bytes.length - r.pos) ~/ 5) return null;
    final out = <Wenku8NativeItem>[];
    for (var i = 0; i < count; i++) {
      final flag = r.u8();
      if (flag > 1) return null;
      out.add(Wenku8NativeItem(isImage: flag == 1, text: r.str()));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

List<String>? _parseCiweimaoBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    if (count > (bytes.length - r.pos) ~/ 4) return null;
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      out.add(r.str());
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

BuguxsNativePage? _parseBuguxsBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final hasBoxFlag = r.u8();
    if (hasBoxFlag > 1) return null;
    final hasBox = hasBoxFlag == 1;
    final count = r.u32();
    if (count > (bytes.length - r.pos) ~/ 4) return null;
    final lines = <String>[];
    for (var i = 0; i < count; i++) {
      lines.add(r.str());
    }
    final nextFlag = r.u8();
    if (nextFlag > 1) return null;
    final nextRaw = nextFlag == 1 ? r.str() : null;
    if (r.pos != bytes.length) return null;
    if (!hasBox && (lines.isNotEmpty || nextRaw != null)) return null;
    return BuguxsNativePage(
      hasBox: hasBox,
      lines: lines,
      nextRaw: nextRaw,
    );
  } catch (_) {
    return null;
  }
}

N8NativePlan? _parseN8PlanBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final seed = r.str();
    final txtDir = r.str();
    if (r.pos != bytes.length) return null;
    return (seed: seed, txtDir: txtDir);
  } catch (_) {
    return null;
  }
}

List<N8ContentNativeItem>? _parseN8ContentBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    // 每项最少 1B 类型 + 4B 空串长度 = 5B。
    if (count > (bytes.length - r.pos) ~/ 5) return null;
    final out = <N8ContentNativeItem>[];
    for (var i = 0; i < count; i++) {
      final flag = r.u8();
      if (flag > 1) return null;
      out.add(N8ContentNativeItem(isImage: flag == 1, text: r.str()));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

List<SfacgWebTocNativeEntry>? _parseSfacgWebTocBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final count = r.u32();
    // 每项最少 3 个空串长度字段 = 12B。
    if (count > (bytes.length - r.pos) ~/ 12) return null;
    final out = <SfacgWebTocNativeEntry>[];
    for (var i = 0; i < count; i++) {
      out.add((cid: r.str(), name: r.str(), volume: r.str()));
    }
    if (r.pos != bytes.length) return null;
    return out;
  } catch (_) {
    return null;
  }
}

SfacgWebPageNative? _parseSfacgWebPageBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final pageTitle = r.str();
    final hasBoxFlag = r.u8();
    if (hasBoxFlag > 1) return null;
    final hasBox = hasBoxFlag == 1;
    final count = r.u32();
    if (count > (bytes.length - r.pos) ~/ 4) return null;
    final lines = <String>[];
    for (var i = 0; i < count; i++) {
      lines.add(r.str());
    }
    if (r.pos != bytes.length) return null;
    if (!hasBox && lines.isNotEmpty) return null;
    return SfacgWebPageNative(
      pageTitle: pageTitle,
      hasBox: hasBox,
      lines: lines,
    );
  } catch (_) {
    return null;
  }
}

class _GoExtraNativeLib {
  _GoExtraNativeLib({
    required this.alloc,
    required this.free,
    required this.aaatxtSearch,
    required this.n17kDetail,
    required this.n17kToc,
    required this.wenku8Content,
    required this.ciweimaoContent,
    required this.buguxsPage,
    required this.n8Plan,
    required this.n8Content,
    required this.sfacgWebToc,
    required this.sfacgWebPage,
  });

  final _AllocD alloc;
  final _FreeD free;
  final _SearchD? aaatxtSearch;
  final _SearchD? n17kDetail;
  final _SearchD? n17kToc;
  final _SearchD? wenku8Content;
  final _SearchD? ciweimaoContent;
  final _SearchD? buguxsPage;
  final _SearchD? n8Plan;
  final _SearchD? n8Content;
  final _SearchD? sfacgWebToc;
  final _SearchD? sfacgWebPage;

  Uint8List? invoke(_SearchD? fn, String input) {
    if (fn == null) return null;
    final hb = utf8.encode(input);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = fn(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      free(hp, cap);
      if (op != ffi.nullptr) free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }
}

_GoExtraNativeLib? _lib;
bool _tried = false;

_SearchD? _lookupSearch(ffi.DynamicLibrary dylib, String name) {
  try {
    return dylib.lookupFunction<_SearchC, _SearchD>(name);
  } catch (_) {
    return null;
  }
}

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _GoExtraNativeLib(
      alloc: dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      free: dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      aaatxtSearch: _lookupSearch(dylib, 'han_aaatxt_search'),
      n17kDetail: _lookupSearch(dylib, 'han_n17k_detail'),
      n17kToc: _lookupSearch(dylib, 'han_n17k_toc'),
      wenku8Content: _lookupSearch(dylib, 'han_wenku8_content'),
      ciweimaoContent: _lookupSearch(dylib, 'han_ciweimao_content'),
      buguxsPage: _lookupSearch(dylib, 'han_buguxs_page'),
      n8Plan: _lookupSearch(dylib, 'han_n8_plan'),
      n8Content: _lookupSearch(dylib, 'han_n8_content'),
      sfacgWebToc: _lookupSearch(dylib, 'han_sfacg_web_toc'),
      sfacgWebPage: _lookupSearch(dylib, 'han_sfacg_web_page'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 批 117 Go 站点补充解析原生入口；不可用/单个符号缺失/失败均返回 null 回落 Dart。
class GoExtraNative {
  GoExtraNative._();

  static List<AaatxtNativeHit>? Function(String html)? debugAaatxtOverride;
  static N17kNativeDetail? Function(String html)? debugN17kDetailOverride;
  static List<N17kNativeLink>? Function(String html)? debugN17kTocOverride;
  static List<Wenku8NativeItem>? Function(String html)? debugWenku8Override;
  static List<String>? Function(String html)? debugCiweimaoOverride;
  static BuguxsNativePage? Function(String html)? debugBuguxsOverride;
  static N8NativePlan? Function(String html)? debugN8PlanOverride;
  static List<N8ContentNativeItem>? Function(String html)? debugN8ContentOverride;
  static List<SfacgWebTocNativeEntry>? Function(String html)?
      debugSfacgWebTocOverride;
  static SfacgWebPageNative? Function(String html)? debugSfacgWebPageOverride;

  static List<AaatxtNativeHit>? debugParseAaatxtBytes(Uint8List bytes) =>
      _parseAaatxtBytes(bytes);
  static N17kNativeDetail? debugParseN17kDetailBytes(Uint8List bytes) =>
      _parseN17kDetailBytes(bytes);
  static List<N17kNativeLink>? debugParseN17kTocBytes(Uint8List bytes) =>
      _parseN17kTocBytes(bytes);
  static List<Wenku8NativeItem>? debugParseWenku8Bytes(Uint8List bytes) =>
      _parseWenku8Bytes(bytes);
  static List<String>? debugParseCiweimaoBytes(Uint8List bytes) =>
      _parseCiweimaoBytes(bytes);
  static BuguxsNativePage? debugParseBuguxsBytes(Uint8List bytes) =>
      _parseBuguxsBytes(bytes);
  static N8NativePlan? debugParseN8PlanBytes(Uint8List bytes) =>
      _parseN8PlanBytes(bytes);
  static List<N8ContentNativeItem>? debugParseN8ContentBytes(Uint8List bytes) =>
      _parseN8ContentBytes(bytes);
  static List<SfacgWebTocNativeEntry>? debugParseSfacgWebTocBytes(
    Uint8List bytes,
  ) => _parseSfacgWebTocBytes(bytes);
  static SfacgWebPageNative? debugParseSfacgWebPageBytes(Uint8List bytes) =>
      _parseSfacgWebPageBytes(bytes);

  static List<AaatxtNativeHit>? aaatxtSearch(String html) {
    final ov = debugAaatxtOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.aaatxtSearch, html);
    return b == null ? null : _parseAaatxtBytes(b);
  }

  static N17kNativeDetail? n17kDetail(String html) {
    final ov = debugN17kDetailOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.n17kDetail, html);
    return b == null ? null : _parseN17kDetailBytes(b);
  }

  static List<N17kNativeLink>? n17kToc(String html) {
    final ov = debugN17kTocOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.n17kToc, html);
    return b == null ? null : _parseN17kTocBytes(b);
  }

  static List<Wenku8NativeItem>? wenku8Content(String html) {
    final ov = debugWenku8Override;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.wenku8Content, html);
    return b == null ? null : _parseWenku8Bytes(b);
  }

  static List<String>? ciweimaoContent(String html) {
    final ov = debugCiweimaoOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.ciweimaoContent, html);
    return b == null ? null : _parseCiweimaoBytes(b);
  }

  static BuguxsNativePage? buguxsPage(String html) {
    final ov = debugBuguxsOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.buguxsPage, html);
    return b == null ? null : _parseBuguxsBytes(b);
  }

  static N8NativePlan? n8Plan(String html) {
    final ov = debugN8PlanOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.n8Plan, html);
    return b == null ? null : _parseN8PlanBytes(b);
  }

  static List<N8ContentNativeItem>? n8Content(String html) {
    final ov = debugN8ContentOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.n8Content, html);
    return b == null ? null : _parseN8ContentBytes(b);
  }

  static List<SfacgWebTocNativeEntry>? sfacgWebToc(String html) {
    final ov = debugSfacgWebTocOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.sfacgWebToc, html);
    return b == null ? null : _parseSfacgWebTocBytes(b);
  }

  static SfacgWebPageNative? sfacgWebPage(String html) {
    final ov = debugSfacgWebPageOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final b = _lib!.invoke(_lib!.sfacgWebPage, html);
    return b == null ? null : _parseSfacgWebPageBytes(b);
  }
}