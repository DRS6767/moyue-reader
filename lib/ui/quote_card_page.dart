/// 书摘卡片：把正在看的一段正文排成一张图，直接分享出去。
///
/// 微信读书、番茄都有这个动作：读到一句想发的，长按摘出来做卡片。这里不
/// 依赖任何服务端 —— [RepaintBoundary] 在本地渲染成 PNG，交给系统分享。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../core/ios27.dart';
import '../core/native.dart';
import '../core/theme.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class QuoteCardPage extends StatefulWidget {
  const QuoteCardPage({
    super.key,
    required this.book,
    required this.chapter,
    required this.paragraphs,
    this.start = 0,
    this.quote,
    this.note = '',
  });

  /// 书名。
  final String book;

  /// 章节名（卡片底部那行小字）。
  final String chapter;

  /// 本章正文段落，用来挑摘录。
  final List<String> paragraphs;

  /// 预选段落下标（阅读器传当前进度附近那一段，用户不用从头找）。
  final int start;

  /// 固定摘录这一句（从书签页的划线/想法进来时用）：不再从 paragraphs 里挑，
  /// 也不显示「换一段」和候选列表。
  final String? quote;

  /// 读者给这段写的自己的想法；空串 = 卡片上不出现想法块。
  final String note;

  @override
  State<QuoteCardPage> createState() => _QuoteCardPageState();
}

class _QuoteCardPageState extends State<QuoteCardPage> {
  final _cardKey = GlobalKey();
  final _scroll = ScrollController();
  late int _pick;
  bool _busy = false;

  /// 候选段落：去掉标题行和过短的段（「……」「本章完」这种没得摘）。
  late final List<String> _pool = _buildPool();

  @override
  void initState() {
    super.initState();
    _pick = _initialPick();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<String> _buildPool() {
    final fixed = widget.quote?.trim() ?? '';
    if (fixed.isNotEmpty) return [fixed];
    final out = <String>[];
    for (final raw in widget.paragraphs) {
      final s = raw.trim();
      if (s.length < 12) continue;
      if (s.startsWith('第') && s.length < 24 && s.contains('章')) continue;
      out.add(s);
      // 一章几百段时列表太长：只留前 80 段，够挑一句就行。
      if (out.length >= 80) break;
    }
    return out.isEmpty ? const ['这一章还没有可以摘的正文'] : out;
  }

  int _initialPick() {
    // 优先用阅读器传来的位置，但它指的是正文下标不是候选下标 ——
    // 直接按「从哪儿开始看」的比例折算到候选里，最接近用户眼前的段落。
    if (widget.quote != null && widget.quote!.trim().isNotEmpty) return 0;
    final total = widget.paragraphs.length;
    if (total <= 0 || _pool.isEmpty) return 0;
    final ratio = (widget.start / total).clamp(0.0, 1.0);
    final idx = (ratio * _pool.length).floor();
    if (idx < 0) return 0;
    return idx >= _pool.length ? _pool.length - 1 : idx;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final w = MediaQuery.sizeOf(context).width;
    final cardW = w > 520 ? 380.0 : w - 56;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _navBar(context),
      content: ListView(
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(20, topInset + 2, 20, 30),
                children: [
                  Center(
                    child: RepaintBoundary(
                      key: _cardKey,
                      child: _Card(
                        width: cardW,
                        book: widget.book,
                        chapter: widget.chapter,
                        text: _pool[_pick],
                        note: widget.note,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      if (_pool.length > 1) ...[
                        Expanded(
                          child: _Ghost(
                            icon: IosIcons.refresh_rounded,
                            label: '换一段',
                            onTap: _shuffle,
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        flex: _pool.length > 1 ? 2 : 1,
                        child: _Primary(
                          label: _busy ? '正在生成…' : '分享这张图',
                          onTap: _busy ? null : _share,
                        ),
                      ),
                    ],
                  ),
                  if (_pool.length > 1) ...[
                    const SizedBox(height: 22),
                    Text('挑一句', style: T.section),
                    const SizedBox(height: 4),
                    Text('点一下换到这张卡片上', style: T.caption),
                    const SizedBox(height: 8),
                    for (var i = 0; i < _pool.length; i++)
                      _PickRow(
                        text: _pool[i],
                        active: i == _pick,
                        onTap: () => setState(() => _pick = i),
                      ),
                  ],
                ],
              ),
    );
  }

  Widget _navBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Text('书摘卡片', style: T.title),
        ],
      ),
    );
  }

  void _shuffle() {
    if (_pool.length <= 1) return;
    setState(() => _pick = (_pick + 1) % _pool.length);
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      final boundary =
          _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) return;
      final dir = Directory('${await Native.filesDir()}/quote');
      await dir.create(recursive: true);
      final name = 'quote-${DateTime.now().millisecondsSinceEpoch}.png';
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
      final ok = await Native.shareFile(
        file.path,
        mime: 'image/png',
        subject: widget.book,
      );
      if (!ok && mounted) _toast('图片已存到 ${file.path}');
    } catch (e) {
      if (mounted) _toast('生成失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}

/// 卡片本体：只读参数，渲染出来长什么样就是分享出去的样子。
class _Card extends StatelessWidget {
  const _Card({
    required this.width,
    required this.book,
    required this.chapter,
    required this.text,
    this.note = '',
  });

  final double width;
  final String book;
  final String chapter;
  final String text;
  final String note;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final quote = _clip(text);
    return Container(
      width: width,
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: Ios27Radii.radius(Ios27Radii.md),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  book,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.caption,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            '「$quote」',
            style: T.body.copyWith(
              fontSize: 17,
              height: 1.9,
              color: AppColors.ink,
            ),
          ),
          if (note.trim().isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.08),
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '想法',
                    style: T.caption.copyWith(
                      color: AppColors.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    note.trim(),
                    style: T.body.copyWith(
                      fontSize: 14,
                      height: 1.6,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          Container(height: 1, color: AppColors.line),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  chapter,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.caption,
                ),
              ),
              const SizedBox(width: 10),
              Text(_today(), style: T.caption),
            ],
          ),
          const SizedBox(height: 6),
          Text('耄耋阅读 · 摘录', style: T.caption),
        ],
      ),
    );
  }

  static final RegExp _kWsRe = RegExp(r'\s+');

  /// 卡片上一段最多 150 字：再长就排不下一张图，也失去「一句话」的意思。
  String _clip(String s) {
    final one = s.replaceAll(_kWsRe, ' ').trim();
    if (one.length <= 150) return one;
    return '${one.substring(0, 150)}…';
  }

  String _today() {
    final d = DateTime.now();
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}.$m.$day';
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({required this.text, required this.active, required this.onTap});

  final String text;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: onTap,
      scale: 0.99,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: T.label.copyWith(
                  color: active ? AppColors.accent : AppColors.inkSoft,
                  height: 1.6,
                ),
              ),
            ),
            if (active) ...[
              const SizedBox(width: 8),
              Icon(
                IosIcons.check_rounded,
                size: 16,
                color: AppColors.accent,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Ghost extends StatelessWidget {
  const _Ghost({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 17, color: AppColors.inkSoft),
            const SizedBox(width: 6),
            Text(label, style: T.label.copyWith(color: AppColors.inkSoft)),
          ],
        ),
      ),
    );
  }
}

class _Primary extends StatelessWidget {
  const _Primary({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: onTap == null ? AppColors.accentSoft : AppColors.accent,
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
        ),
        child: Text(
          label,
          style: T.label.copyWith(
            color: onTap == null ? AppColors.accent : Colors.white,
          ),
        ),
      ),
    );
  }
}

