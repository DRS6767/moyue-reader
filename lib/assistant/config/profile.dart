/// AI 助手 · 接口档案模型
///
/// 一组 OpenAI 兼容接口配置（baseUrl / apiKey / model / 采样参数）。
/// 与旧 `lib/ai/ai_config.dart` 的 `AiConfig` 刻意分开：旧类服务于「AI 写作」，
/// 保持不动；这里支持**多档案**与更多运行时参数（温度、上下文长度上限）。
library;

class AiProfile {
  /// 档案 id（本地唯一，uuid 风格；手工生成，不引依赖）
  final String id;

  /// 给用户看的名字，如「本地网关」「DeepSeek」
  String name;

  /// 接口地址，可填到 /v1 或完整 /chat/completions
  String baseUrl;

  /// 密钥。只落本地 json，绝不上报任何第三方
  String apiKey;

  /// 模型名
  String model;

  /// 采样温度 0.0 ~ 2.0
  double temperature;

  /// 上下文消息条数上限（发给模型的最近 N 条，含工具消息）
  ///
  /// 【扒书档】默认 60：扒几百章要来回几十轮，前面刚确认的目录结构很容易被
  /// 挤出窗口。扒书档生效时实际还会再乘 3（见 agent.dart），这里只兜普通对话。
  int contextMessages;

  /// 单次回复最大 token
  int maxTokens;

  /// 扒书模式「说话要极简」开关（默认开）。
  ///
  /// 扒书是机械活（抓网页 / 抽正文 / 写书架），不需要模型每步都写一大段推理。
  /// 开着时系统提示会追加一段强指令，让它每调完一个工具只回一行结果，省 token。
  bool terseScrape;

  AiProfile({
    required this.id,
    required this.name,
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
    this.temperature = 0.7,
    this.contextMessages = 60,
    this.maxTokens = 4096,
    this.terseScrape = true,
  });

  AiProfile copyWith({
    String? name,
    String? baseUrl,
    String? apiKey,
    String? model,
    double? temperature,
    int? contextMessages,
    int? maxTokens,
    bool? terseScrape,
  }) => AiProfile(
    id: id,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    temperature: temperature ?? this.temperature,
    contextMessages: contextMessages ?? this.contextMessages,
    maxTokens: maxTokens ?? this.maxTokens,
    terseScrape: terseScrape ?? this.terseScrape,
  );

  bool get usable => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'base_url': baseUrl,
    'api_key': apiKey,
    'model': model,
    'temperature': temperature,
    'context_messages': contextMessages,
    'max_tokens': maxTokens,
    'terse_scrape': terseScrape,
  };

  factory AiProfile.fromJson(Map<String, dynamic> j) => AiProfile(
    id: j['id']?.toString() ?? genProfileId(),
    name: j['name']?.toString() ?? '默认',
    baseUrl: j['base_url']?.toString() ?? '',
    apiKey: j['api_key']?.toString() ?? '',
    model: j['model']?.toString() ?? '',
    temperature: (j['temperature'] as num?)?.toDouble() ?? 0.7,
    contextMessages: (j['context_messages'] as num?)?.toInt() ?? 60,
    maxTokens: (j['max_tokens'] as num?)?.toInt() ?? 4096,
    terseScrape: (j['terse_scrape'] as bool?) ?? true,
  );

  /// 极简 id 生成：时间戳 + 随机后缀。不追求全局唯一，仅本地多档案区分。
  static String genProfileId() {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final r = (DateTime.now().hashCode & 0xffffff).toRadixString(36);
    return 'p_${ts}_$r';
  }
}
