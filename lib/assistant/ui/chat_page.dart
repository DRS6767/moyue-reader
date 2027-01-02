///
/// 三条能力都在这一个输入框里：闲聊、找书下载、控制阅读器。
/// 界面只做三件事——把消息画出来、把工具轨迹画出来、把书单画成卡片。
/// 具体做什么由 `AssistantAgent` 决定（模型 + 工具集），这里不含任何业务判断。
///
/// 数据来源：
///  - 消息：`SessionStore.instance.current.messages`（已持久化，含工具链）
///  - 配置：`ProfileStore.instance.active`
///  - 界面偏好：`AssistantPrefs.instance`（提示条是否已关）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/bus.dart' show toast;
import '../../core/ios27.dart';
import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/ios27/page_chrome.dart';
import '../../ui/ios27/components.dart' show IosScrollbar;
import '../../ui/ios27/tablet.dart' show NavBack;
import '../../ui/motion/hero_occlusion.dart';
import '../../ui/widgets.dart' show Pressable, showSheet;
import '../config/free_sources.dart';
import '../config/profile.dart';
import '../config/profile_store.dart';
import '../config/scroll_follow.dart';
import '../config/ui_prefs.dart';
import '../config/writing_presets.dart';
import '../core/agent_runner.dart';
import '../core/ai_task_alerts.dart';
import '../core/attachment_reader.dart';
import '../core/draft_book.dart';
import '../core/live_settle.dart';
import '../core/live_tools_trim.dart';
import '../core/session.dart';
import '../core/session_search.dart';
import '../core/session_store.dart';
import '../core/session_transfer.dart';
import '../core/steer_queue.dart';
import '../core/task_recovery.dart';
import '../../core/native.dart';
import '../../core/version.dart';
import 'model_pick_sheet.dart' show showModelPicker;
import 'steer_queue_bar.dart';
import 'tool_result_cache.dart';
import 'chat_history_plan.dart';
import 'chat_theme.dart';
import 'render/markdown_view.dart';
import 'voice/assistant_voice.dart';

import '../search/book_search_service.dart';
import '../search/web_novel_service.dart';
import '../search/web_search.dart';
import '../tools/cover_tools.dart';
import '../tools/tool.dart';
import '../../data/models.dart' show Book, ShelfItem;
import '../../ui/lit_detail_page.dart';
import '../../ui/comic_page.dart' show ComicPage;
import '../../ui/reader_page.dart' show ReaderPage;
import '../../ui/detail_page.dart' show DetailPage;
import '../../ui/widgets.dart'
    show prefetchHeroCover, kBookDetailCoverWidth, kMangaDetailCoverWidth;
import '../../ui/manga/manga_detail_page.dart';
import '../../manga/manga_models.dart';
import '../../main.dart' show app, manga, sources;
import 'artifacts_page.dart';
import 'settings_page.dart';
import 'task_resume_banner.dart';
import 'web_view_page.dart';
import 'widgets/assistant_widgets.dart';
import 'widgets/expand_state.dart';
import 'widgets/persist_scope.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

/// 一天问到第几次才提示「换个更强的模型」。
///
/// 定在 8 次：低于这个数更像是正常聊天，提了反而烦；到了 8 次还在一遍遍
/// 重问，基本可以确定是对回答不满意而不是在查资料。配合
/// [AssistantPrefs.takeStrongTip] 的按天去重，一天最多出现一次。
const int kStrongTipAfterQuestions = 8;

class AssistantChatPage extends StatefulWidget {
  /// 从别处带过来的开场问题（v1.26.35）。
  ///
  /// 「找书」页搜不到书时点了「让 AI 帮找」，把那句「帮我找《书名》」带进来：
  /// 只**预填到输入框**，不自动发送 —— 自动发出去等于替用户按下发送键，
  /// 他可能只是想先看看再改措辞。
  final String? initialPrompt;

  const AssistantChatPage({super.key, this.initialPrompt});

  /// 【性能卡 B4】仅测试用：历史被整段重算了几次、一共构造了几行、
  /// 重新描述了几轮、尾部自己重建了几次。
  @visibleForTesting
  static int debugHistoryWalks = 0;
  @visibleForTesting
  static int debugHistoryRows = 0;
  @visibleForTesting
  static int debugHistoryTurns = 0;
  @visibleForTesting
  static int debugTailBuilds = 0;

  @override
  State<AssistantChatPage> createState() => _AssistantChatPageState();
}

/// 对话页尾部的刷新信号（性能卡 B4）。
///
/// 只是一个可以对外「敲一下」的 [ChangeNotifier]：`notifyListeners` 本身是
/// 受保护方法，页面状态没法直接在别处调用，包一层。
class _TailPulse extends ChangeNotifier {
  /// 让尾部那一块重建一次。
  void bump() => notifyListeners();
}

class _AssistantChatPageState extends State<AssistantChatPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _prefs = AssistantPrefs.instance;
  final _store = SessionStore.instance;
  final _profiles = ProfileStore.instance;

  /// 工具结果解析缓存（B4 遗留项）：按原文缓存 `_parseToolResult` 的结果，
  /// 历史列表重建 / 滚动可见行时不再对同一份工具输出重复 jsonDecode。
  final _toolParseCache = ToolResultParseCache();

  bool _running = false;

  /// 顶部栏「自动朗读」开关（对齐参考 Demo 的 autoRead 图标）。
  bool _autoRead = false;

  /// 输入框是否聚焦：决定占位文案（发消息 / 发消息或按住说话）。
  bool _inputFocused = false;

  /// 首页问候语，进入页面随机一条（与参考 Demo 一致）。
  final String _greeting =
      dsHomeGreetings[math.Random().nextInt(dsHomeGreetings.length)];

  /// 视线是否「贴在最新内容上」。
  ///
  /// 【v1.26.56】用户口径：「用户上滑看之前的内容时，前面输出的内容模型还在
  /// 输出的情况……」——流式阶段页面对每一帧都调 [_scrollToEnd]（无条件
  /// `jumpTo(maxScrollExtent)`），上滑的手指还没松开就被拽回底部，历史根本
  /// 看不了。现在改成**只在贴底时才跟随**：滚到离底 28dp 以内记 true，
  /// 一旦上滑离开就记 false，后续输出只管往列表里追加，不再动视口。
  bool _stickBottom = true;

  /// 正在跑的这一轮属于哪个会话。
  ///
  /// 【v1.26.4】`_streamText` / `_liveTools` / `_error` / `_downloads` 这些临时态
  /// 只属于「发起那一轮的那个会话」。用户中途切到别的历史会话时，这些临时态
  /// 不该出现在那个会话里（否则就是「结果跑到另一个历史记录」）。
  /// 渲染时按 `_runningSessionId == 当前查看会话` 过滤。
  String? _runningSessionId;

  /// `_error` 属于哪个会话（同样要跟着会话走，不能串）。
  String? _errorSessionId;

  /// 当前写作专家（null = 普通助手）。旧 AI 写作的 10 套提示词在此复用。
  String? _presetId;

  String _streamText = '';

  /// 正在流出的思维链。与正文分开攒：正文按 Markdown 渲染、逐字上屏；
  /// 思维链进折叠面板，混在一起会把渲染器喂进半截思考文本。
  String _streamReasoning = '';

  /// 正在做上下文摘要（几秒静默，界面要有个说法）。
  bool _compacting = false;

  /// 当前会话的上下文占用：顶栏副标题显示「上下文 xx%」。
  int _contextTokens = 0;
  int _contextWindow = 0;
  int _contextCached = 0;

  /// 失败后正在等待自动续跑时的说明（只属于正在跑的那个会话）。
  String? _autoContinueNote;
  final List<_LiveTool> _liveTools = [];
  final List<_ActiveDownload> _downloads = [];

  /// 【v1.26.66】正在落盘的封面（`$bookId|$url` → 目标 url）。点一下要转圈，
  /// 且不能连点两次（同一本书并发写同一个文件会互相覆盖）。
  final Set<String> _coverBusy = <String>{};

  /// 【v1.26.66】本次会话里用户刚选过的封面：`toolCallId` → 选中那张的地址。
  /// 用来在卡片上画对勾 —— 工具结果是历史消息里的一段 JSON，改不了；
  /// 选中态只能记在界面上。
  final Map<String, String> _coverPicked = <String, String>{};

  String? _error;
  String? _lastUserText;

  /// 批 118：正在气泡内直接选字的是一条消息（`sessionId:turn:msgIndex`）。
  /// 非 null 时对应气泡原地套 [SelectionArea]，不弹独立对话框。
  String? _selectingMsgId;

  /// 【性能卡 B4】历史的轻量描述：按轮次记着「有几行、各对应哪条消息」，
  /// 每次重建只核对版本，没变的轮次沿用。
  final ChatHistoryPlan _plan = ChatHistoryPlan();

  /// 【性能卡 B4】尾部的刷新信号。
  ///
  /// 流式正文、思考、工具进度这些只有列表尾部在读。它们变化时不再让整页
  /// `setState`，只发这个信号；尾部那一块自己重建，历史行一行都不动。
  final _TailPulse _tailRev = _TailPulse();

  /// 上一次 [_list] 是不是画成了空态（空态里没有尾部可刷新）。
  bool _listEmpty = false;

  /// 【v1.26.99】「这一轮停在半路，还能接着跑」的说明（轮次用尽等）。
  ///
  /// 与 [_error] 并列但语义相反：错误卡给「重试」（作废重来），续跑卡给
  /// 「继续」（保留已输出的内容，在原分支上加跑几趟）。
  String? _pause;
  String? _pauseSessionId;

  /// 【v1.26.18】随消息一起发出去的附件（TXT / MD / EPUB / DOCX …）。
  ///
  /// 【v1.26.84】按会话分开存。原来是一个字段，于是「在 A 选好一份书稿，切到
  /// B 想接着聊」时，B 的输入框上方还挂着 A 的文件 chip —— 一按发送，A 的书稿
  /// 就跟着 B 的这句话发出去了。附件和草稿是同一类东西：属于某一条会话的
  /// 输入态，改哪条会话就归哪条。
  final Map<String, Attachment> _attachBySession = <String, Attachment>{};

  /// 当前会话已选的附件（没有就是 null）。
  Attachment? get _attachment => _attachBySession[_store.current?.id];

  /// 给当前会话挂/摘附件。
  void _setAttachment(Attachment? a) =>
      _setAttachmentFor(_store.current?.id, a);

  /// 给**指定**会话挂/摘附件。
  ///
  /// 读文件是异步的：用户点完加号、文件还没读完就切到了另一条会话，回来时
  /// `current` 已经变了 —— 按 current 写会把 A 选的文件挂到 B 头上。所以选文件
  /// 的时候就要把归属会话记下来，回来按那个 id 写。
  void _setAttachmentFor(String? id, Attachment? a) {
    if (id == null) return;
    if (!_store.sessions.any((s) => s.id == id)) return; // 那条会话已经被删了
    setState(() {
      if (a == null) {
        _attachBySession.remove(id);
      } else {
        _attachBySession[id] = a;
      }
    });
  }

  bool _attachBusy = false;

  /// 【v1.26.84】输入框草稿。切会话时「旧会话的半句存下来、新会话的半句填回来」，
  /// 各会话互不串味，退出对话页再进来也还在（落在 prefs.json）。
  final DraftBook _drafts = DraftBook();

  /// 打字时的落盘防抖定时器（见 [_onInputChanged]）。
  Timer? _draftTimer;

  /// 【v1.26.40】平板端左侧会话栏是否展开。
  ///
  /// 【v1.26.59】默认**收起**（用户口径：「平板端也默认不打开历史会话，
  /// 但是保持上次对话的模样」）。平板横屏一进来就是上次那条对话，占满整屏
  /// —— 会话栏要按顶栏那颗 ⊟ 才滑出，和手机同一套行为。
  /// 只在这一页的生命周期里记：下次进来还是「纯对话」，不落盘。
  bool _railOpen = false;

  /// 【v1.26.59】手机上的会话抽屉是否展开。
  ///
  /// 默认收起 = 进来就是纯对话窗口；要翻历史按顶栏那颗 ⊟。
  /// 与平板的 [_railOpen] 分开存：平板收起了不该影响手机，反之亦然
  /// （同一次安装里可能横竖屏来回切）。
  bool _phoneRail = false;

  /// 「建议换强模型」的提示条。它挂在输入框上方而不是 SnackBar：
  /// 用户要照着它去做（去配置接口），两秒就消失的 toast 没用。
  bool _showStrongTip = false;

  // 封面飞行遮挡用：顶部（状态栏 + 顶栏）、队列条、强模型提示、输入区的
  // 当前屏幕矩形。见 ui/motion/hero_occlusion.dart。
  final GlobalKey _heroSteerKey = GlobalKey(debugLabel: 'chat-hero-steer');
  final GlobalKey _heroTipKey = GlobalKey(debugLabel: 'chat-hero-tip');
  final GlobalKey _heroComposerKey = GlobalKey(debugLabel: 'chat-hero-composer');
  final Set<String> _heroOcclusionPrefixes = <String>{};

  /// 最近一次 build 时的屏宽与顶栏底边。遮挡读取器在 paint 期间运行，
  /// 那里不能再调 `MediaQuery.of`（会登记依赖），所以在 build 时缓存下来。
  double _heroScreenW = 0;

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefs);
    _store.addListener(_onStore);
    _profiles.addListener(_onProfiles);
    // 【v1.26.84】打字时静默记草稿（防杀进程），不打扰输入本身。
    _input.addListener(_onInputChanged);
    _focus.addListener(_onFocusChanged);
    // 【v1.26.56】自己滚到哪儿了要记账，否则分不清「跟随输出」与「在看历史」。
    _scroll.addListener(_onScroll);
    // 【v1.26.16】运行态归单例管：页面只是观察者。用户退出去再进来，
    // 任务还在跑，这里一挂上监听就能接着看到实时输出。
    AgentRunner.instance.addListener(_onRunner);
    // 后台结果通知需要知道 App 是否在前台（前台不打扰，后台才发系统通知）。
    AiTaskAlerts.ensureLifecycleHooked();
    unawaited(_bootstrap());
  }

  /// 【性能卡 C3】进入 AI 的统一就绪入口：会话正文是冷启动后懒加载的，
  /// 先确保读入完成，再续上次会话 / 恢复草稿 / 填开场问题。
  Future<void> _bootstrap() async {
    await _store.ensureLoaded();
    if (!mounted) return;
    // 续上次的会话；没有就新开一个。
    // 当前已有会话（内存里恢复 / 测试预置）时不重复新建，避免换一次会话把
    // 历史计划整段重算两遍。
    final last = _prefs.lastSessionId;
    if (last != null && _store.sessions.any((s) => s.id == last)) {
      _store.select(last);
    } else if (_store.current == null) {
      _store.newSession();
    }
    // 上次没跑完的恢复标记：会话已被删的残留清掉，免得横幅点进去是空的。
    unawaited(
      TaskRecovery.instance.pruneMissing(_store.sessions.map((s) => s.id).toSet()),
    );
    // 进来时可能已经有一轮在后台跑（用户刚才退出过），先把状态同步过来。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onRunner();
    });
    // 【v1.26.84】把上次没发出去的半句话接回来（切走 / 退页 / 杀进程都留着）。
    // 放在会话选定之后：草稿是按会话 id 记的，得先知道这次进来落在哪条会话。
    _drafts.loadFrom(_prefs.drafts);
    final draft = _drafts.of(_store.current?.id);
    if (draft.isNotEmpty) {
      _input.value = TextEditingValue(
        text: draft,
        selection: TextSelection.collapsed(offset: draft.length),
      );
    }
    // 【v1.26.35】带进来的开场问题。放在这里直接写 controller：
    // 此时输入框还没上屏，不需要等帧；等帧反而会让用户先看到空框再跳出文字。
    //
    // 【v1.26.84】它同时记进草稿：用户接着改了两句就切走，切回来还是他改过的
    // 那个版本，而不是「找书页带进来的原始问句」。
    final seed = widget.initialPrompt?.trim();
    if (seed != null && seed.isNotEmpty) {
      _drafts.set(_store.current?.id, seed);
      _input.text = seed;
      _input.selection = TextSelection.collapsed(offset: seed.length);
    }
  }

  /// 运行器状态变化 → 同步成本页的临时态。
  ///
  /// 只把**当前正在看的会话**的实时文本抄过来：别的会话在后台跑的时候，
  /// 不能把它的半截回答画到这里（那正是「结果跑到另一个历史记录」）。
  void _onRunner() {
    if (!mounted) return;
    // 【v1.26.89】按会话取 run：每个会话有自己的实时态，A 在跑不影响 B。
    final curId = _store.current?.id;
    final wasRunning = _running;
    final wasRunningSession = _runningSessionId;
    final r =
        AgentRunner.instance.runOrNull(curId) ?? AgentRunner.instance.of(curId);

    // 【v1.26.99】「停在半路但能续」跟「出错」分开收：前者画续跑卡（继续），
    // 后者画错误卡（重试）。混在一起就会出现「一点重试，前面的话全没了」。
    // 只有运行器给了新值才覆盖页面上的旧值；又跑起来了 → 上一张续跑卡作废
    // （否则它会跟转圈同时挂在屏幕上，用户会以为「继续」没生效）。
    final takeError = r.error != null && r.errorSessionId != null;
    final takePause = r.pauseReason != null && r.pauseSessionId != null;
    // 自动续跑 / 新一轮已经跑起来时，上一张错误卡作废（否则续跑成功途中
    // 还挂着红框，用户会以为没续上）。
    final nextError = takeError ? r.error : (r.running ? null : _error);
    final nextErrorSession = takeError
        ? r.errorSessionId
        : (r.running ? null : _errorSessionId);
    final nextPause = takePause ? r.pauseReason : (r.running ? null : _pause);
    final nextPauseSession = takePause
        ? r.pauseSessionId
        : (r.running ? null : _pauseSessionId);
    final nextAutoContinue = r.running ? r.autoContinueNote : null;

    // 【性能卡 B4】流式正文、思考、工具进度、摘要提示只有列表尾部在读。
    // 它们每 48ms 就变一次，直接写进字段、只让尾部重建，不再整页 setState
    // （以前每一次都把整段历史重走一遍）。
    _compacting = r.compacting;
    _streamText = r.streamText;
    _streamReasoning = r.streamReasoning;
    _liveTools
      ..clear()
      ..addAll([
        for (final t in r.tools)
          _LiveTool(
            name: t.name,
            result: t.result,
            callId: t.callId,
            callArguments: t.callArguments,
            progress: t.progress,
          ),
      ]);

    // 这几样别处也在读：顶栏的停止键、输入区、最后一条回答上的「重新生成」、
    // 错误卡 / 续跑卡归不归这个会话。它们变了才整页重建。
    // 上一帧是空态时也要重建：空态里没有尾部可刷新，而这次通知可能正是
    // 第一段输出。
    final structural =
        r.running != _running ||
        r.sessionId != _runningSessionId ||
        nextError != _error ||
        nextErrorSession != _errorSessionId ||
        nextPause != _pause ||
        nextPauseSession != _pauseSessionId ||
        nextAutoContinue != _autoContinueNote ||
        r.contextTokens != _contextTokens ||
        r.contextWindow != _contextWindow ||
        r.contextCachedTokens != _contextCached;
    if (structural || _listEmpty) {
      setState(() {
        _running = r.running;
        _runningSessionId = r.sessionId;
        _error = nextError;
        _errorSessionId = nextErrorSession;
        _pause = nextPause;
        _pauseSessionId = nextPauseSession;
        _autoContinueNote = nextAutoContinue;
        _contextTokens = r.contextTokens;
        _contextWindow = r.contextWindow;
        _contextCached = r.contextCachedTokens;
      });
    } else {
      // 没有尾部挂着（上滑到很远）时这是空操作。
      _tailRev.bump();
    }
    if (r.running) _scrollToEnd();
    // 顶部「自动朗读」：本轮刚好从运行中收尾时，朗读最后一条回答。
    if (wasRunning &&
        !r.running &&
        _autoRead &&
        curId != null &&
        wasRunningSession == curId) {
      final msgs = _store.current?.messages;
      if (msgs != null) {
        for (var i = msgs.length - 1; i >= 0; i--) {
          final m = msgs[i];
          if (m.role == 'assistant' && m.content.trim().isNotEmpty) {
            unawaited(AssistantSpeaker.instance.speak(m.content));
            break;
          }
        }
      }
    }
  }

  void _onPrefs() {
    if (mounted) setState(() {});
  }

  void _onStore() {
    if (mounted) setState(() {});
    _scrollToEnd();
  }

  void _onProfiles() {
    if (mounted) setState(() {});
  }

  /// 【v1.26.6】点侧栏/顶栏的「模型与接口」→ 弹出上拉框列出所有档案可切换。
  ///
  /// 【批 81】上拉框里原来的「联网搜索」「模型思考」两个开关已删除：
  /// 动作条上已经有「深度思考」「智能搜索」两个胶囊，同一件事不该有两处入口。
  Future<void> _openModelSheet() async {
    final r = await showSheet<_ModelSheetResult>(
      context,
      _ModelSheet(
        profiles: _profiles.profiles,
        activeId: _profiles.active?.id,
      ),
    );
    if (!mounted || r == null) return;
    if (r.profileId != null && r.profileId != _profiles.active?.id) {
      await _profiles.setActive(r.profileId!);
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefs);
    _store.removeListener(_onStore);
    _profiles.removeListener(_onProfiles);
    // 只摘监听，**不停任务**：用户退出对话，AI 继续干活（要停由他按停止键）。
    AgentRunner.instance.removeListener(_onRunner);
    _scroll.removeListener(_onScroll);
    // 【v1.26.58】离开对话页就把 Markdown AST 缓存清掉：那里存的是整段正文
    // 的语法树（正文的 5~10 倍体积），留着只对「马上又回来」有好处。
    clearMarkdownCache();
    // 【v1.26.84】退出对话页：当前这半句话记进会话草稿并落盘，下次进来接着写。
    // 不能 await（dispose 是同步的）：写文件不关心结果，失败也只是这次草稿没留住。
    _draftTimer?.cancel();
    for (final prefix in _heroOcclusionPrefixes) {
      HeroFlightOcclusion.unregisterPrefix(prefix);
    }
    _heroOcclusionPrefixes.clear();
    _input.removeListener(_onInputChanged);
    _focus.removeListener(_onFocusChanged);
    _stashDraft();
    unawaited(_saveDrafts());
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    _tailRev.dispose();
    super.dispose();
  }

  /// 滚动位置变化 → 重新判定是否贴底。
  ///
  /// 只在**真的换了状态**时才 setState：拖拽时这个回调每帧都来，
  /// 每次都重建整页会让流式输出本来就吃紧的帧更卡。
  ///
  /// 注意这里判的是 `extentAfter`（下方还剩多少没滚）而不是
  /// `pixels >= maxScrollExtent`：内容不足一屏时两者不等价，用后者会
  /// 一直判定成「没贴底」，小圆钮就永远挂在那儿。
  void _onScroll() {
    if (!mounted || !_scroll.hasClients) return;
    final atBottom = sticksToBottom(_scroll.position.extentAfter);
    if (atBottom != _stickBottom) {
      setState(() => _stickBottom = atBottom);
    }
  }

  /// 回到最新内容。
  ///
  /// 用 `animateTo` 而不是 `jumpTo`：用户是主动点回来的，滑一下能看清
  /// 「刚才看到哪、现在到哪」。滚动动画期间 `_stickBottom` 已经是 true，
  /// 后面新吐的字会继续跟随，不会被半路打断。
  void _jumpToLatest() {
    if (!_scroll.hasClients) {
      setState(() => _stickBottom = true);
      return;
    }
    setState(() => _stickBottom = true);
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 240),
      curve: Ios27Motion.easeOut,
    );
  }

  /// 跟随输出到底部。
  ///
  /// `force: true` 只给「用户主动制造新内容」的场合用（发送、重新生成、
  /// 切会话、点小圆钮）：那时他一定想看到新东西，哪怕刚才在上滑看历史。
  /// 流式输出的每帧调用一律不 force —— 这正是本次要修的地方。
  void _scrollToEnd({bool force = false}) {
    if (!force && !_stickBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final focused = _focus.hasFocus;
    if (focused != _inputFocused) setState(() => _inputFocused = focused);
  }

  // ---------------- 发送 ----------------

  Future<void> _send([String? preset]) async {
    final typed = (preset ?? _input.text).trim();
    final att = _attachment;
    if (typed.isEmpty && att == null) return;
    // 附件正文拼在用户这句话后面一起发：模型看到的是「他要什么 + 文件内容」，
    // 而不是一份孤零零的文件。消息里保留【附件：名字】标记，回看时知道
    // 这段话是对哪份文件说的。
    final text = att == null
        ? typed
        : '${typed.isEmpty ? '' : '$typed\n\n'}'
              '【附件：${att.name}】\n\n${att.text}';
    final runner = AgentRunner.instance;

    // 【v1.26.16】运行中继续发 = 中途引导，不打断正在跑的任务。
    // 话直接写进当前轮的分支，模型下一轮就能看到；页面不用等它跑完。
    //
    // 【v1.26.28】但「运行中」必须先按**会话归属**判，不能看全局 `runner.busy`：
    // A 会话在后台跑、用户在 B 会话发消息时，老逻辑会把这句话 `steer` 进 A 的
    // 当前轮（在 B 说的话跑进 A 的对话），B 的输入框还会显示成停止键（一点就把
    // A 停了）。和 v1.26.4 修的「结果跑到另一个历史记录」是同一类，方向相反。
    final curId = _store.current?.id;
    // 【v1.26.89】不再因为「别的会话在跑」拦下发送：每个会话各有一轮，
    // 并行跑互不影响。旧逻辑在这里 toast「先停或等它结束」——现在这句话
    // 反而成了把 App 用成单窗口的原因。
    if (runner.runsFor(curId)) {
      _input.clear();
      _drafts.clear(curId);
      _focus.unfocus();
      // 附件已经拼进这句话发出去了，chip 必须一起清掉 —— 留着的话下一条
      // 消息会把同一份文件再发一遍（模型看到两份一样的正文，很容易答串）。
      _setAttachment(null);
      unawaited(_saveDrafts());
      // 【v1.26.92】运行中发消息 = **只存不发**。
      //
      // 之前是「倒计时 8 秒 + 等本轮结束 → 自动作为下一轮发出」。用户实测
      // 反馈：他只是想把话先记下来，几秒后屏幕上自己冒出一轮回答，像被抢了
      // 键盘；而且发出时刻不可预测（模型想得久就压着，答得快就趁他还在读
      // 上一段时插进来）。
      //
      // 现在：进队列后就静静待着，**只有用户按气泡上的 ▲ 才发**。
      // 按 ▲ 时如果这一轮还在跑，就插进当前轮（那是他要的「现在就说」）；
      // 已经跑完就作为下一轮提问发出去。没有第三种「到点了自己发」。
      final item = SteerQueue.instance.enqueue(
        text,
        sessionId: curId,
        presetId: _presetId,
        webSearch: _prefs.webSearchEnabled,
        think: _prefs.modelThinking,
      );
      if (item != null) {
        _toast('已存为待发，不会自动发出 —— 点上方气泡的 ▶ 才发。');
      }
      _scrollToEnd(force: true);
      return;
    }

    final p = _profiles.active;
    if (p == null || !p.usable) {
      setState(() {
        _error = '还没有可用的接口配置：请先填接口地址和模型名。';
        _errorSessionId = _store.current?.id;
      });
      await _openSettings();
      return;
    }

    // 绑定本轮会话：从这一刻起，这一轮的所有产物都写回这个 id，
    // 用户中途切走也不会串。没有当前会话就先开一个。
    final sid = (_store.current ?? _store.newSession()).id;

    _input.clear();
    _drafts.clear(sid);
    _focus.unfocus();
    // 【v1.26.29】发起新一轮提问：把上一轮残留的后台扫描状态彻底清掉。
    // 用户明确要求「全源扫描已结束后，在一个会话内发起下一次提问就不要再出现
    // 了」。只清这一轮在跑/已结束的旧卡；如果后台真的还在扫（scanning），保留。
    final scanSvc = WebNovelService.instance;
    if (!scanSvc.scanning) scanSvc.clearScanUi(sessionId: sid);
    setState(() {
      _error = null;
      _errorSessionId = null;
      _pause = null;
      _pauseSessionId = null;
      _lastUserText = typed.isEmpty ? att!.name : typed;
      _attachBySession.remove(sid);
    });
    unawaited(_saveDrafts());
    _scrollToEnd(force: true);

    await runner.start(
      profile: p,
      presetId: _presetId,
      webSearchEnabled: _prefs.webSearchEnabled,
      memoryEnabled: _prefs.memoryEnabled,
      modelThinking: _prefs.modelThinking,
      text: text,
      sessionId: sid,
    );
    if (mounted && _store.current?.id == sid) {
      await _prefs.rememberSession(sid);
    }
    // 【v1.26.60】高频提问 = 该换模型的信号。计数跨天自动归零，
    // 提示按天去重：今天问一百次也只出现一次，关掉后不再回来。
    //
    // 【v1.26.63】用户已用自己的 API key（baseUrl 不是内置免费源）时**不弹**：
    // 这条提示的落点是「去添加自己的 API、换更强的模型」，他本来就在用自己的，
    // 再劝一遍只会烦。只在白嫖内置免费源、且确实答不好时才提示。
    final asked = await _prefs.countQuestion();
    final onFreeSource = FreeSources.isBuiltinFree(p.baseUrl);
    if (asked >= kStrongTipAfterQuestions &&
        onFreeSource &&
        await _prefs.takeStrongTip()) {
      if (mounted) setState(() => _showStrongTip = true);
    }
  }

  /// 停止按钮：只停这一轮，不删已经写进会话的内容。
  Future<void> _stopRun() async {
    final r = AgentRunner.instance;
    // 【v1.26.28】运行中的提示是全局的，但停止键只该停「本会话」那一轮。
    // 别的会话在后台跑时本页显示的是发送键，正常点不到这里；真点到了就
    // 明确说明，绝不误停别的会话。
    if (!r.runsFor(_store.current?.id)) {
      _toast('这个对话没有在跑的任务');
      return;
    }
    await r.stop(sessionId: _store.current?.id);
    if (mounted) _toast('已停止');
  }

  /// 圆圈里一个加号：选文件给 AI 读。
  Widget _attachButton() {
    return Tooltip(
      message: '添加附件',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _attachBusy ? null : _pickAttachment,
        child: SizedBox(
          width: 24,
          height: 24,
          child: _attachBusy
              ? Padding(
                  padding: const EdgeInsets.all(4),
                  child: CircularProgressIndicator(
                    strokeWidth: 1.4,
                    valueColor: AlwaysStoppedAnimation(DsColors.iconSecondary),
                  ),
                )
              : Icon(IosIcons.add_rounded, size: 24, color: DsColors.iconPrimary),
        ),
      ),
    );
  }

  /// 已选附件：一条小 chip，点 × 取消。
  Widget _attachmentChip() {
    final a = _attachment!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Flexible(
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
              decoration: BoxDecoration(
                color: DsColors.brandContainer,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: DsColors.brandContainerBorder,
                  width: 0.92,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    IosIcons.description_outlined,
                    size: 13,
                    color: DsColors.brand,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      a.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: DsColors.brand),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _setAttachment(null),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        IosIcons.close_rounded,
                        size: 13,
                        color: DsColors.brand,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAttachment() async {
    // 【v1.26.84】归属在**点加号的那一刻**定下：读文件要几百毫秒，中途切走
    // 再回来也不该把这份文件挂到别的会话上。
    final owner = _store.current?.id;
    setState(() => _attachBusy = true);
    try {
      final f = await Native.pickFile();
      if (f == null) return;
      final a = await AttachmentReader.read(f);
      if (!mounted) return;
      _setAttachmentFor(owner, a);
      if (a.truncated) {
        _toast('文件较长，只取前 ${AttachmentReader.maxChars ~/ 1000}k 字');
      }
    } on AttachmentException catch (e) {
      if (mounted) _toast(e.message);
    } catch (e) {
      if (mounted) _toast('读不了这个文件：$e');
    } finally {
      if (mounted) setState(() => _attachBusy = false);
    }
  }

  /// 【v1.26.6】开关书源影响后续「找书」的搜源范围，先弹一句确认再发。
  Future<void> _confirmSourceToggle(String source, bool enabled) async {
    final r = await showGlassConfirm(
      context,
      title: enabled ? '启用这个书源？' : '关闭这个书源？',
      message: enabled
          ? '启用后「找书」会把它纳入搜索范围。\n书源：$source'
          : '关闭后「找书」不再搜这个源（书架里已有的书不受影响）。\n书源：$source',
      confirmLabel: enabled ? '启用' : '关闭',
      cancelLabel: '取消',
      destructive: !enabled,
    );
    if (r != true || !mounted) return;
    await _send(enabled ? '启用书源「$source」' : '关闭书源「$source」');
  }

  /// 【v1.26.99】接着跑：保留这一轮已经产出的一切，在原分支上加跑几趟。
  ///
  /// 与 [_retry] 的分工：
  /// - 续跑用在「跑满轮次先停下」这类停车点 —— 前面的回答是有效的，只是没做完；
  /// - 重试用在「模型没响应 / 接口报错」—— 上一次可能一个字都没出来。
  Future<void> _continueRun() async {
    if (_running) return;
    final sid = _pauseSessionId ?? _store.current?.id;
    setState(() {
      _pause = null;
      _pauseSessionId = null;
    });
    // 运行器侧用 `reuseTurn: true`：不 append 新的用户消息、不重写提问，
    // 直接在最后一轮上继续 —— 所以上面那些已经答完的内容一句都不会少。
    await AgentRunner.instance.continueRun(sessionId: sid);
    if (mounted) _scrollToEnd(force: true);
  }

  /// 【v1.26.99】重试 = 在**同一轮**上重答，不再「删掉这一轮再重发」。
  ///
  /// 历史教训两版：
  /// - v1.26.62 之前用 `clearCurrentMessages()`，一点就把整段会话清空；
  /// - v1.26.63 改成 `dropTurn()` 只删最后一轮 —— 但对「模型没响应」这种情况，
  ///   用户真正想要的是「再试一次刚才那件事」，不是「把刚才那轮抹掉」。而且
  ///   一旦这一轮已经写出了半截回答，`dropTurn` 会连那半截一起删掉，看起来
  ///   就是「点了重试，前面的记录就不见了」。
  ///
  /// 现在：提问已经在会话里 → 用 `reuseTurn: true` 在原分支上重答（提问不重发、
  /// 已有内容不删）；提问还没落盘（比如接口配置缺失就失败了）→ 才走普通发送。
  Future<void> _retry() async {
    final t = _lastUserText;
    if (t == null || _running) return;
    final sid = _errorSessionId ?? _store.current?.id;
    final s = sid == null ? null : _store.byId(sid);
    if (mounted && _store.current?.id == sid) {
      setState(() => _error = null);
    }
    final last = (s != null && s.turns.isNotEmpty) ? s.turns.last : null;
    final canReuse = last != null && last.userText.trim() == t.trim();
    final p = _profiles.active;
    if (canReuse && sid != null && p != null && p.usable) {
      await AgentRunner.instance.start(
        profile: p,
        presetId: _presetId,
        webSearchEnabled: _prefs.webSearchEnabled,
        memoryEnabled: _prefs.memoryEnabled,
        text: t,
        sessionId: sid,
        reuseTurn: true,
      );
      if (mounted) _scrollToEnd(force: true);
      return;
    }
    await _send(t);
  }

  Future<void> _openSettings() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const AssistantSettingsPage()));
    if (mounted) setState(() {});
  }

  void _newChat() {
    // 【v1.26.84】旧会话还没发出去的那半句留在它自己名下，新对话从空框开始
    // —— 「开个新对话」在用户心里就是一张白纸，不该带着上一条会话的草稿。
    _stashDraft();
    _store.newSession();
    _input.clear();
    _stickBottom = true;
    setState(() {
      _selectingMsgId = null;
      _streamText = '';
      _streamReasoning = '';
      _liveTools.clear();
      _error = null;
      _pause = null;
      _pauseSessionId = null;
    });
    unawaited(_saveDrafts());
  }

  // ---------------- 下载 ----------------

  /// 点书卡主体 → 打开与「正常搜书」一致的文献详情页（能看简介、入书架、阅读）。
  ///
  /// 卡片里带了完整命中就还原成 [LitHit] 直接进详情页；没带（旧缓存）就按 key
  /// 反查登记表；仍然没有（重启后会话里的旧卡片）给出可读提示，不白点。
  Future<void> _openBookDetail(BookHitView h, {String? sessionId}) async {
    var hit = h.hit ?? BookSearchService.instance.hitByKey(h.key);
    if (hit == null) {
      _toast('这条搜索结果已过期，请重新搜一次再看详情。');
      return;
    }
    BookSearchService.instance.register(hit);
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => LitDetailPage(hit: hit)));
    if (mounted) setState(() {});
  }

  Future<void> _download(BookHitView hit, {String? sessionId}) async {
    // 下载条归属到「点它的那个会话」，切走时不串到别的会话里。
    final owner = sessionId ?? _store.current?.id;
    if (_downloads.any((d) => d.key == hit.key && d.sessionId == owner)) return;
    final ok = await confirmDownload(context, hit.title);
    if (!ok || !mounted) return;
    final d = _ActiveDownload(key: hit.key, title: hit.title, sessionId: owner);
    setState(() => _downloads.add(d));
    try {
      final r = await downloadWithProgress(
        hit.key,
        onTick: (p, status) {
          if (!mounted) return;
          setState(() {
            d.progress = p ?? d.progress;
            if (status.isNotEmpty) d.status = status;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        d.done = true;
        d.progress = 1;
        d.status = '已加入书架：${r.filename}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        d.failed = true;
        d.status = '$e';
      });
    }
  }

  // ---------------- 历史会话 ----------------

  /// 选写作专家：旧 AI 写作工作台的 10 套提示词，这里作为对话模式复用。
  Future<void> _openPresets() async {
    final r = await showSheet<String>(
      context,
      _PresetSheet(current: _presetId),
    );
    if (!mounted || r == null) return;
    setState(() => _presetId = r == '__none__' ? null : r);
  }

  /// 【v1.26.84】把输入框里这半句话记到**当前会话**名下。
  ///
  /// 切走、新建对话、退出页面三处都要先调它，否则那半句话只会留在那个唯一的
  /// controller 里，跟着用户跑到下一条会话去。
  void _stashDraft() {
    final id = _store.current?.id;
    if (id == null) return;
    _drafts.set(id, _input.text);
  }

  /// 【v1.26.84】打字时**延迟**记草稿：每敲一个字就写一次 prefs.json 太浪费，
  /// 停手 1.2 秒再落盘一次。
  ///
  /// 这条路只防「杀进程 / 崩溃」；正常切会话、退页面走的是 [_stashDraft] 的
  /// 即时路径（那边一次就够，不该等防抖）。顺带把会话栏上的「草稿」角标
  /// 同步出来 —— 用户当前这条会话写了半句话，切走时也要能看到它。
  void _onInputChanged() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      _stashDraft();
      unawaited(_saveDrafts());
      setState(() {});
    });
  }

  /// 把草稿表落盘。顺手清掉已删会话的草稿（否则删掉的会话会一直占着一条）。
  Future<void> _saveDrafts() async {
    _drafts.prune(_store.sessions.map((s) => s.id));
    await _prefs.saveDrafts(_drafts.toJson());
  }

  /// 【v1.26.40】侧栏里点一条会话：切过去，但不关栏。
  ///
  /// 与弹层里的 `Navigator.pop(id)` 不同——弹层切会话要顺手收面板，
  /// 常驻侧栏要留在原地，用户可能连着翻好几条对比。
  Future<void> _selectSession(String id) async {
    if (id == _store.current?.id) return;
    // 【v1.26.84】先把旧会话的半句存下，再把新会话的半句填回来。
    // 顺序不能反：先 select 的话 `_stashDraft` 会把旧文字记到新会话头上。
    _stashDraft();
    _store.select(id);
    final draft = _drafts.of(id);
    _input.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
    _stickBottom = true;
    _scrollToEnd(force: true);
    await _prefs.rememberSession(id);
    // 不 await 落盘：切会话的手感不该等一次文件写。
    unawaited(_saveDrafts());
    if (mounted) setState(() { _selectingMsgId = null; });
  }

  /// 【v1.26.40】侧栏里把当前会话删掉之后。
  ///
  /// 和弹层同一约束（v1.26.26）：删空了必须补一条可用会话，
  /// 否则整页只剩一个发不出消息的输入框。
  void _afterSessionDeleted() {
    // 【v1.26.84】删掉的会话不该继续在草稿表 / 附件表里留着东西。
    final alive = _store.sessions.map((s) => s.id).toSet();
    _attachBySession.removeWhere((k, _) => !alive.contains(k));
    // 【v1.26.89】删掉的会话若有一轮还在跑，把那份 run 一起清掉（停任务 +
    // 拆监听）。留着它只会在后台继续写一个已经不存在的会话。
    for (final k in AgentRunner.instance.runsSnapshot.keys) {
      if (k.isNotEmpty && !alive.contains(k)) AgentRunner.instance.forget(k);
    }
    unawaited(_saveDrafts());
    if (_store.current == null) {
      _newChat();
    } else if (mounted) {
      setState(() {});
    }
  }

  // ---------------- 会话导入 / 导出（v1.26.7） ----------------

  /// 把全部会话打成一个 ZIP，用系统分享面板发出去。
  Future<void> _exportAllSessions() async {
    if (_store.sessions.isEmpty) {
      _toast('还没有会话可以导出');
      return;
    }
    try {
      final dir = await getTemporaryDirectory();
      final out = Directory('${dir.path}/ai_export');
      final f = await SessionTransfer.exportZip(
        _store.sessions.toList(),
        outDir: out,
        appVersion: kAppVersion,
      );
      final ok = await Native.shareFile(
        f.path,
        mime: 'application/zip',
        subject: 'AI 会话备份',
      );
      if (mounted) {
        _toast(
          ok ? '已交给系统分享（${_store.sessions.length} 条会话）' : '已导出到 ${f.path}',
        );
      }
    } catch (e) {
      if (mounted) _toast('导出失败：$e');
    }
  }

  /// 选一个 ZIP 导进来。id 撞了会自动换新 id，不会覆盖现有会话。
  Future<void> _importSessions() async {
    final picked = await Native.pickFile();
    if (picked == null || !mounted) return;
    if (!picked.ext.eq('zip')) {
      _toast('请选择一个 .zip 会话包');
      return;
    }
    try {
      final list = await SessionTransfer.readZip(File(picked.path));
      var imported = 0;
      var skipped = 0;
      final titles = <String>[];
      for (final j in list) {
        final s = await _store.importSession(j, renameIfConflict: true);
        if (s == null) {
          skipped++;
        } else {
          imported++;
          titles.add(s.title);
        }
      }
      if (mounted) {
        _toast(
          ImportResult(
            imported: imported,
            skipped: skipped,
            titles: titles,
          ).message,
        );
        setState(() {});
      }
    } catch (e) {
      if (mounted) _toast('导入失败：$e');
    }
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 【v1.26.59】会话栏在两种宽度下是**同一根** `_SideRail`，只是挂法不同：
    //  · 平板：同一根栏做常驻左栏，宽度动画收起 / 展开（[_railOpen]，默认收起）
    //  · 手机：盖在对话上的抽屉，默认收起（[_phoneRail]），点遮罩、选一条会话
    //    或按顶栏那颗 ⊟ 都能收回。
    // 用户口径「手机端做成平板端的样子」= 同一个列表、同一种行结构，只是不
    // 占常驻宽度。原先手机上那套「顶栏历史图标 + 底部弹层」已经删掉。
    if (!Layout.isTablet(context)) {
      return PopScope(
        // 抽屉展开时，系统返回键先收抽屉，而不是直接退出对话页 ——
        // 这是抽屉的默认预期；否则用户按返回会连页面一起没了。
        canPop: !_phoneRail,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _phoneRail) {
            setState(() => _phoneRail = false);
          }
        },
        child: Stack(
          children: [
            Positioned.fill(child: _chatArea(context)),
            _railDrawer(context),
          ],
        ),
      );
    }
    return Row(
      children: [
        AnimatedContainer(
          duration: Ios27Motion.slow,
          curve: Ios27Motion.sheet,
          width: _railOpen ? _SideRail.width : 0,
          // 宽度动画到 0 的过程中，固定宽度的子项会被压扁成一列竖排字
          // （Row 里 Expanded/Text 都会跟着收窄重排）。OverflowBox 让它
          // 始终按 288 排版、由外层 ClipRect 裁掉越界部分，收起过程就变成
          // 干净的「推出去」而不是「挤变形」。
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: _SideRail.width,
              maxWidth: _SideRail.width,
              child: _rail(closeOnSelect: false),
            ),
          ),
        ),
        Expanded(child: _chatArea(context)),
      ],
    );
  }

  /// 会话栏本体。宽窄两种挂法共用，只差「选中一条之后要不要收起来」。
  Widget _rail({required bool closeOnSelect}) {
    void closeIfNeeded() {
      if (closeOnSelect && mounted) setState(() => _phoneRail = false);
    }

    return _SideRail(
      currentId: _store.current?.id,
      draftIds: _drafts.sessionIds.toSet(),
      // 【v1.26.89】多会话并行：侧栏把正在跑的那几条标出来。
      runningIds: AgentRunner.instance.activeSessions.toSet(),
      onSelect: (id) {
        _selectSession(id);
        closeIfNeeded();
      },
      onNew: () {
        _newChat();
        closeIfNeeded();
        if (mounted) setState(() {});
      },
      onImport: _importSessions,
      onExport: _exportAllSessions,
      onDeleted: _afterSessionDeleted,
      onOpenModel: () {
        closeIfNeeded();
        _openModelSheet();
      },
      onOpenPresets: () {
        closeIfNeeded();
        _openPresets();
      },
      onOpenArtifacts: () {
        closeIfNeeded();
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const ArtifactsPage()),
        );
      },
      onOpenSettings: () {
        closeIfNeeded();
        _openSettings();
      },
      onClose: () {
        setState(() {
          if (closeOnSelect) {
            _phoneRail = false;
          } else {
            _railOpen = false;
          }
        });
      },
    );
  }

  /// 手机上的抽屉：遮罩 + 从左侧滑出的会话栏。
  ///
  /// 【为什么要 AnimatedSwitcher 而不是常驻 + AnimatedSlide】
  /// 常驻的话，收起状态下那根 288 宽的会话列表仍然在树里跟着每次重建一起
  /// build —— 流式输出一秒重建二十次，等于后台一直重排一份看不见的列表。
  /// 这里收起后连 widget 都不在，抽屉关着时是零成本。
  ///
  /// 进场：`TweenAnimationBuilder` 从「整块推到屏外」滑进来 + 遮罩同步渐显；
  /// 退场：交给 AnimatedSwitcher 的淡出（抽屉收回去不需要拖着走）。
  Widget _railDrawer(BuildContext context) {
    return Positioned.fill(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        switchInCurve: Ios27Motion.easeOut,
        switchOutCurve: Ios27Motion.easeOut,
        transitionBuilder: (child, anim) =>
            FadeTransition(opacity: anim, child: child),
        child: _phoneRail
            ? _railDrawerBody()
            : const SizedBox.shrink(key: ValueKey<String>('rail-closed')),
      ),
    );
  }

  Widget _railDrawerBody() {
    return TweenAnimationBuilder<double>(
      key: const ValueKey<String>('rail-open'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Ios27Motion.sheet,
      builder: (context, t, _) => Stack(
        children: [
          // 遮罩：点一下就收回（比顶栏那颗键更顺手，也是抽屉的默认手势）。
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _phoneRail = false),
              child: ColoredBox(
                color: Ios27Colors.scrim.withValues(
                  alpha: 0.30 * t.clamp(0, 1),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: FractionalTranslation(
              translation: Offset(-1 + t, 0),
              child: _rail(closeOnSelect: true),
            ),
          ),
        ],
      ),
    );
  }

  bool _railIsOpen(BuildContext context) =>
      Layout.isTablet(context) ? _railOpen : _phoneRail;

  void _toggleRail(BuildContext context) {
    final tablet = Layout.isTablet(context);
    setState(() {
      if (tablet) {
        _railOpen = !_railOpen;
      } else {
        _phoneRail = !_phoneRail;
      }
    });
  }

  /// 会话里有没有消息。
  ///
  /// 【性能卡 B4】等价于 `s.messages.isNotEmpty`，但不把几百轮历史展开成
  /// 一个新列表只为判一次非空。
  static bool _hasMessages(AssistantSession s) {
    for (final t in s.turns) {
      if (t.current.messages.isNotEmpty) return true;
    }
    return false;
  }

  /// 对话主区：对齐参考 Demo（OpenDS v0.0.4）的顶栏 + 消息列表 + 输入区。
  ///
  Widget _chatArea(BuildContext context) {
    _heroScreenW = MediaQuery.sizeOf(context).width;
    const headH = DsDims.topBarHeight;
    final topInset = PageChrome.topInsetOf(context, headH);
    final cur = _store.current;
    final hasMessages = cur != null && _hasMessages(cur);

    return HeroOcclusionScope(
      resolver: _heroOccluderRects,
      child: ColoredBox(
      color: DsColors.bg,
      child: PageChrome(
        headerHeight: headH,
        background: null,
        contentMaxWidth: 820,
        header: _dsTopBar(context, hasMessages ? cur.title : null),
        // 消息区必须铺满整页：列表的顶部让位放进 ListView 的 padding，
        // 这样滚动时气泡才能从顶栏下面穿过去，被 PageChrome 的渐进模糊糊掉。
        // 以前在 Column 外层垫一块 SizedBox(topInset)，列表永远到不了顶栏后面。
        content: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: IosScrollbar(
                      controller: _scroll,
                      child: _list(topInset),
                    ),
                  ),
                  Positioned(
                    right: Layout.isTablet(context) ? 28 : 16,
                    bottom: 8,
                    child: _jumpToLatestButton(),
                  ),
                  if (_selectingMsgId != null)
                    Positioned(
                      right: Layout.isTablet(context) ? 28 : 16,
                      top: topInset + 6,
                      child: _selectDoneButton(),
                    ),
                ],
              ),
            ),
            KeyedSubtree(
              key: _heroSteerKey,
              child: const SteerQueueBar(),
            ),
            if (_showStrongTip)
              KeyedSubtree(key: _heroTipKey, child: _strongModelTip()),
            KeyedSubtree(key: _heroComposerKey, child: _composer()),
          ],
        ),
      ),
      ),
    );
  }

  /// 封面 Hero 飞行时要从飞行层里挖掉的组件矩形（全局坐标）。
  ///
  /// 顶部取「状态栏 + 顶栏 + 可能存在的横幅」整条带（它正好等于列表视口
  /// 的上边缘）；底部取队列条 / 提示条 / 输入区（它们的顶边正好是列表视口
  /// 的下边缘）。横向撑满整屏，免得平板上只裁中间 820 列。
  List<Rect> _heroOccluderRects() {
    final w = _heroScreenW;
    if (w <= 0) return const <Rect>[];
    Rect? rectOf(GlobalKey key, {bool needWidth = true}) {
      final ro = key.currentContext?.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
      final r = ro.localToGlobal(Offset.zero) & ro.size;
      if (r.height <= 0 || (needWidth && r.width <= 0)) return null;
      return r;
    }

    final out = <Rect>[];
    // 【批 171】顶部不再整块硬裁：聊天页的 PageChrome 已经把「状态栏 +
    // 顶栏 + 34dp 渐隐支撑区」挂在 HeroFrostGeometry 上，Hero 飞行层会用
    // 页面同款渐进模糊着色器把封面在模糊带里的部分糊掉、离开时渐进清晰，
    // 返回时再渐进糊回去。这里只保留底部输入区 / 队列条 / 提示条这些真正
    // 在模糊带之外的硬遮挡。
    for (final key in <GlobalKey>[
      _heroSteerKey,
      _heroTipKey,
      _heroComposerKey,
    ]) {
      final r = rectOf(key);
      if (r != null) out.add(Rect.fromLTRB(0, r.top, w, r.bottom));
    }
    return out;
  }

  void _ensureHeroOcclusion(String prefix) {
    if (prefix.isEmpty || !_heroOcclusionPrefixes.add(prefix)) return;
    HeroFlightOcclusion.registerPrefix(prefix, _heroOccluderRects);
  }

  /// 参考 Demo 的顶栏：左返回 + 菜单，中间标题 + 模型上下文副标题，右自动朗读 + 新对话。
  ///
  /// 【v1.34.112】左上角补上悬浮玻璃返回键（对齐「校园跑组队匹配」APP）：
  /// 绝对定位在标题栏最左侧；顶栏行首固定让出返回键的宽度 + 间距，
  /// 菜单、标题和右侧图标整体右移，不会和返回键重叠。
  Widget _dsTopBar(BuildContext context, String? title) {
    final p = _profiles.active;
    var contextLabel = p?.name ?? '选择模型';
    if (_contextWindow > 0 && _contextTokens > 0) {
      final pct = ((_contextTokens * 100) / _contextWindow).round();
      contextLabel = '$contextLabel · 上下文 ${pct < 0 ? 0 : (pct > 999 ? 999 : pct)}%';
      if (_contextCached > 0 && _contextTokens > 0) {
        final hit = ((_contextCached * 100) / _contextTokens).round();
        contextLabel = '$contextLabel · 缓存 ${hit.clamp(0, 100)}%';
      }
    }
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    const rowLeft = NavBack.leading + NavBack.hitSize + 6;
    return SizedBox(
      height: DsDims.topBarHeight,
      child: Stack(
        children: [
          if (canPop)
            Positioned(
              left: NavBack.leading,
              top: (DsDims.topBarHeight - NavBack.hitSize) / 2,
              child: const NavBack(),
            ),
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(
                left: canPop ? rowLeft : 1.9,
                right: 0.2,
              ),
              child: Row(
                children: [
                  _dsTopButton(
                    icon: IosIcons.menu_rounded,
                    tooltip: _railIsOpen(context) ? '收起会话列表' : '打开侧边栏',
                    onTap: () => _toggleRail(context),
                  ),
                  if (title != null) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _openModelSheet,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 18.5 / 15,
                                fontWeight: FontWeight.w500,
                                color: DsColors.bodyText,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              contextLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                height: 13 / 10.5,
                                color: DsColors.labelTertiary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ] else
                    const Spacer(),
                  _dsTopButton(
                    icon: _autoRead
                        ? IosIcons.volume_up_outlined
                        : IosIcons.volume_off_outlined,
                    tooltip: '自动朗读',
                    onTap: () {
                      setState(() => _autoRead = !_autoRead);
                      _toast(_autoRead ? '已开启自动朗读' : '已关闭自动朗读');
                    },
                  ),
                  const SizedBox(width: 4),
                  _dsTopButton(
                    icon: IosIcons.add_comment_outlined,
                    tooltip: '开启新对话',
                    onTap: _newChat,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dsTopButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: DsDims.topIconButton,
          height: DsDims.topIconButton,
          child: IosIcon(icon, size: DsDims.topIconSize, color: DsColors.iconPrimary),
        ),
      ),
    );
  }

  /// 高频提问后的建议条。不是弹窗、不抢焦点、不停止当前输出。
  Widget _strongModelTip() {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.md)
            .copyWith(side: BorderSide(color: AppColors.line, width: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '回答不满意？换个能力更强的模型，执行任务的效果会明显更好。',
            style: TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          const SizedBox(height: 2),
          Text(
            '当前用的是免费共享源，模型能力有限。到 AI 设置里换一个更强的模型'
            '（或填自己的 API Key），比反复重问更有效。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.45,
              color: AppColors.inkSoft,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () {
                  setState(() => _showStrongTip = false);
                  _openSettings();
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('去配置', style: TextStyle(fontSize: 12)),
              ),
              Pressable(
                onTap: () => setState(() => _showStrongTip = false),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    IosIcons.close_rounded,
                    size: 15,
                    color: AppColors.inkFaint,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _list(double topInset) {
    final cur = _store.current;
    // 【性能卡 B4】先按版本对齐历史的描述：没变的轮次沿用，只有动过的重算。
    final walks = _plan.debugFullWalks;
    final described = _plan.debugTurns;
    _plan.sync(cur);
    AssistantChatPage.debugHistoryWalks += _plan.debugFullWalks - walks;
    AssistantChatPage.debugHistoryTurns += _plan.debugTurns - described;

    final tail = _tailState();
    final items = _plan.childCount;

    final empty =
        items == 0 &&
        !tail.showStreamText &&
        tail.liveTools.isEmpty &&
        tail.downloads.isEmpty;
    // 空态里没有尾部可刷新：这期间运行器的通知要走整页重建（见 `_onRunner`）。
    _listEmpty = empty;

    final showBanner =
        !_prefs.bannerDismissed && _profiles.allIsFreeSource;
    if (empty) {
      final emptyCenter = Center(child: _emptyState());
      if (!showBanner) return emptyCenter;
      // 空会话也保留免费源横幅；此时没有滚动内容，不需要让列表穿头。
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.only(top: topInset + 4),
            child: FreeSourceBanner(
              onOpenSettings: _openSettings,
              onClose: () => _prefs.dismissBanner(),
            ),
          ),
          Expanded(child: emptyCenter),
        ],
      );
    }

    final tablet = Layout.isTablet(context);
    final hpad = tablet ? 28.0 : DsDims.pageHorizontal;
    // 列表下标：[横幅] + 历史子项 + 尾部。
    final base = showBanner ? 1 : 0;
    final historyEnd = base + items;
    final sessionId = cur?.id;
    // 【性能卡 B4】按需构建：只有进了视口（含预建区）的行才构造组件。
    // 以前是 `ListView(children: _renderMessages())`，每次重建都把全部轮次、
    // 分支、工具结果重走一遍并提前构造好每一行 —— 模型每吐一段字，几百轮
    // 的历史就跟着重算一次。
    return ListView.custom(
      controller: _scroll,
      // 顶部让位放进滚动列表自身，气泡滑上去时才能穿过顶栏下的渐进模糊。
      padding: EdgeInsets.only(
        top: showBanner ? topInset + 4 : topInset + 14,
        bottom: 24,
      ),
      childrenDelegate: SliverChildBuilderDelegate(
        (context, index) {
          if (showBanner && index == 0) {
            return Padding(
              key: _bannerKey,
              padding: EdgeInsets.symmetric(horizontal: hpad),
              child: FreeSourceBanner(
                onOpenSettings: _openSettings,
                onClose: () => _prefs.dismissBanner(),
              ),
            );
          }
          if (index < historyEnd) return _historyChild(index - base, hpad);
          return _tailChild(sessionId, hpad);
        },
        childCount: historyEnd + 1,
        // 历史行带着「会话 + 轮次 + 分支 + 消息」的身份。删一轮、切分支之后，
        // Flutter 用它判断挂着的旧行该挪到哪儿、还是已经不属于这里。
        findChildIndexCallback: (key) {
          if (key is! ValueKey<ChatHistorySlot>) return null;
          final i = _plan.childIndexOf(key.value);
          return i == null ? null : base + i;
        },
      ),
    );
  }

  static const Key _bannerKey = ValueKey<String>('chat-banner');

  /// 尾部要画什么。页面重建和尾部自己刷新都从这里取，两边口径一致。
  ({
    bool showLive,
    String streamText,
    String streamReasoning,
    bool showStreamText,
    bool showStreamReasoning,
    List<_LiveTool> liveTools,
    List<_ActiveDownload> downloads,
    String? error,
    String? pause,
    String? autoContinueNote,
  }) _tailState() {
    // 临时态只属于「发起那一轮的那个会话」：切到别的会话时，这些不该露脸。
    final viewingId = _store.current?.id;
    final showLive = _runningSessionId == viewingId;
    final streamText = showLive ? _streamText : '';
    final streamReasoning = showLive ? _streamReasoning : '';
    // 【v1.26.85】已经写进会话的工具卡由历史渲染接管，实时层不能再画一遍：
    // `toolResult` 事件比 `appendToBranch` 早到，两次通知之间同一张卡会同时
    // 出现在两处（用户看到「同一次搜索出现两遍」），一直挂到模型吐字为止。
    // 判据用 callId 是否落盘，不依赖两次通知的先后。
    final liveTools = showLive
        ? _unsettledLiveTools(_liveTools)
        : const <_LiveTool>[];
    // 【v1.26.82】实时态 vs 已落盘：`appendToBranch` 是先 notify 再写盘，那
    // 几十毫秒里历史气泡和底部流式气泡会同时存在 —— 同一段话出现两遍。
    // 这里按「最后一轮已落盘的 assistant 内容」挡掉那个窗口。
    final settled = _settledTail();
    final showStreamText =
        streamText.isNotEmpty &&
        !liveTextSettled(liveText: streamText, lastAssistant: settled.$1);
    // 正文在显示时，思考块作为它的前缀一起显示（思考先于正文产生）。
    // 正文被判定「已落盘」而藏掉时，思考块也要一起藏 —— 否则正文消失、
    // 思考块多挂一帧，看起来像是闪了一下。
    final showStreamReasoning =
        streamReasoning.isNotEmpty &&
        !liveReasoningSettled(
          liveReasoning: streamReasoning,
          liveText: showStreamText ? streamText : '',
          lastReasoning: settled.$2,
        );

    return (
      showLive: showLive,
      streamText: streamText,
      streamReasoning: streamReasoning,
      showStreamText: showStreamText,
      showStreamReasoning: showStreamReasoning,
      liveTools: liveTools,
      // 下载条同理：只显示发起于当前会话的下载。
      downloads: _downloads
          .where((d) => d.sessionId == viewingId)
          .toList(),
      error: _errorSessionId == viewingId ? _error : null,
      // 【v1.26.99】续跑卡同样只属于发起那一轮的会话。
      pause: _pauseSessionId == viewingId ? _pause : null,
      // 失败自动续跑的等待提示也只属于正在跑的那个会话。
      autoContinueNote: showLive ? _autoContinueNote : null,
    );
  }

  /// 列表最后一个子项：正在输出的内容、工具卡、下载条、错误 / 续跑卡。
  ///
  /// 【性能卡 B4】它自己监听 [_tailRev]。流式期间运行器的通知只让这一块
  /// 重建，上面的历史一行都不动；上滑到很远时它根本不在树里，连这一块也省了。
  Widget _tailChild(String? sessionId, double hpad) {
    return Padding(
      key: ValueKey<String>('chat-tail:${sessionId ?? ''}'),
      padding: EdgeInsets.symmetric(horizontal: hpad),
      child: AnimatedBuilder(
        animation: _tailRev,
        builder: (context, _) {
          AssistantChatPage.debugTailBuilds++;
          final tail = _tailState();
          final (
            :showLive,
            :streamText,
            :streamReasoning,
            :showStreamText,
            :showStreamReasoning,
            :liveTools,
            :downloads,
            :error,
            :pause,
            :autoContinueNote,
          ) = tail;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showStreamText)
                _aiBubble(
                  streamText,
                  streaming: true,
                  reasoning: showStreamReasoning ? streamReasoning : '',
                  // 流式只有一块，键固定即可：用户在流式期间点开的思考块，落盘
                  // 之后由历史卡接管时用的又是另一个键（位置变了，接受重来）。
                  persistId: 'live',
                ),
              // 流式阶段只吐了思维链、正文还没开始时，也得让用户看见「它在想什么」。
              if (!showStreamText && showStreamReasoning && _running)
                _aiBubble(
                  '',
                  streaming: true,
                  reasoning: streamReasoning,
                  persistId: 'live',
                ),
              for (final t in liveTools) _liveToolTile(t),
              for (final d in downloads) _downloadTile(d),
              // 网文全源扫描的后台进度（只有真的在扫/刚扫完才出现）
              _novelScanTile(),
              if (autoContinueNote != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          valueColor: AlwaysStoppedAnimation(AppColors.inkFaint),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          autoContinueNote,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (error != null) _errorBox(error),
              // 【v1.26.99】「跑满轮次先停下」不是错误：给的是「继续」而不是「重试」。
              if (pause != null && error == null) _pauseBox(pause),
              // 摘要那几秒哪怕已经有正文（上一轮写的）也要显示：
              // 那时模型一句话都没在吐，用户只会看到内容停住不动。
              if (showLive &&
                  _running &&
                  (_compacting ||
                      (!showStreamText && liveTools.isEmpty && !showStreamReasoning)))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          valueColor: AlwaysStoppedAnimation(AppColors.inkFaint),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _compacting ? '正在整理上下文…' : '正在思考…',
                        style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 实时工具卡里**还没落盘**的那些。
  ///
  /// 【v1.26.85】工具卡的生命有两条平行轨道：实时层（`AgentRunner.tools`）和
  /// 会话消息（`appendToBranch` 写进去的 tool 消息）。交棒点就在「tool 消息
  /// 落盘」这一刻 —— 之后再画实时卡就是重复。这里按 callId 比对，不看事件
  /// 先后，两个 notify 谁先到都收敛到同一个结果。
  ///
  /// 只看最后一轮：实时卡永远是本轮产生的；更早轮次里就算有同 id 的调用
  /// （会话被复制 / 导入过）也不该把本轮正在跑的卡藏掉。
  List<_LiveTool> _unsettledLiveTools(List<_LiveTool> live) {
    if (live.isEmpty) return const <_LiveTool>[];
    final s = _store.current;
    if (s == null || s.turns.isEmpty) return live;
    final persisted = <String>{};
    for (final m in s.turns.last.current.messages) {
      final id = m.toolCallId;
      if (m.role == 'tool' && id != null && id.isNotEmpty) persisted.add(id);
    }
    if (persisted.isEmpty) return live;
    // `source_toggle` 的实时形态是「要启用/关闭这个源吗 + 两个按钮」，历史形态
    // 只是一行普通轨迹（没有按钮）。按 callId 收掉它等于把确认按钮一起收掉，
    // 所以这一种保持原样（传 null = 无从判断，一律保留）。
    final keep = keepUnsettledLiveTools([
      for (final t in live) t.name == 'source_toggle' ? null : t.callId,
    ], persisted);
    return [for (final i in keep) live[i]];
  }

  /// 当前会话最后一条已落盘的 assistant 消息的（正文, 思考）。
  ///
  /// 【v1.26.82】只盯**最后一轮**：更早的内容跟底部的流式气泡不可能撞（实时态
  /// 永远是本轮的）。取不到就返回两个空串，调用方据此判「没有可比的东西」。
  (String, String) _settledTail() {
    final s = _store.current;
    if (s == null || s.turns.isEmpty) return ('', '');
    final msgs = s.turns.last.current.messages;
    for (var i = msgs.length - 1; i >= 0; i--) {
      final m = msgs[i];
      if (m.role == 'assistant') return (m.content, m.reasoning);
    }
    return ('', '');
  }

  /// 给一张结果卡套上「它在会话里的身份」，供卡内折叠列表 / 诊断行做持久化。
  ///
  /// 【v1.26.83】卡片里的「展开全部 N 条」「展开看堆栈」都是局部状态；对话页
  /// 的列表按需构建，卡片滑出缓存区就被销毁，这些状态跟着丢。包一层
  /// [PersistScope] 之后，卡片内部随用随取，中间层不用逐级传参。
  Widget _scopedCard(Widget card, String sessionId, int turn, int msgIndex) {
    return PersistScope(id: '$sessionId:$turn:$msgIndex', child: card);
  }

  /// 历史里进了视口的一个子项：分支切换条，或者一条消息（连同它的结果卡）。
  ///
  /// 【性能卡 B4】列表真的要画这一行时才调用 —— 屏外的行不提前构造。
  Widget _historyChild(int child, double hpad) {
    final slot = _plan.slotAt(child);
    AssistantChatPage.debugHistoryRows++;
    final Widget row;
    if (slot.isBranchBar) {
      row = _branchBar(slot.sessionId, slot.turn, _plan.entry(slot.turn).turn);
    } else {
      row = _messageRow(slot, _plan.entry(slot.turn));
    }
    return Padding(
      // 键 = 它在会话里的身份，见 `findChildIndexCallback`。
      key: ValueKey<ChatHistorySlot>(slot),
      padding: EdgeInsets.symmetric(horizontal: hpad),
      child: row,
    );
  }

  /// 本轮到第 [k] 条之前的 tool_call_id → 工具名 / 原始参数。
  ///
  /// 只扫到这一条之前的消息：和原来边走边记的结果一致（同一个 id 在一轮里
  /// 出现两次时，前一张卡认的仍是前一次调用）。
  (Map<String, String>, Map<String, String>) _toolMapsOf(
    TurnBranch branch,
    int k,
  ) {
    // 本轮 tool_call_id → 工具名（分支内自洽，不跨轮串）
    final names = <String, String>{};
    // tool_call_id → 原始 arguments（JSON 串）。工具卡展开层用它显示
    // 「搜的是什么关键词」，否则用户点开只看到结果，不知道搜的什么。
    final argsById = <String, String>{};
    final msgs = branch.messages;
    for (var i = 0; i < k && i < msgs.length; i++) {
      final m = msgs[i];
      if (m.role != 'assistant') continue;
      for (final c in m.toolCalls) {
        names[c.id] = c.name;
        argsById[c.id] = c.arguments;
      }
    }
    return (names, argsById);
  }

  /// 一条消息画出来的全部内容（提问气泡 / 回答气泡 / 工具轨迹与结果卡）。
  ///
  /// 【v1.26.2】逐条兜底：某一条消息/书卡数据坏了（如来源给的字段类型
  /// 与预期不符）只跳过这一条剩下的部分，绝不能连累整页白屏。
  Widget _messageRow(ChatHistorySlot slot, ChatTurnEntry e) {
    final s = _store.current;
    if (s == null || s.id != slot.sessionId) return const SizedBox.shrink();
    final sid = s.id;
    final ti = slot.turn;
    final k = slot.message;
    final m = e.branch.messages[k];
    // 本轮「最终回答」= 最后一条有正文的 assistant 消息，重新生成按钮只挂它
    final lastTurn = s.turns.length - 1;
    final rows = <Widget>[];
    try {
      switch (m.role) {
        case 'user':
          if (m.content.trim().isNotEmpty) {
            // 长按菜单顶部要显示「今天 21:52」：用户消息自身通常没存 at
            // （只有模型消息在落盘时记了 at），退回本轮分支的 createdAt。
            final userAt = m.at ?? e.branch.createdAt;
            rows.add(
              _userBubble(
                m.content,
                atMs: userAt > 0 ? userAt : null,
                msgId: '$sid:$ti:$k',
              ),
            );
          }
        case 'assistant':
          if (m.content.trim().isNotEmpty) {
            rows.add(
              _aiBubble(
                m.content,
                turnIndex: ti,
                elapsedMs: m.elapsedMs,
                promptTokens: m.promptTokens,
                completionTokens: m.completionTokens,
                reasoning: m.reasoning,
                model: m.model,
                at: m.at,
                // 【v1.26.83】思考块的展开态要跨「滑出屏幕被销毁」存活。
                persistId: '$sid:$ti:$k',
                onRegenerate:
                    (ti == lastTurn &&
                        k == e.answerIdx &&
                        !_running &&
                        e.turn.userText.isNotEmpty)
                    ? () => _regenerate(ti)
                    : null,
              ),
            );
          }
        case 'tool':
          final (names, argsById) = _toolMapsOf(e.branch, k);
          final name = names[m.toolCallId] ?? '';
          final parsed = _parseToolResult(m.content);
          // 【v1.26.81】网页搜索的结果进卡片展开层：折叠态一行
          // （联网搜索 · 命中 N 条），点开原地看标题/站点/链接/摘要。
          // 以前结果摊在卡片外面单独一列，把真正的回答挤到下面。
          Widget? webDetails;
          if (name == 'web_search') {
            webDetails = _webDetailsOf(
              parsed.$1,
              argsById[m.toolCallId] ?? '',
            );
          }
          rows.add(
            ToolTraceTile(
              name: name,
              result: parsed.$1,
              details: webDetails,
              // 【v1.26.83】历史卡片的展开态要能跨「滑出屏幕被销毁」存活：
              // `ListView(children:)` 会在卡片离开缓存区后卸载它，而展开
              // 态存在组件私有字段里。
              // 【v1.26.85】键从「会话+轮次+下标」换成 **callId**：位置键和
              // 实时卡的键（原来是 `live:<callId>`）对不上，于是「流式时点开
              // 一张搜索卡、等它落盘」那一刻展开态会丢 —— 卡片自己合上了。
              // callId 在两条轨道上是同一个值，换成它就天然接得上。
              persistId: 'call:${m.toolCallId ?? '${s.id}:$ti:$k'}',
            ),
          );
          if (name == 'shelf_search' || name == 'shelf_filter') {
            // 【v1.26.69】书架命中：摆成封面卡，点一下直接进阅读器继续读。
            final cards = _shelfCardsOf(parsed.$2);
            if (cards.isNotEmpty) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.only(
                    left: 2,
                    top: 2,
                    bottom: 10,
                  ),
                  child: ShelfCardStrip(
                    items: cards,
                    onOpen: (c) => _openShelfCard(c, sessionId: s.id),
                  ),
                ),
              );
            }
          } else if (name == 'export_book' &&
              parsed.$1.ok &&
              parsed.$2 != null) {
            final d = parsed.$2!;
            rows.add(
              ExportResultCard(
                title: d['title']?.toString() ?? '',
                format: d['format']?.toString() ?? 'txt',
                path: d['path']?.toString() ?? '',
                bytes: (d['bytes'] as num?)?.toInt() ?? 0,
                onShare: () => _shareExport(d),
                onOpen: () => _openExport(d),
              ),
            );
          } else if (name == 'export_diagnostics' &&
              parsed.$1.ok &&
              parsed.$2 != null) {
            // 【v1.26.73】错误日志导出成品卡，复用「分享 / 打开」。
            final d = parsed.$2!;
            rows.add(
              ExportResultCard(
                title: d['title']?.toString() ?? '运行时错误日志',
                format: d['format']?.toString() ?? 'txt',
                path: d['path']?.toString() ?? '',
                bytes: (d['bytes'] as num?)?.toInt() ?? 0,
                onShare: () => _shareExport(d),
                onOpen: () => _openExport(d),
              ),
            );
          } else if (name == 'reading_stats' && parsed.$2 != null) {
            rows.add(_scopedCard(StatsCard(data: parsed.$2!), s.id, ti, k));
          } else if (name == 'cache_report' && parsed.$2 != null) {
            rows.add(
              _scopedCard(CacheReportCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'task_status' && parsed.$2 != null) {
            rows.add(
              _scopedCard(TaskStatusCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'app_diagnostics' && parsed.$2 != null) {
            // 【v1.26.73】诊断卡：错误记录一行一条，堆栈可展开。
            rows.add(
              _scopedCard(DiagnosticsCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'source_health' && parsed.$2 != null) {
            // 【v1.26.74】书源健康横向条形对比卡。
            rows.add(
              _scopedCard(SourceHealthCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'reader_list_notes' && parsed.$2 != null) {
            // 【v1.26.77】书签批注列表卡。
            rows.add(_scopedCard(NotesCard(data: parsed.$2!), s.id, ti, k));
          } else if (name == 'source_list' && parsed.$2 != null) {
            // 【v1.26.77】书源清单卡。
            rows.add(
              _scopedCard(SourceListCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'find_in_book' && parsed.$2 != null) {
            // 【v1.26.80】书内搜索命中卡：每章一行 + 「读这章」直达。
            final d = parsed.$2!;
            final bookName = d['book']?.toString() ?? '';
            rows.add(
              FindInBookCard(
                data: d,
                onOpenChapter: bookName.isEmpty
                    ? null
                    : (idx) => _openChapterByName(bookName, idx),
              ),
            );
          } else if (name == 'list_artifacts' && parsed.$2 != null) {
            // 【v1.26.80】AI 产物清单卡。
            rows.add(
              _scopedCard(ArtifactsCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'shelf_history' && parsed.$2 != null) {
            // 【v1.26.80】历史记录卡。
            rows.add(
              _scopedCard(HistoryCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'source_test' && parsed.$2 != null) {
            // 【v1.26.80】书源试跑结果卡（成功或 0 命中都展示）。
            rows.add(
              _scopedCard(SourceTestCard(data: parsed.$2!), s.id, ti, k),
            );
          } else if (name == 'shelf_book_info' &&
              parsed.$1.ok &&
              parsed.$2 != null) {
            // 【v1.26.76】单本书信息卡：封面 + 进度条 + 继续读。
            final d = parsed.$2!;
            rows.add(
              BookInfoCard(
                data: d,
                onOpen: () => _openShelfCard(
                  ShelfCardView(
                    bookId: d['bookId']?.toString() ?? '',
                    title: d['title']?.toString() ?? '',
                    author: d['author']?.toString() ?? '',
                    coverUrl: d['cover']?.toString() ?? '',
                    isComic: d['isComic'] == true,
                  ),
                  sessionId: s.id,
                ),
              ),
            );
          } else if (name == 'clean_cache' &&
              parsed.$1.ok &&
              parsed.$2 != null) {
            // 【v1.26.75】清缓存汇总卡。
            final d = parsed.$2!;
            final n = (d['deleted_files'] as num?)?.toInt() ?? 0;
            final freed = (d['freed_bytes'] as num?)?.toInt() ?? 0;
            final books =
                (d['books'] as List?)?.map((e) => e.toString()).toList() ??
                const <String>[];
            if (n > 0 || freed > 0) {
              rows.add(
                BulkActionCard(
                  title: '缓存清理完成',
                  icon: IosIcons.cleaning_services_outlined,
                  headline: fmtBytes(freed),
                  caption: '已释放',
                  accent: AppColors.success,
                  stats: {'本书': '${books.length}', '章节文件': '$n'},
                  chipsLabel: books.isEmpty ? null : '已清理的书',
                  chips: books,
                  footnote: '阅读进度、书签、划线都没动，下次读会重新联网取。',
                ),
              );
            }
          } else if (name == 'fix_missing_covers' &&
              parsed.$1.ok &&
              parsed.$2 != null) {
            // 【v1.26.75】批量补封面汇总卡。
            final d = parsed.$2!;
            final filled = (d['filled'] as num?)?.toInt() ?? 0;
            final missed =
                (d['missed'] as List?)?.map((e) => e.toString()).toList() ??
                const <String>[];
            final remaining = (d['remaining'] as num?)?.toInt() ?? 0;
            if (filled > 0 || missed.isNotEmpty) {
              rows.add(
                BulkActionCard(
                  title: '补封面完成',
                  icon: IosIcons.image_outlined,
                  headline: '$filled',
                  caption: '本已补上',
                  accent: AppColors.accent,
                  stats: {'没找到': '${missed.length}', '待处理': '$remaining'},
                  chipsLabel: missed.isEmpty ? null : '这几本没找到封面',
                  chips: missed,
                  footnote: remaining > 0
                      ? '还有 $remaining 本没处理，可以再让我补一次。'
                      : '书架里没封面的书都处理过了。',
                ),
              );
            }
          } else if (name == 'search_books' || name == 'search_papers') {
            final hits = _hitsOf(parsed.$2);
            if (hits.isNotEmpty) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.only(
                    left: 2,
                    top: 2,
                    bottom: 10,
                  ),
                  child: BookCardStrip(
                    hits: hits,
                    onDownload: (h) => _download(h, sessionId: s.id),
                    onOpen: (h) => _openBookDetail(h, sessionId: s.id),
                    downloadingKey: _downloads
                        .where(
                          (d) =>
                              d.sessionId == s.id && !d.done && !d.failed,
                        )
                        .map((d) => d.key)
                        .firstOrNull,
                  ),
                ),
              );
            }
          } else if (name == 'web_search') {
            // 结果已在上面的 ToolTraceTile.details 里（点开卡片看），
            // 这里不再在卡外重复铺一列来源。
          } else if (name == 'search_novels') {
            // 【v1.26.29】网文命中：封面卡片条（探索页式），可滑动、点进详情。
            final cards = _novelCardsOf(parsed.$2);
            if (cards.isNotEmpty) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.only(
                    left: 2,
                    top: 2,
                    bottom: 10,
                  ),
                  child: CoverCardStrip(
                    items: cards,
                    heroPrefix: 'ai-novel-${s.id}',
                    actionLabel: '抓取',
                    onOpen: (c) => _openNovelCard(c, s.id),
                    onAction: (c) => _fetchNovelByKey(c),
                  ),
                ),
              );
            }
          } else if (name == 'propose_book_covers') {
            // 【v1.26.66】封面候选：横排几张图，点哪张就把那本书的封面
            // 换成哪张（当场生效，不跳详情页）。
            final opts = _coverOptionsOf(parsed.$2);
            if (opts.isNotEmpty) {
              final bookId = parsed.$2?['bookId']?.toString() ?? '';
              final busyPrefix = '$bookId|';
              final current =
                  _coverPicked[m.toolCallId] ??
                  parsed.$2?['current']?.toString() ??
                  '';
              rows.add(
                Padding(
                  padding: const EdgeInsets.only(
                    left: 2,
                    top: 2,
                    bottom: 10,
                  ),
                  child: CoverPickStrip(
                    items: opts,
                    selected: current,
                    busyUrl:
                        _coverBusy
                            .where((k) => k.startsWith(busyPrefix))
                            .map((k) => k.substring(busyPrefix.length))
                            .firstOrNull ??
                        '',
                    onPick: (c) => _pickCover(
                      bookId,
                      c,
                      toolCallId: m.toolCallId ?? '',
                    ),
                  ),
                ),
              );
            }
          } else if (name == 'search_manga') {
            // 【v1.26.29】漫画命中：同款封面卡片，点进漫画详情。
            final cards = _mangaCardsOf(parsed.$2);
            if (cards.isNotEmpty) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.only(
                    left: 2,
                    top: 2,
                    bottom: 10,
                  ),
                  child: CoverCardStrip(
                    items: cards,
                    heroPrefix: 'ai-manga-${s.id}',
                    actionLabel: '看详情',
                    onOpen: (c) => _openMangaCard(c, s.id),
                  ),
                ),
              );
            }
          }
      }
    } catch (_) {
      // 这条剩下的部分渲染不了就跳过，保整页可读。
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    if (rows.length == 1) return rows.single;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  /// 【v1.26.7】分支切换条：‹ 2/3 ›，点箭头切到上一版/下一版回答。
  Widget _branchBar(String sessionId, int turnIndex, SessionTurn turn) {
    final n = turn.branches.length;
    final cur = turn.active.clamp(0, n - 1);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Row(
        children: [
          const SizedBox(width: 21),
          _branchArrow(
            IosIcons.chevron_left_rounded,
            enabled: cur > 0,
            onTap: () => _switchBranch(sessionId, turnIndex, cur - 1),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              '${cur + 1}/$n',
              style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
            ),
          ),
          _branchArrow(
            IosIcons.chevron_right_rounded,
            enabled: cur < n - 1,
            onTap: () => _switchBranch(sessionId, turnIndex, cur + 1),
          ),
          const SizedBox(width: 6),
          if (cur > 0)
            Text(
              '较早的版本',
              style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
            ),
        ],
      ),
    );
  }

  Widget _branchArrow(
    IconData icon, {
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: IosIcon(
          icon,
          size: 15,
          color: enabled ? AppColors.inkSoft : AppColors.line,
        ),
      ),
    );
  }

  Future<void> _switchBranch(
    String sessionId,
    int turnIndex,
    int branchIndex,
  ) async {
    await _store.setActiveBranch(
      sessionId: sessionId,
      turnIndex: turnIndex,
      branchIndex: branchIndex,
    );
    if (mounted) setState(() {});
  }

  /// 【v1.26.7】重新生成第 [turnIndex] 轮：新建一个分支、切过去、重跑一遍。
  Future<void> _regenerate(int turnIndex) async {
    if (_running) return;
    final s = _store.current;
    if (s == null) return;
    final text = s.turns.elementAtOrNull(turnIndex)?.userText ?? '';
    if (text.isEmpty) return;
    final p = _profiles.active;
    if (p == null || !p.usable) {
      _toast('还没有可用的接口配置');
      await _openSettings();
      return;
    }
    final sid = s.id;
    await _store.newBranch(sessionId: sid, turnIndex: turnIndex);
    if (!mounted) return;
    setState(() {
      _error = null;
      _errorSessionId = null;
      _lastUserText = text;
    });
    _scrollToEnd(force: true);
    // 【v1.26.16】重新生成也走运行器：用户退出页面不会打断它。
    await AgentRunner.instance.start(
      profile: p,
      presetId: _presetId,
      webSearchEnabled: _prefs.webSearchEnabled,
      memoryEnabled: _prefs.memoryEnabled,
      text: text,
      sessionId: sid,
      reuseTurn: true,
    );
  }

  (OpResult, Map<String, dynamic>?) _parseToolResult(String raw) =>
      _toolParseCache.parse(raw);

  List<BookHitView> _hitsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <BookHitView>[];
    for (final e in raw) {
      if (e is Map) {
        final v = BookHitView.fromJson(e.cast<String, dynamic>());
        if (v != null) out.add(v);
      }
    }
    return out;
  }

  /// 从 `search_novels` 结果的 data.items 还原封面卡片。
  /// 从 `propose_book_covers` 结果的 data.items 还原封面候选。
  List<CoverOptionView> _coverOptionsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <CoverOptionView>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final v = CoverOptionView.fromJson(e.cast<String, dynamic>());
      if (v != null) out.add(v);
    }
    return out;
  }

  /// 用户点了某张封面：落成本地文件再写进书，然后记下选中态。
  ///
  /// 走 [CoverTools.apply]（和工具侧同一个实现）：取图 → 验真 → 写
  /// `files/local/covers/<hash>.img` → 改 `Book.coverUrl`。好处是源站换 CDN、
  /// 加防盗链都不影响 —— 书架上的图是本地文件。
  Future<void> _pickCover(
    String bookId,
    CoverOptionView c, {
    String toolCallId = '',
  }) async {
    if (bookId.isEmpty) return;
    final key = '$bookId|${c.url}';
    if (_coverBusy.contains(key)) return;
    final item = app.shelfItemForId(bookId);
    if (item == null) {
      toast('这本书已经不在书架里了。');
      return;
    }
    setState(() => _coverBusy.add(key));
    final r = await CoverTools.apply(item.book, c.url, referer: c.referer);
    if (!mounted) return;
    setState(() {
      _coverBusy.remove(key);
      if (r.ok && toolCallId.isNotEmpty) {
        _coverPicked[toolCallId] = c.url;
      }
    });
    // apply 成功时写进去的是本地 file:// 地址，卡片上的对勾按「候选 URL」记，
    // 所以这里只用 op 的成败做反馈，不拿返回的 cover 去比对。
    toast(r.message);
  }

  List<NovelCardView> _novelCardsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <NovelCardView>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final j = e.cast<String, dynamic>();
      final key = j['key']?.toString() ?? '';
      final title = j['title']?.toString() ?? '';
      if (key.isEmpty || title.isEmpty) continue;
      final sourceUrl = j['sourceUrl']?.toString() ?? '';
      String referer = '';
      final u = Uri.tryParse(sourceUrl);
      if (u != null && u.host.isNotEmpty) referer = '${u.scheme}://${u.host}/';
      out.add(
        NovelCardView(
          key: key,
          title: title,
          author: j['author']?.toString() ?? '',
          sourceName: j['source']?.toString() ?? '',
          coverUrl: j['cover']?.toString() ?? '',
          referer: referer,
          // 【v1.26.31】这几项随卡片落盘，重启/换会话后仍能重建书目进详情页
          sourceUrl: sourceUrl,
          bookUrl: j['bookUrl']?.toString() ?? '',
          intro: j['intro']?.toString() ?? '',
          lastChapter: j['lastChapter']?.toString() ?? '',
        ),
      );
    }
    return out;
  }

  /// 把导出的文件交给系统分享面板。
  Future<void> _shareExport(Map<String, dynamic> d) async {
    final path = d['path']?.toString() ?? '';
    final format = d['format']?.toString() ?? 'txt';
    final title = d['title']?.toString() ?? '';
    if (path.isEmpty) {
      _toast('这条导出结果没有文件路径。');
      return;
    }
    final ok = await Native.shareFile(
      path,
      mime: _mimeOfFormat(format),
      subject: title,
    );
    if (!mounted) return;
    _toast(ok ? '已交给系统分享' : '没有可用的分享应用');
  }

  /// 用系统里的其它应用打开导出的文件（TXT/EPUB/HTML 交给外部阅读器）。
  Future<void> _openExport(Map<String, dynamic> d) async {
    final path = d['path']?.toString() ?? '';
    final format = d['format']?.toString() ?? 'txt';
    if (path.isEmpty) {
      _toast('这条导出结果没有文件路径。');
      return;
    }
    final ok = await Native.openFile(path, mime: _mimeOfFormat(format));
    if (!mounted) return;
    _toast(ok ? '已用其它应用打开' : '没有能打开该文件的应用');
  }

  static String _mimeOfFormat(String format) => switch (format.toLowerCase()) {
    'epub' => 'application/epub+zip',
    'html' => 'text/html',
    _ => 'text/plain',
  };

  /// 从 `shelf_search` / `shelf_filter` 结果的 data.items 还原书架封面卡。
  List<ShelfCardView> _shelfCardsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <ShelfCardView>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final j = e.cast<String, dynamic>();
      final bookId = j['bookId']?.toString() ?? '';
      final title = j['title']?.toString() ?? '';
      if (bookId.isEmpty || title.isEmpty) continue;
      final idx = (j['chapter_index'] as num?)?.toInt() ?? 0;
      final count = (j['chapter_count'] as num?)?.toInt() ?? 0;
      final progressText = count > 0
          ? (idx >= count - 1 ? '已读完 · $count 章' : '第 ${idx + 1}/$count 章')
          : (idx > 0 ? '第 ${idx + 1} 章' : '还没翻过');
      out.add(
        ShelfCardView(
          bookId: bookId,
          title: title,
          author: j['author']?.toString() ?? '',
          coverUrl: j['cover']?.toString() ?? '',
          progressText: progressText,
          isComic: j['is_comic'] == true,
        ),
      );
    }
    return out;
  }

  /// 点书架卡：直接打开阅读器（小说）/漫画阅读页，从上次读到的章继续。
  /// 【v1.26.80】按书名 + 章号直接打开阅读器并跳到那一章（书内搜索卡的「读这章」）。
  Future<void> _openChapterByName(String bookName, int chapterIndex) async {
    final key = bookName.trim();
    if (key.isEmpty) return;
    ShelfItem? item;
    for (final it in app.shelf) {
      if (it.book.name == key) {
        item = it;
        break;
      }
    }
    if (item == null) {
      for (final it in app.shelf) {
        if (it.book.name.contains(key) || key.contains(it.book.name)) {
          item = it;
          break;
        }
      }
    }
    if (item == null) {
      _toast('这本书已经不在书架上了。');
      return;
    }
    final ready = await app.ensureToc(item);
    if (!mounted) return;
    if (ready.totalChapters == 0) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => DetailPage(book: ready.book)));
      if (mounted) setState(() {});
      return;
    }
    // 书内搜索返回的章号是 1 基（第 1 章 = 1），阅读器下标 0 基，这里换算并夹住。
    final start = (chapterIndex - 1).clamp(0, ready.totalChapters - 1);
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ready.book.isComic
            ? ComicPage(item: ready, startIndex: start)
            : ReaderPage(item: ready, startIndex: start),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openShelfCard(ShelfCardView c, {String? sessionId}) async {
    final item = app.shelfItemForId(c.bookId);
    if (item == null) {
      _toast('这本书已经不在书架上了。');
      return;
    }
    final ready = await app.ensureToc(item);
    if (!mounted) return;
    if (ready.totalChapters == 0) {
      // 没有目录（本地书还没解析 / 源书没抓过）：退回详情页，让用户决定。
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => DetailPage(book: ready.book)));
      if (mounted) setState(() {});
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ready.book.isComic
            ? ComicPage(item: ready, startIndex: ready.chapterIndex)
            : ReaderPage(item: ready, startIndex: ready.chapterIndex),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 从 `search_manga` 结果的 data.items 还原封面卡片。
  List<NovelCardView> _mangaCardsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <NovelCardView>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final j = e.cast<String, dynamic>();
      final key = j['key']?.toString() ?? '';
      final title = j['title']?.toString() ?? '';
      if (key.isEmpty || title.isEmpty) continue;
      final sourceId = j['sourceId']?.toString() ?? '';
      final base = manga.sources[sourceId]?.baseUrl ?? '';
      out.add(
        NovelCardView(
          key: key,
          title: title,
          sourceName: j['source']?.toString() ?? '',
          coverUrl: j['cover']?.toString() ?? '',
          referer: base,
          isManga: true,
          // 【v1.26.31】漫画详情要 brief.url（详情页 absolute 地址），
          // 以前没存导致点进去 url 为空、详情加载不出来。
          bookUrl: j['url']?.toString() ?? '',
        ),
      );
    }
    return out;
  }

  /// 点网文卡：进书籍详情页（与正常搜书一致的 DetailPage，能看简介/目录/入书架）。
  ///
  /// `sessionId` 必须来自渲染这张卡的消息所属会话（`s.id`），不能取
  /// `_store.current?.id`：卡片 Hero tag 是用 `s.id` 拼的，旧会话卡片在切会话
  /// 途中被点时两者不一致，会导致遮挡前缀没登记、`coverHeroTag` 也对不上，
  /// 封面飞行既没有遮挡裁剪也直接没有 Hero 动画。
  Future<void> _openNovelCard(NovelCardView c, String sessionId) async {
    // 反查登记表优先（能拿到更完整的正文元信息）；查不到就用卡片自带字段重建。
    // 以前查不到就直接弹「已过期」，重启 App / 换会话后卡片全成了死按钮。
    final hit = WebNovelService.instance.hitByKey(c.key);
    final sourceUrl = hit?.sourceUrl ?? c.sourceUrl;
    final bookUrl = hit?.bookUrl ?? c.bookUrl;
    if (sourceUrl.isEmpty || bookUrl.isEmpty) {
      _toast('这条搜索结果缺少书目信息，请重新搜一次。');
      return;
    }
    final src = sources.sourceByUrl(sourceUrl);
    if (src == null) {
      _toast('书源「${hit?.sourceName ?? c.sourceName}」已被删除，换一个来源。');
      return;
    }
    final heroPrefix = 'ai-novel-$sessionId';
    _ensureHeroOcclusion(heroPrefix);
    final coverUrl = hit?.coverUrl ?? c.coverUrl;
    unawaited(prefetchHeroCover(context, coverUrl, kBookDetailCoverWidth));
    final book = Book(
      name: hit?.title ?? c.title,
      author: hit?.author ?? c.author,
      coverUrl: coverUrl,
      intro: hit?.intro ?? c.intro,
      lastChapter: hit?.lastChapter ?? c.lastChapter,
      bookUrl: bookUrl,
      sourceUrl: sourceUrl,
      sourceName: hit?.sourceName ?? c.sourceName,
    );
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DetailPage(
          book: book,
          alternatives: [book],
          coverHeroTag: '$heroPrefix:cover:${c.key}',
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 点漫画卡：进漫画详情页（封面飞入与探索页一致）。
  /// `sessionId` 同 `_openNovelCard`，用于和卡片 Hero tag 保持同一会话前缀。
  Future<void> _openMangaCard(NovelCardView c, String sessionId) async {
    // key = `manga:<sourceId>:<id>`，其余字段从结果里凑一个 MangaBrief。
    final parts = c.key.split(':');
    if (parts.length < 3) return;
    final sourceId = parts[1];
    final id = parts.sublist(2).join(':');
    final brief = MangaBrief(
      id: id,
      title: c.title,
      cover: c.coverUrl,
      sourceId: sourceId,
      latest: '',
      // 【v1.26.31】带上详情页绝对地址，否则部分图源按 url 拉详情会失败
      url: c.bookUrl,
    );
    final heroPrefix = 'ai-manga-$sessionId';
    _ensureHeroOcclusion(heroPrefix);
    unawaited(prefetchHeroCover(context, c.coverUrl, kMangaDetailCoverWidth));
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MangaDetailPage(
          brief: brief,
          coverHeroTag: '$heroPrefix:cover:${c.key}',
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 卡片右下角「抓取」：优先按 key 反查，查不到就用卡片字段重建并登记。
  Future<void> _fetchNovelByKey(NovelCardView c) async {
    var hit = WebNovelService.instance.hitByKey(c.key);
    if (hit == null) {
      // 重启 / 换会话后登记表空了：用卡片自带字段重建一条（下载需要 bookUrl+sourceUrl）
      if (c.bookUrl.isEmpty || c.sourceUrl.isEmpty) {
        _toast('这条搜索结果缺少书目信息，请重新搜一次。');
        return;
      }
      hit = WebNovelHit(
        sourceName: c.sourceName,
        sourceUrl: c.sourceUrl,
        bookUrl: c.bookUrl,
        title: c.title,
        author: c.author,
        coverUrl: c.coverUrl,
        intro: c.intro,
        lastChapter: c.lastChapter,
      );
      WebNovelService.instance.register(hit);
    }
    await _fetchNovel(hit);
  }

  /// 从 `web_search` 工具结果的 data.items 还原来源列表。
  List<WebResult> _webItemsOf(Map<String, dynamic>? data) {
    final raw = data?['items'];
    if (raw is! List) return const [];
    final out = <WebResult>[];
    for (final e in raw) {
      if (e is Map) {
        final r = WebResult.fromJson(e.cast<String, dynamic>());
        if (r.title.isNotEmpty && r.url.isNotEmpty) out.add(r);
      }
    }
    return out;
  }

  Widget _emptyState() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Image.asset(
          'assets/icon/app_mark.webp',
          width: 64,
          height: 64,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
        ),
        const SizedBox(height: 19.26),
        Text(
          _greeting,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18.7,
            height: 26 / 18.7,
            fontWeight: FontWeight.w600,
            color: DsColors.labelPrimary,
          ),
        ),
      ],
    );
  }

  Widget _userBubble(String text, {int? atMs, required String msgId}) {
    final selecting = _selectingMsgId == msgId;
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: Alignment.centerRight,
        child: Transform.translate(
          offset: const Offset(7.07, 0),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth * 0.79),
            child: GestureDetector(
              onLongPressStart: selecting
                  ? null
                  : (d) => _userMenu(
                        text,
                        d.globalPosition,
                        atMs: atMs,
                        msgId: msgId,
                      ),
              child: Container(
                margin: const EdgeInsets.only(top: 14, bottom: 0),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14.46,
                  vertical: 9.23,
                ),
                decoration: BoxDecoration(
                  color: DsColors.bubble,
                  borderRadius: BorderRadius.circular(DsDims.bubbleRadius),
                ),
                child: _CollapsibleText(text: text, selectable: selecting),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 用户消息的悬浮菜单：顶部「复制 / 修改 / 追问」，下方只保留「选取文字」。
  ///
  /// 【批 81】样式改成与模型输出长按菜单同一套悬浮面板（圆角面板 + 顶部
  /// 三列图标按钮 + 分隔带 + 下方列表行）；分享 / 更多 等杂项一律不要。
  /// 【批 118】「选取文字」不再弹独立浮层：对应气泡原地进入可选字状态。
  Future<void> _userMenu(
    String text,
    Offset at, {
    int? atMs,
    required String msgId,
  }) async {
    final picked = await _showMsgMenu(
      at: at,
      atMs: atMs,
      actions: const [
        _MsgMenuAction('copy', IosIcons.copy_rounded, '复制'),
        _MsgMenuAction('edit', IosIcons.edit_note_rounded, '修改'),
        _MsgMenuAction('ask', IosIcons.add_comment_outlined, '追问'),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'copy':
        await copyAssistantText(text);
        if (mounted) _toast('已复制');
      case 'edit':
        // 「修改」= 原话放回输入框，改完自己发。不删历史：删了就没法对照
        // 原来问的是什么，而用户想改的往往只是几个字。
        _fillInput(text);
        _toast('已放回输入框，改完发送即可');
      case 'ask':
        _fillInput('关于「${_shorten(text)}」：');
        _toast('接着说你想追问什么');
      case 'select':
        _beginSelectText(msgId);
    }
  }

  /// 模型输出的悬浮菜单：顶部「复制 / 朗读 / 追问」，下方只保留「选取文字」。
  ///
  /// 和用户消息用同一套 [_MessageContextMenu]：喜欢 / 不喜欢、创建文档、
  /// 在新对话中继续、分享、收藏、更多 等杂项都不显示。
  /// 【批 118】「选取文字」直接在原回答气泡内选，不弹独立浮层。
  Future<void> _aiMenu(
    String text,
    Offset at, {
    int? atMs,
    required String msgId,
  }) async {
    final speaker = AssistantSpeaker.instance;
    final picked = await _showMsgMenu(
      at: at,
      atMs: atMs,
      actions: const [
        _MsgMenuAction('copy', IosIcons.copy_rounded, '复制'),
        _MsgMenuAction('speak', IosIcons.volume_up_outlined, '朗读'),
        _MsgMenuAction('ask', IosIcons.add_comment_outlined, '追问'),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'copy':
        await copyAssistantText(text);
        if (mounted) _toast('已复制');
      case 'speak':
        if (speaker.speaking.value) {
          await speaker.stop();
        } else {
          final ok = await speaker.speak(text);
          if (!ok && mounted) {
            _toast('这台设备没有可用的语音引擎，去设置里装一个。');
          }
        }
      case 'ask':
        _fillInput('关于「${_shorten(text)}」：');
        _toast('接着说你想追问什么');
      case 'select':
        _beginSelectText(msgId);
    }
  }

  /// 让指定消息气泡原地进入选字状态（不弹独立对话框）。
  void _beginSelectText(String msgId) {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _selectingMsgId = msgId);
  }

  /// 选字状态下悬浮在列表右上角的「完成」：退出原地选字，恢复普通长按菜单。
  Widget _selectDoneButton() {
    return Material(
      color: DsColors.menuBg,
      elevation: 2,
      shadowColor: Colors.black.withValues(alpha: 0.2),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: const ValueKey<String>('msg-select-done'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _selectingMsgId = null),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(IosIcons.check_rounded, size: 13, color: DsColors.brand),
              const SizedBox(width: 4),
              Text(
                '完成',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: DsColors.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 在长按位置附近弹悬浮菜单，返回被点中的动作 id（点空白关闭返回 null）。
  ///
  /// 自己画面板而不是用 showMenu：要的是「圆角面板 + 顶部三列图标按钮 +
  /// 分隔带 + 下方一行选取文字」这种布局，PopupMenuItem 拼不出来；
  /// 而且位置要夹在屏幕安全区内，靠近底部时自动翻到手指上方。
  Future<String?> _showMsgMenu({
    required Offset at,
    required int? atMs,
    required List<_MsgMenuAction> actions,
  }) async {
    final overlay = Overlay.of(context, rootOverlay: true);
    final box = overlay.context.findRenderObject();
    final screen = box is RenderBox ? box.size : MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    // 批 118：整块菜单按用户要求缩到原来的 2/3（宽度/圆角/图标/字号/行高
    // 同步缩放，保持原来的比例与点击手感）；批 119：整套尺寸再放大 1/4
    // （相对当前尺寸 ×1.25），比例不变。
    final width = math.min(304.0 * 2 / 3 * 5 / 4, screen.width - 32);
    final hasTime = atMs != null && atMs > 0;
    // 估算面板高度只用于「放上面还是放下面」的判定（真实高度由内容决定）。
    final estH = (hasTime ? 28.75 : 0.0) + 72.5 + 3.75 + 41.25 + 5;
    final left = (at.dx - width / 2).clamp(
      12.0,
      math.max(12.0, screen.width - width - 12),
    ).toDouble();
    var top = at.dy + 10;
    if (top + estH > screen.height - 16) top = at.dy - estH - 10;
    top = top.clamp(
      safeTop + 8,
      math.max(safeTop + 8, screen.height - estH - 16),
    ).toDouble();
    return showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: Colors.black.withValues(alpha: 0.06),
      transitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, _, _) => SizedBox.expand(
        child: Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: width,
              child: _MessageContextMenu(
                timeLabel: hasTime ? _menuTimeLabel(atMs) : null,
                actions: actions,
              ),
            ),
          ],
        ),
      ),
      transitionBuilder: (_, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1).animate(
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      ),
    );
  }

  /// 悬浮菜单顶部的时间小字：「今天 21:52 / 昨天 21:52 / 12月16日 21:52」。
  static String _menuTimeLabel(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(d.year, d.month, d.day);
    final diff = today.difference(that).inDays;
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    final day = diff == 0
        ? '今天'
        : (diff == 1 ? '昨天' : '${d.month}月${d.day}日');
    return '$day $hh:$mm';
  }

  /// 「选取文字」改为布局在消息气泡内，不再弹出独立浮层（见批 118）。
  /// 保留此注释锚点方便后续定位：真正的选区由 [_selectingMsgId] 驱动
  /// 对应气泡套 [SelectionArea]。
  void _fillInput(String text) {
    _input.text = text;
    _input.selection = TextSelection.fromPosition(
      TextPosition(offset: _input.text.length),
    );
    _focus.requestFocus();
  }

  /// 追问时引用原话：太长就截断，否则输入框一进去就是半屏。
  static final RegExp _kShortenWsRe = RegExp(r'\s+');
  static String _shorten(String s) {
    final t = s.replaceAll(_kShortenWsRe, ' ').trim();
    return t.length <= 24 ? t : '${t.substring(0, 24)}…';
  }

  Widget _aiBubble(
    String text, {
    bool streaming = false,
    int? turnIndex,
    VoidCallback? onRegenerate,
    int? elapsedMs,
    int? promptTokens,
    int? completionTokens,
    String reasoning = '',
    String? model,
    int? at,

    /// 思考块展开态的持久标识（见 `_ThinkingPanel.persistId`）。
    String? persistId,
  }) {
    // 【批 81】长按回答文字 → 弹与用户消息一致的悬浮菜单（复制 / 朗读 /
    // 追问 + 选取文字）。平时不包 SelectionArea：SelectableRegion 会抢走
    // 长按手势、弹系统的选择工具条，自定义悬浮菜单就出不来；点菜单里的
    // 「选取文字」后（批 118）再把当前回答原地包进 SelectionArea，用户直接
    // 在原来的回答内容上拖选，不再弹独立浮层。
    final selecting = persistId != null && _selectingMsgId == persistId;
    final body = _aiBubbleBody(
      text,
      streaming: streaming,
      turnIndex: turnIndex,
      onRegenerate: onRegenerate,
      elapsedMs: elapsedMs,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      reasoning: reasoning,
      model: model,
      at: at,
      persistId: persistId,
    );
    if (text.trim().isEmpty) return body;
    if (selecting) return SelectionArea(child: body);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPressStart: (d) => _aiMenu(
        text,
        d.globalPosition,
        atMs: at,
        msgId: persistId ?? 'live',
      ),
      child: body,
    );
  }

  Widget _aiBubbleBody(
    String text, {
    bool streaming = false,
    int? turnIndex,
    VoidCallback? onRegenerate,
    int? elapsedMs,
    int? promptTokens,
    int? completionTokens,
    String reasoning = '',
    String? model,
    int? at,
    String? persistId,
  }) {
    final hasText = text.trim().isNotEmpty;
    final hasReasoning = reasoning.trim().isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(top: 22, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasReasoning) ...[
            _ThinkingPanel(
              text: reasoning,
              thinking: streaming && !hasText,
              durationMs: streaming ? null : elapsedMs,
              persistId: persistId,
            ),
            if (hasText) const SizedBox(height: 12.5),
          ],
          if (hasText) AssistantMarkdown(text: text, streaming: streaming),
          if (streaming)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 1.3,
                  valueColor: AlwaysStoppedAnimation(DsColors.iconSecondary),
                ),
              ),
            ),
          if (!streaming && hasText)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: _answerActions(
                text,
                turnIndex,
                onRegenerate,
                elapsedMs: elapsedMs,
                promptTokens: promptTokens,
                completionTokens: completionTokens,
                model: model,
                at: at,
              ),
            ),
        ],
      ),
    );
  }

  /// 【v1.26.7】回答下方的操作条：朗读 / 复制 / 重新生成；
  /// 【v1.26.12】下面再加一行元信息：模型名 · 生成时间 · 耗时 · token。
  ///
  /// 元信息单独占一行而不是挤在按钮右边：模型名动辄十几个字符（`gpt-4o-mini`
  /// 那种），和三个按钮同一行时在小屏上必换行，反而更乱。
  Widget _answerActions(
    String text,
    int? turnIndex,
    VoidCallback? onRegenerate, {
    int? elapsedMs,
    int? promptTokens,
    int? completionTokens,
    String? model,
    int? at,
  }) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final speaker = AssistantSpeaker.instance;
    final meta = _metaOf(
      elapsedMs,
      promptTokens,
      completionTokens,
      model: model,
      at: at,
    );
    return ValueListenableBuilder<bool>(
      valueListenable: speaker.speaking,
      builder: (_, speakingNow, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _actBtn(
                  icon: IosIcons.copy_rounded,
                  tooltip: '复制',
                  onTap: () async {
                    await copyAssistantText(text);
                    if (mounted) _toast('已复制');
                  },
                ),
                const SizedBox(width: 4.92),
                _actBtn(
                  icon: speakingNow
                      ? IosIcons.stop_circle_outlined
                      : IosIcons.volume_up_outlined,
                  tooltip: speakingNow ? '停止朗读' : '朗读',
                  active: speakingNow,
                  onTap: () async {
                    if (speakingNow) {
                      await speaker.stop();
                    } else {
                      final ok = await speaker.speak(text);
                      if (!ok && mounted) {
                        _toast('这台设备没有可用的语音引擎，去设置里装一个。');
                      }
                    }
                  },
                ),
                if (onRegenerate != null) ...[
                  const Spacer(),
                  _actBtn(
                    icon: IosIcons.refresh_rounded,
                    tooltip: meta == null ? '重新生成' : '重新生成 · $meta',
                    onTap: onRegenerate,
                  ),
                ],
              ],
            ),
            if (meta != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  children: [
                    Icon(
                      IosIcons.cleaning_services_outlined,
                      size: 10,
                      color: DsColors.labelTertiary,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: DsColors.labelTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  /// 「Hy4 flash · 11月26日 22:35 · 12.4 秒 · 1.2k tokens」。
  ///
  /// 服务端不回报用量时**只跳过那一段**，不按字数估算：估出来的数字会被当成
  /// 真账单，比不显示更糟。模型名与时间来自这条消息自身（不是会话的
  /// updatedAt），所以换过模型之后回看历史也分得清哪句是谁答的。
  static String? _metaOf(
    int? elapsedMs,
    int? promptTokens,
    int? completionTokens, {
    String? model,
    int? at,
  }) {
    final parts = <String>[];
    final m = model?.trim() ?? '';
    if (m.isNotEmpty) parts.add(m);
    if (at != null && at > 0) {
      final d = DateTime.fromMillisecondsSinceEpoch(at);
      final hh = d.hour.toString().padLeft(2, '0');
      final mm = d.minute.toString().padLeft(2, '0');
      parts.add('${d.month}月${d.day}日 $hh:$mm');
    }
    if (elapsedMs != null && elapsedMs > 0) {
      final sec = elapsedMs / 1000;
      parts.add(
        sec < 10
            ? '${sec.toStringAsFixed(1)} 秒'
            : '${sec.toStringAsFixed(0)} 秒',
      );
    }
    final total = (promptTokens ?? 0) + (completionTokens ?? 0);
    if (total > 0) {
      parts.add(
        total >= 1000
            ? '${(total / 1000).toStringAsFixed(1)}k tokens'
            : '$total tokens',
      );
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _actBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final c = active ? DsColors.brand : DsColors.iconSecondary;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 32,
          child: IosIcon(icon, size: 18, color: c),
        ),
      ),
    );
  }

  /// 运行中的工具轨迹 + 书源开关的二次确认。
  ///
  /// `source_toggle` 标了 destructive，模型调用后 UI 先不提交，弹一句确认：
  /// 「取消」就把结果改成「已取消」喂回工具——避免模型自说自话真把源关了。
  Widget _liveToolTile(_LiveTool t) {
    final res = t.result;
    if (t.name == 'source_toggle') {
      final args = _parseArgs(t.callArguments);
      final src = args['source']?.toString() ?? '';
      final en = args['enabled'] == true;
      if (res?.ok == true) {
        return _sourceConfirmTile(src, en);
      }
    }
    return ToolTraceTile(
      name: t.name,
      result: res,
      progress: t.progress,
      // 流式阶段搜索完成时，结果同样进卡片展开层：用户可以在执行过程中
      // 就点开看搜到了什么，而不是等任务结束、卡片重建一次才出现。
      details: t.name == 'web_search' && res?.ok == true
          ? _webDetailsOf(res, t.callArguments)
          : null,
      // 【v1.26.83】实时卡也要持久：用户在流式过程中点开一张卡，等这一轮
      // 落盘、卡片被历史渲染接管时，他希望它还开着（位置都没变，突然收起
      // 会以为是操作失败）。
      // 【v1.26.85】键必须和历史卡用**同一个**（都按 callId），否则「接得上」
      // 只是注释里的一句话：两张卡各存各的展开态，交棒时就丢。
      persistId: 'call:${t.callId ?? t.name}',
    );
  }

  /// 网页搜索工具的展开层（历史与流式两处共用，保证观感一致）。
  Widget? _webDetailsOf(OpResult? res, String argsJson) {
    final items = _webItemsOf(res?.data);
    if (items.isEmpty) return null;
    // 关键词优先取结果自带的 `query`：历史会话从 JSON 还原时 tool_call 的
    // arguments 可能缺失（旧存档），而 data 一直随结果一起落盘。
    final fromData = res?.data?['query']?.toString() ?? '';
    final kw = fromData.isNotEmpty
        ? fromData
        : (_parseArgs(argsJson)['query']?.toString() ?? '');
    return WebSourceStrip(items: items, compact: true, query: kw);
  }

  Widget _sourceConfirmTile(String source, bool enabled) {
    final label = enabled ? '启用' : '关闭';
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
        border: Border.all(color: AppColors.line, width: 0.5),
      ),
      child: Row(
        children: [
          Icon(
            enabled
                ? IosIcons.check_circle_rounded
                : IosIcons.info_outline_rounded,
            size: 14,
            color: enabled ? AppColors.accent : AppColors.inkSoft,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '要$label书源「$source」吗？',
              style: TextStyle(fontSize: 12, color: AppColors.ink),
            ),
          ),
          TextButton(
            onPressed: () => _confirmSourceToggle(source, enabled),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: enabled ? AppColors.accent : AppColors.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Map<String, dynamic> _parseArgs(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is Map) return j.cast<String, dynamic>();
    } catch (_) {}
    return const {};
  }

  Widget _downloadTile(_ActiveDownload d) {
    final status = d.failed
        ? d.status
        : (d.done ? d.status : (d.status.isEmpty ? '下载中…' : d.status));
    return DownloadProgressTile(
      title: d.failed ? '下载失败：${d.title}' : d.title,
      progress: d.failed ? null : d.progress,
      status: status,
    );
  }

  /// 网文「全源扫描」的后台进度条。
  ///
  /// 为什么必须显示：2460 个源在后台要跑好几分钟，用户在界面上什么都看不到
  /// 的话，只会以为「又卡死了」。这个条证明它在动，并且给出「新增 N 条」。
  ///
  /// 【v1.26.27】按会话归属：只有发起这一轮扫描的那个对话才显示。
  /// 【v1.26.29】只显示**正在跑**的后台任务：扫完就收起，不再留一条
  /// 「全源扫描已结束」的残卡；并且带「停止」按钮（所有后台任务都能手动停）。
  Widget _novelScanTile() => _NovelScanTile(
    sessionId: _store.current?.id,
    onView: _openNovelScanSheet,
    onStop: () => WebNovelService.instance.stopScan(),
  );

  /// 后台扫出来的候选：列出来让用户挑一本抓整本。
  Future<void> _openNovelScanSheet() async {
    final s = WebNovelService.instance;
    final hits = s.scanHits;
    if (hits.isEmpty) {
      _toast('后台还没有搜到新的候选');
      return;
    }
    final picked = await showSheet<WebNovelHit>(
      context,
      Builder(
        builder: (ctx) {
        ThemeScope.watch(ctx);
        final maxH = MediaQuery.of(ctx).size.height * 0.72;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '《${s.scanKeyword}》的候选（${hits.length}）',
                        style: T.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '已扫 ${s.scanScanned}/${s.scanTotal}',
                      style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: hits.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, i) {
                    final h = hits[i];
                    return InkWell(
                      onTap: () => Navigator.of(ctx).pop(h),
                      borderRadius: BorderRadius.circular(Ios27Radii.sm),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceAlt,
                          borderRadius: BorderRadius.circular(Ios27Radii.sm),
                          border: Border.all(color: AppColors.line, width: 0.5),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              h.title,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: AppColors.ink,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${h.author.isEmpty ? '佚名' : h.author} · ${h.sourceName}',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.inkFaint,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
      ),
    );
    if (!mounted || picked == null) return;
    await _fetchNovel(picked);
  }

  /// 从后台候选里抓整本（不走模型，直接调服务）。
  ///
  /// 用模态进度框而不是后台静默跑：几百章要几分钟，没有进度用户不知道
  /// 该等还是该退，最后只会以为「点了没反应」。
  Future<void> _fetchNovel(WebNovelHit hit) async {
    final progress = ValueNotifier<String>('正在打开详情页…');
    final nav = Navigator.of(context, rootNavigator: true);
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      if (nav.canPop()) nav.pop();
    }

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          ThemeScope.watch(ctx);
          return GlassAlertDialog(
            backgroundColor: AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.lg),
            title: Text('抓取整本', style: T.title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hit.title,
                  style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder<String>(
                  valueListenable: progress,
                  builder: (_, v, __) => Text(
                    v,
                    style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                  ),
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  minHeight: 3,
                  backgroundColor: AppColors.line,
                  valueColor: AlwaysStoppedAnimation(AppColors.accent),
                ),
              ],
            ),
          );
        },
      ),
    );

    try {
      final r = await WebNovelService.instance.downloadBook(
        hit.key,
        onProgress:
            ({required int done, required int total, required String note}) {
              progress.value = note;
            },
      );
      close();
      if (mounted) {
        _toast(
          '《${r.title}》$r.chapters 章已加入书架'
          '${r.failed > 0 ? '（${r.failed} 章没取到）' : ''}',
        );
      }
    } catch (e) {
      close();
      if (mounted) {
        final msg = e.toString().replaceFirst('Bad state: ', '');
        // 「已停止」是用户主动停的，不是失败，别加「抓取失败」前缀
        _toast(msg.startsWith('已停止') ? msg : '抓取失败：$msg');
      }
    } finally {
      progress.dispose();
    }
  }

  /// 【v1.26.99】「这一轮先停一下，但能接着跑」的卡。
  ///
  /// 刻意做得跟错误卡长得不一样：错误卡是红的、按钮叫「重试」；这里用中性
  /// 的琥珀色、按钮叫「继续」。用户一眼就能分清「要不要重来」和「接着干」。
  Widget _pauseBox(String reason) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(IosIcons.pause_rounded, size: 14, color: AppColors.accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '$reason\n已经完成的部分都在上面，点「继续」就在后面接着做。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AppColors.inkSoft,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: _continueRun,
                icon: const IosIcon(IosIcons.play_arrow_rounded, size: 15),
                label: const Text('继续', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              TextButton(
                onPressed: _openSettings,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '检查接口设置',
                  style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _errorBox(String error) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                IosIcons.error_outline_rounded,
                size: 14,
                color: AppColors.danger,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  error,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AppColors.danger,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton(
                onPressed: _retry,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('重试', style: TextStyle(fontSize: 12)),
              ),
              TextButton(
                onPressed: _openSettings,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('检查接口设置', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 输入框正上方的小圆钮：显示「正在输出 / 回到底部」。
  ///
  /// 【v1.26.56】只在用户离开了底部时出现（`_stickBottom == false`）：
  ///  - 模型还在输出 → 中间三个闪动的点（说明内容还在长，只是不在视野里）
  ///  - 已停下     → ↓（点一下回到最新一条）
  /// 两种状态同一个热区，位置不动，用户不用去分辨「现在这个能不能点」。
  Widget _jumpToLatestButton() {
    final show = !_stickBottom;
    return IgnorePointer(
      ignoring: !show,
      child: AnimatedSlide(
        offset: show ? Offset.zero : const Offset(0, 0.3),
        duration: const Duration(milliseconds: 160),
        curve: Ios27Motion.easeOut,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          curve: Ios27Motion.easeOut,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _jumpToLatest,
            child: Container(
              width: 29.5,
              height: 29.5,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: DsColors.inputMajor,
                shape: BoxShape.circle,
                boxShadow: [DsColors.floatShadow],
              ),
              child: Icon(
                IosIcons.keyboard_arrow_down_rounded,
                size: 16,
                color: DsColors.labelSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _composer() {
    // 这页是 MaterialPageRoute 压上来的，外面没有 Scaffold，键盘不会自动
    // 把内容顶上去；有键盘就避让键盘高度，没有就按安全区。
    final kb = MediaQuery.viewInsetsOf(context).bottom;
    final bottom = kb > 0 ? kb + 9.85 : MediaQuery.paddingOf(context).bottom + 10;
    if (kb > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToEnd();
      });
    }
    final cur = _store.current;
    final hasMessages = cur != null && _hasMessages(cur);
    final showHint = hasMessages && kb == 0;
    return Padding(
      padding: EdgeInsets.fromLTRB(11.08, 4, 11.08, bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.only(bottom: 11.15),
            decoration: BoxDecoration(
              color: DsColors.inputMajor,
              borderRadius: BorderRadius.circular(DsDims.inputRadius),
              border: Border.all(color: DsColors.borderL1, width: 0.92),
              boxShadow: [DsColors.inputShadow],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_attachment != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(15.7, 14.7, 15.7, 0),
                    child: _attachmentChip(),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    15.7,
                    _attachment != null ? 8 : 14.7,
                    15.7,
                    0,
                  ),
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 168),
                    child: TextField(
                      controller: _input,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 6,
                      textInputAction: TextInputAction.newline,
                      cursorColor: DsColors.brand,
                      style: TextStyle(
                        fontSize: 16,
                        height: 24 / 16,
                        color: DsColors.labelPrimary,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        hintText: '发消息',
                        hintStyle: TextStyle(
                          fontSize: 16,
                          height: 24 / 16,
                          color: DsColors.labelPlaceholder,
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 17.7),
                Padding(
                  padding: const EdgeInsets.fromLTRB(11.78, 0, 15.7, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // 三个胶囊固定在输入框底部同一排：深度思考 / 智能搜索 / 换模型。
                      // 不放进横向滚动，宽度按文字自适应；极端窄屏由 FittedBox
                      // 等比缩小，仍保持三颗同高同圆角。
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _thinkChip(),
                              const SizedBox(width: 5),
                              _webChip(),
                              const SizedBox(width: 5),
                              _modelDropdown(),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _attachButton(),
                      const SizedBox(width: 12),
                      _composerAction(),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (showHint)
            Padding(
              padding: const EdgeInsets.only(top: 4.6),
              child: Text(
                '回答由 AI 生成，仅供参考',
                style: TextStyle(
                  fontSize: 11,
                  height: 12.8 / 11,
                  color: DsColors.caveat,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 输入栏最右侧按钮：流式停止 / 有字发送 / 空闲时禁用态。
  ///
  /// 【批 81】按 DeepSeek-App-Demo v0.0.4 的样式：27.7 圆底 + 白色实心箭头
  /// （Demo 的 `ic_send_fill_20` / `ic_stop_fill_20`，16 viewBox 的矢量），
  /// 不再是通用的 arrow_upward 线条图标。
  Widget _composerAction() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (_, value, _) {
        final empty = value.text.trim().isEmpty;
        if (_running && empty) {
          return _roundAction(
            icon: _DemoRoundIcon(stop: true, size: 15, color: Colors.white),
            tooltip: '停止生成',
            onTap: _stopRun,
          );
        }
        if (!empty) {
          return _roundAction(
            icon: _DemoRoundIcon(size: 15, color: Colors.white),
            tooltip: '发送',
            onTap: _send,
          );
        }
        return Tooltip(
          message: '发送',
          child: Container(
            width: 27.7,
            height: 27.7,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: DsColors.brandContainer,
              shape: BoxShape.circle,
            ),
            child: _DemoRoundIcon(
              size: 15,
              color: DsColors.labelPlaceholder,
            ),
          ),
        );
      },
    );
  }

  Widget _roundAction({
    required Widget icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 27.7,
          height: 27.7,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: DsColors.brand, shape: BoxShape.circle),
          child: icon,
        ),
      ),
    );
  }

  /// 动作条上的开关胶囊（思考 / 联网共用）。
  ///
  /// 【为什么做成动作条上的一颗胶囊，不是上拉框里的一行 Switch】
  /// 这是「这一问要不要等 / 要不要连网」的即时选择，同一次会话里会来回切。
  /// 塞进上拉框就得每次点开、再找到、再拨，太远。挂在动作条上一步可达。
  ///
  /// 【开=蓝、关=灰】底色与文字同步换档，再补一条斜杠：只靠浅色深浅区分，
  /// 在 30px 高的胶囊上几乎看不出来，形状差异才一眼可辨。
  ///
  /// 【运行中也允许点】它只影响**下一次发送**，不影响已经发出的那一轮。
  /// 以前运行中禁用，用户会以为「按钮坏了」，其实只是点不动。
  Widget _toggleChip({
    required bool on,
    required String label,
    required Future<void> Function() onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () async {
        await onTap();
        if (!mounted) return;
        setState(() {});
      },
      child: Container(
        height: 29.5,
        padding: const EdgeInsets.symmetric(horizontal: 9.5),
        decoration: BoxDecoration(
          color: on ? DsColors.brandContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: on ? DsColors.brandContainerBorder : DsColors.borderL1,
            width: 0.92,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              height: 1.15,
              fontWeight: FontWeight.w500,
              color: on ? DsColors.brand : DsColors.labelSecondary,
            ),
          ),
        ),
      ),
    );
  }

  /// 输入栏右侧「换模型」下拉（Flutter `DropdownMenu`）。
  ///
  /// 【批 81】需求：深度思考 / 智能搜索 两个胶囊排左边；「换模型」排右边
  /// 并改成 DropdownMenu；下拉项大字是模型型号、小字是供应商（档案名）。
  /// 选中即切换当前档案（与原来上拉框里点一行等价）。
  ///
  /// 用 `expandedInsets` + 外层 `SizedBox` 控制触发器为 86×29.5 的胶囊：
  /// 若直接给 `width:` 参数，DropdownMenu 会把菜单项的 label 也按这个宽度
  /// 截断（源码里的 `if (widget.width != null)` 分支），两行下拉项就废了。
  Widget _modelDropdown() {
    final profiles = _profiles.profiles;
    final activeId = _profiles.active?.id;
    final pillBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: BorderSide(color: DsColors.borderL1, width: 0.92),
    );
    return SizedBox(
      width: 80,
      height: 29.5,
      child: DropdownMenu<String>(
        key: ValueKey('chat-model-dropdown-${profiles.length}-$activeId'),
        initialSelection: activeId,
        requestFocusOnTap: false,
        enabled: profiles.isNotEmpty,
        expandedInsets: EdgeInsets.zero,
        enableFilter: false,
        enableSearch: false,
        textStyle: TextStyle(
          fontSize: 13,
          height: 1.15,
          fontWeight: FontWeight.w500,
          color: DsColors.labelPrimary,
        ),
        // 注意：DropdownMenu 构造器断言「传了 decorationBuilder 就不能再传
        // hintText/label 等」，提示文案统一写在 decorationBuilder 的
        // InputDecoration 里。
        decorationBuilder: (context, controller) => InputDecoration(
          hintText: '换模型',
          hintStyle: TextStyle(
            fontSize: 13,
            height: 1.15,
            fontWeight: FontWeight.w500,
            color: DsColors.labelSecondary,
          ),
          isDense: true,
          filled: true,
          fillColor: Colors.transparent,
          contentPadding: const EdgeInsets.only(left: 9.5, top: 7, bottom: 7),
          constraints: const BoxConstraints.tightFor(height: 29.5),
          border: pillBorder,
          enabledBorder: pillBorder,
          disabledBorder: pillBorder,
          focusedBorder: pillBorder,
          suffixIcon: SizedBox(
            width: 22,
            height: 29.5,
            child: Center(
              child: Icon(
                IosIcons.expand_more_rounded,
                size: 15,
                color: DsColors.labelSecondary,
              ),
            ),
          ),
          suffixIconConstraints: const BoxConstraints.tightFor(
            width: 22,
            height: 29.5,
          ),
        ),
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(DsColors.menuBg),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(6),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(vertical: 5),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: DsColors.borderL1, width: 0.6),
            ),
          ),
          maximumSize: const WidgetStatePropertyAll(Size(258, 320)),
        ),
        dropdownMenuEntries: [
          for (final p in profiles) _modelEntry(p, on: p.id == activeId),
        ],
        onSelected: (id) async {
          if (id == null || id == _profiles.active?.id) return;
          await _profiles.setActive(id);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// 模型下拉项：大字模型型号，小字供应商（档案名）。
  DropdownMenuEntry<String> _modelEntry(AiProfile p, {required bool on}) {
    final model = p.model.trim().isEmpty ? '（未选模型）' : p.model.trim();
    final provider = p.name.trim().isEmpty ? '未命名供应商' : p.name.trim();
    return DropdownMenuEntry<String>(
      value: p.id,
      label: '换模型',
      style: on
          ? MenuItemButton.styleFrom(backgroundColor: DsColors.brandContainer)
          : null,
      labelWidget: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            model,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              height: 1.2,
              fontWeight: on ? FontWeight.w700 : FontWeight.w600,
              color: on ? DsColors.brand : DsColors.labelPrimary,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            provider,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 1.2,
              color: DsColors.labelSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// 「深度思考」开关胶囊：开 = 模型先想再答，关 = 直接出结果。
  Widget _thinkChip() {
    final on = _prefs.modelThinking;
    return _toggleChip(
      on: on,
      label: '深度思考',
      onTap: () => _prefs.setModelThinking(!on),
    );
  }

  /// 「智能搜索」开关胶囊：开 = 每轮都能上网搜；关 = 只靠本地知识与书源。
  Widget _webChip() {
    final on = _prefs.webSearchEnabled;
    return _toggleChip(
      on: on,
      label: '智能搜索',
      onTap: () => _prefs.setWebSearch(!on),
    );
  }
}

/// DeepSeek-App-Demo v0.0.4 的发送 / 停止实心图标（16×16 viewBox 矢量）。
///
/// 【批 81】按需求把发送按钮换成 Demo 里的样式：`ic_send_fill_20` 是
/// 一根竖杠 + 下开口的粗箭头；`ic_stop_fill_20` 是圆角方块。Demo 里这两个
/// 图标都按 16 viewBox 绘制、实际显示 15dp，颜色纯白叠在 brandPrimary 圆底上。
class _DemoRoundIcon extends StatelessWidget {
  const _DemoRoundIcon({
    this.size = 15,
    required this.color,
    this.stop = false,
  });

  final double size;
  final Color color;
  final bool stop;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _DemoRoundIconPainter(color: color, stop: stop)),
    );
  }
}

class _DemoRoundIconPainter extends CustomPainter {
  const _DemoRoundIconPainter({required this.color, required this.stop});

  final Color color;
  final bool stop;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 16.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    if (stop) {
      // M4.889,2.223 H11.112 A2.667,2.667 0 0 1 13.778 4.889 V11.112
      // A2.667,2.667 0 0 1 11.112 13.778 H4.889 A2.667,2.667 0 0 1 2.223 11.112
      // V4.889 A2.667,2.667 0 0 1 4.889 2.223 Z
      final r = RRect.fromRectAndRadius(
        Rect.fromLTRB(2.223 * k, 2.223 * k, 13.778 * k, 13.778 * k),
        Radius.circular(2.667 * k),
      );
      canvas.drawRRect(r, paint);
      return;
    }
    // 竖杠：M9.065,2.32 V14.628 H6.932 V2.32 Z
    canvas.drawRect(
      Rect.fromLTRB(6.932 * k, 2.32 * k, 9.065 * k, 14.628 * k),
      paint,
    );
    // 箭头头部（照 Demo 矢量路径逐段还原，缩放 k）。
    final p = Path()
      ..moveTo(8.153 * k, 1.381 * k)
      ..lineTo(8.306 * k, 1.399 * k)
      ..lineTo(8.451 * k, 1.429 * k)
      ..cubicTo(8.781 * k, 1.511 * k, 9.037 * k, 1.68 * k, 9.234 * k, 1.838 * k)
      ..cubicTo(9.442 * k, 2.007 * k, 9.667 * k, 2.232 * k, 9.885 * k, 2.45 * k)
      ..lineTo(14.655 * k, 7.22 * k)
      ..lineTo(13.147 * k, 8.729 * k)
      ..lineTo(8.377 * k, 3.959 * k)
      ..cubicTo(
        8.257 * k,
        3.839 * k,
        8.161 * k,
        3.745 * k,
        8.078 * k,
        3.665 * k,
      )
      ..cubicTo(8.049 * k, 3.637 * k, 8.022 * k, 3.614 * k, 7.999 * k, 3.593 * k)
      ..cubicTo(7.976 * k, 3.614 * k, 7.949 * k, 3.637 * k, 7.92 * k, 3.665 * k)
      ..cubicTo(7.837 * k, 3.745 * k, 7.742 * k, 3.839 * k, 7.622 * k, 3.959 * k)
      ..lineTo(2.852 * k, 8.729 * k)
      ..lineTo(1.344 * k, 7.22 * k)
      ..lineTo(6.114 * k, 2.45 * k)
      ..cubicTo(6.333 * k, 2.232 * k, 6.557 * k, 2.007 * k, 6.766 * k, 1.838 * k)
      ..cubicTo(6.99 * k, 1.658 * k, 7.292 * k, 1.463 * k, 7.694 * k, 1.399 * k)
      ..lineTo(7.846 * k, 1.381 * k)
      ..cubicTo(7.948 * k, 1.373 * k, 8.051 * k, 1.373 * k, 8.153 * k, 1.381 * k)
      ..close();
    canvas.drawPath(p, paint);
  }

  @override
  bool shouldRepaint(covariant _DemoRoundIconPainter old) =>
      old.color != color || old.stop != stop;
}

/// 运行中的工具（还没结果时 result == null）
class _LiveTool {
  final String name;
  final OpResult? result;
  final String? callId;

  /// 工具入参 JSON（`source_toggle` 二次确认要用到 source / enabled）。
  final String callArguments;

  /// 【v1.26.44】长任务进度（「正在扒取第 12/809 章 · https://…」）。
  final String? progress;

  _LiveTool({
    required this.name,
    this.result,
    this.callId,
    this.callArguments = '{}',
    this.progress,
  });
}

class _ActiveDownload {
  final String key;
  final String title;

  /// 归属会话 id：下载条只在发起它的那个会话里显示。
  final String? sessionId;
  double? progress;
  String status = '';
  bool done = false;
  bool failed = false;
  _ActiveDownload({required this.key, required this.title, this.sessionId});
}

/// 写作专家选择面板（原 AI 写作工作台的提示词）
class _PresetSheet extends StatelessWidget {
  final String? current;
  const _PresetSheet({this.current});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        MediaQuery.paddingOf(context).bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('写作专家', style: T.section),
          const SizedBox(height: 4),
          Text(
            '选中后按该角色的格式回答，找书 / 控制阅读器照常可用',
            style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.55,
            ),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: kWritingPresets.length,
              itemBuilder: (_, i) {
                final p = kWritingPresets[i];
                final on = current == p.id;
                return ListTile(
                  dense: true,
                  leading: Icon(
                    on
                        ? IosIcons.check_circle_rounded
                        : IosIcons.circle_outlined,
                    size: 17,
                    color: on ? AppColors.accent : AppColors.inkFaint,
                  ),
                  title: Text(p.name, style: const TextStyle(fontSize: 13.5)),
                  subtitle: Text(
                    p.desc,
                    style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                  ),
                  onTap: () => Navigator.of(context).pop(p.id),
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop('__none__'),
              child: Text(
                current == null ? '取消' : '恢复普通助手',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 历史会话面板
///
/// 会话列表：手机抽屉与平板左侧栏共用同一根 `_SideRail`（v1.26.40）。
/// 两处只差「选中一条之后要不要收起」——「选中后做什么」交给宿主，
/// 删除后的补会话由宿主的 [onDeleted] 决定。
///
/// 【v1.26.81】删掉了废弃的 `shrinkWrap`：v1.26.59 把手机端的底部弹层换成
/// 抽屉之后，就没有调用方再传它了，留着只是一条 analyze warning。现在列表
/// 恒占满剩余高度并自行滚动。
class _SessionList extends StatefulWidget {
  const _SessionList({
    required this.currentId,
    required this.onSelect,
    this.onDeleted,
    this.draftIds = const {},
    this.runningIds = const {},
  });

  final String? currentId;
  final ValueChanged<String> onSelect;

  /// 【v1.26.89】正在执行的会话（多对话并行时，侧栏要能看出「哪几条在跑」）。
  final Set<String> runningIds;

  /// 【v1.26.84】还留着未发送草稿的会话 id：行尾挂一个「草稿」角标。
  /// 用户切走时看见它，才知道「我那半句话没丢，在那条会话里等着」。
  final Set<String> draftIds;

  /// 删掉一条之后（且已经删成功）的通知。宿主用它处理「删空了要补会话」。
  final VoidCallback? onDeleted;

  @override
  State<_SessionList> createState() => _SessionListState();
}

class _SessionListState extends State<_SessionList> {
  final _store = SessionStore.instance;

  /// 【v1.26.81】会话搜索：历史多了以后，平铺列表按日期分组也只能一段一段翻。
  /// 按标题片段过滤，命中就直接跳。
  final _searchCtl = TextEditingController();
  String _query = '';

  /// 正文命中时的片段提示（key = 会话 id）。不命中正文的会话不放进来。
  final Map<String, String> _snippets = {};

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStoreChanged);
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _searchCtl.dispose();
    super.dispose();
  }

  /// 把一条会话最近的消息压成一行语料，供正文搜索用。
  String _corpusOf(AssistantSession s) {
    final msgs = s.messages;
    final start = msgs.length > 40 ? msgs.length - 40 : 0;
    final buf = StringBuffer();
    for (var i = start; i < msgs.length; i++) {
      final t = msgs[i].content.trim();
      if (t.isEmpty) continue;
      buf.write(t.length > 200 ? '${t.substring(0, 200)} ' : '$t ');
    }
    return buf.toString();
  }

  Future<bool> _askDelete(AssistantSession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        ThemeScope.watch(ctx);
        return GlassAlertDialog(
          backgroundColor: AppColors.surface,
          title: Text('删除这个对话', style: T.section),
          content: Text(
            '「${s.title}」及其中的全部消息会一起删掉，删了恢复不了。',
            style: const TextStyle(fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('删除', style: TextStyle(color: AppColors.danger)),
            ),
          ],
        );
      },
    );
    return ok == true;
  }

  Future<void> _delete(AssistantSession s) async {
    if (!await _askDelete(s)) return;
    await _store.deleteSession(s.id);
    if (!mounted) return;
    setState(() {});
    widget.onDeleted?.call();
  }

  /// 左滑删除：先确认再真正删。返回 false 让 Dismissible 把行弹回去。
  Future<bool> _confirmSwipe(AssistantSession s) async {
    if (!await _askDelete(s)) return false;
    await _store.deleteSession(s.id);
    if (mounted) setState(() {});
    widget.onDeleted?.call();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 用 store 的实时列表：删完一条后宿主传进来的还是打开时的旧快照，
    // 拿它渲染会留下一行「删不掉的幽灵」。监听由 _store 自己 notify，
    // 这里在每次操作后 setState 重取。
    final sessions = _store.sessions;
    if (sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            '还没有历史会话',
            style: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
          ),
        ),
      );
    }
    // 【v1.26.81】搜索同时扫标题与正文。正文只取最近 40 条消息、每条截 200 字
    // 拼成语料：输入框每敲一个字都会重算，扫全量几万字会卡。片段缓存按
    // 会话 id 存，避免同一轮里对同一条会话反复 indexOf。
    final q = _query.trim();
    List<AssistantSession> visible;
    if (q.isEmpty) {
      visible = sessions;
      _snippets.clear();
    } else {
      visible = <AssistantSession>[];
      _snippets.clear();
      for (final s in sessions) {
        final titleHit = sessionTitleHit(title: s.title, query: q);
        if (titleHit) {
          visible.add(s);
          continue;
        }
        final corpus = _corpusOf(s);
        if (sessionHit(title: s.title, corpus: corpus, query: q)) {
          visible.add(s);
          _snippets[s.id] = sessionSnippet(corpus, q);
        }
      }
    }
    // 【v1.26.40】按日期分组（对齐 DeepSeek：昨天 / 2026年10月 / 2026年9月）。
    // 会话一多，平铺列表里找「上周那个」只能靠翻；分组标题给了一个
    // 粗粒度的落点，扫一眼就能定位到时间段。分组本身不占会话索引，
    // 所以行 widget 先展平成一个列表再交给 ListView。
    final rows = <Widget>[];
    if (visible.isEmpty) {
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Center(
            child: Text(
              '没有匹配「$_query」的会话',
              style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
            ),
          ),
        ),
      );
    } else {
      String? lastLabel;
      for (final s in visible) {
        final label = _sessionGroupLabel(s.updatedAt);
        if (label != lastLabel) {
          rows.add(_groupHeader(label));
          lastLabel = label;
        }
        rows.add(_sessionRow(s, active: s.id == widget.currentId));
      }
    }
    // 搜索框固定在顶部（不随列表滚走）：会话再多也能随时改关键词。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 【v1.35.23】上次没跑完的对话：恢复横幅放在列表最上面。
        TaskResumeBanner(onOpen: widget.onSelect),
        _searchBox(),
        Expanded(
          child: ListView.builder(
            shrinkWrap: false,
            padding: const EdgeInsets.fromLTRB(14.77, 0, 14.77, 8),
            itemCount: rows.length,
            itemBuilder: (context, i) => rows[i],
          ),
        ),
      ],
    );
  }

  Widget _searchBox() {
    final hasText = _query.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14.77, 6, 14.77, 8),
      child: Container(
        height: DsDims.drawerSearchHeight,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        decoration: BoxDecoration(
          color: DsColors.bgLayer3,
          borderRadius: BorderRadius.circular(DsDims.drawerSearchHeight / 2),
        ),
        child: Row(
          children: [
            Icon(
              IosIcons.search_rounded,
              size: 20,
              color: DsColors.labelSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchCtl,
                style: TextStyle(
                  fontSize: 15,
                  height: 22 / 15,
                  color: DsColors.labelPrimary,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  hintText: '搜索对话内容...',
                  hintStyle: TextStyle(
                    fontSize: 15,
                    height: 22 / 15,
                    color: DsColors.labelPlaceholder,
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            if (hasText)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  _searchCtl.clear();
                  setState(() => _query = '');
                },
                child: Icon(
                  IosIcons.cancel_rounded,
                  size: 17,
                  color: DsColors.labelPlaceholder,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 分组标题：今天 / 昨天 / 2026年10月（同年同月合并）。
  ///
  /// 不写「3 天内 / 一周内」这种相对区间——用户找历史时记住的是
  /// 「十月份那次」而不是「四十天前」，年月更接近人的记忆方式。
  static String _sessionGroupLabel(int ms) {
    // `AssistantSession.updatedAt` 存的是毫秒时间戳（不是 DateTime）。
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(t.year, t.month, t.day);
    final diff = today.difference(d).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    return '${t.year}年${t.month}月';
  }

  Widget _groupHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 15, 6, 5),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          height: 18.5 / 13,
          fontWeight: FontWeight.w500,
          color: DsColors.labelTertiary,
        ),
      ),
    );
  }

  Widget _sessionRow(AssistantSession s, {required bool active}) {
    final snip = _snippets[s.id];
    return Dismissible(
      key: ValueKey(s.id),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmSwipe(s),
      onDismissed: (_) => setState(() {}),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 16),
        decoration: BoxDecoration(
          color: DsColors.error,
          borderRadius: BorderRadius.circular(DsDims.drawerRadius),
        ),
        child: const Icon(
          IosIcons.delete_outline_rounded,
          color: Colors.white,
          size: 20,
        ),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onSelect(s.id),
        child: Container(
          height: 44.3,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: active ? DsColors.brandContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(DsDims.drawerRadius),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              height: 22 / 15,
                              fontWeight:
                                  active ? FontWeight.w500 : FontWeight.w400,
                              color: active
                                  ? DsColors.brand
                                  : DsColors.labelPrimary,
                            ),
                          ),
                        ),
                        if (widget.runningIds.contains(s.id)) ...[
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 9,
                            height: 9,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.4,
                              valueColor: AlwaysStoppedAnimation(DsColors.brand),
                            ),
                          ),
                        ],
                        if (widget.draftIds.contains(s.id)) ...[
                          const SizedBox(width: 5),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: DsColors.brand,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (snip != null && snip.isNotEmpty)
                      Text(
                        '…$snip…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          height: 13 / 10.5,
                          color: DsColors.labelSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => _delete(s),
                icon: Icon(
                  IosIcons.delete_outline_rounded,
                  size: 17,
                  color: active
                      ? DsColors.brand
                      : DsColors.labelSecondary,
                ),
                tooltip: '删除对话',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 34,
                  height: 34,
                ),
                splashRadius: 17,
              ),
              Icon(
                IosIcons.chevron_right_rounded,
                size: 15,
                color: DsColors.labelTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 对话侧栏：宽抽屉 + 搜索 + 分组列表 + 底部更多菜单。
///
/// 平板常驻左栏与手机抽屉共用同一根，只差「选中后是否收起」。
class _SideRail extends StatelessWidget {
  static const double width = 288;

  const _SideRail({
    required this.currentId,
    required this.onSelect,
    required this.onNew,
    required this.onImport,
    required this.onExport,
    required this.onDeleted,
    required this.onOpenModel,
    required this.onOpenPresets,
    required this.onOpenArtifacts,
    required this.onOpenSettings,
    required this.onClose,
    this.draftIds = const {},
    this.runningIds = const {},
  });

  final String? currentId;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final Future<void> Function() onImport;
  final Future<void> Function() onExport;
  final VoidCallback onDeleted;
  final VoidCallback onOpenModel;
  final VoidCallback onOpenPresets;
  final VoidCallback onOpenArtifacts;
  final VoidCallback onOpenSettings;
  final VoidCallback onClose;

  /// 【v1.26.84】有未发送草稿的会话（行上挂角标）。
  final Set<String> draftIds;

  /// 【v1.26.89】正在执行的会话（行上转圈）。
  final Set<String> runningIds;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Material(
      color: AppColors.bg,
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: AppColors.bg,
          border: Border(
            right: BorderSide(
              color: AppColors.inkFaint.withValues(alpha: 0.40),
              width: 1,
            ),
          ),
        ),
        child: SafeArea(
          right: false,
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 6, 6),
                child: Row(
                  children: [
                    Text('历史会话', style: T.section),
                    const Spacer(),
                    IconButton(
                      onPressed: onClose,
                      icon: Icon(
                        IosIcons.sidebar_left_rounded,
                        size: 18,
                        color: AppColors.inkSoft,
                      ),
                      tooltip: '收起会话栏',
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 34,
                      ),
                      padding: EdgeInsets.zero,
                      splashRadius: 17,
                    ),
                    IconButton(
                      onPressed: onNew,
                      icon: Icon(
                        IosIcons.add_rounded,
                        size: 20,
                        color: AppColors.inkSoft,
                      ),
                      tooltip: '新对话',
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 34,
                      ),
                      padding: EdgeInsets.zero,
                      splashRadius: 17,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: _SessionList(
                    currentId: currentId,
                    onSelect: onSelect,
                    onDeleted: onDeleted,
                    draftIds: draftIds,
                    runningIds: runningIds,
                  ),
                ),
              ),
              const Divider(height: 0.5, thickness: 0.5),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: Row(
                  children: [
                    PopupMenuButton<String>(
                      tooltip: '更多',
                      padding: EdgeInsets.zero,
                      splashRadius: 18,
                      color: DsColors.menuBg,
                      icon: Icon(
                        IosIcons.more_horiz_rounded,
                        size: 22,
                        color: DsColors.labelSecondary,
                      ),
                      onSelected: (v) {
                        switch (v) {
                          case 'new':
                            onNew();
                          case 'model':
                            onOpenModel();
                          case 'presets':
                            onOpenPresets();
                          case 'artifacts':
                            onOpenArtifacts();
                          case 'settings':
                            onOpenSettings();
                          case 'import':
                            unawaited(onImport());
                          case 'export':
                            unawaited(onExport());
                        }
                      },
                      itemBuilder: (_) => [
                        _dsMenuItem('new', '新对话'),
                        _dsMenuItem('model', '模型与接口'),
                        _dsMenuItem('presets', '写作专家'),
                        _dsMenuItem('artifacts', 'AI 产物'),
                        _dsMenuItem('settings', '设置'),
                        const PopupMenuDivider(height: 8),
                        _dsMenuItem('import', '导入对话'),
                        _dsMenuItem('export', '导出全部对话'),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _dsMenuItem(String value, String label) {
    return PopupMenuItem<String>(
      value: value,
      height: 40,
      child: Text(
        label,
        style: TextStyle(fontSize: 14, color: DsColors.labelPrimary),
      ),
    );
  }
}

/// 【v1.26.6】模型切换上拉框的结果：选了哪个档案。
///
/// 【批 81】原来还带 webSearch / think 两个开关的草稿值，已随
/// 「联网搜索」「模型思考」两行开关一起删除（动作条上的胶囊独占这两个开关）。
class _ModelSheetResult {
  final String? profileId;
  const _ModelSheetResult({this.profileId});
}

/// 【v1.26.6】模型切换上拉框（侧栏「模型与接口」/ 顶栏入口共用）。
///
/// 【批 81】删掉了原来的「联网搜索」「模型思考」两个开关行：动作条上
/// 已经有「深度思考」「智能搜索」胶囊，同一件事不该有两处入口。
/// 现在只剩可纵向滚动的档案列表（当前档案打勾高亮），点某项即选中，
/// 点「完成」统一回传。
class _ModelSheet extends StatefulWidget {
  final List<AiProfile> profiles;
  final String? activeId;
  const _ModelSheet({required this.profiles, required this.activeId});

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  late String? _activeId = widget.activeId;

  AiProfile? get _activeProfile {
    final id = _activeId;
    if (id != null) {
      for (final p in widget.profiles) {
        if (p.id == id) return p;
      }
    }
    return widget.profiles.isEmpty ? null : widget.profiles.first;
  }

  /// 把这个**渠道**的模型换掉（不是换档案）。
  ///
  /// 模型是档案的属性：内置四个渠道各自挂着几十上百个模型，逐个建档案既慢
  /// 也没法找全。这里拉一次该渠道的列表，选一个直接写回当前档案，然后关掉
  /// 面板 —— 聊天页会跟着 Store 的通知重建顶部的模型胶囊。
  Future<void> _switchChannelModel() async {
    final p = _activeProfile;
    if (p == null) return;
    if (p.baseUrl.trim().isEmpty) {
      toast('这份配置还没填接口地址，先去设置里补上。');
      return;
    }
    final picked = await showModelPicker(
      context,
      baseUrl: p.baseUrl,
      apiKey: p.apiKey,
      current: p.model,
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    if (picked.first == p.model) return;
    await ProfileStore.instance.upsert(
      p.copyWith(model: picked.first, contextWindow: 0, modelMaxOutput: 0),
    );
    if (!mounted) return;
    _close();
  }

  void _close() =>
      Navigator.of(context).pop(_ModelSheetResult(profileId: _activeId));

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final maxListH = MediaQuery.sizeOf(context).height * 0.5;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        MediaQuery.paddingOf(context).bottom + 14,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('模型', style: T.section),
              const Spacer(),
              TextButton(
                onPressed: _close,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('完成', style: TextStyle(fontSize: 13.5)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                '切换模型',
                style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
              ),
              const Spacer(),
              // 当前配置这一行右边给一个「换模型」入口：不用先跑去设置页建
              // 一份新档案，就在这里把这个渠道的模型换掉（llm7 87 个、
              // Kilo 461 个，列表里翻一份一份的档案是找不全的）。
              if (_activeProfile != null)
                TextButton(
                  onPressed: _switchChannelModel,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    '换「${_activeProfile!.name}」的模型',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          // ---- 可滑动切换的档案列表 ----
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxListH),
            child: widget.profiles.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        '还没有接口配置，去设置里加一个',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: widget.profiles.length,
                    itemBuilder: (_, i) {
                      final p = widget.profiles[i];
                      final on = p.id == _activeId;
                      // 【v1.30.4】ListTile 外面套一层 Material，否则水波纹
                      // 被 DecoratedBox 的底色盖住 —— 点一下毫无反馈。
                      return Material(
                        color: Colors.transparent,
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 0,
                          ),
                          leading: Icon(
                            on
                                ? IosIcons.check_circle_rounded
                                : IosIcons.circle_outlined,
                            size: 17,
                            color: on ? AppColors.accent : AppColors.inkFaint,
                          ),
                          title: Text(
                            p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: on
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: AppColors.ink,
                            ),
                          ),
                          subtitle: Text(
                            '${p.model.isEmpty ? '（无模型）' : p.model}'
                            '${p.usable ? '' : ' · 未配置'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AppColors.inkFaint,
                            ),
                          ),
                          onTap: () => setState(() => _activeId = p.id),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// 联网搜索结果来源卡（对话里 `web_search` 工具结果下方内联展示）。
///
/// 【v1.26.44】默认只露前 3 条。以前一次搜索 15 条全铺开，把回答挤到下面
/// 半屏之外 —— 用户问「今天天气」要先划过 15 行链接才看到答案。现在超出
/// 3 条时收成一条「还有 12 个来源」，要看再点开。
class WebSourceStrip extends StatefulWidget {
  final List<WebResult> items;

  /// 【v1.26.81】嵌进工具卡展开层时用紧凑样式：去掉外层下边距、
  /// 缩短「还有 N 个」文案，避免和卡片自己的内边距叠成两层留白。
  final bool compact;

  /// 本次搜索用的关键词（展开层顶部显示，让用户知道「搜的是什么」）。
  final String query;

  const WebSourceStrip({
    super.key,
    required this.items,
    this.compact = false,
    this.query = '',
  });

  @override
  State<WebSourceStrip> createState() => _WebSourceStripState();
}

class _WebSourceStripState extends State<WebSourceStrip> {
  bool _all = false;

  void _open(WebResult r) {
    if (!r.url.startsWith('http')) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InAppWebPage(url: r.url, title: r.title),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final shown = _all ? items : items.take(3).toList();
    final rest = items.length - shown.length;

    return Padding(
      padding: widget.compact
          ? EdgeInsets.zero
          : const EdgeInsets.only(left: 2, top: 2, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.query.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '关键词 ',
                      style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
                    ),
                    TextSpan(
                      text: widget.query,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.inkSoft,
                      ),
                    ),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          for (final r in shown)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              // 点一下就进应用内浏览器：以前这里是纯文字，用户只能自己复制
              // 网址再切去浏览器，回来就找不到读到哪了。
              child: InkWell(
                onTap: () => _open(r),
                borderRadius: BorderRadius.circular(Ios27Radii.sm),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 3,
                    horizontal: 2,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          IosIcons.public_rounded,
                          size: 11,
                          color: AppColors.accent,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              r.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                fontWeight: FontWeight.w500,
                                color: AppColors.ink,
                              ),
                            ),
                            if (r.site.isNotEmpty)
                              Text(
                                r.site,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: AppColors.inkFaint,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (items.length > 3)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: InkWell(
                onTap: () => setState(() => _all = !_all),
                borderRadius: BorderRadius.circular(Ios27Radii.sm),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _all ? '收起来源' : '还有 $rest 个来源',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.accent,
                        ),
                      ),
                      AnimatedRotation(
                        turns: _all ? 0.5 : 0,
                        duration: const Duration(milliseconds: 160),
                        child: Icon(
                          IosIcons.expand_more_rounded,
                          size: 14,
                          color: AppColors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 让字符串判断读起来顺一点（`.zip` 判断用）。
extension _StrEq on String {
  bool eq(String other) => toLowerCase() == other.toLowerCase();
}

/// 长文本气泡：超过 240 字先折叠，点一下展开/收起。
class _CollapsibleText extends StatefulWidget {
  final String text;

  /// 批 118：进入气泡内选字状态后，不再用点击切换展开/收起，
  /// 手势交给外层 [SelectionArea] 处理。
  final bool selectable;
  const _CollapsibleText({required this.text, this.selectable = false});

  @override
  State<_CollapsibleText> createState() => _CollapsibleTextState();
}

class _CollapsibleTextState extends State<_CollapsibleText> {
  static const int _limit = 240;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.text;
    final long = t.length > _limit;
    final shown = (!long || _open) ? t : '${t.substring(0, _limit)}…';
    final body = Text(
      shown,
      style: TextStyle(
        fontSize: 16,
        height: 1.5,
        color: DsColors.bubbleText,
      ),
    );
    return GestureDetector(
      onTap: long && !widget.selectable
          ? () => setState(() => _open = !_open)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 批 118：SelectionArea 放在 Text 这一层而不是套整条气泡，
          // 这样进入选字状态时 _CollapsibleText 的 State（展开态）不丢。
          if (widget.selectable) SelectionArea(child: body) else body,
          if (long)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _open ? '收起' : '展开全文（共 ${t.length} 字）',
                style: TextStyle(fontSize: 12, color: DsColors.brand),
              ),
            ),
        ],
      ),
    );
  }
}

/// 长按悬浮菜单里的一个动作（顶部三列之一）。
class _MsgMenuAction {
  final String id;
  final IconData icon;
  final String label;
  const _MsgMenuAction(this.id, this.icon, this.label);
}

/// 长按消息弹出的悬浮菜单（用户消息 / 模型输出共用同一套样式）。
///
/// 【批 81】照豆包截图的样式重排：圆角浮层 + 顶部一行三列图标按钮
/// （复制 / 修改|朗读 / 追问，列间细竖线）+ 一条底色分隔带 + 下方列表行。
/// 列表区**只保留**「选取文字」；喜欢/不喜欢、创建文档、在新对话中继续、
/// 分享、收藏、更多 等杂项一律不显示。
class _MessageContextMenu extends StatelessWidget {
  const _MessageContextMenu({required this.timeLabel, required this.actions});

  final String? timeLabel;
  final List<_MsgMenuAction> actions;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const ValueKey<String>('msg-context-menu'),
        decoration: BoxDecoration(
          color: DsColors.menuBg,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: DsColors.borderL1, width: 0.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: DsColors.dark ? 0.5 : 0.14),
              blurRadius: 21.25,
              offset: const Offset(0, 8.75),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (timeLabel != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 10, 15, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    timeLabel!,
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.2,
                      color: DsColors.labelTertiary,
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3.75, vertical: 6.25),
              child: Row(
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0)
                      Container(
                        width: 0.5,
                        height: 28.75,
                        color: DsColors.divider,
                      ),
                    Expanded(child: _TopAction(action: actions[i])),
                  ],
                ],
              ),
            ),
            Container(height: 3.75, color: DsColors.bgLayer3),
            _ListAction(
              icon: IosIcons.text_fields_rounded,
              label: '选取文字',
              onTap: () => Navigator.of(context).pop('select'),
            ),
            const SizedBox(height: 3.75),
          ],
        ),
      ),
    );
  }
}

/// 悬浮菜单顶部的一列：图标在上、文字在下。
class _TopAction extends StatelessWidget {
  const _TopAction({required this.action});

  final _MsgMenuAction action;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => Navigator.of(context).pop(action.id),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6.25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(action.icon, size: 18.75, color: DsColors.labelPrimary),
            const SizedBox(height: 5),
            Text(
              action.label,
              style: TextStyle(
                fontSize: 11.25,
                height: 1.1,
                fontWeight: FontWeight.w500,
                color: DsColors.labelPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 悬浮菜单下方的一行：图标 + 文字（目前只有「选取文字」这一行）。
class _ListAction extends StatelessWidget {
  const _ListAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 40,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13.75),
          child: Row(
            children: [
              IosIcon(icon, size: 16.25, color: DsColors.labelPrimary),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.875,
                  fontWeight: FontWeight.w500,
                  color: DsColors.labelPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 思维链面板：默认展开，正文开始输出后自动收起，点标题随时展开。
///
/// 为什么要单独一块而不是塞进正文：推理文本不是回答，格式也不一样（经常是
/// 一长串自我盘算）。混进 Markdown 正文里会把真正的答案挤到屏幕外，而且
/// 用户回看历史时根本分不清哪句是"想过"、哪句是"答的"。
class _ThinkingPanel extends StatefulWidget {
  const _ThinkingPanel({
    required this.text,
    required this.thinking,
    this.durationMs,
    this.persistId,
  });

  final String text;
  final bool thinking;
  final int? durationMs;
  final String? persistId;

  @override
  State<_ThinkingPanel> createState() => _ThinkingPanelState();
}

class _ThinkingPanelState extends State<_ThinkingPanel> {
  /// 流式思考时默认展开，正文开始后自动收起；历史消息默认收起。
  late bool _open = widget.thinking;
  bool _touched = false;
  String? _keyCache;
  bool _restoredOpen = false;
  static const double _bodyLineHeight = 22.15;
  static final RegExp _kParaBreakRe = RegExp(r'\n+');
  String? _paraBody;
  List<String> _paras = const [];

  List<String> _paragraphsOf(String body) {
    if (_paraBody == body) return _paras;
    _paraBody = body;
    _paras = body
        .split(_kParaBreakRe)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    return _paras;
  }

  String? _keyOf() {
    final id = widget.persistId;
    return id == null ? null : 'thinking-open:$id';
  }

  void _toggle() {
    final next = !_open;
    setState(() {
      _open = next;
      _touched = true;
    });
    final k = _keyCache;
    if (k != null) writeExpandState(context, k, next);
  }

  @override
  void didUpdateWidget(covariant _ThinkingPanel old) {
    super.didUpdateWidget(old);
    if (!_touched && !_restoredOpen) {
      if (old.thinking && !widget.thinking) {
        _open = false;
      } else if (!old.thinking && widget.thinking) {
        _open = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final k = _keyOf();
    if (k != _keyCache) {
      _keyCache = k;
      final restored = k == null ? null : readExpandState(context, k);
      _restoredOpen = restored ?? false;
      _open = restored ?? widget.thinking;
      if (restored != null) _touched = true;
    }
    final body = widget.text.trim();
    final ms = widget.durationMs;
    final header = widget.thinking
        ? '正在思考'
        : (ms != null && ms > 0
              ? '已思考（用时 ${(ms / 1000).floor().clamp(1, 9999)} 秒）'
              : '深度思考');
    final paragraphs = _open ? _paragraphsOf(body) : const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: SizedBox(
            height: 22,
            child: Padding(
              padding: const EdgeInsets.only(left: 2.45),
              child: Row(
                children: [
                  Text(
                    header,
                    style: TextStyle(
                      fontSize: 15,
                      height: 22 / 15,
                      color: DsColors.labelSecondary,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _open ? 0 : -0.25,
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      IosIcons.keyboard_arrow_down_rounded,
                      size: 24,
                      color: DsColors.iconSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 10.6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < paragraphs.length; i++)
                        _paragraph(paragraphs[i], last: i == paragraphs.length - 1),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _paragraph(String text, {required bool last}) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 23.25,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // 竖向导轨：从首行文字下方一直连到本段底部。
                Positioned(
                  left: 7 - 0.46,
                  top: _bodyLineHeight,
                  bottom: 0,
                  child: Container(width: 0.92, color: DsColors.rail),
                ),
                Positioned(
                  left: 7 - 2.75,
                  top: (_bodyLineHeight - 5.5) / 2,
                  child: Container(
                    width: 5.5,
                    height: 5.5,
                    decoration: BoxDecoration(
                      color: DsColors.iconSecondary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 10.7),
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 14,
                  height: _bodyLineHeight / 14,
                  color: DsColors.labelSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 网文「全源扫描」的后台进度。
///
/// 2460 个源在后台扫几分钟，界面上必须看得见它在动；扫出新候选时直接给出
/// 入口，用户不必再问一遍「找到了吗」。
class _NovelScanTile extends StatelessWidget {
  const _NovelScanTile({
    required this.onView,
    required this.onStop,
    this.sessionId,
  });

  final VoidCallback onView;

  /// 用户点「停止」：掐掉后台续扫。
  final VoidCallback onStop;

  /// 当前正在查看的会话 id。只有「发起扫描的那个会话」才显示这条卡。
  final String? sessionId;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final s = WebNovelService.instance;
    return AnimatedBuilder(
      animation: s,
      builder: (_, _) {
        if (s.scanKeyword.isEmpty) return const SizedBox.shrink();
        // 【v1.26.27】按会话归属过滤：scanSessionId 非空且与当前会话不符 → 不显示。
        // 老数据（scanSessionId 为空）保守起见也不显示，避免又串到无关对话。
        if (s.scanSessionId.isEmpty || s.scanSessionId != sessionId) {
          return const SizedBox.shrink();
        }
        // 【v1.26.29】只显示**正在跑**的后台任务。扫完就收起 —— 用户明确说
        // 「全源扫描已结束后，在一个会话内发起下一次提问就不要再出现了」。
        // 结果还在（「查看 N 条」入口保留在消息卡片里），不该用一条尸体卡占着。
        if (!s.scanning) return const SizedBox.shrink();
        final total = s.scanTotal;
        final done = s.scanScanned;
        final added = s.scanAdded;
        // 还在跑时按已扫/总数算进度；总数未知（后台刚启动还没算出来）时
        // 交给不定长动画，总比画一条假进度强。
        final ratio = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
        return Container(
          margin: const EdgeInsets.only(top: 8, bottom: 4),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(Ios27Radii.md),
            border: Border.all(color: AppColors.line, width: 0.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    IosIcons.travel_explore_rounded,
                    size: 13,
                    color: AppColors.inkSoft,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '正在扫全部书源 · 《${s.scanKeyword}》',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.inkSoft,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (s.scanHits.isNotEmpty)
                    TextButton(
                      onPressed: onView,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 26),
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        '查看 ${s.scanHits.length} 条',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.accent,
                        ),
                      ),
                    ),
                  // 【v1.26.29】所有后台任务都能手动停止。
                  TextButton(
                    onPressed: onStop,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: AppColors.danger,
                    ),
                    child: const Text(
                      '停止',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              ClipRRect(
                borderRadius: BorderRadius.circular(Ios27Radii.pill),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  value: ratio,
                  backgroundColor: AppColors.line,
                  valueColor: AlwaysStoppedAnimation(AppColors.accent),
                ),
              ),
              const SizedBox(height: 5),
              Text(
                // 【v1.26.29】有结果就说结果，别说「正在准备源列表」——那是
                // 后台还没算出总数时旧文案，有结果了还这么说等于自相矛盾。
                total > 0
                    ? '已扫 $done/$total 个源'
                          '${added > 0 ? ' · 新增 $added 条候选' : ''}'
                    : (s.scanHits.isNotEmpty
                          ? '已找到 ${s.scanHits.length} 条候选，仍在补充…'
                          : '正在准备源列表…'),
                style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 三个点依次亮灭（「还在输出，只是你看的不是最新那一屏」）。
///
/// 用 [AnimationController.repeat] 而不是 `CircularProgressIndicator`：
/// 一个转圈在 34dp 的圆钮里只剩 20dp，看起来像卡住的加载器；三个点
/// 能塞满横向空间，一眼能读出「内容在长」。
/// 周期 900ms、每颗错开 1/3，与 iOS 的 typing 指示器节奏一致。
class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// 第 [i] 颗点在当前时刻的亮度（0 = 最暗，1 = 最亮）。
  ///
  /// 三角波而不是 `sin`：`sin` 在两端变化慢，三颗点会同时「挂着」看起来
  /// 像静止；三角波匀速亮灭，错开 1/3 周期后读起来才是连续流动。
  double _phase(double t, int i) {
    final p = (t + i / 3) % 1.0;
    return p < 0.5 ? p * 2 : (1 - p) * 2;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 3),
              child: Opacity(
                // 下限 0.22：全暗会让圆钮中间看起来是空的（像坏掉了），
                // 留一点底亮才读得出「有三颗点」。
                opacity: 0.22 + 0.78 * _phase(_c.value, i),
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.inkSoft,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
