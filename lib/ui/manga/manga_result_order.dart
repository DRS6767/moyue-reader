/// 漫画结果网格的展示顺序、稳定键与滚动锚点（性能卡 A1）。
///
/// 流式搜索会让结果列表一轮轮变化，两个找漫画的页面共用这一套：
///  · [MangaResultOrder] 按「结果列表的实例 + 排序模式」记住排好的顺序。
///    同一个列表实例不再重排——每秒刷新一次的耗时文字、慢响应提示这些
///    重建不会把整张表重新排一遍。
///  · 每个位置带一个稳定键。新结果插到前面时，屏幕上已有的卡片跟着自己的
///    键挪位置，而不是「第 i 格换了一本书」：手指按住的那一张不会变成另
///    一部，封面也不会因为换了地址重新闪一次占位。
///  · [MangaGridAnchor] 记住用户滚到了哪一本，列表变化后把它留在原来的
///    像素位置。
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../manga/manga_models.dart';
import '../search_sort.dart';

/// 每个位置的稳定键：`图源:id`。同一轮里真出现重复时给后面的加序号，
/// 保证 Sliver 的子项键唯一（重复键会让网格直接报错）。
List<Key> mangaStableKeys(List<MangaBrief> items) {
  final seen = <String, int>{};
  final out = <Key>[];
  for (final b in items) {
    final base = '${b.sourceId}:${b.id}';
    final n = seen.update(base, (v) => v + 1, ifAbsent: () => 0);
    out.add(ValueKey<String>(n == 0 ? base : '$base#$n'));
  }
  return out;
}

class MangaResultOrder {
  List<MangaBrief>? _source;
  SearchSortMode? _mode;
  List<MangaBrief> _sorted = const [];
  List<Key> _keys = const [];
  Map<Key, int> _index = const {};

  List<MangaBrief> get sorted => _sorted;
  List<Key> get keys => _keys;

  /// 键 → 当前的下标。构建网格时把它和 [sorted] 一起捕获，子项的键与
  /// 内容永远来自同一份顺序。
  Map<Key, int> get indexByKey => _index;

  /// 列表是同一个实例、排序模式也没变就什么都不做。
  void update(
    List<MangaBrief> list,
    SearchSortMode mode,
    int? Function(MangaBrief)? timeOf,
  ) {
    if (identical(list, _source) && mode == _mode) return;
    _source = list;
    _mode = mode;
    _sorted = sortBySearchMode(list, mode, timeOf: timeOf);
    _keys = mangaStableKeys(_sorted);
    _index = {for (var i = 0; i < _keys.length; i++) _keys[i]: i};
  }

  /// 给 Sliver 的 `findChildIndexCallback` 用：有这个键就返回它现在的下标，
  /// 框架据此把原子项挪到新位置，而不是拆掉重建。
  int? indexOf(Key? key) => key == null ? null : _index[key];
}

/// 流式搜索往前面插结果时，让用户正在看的那一行停在原来的像素位置。
///
/// 还停在网格顶部时不做校正：新到的结果本来就该出现在眼前。
class MangaGridAnchor {
  Key? _key;
  double _lead = 0;

  static RenderSliverGrid? _gridOf(GlobalKey? key) {
    final obj = key?.currentContext?.findRenderObject();
    return obj is RenderSliverGrid ? obj : null;
  }

  /// 网格所在视口的滚动位置（不依赖页面有没有挂 ScrollController）。
  static ScrollPosition? _positionOf(RenderSliverGrid? grid) {
    RenderObject? o = grid?.parent;
    while (o != null) {
      if (o is RenderViewport) {
        final off = o.offset;
        return off is ScrollPosition ? off : null;
      }
      o = o.parent;
    }
    return null;
  }

  /// 行列几何。两个页面用的都是固定列数的网格；换别的布局就放弃校正。
  static SliverGridRegularTileLayout? _layoutOf(RenderSliverGrid grid) {
    final layout = grid.gridDelegate.getLayout(grid.constraints);
    return layout is SliverGridRegularTileLayout ? layout : null;
  }

  /// 列表变化之前调用：记下滚动口顶部露出的第一行是哪一本。
  void capture(GlobalKey? gridKey, MangaResultOrder order) {
    _key = null;
    final grid = _gridOf(gridKey);
    final pos = _positionOf(grid);
    if (grid == null || pos == null || !pos.hasPixels) return;
    final layout = _layoutOf(grid);
    if (layout == null) return;
    final into = pos.pixels - grid.constraints.precedingScrollExtent;
    if (into <= 0) return;
    final row = (into / layout.mainAxisStride).floor();
    final first = row * layout.crossAxisCount;
    if (first < 0 || first >= order.keys.length) return;
    _key = order.keys[first];
    _lead = into - row * layout.mainAxisStride;
  }

  /// 新顺序算好之后、下一帧重建之前调用。
  void restore(GlobalKey? gridKey, MangaResultOrder order) {
    final key = _key;
    _key = null;
    if (key == null) return;
    final grid = _gridOf(gridKey);
    final pos = _positionOf(grid);
    if (grid == null || pos == null) return;
    final layout = _layoutOf(grid);
    if (layout == null) return;
    final i = order.indexOf(key);
    if (i == null) return;
    final row = i ~/ layout.crossAxisCount;
    pos.jumpTo(
      grid.constraints.precedingScrollExtent +
          row * layout.mainAxisStride +
          _lead,
    );
  }
}
