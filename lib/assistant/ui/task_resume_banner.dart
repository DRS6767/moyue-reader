/// AI 助手 · 会话栏里的「未完成任务恢复」横幅与详情面板。
///
/// 对应 dsh-Go 的 AutoResumeBanner：进程被杀或停在半路后重启，列出上次没跑完
/// 的对话，可一键全部继续 / 忽略 / 查看每条状态（排队、恢复中、已接回、失败）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/widgets.dart' show showSheet;
import '../core/agent_runner.dart';
import '../core/task_recovery.dart';

class TaskResumeBanner extends StatelessWidget {
  const TaskResumeBanner({super.key, required this.onOpen});

  /// 恢复成功后跳到那条会话（只切会话，不打断任务）。
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TaskRecovery.instance,
      builder: (context, _) {
        final rec = TaskRecovery.instance;
        final items = rec.items;
        if (items.isEmpty) return const SizedBox.shrink();
        final awaiting = rec.awaitingCount;
        final moving = items
            .where(
              (i) =>
                  i.status == AutoResumeStatus.queued ||
                  i.status == AutoResumeStatus.resuming,
            )
            .length;
        final resumed = items
            .where((i) => i.status == AutoResumeStatus.resumed)
            .length;
        final failed = items
            .where((i) => i.status == AutoResumeStatus.failed)
            .length;
        final (String title, String body) = awaiting > 0
            ? ('$awaiting 个对话上次没跑完', '点「全部继续」在原对话里接着做，已输出的内容不会丢。')
            : moving > 0
            ? ('正在恢复 $moving 个对话…', '恢复后可在对应会话里看到进度。')
            : ('上次的对话已处理', '已恢复 $resumed 个，失败 $failed 个。');

        Future<void> resumeAll() async {
          final first = rec.awaitingItems.isEmpty
              ? null
              : rec.awaitingItems.first.sessionId;
          await rec.resume(AgentRunner.instance.resumeMarker);
          if (first != null) onOpen(first);
        }

        void details() {
          unawaited(
            showSheet<void>(
              context,
              _ResumeSheet(onOpen: onOpen),
            ),
          );
        }

        final btnStyle = TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: AppColors.accent,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        );

        return Padding(
          padding: const EdgeInsets.fromLTRB(14.77, 0, 14.77, 8),
          child: Material(
            color: AppColors.accent.withValues(alpha: 0.07),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Ios27Radii.sm),
              side: BorderSide(
                color: AppColors.accent.withValues(alpha: 0.22),
                width: 0.6,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: details,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 9, 6, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            moving > 0 && awaiting == 0
                                ? IosIcons.sync_rounded
                                : IosIcons.history_rounded,
                            size: 16,
                            color: AppColors.accent,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                body,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  height: 1.4,
                                  color: AppColors.inkSoft,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (awaiting > 0)
                          TextButton(
                            style: btnStyle,
                            onPressed: moving > 0 ? null : () => unawaited(resumeAll()),
                            child: const Text('全部继续'),
                          )
                        else if (moving == 0)
                          TextButton(
                            style: btnStyle,
                            onPressed: rec.clearSettled,
                            child: const Text('清除'),
                          ),
                        if (awaiting > 0)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              foregroundColor: AppColors.inkFaint,
                              textStyle: const TextStyle(fontSize: 12),
                            ),
                            onPressed: moving > 0
                                ? null
                                : () => unawaited(
                                    rec.dismiss(
                                      [for (final it in rec.awaitingItems) it.sessionId],
                                    ),
                                  ),
                            child: const Text('忽略'),
                          ),
                        TextButton(
                          style: btnStyle,
                          onPressed: details,
                          child: const Text('详情'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ResumeSheet extends StatelessWidget {
  const _ResumeSheet({required this.onOpen});

  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TaskRecovery.instance,
      builder: (context, _) {
        final rec = TaskRecovery.instance;
        final items = rec.items;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('未完成的对话', style: T.section),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        IosIcons.close_rounded,
                        size: 20,
                        color: AppColors.inkFaint,
                      ),
                      tooltip: '关闭',
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        '没有需要恢复的对话',
                        style: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final it in items) _row(context, it),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (rec.awaitingCount > 0) ...[
                      TextButton(
                        onPressed: () => unawaited(
                          rec.dismiss([
                            for (final it in rec.awaitingItems) it.sessionId,
                          ]),
                        ),
                        child: const Text('忽略全部'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            final first = rec.awaitingItems.isEmpty
                                ? null
                                : rec.awaitingItems.first.sessionId;
                            unawaited(
                              rec.resume(AgentRunner.instance.resumeMarker).then((_) {
                                if (!context.mounted) return;
                                if (first != null) {
                                  Navigator.pop(context);
                                  onOpen(first);
                                }
                              }),
                            );
                          },
                          child: Text('全部继续（${rec.awaitingCount}）'),
                        ),
                      ),
                    ] else
                      Expanded(
                        child: OutlinedButton(
                          onPressed: rec.hasSettled
                              ? () {
                                  rec.clearSettled();
                                  Navigator.pop(context);
                                }
                              : null,
                          child: const Text('清除已结束'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, AutoResumeItem it) {
    final rec = TaskRecovery.instance;
    final (IconData icon, Color color, String note) = switch (it.status) {
      AutoResumeStatus.awaiting => (
        IosIcons.pause_rounded,
        AppColors.accent,
        '等待决定',
      ),
      AutoResumeStatus.queued => (
        IosIcons.sync_rounded,
        AppColors.inkSoft,
        '排队中',
      ),
      AutoResumeStatus.resuming => (
        IosIcons.play_arrow_rounded,
        AppColors.accent,
        '正在恢复…',
      ),
      AutoResumeStatus.resumed => (
        IosIcons.check_circle_rounded,
        AppColors.accent,
        '已接回',
      ),
      AutoResumeStatus.failed => (
        IosIcons.error_outline_rounded,
        AppColors.danger,
        it.error ?? '未能恢复',
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          IosIcon(icon, size: 17, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  it.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink,
                  ),
                ),
                Text(
                  note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: color),
                ),
              ],
            ),
          ),
          if (it.status == AutoResumeStatus.awaiting)
            TextButton(
              onPressed: () {
                final sid = it.sessionId;
                unawaited(
                  rec
                      .resume(AgentRunner.instance.resumeMarker, sessionIds: [sid])
                      .then((_) {
                        if (!context.mounted) return;
                        if (rec.items.any(
                          (e) => e.sessionId == sid && e.status == AutoResumeStatus.resumed,
                        )) {
                          Navigator.pop(context);
                          onOpen(sid);
                        }
                      }),
                );
              },
              child: const Text('继续'),
            )
          else if (it.status == AutoResumeStatus.resumed)
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                onOpen(it.sessionId);
              },
              child: const Text('打开'),
            ),
        ],
      ),
    );
  }
}