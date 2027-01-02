/// 搜索结果的排序/筛选共用逻辑。
///
/// 搜索页按可用字段提供以下排序：
///  · 相关度（小说搜索默认：书名精确 > 前缀 > 包含 > 作者，同档再比来源权重）
///  · 时间正序
///  · 时间倒序
///  · 热度/评分（高到低）
///
/// 各来源能拿到的字段不一样（小说有更新时间/评分，文献只有年份，漫画/文库
/// 大多没有评分）；拿不到排序键的条目排在后面，并保持原顺序，避免把没有
/// 元数据的来源打乱成随机顺序。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'widgets.dart';

enum SearchSortMode {
  /// 与关键词的文本相关性优先（聚合小说搜索的默认档）：
  /// 搜「蛊真人」时书名精确命中的正主排最前，其次才是「蛊真人xxx」与二创。
  relevance('相关度'),
  timeAsc('时间正序'),
  timeDesc('时间倒序'),
  hot('热度评分');

  final String label;
  const SearchSortMode(this.label);
}

/// 只支持时间 / 热度排序的页面（文献库、漫画书城）用的档位：
/// 它们的排序入口不传 `modes` 时沿用它，「相关度」只在聚合小说搜索里提供。
const List<SearchSortMode> kTimeBasedSortModes = <SearchSortMode>[
  SearchSortMode.timeAsc,
  SearchSortMode.timeDesc,
  SearchSortMode.hot,
];

/// 把常见更新时间文案解析成毫秒时间戳；解析不了返回 null。
int? parseSearchTimeMillis(String? raw, {DateTime? reference}) {
  final s = (raw ?? '').trim();
  if (s.isEmpty) return null;
  // 相对时间：刚刚 / 3分钟前 / 2小时前 / 5天前 / 2周前 / 1个月前
  if (s.contains('刚刚'))
    return (reference ?? DateTime.now()).millisecondsSinceEpoch;
  final rel = RegExp(r'(\d+)\s*(秒|分钟|小时|天|周|个?月|年)前').firstMatch(s);
  if (rel != null) {
    final n = int.tryParse(rel.group(1) ?? '');
    final unit = rel.group(2) ?? '';
    if (n != null) {
      final now = reference ?? DateTime.now();
      if (unit == '秒') {
        return now.subtract(Duration(seconds: n)).millisecondsSinceEpoch;
      }
      if (unit == '分钟') {
        return now.subtract(Duration(minutes: n)).millisecondsSinceEpoch;
      }
      if (unit == '小时') {
        return now.subtract(Duration(hours: n)).millisecondsSinceEpoch;
      }
      if (unit == '天') {
        return now.subtract(Duration(days: n)).millisecondsSinceEpoch;
      }
      if (unit == '周') {
        return now.subtract(Duration(days: n * 7)).millisecondsSinceEpoch;
      }
      if (unit.contains('月')) {
        return now.subtract(Duration(days: n * 30)).millisecondsSinceEpoch;
      }
      if (unit == '年') {
        return now.subtract(Duration(days: n * 365)).millisecondsSinceEpoch;
      }
    }
  }
  // 今天 / 今天 08:30 / 今日更新 / 昨天 23:10
  // 原来只认整串恰好等于「今天」「昨天」，带时间或后缀的常见文案一律解析失败，
  // 被当成“没有时间”排到最后，把真正今天更新的条目压到旧书后面。
  DateTime dayWithTime(DateTime day) {
    final hm = RegExp(r'(\d{1,2})[:：](\d{2})').firstMatch(s);
    final h = int.tryParse(hm?.group(1) ?? '');
    final mi = int.tryParse(hm?.group(2) ?? '');
    if (h != null && mi != null && h >= 0 && h < 24 && mi >= 0 && mi < 60) {
      return DateTime(day.year, day.month, day.day, h, mi);
    }
    return DateTime(day.year, day.month, day.day);
  }

  if (s.startsWith('今天') || s.startsWith('今日')) {
    return dayWithTime(reference ?? DateTime.now()).millisecondsSinceEpoch;
  }
  if (s.startsWith('昨天') || s.startsWith('昨日')) {
    return dayWithTime(
      (reference ?? DateTime.now()).subtract(const Duration(days: 1)),
    ).millisecondsSinceEpoch;
  }
  // 2024-12-01 / 2024/12/1 / 2024年12月1日 / 2024.12.01
  final full = RegExp(r'(\d{4})\s*[年./-]\s*(\d{1,2})(?:\s*[月./-]\s*(\d{1,2}))?')
      .firstMatch(s);
  if (full != null) {
    final y = int.tryParse(full.group(1) ?? '');
    final mo = int.tryParse(full.group(2) ?? '');
    final d = int.tryParse(full.group(3) ?? '1') ?? 1;
    if (y != null && mo != null && mo >= 1 && mo <= 12) {
      return DateTime(y, mo, d.clamp(1, 31)).millisecondsSinceEpoch;
    }
  }
  // 20241201
  final compact = RegExp(r'(?<!\d)((?:19|20)\d{2})(\d{2})(\d{2})(?!\d)')
      .firstMatch(s);
  if (compact != null) {
    final y = int.tryParse(compact.group(1) ?? '');
    final mo = int.tryParse(compact.group(2) ?? '');
    final d = int.tryParse(compact.group(3) ?? '');
    if (y != null && mo != null && d != null && mo >= 1 && mo <= 12) {
      return DateTime(y, mo, d.clamp(1, 31)).millisecondsSinceEpoch;
    }
  }
  // 12-01 / 12月1日（没年份时以 2000 年为基准，只用于同页相对排序）
  final noYear = RegExp(r'(?:^|[^\d])(\d{1,2})\s*[月./-]\s*(\d{1,2})(?:日)?')
      .firstMatch(s);
  if (noYear != null) {
    final mo = int.tryParse(noYear.group(1) ?? '');
    final d = int.tryParse(noYear.group(2) ?? '');
    if (mo != null && d != null && mo >= 1 && mo <= 12) {
      return DateTime(2000, mo, d.clamp(1, 31)).millisecondsSinceEpoch;
    }
  }
  // 只有年份：2024
  final yearOnly = RegExp(r'(?<!\d)((?:19|20)\d{2})(?!\d)').firstMatch(s);
  if (yearOnly != null) {
    final y = int.tryParse(yearOnly.group(1) ?? '');
    if (y != null) return DateTime(y, 1, 1).millisecondsSinceEpoch;
  }
  return null;
}

/// 评分：只认 0~10 的数字（如 9.9 / 8.5分 / 4.6）。
double? parseSearchRating(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty) return null;
  final m = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(s);
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!);
  if (v == null || v <= 0 || v > 10) return null;
  return v;
}

/// 热度文案里的数值（如「175.9万人在读」→ 1759000）。
double? parseSearchHeatNumber(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty) return null;
  final m = RegExp(r'(\d+(?:\.\d+)?)\s*(亿|万|千)?').firstMatch(s);
  if (m == null) return null;
  var v = double.tryParse(m.group(1) ?? '');
  if (v == null || v <= 0) return null;
  final unit = m.group(2) ?? '';
  if (unit == '亿') v *= 100000000;
  if (unit == '万') v *= 10000;
  if (unit == '千') v *= 1000;
  return v;
}

/// 综合热度/评分：有评分优先用评分；没有评分时用热度人数折算成 0~10 量级，
/// 让「175.9万人在读」这类来源也能参与排序而不会压过 9.9 分。
double? searchHotScore({String? rating, String? heat}) {
  final r = parseSearchRating(rating);
  if (r != null) return r;
  final h = parseSearchHeatNumber(heat);
  if (h == null) return null;
  // 1 万 ≈ 4.0，10 万 ≈ 5.7，100 万 ≈ 7.4，1000 万 ≈ 9.1，封顶 10；
  // 不足 1 万的按同一套对数曲线落到底部，不能出现「11 人」反而比
  // 「10 人」分更低的倒挂。
  final v = 4.0 + math.log(h / 10000) / math.ln10 * 1.7;
  return v.clamp(0.0, 10.0).toDouble();
}

/// 空值始终放最后。流式搜索与整表排序共用相同的主键规则。
///
/// 只用于时间 / 热度键；[SearchSortMode.relevance] 由 SearchResultIndex
/// 按文本相关性单独比较，不经过这里。
int compareSearchKeys(num? a, num? b, SearchSortMode mode) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  return mode == SearchSortMode.timeAsc ? a.compareTo(b) : b.compareTo(a);
}

/// 一项只提取一次当前模式的键，避免比较器反复解析日期、热度和评分。
List<E> sortBySearchMode<E>(
  List<E> items,
  SearchSortMode mode, {
  int? Function(E item)? timeOf,
  double? Function(E item)? hotOf,
}) {
  if (items.length < 2) return List<E>.of(items);
  final keyOf = mode == SearchSortMode.hot ? hotOf : timeOf;
  if (keyOf == null) return List<E>.of(items);
  final keys = <num?>[for (final item in items) keyOf(item)];
  final order = List<int>.generate(items.length, (i) => i);
  order.sort((a, b) {
    final c = compareSearchKeys(keys[a], keys[b], mode);
    return c != 0 ? c : a.compareTo(b);
  });
  return [for (final i in order) items[i]];
}

/// 结果数量与排序选项在大字号时自动分行。
class SearchResultHeader extends StatelessWidget {
  const SearchResultHeader({
    super.key,
    required this.summary,
    required this.value,
    required this.onChanged,
    this.allowHot = true,
    this.modes = kTimeBasedSortModes,
  });

  final String summary;
  final SearchSortMode value;
  final ValueChanged<SearchSortMode> onChanged;
  final bool allowHot;

  /// 排序菜单可选的档位。默认只给时间 / 热度（文献、漫画页沿用的旧档位）；
  /// 聚合小说搜索传 `SearchSortMode.values`，把「相关度」放到第一档。
  final List<SearchSortMode> modes;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Ios27Spacing.tight,
      children: [
        Text(summary, style: T.caption),
        SearchSortButton(
          value: value,
          onChanged: onChanged,
          allowHot: allowHot,
          modes: modes,
        ),
      ],
    );
  }
}

class SearchSortButton extends StatelessWidget {
  final SearchSortMode value;
  final ValueChanged<SearchSortMode> onChanged;
  final bool allowHot;
  final List<SearchSortMode> modes;

  const SearchSortButton({
    super.key,
    required this.value,
    required this.onChanged,
    this.allowHot = true,
    this.modes = kTimeBasedSortModes,
  });

  static IconData _iconOf(SearchSortMode mode) => switch (mode) {
    SearchSortMode.hot => IosIcons.star_rounded,
    SearchSortMode.relevance => IosIcons.auto_awesome_rounded,
    _ => IosIcons.schedule_rounded,
  };

  /// 默认档不高亮（与旧版「时间正序」默认时不高亮一致）。
  bool get _isDefaultMode =>
      modes.contains(SearchSortMode.relevance)
          ? value == SearchSortMode.relevance
          : value == SearchSortMode.timeAsc;

  Future<void> _open(BuildContext context) async {
    final picked = await showIosSheet<SearchSortMode>(
      context,
      Builder(
        builder: (sheetContext) {
          ThemeScope.watch(sheetContext);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                  child: Text('排序方式', style: T.section),
                ),
                for (final mode in modes)
                  if (allowHot || mode != SearchSortMode.hot)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: Ios27Spacing.tight,
                      ),
                      child: SearchOptionTile(
                        icon: _iconOf(mode),
                        label: mode.label,
                        selected: mode == value,
                        onTap: () => Navigator.of(sheetContext).pop(mode),
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    );
    if (context.mounted && picked != null && picked != value) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) => SearchFilterButton(
    icon: switch (value) {
      SearchSortMode.hot => IosIcons.star_rounded,
      SearchSortMode.relevance => IosIcons.auto_awesome_rounded,
      _ => IosIcons.swap_vert_rounded,
    },
    label: value.label,
    active: !_isDefaultMode,
    onTap: () => _open(context),
  );
}

/// 书源与排序共用的入口。胶囊之外的留白也响应点击。
class SearchFilterButton extends StatelessWidget {
  const SearchFilterButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final color = active ? AppColors.accent : AppColors.inkSoft;
    return Semantics(
      button: true,
      child: Pressable(
        onTap: onTap,
        scale: 0.96,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Ios27Sizes.touchTarget),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosIcon(icon, size: Ios27Sizes.iconSm, color: color),
                  const SizedBox(width: Ios27Spacing.unit),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(
                        color: color,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: Ios27Spacing.unit),
                  Icon(
                    IosIcons.expand_more_rounded,
                    size: Ios27Sizes.iconSm,
                    color: color,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SearchOptionTile extends StatelessWidget {
  const SearchOptionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final color = selected ? AppColors.accent : AppColors.ink;
    return Material(
      color: selected
          ? AppColors.accentSoft
          : AppColors.surfaceAlt.withValues(alpha: 0.65),
      shape: Ios27Radii.shape(Ios27Radii.md),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        selected: selected,
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Ios27Spacing.cell,
        ),
        minLeadingWidth: Ios27Sizes.iconLg,
        horizontalTitleGap: Ios27Spacing.tight,
        leading: IosIcon(
          icon,
          size: Ios27Sizes.iconMd,
          color: selected ? color : AppColors.inkSoft,
        ),
        title: Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: T.label.copyWith(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: color,
          ),
        ),
        subtitle: subtitle == null || subtitle!.isEmpty
            ? null
            : Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.caption,
              ),
        trailing: selected
            ? Icon(
                IosIcons.check_rounded,
                size: Ios27Sizes.iconMd,
                color: color,
              )
            : null,
      ),
    );
  }
}
