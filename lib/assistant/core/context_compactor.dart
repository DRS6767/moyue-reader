/// 自动上下文压缩：把「已经翻篇的对话」压成一段摘要，跟着会话走。
///
/// 【为什么需要】
/// v1.26.20 的 `clipHistory` 只是**截断**：更早的工具结果留 900 字、助手正文留
/// 1600 字。截断的问题不是丢细节，是丢**结论**——用户在第 3 轮说「以后都用
/// 第一人称写」，第 20 轮那句话早被砍成半句，模型就开始跑偏。
///
/// 这里换成摘要：当历史估算超过预算时，让模型把最早的那一段（连同上一次的
/// 摘要）压成「目标 / 已定设定 / 已完成 / 待办」四段，游标往前走，摘要跟着
/// 会话存盘。请求里只带「摘要 + 游标之后的原文」，token 稳定在一个量级，
/// 记忆却不会随条数蒸发。
///
/// 【几个刻意的取舍】
///   · 摘要塞进 **system 消息**，不单独造一条 system 夹在中间 —— DeepSeek 要求
///     system 必须在最前，夹在历史中间会被网关 400；
///   · 摘要**失败就放弃这一轮压缩**，退回截断。压缩不值得挡住用户的问题；
///   · 游标带一条**指纹**（被覆盖的最后一条消息），分支切换 / 重新生成把历史
///     改短了就作废重来，绝不让旧摘要骑在新历史上。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import '../../core/native.dart';
import '../../data/text_metrics_native.dart';
import 'llm_fc.dart';

/// 一段会话的滚动摘要。
class ContextSummary {
  /// 已经摘要掉的条数（会话消息序列的前 [covered] 条）。
  final int covered;

  final String text;

  /// 第 [covered] - 1 条消息的指纹，用来发现「历史被改了」。
  final int hash;

  final int at;

  const ContextSummary({
    required this.covered,
    required this.text,
    required this.hash,
    required this.at,
  });

  Map<String, dynamic> toJson() => {
    'covered': covered,
    'text': text,
    'hash': hash,
    'at': at,
  };

  factory ContextSummary.fromJson(Map<String, dynamic> j) => ContextSummary(
    covered: (j['covered'] as num?)?.toInt() ?? 0,
    text: j['text']?.toString() ?? '',
    hash: (j['hash'] as num?)?.toInt() ?? 0,
    at: (j['at'] as num?)?.toInt() ?? 0,
  );
}

/// 摘要的落盘：一个 json 装所有会话，够小（每段一两千字）。
class ContextSummaryStore {
  ContextSummaryStore._();
  static final ContextSummaryStore instance = ContextSummaryStore._();

  final Map<String, ContextSummary> _map = <String, ContextSummary>{};
  bool _loaded = false;
  File? _file;

  Future<File> _f() async {
    final c = _file;
    if (c != null) return c;
    final dir = Directory('${await Native.filesDir()}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    return _file = File('${dir.path}/summaries.json');
  }

  Future<void>? _loading;

  /// 读一次盘。
  ///
  /// 必须等它真的读完才能放行下面的人：早一版把 `_loaded = true` 放在 await
  /// 之前，第二个调用的会话拿到的是一张空表，接着 `_persist()` 把**别的会话
  /// 的摘要整条写没了**——用户换回旧会话，AI 就失忆了。
  Future<void> load() async {
    if (_loaded) return;
    final pending = _loading;
    if (pending != null) return pending;
    final f = _loading = _loadFromDisk();
    try {
      await f;
    } finally {
      _loading = null;
    }
  }

  Future<void> _loadFromDisk() async {
    try {
      final f = await _f();
      if (!await f.exists()) {
        _loaded = true;
        return;
      }
      final j = jsonDecode(await f.readAsString());
      if (j is Map) {
        j.forEach((k, v) {
          if (v is Map) {
            _map[k.toString()] = ContextSummary.fromJson(
              v.cast<String, dynamic>(),
            );
          }
        });
      }
    } catch (_) {
      // 文件坏了就当没摘要：最多多花一次摘要的钱，不影响回答。
    }
    _loaded = true;
  }

  Future<ContextSummary?> get(String sessionId) async {
    await load();
    return _map[sessionId];
  }

  Future<void> put(String sessionId, ContextSummary s) async {
    await load();
    _map[sessionId] = s;
    await _persist();
  }

  Future<void> drop(String sessionId) async {
    await load();
    if (_map.remove(sessionId) == null) return;
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final f = await _f();
      // 原子写：并发 put/drop 或写一半被杀都不会留下截断的 summaries.json。
      // 旧实现直接 writeAsString，文件损坏后 load 的 catch 会清空全部会话摘要。
      await atomicWriteString(
        f,
        jsonEncode({for (final e in _map.entries) e.key: e.value.toJson()}),
      );
    } catch (_) {}
  }

  @visibleForTesting
  void resetForTest() {
    _map.clear();
    _loaded = false;
    _file = null;
    _loading = null;
  }

  @visibleForTesting
  Future<void> useDirForTest(Directory dir) async {
    if (!await dir.exists()) await dir.create(recursive: true);
    _file = File('${dir.path}/summaries.json');
    _map.clear();
    _loaded = true;
  }
}

/// 纯计算部分：估算、找切点、拼转写。全静态，可直接测。
class ContextCompactor {
  /// 旧的固定提示词预算（token），保留给旧测试 / 未知窗口兜底。
  ///
  /// 24k 只是当年按 64k 窗口拍的保守值。现在会优先用上游 `/models` 返回的
  /// 上下文窗口，通过 [budgetForWindow] 算出可用预算；这个常量不再直接限制
  /// 主流程。
  static const int budgetTokens = 24000;

  /// 没检测到上游窗口时的默认窗口（128K）。比旧 24k 预算高 5 倍，能容纳
  /// 扒书时多轮目录 / 章节工具结果。
  static const int defaultContextWindow = 128000;

  /// 上下文窗口的硬上限，防止异常配置把预算撑到天文数字。
  static const int maxContextWindow = 2000000;

  /// 给模型留出的输出 / 系统提示 / 工具结果的安全余量。
  ///
  /// 预算不能把整个窗口都吃掉：还要放模型输出（用户设置的 maxTokens）、
  /// 系统提示词、本轮新增的工具结果。这里按「输出 + 8K」与「窗口 15%」
  /// 取较大值，窗口越大留出的安全垫越厚。
  static int budgetForWindow(int? contextWindow, {int maxOutputTokens = 4096}) {
    var window = contextWindow ?? 0;
    if (window <= 0) window = defaultContextWindow;
    if (window > maxContextWindow) window = maxContextWindow;
    final reserve = math.max(
      maxOutputTokens + 8192,
      (window * 0.15).round(),
    );
    final raw = window - reserve;
    if (raw < 8000) return 8000;
    if (raw > window) return window;
    return raw;
  }

  /// 用上一轮真实 `prompt_tokens / 估算 token` 的比例收紧/放宽估算预算。
  ///
  /// 估算只决定「离线估算值跟真实用量的比值」：真实比估算大（scale > 1），
  /// 同样的离线估算值要按比例缩预算，才能更早触发摘要；反之放宽。
  /// 比例夹在 0.5 ~ 2.0，防止单次异常 usage 把预算打到极端。
  static int applyEstimateScale(int nominalBudget, double estimateScale) {
    if (nominalBudget <= 0) return nominalBudget;
    var s = estimateScale;
    if (!s.isFinite || s <= 0) s = 1.0;
    if (s < 0.5) s = 0.5;
    if (s > 2.0) s = 2.0;
    final scaled = (nominalBudget / s).round();
    final lo = math.min(8000, nominalBudget);
    final hi = nominalBudget * 2;
    if (scaled < lo) return lo;
    if (scaled > hi) return hi;
    return scaled;
  }

  /// 最近几条**永不进摘要**：那是「这一问 + 刚拿到的工具结果」，压了必答错。
  static const int keepRecent = 8;

  /// 一次摘要最多读多少字。太长会自己撑爆上下文，得不偿失。
  static const int maxChunkChars = 18000;

  /// 摘要本身的上限：再长就说明压得不够狠。
  static const int maxSummaryChars = 1600;

  /// 粗略估算 token：中日韩字符按 1 token，其余按 3.6 字符 ≈ 1 token。
  ///
  /// 不追求准（没人能离线算准 BPE），只要求「不会低估一半」——低估会把
  /// 请求直接顶到 400。
  static int estimateTokens(String s) {
    if (s.isEmpty) return 0;
    // 【批 129】长串（工具结果 / 章节正文 / 长历史）走 Rust 单遍码点扫描：
    // 每轮对话压缩规划都要扫全部历史，Dart 逐码元分支在长文本上占明显
    // 时间；短串仍留 Dart，避免 FFI 编码/拷贝的固定开销。口径逐字一致。
    if (s.length >= kNativeTokensMinChars) {
      final v = nativeEstimateTokens(s);
      if (v != null) return v;
    }
    var cjk = 0;
    var other = 0;
    // 【批 79】按 UTF-16 码元走，替代 `runes` 迭代器：上下文估算每轮都会扫
    // 全部历史消息，这里几乎都是 BMP 中文（含大量工具结果），省掉逐 rune
    // 分配/解码。代理对仍合成一个码点计数，与 runes 口径一致。
    final u = s.codeUnits;
    for (var i = 0; i < u.length; i++) {
      final r = u[i];
      if (r >= 0xD800 && r <= 0xDBFF && i + 1 < u.length) {
        final lo = u[i + 1];
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          other++;
          i++;
          continue;
        }
      }
      final wide =
          (r >= 0x2E80 && r <= 0x9FFF) || // CJK
          (r >= 0xAC00 && r <= 0xD7AF) || // 韩
          (r >= 0x3040 && r <= 0x30FF) || // 日
          (r >= 0xF900 && r <= 0xFAFF) ||
          (r >= 0xFF00 && r <= 0xFFEF); // 全角标点
      if (wide) {
        cjk++;
      } else {
        other++;
      }
    }
    return cjk + (other / 3.6).ceil();
  }

  static int estimateMessages(Iterable<ChatMessage> msgs) {
    var n = 0;
    for (final m in msgs) {
      n += 4; // 角色 / 分隔符的固定开销
      n += estimateTokens(m.content);
      if (m.reasoning.isNotEmpty) n += estimateTokens(m.reasoning) ~/ 3;
      for (final c in m.toolCalls) {
        n += 8 + estimateTokens(c.name) + estimateTokens(c.arguments);
      }
    }
    return n;
  }

  /// 消息指纹：用来判断「游标底下的历史还是不是当初那段」。
  ///
  /// 用自己写的 FNV-1a，**不能用 `Object.hash` / `hashCode`**：Dart 的字符串
  /// hash 由进程级随机种子决定，同一个字符串两次启动算出来的值不同。而指纹要
  /// 跟着摘要写进磁盘 —— 用 `hashCode` 的话，每次冷启动都对不上，摘要永远被
  /// 判成「历史变了」然后重压一遍，白花一次调用。
  static int fingerprint(ChatMessage m) =>
      stableHash('${m.role}\u0000${m.content}');

  /// FNV-1a（32 位），按 UTF-16 码元。跨进程 / 跨设备结果一致。
  static int stableHash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  /// 这一轮应该把前多少条吃掉做摘要？返回 null 表示不用压。
  ///
  /// 三道边界，缺一条就会 400：
  ///   1. 不能把 `tool` 结果和它的 `assistant(tool_calls)` 拆到两边；
  ///   2. 不能以带 `tool_calls` 的 assistant 结尾（它的结果还在后面）；
  ///   3. 一次最多读 [maxChunkChars] 字。
  static int? nextSplit(
    List<ChatMessage> tail, {
    int budget = budgetTokens,
    int keepRecentCount = keepRecent,
    int maxChars = maxChunkChars,
    bool force = false,
  }) {
    if (tail.length <= keepRecentCount + 1) return null;
    if (!force && estimateMessages(tail) <= budget) return null;

    var split = tail.length - keepRecentCount;

    // 3) 字数上限：从头累加，装不下就停在整条上。
    var chars = 0;
    var end = 0;
    while (end < split &&
        (end == 0 || chars + tail[end].content.length <= maxChars)) {
      chars += tail[end].content.length;
      end++;
    }
    if (end > 0 && end < split) split = end;

    // 1) 别把 tool 结果和它的 assistant 拆开
    while (split > 1 && tail[split].role == 'tool') {
      split--;
    }
    // 2) 别让 chunk 以「带 tool_calls 的 assistant」结尾
    while (split > 1 && tail[split - 1].toolCalls.isNotEmpty) {
      split--;
    }
    if (split < 1) return null;
    return split;
  }

  /// 尾巴也超预算时，从头部再切掉一些（摘要失败了才走到这里）。
  ///
  /// 保留最近 [keepRecent] 条不动；再往前按条切，切完同样要挪过孤儿 tool。
  static int fitBudget(
    List<ChatMessage> all,
    int start, {
    int budget = budgetTokens,
    int keepRecentCount = keepRecent,
  }) {
    if (start >= all.length) return all.length;
    if (estimateMessages(all.sublist(start)) <= budget) return start;
    var s = all.length - keepRecentCount;
    if (s < start) s = start;
    s = dropOrphanTools(all, s);
    // 压到最近 keepRecent 条还超预算（比如单条就是 20k 字）：认了。再切就
    // 只剩一句 user 没有上下文，模型答得比不带历史更离谱。
    return s;
  }

  /// 把窗口起点挪过开头的「孤儿 tool 消息」。
  ///
  /// 条数上限是硬切：`all.length - limit` 可能正好落在
  /// 「assistant(tool_calls) → tool 结果」中间。那样发出去的第一条是没有对应
  /// 调用的 tool 消息，网关直接 400，而错误信息通常只说「参数不合法」，
  /// 根本看不出是自己切错了。往前挪过它们，等于把那一整对都丢掉。
  static int dropOrphanTools(List<ChatMessage> all, int start) {
    var i = start < 0 ? 0 : (start > all.length ? all.length : start);
    while (i < all.length && all[i].role == 'tool') {
      i++;
    }
    return i;
  }

  /// 给摘要模型的系统提示词。
  static const String systemPrompt =
      '你是对话压缩器。把用户提供的历史对话压成一份**给另一个 AI 看的**工作摘要，'
      '它会带着这份摘要继续和用户聊。\n'
      '只输出摘要正文，不要寒暄、不要解释你在做什么。用这四段，没有内容就写「无」：\n'
      '【用户目标】他到底要做什么（写什么书、解决什么问题）。\n'
      '【已定事实】用户明确说过的偏好与设定：人称、文风、禁忌、书名、人物名、'
      '已经确认过的结论。**原话里的关键短句要保留**，不要改写成语义相近的词。\n'
      '【已完成】已经做完并生效的动作：下载了哪本书、存了哪个文件（带文件名）、'
      '改了哪一章。\n'
      '【待办】说好但还没做的、用户明确要求下次继续的。\n'
      '硬要求：不超过 800 字；不要编造没出现过的事；不要复述闲聊。';

  /// 把「上一次的摘要 + 新一段原文」拼成摘要模型的输入。
  static String buildInput(String previous, List<ChatMessage> chunk) {
    final sb = StringBuffer();
    if (previous.trim().isNotEmpty) {
      sb.writeln('【已有摘要】');
      sb.writeln(previous.trim());
      sb.writeln();
      sb.writeln('【需要并入摘要的新对话】');
    } else {
      sb.writeln('【需要压缩的对话】');
    }
    for (final m in chunk) {
      final who = switch (m.role) {
        'user' => '用户',
        'assistant' => 'AI',
        'tool' => '工具结果',
        _ => m.role,
      };
      var text = m.content.trim();
      // 单条转写限 700 字：真正重要的设定通常在开头几句，长工具结果里的
      // 细节（一整章正文）压进摘要也没有意义。
      if (text.length > 700) {
        final cut = clipSafe(text, 700);
        text = '$cut……（后略 ${text.length - cut.length} 字）';
      }
      if (m.toolCalls.isNotEmpty) {
        final names = m.toolCalls.map((c) => c.name).join('、');
        text = '$text〔调用工具：$names〕';
      }
      if (text.isEmpty) continue;
      sb.writeln('$who：$text');
    }
    sb.writeln();
    sb.writeln('把上面的内容（如果给了已有摘要，就把它和新对话合并）压成四段摘要。');
    return sb.toString();
  }

  /// 安全截断到 [max] 个 UTF-16 码元：切点若落在代理对中间（emoji /
  /// 扩展区汉字），退回一位，避免留下半个代理导致的乱码/编码异常。
  static String clipSafe(String s, int max) {
    if (s.length <= max) return s;
    var end = max < 0 ? 0 : max;
    if (end > 0) {
      final c = s.codeUnitAt(end - 1);
      if (c >= 0xD800 && c <= 0xDBFF) end--;
    }
    return s.substring(0, end);
  }
}
