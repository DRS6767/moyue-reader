/// AI 助手 · 一次性速问（阅读内嵌 AI 用）
///
/// 和 [AssistantAgent] 的区别：
///  - **不带工具**：只做文本处理，不会翻页或下载，不会误动阅读器；
///  - **不进会话历史**：选一段文字问「这句什么意思」，不该污染主对话；
///  - 直接把「系统提示 + 用户内容」发出去，流式回调。
///
/// 这样阅读内嵌入口和主对话互不干扰：关掉对话框，主会话一个字都没变。
library;

import '../config/profile.dart';
import 'llm_fc.dart';

/// 阅读内嵌 AI 的动作类型
enum InlineAiAction {
  /// 概括这段在讲什么
  summarize,

  /// 翻译（中→英 / 英→中 自动判断）
  translate,

  /// 解析难句、典故、术语
  explain,

  /// 写一条可以存成批注的短评
  annotate,
}

class InlineAiPreset {
  final InlineAiAction action;
  final String label;
  final String system;
  final int maxTokens;

  const InlineAiPreset({
    required this.action,
    required this.label,
    required this.system,
    this.maxTokens = 512,
  });

  /// 四个动作的提示词。都要求「只输出结果，不要客套」，
  /// 因为结果要直接贴到用户眼前，甚至是直接存成批注。
  static const List<InlineAiPreset> all = [
    InlineAiPreset(
      action: InlineAiAction.summarize,
      label: '概括',
      system:
          '你是阅读助手。用一到两句中文概括用户给你的这段文字在说什么，'
          '不要复述原句、不要加"这段话讲了"之类的开场，直接给结论。60 字以内。',
      maxTokens: 200,
    ),
    InlineAiPreset(
      action: InlineAiAction.translate,
      label: '翻译',
      system:
          '你是翻译。判断用户给的文字是什么语言：'
          '中文就译成自然的英文，其它语言就译成自然的中文。'
          '只输出译文，不要解释、不要加引号、不要重复原文。',
      maxTokens: 800,
    ),
    InlineAiPreset(
      action: InlineAiAction.explain,
      label: '解析',
      system:
          '你是文学/语言解析助手。解释用户给的这段文字里：生僻词、典故、'
          '比喻、歧义句。分条列，每条一句话，总共不超过 4 条。'
          '没有可解释的就直接说"这段没有需要解释的地方"。',
      maxTokens: 500,
    ),
    InlineAiPreset(
      action: InlineAiAction.annotate,
      label: '写批注',
      system:
          '你是读书笔记助手。针对用户给的这段文字写一条简短的批注，'
          '像读者随手写在页边的感想：可以点到写法、情绪、和上下文的呼应。'
          '一到两句，不超过 60 字，不要复述原文，不要"这段话"开头。',
      maxTokens: 200,
    ),
  ];

  static InlineAiPreset of(InlineAiAction a) =>
      all.firstWhere((e) => e.action == a);
}

/// 一次速问：返回完整文本；[onDelta] 逐字回调。
class QuickAsk {
  /// [context] 是给模型的上下文（书名、章节名），可为空。
  static Future<String> run({
    required AiProfile profile,
    required InlineAiPreset preset,
    required String text,
    String context = '',
    void Function(String chunk)? onDelta,
  }) async {
    final c = LlmFcClient(
      baseUrl: profile.baseUrl,
      apiKey: profile.apiKey,
      model: profile.model,
      maxTokens: preset.maxTokens,
      timeout: const Duration(seconds: 90),
    );
    final sys = StringBuffer(preset.system);
    if (context.trim().isNotEmpty) {
      sys.write('\n\n【上下文】${context.trim()}');
    }
    try {
      final r = await c.streamChat(
        [ChatMessage.system(sys.toString()), ChatMessage.user(text)],
        // 故意不传 tools：这条链路只做文本处理
        temperature: preset.action == InlineAiAction.translate ? 0.2 : 0.6,
        onDelta: onDelta,
      );
      final out = r.content.trim();
      if (out.isEmpty) throw LlmFcException('模型没有返回内容');
      return out;
    } finally {
      c.dispose();
    }
  }

  /// 整章总结答疑用：把整章正文压进去，问一个具体问题（可为空 = 总结）
  static Future<String> askAboutChapter({
    required AiProfile profile,
    required String bookTitle,
    required String chapterName,
    required String chapterText,
    String question = '',
    void Function(String chunk)? onDelta,
  }) async {
    // 单章几十万字塞不进去；截到 12000 字，够覆盖常规章节的绝大部分内容。
    // 超长章只看前半段，并如实告诉模型「后面还有」。
    const limit = 12000;
    final truncated = chapterText.length > limit;
    final body = truncated ? chapterText.substring(0, limit) : chapterText;
    final q = question.trim();

    return run(
      profile: profile,
      preset: InlineAiPreset(
        action: InlineAiAction.summarize,
        label: q.isEmpty ? '总结本章' : '就本章提问',
        system: q.isEmpty
            ? '你是阅读助手。用中文总结这一章：发生了什么、人物关系怎么变、'
                  '有没有关键伏笔。分 3~5 条短句，不要长篇大论。'
            : '你是阅读助手。根据用户提供的本章正文回答他的问题。'
                  '只用正文里有的信息；正文没写的就直说"这一章没有写到"。'
                  '回答简洁，不要客套开场。',
        maxTokens: 900,
      ),
      context:
          '《$bookTitle》· $chapterName${truncated ? '（正文过长，只给了前 $limit 字）' : ''}',
      text: q.isEmpty ? body : '【本章正文】\n$body\n\n【问题】$q',
      onDelta: onDelta,
    );
  }
}
