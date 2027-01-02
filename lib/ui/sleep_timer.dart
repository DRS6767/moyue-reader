///
/// 【为什么要抽出来】
/// 以前两处各写一套：设置页只把分钟数存进 `app.settings.ttsSleepMinutes`，
/// 听书面板调 `tts.setSleepTimer()`（真正起作用的那把 Timer 在 TtsService 里）。
/// 结果是「设置页选了 60 分钟、面板还显示没设置」，两边互不同步。
///
/// 现在唯一的事实来源是 `TtsService.sleepMinutes`：
/// - 两处都读写它（本控件的 [onChanged] 直接调 `tts.setSleepTimer`）；
/// - 档位统一为 30~300 分钟每 30 分钟一档；
/// - 滑块无极调节，精度 1 分钟，上限 24 小时（1440 分钟）。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import 'ios27/spring_slider.dart';

import '../core/theme.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'widgets.dart' show Pressable;

/// 常设档位（分钟）
const kSleepPresets = <int>[30, 60, 90, 120, 150, 180, 210, 240, 270, 300];

/// 上限：24 小时
const kSleepMaxMinutes = 1440;

/// 分钟数 → 人类可读文案：`关闭` / `45 分钟` / `2 小时` / `2 小时 30 分钟`
String sleepTimerLabel(int minutes) {
  if (minutes <= 0) return '关闭';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '$m 分钟';
  if (m == 0) return '$h 小时';
  return '$h 小时 $m 分钟';
}

/// 定时关闭控件：一行标题 + 无极滑块 + 常设档位
///
/// [onChanged] 传 0 表示取消定时；拖动过程中只更新本地草稿，
/// 松手（onChangeEnd）/点档位才真正设置定时器，避免拖动时反复重建 Timer。
class SleepTimerControl extends StatefulWidget {
  const SleepTimerControl({
    super.key,
    required this.minutes,
    required this.onChanged,
    this.showTitle = true,
    this.compact = false,
  });

  final int minutes;
  final ValueChanged<int> onChanged;
  final bool showTitle;
  final bool compact;

  @override
  State<SleepTimerControl> createState() => _SleepTimerControlState();
}

class _SleepTimerControlState extends State<SleepTimerControl> {
  /// 滑块草稿值；0（未设置）时滑块停在 30 分钟的位置
  late int _draft = widget.minutes <= 0 ? 30 : widget.minutes;

  @override
  void didUpdateWidget(covariant SleepTimerControl old) {
    super.didUpdateWidget(old);
    // 外部改了（另一处设置 / 定时结束自动清 0）就跟随
    if (widget.minutes != old.minutes) {
      _draft = widget.minutes <= 0 ? 30 : widget.minutes;
    }
  }

  void _apply(int minutes) {
    final v = minutes <= 0 ? 0 : minutes.clamp(1, kSleepMaxMinutes);
    setState(() {
      if (v > 0) _draft = v;
    });
    widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final active = widget.minutes > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showTitle)
          Row(
            children: [
              Text('定时关闭', style: T.label),
              const Spacer(),
              Text(
                active ? '${sleepTimerLabel(widget.minutes)}后停止' : '未设置',
                style: T.caption.copyWith(
                  color: active ? AppColors.accent : AppColors.inkSoft,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        if (widget.showTitle) SizedBox(height: widget.compact ? 4 : 8),

        // ---- 无极调节：1 ~ 1440 分钟 ----
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            activeTrackColor: active ? AppColors.accent : AppColors.line,
            inactiveTrackColor: AppColors.line,
            thumbColor: active ? AppColors.accent : AppColors.inkSoft,
          ),
          child: SpringSlider(
            min: 1,
            max: kSleepMaxMinutes.toDouble(),
            // 未设置时停在 30 分钟，拖一下就直接生效
            value: _draft.toDouble().clamp(1, kSleepMaxMinutes.toDouble()),
            label: sleepTimerLabel(_draft),
            onChanged: (v) => setState(() => _draft = v.round()),
            onChangeEnd: (v) => _apply(v.round()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Text('1 分钟', style: T.caption.copyWith(fontSize: 11)),
              const Spacer(),
              // 1440 分钟铺满整条轨道时 1px ≈ 1.4 分钟，拖动点不准；
              // 给一对 ±1 分钟按钮，才能真的「精确到分钟」。
              _step(IosIcons.remove_rounded, -1),
              const SizedBox(width: 6),
              // 【v1.32.0 数字滚动】拖滑块时分钟数逐位滚（多段式文案自动不滚）。
              RollingText(
                '拖到 ${sleepTimerLabel(_draft)}',
                style: T.caption.copyWith(
                  fontSize: 11.5,
                  color: active ? AppColors.accent : AppColors.inkSoft,
                ),
              ),
              const SizedBox(width: 6),
              _step(IosIcons.add_rounded, 1),
              const Spacer(),
              Text('24 小时', style: T.caption.copyWith(fontSize: 11)),
            ],
          ),
        ),

        SizedBox(height: widget.compact ? 8 : 12),

        // ---- 常设档位 ----
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            // 【v1.32.0 错峰入场】档位一颗一颗落位。
            _chip('关闭', widget.minutes <= 0, () => widget.onChanged(0)),
            for (var i = 0; i < kSleepPresets.length; i++)
              StaggerItem.maybe(
                index: i + 1,
                group: 'sleep-chips',
                track: false,
                child: _chip(
                  kSleepPresets[i] % 60 == 0
                      ? '${kSleepPresets[i] ~/ 60} 小时'
                      : '${kSleepPresets[i]} 分钟',
                  widget.minutes == kSleepPresets[i],
                  () => _apply(kSleepPresets[i]),
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// ±1 分钟微调按钮
  Widget _step(IconData icon, int delta) {
    return Pressable(
      onTap: () => _apply(_draft + delta),
      child: Container(
        width: 26,
        height: 26,
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: IosIcon(icon, size: 15, color: AppColors.ink),
      ),
    );
  }

  Widget _chip(String text, bool on, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: ShapeDecoration(
          color: on ? AppColors.accent : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: RollingText(
          text,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.2,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            color: on ? Colors.white : AppColors.ink,
          ),
        ),
      ),
    );
  }
}
