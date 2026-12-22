/// 把「角色表」摊成「角色 → 音色」的一张表 —— 多角色朗读的最后一块拼图。
///
/// 【为什么单独成文件、且必须是纯函数】
/// 分配音色看起来是件小事，但它有一批必须**可复现**的约束：
///   - 同一个人每次打开这本书，听到的必须是同一把嗓子（否则用户会觉得
///     「换了个角色」，也会让缓存反复作废）；
///   - 两个人不能共用一把嗓子（共用就听不出换人了，多角色等于白做）；
///   - 角色不能和旁白用同一把嗓子（不然「他说道」和旁白一个味儿）；
///   - 不能每次运行结果不同（随机、`String.hashCode`、`Map` 遍历顺序都做不到）。
/// 只要有任何一条进了界面层，改起来就得动 widget；做成纯函数就能直接单测
/// 这几条，不用跑 Flutter。对齐 Quolune 的 `voice/Assign.kt`：它也是先落出
/// 一张 `角色名 → voiceId` 的纯数据，再由 `play/Prep.kt#voiceFor` 取用。
library;

import 'edge_speech.dart';
import 'speaker.dart';
import 'voice_gender.dart';

/// 稳定的字符串哈希（FNV-1a，32 位）。
///
/// 【为什么不用 `String.hashCode`】
/// Dart 只保证同一个值在**同一次运行内**一致，跨运行、跨版本、跨 VM 都可能变。
/// 拿它取模分配音色，表现就是「关掉 App 再打开，张三换了个声音」——
/// 而且这种事只在真机上偶发，测试里永远抓不到。所以自己算一个纯函数哈希。
int stableHash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    // 乘 16777619 后在 32 位内截断
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// 一次分配的结果。
///
/// [bySpeaker] 是 `角色 id → 音色 id`，形状与 `TtsService._speakerVoices`
/// 完全一致，可以直接当 override 用（见 [toOverrides]）。
class VoiceCast {
  const VoiceCast({this.bySpeaker = const {}, this.narrator = ''});

  final Map<String, String> bySpeaker;

  /// 旁白用的音色（= 当前全局音色，只是记下来方便界面显示对照）。
  final String narrator;

  static const VoiceCast empty = VoiceCast();

  bool get isEmpty => bySpeaker.isEmpty;

  String? of(String speakerId) => bySpeaker[speakerId];

  /// 直接喂给 `SpeakerBook.voiceOf(segment, overrides)` 的 override 表。
  Map<String, String> toOverrides() => bySpeaker;

  /// 把音色写回角色表（`Speaker.voice`），之后 `book.voiceBySegment()` 即可用。
  SpeakerBook applyTo(SpeakerBook book) => SpeakerBook(
    speakers: [
      for (final s in book.speakers)
        bySpeaker.containsKey(s.id) ? s.copyWith(voice: bySpeaker[s.id]) : s,
    ],
    assignment: book.assignment,
  );

  Map<String, dynamic> toJson() => {'narrator': narrator, 'voices': bySpeaker};

  @override
  String toString() => 'VoiceCast($bySpeaker, narrator=$narrator)';
}

/// 给 [cast] 里的每个角色分一条音色。
///
/// [voices] 是可选音色池（Edge 音色 id 或系统音色名）。[base] 是当前全局
/// 音色，它属于旁白，不会被分给角色（池里只剩一条时例外 —— 别无选择）。
/// [hints] 是「角色 id → 音色」的人工指定，优先级最高，**原样保留**。
/// [equalizeGender] 为 true 时优先挑与 [base] 同性别的声音（跨语种换音色时
/// 保持「男声还是男声」的连续性，理由同 `voice_gender.dart`）。
///
/// 结果与输入顺序无关：角色按「台词数降序、id 升序」处理，音色池去重后
/// 按字典序排 —— 同一份输入在任何机器、任何次运行都得到同一张表。
Map<String, String> buildVoiceCast(
  List<Speaker> cast,
  List<String> voices, {
  String base = '',
  Map<String, String> hints = const {},
  bool equalizeGender = true,
}) {
  final out = <String, String>{};

  // 人工指定先落地（包括指向空串的「恢复默认」，此时不写进表）。
  hints.forEach((id, v) {
    if (id.isNotEmpty && v.isNotEmpty) out[id] = v;
  });
  if (cast.isEmpty) return out;

  // ---- 池子：去重 + 定序。字典序是为了让结果与调用方给的顺序无关 ----
  final pool = <String>{};
  for (final v in voices) {
    final t = v.trim();
    if (t.isNotEmpty) pool.add(t);
  }
  if (pool.isEmpty) return out; // 没有可选音色：全部留空 = 用全局音色

  // 旁白占掉的那条，先从角色池里摘出来。
  final baseId = base.trim();
  final rolePool = <String>[
    for (final v in pool)
      if (v != baseId) v,
  ]..sort();
  final usable = rolePool.isEmpty ? (pool.toList()..sort()) : rolePool;

  // ---- 性别优先：同性别的声音排在前面，但组内仍按字典序 ----
  var ordered = usable;
  if (equalizeGender && baseId.isNotEmpty) {
    final wantFemale = idIsFemale(baseId);
    final same = <String>[];
    final other = <String>[];
    for (final v in usable) {
      (idIsFemale(v) == wantFemale ? same : other).add(v);
    }
    ordered = [...same, ...other]; // 组内已是有序的
  }

  // ---- 已占用的音色：人工指定的那些，别人不许再拿 ----
  final taken = <String>{...out.values};
  // 变量声明放在循环外，避免每轮重建集合。
  final speakers = [...cast]
    ..sort((a, b) {
      final byLines = b.lines.compareTo(a.lines);
      return byLines != 0 ? byLines : a.id.compareTo(b.id);
    });

  for (final s in speakers) {
    if (s.id.isEmpty) continue;
    if (out.containsKey(s.id)) continue; // 人工指定优先

    // 这名角色自带的音色（音色包/上一轮分配结果）也认，并记成「已占用」。
    final own = s.voice;
    if (own != null && own.isNotEmpty) {
      out[s.id] = own;
      taken.add(own);
      continue;
    }

    final start = stableHash(s.id) % ordered.length;
    String? pick;
    // 先按哈希位往后找没被占的（线性探测），一轮不够就整池扫一遍。
    for (var k = 0; k < ordered.length; k++) {
      final v = ordered[(start + k) % ordered.length];
      if (!taken.contains(v)) {
        pick = v;
        break;
      }
    }
    // 角色数多于音色数：只能共用，此时取哈希位，保证同一角色总是同一条。
    pick ??= ordered[start];
    out[s.id] = pick;
    taken.add(pick);
  }

  return out;
}

/// 便利版：直接对一本书做分配，返回带音色的新书。
///
/// 界面只要「识别到 N 个角色、每个角色一个声音」时可以直接用它，
/// 不必自己拼 [hints]。
SpeakerBook castVoices(
  SpeakerBook book, {
  required List<String> voices,
  String base = '',
  Map<String, String> hints = const {},
  bool equalizeGender = true,
}) {
  final map = buildVoiceCast(
    book.speakers,
    voices,
    base: base,
    hints: hints,
    equalizeGender: equalizeGender,
  );
  return VoiceCast(bySpeaker: map, narrator: base).applyTo(book);
}

/// 把内置 Edge 音色表摊成 id 列表（界面「给角色挑音色」的数据源）。
List<String> builtinVoiceIds() => [for (final v in kEdgeVoices) v.id];
