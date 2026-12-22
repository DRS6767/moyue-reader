/// AI 助手 · 内置免费源清单
///
/// 来源：`docs/免费源.md`（2026-12-02 直连实测，OpenAI 兼容协议）。
/// 首次启动时按此表**预置多份档案**，用户开箱即用；同时明确提示：
/// **免费源共享限流、随时可能失效，建议换成自己的 API**（见 UI 提示条）。
///
/// 只放「公网直连、无需本机网关」的源。受限严重的（Kepler 429 / AI Horde 排队）
/// 与需自备 key 的不列入默认档案，仅在设置页「可选源」列表里展示说明。
library;

class FreeSourcePreset {
  final String name;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// 质量/稳定性备注（展示在设置页，帮助用户取舍）
  final String note;

  /// 是否作为**默认选中的档案**（首选可用源）
  final bool preferred;

  const FreeSourcePreset({
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.note,
    this.preferred = false,
  });
}

class FreeSources {
  /// 实测可直接用（无需注册 / 无需自己的 key）
  static const List<FreeSourcePreset> direct = [
    FreeSourcePreset(
      name: 'apiaifree（免费）',
      baseUrl: 'https://api.apiaifree.com/v1',
      apiKey: 'free',
      model: 'free-ai',
      note: '无需注册，质量 100/S，0.9~1.9s。首选。',
      preferred: true,
    ),
    FreeSourcePreset(
      name: 'Kilo 免费路由',
      baseUrl: 'https://api.kilo.ai/api/openrouter/v1',
      apiKey: '',
      model: 'kilo-auto/small',
      note: '匿名可用，96/S。不要选带 :free 以外后缀的付费模型。',
    ),
    FreeSourcePreset(
      name: 'llm7.io（免费档）',
      baseUrl: 'https://api.llm7.io/v1',
      apiKey: '',
      model: 'codestral-latest',
      note: '无需 key，0.3~1.9s；免费档质量参差。',
    ),
    FreeSourcePreset(
      name: 'pollinations',
      baseUrl: 'https://text.pollinations.ai/openai',
      apiKey: '',
      model: 'openai-fast',
      note: '无需 key，约 3.9s，偏慢。',
    ),
  ];

  /// 受限 / 需自备 key：仅展示说明，不预置为档案
  static const List<FreeSourcePreset> limited = [
    FreeSourcePreset(
      name: 'Kepler/OVH',
      baseUrl: 'https://oai.endpoints.kepler.ai.cloud.ovh.net/v1',
      apiKey: '',
      model: '',
      note: '匿名共享限流，实测多为 429 / 45s 超时，不建议直连实时对话。',
    ),
    FreeSourcePreset(
      name: 'AI Horde',
      baseUrl: 'https://oai.aihorde.net/v1',
      apiKey: '0000000000',
      model: '',
      note: '众包排队制，约 30s 超时；只适合异步任务，不适合即时对话。',
    ),
    FreeSourcePreset(
      name: 'OpenRouter（需自备 key）',
      baseUrl: 'https://openrouter.ai/api/v1',
      apiKey: '',
      model: 'inclusionai/ling-3.2-flash:free',
      note: '需注册拿免费 key，填到上面 apiKey 才能用。',
    ),
  ];

  /// 给用户看的总提示（设置页 / 对话页顶部横幅共用）
  static const String instabilityNotice =
      '当前默认接入的是公益免费源，共享限流、随时可能失效或变慢，仅适合体验。'
      '建议换成你自己的 API（OpenAI / DeepSeek / 通义 / 任意 OpenAI 兼容服务），更稳定也更私密。';

  static final RegExp _kTrailingSlashRe = RegExp(r'/+$');

  /// 这个 baseUrl 是不是**内置免费源**（用户没填自己的 key，用的是白嫖档）。
  ///
  /// 用来决定「回答不满意，换个更强的模型」这条提示要不要弹：用户已经用自己的
  /// API key（baseUrl 不在内置表里）时，再劝他「去添加自己的 API Key」既多余又
  /// 烦人 —— 他本来就在用自己的模型，直接不弹。归一化去掉末尾 `/` 再比。
  static bool isBuiltinFree(String baseUrl) {
    final u = baseUrl.trim().replaceAll(_kTrailingSlashRe, '');
    if (u.isEmpty) return false;
    for (final p in [...direct, ...limited]) {
      if (p.baseUrl.trim().replaceAll(_kTrailingSlashRe, '') == u) return true;
    }
    return false;
  }
}
