/// 详情页的七猫「首章试读」：走网页端 `/api/book-detail/intro`。
///
/// 只在七猫书（`qimao.com/book/<id>/`）出现；失败整块不渲染，不参与详情页
/// 主信息的错误态。试读只展示网页公开的首章正文，不解锁 VIP 章节。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import 'ios27/icons.dart';
import 'widgets.dart';

class QimaoPreviewStrip extends StatefulWidget {
  const QimaoPreviewStrip({super.key, required this.book});

  final Book book;

  @override
  State<QimaoPreviewStrip> createState() => _QimaoPreviewStripState();
}

class _QimaoPreviewStripState extends State<QimaoPreviewStrip> {
  QimaoBookIntro? _intro;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant QimaoPreviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.bookUrl != widget.book.bookUrl) {
      _intro = null;
      _loading = true;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final id = QimaoRepository.bookIdOf(widget.book);
    if (id.isEmpty || !widget.book.bookUrl.contains('qimao.com')) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final intro = await QimaoRepository(QimaoClient()).intro(id);
    if (!mounted) return;
    setState(() {
      _intro = intro;
      _loading = false;
    });
  }

  void _openPreview() {
    final intro = _intro;
    if (intro == null || !intro.hasPreview) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PreviewSheet(intro: intro),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_loading || _intro == null || !_intro!.hasPreview) {
      return const SizedBox.shrink();
    }
    final intro = _intro!;
    final preview = intro.firstChapterParagraphs.take(2).join('\n\n');
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: <Widget>[
                Text('首章试读', style: T.section),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    intro.firstChapterTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Pressable(
              onTap: _openPreview,
              scale: 0.99,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: Ios27Radii.radius(16),
                  border: Border.all(
                    color: AppColors.line.withValues(alpha: 0.42),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      preview,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.65,
                        color: AppColors.inkSoft,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '点击试读第一章',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewSheet extends StatelessWidget {
  const _PreviewSheet({required this.intro});

  final QimaoBookIntro intro;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final maxH = MediaQuery.of(context).size.height * 0.78;
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      intro.firstChapterTitle.isEmpty
                          ? '首章试读'
                          : intro.firstChapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.section,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(IosIcons.close_rounded),
                    tooltip: '关闭',
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                itemCount: intro.firstChapterParagraphs.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, i) => Text(
                  intro.firstChapterParagraphs[i],
                  style: const TextStyle(fontSize: 15, height: 1.8),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}