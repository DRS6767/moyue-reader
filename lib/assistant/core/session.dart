/// AI 助手 · 会话模型
///
/// 【v1.26.7】改为「轮次 + 分支」结构，支持消息分支切换（借鉴 deepseek-ai/chat-demo）：
///
/// ```
/// AssistantSession
///   └─ turns: [SessionTurn]          // 一轮 = 用户发一句话 → 助手（可能多次工具调用）答完
///        └─ branches: [TurnBranch]   // 同一轮的多个候选版本（重新生成一次就多一个）
///             └─ messages: [...]    // 这一版完整的消息链（user + assistant.tool_calls + tool + assistant）
///        active: 2                   // 当前展示第几版
/// ```
///
/// 为什么不是「每条消息各自有兄弟」：本轮对话是「一句话 → 一串工具调用 → 一段回答」，
/// 单独切一条消息会和上下文对不上；按「轮」切才是一个完整、自洽的候选答案。
///
/// 对上层保持兼容：`messages` 仍是**扁平只读列表**（所有轮次当前分支拼起来），
/// 所以 `AssistantAgent._buildMessages` 和对话页渲染代码不用改语义。
library;

import '../core/llm_fc.dart';
import '../core/versioned_list.dart';

final RegExp _kTitleWsRe = RegExp(r'\s+');

/// 一轮对话里的一个候选版本
class TurnBranch {
  /// 这一版完整的消息链（第一条通常是 user；重新生成的版本也保留同一条 user）。
  ///
  /// 它是 [VersionedList]：增、删、改下标都会让 [revision] 前进。
  List<ChatMessage> get messages => _messages;
  final VersionedList<ChatMessage> _messages;

  /// 生成这一版的时间（毫秒）。0 = 旧数据迁移出来的，没有记录。
  final int createdAt;

  /// 内容版本（性能卡 B4）：[messages] 每变一次加一。
  ///
  /// 对话页按它判断「这一轮的历史描述还能不能沿用」。只看条数不够：原地
  /// 替换一条、回填一条工具结果，条数都可能不变。
  int get revision => _messages.revision;

  TurnBranch({List<ChatMessage>? messages, this.createdAt = 0})
    : _messages = VersionedList(messages ?? <ChatMessage>[]);

  Map<String, dynamic> toJson() => {
    'created_at': createdAt,
    'messages': [for (final m in messages) m.toStorageJson()],
  };

  factory TurnBranch.fromJson(Map<String, dynamic> j) => TurnBranch(
    createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
    messages: [
      for (final m in (j['messages'] as List? ?? const []))
        if (m is Map) ChatMessage.fromStorageJson(Map<String, dynamic>.from(m)),
    ],
  );
}

/// 一轮对话（可含多个分支）
class SessionTurn {
  /// 这一轮的候选版本。它是 [VersionedList]：增、删都会让 [revision] 前进。
  List<TurnBranch> get branches => _branches;
  final VersionedList<TurnBranch> _branches;

  int _active = 0;
  int _activeRev = 0;

  SessionTurn({List<TurnBranch>? branches, int active = 0})
    : _branches = VersionedList(
        branches == null || branches.isEmpty
            ? <TurnBranch>[TurnBranch()]
            : branches,
      ) {
    this.active = active;
  }

  /// 当前展示第几版。
  int get active => _active;
  set active(int value) {
    if (value == _active) return;
    _active = value;
    _activeRev++;
  }

  /// 结构版本（性能卡 B4）：分支增减、切换当前分支、任一分支的消息变化
  /// 之后都会变。几路计数只增不减，加起来仍然只增不减、一变就变。
  int get revision {
    var r = _branches.revision + _activeRev;
    for (final b in _branches) {
      r += b.revision;
    }
    return r;
  }

  TurnBranch get current => branches[active.clamp(0, branches.length - 1)];

  /// 这一轮属于哪个用户提问（用于「重新生成」时复用原话）。
  String get userText {
    for (final b in branches) {
      for (final m in b.messages) {
        if (m.role == 'user' && m.content.trim().isNotEmpty) {
          return m.content.trim();
        }
      }
    }
    return '';
  }

  /// 这一轮是否已经有模型回复（有 assistant 文本或工具调用）。
  bool get hasReply => branches.any(
    (b) => b.messages.any(
      (m) =>
          m.role == 'assistant' &&
          (m.content.trim().isNotEmpty || m.toolCalls.isNotEmpty),
    ),
  );

  Map<String, dynamic> toJson() => {
    'active': active,
    'branches': [for (final b in branches) b.toJson()],
  };

  factory SessionTurn.fromJson(Map<String, dynamic> j) => SessionTurn(
    active: (j['active'] as num?)?.toInt() ?? 0,
    branches: [
      for (final b in (j['branches'] as List? ?? const []))
        if (b is Map) TurnBranch.fromJson(Map<String, dynamic>.from(b)),
    ],
  );
}

class AssistantSession {
  final String id;
  String title;
  final List<SessionTurn> turns;
  final int createdAt;
  int updatedAt;

  AssistantSession({
    required this.id,
    required this.title,
    List<SessionTurn>? turns,
    required this.createdAt,
    required this.updatedAt,
  }) : turns = turns ?? [];

  /// 扁平消息视图（所有轮次当前分支拼起来）。
  ///
  /// 保持旧语义：agent 组上下文、对话页统计条数、迁移工具都还能按「一条条消息」用。
  List<ChatMessage> get messages => [
    for (final t in turns) ...t.current.messages,
  ];

  /// 从第一条用户消息截取标题
  static String titleOf(String userText) {
    final t = userText.replaceAll(_kTitleWsRe, ' ').trim();
    if (t.isEmpty) return '新对话';
    return t.length <= 18 ? t : '${t.substring(0, 18)}…';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'created_at': createdAt,
    'updated_at': updatedAt,
    // 【批 79】只写 turns。旧版曾额外写一份扁平 messages 快照（同一批消息
    // 序列化两遍），长对话带工具结果时整份会话体积/落盘耗时直接翻倍；读取
    // 侧仍兼容只有 messages 的老文件（见 fromJson）。
    'turns': [for (final t in turns) t.toJson()],
  };

  factory AssistantSession.fromJson(Map<String, dynamic> j) {
    final rawTurns = j['turns'];
    if (rawTurns is List && rawTurns.isNotEmpty) {
      return AssistantSession(
        id: j['id']?.toString() ?? '',
        title: j['title']?.toString() ?? '新对话',
        createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
        updatedAt: (j['updated_at'] as num?)?.toInt() ?? 0,
        turns: [
          for (final t in rawTurns)
            if (t is Map) SessionTurn.fromJson(Map<String, dynamic>.from(t)),
        ],
      );
    }
    // ---- 旧数据迁移：把扁平消息按 user 消息切成一轮一轮 ----
    final flat = <ChatMessage>[
      for (final m in (j['messages'] as List? ?? const []))
        if (m is Map) ChatMessage.fromStorageJson(Map<String, dynamic>.from(m)),
    ];
    final turns = <SessionTurn>[];
    for (final m in flat) {
      if (m.role == 'user' || turns.isEmpty) {
        // 每遇到一条 user 就开一轮；第一条若不是 user（脏数据）也塞进第一轮
        turns.add(
          SessionTurn(
            branches: [
              TurnBranch(messages: [m]),
            ],
          ),
        );
      } else {
        turns.last.current.messages.add(m);
      }
    }
    return AssistantSession(
      id: j['id']?.toString() ?? '',
      title: j['title']?.toString() ?? '新对话',
      createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
      updatedAt: (j['updated_at'] as num?)?.toInt() ?? 0,
      turns: turns,
    );
  }

  static String genId() =>
      's_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
}
