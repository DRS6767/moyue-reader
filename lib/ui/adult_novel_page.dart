/// 18+ 小说聚合浏览（成人小说书源专用）。
///
/// 只从 [SourceRepo.adultNovelSources]（成人门禁已开启、已启用、可搜索的
/// 18+ 文本源）聚合结果，不经过普通搜索/探索，避免 18 禁内容漏到首页。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/source_repo.dart';
import '../main.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'widgets.dart';

const List<String> _kHotKeywords = <String>[
  '人妻',
  '调教',
  '高H',
  'NTR',
  '耽美',
  '总裁',
  '离婚',
  '重生',
];

class AdultNovelView extends StatefulWidget {
  const AdultNovelView({super.key});

  @override
  State<AdultNovelView> createState() => _AdultNovelViewState();
}

class _AdultNovelViewState extends State<AdultNovelView> {
  final TextEditingController _controller = TextEditingController();
  StreamSubscription<SourceSearchResult>? _sub;
  final List<Book> _results = <Book>[];
  final Set<String> _seen = <String>{};
  String? _srcUrl;
  String _keyword = '';
  String _note = '';
  bool _loading = false;
  int _gen = 0;

  List<BookSource> get _srcs => sources.adultNovelSources;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _run(_kHotKeywords.first, fill: true);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _stop() {
    _gen++;
    _sub?.cancel();
    _sub = null;
  }

  void _run(String kw, {bool fill = false}) {
    final k = kw.trim();
    if (k.isEmpty) return;
    _stop();
    final gen = _gen;
    if (fill) _controller.text = k;
    setState(() {
      _keyword = k;
      _loading = true;
      _note = '';
      _results.clear();
      _seen.clear();
    });
    final sub = sources
        .search(
          k,
          kind: MediaKind.novel,
          onlySource: _srcUrl,
          onlyAdult: true,
          concurrency: 4,
        )
        .listen(
          (r) {
            if (!mounted || gen != _gen) return;
            if (r.note != null && r.note!.isNotEmpty) _note = r.note!;
            final add = <Book>[];
            for (final b in r.books) {
              final key = '${b.sourceUrl}|${b.bookUrl}';
              if (_seen.add(key)) add.add(b);
            }
            if (add.isNotEmpty) {
              setState(() {
                _results.addAll(add);
                _results.sort(
                  (a, b) => SourceRepo.relevanceOf(
                    k,
                    b.name,
                    b.author,
                  ).compareTo(SourceRepo.relevanceOf(k, a.name, a.author)),
                );
              });
            } else if (_note.isNotEmpty) {
              setState(() {});
            }
          },
          onError: (Object _) {},
          onDone: () {
            if (!mounted || gen != _gen) return;
            setState(() => _loading = false);
          },
        );
    _sub = sub;
  }

  void _pickSource(String? url) {
    if (_srcUrl == url) return;
    setState(() => _srcUrl = url);
    if (_keyword.isNotEmpty) _run(_keyword);
  }

  void _clear() {
    _stop();
    _controller.clear();
    setState(() {
      _loading = false;
      _keyword = '';
      _note = '';
      _results.clear();
      _seen.clear();
    });
  }

  String? _refererOf(Book b) {
    final u = Uri.tryParse(b.sourceUrl);
    if (u == null || u.host.isEmpty) return null;
    return '${u.scheme}://${u.host}/';
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final srcs = _srcs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: GlasmioSearchBar(
            controller: _controller,
            hintText: '搜索书名 / 作者',
            onSubmit: (v) => _run(v),
            onClear: _clear,
          ),
        ),
        if (srcs.isEmpty)
          const Expanded(
            child: EmptyHint(
              icon: IosIcons.lock_outline_rounded,
              title: '没有可用的成人小说源',
              hint: '在书源管理里开启成人源后可用',
            ),
          )
        else ...[
          const SizedBox(height: 12),
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              children: [
                _srcChip('全部', _srcUrl == null, () => _pickSource(null)),
                for (final s in srcs)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: _srcChip(
                      s.name,
                      _srcUrl == s.url,
                      () => _pickSource(s.url),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final k in _kHotKeywords)
                  Pressable(
                    onTap: () => _run(k, fill: true),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _keyword == k
                            ? AppColors.accent.withValues(alpha: 0.14)
                            : AppColors.surfaceAlt,
                        borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                      ),
                      child: Text(
                        k,
                        style: T.label.copyWith(
                          color: _keyword == k
                              ? AppColors.accent
                              : AppColors.inkSoft,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_loading)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(
                _results.isEmpty ? '正在搜索…' : '正在搜索更多源…',
                style: T.caption,
              ),
            ),
          Expanded(child: _body(srcs.length)),
        ],
      ],
    );
  }

  Widget _srcChip(String label, bool on, VoidCallback tap) {
    return Pressable(
      onTap: tap,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: on
              ? AppColors.accent.withValues(alpha: 0.14)
              : AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(Ios27Radii.pill),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: T.label.copyWith(
            color: on ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _body(int srcCount) {
    if (_results.isEmpty) {
      if (_loading) return const SizedBox.shrink();
      if (_keyword.isEmpty) {
        return EmptyHint(
          icon: IosIcons.search_rounded,
          title: '输入关键词或点上方热词',
          hint: '当前 $srcCount 个成人小说源',
        );
      }
      return EmptyHint(
        icon: IosIcons.search_off_rounded,
        title: '没有找到相关结果',
        hint: _note.isEmpty ? '换个关键词，或切换到全部书源再试' : _note,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: _results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final b = _results[i];
        return Pressable(
          scale: 0.98,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DetailPage(
                book: b,
                coverHeroTag: 'adult-novel:${b.sourceUrl}:${b.bookUrl}',
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Cover(
                  url: b.coverUrl,
                  title: b.name,
                  width: 56,
                  height: 76,
                  radius: Ios27Radii.xs,
                  referer: _refererOf(b),
                  order: i,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.name,
                        style: T.section,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (b.author.isNotEmpty) b.author,
                          if (b.sourceName.isNotEmpty) b.sourceName,
                        ].join(' · '),
                        style: T.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (b.intro.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          b.intro,
                          style: T.caption,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
