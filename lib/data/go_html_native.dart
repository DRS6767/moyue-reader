/// Go 站点适配器正文抽取的 Rust 原生绑定。
///
/// Rust 侧入口：`tool/hanmap_rs/src/go_extract.rs` 的 `han_go_extract`，
/// 与 `rule.rs` 共用 htmlnorm + tl 解析和 CSS 匹配器。仅在 Android 惰性
/// 加载 `libhanmap.so`；非 Android、旧 so 缺符号、解析不支持、返回数据
/// 不合预期时一律返回 null，由各站点原有 `package:html` 实现回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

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

/// 抽取模式：与 Rust 请求字段 0 对应。
enum GoExtractMode {
  /// 首个目标容器 `goTextClean(br).split('\n')`。
  containerLines('0'),

  /// 逐个匹配元素 `goTextClean(br)`（整块，内部可含换行）。
  elementsBlocks('1'),

  /// 逐个匹配元素 `goTextClean(br).split('\n')`。
  elementsLines('2');

  const GoExtractMode(this.code);
  final String code;
}

/// 原生抽取结果。
class GoExtractResult {
  const GoExtractResult({
    required this.items,
    required this.nextHref,
    required this.precheckHit,
  });

  final List<String> items;
  final String nextHref;
  final bool precheckHit;
}

/// 目录页单个 `<a>` 的原生抽取结果（字段语义与 Dart 端 `goAttr` /
/// `goTextClean` 一致：href/onclick 已 trim，text 已 goClean）。
class GoLink {
  const GoLink({
    required this.href,
    required this.onclick,
    required this.text,
    required this.klass,
  });

  final String href;
  final String onclick;
  final String text;
  final String klass;
}

/// 详情/搜索页单条查询。`op` 与 Rust `han_go_queries` 约定一致。
class GoQuery {
  const GoQuery(this.op, {this.selector = '', this.arg = ''});

  const GoQuery.firstText(String selector)
    : this('first_text', selector: selector);

  /// `goTextClean(e, br: true)`：`<br>` 保留换行再逐行清洗。
  const GoQuery.firstTextBr(String selector)
    : this('first_text_br', selector: selector);

  /// 首个匹配元素的原始后代文本（含 `<script>` 内部 rawtext，不折叠空白）。
  /// 用于 `script#__NEXT_DATA__` 等页面内嵌 JSON。
  const GoQuery.firstRawText(String selector)
    : this('first_raw_text', selector: selector);

  /// 对每个外层容器取首个内层匹配的文本；内层为空取外层自身。
  /// 找不到匹配也占一个空串，保证列表下标与容器一一对应。
  const GoQuery.allFirstText(String outer, String inner)
    : this('all_first_text', selector: outer, arg: inner);

  /// 对每个外层容器取首个内层匹配的属性；`inner` 为空取外层自身属性。
  const GoQuery.allFirstAttr(String outer, String inner, String attr)
    : this('all_first_attr', selector: outer, arg: '$inner\u001f$attr');

  /// 对每个外层容器按 `|` 分隔的内层选择器优先级链取首个存在节点的文本；
  /// 存在但文本为空不回退下一选择器，找不到给空串。
  const GoQuery.allFirstTextPriority(String outer, String innerChain)
    : this('all_first_text_priority', selector: outer, arg: innerChain);

  /// 对每个外层容器按 `|` 分隔的内层选择器优先级链取首个存在节点的属性
  /// trim 值；存在但属性缺失给空串，不回退下一选择器。
  const GoQuery.allFirstAttrPriority(
    String outer,
    String innerChain,
    String attr,
  ) : this(
        'all_first_attr_priority',
        selector: outer,
        arg: '$innerChain\u001f$attr',
      );

  /// 对每个外层容器取首个内层匹配的属性；容器内部找不到时回退到父容器内
  /// 首个匹配（对齐 `el.querySelector(inner) ?? el.parent?.querySelector(inner)`）。
  const GoQuery.allFirstNearAttr(String outer, String inner, String attr)
    : this('all_first_near_attr', selector: outer, arg: '$inner\u001f$attr');

  /// 对每个外层容器取内部首个 inner 匹配的 br 清洗文本（保留 `<br>` 换行），
  /// 找不到时给空串；结果按外层容器下标对齐。
  const GoQuery.allFirstTextBr(String outer, String inner)
    : this('all_first_text_br', selector: outer, arg: inner);

  /// 对每个外层容器，把其内部所有 inner 匹配的清洗文本用 `\u001f` 拼成一个值
  /// （没有匹配时为空串）；用于一个卡片里多条 p/li/a 需要按卡片对齐的场景。
  const GoQuery.allTextJoin(String outer, String inner)
    : this('all_text_join', selector: outer, arg: inner);

  /// 对每个外层容器，把其内部所有 inner 匹配的属性值用 `\u001f` 拼成一个值。
  const GoQuery.allAttrJoin(String outer, String inner, String attr)
    : this('all_attr_join', selector: outer, arg: '$inner\u001f$attr');

  /// 首个文本含 [marker] 的 [selector] 元素，其下一元素兄弟标签为 [tag] 时
  /// 返回该兄弟的清洗文本（对齐 `dt.nextElementSibling` 的 dd 读取）。
  const GoQuery.firstNextSiblingText(
    String selector,
    String marker,
    String tag,
  ) : this(
        'first_next_sibling_text',
        selector: selector,
        arg: '$marker\u001f$tag',
      );

  const GoQuery.firstAttr(String selector, String attr)
    : this('first_attr', selector: selector, arg: attr);

  const GoQuery.firstTextAttrPrefix(
    String selector,
    String attr,
    String prefix,
  ) : this(
        'first_text_attr_prefix',
        selector: selector,
        arg: '$attr\u001f$prefix',
      );

  const GoQuery.allText(String selector)
    : this('all_text', selector: selector);

  /// 逐个匹配元素取 `goTextClean(e, br: true)`（保留 `<br>` 换行）。
  const GoQuery.allTextBr(String selector)
    : this('all_text_br', selector: selector);

  /// 起点搜索页整卡抽取（Rust 内遍历锚点、认书 id、找卡片祖先并抽字段），
  /// 返回每行 US 分隔：id、name、author、intro、cover。
  /// 封面候选：对齐 `cover_tools.dart::coversInPage`（meta content 优先，
  /// 再按 img 自身/父级 class/id/alt 是否含 cover 等提示词收集，最多 12 条）。
  const GoQuery.coverCandidates() : this('cover_candidates');

  const GoQuery.qidianSearch() : this('qidian_search');

  const GoQuery.allAttr(String selector, String attr)
    : this('all_attr', selector: selector, arg: attr);

  /// 每个匹配元素按顺序找第一个存在的属性（空串也算存在），对齐
  /// `attr1 ?? attr2 ?? ''`；[attrs] 用 US（`\u001f`）分隔。
  const GoQuery.allAttrPresent(String selector, String attrs)
    : this('all_attr_present', selector: selector, arg: attrs);

  /// 属性存在（含空串）取属性值，否则取内部首个 [inner] 的清洗文本，
  /// 对齐 `attr ?? querySelector(inner)?.text ?? ''`。
  const GoQuery.allAttrOrText(String selector, String attr, String inner)
    : this('all_attr_or_text', selector: selector, arg: '$attr\u001f$inner');

  /// 内层元素存在（含空文本）取内层清洗文本，否则取外层自身，对齐
  /// `querySelector(inner) ?? outer` 后取文本。
  const GoQuery.allFirstTextSelf(String selector, String inner)
    : this('all_first_text_self', selector: selector, arg: inner);

  const GoQuery.meta(String property)
    : this('meta', arg: property);

  const GoQuery.metaName(String name)
    : this('meta_name', arg: name);

  final String op;
  final String selector;
  final String arg;
}

/// 解析 `han_go_queries` 输出：`status` / `count` / 每查询 `n` + n 个值。
List<List<String>>? decodeGoQueriesPayload(String raw) {
  final fields = raw.split('\u0000');
  if (fields.length < 3 || fields.last.isNotEmpty) return null;
  if (fields[0] != '0') return null;
  final count = int.tryParse(fields[1]);
  if (count == null || count < 0 || count > 4096) return null;
  final out = <List<String>>[];
  var i = 2;
  final end = fields.length - 1;
  while (i < end) {
    final n = int.tryParse(fields[i]);
    if (n == null || n < 0) return null;
    i++;
    if (i + n > end) return null;
    out.add(fields.sublist(i, i + n));
    i += n;
  }
  if (i != end || out.length != count) return null;
  return out;
}

/// 目录页结构化事件（`han_go_toc` 输出）：分卷更新或章节链接。
class GoTocLink {
  const GoTocLink({
    required this.href,
    required this.onclick,
    required this.text,
    required this.klass,
    required this.nameAttr,
    required this.firstInner,
    required this.containerText,
  });

  final String href;
  final String onclick;
  final String text;
  final String klass;
  final String nameAttr;
  final String firstInner;
  final String containerText;
}

class GoTocEvent {
  const GoTocEvent.volume(this.hasVolume, this.volume)
    : link = null;

  const GoTocEvent.link(this.link)
    : hasVolume = false,
      volume = '';

  final bool hasVolume;
  final String volume;
  final GoTocLink? link;

  bool get isVolume => link == null;
}

/// 目录页结构化抽取请求。字段语义与 Rust `han_go_toc` 一一对应。
class GoTocSpec {
  const GoTocSpec({
    this.events = false,
    this.scopeSelector = '',
    this.scopeFallbackRoot = false,
    this.containerSelector = '',
    this.containerPriority = false,
    this.containerRequiredAttr = '',
    this.containerParentId = '',
    this.containerExcludeClasses = const <String>[],
    this.containerSkipPrevClass = '',
    this.containerSkipPrevText = '',
    this.volumeSelector = '',
    this.headingSelector = '',
    this.linkSelector = 'a',
    this.linkFirstOnly = false,
    this.requireAncestorAnyClasses = const <String>[],
    this.excludeAncestorClasses = const <String>[],
    this.excludeLinkClassContains = const <String>[],
    this.linkNameAttr = '',
    this.linkTextSelector = '',
    this.collectContainerText = false,
  });

  final bool events;
  final String scopeSelector;
  final bool scopeFallbackRoot;
  final String containerSelector;
  final bool containerPriority;
  final String containerRequiredAttr;
  final String containerParentId;
  final List<String> containerExcludeClasses;
  final String containerSkipPrevClass;
  final String containerSkipPrevText;
  final String volumeSelector;
  final String headingSelector;
  final String linkSelector;
  final bool linkFirstOnly;
  final List<String> requireAncestorAnyClasses;
  final List<String> excludeAncestorClasses;
  final List<String> excludeLinkClassContains;
  final String linkNameAttr;
  final String linkTextSelector;
  final bool collectContainerText;
}

/// 解析 `han_go_toc` 输出：`status`("0") + V/L 事件序列。
List<GoTocEvent>? decodeGoTocPayload(String raw) {
  final fields = raw.split('\u0000');
  if (fields.length < 2 || fields.last.isNotEmpty) return null;
  if (fields[0] != '0') return null;
  final end = fields.length - 1;
  final out = <GoTocEvent>[];
  var i = 1;
  while (i < end) {
    final kind = fields[i];
    if (kind == 'V') {
      if (i + 3 > end) return null;
      final has = fields[i + 1];
      if (has != '0' && has != '1') return null;
      out.add(GoTocEvent.volume(has == '1', fields[i + 2]));
      i += 3;
    } else if (kind == 'L') {
      if (i + 8 > end) return null;
      out.add(
        GoTocEvent.link(
          GoTocLink(
            href: fields[i + 1],
            onclick: fields[i + 2],
            text: fields[i + 3],
            klass: fields[i + 4],
            nameAttr: fields[i + 5],
            firstInner: fields[i + 6],
            containerText: fields[i + 7],
          ),
        ),
      );
      i += 8;
    } else {
      return null;
    }
  }
  return out;
}

/// 解析 `han_go_links` 的 NUL 分隔输出（`status` + 每组 4 字段）。
/// 协议不符返回 null，调用方按旧 so / 解析失败回落原 DOM。
List<GoLink>? decodeGoLinksPayload(String raw) {
  final fields = raw.split('\u0000');
  if (fields.length < 2 || fields.last.isNotEmpty) return null;
  if (fields[0] != '0') return null;
  final body = fields.sublist(1, fields.length - 1);
  if (body.length % 4 != 0) return null;
  final out = <GoLink>[];
  for (var i = 0; i < body.length; i += 4) {
    out.add(
      GoLink(
        href: body[i],
        onclick: body[i + 1],
        text: body[i + 2],
        klass: body[i + 3],
      ),
    );
  }
  return out;
}

class _GoHtmlNativeLib {
  _GoHtmlNativeLib(
    this._alloc,
    this._free,
    this._extract,
    this._links,
    this._queries,
    this._toc,
  );

  final _AllocD _alloc;
  final _FreeD _free;
  final _ExtractD _extract;
  final _ExtractD? _links;
  final _ExtractD? _queries;
  final _ExtractD? _toc;

  ffi.Pointer<ffi.Uint8> _write(List<int> bytes) {
    final cap = bytes.isEmpty ? 1 : bytes.length;
    final p = _alloc(cap);
    if (p == ffi.nullptr) return ffi.nullptr;
    if (bytes.isNotEmpty) p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  GoExtractResult? extract(String html, String request) {
    final hb = utf8.encode(html);
    final rb = utf8.encode(request);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final rp = _write(rb);
    if (rp == ffi.nullptr) {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = _extract(hp, hb.length, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen == 0) return null;
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        final fields = raw.split('\u0000');
        if (fields.length < 3 || fields.last.isNotEmpty) return null;
        final status = fields[0];
        final nextHref = fields[1];
        final items = fields.sublist(2, fields.length - 1);
        if (status == '1') {
          return GoExtractResult(
            items: const <String>[],
            nextHref: '',
            precheckHit: true,
          );
        }
        if (status != '0') return null;
        return GoExtractResult(
          items: items,
          nextHref: nextHref,
          precheckHit: false,
        );
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }

  List<GoLink>? links(String html, String request) {
    final fn = _links;
    if (fn == null) return null;
    final hb = utf8.encode(html);
    final rb = utf8.encode(request);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final rp = _write(rb);
    if (rp == ffi.nullptr) {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(hp, hb.length, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 2) return null;
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        return decodeGoLinksPayload(raw);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }

  List<List<String>>? queries(String html, String request) {
    final fn = _queries;
    if (fn == null) return null;
    return _callList(html, request, fn);
  }

  List<GoTocEvent>? toc(String html, String request) {
    final fn = _toc;
    if (fn == null) return null;
    final hb = utf8.encode(html);
    final rb = utf8.encode(request);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final rp = _write(rb);
    if (rp == ffi.nullptr) {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(hp, hb.length, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 2) return null;
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        return decodeGoTocPayload(raw);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }

  List<List<String>>? _callList(String html, String request, _ExtractD fn) {
    final hb = utf8.encode(html);
    final rb = utf8.encode(request);
    final hp = _write(hb);
    if (hp == ffi.nullptr) return null;
    final rp = _write(rb);
    if (rp == ffi.nullptr) {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      return null;
    }
    final lp = calloc<ffi.Size>(1);
    try {
      final op = fn(hp, hb.length, rp, rb.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 2) return null;
        final raw = utf8.decode(op.asTypedList(outLen), allowMalformed: false);
        return decodeGoQueriesPayload(raw);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(hp, hb.isEmpty ? 1 : hb.length);
      _free(rp, rb.isEmpty ? 1 : rb.length);
      calloc.free(lp);
    }
  }
}

_GoHtmlNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _ExtractD? links;
    try {
      links = dylib.lookupFunction<_ExtractC, _ExtractD>('han_go_links');
    } catch (_) {
      // 旧 so 只有 han_go_extract：正文抽取照旧可用，链接抽取自动回落 DOM。
      links = null;
    }
    _ExtractD? queries;
    try {
      queries = dylib.lookupFunction<_ExtractC, _ExtractD>('han_go_queries');
    } catch (_) {
      // 旧 so 无批量查询：详情/搜索页自动回落原 DOM 实现。
      queries = null;
    }
    _ExtractD? toc;
    try {
      toc = dylib.lookupFunction<_ExtractC, _ExtractD>('han_go_toc');
    } catch (_) {
      // 旧 so 无目录结构化抽取：目录页自动回落原 DOM 实现。
      toc = null;
    }
    _lib = _GoHtmlNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ExtractC, _ExtractD>('han_go_extract'),
      links,
      queries,
      toc,
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// Go 站点正文/列表通用原生抽取。不可用或失败返回 null，调用方走原 DOM。
class GoHtmlNative {
  GoHtmlNative._();

  static String? _joinList(List<String> list) {
    if (list.isEmpty) return '';
    final sb = StringBuffer();
    for (var i = 0; i < list.length; i++) {
      final s = list[i];
      if (s.contains('\u0000') || s.contains(',')) return null;
      if (i > 0) sb.write(',');
      sb.write(s);
    }
    return sb.toString();
  }

  static GoExtractResult? extract(
    String html, {
    required GoExtractMode mode,
    String scopeSelector = '',
    String selector = '',
    bool br = false,
    bool scopeFallbackRoot = false,
    List<String> excludeClasses = const <String>[],
    List<String> excludeClassContains = const <String>[],
    List<String> requireAncestorClasses = const <String>[],
    List<String> requireAncestorTags = const <String>[],
    List<String> excludeAncestorClasses = const <String>[],
    String precheckOuterContains = '',
    String nextText = '',
    bool wrapFragment = false,
  }) {
    if (!_ensureLoaded()) return null;
    if (scopeSelector.contains('\u0000') ||
        selector.contains('\u0000') ||
        precheckOuterContains.contains('\u0000') ||
        nextText.contains('\u0000')) {
      return null;
    }
    final excludeClassesStr = _joinList(excludeClasses);
    final excludeContainsStr = _joinList(excludeClassContains);
    final reqAncClassesStr = _joinList(requireAncestorClasses);
    final reqAncTagsStr = _joinList(requireAncestorTags);
    final excludeAncClassesStr = _joinList(excludeAncestorClasses);
    if (excludeClassesStr == null ||
        excludeContainsStr == null ||
        reqAncClassesStr == null ||
        reqAncTagsStr == null ||
        excludeAncClassesStr == null) {
      return null;
    }
    final req = <String>[
      mode.code,
      scopeSelector,
      selector,
      br ? '1' : '0',
      scopeFallbackRoot ? '1' : '0',
      excludeClassesStr,
      excludeContainsStr,
      reqAncClassesStr,
      reqAncTagsStr,
      excludeAncClassesStr,
      precheckOuterContains,
      nextText,
      wrapFragment ? '1' : '0',
    ].join('\u0000');
    try {
      return _lib!.extract(html, req);
    } catch (_) {
      return null;
    }
  }

  /// 目录页链接批量抽取。不可用 / 旧 so / 解析失败返回 null，调用方走原 DOM。
  static List<GoLink>? links(
    String html, {
    String scopeSelector = '',
    List<String> requireAncestorClasses = const <String>[],
    List<String> excludeAncestorClasses = const <String>[],
    List<String> excludeLinkClassContains = const <String>[],
    bool scopeFallbackRoot = false,
  }) {
    if (!_ensureLoaded()) return null;
    if (scopeSelector.contains('\u0000')) return null;
    final reqAncStr = _joinList(requireAncestorClasses);
    final exclAncStr = _joinList(excludeAncestorClasses);
    final exclLinkStr = _joinList(excludeLinkClassContains);
    if (reqAncStr == null || exclAncStr == null || exclLinkStr == null) {
      return null;
    }
    final req = <String>[
      scopeSelector,
      reqAncStr,
      exclAncStr,
      exclLinkStr,
      scopeFallbackRoot ? '1' : '0',
    ].join('\u0000');
    try {
      return _lib!.links(html, req);
    } catch (_) {
      return null;
    }
  }

  /// 详情/搜索页批量字段查询。不可用 / 旧 so / 解析失败返回 null，回落 DOM。
  static List<List<String>>? query(String html, List<GoQuery> queries) {
    if (!_ensureLoaded()) return null;
    if (queries.isEmpty) return const <List<String>>[];
    if (queries.length > 4096) return null;
    final fields = <String>[queries.length.toString()];
    for (final q in queries) {
      if (q.op.contains('\u0000') ||
          q.selector.contains('\u0000') ||
          q.arg.contains('\u0000')) {
        return null;
      }
      fields
        ..add(q.op)
        ..add(q.selector)
        ..add(q.arg);
    }
    try {
      return _lib!.queries(html, fields.join('\u0000'));
    } catch (_) {
      return null;
    }
  }

  /// 目录页分卷 + 章节链接结构化抽取。不可用 / 旧 so / 解析失败返回 null，回落原 DOM。
  static List<GoTocEvent>? toc(String html, {required GoTocSpec spec}) {
    if (!_ensureLoaded()) return null;
    String joinBool(bool v) => v ? '1' : '0';
    final exClasses = _joinList(spec.containerExcludeClasses);
    final reqAnc = _joinList(spec.requireAncestorAnyClasses);
    final exAnc = _joinList(spec.excludeAncestorClasses);
    final exLink = _joinList(spec.excludeLinkClassContains);
    if (exClasses == null ||
        reqAnc == null ||
        exAnc == null ||
        exLink == null) {
      return null;
    }
    final fields = <String>[
      spec.events ? '1' : '0',
      spec.scopeSelector,
      joinBool(spec.scopeFallbackRoot),
      spec.containerSelector,
      joinBool(spec.containerPriority),
      spec.containerRequiredAttr,
      spec.containerParentId,
      exClasses,
      spec.containerSkipPrevClass,
      spec.containerSkipPrevText,
      spec.volumeSelector,
      spec.headingSelector,
      spec.linkSelector,
      joinBool(spec.linkFirstOnly),
      reqAnc,
      exAnc,
      exLink,
      spec.linkNameAttr,
      spec.linkTextSelector,
      joinBool(spec.collectContainerText),
    ];
    if (fields.any((f) => f.contains('\u0000'))) return null;
    try {
      return _lib!.toc(html, fields.join('\u0000'));
    } catch (_) {
      return null;
    }
  }
}