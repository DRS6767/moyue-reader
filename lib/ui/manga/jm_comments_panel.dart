/// 禁漫（JM）详情页评论区：列表 / 发表 / 回复 / 删除 / 图片（ReviewImageGrid）。
library;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../data/jm_api.dart';
import '../ios27/icons.dart';
import '../review_images.dart';
import '../widgets.dart';
import 'jm_account_page.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

String _errText(Object e) => e
    .toString()
    .replaceFirst('JmException: ', '')
    .replaceFirst('Exception: ', '');

class JmCommentsPanel extends StatefulWidget {
  const JmCommentsPanel({
    super.key,
    required this.albumId,
    required this.initialCount,
    this.onCountChanged,
  });

  final String albumId;
  final int initialCount;
  final ValueChanged<int>? onCountChanged;

  @override
  State<JmCommentsPanel> createState() => _JmCommentsPanelState();
}

class _JmCommentsPanelState extends State<JmCommentsPanel> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  final List<JmComment> _items = <JmComment>[];
  int _total = 0;
  int _page = 1;
  int _gen = 0;
  bool _loading = true;
  bool _more = false;
  bool _sending = false;
  String _error = '';
  JmComment? _replyTo;

  @override
  void initState() {
    super.initState();
    _total = widget.initialCount;
    _load(reset: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _load({bool reset = false}) async {
    // 重置加载还在飞时不要又发一条「下一页」：两条共用同一个 gen，
    // 回来顺序一乱会把第一页和下一页交叉合并/重复。
    if (!reset && (_more || _loading)) return;
    final gen = reset ? ++_gen : _gen;
    final page = reset ? 1 : _page + 1;
    setState(() {
      if (reset) {
        _loading = true;
        _more = false;
        _error = '';
      } else {
        _more = true;
      }
    });
    try {
      final r = await JmApi.instance.comments(widget.albumId, page: page);
      if (!mounted || gen != _gen) return;
      setState(() {
        if (reset) _items.clear();
        final seen = _items.map((e) => e.id).toSet();
        for (final c in r.items) {
          final key = c.id.isEmpty ? c.content.hashCode.toString() : c.id;
          if (seen.add(key)) _items.add(c);
        }
        _total = r.total;
        _page = page;
        _loading = false;
        _more = false;
        _error = '';
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _more = false;
        _error = _errText(e);
      });
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      _toast('请输入评论内容');
      return;
    }
    // 登录弹层等待期间也要先占住发送态，否则连点两下会发出两条重复评论。
    setState(() => _sending = true);
    try {
      final ok = await ensureJmLogin(context, hint: '登录禁漫账号后才能发表评论');
      if (!ok || !mounted) return;
      final target = _replyTo;
      await JmApi.instance.addComment(
        widget.albumId,
        target == null ? text : '回复 @${target.author}：$text',
        commentId: target?.id,
      );
      if (!mounted) return;
      _ctrl.clear();
      _replyTo = null;
      _focus.unfocus();
      _toast('评论已发表');
      await _load(reset: true);
    } catch (e) {
      if (!mounted) return;
      _toast('发表评论失败：${_errText(e)}');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _delete(JmComment c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('删除评论', style: T.section),
        content: const Text('确定删除这条评论吗？'),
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
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await JmApi.instance.deleteComment(c.id, albumId: widget.albumId);
      if (!mounted) return;
      _toast('评论已删除');
      await _load(reset: true);
    } catch (e) {
      if (mounted) _toast('删除评论失败：${_errText(e)}');
    }
  }

  void _reply(JmComment c) {
    setState(() => _replyTo = c);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final logged = JmApi.instance.loggedIn;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('评论', style: T.section),
              const SizedBox(width: 6),
              Text('$_total', style: T.caption),
              const Spacer(),
              Pressable(
                onTap: _loading ? null : () => _load(reset: true),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    IosIcons.refresh_rounded,
                    size: 17,
                    color: AppColors.inkSoft,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_replyTo != null)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: AppColors.accentSoft,
                shape: Ios27Radii.shape(Ios27Radii.sm),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '回复 @${_replyTo!.author}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AppColors.accent),
                    ),
                  ),
                  Pressable(
                    onTap: () => setState(() => _replyTo = null),
                    child: Icon(IosIcons.close_rounded, size: 15, color: AppColors.accent),
                  ),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 4,
                  style: T.body,
                  decoration: InputDecoration(
                    hintText: logged ? '写评论…' : '登录后可发表评论',
                    isDense: true,
                    filled: true,
                    fillColor: AppColors.surfaceAlt,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    border: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.md, 12)),
              enabledBorder: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.md, 12)),
              focusedBorder: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.md, 12)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Pressable(
                onTap: _sending ? null : _send,
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: AppColors.accent,
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                  ),
                  child: Text(
                    _sending ? '…' : '发表',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                children: [
                  Text(
                    '评论加载失败：$_error',
                    style: TextStyle(fontSize: 12, color: AppColors.danger),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () => _load(reset: true),
                    child: const Text('重试'),
                  ),
                ],
              ),
            )
          else if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text('还没有评论，来抢沙发', style: T.caption),
            )
          else ...[
            for (final c in _items) _commentTile(c, 0),
            if (_items.length < _total)
              Center(
                child: _more
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton(
                        onPressed: () => _load(reset: false),
                        child: const Text('加载更多评论'),
                      ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _commentTile(JmComment c, int depth) {
    final pad = depth > 2 ? 12.0 : depth * 14.0;
    return Padding(
      padding: EdgeInsets.only(left: pad, top: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
        decoration: ShapeDecoration(
          color: depth == 0 ? AppColors.surfaceAlt : Colors.transparent,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    c.author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: depth == 0 ? AppColors.ink : AppColors.inkSoft,
                    ),
                  ),
                ),
                if (c.time.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(c.time, style: T.caption),
                ],
              ],
            ),
            if (c.content.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  c.content,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: AppColors.ink,
                  ),
                ),
              ),
            if (c.images.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: ReviewImageGrid(
                  urls: c.images,
                  referer: '${JmApi.instance.base}/',
                ),
              ),
            const SizedBox(height: 4),
            Row(
              children: [
                TextButton(
                  onPressed: () => _reply(c),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 26),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('回复', style: TextStyle(fontSize: 12)),
                ),
                if (c.isMine && c.id.isNotEmpty)
                  TextButton(
                    onPressed: () => _delete(c),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      foregroundColor: AppColors.danger,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('删除', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
            for (final r in c.replies) _commentTile(r, depth + 1),
          ],
        ),
      ),
    );
  }
}