/// 18+ 探索页的「禁漫大王」分区：直接复用 JmdwComicSource 的 POST 搜索。
///
/// 禁漫大王（jmdw）属于成人图源，已被探索首页 / 推荐缓存全部排除；只有从
/// 探索页的 🔞 入口进入本页（成人开关已确认）才能看到它的内容。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../main.dart';
import '../../manga/manga_models.dart';
import '../ios27/icons.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'manga_detail_page.dart';

class JmdwAdultPage extends StatefulWidget {
  const JmdwAdultPage({super.key});

  @override
  State<JmdwAdultPage> createState() => _JmdwAdultPageState();
}

class _JmdwAdultPageState extends State<JmdwAdultPage> {
  static const String _referer = 'https://jmdw7.com/';

  /// 站点没有公开的分类榜单接口，用一批固定成人向关键词覆盖它的内容池。
  static const List<String> _keywords = <String>[
    '无码', '汉化', '全彩', '同人', '黑丝', '巨乳',
    '人妻', '教师', '学生', '制服', '调教', '后宫',
  ];

  bool _loading = true;
  String? _error;
  List<MangaBrief> _items = const <MangaBrief>[];
  int _round = 0;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final gen = ++_gen;
    if (!manga.adultUnlocked) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '成人模式未开启，请先在设置中开启';
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final src = manga.sources['jmdw'];
    if (src == null) {
      setState(() {
        _loading = false;
        _error = '禁漫大王图源未注册';
      });
      return;
    }
    final start = (_round * 3) % _keywords.length;
    final kws = <String>[
      for (var i = 0; i < 4; i++) _keywords[(start + i) % _keywords.length],
    ];
    _round++;
    final out = <MangaBrief>[];
    final seen = <String>{};
    Object? lastErr;
    for (final kw in kws) {
      try {
        final list = await src.search(kw).timeout(const Duration(seconds: 9));
        for (final b in list) {
          if (b.title.trim().isEmpty || b.cover.trim().isEmpty) continue;
          if (seen.add(b.id)) out.add(b);
        }
      } catch (e) {
        lastErr = e;
      }
      if (out.length >= 36) break;
    }
    if (!mounted || gen != _gen) return;
    setState(() {
      _loading = false;
      _items = out;
      _error = out.isEmpty ? (lastErr?.toString() ?? '暂时没有搜到内容') : null;
    });
  }

  void _open(MangaBrief b) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MangaDetailPage(
          brief: b,
          coverHeroTag: 'jmdw-adult:${b.id}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 16, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(
              child: Text('18+', style: T.display),
            ),
            Pressable(
              onTap: _loading ? null : _load,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  IosIcons.refresh_rounded,
                  size: 20,
                  color: AppColors.accent,
                ),
              ),
            ),
          ],
        ),
      ),
      content: _body(topInset),
    );
  }

  Widget _body(double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error != null && _error!.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.error_outline_rounded,
          title: '加载失败',
          hint: _error,
          action: Pressable(
            onTap: _load,
            child: Text(
              '重试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const EmptyHint(
          icon: IosIcons.photo_library_outlined,
          title: '暂时没有内容',
          hint: '点右上角刷新换一批关键词试试',
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 640 ? 6 : 3;
        const pad = 20.0;
        const gap = 12.0;
        final cellW = (box.maxWidth - pad * 2 - gap * (cols - 1)) / cols;
        final extent = cellW * 1.36 + 52;
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(pad, topInset + 8, pad, 28),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: gap,
            mainAxisSpacing: 16,
            mainAxisExtent: extent,
          ),
          itemCount: _items.length,
          itemBuilder: (_, i) {
            final b = _items[i];
            return Pressable(
              onTap: () => _open(b),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Cover(
                    url: b.cover,
                    title: b.title,
                    width: cellW,
                    height: cellW * 1.36,
                    referer: _referer,
                    radius: Ios27Radii.md,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    b.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    b.latest.isNotEmpty ? b.latest : '禁漫大王',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
