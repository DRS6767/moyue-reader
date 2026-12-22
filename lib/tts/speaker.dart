/// 多角色朗读的数据模型：角色、角色在一章里的分派、以及「哪一句归谁」。
///
/// 【为什么单独一个文件】
/// 这一层必须**纯数据 + 纯函数**：不碰网络、不碰 Flutter、不碰文件系统。
/// 只有这样才能给 `speaker_detect_test.dart` 写出真正的断言，而不是
/// 「跑起来没崩」。合成、播放、界面各自只读这里的值。
///
/// 【为什么分派表是 `段落下标 -> 角色`】
/// 播放链路是按**语段**（一段 100~180 字、合成一个音频文件）推进的，
/// 一句音频对应一个段落下标。所以「这句话谁说的」最终只需回答
/// 「第 N 段用哪个角色」，与 `SpeechPlan` / `chunk_store` 的坐标系完全一致，
/// 不需要再引入第二套句号。
///
/// 对齐 Quolune 的做法（`book/Cast.kt` 的 `Line.speaker`、`Block.voice`）：
/// 它也是把「行」粘成「块」，同一块共用一副音色，块内不换人。
library;

/// 一个说话人（角色）。
///
/// 对齐 Quolune 的 `book/Cast.kt#CastRole`（name / voice / alt / members），
/// 这里先只保留最小可用的一组字段。
class Speaker {
  const Speaker({
    required this.id,
    required this.name,
    this.voice,
    this.rate = 1.0,
    this.lines = 0,
    this.alt = const [],
  });

  /// 稳定标识。用角色名本身（中文小说里重名极少，Quolune 撞名时挂序号）。
  final String id;

  /// 界面上显示的名字。
  final String name;

  /// 指定音色（Edge 音色 id 或系统音色名）。null / 空 = 用当前全局音色。
  final String? voice;

  /// 这个角色的语速倍率。
  ///
  /// **本轮不生效**：听书的语速由播放器 setSpeed 统一控制（改语速不重合成），
  /// 一个角色一个语速就得按语速重合成一遍。字段先留着，避免以后改数据结构。
  final double rate;

  /// 识别到时，他在本章说了多少句（用来排序、决定值不值得单独配音色）。
  final int lines;

  /// 别的叫法（「小陈」/「邮差小陈」）。本轮只存不认。
  final List<String> alt;

  Speaker copyWith({String? name, String? voice, double? rate, int? lines}) =>
      Speaker(
        id: id,
        name: name ?? this.name,
        voice: voice ?? this.voice,
        rate: rate ?? this.rate,
        lines: lines ?? this.lines,
        alt: alt,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (voice != null && voice!.isNotEmpty) 'voice': voice,
    if (rate != 1.0) 'rate': rate,
    if (lines > 0) 'lines': lines,
    if (alt.isNotEmpty) 'alt': alt,
  };

  static Speaker? fromJson(Map<String, dynamic> j) {
    final id = (j['id'] ?? j['name'] as Object?)?.toString().trim() ?? '';
    if (id.isEmpty) return null;
    final rawAlt = j['alt'];
    return Speaker(
      id: id,
      name: (j['name'] ?? id).toString(),
      voice: (j['voice'] as Object?)?.toString(),
      rate: (j['rate'] as num?)?.toDouble() ?? 1.0,
      lines: (j['lines'] as num?)?.toInt() ?? 0,
      alt: rawAlt is List
          ? [for (final e in rawAlt) e.toString()]
                .where((e) => e.isNotEmpty)
                .toList()
          : const [],
    );
  }

  @override
  String toString() =>
      'Speaker($id${voice == null || voice!.isEmpty ? '' : ' @$voice'})';
}

/// 检测出来的一处「谁在说话」。
///
/// [start] / [end] 是**原始正文**里的字符区间（闭开），所以这一层与
/// `split.dart#speechRanges` 用的是同一把尺子：拿区间去 `substring`、
/// 去画高亮、去和语段求交集，三者不会错位。
class SpeakerMark {
  const SpeakerMark({
    required this.start,
    required this.end,
    required this.text,
    required this.isDialog,
    this.speaker,
  });

  final int start;
  final int end;

  /// 这一处引号里的原文（不含引号本身）。
  final String text;

  /// true = 这是对白；false = 旁白（旁白归「旁白音色」，不归任何角色）。
  final bool isDialog;

  /// 判出来的角色 id；null = 没认出来。
  final String? speaker;

  @override
  String toString() =>
      'SpeakerMark($start..$end ${speaker ?? '?'} 「${text.length > 12 ? '${text.substring(0, 12)}…' : text}」)';
}

/// 一章的角色分派结果。
///
/// 对齐 Quolune `CastBook.pins`（单句改派表）+ `voiceMap()`（角色 → 音色）。
class SpeakerBook {
  const SpeakerBook({this.speakers = const [], this.assignment = const {}});

  /// 本章认出来的角色，**按台词数从多到少**排好（界面直接用这个顺序）。
  final List<Speaker> speakers;

  /// 段落下标（十进制字符串）→ 角色 id。没认出的段落不在表里。
  ///
  /// 键用字符串而不是 int，是为了和 Quolune 的 `Pin.at` / json 落盘形式一致，
  /// 以后要存进书架也不用换结构。
  final Map<String, String> assignment;

  static const SpeakerBook empty = SpeakerBook();

  bool get isEmpty => speakers.isEmpty;

  int get count => speakers.length;

  /// 有多少个段落被分派了角色。
  int get assignedSegments => assignment.length;

  /// 第 [segment] 段归谁（null = 旁白或没认出）。
  String? speakerOf(int segment) => assignment['$segment'];

  /// 按 id 取角色。
  Speaker? byId(String id) {
    for (final s in speakers) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// 第 [segment] 段该用哪个音色。
  ///
  /// [overrides] 是「角色 id → 音色」的用户设置，优先级高于 [Speaker.voice]，
  /// 这样换音色不用重建整份分派表。
  /// 返回 null 表示「用当前全局音色」。
  String? voiceOf(int segment, [Map<String, String> overrides = const {}]) {
    final id = speakerOf(segment);
    if (id == null) return null;
    final o = overrides[id];
    if (o != null && o.isNotEmpty) return o;
    final v = byId(id)?.voice;
    return (v == null || v.isEmpty) ? null : v;
  }

  /// 段落 → 音色 的紧凑映射（只含真的指定了音色的段落）。
  ///
  /// 合成器只认这个：没有条目的段落一律走默认音色，因此**没开多角色的书
  /// 拿到的永远是空表**，缓存键一个字节都不会变。
  Map<int, String> voiceBySegment([Map<String, String> overrides = const {}]) {
    if (assignment.isEmpty) return const {};
    final out = <int, String>{};
    for (final e in assignment.entries) {
      final i = int.tryParse(e.key);
      if (i == null) continue;
      final v = voiceOf(i, overrides);
      if (v != null) out[i] = v;
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'v': 1,
    'speakers': [for (final s in speakers) s.toJson()],
    'assignment': assignment,
  };

  static SpeakerBook fromJson(Map<String, dynamic> j) {
    final speakers = <Speaker>[];
    for (final raw in (j['speakers'] as List? ?? const [])) {
      if (raw is Map<String, dynamic>) {
        final s = Speaker.fromJson(raw);
        if (s != null) speakers.add(s);
      }
    }
    final assignment = <String, String>{};
    final a = j['assignment'];
    if (a is Map) {
      a.forEach((k, v) {
        final key = k.toString();
        final val = v?.toString() ?? '';
        if (key.isNotEmpty && val.isNotEmpty) assignment[key] = val;
      });
    }
    return SpeakerBook(speakers: speakers, assignment: assignment);
  }
}
