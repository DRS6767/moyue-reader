/// 对话历史的「轻量描述」（性能卡 B4）。
///
/// 对话页原来每次重建都把全部轮次、分支、工具结果从头走一遍，再提前构造好
/// 每一行。这里把「哪一轮有几行、每一行对应哪条消息、本轮最终回答是哪一条」
/// 按轮次记下来；下次重建时用 `SessionTurn.revision` 逐轮核对，没变的轮次
/// 直接沿用，只有动过的那一轮重新描述。
///
/// 界面拿到描述后只为**进了视口的行**构造组件。这里不碰任何组件。
library;

import 'package:flutter/foundation.dart';

import '../core/llm_fc.dart';
import '../core/session.dart';

/// 列表里一个历史子项指向哪里。
///
/// 带上会话 id 和当前分支：它同时是这一行的 Key，切会话、切分支之后
/// 旧行不会被误当成同一行。
@immutable
class ChatHistorySlot {
  const ChatHistorySlot(
    this.sessionId,
    this.turn,
    this.active, [
    this.message = branchBar,
  ]);

  /// [message] 取这个值表示「这一轮的分支切换条」而不是一条消息。
  static const int branchBar = -1;

  final String sessionId;

  /// 轮次下标。
  final int turn;

  /// 描述这一轮时展示的是第几版分支。
  final int active;

  /// 当前分支里的消息下标；[branchBar] 表示这一轮顶上的「‹ 2/3 ›」。
  final int message;

  bool get isBranchBar => message == branchBar;

  /// 气泡上长按菜单 / `PersistScope` 用的消息身份，口径与原来一致。
  String get persistId => '$sessionId:$turn:$message';

  @override
  bool operator ==(Object other) =>
      other is ChatHistorySlot &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.active == active &&
      other.message == message;

  @override
  int get hashCode => Object.hash(sessionId, turn, active, message);

  @override
  String toString() =>
      'ChatHistorySlot($sessionId#$turn/$active/${isBranchBar ? 'bar' : message})';
}

/// 一轮的描述。记下描述时的版本，下次核对用。
@immutable
class ChatTurnEntry {
  ChatTurnEntry(this.turn, this.active) : branch = turn.current {
    var answer = -1;
    final msgs = branch.messages;
    for (var k = 0; k < msgs.length; k++) {
      final m = msgs[k];
      switch (m.role) {
        case 'user':
          if (_hasText(m.content)) visible.add(k);
        case 'assistant':
          // 只有工具调用、没有正文的 assistant 不占一行
          if (_hasText(m.content)) {
            visible.add(k);
            answer = k;
          }
        case 'tool':
          visible.add(k);
      }
    }
    answerIdx = answer;
    count = msgs.length;
    last = msgs.isEmpty ? null : msgs.last;
    revision = turn.revision;
    branchRevision = branch.revision;
  }

  /// 消息正文是不是「画得出来」。与原来 `_renderMessages` 的取舍逐条一致。
  static bool _hasText(String s) => s.trim().isNotEmpty;

  final SessionTurn turn;
  final TurnBranch branch;

  /// 描述这一轮时展示的是第几版分支。
  final int active;
  late final int revision;
  late final int branchRevision;
  late final int count;
  late final ChatMessage? last;

  /// 本轮「最终回答」= 最后一条有正文的 assistant 消息；没有则 -1。
  late final int answerIdx;

  /// 会占一行的消息下标。
  final List<int> visible = <int>[];

  bool get hasBranchBar => turn.branches.length > 1;

  int get childCount => visible.length + (hasBranchBar ? 1 : 0);

  /// 这一轮的描述还能不能用。
  bool matches(SessionTurn t) =>
      identical(turn, t) &&
      revision == t.revision &&
      identical(branch, t.current) &&
      branchRevision == t.current.revision &&
      count == t.current.messages.length &&
      identical(last, t.current.messages.isEmpty ? null : t.current.messages.last);
}

class ChatHistoryPlan {
  String? _sessionId;
  List<ChatTurnEntry?> _entries = <ChatTurnEntry?>[];
  List<int> _starts = <int>[0];

  /// 仅测试用：整段重算（首次、换会话）的次数。
  int debugFullWalks = 0;

  /// 仅测试用：累计重新描述了几轮。
  int debugTurns = 0;

  String? get sessionId => _sessionId;

  /// 历史一共占几个列表子项（不含横幅和尾部）。
  int get childCount => _starts.last;

  /// 第 [ti] 轮的描述。调用前必须 [sync] 过。
  ChatTurnEntry entry(int ti) => _entries[ti]!;

  /// 与会话对齐：逐轮核对版本，只重新描述动过的轮次。
  void sync(AssistantSession? s) {
    if (s == null || s.id != _sessionId) {
      _sessionId = s?.id;
      _entries = <ChatTurnEntry?>[];
      _starts = <int>[0];
      if (s == null) return;
    }
    final turns = s.turns;
    final entries = _entries;
    var changed = false;
    if (entries.length != turns.length) {
      changed = true;
      while (entries.length > turns.length) {
        entries.removeLast();
      }
      while (entries.length < turns.length) {
        entries.add(null);
      }
    }
    var redescribed = 0;
    for (var ti = 0; ti < turns.length; ti++) {
      final t = turns[ti];
      final e = entries[ti];
      if (e != null && e.matches(t)) continue;
      entries[ti] = ChatTurnEntry(t, t.active);
      redescribed++;
    }
    if (redescribed > 0) {
      debugTurns += redescribed;
      if (redescribed == turns.length) debugFullWalks++;
      changed = true;
    }
    if (!changed) return;
    // 重新排前缀和（新建而不扩容：Dart 3 不给非空列表用 length= 加长）。
    final starts = <int>[];
    var acc = 0;
    for (var ti = 0; ti < turns.length; ti++) {
      starts.add(acc);
      acc += entries[ti]!.childCount;
    }
    starts.add(acc);
    _starts = starts;
  }

  /// 第 [child] 个历史子项指向哪条消息。
  ChatHistorySlot slotAt(int child) {
    final starts = _starts;
    // 二分找轮次：起点单调不减，取最后一个「起点不大于 child」的轮次。
    var lo = 0;
    var hi = starts.length - 2;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= child) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final e = _entries[lo]!;
    var j = child - starts[lo];
    if (e.hasBranchBar) {
      if (j == 0) return ChatHistorySlot(_sessionId!, lo, e.active);
      j--;
    }
    return ChatHistorySlot(_sessionId!, lo, e.active, e.visible[j]);
  }

  /// [slotAt] 的逆运算：这个位置现在是第几个子项。
  ///
  /// 轮次已经不在了（被删）或切到了别的分支时返回 null —— 这个位置的旧行
  /// 不该再被当成同一行。
  int? childIndexOf(ChatHistorySlot slot) {
    if (slot.sessionId != _sessionId) return null;
    final ti = slot.turn;
    if (ti < 0 || ti >= _entries.length) return null;
    final e = _entries[ti];
    if (e == null || e.active != slot.active) return null;
    var index = _starts[ti];
    if (slot.isBranchBar) return e.hasBranchBar ? index : null;
    if (e.hasBranchBar) index++;
    final k = e.visible.indexOf(slot.message);
    return k < 0 ? null : index + k;
  }
}
