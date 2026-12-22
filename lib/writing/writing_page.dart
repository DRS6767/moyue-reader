/// 写作模块 · 界面（作品列表 → 章节列表 → 段落编辑）
///
/// 【三个页面，各管一件事】
///   [WritingPage]   作品列表：书名 / 类型 / 已写几章 / 规划几章 / 最近更新；
///   [WritingWorkPage] 一本书的章节：新建、改名、拖动重排、删除；
///   [WritingChapterPage] 一章的正文：**按段落渲染成块**，点选某块可让 AI 改写
///     这一段（出 diff → 接受 / 拒绝），另有「整篇纯文本」兜底编辑。
///
/// 【为什么按段落渲染】用户原话是「AI 能更改每一段的文字」。段落只在**展示层**
/// 切（`splitParagraphs`，按空行），落库仍是整篇字符串 —— 这样 AI 改一段时
/// 其余字节一个都不动（见 `writing/paragraphs.dart` 的逐字节断言）。
///
/// 【「设置几章」在哪】作品页顶部「规划章数」。它是**规划数**，只给 AI 铺大纲
/// 参考，不是「点一下生成 N 章」—— 那会一次性把上下文撑爆，用户也没法中途干预。
library;

import 'package:flutter/material.dart';

import '../assistant/config/profile_store.dart';
import '../assistant/core/quick_ask.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import 'models.dart';
import 'paragraphs.dart';
import 'store.dart';
import '../ui/ios27/icons.dart';
import '../ui/ios27/page_chrome.dart';
import '../ui/ios27/tablet.dart';
import '../ui/motion/stagger.dart';
import '../ui/widgets.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

/// 作品列表。
class WritingPage extends StatefulWidget {
  const WritingPage({super.key, this.store});

  /// 测试注入；null = 全局那份（`files/writing/`）。
  final WritingStore? store;

  @override
  State<WritingPage> createState() => _WritingPageState();
}

class _WritingPageState extends State<WritingPage> {
  WritingStore? _store;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = widget.store ?? await ensureWritingStore();
    if (widget.store != null && !s.loaded) await s.loadAll();
    if (!mounted) return;
    setState(() {
      _store = s;
      _loading = false;
    });
  }

  Future<void> _createWork() async {
    final made = await showSheet<bool>(context, _NewWorkSheet(store: _store));
    if (made == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 61.0;
    final topInset = PageChrome.topInsetOf(context, headH) + 6;
    final bottomInset = PageChrome.bottomInsetOf(context) + 16;
    final works = _store?.works ?? const <Work>[];

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
        child: Row(
          children: [
            Text('写作', style: T.display),
            const Spacer(),
            Pressable(
              onTap: _createWork,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: ShapeDecoration(
                  color: AppColors.accent,
                  shape: Ios27Radii.shape(Ios27Radii.lg),
                ),
                child: const Row(
                  children: [
                    Icon(IosIcons.add_rounded, size: 16, color: Colors.white),
                    SizedBox(width: 4),
                    Text(
                      '新作品',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      contentMaxWidth: Layout.listMaxWidth,
      content: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : works.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
              child: EmptyHint(
                icon: IosIcons.edit_note_rounded,
                title: '还没有作品',
                hint: '点右上角「新作品」开始写。',
                action: FilledButton(
                  onPressed: _createWork,
                  child: const Text('新建作品'),
                ),
              ),
            )
          : ListView.separated(
              padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
              itemCount: works.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final w = works[i];
                final n = _store!.chapters(w.id).length;
                // 【v1.32.0 错峰入场】作品卡一张一张落位。
                return StaggerItem.maybe(
                  index: i,
                  group: 'writing-works',
                  track: false,
                  child: _WorkCard(
                    work: w,
                    chapterCount: n,
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => WritingWorkPage(workId: w.id),
                        ),
                      );
                      await _load();
                    },
                    onDelete: () async {
                      final yes = await _confirm(
                        context,
                        '删除《${w.title}》？',
                        '连同它的 $n 章正文一起删掉，不能恢复。',
                      );
                      if (yes != true) return;
                      await _store!.deleteWork(w.id);
                      await _load();
                    },
                  ),
                );
              },
            ),
    );
  }
}

class _WorkCard extends StatelessWidget {
  const _WorkCard({
    required this.work,
    required this.chapterCount,
    required this.onTap,
    required this.onDelete,
  });

  final Work work;
  final int chapterCount;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final planned = work.plannedChapterCount;
    final progress = [
      '$chapterCount 章',
      if (planned > 0) '规划 $planned 章',
    ].join(' / ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Pressable(
        onTap: onTap,
        onLongPress: onDelete,
        scale: 0.995,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          decoration: ShapeDecoration(
            color: AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.lg),
            shadows: Ios27Shadow.forSurface(AppColors.isDark),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 52,
                decoration: ShapeDecoration(
                  color: AppColors.accent.withValues(alpha: 0.12),
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Icon(
                  IosIcons.menu_book_rounded,
                  size: 18,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      work.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.section,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        work.type.label,
                        if (work.genre.trim().isNotEmpty) work.genre,
                        progress,
                        _ago(work.updatedAt),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                    if (planned > 0) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: (chapterCount / planned).clamp(0.0, 1.0),
                          minHeight: 3,
                          backgroundColor: AppColors.line,
                          color: AppColors.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(
                IosIcons.chevron_right_rounded,
                size: 18,
                color: AppColors.inkFaint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 新建作品面板。
class _NewWorkSheet extends StatefulWidget {
  const _NewWorkSheet({this.store});

  final WritingStore? store;

  @override
  State<_NewWorkSheet> createState() => _NewWorkSheetState();
}

class _NewWorkSheetState extends State<_NewWorkSheet> {
  final _title = TextEditingController();
  final _genre = TextEditingController();
  final _planned = TextEditingController(text: '0');
  final _synopsis = TextEditingController();
  final _world = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _title.dispose();
    _genre.dispose();
    _planned.dispose();
    _synopsis.dispose();
    _world.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final t = _title.text.trim();
    if (t.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('书名不能空')));
      return;
    }
    setState(() => _busy = true);
    try {
      final s = widget.store ?? await ensureWritingStore();
      await s.createWork(
        title: t,
        genre: _genre.text.trim(),
        plannedChapterCount: int.tryParse(_planned.text.trim()) ?? 0,
        synopsis: _synopsis.text.trim(),
        worldContext: _world.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      // 原来创建失败（存储异常等）时 _busy 永远停在 true，按钮从此点不动，
      // 也没有任何错误提示。这里复位并明确告诉用户。
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('创建作品失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return _SheetBody(
      title: '新作品',
      children: [
        _field(context, _title, '书名', autofocus: true),
        _field(context, _genre, '题材（可选，如「都市异能」）'),
        _field(
          context,
          _planned,
          '规划章数（0 = 先不定）',
          keyboard: TextInputType.number,
        ),
        _field(context, _synopsis, '一句话简介（可选）', maxLines: 2),
        _field(context, _world, '世界观 / 人称 / 文风（可选，AI 每章都会带上）', maxLines: 4),
        const SizedBox(height: 6),
        _primary(context, '建好开写', onTap: _busy ? null : _submit),
      ],
    );
  }
}

/// 一本书的章节列表。
class WritingWorkPage extends StatefulWidget {
  const WritingWorkPage({super.key, required this.workId, this.store});

  final String workId;

  /// 测试注入。
  final WritingStore? store;

  @override
  State<WritingWorkPage> createState() => _WritingWorkPageState();
}

class _WritingWorkPageState extends State<WritingWorkPage> {
  WritingStore? _store;
  Work? _work;
  List<Chapter> _chapters = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = widget.store ?? await ensureWritingStore();
    if (widget.store != null && !s.loaded) await s.loadAll();
    final w = s.work(widget.workId);
    if (!mounted) return;
    setState(() {
      _store = s;
      _work = w;
      _chapters = s.chapters(widget.workId);
    });
  }

  Future<void> _setPlanned() async {
    final w = _work;
    if (w == null) return;
    final c = TextEditingController(text: '${w.plannedChapterCount}');
    String? v;
    try {
      v = await showSheet<String>(
        context,
        StatefulBuilder(
          builder: (ctx, setSheet) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '规划章数',
              children: [
                _field(ctx, c, '章数（0 = 不定）', keyboard: TextInputType.number),
                const SizedBox(height: 6),
                _primary(ctx, '保存', onTap: () => Navigator.of(ctx).pop(c.text)),
              ],
            );
          },
        ),
      );
    } finally {
      c.dispose();
    }
    if (!mounted) return;
    final n = int.tryParse((v ?? '').trim());
    if (n == null) return;
    w.plannedChapterCount = n < 0 ? 0 : n;
    await _store!.updateWork(w);
    await _load();
  }

  Future<void> _addChapter() async {
    final c = TextEditingController(text: '第 ${_chapters.length + 1} 章 新章');
    String? title;
    try {
      title = await showSheet<String>(
        context,
        Builder(
          builder: (ctx) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '新建章节',
              children: [
                _field(ctx, c, '章名', autofocus: true),
                const SizedBox(height: 6),
                _primary(ctx, '创建', onTap: () => Navigator.of(ctx).pop(c.text)),
              ],
            );
          },
        ),
      );
    } finally {
      c.dispose();
    }
    if (title == null || !mounted) return;
    await _store!.createChapter(widget.workId, title);
    await _load();
    // 建完直接进这一章，省得再点一次
    final made = _chapters.isEmpty
        ? null
        : _store!.chapters(widget.workId).last;
    if (made != null && mounted) await _open(made);
  }

  Future<void> _open(Chapter c) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            WritingChapterPage(workId: widget.workId, chapterId: c.id),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _rename(Chapter c) async {
    final e = TextEditingController(text: c.title);
    String? t;
    try {
      t = await showSheet<String>(
        context,
        Builder(
          builder: (ctx) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '改章名',
              children: [
                _field(ctx, e, '章名', autofocus: true),
                const SizedBox(height: 6),
                _primary(ctx, '保存', onTap: () => Navigator.of(ctx).pop(e.text)),
              ],
            );
          },
        ),
      );
    } finally {
      e.dispose();
    }
    if (t == null || t.trim().isEmpty || !mounted) return;
    c.title = t.trim();
    await _store!.updateChapter(c);
    await _load();
  }

  Future<void> _delete(Chapter c) async {
    final yes = await _confirm(context, '删掉「${c.title}」？', '正文一起删，不能恢复。');
    if (yes != true) return;
    await _store!.deleteChapter(widget.workId, c.id);
    await _load();
  }

  /// 拖动重排：`onReorderItem` 给的 newIndex 已经扣掉「原位置占的那一格」，
  /// 不用再自己减 1（那是已废弃的 `onReorder` 的语义）。
  Future<void> _reorder(int oldIndex, int newIndex) async {
    final ids = [for (final c in _chapters) c.id];
    final moved = ids.removeAt(oldIndex);
    ids.insert(newIndex.clamp(0, ids.length), moved);
    await _store!.reorderChapters(widget.workId, ids);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final w = _work;
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH) + 6;
    final bottomInset = PageChrome.bottomInsetOf(context) + 16;

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 12, 0),
        child: Row(
          children: [
            const NavBack(),
            Expanded(
              child: Text(
                w?.title ?? '作品',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.title,
              ),
            ),
            IconButton(
              onPressed: _setPlanned,
              tooltip: '规划章数',
              icon: const Icon(IosIcons.tune_rounded, size: 20),
            ),
            IconButton(
              onPressed: _addChapter,
              tooltip: '新建章节',
              icon: const Icon(IosIcons.add_rounded, size: 22),
            ),
          ],
        ),
      ),
      contentMaxWidth: Layout.listMaxWidth,
      content: w == null
          ? const SizedBox.shrink()
          : _chapters.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: const EmptyHint(
                icon: IosIcons.list_alt_rounded,
                title: '还没有章节',
                hint: '点右上角「＋」建第一章。',
              ),
            )
          : ReorderableListView.builder(
              // 章数/简介放进列表 header，跟着目录一起滚，才能让下面
              // 的章节行从顶栏下穿过并被渐进模糊糊掉。
              header: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_chapters.length} 章'
                      '${w.plannedChapterCount > 0 ? ' / 规划 ${w.plannedChapterCount} 章' : ' · 规划章数未设'}',
                      style: T.caption,
                    ),
                    if (w.synopsis.trim().isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        w.synopsis.trim(),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: T.body,
                      ),
                    ],
                  ],
                ),
              ),
              padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
              itemCount: _chapters.length,
              onReorderItem: _reorder,
              buildDefaultDragHandles: false,
              itemBuilder: (context, i) {
                final c = _chapters[i];
                return _ChapterRow(
                  key: ValueKey(c.id),
                  index: i,
                  chapter: c,
                  onTap: () => _open(c),
                  onRename: () => _rename(c),
                  onDelete: () => _delete(c),
                );
              },
            ),
    );
  }
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({
    super.key,
    required this.index,
    required this.chapter,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final int index;
  final Chapter chapter;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: onTap,
      onLongPress: () => _chapterMenu(context, onRename, onDelete),
      scale: 0.998,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.line)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                '${index + 1}',
                style: T.caption.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.body,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${chapter.charCount} 字'
                    '${chapter.hasCard ? ' · 有章卡' : ''}'
                    '${chapter.wordCountRequirement > 0 ? ' · 要求 ${chapter.wordCountRequirement} 字' : ''}',
                    style: T.caption,
                  ),
                ],
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(
                  IosIcons.list_alt_rounded,
                  size: 18,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一章的正文编辑。
class WritingChapterPage extends StatefulWidget {
  const WritingChapterPage({
    super.key,
    required this.workId,
    required this.chapterId,
    this.store,
  });

  final String workId;
  final String chapterId;

  /// 测试注入。
  final WritingStore? store;

  @override
  State<WritingChapterPage> createState() => _WritingChapterPageState();
}

class _WritingChapterPageState extends State<WritingChapterPage> {
  WritingStore? _store;
  Chapter? _chapter;
  List<Paragraph> _paragraphs = const [];
  String? _loadedBody;
  int _charCount = 0;

  /// 正在改的那一段（点选高亮）。
  int? _selected;

  /// AI 给出的待确认改写：段号 + 原文 + 新文。null = 没有待确认的。
  ({int index, String oldText, String newText})? _pending;

  bool _aiBusy = false;
  bool _savingBody = false;
  String _aiError = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = widget.store ?? await ensureWritingStore();
    if (widget.store != null && !s.loaded) await s.loadAll();
    final c = s.chapter(widget.workId, widget.chapterId);
    if (!mounted) return;
    setState(() {
      _store = s;
      _chapter = c;
      if (_loadedBody != c?.body) {
        _loadedBody = c?.body;
        _paragraphs = c == null ? const [] : splitParagraphs(c.body);
        _charCount = c?.charCount ?? 0;
        _selected = null;
        _pending = null;
        _aiError = '';
      }
    });
  }

  /// 把改后的整篇写回盘（带乐观锁）。返回成功与否。
  Future<bool> _saveBody(Chapter c, String newBody) async {
    final next = Chapter(
      id: c.id,
      workId: c.workId,
      title: c.title,
      order: c.order,
      body: newBody,
      card: c.card,
      characterState: c.characterState,
      handoff: c.handoff,
      wordCountRequirement: c.wordCountRequirement,
      revision: c.revision,
    );
    try {
      await _store!.updateChapter(next, baseRevision: c.revision);
    } on StaleRevisionException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
      await _load();
      return false;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
      await _load();
      return false;
    }
    await _load();
    return true;
  }

  /// 让 AI 改写某一小段。返回新文本（失败返回 null）。
  Future<String?> _askAi(Paragraph p, String instruction) async {
    final profile = ProfileStore.instance.active;
    if (profile == null || !profile.usable) {
      setState(() => _aiError = '还没配置 AI。去「设置 → AI 助手设置」填一个能用的接口。');
      return null;
    }
    final c = _chapter!;
    final h = Handoff.parse(c.handoff);
    final ctx = <String>[
      '作品：《${_store!.work(widget.workId)?.title ?? ''}》',
      '章节：${c.title}',
      if ((_store!.work(widget.workId)?.worldContext ?? '').trim().isNotEmpty)
        '世界观/文风：${_store!.work(widget.workId)!.worldContext.trim()}',
      if (c.card.trim().isNotEmpty) '本章计划：${c.card.trim()}',
      if (!h.isEmpty) h.toPrompt(maxChars: 400),
      '这一段的前后文（前一段 tail / 后一段 head）：'
          '${_neighborHint(p.index)}',
    ].join('\n');

    setState(() {
      _aiBusy = true;
      _aiError = '';
    });
    try {
      final out = await QuickAsk.run(
        profile: profile,
        preset: const InlineAiPreset(
          action: InlineAiAction.summarize,
          label: '改写这一段',
          system:
              '你是小说作者。用户给你一段正文和一个改写要求，你只输出改写后的这一段本身：'
              '不解释、不加引号、不写「改写如下」，不要改变叙述人称，不要把一段写成多段。'
              '长度与原文相当。',
        ),
        text:
            '【原文】\n${p.text}\n\n【要求】${instruction.trim().isEmpty ? '写得更自然、更有画面感' : instruction.trim()}',
        context: ctx,
      );
      return out.trim();
    } catch (e) {
      if (mounted) setState(() => _aiError = '$e');
      return null;
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  String _neighborHint(int index) {
    final ps = _paragraphs;
    String clip(String s, int n) =>
        s.trim().length <= n ? s.trim() : '${s.trim().substring(0, n)}…';
    final prev = index > 0 ? clip(ps[index - 1].display, 80) : '（无）';
    final next = index + 1 < ps.length
        ? clip(ps[index + 1].display, 80)
        : '（无）';
    return '前：$prev ｜ 后：$next';
  }

  /// 点选某段 → 底部弹「让 AI 改写这段」。
  Future<void> _rewriteWithAi(Paragraph p) async {
    // AI 请求进行中再点别的段：直接拦掉，避免两个请求并发、
    // 后回来的旧结果覆盖新结果（_aiBusy 也会被先结束的那个提前关掉）。
    if (_aiBusy) return;
    final ctl = TextEditingController();
    String? instruction;
    try {
      final go = await showSheet<bool>(
        context,
        StatefulBuilder(
          builder: (ctx, setSheet) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '让 AI 改写第 ${p.index + 1} 段',
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: ShapeDecoration(
                    color: AppColors.surfaceAlt,
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                  ),
                  child: Text(p.display, style: T.body),
                ),
                const SizedBox(height: 10),
                _field(ctx, ctl, '改写要求（可空，默认「更自然、更有画面感」）', maxLines: 3),
                const SizedBox(height: 6),
                _primary(
                  ctx,
                  '让 AI 改写',
                  onTap: () => Navigator.of(ctx).pop(true),
                ),
              ],
            );
          },
        ),
      );
      if (go == true && mounted) instruction = ctl.text;
    } finally {
      ctl.dispose();
    }
    if (instruction == null || !mounted) return;

    setState(() {
      _selected = p.index;
      _pending = null;
    });
    final out = await _askAi(p, instruction);
    if (!mounted || out == null || out.trim().isEmpty) return;
    // 整篇编辑可能已经改变段序。旧请求的结果不能套到新正文上。
    if (p.index >= _paragraphs.length || !identical(_paragraphs[p.index], p)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('正文已更新，请重新选择要改写的段落')));
      return;
    }
    setState(() {
      _pending = (index: p.index, oldText: p.text, newText: out);
    });
  }

  Future<void> _acceptPending() async {
    if (_savingBody) return;
    final pend = _pending;
    final c = _chapter;
    if (pend == null || c == null) return;
    final body = replaceParagraph(c.body, pend.index, pend.newText);
    setState(() => _savingBody = true);
    bool ok = false;
    try {
      ok = await _saveBody(c, body);
    } finally {
      if (mounted) setState(() => _savingBody = false);
    }
    if (!mounted) return;
    if (ok) {
      setState(() {
        _pending = null;
        _selected = null;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已改第 ${pend.index + 1} 段')));
    }
  }

  void _rejectPending() => setState(() => _pending = null);

  /// 整篇纯文本编辑（兜底）。
  Future<void> _editWhole() async {
    final c = _chapter;
    if (c == null) return;
    final ctl = TextEditingController(text: c.body);
    String? r;
    try {
      r = await showSheet<String>(
        context,
        Builder(
          builder: (ctx) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '整篇正文（段落之间空一行）',
              children: [
                _field(ctx, ctl, '', maxLines: 14),
                const SizedBox(height: 6),
                _primary(
                  ctx,
                  '保存整篇',
                  onTap: () => Navigator.of(ctx).pop(ctl.text),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      ctl.dispose();
    }
    if (r == null || !mounted) return;
    await _saveBody(c, r);
  }

  Future<void> _editCard() async {
    final c = _chapter;
    if (c == null) return;
    final cardCtl = TextEditingController(text: c.card);
    String? r;
    try {
      r = await showSheet<String>(
        context,
        Builder(
          builder: (ctx) {
            ThemeScope.watch(ctx);
            return _SheetBody(
              title: '本章章卡（写之前想清楚：这一章要发生什么）',
              children: [
                _field(ctx, cardCtl, '', maxLines: 10),
                const SizedBox(height: 6),
                _primary(
                  ctx,
                  '保存章卡',
                  onTap: () => Navigator.of(ctx).pop(cardCtl.text),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      cardCtl.dispose();
    }
    if (r == null || !mounted) return;
    try {
      c.card = r;
      await _store!.updateChapter(c);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存章卡失败：$e')));
      }
      await _load();
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final c = _chapter;
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH) + 4;
    final bottomInset = PageChrome.bottomInsetOf(context) + 90;

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 8, 0),
        child: Row(
          children: [
            const NavBack(),
            Expanded(
              child: Text(
                c?.title ?? '章节',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.title,
              ),
            ),
            IconButton(
              onPressed: _editCard,
              tooltip: '本章章卡',
              icon: const Icon(IosIcons.article_outlined, size: 20),
            ),
            IconButton(
              onPressed: _editWhole,
              tooltip: '整篇编辑',
              icon: const Icon(IosIcons.text_fields_rounded, size: 20),
            ),
          ],
        ),
      ),
      contentMaxWidth: Layout.listMaxWidth,
      content: c == null
          ? const SizedBox.shrink()
          : ListView.builder(
              padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
              itemCount: 1 + _paragraphs.length + (_aiBusy ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$_charCount 字 · ${_paragraphs.length} 段',
                          style: T.caption,
                        ),
                        if (_aiError.trim().isNotEmpty) ...[
                          const SizedBox(height: Ios27Spacing.tight),
                          Text(
                            _aiError,
                            style: T.caption.copyWith(color: AppColors.danger),
                          ),
                        ],
                      ],
                    ),
                  );
                }
                if (i > _paragraphs.length) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                final p = _paragraphs[i - 1];
                if (p.isBlank) return const SizedBox(height: 6);
                return _ParagraphBlock(
                  paragraph: p,
                  selected: _selected == p.index,
                  pendingNew: _pending?.index == p.index
                      ? _pending!.newText
                      : null,
                  onTap: () {
                    if (_aiBusy || _savingBody) return;
                    setState(() => _selected = p.index);
                    _rewriteWithAi(p);
                  },
                  onAccept: _acceptPending,
                  onReject: _rejectPending,
                );
              },
            ),
    );
  }
}

/// 一段：普通态显示文字；有 AI 改写待确认时显示新旧对照 + 接受/拒绝。
class _ParagraphBlock extends StatelessWidget {
  const _ParagraphBlock({
    required this.paragraph,
    required this.selected,
    required this.pendingNew,
    required this.onTap,
    required this.onAccept,
    required this.onReject,
  });

  final Paragraph paragraph;
  final bool selected;
  final String? pendingNew;
  final VoidCallback onTap;
  final VoidCallback onAccept;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final pending = pendingNew;
    return Pressable(
      onTap: onTap,
      scale: 0.997,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: ShapeDecoration(
          color: pending != null
              ? AppColors.accent.withValues(alpha: 0.06)
              : selected
              ? AppColors.surfaceAlt
              : Colors.transparent,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: Ios27Spacing.group,
                  child: FittedBox(
                    alignment: Alignment.topLeft,
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${paragraph.index + 1}',
                      style: Ios27Type.micro.copyWith(color: AppColors.inkSoft),
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    paragraph.display,
                    style: T.body.copyWith(height: 1.6),
                  ),
                ),
              ],
            ),
            if (pending != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: ShapeDecoration(
                  color: AppColors.surface,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('AI 改写', style: T.caption),
                    const SizedBox(height: 4),
                    Text(pending, style: T.body.copyWith(height: 1.6)),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  FilledButton(
                    onPressed: onAccept,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: Ios27Radii.shape(Ios27Radii.pill),
                    ),
                    child: const Text('接受'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: onReject,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      side: BorderSide(color: AppColors.line),
                      foregroundColor: AppColors.inkSoft,
                      shape: Ios27Radii.shape(Ios27Radii.pill),
                    ),
                    child: const Text('拒绝'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 小零件
// ---------------------------------------------------------------------------

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return SingleChildScrollView(
      // 键盘避让已由 showSheet 统一处理（整张 sheet 跟键盘抬起）。
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(title, style: T.section),
          ),
          ...children,
        ],
      ),
    );
  }
}

Widget _field(
  BuildContext context,
  TextEditingController c,
  String label, {
  bool autofocus = false,
  int maxLines = 1,
  TextInputType? keyboard,
}) {
  ThemeScope.watch(context);
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(
      controller: c,
      autofocus: autofocus,
      maxLines: maxLines,
      keyboardType: keyboard,
      style: T.body,
      decoration: InputDecoration(
        hintText: label.isEmpty ? null : label,
        filled: true,
        fillColor: AppColors.surfaceAlt,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.sm),
          borderSide: BorderSide.none,
        ),
      ),
    ),
  );
}

Widget _primary(BuildContext context, String label, {VoidCallback? onTap}) {
  ThemeScope.watch(context);
  return SizedBox(
    height: 44,
    child: FilledButton(
      onPressed: onTap,
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(label),
    ),
  );
}

Future<bool?> _confirm(BuildContext context, String title, String body) =>
    showDialog<bool>(
      context: context,
      builder: (ctx) {
        ThemeScope.watch(ctx);
        return GlassAlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text('删除', style: TextStyle(color: AppColors.danger)),
            ),
          ],
        );
      },
    );

Future<void> _chapterMenu(
  BuildContext context,
  VoidCallback onRename,
  VoidCallback onDelete,
) async {
  await showSheet<void>(
    context,
    Builder(
      builder: (ctx) {
        ThemeScope.watch(ctx);
        return _SheetBody(
          title: '章节操作',
          children: [
            ListTile(
              leading: const Icon(IosIcons.edit_note_rounded, size: 20),
              title: const Text('改章名'),
              onTap: () {
                Navigator.of(ctx).pop();
                onRename();
              },
            ),
            ListTile(
              leading: Icon(
                IosIcons.delete_outline_rounded,
                size: 20,
                color: AppColors.danger,
              ),
              title: Text('删除这一章', style: TextStyle(color: AppColors.danger)),
              onTap: () {
                Navigator.of(ctx).pop();
                onDelete();
              },
            ),
          ],
        );
      },
    ),
  );
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  if (d.inDays < 30) return '${d.inDays} 天前';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
}

/// 让外部（设置页入口）一句话跳进来。
Widget writingEntryPage() => const WritingPage();
