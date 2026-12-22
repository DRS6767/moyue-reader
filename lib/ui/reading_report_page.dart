/// 阅读报告：今天/本周/累计读了多久、连续多少天、最近一周的柱状、常读的书。
///
/// 所有数字都来自 [ReadingStats] 的本地记录（阅读器前台按秒累计），
/// 没有一处是估的 —— 书架上看书、听书里的时长不算阅读。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/reading_stats.dart';
import 'history_page.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class ReadingReportPage extends StatelessWidget {
  const ReadingReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final stats = ReadingStats.instance;
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _navBar(context),
      content: AnimatedBuilder(
        animation: stats,
        builder: (context, _) => ListView(
          padding: EdgeInsets.fromLTRB(20, topInset + 4, 20, 40),
          children: [
            _TodayCard(stats: stats),
            const SizedBox(height: 12),
            _ThreeUp(stats: stats),
            const SizedBox(height: 18),
            Text('最近 7 天', style: T.section),
            const SizedBox(height: 8),
            _WeekBars(stats: stats),
            const SizedBox(height: 20),
            _TopBooks(stats: stats),
            const SizedBox(height: 20),
            _Footnote(),
          ],
        ),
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
          Text('阅读报告', style: T.title),
          const Spacer(),
          Pressable(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const HistoryPage(),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '历史',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accent,
                  ),
                ),
                Icon(
                  IosIcons.chevron_right_rounded,
                  size: 16,
                  color: AppColors.accent,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TodayCard extends StatelessWidget {
  const _TodayCard({required this.stats});

  final ReadingStats stats;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final today = stats.todaySeconds;
    final streak = stats.streakDays;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '今天已读',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
              const Spacer(),
              _Flame(days: streak),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            ReadingStats.human(today),
            style: const TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            today >= 60
                ? '累计 ${ReadingStats.human(stats.totalSeconds)} · ${stats.activeDays} 天有阅读'
                : '翻开一本书，今天的记录就从第一分钟开始',
            style: T.caption,
          ),

          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                stats.goalMet
                    ? IosIcons.check_rounded
                    : IosIcons.timer_outlined,
                size: 13,
                color: AppColors.accent,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  stats.goalMet
                      ? '今日目标已达成 · ${stats.goalMin} 分钟'
                      : '每日目标 ${stats.goalMin} 分钟 · 还差 ${ReadingStats.human(stats.goalLeftSeconds)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              Pressable(
                onTap: () => _pickGoal(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    '改目标',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: Ios27Radii.radius(Ios27Radii.pill),
            child: LinearProgressIndicator(
              value: stats.todayGoalRatio,
              minHeight: 6,
              backgroundColor: AppColors.surface.withValues(alpha: 0.7),
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.accent),
            ),
          ),
        ],
      ),
    );
  }
}

const List<int> _kGoalOptions = <int>[15, 30, 45, 60, 90, 120];

Future<void> _pickGoal(BuildContext context) async {
  final stats = ReadingStats.instance;
  final picked = await showSheet<int>(
    context,
    Builder(
      builder: (sheet) {
        ThemeScope.watch(sheet);
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('每日阅读目标', style: T.title),
            const SizedBox(height: 6),
            Text('每天读到这个时长就算达标，按本机自然日统计', style: T.caption),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final m in _kGoalOptions)
                  Pressable(
                    onTap: () => Navigator.of(sheet).pop(m),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: ShapeDecoration(
                        color: stats.goalMin == m
                            ? AppColors.accentSoft
                            : AppColors.surfaceAlt,
                        shape: Ios27Radii.shape(Ios27Radii.pill),
                      ),
                      child: Text(
                        '$m 分钟',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: stats.goalMin == m
                              ? AppColors.accent
                              : AppColors.ink,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          ),
        );
      },
    ),
  );
  if (picked == null) return;
  unawaited(stats.setGoal(picked));
}

class _Flame extends StatelessWidget {
  const _Flame({required this.days});

  final int days;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (days <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(IosIcons.schedule_rounded, size: 13, color: AppColors.accent),
          const SizedBox(width: 3),
          Text(
            '连续 $days 天',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreeUp extends StatelessWidget {
  const _ThreeUp({required this.stats});

  final ReadingStats stats;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: _Cell(label: '本周', value: ReadingStats.short(stats.weekSeconds))),
        const SizedBox(width: 10),
        Expanded(child: _Cell(label: '累计', value: ReadingStats.short(stats.totalSeconds))),
        const SizedBox(width: 10),
        Expanded(child: _Cell(label: '阅读天数', value: '${stats.activeDays} 天')),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 3),
          Text(label, style: T.caption),
        ],
      ),
    );
  }
}

class _WeekBars extends StatelessWidget {
  const _WeekBars({required this.stats});

  final ReadingStats stats;

  static const List<String> _week = <String>['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final secs = stats.lastDays(7);
    final dates = stats.lastDayDates(7);
    final maxSec = secs.fold<int>(1, (a, b) => b > a ? b : a);
    final now = DateTime.now();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.lg),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: SizedBox(
        height: 104,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: _Bar(
                  seconds: secs[i],
                  height: secs[i] <= 0
                      ? 3
                      : (secs[i] / maxSec * 66).clamp(6, 66).toDouble(),
                  label: _week[dates[i].weekday - 1],
                  today: dates[i].day == now.day && dates[i].month == now.month,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.seconds,
    required this.height,
    required this.label,
    required this.today,
  });

  final int seconds;
  final double height;
  final String label;
  final bool today;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          seconds >= 60 ? ReadingStats.short(seconds) : '',
          maxLines: 1,
          style: TextStyle(
            fontSize: 9.5,
            height: 1,
            color: today ? AppColors.ink : AppColors.inkFaint,
          ),
        ),
        const SizedBox(height: 4),
        Container(
          height: height,
          margin: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: today ? AppColors.accent : AppColors.accentSoft,
            borderRadius: Ios27Radii.radius(Ios27Radii.xs),
          ),
        ),
        const SizedBox(height: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: today ? FontWeight.w700 : FontWeight.w400,
            color: today ? AppColors.ink : AppColors.inkSoft,
          ),
        ),
      ],
    );
  }
}

class _TopBooks extends StatelessWidget {
  const _TopBooks({required this.stats});

  final ReadingStats stats;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final top = stats.topBooks(5);
    if (top.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          children: [
            Icon(IosIcons.hourglass_bottom_rounded, size: 16, color: AppColors.inkSoft),
            const SizedBox(width: 8),
            Expanded(
              child: Text('还没有读完一分钟的书，读一会儿这里就有排名', style: T.caption),
            ),
          ],
        ),
      );
    }
    final maxSec = top.first.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('常读的书', style: T.section),
        const SizedBox(height: 8),
        for (var i = 0; i < top.length; i++) ...[
          _BookRow(
            rank: i + 1,
            title: top[i].key,
            seconds: top[i].value,
            chapters: stats.bookChapters(top[i].key),
            ratio: maxSec == 0 ? 0 : top[i].value / maxSec,
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _BookRow extends StatelessWidget {
  const _BookRow({
    required this.rank,
    required this.title,
    required this.seconds,
    required this.chapters,
    required this.ratio,
  });

  final int rank;
  final String title;
  final int seconds;
  final int chapters;
  final double ratio;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 20,
                child: Text(
                  '$rank',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: rank <= 3 ? AppColors.accent : AppColors.inkFaint,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Text(ReadingStats.short(seconds), style: T.caption),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: Ios27Radii.radius(Ios27Radii.xs),
            child: LinearProgressIndicator(
              value: ratio.clamp(0.02, 1).toDouble(),
              minHeight: 3,
              backgroundColor: AppColors.line,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.accent),
            ),
          ),
          if (chapters > 0)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text('翻过 $chapters 章', style: T.caption),
            ),
        ],
      ),
    );
  }
}

class _Footnote extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Text(
      '时长只统计阅读页在前台的时间：翻章、停留都算，锁屏、切到别的页面就停。数据存在本机，不上传。',
      style: T.caption,
    );
  }
}
