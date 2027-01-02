/// 下载任务：后台正在跑什么，一眼看完。
///
/// 用户的原话：「添加下载任务的按钮，点击可以看到后台在进行什么任务」。
/// 后台的任务不止下载一件事 —— 全源扫描、AI 抓整本、批量合成音频、
/// 缓存整本漫画、导出都在跑，各自把进度塞在自己的卡片里。这个页面把
/// `TaskBoard`（[TaskBoard]）里登记的每一条按「正在跑 → 刚结束」列出来，
/// 并且**能停**：能停的（下载 / 扫描）直接给停止按钮。
///
/// 为什么不自己持有任何业务对象：任务是业务层 `begin/update/finish` 登记
/// 出来的，这里只读文案与数字。业务结束时它会自己摘牌，面板跟着刷新，
/// 不需要反向依赖谁。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../assistant/search/web_novel_service.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/task_board.dart';
import '../main.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class DownloadTasksPage extends StatefulWidget {
  const DownloadTasksPage({super.key});

  @override
  State<DownloadTasksPage> createState() => _DownloadTasksPageState();
}

class _DownloadTasksPageState extends State<DownloadTasksPage> {
  /// 留着「刚完成」那几条的扫除定时器。
  ///
  /// 面板开着的时候如果没有定时扫，一条刚完成的任务会一直挂在列表里：
  /// 业务层 finish 之后就不再有 notify，`sweep` 也没人调 —— 用户看着
  /// 「已完成」停在那一动不动，会以为卡住了。这里按 [TaskBoard.keepFinished]
  /// 的节奏扫一次，扫掉就 refresh；扫不干净说明还有活干，再排下一轮。
  Timer? _sweepTimer;

  @override
  void initState() {
    super.initState();
    TaskBoard.instance.addListener(_onBoard);
    // 进来先清一次超期的已结束任务，别让三天前的记录还挂在列表底部
    TaskBoard.instance.sweep();
    _ensureSweep();
  }

  @override
  void dispose() {
    _sweepTimer?.cancel();
    TaskBoard.instance.removeListener(_onBoard);
    super.dispose();
  }

  void _onBoard() {
    if (!mounted) return;
    setState(() {});
    // 【v1.26.32】只靠 initState 排一次扫除是不够的：面板打开时若没有
    // 「已结束」任务，定时器跑完就不再排下一轮；此后某个**正在跑**的任务
    // 才 finish —— 这一次 notify 只触发 setState，没人给它排扫除，那条
    // 「已完成」就会一直挂在列表里（正好是要修的那个现象的死角）。
    // 所以每次表变动都确认一下：只要有已结束还没清掉的，就要有定时器在跑。
    _ensureSweep();
  }

  /// 确保「有已结束任务」时一定有一轮扫除在排队（幂等）。
  void _ensureSweep() {
    if (_sweepTimer?.isActive ?? false) return;
    final hasFinished = TaskBoard.instance.tasks.any((t) => t.finished);
    if (hasFinished) _scheduleSweep();
  }

  void _scheduleSweep() {
    _sweepTimer?.cancel();
    _sweepTimer = Timer(TaskBoard.keepFinished, () {
      if (!mounted) return;
      TaskBoard.instance.sweep();
      // 还有已结束的在等过期就继续排，直到清空
      final stillFinished = TaskBoard.instance.tasks.any((t) => t.finished);
      if (stillFinished) _scheduleSweep();
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final tasks = TaskBoard.instance.tasks;
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('下载任务', style: T.title)),
          ],
        ),
      ),
      // 【v1.26.38】平板上收到 720 居中：任务卡是「左边标题 + 右边停止按钮」
      // 的结构，1200 宽时两颗东西隔了半米，点错的风险比看错更大。
      content: StaggerHost(
        child: TabletFrame(
          maxWidth: Layout.listMaxWidth,
          child: tasks.isEmpty
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: const EmptyHint(
                    icon: IosIcons.hourglass_bottom_rounded,
                    title: '后台没有在跑的任务',
                  ),
                )
              : ListView.builder(
                  padding: EdgeInsets.fromLTRB(14, topInset + 8, 14, 24),
                  itemCount: tasks.length,
                  // 任务卡错峰入场：头两屏。
                  itemBuilder: (_, i) => StaggerItem.maybe(
                    index: i,
                    group: 'tasks',
                    child: _taskCard(tasks[i]),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _taskCard(BackgroundTask t) {
    // 能手动停的：下载 / 合成走 OfflineCenter，扫描走 WebNovelService.stopScan，
    // 抓整本走 WebNovelService.cancelFetch。「导出」没有可中断入口，不给假按钮。
    final stoppable =
        !t.finished &&
        (t.kind == '下载' ||
            t.kind == '合成音频' ||
            t.kind == '扫描' ||
            t.kind == '抓取');
    // 只有真正成功才把进度条收成满格。失败任务可能只跑到一半，若跟着
    // finished 一律画 100%，红叉旁边却是满进度，会让用户误以为任务跑完了。
    final completed = t.finished && !t.cancelled && t.error == null;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: ShapeDecoration(
                  color: t.finished
                      ? AppColors.surfaceAlt
                      : AppColors.accentSoft,
                  shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 12)),
                ),
                child: Text(
                  t.kind,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: t.finished ? AppColors.inkFaint : AppColors.accent,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  t.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (stoppable)
                TextButton(
                  onPressed: () => _stop(t),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('停止', style: TextStyle(fontSize: 13)),
                )
              else if (t.finished)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(
                    t.cancelled
                        ? IosIcons.cancel_rounded
                        : t.error == null
                        ? IosIcons.check_circle_rounded
                        : IosIcons.error_outline_rounded,
                    size: 17,
                    color: t.cancelled
                        ? AppColors.inkFaint
                        : t.error == null
                        ? AppColors.accent
                        : AppColors.danger,
                  ),
                ),
            ],
          ),
          if (t.detail.isNotEmpty || t.error != null) ...[
            const SizedBox(height: 6),
            Text(
              t.error ?? t.detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: t.error != null ? AppColors.danger : AppColors.inkSoft,
              ),
            ),
          ],
          // 有总量才画进度条：`total <= 0` 表示还数不清（正在探目录等），
          // 画一条恒为 0 的条只会让人以为卡住了。
          if (t.ratio != null) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                Expanded(
                  child: ClipPath(
                    clipper: Ios27Radii.clipper(Ios27Radii.xs),
                    child: LinearProgressIndicator(
                      value: completed ? 1 : t.ratio,
                      minHeight: 3,
                      backgroundColor: AppColors.line,
                      valueColor: AlwaysStoppedAnimation(
                        completed
                            ? AppColors.inkFaint
                            : t.error != null
                            ? AppColors.danger
                            : AppColors.accent,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 【v1.32.0 数字滚动】进度百分比逐位滚：下载/合成这类每秒
                // 都在变的数字，逐位滚动比整串重绘安静得多（整串换字会让
                // 右边缘一个像素跳一下）。
                RollingNumber(
                  value: completed
                      ? 100
                      : ((t.ratio ?? 0) * 100).clamp(0, 100).round(),
                  suffix: '%',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.2,
                    color: completed
                        ? AppColors.inkFaint
                        : t.error != null
                        ? AppColors.danger
                        : AppColors.inkSoft,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 停掉一个任务。
  ///
  /// 走各自的业务入口而不是从登记簿里删 —— 删了只让面板变干净，后台还在
  /// 跑、还在耗电耗流量。这里必须真的让它停。
  void _stop(BackgroundTask t) {
    switch (t.kind) {
      case '扫描':
        WebNovelService.instance.stopScan(reason: 'user');
      case '抓取':
        WebNovelService.instance.cancelFetch(t.id);
      default:
        offline.cancel();
    }
  }
}
