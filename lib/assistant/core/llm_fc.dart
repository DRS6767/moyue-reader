/// AI 助手 · OpenAI 兼容 + Function Calling 客户端
///
/// 只依赖 dart:io。与旧 `lib/ai/llm_client.dart` 的区别：
///  - 支持 messages 数组（含 assistant.tool_calls 与 tool 结果消息）；
///  - 支持 tools / tool_choice；
///  - 流式解析 delta.content 与 delta.tool_calls（按 index 聚合参数分片）。
///
/// 独立实现，不复用旧 llm_client.dart 的私有三件套——
/// 两套并存，互不影响。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一条聊天消息（OpenAI chat 结构）
class ChatMessage {
  final String role; // system | user | assistant | tool
  String content;
  List<ToolCallReq> toolCalls;
  String? toolCallId; // role=tool 时必填
  String? name;

  /// 这一轮回答用掉的毫秒数（只用于界面标注，不发给模型）。
  int? elapsedMs;

  /// 服务端回报的 token 用量。很多中转网关不返回 `usage`，那就只能是 null ——
  /// 界面按「有就显示、没有就不显示」处理，绝不用字数去估（估出来的是假数）。
  int? promptTokens;
  int? completionTokens;

  /// 模型吐出的思维链（DeepSeek 的 `reasoning_content`、OpenRouter 的
  /// `reasoning`、部分网关的 `thinking`）。
  ///
  /// **只存不算**：回填给模型会让多数网关 400（它们不认 assistant 上的这个
  /// 字段），所以它只进 `toStorageJson`，绝不进 `toJson`。
  String reasoning;

  /// 这条消息产出的时刻（毫秒）。界面在回答下方标「11月26日 22:35」。
  /// 不用会话的 updatedAt：同一轮里工具消息会不断刷新它，标出来的时间会是
  /// 「最后一次写盘」而不是「这句话生成于何时」。
  int? at;

  /// 产出这条消息的模型名（标在时间前面）。换过模型以后回看历史，
  /// 才分得清哪句是哪个模型答的。
  String? model;

  ChatMessage({
    required this.role,
    this.content = '',
    List<ToolCallReq>? toolCalls,
    this.toolCallId,
    this.name,
    this.elapsedMs,
    this.promptTokens,
    this.completionTokens,
    this.reasoning = '',
    this.at,
    this.model,
  }) : toolCalls = toolCalls ?? const [];

  factory ChatMessage.system(String t) =>
      ChatMessage(role: 'system', content: t);
  factory ChatMessage.user(String t) => ChatMessage(role: 'user', content: t);
  factory ChatMessage.assistant(String t) =>
      ChatMessage(role: 'assistant', content: t);
  factory ChatMessage.tool(String callId, String t) =>
      ChatMessage(role: 'tool', content: t, toolCallId: callId);

  /// 复制一条消息、只换正文。
  ///
  /// 发请求前压缩历史时用：`session.messages` 里给的是**存储对象的引用**，
  /// 直接改 `content` 会把磁盘上的会话也改掉（用户回看时发现原文不见了）。
  /// `toolCalls` / `toolCallId` 必须原样带过去，否则 assistant 的
  /// tool_calls 和后面的 tool 消息配不上对，网关直接 400。
  ChatMessage withContent(String c) => ChatMessage(
    role: role,
    content: c,
    toolCalls: toolCalls,
    toolCallId: toolCallId,
    name: name,
    elapsedMs: elapsedMs,
    promptTokens: promptTokens,
    completionTokens: completionTokens,
    reasoning: reasoning,
    at: at,
    model: model,
  );

  Map<String, dynamic> toJson() => {
    'role': role,
    if (content.isNotEmpty || (toolCalls.isEmpty && role != 'assistant'))
      'content': content,
    if (toolCalls.isNotEmpty)
      'tool_calls': [for (final c in toolCalls) c.toJson()],
    if (toolCallId != null) 'tool_call_id': toolCallId,
    if (name != null) 'name': name,
  };

  Map<String, dynamic> toStorageJson() => {
    'role': role,
    'content': content,
    if (toolCalls.isNotEmpty)
      'tool_calls': [
        for (final c in toolCalls)
          {'id': c.id, 'name': c.name, 'arguments': c.arguments},
      ],
    if (toolCallId != null) 'tool_call_id': toolCallId,
    if (elapsedMs != null) 'elapsedMs': elapsedMs,
    if (promptTokens != null) 'promptTokens': promptTokens,
    if (completionTokens != null) 'completionTokens': completionTokens,
    if (reasoning.trim().isNotEmpty) 'reasoning': reasoning,
    if (at != null) 'at': at,
    if (model != null && model!.trim().isNotEmpty) 'model': model,
  };

  factory ChatMessage.fromStorageJson(Map<String, dynamic> j) => ChatMessage(
    role: j['role']?.toString() ?? 'user',
    content: j['content']?.toString() ?? '',
    toolCalls: [
      for (final c in (j['tool_calls'] as List? ?? const []))
        if (c is Map)
          ToolCallReq(
            id: c['id']?.toString() ?? '',
            name: c['name']?.toString() ?? '',
            arguments: c['arguments']?.toString() ?? '{}',
          ),
    ],
    toolCallId: j['tool_call_id']?.toString(),
    elapsedMs: (j['elapsedMs'] as num?)?.toInt(),
    promptTokens: (j['promptTokens'] as num?)?.toInt(),
    completionTokens: (j['completionTokens'] as num?)?.toInt(),
    reasoning: j['reasoning']?.toString() ?? '',
    at: (j['at'] as num?)?.toInt(),
    model: j['model']?.toString(),
  );
}

/// 模型返回的一个工具调用请求
class ToolCallReq {
  final String id;
  final String name;
  final String arguments; // JSON 字符串
  const ToolCallReq({
    required this.id,
    required this.name,
    required this.arguments,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': 'function',
    'function': {'name': name, 'arguments': arguments},
  };
}

/// 一次完整回复（流式结束后聚合）
class FcReply {
  final String content;
  final List<ToolCallReq> toolCalls;

  /// 服务端在流末尾回报的 token 用量；没回报就是 null。
  final int? promptTokens;
  final int? completionTokens;

  /// 这一轮吐出的思维链；模型不返回推理内容时是空串。
  final String reasoning;

  const FcReply(
    this.content,
    this.toolCalls, {
    this.promptTokens,
    this.completionTokens,
    this.reasoning = '',
  });
  bool get hasToolCalls => toolCalls.isNotEmpty;
}

class LlmFcException implements Exception {
  final String message;
  final int? statusCode;
  LlmFcException(this.message, {this.statusCode});
  @override
  String toString() => message;
}

/// 用户点了「停止」：这次请求是被我们主动掐断的，**不是错误**。
///
/// 和普通异常分开，是因为两者该做的事正好相反：真异常要把错误告诉用户，
/// 主动取消要把已经吐出来的那半截正文留住。
class LlmAborted implements Exception {
  const LlmAborted();
  @override
  String toString() => '请求已取消';
}

class LlmFcClient {
  LlmFcClient({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.maxTokens = 4096,
    this.timeout = const Duration(minutes: 5),
    this.thinking = true,
  });

  final String baseUrl;
  final String apiKey;
  final String model;
  final int maxTokens;
  final Duration timeout;

  /// 【v1.30.4】是否让模型先想再答（对话页动作条上的「思考」开关）。
  ///
  /// 【为什么是 `reasoning_effort` 而不是 `thinking: {type}`】实测这几种网关
  /// 都在读 `reasoning_effort`：DeepSeek 官方、OpenAI o 系、以及中转里绝大多数
  /// 兼容层。反过来 `thinking: {type: "disabled"}` 只有 Anthropic 原生与部分
  /// 豆包网关认，写在 OpenAI 兼容端点上一个字都读不到、还会被某些网关 400。
  /// 关掉时给 `none`，开的时候**不写**这个字段 —— 不写等于各渠道自己的默认值
  /// （DeepSeek 默认想、GPT 默认不想），比硬塞一个 `"medium"` 更尊重原厂设定。
  final bool thinking;
  HttpClient? _http;
  bool _aborted = false;

  /// 主动掐断在飞的流式请求。
  ///
  /// 只置一个「已取消」标志是不够的：那只是不再执行工具、不再续下一轮，
  /// HTTP 流仍在继续吐字 —— token 照烧、流量照走，用户按了停止还得等几秒
  /// 到几十秒才真正安静下来。这里直接关掉底层连接。
  void abort() {
    if (_aborted) return;
    _aborted = true;
    _http?.close(force: true);
    _http = null;
  }

  HttpClient get _client {
    _http ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 60);
    return _http!;
  }

  Uri get _endpoint {
    var b = baseUrl.trim();
    if (b.endsWith('/')) b = b.substring(0, b.length - 1);
    if (b.endsWith('/chat/completions')) return Uri.parse(b);
    return Uri.parse('$b/chat/completions');
  }

  Map<String, String> get _headers => {
    'Content-Type': 'application/json; charset=utf-8',
    'Accept': 'text/event-stream',
    if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
  };

  /// 流式对话。返回聚合后的 [FcReply]。
  ///
  /// - [onDelta] 每收到一段正文就回调（用于逐字上屏）；
  /// - [onReasoning] 每收到一段思维链就回调（可折叠面板边想边显示）；
  /// - [onToolCall] 每聚合出一个完整工具调用就回调一次（流式结束后）。
  Future<FcReply> streamChat(
    List<ChatMessage> messages, {
    List<Map<String, dynamic>>? tools,
    double temperature = 0.7,

    /// 单次覆盖：不给就用实例上的 [thinking]。留给「同一次运行里某几轮
    /// 要快、某几轮要想」的场景（例如扒书过程中的定位步骤）。
    bool? think,
    void Function(String chunk)? onDelta,
    void Function(String chunk)? onReasoning,
    void Function(List<ToolCallReq> calls)? onToolCalls,
  }) async {
    if (_aborted) throw const LlmAborted();
    final thinkFlag = think ?? thinking;
    final body = jsonEncode({
      'model': model,
      'messages': [for (final m in messages) m.toJson()],
      'temperature': temperature,
      'max_tokens': maxTokens,
      'stream': true,
      // 【v1.30.4】关掉思考时显式压制；开着时**不**写这个字段，
      // 让各渠道用自己的默认思考档位（见 `thinking` 字段的说明）。
      if (!thinkFlag) 'reasoning_effort': 'none',
      if (tools != null && tools.isNotEmpty) 'tools': tools,
      if (tools != null && tools.isNotEmpty) 'tool_choice': 'auto',
    });

    try {
      final req = await _client.postUrl(_endpoint);
      _headers.forEach(req.headers.set);
      req.add(utf8.encode(body));

      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) {
        final text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(timeout);
        throw LlmFcException(
          'HTTP ${resp.statusCode}: ${_extractError(text)}',
          statusCode: resp.statusCode,
        );
      }

      final contentBuf = StringBuffer();
      final reasoningBuf = StringBuffer();
      // 工具调用分片：index -> (id, name, args buffer)
      final callBuf = <int, _CallAccum>{};
      var sawAnyToolCall = false;
      int? usagePrompt;
      int? usageCompletion;

      await for (final line
          in resp.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data == '[DONE]') break;
        if (data.isEmpty) continue;

        Map<String, dynamic> j;
        try {
          j = jsonDecode(data) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        // 用量：OpenAI 在最后一个 chunk 带 `usage`（也可能带在 choices 为空的
        // 那个 chunk 里），所以必须在判断 choices 之前取，否则会整条漏掉。
        final u = j['usage'];
        if (u is Map) {
          final pt = (u['prompt_tokens'] as num?)?.toInt();
          final ct = (u['completion_tokens'] as num?)?.toInt();
          if (pt != null) usagePrompt = pt;
          if (ct != null) usageCompletion = ct;
        }

        final choices = j['choices'] as List?;
        if (choices == null || choices.isEmpty) continue;
        final delta = (choices[0] as Map)['delta'] as Map?;
        if (delta == null) continue;

        // 思维链。各家字段名不统一，三个都认：
        //   · `reasoning_content` —— DeepSeek-R1 / Qwen / GLM 系
        //   · `reasoning`         —— OpenRouter 与部分中转
        //   · `thinking`          —— 少数自建网关
        // 有的网关把整段推理塞在 `message.reasoning_content` 而 delta 里没有，
        // 那条通常是非流式响应，这里不处理（流式模式拿到就被当普通正文了）。
        final rc =
            delta['reasoning_content'] ??
            delta['reasoning'] ??
            delta['thinking'];
        if (rc != null && rc.toString().isNotEmpty) {
          reasoningBuf.write(rc.toString());
          onReasoning?.call(rc.toString());
        }

        final c = delta['content'];
        if (c != null && c.toString().isNotEmpty) {
          contentBuf.write(c.toString());
          onDelta?.call(c.toString());
        }

        final tcs = delta['tool_calls'];
        if (tcs is List && tcs.isNotEmpty) {
          sawAnyToolCall = true;
          for (final raw in tcs) {
            if (raw is! Map) continue;
            final idx = (raw['index'] as num?)?.toInt() ?? 0;
            final acc = callBuf.putIfAbsent(idx, () => _CallAccum());
            final id = raw['id'];
            if (id is String && id.isNotEmpty) acc.id = id;
            final fn = raw['function'];
            if (fn is Map) {
              final n = fn['name'];
              if (n is String && n.isNotEmpty) acc.name = n;
              final a = fn['arguments'];
              if (a is String) acc.args.write(a);
            }
          }
        }
      }

      final calls = <ToolCallReq>[];
      final keys = callBuf.keys.toList()..sort();
      for (final k in keys) {
        final acc = callBuf[k]!;
        if (acc.name.isEmpty) continue;
        calls.add(
          ToolCallReq(
            id: acc.id.isEmpty ? 'call_$k' : acc.id,
            name: acc.name,
            arguments: acc.args.isEmpty ? '{}' : acc.args.toString(),
          ),
        );
      }
      if (sawAnyToolCall && calls.isNotEmpty) onToolCalls?.call(calls);

      return FcReply(
        contentBuf.toString(),
        calls,
        promptTokens: usagePrompt,
        completionTokens: usageCompletion,
        reasoning: reasoningBuf.toString(),
      );
    } on Object {
      // 连接被我们自己掐断的：交给上层判断「这是用户按了停止」，
      // 不是把「SocketException」糊到用户脸上。
      if (_aborted) throw const LlmAborted();
      rethrow;
    }
  }

  /// 拉取这个接口地址下**可用的模型名**（`GET {base}/models`）。
  ///
  /// 为什么值得单独做：国产网关的模型名一家一个样（`deepseek-chat`、
  /// `qwen-max`、`glm-4`…），让用户手打等于让他去翻文档。凡是从
  /// `/v1/chat/completions` 那套 OpenAI 兼容协议说话的网关，基本都实现了
  /// `/v1/models`，直接问它要就行。
  ///
  /// 返回空列表 = 这个接口没实现 `/models`，不是错误 —— 调用方据此退回手填。
  static Future<List<String>> fetchModels({
    required String baseUrl,
    String apiKey = '',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = _modelsUri(baseUrl);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      req.headers.set('Accept', 'application/json');
      if (apiKey.trim().isNotEmpty) {
        req.headers.set('Authorization', 'Bearer ${apiKey.trim()}');
      }
      final resp = await req.close().timeout(timeout);
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (resp.statusCode != 200) {
        throw LlmFcException(
          'HTTP ${resp.statusCode}: ${_extractErrorStatic(body)}',
          statusCode: resp.statusCode,
        );
      }
      return parseModels(body);
    } finally {
      client.close(force: true);
    }
  }

  /// 解析 `/models` 的响应。宽容三种常见形状：
  ///   · `{"data":[{"id":"gpt-4o"},…]}`（OpenAI 标准）
  ///   · `{"data":["gpt-4o",…]}`（部分自建网关）
  ///   · `{"models":[{"name":"qwen"}]}`（Ollama 风格）
  static List<String> parseModels(String body) {
    dynamic j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      return const [];
    }
    if (j is! Map) return const [];
    final raw = j['data'] ?? j['models'];
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final e in raw) {
      String? name;
      if (e is String) {
        name = e;
      } else if (e is Map) {
        name = (e['id'] ?? e['name'] ?? e['model'])?.toString();
      }
      final n = name?.trim();
      if (n != null && n.isNotEmpty && seen.add(n)) out.add(n);
    }
    out.sort();
    return out;
  }

  /// `/models` 的地址：把用户填的地址里可能带的 `/chat/completions` 换掉。
  static Uri _modelsUri(String baseUrl) {
    var b = baseUrl.trim();
    if (b.isEmpty) throw LlmFcException('先填接口地址');
    if (b.endsWith('/')) b = b.substring(0, b.length - 1);
    const tail = '/chat/completions';
    if (b.endsWith(tail)) {
      b = '${b.substring(0, b.length - tail.length)}/models';
    } else {
      b = '$b/models';
    }
    final u = Uri.tryParse(b);
    if (u == null || !u.hasScheme) throw LlmFcException('接口地址不合法：$baseUrl');
    return u;
  }

  /// 仅供测试：钉住地址拼接（拼错就永远拉不到列表）。
  static Uri modelsUriForTest(String baseUrl) => _modelsUri(baseUrl);

  /// 非流式（连通测试用）
  Future<String> ping() async {
    final reply = await streamChat([
      ChatMessage.user('回复"ok"两个字符'),
    ], temperature: 0);
    if (reply.content.trim().isEmpty && reply.toolCalls.isEmpty) {
      throw LlmFcException('响应内容为空');
    }
    return reply.content.trim().isEmpty
        ? '（模型已响应，但只返回了工具调用）'
        : reply.content.trim();
  }

  static String _extractErrorStatic(String body) {
    try {
      final j = jsonDecode(body) as Map<String, dynamic>;
      final e = j['error'];
      if (e is Map)
        return (e['message'] ?? e['type'] ?? e.toString()).toString();
      return e?.toString() ??
          (body.length > 200 ? body.substring(0, 200) : body);
    } catch (_) {
      return body.length > 200 ? body.substring(0, 200) : body;
    }
  }

  String _extractError(String body) {
    try {
      final j = jsonDecode(body) as Map<String, dynamic>;
      final e = j['error'];
      if (e is Map)
        return (e['message'] ?? e['type'] ?? e.toString()).toString();
      return e?.toString() ?? body;
    } catch (_) {
      return body.length > 200 ? body.substring(0, 200) : body;
    }
  }

  void dispose() {
    _http?.close(force: true);
    _http = null;
  }
}

class _CallAccum {
  String id = '';
  String name = '';
  final StringBuffer args = StringBuffer();
}
