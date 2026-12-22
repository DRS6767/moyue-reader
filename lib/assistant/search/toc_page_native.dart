/// 目录页主路径（`toc_reader.readTocFull`）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/toc_page.rs` 的 `han_toc_page_plan_bin`
/// （旧 so 缺该符号时回落 `han_toc_page_plan`），与规则引擎共用 htmlnorm + tl
/// 解析，输出删除 `script/style/noscript/header/footer/nav` 后的全部 `<a href>`
/// （原始 href、后代文本、祖先元素 id 链）以及调用方简单 selector 的命中标记；
/// 分块 / 展开 / 排序仍在 Dart 完成。
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺符号、解析不支持、
/// 复杂 selector、返回数据不合预期时一律返回 null，由原 `package:html` 实现回落。
library;

import 'dart:convert' show utf8, Utf8Decoder;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _PlanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _PlanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 清理后目录页里的一条 `<a href>`。
class TocPlanAnchor {
  const TocPlanAnchor({
    required this.id,
    required this.href,
    required this.text,
    required this.inSelector,
    required this.ancestors,
  });

  /// 原生 DOM 节点 id（仅用于聚类 / 展开的身份标识）。
  final int id;

  /// 原始 href（实体已解码、未 trim）。
  final String href;

  /// 后代文本原文（已跳过被删标签子树，未折叠空白）。
  final String text;

  /// 是否被调用方 selector 圈中（等价于 `_anchors(...).toSet().contains(a)`）。
  final bool inSelector;

  /// 祖先元素 id 链：直接父元素 → 根元素，不含 #document。
  final List<int> ancestors;
}

/// 原生目录页计划。
class TocPagePlan {
  const TocPagePlan({
    required this.anchors,
    required this.bodyId,
    required this.htmlId,
  });

  final List<TocPlanAnchor> anchors;
  final int bodyId;
  final int htmlId;
}

List<int>? _parseIds(List<String> f, int from, int count) {
  final out = <int>[];
  for (var k = 0; k < count; k++) {
    final v = int.tryParse(f[from + k]);
    if (v == null || v <= 0 || v > 0xFFFFFFFF) return null;
    out.add(v);
  }
  return out;
}

TocPagePlan? _parseTocPagePlan(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 4 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() {
    if (i >= f.length - 1) throw const FormatException('toc plan: short');
    return f[i++];
  }

  int takeCount() {
    final v = int.tryParse(take());
    if (v == null || v < 0 || v > 100000) {
      throw const FormatException('toc plan: bad count');
    }
    return v;
  }

  try {
    final anchorCount = takeCount();
    if (anchorCount > 100000) return null;
    final anchors = <TocPlanAnchor>[];
    for (var k = 0; k < anchorCount; k++) {
      final id = int.tryParse(take());
      if (id == null || id <= 0 || id > 0xFFFFFFFF) return null;
      final inSelRaw = take();
      if (inSelRaw != '0' && inSelRaw != '1') return null;
      final ancCount = takeCount();
      if (ancCount > 1024 || ancCount > f.length - 1 - i) return null;
      final anc = _parseIds(f, i, ancCount);
      if (anc == null) return null;
      i += ancCount;
      final href = take();
      final text = take();
      anchors.add(
        TocPlanAnchor(
          id: id,
          href: href,
          text: text,
          inSelector: inSelRaw == '1',
          ancestors: anc,
        ),
      );
    }
    final bodyId = int.tryParse(take());
    final htmlId = int.tryParse(take());
    if (bodyId == null || bodyId <= 0 || bodyId > 0xFFFFFFFF) return null;
    if (htmlId == null || htmlId <= 0 || htmlId > 0xFFFFFFFF) return null;
    if (i != f.length - 1) return null;
    return TocPagePlan(anchors: anchors, bodyId: bodyId, htmlId: htmlId);
  } on FormatException {
    return null;
  }
}

/// 紧凑二进制协议（little-endian u32）：`anchor_count`；每条 anchor：`id`,
/// `flags`(bit0=in_selector), `anc_count`, `anc_count × 祖先 id`,
/// `href_len + href UTF-8`, `text_len + text UTF-8`；最后 `body_id`, `html_id`。
/// 直接从 FFI 内存视图读数并按 `start/end` 解码 UTF-8，不复制整块输出。
TocPagePlan? _parseTocPagePlanBin(Uint8List raw) {
  final len = raw.length;
  if (len < 4) return null;
  final bd = ByteData.sublistView(raw);
  var o = 0;
  int readU32() {
    if (o + 4 > len) throw const FormatException('toc plan bin: short u32');
    final v = bd.getUint32(o, Endian.little);
    o += 4;
    return v;
  }

  String readStr() {
    final n = readU32();
    if (n > len - o) throw const FormatException('toc plan bin: short str');
    final s = const Utf8Decoder().convert(raw, o, o + n);
    o += n;
    return s;
  }

  try {
    final count = readU32();
    if (count > 100000 || count > (len - 4) ~/ 20) return null;
    final anchors = <TocPlanAnchor>[];
    for (var k = 0; k < count; k++) {
      final id = readU32();
      if (id == 0) return null;
      final flags = readU32();
      if ((flags & ~1) != 0) return null;
      final ac = readU32();
      if (ac > 1024 || ac > (len - o) ~/ 4) return null;
      final anc = List<int>.filled(ac, 0);
      for (var j = 0; j < ac; j++) {
        final p = readU32();
        if (p == 0) return null;
        anc[j] = p;
      }
      final href = readStr();
      final text = readStr();
      anchors.add(
        TocPlanAnchor(
          id: id,
          href: href,
          text: text,
          inSelector: (flags & 1) == 1,
          ancestors: anc,
        ),
      );
    }
    final bodyId = readU32();
    final htmlId = readU32();
    if (bodyId == 0 || htmlId == 0 || o != len) return null;
    return TocPagePlan(anchors: anchors, bodyId: bodyId, htmlId: htmlId);
  } on FormatException {
    return null;
  }
}

class _TocPageNativeLib {
  _TocPageNativeLib(this._alloc, this._free, this._plan, this._planBin);

  final _AllocD _alloc;
  final _FreeD _free;
  final _PlanD _plan;
  final _PlanD? _planBin;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  TocPagePlan? plan(String html, String selector) {
    final hb = utf8.encode(html);
    final sb = utf8.encode(selector);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final sp = _write(sb);
    if (sp == ffi.nullptr) {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final bin = _planBin;
      final op = bin != null
          ? bin(hp, hb.length, sp, sb.length, lp)
          : _plan(hp, hb.length, sp, sb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return null;
        final view = op.asTypedList(outLen);
        if (bin != null) return _parseTocPagePlanBin(view);
        final raw = utf8.decode(view, allowMalformed: false);
        return _parseTocPagePlan(raw);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      _free(sp, sb.isEmpty ? 1 : sb.length);
      calloc.free(lp);
    }
  }
}

_TocPageNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    final plan = dylib.lookupFunction<_PlanC, _PlanD>('han_toc_page_plan');
    _PlanD? planBin;
    try {
      planBin = dylib.lookupFunction<_PlanC, _PlanD>('han_toc_page_plan_bin');
    } catch (_) {
      planBin = null;
    }
    _lib = _TocPageNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      plan,
      planBin,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 目录页主路径原生计划。不可用或失败返回 null，调用方走原 DOM 实现。
class TocPageNative {
  TocPageNative._();

  /// 仅测试注入：绕过 Android 动态库，用给定计划验证 Dart 装配路径。
  static TocPagePlan? Function(String html, String selector)?
  debugPlanOverride;

  /// 仅测试用：直接验证紧凑二进制输出解析与异常防护。
  static TocPagePlan? debugParsePlanBinary(List<int> bytes) {
    try {
      return _parseTocPagePlanBin(
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      );
    } catch (_) {
      return null;
    }
  }

  static TocPagePlan? plan(String html, String selector) {
    final override = debugPlanOverride;
    if (override != null) {
      try {
        return override(html, selector);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.plan(html, selector);
    } catch (_) {
      return null;
    }
  }
}