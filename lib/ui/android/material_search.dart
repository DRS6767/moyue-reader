/// Material 搜索栏与找书页的书源选择器。选择器和排序入口共用外观及选项行。
library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../ios27/components.dart' show showIosSheet, GlasmioSearchBar;
import '../ios27/icons.dart';
import '../search_sort.dart';

/// 搜索栏高度。圆角取它的一半，就是 Material 的全圆搜索栏。
const double kAndroidSearchBarHeight = 56;

/// 底部弹层顶角。
const double kAndroidSheetRadius = 28;

/// 选项：`id` 由调用方定义（这里只当不透明键用）。
class AndroidSourceOption {
  final String id;
  final String name;
  final String subtitle;
  final String group;

  const AndroidSourceOption({
    required this.id,
    required this.name,
    required this.subtitle,
    this.group = '',
  });
}

/// Material 3 搜索栏：全圆、磨砂、单行。
class AndroidSearchBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final ValueChanged<String>? onSubmit;
  final VoidCallback? onClear;
  final bool autofocus;

  const AndroidSearchBar({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText = '搜索',
    this.onSubmit,
    this.onClear,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final fill = dark
        ? const Color(0xFF202124).withValues(alpha: 0.66)
        : Colors.white.withValues(alpha: 0.70);
    final edge = dark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.05);

    return SizedBox(
      height: kAndroidSearchBarHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(kAndroidSearchBarHeight / 2),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              border: Border.all(color: edge),
              borderRadius: BorderRadius.circular(kAndroidSearchBarHeight / 2),
            ),
            child: Row(
              children: [
                const SizedBox(width: 16),
                Icon(Icons.search_rounded, size: 22, color: AppColors.inkSoft),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    autofocus: autofocus,
                    textInputAction: TextInputAction.search,
                    onSubmitted: onSubmit,
                    cursorColor: AppColors.accent,
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.25,
                      color: AppColors.ink,
                      fontWeight: FontWeight.w400,
                    ),
                    // isCollapsed：M3 默认 48 行高会把 56 的栏撑歪。
                    decoration: InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: hintText,
                      hintStyle: TextStyle(
                        fontSize: 16,
                        height: 1.25,
                        color: AppColors.inkFaint,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (_, v, _) {
                    if (v.text.isEmpty) return const SizedBox(width: 14);
                    return SizedBox(
                      width: 44,
                      height: kAndroidSearchBarHeight,
                      child: IconButton(
                        onPressed: () {
                          controller.clear();
                          onClear?.call();
                        },
                        tooltip: '清除',
                        icon: const Icon(Icons.cancel, size: 19),
                        color: AppColors.inkFaint,
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        splashRadius: 20,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 点击时才创建完整选项，进度刷新无需对几百个书源重复排序、提取域名。
class AndroidSourcePicker extends StatelessWidget {
  const AndroidSourcePicker({
    super.key,
    this.options = const [],
    required this.selected,
    required this.onChanged,
    this.allLabel = '全部书源',
    this.sourceLabel = '书源',
    this.optionsBuilder,
    this.selectedName,
    this.showAllOption = true,
  });

  final List<AndroidSourceOption> options;
  final List<AndroidSourceOption> Function()? optionsBuilder;
  final String? selected;
  final String? selectedName;
  final String allLabel;
  final String sourceLabel;
  final ValueChanged<String?> onChanged;

  /// 是否在弹层顶部提供「全部来源」。书城是单源切换，不提供聚合项。
  final bool showAllOption;

  String get _label {
    if (selected == null) return allLabel;
    if (selectedName != null) return selectedName!;
    for (final o in options) {
      if (o.id == selected) return o.name;
    }
    return '来源不可用';
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showIosSheet<String>(
      context,
      _SourceSheet(
        options: optionsBuilder?.call() ?? options,
        selected: selected,
        allLabel: allLabel,
        sourceLabel: sourceLabel,
        showAllOption: showAllOption,
      ),
    );
    // 点空白关闭返回 null，点「全部」才用空串恢复全部来源。
    if (!context.mounted || picked == null) return;
    final url = picked.isEmpty ? null : picked;
    // 用户明确点了某一项就交给上层：即使显示值相同，上层也可能需要把
    // 已失效的旧 id 真正清掉或把当前范围重新标为有效。
    onChanged(url);
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 160),
    child: SearchFilterButton(
      icon: IosIcons.hub_outlined,
      label: _label,
      active: selected != null,
      onTap: () => _open(context),
    ),
  );
}

class _SourceSheet extends StatefulWidget {
  final List<AndroidSourceOption> options;
  final String? selected;
  final String allLabel;
  final String sourceLabel;
  final bool showAllOption;

  const _SourceSheet({
    required this.options,
    required this.selected,
    required this.allLabel,
    required this.sourceLabel,
    required this.showAllOption,
  });

  @override
  State<_SourceSheet> createState() => _SourceSheetState();
}

class _SourceSheetState extends State<_SourceSheet> {
  final _filter = TextEditingController();
  final _scroll = ScrollController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _filter.addListener(_filterChanged);
  }

  void _filterChanged() {
    final next = _filter.text.trim().toLowerCase();
    if (next == _query) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _query = next);
  }

  @override
  void dispose() {
    _filter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final label = widget.sourceLabel;
    final q = _query;
    final list = q.isEmpty
        ? widget.options
        : widget.options
              .where(
                (o) =>
                    o.name.toLowerCase().contains(q) ||
                    o.subtitle.toLowerCase().contains(q) ||
                    o.group.toLowerCase().contains(q) ||
                    o.id.toLowerCase().contains(q),
              )
              .toList(growable: false);
    final showAll = widget.showAllOption && q.isEmpty && list.isNotEmpty;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.62,
      child: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: Ios27Spacing.tight,
                      children: [
                        Text('选择$label', style: T.section),
                        Text(
                          q.isEmpty
                              ? '${list.length} 个已启用'
                              : '匹配 ${list.length} 个',
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      IosIcons.close_rounded,
                      size: Ios27Sizes.iconMd,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.options.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: GlasmioSearchBar(
                  controller: _filter,
                  hintText: label == '图源' ? '名称或域名' : '名称、域名或分组',
                ),
              ),
            ),
          if (list.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(Ios27Spacing.cell),
                child: Column(
                  children: [
                    Icon(
                      IosIcons.search_off_rounded,
                      color: AppColors.inkFaint,
                    ),
                    const SizedBox(height: Ios27Spacing.tight),
                    Text(
                      q.isEmpty ? '还没有启用的$label' : '没有匹配的$label',
                      textAlign: TextAlign.center,
                      style: T.label.copyWith(color: AppColors.ink),
                    ),
                    if (q.isNotEmpty)
                      TextButton(
                        onPressed: _filter.clear,
                        child: const Text('清空筛选'),
                      ),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              sliver: SliverList.builder(
                itemCount: list.length + (showAll ? 1 : 0),
                itemBuilder: (_, i) {
                  final o = showAll && i == 0
                      ? null
                      : list[i - (showAll ? 1 : 0)];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: Ios27Spacing.tight),
                    child: SearchOptionTile(
                      icon: o == null
                          ? IosIcons.hub_outlined
                          : IosIcons.language_rounded,
                      label: o?.name ?? widget.allLabel,
                      subtitle: o == null
                          ? '在 ${list.length} 个已启用来源中搜索'
                          : [
                              o.subtitle,
                              if (o.group != o.subtitle) o.group,
                            ].where((s) => s.isNotEmpty).join(' · '),
                      selected: o?.id == widget.selected,
                      onTap: () => Navigator.of(context).pop(o?.id ?? ''),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
