/// 文章正文抽取（`article_extractor.dart::extractArticle`）的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/article.rs` 的 `han_article_plan`，与规则
/// 引擎共用 htmlnorm + tl 解析。产出已排序候选容器的原始段落、标题、打分与
/// body 兜底；`_tidy` / `judgeArticle` / `dedupeHead` 仍在 Dart 完成。
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android、旧 so 缺符号、解析不支持、
/// 返回数据不合预期时一律返回 null，由原 `package:html` 实现回落。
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
  ffi.Pointer<ffi.Size>,
);
typedef _PlanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 一个候选容器的原始抽取结果（段落尚未 _tidy / judge）。
class ArticlePlanCandidate {
  const ArticlePlanCandidate({
    required this.raw,
    required this.score,
    required this.tag,
    required this.id,
    required this.className,
    required this.h1,
    required this.paragraphs,
  });

  final int raw;
  final double score;
  final String tag;
  final String id;
  final String className;
  final String h1;
  final List<String> paragraphs;
}

/// 原生文章抽取计划。
class ArticlePlanData {
  const ArticlePlanData({
    required this.docTitle,
    required this.candidates,
    required this.more,
    required this.bodyRaw,
    required this.bodyH1,
    required this.bodyParagraphs,
  });

  final String docTitle;
  final List<ArticlePlanCandidate> candidates;

  /// 是否还有更多未返回的候选容器（Dart 若需要继续尝试则整体回落）。
  final bool more;
  final int bodyRaw;
  final String bodyH1;
  final List<String> bodyParagraphs;
}

ArticlePlanData? _parseArticlePlan(String raw) {
  final f = raw.split('\u0000');
  if (f.length < 7 || f.last.isNotEmpty) return null;
  var i = 0;
  String take() {
    if (i >= f.length - 1) throw const FormatException('article plan: short');
    return f[i++];
  }

  int takeCount() {
    final v = int.tryParse(take());
    if (v == null || v < 0 || v > 100000) {
      throw const FormatException('article plan: bad count');
    }
    return v;
  }

  final docTitle = take();
  final moreRaw = take();
  if (moreRaw != '0' && moreRaw != '1') return null;
  final more = moreRaw == '1';
  final candCount = takeCount();
  if (candCount > 64) return null;
  final candidates = <ArticlePlanCandidate>[];
  for (var k = 0; k < candCount; k++) {
    final rawNum = takeCount();
    final score = double.tryParse(take());
    if (score == null || !score.isFinite) return null;
    final tag = take();
    final id = take();
    final className = take();
    final h1 = take();
    final paraCount = takeCount();
    if (paraCount > f.length - 1 - i) return null;
    final paras = <String>[];
    for (var j = 0; j < paraCount; j++) {
      paras.add(take());
    }
    candidates.add(
      ArticlePlanCandidate(
        raw: rawNum,
        score: score,
        tag: tag,
        id: id,
        className: className,
        h1: h1,
        paragraphs: paras,
      ),
    );
  }
  final bodyRaw = takeCount();
  final bodyH1 = take();
  final bodyParaCount = takeCount();
  if (bodyParaCount > f.length - 1 - i) return null;
  final bodyParas = <String>[];
  for (var j = 0; j < bodyParaCount; j++) {
    bodyParas.add(take());
  }
  if (i != f.length - 1) return null;
  return ArticlePlanData(
    docTitle: docTitle,
    candidates: candidates,
    more: more,
    bodyRaw: bodyRaw,
    bodyH1: bodyH1,
    bodyParagraphs: bodyParas,
  );
}

/// 紧凑二进制协议（little-endian）：
/// `str doc_title`、`u8 more`、`u32 cand_count`；每个候选 `u32 raw`、`f64 score`、
/// `str tag`、`str id`、`str class`、`str h1`、`u32 para_count + para_count × str`；
/// 最后 `u32 body_raw`、`str body_h1`、`u32 body_para_count + × str`；
/// 其中 `str = u32 字节长度 + UTF-8`。直接读 FFI 内存视图分段解码，不复制整块。
ArticlePlanData? _parseArticlePlanBin(Uint8List raw) {
  final len = raw.length;
  if (len < 5) return null;
  final bd = ByteData.sublistView(raw);
  var o = 0;
  int readU32() {
    if (o + 4 > len) throw const FormatException('article bin: short u32');
    final v = bd.getUint32(o, Endian.little);
    o += 4;
    return v;
  }

  String readStr() {
    final n = readU32();
    if (n > len - o) throw const FormatException('article bin: short str');
    final s = const Utf8Decoder().convert(raw, o, o + n);
    o += n;
    return s;
  }

  List<String> readStrs() {
    final count = readU32();
    if (count > 100000 || count > (len - o) ~/ 4) {
      throw const FormatException('article bin: bad count');
    }
    final out = <String>[];
    for (var j = 0; j < count; j++) {
      out.add(readStr());
    }
    return out;
  }

  try {
    final docTitle = readStr();
    if (o >= len) return null;
    final moreRaw = bd.getUint8(o++);
    if (moreRaw != 0 && moreRaw != 1) return null;
    final more = moreRaw == 1;
    final candCount = readU32();
    if (candCount > 64) return null;
    final candidates = <ArticlePlanCandidate>[];
    for (var k = 0; k < candCount; k++) {
      final rawNum = readU32();
      if (rawNum > 100000) return null;
      if (o + 8 > len) return null;
      final score = bd.getFloat64(o, Endian.little);
      o += 8;
      if (!score.isFinite) return null;
      final tag = readStr();
      final id = readStr();
      final className = readStr();
      final h1 = readStr();
      final paras = readStrs();
      candidates.add(
        ArticlePlanCandidate(
          raw: rawNum,
          score: score,
          tag: tag,
          id: id,
          className: className,
          h1: h1,
          paragraphs: paras,
        ),
      );
    }
    final bodyRaw = readU32();
    if (bodyRaw > 100000) return null;
    final bodyH1 = readStr();
    final bodyParas = readStrs();
    if (o != len) return null;
    return ArticlePlanData(
      docTitle: docTitle,
      candidates: candidates,
      more: more,
      bodyRaw: bodyRaw,
      bodyH1: bodyH1,
      bodyParagraphs: bodyParas,
    );
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

class _ArticleNativeLib {
  _ArticleNativeLib(this._alloc, this._free, this._plan, this._planBin);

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

  ArticlePlanData? plan(String html) {
    final hb = utf8.encode(html);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final lp = calloc<ffi.Size>(1);
    try {
      final bin = _planBin;
      final op = bin != null ? bin(hp, hb.length, lp) : _plan(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return null;
        if (bin != null) {
          return _parseArticlePlanBin(op.asTypedList(outLen));
        }
        final raw = utf8.decode(
          op.asTypedList(outLen),
          allowMalformed: false,
        );
        return _parseArticlePlan(raw);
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

_ArticleNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _PlanD? planBin;
    try {
      planBin = dylib.lookupFunction<_PlanC, _PlanD>('han_article_plan_bin');
    } catch (_) {
      planBin = null;
    }
    _lib = _ArticleNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_PlanC, _PlanD>('han_article_plan'),
      planBin,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 文章正文抽取原生计划。不可用或失败返回 null，调用方走原 DOM 实现。
class ArticleNative {
  ArticleNative._();

  /// 仅测试注入：绕过 Android 动态库，用给定计划验证 Dart 装配路径。
  static ArticlePlanData? Function(String html)? debugPlanOverride;

  /// 仅测试用：直接验证紧凑二进制输出解析与异常防护。
  static ArticlePlanData? debugParsePlanBinary(List<int> bytes) {
    final u = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    return _parseArticlePlanBin(u);
  }

  static ArticlePlanData? plan(String html) {
    final override = debugPlanOverride;
    if (override != null) {
      try {
        return override(html);
      } catch (_) {
        return null;
      }
    }
    if (!_ensureLoaded()) return null;
    try {
      return _lib!.plan(html);
    } catch (_) {
      return null;
    }
  }
}