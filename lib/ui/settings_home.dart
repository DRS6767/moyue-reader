/// 设置首页的渐进披露（v1.36.x）。
///
/// 问题：设置页一直是一张 10 组 39 行的长列表（还常驻在 Shell 的 PageView 里），
/// 「深色模式」「定时关闭」「下载」这些天天用的项也被埋在中间，得先滚一遍。
/// 做法是渐进披露，而不是砍功能：
///   · 首屏只留「常用」的 4 行 + 一个带文字、带计数的「更多设置」入口；
///   · 其余分组与行原样保留，点一下**就地**展开在同一页里，再点收起；
///   · 全程只有两层：常用/入口 → 展开后的分组与行；不跳新页、不弹层、不改路由；
///   · 每一行仍由设置页原来的 `_row` / `_switchRow` 构造，值与开关逻辑
///     只有一份；本文件只管「何时显示」，不碰任何设置项的实现。
library;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';

/// 设置页的一个分组：标题 + 图标 + 若干行（+ 可选小字标签）。
///
/// 手机端按顺序铺成一张长列表；平板端这两样东西分别变成左窗格的分类项
/// 和右窗格的详情内容，所以「分组的身份」必须独立成一个对象。
class SettingsSection {
  final String title;
  final IconData icon;
  final List<Widget> children;

  /// 标题旁的小字标签（v1.26.35），如「实验性」。为 null 不显示。
  final String? badge;

  const SettingsSection(this.title, this.icon, this.children, {this.badge});
}

/// 铺一个分组：设置页把它接到自己的 `_group`（[IosGroup] + 错峰入场）上，
/// 这样展开后的分组与原来的长列表长得完全一样，样式只有一份实现。
typedef SettingsGroupBuilder = Widget Function(
  String title,
  List<Widget> children, {
  String? badge,
  int? index,
});

/// 设置首页（手机单列）的渐进披露容器。
///
/// [pinned] 是「常用」区的行，[sections] 是折叠在「更多设置」里的其余分组。
/// [expanded] 由页面持有（[State] 里），切页、从子页返回都不丢展开状态——
/// 这也是它做成受控组件而不是自己记状态的原因。
class SettingsHomeDisclosure extends StatelessWidget {
  const SettingsHomeDisclosure({
    super.key,
    required this.pinned,
    required this.sections,
    required this.expanded,
    required this.onToggle,
    required this.topInset,
    required this.bottomInset,
    required this.groupBuilder,
  });

  /// 首屏「常用」区的小标题。
  static const String kPinnedTitle = '常用';

  /// 折叠时的入口文案（带文字，不靠图标自解释）。
  static const String kExpandLabel = '更多设置';

  /// 展开后的同一入口文案：一处开关，不用滚到底找「收起」。
  static const String kCollapseLabel = '收起更多设置';

  final List<Widget> pinned;
  final List<SettingsSection> sections;
  final bool expanded;
  final VoidCallback onToggle;
  final double topInset;
  final double bottomInset;
  final SettingsGroupBuilder groupBuilder;

  /// 「更多设置」副标题里的计数：其余 N 组 · M 项。
  static String restSummary(List<SettingsSection> sections) {
    final n = sections.fold<int>(0, (sum, s) => sum + s.children.length);
    return '其余 ${sections.length} 组 · $n 项';
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return ListView(
      padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
      children: [
        if (pinned.isNotEmpty) groupBuilder(kPinnedTitle, pinned, index: 0),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Ios27Spacing.gutter,
            10,
            Ios27Spacing.gutter,
            4,
          ),
          child: SettingsMoreEntry(
            expanded: expanded,
            onTap: onToggle,
            subtitle: restSummary(sections),
          ),
        ),
        if (expanded)
          for (var i = 0; i < sections.length; i++)
            groupBuilder(
              sections[i].title,
              sections[i].children,
              badge: sections[i].badge,
              index: i + 1,
            ),
      ],
    );
  }
}

/// 「更多设置 / 收起更多设置」入口：一整块卡片 + 图标 + 文字 + 计数。
///
/// 读屏：整块一个可点按的按钮节点（`Semantics(button, expanded)`），标签与
/// 计数分别报在 label / value 上，展开状态由 `expanded` 交给读屏播报。
/// 大字：标题与副标题都不设 `maxLines`，放大字号时换行撑高行，不截断。
class SettingsMoreEntry extends StatelessWidget {
  const SettingsMoreEntry({
    super.key,
    required this.expanded,
    required this.onTap,
    required this.subtitle,
  });

  final bool expanded;
  final VoidCallback onTap;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final label = expanded
        ? SettingsHomeDisclosure.kCollapseLabel
        : SettingsHomeDisclosure.kExpandLabel;
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      expanded: expanded,
      label: label,
      value: subtitle,
      hint: expanded ? '点按收起其余设置' : '点按展开其余设置',
      onTap: onTap,
      child: IosSurface(
        radius: Ios27Radii.lg,
        child: IosPressable(
          onTap: onTap,
          pressedScale: 0.985,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                const IosIconTile(
                  IosIcons.tune_rounded,
                  boxSize: 28,
                  iconSize: 17,
                ),
                const SizedBox(width: Ios27Spacing.cell),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: Ios27Type.headline.copyWith(
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(subtitle, style: T.caption),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: Icon(
                    IosIcons.expand_more_rounded,
                    size: 22,
                    color: AppColors.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
