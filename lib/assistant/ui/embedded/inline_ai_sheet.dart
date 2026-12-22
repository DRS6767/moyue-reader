/// AI 助手 · 阅读内嵌 AI 面板
///
/// 两个入口，都用同一个底部面板：
///  1. 长按段落 → 菜单里「AI」→ 概括 / 翻译 / 解析 / 写批注；
///  2. 阅读页顶栏或工具栏「整章 AI」→ 总结本章 / 就本章提问。
///
/// 显示方式：底部 sheet（`showSheet`），不占正文、不压栈，关掉即走。
/// 写批注的动作**不直接写**，而是把结果填进面板让用户改一下再存——
/// 免得 AI 的措辞被当成「用户自己的批注」落库。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/bus.dart' show toast;
import '../../../core/ios27.dart';
import '../../../core/theme.dart';
import '../../../ui/ios27/components.dart' show showIosSheet;
import '../../../ui/ios27/icons.dart';
import '../../../ui/motion/stagger.dart';
import '../../bridge/app_bridge.dart';
import '../../config/profile_store.dart';
import '../../core/quick_ask.dart';
import '../settings_page.dart';

/// 长按段落后打开：对这一段做四件事
Future<void> showInlineAiSheet(
  BuildContext context, {
  required String text,
  required String bookTitle,
  required String chapterName,
  required int chapterIndex,
  required int lineIndex,
}) {
  return showIosSheet<void>(
    context,
    _InlineAiSheet(
      text: text,
      bookTitle: bookTitle,
      chapterName: chapterName,
      chapterIndex: chapterIndex,
      lineIndex: lineIndex,
    ),
  );
}

/// 整章 AI：总结 / 提问
Future<void> showChapterAiSheet(
  BuildContext context, {
  required String bookTitle,
  required String chapterName,
  required String chapterText,
}) {
  return showIosSheet<void>(
    context,
    _ChapterAiSheet(
      bookTitle: bookTitle,
      chapterName: chapterName,
      chapterText: chapterText,
    ),
  );
}

class _InlineAiSheet extends StatefulWidget {
  final String text;
  final String bookTitle;
  final String chapterName;
  final int chapterIndex;
  final int lineIndex;

  const _InlineAiSheet({
    required this.text,
    required this.bookTitle,
    required this.chapterName,
    required this.chapterIndex,
    required this.lineIndex,
  });

  @override
  State<_InlineAiSheet> createState() => _InlineAiSheetState();
}

class _InlineAiSheetState extends State<_InlineAiSheet> {
  InlineAiAction _action = InlineAiAction.summarize;
  String _out = '';
  String _error = '';
  bool _busy = false;
  bool _savingNote = false;
  StreamSubscription<String>? _noop;
  int _reqSeq = 0;

  @override
  void dispose() {
    _noop?.cancel();
    super.dispose();
  }

  Future<void> _run(InlineAiAction action) async {
    final p = ProfileStore.instance.active;
    if (p == null || !p.usable) {
      setState(() => _error = '还没配置接口。先去设置里填一个能用的 API。');
      return;
    }
    final seq = ++_reqSeq;
    setState(() {
      _action = action;
      _busy = true;
      _out = '';
      _error = '';
    });
    try {
      final r = await QuickAsk.run(
        profile: p,
        preset: InlineAiPreset.of(action),
        text: widget.text,
        context: '《${widget.bookTitle}》· ${widget.chapterName}',
        onDelta: (c) {
          if (!mounted || seq != _reqSeq) return;
          setState(() => _out += c);
        },
      );
      if (!mounted || seq != _reqSeq) return;
      setState(() {
        _out = r;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || seq != _reqSeq) return;
      setState(() {
        _busy = false;
        _error = _friendly('$e');
      });
    }
  }

  String _friendly(String e) {
    final s = e.replaceAll('LlmFcException: ', '');
    if (s.contains('401') || s.contains('403')) return '密钥无效或没权限（$s）。';
    if (s.contains('429')) return '免费源限流了，等一会儿再试，或换一个配置档案。';
    if (s.toLowerCase().contains('timeout')) return '请求超时：网络慢或免费源排队。';
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  Future<void> _saveAsNote() async {
    final t = _out.trim();
    if (t.isEmpty) return;
    setState(() => _savingNote = true);
    try {
      // bookId 不能留空：书签/批注是按 bookId 归档的，空 id 会变成孤儿记录。
      // 用书名反查（AppBridge 内部走书架精确→模糊匹配）。
      final bookId = AppBridge.instance.resolveBookId(widget.bookTitle) ?? '';
      if (bookId.isEmpty) {
        if (mounted) setState(() => _savingNote = false);
        toast('书架里找不到《${widget.bookTitle}》，没法存批注。');
        return;
      }
      final r = await AppBridge.instance.addNote(
        bookId: bookId,
        bookName: widget.bookTitle,
        sourceName: '',
        chapterIndex: widget.chapterIndex,
        chapterName: widget.chapterName,
        text: t,
      );
      if (!mounted) return;
      toast(r.ok ? r.message : r.message);
      if (r.ok) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final bottom = MediaQuery.paddingOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottom + 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('AI', style: T.section),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.chapterName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                icon: Icon(
                  IosIcons.close_rounded,
                  size: 17,
                  color: AppColors.inkFaint,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 被处理的那段原文：一眼能对上是哪句
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 88),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(Ios27Radii.sm),
            ),
            child: SingleChildScrollView(
              child: Text(
                widget.text,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.6,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (var i = 0; i < InlineAiPreset.all.length; i++)
                // 【v1.32.0 错峰入场】动作胶囊一颗一颗落位。
                StaggerItem.maybe(
                  index: i,
                  group: 'inline-ai-chips',
                  track: false,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _chip(
                      InlineAiPreset.all[i].label,
                      active: _action == InlineAiPreset.all[i].action,
                      onTap: _busy
                          ? null
                          : () => _run(InlineAiPreset.all[i].action),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.34,
            ),
            child: SingleChildScrollView(
              child: _error.isNotEmpty
                  ? _errorBox(_error)
                  : (_out.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: _busy
                                ? Row(
                                    children: [
                                      SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.5,
                                          valueColor: AlwaysStoppedAnimation(
                                            AppColors.inkFaint,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '正在处理…',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: AppColors.inkFaint,
                                        ),
                                      ),
                                    ],
                                  )
                                : Text(
                                    '选一个动作，我会处理上面这一段。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors.inkFaint,
                                    ),
                                  ),
                          )
                        : SelectableText(
                            _out,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.65,
                              color: AppColors.ink,
                            ),
                          )),
            ),
          ),
          if (_out.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _out));
                    toast('已复制');
                  },
                  icon: Icon(
                    IosIcons.copy_rounded,
                    size: 15,
                    color: AppColors.inkSoft,
                  ),
                  label: Text(
                    '复制',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
                  ),
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  onPressed: _savingNote ? null : _saveAsNote,
                  icon: Icon(
                    IosIcons.edit_note_rounded,
                    size: 16,
                    color: AppColors.accent,
                  ),
                  label: Text(
                    _savingNote ? '保存中…' : '存为批注',
                    style: TextStyle(fontSize: 12.5, color: AppColors.accent),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const AssistantSettingsPage(),
                      ),
                    );
                    if (mounted) setState(() {});
                  },
                  child: Text(
                    '接口设置',
                    style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _chip(String label, {required bool active, VoidCallback? onTap}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: active ? AppColors.accent : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(Ios27Radii.pill),
          border: Border.all(
            color: active ? AppColors.accent : AppColors.line,
            width: 0.5,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? Colors.white : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _errorBox(String msg) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
      ),
      child: Text(
        msg,
        style: TextStyle(fontSize: 12, height: 1.55, color: AppColors.danger),
      ),
    );
  }
}

// ===================================================================

class _ChapterAiSheet extends StatefulWidget {
  final String bookTitle;
  final String chapterName;
  final String chapterText;

  const _ChapterAiSheet({
    required this.bookTitle,
    required this.chapterName,
    required this.chapterText,
  });

  @override
  State<_ChapterAiSheet> createState() => _ChapterAiSheetState();
}

class _ChapterAiSheetState extends State<_ChapterAiSheet> {
  final _question = TextEditingController();
  String _out = '';
  String _error = '';
  bool _busy = false;
  int _seq = 0;

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  Future<void> _ask({String question = ''}) async {
    final p = ProfileStore.instance.active;
    if (p == null || !p.usable) {
      setState(() => _error = '还没配置接口。先去设置里填一个能用的 API。');
      return;
    }
    final seq = ++_seq;
    setState(() {
      _busy = true;
      _out = '';
      _error = '';
    });
    try {
      final r = await QuickAsk.askAboutChapter(
        profile: p,
        bookTitle: widget.bookTitle,
        chapterName: widget.chapterName,
        chapterText: widget.chapterText,
        question: question,
        onDelta: (c) {
          if (!mounted || seq != _seq) return;
          setState(() => _out += c);
        },
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _out = r;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _busy = false;
        _error = '$e'.replaceAll('LlmFcException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final bottom = MediaQuery.paddingOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottom + 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('AI 读这一章', style: T.section),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.chapterName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                icon: Icon(
                  IosIcons.close_rounded,
                  size: 17,
                  color: AppColors.inkFaint,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              _chip('总结本章', onTap: _busy ? null : () => _ask()),
              const SizedBox(width: 8),
              Text(
                widget.chapterText.length > 12000
                    ? '正文较长，只取前 12000 字'
                    : '${widget.chapterText.length} 字',
                style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(Ios27Radii.md),
              border: Border.all(color: AppColors.line, width: 0.5),
            ),
            child: TextField(
              controller: _question,
              style: TextStyle(fontSize: 13, color: AppColors.ink),
              textInputAction: TextInputAction.send,
              onSubmitted: (v) {
                if (v.trim().isEmpty) return;
                _ask(question: v.trim());
              },
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '就本章提个问题，如「主角为什么要走？」',
                hintStyle: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                suffixIcon: IconButton(
                  onPressed: _busy
                      ? null
                      : () {
                          final v = _question.text.trim();
                          if (v.isNotEmpty) _ask(question: v);
                        },
                  icon: Icon(
                    IosIcons.arrow_upward_rounded,
                    size: 17,
                    color: AppColors.accent,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.4,
            ),
            child: SingleChildScrollView(
              child: _error.isNotEmpty
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      decoration: BoxDecoration(
                        color: AppColors.danger.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(Ios27Radii.sm),
                      ),
                      child: Text(
                        _error,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.55,
                          color: AppColors.danger,
                        ),
                      ),
                    )
                  : (_out.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: _busy
                                ? Row(
                                    children: [
                                      SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.5,
                                          valueColor: AlwaysStoppedAnimation(
                                            AppColors.inkFaint,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '正在读这一章…',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: AppColors.inkFaint,
                                        ),
                                      ),
                                    ],
                                  )
                                : const SizedBox.shrink(),
                          )
                        : SelectableText(
                            _out,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.65,
                              color: AppColors.ink,
                            ),
                          )),
            ),
          ),
          if (_out.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: RoundedCardHint(text: 'AI 的理解可能有偏差，重要内容还是读原文。'),
            ),
        ],
      ),
    );
  }

  Widget _chip(String label, {VoidCallback? onTap}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.accentSoft,
          borderRadius: BorderRadius.circular(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.accent,
          ),
        ),
      ),
    );
  }
}

/// 一行小字提示（灰）
class RoundedCardHint extends StatelessWidget {
  final String text;
  const RoundedCardHint({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Row(
      children: [
        Icon(
          IosIcons.info_outline_rounded,
          size: 12,
          color: AppColors.inkFaint,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
          ),
        ),
      ],
    );
  }
}

/// 供阅读页直接用的一行 helper：不依赖 BuildContext 之外的任何状态
Future<void> inlineAiForParagraph(
  BuildContext context, {
  required String text,
  required String bookTitle,
  required String chapterName,
  required int chapterIndex,
  required int lineIndex,
}) => showInlineAiSheet(
  context,
  text: text,
  bookTitle: bookTitle,
  chapterName: chapterName,
  chapterIndex: chapterIndex,
  lineIndex: lineIndex,
);
