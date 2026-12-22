/// AI 助手 · 整本书摘要
///
/// 【为什么做成工具而不是让模型自己一章章读】
/// 一本 700 章的小说，模型自己 `read_book_text` 一章章读要几十上百轮往返，
/// 早就撞上轮数上限、还把上下文挤爆。这里把「批量读 → 分段小模型摘要 →
/// 归并成一份大纲」这条流水线收进一个工具调用里，模型只拿最后那份结果。
///
/// 采样策略：章太多时不逐章读，而是**均匀抽样**（覆盖开头、中段、结尾）
/// 再分组成几批，每批交给一次小模型摘要，最后把各段摘要拼成全书概览。
/// 这样既照顾「整本书讲了什么」，又不至于为了读全本烧掉几百万 token。
library;

import '../../data/chapter_source.dart';
import '../../data/models.dart' show ShelfItem;
import '../../main.dart' show app;
import '../core/llm_fc.dart';
import '../config/profile_store.dart';
import 'tool.dart';

class SummarizeTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'summarize_book',
      description:
          '给书架上的一本书生成**全书概览 / 大纲 / 剧情梗概**（只读，不改书）。\n'
          '【什么时候用】用户说「这本书讲了什么 / 帮我概括一下这本书 / 全书剧情大纲 / '
          '值不值得看」。\n'
          '【怎么工作】它会在后台均匀抽样若干章、分批摘要再归并，所以能覆盖整本书而'
          '不是只看开头。章数很多时是**抽样**（开头/中段/结尾都取到），不是逐字读完 —— '
          '回答里会说明覆盖了多少章、是抽样还是全读。\n'
          '【参数】`book` 书名（可模糊）；`chapters` 最多读多少章（默认 40，够写概览了，'
          '想更细可调大，但会更慢）；`focus` 可选，指定「人物线 / 感情线 / 主线剧情」'
          '之类关注点。',
      schema: objectSchema(
        {
          'book': {'type': 'string', 'description': '书名（可模糊匹配书架）'},
          'chapters': {
            'type': 'integer',
            'description': '最多抽样读多少章，默认 40，上限 200',
          },
          'focus': {
            'type': 'string',
            'description': '可选：重点关注什么，如「人物关系」「主线剧情」「感情线」',
          },
        },
        required: ['book'],
      ),
      handler: (a) async {
        final title = a.str('book');
        if (title == null || title.trim().isEmpty) {
          return OpResult.fail('要总结哪本书？给个书名。');
        }
        final cap = (a.integer('chapters') ?? 40).clamp(5, 200);
        final focus = (a.str('focus') ?? '').trim();

        final profile = ProfileStore.instance.active;
        if (profile == null || profile.baseUrl.trim().isEmpty) {
          return OpResult.fail('还没配置 AI 接口，没法做摘要。');
        }

        final item = _resolveBook(title);
        if (item == null) {
          return OpResult.fail('书架里没有找到「$title」。');
        }
        final resolved = await app.ensureToc(item);
        final total = resolved.chapters.length;
        if (total == 0) {
          return OpResult.fail('《${resolved.book.name}》还没有目录，读不了正文。');
        }

        // 均匀抽样：保证开头、中段、结尾都被覆盖
        final picks = sampleChapterIndexes(total, cap);
        final sampled = picks.length < total;

        // 分批（每批 ~6 章）摘要，控制单次上下文
        const perBatch = 6;
        final batches = <List<int>>[];
        for (var i = 0; i < picks.length; i += perBatch) {
          batches.add(picks.sublist(i, (i + perBatch).clamp(0, picks.length)));
        }

        final client = LlmFcClient(
          baseUrl: profile.baseUrl,
          apiKey: profile.apiKey,
          model: profile.model,
          maxTokens: 900,
          timeout: const Duration(minutes: 3),
        );

        final sectionSummaries = <String>[];
        var readChapters = 0;
        var failedBatches = 0;
        try {
          for (var bi = 0; bi < batches.length; bi++) {
            final idxs = batches[bi];
            final pieces = <String>[];
            for (final idx in idxs) {
              final text = await _readChapter(resolved, idx);
              if (text == null || text.trim().isEmpty) continue;
              readChapters++;
              // 单章只取前 2500 字喂摘要，长章后半段信息密度通常下降
              final clip = text.length > 2500
                  ? '${text.substring(0, 2500)}…'
                  : text;
              pieces.add(
                '【第 ${idx + 1} 章 · ${resolved.chapters[idx].name}】\n$clip',
              );
            }
            if (pieces.isEmpty) {
              failedBatches++;
              continue;
            }
            a.progress(
              '已读 $readChapters/${picks.length} 章，正在归纳第 ${bi + 1}/${batches.length} 段…',
            );
            final buf = StringBuffer();
            try {
              await client.streamChat(
                [
                  ChatMessage.system(
                    '你是专业的小说编辑，帮读者写一段客观的剧情摘要。'
                    '只依据给定的章节正文，不编造。用中文，200~350 字，'
                    '讲清这一段发生了什么、涉及哪些人物、推进了什么。'
                    '${focus.isNotEmpty ? '读者特别关注：$focus，请侧重这部分。' : ''}',
                  ),
                  ChatMessage.user(
                    '以下是《${resolved.book.name}》的部分章节正文（共 $total 章，'
                    '本次抽样章节）：\n\n${pieces.join('\n\n')}',
                  ),
                ],
                tools: const [],
                temperature: 0.2,
                onDelta: buf.write,
              );
            } catch (_) {
              failedBatches++;
              continue;
            }
            final s = buf.toString().trim();
            if (s.isNotEmpty) sectionSummaries.add(s);
          }

          if (sectionSummaries.isEmpty) {
            return OpResult.fail(
              '《${resolved.book.name}》的正文没读到（可能都是付费章 / 需要登录 / 源站已改版），'
              '没法做摘要。可以先在阅读器里打开试读一章看看能不能出正文。',
            );
          }

          // 归并
          a.progress('各段摘要已就绪，正在汇总成全书概览…');
          final finalBuf = StringBuffer();
          await client.streamChat(
            [
              ChatMessage.system(
                '你是专业的小说编辑。下面是同一本书按顺序分段得到的若干段剧情摘要，'
                '请把它们整理成一份连贯的**全书概览**：先用 3~5 句话总述整体故事、'
                '类型与基调，再分点列出主要人物、主线脉络、看点。不编造，'
                '合并重复、按时间顺序理顺。中文，400~700 字。'
                '${focus.isNotEmpty ? '读者特别关注：$focus，请着重展开。' : ''}',
              ),
              ChatMessage.user(
                '《${resolved.book.name}》（作者 ${resolved.book.author}，共 $total 章'
                '${sampled ? '，本次抽样阅读 $readChapters 章' : '，已读 $readChapters 章'}）：\n\n'
                '${sectionSummaries.map((s) => '— $s').join('\n\n')}',
              ),
            ],
            tools: const [],
            temperature: 0.3,
            onDelta: finalBuf.write,
          );

          final overview = finalBuf.toString().trim();
          if (overview.isEmpty) {
            // 归并失败就把分段摘要原样给出去，别让用户白等
            return OpResult.ok(
              '《${resolved.book.name}》分段剧情摘要（汇总失败，先给分段版）：\n\n'
              '${sectionSummaries.join('\n\n')}',
              data: {
                'book': resolved.book.name,
                'total_chapters': total,
                'read_chapters': readChapters,
                'sampled': sampled,
              },
            );
          }

          final coverNote = sampled
              ? '（共 $total 章，**抽样**读了 $readChapters 章，覆盖开头/中段/结尾）'
              : '（共 $total 章，读了 $readChapters 章）';
          final failNote = failedBatches > 0
              ? '，$failedBatches 段因网络原因没归纳入'
              : '';
          return OpResult.ok(
            '《${resolved.book.name}》全书概览$coverNote$failNote：\n\n$overview',
            data: {
              'book': resolved.book.name,
              'author': resolved.book.author,
              'total_chapters': total,
              'read_chapters': readChapters,
              'sampled': sampled,
              'overview': overview,
              'focus': focus,
            },
          );
        } finally {
          client.abort();
        }
      },
    ),
  ];

  /// 均匀抽样：把 [0, total) 均分成 cap 段，每段取中点（含首尾）。
  static List<int> sampleChapterIndexes(int total, int cap) {
    if (total <= cap) return [for (var i = 0; i < total; i++) i];
    final out = <int>{0, total - 1};
    for (var i = 1; i < cap - 1; i++) {
      final idx = ((i + 0.5) * total / cap).floor().clamp(0, total - 1);
      out.add(idx);
    }
    final list = out.toList()..sort();
    return list;
  }

  static ShelfItem? _resolveBook(String wanted) {
    final key = wanted.trim();
    if (key.isEmpty) return null;
    // 先精确标题，再包含
    ShelfItem? contains;
    for (final it in app.shelf) {
      final name = it.book.name;
      if (name == key) return it;
      if (contains == null && name.contains(key)) contains = it;
    }
    return contains;
  }

  static Future<String?> _readChapter(ShelfItem item, int index) async {
    try {
      if (index < 0 || index >= item.chapters.length) return null;
      final lines = await loadChapterLines(item, index);
      return lines.join('\n');
    } catch (_) {
      return null;
    }
  }
}

class _FnTool extends Tool {
  _FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
  });
  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;
  @override
  bool get destructive => false;
  @override
  Map<String, dynamic> get parametersSchema => schema;
  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}
