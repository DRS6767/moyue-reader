/// AI 助手 · 运行器（脱离页面存活）
///
/// 【用户口径 · v1.26.16】
/// 「用户退出 AI 对话后仍然在思考执行任务，除非用户手动停止思考；发送按键在
/// AI 思考执行任务的时候变成圆形中间有个正方形，点击停止思考停止执行任务；
/// 添加连续会话，当 AI 在思考执行任务的时候可以继续发任务，或者直接发出引导
/// AI 执行不打断思考。」
///
/// 以前 `await for (agent.run(...))` 写在聊天页的 State 里：用户一退页，
/// `mounted` 变 false，循环 return，订阅被取消 —— 任务就是这么断的。
///
/// 现在这一层是单例：它自己订阅 agent 的事件流、自己写会话存储、自己维护
/// 「正在跑哪个会话 / 已输出多少字 / 有哪些工具在跑」。页面只是一个观察者，
/// 来去都不影响任务。要停只有一条路：[stop]。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config/profile.dart';
import '../config/profile_store.dart';
import '../tools/tool.dart';
import 'agent.dart';
import 'ai_task_alerts.dart';
import 'ai_task_foreground.dart';
import 'auto_continue.dart';
import 'llm_fc.dart';
import 'live_tools_trim.dart';
import 'memory_summarizer.dart';
import 'session_store.dart';
import 'task_recovery.dart';

/// 运行中一个工具调用的实时状态（页面直接拿去渲染）。
class RunnerTool {
  final String name;
  final String callArguments;
  final String? callId;
  final OpResult? result;

  /// 【v1.26.44】长任务进度（「正在扒取第 12/809 章 · https://…」）。
  /// 只在 result 还没到时有效；到了就以结果为准。
  final String? progress;

  const RunnerTool({
    required this.name,
    required this.callArguments,
    this.callId,
    this.result,
    this.progress,
  });

  RunnerTool withResult(OpResult r, String? id) => RunnerTool(
    name: name,
    callArguments: callArguments,
    callId: id ?? callId,
    result: r,
  );

  RunnerTool withProgress(String text) => RunnerTool(
    name: name,
    callArguments: callArguments,
    callId: callId,
    result: result,
    progress: text,
  );
}

class AgentRun extends ChangeNotifier {
  AgentRun(this._owner, this._key);

  /// 【v1.26.89】一轮运行现在只属于**一个会话**。
  ///
  /// 以前运行器是单例，一次只能跑一轮：A 在后台想的时候，用户在 B 发不出去
  /// （只能被告知「先停 A」）。现在每个会话各有一份 [AgentRun]，互不排队 ——
  /// 切到 B 直接发，A 照样在跑。
  final AgentRunner _owner;

  /// 归属键（会话 id；无会话时是空串）。
  final String _key;

  @override
  void notifyListeners() {
    super.notifyListeners();
    _owner.notifyListeners();
  }

  /// 会话被删时把自己从注册表里摘掉。
  void _disposeSelf() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    unawaited(AiTaskForeground.end(_key));
    _owner._runs.remove(_key);
    dispose();
  }

  AssistantAgent? _agent;
  StreamSubscription<AgentEvent>? _sub;

  /// 本轮「跑完」的信号。
  ///
  /// 存成字段是为了让 [stop] 能主动完成它：`_sub.cancel()` 之后 Dart **不会**
  /// 再回调 `onDone`，而 `_launch` 正卡在 `await done.future` 上 —— 那个 Future
  /// 永远不完成，每按一次停止就漏一帧。功能上看不出来，久了就是内存。
  Completer<void>? _done;

  /// 正在跑的会话 id（null = 没有归属，或本 run 已空闲）。
  String? sessionId;

  /// 这一份 run 是不是在跑。
  bool running = false;
  String streamText = '';
  String streamReasoning = '';
  final List<RunnerTool> tools = <RunnerTool>[];

  /// 正在做上下文摘要（界面显示「正在整理上下文…」）。
  bool compacting = false;

  /// 最近一次上报的上下文占用（token）与当前有效窗口（token）。
  /// 0 表示还没拿到估算/上游 usage，界面不显示百分比。
  int contextTokens = 0;
  int contextWindow = 0;

  /// 最近一次上游回报的「命中提示缓存」token 数（0 = 上游没报/未知）。
  int contextCachedTokens = 0;

  /// 失败后正在等待自动续跑时的说明（界面尾部显示，期间 [running] 仍为 true，
  /// 用户按停止即可立刻取消这次续跑）。
  String? autoContinueNote;

  /// 这一轮已经自动续跑了几次（成功完成后归零）。
  int autoContinueCount = 0;

  /// 最近一次错误是否属于可自动续跑的瞬时失败。
  bool _lastErrorRetryable = false;

  /// 多久没有任何事件算「可能卡住」，触发一次结果通知（测试可调短）。
  static Duration stallAfter = const Duration(seconds: 120);
  Timer? _stallTimer;
  bool stalled = false;

  /// 最近一次错误（页面在对应会话里显示）。
  String? error;
  String? errorSessionId;

  /// 【v1.26.99 / 扒书档】「这一轮停在半路，但可以接着跑」的说明。
  ///
  /// 与 [error] 严格分开：error 的画面是「重试」（作废重来），这里画面是
  /// 「继续」（保留已输出的内容、在原分支上接着做）。以前两者共用 error，
  /// 于是「跑到上限」也只能重试，一点就把前面的话全删了。
  ///
  /// 内容由 agent 侧给出（见 `RoundBudget.pauseReason` / `_pauseTextFor`）。
  /// **扒书档不再以「轮次用尽」为暂停理由**（已无轮次上限），现在只在这三种
  /// 真需要用户介入时出现：
  ///   · 超时（跑了 45 分钟，先停一下免得一直占着额度，点「继续」接着扒）；
  ///   · 空转（连续 8 次工具调用都没有新结果，点「继续」换个思路再试）；
  ///   · 用户主动要求停。
  /// 每种都写明「点继续」的下一步 —— 读起来是操作指引，不是一句报错。
  String? pauseReason;
  String? pauseSessionId;

  /// 【v1.26.99】这一轮用户原本说的话。续跑时要用它：
  ///
  /// `reuseTurn` 只决定「不新建一轮、不重写用户消息」，但 agent 仍要靠这段
  /// 文字去填 `_turnUserText`（检索类工具拒绝单字检索时，要把用户给的书名
  /// 整串引回去）。续跑时若传空串，续上的这一轮就丢了原话，模型会把书名词
  /// 拆成单字重试 —— 那是另一类老毛病，不能因为加续跑又把它带回来。
  String _lastUserText = '';

  /// 用户点了停止。
  bool stopped = false;

  /// 运行中插进来、但还没被任何一轮带进上下文的话 → 结束后要接着答。
  final List<String> _pendingSteers = <String>[];

  /// 上一轮的参数，用于「插话没被消费」时自动续一轮。
  AiProfile? _profile;
  String? _presetId;
  bool _web = false;
  bool _memory = false;

  /// 【v1.30.4】本轮是否让模型先想再答（对话页「思考」开关）。
  bool _think = true;

  bool get busy => running;

  /// 这一轮是不是在替 [viewerSessionId] 这个会话跑。
  ///
  /// 【v1.26.28】运行器是单例，「正在跑」是全进程唯一的；但界面上每个对话页
  /// 都挂着同一个运行器。所以「输入框该显示发送还是停止」「提示该不该写正在
  /// 执行」都必须问「**我这个会话**在不在跑」，而不是问全局的 [busy]。
  /// 否则 A 在后台跑时，用户在 B 发消息会看到停止键（一点就把 A 停了），
  /// 或者被当成「中途引导」写进 A 的当前轮（在 B 说的话跑进 A 的对话）。
  bool runsFor(String? viewerSessionId) =>
      running && sessionId != null && sessionId == viewerSessionId;

  /// 运行器正被**别的**会话占着（单例不能并发跑两轮）。
  ///
  /// 用户此时在当前会话发消息，正确做法是提示「先停止或等它结束」，
  /// 绝不能静默把这句话 `steer` 到别的会话，也不能 `start`（那里会 `return`）。
  bool busyForOther(String? viewerSessionId) =>
      running && sessionId != null && sessionId != viewerSessionId;

  Future<void> start({
    required AiProfile profile,
    String? presetId,
    bool webSearchEnabled = false,
    bool memoryEnabled = false,
    bool modelThinking = true,
    required String text,
    String? sessionId,
    bool reuseTurn = false,
  }) async {
    // 【性能卡 C3】会话正文懒加载：发起一轮之前先确保就绪入口完成，
    // 并发调用共用同一次读盘。
    await SessionStore.instance.ensureLoaded();
    // 同一份 run 已经在跑时不再重开（不同会话各有各的 run，互不排队）。
    if (running) return;
    _profile = profile;
    _presetId = presetId;
    _web = webSearchEnabled;
    _memory = memoryEnabled;
    _think = modelThinking;
    _pendingSteers.clear();
    stopped = false;
    error = null;
    errorSessionId = null;
    pauseReason = null;
    pauseSessionId = null;
    autoContinueNote = null;
    autoContinueCount = 0;
    _lastErrorRetryable = false;
    stalled = false;
    contextCachedTokens = 0;
    streamText = '';
    streamReasoning = '';
    tools.clear();
    this.sessionId = sessionId;
    running = true;
    compacting = false;
    // 记下本轮用户原话：续跑（continueRun）时要用它填 `_turnUserText`。
    // 只记非空串 —— 续跑自身会带 `reuseTurn: true` 并回传这里存下的原话，
    // 传空串会让检索类工具把书名拆成单字重试。
    if (text.trim().isNotEmpty) _lastUserText = text;
    // 落一条活跃标记：进程被杀 / 停在半路时，下次启动能从恢复横幅接回这一轮。
    if (sessionId != null) {
      final existing = SessionStore.instance.byId(sessionId)?.title.trim() ?? '';
      final compact = _lastUserText.replaceAll(RegExp(r'\s+'), ' ').trim();
      final derived = existing.isNotEmpty && existing != '新对话'
          ? existing
          : (compact.isEmpty
                ? '未命名对话'
                : (compact.length <= 18
                      ? compact
                      : '${compact.substring(0, 18)}…'));
      unawaited(
        TaskRecovery.instance.markRunning(
          ActiveRunMarker(
            sessionId: sessionId,
            userText: _lastUserText,
            title: derived,
            profileId: profile.id,
            presetId: presetId,
            webSearchEnabled: webSearchEnabled,
            memoryEnabled: memoryEnabled,
            modelThinking: modelThinking,
            startedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    }
    // 用户一开口就是「扒/下载/抓整本」：不等模型第一次调工具就拉起前台服务，
    // 发完消息立刻锁屏也能继续跑。普通闲聊先不拉，等真命中长任务工具再说。
    if (AssistantAgent.looksLikeScrapePrompt(text)) {
      unawaited(
        AiTaskForeground.begin(_key, text: '正在准备：${_lastUserText.substring(0, _lastUserText.length > 24 ? 24 : _lastUserText.length)}'),
      );
    }
    notifyListeners();

    try {
      await _launch(text: text, sessionId: sessionId, reuseTurn: reuseTurn);
    } finally {
      // 无论正常结束、报错、停止还是取消，都必须把通知栏的 AI 前台服务收掉，
      // 否则用户会看到一条永远不消失的「AI 助手正在执行」。
      unawaited(AiTaskForeground.end(_key));
      // 停在半路（pause 等用户点继续）时保留活跃标记：下次启动还能从恢复
      // 横幅接着跑。其余情况（完成/失败/用户停止）都清掉，不再打扰。
      if (sessionId != null && pauseReason == null) {
        unawaited(TaskRecovery.instance.clear(sessionId));
      }
    }
  }

  /// 【v1.26.99】接着跑：保留这一轮已经产出的一切，在原分支上加跑几趟。
  ///
  /// 用 `reuseTurn: true` —— agent 侧的两个语义之一是「不 append 新用户消息、
  /// 直接在最后一轮上继续」。所以续跑不会重发提问、不会新建一轮、也不会删掉
  /// 已经写出来的半截回答。`_lastUserText` 仍要带过去：检索类工具拒绝单字
  /// 检索时得把用户给的原话引回去，传空串会让模型把书名拆成单字重试。
  Future<void> continueRun() async {
    final p = _profile;
    if (p == null || running) return;
    final sid = pauseSessionId ?? sessionId;
    pauseReason = null;
    pauseSessionId = null;
    await start(
      profile: p,
      presetId: _presetId,
      webSearchEnabled: _web,
      memoryEnabled: _memory,
      modelThinking: _think,
      text: _lastUserText,
      sessionId: sid,
      reuseTurn: true,
    );
  }

  Future<void> _launch({
    required String text,
    String? sessionId,
    bool reuseTurn = false,
  }) async {
    final p = _profile;
    if (p == null) return;
    final agent = AssistantAgent(
      profile: p,
      presetId: _presetId,
      webSearchEnabled: _web,
      memoryEnabled: _memory,
      modelThinking: _think,
      // 【v1.26.27】工具层要知道这一轮属于哪个会话（后台扫描进度卡按会话归属）。
      sessionId: sessionId,
    );
    // 每轮模型调用前回调：这一轮**真正发出去的消息**里已经有插话的话，
    // 就从待答队列里划掉 —— 不用时间猜，也不会答两遍。
    agent.onRoundStart = (messages) {
      if (_pendingSteers.isEmpty) return;
      _pendingSteers.removeWhere(
        (t) => messages.any((m) => m.role == 'user' && m.content.trim() == t),
      );
      notifyListeners();
    };
    _agent = agent;

    final done = _done = Completer<void>();
    _lastErrorRetryable = false;
    stalled = false;
    _kickStallWatch();
    _sub = agent
        .run(text, sessionId: sessionId, reuseTurn: reuseTurn)
        .listen(
          (e) {
            _kickStallWatch();
            if (stalled) stalled = false;
            switch (e.type) {
              case AgentEventType.reasoning:
                streamReasoning += e.text ?? '';
                _notifyCoalesced();
              case AgentEventType.delta:
                // 【v1.26.82】新一轮的正文开始吐字 = 上一轮的工具结果一定已经
                // 落盘了（agent 在每轮末尾按 call 逐条 append）。这时还留着的
                // 工具卡若继续画在底部，就会跑到新正文的**下面**，时间线顺序
                // 反了。收掉它们，交给历史气泡按原位渲染。
                //
                // 注意只清工具、**不清 streamReasoning**：同一轮里思考先来、
                // 正文后到，清掉会让正在流式显示的思考摘要当场消失。
                if (streamText.isEmpty) _dropSettledTools();
                streamText += e.text ?? '';
                _notifyCoalesced();
              case AgentEventType.toolStart:
                // 【v1.26.82】换阶段了。agent 的时序是「assistant 消息落盘 →
                // toolStart」，所以此刻页面上那段历史气泡已经在了；实时态还
                // 留着的话，时间线里同一次思考会出现两遍（历史一份 + 底部
                // 流式一份），而且卡片会插到重复文字的下方 —— 顺序全乱。
                streamText = '';
                streamReasoning = '';
                _dropSettledTools();
                final toolName = e.call?.name ?? '';
                tools.add(
                  RunnerTool(
                    name: toolName,
                    callArguments: e.call?.arguments ?? '{}',
                    callId: e.call?.id,
                  ),
                );
                // 长任务工具（扒书/抓页/批量导入）一出现就把进程抬成前台服务；
                // 普通工具只在已经在保活时顺手更新通知文字。
                if (AssistantAgent.isLongTaskTool(toolName)) {
                  unawaited(
                    AiTaskForeground.begin(
                      _key,
                      text: '正在执行：$toolName',
                    ),
                  );
                } else {
                  unawaited(
                    AiTaskForeground.update(_key, '正在执行：$toolName'),
                  );
                }
                _notifyNow();
              case AgentEventType.toolProgress:
                final pid = e.call?.id;
                final pj = pid == null
                    ? -1
                    : tools.indexWhere((t) => t.callId == pid);
                if (pj >= 0) {
                  tools[pj] = tools[pj].withProgress(e.text ?? '');
                  // 进度是「正在扒第 12/809 章」这种连续刷新的文本，走合并
                  // 通知即可（48ms 一次已足够跟手），不必每帧都重建整页。
                  _notifyCoalesced();
                }
                unawaited(AiTaskForeground.progress(_key, e.text ?? ''));
              case AgentEventType.toolResult:
                // 先按 callId 认：一轮里模型可以同时调两次同名工具
                // （「读第 1 章和第 2 章」），只按名字找的话第二个结果会盖到
                // 第一个上，界面上那一行显示的是别人的结果，而且永远不消失。
                final cid = e.call?.id;
                var i = cid == null
                    ? -1
                    : tools.indexWhere((t) => t.callId == cid);
                if (i < 0) {
                  i = tools.indexWhere(
                    (t) => t.name == (e.call?.name ?? '') && t.result == null,
                  );
                }
                if (i >= 0) {
                  tools[i] = tools[i].withResult(
                    e.result ?? OpResult.fail(''),
                    e.call?.id,
                  );
                  // 完成是离散事件（转圈 → 勾），要立刻见到，不能被合并吞掉。
                  _notifyNow();
                }
              case AgentEventType.compacting:
                compacting = e.text == '1';
                if (compacting) {
                  unawaited(AiTaskForeground.update(_key, '正在整理上下文…'));
                }
                notifyListeners();
              case AgentEventType.context:
                final parts = (e.text ?? '').split('|');
                if (parts.length >= 2) {
                  final used = int.tryParse(parts[0]) ?? 0;
                  final win = int.tryParse(parts[1]) ?? 0;
                  final cached = parts.length >= 3
                      ? (int.tryParse(parts[2]) ?? 0)
                      : 0;
                  contextTokens = used;
                  contextWindow = win;
                  contextCachedTokens = cached;
                  _notifyNow();
                }
              case AgentEventType.pause:
                // 停在半路但能续：不动 streamText 的最终落盘，只把「可以继续」
                // 这件事记下来给页面画续跑卡。running 归位，输入框变回发送键。
                if (e.text != null && e.text!.isNotEmpty) {
                  pauseReason = e.text;
                  pauseSessionId = sessionId;
                }
                _notifyNow();
              case AgentEventType.done:
                running = false;
                compacting = false;
                _lastErrorRetryable = false;
                autoContinueNote = null;
                stalled = false;
                _cancelStallWatch();
                streamText = '';
                streamReasoning = '';
                tools.clear();
                _notifyNow();
              case AgentEventType.error:
                running = false;
                compacting = false;
                _lastErrorRetryable = e.retryable;
                _cancelStallWatch();
                error = e.text;
                errorSessionId = sessionId;
                streamText = '';
                streamReasoning = '';
                _notifyNow();
            }
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          onError: (Object e) {
            error = '$e';
            errorSessionId = sessionId;
            if (!done.isCompleted) done.complete();
          },
        );

    await done.future;
    _done = null;
    unawaited(_sub?.cancel());
    _sub = null;
    _agent = null;
    running = false;
    compacting = false;
    _cancelStallWatch();

    // 插话没被任何一轮带上（模型直接收尾了）→ 自动续一轮把它答掉。
    // 这正是「不打断、但也不会被忽略」的语义。
    if (_pendingSteers.isNotEmpty && !stopped && _profile != null) {
      running = true;
      notifyListeners();
      await _launch(text: '', sessionId: sessionId, reuseTurn: true);
      return;
    }

    // 【v1.35.23】失败回合自动续跑：仅瞬时失败（断流/超时/429/5xx/空响应），
    // 最多 [AutoContinue.maxAttempts] 次、逐次退避。续跑仍在原分支上
    // （reuseTurn: true），已落盘的部分回答不丢。用户按停止或鉴权/参数错误
    // 不续；等待期间保持 running=true，让停止键能立刻取消这次续跑。
    if (AutoContinue.shouldRetry(
      retryable: _lastErrorRetryable && error != null && !stopped,
      stopped: stopped,
      attemptsUsed: autoContinueCount,
    ) &&
        _profile != null) {
      final attempt = autoContinueCount + 1;
      final delay = AutoContinue.delayFor(attempt);
      autoContinueNote = AutoContinue.note(
        attempt,
        delay,
        maxAttempts: AutoContinue.maxAttempts,
      );
      _lastErrorRetryable = false;
      running = true;
      notifyListeners();
      await Future<void>.delayed(delay);
      if (stopped || _profile == null) {
        running = false;
        autoContinueNote = null;
        notifyListeners();
        return;
      }
      autoContinueCount = attempt;
      error = null;
      errorSessionId = null;
      autoContinueNote = null;
      running = true;
      notifyListeners();
      await _launch(text: _lastUserText, sessionId: sessionId, reuseTurn: true);
      return;
    }
    notifyListeners();

    // 终态通知：应用在后台时告诉用户「完成了 / 出错了 / 卡住了」。
    // 用户在 App 里看着、或关掉通知开关时由 [AiTaskAlerts] 自己跳过。
    if (!stopped && sessionId != null) {
      final kind = error != null
          ? AiAlertKind.failed
          : pauseReason != null
          ? AiAlertKind.stuck
          : AiAlertKind.done;
      unawaited(
        AiTaskAlerts.emit(
          kind,
          sessionId: sessionId,
          stallSeconds: stallAfter.inSeconds,
        ),
      );
    }

    // 【v1.26.61】本轮真正结束（没有被插话续跑、也没被用户停止）→ 后台提炼记忆。
    //
    // 只在「记忆开关打开」且「这一轮不是用户主动停的」时做：停止的半截对话
    // 提炼出来往往是噪音。提炼是 `unawaited` 的，绝不拖慢用户看到回答。
    if (_memory && !stopped && _profile != null && sessionId != null) {
      final sid = sessionId;
      final session = SessionStore.instance.byId(sid);
      if (session != null && session.turns.isNotEmpty) {
        final turn = session.turns.last;
        final userText = turn.userText;
        final answer = turn.current.messages
            .where((m) => m.role == 'assistant')
            .map((m) => m.content)
            .join('\n');
        if (answer.trim().isNotEmpty) {
          unawaited(
            MemorySummarizer.run(
              profile: _profile!,
              userText: userText,
              answer: answer,
            ),
          );
        }
      }
    }
  }

  /// 丢掉「已经有结果」的实时工具卡。
  ///
  /// 【v1.26.82】agent 的时序是：`toolResult` 事件 → 把 tool 消息落盘 → 下一轮
  /// 开始。所以等下一段正文开始吐字（或下一次 `toolStart`）时，这些结果一定
  /// 已经在会话里了。实时态若继续留着，页面底部会再画一遍同样的卡 —— 用户
  /// 看到「联网搜索」出现两次，而且第二次还压在正文下面，时间线顺序是错的。
  ///
  /// 只删有结果的：还没跑完的卡必须留着，否则正在执行的那一步会凭空消失。
  void _dropSettledTools() {
    if (tools.isEmpty) return;
    final keep = keepLiveTools([for (final t in tools) t.result != null]);
    if (keep.length == tools.length) return; // 没有可收的，别白建一次列表
    final kept = [for (final i in keep) tools[i]];
    tools
      ..clear()
      ..addAll(kept);
  }

  /// 运行中插话：不打断当前这一轮，写进**当前轮**的分支里，下一轮模型就能看到。
  ///
  /// 写进分支而不是新开一轮，是为了不把「一句话的补充」拆成两个提问 ——
  /// 拆了以后历史里会出现「用户问」「助手答」「用户又问」三段，而它们本来是
  /// 同一个任务。
  Future<void> steer(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final p = _profile;
    if (p == null) return;
    if (!running) {
      await start(
        profile: p,
        presetId: _presetId,
        webSearchEnabled: _web,
        memoryEnabled: _memory,
        modelThinking: _think,
        text: t,
        sessionId: sessionId,
      );
      return;
    }
    final sid = sessionId;
    if (sid == null) return;
    // 【性能卡 C3】懒加载兜底：插话落盘前确保会话正文已读入。
    await SessionStore.instance.ensureLoaded();
    final s = SessionStore.instance.byId(sid);
    final ti = (s?.turns.length ?? 1) - 1;
    final bi = s?.turns.elementAtOrNull(ti)?.active ?? 0;
    final written = await SessionStore.instance.appendToBranch(
      ChatMessage.user(t),
      sessionId: sid,
      turnIndex: ti,
      branchIndex: bi,
    );
    // 写不进去（会话刚被删）就不要记账：记了以后收尾会以为「有话没答」，
    // 再起一轮去答一句根本不存在的历史。
    if (written == null) return;
    _pendingSteers.add(t);
    notifyListeners();
  }

  /// 用户点停止：不再往模型要下一轮，也不再跑后面的工具。
  ///
  /// 两件事都要做：`cancel()` 管「不再续轮、工具一个都不许跑」，
  /// `abort()` 掐断在飞的 HTTP 流 —— 只 cancel 的话模型还在吐字，
  /// 用户按了停止还得等十几秒才安静，token 也是白烧的。
  /// 已经生成的那半截会被 agent 落盘（他不会因为按了停止就丢掉看过的内容）。
  Future<void> stop() async {
    if (!running) return;
    stopped = true;
    _cancelStallWatch();
    autoContinueNote = null;
    _lastErrorRetryable = false;
    // 用户主动停止 = 不打算续跑：把恢复标记清掉，重启后不再弹恢复横幅。
    if (sessionId != null) unawaited(TaskRecovery.instance.clear(sessionId!));
    // 待发的合并通知先掐掉：否则它会在「已停止但正文还没清」的那 400ms 里
    // 再触发一次整页重建，白白闪一下。
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _pendingSteers.clear();
    _agent?.abort();
    await _sub?.cancel();
    // cancel 之后不会再收到 done 事件，手动放行卡在 `await done.future` 的那一帧。
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
    _sub = null;
    _agent = null;
    running = false;
    compacting = false;
    unawaited(AiTaskForeground.end(_key));
    notifyListeners();
    // 已经吐出来的那段还在 agent 手里：abort 之后它会立刻写进会话
    // （`AssistantAgent._runImpl` 的 LlmAborted 分支）。这里马上清空实时
    // 文本的话，用户会先看到内容消失、过一会儿再从历史里冒出来 —— 一次
    // 没必要的闪动。等一小会儿，那时会话已经更新，接得上。
    unawaited(_clearLiveSoon());
  }

  /// 停止后延迟清实时态：见 [stop] 的说明。
  Future<void> _clearLiveSoon() async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (running) return; // 期间又开了一轮，别动新内容
    streamText = '';
    streamReasoning = '';
    tools.clear();
    notifyListeners();
  }

  /// 流式通知的合并计时器。
  ///
  /// 【v1.26.58】模型是按网络包吐 token 的，一包一个 `delta` 事件（每秒几到
  /// 几十个）。原来每个 delta 都 `notifyListeners()`，等于一秒钟让对话页整页
  /// 重建几十次：一百条消息的老会话里，每次重建都要重新排一遍整列消息。
  ///
  /// 正文仍然**立刻**累加进 [streamText]（读的人拿到的是最新的），只是「通知
  /// 界面去画」这一步合并到 48ms 一次 —— 一秒钟最多 21 次，而文字真正上屏
  /// 早就有 120ms 的节流（`AssistantMarkdown`），所以肉眼观感一模一样。
  Timer? _notifyTimer;

  static const Duration _notifyInterval = Duration(milliseconds: 48);

  void _notifyCoalesced() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(_notifyInterval, () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  /// 立刻补一次通知，并清掉待发的合并通知（离散事件必须即时可见）。
  void _notifyNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    notifyListeners();
  }

  /// 重置「卡住」看门狗：每次收到 agent 事件就重新计时。
  ///
  /// 流式吐字、工具进度都会不断续期；若 [stallAfter] 内一个事件都没有，
  /// 说明上游或工具可能挂住了 —— 发一条「可能卡住了」通知（仅后台）。
  void _kickStallWatch() {
    _stallTimer?.cancel();
    _stallTimer = null;
    if (!running || stopped) return;
    _stallTimer = Timer(stallAfter, () {
      _stallTimer = null;
      if (!running || stopped) return;
      stalled = true;
      unawaited(
        AiTaskAlerts.emit(
          AiAlertKind.stuck,
          sessionId: sessionId ?? '',
          stallSeconds: stallAfter.inSeconds,
        ),
      );
      unawaited(
        AiTaskForeground.update(
          _key,
          '可能卡住了：${stallAfter.inSeconds} 秒没有新进展…',
        ),
      );
    });
  }

  void _cancelStallWatch() {
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  @visibleForTesting
  void resetForTest() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _agent = null;
    _sub = null;
    sessionId = null;
    running = false;
    streamText = '';
    streamReasoning = '';
    tools.clear();
    error = null;
    errorSessionId = null;
    pauseReason = null;
    pauseSessionId = null;
    stopped = false;
    compacting = false;
    contextTokens = 0;
    contextWindow = 0;
    contextCachedTokens = 0;
    autoContinueNote = null;
    autoContinueCount = 0;
    _lastErrorRetryable = false;
    stalled = false;
    unawaited(AiTaskForeground.end(_key));
    _pendingSteers.clear();
    _profile = null;
    _done = null;
  }
}

// ---------------------------------------------------------------------------
// 注册表：一个会话一份 AgentRun，各跑各的
// ---------------------------------------------------------------------------

/// 运行器注册表。
///
/// 【v1.26.89 · 多会话并行】用户口径：「ai 对话现在不能多对话多任务并行」。
/// 旧实现是「一个运行器 = 一轮任务」：A 在后台跑时，B 一按发送就被拦下
/// （「另一个对话正在执行，先停或等它结束」）。这等于把 App 用成了单窗口。
///
/// 现在按会话分 run：`of(sid)` 拿到的是**这个会话自己的**运行状态。
///   · A 在跑 → 用户切到 B → B 的输入框是发送键，一按就开 B 自己的一轮；
///   · 两轮并行，实时文本 / 工具卡 / 错误各自记在自己的 run 上，不互相覆盖；
///   · 停止键只停当前会话；想停别的会话要回到那个会话里停。
///
/// 注册表本身仍是 ChangeNotifier：任何 run 有变化都会转发上来，页面
/// 挂一个监听就能同时感知「A 跑完了」「B 出错了」。
class AgentRunner extends ChangeNotifier {
  AgentRunner._();
  static final AgentRunner instance = AgentRunner._();

  /// 同一时间最多保留几份 run。用户开一堆会话各跑一轮是可能的，但真的
  /// 二三十路并发既没意义又会把请求打到限流 —— 超出的空闲 run 会被回收。
  static const int _maxIdleRuns = 24;

  final Map<String, AgentRun> _runs = {};

  static String _keyOf(String? sid) => sid ?? '';

  /// 取（必要时创建）某个会话的 run。传 null = 「没有会话归属」那一份。
  AgentRun of(String? sessionId) {
    final k = _keyOf(sessionId);
    final hit = _runs[k];
    if (hit != null) return hit;
    _sweepIdle();
    final run = AgentRun(this, k);
    _runs[k] = run;
    return run;
  }

  /// 已存在才给，不创建（页面渲染路径用，避免每帧建对象）。
  AgentRun? runOrNull(String? sessionId) => _runs[_keyOf(sessionId)];

  /// 现有 run 的键快照（删会话时用来找出「已经没有落处」的那几份）。
  Map<String, AgentRun> get runsSnapshot =>
      Map<String, AgentRun>.unmodifiable(_runs);

  /// 收掉空闲 run，别让一张表随着「用户逛过的会话」无限长。
  void _sweepIdle() {
    if (_runs.length < _maxIdleRuns) return;
    for (final k in _runs.keys.toList()) {
      final r = _runs[k]!;
      if (!r.running) _runs.remove(k);
      if (_runs.length < _maxIdleRuns) break;
    }
  }

  /// 这个会话是不是在跑（**只看它自己**）。
  bool runsFor(String? viewerSessionId) {
    final r = runOrNull(viewerSessionId);
    if (r == null || !r.running) return false;
    return r.sessionId != null && r.sessionId == viewerSessionId;
  }

  /// 有没有**别的**会话在跑。并行之后这不再是「拦下发送」的理由，
  /// 只用来在界面上提示「另外 N 个对话也在执行」。
  bool busyForOther(String? viewerSessionId) => _runs.values.any(
    (r) => r.running && r.sessionId != null && r.sessionId != viewerSessionId,
  );

  /// 有任意一轮在跑。
  bool get busy => _runs.values.any((r) => r.running);

  /// 正在跑的会话 id 列表（侧栏给这些会话挂「执行中」圆点）。
  List<String> get activeSessions => [
    for (final r in _runs.values)
      if (r.running && r.sessionId != null) r.sessionId!,
  ];

  int get activeCount => activeSessions.length;

  /// 【v1.26.99】从「停在半路」的地方接着跑。
  ///
  /// 与「重试」的分别很明确：
  /// - 重试 = 作废这一轮重来（用户嫌上一版回答不行时用）；
  /// - 续跑 = **保留**这一轮已经产出的一切，只在原分支上加跑几趟。
  Future<void> continueRun({String? sessionId}) => of(sessionId).continueRun();

  /// 【v1.35.23】应用重启后，按恢复标记把某一轮接回来继续跑。
  ///
  /// 重启后内存里没有上次的 `_profile`，所以按标记里的档案 id 去配置库找；
  /// 找不到就退回当前默认档案。会话已被删 / 档案不可用（缺地址或模型）时
  /// 返回 false（由恢复横幅显示「失败」并让用户手动处理）。
  Future<bool> resumeMarker(ActiveRunMarker m) async {
    await SessionStore.instance.ensureLoaded();
    final s = SessionStore.instance.byId(m.sessionId);
    if (s == null) return false;
    final hasUser = s.turns.any((t) => t.userText.trim().isNotEmpty);
    if (!hasUser) return false;
    AiProfile? profile;
    for (final p in ProfileStore.instance.profiles) {
      if (p.id == m.profileId) {
        profile = p;
        break;
      }
    }
    profile ??= ProfileStore.instance.active;
    if (profile == null || !profile.usable) return false;
    final run = of(m.sessionId);
    if (run.running) return false;
    final fut = run
        .start(
          profile: profile,
          presetId: m.presetId,
          webSearchEnabled: m.webSearchEnabled,
          memoryEnabled: m.memoryEnabled,
          modelThinking: m.modelThinking,
          text: m.userText,
          sessionId: m.sessionId,
          reuseTurn: true,
        )
        .catchError((Object _) {});
    unawaited(fut);
    // 让 start 走过 ensureLoaded 的微任务并置起 running；长任务不必等它跑完。
    await Future<void>.delayed(Duration.zero);
    if (run.running) return true;
    return run.error == null && run.pauseReason == null;
  }

  Future<void> start({
    required AiProfile profile,
    String? presetId,
    bool webSearchEnabled = false,
    bool memoryEnabled = false,
    bool modelThinking = true,
    required String text,
    String? sessionId,
    bool reuseTurn = false,
  }) => of(sessionId).start(
    profile: profile,
    presetId: presetId,
    webSearchEnabled: webSearchEnabled,
    memoryEnabled: memoryEnabled,
    modelThinking: modelThinking,
    text: text,
    sessionId: sessionId,
    reuseTurn: reuseTurn,
  );

  /// 中途引导。不给 [sessionId] 时用「当前在跑的那一个」（兼容旧调用）。
  Future<void> steer(String text, {String? sessionId}) {
    final sid =
        sessionId ?? (activeSessions.length == 1 ? activeSessions.first : null);
    return of(sid).steer(text);
  }

  /// 停止。给 [sessionId] 只停那个会话；不给就停掉所有在跑的。
  Future<void> stop({String? sessionId}) async {
    if (sessionId != null) {
      await runOrNull(sessionId)?.stop();
      return;
    }
    for (final r in _runs.values.toList()) {
      if (r.running) await r.stop();
    }
  }

  /// 会话被删 / 被重置时，把它的 run 一起扔掉。
  void forget(String? sessionId) {
    final k = _keyOf(sessionId);
    if (k.isNotEmpty) unawaited(TaskRecovery.instance.forgetSession(k));
    final r = _runs.remove(k);
    if (r == null) return;
    if (r.running) unawaited(r.stop());
    r._disposeSelf();
    notifyListeners();
  }

  // ---------------- 兼容旧读取点（诊断 / 测试） ----------------

  bool get running => busy;
  String? get sessionId {
    final act = activeSessions;
    return act.isEmpty ? null : act.first;
  }

  String get streamText => of(sessionId).streamText;
  String get streamReasoning => of(sessionId).streamReasoning;
  List<RunnerTool> get tools => of(sessionId).tools;
  bool get compacting => of(sessionId).compacting;
  String? get error => of(sessionId).error;
  String? get errorSessionId => of(sessionId).errorSessionId;
  bool get stopped => of(sessionId).stopped;

  @visibleForTesting
  void resetForTest() {
    for (final r in _runs.values.toList()) {
      r.resetForTest();
    }
    _runs.clear();
  }

  /// 测试用：直接把某个会话标成「在跑」，不必真的打网络。
  @visibleForTesting
  AgentRun debugSeedRun(String sid, {bool running = true}) {
    final r = of(sid);
    r.sessionId = sid;
    r.running = running;
    return r;
  }
}
