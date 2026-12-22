/// 听书进度条「已缓冲」的缓存（性能卡 B3）。
///
/// 已缓冲 = 从当前段到章末，所有「已预备或已知真实时长」的段的总时长。
/// 以前每次发布状态都从当前段扫到章末，一次发布还读两遍；上万段的长章里，
/// 播放位置每动一下都要重扫。
///
/// 现在只有两种情况会真的重算：
///  · 换了计划（换章 / 换音色），或计划里的时长、真实状态变了（[SpeechPlan.revision]）；
///  · 预备表有增删（[VersionedFileMap.revision]）。
/// 这两种都只重建一次「后缀和」，之后的读取（包括位置变化）都是 O(1)。
library;

import 'dart:collection';
import 'dart:io';

import 'chapter_plan.dart';

class BufferedCache {
  SpeechPlan? _plan;
  int _planRevision = -1;
  int _preparedRevision = -1;

  /// `_suffix[i]` = 第 i 段到章末的已缓冲毫秒数；多一格放 0 当哨兵。
  List<int> _suffix = const [];

  /// 重建次数。测试用来证明「只动位置不重扫」。
  int rebuilds = 0;

  /// 从第 [segment] 段到章末的已缓冲毫秒数。
  ///
  /// [preparedRevision] 是预备表的版本号；[isReady] 回答某一段的音频在不在。
  int msFrom(
    int segment, {
    required SpeechPlan plan,
    required int preparedRevision,
    required bool Function(int) isReady,
  }) {
    if (!identical(plan, _plan) ||
        plan.revision != _planRevision ||
        preparedRevision != _preparedRevision) {
      _plan = plan;
      _planRevision = plan.revision;
      _preparedRevision = preparedRevision;
      final n = plan.count;
      final suffix = List<int>.filled(n + 1, 0);
      for (var i = n - 1; i >= 0; i--) {
        final take = isReady(i) || plan.isReal(i);
        suffix[i] = suffix[i + 1] + (take ? plan.durationOf(i) : 0);
      }
      _suffix = suffix;
      rebuilds++;
    }
    if (plan.count == 0) return 0;
    return _suffix[segment.clamp(0, plan.count - 1)];
  }
}

/// 已预备段的表，带一个版本号。
///
/// 包成 [MapBase] 而不是在各个增删处手动通知：任何 `[]=`、`remove`、`clear`
/// 都自动让 [revision] 变化，调用处一行不用改，也不会漏掉某一处。
class VersionedFileMap extends MapBase<int, File> {
  final Map<int, File> _map = <int, File>{};
  int _revision = 0;

  int get revision => _revision;

  @override
  File? operator [](Object? key) => _map[key];

  @override
  void operator []=(int key, File value) {
    _map[key] = value;
    _revision++;
  }

  @override
  Iterable<int> get keys => _map.keys;

  @override
  File? remove(Object? key) {
    final old = _map.remove(key);
    if (old != null) _revision++;
    return old;
  }

  @override
  void clear() {
    _map.clear();
    _revision++;
  }

  // MapBase 默认靠遍历 keys 实现，这里是热路径，直接走底层表。
  @override
  bool containsKey(Object? key) => _map.containsKey(key);

  @override
  int get length => _map.length;

  @override
  bool get isEmpty => _map.isEmpty;

  @override
  bool get isNotEmpty => _map.isNotEmpty;
}
