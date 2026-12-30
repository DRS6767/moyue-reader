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

  /// 服务端回报的「命中提示缓存」的输入 token 数（OpenAI `prompt_tokens_details.
  /// cached_tokens`、DeepSeek `prompt_cache_hit_tokens`、部分网关 `cached_tokens`）。
  /// 只有上游真的报了才有值 —— 界面按「有就显示、没有就不显示」处理。
  int? cachedTokens;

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
    this.cachedTokens,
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
    cachedTokens: cachedTokens,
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
    if (cachedTokens != null) 'cachedTokens': cachedTokens,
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
    cachedTokens: (j['cachedTokens'] as num?)?.toInt(),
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

  /// 命中提示缓存的输入 token 数；上游没报就是 null。
  final int? cachedTokens;

  /// 这一轮吐出的思维链；模型不返回推理内容时是空串。
  final String reasoning;

  const FcReply(
    this.content,
    this.toolCalls, {
    this.promptTokens,
    this.completionTokens,
    this.cachedTokens,
    this.reasoning = '',
  });
  bool get hasToolCalls => toolCalls.isNotEmpty;
}

class LlmFcException implements Exception {
  final String message;
  final int? statusCode;

  /// 上游明确返回「上下文超限」：上层可据此压缩历史后重试一次。
  final bool contextOverflow;

  /// 上游 429/503 响应带的 Retry-After。
  final Duration? retryAfter;

  const LlmFcException(
    this.message, {
    this.statusCode,
    this.contextOverflow = false,
    this.retryAfter,
  });

  static final RegExp _overflowRe = RegExp(
    r'context[_ ]length[_ ]exceeded|maximum context length|context window|'
    r'prompt is too long|too many tokens|reduce the length of the messages|'
    r'max_tokens.*too large|超过.{0,8}上下文|上下文.{0,8}(超|过长)|超出.{0,6}长度',
    caseSensitive: false,
  );

  static bool looksLikeContextOverflow(String text) =>
      _overflowRe.hasMatch(text);

  bool get isContextOverflow =>
      contextOverflow || looksLikeContextOverflow(message);

  bool get isRetryableStatus {
    final s = statusCode;
    if (s == null) return false;
    return s == 408 || s == 429 || s >= 500;
  }

  /// 整轮失败后值不值得「自动续跑」：连接层超时/断流、429/5xx 可以续；
  /// 上下文超限、鉴权/参数错误（401/403/404 等）不续，续了也只是再错一次。
  bool get isAutoRetryable {
    if (isContextOverflow) return false;
    final s = statusCode;
    if (s == null) return true;
    return isRetryableStatus;
  }

  @override
  String toString() => message;
}

/// 流已经开始输出之后被上游掐断 / 长时间没有新数据。
///
/// 和普通异常分开：上层要把已经收到的半截写进历史，不能丢掉后重放请求。
class LlmStreamInterrupted extends LlmFcException {
  const LlmStreamInterrupted(super.message);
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

/// 上游模型信息（目前主要用于上下文窗口）。
class ModelContextInfo {
  final String model;

  /// 上游公布的上下文窗口（输入 + 输出总窗口），没公布就是 null。
  final int? contextWindow;

  /// 上游公布的单次最大输出（有的网关不给）。
  final int? maxOutputTokens;

  const ModelContextInfo({
    required this.model,
    this.contextWindow,
    this.maxOutputTokens,
  });

  bool get hasContextWindow =>
      contextWindow != null && contextWindow! > 0;
}

class LlmFcClient {
  LlmFcClient({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.maxTokens = 4096,
    this.timeout = const Duration(minutes: 5),
    this.ttfbTimeout = const Duration(seconds: 25),
    this.streamIdleTimeout = const Duration(seconds: 60),
    this.maxAttempts = 3,
    this.retryBaseDelay = const Duration(seconds: 2),
    this.retryMaxDelay = const Duration(seconds: 30),
    this.thinking = true,
    this.promptCacheKey,
  });

  /// 提示缓存亲和键（OpenAI `prompt_cache_key` / `session-id` 头）。
  ///
  /// 同一会话的多轮请求带同一个稳定 key：上游可以把相同前缀的 KV 缓存路由到
  /// 同一台机器上命中，长对话/工具循环的 TTFT 和费用都会明显下降。
  /// 规则对齐 dsh-Go：只接受 `[\w.:-]{1,64}`；`prompt_cache_key` 只发给
  /// OpenAI 官方端点（中转可能拒收未知字段 400），其它端点只带 `session-id`
  /// 请求头（不认识会忽略）。
  final String? promptCacheKey;

  static final RegExp _cacheKeyRe = RegExp(r'^[\w.:-]{1,64}$');
  static const int maxPromptCacheKeyLen = 64;

  /// 把任意字符串规整成上游可接受的缓存键；空串返回 null。
  static String? normalizePromptCacheKey(String? raw) {
    if (raw == null) return null;
    final t = raw.trim();
    if (t.isEmpty) return null;
    if (_cacheKeyRe.hasMatch(t)) return t;
    final cleaned = t.replaceAll(RegExp(r'[^\w.:-]'), '_');
    return cleaned.length <= maxPromptCacheKeyLen
        ? cleaned
        : cleaned.substring(0, maxPromptCacheKeyLen);
  }

  /// 一个会话的稳定缓存键（同会话跨进程重启后仍是同一个值）。
  static String cacheKeyForSession(String? sessionId, {String? fallbackSeed}) {
    final sid = normalizePromptCacheKey(sessionId);
    if (sid != null) {
      final k = 'moyue-$sid';
      return k.length <= maxPromptCacheKeyLen
          ? k
          : k.substring(0, maxPromptCacheKeyLen);
    }
    final seed = normalizePromptCacheKey(fallbackSeed) ??
        DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final k = 'moyue-run-$seed';
    return k.length <= maxPromptCacheKeyLen
        ? k
        : k.substring(0, maxPromptCacheKeyLen);
  }

  final String baseUrl;
  final String apiKey;
  final String model;
  final int maxTokens;

  /// 读取非 200 错误体 / 管理请求的超时（流本身由下面两个超时控制）。
  final Duration timeout;

  /// 发出请求到收到响应头的上限（TTFB）。超过即中断重试。
  final Duration ttfbTimeout;

  /// 流式读取时两个 SSE 事件之间的最长静默；期间没有任何字节就中断。
  final Duration streamIdleTimeout;

  /// 总尝试次数（含第一次）。只在还没向界面吐出任何正文前重试。
  final int maxAttempts;

  /// 无 Retry-After 时的指数退避起点 / 上限。
  final Duration retryBaseDelay;
  final Duration retryMaxDelay;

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

  String? get _effectiveCacheKey => normalizePromptCacheKey(promptCacheKey);

  /// OpenAI 官方端点才写 body 里的 `prompt_cache_key`；其它中转只带请求头。
  bool get _acceptsPromptCacheKeyBody => _endpoint.host == 'api.openai.com';

  Map<String, String> get _headers => {
    'Content-Type': 'application/json; charset=utf-8',
    'Accept': 'text/event-stream',
    if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
    'session-id': ?_effectiveCacheKey,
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
      if (_effectiveCacheKey != null && _acceptsPromptCacheKeyBody)
        'prompt_cache_key': _effectiveCacheKey,
      if (tools != null && tools.isNotEmpty) 'tools': tools,
      if (tools != null && tools.isNotEmpty) 'tool_choice': 'auto',
    });

    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    Object? lastError;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (_aborted) throw const LlmAborted();
      // 只在「界面还没收到任何正文/思维链」时允许重试：一旦 delta 已经上屏，
      // 重放会让用户看到同一段话吐两遍（也可能重复触发工具）。
      var emitted = false;
      try {
        return await _streamOnce(
          body,
          onDelta: onDelta == null
              ? null
              : (c) {
                  emitted = true;
                  onDelta(c);
                },
          onReasoning: onReasoning == null
              ? null
              : (c) {
                  emitted = true;
                  onReasoning(c);
                },
          onToolCalls: onToolCalls,
        );
      } on LlmAborted {
        rethrow;
      } catch (e) {
        if (_aborted) throw const LlmAborted();
        lastError = e;
        final isLast = attempt >= attempts - 1;
        final transient = _isTransientTransportError(e);
        final fc = e is LlmFcException ? e : null;
        final retryable =
            !(fc?.isContextOverflow ?? false) &&
            (transient || (fc?.isRetryableStatus ?? false));
        if (retryable && !emitted && !isLast) {
          final delay = _retryDelay(attempt, fc?.retryAfter);
          await Future<void>.delayed(delay);
          continue;
        }
        if (emitted && (transient || e is TimeoutException)) {
          throw LlmStreamInterrupted(
            e is TimeoutException
                ? '上游响应中断（${streamIdleTimeout.inSeconds} 秒没有新数据）'
                : '上游连接中断',
          );
        }
        if (e is TimeoutException) {
          throw LlmFcException(
            '上游超时：${ttfbTimeout.inSeconds} 秒没响应，'
            '或返回后 ${streamIdleTimeout.inSeconds} 秒没有新数据',
          );
        }
        rethrow;
      }
    }
    throw lastError ?? const LlmFcException('请求失败');
  }

  /// 单次 HTTP 流式请求。重试、超时分类都在 [streamChat] 外层做。
  Future<FcReply> _streamOnce(
    String body, {
    void Function(String chunk)? onDelta,
    void Function(String chunk)? onReasoning,
    void Function(List<ToolCallReq> calls)? onToolCalls,
  }) async {
    final req = await _client.postUrl(_endpoint);
    _headers.forEach(req.headers.set);
    req.add(utf8.encode(body));

    // TTFB：发完请求到收到响应头的上限。旧实现只在这里 timeout，后面的
    // SSE 读取完全没有超时，上游半开连接会把一整轮永久挂住。
    final resp = await req.close().timeout(ttfbTimeout);
    if (resp.statusCode != 200) {
      var text = '';
      try {
        text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 10));
      } catch (_) {}
      final err = _extractError(text);
      final msg = 'HTTP ${resp.statusCode}: $err';
      throw LlmFcException(
        msg,
        statusCode: resp.statusCode,
        contextOverflow: LlmFcException.looksLikeContextOverflow(text) ||
            LlmFcException.looksLikeContextOverflow(err),
        retryAfter: parseRetryAfter(resp.headers.value('retry-after')),
      );
    }

    final contentBuf = StringBuffer();
    final reasoningBuf = StringBuffer();
    // 工具调用分片：index -> (id, name, args buffer)
    final callBuf = <int, _CallAccum>{};
    var sawAnyToolCall = false;
    int? usagePrompt;
    int? usageCompletion;
    int? usageCached;

    // 任意相邻两行 SSE 之间超过 streamIdleTimeout 字节无到达 → 抛 TimeoutException。
    // 有的网关会定期发 `: ping` 注释行，LineSplitter 仍会产生事件，因此不会被误杀。
    final lines = resp
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .timeout(streamIdleTimeout);
    await for (final line in lines) {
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
        // 提示缓存命中量：OpenAI 在 prompt_tokens_details.cached_tokens，
        // DeepSeek 用 prompt_cache_hit_tokens，部分网关直接给 cached_tokens。
        final details = u['prompt_tokens_details'];
        final cached =
            (details is Map ? details['cached_tokens'] : null) ??
            u['prompt_cache_hit_tokens'] ??
            u['cached_tokens'];
        if (cached is num) usageCached = cached.toInt();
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
      cachedTokens: usageCached,
      reasoning: reasoningBuf.toString(),
    );
  }

  static bool _isTransientTransportError(Object e) =>
      e is TimeoutException ||
      e is SocketException ||
      e is HttpException ||
      e is HandshakeException ||
      e is OSError;

  Duration _retryDelay(int attempt, Duration? retryAfter) {
    var d = retryAfter;
    if (d == null || d.isNegative) {
      final ms = retryBaseDelay.inMilliseconds * (1 << attempt);
      d = Duration(milliseconds: ms);
    }
    if (d > retryMaxDelay) d = retryMaxDelay;
    if (d.isNegative) d = Duration.zero;
    return d;
  }

  /// 解析 `Retry-After`：既支持秒数，也支持 HTTP 日期。公开给测试。
  static Duration? parseRetryAfter(String? raw, {DateTime? now}) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    final secs = int.tryParse(s);
    if (secs != null) {
      return secs <= 0 ? Duration.zero : Duration(seconds: secs);
    }
    try {
      final at = HttpDate.parse(s);
      final diff = at.difference(now ?? DateTime.now().toUtc());
      return diff.isNegative ? Duration.zero : diff;
    } catch (_) {
      return null;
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

  /// 拉取模型信息（上下文窗口 / 最大输出）。
  ///
  /// OpenAI 兼容的 `/models` 没有统一 schema：OpenRouter 用 `context_length`，
  /// Groq 用 `context_window`，还有 `max_context_length`、`top_provider` 嵌套等。
  /// 这里尽量宽容地解析；拿不到就返回 null，调用方回退到默认窗口，绝不猜。
  static Future<ModelContextInfo?> fetchModelInfo({
    required String baseUrl,
    required String model,
    String apiKey = '',
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final uri = _modelsUri(baseUrl);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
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
      return parseModelInfo(body, model);
    } finally {
      client.close(force: true);
    }
  }

  /// 从 `/models` 响应里找当前模型并读上下文窗口。
  ///
  /// 兼容 `{"data":[{"id":...}]}` / `{"models":[...]}` 以及常见字段别名。
  static ModelContextInfo? parseModelInfo(String body, String model) {
    dynamic j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (j is! Map) return null;
    final raw = j['data'] ?? j['models'];
    if (raw is! List) return null;

    final target = model.trim().toLowerCase();
    final targetTail = target.contains('/')
        ? target.substring(target.lastIndexOf('/') + 1)
        : target;
    Map? exact;
    Map? loose;
    for (final e in raw) {
      if (e is! Map) continue;
      final id =
          (e['id'] ?? e['name'] ?? e['model'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      final low = id.toLowerCase();
      if (low == target) {
        exact = e;
        break;
      }
      final tail = low.contains('/')
          ? low.substring(low.lastIndexOf('/') + 1)
          : low;
      if (loose == null &&
          targetTail.length >= 3 &&
          tail == targetTail) {
        loose = e;
      }
    }
    final entry = exact ?? loose;
    if (entry == null) return null;
    final cw = _extractContextWindow(entry);
    final out = _extractOutputLimit(entry);
    if (cw == null && out == null) return null;
    return ModelContextInfo(
      model: model.trim(),
      contextWindow: cw,
      maxOutputTokens: out,
    );
  }

  static const List<String> _contextKeys = [
    'context_length',
    'context_window',
    'contextwindow',
    'max_context_length',
    'maxcontextlength',
    'max_input_tokens',
    'maxinputtokens',
    'input_token_limit',
    'inputtokenlimit',
    'context_size',
    'contextsize',
    'max_model_len',
    'max_model_length',
    'max_sequence_length',
    'max_seq_len',
    'max_seq_length',
    'n_ctx',
    'ctx_size',
  ];

  static const List<String> _outputKeys = [
    'max_completion_tokens',
    'max_output_tokens',
    'max_output_length',
    'maxcompletiontokens',
    'maxoutputtokens',
    'maxoutputlength',
    'output_token_limit',
    'outputtokenlimit',
  ];

  static const List<String> _nestedKeys = [
    'top_provider',
    'meta',
    'model_info',
    'limits',
    'limit',
    'capabilities',
    'info',
    'architecture',
    'defaults',
  ];

  static int? _extractContextWindow(Map entry) {
    final direct = _readFirstCount(entry, _contextKeys);
    if (direct != null) return direct;
    for (final k in _nestedKeys) {
      final v = entry[k];
      if (v is Map) {
        final n = _readFirstCount(v, _contextKeys);
        if (n != null) return n;
        // 再往下挖一层（例如 model_info.context_length）。
        for (final k2 in _nestedKeys) {
          final v2 = v[k2];
          if (v2 is Map) {
            final n2 = _readFirstCount(v2, _contextKeys);
            if (n2 != null) return n2;
          }
        }
      }
    }
    return null;
  }

  static int? _extractOutputLimit(Map entry) {
    final direct = _readFirstCount(entry, _outputKeys);
    if (direct != null) return direct;
    for (final k in const ['top_provider', 'limits', 'limit']) {
      final v = entry[k];
      if (v is Map) {
        final n = _readFirstCount(v, _outputKeys);
        if (n != null) return n;
      }
    }
    return null;
  }

  static int? _readFirstCount(Map m, List<String> keys) {
    final lower = <String, dynamic>{
      for (final e in m.entries) e.key.toString().toLowerCase(): e.value,
    };
    for (final k in keys) {
      final n = _parseTokenCount(lower[k]);
      if (n != null) return n;
    }
    return null;
  }

  /// 兼容数字 / 数字字符串 / "128k" / "1M" / "128,000"。
  static int? _parseTokenCount(dynamic v) {
    if (v is num) {
      final n = v.round();
      return n > 0 ? n : null;
    }
    if (v is! String) return null;
    final s = v.trim().toLowerCase().replaceAll(',', '').replaceAll('_', '');
    final m = RegExp(r'^(\d+(?:\.\d+)?)\s*([km])?$').firstMatch(s);
    if (m == null) return null;
    final base = double.tryParse(m.group(1)!);
    if (base == null || base <= 0) return null;
    final unit = m.group(2);
    final mult = unit == 'm' ? 1000000 : (unit == 'k' ? 1000 : 1);
    final n = (base * mult).round();
    return n > 0 ? n : null;
  }

  /// `/models` 的地址：把用户填的地址里可能带的 `/chat/completions` 换掉。
  static Uri _modelsUri(String baseUrl) {
    var b = baseUrl.trim();
    if (b.isEmpty) throw LlmFcException('先填接口地址');
    if (b.endsWith('/')) b = b.substring(0, b.length - 1);
    const tail = '/chat/completions';
    if (b.endsWith(tail)) {
      b = '${b.substring(0, b.length - tail.length)}/models';
    } else if (!b.endsWith('/models')) {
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
