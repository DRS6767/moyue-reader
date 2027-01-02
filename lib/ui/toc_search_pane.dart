/// 目录面板里的全书搜索（v1.26.47）。
///
/// 【为什么独立成一个 widget】
/// 搜索是异步的：输入一个字就要扫几百章文件，结果回来时面板可能已经关了。
/// 挤在 `StatefulBuilder` 里写，就会出现「面板关闭后 setState」的崩溃，或者
/// 关一次面板再打开结果还是上一次的。做成 StatefulWidget 后，`dispose` 里
/// 取消在跑的搜索、清掉防抖 timer，生命周期自然对齐。
///
/// 【为什么不做成独立页面】
/// 底部栏已经有六项（目录 / 听书 / 排版 / 书签 / 分享 / AI），再加一个"搜索"
/// 挤成七个图标。而用户找词的入口心智本来就是"翻目录顺手搜一下"，
/// 放目录顶部比新开一页更短。
library;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/book_search.dart';
import '../data/models.dart';
import '../data/toc_search_coordinator.dart';
import '../main.dart';
import 'ios27/components.dart' show IosScrollbar, IosSegmented;
import 'ios27/icons.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class TocSearchPane extends StatefulWidget {
  const TocSearchPane({
    super.key,
    required this.item,
    required this.query,
    required this.onOpen,
    this.activeChapter,
  });

  final ShelfItem item;
  final String query;
  final int? activeChapter;

  /// 点结果后跳过去（由阅读页负责关面板 + 换章 + 滚到那一段）。
  ///
  /// 第二、三个参数是段落下标与段内字符位置，章名命中时为 -1 / 0
  /// （跳到章首就行）。
  final void Function(int chapterIndex, int lineIndex, int charInLine) onOpen;

  @override
  State<TocSearchPane> createState() => _TocSearchPaneState();
}

class _TocSearchPaneState extends State<TocSearchPane> {
  late final TocSearchCoordinator _c;

  @override
  void initState() {
    super.initState();
    _c = TocSearchCoordinator(
      item: widget.item,
      onChange: () {
        if (mounted) setState(() {});
      },
      searcher: (req) => searchBook(
        widget.item,
        req.query,
        cache: req.cache,
        onlyChapters: req.onlyChapters,
        cachedBodyIndexes: req.cachedBodyIndexes,
        onProgress: req.onProgress,
        isCancelled: req.isCancelled,
      ),
      // 只认真实文件核验过的集合（枚举缓存目录 + 查文件长度）；
      // 下载清单（dl_*.json）不能代替真实文件。
      bodyScopeProvider: (item) => app.cachedIndexSet(item),
    );
    _c.kick(widget.query);
  }

  @override
  void didUpdateWidget(covariant TocSearchPane old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) _c.kick(widget.query);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _c.result;
    final bookTotal = widget.item.chapters.length;
    if (_c.running && r == null) {
      final narrowTail = _c.scanTotal < bookTotal
          ? ' · 只在上次命中的 ${_c.scanTotal} 章里继续找'
          : '';
      return _Hint(
        title: '正在翻已下载的章节',
        detail: _c.scanTotal == 0
            ? ''
            : '已扫 ${_c.scanned}/${_c.scanTotal} 章'
                  '${_c.cached > 0 ? '，其中 ${_c.cached} 章有正文' : ''}$narrowTail',
        busy: true,
      );
    }
    if (r == null) return const SizedBox.shrink();

    if (r.hits.isEmpty) {
      // 收窄后一个候选都没有：不是「书里没这个词」，而是「上一轮扫遍全书
      // 都没找到可能的位置，加字只会更窄」。这两种情况的下一步完全不同。
      if (r.narrowed && r.scanned == 0) {
        return const _Hint(
          title: '再往长里打也找不到了',
          detail:
              '上一次已经把全书翻过一遍，一个可能的位置都没有 —— '
              '加字只会更窄。删掉几个字，或者换个词才会重搜全书。',
        );
      }
      // 两种「没找到」必须分开说。搜不到词和搜不到正文，用户的下一步完全不同：
      // 前者是该换个词，后者是该先把书下下来。
      final noBody = r.cached == 0;
      return _Hint(
        title: noBody ? '这本书还没有下载正文' : '没有找到「${widget.query.trim()}」',
        detail: noBody
            ? '搜索只翻本机已有的正文，不会联网。先去「目录 → 下载」把要读的部分下下来，再回来搜。'
            : r.narrowed
            ? '只在上一轮命中的 ${_c.scanTotal} 章里继续找过（加字只会更窄）。'
                  '删掉几个字、或者换个词才会重搜全书。'
            : r.total > r.cached
            ? '已翻 ${r.cached} 章正文，还有 ${r.total - r.cached} 章没下载，'
                  '不在这次搜索范围内。'
            : '全 ${r.total} 章都翻过了。换个短一点的词试试 —— '
                  '长句会被分段，原文里未必连在一起。',
      );
    }

    return _Results(
      // 新一轮或当前章变化时重置筛选；键盘、光标等引起的重建复用分组。
      key: ValueKey((r, widget.activeChapter)),
      hits: r.hits,
      activeChapter: widget.activeChapter,
      onOpen: widget.onOpen,
      note: r.truncated
          ? '结果只收了前 ${r.hits.length} 条，加个更具体的词能缩小范围'
          : r.narrowed
          ? '这一轮只在上次命中的 ${_c.scanTotal} 章里继续找，没有重扫全书'
          : r.total > r.cached
          ? '已翻 ${r.cached} 章正文，另有 ${r.total - r.cached} 章没下载，没参与搜索'
          : null,
    );
  }
}

class _Results extends StatefulWidget {
  const _Results({
    super.key,
    required this.hits,
    required this.activeChapter,
    required this.onOpen,
    required this.note,
  });

  final List<BookSearchHit> hits;
  final int? activeChapter;
  final void Function(int, int, int) onOpen;
  final String? note;

  @override
  State<_Results> createState() => _ResultsState();
}

class _ResultsState extends State<_Results> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _titles = <BookSearchHit>[];
  final _bodies = <BookSearchHit>[];
  final _currentTitles = <BookSearchHit>[];
  final _currentBodies = <BookSearchHit>[];
  bool _currentOnly = false;

  @override
  void initState() {
    super.initState();
    // 仅分组本轮已返回的命中，不重搜正文、不改变原始顺序和跳转坐标。
    for (final h in widget.hits) {
      (h.inTitle ? _titles : _bodies).add(h);
      if (h.chapterIndex == widget.activeChapter) {
        (h.inTitle ? _currentTitles : _currentBodies).add(h);
      }
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _hitList(List<BookSearchHit> hits, int offset) {
    return SliverList.builder(
      itemCount: hits.length,
      itemBuilder: (context, index) {
        final h = hits[index];
        return StaggerItem.maybe(
          index: offset + index,
          group: _currentOnly ? 'toc-current' : 'toc-search',
          child: _HitTile(
            hit: h,
            active: h.chapterIndex == widget.activeChapter,
            onTap: () =>
                widget.onOpen(h.chapterIndex, h.lineIndex, h.charInLine),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentCount = _currentTitles.length + _currentBodies.length;
    final titles = _currentOnly ? _currentTitles : _titles;
    final bodies = _currentOnly ? _currentBodies : _bodies;
    final note = widget.note;
    final list = StaggerHost(
      child: IosScrollbar(
        controller: _scroll,
        child: CustomScrollView(
          key: ValueKey(_currentOnly),
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            if (titles.isNotEmpty) ...[
              SliverToBoxAdapter(child: _GroupLabel('章节名 · ${titles.length}')),
              _hitList(titles, 0),
            ],
            if (bodies.isNotEmpty) ...[
              SliverToBoxAdapter(child: _GroupLabel('正文 · ${bodies.length}')),
              _hitList(bodies, titles.length),
            ],
            if (note != null) SliverToBoxAdapter(child: _FootNote(note)),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
        ),
      ),
    );
    if (currentCount == 0 || currentCount == widget.hits.length) return list;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: IosSegmented<bool>(
            values: const [false, true],
            groupValue: _currentOnly,
            label: (current) =>
                current ? '当前章 · $currentCount' : '全部 · ${widget.hits.length}',
            onChanged: (current) => setState(() => _currentOnly = current),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
      child: RollingText(
        text,
        style: Ios27Type.caption.copyWith(
          color: AppColors.inkSoft,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _HitTile extends StatelessWidget {
  const _HitTile({
    required this.hit,
    required this.active,
    required this.onTap,
  });

  final BookSearchHit hit;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final style = TextStyle(fontSize: 13.5, height: 1.45, color: AppColors.ink);
    final mark = style.copyWith(
      color: AppColors.accent,
      fontWeight: FontWeight.w700,
      backgroundColor: AppColors.accent.withValues(alpha: 0.12),
    );

    // 高亮按位置切三段。越界（理论上不该发生）就直接整段显示，不抛。
    final s = hit.matchStart;
    final e = s + hit.matchLength;
    final safe = s >= 0 && e <= hit.snippet.length && s < e;
    final body = safe
        ? Text.rich(
            TextSpan(
              style: style,
              children: [
                if (s > 0) TextSpan(text: hit.snippet.substring(0, s)),
                TextSpan(text: hit.snippet.substring(s, e), style: mark),
                if (e < hit.snippet.length)
                  TextSpan(text: hit.snippet.substring(e)),
              ],
            ),
          )
        : Text(hit.snippet, style: style);

    return Pressable(
      onTap: onTap,
      scale: 0.995,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    hit.chapterName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: active ? AppColors.accent : AppColors.inkSoft,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (active)
                  IosIcon(
                    IosIcons.play_arrow_rounded,
                    size: 14,
                    color: AppColors.accent,
                  ),
              ],
            ),
            const SizedBox(height: 3),
            body,
          ],
        ),
      ),
    );
  }
}

class _FootNote extends StatelessWidget {
  const _FootNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      child: Text(
        text,
        style: Ios27Type.caption.copyWith(
          color: AppColors.inkSoft,
          height: 1.4,
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.title, required this.detail, this.busy = false});

  final String title;
  final String detail;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 40, 28, 24),
      child: Column(
        children: [
          if (busy) ...[
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(height: 14),
          ],
          Text(
            title,
            textAlign: TextAlign.center,
            style: Ios27Type.body.copyWith(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          if (detail.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: Ios27Type.caption.copyWith(
                color: AppColors.inkSoft,
                height: 1.5,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
