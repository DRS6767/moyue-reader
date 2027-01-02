/// AI 助手 · 工具集热补丁
///
/// 【为什么要有这个】
/// 工具集是编译进安装包的：AI 想给某个工具换一句更准的说明、临时停用一个
/// 老出错的工具、或者把「查这个站的搜索接口」封装成一个自己的工具 —— 都
/// 得改代码重新发包。可这些恰好是**用着用着才发现**的事，等一次发版要几天。
///
/// 所以这里开一个口子：AI 可以在运行时对工具集打补丁（`tool_patch` 工具），
/// 补丁存在 `<files>/assistant/tool_patches.json`，**下一次请求就生效**。
/// 用户在设置页能看到每一条补丁、也能一键「恢复默认」全部清掉 —— 补丁是
/// 临时的，撤得干净，不会把安装包改坏。
///
/// 【五种补丁】
///   · `disable`  停用某个工具（模型看不见它，也就不会调）
///   · `describe` 覆盖某个工具的说明（模型据此改变用法，实现不动）
///   · `schema`   覆盖某个工具的参数 schema（放宽/收紧参数）
///   · `http`     新建一个「打某个 HTTP 接口」的工具（真能执行）
///         —— 另有一个 **`extract` 变体**（下面详述）：同样是「抓一个 URL」，
///            但抓回来不是把整页 HTML 灌给模型，而是用 CSS 选择器把正文节点
///            抽出来、剃掉脚本/广告节点、再还给模型纯文本。这才是「AI 自己去
///            网页扒」真正需要的那颗子弹。
///   · `alias`    新建一个别名工具，转发到已有工具并预置参数
///
/// 【`extract` 变体 · 为什么并进 `http` 而不新开一种 kind】
/// 它和 `http` 是同一条执行链（填模板 → Net.get），只多两步「解析 + 抽取」。
/// 若新增一个 [ToolPatchKind] 枚举值，`agent.dart` 里穷举 `switch (p.kind)`
/// 会报 non-exhaustive —— 那不在本文件的改动范围。所以 `extract` 复用 `http`
/// 这个 kind，靠「有没有 selector / url_template」把它认出来：
///   · 落盘与工具参数里写 `"kind":"extract"`，读盘时映射回 [ToolPatchKind.http]
///     并置 `isExtract = true`（内部仍是 http 语义，不影响任何穷举 switch）；
///   · `toJson` 再写回 `"kind":"extract"`，设置页/调试时一眼看得出是抽取型。
/// 判据见 [ToolPatch.isExtract]。
///
/// 【刻意不做的两件事】
/// 1. 不改工具的执行代码 —— 那等于在运行时执行模型写的代码，风险与收益完全
///    不成比例。要新能力就拼 HTTP / 抽取 / 别名，够用且可审计。
/// 2. 不允许停用 `tool_patch` 自己 —— 否则 AI 一次手滑就把自己锁死，只能等
///    用户去设置页救它。这一条是自保，不是限制自由度。
library;

import '../../core/recent_deletes.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import '../../data/net.dart';
import 'extract_core.dart' show extractFromHtml, selectorSyntaxProblem;
import 'tool.dart';

/// 把抽取核心（`ExtractOutcome` / `extractFromHtml`）一并对外暴露 —— 它们定义在
/// 纯 Dart 的 `extract_core.dart`（本文件 import `flutter/foundation`，会把
/// `dart:ui` 拉进来，命令行脚本加载不了它；那样 App 与 `tool/*.dart` 端到端脚本
/// 就没法共用同一份抽取代码）。这里 re-export，对外 API 保持不变。
export 'extract_core.dart' show ExtractOutcome, extractFromHtml;

/// 补丁类型。[wire] 是落盘与工具参数里用的字面量。
enum ToolPatchKind {
  disable('disable', '停用'),
  describe('describe', '改说明'),
  schema('schema', '改参数'),
  http('http', 'HTTP 工具'),
  alias('alias', '别名工具');

  const ToolPatchKind(this.wire, this.label);
  final String wire;
  final String label;

  static ToolPatchKind? parse(String? s) {
    final v = (s ?? '').trim().toLowerCase();
    for (final k in values) {
      if (k.wire == v || k.label == v) return k;
    }
    return null;
  }
}

/// 一条补丁。全部字段都可空 —— 按 [kind] 取用其中一部分。
class ToolPatch {
  const ToolPatch({
    required this.id,
    required this.kind,
    this.target = '',
    this.name = '',
    this.description = '',
    this.schema,
    this.method = 'GET',
    this.url = '',
    this.body = '',
    this.headers = const {},
    this.preset = const {},
    this.isExtract = false,
    this.selector = '',
    this.attr = 'text',
    this.strip = const <String>[],
    this.all = false,
    this.join = '',
    this.createdBy = 'ai',
    this.at = 0,
  });

  /// 稳定标识。用户/AI 删某一条时用它，比「按名字删」精确（同名可能被覆盖过多轮）。
  final String id;

  final ToolPatchKind kind;

  /// 目标工具名（disable / describe / schema / alias 用）。
  final String target;

  /// 新工具名（http / alias 用）。
  final String name;

  /// 覆盖的说明，或新工具的说明。
  final String description;

  /// 覆盖的参数 schema，或新工具的参数 schema。
  final Map<String, dynamic>? schema;

  /// HTTP 方法（GET / POST）。
  final String method;

  /// URL 模板，`{参数名}` 会被替换（值做 URL 编码）。
  final String url;

  /// POST 体模板，`{参数名}` 原样替换。空则用表单编码全部参数。
  final String body;

  final Map<String, String> headers;

  /// 预置参数（alias：合并进调用参数；http：参与模板替换）。
  final Map<String, dynamic> preset;

  /// 是否为 `extract` 抽取型工具（内部仍是 [ToolPatchKind.http] 语义）。
  ///
  /// 判断独立成字段而不是「selector 非空就算」：一个纯 http 工具也允许顺手
  /// 指定 selector 做后处理，两者不该互相污染。从 JSON 读入时由 `kind` 决定，
  /// 由 `applyToolPatches` 构造时直接给定。
  final bool isExtract;

  /// `extract`：CSS 选择器（抓哪一块）。空 = 取整页（一般都用不到）。
  final String selector;

  /// `extract`：抽什么 —— `text`（纯文本，默认）/ `html`（内部 HTML）/
  /// `href`（第一个匹配节点的 href）/ `src`（第一个匹配节点的 src）。
  final String attr;

  /// `extract`：抽取前先删掉的节点选择器（`script` / `style` / `.ad` …）。
  final List<String> strip;

  /// `extract`：true = 抽**所有**匹配节点并逐个按 [join] 拼接（目录页一次
  /// 拿到整串章节链接就靠它）；false = 只取第一个匹配。
  final bool all;

  /// `extract`：多节点拼接用的分隔符（如目录链接用 `\n`）。
  final String join;

  /// 'ai' 或 'user'。界面据此标注来源。
  final String createdBy;

  /// 创建时间（毫秒），界面显示「几分钟前」用。
  final int at;

  String get title => switch (kind) {
    ToolPatchKind.disable => target,
    ToolPatchKind.describe => target,
    ToolPatchKind.schema => target,
    ToolPatchKind.http => name,
    ToolPatchKind.alias => '$name → $target',
  };

  /// 一行摘要：设置页每条的副标题。
  String get summary {
    final d = description.trim();
    switch (kind) {
      case ToolPatchKind.disable:
        return '从工具列表里隐藏，模型不会再调用它';
      case ToolPatchKind.describe:
        return d.isEmpty ? '说明已清空（仍可调用）' : _clip(d, 60);
      case ToolPatchKind.schema:
        final keys = schema?['properties'];
        final n = keys is Map ? keys.length : 0;
        return n > 0
            ? '参数改成 $n 个：${keys.keys.take(4).join(' / ')}'
            : '参数 schema 已覆盖';
      case ToolPatchKind.http:
        if (isExtract) {
          final a = all ? '全部' : '首个';
          return '抽取型：${selector.isEmpty ? '（未设选择器）' : selector} → '
              '$attr（$a${join.isEmpty ? '' : '，接缝「$join」'}）';
        }
        return '${method.toUpperCase()} $url';
      case ToolPatchKind.alias:
        final n = preset.length;
        return n > 0 ? '转发到 $target，预置 $n 个参数' : '转发到 $target';
    }
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': isExtract ? 'extract' : kind.wire,
    'target': target,
    'name': name,
    'description': description,
    if (schema != null) 'schema': schema,
    'method': method,
    'url': url,
    'body': body,
    'headers': headers,
    'preset': preset,
    if (isExtract || selector.isNotEmpty) ...{
      'selector': selector,
      'attr': attr,
      'strip': strip,
      'all': all,
      'join': join,
    },
    'created_by': createdBy,
    'at': at,
  };

  static ToolPatch? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<Object?, Object?>();
    final id = (m['id'] ?? '').toString();
    // `extract` 不是独立 kind，走 http 语义；它只在 isExtract 上多一份真。
    final isExtract = (m['kind']?.toString().trim().toLowerCase() == 'extract');
    final kind = isExtract
        ? ToolPatchKind.http
        : ToolPatchKind.parse(m['kind']?.toString());
    if (id.isEmpty || kind == null) return null;
    final schema = m['schema'];
    final headers = m['headers'];
    final preset = m['preset'];
    final strip = m['strip'];
    return ToolPatch(
      id: id,
      kind: kind,
      target: (m['target'] ?? '').toString(),
      name: (m['name'] ?? '').toString(),
      description: (m['description'] ?? '').toString(),
      schema: schema is Map ? schema.cast<String, dynamic>() : null,
      method: (m['method'] ?? 'GET').toString(),
      url: (m['url'] ?? '').toString(),
      body: (m['body'] ?? '').toString(),
      headers: headers is Map
          ? {
              for (final e in headers.entries)
                if (e.key is String && e.value is String)
                  e.key.toString(): e.value.toString(),
            }
          : const {},
      preset: preset is Map ? preset.cast<String, dynamic>() : const {},
      isExtract: isExtract,
      selector: (m['selector'] ?? '').toString(),
      attr: (m['attr'] ?? 'text').toString(),
      strip: strip is List
          ? [for (final s in strip) s.toString()]
          : const <String>[],
      all: m['all'] is bool
          ? m['all'] as bool
          : (m['all']?.toString() == 'true'),
      join: (m['join'] ?? '').toString(),
      createdBy: (m['created_by'] ?? 'ai').toString(),
      at: m['at'] is int ? m['at'] as int : 0,
    );
  }
}

/// 工具函数的命名规则：与 OpenAI function name 一致。
final RegExp _nameOk = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');

/// 参数 schema 的最小合法性：必须是 `{type: object, properties: {...}}`。
String? _schemaProblem(Map<String, dynamic>? s) {
  if (s == null) return '参数 schema 不能为空';
  final type = s['type'];
  if (type != null && type != 'object') return 'schema 的 type 只能是 object';
  final props = s['properties'];
  if (props != null && props is! Map) return 'schema.properties 必须是对象';
  return null;
}

/// 校验一条补丁在给定工具集下是否说得通。返回 null = 通过。
///
/// [known] 是**当前生效**的工具名（含之前已打的补丁新建的）。
String? validatePatch(ToolPatch p, Set<String> known) {
  switch (p.kind) {
    case ToolPatchKind.disable:
      if (p.target.isEmpty) return '停用哪个工具？要传 tool';
      if (!known.contains(p.target)) return '没有叫 ${p.target} 的工具';
      if (p.target == 'tool_patch') return 'tool_patch 不能停用 —— 停了就没人能撤销补丁了';
      return null;
    case ToolPatchKind.describe:
      if (p.target.isEmpty) return '改哪个工具的说明？要传 tool';
      if (!known.contains(p.target)) return '没有叫 ${p.target} 的工具';
      return null;
    case ToolPatchKind.schema:
      if (p.target.isEmpty) return '改哪个工具的参数？要传 tool';
      if (!known.contains(p.target)) return '没有叫 ${p.target} 的工具';
      return _schemaProblem(p.schema);
    case ToolPatchKind.http:
      if (!_nameOk.hasMatch(p.name)) return '工具名只能用字母数字下划线，1~64 字符：${p.name}';
      if (known.contains(p.name)) return '已经有一个叫 ${p.name} 的工具了，换个名字';
      if (!p.url.startsWith('http://') && !p.url.startsWith('https://')) {
        return 'url 必须以 http:// 或 https:// 开头';
      }
      final m = p.method.toUpperCase();
      if (m != 'GET' && m != 'POST') return 'method 只支持 GET / POST';
      if (p.isExtract) {
        if (p.selector.trim().isEmpty) {
          return '抽取型工具（extract）必须给 selector（CSS 选择器，比如 .content / #chaptercontent / div#nr1）';
        }
        if (selectorSyntaxProblem(p.selector) case final s?) return s;
        const okAttr = {'text', 'html', 'href', 'src'};
        if (!okAttr.contains(p.attr.trim().toLowerCase())) {
          return 'attr 只能是 text / html / href / src，收到「${p.attr}」';
        }
      }
      return _schemaProblem(p.schema);
    case ToolPatchKind.alias:
      if (!_nameOk.hasMatch(p.name)) return '工具名只能用字母数字下划线，1~64 字符：${p.name}';
      if (known.contains(p.name)) return '已经有一个叫 ${p.name} 的工具了，换个名字';
      if (!known.contains(p.target)) return '没有叫 ${p.target} 的工具可以转发';
      if (p.target == p.name) return '别名不能指向自己';
      return null;
  }
}

/// 应用结果：最终工具集 + 被跳过的补丁说明。
class ToolPatchApply {
  const ToolPatchApply(this.tools, this.notes);

  /// 落盘顺序就是生效顺序，同名后者覆盖前者。
  final List<Tool> tools;

  /// 人话说明（哪条补丁因为什么没生效）。设置页与工具返回都用它。
  final List<String> notes;

  Tool? byName(String name) {
    for (final t in tools) {
      if (t.name == name) return t;
    }
    return null;
  }
}

/// 把补丁表应用到基础工具集上。
///
/// 纯函数（除了 http 工具的具体执行），可以单独测：给一份工具表和几条补丁，
/// 断言最终工具名、说明、schema。
ToolPatchApply applyToolPatches(List<Tool> base, List<ToolPatch> patches) {
  final tools = <Tool>[...base];
  final notes = <String>[];

  void put(Tool t) {
    final i = tools.indexWhere((x) => x.name == t.name);
    if (i >= 0) {
      tools[i] = t;
    } else {
      tools.add(t);
    }
  }

  Tool? pick(String name) {
    for (final t in tools) {
      if (t.name == name) return t;
    }
    return null;
  }

  for (final p in patches) {
    switch (p.kind) {
      case ToolPatchKind.disable:
        if (p.target == 'tool_patch') {
          notes.add('跳过「停用 tool_patch」：它是撤销补丁的入口，不能停');
          continue;
        }
        final t = pick(p.target);
        if (t == null) {
          notes.add('「停用 ${p.target}」没生效：没有这个工具');
          continue;
        }
        tools.remove(t);
      case ToolPatchKind.describe:
        final t = pick(p.target);
        if (t == null) {
          notes.add('「改 ${p.target} 的说明」没生效：没有这个工具');
          continue;
        }
        put(_PatchedTool(t, description: p.description));
      case ToolPatchKind.schema:
        final t = pick(p.target);
        if (t == null) {
          notes.add('「改 ${p.target} 的参数」没生效：没有这个工具');
          continue;
        }
        if (p.schema == null) {
          notes.add('「改 ${p.target} 的参数」没生效：schema 为空');
          continue;
        }
        put(_PatchedTool(t, schema: p.schema));
      case ToolPatchKind.alias:
        final t = pick(p.target);
        if (t == null) {
          notes.add('「别名 ${p.name}」没生效：找不到 ${p.target}');
          continue;
        }
        if (t.name == p.name) {
          notes.add('「别名 ${p.name}」没生效：不能指向自己');
          continue;
        }
        put(_AliasTool(p, t));
      case ToolPatchKind.http:
        if (p.url.isEmpty) {
          notes.add('「${p.isExtract ? '抽取' : 'HTTP'}工具 ${p.name}」没生效：url 为空');
          continue;
        }
        if (p.isExtract) {
          if (p.selector.trim().isEmpty) {
            notes.add('「抽取工具 ${p.name}」没生效：selector 为空');
            continue;
          }
          put(_ExtractTool(p));
        } else {
          put(_HttpTool(p));
        }
    }
  }

  return ToolPatchApply(tools, notes);
}

/// 只换了说明或 schema 的工具：执行完全交给原来那个。
class _PatchedTool extends Tool {
  _PatchedTool(this.base, {String? description, Map<String, dynamic>? schema})
    : _description = description,
      _schema = schema;

  final Tool base;
  final String? _description;
  final Map<String, dynamic>? _schema;

  @override
  String get name => base.name;
  @override
  String get description => _description ?? base.description;
  @override
  Map<String, dynamic> get parametersSchema => _schema ?? base.parametersSchema;
  @override
  bool get destructive => base.destructive;

  @override
  Future<OpResult> run(ToolArgs args) => base.run(args);
}

/// 别名工具：参数先铺预置值，再被模型传进来的值覆盖。
class _AliasTool extends Tool {
  _AliasTool(this.patch, this.target);

  final ToolPatch patch;
  final Tool target;

  @override
  String get name => patch.name;
  @override
  String get description =>
      patch.description.trim().isEmpty ? target.description : patch.description;
  @override
  Map<String, dynamic> get parametersSchema =>
      patch.schema ?? target.parametersSchema;

  @override
  Future<OpResult> run(ToolArgs args) => target.run(
    ToolArgs(
      {...patch.preset, ...args.raw},
      sessionId: args.sessionId,
      onProgress: args.onProgress,
    ),
  );
}

/// HTTP 工具：把一次 GET/POST 包成一个「函数」。返回体截断后交给模型。
///
/// 这一种是真正给 AI「添能力」而不是「改开关」：用户说「帮我查豆瓣这个搜索
/// 接口」，AI 可以把它注册成 `douban_search`，之后直接调用 —— 不用等发版。
class _HttpTool extends Tool {
  _HttpTool(this.patch);

  final ToolPatch patch;

  /// 返回给模型的正文上限。别把一整页 HTML 灌进上下文，几十 KB 就够烧掉一轮。
  static const int _maxBody = 8000;

  @override
  String get name => patch.name;
  @override
  String get description => patch.description;
  @override
  Map<String, dynamic> get parametersSchema =>
      patch.schema ??
      const {'type': 'object', 'properties': <String, dynamic>{}};

  @override
  Future<OpResult> run(ToolArgs args) async {
    final vars = <String, dynamic>{...patch.preset, ...args.raw};
    final url = renderUrlTemplate(patch.url, vars);
    final method = patch.method.toUpperCase();
    final body = patch.body.trim().isEmpty
        ? (method == 'POST' ? _formEncode(vars) : null)
        : renderRawTemplate(patch.body, vars);

    try {
      final res = await Net.get(
        url,
        method: method,
        body: body,
        headers: patch.headers,
        timeout: const Duration(seconds: 25),
      );
      final text = res.body;
      final shown = text.length > _maxBody
          ? '${text.substring(0, _maxBody)}\n…（共 ${text.length} 字，已截断）'
          : text;
      return OpResult.ok(
        res.status >= 400 ? '接口返回 HTTP ${res.status}：\n$shown' : shown,
        data: {'status': res.status, 'url': res.finalUrl, 'method': method},
      );
    } catch (e) {
      return OpResult.fail('请求 $url 失败：$e');
    }
  }

  static String _formEncode(Map<String, dynamic> vars) => vars.entries
      .map(
        (e) =>
            '${Uri.encodeQueryComponent(e.key)}='
            '${Uri.encodeQueryComponent('${e.value}')}',
      )
      .join('&');
}

/// 抽取型工具（`extract` 变体）：抓一个 URL，按 CSS 选择器把节点抽出来，
/// 剃掉指定节点，再返回纯文本 / 属性 —— **不把整页 HTML 灌给模型**。
///
/// 【这是「AI 自己造工具去网页扒」的核心】面对一个从没见过的站，AI 只要看得懂
/// 页面结构，就能写一条 `extract` 工具：
///   · `selector: 'div#nr1'` / `.content` / `#chaptercontent` 圈正文；
///   · `all + join` 圈目录里整串章节链接；
///   · `strip: ['script','style','.ad']` 先把噪声删掉。
/// 然后循环调用它一章章把整本书抽下来。它和 `_HttpTool` 共用同一层 `Net.get`
/// 网络栈（同样的 UA / GBK 解码 / 协议回退），只是多了「解析 + 抽取」两步。
class _ExtractTool extends Tool {
  _ExtractTool(this.patch);

  final ToolPatch patch;

  /// 返回给模型的正文上限。抽出来的正文比整页 HTML 小得多，但仍要截断，
  /// 免得一个超长章节把一轮上下文烧光。
  static const int _maxBody = 12000;

  @override
  String get name => patch.name;
  @override
  String get description => patch.description.trim().isEmpty
      ? '抓取 ${patch.url} 并按选择器 `${patch.selector}` 抽正文'
      : patch.description;
  @override
  Map<String, dynamic> get parametersSchema =>
      patch.schema ??
      const {'type': 'object', 'properties': <String, dynamic>{}};

  @override
  Future<OpResult> run(ToolArgs args) async {
    final vars = <String, dynamic>{...patch.preset, ...args.raw};
    final url = renderUrlTemplate(patch.url, vars);
    final method = patch.method.toUpperCase();
    final body = patch.body.trim().isEmpty
        ? (method == 'POST' ? _HttpTool._formEncode(vars) : null)
        : renderRawTemplate(patch.body, vars);

    try {
      final res = await Net.get(
        url,
        method: method,
        body: body,
        headers: patch.headers,
        timeout: const Duration(seconds: 25),
      );
      if (res.status >= 400) {
        return OpResult.fail(
          '抽取 $url 失败：接口返回 HTTP ${res.status}（可能被风控 / 需要登录 / 地址不对）。',
          data: {'status': res.status, 'url': res.finalUrl},
        );
      }
      final out = extractFromHtml(
        res.body,
        baseUrl: res.finalUrl.isEmpty ? url : res.finalUrl,
        selector: patch.selector,
        attr: patch.attr,
        strip: patch.strip,
        all: patch.all,
        join: patch.join,
      );
      final text = out.text;
      if (text.trim().isEmpty) {
        return OpResult.fail(
          '抓到页面了（HTTP ${res.status}），但选择器「${patch.selector}」一个节点都没匹配上。'
          '先用 web_fetch 看一下真实结构再改选择器。',
          data: {
            'status': res.status,
            'url': res.finalUrl,
            'selector': patch.selector,
            'matched': out.matched,
            'chars': 0,
          },
        );
      }
      final shown = text.length > _maxBody
          ? '${text.substring(0, _maxBody)}\n…（共 ${text.length} 字，已截断）'
          : text;
      return OpResult.ok(
        shown,
        data: {
          'status': res.status,
          'url': res.finalUrl,
          'selector': patch.selector,
          'attr': patch.attr,
          'matched': out.matched,
          'chars': text.length,
        },
      );
    } catch (e) {
      return OpResult.fail('抽取 $url 失败：$e');
    }
  }
}

/// `{key}` 换成 URL 编码后的值。没有值的占位符原样留着，便于一眼看出少传了什么。
///
/// 用 `encodeComponent`（空格 → `%20`）而不是 `encodeQueryComponent`（空格 → `+`）：
/// `+` 在 query 里表示空格是有歧义的老约定，很多 JSON 接口不认；`%20` 处处都认。
String renderUrlTemplate(String tpl, Map<String, dynamic> vars) =>
    tpl.replaceAllMapped(RegExp(r'\{([a-zA-Z0-9_]{1,40})\}'), (m) {
      final k = m.group(1)!;
      if (!vars.containsKey(k)) return m.group(0)!;
      return Uri.encodeComponent('${vars[k]}');
    });

/// `{key}` 换成原值（用于 JSON / 表单体）。
String renderRawTemplate(String tpl, Map<String, dynamic> vars) =>
    tpl.replaceAllMapped(RegExp(r'\{([a-zA-Z0-9_]{1,40})\}'), (m) {
      final k = m.group(1)!;
      if (!vars.containsKey(k)) return m.group(0)!;
      return '${vars[k]}';
    });

/// 补丁表：内存态 + 落盘。
///
/// 与 `AssistantPrefs` 分开存（`tool_patches.json`）：补丁是「可整体丢弃的东西」，
/// 单独一个文件意味着用户想彻底回收时只需删这一个文件，不会连带丢掉会话偏好。
class ToolPatchBook extends ChangeNotifier {
  ToolPatchBook._();
  static final ToolPatchBook instance = ToolPatchBook._();

  /// 测试用独立实例，不挂文件。
  @visibleForTesting
  factory ToolPatchBook.forTest() => ToolPatchBook._();

  File? _file;

  /// 最多留几条。30 条足够「调整十来个工具 + 加几个自建工具」，再多就是失控了。
  static const int maxPatches = 30;

  List<ToolPatch> _patches = const [];

  /// 每次变更 +1。agent 用它判断「工具集要不要重新解析」——
  /// 补丁改了但工具集没重建，模型看到的还是旧的（最气人的一种「改了没反应」）。
  int revision = 0;

  List<ToolPatch> get patches => List.unmodifiable(_patches);
  bool get isEmpty => _patches.isEmpty;
  int get length => _patches.length;

  Future<void> load(Directory baseDir) async {
    final dir = Directory('${baseDir.path}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    _file = File('${dir.path}/tool_patches.json');
    try {
      if (await _file!.exists()) {
        final raw = jsonDecode(await _file!.readAsString());
        final list = raw is Map ? raw['patches'] : raw;
        if (list is List) {
          _patches = [
            for (final e in list)
              if (ToolPatch.fromJson(e) case final p?) p,
          ];
        }
      }
    } catch (_) {
      // 文件坏了就当没有补丁：坏文件不该让工具集整体不可用。
    }
    revision++;
    notifyListeners();
  }

  /// 加一条。返回 null = 成功，否则是给人的失败原因。
  Future<String?> add(ToolPatch p, {Set<String> known = const {}}) async {
    final problem = validatePatch(p, known);
    if (problem != null) return problem;
    if (_patches.length >= maxPatches) {
      return '补丁太多了（上限 $maxPatches 条）。先删几条不用的再试。';
    }
    final next = [..._patches];
    // 同一个「目标 + 类型」只保留最新一条：反复改同一个工具的说明时，
    // 不该在列表里堆出十条历史版本。
    final sameKey = _identity(p);
    next.removeWhere((e) => _identity(e) == sameKey && e.id != p.id);
    next.add(p);
    _patches = next;
    revision++;
    notifyListeners();
    await _persist();
    return null;
  }

  void _remember(List<ToolPatch> old) {
    RecentDeletes.instance.record('工具补丁', () async {
      final next = [..._patches];
      for (final p in old) {
        if (!next.any((e) => e.id == p.id || _identity(e) == _identity(p))) next.add(p);
      }
      if (next.length > maxPatches) throw StateError('补丁数量已达上限');
      _patches = next;
      revision++;
      notifyListeners();
      await _persist();
    });
  }

  /// 按 id 删。返回是否真的删掉了。
  Future<bool> remove(String id) async {
    final removed = _patches.where((p) => p.id == id).toList();
    final before = _patches.length;
    _patches = [
      for (final p in _patches)
        if (p.id != id) p,
    ];
    if (_patches.length == before) return false;
    _remember(removed);
    revision++;
    notifyListeners();
    await _persist();
    return true;
  }

  /// 恢复默认：清空全部补丁。返回清掉了几条。
  Future<int> clear() async {
    final n = _patches.length;
    if (n == 0) return 0;
    _remember(_patches);
    _patches = const [];
    revision++;
    notifyListeners();
    await _persist();
    return n;
  }

  /// 补丁「是不是同一件事」。disable/describe/schema 看 target，http/alias 看 name。
  static String _identity(ToolPatch p) => switch (p.kind) {
    ToolPatchKind.disable ||
    ToolPatchKind.describe ||
    ToolPatchKind.schema => '${p.kind.wire}:${p.target}',
    ToolPatchKind.http || ToolPatchKind.alias => '${p.kind.wire}:${p.name}',
  };

  Future<void> _persist() async {
    // 补丁清空时把文件也删掉：留一个 [] 的文件在用户看来像「还在改」。
    try {
      final f = _file;
      if (f == null) return;
      if (_patches.isEmpty) {
        // 和写入共用同一条队列：连续增删补丁时不会出现删完又被上一笔写入复活。
        await atomicDelete(f);
        return;
      }
      await atomicWriteString(
        f,
        jsonEncode({
          'version': 1,
          'patches': [for (final p in _patches) p.toJson()],
        }),
      );
    } catch (_) {}
  }
}

String _clip(String s, int n) {
  final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return one.length <= n ? one : '${one.substring(0, n)}…';
}
