/// 写书评 / 回复：弹层输入 → 登录闸门 → POST /v1/comments（+ 可选 /v1/rating）。
///
/// 书评页与评论区共用：replyTo 为空时是一级书评（可同时打星），
/// 否则是对某条书评的回复（replyid = 该条 id）。
library;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/book_reviews.dart';
import '../data/renren_api.dart';
import 'ios27/icons.dart';
import 'renren_account_page.dart';
import 'widgets.dart';

Future<bool> openReviewComposer(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  BookReview? replyTo,
}) async {
  if (bookId <= 0) {
    _toast(context, '这本书还没匹配到人人书库，暂时写不了书评');
    return false;
  }
  final hint = replyTo == null ? '登录后才能发书评' : '登录后才能回复';
  if (!await ensureRenrenLogin(context, hint: hint)) return false;
  if (!context.mounted) return false;
  final ok = await showSheet<bool>(
    context,
    _ComposerSheet(bookId: bookId, bookTitle: bookTitle, replyTo: replyTo),
  );
  return ok == true;
}

void _toast(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
}

class _ComposerSheet extends StatefulWidget {
  const _ComposerSheet({
    required this.bookId,
    required this.bookTitle,
    this.replyTo,
  });

  final int bookId;
  final String bookTitle;
  final BookReview? replyTo;

  @override
  State<_ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends State<_ComposerSheet> {
  final TextEditingController _ctrl = TextEditingController();
  int _star = 0;
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '写点什么再发');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final replyId = int.tryParse(widget.replyTo?.id ?? '') ?? 0;
      await RenrenApi.instance.postComment(widget.bookId, text, replyId: replyId);
      if (widget.replyTo == null && _star > 0) {
        try {
          await RenrenApi.instance.rateBook(widget.bookId, _star);
        } catch (_) {
          // 评论已经发出去了，打分失败不挡住主流程。
        }
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('RenrenException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final replyTo = widget.replyTo;
    final who = RenrenApi.instance.nickname.isEmpty
        ? '当前账号'
        : RenrenApi.instance.nickname;
    // 键盘避让由 GlassSheetSurface 统一处理；这里再叠加 viewInsets
    // 会把输入区顶出玻璃面板、底部按钮被裁掉。
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            replyTo == null ? '写书评' : '回复 ${replyTo.displayName}',
            style: T.section,
          ),
          const SizedBox(height: 4),
          Text(
            '《${widget.bookTitle}》 · 以 $who 发布',
            style: T.caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (replyTo != null && replyTo.text.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.xl, 20)),
              ),
              child: Text(
                '${replyTo.displayName}：${replyTo.text}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: T.caption,
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            maxLines: 4,
            minLines: 3,
            maxLength: 500,
            style: T.body,
            decoration: InputDecoration(
              hintText: replyTo == null ? '说说这本书哪里好看、哪里劝退…' : '写回复…',
              counterText: '',
              isDense: true,
              filled: true,
              fillColor: AppColors.surfaceAlt,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.xl, 20)),
              enabledBorder: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.xl, 20)),
              focusedBorder: Ios27Radii.field(Ios27Radii.inner(Ios27Radii.xl, 20)),
            ),
          ),
          if (replyTo == null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Text('顺便打分', style: T.caption),
                const SizedBox(width: 10),
                for (var i = 1; i <= 5; i++)
                  Pressable(
                    scale: 0.9,
                    onTap: () => setState(() => _star = _star == i ? 0 : i),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: IosIcon(
                        i <= _star
                            ? IosIcons.star_rounded
                            : IosIcons.star_outline_rounded,
                        size: 22,
                        color: i <= _star ? AppColors.accent : AppColors.inkSoft,
                      ),
                    ),
                  ),
                if (_star > 0) ...[
                  const SizedBox(width: 4),
                  Text('$_star 星', style: T.caption),
                ],
              ],
            ),
          ],
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              _error,
              style: TextStyle(fontSize: 12.5, color: AppColors.danger),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: GhostButton(
                  label: '取消',
                  onTap: _busy ? null : () => Navigator.of(context).maybePop(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: PrimaryButton(
                  label: _busy ? '正在发布…' : '发布',
                  onTap: _busy ? null : _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
