/// AI 助手 · 工具抽象
///
/// 每个工具 = 一个名字 + 一段给模型看的说明 + 一份 JSON Schema 参数描述 +
/// 一个本地执行函数。Schema 用**标准 JSON Schema**（与 MCP 的 inputSchema 同构），
/// 将来若接 MCP server，只需写一个 `McpToolAdapter implements Tool` 就能混进来。
library;

import 'dart:convert';

/// 工具执行结果。`message` 永远是**给用户看的一句话**，不塞 JSON。
class OpResult {
  final bool ok;
  final String message;

  /// 结构化数据（书单、书签列表等），UI 需要时可取值渲染卡片
  final Map<String, dynamic>? data;

  const OpResult({required this.ok, required this.message, this.data});

  const OpResult.ok(this.message, {this.data}) : ok = true;
  const OpResult.fail(this.message, {this.data}) : ok = false;

  Map<String, dynamic> toModelJson() => {
    'ok': ok,
    'message': message,
    if (data != null) 'data': data,
  };

  @override
  String toString() => message;
}

/// 一个可被 LLM 调用的工具。
abstract class Tool {
  /// 函数名（snake_case，OpenAI 要求 ^[a-zA-Z0-9_-]{1,64}$）
  String get name;

  /// 给模型看的用途说明
  String get description;

  /// 参数的 JSON Schema（type=object）。无参工具返回空 properties。
  Map<String, dynamic> get parametersSchema;

  /// 危险操作（删除书、删除批注）—— UI 可二次确认
  bool get destructive => false;

  /// 执行。参数已在 [ToolArgs] 里做过类型宽松转换。
  Future<OpResult> run(ToolArgs args);

  /// 组装成 OpenAI tools 数组的一项
  Map<String, dynamic> toOpenAiSpec() => {
    'type': 'function',
    'function': {
      'name': name,
      'description': description,
      'parameters': parametersSchema,
    },
  };
}

/// 用回调实现的轻量工具（各工具文件自己那份 `_FnTool` 的公共版）。
class FnTool extends Tool {
  FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
  });

  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;

  @override
  Map<String, dynamic> get parametersSchema => schema;

  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}

/// 参数容器：宽容取值（模型可能把数字传成字符串、或用中文字段名）
class ToolArgs {
  final Map<String, dynamic> raw;

  /// 【v1.26.27】发起这次调用的会话 id（由 `AssistantAgent._invoke` 注入）。
  ///
  /// 少数工具需要「只影响当前对话」的语义 —— 例如后台全源扫描的进度卡
  /// 只应在发起它的那个对话里出现，不能串到别的对话。工具自己拿不到
  /// 会话上下文，所以从参数容器带进来。null = 不归属任何会话。
  final String? sessionId;

  /// 【v1.26.44】长任务的中间进度（只给界面看，不进模型上下文）。
  ///
  /// 抓 800 章要跑几分钟，界面上如果只有一个转圈，用户不知道它在动还是死了。
  /// 工具在关键节点调一下它：「正在扒取第 12/809 章 · https://...」，界面
  /// 就能把这一行实时刷新，并且把地址做成可点的。
  ///
  /// 刻意**不**进模型上下文：进度是给人看的，塞给模型只会白烧 token。
  final void Function(String text)? onProgress;

  /// 【v1.26.88】本轮**实际生效**的工具名（含补丁新建的、不含被停用的）。
  ///
  /// 只有 `tool_patch` 用得上：它要能立刻告诉模型「没有叫 xxx 的工具」，
  /// 而不是等下一轮请求才发现自己改了个不存在的东西。null = 不提供。
  final Set<String>? knownTools;

  /// 【v1.26.92】用户这一轮的原话。
  ///
  /// 检索类工具用它做两件事：
  ///  · 拒绝话术里能直接引用「用户说的是 XX」，模型照着抄整串，比让它
  ///    自己回忆靠谱；
  ///  · 判断「单字检索」到底是模型退化，还是用户真的在查一个字 ——
  ///    后者在用户原话里会带着「读音 / 意思 / 拼音」这类词。
  ///
  /// null = 不提供（单测、后台任务里没有这一层）。
  final String? userText;

  const ToolArgs(
    this.raw, {
    this.sessionId,
    this.onProgress,
    this.knownTools,
    this.userText,
  });

  /// 带上会话 id（agent 在调用工具前套一层，不改模型传进来的原始参数）。
  ToolArgs withSession(String? id) => ToolArgs(
    raw,
    sessionId: id,
    onProgress: onProgress,
    knownTools: knownTools,
    userText: userText,
  );

  /// 带上进度回调（agent 在调用工具前套一层）。
  ToolArgs withProgress(void Function(String text)? fn) => ToolArgs(
    raw,
    sessionId: sessionId,
    onProgress: fn,
    knownTools: knownTools,
    userText: userText,
  );

  /// 带上当前工具名集合（agent 在调用工具前套一层）。
  ToolArgs withKnownTools(Set<String>? names) => ToolArgs(
    raw,
    sessionId: sessionId,
    onProgress: onProgress,
    knownTools: names,
    userText: userText,
  );

  /// 带上用户这一轮的原话（agent 在调用工具前套一层）。
  ToolArgs withUserText(String? text) => ToolArgs(
    raw,
    sessionId: sessionId,
    onProgress: onProgress,
    knownTools: knownTools,
    userText: text,
  );

  /// 报一句进度。回调没接就什么也不做。
  void progress(String text) => onProgress?.call(text);

  static ToolArgs parse(String json) {
    if (json.trim().isEmpty) return const ToolArgs({});
    try {
      final j = jsonDecode(json);
      if (j is Map) return ToolArgs(Map<String, dynamic>.from(j));
    } catch (_) {}
    return const ToolArgs({});
  }

  String? str(String k) {
    final v = raw[k];
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  int? integer(String k) {
    final v = raw[k];
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.round();
    return int.tryParse(v.toString().trim());
  }

  double? number(String k) {
    final v = raw[k];
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString().trim());
  }

  bool? boolean(String k) {
    final v = raw[k];
    if (v is bool) return v;
    if (v == null) return null;
    final s = v.toString().toLowerCase();
    if (['true', '1', 'yes'].contains(s)) return true;
    if (['false', '0', 'no'].contains(s)) return false;
    return null;
  }
}

/// 便捷构造 object schema
Map<String, dynamic> objectSchema(
  Map<String, Map<String, dynamic>> props, {
  List<String> required = const [],
  bool additional = false,
}) => {
  'type': 'object',
  'properties': props,
  'required': required,
  'additionalProperties': additional,
};
