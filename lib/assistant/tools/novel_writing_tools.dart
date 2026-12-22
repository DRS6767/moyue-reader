/// 写作工具：给 AI 读写「作品」的完整权限。
///
/// 【为什么单独一支，不并进 BookReadTools】
/// 书架上的书是**用户读的**（只读，见 book_read_tools 的注释）；
/// 写作模块是**用户和 AI 一起写的**。两者的权限模型完全相反 ——
/// 混在一起，AI 迟早会把「改稿」的写权限用到抓来的书上。
///
/// 【为什么文件名是 novel_writing_tools 而不是 writing_tools】
/// `writing_tools.dart` 已被「手工扒书逐章写入」（`ManualScrapeTools`）占用。
/// 两者语义完全不同（一个往书架写抓来的正文，一个写用户自己的作品），
/// 刻意分开两个文件、两支工具，免得模型选错工具去改用户的书架。
///
/// 【11 个工具的分工】
///   读：list_works / get_work / read_chapter / chapter_outline
///   写：create_work / create_chapter / write_chapter / revise_paragraph /
///       manage_chapter
///   上下文：update_context（写）/ get_context（读）
///
/// 【三条硬规矩】
///  1. **一次只写一章**，不提供「一键生成 20 章」：那样上下文必爆，用户也
///     没法中途干预（deepwrite 的实证：建书只建第一卷 + 第一章，其后靠
///     `chapter.create` 逐条加）。
///  2. **整篇覆盖必须带 `baseRevision`**（乐观锁）：模型读了一章、想了半分钟、
///     期间用户自己改了两句，覆盖回去就是静默丢稿。
///  3. **改段落按段序号**，落库拼回整篇，其余字节一个不动。
library;

import '../../writing/models.dart';
import '../../writing/paragraphs.dart';
import '../../writing/store.dart';
import 'tool.dart';

class WritingTools {
  /// [store] 只为测试注入；不传就用全局那份（`files/writing/`）。
  WritingTools({WritingStore? store}) : _storeOverride = store;

  /// 测试注入的仓库；null = 用全局那份。
  final WritingStore? _storeOverride;

  /// 生产用：全部工具（全局仓库）。
  static List<Tool> all() => WritingTools().tools();

  /// 该实例的一整套工具。测试里 `WritingTools(store: 临时仓库).tools()`。
  List<Tool> tools() {
    final store = _storeOverride;
    Future<WritingStore> s() async => store ?? await ensureWritingStore();
    return <Tool>[
      // ------------------------------- 读 -------------------------------
      FnTool(
        name: 'writing_list_works',
        description:
            '列出用户所有「作品」（他自己写的 / 让你帮他写的，不是书架上的书）。'
            '返回每本的书名、类型、已写章数 / 规划章数、最近更新时间。\n'
            '用户说「我的小说 / 我写的那本 / 帮我接着写」但没说清是哪本时，先调它。',
        schema: objectSchema(const {}),
        handler: (a) async {
          final st = await s();
          if (st.works.isEmpty) {
            return OpResult.ok('还没有作品，可以用 writing_create_work 建一本。');
          }
          final lines = <String>[];
          for (final w in st.works) {
            final n = st.chapters(w.id).length;
            lines.add(
              '${w.title}（${w.type.label}，$n/${w.plannedChapterCount > 0 ? w.plannedChapterCount : '?'} 章，'
              '${_ago(w.updatedAt)}）',
            );
          }
          return OpResult.ok(
            '共 ${st.works.length} 本：\n${lines.join('\n')}',
            data: {
              'works': [
                for (final w in st.works)
                  {
                    'id': w.id,
                    'title': w.title,
                    'type': w.type.wire,
                    'chapters': st.chapters(w.id).length,
                    'planned': w.plannedChapterCount,
                    'updated': w.updatedAt.toIso8601String(),
                  },
              ],
            },
          );
        },
      ),

      FnTool(
        name: 'writing_get_work',
        description:
            '看一本作品的详情与**章节清单**（每章：序号、章名、字数、有没有章卡）。'
            '想动某一章之前先用它拿章节列表，别凭猜。\n'
            '`work` 给作品 id 或书名（可模糊）。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名（可模糊）'},
          },
          required: ['work'],
        ),
        handler: (a) async {
          final st = await s();
          final w = st.findWork(a.str('work') ?? '');
          if (w == null) return OpResult.fail('没有找到这本作品。');
          final list = st.chapters(w.id);
          final b = StringBuffer()
            ..writeln(
              '《${w.title}》${w.type.label}·${w.status.label}'
              '（${list.length}/${w.plannedChapterCount > 0 ? w.plannedChapterCount : '?'} 章）',
            );
          if (w.genre.trim().isNotEmpty) b.writeln('题材：${w.genre}');
          if (w.synopsis.trim().isNotEmpty) {
            b.writeln('简介：${_clip(w.synopsis, 200)}');
          }
          if (w.worldContext.trim().isNotEmpty) {
            b.writeln('世界观/风格：${_clip(w.worldContext, 300)}');
          }
          if (list.isEmpty) {
            b.writeln('还没有章节。');
          } else {
            for (final c in list) {
              b.writeln(
                '${c.order + 1}. ${c.title}（${c.charCount} 字${c.hasCard ? '，有章卡' : ''}）',
              );
            }
          }
          return OpResult.ok(
            b.toString().trim(),
            data: {
              'work': w.toJson(),
              'chapters': [
                for (final c in list)
                  {
                    'id': c.id,
                    'order': c.order,
                    'title': c.title,
                    'chars': c.charCount,
                    'has_card': c.hasCard,
                    'revision': c.revision,
                  },
              ],
            },
          );
        },
      ),

      FnTool(
        name: 'writing_read_chapter',
        description:
            '读某章正文。长章默认只取前 4000 字，要接着看就把 `offset` 传上一轮的末尾位置。\n'
            '**改段落之前先用 writing_chapter_outline 拿段序号**，不要凭 read 的结果猜。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {'type': 'string', 'description': '章序号（1 起）/ 章名 / 章 id'},
            'offset': {'type': 'integer', 'description': '从第几个字开始取，默认 0'},
            'max_chars': {
              'type': 'integer',
              'description': '最多取多少字，默认 4000，上限 20000',
            },
          },
          required: ['work', 'chapter'],
        ),
        handler: (a) async {
          final st = await s();
          final r = _resolve(st, a.str('work'), a.str('chapter'));
          if (r.error != null) return OpResult.fail(r.error!);
          final c = r.chapter!;
          final body = c.body;
          final offset = (a.integer('offset') ?? 0).clamp(0, 1 << 30);
          final maxChars = (a.integer('max_chars') ?? 4000).clamp(200, 20000);
          if (body.isEmpty) return OpResult.ok('【${c.title}】还没有正文（0 字）。');
          if (offset >= body.length) {
            return OpResult.fail('这一章只有 ${body.length} 字，offset=$offset 已经超出。');
          }
          final end = (offset + maxChars).clamp(0, body.length);
          final piece = body.substring(offset, end);
          final more = end < body.length;
          final head =
              '【${c.title}】${offset > 0 ? '从第 $offset 字起，' : ''}'
              '共 ${body.length} 字，本段 ${piece.length} 字'
              '${more ? '，还有后文（offset=$end）' : '（已到末尾）'}';
          return OpResult.ok(
            '$head\n$piece',
            data: {
              'chapter': c.id,
              'title': c.title,
              'revision': c.revision,
              'offset': offset,
              'next_offset': more ? end : null,
              'text': piece,
            },
          );
        },
      ),

      FnTool(
        name: 'writing_chapter_outline',
        description:
            '某章正文的**段落清单**：每条带段序号（0 起）+ 前 80 字，空段跳过但序号保持原始位置。\n'
            '「把第 3 段改得含蓄点」这类需求，先用它定位段号，再调 writing_revise_paragraph。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {'type': 'string', 'description': '章序号（1 起）/ 章名 / 章 id'},
            'max_chars': {'type': 'integer', 'description': '每段显示多少字，默认 80'},
          },
          required: ['work', 'chapter'],
        ),
        handler: (a) async {
          final st = await s();
          final r = _resolve(st, a.str('work'), a.str('chapter'));
          if (r.error != null) return OpResult.fail(r.error!);
          final c = r.chapter!;
          final maxChars = (a.integer('max_chars') ?? 80).clamp(10, 400);
          final outline = paragraphOutline(c.body, maxChars: maxChars);
          return OpResult.ok(
            '【${c.title}】${paragraphCount(c.body)} 段\n$outline',
            data: {
              'chapter': c.id,
              'revision': c.revision,
              'paragraphs': paragraphCount(c.body),
              'outline': outline,
            },
          );
        },
      ),

      // ------------------------------- 写 -------------------------------
      FnTool(
        name: 'writing_create_work',
        description:
            '新建一本作品。`planned_chapter_count` 是**规划**几章（用户说的「设置几章」），'
            '只用于铺大纲，**不会一次性生成 N 章** —— 章仍是一章一章 create + write。\n'
            '`world_context` 填世界观 / 人称 / 文风这些跨章不变的设定。',
        schema: objectSchema(
          {
            'title': {'type': 'string', 'description': '书名'},
            'genre': {'type': 'string', 'description': '题材，如「都市异能」'},
            'type': {'type': 'string', 'description': 'long（长篇，默认）| short（短篇）'},
            'planned_chapter_count': {
              'type': 'integer',
              'description': '规划写几章，0=不定',
            },
            'synopsis': {'type': 'string', 'description': '一句话简介'},
            'world_context': {
              'type': 'string',
              'description': '世界观 / 人称 / 文风设定',
            },
          },
          required: ['title'],
        ),
        handler: (a) async {
          final st = await s();
          final title = (a.str('title') ?? '').trim();
          if (title.isEmpty) return OpResult.fail('书名不能空。');
          final typeRaw = (a.str('type') ?? '').toLowerCase();
          final type = WorkType.fromWire(typeRaw.isEmpty ? 'long' : typeRaw);
          final w = await st.createWork(
            title: title,
            genre: a.str('genre') ?? '',
            type: type,
            plannedChapterCount: (a.integer('planned_chapter_count') ?? 0)
                .clamp(0, 100000),
            synopsis: a.str('synopsis') ?? '',
            worldContext: a.str('world_context') ?? '',
          );
          return OpResult.ok(
            '已建《${w.title}》·规划 ${w.plannedChapterCount} 章',
            data: {'work': w.id, 'title': w.title},
          );
        },
      ),

      FnTool(
        name: 'writing_create_chapter',
        description:
            '给作品新建一章（不写正文）。`after` 给「插在哪一章之后」（章序号 1 起或章 id / 章名），'
            '省略 = 追加到末尾。建完再用 writing_write_chapter 写正文。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'title': {'type': 'string', 'description': '章名，如「第 2 章 归人」'},
            'after': {'type': 'string', 'description': '插在这一章之后；省略=放到最后'},
            'card': {'type': 'string', 'description': '可选：章卡（本章计划）'},
            'word_count': {'type': 'integer', 'description': '可选：本章字数要求，0=不限'},
          },
          required: ['work', 'title'],
        ),
        handler: (a) async {
          final st = await s();
          final w = st.findWork(a.str('work') ?? '');
          if (w == null) return OpResult.fail('没有找到这本作品。');
          final afterRaw = a.str('after');
          int? afterOrder;
          if (afterRaw != null) {
            final prev = st.findChapter(w.id, afterRaw);
            if (prev == null) return OpResult.fail('`after` 指的章节不存在：$afterRaw');
            afterOrder = prev.order;
          }
          final c = await st.createChapter(
            w.id,
            a.str('title') ?? '',
            afterOrder: afterOrder,
            card: a.str('card') ?? '',
            wordCountRequirement: (a.integer('word_count') ?? 0).clamp(
              0,
              1000000,
            ),
          );
          return OpResult.ok(
            '已建《${w.title}》第 ${c.order + 1} 章「${c.title}」',
            data: {'chapter': c.id, 'order': c.order, 'title': c.title},
          );
        },
      ),

      FnTool(
        name: 'writing_write_chapter',
        description:
            '写（整篇覆盖）某章正文。**必须带 `base_revision`**（乐观锁）：先 read_chapter 拿到 '
            'revision，写回时带上；版本对不上会报 `stale_revision`，那时要重读再写。\n'
            '段落之间用空行分隔（两个换行），别用单换行 —— 编辑器和段落工具都按空行切段。\n'
            '只想改章卡 / 接续包，用 writing_update_context。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {'type': 'string', 'description': '章序号（1 起）/ 章名 / 章 id'},
            'body': {'type': 'string', 'description': '整章正文，段落用空行分隔'},
            'base_revision': {
              'type': 'integer',
              'description': '读到的 revision（必填）',
            },
            'title': {'type': 'string', 'description': '可选：顺手改章名'},
            'card': {'type': 'string', 'description': '可选：同时更新章卡'},
          },
          required: ['work', 'chapter', 'body', 'base_revision'],
        ),
        handler: (a) async {
          final st = await s();
          final r = _resolve(st, a.str('work'), a.str('chapter'));
          if (r.error != null) return OpResult.fail(r.error!);
          final c = r.chapter!;
          final body = a.str('body') ?? '';
          if (body.trim().isEmpty) return OpResult.fail('正文是空的，没写。');
          final base = a.integer('base_revision');
          if (base == null) {
            return OpResult.fail(
              '必须带 base_revision（先 read_chapter 拿 revision）。',
            );
          }
          final oldLen = c.body.length;
          final next = _copy(c)
            ..title = a.str('title') ?? c.title
            ..body = body
            ..card = a.str('card') ?? c.card;
          try {
            await st.updateChapter(next, baseRevision: base);
          } on StaleRevisionException catch (e) {
            return OpResult.fail(e.toString());
          }
          return OpResult.ok(
            '已写入「${next.title}」${next.charCount} 字（原 $oldLen 字符）',
            data: {
              'chapter': next.id,
              'revision': next.revision,
              'chars': next.charCount,
              'paragraphs': paragraphCount(next.body),
            },
          );
        },
      ),

      FnTool(
        name: 'writing_revise_paragraph',
        description:
            '**按段序号改写**一章里的一段，其余段落一个字节都不动。这是「改每一段的文字」的核心工具。\n'
            '流程：`writing_chapter_outline` 拿段序号 → 自己写出新文本 → 传 `paragraph_index` + `new_text`。\n'
            '`dry_run=true` 只返回改前/改后的对照，不落盘（给用户看 diff 再决定）。\n'
            '只给 `instruction` 不给 `new_text` 时不会落盘，只把该段原文还给你，等你生成新文本。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {'type': 'string', 'description': '章序号（1 起）/ 章名 / 章 id'},
            'paragraph_index': {
              'type': 'integer',
              'description': '段序号（0 起，见 chapter_outline）',
            },
            'new_text': {'type': 'string', 'description': '新的段落文本（整段替换）'},
            'instruction': {
              'type': 'string',
              'description': '可选：改写要求（只作提示，不自动生成）',
            },
            'base_revision': {
              'type': 'integer',
              'description': '可选：读到的 revision（建议带）',
            },
            'dry_run': {'type': 'boolean', 'description': 'true=只出 diff 不落盘'},
          },
          required: ['work', 'chapter', 'paragraph_index'],
        ),
        handler: (a) async {
          final st = await s();
          final r = _resolve(st, a.str('work'), a.str('chapter'));
          if (r.error != null) return OpResult.fail(r.error!);
          final c = r.chapter!;
          final idx = a.integer('paragraph_index');
          if (idx == null) return OpResult.fail('要给 paragraph_index。');
          final ps = splitParagraphs(c.body);
          if (idx < 0 || idx >= ps.length) {
            return OpResult.fail(
              '段序号越界：这一章只有 ${ps.length} 段（0..${ps.length - 1}）。',
            );
          }
          final oldText = ps[idx].text;
          final newText = a.str('new_text');
          if (newText == null) {
            // 没有新文本：把原文还回去，让模型自己写，别替它瞎编。
            return OpResult.ok(
              '第 $idx 段原文：「${_clip(oldText, 300)}」\n'
              '把改写后的整段放进 new_text 再调一次。',
              data: {
                'paragraph_index': idx,
                'old': oldText,
                'revision': c.revision,
              },
            );
          }
          final nextBody = replaceParagraph(c.body, idx, newText);
          final dry = a.boolean('dry_run') ?? false;
          final delta = newText.length - oldText.length;
          if (dry) {
            return OpResult.ok(
              '[预览] 第 $idx 段：${oldText.length}→${newText.length} 字符（${_sign(delta)}），未落盘',
              data: {
                'paragraph_index': idx,
                'old': oldText,
                'new': newText,
                'dry_run': true,
              },
            );
          }
          final next = _copy(c)..body = nextBody;
          try {
            await st.updateChapter(
              next,
              baseRevision: a.integer('base_revision'),
            );
          } on StaleRevisionException catch (e) {
            return OpResult.fail(e.toString());
          }
          return OpResult.ok(
            '已改「${c.title}」第 $idx 段（${oldText.length}→${newText.length} 字符）',
            data: {
              'chapter': c.id,
              'paragraph_index': idx,
              'old': oldText,
              'new': newText,
              'revision': next.revision,
            },
          );
        },
      ),

      FnTool(
        name: 'writing_manage_chapter',
        description:
            '管理章节结构：`rename` 改章名 / `move` 移动到另一章之后 / `delete` 删章 / '
            '`reorder` 按给定顺序整体重排。\n'
            '`targets` 是章序号（1 起）或章 id，多个用逗号隔开；reorder 时它就是新顺序。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'action': {
              'type': 'string',
              'description': 'rename | move | delete | reorder',
            },
            'targets': {'type': 'string', 'description': '章序号/章 id，多个用逗号分隔'},
            'new_title': {'type': 'string', 'description': 'rename 用的新章名'},
            'after': {'type': 'string', 'description': 'move 用：移到这一章之后'},
          },
          required: ['work', 'action', 'targets'],
        ),
        handler: (a) async {
          final st = await s();
          final w = st.findWork(a.str('work') ?? '');
          if (w == null) return OpResult.fail('没有找到这本作品。');
          final action = (a.str('action') ?? '').toLowerCase();
          final targets = (a.str('targets') ?? '')
              .split(RegExp(r'[,，\s]+'))
              .where((e) => e.trim().isNotEmpty)
              .map((e) => e.trim())
              .toList();
          if (targets.isEmpty) return OpResult.fail('targets 不能空。');

          switch (action) {
            case 'rename':
              if (targets.length != 1) return OpResult.fail('rename 一次只改一章。');
              final nt = a.str('new_title');
              if (nt == null) return OpResult.fail('rename 要给 new_title。');
              final c = st.findChapter(w.id, targets.first);
              if (c == null) return OpResult.fail('章节不存在：${targets.first}');
              final next = _copy(c)..title = nt;
              await st.updateChapter(next);
              return OpResult.ok('已改名：「${c.title}」→「$nt」');
            case 'delete':
              var n = 0;
              for (final t in targets) {
                final c = st.findChapter(w.id, t);
                if (c != null && await st.deleteChapter(w.id, c.id)) n++;
              }
              return OpResult.ok(
                n > 0 ? '已删 $n 章，共 ${st.chapters(w.id).length} 章' : '没删掉任何章。',
              );
            case 'move':
              if (targets.length != 1) return OpResult.fail('move 一次只搬一章。');
              final c = st.findChapter(w.id, targets.first);
              if (c == null) return OpResult.fail('章节不存在：${targets.first}');
              final afterRaw = a.str('after');
              int pos;
              if (afterRaw == null) {
                pos = st.chapters(w.id).length - 1;
              } else {
                final anchor = st.findChapter(w.id, afterRaw);
                if (anchor == null) {
                  return OpResult.fail('`after` 指的章节不存在：$afterRaw');
                }
                pos = anchor.order;
              }
              final ids = [
                for (final e in st.chapters(w.id))
                  if (e.id != c.id) e.id,
              ];
              ids.insert(pos.clamp(0, ids.length), c.id);
              await st.reorderChapters(w.id, ids);
              return OpResult.ok('已把「${c.title}」移到第 ${pos + 1} 位');
            case 'reorder':
              final ids = <String>[];
              for (final t in targets) {
                final c = st.findChapter(w.id, t);
                if (c != null) ids.add(c.id);
              }
              if (ids.isEmpty) return OpResult.fail('targets 里没有一个能对上的章。');
              await st.reorderChapters(w.id, ids);
              return OpResult.ok(
                '已重排：${st.chapters(w.id).map((e) => e.title).join(' / ')}',
              );
            default:
              return OpResult.fail(
                'action 只能是 rename / move / delete / reorder。',
              );
          }
        },
      ),

      // ----------------------------- 上下文 -----------------------------
      FnTool(
        name: 'writing_update_context',
        description:
            '更新一本作品的上下文（可只传其中一两项）：\n'
            '`world_context` 世界观 / 人称 / 文风；\n'
            '`card` 某章的章卡（本章计划 + 本章要用的写作上下文）；\n'
            '`handoff` 某章写完后给下一章的接续包：'
            '`{summary, mustCarry[], nextChapterConstraints[], openLoops[]}`（传 JSON 字符串）；\n'
            '`character_state` 某章结尾的人物状态；\n'
            '`planned_chapter_count` 规划章数；`synopsis` 简介。\n'
            '写下一章之前先 writing_get_context 看一眼，别重复塞上下文。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {
              'type': 'string',
              'description': '章序号/章名/章 id（改 card/handoff 时必填）',
            },
            'world_context': {'type': 'string', 'description': '作品级世界观与文风'},
            'card': {'type': 'string', 'description': '章卡：本章计划'},
            'handoff': {'type': 'string', 'description': '接续包 JSON'},
            'character_state': {'type': 'string', 'description': '本章人物状态'},
            'planned_chapter_count': {
              'type': 'integer',
              'description': '规划章数（改作品时）',
            },
            'synopsis': {'type': 'string', 'description': '简介（改作品时）'},
          },
          required: ['work'],
        ),
        handler: (a) async {
          final st = await s();
          final w = st.findWork(a.str('work') ?? '');
          if (w == null) return OpResult.fail('没有找到这本作品。');
          final touched = <String>[];

          final world = a.str('world_context');
          final planned = a.integer('planned_chapter_count');
          final syn = a.str('synopsis');
          if (world != null || planned != null || syn != null) {
            if (world != null) w.worldContext = world;
            if (planned != null)
              w.plannedChapterCount = planned.clamp(0, 100000);
            if (syn != null) w.synopsis = syn;
            await st.updateWork(w);
            touched.add('作品设定');
          }

          final card = a.str('card');
          final handoff = a.str('handoff');
          final state = a.str('character_state');
          if (card != null || handoff != null || state != null) {
            final chRaw = a.str('chapter');
            if (chRaw == null)
              return OpResult.fail('改 card/handoff 要给 chapter。');
            final c = st.findChapter(w.id, chRaw);
            if (c == null) return OpResult.fail('章节不存在：$chRaw');
            final next = _copy(c);
            final what = <String>[];
            if (card != null) {
              next.card = card;
              what.add('章卡');
            }
            if (handoff != null) {
              next.handoff = handoff;
              what.add('接续包');
            }
            if (state != null) {
              next.characterState = state;
              what.add('人物状态');
            }
            await st.updateChapter(next);
            touched.add('「${c.title}」的${what.join('/')}');
          }

          if (touched.isEmpty) return OpResult.fail('没给要更新的内容。');
          return OpResult.ok('已更新：${touched.join('、')}');
        },
      ),

      FnTool(
        name: 'writing_get_context',
        description:
            '拿「写下一章需要的上下文」，**已压缩**：上一章的接续包（handoff）+ 相邻章卡的要点 + '
            '人物卡清单 + 世界观摘要。不会把整本正文塞进来。\n'
            '`chapter` 给「要写的那一章」（章序号/章名）；省略 = 最后一章的下一章。',
        schema: objectSchema(
          {
            'work': {'type': 'string', 'description': '作品 id 或书名'},
            'chapter': {'type': 'string', 'description': '要写的那一章（可选）'},
            'with_previous_tail': {
              'type': 'boolean',
              'description': '要不要带上一章正文的结尾 600 字（默认 true）',
            },
          },
          required: ['work'],
        ),
        handler: (a) async {
          final st = await s();
          final w = st.findWork(a.str('work') ?? '');
          if (w == null) return OpResult.fail('没有找到这本作品。');
          final list = st.chapters(w.id);
          if (list.isEmpty) {
            return OpResult.ok(
              '《${w.title}》还没有章节；世界观：${_clip(w.worldContext, 400)}',
            );
          }
          // 定位「要写的那一章」：给了就找它，没给就是最后一张之后。
          Chapter? target;
          final chRaw = a.str('chapter');
          if (chRaw != null) target = st.findChapter(w.id, chRaw);
          final prevIndex = target == null
              ? list.length - 1
              : (target.order - 1).clamp(0, list.length - 1);
          final prev = list[prevIndex];
          final wantTail = a.boolean('with_previous_tail') ?? true;

          final b = StringBuffer()
            ..writeln(
              '《${w.title}》${w.type.label}'
              '（已写 ${list.length} 章 / 规划 ${w.plannedChapterCount > 0 ? '${w.plannedChapterCount} 章' : '未定'}）',
            );
          if (w.genre.trim().isNotEmpty) b.writeln('题材：${w.genre}');
          if (w.synopsis.trim().isNotEmpty) {
            b.writeln('简介：${_clip(w.synopsis, 200)}');
          }
          if (w.worldContext.trim().isNotEmpty) {
            b.writeln('世界观/文风：${_clip(w.worldContext, 800)}');
          }
          b.writeln('上一章：${prev.title}');
          final h = Handoff.parse(prev.handoff);
          if (h.isEmpty) {
            b.writeln('（上一章没写接续包 —— 需要时先总结再 update_context）');
          } else {
            b.writeln(h.toPrompt(maxChars: 600));
          }
          if (target != null && target.card.trim().isNotEmpty) {
            b.writeln('本章章卡：${_clip(target.card, 800)}');
          }
          // 相邻章卡只看前/后一章，避免塞爆
          final near = <Chapter>[];
          if (prev.hasCard) near.add(prev);
          if (target != null && target.hasCard && target.id != prev.id) {
            near.add(target);
          }
          if (near.isNotEmpty) {
            b.writeln('相邻章卡要点：');
            for (final c in near) {
              b.writeln('  · ${c.title}：${_clip(c.card, 160)}');
            }
          }
          final ps = st.characters(w.id);
          if (ps.isNotEmpty) {
            b.writeln('人物卡（${ps.length} 人）：');
            for (final p in ps.take(12)) {
              b.writeln('  · ${p.toPromptLine()}');
            }
          }
          if (wantTail && prev.body.trim().isNotEmpty) {
            final tail = prev.body.length > 600
                ? prev.body.substring(prev.body.length - 600)
                : prev.body;
            b.writeln('上一章结尾：${tail.trim()}');
          }
          // 预算兜底：世界设定 + 章卡 + 接续包一般就 1.5k 字，
          // 再超就是手抖塞了整章，直接截断。
          var out = b.toString().trim();
          if (out.length > writingContextBudget + 1200) {
            out = '${out.substring(0, writingContextBudget + 1200)}…（上下文已截断）';
          }
          return OpResult.ok(
            out,
            data: {
              'work': w.id,
              'prev_chapter': prev.id,
              'target_chapter': target?.id,
              'chars': out.length,
            },
          );
        },
      ),
    ];
  }

  // ---------------------------------------------------------------------------

  /// 解析 work + chapter，错误写成一句人话。
  ({String? error, Chapter? chapter}) _resolve(
    WritingStore st,
    String? workKey,
    String? chapterKey,
  ) {
    final w = st.findWork(workKey ?? '');
    if (w == null) {
      return (error: '没有找到这本作品：${workKey ?? '（空）'}', chapter: null);
    }
    final c = st.findChapter(w.id, chapterKey ?? '');
    if (c == null) {
      final n = st.chapters(w.id).length;
      return (
        error: '《${w.title}》里没有这一章：${chapterKey ?? '（空）'}（共 $n 章）',
        chapter: null,
      );
    }
    return (error: null, chapter: c);
  }

  Chapter _copy(Chapter c) => Chapter(
    id: c.id,
    workId: c.workId,
    title: c.title,
    order: c.order,
    body: c.body,
    card: c.card,
    characterState: c.characterState,
    handoff: c.handoff,
    wordCountRequirement: c.wordCountRequirement,
    revision: c.revision,
    updatedAt: c.updatedAt,
  );

  static String _clip(String s, int n) {
    final t = s.trim();
    return t.length <= n ? t : '${t.substring(0, n)}…';
  }

  static String _sign(int n) => n >= 0 ? '+$n' : '$n';

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    if (d.inDays < 30) return '${d.inDays} 天前';
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-'
        '${t.day.toString().padLeft(2, '0')}';
  }
}
