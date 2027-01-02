/// AI 助手 · 会话历史存储
///
/// 落盘 `<files>/assistant/sessions/<id>.json`，一份会话一个文件（避免单文件
/// 越写越大、也便于单条删除）。内存里维护当前会话。
///
/// 【v1.26.7】消息改成「轮次 + 分支」：一轮 = 一次提问对应的完整消息链，
/// 重新生成会给同一轮再加一个分支，UI 上可以前后切换。见 `session.dart`。
library;

import '../../core/recent_deletes.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import 'context_compactor.dart';
import 'llm_fc.dart';
import 'session.dart';

class SessionStore extends ChangeNotifier {
  SessionStore._();
  static final SessionStore instance = SessionStore._();

  Directory? _dir;
  final List<AssistantSession> _sessions = [];
  AssistantSession? _current;
  bool _loaded = false;
  /// 并发调用就绪入口时共用同一次读盘，避免同一批会话被重复 add 两遍。
  Future<void>? _loading;

  /// 【性能卡 C3】离线测试 / 诊断观测：本次启动 list 到的会话文件数、
  /// 真正读出正文的会话数、`_loadOnce` 执行次数与耗时。生产路径不依赖。
  @visibleForTesting
  int debugSessionFilesListed = 0;
  @visibleForTesting
  int debugSessionFilesRead = 0;
  @visibleForTesting
  int debugLoadOnceCount = 0;
  @visibleForTesting
  Duration debugLoadElapsed = Duration.zero;

  /// 所有会话落盘串行化：并发 append / 分支操作不会交错写同一个 JSON 文件，
  /// 删除会话前也能 await 这条链把在途写排空。
  Future<void> _writeChain = Future<void>.value();

  List<AssistantSession> get sessions => List.unmodifiable(_sessions);
  AssistantSession? get current => _current;
  bool get loaded => _loaded;

  /// 按 id 取会话。
  ///
  /// 【v1.26.4】会话隔离必须的入口：一轮对话在跑的过程中，`current` 会被
  /// 用户切换历史会话改掉。后台那一轮如果继续读 `current`，就会把结果写进
  /// 用户刚切过去的另一个会话里（用户报的「结果出现在另一个历史记录中」）。
  /// 所以凡是「属于某一轮对话」的读写，都按发起时的 sessionId 定位，不碰 `current`。
  AssistantSession? byId(String id) {
    for (final s in _sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// 启动期就绪入口之一：只登记 / 创建会话目录、重置内存态，**不读任何会话正文**。
  ///
  /// 【性能卡 C3】冷启动首帧之前不再 list 目录 + `readAsString` 全部历史会话；
  /// 正文读取推迟到 [ensureLoaded]（进入 AI / 发起一轮对话时才做）。
  Future<void> prepare(Directory baseDir) async {
    final dir = Directory('${baseDir.path}/assistant/sessions');
    if (!await dir.exists()) await dir.create(recursive: true);
    await _writeChain;
    _writeChain = Future<void>.value();
    _dir = dir;
    _sessions.clear();
    _current = null;
    _loaded = false;
    _loading = null;
    _resetDebugCounters();
  }

  /// 统一就绪入口：确保会话正文已从盘上读入；并发调用共用同一次读盘。
  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _loadOnce();
  }

  /// 兼容旧入口：登记目录并确保读入完成后才返回。
  Future<void> load(Directory baseDir) async {
    if (_loaded) return;
    await prepare(baseDir);
    await ensureLoaded();
  }

  Future<void> _loadOnce() async {
    if (_loaded) return;
    final sw = Stopwatch()..start();
    final dir = _dir;
    if (dir == null) {
      // 未经过 prepare（纯内存测试 / 异常路径）：没有目录可读，直接视为已就绪。
      _loaded = true;
      return;
    }
    debugLoadOnceCount++;
    try {
      final entries = await dir.list().toList();
      final files = entries
          .whereType<File>()
          .where((e) => e.path.endsWith('.json'))
          .toList();
      debugSessionFilesListed = files.length;
      // 【批 79】并发读盘：会话一多（几十上百条历史），串行 await 每条
      // readAsString 会把冷启动时间按条数叠加；并发读取后统一再排序。
      final loaded = await Future.wait(
        files.map((e) async {
          try {
            final j = jsonDecode(await e.readAsString());
            debugSessionFilesRead++;
            if (j is Map) {
              return AssistantSession.fromJson(Map<String, dynamic>.from(j));
            }
          } catch (_) {}
          return null;
        }),
      );
      for (final s in loaded) {
        if (s != null) _sessions.add(s);
      }
    } catch (_) {}
    _sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _loaded = true;
    sw.stop();
    debugLoadElapsed = sw.elapsed;
    notifyListeners();
  }

  void _resetDebugCounters() {
    debugSessionFilesListed = 0;
    debugSessionFilesRead = 0;
    debugLoadOnceCount = 0;
    debugLoadElapsed = Duration.zero;
  }

  AssistantSession newSession() {
    final now = DateTime.now().millisecondsSinceEpoch;
    // id 是微秒时间戳（base36），正常交互下不会撞；但一旦撞了，两条会话会
    // 共用同一个落盘文件（`<id>.json`），删一个会连带删另一个、内容也会互
    // 相覆盖 —— 「不同会话相互独立」就破了。撞了就换个后缀，保证唯一。
    var id = AssistantSession.genId();
    var n = 0;
    while (_sessions.any((s) => s.id == id)) {
      id = '${AssistantSession.genId()}_${n++}';
    }
    final s = AssistantSession(
      id: id,
      title: '新对话',
      createdAt: now,
      updatedAt: now,
    );
    _sessions.insert(0, s);
    _current = s;
    notifyListeners();
    return s;
  }

  void select(String id) {
    final i = _sessions.indexWhere((s) => s.id == id);
    if (i >= 0) {
      _current = _sessions[i];
      notifyListeners();
    }
  }

  /// 把一条消息追加到**指定的轮次/分支**（agent 在跑一轮对话时用这个）。
  ///
  /// 【v1.26.7】与 [append] 的区别：`append` 按 role 自己决定「开新轮还是接在当前轮」，
  /// 适合「用户发一句话」这种单条追加；而一轮对话里 agent 会连写多条（user →
  /// assistant.tool_calls → tool → assistant…），必须**固定落在同一轮同一分支**，
  /// 否则「重新生成」时新分支会和旧分支交错。找不到位置就退化成 [append]。
  /// 返回落进去的那条消息；**会话已被删**（或写不进指定位置）时返回 null。
  ///
  /// 返回值不是可有可无的：后台跑着的那一轮如果发现写不进去，就该立刻收工 ——
  /// 继续跑只会烧 token 给一个不存在的地方。
  Future<ChatMessage?> appendToBranch(
    ChatMessage msg, {
    required String sessionId,
    required int turnIndex,
    required int branchIndex,
    bool persist = true,
  }) async {
    final s = byId(sessionId);
    if (s == null) return null;
    if (turnIndex < 0 || turnIndex >= s.turns.length) {
      return append(msg, sessionId: sessionId, persist: persist);
    }
    final turn = s.turns[turnIndex];
    if (branchIndex < 0 || branchIndex >= turn.branches.length) {
      return append(msg, sessionId: sessionId, persist: persist);
    }
    turn.branches[branchIndex].messages.add(msg);
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _sessions.remove(s);
    _sessions.insert(0, s);
    notifyListeners();
    if (persist) await _persist(s);
    return msg;
  }

  /// 追加消息并落盘（会话标题在首条用户消息时自动生成）
  ///
  /// [sessionId] 非空时**只往这条会话里写**（按 id 定位，不看 `current`）——
  /// 这是会话隔离的核心：一轮对话进行中用户切走了，后台那一轮仍然写回
  /// 它自己发起时的会话，不会串到用户当前正在看的另一个会话里。
  /// 找不到该 id（比如用户在对话中途把这条会话删了）时静默丢弃这一次追加，
  /// 宁可少落一条，也绝不把内容挪到别的会话去。
  ///
  /// 【v1.26.7】`role == 'user'` 的消息开新的一轮（新 turn + 新分支）；
  /// 其余消息追加到**最后一轮当前分支**里。
  Future<ChatMessage?> append(
    ChatMessage msg, {
    String? userTextForTitle,
    bool persist = true,
    String? sessionId,
  }) async {
    final AssistantSession? s;
    if (sessionId == null) {
      s = _current ?? newSession();
    } else {
      s = byId(sessionId);
      if (s == null) return null; // 目标会话已被删：不串到别处
    }
    if (msg.role == 'user') {
      s.turns.add(
        SessionTurn(
          branches: [
            TurnBranch(
              messages: [msg],
              createdAt: DateTime.now().millisecondsSinceEpoch,
            ),
          ],
        ),
      );
    } else {
      if (s.turns.isEmpty) {
        // 脏数据兜底：没有轮次就补一个空轮
        s.turns.add(SessionTurn());
      }
      s.turns.last.current.messages.add(msg);
    }
    if (userTextForTitle != null && s.title == '新对话') {
      s.title = AssistantSession.titleOf(userTextForTitle);
    }
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    // 置顶
    _sessions.remove(s);
    _sessions.insert(0, s);
    notifyListeners();
    if (persist) await _persist(s);
    return msg;
  }

  /// 【v1.26.7】给某一轮新建一个分支（「重新生成」用）。
  ///
  /// 新分支会**复制该轮的用户提问**（重新回答同一个问题），并立即切为当前分支。
  /// 返回新分支在 `branches` 里的下标；会话/轮次找不到返回 -1。
  Future<int> newBranch({required String sessionId, int? turnIndex}) async {
    final s = byId(sessionId);
    if (s == null || s.turns.isEmpty) return -1;
    final ti = (turnIndex ?? s.turns.length - 1).clamp(0, s.turns.length - 1);
    final turn = s.turns[ti];
    final userMsg = turn.current.messages
        .where((m) => m.role == 'user')
        .firstOrNull;
    final branch = TurnBranch(
      createdAt: DateTime.now().millisecondsSinceEpoch,
      messages: [if (userMsg != null) ChatMessage.user(userMsg.content)],
    );
    turn.branches.add(branch);
    turn.active = turn.branches.length - 1;
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _persist(s);
    return turn.active;
  }

  /// 【v1.26.7】切换某一轮当前展示的分支。
  Future<void> setActiveBranch({
    required String sessionId,
    required int turnIndex,
    required int branchIndex,
  }) async {
    final s = byId(sessionId);
    if (s == null) return;
    if (turnIndex < 0 || turnIndex >= s.turns.length) return;
    final turn = s.turns[turnIndex];
    if (branchIndex < 0 || branchIndex >= turn.branches.length) return;
    if (turn.active == branchIndex) return;
    turn.active = branchIndex;
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _persist(s);
  }

  /// 【v1.26.7】删掉某一轮。
  ///
  /// 「重新生成」失败后用得到：失败那一轮可能只有用户提问没有回答，
  /// 整轮删掉再重发，上下文里就不会留一条空 assistant。
  Future<void> dropTurn({
    required String sessionId,
    required int turnIndex,
  }) async {
    final s = byId(sessionId);
    if (s == null) return;
    if (turnIndex < 0 || turnIndex >= s.turns.length) return;
    final removed = s.turns.removeAt(turnIndex);
    RecentDeletes.instance.record('对话轮次', () async {
      final session = byId(sessionId);
      if (session == null) throw StateError('请先恢复会话');
      if (!session.turns.contains(removed)) {
        session.turns.insert(turnIndex.clamp(0, session.turns.length), removed);
      }
      notifyListeners();
      await _persist(session);
    });
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _persist(s);
  }

  Future<void> _persist(AssistantSession s) {
    final id = s.id;
    // 入队时同步快照：排队期间会话对象可能继续被改，编码必须基于本次调用时的状态。
    final map = s.toJson();
    final big = _serializedChars(s) >= 180000;
    final task = _writeChain.then((_) async {
      // 排队期间会话可能已被删除：此时不再落盘，避免「删除后在途写把文件重建」。
      if (!_sessions.any((e) => e.id == id)) return;
      try {
        final file = File('${_dir!.path}/$id.json');
        // 【批 80】长对话（含多轮 12k 字工具结果）JSON 编码量可达数百 KB；
        // 小会话直接同步编码省掉 isolate 启动开销，大会话把 jsonEncode 挪到
        // 后台 isolate，避免每追加一条消息就卡 UI 一帧（测试/受限环境失败回退）。
        String text;
        if (big) {
          try {
            text = await Isolate.run(() => jsonEncode(map));
          } catch (_) {
            text = jsonEncode(map);
          }
        } else {
          text = jsonEncode(map);
        }
        // 原子写（临时文件 + rename）：写一半被杀也不会留下截断的会话 JSON。
        await atomicWriteString(file, text);
      } catch (_) {}
    });
    _writeChain = task.catchError((Object _) {});
    return task;
  }

  static int _serializedChars(AssistantSession s) {
    var n = 0;
    for (final t in s.turns) {
      for (final b in t.branches) {
        for (final m in b.messages) {
          n += m.content.length + m.reasoning.length;
          for (final c in m.toolCalls) {
            n += c.name.length + c.arguments.length;
          }
          if (n >= 180000) return n;
        }
      }
    }
    return n;
  }

  Future<void> deleteSession(String id) async {
    final removed = byId(id);
    if (removed == null) return;
    final index = _sessions.indexOf(removed);
    _sessions.remove(removed);
    if (_current?.id == id) _current = null;
    // 先把界面状态通知出去：摘要清理只是附带动作，失败也不能让会话
    // 在列表里删不掉。
    notifyListeners();
    // 摘要跟着会话走：会话没了，摘要留着就是纯垃圾（还会被同名新会话误用）。
    final summary = await ContextSummaryStore.instance.get(id);
    try {
      await ContextSummaryStore.instance.drop(id);
    } catch (_) {}
    // 先排空已入队的落盘：_persist 执行时会发现会话已不在列表而跳过；
    // 若某条写已经在跑，等它结束后再删文件，避免在途写把删掉的文件重建。
    await _writeChain;
    try {
      final f = File('${_dir!.path}/$id.json');
      if (await f.exists()) await f.delete();
    } catch (_) {}
    RecentDeletes.instance.record('AI 会话', () async {
      if (byId(id) != null && byId(id) != removed) throw StateError('会话已存在');
      if (byId(id) == null) _sessions.insert(index.clamp(0, _sessions.length), removed);
      _current ??= removed;
      if (summary != null) await ContextSummaryStore.instance.put(id, summary);
      notifyListeners();
      await _persist(removed);
    });
  }

  /// 测试隔离：清空内存状态、等在途写盘结束、回到未加载状态。
  @visibleForTesting
  Future<void> resetForTest() async {
    await _writeChain;
    _writeChain = Future<void>.value();
    _sessions.clear();
    _current = null;
    _dir = null;
    _loaded = false;
    _loading = null;
    _resetDebugCounters();
  }

  Future<void> clearCurrentMessages() async {
    final s = _current;
    if (s == null) return;
    // 清空历史 = 摘要所依据的内容不存在了，顺手丢掉。
    final summary = await ContextSummaryStore.instance.get(s.id);
    final old = List.of(s.turns);
    final title = s.title;
    await ContextSummaryStore.instance.drop(s.id);
    s.turns.clear();
    if (old.isNotEmpty) {
      RecentDeletes.instance.record('AI 会话内容', () async {
        if (byId(s.id) != s) throw StateError('请先恢复会话');
        if (s.turns.isEmpty) s.title = title;
        s.turns.insertAll(0, old.where((turn) => !s.turns.contains(turn)).toList());
        if (summary != null && s.turns.length == old.length) {
          await ContextSummaryStore.instance.put(s.id, summary);
        }
        notifyListeners();
        await _persist(s);
      });
    }
    s.title = '新对话';
    s.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _persist(s);
  }

  // ---------------- 导入 / 导出（v1.26.7） ----------------

  /// 导出一条会话为可移植的 Map（给 ZIP 打包用）。
  Map<String, dynamic> exportSession(AssistantSession s) => s.toJson();

  /// 从导入的 Map 落一条会话。
  ///
  /// [renameIfConflict] 为 true 时，id 撞了就换个新 id（保留内容），
  /// 这样重复导入同一份包不会覆盖掉用户现有会话。
  Future<AssistantSession?> importSession(
    Map<String, dynamic> j, {
    bool renameIfConflict = true,
  }) async {
    var s = AssistantSession.fromJson(Map<String, dynamic>.from(j));
    if (s.id.isEmpty) return null;
    if (s.turns.isEmpty) return null;
    var id = s.id;
    if (renameIfConflict && _sessions.any((e) => e.id == id)) {
      id = AssistantSession.genId();
      var n = 0;
      while (_sessions.any((e) => e.id == id)) {
        id = '${AssistantSession.genId()}_${n++}';
      }
      s = AssistantSession(
        id: id,
        title: s.title,
        turns: s.turns,
        createdAt: s.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
    }
    _sessions.insert(0, s);
    _current = s;
    notifyListeners();
    await _persist(s);
    return s;
  }
}
