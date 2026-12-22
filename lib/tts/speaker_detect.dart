/// 从中文小说正文里认出「这一句是谁在说话」。
///
/// 【算法来源：Quolune 的六层判定】
/// 拆解自 `88Lookingupatthestars88/Quolune` 的 `book/Cast.kt#Cast.plan` +
/// `book/Speaker.kt#Speaker.at`。它那条链是（从上往下，第一层命中的算）：
///
///   L0 引语自己报名（「草民地辰子拜见圣上」）
///   L1 引号前最后一个小句：`名字 + 状语 + 说类动词`
///   L1b 小句以说类动词收尾 → 主语在整句开头，回头找句首的名字
///   L1c 引号后第一个小句：`”赵高问。`
///   L1d 第一人称「我」
///   L2 代词（他/她/那人），先在同一句里找已点过名的，再按性别砍候选
///   L4 整段兜底：这一段只提过一个人，而且他在段首或分句首
///
/// 之后才是「靠推的」：上一段是纯对白 → 两个人交替；这一段旁白刚点过名 →
/// 就是他；短应答 → 沿用上一句；只露过一个人 → 就是他。
///
/// 本项目只搬**不依赖外部词表**的那几条（L1 / L1b / L1c / L4 / 代词 / 交替），
/// 词表（说类动词全表、人名黑名单、自称表）先只放一个精简子集 —— 清单在
/// Quolune 里是 400 多行、按题材分包维护的，硬抄会拖垮编译与启动。
///
/// 【为什么按「引号配对」切，而不是按正则找「XX说：」】
/// 中文小说有三种写法混着用：
///   `“……”` + 后面跟 `XX说道。`
///   `XX说道：“……”`
///   `XX：“……”`
/// 只抓一种会漏掉大半。Quolune 的做法是先把每段按引号拆成「旁白/对白」
/// 交替的片段（`splitQuotes`），对白片段再去前后两截旁白里找人，
/// 这样三种写法走同一套判定。这里照做。
library;

import 'dart:async' show Completer;
import 'dart:io' show Platform;
import 'dart:isolate' show Isolate;

import 'speaker.dart';
import 'speaker_names_native.dart' as snn;
import 'speaker_scan_native.dart';
import 'split.dart';

// ---------------------------------------------------------------------- //
// 词表（精简子集）
// ---------------------------------------------------------------------- //

/// 说类动词，长的排前面，保证 `冷笑道` 先于 `道` 命中。
const List<String> _verbs = [
  '喃喃自语',
  '自言自语',
  '低声说道',
  '沉声说道',
  '冷冷说道',
  '接着说道',
  '继续说道',
  '开口问道',
  '解释道',
  '回答说',
  '解释道',
  '冷笑道',
  '苦笑道',
  '轻笑道',
  '大笑道',
  '笑着说',
  '沉声道',
  '低声道',
  '冷声道',
  '轻声说',
  '淡淡地说',
  '缓缓说道',
  '继续说道',
  '说道',
  '问道',
  '答道',
  '笑道',
  '怒道',
  '喝道',
  '叹道',
  '叫道',
  '吼道',
  '嚷道',
  '骂道',
  '念道',
  '喊道',
  '接过话',
  '插嘴道',
  '开口道',
  '开口道',
  '开口',
  '回答',
  '反问',
  '追问',
  '嘀咕',
  '嘟囔',
  '咕哝',
  '自语',
  '补充',
  '解释',
  '承认',
  '否认',
  '宣布',
  '提醒',
  '警告',
  '吩咐',
  '嘱咐',
  '道',
  '说',
  '问',
  '答',
  '喊',
  '叫',
  '吼',
  '骂',
  '念',
  '讲',
  '嚷',
  '笑',
  '叹',
];

/// 只有这些「单字动词」后面紧跟冒号/逗号/句末时才算说类动词。
///
/// 不收这个，`“走了。”他笑了。` 会把「他笑了」里的「笑」当成说话动词，
/// 而 `他笑了：“……”` 才是真的。判据见 [_verbBoundary]。
const String _verbBoundary = '：:，,。！？；、“”「」\n \u3000';

/// 段首/名字前面出现这些词，说明后面那 2~4 个字不是人名。
const Set<String> _stopWords = {
  // 连词、副词、时间
  '难道', '还是', '就是', '也是', '于是', '但是', '可是', '因为', '所以', '如果',
  '虽然', '只是', '不过', '已经', '现在', '当时', '之后', '之前', '忽然', '突然',
  '顿时', '立刻', '马上', '连忙', '赶紧', '一边', '一面', '不是', '没有', '什么',
  '怎么', '这样', '那样', '一样', '一直', '一起', '一定', '一些', '有些', '有人',
  '别人', '大家', '众人', '自己', '你们', '我们', '他们', '她们', '咱们', '起来',
  '出来', '下来', '过来', '回来', '上去', '下去', '进去', '出去',
  // 五官、器物、身体
  '目光', '眼神', '神色', '表情', '神情', '脸色', '面色', '声音', '语气', '语调',
  '话音', '心中', '心头', '心底', '嘴角', '身子', '眼睛', '肩膀', '胸口', '喉咙',
  '手指', '手掌', '脚步', '背影', '脑袋', '额头', '鼻尖', '眉梢', '下巴',
  // 动作/状态，常在段首一闪而过
  '抬头', '低头', '回头', '点头', '摇头', '转身', '起身', '挥手', '示意', '上前',
  '沉默', '迟疑', '犹豫', '苦笑', '冷笑', '嗤笑', '冷哼', '皱眉', '挑眉', '眯眼',
  '叹气', '咬牙', '握拳', '怔住', '愣住', '呆住', '愣神', '凝神', '回过神',
  '见状', '闻言', '闻听', '听罢', '说罢', '说完', '语毕', '话落', '声落',
  '片刻', '半晌', '许久', '良久', '此时', '此刻', '这里', '那里',
  '所有人', '一旁', '半空', '空中', '地上', '天上', '窗外', '门外',
  '屋内', '院里', '屋外', '身后', '面前', '四周', '周围', '远处', '近处',
  // 神情四字
  '目瞪口呆', '面面相觑', '若有所思', '恍然大悟', '不知所措', '哑口无言',
  '无言以对', '难以置信', '不可置信', '眉头一皱', '脸色一变', '脸色大变',
};

/// 称呼类「人名」：书里不一定给名字，但明显是一个开口的人。
const List<String> _titles = [
  '陛下',
  '殿下',
  '将军',
  '大人',
  '先生',
  '姑娘',
  '公子',
  '小姐',
  '夫人',
  '师父',
  '师叔',
  '师兄',
  '师姐',
  '师妹',
  '师弟',
  '长老',
  '掌柜',
  '少主',
  '少爷',
  '老爷',
  '老太太',
  '老爷子',
  '老头子',
  '老太婆',
  '老者',
  '少年',
  '少女',
  '青年',
  '汉子',
  '妇人',
  '道士',
  '和尚',
  '掌柜',
  '管事',
  '侍卫',
  '门客',
  '侍女',
  '丫鬟',
  '小厮',
  '老板',
  '医生',
  '警官',
  '队长',
];

/// 代词：靠性别接回上一位点过名的人。
const List<String> _pronounsF = ['她们', '她'];
const List<String> _pronounsM = ['他们', '他'];

/// 整句都是拟声/纯标点时不算对白（Quolune: `Lines.isNoise` / `allPunct`）。
const String _noiseChars = '啊哦嗯哈呵嘿唉哎咦呀哇哦噢嗯哼唧吧呢哪';

// 热路径常量化：以前 `_isAnswer`/`_isNoise`/`_isChapterHead` 每次调用现编正则，
// `_splitQuotes`/`_clauseTail` 等逐字符 `para[i]` 取 1 长度子串再 contains 查表。
final RegExp _nonHanRe = RegExp(r'[^\u4e00-\u9fa5]');
final RegExp _chapterHeadRe = RegExp(
  r'^第\s*[0-9一二三四五六七八九十百千零〇两]+\s*[章节回卷话篇]',
);
final Set<int> _noiseUnits = _noiseChars.codeUnits.toSet();
final Set<int> _verbBoundaryUnits = _verbBoundary.codeUnits.toSet();
final Set<int> _verbBreakUnits = '。！？；，、：:“”「」『』\n \u3000'.codeUnits.toSet();
final Set<int> _clauseBreakUnits = '，。！？；：'.codeUnits.toSet();
final Set<int> _clauseTailTrimUnits = '：:，,；; \u3000\n“”「」'.codeUnits.toSet();
final Set<int> _sentenceTailTrimUnits = ' \u3000\n'.codeUnits.toSet();
final Set<int> _sentenceBreakUnits = '。！？；'.codeUnits.toSet();

// `_learnNames` 的说类动词正则（含重复动词保持原样，只预编译一次）与段首人名正则。
final List<RegExp> _verbNameRes = [
  for (final v in _verbs)
    if (v.length >= 2)
      RegExp(
        '([\\u4e00-\\u9fa5]{2,4}?)[^。！？；，、“”「」『」\\n]{0,4}${RegExp.escape(v)}',
      ),
];
final RegExp _headNameRe = RegExp(
  r'([\u4e00-\u9fa5]{2,3})(?=[^\u4e00-\u9fa5]|[把被将也都就便还又却才的在正])',
);

/// Dart `String.trim` 的空白判定（含 BOM U+FEFF），供逐码元 trim 用。
bool _isTrimUnit(int u) =>
    u == 0x20 ||
    (u >= 0x09 && u <= 0x0D) ||
    u == 0x85 ||
    u == 0xA0 ||
    u == 0x1680 ||
    (u >= 0x2000 && u <= 0x200A) ||
    u == 0x2028 ||
    u == 0x2029 ||
    u == 0x202F ||
    u == 0x205F ||
    u == 0x3000 ||
    u == 0xFEFF;

/// 名字前面常挂的状语。剥掉之后剩下的才是人名。
///
/// 不剥的话 `他冷冷笑道` 会切出「他冷冷」；剥了才是「」。
const List<String> _adverbs = [
  '冷冷',
  '淡淡',
  '缓缓',
  '轻轻',
  '慢慢',
  '默默',
  '沉声',
  '低声',
  '轻声',
  '高声',
  '大声',
  '厉声',
  '柔声',
  '冷声',
  '柔声',
  '重声',
  '颤声',
  '哑声',
  '一字一句',
  '不由自主',
  '忍不住',
  '终于',
  '忽然',
  '突然',
  '顿时',
];

// ---------------------------------------------------------------------- //
// 对外 API
// ---------------------------------------------------------------------- //

/// 一次识别的完整结果：认出了哪些角色 + 每一处引号归谁。
class SpeakerDetection {
  const SpeakerDetection({required this.marks, required this.speakers});

  final List<SpeakerMark> marks;

  /// 按台词数从多到少排好。
  final List<Speaker> speakers;

  /// 有多少句对白被认出来了（分母是全部对白）。
  int get dialogMarks => marks.where((m) => m.isDialog).length;
  int get knownMarks =>
      marks.where((m) => m.isDialog && m.speaker != null).length;
  double get hitRatio => dialogMarks == 0 ? 0 : knownMarks / dialogMarks;

  static const SpeakerDetection empty = SpeakerDetection(
    marks: [],
    speakers: [],
  );
}

/// 从正文里认出所有「谁在说话」。
///
/// 返回的 [SpeakerMark] 覆盖**每一处引号**（含没认出人的），另外对白之外的
/// 旁白不产出 mark —— 旁白天然归「旁白音色」，不需要一条一条记下来。
List<SpeakerMark> detectSpeakers(String text) => detectCast(text).marks;

/// 【仅供测试/移植比对】暴露 `_learnNames` 的输出（有序人名列表）。
///
/// 这是 Rust 移植 `speaker_names.rs#learn_names` 的对照面：名字**及顺序**
/// 必须与 Dart 完全一致，否则 `_firstSubject` / `_otherThan` 会判给不同的人。
/// 生产代码不调用它，只为 golden 生成与降级校验服务。
List<String> learnCandidateNamesForTest(String text) =>
    _Scanner._learnNames(text).keys.toList();

/// 【仅供测试/性能基准】跳过人名学习与 native，直接用给定有序人名跑 Dart 判定链。
///
/// 这是 Rust 移植 `speaker_scan.rs#han_speaker_scan` 的对照面：基准里先用
/// [learnCandidateNamesForTest] 拿到与生产一致的 names，再单独计时本函数，
/// 把「判定链扫描」的耗时从 `detectCast` 里干净隔离出来（否则它被占大头的
/// 人名学习淹没，减法噪声太大）。生产代码不调用它。
List<SpeakerMark> runSpeakerScannerForTest(String text, List<String> names) {
  final scanner = _Scanner(text);
  scanner._lexicon = <String, int>{for (final n in names) n: 1};
  return scanner._runDart();
}

/// 完整识别：marks + 角色表。
SpeakerDetection detectCast(String text) {
  if (text.trim().isEmpty) return SpeakerDetection.empty;

  final scanner = _Scanner(text);
  final marks = scanner.run();
  final speakers = _rollUp(text, marks);
  return SpeakerDetection(marks: marks, speakers: speakers);
}

/// 把「段落」分派给角色：`段落下标 → 角色 id`。
///
/// [ranges] 必须与 `SpeechPlan` 用的语段区间**完全一致**（`speechRanges(text)`），
/// 否则分派和播放会错位一格。
///
/// 判据：这一段里对白字数占多数（> 50%）才归角色 —— 旁白为主的段落
/// 交给旁白音色，不然会出现「旁白用角色音色念」的怪听感。同段内多个角色时
/// 取字数最多的那个（Quolune 的 `Block` 也是「一块共用一副音色」）。
SpeakerBook buildSpeakerBook(
  String text, {
  List<(int, int)>? ranges,
  Map<int, String> pins = const {},
}) {
  final d = detectCast(text);
  if (d.speakers.isEmpty && pins.isEmpty) return const SpeakerBook();

  // 先按人数切开：`speechRanges` 是 100~180 字合并的，一段里常有四五个人
  // 的对白，不切就永远只有一个音色。切完每段是「同一个人从头说到尾」。
  final base = ranges ?? speechRanges(text);
  final segs = splitRangesBySpeaker(text, base, d.marks);
  final assignment = <String, String>{};

  for (var i = 0; i < segs.length; i++) {
    final (s, e) = segs[i];
    final pin = pins[i];
    if (pin != null && pin.isNotEmpty) {
      assignment['$i'] = pin; // 用户手动改派，优先级最高
      continue;
    }
    final bySpeaker = <String, int>{};
    var dialogChars = 0;
    for (final m in d.marks) {
      if (!m.isDialog || m.speaker == null) continue;
      final a = m.start.clamp(s, e);
      final b = m.end.clamp(s, e);
      if (b <= a) continue;
      dialogChars += b - a;
      bySpeaker[m.speaker!] = (bySpeaker[m.speaker!] ?? 0) + (b - a);
    }
    if (bySpeaker.isEmpty) continue;
    if (dialogChars * 2 <= e - s) continue; // 旁白为主，不归角色
    var best = bySpeaker.keys.first;
    for (final k in bySpeaker.keys) {
      if (bySpeaker[k]! > bySpeaker[best]!) best = k;
    }
    assignment['$i'] = best;
  }

  if (assignment.isEmpty) {
    return SpeakerBook(speakers: d.speakers);
  }
  return SpeakerBook(speakers: d.speakers, assignment: assignment);
}

// ---------------------------------------------------------------------- //
// 后台 isolate 版（主线程零阻塞）
// ---------------------------------------------------------------------- //

/// 在进行中的识别任务数（跨全部章节）。预取会把后面几章连着算，
/// 不加闸的话「开多角色 + 快速翻章」会一次性叠出十几个 isolate。
int _inFlightDetect = 0;
final List<void Function()> _detectWaiters = [];

/// 拿一个识别并发位；上限 = 核数（识别是纯 CPU，再多也只是互相抢核）。
Future<T> _withDetectSlot<T>(Future<T> Function() fn) async {
  final cap = Platform.numberOfProcessors;
  while (_inFlightDetect >= cap) {
    final c = Completer<void>();
    _detectWaiters.add(c.complete);
    await c.future;
  }
  _inFlightDetect++;
  try {
    return await fn();
  } finally {
    _inFlightDetect--;
    if (_detectWaiters.isNotEmpty) _detectWaiters.removeAt(0)();
  }
}

/// [assignSpeakersToSegments] 的后台 isolate 版 —— 朗读链路只该用这个。
///
/// 【为什么要 isolate】一次识别在真实章节（~3000 字）上要 150ms 上下，
/// 而它原本是在 `TtsService._layoutFor` 里**同步**跑的：开多角色 / 切到下一章
/// 的那一下，主 isolate 直接被这段正则+扫描占住 100ms 以上，界面掉帧。
///
/// 传入语段与 pins、返回 [SpeakerLayout]（纯 String/int/List/Map，可跨 isolate
/// 直接传，不用 JSON）。逻辑与同步版**一模一样** —— 这里只是换个执行线程，
/// 判据一行没动，所以两边结果必然一致（见 `speaker_detect_isolate_test.dart`）。
///
/// 小章节（拼起来不足 [kMinCharsForAsyncDetect] 字）直接原地同步跑：起一个
/// isolate 的固定开销约几十毫秒，比识别本身还贵，没必要。
Future<SpeakerLayout> assignSpeakersToSegmentsAsync(
  List<String> segments, {
  Map<int, String> pins = const {},
  bool resplit = false,
}) async {
  if (segments.isEmpty) {
    return const SpeakerLayout(segments: [], book: SpeakerBook.empty);
  }
  var total = 0;
  for (final s in segments) {
    total += s.length;
  }
  if (total < kMinCharsForAsyncDetect) {
    return assignSpeakersToSegments(segments, pins: pins, resplit: resplit);
  }
  return _withDetectSlot(
    () => Isolate.run(
      () => assignSpeakersToSegments(segments, pins: pins, resplit: resplit),
    ),
  );
}

/// 小于这个字数不起 isolate（固定开销不划算）。约等于一章短篇正文。
const int kMinCharsForAsyncDetect = 600;

/// 一整套「按角色切好的语段 + 分派表」。
///
/// 这是给 `TtsService` 用的最终产物：它只认识 `List<String>` 语段，
/// 所以这里把「识别 → 重切 → 分派」一次做完，返回新语段与 `段落下标 → 角色`。
class SpeakerLayout {
  const SpeakerLayout({
    required this.segments,
    required this.book,
    this.segMap = const [],
  });

  final List<String> segments;
  final SpeakerBook book;

  /// 细化后的下标 → 原始语段下标。
  ///
  /// 【为什么需要它】
  /// 多角色要逐句分派，就必须在换人处切段，语段数会变多。而阅读页的高亮是
  /// 拿它自己那份 `speechRanges()` 算出的「行 → 语段下标」表画的，语段一变多
  /// 就会指错行。有了这张表，`TtsAudioHandler.segmentIndex` 读数时换算回
  /// 原始下标，界面一行都不用改。
  ///
  /// 长度与 [segments] 相同；空表示没有重切。
  final List<int> segMap;

  bool get isEmpty => book.speakers.isEmpty;
}

/// 就着**已经切好的语段列表**做角色分派，并按换人重切。
///
/// 【为什么在语段上做，而不是回到整章正文】
/// `speechRanges()` 只在 `lib/ui/reader_page.dart` 里拿得到整章正文；朗读链路
/// 一路上传下来的是切好的 `List<String>`。在这里就地处理有两个好处：
///   1. 不必改阅读页，也不会与正文高亮区间错位（高亮用它自己那份区间）；
///   2. 语段本身就是 100~180 字的完整片段，引号配对不会被切断。
/// 代价是：一段里若有 A、B 两人对话，会在这里被切成两段（`splitRangesBySpeaker`），
/// 这正好就是我们要的效果。
///
/// [pins] 是「语段下标 → 角色 id」的手动改派（对应 Quolune 的 `Pin`）。
///
/// [resplit] 为 true 时**按换人切段**，逐句分派；返回的 [SpeakerLayout.segMap]
/// 把细化后的下标换算回原始下标，阅读页的高亮因此不受影响。
///
/// 【为什么默认不切】
/// 切了之后语段数变多，`SpeechPlan` 的时间轴与「整章合成一个文件」的时长
/// 都会变（对白短句多了，切换次数上升）。默认保持原样，由 `TtsService`
/// 在开关打开时显式传 true。
SpeakerLayout assignSpeakersToSegments(
  List<String> segments, {
  Map<int, String> pins = const {},
  bool resplit = false,
}) {
  if (segments.isEmpty) {
    return const SpeakerLayout(segments: [], book: SpeakerBook.empty);
  }

  // 【为什么先把整章拼回去再识别】
  // 人名是靠「名字 + 说类动词」学出来的（`_learnNames`）。一段一段地识别，
  // 「张三」只会在他自己说话的那一段里被学到，别的段就认不出他 ——
  // 实测：一段里三个人对话，只认得出最后说话的那个人。
  // 拼回整章识别一次，再把 marks 按段切回来，判据才立得住。
  //
  // 【为什么要用空串拼，而不是 '\n'】
  // `split.dart` 会把一段正文按 180 字硬切，切点可能正好落在
  // 「“我没有吵。”」和「张三反问道。」之间。若用 '\n' 拼，这条切点就变成
  // 一个假段落分隔，引号和它的引导语被分到两段，说话人当场认不出。
  // 语段内部本来就保留了真正的换行，所以空串拼接是最忠实的还原。
  final full = segments.join();
  final bounds = <(int, int)>[];
  var cursor = 0;
  for (final s in segments) {
    bounds.add((cursor, cursor + s.length));
    cursor += s.length;
  }
  final chapter = detectCast(full);

  final allSpeakers = <String, Speaker>{};
  for (final s in chapter.speakers) {
    allSpeakers.putIfAbsent(s.id, () => s);
  }

  final outSegments = <String>[];
  final assignment = <String, String>{};
  final segMap = <int>[];

  for (var i = 0; i < segments.length; i++) {
    final raw = segments[i];
    final (bStart, bEnd) = bounds[i];
    final pin = pins[i];
    if (pin != null && pin.isNotEmpty) {
      final idx = outSegments.length;
      outSegments.add(raw);
      segMap.add(i);
      assignment['$idx'] = pin;
      allSpeakers.putIfAbsent(pin, () => Speaker(id: pin, name: pin));
      continue;
    }

    // 属于这一段的 marks（区间换算回段内坐标）
    final marks = <SpeakerMark>[
      for (final m in chapter.marks)
        if (m.start < bEnd && m.end > bStart)
          SpeakerMark(
            start: (m.start - bStart).clamp(0, raw.length),
            end: (m.end - bStart).clamp(0, raw.length),
            text: m.text,
            isDialog: m.isDialog,
            speaker: m.speaker,
          ),
    ];
    if (marks.isEmpty) {
      outSegments.add(raw);
      segMap.add(i);
      continue;
    }

    if (!resplit) {
      final idx = outSegments.length;
      outSegments.add(raw);
      segMap.add(i);
      final who = _dominantSpeaker(marks, 0, raw.length);
      if (who != null && _dialogDominated(marks, 0, raw.length)) {
        assignment['$idx'] = who;
      }
      continue;
    }

    final pieces = splitRangesBySpeaker(raw, [(0, raw.length)], marks);
    for (final (s, e) in pieces) {
      final idx = outSegments.length;
      outSegments.add(raw.substring(s, e));
      segMap.add(i);
      final who = _dominantSpeaker(marks, s, e);
      if (who != null && _dialogDominated(marks, s, e)) {
        assignment['$idx'] = who;
      }
    }
  }

  // 台词数按**识别结果**统计（不是按分派结果）。
  //
  // 【为什么不用 assignment 统计】
  // 一段里三个人说话，只有一个人能被分到这一段（一段一个音色），
  // 另外两个人的台词数就成了 0，界面上直接消失 —— 用户看到「只认出 1 个角色」，
  // 而他明明听见三个人在说话。台词数按识别结果统计才和听感一致。
  final counts = <String, int>{};
  for (final m in chapter.marks) {
    final id = m.speaker;
    if (id == null) continue;
    counts[id] = (counts[id] ?? 0) + 1;
  }
  final speakers =
      [
        for (final e in allSpeakers.entries)
          e.value.copyWith(lines: counts[e.key] ?? 0),
      ]..sort((a, b) {
        final c = b.lines.compareTo(a.lines);
        return c != 0 ? c : a.id.compareTo(b.id);
      });

  return SpeakerLayout(
    segments: outSegments,
    book: SpeakerBook(speakers: speakers, assignment: assignment),
    segMap: segMap,
  );
}

/// 这一段值不值得归角色。
///
/// 门槛没有取 50%：一段 100~180 字里通常只有两三句对白（20~40 字），
/// 按「对白占多数」筛会把几乎所有对话段都漏掉。取 15% 是为了挡住
/// 「整段旁白里夹一句‘嗯’」——那种段落用角色音色念旁白会很难听。
bool _dialogDominated(List<SpeakerMark> marks, int s, int e) {
  if (e <= s) return false;
  var dialogChars = 0;
  for (final m in marks) {
    if (!m.isDialog) continue;
    final a = m.start.clamp(s, e);
    final b = m.end.clamp(s, e);
    if (b > a) dialogChars += b - a;
  }
  return dialogChars * 100 >= (e - s) * 15;
}

/// 一段区间里对白字数最多的那个角色。
String? _dominantSpeaker(List<SpeakerMark> marks, int s, int e) {
  final by = <String, int>{};
  for (final m in marks) {
    if (!m.isDialog || m.speaker == null) continue;
    final a = m.start.clamp(s, e);
    final b = m.end.clamp(s, e);
    if (b <= a) continue;
    by[m.speaker!] = (by[m.speaker!] ?? 0) + (b - a);
  }
  if (by.isEmpty) return null;
  var best = by.keys.first;
  for (final k in by.keys) {
    if (by[k]! > by[best]!) best = k;
  }
  return best;
}

/// 多角色模式下重新切语段：**在换人的地方切一刀**。
///
/// 【为什么必须重切】
/// `split.dart` 是按 100~180 字合并的，一段里常常有三四个人的对白。
/// 一段只有一个音频文件、一次合成请求，也就只有一个音色 —— A、B 两个人的
/// 话被同一个声音念出来。Quolune 的做法是粘块时「同音色的连续行才并进一块」
/// （`blocksOf`），这里等价地做：换人就断开。
///
/// 切点只落在旁白/对白的交界与不同角色的交界上，不会切碎旁白；
/// 相邻同角色的对白仍然并成一段，所以段数与「关掉多角色」时相差不大。
///
/// 返回的区间仍然满足 `ranges` 的约束（起点 < 终点、已去空白），可以直接喂给
/// `SpeechPlan`。
List<(int, int)> splitRangesBySpeaker(
  String text,
  List<(int, int)> ranges,
  List<SpeakerMark> marks,
) {
  if (marks.isEmpty || ranges.isEmpty) return ranges;

  // 每个字符位置的「说话人标记」：null = 旁白，'' = 对白但没认出，'id' = 对白归 id。
  final kinds = List<String?>.filled(text.length, null);
  for (final m in marks) {
    final tag = m.isDialog ? (m.speaker ?? '') : null;
    for (var i = m.start; i < m.end && i < text.length; i++) {
      kinds[i] = tag;
    }
  }

  final out = <(int, int)>[];
  for (final (s, e) in ranges) {
    var start = s;
    for (var i = s + 1; i < e; i++) {
      if (kinds[i] == kinds[i - 1]) continue;
      if (i - start < 2) continue; // 别切出 1 个字的碎段
      if (!isSpeakable(text.substring(start, i))) continue;
      out.add((start, i));
      start = i;
    }
    // 收尾片：即使只有引号/标点也要收进去 —— 丢掉它等于从正文里删了一个字，
    // 高亮区间与重切区间就对不上了。不可朗读的尾巴并进上一片，不单独成段。
    if (e > start) {
      if (isSpeakable(text.substring(start, e)) || out.isEmpty) {
        out.add((start, e));
      } else if (out.isNotEmpty) {
        final last = out.removeLast();
        out.add((last.$1, e));
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------- //
// 内部：一次扫描
// ---------------------------------------------------------------------- //

class _Seg {
  _Seg(this.isDialog, this.start, this.end, this.open, this.close);
  final bool isDialog;

  /// 内容区间（不含引号）
  final int start;
  final int end;

  /// 引号本身的区间（旁白段为 -1）
  final int open;
  final int close;
}

class _Scanner {
  _Scanner(this.text);

  final String text;

  // 上一段旁白里的主语；紧跟的纯对白段就是他说的（中文主语在前）。
  String? _lastActor;
  int _actorAge = 99;
  String? _lastSpeaker;
  String? _lastF;
  String? _lastM;
  bool _lastParaAllDialog = false;
  String? _turnA;
  String? _turnB;
  String? _paraPrev;

  final List<SpeakerMark> _out = [];

  /// 名字 → 出现次数，以及性别推断结果（目前恒为空串：性别只从「他/她」推）。
  final Map<String, int> _nameHits = {};
  final Map<String, String> _gender = {};

  /// 本段里出现过的名字（按位置）。
  late Map<String, int> _lexicon;

  List<SpeakerMark> run() {
    // 第一遍：扫出候选人名（Quolune: `Look` 那一遍统计）。
    //
    // native 优先：这一层是 70 个正则全文扫描，实测单章 166ms、占 detectCast
    // 的 ~87%。Rust 版同形状 2.47ms（67×），且输出只是「有序人名列表」——
    // 下游只用 `_lexicon.keys` 遍历（分数值从不读），所以只传名字即可，
    // 后面的判定链留在 Dart 一个字节不改。拿不到就用原实现。
    final nativeNames = snn.nativeLearnNames(text);
    final List<String> names;
    if (nativeNames != null) {
      // 构造插入有序的 Map（分数用不到，给个占位 1；keys 顺序才是关键）。
      _lexicon = <String, int>{for (final n in nativeNames) n: 1};
      names = nativeNames;
    } else {
      _lexicon = _learnNames(text);
      names = _lexicon.keys.toList(growable: false);
    }

    // 判定链原生优先：一次 FFI 出整章全部 marks（与下面 Dart 扫描逐字段一致，
    // 对拍见 tool/hanmap_rs/verify_speaker_scan81.mjs，583 例 mismatch=0）。
    // 非 Android / 旧 so 无符号 / 异常 / 输出越界时返回 null，继续走 Dart 原实现。
    final nativeMarks = SpeakerScanNative.scan(text, names);
    if (nativeMarks != null) return nativeMarks;

    return _runDart();
  }

  /// 原 Dart 判定链（native 未命中时的回落路径，循环体一字未改地保留）。
  List<SpeakerMark> _runDart() {
    var pStart = 0;
    while (pStart <= text.length) {
      final base = pStart;
      var pEnd = text.indexOf('\n', base);
      if (pEnd < 0) pEnd = text.length;
      final para = text.substring(base, pEnd);
      pStart = pEnd + 1;
      if (para.trim().isEmpty) {
        if (pEnd >= text.length) break;
        continue;
      }
      _para(para, base);
      if (pEnd >= text.length) break;
    }
    return _out;
  }

  void _para(String para, int base) {
    _paraPrev = null;
    if (_actorAge < 99) _actorAge++;
    if (_isChapterHead(para)) return; // 章节标题不是正文

    final segs = _splitQuotes(para);
    final hasDialog = segs.any((s) => s.isDialog);
    if (!hasDialog) {
      _walkNarration(para, base, segs);
      _lastParaAllDialog = false;
      return;
    }

    // 这一段在说谁：只看引号外的旁白。
    final said = segs
        .where((s) => !s.isDialog)
        .map((s) => para.substring(s.start, s.end))
        .join('');
    final first = _firstSubject(said);
    if (first != null) {
      _lastActor = first;
      _actorAge = 0;
      if (_gender[first] == 'f') _lastF = first;
      if (_gender[first] == 'm') _lastM = first;
    } else {
      final head = said.trimLeft();
      for (final p in _pronounsF) {
        if (head.startsWith(p)) {
          _lastActor = _lastF ?? _lastActor;
          break;
        }
      }
      for (final p in _pronounsM) {
        if (head.startsWith(p)) {
          _lastActor = _lastM ?? _lastActor;
          break;
        }
      }
    }

    for (var idx = 0; idx < segs.length; idx++) {
      final seg = segs[idx];
      if (!seg.isDialog) {
        _out.add(
          SpeakerMark(
            start: base + seg.start,
            end: base + seg.end,
            text: para.substring(seg.start, seg.end),
            isDialog: false,
          ),
        );
        continue;
      }
      final body = para.substring(seg.start, seg.end);
      // 拟声 / 纯标点：按旁白念（Quolune: `Lines.isNoise || allPunct`）。
      if (_isNoise(body)) {
        _out.add(
          SpeakerMark(
            start: base + seg.start,
            end: base + seg.end,
            text: body,
            isDialog: false,
          ),
        );
        continue;
      }

      final before = idx == 0
          ? ''
          : para.substring(segs[idx - 1].start, segs[idx - 1].end);
      final beforeIsNarr = idx == 0 || !segs[idx - 1].isDialog;
      final after = idx + 1 < segs.length
          ? para.substring(segs[idx + 1].start, segs[idx + 1].end)
          : '';
      final lead = StringBuffer()
        ..write(para.substring(0, seg.start))
        ..write(para.substring(seg.end));

      var name = _speakerOf(
        before: before,
        after: after,
        lead: lead.toString(),
        beforeIsNarr: beforeIsNarr,
        body: body,
        allDialog: segs.every((s) => s.isDialog),
      );

      _out.add(
        SpeakerMark(
          start: base + seg.start,
          end: base + seg.end,
          text: body,
          isDialog: true,
          speaker: name,
        ),
      );

      if (name != null) {
        if (_lastSpeaker != null && name != _lastSpeaker) {
          _turnA = _lastSpeaker;
          _turnB = name;
        }
        _lastSpeaker = name;
        _paraPrev = name;
        _nameHits[name] = (_nameHits[name] ?? 0) + 1;
        // 段内下一个引号若没线索，先认这一个人
        if (_gender[name] == null) _gender[name] = '';
      }
    }
    _lastParaAllDialog = segs.isNotEmpty && segs.every((s) => s.isDialog);
  }

  /// 纯旁白段落。不产出 mark，但要让「上一段主语」活下来 ——
  /// 下一段的 `“……”` 就靠它认人。
  void _walkNarration(String para, int base, List<_Seg> segs) {
    final first = _firstSubject(para);
    if (first != null) {
      _lastActor = first;
      _actorAge = 0;
      if (_gender[first] == 'f') _lastF = first;
      if (_gender[first] == 'm') _lastM = first;
    }
  }

  // ---- 判定链 ----

  String? _speakerOf({
    required String before,
    required String after,
    required String lead,
    required bool beforeIsNarr,
    required String body,
    required bool allDialog,
  }) {
    // L1 引号前最后一个小句：名字 + 状语 + 说类动词
    if (beforeIsNarr && before.isNotEmpty) {
      final cl = _clauseTail(before);
      final h = _nameWithVerb(cl);
      if (h != null) return h;

      // L1b 小句以说类动词收尾 → 主语在整句开头
      if (_endsWithVerb(cl)) {
        final st = _sentenceTail(before);
        final hn = _firstSubject(st);
        if (hn != null) return hn;
      }
    }

    // L1c 引号后第一个小句：`”赵高问。`
    if (after.isNotEmpty) {
      final cl = _clauseHead(after);
      final h = _nameWithVerb(cl);
      if (h != null) return h;
      if (_endsWithVerb(cl)) {
        final hn = _firstSubject(cl);
        if (hn != null) return hn;
      }
    }

    // L1d 这一段的旁白里点了名（导语写法：「张三冷笑一声，」+ 引号）
    if (leftTrimStartsWithColon(before)) {
      final h = _firstSubject(_sentenceTail(before));
      if (h != null) return h;
    }

    // L4 整段兜底：这一段只提过一个名字，而且他站在开头
    final uniq = _bareNames(lead).toSet();
    if (uniq.length == 1) return uniq.first;

    // 靠推的几种，可靠度往下
    // 上一段是纯对白 → 两人你来我往，这一句换人说
    if (_lastParaAllDialog && _turnA != null && _turnB != null) {
      return _lastSpeaker == _turnA ? _turnB : _turnA;
    }
    if (_lastParaAllDialog && _lastSpeaker != null) {
      final o = _otherThan(_lastSpeaker!);
      if (o != null) return o;
    }
    // 这一段的旁白刚点过名
    if (_lastActor != null && _actorAge <= 2) return _lastActor;
    // 同一段里前一个引号归谁
    if (_paraPrev != null) return _paraPrev;
    // 短应答：上一句是谁，这一句就是他
    if (_isAnswer(body)) {
      if (_lastSpeaker != null) return _lastSpeaker;
      if (_lastActor != null) return _lastActor;
    }
    // 这一段只牵涉两个人 → 换另一个
    if (uniq.length == 2) {
      for (final n in uniq) {
        if (n != _lastSpeaker) return n;
      }
    }
    // 整段只有引号：两人交替
    if (allDialog && _lastSpeaker != null) return _otherThan(_lastSpeaker!);
    return null;
  }

  String? _otherThan(String not) {
    for (final n in _nameHits.keys) {
      if (n != not && _nameHits[n]! > 0) return n;
    }
    return null;
  }

  // ---- 词法助手 ----

  /// 小句里 `名字 + (状语) + 说类动词`，取最后一个（离引号最近）。
  String? _nameWithVerb(String clause) {
    String? best;
    var bestAt = -1;
    for (final n in _lexicon.keys) {
      var from = 0;
      while (true) {
        final i = clause.indexOf(n, from);
        if (i < 0) break;
        from = i + 1;
        if (i >= 1 && clause.codeUnitAt(i - 1) == 0x7684) continue; // 「他的」「张三是…」不算
        if (_startsWithVerb(clause, i + n.length)) {
          if (i > bestAt) {
            bestAt = i;
            best = n;
          }
        }
      }
    }
    return best;
  }

  bool _startsWithVerb(String s, [int start = 0]) {
    // 允许最多 4 个字的状语/情态（「又」「也」「笑着」），但不跨标点与引号。
    for (var gap = 0; gap <= 4; gap++) {
      final at = start + gap;
      if (at > s.length) break;
      for (final v in _verbs) {
        if (!s.startsWith(v, at)) continue;
        if (v.length == 1) {
          final idx = at + 1;
          final c = idx < s.length ? s.codeUnitAt(idx) : 0x0A;
          if (!_verbBoundaryUnits.contains(c)) continue;
        }
        return true;
      }
      if (at < s.length && _verbBreakUnits.contains(s.codeUnitAt(at))) {
        break;
      }
    }
    return false;
  }

  bool _endsWithVerb(String clause) {
    final t = clause.trimRight();
    for (final v in _verbs) {
      if (!t.endsWith(v)) continue;
      // 单字动词收尾要再确认它是「说话」而不是一个普通动作
      return true;
    }
    return false;
  }

  /// 一段文字里第一个「能当主语」的人名。
  String? _firstSubject(String s) {
    var best = -1;
    String? got;
    for (final n in _lexicon.keys) {
      final i = s.indexOf(n);
      if (i < 0) continue;
      if (best >= 0 && i >= best) continue;
      // 宾语位置（「…看见了张三」）不太可能是下一句的主语，但不绝对，放宽
      best = i;
      got = n;
    }
    return got;
  }

  List<String> _bareNames(String s) {
    final seen = <(int, String)>[];
    for (final n in _lexicon.keys) {
      var from = 0;
      while (true) {
        final i = s.indexOf(n, from);
        if (i < 0) break;
        from = i + 1;
        seen.add((i, n));
      }
    }
    seen.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final e in seen) e.$2];
  }

  bool _isAnswer(String body) {
    final t = body.replaceAll(_nonHanRe, '');
    if (t.isEmpty) return false;
    if (t.length <= 2) return true;
    const answers = {
      '是',
      '好',
      '嗯',
      '对',
      '行',
      '知道了',
      '明白了',
      '不知道',
      '没有',
      '不是',
      '不错',
      '也许',
      '走吧',
      '去吧',
      '来吧',
      '很好',
      '当然',
      '真的',
      '当然啦',
      '多谢',
      '谢谢',
      '不敢',
      '正是',
      '自然',
      '确实',
      '怎么了',
      '什么',
    };
    return answers.contains(t);
  }

  bool _isNoise(String body) {
    final han = body.replaceAll(_nonHanRe, '');
    if (han.isEmpty) return true;
    if (han.length > 4) return false;
    return han.codeUnits.every(_noiseUnits.contains);
  }

  static bool leftTrimStartsWithColon(String s) {
    final t = s.trimRight().trimRight();
    return t.endsWith('：') || t.endsWith(':');
  }

  static String _clauseTail(String s) {
    var e = s.length;
    while (e > 0 && _clauseTailTrimUnits.contains(s.codeUnitAt(e - 1))) {
      e--;
    }
    for (var i = e - 1; i >= 0; i--) {
      if (_clauseBreakUnits.contains(s.codeUnitAt(i))) {
        return s.substring(i + 1, e);
      }
    }
    return s.substring(0, e);
  }

  static String _clauseHead(String s) {
    for (var i = 0; i < s.length; i++) {
      if (_clauseBreakUnits.contains(s.codeUnitAt(i))) {
        return s.substring(0, i + 1);
      }
    }
    return s;
  }

  static String _sentenceTail(String s) {
    var e = s.length;
    while (e > 0 && _sentenceTailTrimUnits.contains(s.codeUnitAt(e - 1))) {
      e--;
    }
    for (var i = e - 1; i >= 0; i--) {
      if (_sentenceBreakUnits.contains(s.codeUnitAt(i))) {
        return s.substring(i + 1, e);
      }
    }
    return s.substring(0, e);
  }

  static bool _isChapterHead(String para) {
    final t = para.trim();
    if (t.length > 24) return false;
    return _chapterHeadRe.hasMatch(t);
  }

  static int _quoteCloseUnit(int open) {
    switch (open) {
      case 0x201C: // “
        return 0x201D; // ”
      case 0x300C: // 「
        return 0x300D; // 」
      case 0x300E: // 『
        return 0x300F; // 』
    }
    return -1;
  }

  /// 把一段拆成「旁白 / 对白」交替的片段（区间相对 `para`）。
  static List<_Seg> _splitQuotes(String para) {
    final res = <_Seg>[];
    final len = para.length;
    var i = 0;
    var segStart = 0;
    while (i < len) {
      final close = _quoteCloseUnit(para.codeUnitAt(i));
      if (close < 0) {
        i++;
        continue;
      }
      _pushRange(para, res, segStart, i, isDialog: false);
      final from = i + 1;
      var j = from;
      var found = -1;
      while (j < len) {
        if (para.codeUnitAt(j) == close) {
          found = j;
          break;
        }
        j++;
      }
      if (found < 0) {
        // 引号没配对：剩下的都当旁白（Quolune 同此）
        _pushRange(para, res, i, len, isDialog: false);
        return res;
      }
      res.add(_Seg(true, from, found, i, found));
      i = found + 1;
      segStart = i;
    }
    _pushRange(para, res, segStart, len, isDialog: false);
    return res;
  }

  static void _pushRange(
    String para,
    List<_Seg> res,
    int a0,
    int b0, {
    required bool isDialog,
  }) {
    var a = a0, b = b0;
    while (a < b && _isTrimUnit(para.codeUnitAt(a))) {
      a++;
    }
    while (b > a && _isTrimUnit(para.codeUnitAt(b - 1))) {
      b--;
    }
    if (b > a) res.add(_Seg(isDialog, a, b, -1, -1));
  }

  // ---- 候选人名（Quolune: `Look` 统计那一遍） ----

  static Map<String, int> _learnNames(String text) {
    final hits = <String, int>{};

    void bump(String name, {bool said = false}) {
      var n = name.trim();
      // 「他冷冷笑道」这类：先剥掉主语与状语，留下真正的人名。
      while (n.isNotEmpty && '他她我'.contains(n[0])) {
        n = n.substring(1);
      }
      for (final adv in _adverbs) {
        if (n.length > adv.length && n.startsWith(adv)) {
          n = n.substring(adv.length);
        }
      }
      if (n.length < 2 && !_titles.contains(n)) return;
      if (_stopWords.contains(n)) return;
      if (n.codeUnitAt(n.length - 1) == 0x7684) return; // 的
      if ('了着过是在把被就都还又却才'.contains(n[n.length - 1])) {
        // 以助词/介词收尾的，几乎都是「笑了一声」「走到了」这类半截词
        if (n.length <= 3) return;
      }
      // 名字尾巴上是「说类动词的前半截」：「张三反」（反问道）、「李沉」（沉声道）
      if (_tailIsVerbPrefix(n)) return;
      hits[n] = (hits[n] ?? 0) + (said ? 10 : 1);
    }

    // (名字)(gap)(说类动词)。命中说类动词是最强证据：直接给 10 分。
    //
    // 名字组用**非贪婪**：`张三反问道` 必须切成「张三」+「反」+「问道」，
    // 贪婪会切出「张三反」，再被下面的「长名吞短名」当成正主，把「张三」删掉。
    for (final re in _verbNameRes) {
      for (final m in re.allMatches(text)) {
        bump(m.group(1)!, said: true);
      }
    }

    // 称呼
    for (final t in _titles) {
      var from = 0;
      while (true) {
        final i = text.indexOf(t, from);
        if (i < 0) break;
        from = i + t.length;
        if (_startsWithVerbStatic(text, i + t.length)) bump(t, said: true);
      }
    }

    // 段首的人名（「张三看着他。」）：单独 2~3 字 + 动词/在/把/被。
    // 只是辅证，不给 10 分 —— 段首的状语（「忽然间」）也会长成这样。
    for (final line in text.split('\n')) {
      final t = line.trimLeft();
      if (t.isEmpty) continue;
      final m = _headNameRe.matchAsPrefix(t);
      if (m == null) continue;
      bump(m.group(1)!);
    }

    // 只留「真的说过话」的名字：命中说类动词一次（=10 分）就够，
    // 光靠段首出现（1 分/次）要给至少 3 次——它随时可能是状语。
    //
    // 【为什么不按出现次数硬门槛】
    // 「张三反问道」这种证据只有一句，但一句话就足以证明张三开口了；
    // 而「雨下了一整夜」「站着一个人」永远不会挨着说类动词。
    hits.removeWhere((k, v) => v < 10 && !_titles.contains(k));

    // 长的优先：`张三丰` 命中时不要再算一次 `张三`
    final names = hits.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (var i = 0; i < names.length; i++) {
      for (var j = i + 1; j < names.length; j++) {
        if (names[i].contains(names[j]) && hits.containsKey(names[j])) {
          hits.remove(names[j]);
        }
      }
    }
    return hits;
  }

  /// 名字尾巴是某个说类动词的前半截（「张三反」→「反问道」），说明切错了。
  static bool _tailIsVerbPrefix(String n) {
    for (var cut = 1; cut <= 2 && cut < n.length; cut++) {
      final tail = n.substring(n.length - cut);
      for (final v in _verbs) {
        if (v.length > tail.length && v.startsWith(tail)) return true;
      }
    }
    return false;
  }

  static bool _startsWithVerbStatic(String s, [int start = 0]) {
    for (var gap = 0; gap <= 4; gap++) {
      final at = start + gap;
      if (at > s.length) break;
      for (final v in _verbs) {
        if (!s.startsWith(v, at)) continue;
        if (v.length == 1) {
          final idx = at + 1;
          final c = idx < s.length ? s.codeUnitAt(idx) : 0x0A;
          if (!_verbBoundaryUnits.contains(c)) continue;
        }
        return true;
      }
      if (at < s.length && _verbBreakUnits.contains(s.codeUnitAt(at))) {
        break;
      }
    }
    return false;
  }
}

/// 统计台词数，排出角色表（台词多的在前，界面直接用）。
List<Speaker> _rollUp(String text, List<SpeakerMark> marks) {
  final counts = <String, int>{};
  final sample = <String, String>{};
  for (final m in marks) {
    final s = m.speaker;
    if (s == null) continue;
    counts[s] = (counts[s] ?? 0) + 1;
    sample.putIfAbsent(s, () => m.text);
  }
  final list = counts.entries.toList()
    ..sort((a, b) {
      final c = b.value.compareTo(a.value);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
  return [
    for (final e in list)
      Speaker(id: e.key, name: e.key, lines: e.value, alt: const []),
  ];
}
