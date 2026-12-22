/// 写作模块 · 数据模型（纯 Dart，无 Flutter 依赖，可单测）
///
/// 【和书架 `Book` 的区别】
/// 书架上的 `Book` 是**读**的书（抓来的 / 导入的，正文只读不改）；
/// 这里的 `Work` 是**写**的作品 —— 用户自己写的、或 AI 帮他写的。
/// 两者不共用表，免得「AI 改稿」的写权限波及到书架上那几百本抓来的书。
///
/// 【一个作品 = 一章一个文件的目录】
/// `files/writing/<workId>/work.json` 存作品元信息，
/// `files/writing/<workId>/<chapterId>.json` 一章一个文件。
/// 一章一个文件的好处：写第 20 章不会重写前 19 章，也不会因为一章超大
/// （十几万字）把整本的 json 撑到几十 MB、每次保存都卡一下。
///
/// 【为什么不只存正文】
/// 长篇网文的难点从来不是「写不出字」，是「写到第 80 章还记得第 3 章埋的
/// 伏笔、还记得主角的左腿是断的」。所以每章除了 `body` 还有两件东西：
///   · `card` —— 本章**开写之前**的计划（这一章要发生什么、要带哪些上下文）；
///   · `handoff` —— 本章**写完之后**留给下一章的接续包（摘要 / 必须延续的
///     事实 / 下一章的约束 / 没收回的伏笔）。
/// 写下一章时只把「上一章的 handoff + 本章的 card」喂给模型，不塞整本，
/// 才可能在第 200 章还保持稳定。
library;

import 'dart:convert';

/// 作品类型。短篇一次写完，长篇一章一章写。
enum WorkType {
  short('short', '短篇'),
  long('long', '长篇');

  const WorkType(this.wire, this.label);

  /// 落盘用的字符串（改了这个会影响已存文件，别动）。
  final String wire;

  /// 给用户看的中文名。
  final String label;

  static WorkType fromWire(Object? v) {
    final s = v?.toString() ?? '';
    for (final t in WorkType.values) {
      if (t.wire == s || t.name == s || t.label == s) return t;
    }
    // 缺省当短篇：老文件 / 手改坏了也不至于打不开。
    return WorkType.short;
  }
}

/// 作品状态。
enum WorkStatus {
  editing('editing', '连载中'),
  completed('completed', '已完结');

  const WorkStatus(this.wire, this.label);

  final String wire;
  final String label;

  static WorkStatus fromWire(Object? v) {
    final s = v?.toString() ?? '';
    for (final t in WorkStatus.values) {
      if (t.wire == s || t.name == s || t.label == s) return t;
    }
    return WorkStatus.editing;
  }
}

/// 一本书的「作品」（写的，不是读的）。
class Work {
  Work({
    required this.id,
    required this.title,
    this.genre = '',
    this.type = WorkType.long,
    this.status = WorkStatus.editing,
    this.plannedChapterCount = 0,
    this.synopsis = '',
    this.worldContext = '',
    this.revision = 1,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now();

  final String id;

  String title;

  /// 题材（「都市异能」「玄幻」…）。给 AI 定语气用，不做校验。
  String genre;

  WorkType type;

  WorkStatus status;

  /// **规划**几章 —— 用户说的「能设置几章」就落在这里。
  ///
  /// 注意它是「规划数」，不是「要一次性生成 N 章」：真正出章仍是一章一章
  /// 建 + 写，AI 在铺大纲时参考这个数决定分卷与节奏。0 = 还没定。
  int plannedChapterCount;

  /// 简介 / 一句话梗概。
  String synopsis;

  /// 世界观与风格设定（固定的那块上下文）。
  ///
  /// 和章卡不同，它跨章不变：力量体系、时代背景、叙事人称、文风要求。
  /// 每次写章都会带上它（但会截断，见 [writingContextBudget]）。
  String worldContext;

  /// 乐观锁版本号。每次落盘 +1；写回时版本不对就拒（见 StaleRevisionException）。
  int revision;

  final DateTime createdAt;
  DateTime updatedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'genre': genre,
    'type': type.wire,
    'status': status.wire,
    'planned_chapter_count': plannedChapterCount,
    'synopsis': synopsis,
    'world_context': worldContext,
    'revision': revision,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory Work.fromJson(Map<String, dynamic> j) => Work(
    id: j['id']?.toString() ?? '',
    title: j['title']?.toString() ?? '未命名',
    genre: j['genre']?.toString() ?? '',
    type: WorkType.fromWire(j['type']),
    status: WorkStatus.fromWire(j['status']),
    plannedChapterCount: (j['planned_chapter_count'] as num?)?.toInt() ?? 0,
    synopsis: j['synopsis']?.toString() ?? '',
    worldContext: j['world_context']?.toString() ?? '',
    revision: (j['revision'] as num?)?.toInt() ?? 1,
    createdAt: _parseTime(j['created_at']),
    updatedAt: _parseTime(j['updated_at']),
  );

  /// 写盘前调一次：版本 +1、更新时间刷新。**不改内容**。
  void bumpRevision() {
    revision += 1;
    updatedAt = DateTime.now();
  }

  Work copyWith({String? title, int? plannedChapterCount}) => Work(
    id: id,
    title: title ?? this.title,
    genre: genre,
    type: type,
    status: status,
    plannedChapterCount: plannedChapterCount ?? this.plannedChapterCount,
    synopsis: synopsis,
    worldContext: worldContext,
    revision: revision,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

/// 一章。
class Chapter {
  Chapter({
    required this.id,
    required this.workId,
    required this.title,
    this.order = 0,
    this.body = '',
    this.card = '',
    this.characterState = '',
    this.handoff = '',
    this.wordCountRequirement = 0,
    this.revision = 1,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  final String id;
  final String workId;

  String title;

  /// 章序（0 起）。拖动重排就改它，写完统一落盘。
  int order;

  /// 正文**整篇**一个字符串。
  ///
  /// deepwrite 的实证：`Section.body` 指向一个 .md，整篇一个字符串。
  /// 段落是**展示层**的概念（按空行切块），不是存储层 —— 存成段落数组
  /// 反而会让「AI 改一段」变成「重建整个数组」，容易丢字节。
  String body;

  /// 章卡：本章要写什么 + 本章要用的上下文（「写作上下文」小节）。
  ///
  /// 它是**开写之前**的计划，不是总结。开写时喂给模型，写完仍留着，
  /// 后面回头追「这一章原本想写什么」也靠它。
  String card;

  /// 本章结尾时的人物状态快照（可空）。谁在哪、伤成什么样、手里有什么。
  String characterState;

  /// 接续包：**给下一章**用的 JSON 字符串。
  ///
  /// 结构见 [Handoff]。这里是字符串而不是对象，是因为老文件 / 手改会有
  /// 脏数据，解析失败时退回空包，不要让整章打不开。
  String handoff;

  /// 每章字数要求（0 = 不限）。deepwrite 的章节级只有这一个字数约束。
  int wordCountRequirement;

  /// 乐观锁版本号。
  int revision;

  DateTime updatedAt;

  /// 正文字数（去空白后的中文字符数，给 UI 显示「约 N 字」）。
  int get charCount {
    var n = 0;
    for (final r in body.runes) {
      if (r == 0x20 || r == 0x0a || r == 0x0d || r == 0x09) continue;
      n++;
    }
    return n;
  }

  bool get hasCard => card.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'work_id': workId,
    'title': title,
    'order': order,
    'body': body,
    'card': card,
    'character_state': characterState,
    'handoff': handoff,
    'word_count_requirement': wordCountRequirement,
    'revision': revision,
    'updated_at': updatedAt.toIso8601String(),
  };

  factory Chapter.fromJson(Map<String, dynamic> j) => Chapter(
    id: j['id']?.toString() ?? '',
    workId: j['work_id']?.toString() ?? '',
    title: j['title']?.toString() ?? '未命名',
    order: (j['order'] as num?)?.toInt() ?? 0,
    body: j['body']?.toString() ?? '',
    card: j['card']?.toString() ?? '',
    characterState: j['character_state']?.toString() ?? '',
    handoff: j['handoff']?.toString() ?? '',
    wordCountRequirement: (j['word_count_requirement'] as num?)?.toInt() ?? 0,
    revision: (j['revision'] as num?)?.toInt() ?? 1,
    updatedAt: _parseTime(j['updated_at']),
  );

  void bumpRevision() {
    revision += 1;
    updatedAt = DateTime.now();
  }
}

/// 接续包的结构（[Chapter.handoff] 解析出来的东西）。
///
/// 写下一章时喂给模型的就这几项，不塞整章正文 —— 这是长篇不崩的关键。
class Handoff {
  const Handoff({
    this.summary = '',
    this.mustCarry = const [],
    this.nextChapterConstraints = const [],
    this.openLoops = const [],
  });

  /// 本章摘要（一两句话）。
  final String summary;

  /// 下一章**必须**延续的事实（人物状态、已发生的事件、既定设定）。
  final List<String> mustCarry;

  /// 下一章的写法约束（视角、节奏、不能碰的线）。
  final List<String> nextChapterConstraints;

  /// 还没收回的伏笔 / 悬念。
  final List<String> openLoops;

  bool get isEmpty =>
      summary.trim().isEmpty &&
      mustCarry.isEmpty &&
      nextChapterConstraints.isEmpty &&
      openLoops.isEmpty;

  Map<String, dynamic> toJson() => {
    'summary': summary,
    'mustCarry': mustCarry,
    'nextChapterConstraints': nextChapterConstraints,
    'openLoops': openLoops,
  };

  /// 宽松解析：字段名认 snake_case 与 camelCase，列表元素非字符串就转字符串。
  ///
  /// 解析不了（空串 / 不是 JSON / 是个数组）时返回空包，**不抛异常** ——
  /// 一章接续包坏掉不该让整本书打不开。
  static Handoff parse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return const Handoff();
    try {
      final j = jsonDecode(s);
      if (j is Map) return Handoff.fromJson(Map<String, dynamic>.from(j));
      if (j is String) return parse(j);
    } catch (_) {}
    // 不是 json 就当「人写的一段摘要」，至少别丢信息。
    return Handoff(summary: s);
  }

  factory Handoff.fromJson(Map<String, dynamic> j) => Handoff(
    summary: j['summary']?.toString() ?? '',
    mustCarry: _strList(j['mustCarry'] ?? j['must_carry']),
    nextChapterConstraints: _strList(
      j['nextChapterConstraints'] ?? j['next_chapter_constraints'],
    ),
    openLoops: _strList(j['openLoops'] ?? j['open_loops']),
  );

  String encode() => jsonEncode(toJson());

  /// 压成给模型看的短文本（有上限，别让它反噬上下文）。
  String toPrompt({int maxItems = 6, int maxChars = 600}) {
    if (isEmpty) return '';
    final b = StringBuffer();
    void put(String label, List<String> items) {
      if (items.isEmpty) return;
      final take = items.take(maxItems).toList();
      b.writeln('$label：${take.join('；')}');
      if (items.length > take.length)
        b.writeln('$label（还有 ${items.length - take.length} 条略）');
    }

    if (summary.trim().isNotEmpty) b.writeln('本章摘要：${summary.trim()}');
    put('必须延续', mustCarry);
    put('下一章约束', nextChapterConstraints);
    put('未收回伏笔', openLoops);
    var out = b.toString().trim();
    if (out.length > maxChars) out = '${out.substring(0, maxChars)}…';
    return out;
  }
}

/// 人物卡。长篇的角色识别靠它（尤其是别名：「主角他妈」和「王秀兰」是同一人）。
class WritingCharacter {
  WritingCharacter({
    required this.id,
    required this.workId,
    required this.name,
    this.role = '',
    this.profile = '',
    this.relationships = '',
    List<String>? aliases,
  }) : aliases = aliases ?? <String>[];

  final String id;
  final String workId;

  String name;

  /// 主角 / 配角 / 反派 …
  String role;

  /// 人设（性格、外貌、口头禅、目标）。
  String profile;

  /// 关系（一句话一条即可）。
  String relationships;

  /// 别名。写章时模型常常用别称，没有别名表就会出现「新角色」。
  List<String> aliases;

  Map<String, dynamic> toJson() => {
    'id': id,
    'work_id': workId,
    'name': name,
    'role': role,
    'profile': profile,
    'relationships': relationships,
    'aliases': aliases,
  };

  factory WritingCharacter.fromJson(Map<String, dynamic> j) => WritingCharacter(
    id: j['id']?.toString() ?? '',
    workId: j['work_id']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    role: j['role']?.toString() ?? '',
    profile: j['profile']?.toString() ?? '',
    relationships: j['relationships']?.toString() ?? '',
    aliases: _strList(j['aliases']),
  );

  /// 给模型看的一行。
  String toPromptLine() {
    final b = StringBuffer(name);
    if (role.trim().isNotEmpty) b.write('（${role.trim()}）');
    if (aliases.isNotEmpty) b.write(' 别名：${aliases.join('/')}');
    final p = profile.trim();
    if (p.isNotEmpty) {
      b.write('：${p.length > 60 ? '${p.substring(0, 60)}…' : p}');
    }
    return b.toString();
  }
}

/// 连续性事实（长篇防崩账本的一条）。
///
/// 例：`domain=character, subject=林昭, field=左腿, value=骨折未愈,
/// evidence=第12章结尾被车撞`。写第 80 章时它能一句话把模型拉回来。
class ContinuityFact {
  ContinuityFact({
    required this.id,
    required this.workId,
    required this.chapterId,
    this.domain = 'plot',
    required this.subject,
    this.field = '',
    required this.value,
    this.evidence = '',
  });

  final String id;
  final String workId;
  final String chapterId;

  /// character | relationship | world | plot | foreshadowing
  String domain;

  String subject;
  String field;
  String value;
  String evidence;

  Map<String, dynamic> toJson() => {
    'id': id,
    'work_id': workId,
    'chapter_id': chapterId,
    'domain': domain,
    'subject': subject,
    'field': field,
    'value': value,
    'evidence': evidence,
  };

  factory ContinuityFact.fromJson(Map<String, dynamic> j) => ContinuityFact(
    id: j['id']?.toString() ?? '',
    workId: j['work_id']?.toString() ?? '',
    chapterId: j['chapter_id']?.toString() ?? '',
    domain: j['domain']?.toString() ?? 'plot',
    subject: j['subject']?.toString() ?? '',
    field: j['field']?.toString() ?? '',
    value: j['value']?.toString() ?? '',
    evidence: j['evidence']?.toString() ?? '',
  );
}

/// 给 AI 的固定上下文预算（字符数）。超了就在**入口处**截断，
/// 别指望模型自己省。
///
///   world 1200 / card 800 / handoff 600 / 人物卡 800 / 人物状态 400。
const int writingContextBudget = 3800;

/// 时间解析：ISO 优先，数字（毫秒/秒）兜底，坏了给当前时间。
DateTime _parseTime(Object? v) {
  if (v == null) return DateTime.now();
  if (v is num) {
    final n = v.toInt();
    // 10 位的当秒，13 位的当毫秒。
    return DateTime.fromMillisecondsSinceEpoch(n < 100000000000 ? n * 1000 : n);
  }
  return DateTime.tryParse(v.toString()) ?? DateTime.now();
}

List<String> _strList(Object? v) {
  if (v == null) return <String>[];
  if (v is List) {
    return [
      for (final e in v)
        if (e != null && e.toString().trim().isNotEmpty) e.toString().trim(),
    ];
  }
  final s = v.toString().trim();
  return s.isEmpty ? <String>[] : [s];
}
