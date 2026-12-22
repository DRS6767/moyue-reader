/// AI 助手 · 工具集热补丁工具（`tool_patch`）
///
/// 这是给 AI 用的「改自己工具集」的入口。用户可以不当它是功能，但 AI 遇到
/// 「这个工具老是失败 / 说明写得不清楚 / 我缺一个查接口的能力」时，不必等发版。
///
/// 能做的事（全部可撤销，用户在设置页一键恢复默认）：
///   · list     看现在有哪些工具、各自参数名、已经打了哪些补丁
///   · disable  停用某个工具（模型看不见也就不会调）
///   · enable   撤销对某个工具的停用
///   · describe 改某个工具的说明（改变模型怎么用它）
///   · schema   整份替换某个工具的参数 schema
///   · add_http 新建一个打 HTTP 接口的工具（真能执行）
///   · add_extract 新建一个「抓 URL + CSS 选择器抽正文」的工具（真能执行）
///   · add_alias 新建别名工具，转发到已有工具并预置参数
///   · remove   删掉一条补丁（按 id，或按工具名）
///   · reset    清空全部补丁 = 恢复默认
///
/// 生效时机：改完**下一次请求**就生效（agent 发现补丁版本变了会重建工具集），
/// 也就是本轮后面的工具调用就能用上，不用等用户再问一次。
library;

import 'dart:convert';

import '../tools/tool_patch.dart';
import 'tool.dart';

class ToolPatchTools {
  static List<Tool> all() => [_ToolPatchTool()];
}

class _ToolPatchTool extends Tool {
  @override
  String get name => 'tool_patch';

  @override
  String get description =>
      '临时改自己的工具集：停用某个工具、改它的说明或参数、或者新建一个工具。'
      '改动**立刻生效**、存在本地，用户在「AI 助手设置 → 工具扩展」里能看到并一键恢复默认。\n'
      '【什么时候该用】\n'
      '  · 同一类错误反复出现（某个工具的说明让模型老是用错参数）→ `describe` 写清怎么用；\n'
      '  · 某个工具在你这个场景里根本用不上、还占着上下文/容易误调 → `disable` 临时停掉；\n'
      '  · 用户明确说「以后都用这个站」→ `add_alias` 把带默认参数的调用包成一个好记的名字；\n'
      '  · 需要一个查接口的能力（用户给了 API、或者你发现某站有稳定的 JSON 接口）→ '
      '`add_http` 注册成工具，之后直接调用；\n'
      '  · **要去一个没见过的站扒正文（小说章节 / 文章）→ `add_extract`**：给 url 模板 + '
      'CSS 选择器 + attr（text/html/href/src），它就变成一条「抓这个地址、按选择器抽这块」'
      '的工具。配 `all:true` 还能一次抽整串章节链接。造好之后循环调用它，就能把整本书一章章'
      '扒下来 —— 这是「AI 自己造工具去网页扒」最直接的姿势。\n'
      '【自由度】说明、参数、增删都随你改，但有三条硬边界：\n'
      '  · 不能改工具的执行代码（只拼 HTTP / 抽取 / 转发别名）；\n'
      '  · 不能停用 `tool_patch` 自己；\n'
      '  · 最多 30 条补丁，同一个工具的同一种改动只留最新一条。\n'
      '【做完要说的】告诉用户你改了什么、为什么，并提一句「不合意可以在设置里恢复默认」。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'action': {
        'type': 'string',
        'enum': [
          'list',
          'disable',
          'enable',
          'describe',
          'schema',
          'add_http',
          'add_extract',
          'add_alias',
          'remove',
          'reset',
        ],
        'description':
            '要做的事。list=看现状；disable/enable=停用/恢复；describe=改说明；'
            'schema=换参数；add_http=新建接口工具；add_extract=新建抽取型工具'
            '（抓 URL + CSS 选择器抽正文）；add_alias=新建别名工具；'
            'remove=删一条补丁；reset=清空全部（恢复默认）',
      },
      'tool': {
        'type': 'string',
        'description':
            '目标工具名（disable / enable / describe / schema / add_alias 的源工具）',
      },
      'name': {
        'type': 'string',
        'description': '新工具名（add_http / add_alias），只能字母数字下划线',
      },
      'description': {
        'type': 'string',
        'description':
            'describe=新的工具说明；add_http / add_alias=新工具的说明（写清什么时候该调、参数含义）',
      },
      'parameters': {
        'type': 'object',
        'description':
            'schema / add_http / add_alias 用的完整参数 schema（`{type:"object", properties:{...}}`）。'
            '**是整份替换**，要保留原有参数就得把它们一起写上 —— 先 `action:"list"` 看现有参数名。',
      },
      'method': {
        'type': 'string',
        'enum': ['GET', 'POST'],
        'description': 'add_http 的请求方法，默认 GET',
      },
      'url': {
        'type': 'string',
        'description': 'add_http 的地址模板，`{参数名}` 会被替换成 URL 编码后的实参，如 `https://x.com/s?q={keyword}`',
      },
      'body': {
        'type': 'string',
        'description': 'add_http 的 POST 体模板（`{参数名}` 原样替换）。不给则把全部实参表单编码',
      },
      'headers': {
        'type': 'object',
        'description': 'add_http 的额外请求头，如 `{"Accept":"application/json"}`',
      },
      'preset': {
        'type': 'object',
        'description': 'add_alias 预置参数（如 `{"source":"github"}`）；add_http / add_extract 时也参与模板替换',
      },
      'selector': {
        'type': 'string',
        'description':
            'add_extract 必填：CSS 选择器，圈出要抽的节点。正文如 `.content` / `#chaptercontent` / '
            '`div#nr1`；目录里整串章节链接如 `#list a`（配 `all:true` + `attr:"href"`）。',
      },
      'attr': {
        'type': 'string',
        'enum': ['text', 'html', 'href', 'src'],
        'description':
            'add_extract 抽什么：text=纯文本（默认，自动剃广告）；html=节点内部 HTML；'
            'href=链接绝对地址；src=图片绝对地址。',
      },
      'strip': {
        'type': 'array',
        'items': {'type': 'string'},
        'description':
            'add_extract 可选：抽之前先删掉的节点选择器，如 `["script","style",".ad",".nav"]`。',
      },
      'all': {
        'type': 'boolean',
        'description':
            'add_extract 可选：true=抽所有匹配节点（目录页拿整串链接、或一次性抽多段），'
            'false=只抽第一个（单章正文）。默认 false。',
      },
      'join': {
        'type': 'string',
        'description': 'add_extract 可选：多个节点之间的分隔符（如目录链接用换行、链接用空格）。',
      },
      'id': {'type': 'string', 'description': 'remove 时指定要删的补丁 id（从 list 里取）'},
    },
    required: ['action'],
  );

  @override
  Future<OpResult> run(ToolArgs args) async {
    final action = (args.str('action') ?? '').trim().toLowerCase();
    if (action.isEmpty)
      return OpResult.fail('要做什么？传 action（list / disable / …）。');

    final book = ToolPatchBook.instance;

    switch (action) {
      case 'list':
        return OpResult.ok(_describeState(book, args.knownTools));

      case 'reset':
        final n = await book.clear();
        if (n == 0) return OpResult.ok('本来就没有补丁，工具集一直是默认状态。');
        return OpResult.ok(
          '已恢复默认：清掉 $n 条补丁，工具集回到安装包自带的样子。'
          '（本轮下一次请求就按默认工具集走）',
        );

      case 'remove':
        return _remove(book, args);

      case 'enable':
        return _enable(book, args);

      case 'disable':
      case 'describe':
      case 'schema':
      case 'add_http':
      case 'add_extract':
      case 'add_alias':
        return _add(book, args, action);

      default:
        return OpResult.fail(
          '不认识的 action「$action」。可用：list / disable / enable / describe / '
          'schema / add_http / add_extract / add_alias / remove / reset。',
        );
    }
  }

  // ---------------- 各动作 ----------------

  Future<OpResult> _add(
    ToolPatchBook book,
    ToolArgs args,
    String action,
  ) async {
    // 工具参数里叫 add_http / add_extract / add_alias（动词在前更好读），
    // 补丁类型叫 http / extract / alias。`extract` 不是独立 kind，内部走 http 语义。
    final isExtract = action == 'add_extract';
    final kind = isExtract
        ? ToolPatchKind.http
        : ToolPatchKind.parse(action.replaceFirst('add_', ''));
    if (kind == null) return OpResult.fail('不认识的 action「$action」。');

    final target = (args.str('tool') ?? '').trim();
    final name = (args.str('name') ?? '').trim();
    final desc = (args.str('description') ?? '').trim();
    final preset = _mapOf(args.raw['preset']);
    final headers = {
      for (final e in _mapOf(args.raw['headers']).entries) e.key: '${e.value}',
    };
    final selector = (args.str('selector') ?? '').trim();
    final attr = (args.str('attr') ?? 'text').trim().toLowerCase();
    final all = args.boolean('all') ?? false;
    final join = (args.str('join') ?? '').trim();
    final strip = _strList(args.raw['strip']);

    Map<String, dynamic>? schema = _mapOfOrNull(args.raw['parameters']);
    if (schema != null && schema['properties'] == null) {
      schema = {'type': 'object', 'properties': <String, dynamic>{}, ...schema};
    }

    // add_http / add_extract / add_alias 没给 schema 时给一个空对象：模型不传参数也能调，
    // 参数全靠 preset / URL 模板。
    if ((kind == ToolPatchKind.http || kind == ToolPatchKind.alias) &&
        schema == null) {
      schema = const {'type': 'object', 'properties': <String, dynamic>{}};
    }

    final patch = ToolPatch(
      id: _newId(),
      kind: kind,
      target: target,
      name: name,
      description: desc,
      schema: schema,
      method: (args.str('method') ?? 'GET').trim().toUpperCase(),
      url: (args.str('url') ?? '').trim(),
      body: (args.str('body') ?? '').trim(),
      headers: headers,
      preset: preset,
      isExtract: isExtract,
      selector: selector,
      attr: attr.isEmpty ? 'text' : attr,
      strip: strip,
      all: all,
      join: join,
      createdBy: 'ai',
      at: DateTime.now().millisecondsSinceEpoch,
    );

    if (kind == ToolPatchKind.describe && desc.isEmpty) {
      return OpResult.fail('改说明得给新说明。要「恢复原说明」请用 remove 删掉这条补丁。');
    }

    final known = args.knownTools ?? const <String>{};
    final problem = await book.add(patch, known: known);
    if (problem != null) return OpResult.fail(problem);

    final what = isExtract
        ? '新建了抽取型工具 `$name`（`$selector` → $attr）'
        : switch (kind) {
            ToolPatchKind.disable => '停用了 `$target`',
            ToolPatchKind.describe => '改了 `$target` 的说明',
            ToolPatchKind.schema => '换了 `$target` 的参数',
            ToolPatchKind.http => '新建了 HTTP 工具 `$name`',
            ToolPatchKind.alias => '新建了别名工具 `$name`（→ `$target`）',
          };
    return OpResult.ok(
      '$what。下一个请求就按新工具集走（本轮后面就能用上）。\n'
      '这是临时改动：用户在「AI 助手设置 → 工具扩展」里能看到，也能一键恢复默认；'
      '你也能随时用 `tool_patch` 的 remove 撤销。现在共 ${book.length} 条补丁。',
      data: {'patchId': patch.id, 'count': book.length},
    );
  }

  Future<OpResult> _remove(ToolPatchBook book, ToolArgs args) async {
    final id = (args.str('id') ?? '').trim();
    if (id.isNotEmpty) {
      final ok = await book.remove(id);
      if (!ok) return OpResult.fail('没有 id 为 $id 的补丁。先用 action:"list" 看一眼。');
      return OpResult.ok('已删掉补丁 $id。下一个请求生效。剩 ${book.length} 条。');
    }

    // 没给 id：按工具名删「跟它有关」的补丁。这是最常用的姿势 ——
    // 模型记得自己改了哪个工具，未必记得 id。
    final target = (args.str('tool') ?? '').trim();
    final name = (args.str('name') ?? '').trim();
    final key = target.isNotEmpty ? target : name;
    if (key.isEmpty) {
      return OpResult.fail('删哪一条？给 id（从 list 里取），或者给 tool / name。');
    }
    final hit = [
      for (final p in book.patches)
        if (p.target == key || p.name == key) p,
    ];
    if (hit.isEmpty) return OpResult.fail('没有跟「$key」有关的补丁。');
    for (final p in hit) {
      await book.remove(p.id);
    }
    return OpResult.ok(
      '删掉了 ${hit.length} 条跟「$key」有关的补丁，下一个请求生效。剩 ${book.length} 条。',
    );
  }

  Future<OpResult> _enable(ToolPatchBook book, ToolArgs args) async {
    final target = (args.str('tool') ?? '').trim();
    if (target.isEmpty) return OpResult.fail('要恢复哪个工具？传 tool。');
    final hit = [
      for (final p in book.patches)
        if (p.kind == ToolPatchKind.disable && p.target == target) p,
    ];
    if (hit.isEmpty) return OpResult.ok('`$target` 本来就没被停用。');
    for (final p in hit) {
      await book.remove(p.id);
    }
    return OpResult.ok('`$target` 已恢复，下一个请求它又会出现在工具列表里。');
  }

  // ---------------- list ----------------

  String _describeState(ToolPatchBook book, Set<String>? known) {
    final sb = StringBuffer();
    final names = (known ?? const <String>{}).toList()..sort();

    sb.writeln('【当前生效的工具】${names.isEmpty ? '（未提供）' : '共 ${names.length} 个'}');
    if (names.isNotEmpty) {
      // 一行塞太多个名字模型也数不清，按 6 个一行折。
      for (var i = 0; i < names.length; i += 6) {
        sb.writeln('  ${names.skip(i).take(6).join(' · ')}');
      }
    }

    if (book.isEmpty) {
      sb.writeln();
      sb.writeln('【补丁】没有。工具集就是安装包自带的默认状态。');
      sb.writeln('要改什么直接说：停用哪个人、给谁换说明、加什么接口工具。');
      return sb.toString();
    }

    sb.writeln();
    sb.writeln('【补丁】共 ${book.length} 条（用户可在设置页一键恢复默认）');
    for (final p in book.patches) {
      sb.writeln('  · [${p.kind.label}] ${p.title} — ${p.summary}（id ${p.id}）');
    }
    return sb.toString();
  }

  // ---------------- 小工具 ----------------

  static String _newId() =>
      'p${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  static Map<String, dynamic> _mapOf(Object? raw) {
    if (raw is Map) return raw.cast<String, dynamic>();
    if (raw is String && raw.trim().isNotEmpty) {
      // 模型偶尔把对象写成 JSON 字符串，宽容一点。
      final t = raw.trim();
      if (t.startsWith('{') && t.endsWith('}')) {
        try {
          final j = jsonDecode(t);
          if (j is Map) return j.cast<String, dynamic>();
        } catch (_) {}
      }
    }
    return const {};
  }

  static Map<String, dynamic>? _mapOfOrNull(Object? raw) {
    final m = _mapOf(raw);
    return m.isEmpty ? null : m;
  }

  /// 字符串列表（模型可能给数组，也可能给逗号分隔的字符串）。
  static List<String> _strList(Object? raw) {
    if (raw is List) {
      return [
        for (final e in raw)
          if ('$e'.trim().isNotEmpty) '$e'.trim(),
      ];
    }
    if (raw is String && raw.trim().isNotEmpty) {
      final t = raw.trim();
      if (t.startsWith('[') && t.endsWith(']')) {
        try {
          final j = jsonDecode(t);
          if (j is List) {
            return [
              for (final e in j)
                if ('$e'.trim().isNotEmpty) '$e'.trim(),
            ];
          }
        } catch (_) {}
      }
      return [
        for (final s in t.split(RegExp(r'[,，\s]+')))
          if (s.trim().isNotEmpty) s.trim(),
      ];
    }
    return const <String>[];
  }
}
