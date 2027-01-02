import '../core/ios27.dart';
import '../core/theme.dart';
import '../core/undo_ui.dart';
import '../data/undo_records.dart';
import '../main.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

import 'package:flutter/material.dart';

/// 各页搜索历史的作用域（v1.26.35）。
///
/// 三处各自独立：在「漫画书城」搜过的词不该出现在「找书」的历史里，
/// 反过来也一样 —— 它们搜的是完全不同的东西（漫画站 / 文库 / 通用书源），
/// 混在一张表里只会让用户每点一次都要先辨认这是哪来的。
/// 搜索历史删除 / 清空后的「撤销」条。
void _undoSnack(UndoRecord? rec, String message) {
  if (rec == null) return;
  showUndoSnack(rec: rec, message: message, onUndo: (r) => app.undoDelete(r));
}

class SearchScope {
  const SearchScope._();

  /// 「找书」页（通用书源，含小说 + 漫画分段）。
  static const String novel = 'novel';

  /// 「漫画书城」页。
  static const String comic = 'comic';

  /// 「轻小说文库」页。
  static const String wenku = 'wenku';

  /// 「文库书城」里的人人书库平台（v1.35.9）。
  static const String renren = 'renren';

  /// 「文库书城」里的 SF 菠萝包平台（v1.35.9）。
  static const String sf = 'sf';

  /// 「文库书城」里的刺猬猫平台（v1.35.9）。
  static const String cwm = 'cwm';

  /// 「文献库」页（v1.26.38）。
  ///
  /// 独立一栏的理由和上面一样，而且更强：文献库搜的是论文 / 公版书 / DOI，
  /// 「找书」搜的是网络小说，两边的词几乎没有交集。混在一起时，
  /// 文献库里点一个「斗破苍穹」，八个源全空转十几秒。
  static const String lit = 'lit';
}

/// 平铺的搜索历史胶囊块：标题 + 「清空」+ 可点的词，长按删单条。
///
/// 抽出来是因为「找书」原来有一份私有实现，现在漫画书城和轻小说文库也要
/// 一模一样的观感（用户原话：「跟找书那个一模一样」）。三处行为必须同步 ——
/// 复制三遍代码，下次改一处就漏两处。
class SearchHistoryBoard extends StatelessWidget {
  /// 读哪一栏历史。见 [SearchScope]。
  final String scope;

  /// 点了某个词。调用方负责把词填进输入框并触发搜索。
  final ValueChanged<String> onPick;

  /// 历史变化后要刷新调用方（清空 / 删单条都会走到）。
  final VoidCallback? onChanged;

  const SearchHistoryBoard({
    super.key,
    required this.scope,
    required this.onPick,
    this.onChanged,
  });

  List<String> get _items => app.historyOf(scope);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final h = _items;
    if (h.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('搜索历史', style: T.section),
            const Spacer(),
            Pressable(
              onTap: () async {
                final rec = await app.clearHistory(scope: scope);
                onChanged?.call();
                _undoSnack(rec, '已清空搜索历史');
              },
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Text('清空', style: T.caption),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 9,
          runSpacing: 9,
          children: [
            for (var i = 0; i < h.length; i++)
              // 【v1.32.0 错峰入场】历史词一颗一颗冒出来。
              StaggerItem.maybe(
                index: i,
                group: 'search-history',
                track: false,
                child: Pressable(
                  onTap: () => onPick(h[i]),
                  // 长按删单条：删除是低频动作，不该占一次点击；删完给「撤销」条，
                  // 这条记录同时留在 AppState 的「最近删除」里（重启后仍可恢复）。
                  onLongPress: () async {
                    final rec = await app.removeHistory(h[i], scope: scope);
                    onChanged?.call();
                    _undoSnack(rec, '已删除搜索词「${h[i]}」');
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 8,
                    ),
                    decoration: ShapeDecoration(
                      color: AppColors.surface,
                      shape: Ios27Radii.shape(Ios27Radii.pill),
                    ),
                    child: Text(h[i], style: T.label),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Text('长按可删除单条记录', style: T.caption),
      ],
    );
  }
}
