/// 搜索空态的「大家都在搜」+「按分类找」。
///
/// 数据全来自已经在内存里（并落盘 8 小时）的人人书库发现页：日榜 9 本、
/// 猜你喜欢 12 本 → 当热搜词；分类 34 个 → 当快捷入口。**不新开网络请求**，
/// 冷启动时 store 还空才补一次 ensureFresh，拉完自动重建。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/renren_store.dart';
import 'ios27/icons.dart';
import 'widgets.dart';

class SearchHotPanel extends StatefulWidget {
  const SearchHotPanel({super.key, required this.onPick, this.onCategory});

  /// 点一个词：调用方负责填进输入框并开搜。
  final ValueChanged<String> onPick;

  /// 点一个分类：不给就退回 [onPick]（把分类名当关键词搜）。
  final ValueChanged<RenrenCategory>? onCategory;

  @override
  State<SearchHotPanel> createState() => _SearchHotPanelState();
}

class _SearchHotPanelState extends State<SearchHotPanel> {
  @override
  void initState() {
    super.initState();
    // 缓存新鲜就什么都不做；冷启动才真的拉一次（并发保护在 store 里）。
    unawaited(RenrenStore.instance.ensureFresh());
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final store = RenrenStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final words = <String>[];
        for (final b in store.blocks) {
          for (final book in b.books) {
            final n = book.name.trim();
            if (n.isEmpty || n.length > 14 || words.contains(n)) continue;
            words.add(n);
            if (words.length >= 10) break;
          }
          if (words.length >= 10) break;
        }
        final cats = store.categories.take(10).toList();
        if (words.isEmpty && cats.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (words.isNotEmpty) ...[
              Row(
                children: [
                  Icon(
                    IosIcons.travel_explore_rounded,
                    size: 15,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: 5),
                  Text('大家都在搜', style: T.section),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < words.length; i++)
                    _HotWord(
                      index: i,
                      word: words[i],
                      onTap: () => widget.onPick(words[i]),
                    ),
                ],
              ),
              const SizedBox(height: 18),
            ],
            if (cats.isNotEmpty) ...[
              Text('按分类找', style: T.section),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in cats)
                    Pressable(
                      onTap: () {
                        final onCategory = widget.onCategory;
                        if (onCategory != null) {
                          onCategory(c);
                        } else {
                          widget.onPick(c.name);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceAlt,
                          borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                        ),
                        child: Text(
                          c.name,
                          style: Ios27Type.label.copyWith(
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
            ],
          ],
        );
      },
    );
  }
}

/// 第 1-3 名给强调色，跟榜单一样「一眼看出谁在前面」。
class _HotWord extends StatelessWidget {
  const _HotWord({required this.index, required this.word, required this.onTap});

  final int index;
  final String word;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final top = index < 3;
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: top ? AppColors.accentSoft : AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${index + 1}',
              style: Ios27Type.label.copyWith(
                color: top ? AppColors.accent : AppColors.inkFaint,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              word,
              style: TextStyle(
                fontSize: 13,
                color: top ? AppColors.accent : AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
