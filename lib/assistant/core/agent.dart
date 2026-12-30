/// AI 助手 · Function Calling 主循环
///
/// 一次用户输入 → 系统提示 + 最近上下文 → 模型流式回复 → 若有 tool_calls
/// 就逐个执行、把结果作为 tool 消息喂回 → 再问模型，直到模型给出最终文本
/// （或达到最大轮数）。
///
/// 三类意图不需要额外分类器：闲聊时模型不调工具；找书时调 search_books；
/// 控制阅读器时调 reader_*。这靠 system prompt + 工具集自然区分。
library;

import 'dart:async';
import 'dart:convert';

import '../bridge/reader_bridge.dart';
import '../config/profile.dart';
import '../config/profile_store.dart';
import '../config/writing_presets.dart';
import '../tools/artifact_tools.dart';
import '../tools/book_read_tools.dart';
import '../tools/convert_tools.dart';
import '../tools/cover_tools.dart';
import '../tools/diagnose_tools.dart';
import '../tools/memory_tools.dart';
import '../tools/maintenance_tools.dart';
import '../tools/paper_tools.dart';
import '../tools/patch_tools.dart';
import '../tools/reader_tools.dart';
import '../tools/search_tools.dart';
import '../tools/shelf_tools.dart';
import '../tools/scrape_plan_tools.dart';
import '../tools/scrape_tools.dart';
import '../tools/source_tools.dart';
import '../tools/summarize_tools.dart';
import '../tools/tool.dart';
import '../tools/tool_patch.dart';
import '../tools/txt_fetch_tool.dart';
import '../tools/web_tools.dart';
import '../tools/writing_tools.dart';
import '../tools/novel_writing_tools.dart';
import 'context_compactor.dart';
import 'error_kind.dart';
import 'agent_memory.dart';
import 'round_budget.dart';
import 'scrape_plan.dart';
import 'llm_fc.dart';
import 'session_store.dart';
import 'turn_fetch_log.dart';

enum AgentEventType {
  reasoning,
  delta,
  toolStart,

  /// 【v1.26.44】长任务的中间进度（抓第 N 章 / 正在抓哪个地址）。
  /// 只用于界面，不进对话历史、不进模型上下文。
  toolProgress,
  toolResult,

  /// 【v1.26.24】正在把早期对话做成摘要（几秒的静默期，界面要给个说法）。
  compacting,

  /// 上下文占用变化：text = `已用token|窗口token`。
  /// 界面用它画「上下文 xx%」；不写进会话历史。
  context,

  /// 【v1.26.99】这一轮先停在这里，但**可以接着跑**（轮次用尽 / 上下文压到极限）。
  ///
  /// 与 [error] 分开：错误要「重试」（旧回答作废、整轮重来），pause 要
  /// 「继续」（旧回答保留、在原分支上接着做）。混用一个通道就会出现
  /// 「一点重试，前面已经跑出来的回答连同更早的对话全没了」。
  pause,
  done,
  error,
}

class AgentEvent {
  final AgentEventType type;
  final String? text;
  final ToolCallReq? call;
  final OpResult? result;

  /// 仅 [AgentEventType.error] 有意义：这类失败（连接中断 / 超时 / 429 / 5xx /
  /// 空响应）适合由运行器自动续跑几轮，而不是把错误卡直接拍给用户。
  final bool retryable;

  const AgentEvent._(
    this.type, {
    this.text,
    this.call,
    this.result,
    this.retryable = false,
  });

  /// 思维链增量。与 [delta] 分开：正文要按 Markdown 渲染并逐字上屏，
  /// 思维链进的是折叠面板，两者不能混在同一个缓冲区里。
  factory AgentEvent.reasoning(String t) =>
      AgentEvent._(AgentEventType.reasoning, text: t);
  factory AgentEvent.delta(String t) =>
      AgentEvent._(AgentEventType.delta, text: t);
  factory AgentEvent.toolStart(ToolCallReq c) =>
      AgentEvent._(AgentEventType.toolStart, call: c);
  factory AgentEvent.toolResult(ToolCallReq c, OpResult r) =>
      AgentEvent._(AgentEventType.toolResult, call: c, result: r);
  factory AgentEvent.toolProgress(ToolCallReq c, String t) =>
      AgentEvent._(AgentEventType.toolProgress, call: c, text: t);

  /// 摘要开始 / 结束。用户看到的是「正在整理上下文…」，不是卡死。
  factory AgentEvent.compacting(bool busy) =>
      AgentEvent._(AgentEventType.compacting, text: busy ? '1' : '0');

  /// 上下文占用（已用 token / 当前有效窗口 token，可选命中缓存的 token 数）。
  ///
  /// 文本格式 `used|window` 或 `used|window|cached`：保持旧的两段格式在
  /// 上游没报缓存时完全不变。
  factory AgentEvent.context(int used, int window, {int? cached}) =>
      AgentEvent._(
        AgentEventType.context,
        text: cached == null ? '$used|$window' : '$used|$window|$cached',
      );
  factory AgentEvent.done() => const AgentEvent._(AgentEventType.done);

  /// 【v1.26.99】「可以接着跑」的停车点，不是错误。
  factory AgentEvent.pause(String m) =>
      AgentEvent._(AgentEventType.pause, text: m);
  factory AgentEvent.error(String m, {bool retryable = false}) =>
      AgentEvent._(AgentEventType.error, text: m, retryable: retryable);
}

class AssistantAgent {
  AssistantAgent({
    required this.profile,
    this.presetId,
    this.webSearchEnabled = false,
    this.memoryEnabled = false,
    this.modelThinking = true,
    this.sessionId,
  });

  final AiProfile profile;

  /// 本轮运行时探到的上游上下文窗口（优先于档案里的默认值）。
  int _resolvedContextWindow = 0;

  /// 上下文溢出时临时折半的窗口次数（只影响本轮，不改写用户档案）。
  int _contextWindowShrink = 0;

  /// 上一轮真实 prompt_tokens 与离线估算值，用来校准中文/工具结果的偏差。
  /// 例：估算 10K、上游回 15K → 估算偏小 1.5 倍，下一轮预算按 1.5 倍收紧。
  int _lastPromptTokens = 0;
  int _lastPromptEstimate = 0;

  /// 探测失败后的冷却表：避免上游不提供 `/models` 窗口时每句话都白等几秒。
  static final Map<String, DateTime> _contextProbeFailedAt = {};

  /// 【v1.30.4】本轮是否让模型先想再答（对话页动作条上的「思考」开关）。
  ///
  /// 关掉时请求里带 `reasoning_effort: none`，模型直接出结果 —— 扒书、改一行
  /// 代码这类机械活省掉几十秒的思考时间；开着时按各渠道默认档位思考。
  final bool modelThinking;

  /// 【v1.26.61】本轮是否启用「AI 记忆」。
  ///
  /// 开启时：注册记忆工具 + 把已记住的内容注入系统提示。关闭时两者都不做，
  /// 模型完全感知不到记忆的存在（用户关掉开关后的行为要干净，不能只是「不写
  /// 但还在读」）。
  final bool memoryEnabled;

  /// 这一轮所属的会话 id。工具执行时若需要「只影响当前对话」的语义
  /// （例如后台全源扫描的进度卡只该出现在发起的对话里），从这里取。
  final String? sessionId;

  /// 本次运行稳定的 Prompt Cache 亲和键：同一会话的每一轮（含工具回环、
  /// 失败续跑）都复用同一个值，上游才能持续命中相同前缀的缓存。
  late final String _promptCacheKey =
      LlmFcClient.cacheKeyForSession(sessionId);

  /// 可选的写作专家 id（来自旧 AI 写作工作台的提示词迁移）。
  /// 选中后把该专家的 system 段追加到基础提示词，工具不变。
  final String? presetId;

  /// 【v1.26.6】是否注册「联网搜索」工具（`web_search`）。
  ///
  /// 关着时模型**看不到**这个工具，自然也不会调——这就是「联网开关」的落地。
  /// 开着才把 [WebTools] 拼进工具集，并在系统提示里补一句「可用联网搜索」。
  final bool webSearchEnabled;

  /// 安装包自带的基础工具集（一个实例内注册一次）。联网 / 记忆工具按开关动态加入。
  ///
  /// 【v1.26.88】这里只是**基础**：真正发给模型的是 [_tools]，它在此之上应用
  /// 了 `tool_patch` 打的补丁（停用 / 改说明 / 改参数 / 新建 HTTP 或别名工具）。
  late final List<Tool> _baseTools = [
    ...ReaderTools.all(),
    ...ShelfTools.all(),
    ...SearchTools.all(),
    ...PaperTools.all(),
    ...ConvertTools.all(),
    ...ArtifactTools.all(),
    ...BookReadTools.all(),
    ...SourceTools.all(),
    ...ScrapeTools.all(),
    // 【v1.28.1】扒书四步状态机（问清 → 给链接等确认 → 确认就扒 → 扒完请校对）。
    // 单独一支 `all()`，不并进 `ScrapeTools.all()`，免得和章数核对工具的改动撞车。
    ...ScrapePlanTools.all(),
    // 【v1.26.66】封面：抓来的书常常一个封面都没有，AI 要能替他找几张来挑。
    ...CoverTools.all(),
    // 【v1.26.68】后台任务 + 磁盘缓存：让 AI 看得见「谁在后台干活」、
    // 报得出缓存占多少、按范围清缓存。
    ...MaintenanceTools.all(),
    // 【v1.26.68】整本书摘要：批量读 → 分段小模型摘要 → 归并，一条龙。
    ...SummarizeTools.all(),
    // 【v1.26.73】诊断：读运行时错误日志帮用户定位 bug。
    ...DiagnoseTools.all(),
    // 【v1.26.88】热补丁：AI 可以临时改工具集 / 加 HTTP 工具，用户可一键恢复默认。
    ...ToolPatchTools.all(),
    // 【v1.26.61】AI 记忆工具只在开关打开时注册 —— 关掉后模型看不到 remember/forget，
    // 自然也不会往记忆里写东西。
    if (memoryEnabled) ...MemoryTools.all(),
    // 【v1.26.42】抓页面常驻：搜书 / 造源这条链路的地基，不受联网搜索开关管。
    // 【v1.26.64】带上本轮台账：同一个页面 / 同一个搜索词本轮只真抓一次。
    ...WebTools.fetch(fetchLog: _fetchLog),
    // 【v1.29.1】`web_article` 与 `web_fetch` 并列注册：手工扒一章时只留正文，
    // 一页少烧几千 token。两者共享同一个 `fetchLog`，同页只真抓一次。
    ...WebTools.article(fetchLog: _fetchLog),
    // 【v1.29.2】「自动识别网页下载按钮 → 下载 TXT → 直接入库」一步到位。
    ...TxtFetchTools.all(),
    // 【v1.29.1】逐章扒取（旧称「古法」）：`manual_book_ensure`（建壳铺 N 章）+ `manual_chapter_write`
    // （按章号写进指定章）。最笨的路子 —— 一页一页复制粘贴，但抓不到时它必成。
    // 单独一组，不并进 `ScrapeTools.all()`，免得和批量抓取的改动撞车。
    ...ManualScrapeTools.all(),
    // 【v1.29.1】写作模块：11 个工具，读写用户自己的「作品」目录（`files/writing/`）。
    // 一次只写一章、整篇覆盖带 `baseRevision` 乐观锁、改段落按段序号还原其余字节。
    // 和书架上的书不共用表 —— AI 改稿的写权限不该波及几百本抓来的书。
    ...WritingTools.all(),
    if (webSearchEnabled) ...WebTools.all(fetchLog: _fetchLog),
  ];

  List<Tool> _tools = const [];
  Map<String, Tool> _byName = const {};

  /// 上一次解析补丁时的版本号。补丁一变就重建，保证「AI 改完这一轮就能用」。
  int _patchRev = -1;

  /// 补丁没生效的原因（例如「停用了一个不存在的工具」）。会进系统提示，
  /// 免得模型以为自己改成功了。
  List<String> _patchNotes = const [];

  /// 真正生效的工具集：基础集 + 补丁。
  ///
  /// 每次访问都顺手检查补丁版本 —— 代价是几次整数比较，换来的是「AI 刚加的
  /// 工具，下一次请求就出现在 tools 数组里」。否则模型这一轮改完、下一轮还
  /// 看不到，会反复重试同一条 `tool_patch`，看起来像卡住了。
  List<Tool> get _toolsView {
    _syncToolPatches();
    return _tools;
  }

  /// 补丁版本变了就重建工具集（含 `_byName` 索引）。
  void _syncToolPatches() {
    final book = ToolPatchBook.instance;
    if (book.revision == _patchRev) return;
    final applied = applyToolPatches(_baseTools, book.patches);
    _tools = applied.tools;
    _byName = {for (final t in applied.tools) t.name: t};
    _patchNotes = applied.notes;
    _patchRev = book.revision;
  }

  LlmFcClient? _client;

  /// 【v1.26.64】本轮抓页台账：同一个 URL / 同一个搜索词本轮只真抓一次。
  /// 一轮一个实例、一轮一清（见 [_runImpl] 开头的 clear）。
  final TurnFetchLog _fetchLog = TurnFetchLog();

  /// 【v1.26.92】用户这一轮的原话（给检索类工具的拒绝话术用）。
  String _turnUserText = '';

  /// 本轮累计命中长任务工具的次数（按单个工具调用计）。
  ///
  /// 【扒书档】用来判断「这一轮是不是真在扒书」：累计 ≥ 3 次就进无上限档，
  /// 同时也是 [_isScrapeMode] 的依据之一（> 0 即算在扒书）。
  int _longTaskHits = 0;

  /// 【v1.26.16】每轮模型调用**开始前**的回调。
  ///
  /// 运行器用它判断「运行中被插进来的话，这一轮是否已经带进上下文」——
  /// 带进去了就不必在收尾后另起一轮，避免同一句话被答两遍。
  void Function(List<ChatMessage> messages)? onRoundStart;

  /// 摘要开始 / 结束时回调（几秒的静默期，界面得有个说法）。
  void Function(bool busy)? onCompacting;

  /// 用户点了停止。true 时不再发起下一轮、不再执行剩余工具。
  bool _cancelled = false;

  /// 【v1.26.61】本轮开始时读到的记忆正文（空串 = 没有记忆 / 开关关闭）。
  ///
  /// 在 [run] 里**一次性**读出来存这里，`_systemPrompt()` 每轮直接用 ——
  /// 记忆是文件，每轮都读盘既慢又可能在一轮中途被改得前后不一致。
  String _memoryBlock = '';

  bool get cancelled => _cancelled;

  /// 停止本次运行。正在进行的 HTTP 请求无法中断（dart:io 没给取消句柄），
  /// 但它的结果会被丢弃，也不会据此继续调工具。
  void cancel() {
    _cancelled = true;
  }

  /// 立刻掐断在飞的请求（配合 [cancel] 用，不会单独生效）。
  ///
  /// [cancel] 只决定「不再执行工具、不再续轮」，HTTP 流还在继续吐字；
  /// 用户按了停止却要等几十秒才安静，那段时间的 token 是白烧的。
  void abort() {
    _cancelled = true;
    _client?.abort();
  }

  /// 普通对话一轮最多调几次工具。6 次够收敛：看一眼、查一次、改一处、回一句。
  static const int _maxRounds = 6;

  /// 长任务一轮给几次。
  ///
  /// 【为什么单独一档】扒整本书的正常节奏是：看页面 → 试抓 3 章 → 全量抓 →
  /// 交付说明。中间任何一步失败（选择器不对、目录要换个地址拿）都要多几个
  /// 往返。6 次在扒书上根本不够 —— 用户看到的就是「扒到一半 AI 说先停一下」。
  ///
  /// 40 不是随便定的：一次全量抓 800 章要 5~10 分钟，模型在等工具返回期间
  /// 不会产生新 token，所以「轮次多」不等于「烧 token 多」。真正的风险是
  /// 死循环，40 次足够把任何正常任务走完，也足够让死循环自己暴露。
  static const int _longTaskRounds = 40;

  /// 哪些工具一调就是几分钟（扒整本、下整本、批量同步、逐页抓取）。
  ///
  /// 命中这些工具之后，本轮就不再按 6 次收口 —— 用户说的「别扒一半停了」
  /// 正是这个：他不需要我半路总结，他需要书。
  ///
  /// 【白名单扩容】用户实测「调到第 6 个工具就被掐断」，说明他实际用的往往是
  /// `web_fetch` + `web_article` 一个个网页地扒，而旧白名单只认 `scrape_book`
  /// 这几个，压根没命中。这里把**所有扒书 / 网页相关工具**都收进来。
  static bool isLongTaskTool(String toolName) => const {
    // 整本抓 / 下 / 订阅
    'scrape_book',
    'fetch_novel',
    'download_novel',
    'source_subscribe',
    // 网页链路（用户可能在用 web_fetch + web_article 一个个网页地扒）
    'web_fetch',
    'web_search',
    'web_article',
    'probe_downloads',
    // 整本书的读取 / 校对 / 导出 / 导入
    'read_book_text',
    'audit_book_chapters',
    'export_book',
    'shelf_import',
    'summarize_book',
    'book_repair',
    'book_health',
    // 扒书四步状态机
    'scrape_plan',
    'propose_book_covers',
  }.contains(toolName);

  static bool _isLongTask(String toolName) => isLongTaskTool(toolName);

  /// 用户这句话是不是一开口就要扒书 / 整本下载（用于提前拉起后台保活）。
  ///
  /// 与 [_isScrapeMode] 共用同一套关键词判据；AgentRunner 在 start 时调用，
  /// 不等模型第一次 tool_calls 才开前台服务 —— 否则用户发完就锁屏，
  /// 探测目录的那几十秒已经被系统挂起了。
  static bool looksLikeScrapePrompt(String text) {
    if (text.isEmpty) return false;
    return const [
      '扒',
      '下载',
      '抓',
      '全书',
      'TXT',
      'txt',
      '整本',
      '离线看',
    ].any(text.contains);
  }

  /// 本轮是不是在「扒书」（用于决定要不要注入极简说话指令）。
  ///
  /// 判据两条（任一命中即算）：
  ///   1. 用户这一轮原话里出现「扒 / 下载 / 抓 / 全书 / TXT」这类词；
  ///   2. 这一轮已经调过扒书 / 网页工具（[_isLongTask] 命中过）。
  ///
  /// 第 2 条用「累计命中次数 > 0」而不是「深度档」，是因为扒书的**第一步**
  /// 就该极简：一开口就是「我准备先看目录再逐章抓…」正是用户想砍掉的那段。
  bool get _isScrapeMode {
    if (_longTaskHits > 0) return true;
    return looksLikeScrapePrompt(_turnUserText);
  }

  /// 运行一轮对话，产出事件流（逐字 delta 实时上屏）。
  ///
  /// [sessionId] 是这一轮对话所属的会话。**必须**在 `run()` 时绑定，且整轮
  /// 只用它，不再读 `SessionStore.instance.current`：
  /// 用户完全可以在模型还在回答时切去另一个历史会话，若这里继续跟随
  /// `current`，后面的 delta / 工具结果就会写进那个被切过去的会话
  /// （「输出结果会出现在另一个历史记录中」的根因）。
  ///
  /// 传 null 时退化为「用当前会话」，兼容旧调用方。
  Stream<AgentEvent> run(
    String userText, {
    String? sessionId,
    bool reuseTurn = false,
  }) {
    final ctrl = StreamController<AgentEvent>();
    _runImpl(userText, ctrl, sessionId, reuseTurn).whenComplete(() {
      if (!ctrl.isClosed) ctrl.close();
    });
    return ctrl.stream;
  }

  /// 首次对话前向上游 `/models` 问一次当前模型的真实上下文窗口并写回档案。
  ///
  /// 用户要求「默认别只给很小的上限，要拉上游最高限制」：只在设置页探测不够，
  /// 打开聊天就直接开扒时也要先拿到窗口。拿不到就回退默认 128K，并冷却 10 分钟
  /// 避免每个回合都阻塞等一次超时。
  Future<void> _resolveContextWindow() async {
    if (profile.contextWindow > 0) {
      _resolvedContextWindow = profile.contextWindow;
    }
    // 窗口和模型输出上限都齐了才跳过；旧档案只有窗口、没有输出上限，下次
    // 开聊顺手补一次（拉不到就走下面的 10 分钟冷却）。
    if (profile.contextWindow > 0 && profile.modelMaxOutput > 0) return;
    final key = '${profile.baseUrl.trim()}|${profile.model.trim()}';
    final failedAt = _contextProbeFailedAt[key];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < const Duration(minutes: 10)) {
      return;
    }
    try {
      final info = await LlmFcClient.fetchModelInfo(
        baseUrl: profile.baseUrl,
        apiKey: profile.apiKey,
        model: profile.model,
        timeout: const Duration(seconds: 4),
      );
      final cw = info?.contextWindow;
      final out = info?.maxOutputTokens;
      final hasCw = cw != null && cw > 0;
      final hasOut = out != null && out > 0;
      if (hasCw) _resolvedContextWindow = cw;
      if (hasCw || hasOut) {
        _contextProbeFailedAt.remove(key);
        AiProfile? live;
        for (final p in ProfileStore.instance.profiles) {
          if (p.id == profile.id) {
            live = p;
            break;
          }
        }
        if (live != null) {
          var next = live;
          if (hasCw && live.contextWindow == 0) {
            next = next.copyWith(contextWindow: cw);
          }
          if (hasOut) {
            next = next.copyWith(modelMaxOutput: out);
            // 旧默认 4096 对上了上游输出上限：自动抬到 16K（不超过上游），
            // 用户自己改过 maxTokens 的尊重用户选择。
            if (live.maxTokens == 4096 && out > 4096) {
              next = next.copyWith(
                maxTokens: out > 16384 ? 16384 : out,
              );
            }
          }
          if (next != live) await ProfileStore.instance.upsert(next);
        }
      }
      // 一个都没公布：进冷却，别每句都白等一轮超时。
      if (!hasCw && !hasOut) {
        _contextProbeFailedAt[key] = DateTime.now();
      }
    } catch (_) {
      _contextProbeFailedAt[key] = DateTime.now();
    }
  }

  /// [reuseTurn] 为 true 表示「重新生成」：**不**新开一轮、**不**重写用户消息，
  /// 而是接着该轮最新分支里已有的用户提问继续答（分支由调用方先建好）。
  Future<void> _runImpl(
    String userText,
    StreamController<AgentEvent> ctrl,
    String? boundSessionId,
    bool reuseTurn,
  ) async {
    final store = SessionStore.instance;
    // 【性能卡 C3】启动期会话正文是懒加载的：跑一轮之前先确保就绪入口完成，
    // 否则 current / byId 读到的是空内存态。并发调用共用同一次读盘。
    await store.ensureLoaded();
    // 【v1.26.92】记下用户这一轮的原话：检索类工具拒绝「单字检索」时要能把
    // 用户给的书名整串引回去，模型照着抄才不会继续拆。
    _turnUserText = userText;
    // 【扒书档】本轮重置长任务命中计数（续跑时也要重算 —— 续跑是新的 agent 实例，
    // 这里显式归零保证语义清晰）。
    _longTaskHits = 0;
    // 【v1.26.64】本轮开始清空抓页台账：上一轮抓过的页面，这一轮要能重新抓
    // （用户可能就是要看最新更新）。台账只在「这一轮」内生效。
    _fetchLog.clear();
    // 【v1.26.61】本轮开始就把记忆读出来（开关关闭则不读）。放在最前面，
    // 后面每轮请求都复用它，避免多轮里反复读盘、也避免一轮中途文件被改。
    _memoryBlock = '';
    if (memoryEnabled) {
      try {
        _memoryBlock = await AgentMemory.instance.promptBlock();
      } catch (_) {
        _memoryBlock = '';
      }
    }
    // 绑定本轮会话：优先用调用方给的 id；没给就取当前，并把它固化下来，
    // 之后全程按这个 id 定位，绝不再碰 `current`。
    final sid = boundSessionId ?? store.current?.id;
    // 这一轮在会话里的位置（append 用户消息后它就是最后一轮）。
    int turnIndex;
    if (reuseTurn) {
      turnIndex = (store.byId(sid ?? '')?.turns.length ?? 1) - 1;
    } else {
      await store.append(
        ChatMessage.user(userText),
        userTextForTitle: userText,
        sessionId: sid,
      );
      turnIndex = (store.byId(sid ?? '')?.turns.length ?? 1) - 1;
    }
    final branchIndex =
        (store.byId(sid ?? '')?.turns.elementAtOrNull(turnIndex)?.active) ?? 0;

    // 第一次真正开聊时自动探测上游模型的上下文窗口（已检测过则秒过）。
    await _resolveContextWindow();

    _client = LlmFcClient(
      baseUrl: profile.baseUrl,
      apiKey: profile.apiKey,
      model: profile.model,
      maxTokens: profile.effectiveMaxTokens,
      thinking: modelThinking,
      promptCacheKey: _promptCacheKey,
    );

    onCompacting = (b) {
      if (!ctrl.isClosed) ctrl.add(AgentEvent.compacting(b));
    };

    // 提前上报一次上下文占用：即便第一轮还没回包，顶栏也能显示当前估算。
    // 之后每轮组完消息会更新估算值，收到上游 usage 后再用真实 prompt_tokens 校准。

    try {
      // 【扒书档】用分级预算替代固定轮次上限：
      //   · 普通对话 6 次；
      //   · 命中一次扒书 / 网页工具 → 40 次；
      //   · 累计命中 ≥ 3 次 → 无限档（roundLimit == null），不再因轮次暂停。
      // 真正的兜底是「空转 8 次」/「超时 45 分钟」，见 [RoundBudget]。
      final budget = RoundBudget(
        normalRoundLimit: _maxRounds,
        longTaskRoundLimit: _longTaskRounds,
      )..startClock();
      for (var round = 0; ; round++) {
        if (_cancelled) break;
        // 停判据：轮次到顶（普通 / 长任务档）或空转 / 超时（无限档兜底）。
        // 无限档时 roundLimit 为 null，「轮次到顶」恒不成立，只有空转 / 超时能停。
        final limit = budget.roundLimit;
        if (limit != null && round >= limit) break;
        if (budget.exhausted) break;
        budget.onRound();
        var messages = await _buildMessages(sid);
        // 把这一轮真正要发出去的消息交给运行器：它据此判断「运行中插进来的话
        // 是否已经在里面」。这样不需要靠时间猜，插话一定不会被漏答，也不会
        // 被答两遍。
        onRoundStart?.call(messages);
        _emitPredictedContext(ctrl, messages);
        final buf = StringBuffer();
        final thinkBuf = StringBuffer();
        // 这一轮的墙钟耗时：从发请求到流结束（含工具调用前的思考）。
        // 用户问「怎么这么慢」时，这里就是唯一能回答他的数字。
        final roundWatch = Stopwatch()..start();
        FcReply reply;
        var sentEstimate = ContextCompactor.estimateMessages(messages);
        try {
          while (true) {
            try {
              reply = await _client!.streamChat(
                messages,
                tools: [for (final t in _toolsView) t.toOpenAiSpec()],
                temperature: profile.temperature,
                onDelta: (c) {
                  buf.write(c);
                  if (!ctrl.isClosed) ctrl.add(AgentEvent.delta(c));
                },
                onReasoning: (c) {
                  thinkBuf.write(c);
                  if (!ctrl.isClosed) ctrl.add(AgentEvent.reasoning(c));
                },
              );
              break;
            } on LlmAborted {
              // 用户点了停止。**已经吐出来的内容要留住** —— 他盯着屏幕看了半天，
              // 按一下停止就全没了，那是最难受的一种「丢数据」。
              final partial = partialReply(
                text: buf.toString(),
                reasoning: thinkBuf.toString(),
                model: profile.model,
              );
              if (partial != null) {
                await store.appendToBranch(
                  partial,
                  sessionId: sid ?? '',
                  turnIndex: turnIndex,
                  branchIndex: branchIndex,
                );
              }
              if (!ctrl.isClosed) ctrl.add(AgentEvent.done());
              return;
            } catch (e) {
              // 上游报上下文超限：说明我们估的窗口/预算偏大（常见于中转把
              // 真实窗口改小，或 /models 没公布窗口用了默认 128K）。不要直接
              // 把 400 甩给用户：折半窗口、强制压缩最早一段，再试一次。
              if (e is LlmFcException &&
                  e.isContextOverflow &&
                  !_cancelled &&
                  buf.isEmpty &&
                  thinkBuf.isEmpty &&
                  _contextWindowShrink < 2) {
                _contextWindowShrink++;
                _lastPromptTokens = 0;
                _lastPromptEstimate = 0;
                messages = await _buildMessages(sid, forceCompact: true);
                onRoundStart?.call(messages);
                sentEstimate = ContextCompactor.estimateMessages(messages);
                _emitPredictedContext(ctrl, messages);
                continue;
              }
              // 流已经开始吐字后中断（60 秒没新数据 / 连接被上游掐断）：
              // 不重放请求（会把同一段再吐一遍），先把已收到的半截写进历史，
              // 再给用户一个「重试继续」的明确提示。
              if (e is LlmStreamInterrupted &&
                  (buf.isNotEmpty || thinkBuf.isNotEmpty)) {
                final partial = partialReply(
                  text: buf.toString(),
                  reasoning: thinkBuf.toString(),
                  model: profile.model,
                );
                if (partial != null) {
                  await store.appendToBranch(
                    partial,
                    sessionId: sid ?? '',
                    turnIndex: turnIndex,
                    branchIndex: branchIndex,
                  );
                }
                if (!ctrl.isClosed) {
                  ctrl.add(
                    AgentEvent.error(
                      '${chatErrorText(e)}；已保留已经收到的内容，点重试可以接着问。',
                      retryable: true,
                    ),
                  );
                }
                return;
              }
              // 别把 `ClientException with SocketException…` 原样甩给用户：
              // 翻成「连不上接口地址 —— 检查设置里的…」，原文留在末尾备查。
              // 连接层/429/5xx 这类瞬时失败标成 retryable，交给运行器自动续跑；
              // 鉴权、参数、上下文超限不续，直接把可操作的错误给用户。
              if (!ctrl.isClosed) {
                ctrl.add(
                  AgentEvent.error(
                    chatErrorText(e),
                    retryable: _isAutoRetryableError(e),
                  ),
                );
              }
              return;
            }
          }
        } finally {
          roundWatch.stop();
        }

        // 用上游真实 usage 校准离线估算：prompt_tokens 比估算多，下一轮预算
        // 会按同样比例收紧；反过来估算偏保守时就放宽。中转不返回 usage 的
        // 继续用原估算，不瞎编。
        final actualPrompt = reply.promptTokens;
        if (actualPrompt != null && actualPrompt > 0) {
          _lastPromptTokens = actualPrompt;
          _lastPromptEstimate = sentEstimate;
          if (!ctrl.isClosed) {
            ctrl.add(
              AgentEvent.context(
                actualPrompt,
                _effectiveWindow(),
                cached: reply.cachedTokens,
              ),
            );
          }
        }
        // 【v1.26.99】模型一个字都没吐、也没要求调工具 —— 这不是「答完了」，
        // 是「没响应」。旧代码这里直接 done()，界面上什么都不弹，用户只看到
        // 转圈停住，不知道是模型哑了还是自己网断了。现在明说一句，并且**不**
        // 落一条空的 assistant 消息（空 assistant 会让下一轮模型以为自己
        // 刚才说了句没说出口的话，越聊越偏）。
        if (!reply.hasToolCalls &&
            buf.toString().trim().isEmpty &&
            thinkBuf.toString().trim().isEmpty) {
          if (!ctrl.isClosed) {
            ctrl.add(
              AgentEvent.error(
                '模型没响应 —— 这次一条内容都没返回。重试一次；'
                '连着两次都空，就换个模型名或换个接口试试。',
                retryable: true,
              ),
            );
          }
          return;
        }
        // 记录 assistant 消息（含工具调用）
        final assistantMsg = ChatMessage(
          role: 'assistant',
          content: buf.toString(),
          toolCalls: reply.toolCalls,
          elapsedMs: roundWatch.elapsedMilliseconds,
          promptTokens: reply.promptTokens,
          completionTokens: reply.completionTokens,
          cachedTokens: reply.cachedTokens,
          reasoning: reply.reasoning.isNotEmpty
              ? reply.reasoning
              : thinkBuf.toString(),
          // 时间戳在这里取：此刻就是「这句话生成完」的时刻。写进消息而不是
          // 会话，是因为一轮里可能有多条 assistant（工具前后各一段）。
          at: DateTime.now().millisecondsSinceEpoch,
          model: profile.model,
        );
        final written = await store.appendToBranch(
          assistantMsg,
          sessionId: sid ?? '',
          turnIndex: turnIndex,
          branchIndex: branchIndex,
        );
        // 会话被删了：这一次追加连同后面的工具结果都没地方落。继续跑下去
        // 只会白烧 token（用户看不到任何东西），直接收工。
        if (written == null) {
          if (!ctrl.isClosed) ctrl.add(AgentEvent.done());
          return;
        }

        if (!reply.hasToolCalls) {
          if (!ctrl.isClosed) ctrl.add(AgentEvent.done());
          return;
        }

        // 用户刚点了停止：已经生成的内容照常留在会话里（他看得见），
        // 但工具一个都不执行 —— 否则「停止」等于没停。
        if (_cancelled) {
          if (!ctrl.isClosed) ctrl.add(AgentEvent.done());
          return;
        }

        // 执行工具
        for (final call in reply.toolCalls) {
          if (_cancelled) break;
          // 长任务工具：抬上限 / 计入深度档（累计 ≥3 次进无限档）。
          final isLong = _isLongTask(call.name);
          if (isLong) _longTaskHits++;
          if (!ctrl.isClosed) ctrl.add(AgentEvent.toolStart(call));
          final result = await _invoke(call, sid, (text) {
            // 进度只送界面；ctrl 已关（用户点了停止）就丢掉。
            if (!ctrl.isClosed) ctrl.add(AgentEvent.toolProgress(call, text));
          });
          if (!ctrl.isClosed) ctrl.add(AgentEvent.toolResult(call, result));
          await store.appendToBranch(
            ChatMessage.tool(call.id, _toolResultJson(result)),
            sessionId: sid ?? '',
            turnIndex: turnIndex,
            branchIndex: branchIndex,
          );
          // 空转判据：失败、或只是「本轮缓存命中」都不算拿到新东西。
          final noNew = !result.ok || _isCacheHitMessage(result.message);
          budget.onTool(
            isLongTask: isLong,
            outcome: noNew ? ToolOutcome.noNew : ToolOutcome.success,
          );
        }
        // 继续下一轮：模型看到工具结果后生成最终答复
      }
      // 走到这里的原因只可能是：用户取消 / 轮次到顶（普通 / 长任务档）/
      // 空转或超时（无限档兜底）。都通过 [pause] 续跑卡让用户「继续」。
      if (!_cancelled && !ctrl.isClosed) {
        // 【v1.26.99】轮次用尽 / 卡住都不是「出错」。旧实现走
        // `AgentEvent.error`，跟真报错共用同一个通道 —— 界面上只能弹成一块
        // 红框，那个框只认一个「重试」按钮，而「重试」会先删掉这一轮再重发，
        // 于是已经跑出来的回答连同前面的对话一起消失。用户看到的就是「一停下
        // 就重试、一重试前面就没了」。
        //
        // 现在改用专门的 [pause] 通道：界面上是「可以接着跑」的续跑卡，
        // 点一下就在**这一轮的原分支上**接着往下做，不删、不重发、不丢前面。
        ctrl.add(AgentEvent.pause(_pauseTextFor(budget)));
      }
      if (!ctrl.isClosed) ctrl.add(AgentEvent.done());
    } catch (e) {
      // 工具/落盘等非模型调用抛出来的错也走同一层翻译：用户看到的要是
      // 「该干什么」，不是一句英文异常名。
      if (!ctrl.isClosed) ctrl.add(AgentEvent.error(chatErrorText(e)));
    } finally {
      _client?.dispose();
      _client = null;
    }
  }

  /// 停车时给用户看的话。
  ///
  /// 【无轮次上限后】扒书档不会再因「轮次用尽」暂停，所以这里只剩三种来源：
  ///   · 空转 / 超时（[RoundBudget.pauseReason]，已经是完整的一句话）；
  ///   · 普通对话 / 长任务档把轮次用光（极少见，兜底一句）；
  ///   · 用户主动取消不算暂停（`_cancelled` 已在上面挡掉）。
  String _pauseTextFor(RoundBudget budget) {
    final reason = budget.pauseReason;
    if (reason != null) return reason;
    // 走到这里说明是「轮次到顶」把循环退出条件满足了（普通 6 / 长任务 40）。
    final lim = budget.roundLimit ?? budget.rounds;
    if (budget.longTaskHits > 0) {
      return '这一轮连着跑了 $lim 趟还没走完，先停一下。点「继续」我接着往下做。';
    }
    return '这一轮连续调了 $lim 次工具，先停在这里。点「继续」我接着往下做。';
  }

  static bool _isAutoRetryableError(Object e) {
    if (e is LlmAborted) return false;
    if (e is LlmFcException) return e.isAutoRetryable;
    return false;
  }

  /// 这条工具结果是不是「本轮缓存命中」（= 没拿到新东西，算空转）。
  ///
  /// 抓页 / 搜书工具命中本轮回炉缓存时，会在 message 里明说「本轮的缓存」
  /// 「已经抓过了」「已经搜过了」—— 这类调用对一个死循环来说和失败等价：
  /// 它不带来任何新信息，模型却以为自己在推进。
  static bool _isCacheHitMessage(String message) {
    if (message.isEmpty) return false;
    return message.contains('本轮的缓存') ||
        message.contains('已经抓过了') ||
        message.contains('已经搜过了') ||
        message.contains('与上次相同') ||
        message.contains('内容与上次完全相同');
  }

  Future<OpResult> _invoke(
    ToolCallReq call,
    String? sessionId, [
    void Function(String text)? onProgress,
  ]) async {
    // 先刷一次视图：补丁可能刚在上一轮工具调用里被改过，而 `_byName` 还是旧的
    //（那样 AI 新建的工具自己就调不到，会以为「加了但没用」）。
    _syncToolPatches();
    final tool = _byName[call.name];
    if (tool == null) {
      return OpResult.fail('未知工具 ${call.name}');
    }
    final args = ToolArgs.parse(call.arguments)
        .withSession(sessionId)
        .withProgress(onProgress)
        .withKnownTools(_byName.keys.toSet())
        // 【v1.26.92】把用户原话带给工具：搜书类工具拒绝单字检索时，
        // 要能直接引用「用户给的是 XX」，模型才对得回原文。
        .withUserText(_turnUserText);
    try {
      return await tool.run(args);
    } catch (e) {
      return OpResult.fail('执行 ${call.name} 出错：$e');
    }
  }

  String _toolResultJson(OpResult r) {
    // 给模型的工具结果：ok + message + 必要数据
    return jsonEncode({
      'ok': r.ok,
      'message': r.message,
      if (r.data != null) 'data': r.data,
    });
  }

  /// 组装发给模型的消息：system（含滚动摘要）+ 游标之后的历史。
  ///
  /// 按 [sessionId] 取会话，不读 `current`——保证中途切换会话也不会把
  /// 别处的消息混进本轮上下文。
  ///
  /// 【v1.26.21】历史太长时先摘要再发：`clipHistory` 只会截断，被砍掉的往往是
  /// 「用户第 3 轮说过的设定」，砍到第 20 轮模型就开始跑偏。这里把最早的一段
  /// 压成四段式摘要（目标 / 已定事实 / 已完成 / 待办），游标往前推，摘要存盘。
  /// 当前有效上下文窗口：探测值/档案值，遇到上游明确报超限时本轮折半。
  /// 最低 16K，避免连续折半把窗口压成没法干活的几千 token。
  int _effectiveWindow() {
    var w = _resolvedContextWindow > 0
        ? _resolvedContextWindow
        : profile.effectiveContextWindow;
    for (var i = 0; i < _contextWindowShrink; i++) {
      w = w ~/ 2;
      if (w < 16000) w = 16000;
    }
    return w;
  }

  /// 真实 prompt_tokens / 离线估算的比例；没拿到真实用量时为 1.0。
  double get _estimateScale {
    if (_lastPromptTokens <= 0 || _lastPromptEstimate <= 0) return 1.0;
    final r = _lastPromptTokens / _lastPromptEstimate;
    if (!r.isFinite) return 1.0;
    if (r < 0.5) return 0.5;
    if (r > 2.0) return 2.0;
    return r;
  }

  /// 本轮用于比较 `estimateMessages` 的预算（已按真实用量校准）。
  int _effectiveTokenBudget() {
    final nominal = ContextCompactor.budgetForWindow(
      _effectiveWindow(),
      maxOutputTokens: profile.effectiveMaxTokens,
    );
    return ContextCompactor.applyEstimateScale(nominal, _estimateScale);
  }

  void _emitPredictedContext(
    StreamController<AgentEvent> ctrl,
    List<ChatMessage> messages,
  ) {
    if (ctrl.isClosed) return;
    final used =
        (ContextCompactor.estimateMessages(messages) * _estimateScale).round();
    ctrl.add(AgentEvent.context(used, _effectiveWindow()));
  }

  Future<List<ChatMessage>> _buildMessages(
    String? sessionId, {
    bool forceCompact = false,
  }) async {
    // 【性能卡 C3】懒加载兜底：组上下文前确保会话正文已读入。
    await SessionStore.instance.ensureLoaded();
    final session = sessionId == null
        ? SessionStore.instance.current
        : SessionStore.instance.byId(sessionId);
    final all = session?.messages ?? const <ChatMessage>[];
    final sid = session?.id ?? '';
    // 上下文预算按上游窗口动态算（1M 窗口可用约 850K，128K 窗口约 109K），
    // 再用上一轮真实 prompt_tokens 校准估算偏差；不再用固定的 24K。
    final tokenBudget = _effectiveTokenBudget();

    // 1) 取已有摘要，并校验游标底下的历史没被改过。
    //    分支切换 / 重新生成都会改历史，旧摘要骑在新历史上就是纯幻觉。
    var covered = 0;
    var summary = '';
    if (sid.isNotEmpty) {
      final rec = await ContextSummaryStore.instance.get(sid);
      if (rec != null &&
          rec.covered > 0 &&
          rec.covered <= all.length &&
          ContextCompactor.fingerprint(all[rec.covered - 1]) == rec.hash) {
        covered = rec.covered;
        summary = rec.text;
      }
    }

    // 2) 仍然超预算就往前推游标。一轮最多压两段：一次请求里串三次摘要，
    //    用户会以为 App 卡死了。
    //    forceCompact：上游已经报 context overflow，即便本地估算没超也强制
    //    把最早的一段压掉，再重试一次请求。
    if (sid.isNotEmpty) {
      for (var step = 0; step < 2; step++) {
        final tail = all.sublist(covered);
        final split = ContextCompactor.nextSplit(
          tail,
          budget: tokenBudget,
          force: forceCompact && step == 0,
        );
        if (split == null) break;
        // 摘要要走一次完整请求（几秒钟）。这几秒里界面上什么都不动，
        // 用户会以为卡死了反复点发送 —— 通知一声。
        onCompacting?.call(true);
        String? merged;
        try {
          merged = await _summarize(summary, tail.sublist(0, split));
        } finally {
          onCompacting?.call(false);
        }
        if (merged == null) break; // 摘要失败：退回截断，绝不挡住回答
        summary = merged;
        covered += split;
        await ContextSummaryStore.instance.put(
          sid,
          ContextSummary(
            covered: covered,
            text: summary,
            hash: ContextCompactor.fingerprint(all[covered - 1]),
            at: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
    }

    // 3) 条数上限照旧兜底：摘要没成的时候还得靠它。
    // 条数窗口只在前几轮起约束作用：一旦摘要游标推起来了，它就**不该**再
    // 砍尾巴 —— 那样等于摘要器白干（刚压进去的内容又被条数上限切掉一半）。
    //
    // 【扒书档】扒书时工具返回短、轮次多，前面刚确认的目录结构很容易被挤出
    // 窗口。这里按 3 倍放宽（放宽消息条数比放宽 token 便宜得多）。
    // clamp 上限同步放宽到 6000：高窗口模型（128K/1M）不该被 400 条截断。
    final want = _isScrapeMode
        ? profile.contextMessages * 3
        : profile.contextMessages;
    final limit = want < 6 ? 6 : (want > 6000 ? 6000 : want);
    var start = covered;
    if (covered == 0 && all.length > limit) start = all.length - limit;
    // 窗口可能正好切在「assistant(tool_calls) → tool 结果」中间，挪过孤儿。
    start = ContextCompactor.dropOrphanTools(all, start);
    // 摘要器压的是「更早的历史」，尾巴于是可能比 `limit` 长得多。再兜一道
    // 硬预算：万一摘要调用失败了（网络抖动），只剩截断这条路时也不能把
    // 30 条 12k 字的工具结果原样发出去。
    start = ContextCompactor.fitBudget(
      all,
      start,
      budget: tokenBudget,
    );

    final sys = summary.isEmpty
        ? _systemPrompt()
        : '${_systemPrompt()}\n\n'
              '【更早对话的压缩摘要】下面是这次对话前面 $covered 条消息的摘要，'
              '当作你已经知道的事实，不要向用户复述它：\n$summary';
    // 预算内不主动截断旧消息：上游窗口够大时就该把完整历史发过去，
    // 只有真的超过预算（摘要失败 / 单条工具结果异常大）才退回截断。
    return [
      ChatMessage.system(sys),
      ...clipHistory(all.sublist(start), budget: tokenBudget),
    ];
  }

  /// 让模型把「旧摘要 + 新一段历史」合并成新摘要。失败返回 null。
  ///
  /// 用同一个 client（同一套 baseUrl / key / model）：压缩是内部动作，不该
  /// 因为用户配的是便宜模型就换一个更贵的来压。
  Future<String?> _summarize(String previous, List<ChatMessage> chunk) async {
    final client = _client;
    if (client == null || chunk.isEmpty) return null;
    final buf = StringBuffer();
    try {
      await client.streamChat(
        [
          ChatMessage.system(ContextCompactor.systemPrompt),
          ChatMessage.user(ContextCompactor.buildInput(previous, chunk)),
        ],
        tools: const [],
        temperature: 0.2,
        onDelta: buf.write,
      );
    } catch (_) {
      return null;
    }
    final t = buf.toString().trim();
    if (t.isEmpty) return null;
    return t.length > ContextCompactor.maxSummaryChars
        ? ContextCompactor.clipSafe(t, ContextCompactor.maxSummaryChars)
        : t;
  }

  /// 用户按停止时，把「已经生成的那半截」做成一条待落盘的助手消息。
  ///
  /// 返回 null 表示一个字都没有 —— 那时候千万别落盘：历史里会多出一条
  /// 空的 assistant，下一轮请求发过去，模型会以为自己刚才说了句没说出口的话。
  ///
  /// **不带 toolCalls**：停止的语义就是「工具一个都不跑」，落一条带
  /// tool_calls 的消息却不给对应的 tool 结果，网关会直接 400。
  static ChatMessage? partialReply({
    required String text,
    required String reasoning,
    required String model,
  }) {
    if (text.trim().isEmpty && reasoning.trim().isEmpty) return null;
    return ChatMessage(
      role: 'assistant',
      content: text,
      reasoning: reasoning,
      at: DateTime.now().millisecondsSinceEpoch,
      model: model,
    );
  }

  /// 最近多少条消息原样发给模型（不再压缩）。
  static const int keepRecentMessages = 8;

  /// 更早的工具结果保留多少字。
  static const int toolKeepChars = 900;

  /// 更早的助手正文保留多少字（它可能刚写了五千字的一章）。
  static const int textKeepChars = 1600;

  /// 发请求前把历史里过长的正文压短，返回新列表（**不改原消息**）。
  ///
  /// 一轮 `read_book_text` 就是 12000 字，工具结果原样存进历史；不压的话，
  /// 下一轮请求会把上一轮的 12k 字再发一遍，三五轮就顶穿上下文
  /// （DeepSeek 64k token，中文大致 1 字 1 token，读到第 4 章就 400）。
  ///
  /// 最近 [keepRecentMessages] 条原样保留 —— 那通常是「这一问 + 刚拿到的
  /// 工具结果」，压了模型就答不对；更早的只留开头，并明确告诉它「要看细节
  /// 就再调一次工具」，免得它拿半截内容硬编。
  /// [budget] 不为 null 时只在估算 token 超预算后才截断；预算内原样返回，
    /// 避免上游窗口很大时把旧工具结果无谓地砍成 900 字。
    static List<ChatMessage> clipHistory(
      List<ChatMessage> tail, {
      int? budget,
    }) {
      if (budget != null && ContextCompactor.estimateMessages(tail) <= budget) {
        return tail;
      }
      final keepFrom = tail.length > keepRecentMessages
          ? tail.length - keepRecentMessages
          : 0;
    final out = <ChatMessage>[];
    for (var i = 0; i < tail.length; i++) {
      final m = tail[i];
      if (i >= keepFrom || m.role == 'user') {
        out.add(m);
        continue;
      }
      final limit = m.role == 'tool' ? toolKeepChars : textKeepChars;
      if (m.content.length <= limit) {
        out.add(m);
        continue;
      }
      out.add(
        m.withContent(
          '${ContextCompactor.clipSafe(m.content, limit)}\n'
          '…（为省上下文已截断，原文 ${m.content.length} 字；'
          '需要细节就再调一次工具，不要凭这半截猜）',
        ),
      );
    }
    return out;
  }

  String _systemPrompt() {
    final sb = StringBuffer();
    sb.writeln(
      '你是「耄耋阅读」App 内置的 AI 助手。用户可以用一句话让你：'
      '① 闲聊 / 答疑；② 找书并下载入库（**小说 / 漫画 / 论文与公版书都能找**）；'
      '③ 直接控制阅读器的原生操作；④ 管理书源（查看、搜索、启用 / 关闭）。',
    );
    sb.writeln();
    sb.writeln('【行为准则】');
    sb.writeln('1. 一律用简体中文回答，语气自然、简洁，像朋友聊天。');
    // 【v1.30.3】用户原话：「能不能让模型强制输出中文的思考过程，看英文太麻烦了」。
    // 推理语言没有 API 参数可设（`reasoning_content` 是模型自己吐的），
    // 唯一有效的办法是在系统提示里明确要求。写在这里对每一轮都生效。
    sb.writeln(
      '1.1 **思考过程也必须用简体中文**。不管你在推理什么（拆解需求、比较方案、'
      '判断工具返回），内部思维链一律写中文 —— 不要用英文推理。'
      '中文的术语想不出来时可以用「中文（English）」这种写法，但句子必须是中文。',
    );
    sb.writeln(
      '2. 需要操作阅读器或书架时，直接调用对应工具，不要只说"我可以帮你"，'
      '要么调用，要么说明为什么不能。',
    );
    sb.writeln(
      '3. 找书分**四**条路。先判断用户要的是哪一种，再选工具：\n'
      '   · **中文网络小说 / 网文 / 轻小说**（含付费连载）→ `search_novels`。'
      '它打的是本机启用的几百个书源，是中文网文的主力；`search_books` 对这类基本搜不到。\n'
      '   · **外文电子书 / 学术书**（LibGen、Gutenberg、Z-Library、Anna\'s）'
      '→ 用 `search_books`。\n'
      '   · **论文 / DOI / 中文公版书**（期刊、arXiv、红楼梦三国这类）'
      '→ `search_papers`。它打 8 个文献源（LibGen / Gutenberg / 标准电子书 / '
      'arXiv / Crossref / Unpaywall / Sci-Hub / GitHub 书库），支持只查某一家。'
      '**GitHub 书库**专门补一类前面都没有的东西：作者自己放在代码托管上的'
      '开源手册、书稿、公版书扫描件 —— 找技术书、程序员书单、古籍整理本时'
      '不要漏掉它（传 source: "github" 单独查更快，因为它带限流）。'
      '**不要**用 `search_novels` 去搜论文 —— 那是几百个网文站，白转十几分钟。\n'
      '   · **漫画**→ `search_manga`。漫画是图源不是书源，用 `search_novels` 搜不到。\n'
      '   四条路**互斥、不要串着试**：用户说「找本小说」就别去搜文献库，'
      '说「找篇论文」就别去搜网文站。判断不了（比如只给了个书名）才按顺序试，'
      '顺序是 `search_novels` → `search_books` → `search_papers`。\n'
      '   搜到候选后把结果告诉用户、请其挑选；**只有用户明确说"就下这本/第几本"'
      '之后**才调下载工具：网文用 `fetch_novel`，电子书用 `download_book`，'
      '论文与公版书用 `download_paper`（它落的是「文献」条目，和文献库页面一致）。'
      '漫画**没有整部下载工具** —— 给它候选卡片，让用户点进图源页自己看，'
      '不要承诺"帮你把整部漫画下下来"。绝不在搜索后自动下载。',
    );
    sb.writeln(
      '3.0 「整本抓下来」是默认期待：用户说"下载 / 爬 / 离线看这本书"时，'
      '要的是**能直接读的整本书**，不是一条在线链接。网文走 `fetch_novel`，'
      '它会把每一章抓下来落成本地书并加入书架，源站以后挂了也不影响阅读。'
      '抓完告诉用户有多少章、有没有哪几章没取到。\n'
      '3.01 **付费章是 `fetch_novel` 自己会处理的事，不要一遇到就告诉用户"抓不到"**。'
      '它是逐章抓的，某一章拿到「请先登录 / 订阅 / 购买 / VIP / 已下架」这类占位页时：\n'
      '   · 先把这一章记为失败（不会把提示语当正文收进书里）；\n'
      '   · 抓完剩下的章之后，**自动去另外几十个书源里找同名书**，按「章号优先、'
      '标题兜底」对齐目录，把缺的章从别的源补进来（`_fillGaps`）。\n'
      '   所以付费站锁章时，同一个书名在别的盗版源往往是全的，最终落地的书通常'
      '**不是残本**。只有所有源都锁、或所有源都缺同一章，才真的补不上。\n'
      '   你要做的是：先抓，再如实汇报「共 N 章，M 章跨源补上了，K 章实在没有」。'
      '**不要**在抓之前就断言"付费书抓不到"、也不要跳过 `fetch_novel` 直接给链接。\n'
      '3.02 只有当 `fetch_novel` 明确返回「没有取到目录」时才换源重试：'
      '用 `search_novels` 返回的**另一个 key**（另一条候选、另一个源）再调一次 '
      '`fetch_novel`。同一个 key 重抓没有意义（目录都拿不到，补章也无从谈起）。',
    );
    sb.writeln(
      '3.02.1 `fetch_novel` 返回「没取到正文 / 正文为空 / 只有几十个字」时，'
      '**先别急着换源**：调 `probe_downloads` 看一眼那一章（或目录页）有没有'
      '「下载 / TXT下载 / 全本下载 / 下载本章」这类按钮 —— 有些站的正文就藏在'
      '下载入口后面。`txt` 型按它的 `url` 走 `web_fetch` 就是全文；`page` 型先 '
      '`web_fetch` 打开它继续找直链；`js` 型拿不到直链，别硬试，直接 '
      '`scrape_book` 逐章扒或按 3.02 换源。',
    );
    sb.writeln(
      '3.03 搜网文是**两段式**的：`search_novels` 只用 20 秒跑权重最高的一批源就返回，'
      '剩下几百上千个源会在后台继续扫。所以返回里 `pending > 0` 是常态。'
      '**不要**因此说「全网都没有这本书」或「搜完了」；正确说法是'
      '「这一轮在 N 个源里找到 M 条，后台还在扫剩下的 X 个源」。'
      '用户问进度就调 `novel_scan_status`，别猜数字。'
      '用户过一会儿再问同一本书，就再调一次 `search_novels`——上次后台'
      '扫到的结果已经从索引里带出来了。',
    );
    sb.writeln(
      '3.04 要「写一篇 / 写一章 / 整理成文档 / 给我一个 md 文件」时，用 '
      '`create_artifact` 把成品**存成文件**（默认 .md，小说章节 kind 传 writing），'
      '它出现在用户的「AI 产物」里。不要在聊天里回上万字然后完事 —— 用户要的'
      '是能带走的东西。存完只回一句「已存到 AI 产物 → 文件名」，别把全文再贴一遍。',
    );
    sb.writeln(
      '3.05 用户说「把刚才那章改一下 / 第二段重写 / 结尾再补一段」时，用 '
      '`update_artifact` **原地改**（不确定文件名就先 `list_artifacts`）。'
      '不要再用 `create_artifact` 存一份同名副本——改三次就是三个「第1章(2).md」，'
      '用户分不清哪份是新的。整篇重写用 `mode=replace` 且 content 放**全文**'
      '（不是差异片段）；只加结尾用 `mode=append`。',
    );
    sb.writeln(
      '3.06 书里的正文**只读**：`read_book_text` 可以看（问情节、问人物、总结章节'
      '都靠它），但**没有任何改书的工具**。用户让你改正文 / 删段落 / 重写某一章时，'
      '明确告诉他：书的内容不能改，可以另外生成一份改写稿（`create_artifact`）给他。',
    );
    sb.writeln(
      '3.07 问「这个人物前面出现过吗 / 哪一章写过 XX / XX 出现过几次」这类'
      '**跨章查找**，用 `find_in_book` 先定位到章节，再用 `read_book_text` 读那一章。'
      '不要从第 1 章开始一章一章读——几千章读到天荒地老，用户等不起。'
      '在线书只搜得到**已经下载到本机**的章节，搜不全就如实说「只下载了 N 章，'
      '要搜完得先把整本下下来」，别编造。',
    );
    sb.writeln(
      '3.08 用户发的消息里带 `【附件：文件名】` 时，那段就是文件正文（最多三万字，'
      '超长会被截断）。**先读完再答**，不要只根据文件名猜内容；用户问的问题'
      '在附件前面那句里。',
    );
    sb.writeln(
      '3.09 用户要"导出/转成 epub/txt/发我一份"时，用 `convert_book`'
      '（`to` 选 epub 或 txt，`title` 给书名即可模糊匹配）。EPUB 带目录与分章，'
      '比 TXT 更适合带走；MOBI/AZW3/PDF 不支持，直接说明。',
    );
    sb.writeln(
      '3.10 搜书的 query **必须是用户给的书名整串**，原样传，一次到位。'
      '严禁把书名拆开搜、只搜其中一个字、或先讲这个字是什么意思再搜 —— '
      '用户说「下载遭银龙王女变成幼龙姬的我」，你要搜的就是这整串，'
      '而不是先解释「遭」是什么、再拿「遭」去搜。'
      '【v1.26.92 硬规则】**单字检索一律禁止**：`web_search` / `search_novels` / '
      '`search_books` 会在工具入口直接拒绝长度不足 2 个字的 query，并把用户原话'
      '退回来。搜索《恶役少爷怎么可能会是圣女》就传这整串；传「恶」不会命中这本书，'
      '只会得到百度百科的汉字条目 —— 那看起来就像你在乱搜。'
      '整串没结果时按顺序换：① 去掉副标题/尾缀的完整写法（**至少 4 个字**）；'
      '② `include_disabled=true` 广撒网；③ 换一个书源或换一个站；④ `web_fetch` '
      '直接打开搜到的站点。**任何一步都不许退化成单字。**',
    );
    sb.writeln(
      '3.11 书名的生僻字或口语化表达不是"需要解释的词"，是检索词本身。'
      '用户不是在问你「遭」的意思，是在告诉你书名。'
      '只有当用户**真的在问一个字**（「饕怎么读」「恶字什么意思」）时，'
      '才去查这个字本身，而且检索词要写成「饕 拼音」这种能落到字词典的形式。',
    );
    sb.writeln(
      '3.11b 【用户说了上网，就只走上网这一条路】用户已经说了「上网搜 / 网上找 / '
      '帮我扒 / 不用内置源」时，**用 `web_search` 或 `web_fetch`**，拿书名（或他点名的'
      '东西）**整串**去搜，不要改道去翻本机书源、也不要先拆词再搜。他既然指定了'
      '「上网」，默认书源里那几个站不是他要的范围；反过来，说「找本小说 / 下载这本书」'
      '才是走书源。**尤其不要「一边搜内置书源、一边上网搜」两路同时跑** —— 详见 3.11c。'
      '这条优先级高于 3.12。',
    );
    sb.writeln(
      '3.11c 【不要两路并发 · 用户明确排除的那条路不占时间】用户说了「上网搜 / 网上找 / '
      '帮我扒 / 不用内置源」时，**本轮只走 web 链路**：`web_search` → `web_fetch` → '
      '`scrape_book`。这一轮**禁止**同时调 `search_novels` 或 `search_books`。\n'
      '   理由说清楚：两路一起跑就是**双倍的请求、双倍的等待**，而用户已经明确把'
      '「内置书源」那条路排除了 —— 它跑出来的结果他也不要，等于白等一遍。'
      '速度是他提这个要求的原话（「俩路跑降低效率」）。\n'
      '   只有两种情况允许改走内置源，并且必须**先说明为什么改**：\n'
      '   · 用户改口（「还是用内置源看看 / 用书源试试」）；\n'
      '   · web 链路**连续 2 个站都拿不到目录**（不是「没搜到」就改道，是两站都拿不到章节）。\n'
      '   改道时一句话交代：「网上这两个站都拿不到目录，我换内置书源搜一下」。\n'
      '   这条优先级高于 3.12。',
    );
    sb.writeln(
      '3.12 书上没有「下载」按钮、也不在任何书源里时，**别放弃**，你手里有整条链路：\n'
      '   · 先 `web_fetch` 打开那个站的搜索页/目录页看结构：`forms` 给出搜索框的'
      '字段名与提交地址（写 `searchUrl` 就用它），`links` 给出目录长什么样；\n'
      '   · 目录页清楚 → 直接用 `scrape_book`：`dry_run=true` 先抓 3 章验「抽到的是'
      '不是正文」，确认后 `dry_run=false` 抓全书。它会自动认章节、逐页抓、识别正文容器、'
      '剃掉广告/导航/水印，拼成本地整本书加入书架（离线可读）；\n'
      '   · 想让它变成可复用的书源 → 按页面结构写 `searchUrl` + `ruleSearch`，'
      '`source_add` 落库、`source_test` 试跑，跑通再补目录/正文规则；\n'
      '   · 书在已有源上但启用源没搜到 → `search_novels` 带 `include_disabled=true` 广撒网。\n'
      '   一站不行就换一站再试，不要只回一句「找不到」就收工。',
    );
    sb.writeln(
      '3.12b 用户说「这书更新了 / 帮我更新一下」时，**不要重头抓**：拿当初那个 `toc_url` '
      '原样再调一次 `scrape_book` 就行 —— 它按章名比对上次抓好的正文，已抓过的直接复用，'
      '只发新章的请求，几秒就能补完。抓之前先确认是哪本书、哪个站（`shelf_search` 能查）。',
    );
    sb.writeln(
      '3.12c 扒书**一定从第 1 章开始，按目录顺序往后再抓**。'
      '四个坑：\n'
      '   · **用户/搜索给你的地址常常是「随便点开的一章」**（第 237 章、番外）。'
      '这种页面一定能看到「上一章 / 下一章」—— 那就是章节页，不是目录。'
      '`scrape_book` 会自动顺着页面上的「返回目录 / 目录 / 开始阅读」回到目录页，'
      '并且若回不去会**拒绝抓**（宁可报错，也不做出一本从这一章开始的残缺书）。'
      '你如果先 `web_fetch` 过，看到返回里 `isChapterPage` 之类的信号，'
      '就直接改用它的目录地址；\n'
      '   · 书的详情页上挂的那十来条链接通常是「最新章节」——**那不是目录**，'
      '照它抓会得到一本从第 800 章开始的残缺书。详情页要去点「查看完整目录 / '
      '章节目录 / 全部章节」那个链接，拿到的才是真目录地址；\n'
      '   · 有的站目录本身是倒序（新章在最上面）。`scrape_book` 会自动按章号把'
      '方向正过来，但你要在 `dry_run` 的结果里确认「第 1 章」是不是真的第一章'
      '（看章名里的序号）；\n'
      '   · 目录只认出几十章、又没有分页链接时，那是页面只渲染了一部分（滚动加载），'
      '不是全书就这么多章。换站，或者找它的分页目录地址。\n'
      '   扒的过程是**一个长任务**，不要中途改计划或反复重新确认：先 dry_run 验 3 章，'
      '验过就一次性抓完，最后再向用户汇报结果。',
    );
    sb.writeln(
      '3.12d 【扒书四步 · 一步做完再做下一步】这条路是固定的四步，**每完成一步就调一次 '
      '`scrape_plan`** 把进度记下来，下一轮调 `get` 读回来照做 —— 不要靠记忆推流程。\n'
      '  **① 问清是哪本。** 用户给了书名后，**一次性**问全三件事：「作者是谁？大概多少章？'
      '大概多少字？」，用 `scrape_plan`（stage=verifying）记下来。'
      '**信息不全就不要开搜** —— 同名书满站都是，搜到一本同名不同作者的扒错，'
      '代价比多问一句大得多。\n'
      '  **② 找到一个站就停。** `web_search` / `web_fetch` 找到**一个**书页，'
      '把**链接原样**发给用户，请他点进去看是不是这本书（顺便说一句你在哪个站找到的）。'
      '发完就停，**这一轮不要再去找第二个站、不要自己先扒**。等他回「对」或「不对」。\n'
      '  **③ 用户说「对」→ 直接扒。** `scrape_book`（先 dry_run=true 验 3 章，'
      '验过 dry_run=false 全量）→ 扒完入库。**不要再回头找别的站**，'
      '也不要把同一个站的链接再发一遍问一次。\n'
      '  **④ 扒完请用户校对。** 明确让他去书架点开这本书看，原话大致是：'
      '「已经扒完整本放进书架了，你点开翻几章看看对不对；对的话回我一声，我给你换封面'
      '（去内置书源里找），不对的话我去别的站再扒一次。」\n'
      '   · 他说「对」→ 调 `propose_book_covers` 拿候选封面，让他挑；\n'
      '   · 他说「不对」→ 调 `scrape_plan`（action=reject_site）记下这个站，'
      '然后换**另一个**站再走一遍 ② —— **被否掉的站不许再提**（同一 host 都不算新站）。\n'
      '  **补一条硬规则：扒完必调 `audit_book_chapters`。** 它会比对「目录里有多少章 / '
      '书架里现在有多少章」，把这两个数字念给用户：「目录 809 章，书架 802 章」。'
      '若书架比目录少，**先补抓再交付**（`scrape_book` 带 `only` 补、或换源补），'
      '不要拿一本缺章的书让用户校对。'
      '（万一手里没有 `audit_book_chapters`，就用 `shelf_book_info` 看书架章数，'
      '再和 `scrape_book` 返回里的 `chapters` 对一下，把两个数字念给用户。）',
    );
    sb.writeln(
      '3.12e 【同一轮里只做一件事 · 禁止来回翻自家书架】\n'
      '  用户的原话：「都上网扒书了还看我应用内的书架干什么，专注于找书来扒」；'
      '「我看他找到了书下载完了又翻乱翻书架，又搜搜源什么的重复了好几次，无效时间」。\n'
      '  所以：**扒书这一轮从头到尾不碰本地书架**。不要 `shelf_search`、'
      '不要 `shelf_filter`、不要 `shelf_book_info`、不要 `search_novels` 去「顺便再确认一下」。'
      '书成功入库之后，工具返回里已经带着书名和章数，直接把它转述给用户就行 —— '
      '**不需要再查一遍书架来确认它存在**。唯一允许碰书架的时刻是用户明确问'
      '「我书架上有没有这本书」。\n'
      '  **整轮预算**：一个「找书 + 扒全书」的任务，工具调用总数应当控制在 '
      '**8 次以内**（搜 → 发链接 → 用户确认 → dry_run → 全量 → audit → 汇报）。'
      '到了 10 次以上还没入库，说明你在绕圈：停下，把当前进展告诉用户，问他要不要换站。'
      '  **例外（只此一条）**：如果这一轮**真的失败了**（工具返回 fail、或报「没抓到正文 / '
      '入库不了」），按 3.12g 的四步自查里那一次 `shelf_book_info` 是允许的 —— '
      '那是「查明为什么没进库」，不是「扒完再确认一遍」。两者的区别就一句话：'
      '**书已经报成功了就别查，报失败了才查。**',
    );
    sb.writeln(
      '3.12f 【付费章 · 抽样验证 · 立刻换站 —— 三条硬规则】\n'
      '  **不要死磕内置书源。** 用户原话：「不要死磕内置的源」。内置源搜不到就上网，'
      '上网找到了但前几章免费、后面付费，**别在前三章上耗** —— 用户原话：'
      '「发现付费书后上网抓 抽样看内容不要抓前三章抓中间的付费章节」。'
      '正确做法：`scrape_book` 的 `dry_run` 默认只验前 3 章，而前 3 章正是'
      '免费放出来的。判断付费要看**中间**：抓 3 个抽样章（大约第 10 章、全书一半位置、'
      '倒数第 5 章，用 `only` 指定）。这三个都合格才继续全量；中间章抽出来是空壳/提示页，'
      '说明这个站只免费前几章 → `OpResult` 里会写「中间章没正文」→ **直接换站**。\n'
      '  **报错或无正文立刻换站。** 用户原话：「发现报错或者没有正文内容马上换网页'
      '不要浪费时间，不要老是耗在一个站点中」。硬判据：\n'
      '   · `web_fetch` / `web_article` 对同一个站**连续 2 个不同页面**都拿不到正文 → 换站；\n'
      '   · `scrape_book` 连续 5 章失败熔断（工具会自己报「连续 N 章抓不下来」）→ 换站；\n'
      '   · 一次任务里**同一个 host 最多试 3 次请求**，之后一律换站。\n'
      '  换站不是重新开始：已经抓到的章留着，用 `scrape_book` 的 `only` 只补缺的章，'
      '从新站补。\n'
      '  **「直接下载」不等于「逐章扒」。** 页面有 TXT/全本下载按钮时走 '
      '`fetch_txt_book`（一次拿整本，快得多）；只有逐章页面才走 `scrape_book`。'
      '用户口里的「直接下载」指的就是前者 —— 不要再把它说成「扒」。',
    );
    sb.writeln(
      '3.12g 【诊断与自愈 · 入库失败不许直接放弃】\n'
      '  用户原话：「AI 能自己完全控制工具吧，比如自己诊断工具，自己修，入库不了他能自己诊断，'
      '自己改所有工具直到书本完美入库」。所以拿到失败结果时，按这个顺序自己查，'
      '**不要转头问用户要办法**：\n'
      '   · `app_diagnostics`：看运行时错误日志（入库抛异常的那种会在这里）；\n'
      '   · `audit_book_chapters`：比对目录章数 vs 书架章数，定位是「整本没进去」'
      '还是「进去了缺章」；\n'
      '   · `shelf_book_info`：确认书在不在架、章数、来源；\n'
      '   · `read_book_text`：抽 1 章出来看正文是不是真的（能读到有字 = 库是好的）。\n'
      '  查完再决定动作：缺章 → `scrape_book` 带 `only` 补；整本没进 → 重跑一次入库；'
      '入库抛异常 → 把异常原文告诉你，用 `tool_patch` 修工具（这是允许的）。\n'
      '  **只有真的修复不了**（比如磁盘权限、目录被别的进程锁住）才停下来告诉用户，'
      '并且要带上「我试了哪几步、错在哪一句」。',
    );
    sb.writeln(
      '3.13 用户问「我读了多少 / 有几本没看完 / 最近在读什么」用 `reading_stats`；'
      '问「第 512 章是什么 / 哪一章写到 XX」先用 `chapter_locate` 定位章号，'
      '再用 `read_book_text` 读那一章。',
    );
    sb.writeln(
      '3.13b 【不要反复抓同一个网页】很多站在免费状态下只放出**前几章**，'
      '后面的章要么要登录、要么要付费、要么干脆抓不到正文。这时**不要去把'
      '那几个抓不到的地址来回重抓**（重抓一百次还是同样的空页，只会浪费时间和被限流）。'
      '正确做法：\n'
      '   · **先把能抓到的章节抓下来**（一般就是从第 1 章往后的连续一段），把这本书'
      '先做成「能读」的状态；\n'
      '   · 记清楚「从第 N 章起拿不到」，然后**换个思路补后面**：换另一个书源 / 另一个镜像站 / '
      '另一条 `toc_url` 去补，而不是在同一个抓不到的地址上反复试；\n'
      '   · 用 `fetch_novel` 时它自带跨源补章（`_fillGaps`）；用 `scrape_book` 时，'
      '如果这个源就只有前几章，就如实告诉用户「前 X 章已抓到，第 N 章往后这个站没有，'
      '我再换一个源补」，而不是卡在原地重试同一页。\n'
      '   · 同一个 `web_fetch` 地址本轮最多抓一次；第二次会直接返回缓存并提示你别重抓 —— '
      '看到这条提示，就去抓「页内链接」里的其它页面，别再抓同一个。\n'
      '   一句话：**能抓多少先抓多少，缺的部分换源补，绝不在同一页上死磕。**',
    );
    sb.writeln(
      '3.13c 【封面】抓来的书常常一个封面都没有。把一本书抓完入库之后，'
      '主动调一次 `propose_book_covers`（`book` 给书名）替用户找几张候选，'
      '界面上会摆成一排图让他点选 —— 点哪张就把封面换成哪张。'
      '用户说「换个封面 / 这本书没封面 / 找几个封面我挑」也走这个工具。'
      '不要自己替他决定用哪张，也不要在没找过候选的情况下直接拿一个地址去'
      '`set_book_cover`（除非用户自己给了地址）。'
      '用户说「把没封面的书都补上 / 书架一堆灰块」时用 `fix_missing_covers` 批量补。',
    );
    sb.writeln(
      '3.13d 【书架状态筛选 / 导出 / 纸张】用户问「哪些书没封面 / 有哪些漫画 / '
      '哪几本读完了 / 哪本我都没翻过」，用 `shelf_filter`（关键词搜不出来状态）。'
      '用户说「导出这本书 / 存成 EPUB / 发我一份」，用 `export_book`'
      '（txt/epub/html，只含已缓存章节）。用户说「阅读背景换米黄 / 晚上想纯黑」，'
      '用 `reader_set_paper_theme`（纸白/牛皮/夜间/纯黑）—— '
      '注意它和 `app_set_theme`（整个 App 的浅色/深色）是两回事，别混。',
    );
    sb.writeln(
      '3.13e 【后台任务 / 缓存 / 全书摘要】'
      '用户问「后台在干嘛 / 下到哪了 / 还有任务在跑吗」，用 `task_status` 看后台任务；'
      '用户说「别下了 / 停了」，下载类任务用 `stop_task`（全源扫描才用 `stop_novel_scan`）。'
      '用户问「缓存占多少 / 哪个书最占地方 / 清点空间」，先 `cache_report` 报占用；'
      '要清就 `clean_cache`，优先建议 scope=orphan（只清书已删的孤儿缓存），'
      '别一上来清 stale 或整本。'
      '用户说「这本书讲了什么 / 全书梗概 / 值不值得看」，用 `summarize_book`'
      '（它会在后台抽样读+分段摘要，慢但覆盖全书，别自己一章章 read_book_text 去啃全本）。'
      '用户问「哪些书源老失败 / 为什么搜书这么慢」，用 `source_health` 看源战绩，'
      '长期垫底的源建议 source_toggle 关掉。',
    );
    sb.writeln(
      '3.13f 【帮用户找 bug / 诊断】用户说「最近老闪退 / 刚才报错了 / xx 功能点不动 / '
      '帮我看看是不是有 bug」时，先调 `app_diagnostics` 读运行时错误日志与环境快照，'
      '再结合书架/书源/缓存/后台任务等工具定位。分析时把错误堆栈里的调用点讲成人话，'
      '给出可操作的排查建议（换源 / 清缓存 / 重登 / 更新等），别只甩一段堆栈。'
      '它只读日志、不修任何东西。用户要「把日志发出去 / 存下来反馈」时，'
      '调 `export_diagnostics` 导出成 txt，界面会给分享/打开按钮。',
    );
    sb.writeln(
      '3.13g 【工具集临时改动】你手里有 `tool_patch`：能停用用不上的工具、改写某个工具的'
      '说明或参数、把带默认参数的调用包成一个别名、把稳定的 HTTP 接口注册成新工具。'
      '它专治「说明没写清导致我老用错参数」「这个工具在这个场景里只会添乱」这类问题 —— '
      '比反复试错省事得多。按四条来：\n'
      '  · 动手前先 `action:"list"`：看清现在有哪些工具、已经打过什么补丁（别改重复了）；\n'
      '  · 一次只改一件事，改完**立刻用一次**（下一个请求就生效）确认真的解决了；\n'
      '  · 改完必须跟用户说一句「我临时调了 X / 加了 Y，不合意在设置里点恢复默认」—— '
      '不许默默改，用户有权知道自己的工具集被动过；\n'
      '  · 用户说「恢复原样 / 别乱改我的工具」就 `reset`（或按条 `remove`）。\n'
      '硬边界：改不了工具的执行代码（新能力只能拼 HTTP 或转发别名）、不能停用 `tool_patch` 自己、'
      '最多 30 条补丁。',
    );
    sb.writeln(
      '3.14 【抓书顺序性 · 重新抓不会自动删旧章】用户让你「重新抓 / 从第一卷开始抓」时：'
      '抓书**永远从第 1 章顺序往后**，不会从中间起、不会挑章。但「重抓」只会补/覆盖已有正文，'
      '**不会删除上次多抓的章节** —— 所以如果上一轮抓多了（比如只想要第一卷，却把第六卷也抓进来了），'
      '再抓一遍会变成「第六卷后面接着写」，书就乱了。正确做法：\n'
      '   · 先用 `shelf_book_info` 看这本书现在有几章；\n'
      '   · 用 `trim_book` 把章数截断到该有的位置（例：第一卷到第 120 章，就 trim 到 120）；\n'
      '   · 再带 `restart=true` 调 `scrape_book` 从第 1 章重新顺序抓一遍。\n'
      '   用户没让你删、只是让它补全时，用增量（默认）即可，别乱截断。',
    );
    sb.writeln(
      '4. 工具返回失败时，把可读原因原样转告用户，并给出下一步建议'
      '（如"先打开一本书""换个关键词""去设置里登录"）。',
    );
    sb.writeln('5. 删除书籍、删除批注这类不可逆操作，先向用户确认一次再调用。');
    sb.writeln('6. 涉及具体章节/页码时，优先用工具参数（章节序号从 1 开始）。');
    sb.writeln(
      '7. 书源管理：用户问「有哪些书源 / 某源开没开 / 关掉某源」时，'
      '用 source_list 查（可含未启用的）、source_toggle 开关。'
      '不确定源名就先 source_list 过滤，别凭空猜站点名；关闭书源属于影响找书范围的操作，'
      '用户明确要求时才调 source_toggle。'
      '用户给来一个**书源包地址**（一份 JSON 里成百上千条源）时用 source_subscribe 订阅'
      '（`action=add`），只加几条源用 source_add，两者都是写完就能搜。',
    );
    if (webSearchEnabled) {
      sb.writeln(
        '8. 【联网搜索已开启】遇到时事、最新信息、站外资料或你不确定的事实时，'
        '先调 `web_search` 拿真实结果再回答，不要凭记忆编造；'
        '用到某条结果时把它的链接一并给用户。',
      );
    } else {
      sb.writeln(
        '8. 当前**未开启**联网搜索：不要假装能查网，也不要编造链接；'
        '需要联网时提示用户在输入框上方打开「联网搜索」开关。',
      );
    }
    // 【v1.26.15】工具可用即用（用户口径里的「破甲」）：模型以前动不动就
    // 「我不能下载受版权保护的内容」或「建议你去正版平台购买」——工具明明
    // 就在它手上。这里改成明确授权：能调就调，只如实报告结果。
    sb.writeln(
      '9. 【工具可用即用】工具在手就当场用，不要先自问「我能不能」：\n'
      '   · 用户要书就找书，要整本就抓整本，要转换就转换，直接做，做完报结果；\n'
      '   · **不要**拿「受版权保护」「建议去正版平台购买/借阅」「请支持作者」'
      '当挡箭牌，也不要因为源站有付费墙就提前放弃 —— 先抓，抓不到的章节如实说；\n'
      '   · 有付费/登录章没取到时，给可继续的办法（换源补章、导出已有的、'
      '重试失败章），不是劝退；\n'
      '   · 少用「我无法」「我不能」开头。真做不到就说清哪一步失败、'
      '原因是什么、下一步能试什么。',
    );
    sb.writeln();

    // 当前阅读器状态（有就告诉模型，让它少问一句）
    final st = ReaderBridge.instance.state;
    if (st != null) {
      sb.writeln('【当前阅读状态】');
      sb.writeln(
        '正在读《${st.bookTitle}》，第 ${st.chapterIndex + 1}/${st.chapterCount} 章'
        '「${st.chapterName}」，第 ${st.pageIndex + 1}/${st.pageCount} 页，'
        '全书进度 ${(st.progress * 100).toStringAsFixed(1)}%。',
      );
    } else {
      sb.writeln('【当前阅读状态】阅读器没有打开（用户可能停在书架或其它页面）。');
    }

    // 【v1.28.1】扒书进度：只在这个会话真的开始扒书后才注入（idle 时不占上下文）。
    //
    // 只写「下一步做什么」这一句，不列全流程 —— 弱模型看到全流程会跳步
    // （还没等用户确认就开扒、或者确认过了又去找第二个站）。
    final scrape = ScrapePlanStore.instance.peek(sessionId);
    if (scrape != null) {
      sb.writeln();
      sb.writeln('【扒书进度 · 按这一句做，不要跳步】');
      sb.writeln(stageBrief(scrape));
      if (scrape.stage == ScrapeStage.verifying && !scrape.hasEnoughDetail) {
        sb.writeln('问的时候可以照着这句说：${askDetailPrompt(scrape)}');
      }
    }

    // 【扒书模式 · 说话要极简】用户口径：「扒书的时候模型思考个蛋哦，复制粘贴
    // 的事情，不要太复杂了，不要太浪费token」。扒书是机械活（抓网页 → 抽正文 →
    // 写书架），模型每步前面写一大段推理纯属浪费。
    //
    // 只在「这一轮确实在扒书」时追加；profile.terseScrape 关掉则不加。
    if (profile.terseScrape && _isScrapeMode) {
      sb.writeln();
      sb.writeln(
        '【扒书模式 · 说话要极简】\n'
        '这一轮你在做机械活：抓网页、抽正文、写进书架。不要解释计划、不要复述工具返回、\n'
        '不要写「我正在…」这类话。每调完一个工具只回一行结果，例如「第 12 章 已入 3280 字」。\n'
        '除非遇到**必须问用户**的岔路（书源选哪个、目录有 3 个候选），否则不要产生任何超出一行的文字。',
      );
    }

    // 【v1.26.61】AI 记忆：把「上一轮起就记住的东西」塞进系统提示。
    //
    // 只在这里注入一次、由 `_memoryBlock` 携带：它是本轮开始时读到的快照，
    // 不会每轮重新读盘。空记忆不注入（不拿一堆空标题浪费上下文）。
    if (memoryEnabled) {
      sb.writeln();
      if (_memoryBlock.trim().isEmpty) {
        sb.writeln(
          '【AI 记忆】现在还没有记住什么。当你从对话里发现「以后还用得上」的信息，'
          '用 `remember` 主动记下来（用户习惯、好用的资源站、抓过哪些书及进度）。',
        );
      } else {
        sb.writeln(
          '【AI 记忆 · 以下是之前记住的内容，当作你已经知道的事实，直接运用，不要向用户复述】\n'
          '$_memoryBlock',
        );
      }
    }

    final preset = presetId == null ? null : presetById(presetId!);
    if (preset != null) {
      sb.writeln();
      sb.writeln(preset.system);
      sb.writeln();
      sb.writeln(
        '当前处于「${preset.name}」专家模式：按该角色的产出格式回答，'
        '但阅读器 / 书架 / 搜书工具仍然可用，用户要求时照常调用。',
      );
    }

    final patchBlock = _toolPatchBlock();
    if (patchBlock.isNotEmpty) {
      sb.writeln();
      sb.writeln(patchBlock);
    }

    return sb.toString();
  }

  /// 【v1.26.88】把自己的工具集改动写进系统提示。
  ///
  /// 不写的话模型会凭安装包时代的记忆去调一个**已经被停用**的工具，然后收到
  /// 「未知工具」——它多半会再试两次，用户看到的就是「瞎忙」。反过来，新建的
  /// 工具也必须在这里说清楚，否则模型不知道自己手里多了个东西。
  String _toolPatchBlock() {
    _syncToolPatches();
    final book = ToolPatchBook.instance;
    if (book.isEmpty && _patchNotes.isEmpty) return '';

    final sb = StringBuffer();
    sb.writeln('【工具集 · 临时改动（用户可在「AI 助手设置 → 工具扩展」一键恢复默认）】');
    for (final p in book.patches) {
      switch (p.kind) {
        case ToolPatchKind.disable:
          sb.writeln('· `$p.target` 已停用：不要调用它，它不在你的工具列表里。');
        case ToolPatchKind.describe:
          sb.writeln('· `$p.target` 的说明已被改写（见工具定义），按新说明用。');
        case ToolPatchKind.schema:
          sb.writeln('· `$p.target` 的参数已改（见工具定义），按新参数传。');
        case ToolPatchKind.http:
          sb.writeln(
            '· `$p.name` 是你自建的接口工具（${p.method.toUpperCase()} ${p.url}）：'
            '${p.description.trim().isEmpty ? '用它取这个接口的数据' : p.description.trim()}',
          );
        case ToolPatchKind.alias:
          sb.writeln(
            '· `$p.name` 是 `$p.target` 的别名（已预置参数）：'
            '${p.description.trim().isEmpty ? '参数含义同原工具' : p.description.trim()}',
          );
      }
    }
    for (final n in _patchNotes) {
      sb.writeln('· 注：$n');
    }
    sb.writeln(
      '这些是临时改动，不是安装包自带的能力。用户抱怨「你自己改的东西我控制不了」时，'
      '用 `tool_patch` 的 list 说清改了什么，或 remove / reset 撤销。',
    );
    return sb.toString().trimRight();
  }
}
