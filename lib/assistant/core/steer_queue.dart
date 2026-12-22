/// AI 助手 · 暂存引导队列（只排队，不自动发）
///
/// 【v1.26.92 行为变更】队列里的东西**永远不会自己发出去**。
///
/// 之前是「倒计时走完 → 等当前这一轮结束 → 自动作为下一轮发出」。用户实测
/// 反馈两件事：
///   1. 他只是想把这句话先记下来，几秒后屏幕上突然多出一轮回答，像被抢了键盘；
///   2. 倒计时和「本轮结束」谁先到都不确定，于是发出时刻不可预测（模型想得久，
///      话就压着；模型答得快，话就当着用户还在读上一段时插进去）。
/// 现在统一成：**排队 = 单纯存着**，发不发、什么时候发，只由用户按 ▲ 决定。
///
/// 一个例外留在 [inject]：它只在用户**明确按下发送键、而且当前这一轮正在跑**
/// 时被调用吗？不是 —— 那条路现在也改成入队了（见 `chat_page._send`）。
/// [inject] 只留给「一键把队列里的某条立刻塞进当前轮」这种显式动作，实际由
/// [sendNow] 在「当前会话还在跑」时调用。它仍然保留，是因为「现在就说」和
/// 「存着」是两种真实需求，只是入口必须是用户的手，不是计时器。
///
/// 这一层不碰 UI：它只维护队列与派发。UI（`steer_queue_bar.dart`）是观察者。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config/profile_store.dart';
import '../config/ui_prefs.dart';
import '../../core/bus.dart' show toast;
import 'agent_runner.dart';
import 'session_store.dart';

/// 「已插入当前轮」这条回执自己停留多久（秒）。
///
/// 它不是倒计时，是回执：告诉用户「这句话已经进到正在跑的这一轮里了」。
/// 4 秒足够看见，又不至于一直占着引导条。
const int kInjectedTtlSeconds = 4;

enum SteerState {
  /// 排队中：只在引导条上待着，等用户按 ▲。
  pending,

  /// 已经插入当前这一轮（就等它被模型吸收，不再有后续动作）。
  injected,
}

class SteerItem {
  SteerItem({
    required this.id,
    required this.text,
    this.secondsLeft = 0,
    required this.sessionId,
    this.state = SteerState.pending,
    this.presetId,
    this.webSearch = false,
    this.think = true,
  });

  final String id;
  String text;

  /// **只对「已插入」有意义**：回执还剩几秒消失。
  ///
  /// 排队中的条目恒为 0，没有任何计时语义 —— 这正是本轮改动要保证的事：
  /// 队列里的话不会因为「时间到了」被发出去。
  int secondsLeft;

  SteerState state;

  /// 这条属于哪个会话。发的时候还在这个会话里才发 —— 用户切走了就别
  /// 把话塞进另一个对话（与 v1.26.4 / v1.26.28 修的是同一类串会话问题）。
  final String? sessionId;

  /// 入队那一刻的写作专家与联网开关：排队期间用户又改了这些，不该影响
  /// 已经排好队的那一条。
  final String? presetId;
  final bool webSearch;

  /// 【v1.30.4】入队那一刻的「模型思考」开关。与 [webSearch] 同理：
  /// 排队期间用户又拨了开关，不该改掉已经排好队的那一条。
  final bool think;

  bool get isPending => state == SteerState.pending;

  /// 引导条上显示的状态字。
  String get stateLabel => isPending ? '待发送' : '已插入';
}

/// 把一条引导真正交出去。默认实现走 [AgentRunner]；
/// 测试里换成假的，就能把「点发送 → 提交 → 下一条」这条链完整跑一遍。
typedef SteerDispatcher = Future<void> Function(SteerItem item);

class SteerQueue extends ChangeNotifier {
  SteerQueue._();
  static final SteerQueue instance = SteerQueue._();

  static final List<SteerItem> _items = <SteerItem>[];
  static int _seq = 0;
  static Timer? _ticker;

  /// 只有测试会替换它。
  static SteerDispatcher dispatcher = _defaultDispatch;

  /// 快照：UI 每次拿到的都是新列表，不会在遍历中被改。
  List<SteerItem> get items => List<SteerItem>.unmodifiable(_items);

  int get pendingCount => _items.where((e) => e.isPending).length;

  bool get isEmpty => _items.isEmpty;

  /// 暂存一条（不发送）。返回 null 表示空文本被忽略。
  SteerItem? enqueue(
    String text, {
    String? sessionId,
    String? presetId,
    bool webSearch = false,
    bool think = true,
  }) {
    final t = text.trim();
    if (t.isEmpty) return null;
    final item = SteerItem(
      id: 's${_seq++}',
      text: t,
      sessionId: sessionId ?? SessionStore.instance.current?.id,
      presetId: presetId,
      webSearch: webSearch,
      think: think,
    );
    _items.add(item);
    notifyListeners();
    return item;
  }

  /// 显式「现在就说」：把这句话注入**当前正在跑的这一轮**。
  ///
  /// 返回 false 表示这个会话根本没在跑 —— 调用方该走正常的「发送」。
  Future<bool> inject(String text) async {
    final t = text.trim();
    if (t.isEmpty) return false;
    final runner = AgentRunner.instance;
    // 【性能卡 C3】懒加载兜底：取当前会话前确保会话正文已读入。
    await SessionStore.instance.ensureLoaded();
    final sid = SessionStore.instance.current?.id;
    if (!runner.runsFor(sid)) return false;
    await runner.steer(t, sessionId: sid);
    _items.add(
      SteerItem(
        id: 's${_seq++}',
        text: t,
        secondsLeft: kInjectedTtlSeconds,
        sessionId: sid,
        state: SteerState.injected,
      ),
    );
    _ensureTicker();
    notifyListeners();
    return true;
  }

  void remove(String id) {
    final before = _items.length;
    _items.removeWhere((e) => e.id == id);
    if (_items.length != before) {
      notifyListeners();
      if (!_items.any((e) => e.state == SteerState.injected)) _stopTicker();
    }
  }

  /// 改词。**不动任何计时**（排队中的条目本来就没有计时）。
  void edit(String id, String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    final i = _items.indexWhere((e) => e.id == id);
    if (i < 0) return;
    _items[i].text = t;
    notifyListeners();
  }

  /// 拖动排序。
  ///
  /// 用的是 Flutter 3.41 的 `onReorderItem` 语义：`newIndex` 已经按「先摘掉
  /// 再插入」校正过，这里不能再自作聪明减一（老 `onReorder` 才需要减）。
  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _items.length) return;
    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= _items.length) target = _items.length - 1;
    if (target == oldIndex) return;
    final it = _items.removeAt(oldIndex);
    _items.insert(target, it);
    notifyListeners();
  }

  /// 用户按 ▲：手动发出这一条。
  ///
  /// · 这个会话还在跑 → 立刻插入当前轮（他要的是「现在就说」）；
  /// · 已经空闲 → 作为下一轮的提问发出去。
  ///
  /// 两种都是**用户主动按的**，没有第三种「到点了自己发」。
  Future<void> sendNow(String id) async {
    final i = _items.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final it = _items[i];
    if (it.state == SteerState.injected) return;
    // 【性能卡 C3】懒加载兜底：回退取当前会话前确保会话正文已读入。
    await SessionStore.instance.ensureLoaded();
    final sid = it.sessionId ?? SessionStore.instance.current?.id;
    if (AgentRunner.instance.runsFor(sid)) {
      await AgentRunner.instance.steer(it.text, sessionId: sid);
      it.state = SteerState.injected;
      it.secondsLeft = kInjectedTtlSeconds;
      _ensureTicker();
      notifyListeners();
      return;
    }
    _items.removeAt(i);
    notifyListeners();
    try {
      await dispatcher(it);
    } catch (_) {
      // 派发失败（接口挂了 / 会话没了）就把这条**放回原位置**，别吞掉：
      // 用户明明按了发送，气泡却消失、又没有回答，是最难受的一种失败。
      // 放回后他再按一次就能重试。这里不弹 toast —— 队列层不该依赖 UI 环境
      // （后台/测试里都没有 WidgetsBinding），气泡还在本身就是最直接的反馈。
      if (!_items.any((e) => e.id == it.id)) {
        _items.insert(i.clamp(0, _items.length), it);
        notifyListeners();
      }
    }
  }

  /// 清空（测试用；也用于「删掉整个 assistant 目录」这类重置）。
  void clear() {
    _items.clear();
    _stopTicker();
    notifyListeners();
  }

  // ---------------- 计时（只剩「已插入」的回执） ----------------

  static void _ensureTicker() {
    _ticker ??= Timer.periodic(
      const Duration(seconds: 1),
      (_) => instance.tick(),
    );
  }

  static void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  /// 走一秒。**只处理「已插入」回执的消失**，待发送的条目一动不动。
  ///
  /// 这里曾经是 `secondsLeft` 递减到 0 就 `_pump()` —— 也就是「几秒后自动发」
  /// 的来源。现在刻意留空：队列里的话发不发只由 [sendNow] 决定。
  void tick() {
    final receipts = _items
        .where((e) => e.state == SteerState.injected && e.secondsLeft > 0)
        .toList();
    if (receipts.isEmpty) {
      _stopTicker();
      return;
    }
    for (final it in receipts) {
      it.secondsLeft--;
    }
    _items.removeWhere(
      (e) => e.state == SteerState.injected && e.secondsLeft <= 0,
    );
    notifyListeners();
    if (!_items.any((e) => e.state == SteerState.injected)) _stopTicker();
  }

  /// 默认派发：把这条当作**新一轮提问**交给运行器。
  static Future<void> _defaultDispatch(SteerItem item) async {
    final store = SessionStore.instance;
    // 【性能卡 C3】懒加载兜底：派发前确保会话正文已读入。
    await store.ensureLoaded();
    final sid = item.sessionId ?? store.current?.id;
    if (sid == null) {
      toast('待发引导没有发出：当前没有可用的会话');
      throw StateError('待发引导没有可用会话');
    }
    if (store.byId(sid) == null) {
      // 会话已经被删了：这条没有落处，明说一句，别静默吞掉。
      toast('待发引导没有发出：那个会话已经不在了');
      throw StateError('待发引导的会话不存在');
    }
    final p = ProfileStore.instance.active;
    if (p == null || !p.usable) {
      toast('待发引导没有发出：先去配置一个可用的接口');
      throw StateError('待发引导没有可用接口');
    }
    final runner = AgentRunner.instance;
    if (runner.runsFor(sid)) {
      // 按钮按下那一刻刚好又在跑：退回「插入当前轮」，别开第二轮抢同一分支。
      await runner.steer(item.text, sessionId: sid);
      return;
    }
    await runner.start(
      profile: p,
      presetId: item.presetId,
      webSearchEnabled: item.webSearch,
      memoryEnabled: AssistantPrefs.instance.memoryEnabled,
      modelThinking: item.think,
      text: item.text,
      sessionId: sid,
    );
  }

  // ---------------- 测试辅助 ----------------

  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _seq = 0;
    _stopTicker();
    dispatcher = _defaultDispatch;
  }
}
