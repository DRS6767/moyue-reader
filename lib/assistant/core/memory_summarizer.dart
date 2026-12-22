/// 每轮对话结束后的「记忆总结」：把这一轮里**以后还用得上**的信息提炼出来，
/// 归到固定的四个分区写进 AI 记忆.md。
///
/// 【为什么用一次独立的模型调用，而不是让主对话顺手记】
/// 主对话的注意力在「怎么把这件事办成」，不会主动停下来分门别类地记笔记；
/// 就算在系统提示里要求了，弱模型也常忘。单独一次「只做提炼」的调用，配上
/// 一小段固定格式的输出要求，稳定得多，而且不占用主对话的上下文预算。
///
/// 【为什么不阻塞用户】
/// 它在 `AgentRunner` 里是 `unawaited` 的后台任务：这一轮答案已经给用户了，
/// 总结慢一点、失败一次都不影响他。失败就当这轮没记，绝不冒泡成错误。
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../config/profile.dart';
import 'agent_memory.dart';
import 'llm_fc.dart';

/// 提炼结果的解析：把模型输出按「分区标签: 内容」拆出来。
///
/// 纯函数，便于单测。宽容度做足，因为免费模型常常不老实按格式：
///   · 允许标签前后带 `【】`、`**`、`-`、`#`、中英文冒号、空格；
///   · 一行里只认**第一个**标签，多标签混在一行的按第一个算；
///   · 认不出的行丢弃（宁可少记，不能把废话塞进记忆）。
final RegExp _kExtractLeadRe = RegExp(r'^[#>*\-+•\s]+');
final RegExp _kExtractLineRe = RegExp(r'^([^:：]{2,10})[:：]\s*(.+)$');

List<({String section, String content})> parseMemoryExtract(String raw) {
  final out = <({String section, String content})>[];
  for (final rawLine in raw.split('\n')) {
    var line = rawLine.trim();
    if (line.isEmpty) continue;
    // 去列表 / 强调 / 标题记号
    line = line
        .replaceAll(_kExtractLeadRe, '')
        .replaceAll('**', '')
        .replaceAll('【', '')
        .replaceAll('】', '')
        .trim();
    if (line.isEmpty) continue;
    // 标签: 内容（中英文冒号都认）
    final m = _kExtractLineRe.firstMatch(line);
    if (m == null) continue;
    final label = m.group(1)!.trim();
    final content = m.group(2)!.trim();
    if (content.isEmpty) continue;
    final section = classifySection(label);
    if (section == null) continue;
    out.add((section: section, content: content));
  }
  return out;
}

/// 把模型给的标签映射到固定分区。认不出返回 null。
String? classifySection(String label) {
  final l = label.toLowerCase();
  if (l.contains('习惯') || l.contains('偏好') || l.contains('habit')) {
    return '用户习惯';
  }
  if (l.contains('资源') ||
      l.contains('站') ||
      l.contains('入口') ||
      l.contains('源') ||
      l.contains('url') ||
      l.contains('链接')) {
    return '资源站与入口';
  }
  if (l.contains('抓') || l.contains('书') || l.contains('book')) {
    return '抓过的书';
  }
  if (l.contains('备注') ||
      l.contains('其他') ||
      l.contains('其它') ||
      l.contains('note') ||
      l.contains('总结')) {
    return '其他备注';
  }
  return null;
}

/// 总结用的系统提示。刻意短、条款化 —— 长提示会让弱模型跑偏。
const String memorySummarySystem = '''
你是一个「记忆提炼器」。给你一段刚结束的对话，你的唯一任务是：从中找出**以后这个 AI 助手再服务同一个用户时还用得上**的长期信息，按固定格式输出。

只输出下面这种一行一条的格式，不要任何解释、不要编号、不要 markdown 代码块：
用户习惯: （用户稳定的偏好、口味、称呼、雷点、常用说法；没有就不写这一行）
资源站与入口: （好用/能稳定抓到书的站点或具体 URL、失效的源；只记对话里真实出现过的）
抓过的书: （书名 + 已抓到第几卷/第几章 + 来源站；没有就不写）
其他备注: （不属于上述三类、但确实值得长期记住的事实）

硬规则：
- 只记「长期有效」的，一次性的（今天问天气、临时让改个错字）一律不记。
- 每条一句话、陈述句、不超过 40 字。不要复述对话，只给结论。
- 拿不准、或这段对话没有任何可长期记忆的信息时，直接输出空（什么都不写）。
- 绝不要编造对话里没出现过的站名、书名、偏好。
''';

class MemorySummarizer {
  MemorySummarizer._();

  /// 正在跑就不重复起（用户可能连续问好几轮，别叠加一堆提炼请求）。
  static bool _busy = false;

  /// 上一次提炼结束的时间点。用来做**冷却**：连续追问时，中间几轮往往是
  /// 「再改个错字 / 稍微长一点」这种没有新信息的对话，每轮都提炼等于白烧
  /// 一次接口调用（免费源还可能被限流）。冷区内的轮次直接跳过，等下一轮。
  static DateTime? _lastRunAt;

  /// 冷却时长（默认 60 秒）。
  ///
  /// 取 60 秒而不是更长：一轮对话本身常要几十秒（工具调用、扒书），所以真正
  /// 被冷却挡掉的只会是「快速连发的一句话追问」，那种轮次多半没有新信息。
  static const Duration cooldown = Duration(seconds: 60);

  /// 提炼并写入记忆。失败静默（记忆是锦上添花，绝不能影响主流程）。
  ///
  /// [profile] 用来新建一个**独立**的短连接 —— 不复用主对话的 client：
  /// 那个 client 的主生命周期已经结束，还可能被 abort，用它只会互相拖累。
  static Future<void> run({
    required AiProfile profile,
    required String userText,
    required String answer,
  }) async {
    if (_busy) return;
    if (userText.trim().isEmpty && answer.trim().isEmpty) return;
    // 冷却内跳过：既省一次调用，也不至于把同一段对话反复回炉。
    final now = DateTime.now();
    final last = _lastRunAt;
    if (last != null && now.difference(last) < cooldown) return;
    _busy = true;
    LlmFcClient? client;
    try {
      client = LlmFcClient(
        baseUrl: profile.baseUrl,
        apiKey: profile.apiKey,
        model: profile.model,
        maxTokens: 512,
        timeout: const Duration(seconds: 45),
      );
      final buf = StringBuffer();
      await client.streamChat(
        [
          ChatMessage.system(memorySummarySystem),
          ChatMessage.user(
            '【本轮用户说】\n${_clip(userText, 1200)}\n\n'
            '【AI 的回答】\n${_clip(answer, 2400)}',
          ),
        ],
        tools: const [],
        temperature: 0.15,
        onDelta: buf.write,
      );
      final items = parseMemoryExtract(buf.toString());
      if (items.isEmpty) return;
      for (final it in items) {
        await AgentMemory.instance.remember(it.section, it.content);
      }
    } catch (_) {
      // 提炼失败：这轮不记，下次对话再说。绝不影响用户。
    } finally {
      client?.abort(); // 释放连接
      _busy = false;
      _lastRunAt = DateTime.now();
    }
  }

  /// 测试用：清掉冷却与忙碌标记。
  @visibleForTesting
  static void resetForTest() {
    _busy = false;
    _lastRunAt = null;
  }

  /// 只为了给提炼器看的那点上下文，超长截断。
  static String _clip(String s, int max) {
    final t = s.trim();
    return t.length <= max ? t : '${t.substring(0, max)}…';
  }
}
