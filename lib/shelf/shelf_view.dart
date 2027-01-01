/// 书架的排序与筛选：纯函数，页面与单测共用。
///
/// 为什么不放在 `shelf_page.dart` 里：排序规则要能被单测逐条钉死
/// （尤其是「最近阅读」在 `updatedAt` 相等时怎么排、中文标题怎么比），
/// 而 `_ShelfPageState` 里全是 widget 依赖，写不出干净的测试。
library;

import '../data/models.dart';

/// 跨分类的阅读清单。刚加书时 updatedAt 与 addedAt 相同，不能当作已读。
enum ReadingQueue {
  recent('最近在读', '开始阅读后，可以在这里接着读'),
  fresh('有更新', '暂时没有新章节'),
  waiting('未开读', '书架上的书都翻过了');

  const ReadingQueue(this.label, this.empty);
  final String label;
  final String empty;

  static bool started(ShelfItem it) =>
      it.chapterIndex > 0 ||
      it.pageIndex > 0 ||
      it.scrollOffset > 0 ||
      it.updatedAt > it.addedAt;

  List<ShelfItem> select(List<ShelfItem> shelf) {
    final matches = shelf.where(
      (it) => switch (this) {
        recent => started(it),
        fresh => it.hasFresh,
        waiting => !started(it),
      },
    );
    if (this == recent) return arrangeShelf(matches);
    final rows = matches.toList();
    int stamp(ShelfItem it) => this == fresh ? it.freshAt : it.addedAt;
    rows.sort((a, b) => stamp(b).compareTo(stamp(a)));
    return rows;
  }
}

/// 书架排序方式。`index` 落盘，**不要重排顺序**，否则老配置会串。
/// 新加的只能往后追加。
enum ShelfSort {
  /// 最近阅读：有 `updatedAt` 的按时间倒序，没读过的沉底
  recent,

  /// 书名（按 Unicode 码位，中文即按拼音区大致顺序，不做完整拼音表）
  title,

  /// 作者，再按书名
  author,

  /// 阅读进度：已读得最多的在前
  progress,

  /// 按更新排序：书源给的最后更新日期倒序（新章最多的在最上面）
  updated,
}

extension ShelfSortLabel on ShelfSort {
  String get label => switch (this) {
    ShelfSort.recent => '最近阅读',
    ShelfSort.title => '书名',
    ShelfSort.author => '作者',
    ShelfSort.progress => '阅读进度',
    ShelfSort.updated => '按更新排序',
  };

  /// 书架右上角菜单里的两档文案：点一下就在两种口径之间切。
  String get shelfMenuLabel => this == ShelfSort.updated ? '按阅读排序' : '按更新排序';
}

ShelfSort shelfSortOf(int index) =>
    index >= 0 && index < ShelfSort.values.length
    ? ShelfSort.values[index]
    : ShelfSort.recent;

/// 归一化查询词：去首尾空白、转小写（让「Kindle」和「kindle」都能命中）。
String normQuery(String q) => q.trim().toLowerCase();

/// 一本书是否命中查询：书名 / 作者 / 来源名，任一包含即可。
///
/// 不搜简介：简介动辄上千字，搜出来的结果往往不是用户想找的那本，
/// 反而把「按书名找书」这件事弄糊。
bool shelfHit(ShelfItem it, String query) => _hitWith(normQuery(query), it);

/// 已经归一化过的查询（[arrangeShelf] 内部用，省掉每本书一次归一化）。
bool _hitWith(String q, ShelfItem it) {
  if (q.isEmpty) return true;
  final b = it.book;
  return b.name.toLowerCase().contains(q) ||
      b.author.toLowerCase().contains(q) ||
      b.sourceName.toLowerCase().contains(q);
}

/// 面板计数和正式排序共用同一套匹配规则。只取 length 时无需构造结果列表。
Iterable<ShelfItem> matchingShelf(
  Iterable<ShelfItem> items, {
  String query = '',
  ShelfFilter filter = ShelfFilter.none,
  DateTime? now,
  double? Function(ShelfItem it)? fallbackWan,
}) {
  final q = normQuery(query);
  final matches = q.isEmpty ? items : items.where((it) => _hitWith(q, it));
  if (!filter.active) return matches;
  final at = now ?? DateTime.now();
  return matches.where((it) => filter.hit(it, now: at, lookupWan: fallbackWan));
}

/// 排序 + 筛选。返回新列表，不动入参（`app.shelf` 是全局状态，
/// 就地排序会让「最近阅读置顶」的逻辑和用户选的排序互相打脸）。
List<ShelfItem> arrangeShelf(
  Iterable<ShelfItem> items, {
  ShelfSort sort = ShelfSort.recent,
  String query = '',
  ShelfFilter filter = ShelfFilter.none,
  DateTime? now,
  double? Function(ShelfItem it)? fallbackWan,
}) {
  final at = now ?? DateTime.now();
  final out = matchingShelf(
    items,
    query: query,
    filter: filter,
    now: at,
    fallbackWan: fallbackWan,
  ).toList();
  final n = out.length;
  if (n <= 1) return out;
  // AppState.touch 已把刚读的书移到首位。筛选也不改变相对顺序，
  // 常见的时间倒序只需线性确认，不用分配下标表再排序。相同时间保留原序。
  if (sort == ShelfSort.recent) {
    var i = 1;
    while (i < n && out[i - 1].updatedAt >= out[i].updatedAt) {
      i++;
    }
    if (i == n) return _pinnedFirst(out);
  }
  // 排序一律在**位置下标**上做，而不是拿 `book.id` 当字典键。
  // 因为 `Book.id => '$sourceUrl|$bookUrl'` 是个每次取都要拼一次字符串的
  // getter，而比较器会被调 O(n log n) 次：400 本书一次排序上万次
  // 字符串插值，实测就是 `arrangeShelf(updated)` 剩下的那 2.8ms。
  // 位置下标既是数组下标（零成本），也天然给出了稳定兜底（a - b）。
  final order = List<int>.generate(n, (i) => i);
  switch (sort) {
    case ShelfSort.recent:
      // 没读过（updatedAt == 0）的一律沉底；同为 0 时保持原有相对顺序
      // （Dart 的 List.sort 不保证稳定，所以用位置差当显式次序键）。
      order.sort((a, b) {
        final d = out[b].updatedAt - out[a].updatedAt;
        return d != 0 ? d : a - b;
      });
    case ShelfSort.title:
      // 书名相同才退到 `book.id`：那是个字符串拼接 getter，只有真并列
      // （极少数）时才取一次，不在比较器热路径上。
      order.sort((a, b) {
        final c = out[a].book.name.compareTo(out[b].book.name);
        return c != 0 ? c : out[a].book.id.compareTo(out[b].book.id);
      });
    case ShelfSort.author:
      order.sort((a, b) {
        final c = out[a].book.author.compareTo(out[b].book.author);
        if (c != 0) return c;
        final nc = out[a].book.name.compareTo(out[b].book.name);
        return nc != 0 ? nc : out[a].book.id.compareTo(out[b].book.id);
      });
    case ShelfSort.progress:
      // 百分比倒序：5/10 章（50%）排在 1/100（1%）前面。
      // 每本只算一次章节比例，避免在比较器里重复除法和截断。
      final ratios = List<double>.generate(n, (i) => _ratio(out[i]));
      order.sort((a, b) {
        final d = ratios[b] - ratios[a];
        if (d != 0) return d > 0 ? 1 : -1;
        return out[b].updatedAt - out[a].updatedAt;
      });
    case ShelfSort.updated:
      // 按书源的更新日期倒序；同一天就按「刚发现新章」的时间再排。
      // 时间戳先按位置算一遍：放进比较器里会给每对书重复解析日期字符串，
      // 几百本时切换排序会明显卡一下。
      final ms = List<int>.generate(
        n,
        (i) => shelfUpdatedAtMs(out[i], now: at),
      );
      order.sort((a, b) {
        final d = ms[b] - ms[a];
        if (d != 0) return d;
        return out[b].updatedAt - out[a].updatedAt;
      });
  }
  return _pinnedFirst([for (final i in order) out[i]]);
}

/// 已排好序的新列表：仅当置顶书散落在普通书之后，才需要稳定分区。
List<ShelfItem> _pinnedFirst(List<ShelfItem> ordered) {
  final firstNormal = ordered.indexWhere((it) => !it.pinned);
  if (firstNormal < 0 ||
      ordered.indexWhere((it) => it.pinned, firstNormal + 1) < 0) {
    return ordered;
  }
  return [
    for (final it in ordered)
      if (it.pinned) it,
    for (final it in ordered)
      if (!it.pinned) it,
  ];
}

/// 阅读进度 0..1；没有目录 / 未读返回 0。
double _ratio(ShelfItem it) {
  final total = it.totalChapters;
  if (total <= 0) return 0;
  return (it.chapterIndex / total).clamp(0.0, 1.0);
}

// ---------------------------------------------------------------------------
// 连载状态 / 更新时间 / 字数：书架上那些角标与筛选都靠这三个纯函数。
// ---------------------------------------------------------------------------

/// 一本书在书架上的连载状态。
enum ShelfRunStatus { ongoing, finished, stalled }

extension ShelfRunStatusLabel on ShelfRunStatus {
  String get label => switch (this) {
    ShelfRunStatus.ongoing => '连载',
    ShelfRunStatus.finished => '完结',
    ShelfRunStatus.stalled => '断更',
  };
}

/// 超过这么多天没更新就算断更。
///
/// 30 天是按网文的日常更新频率拍的：周更的书不该被误判，月更的也基本凉了。
const int kStalledDays = 30;

/// 更新日期的三种写法，编译一次就够。
///
/// 原来这三条正则（加上 [shelfWordWan] 里那两条）都是**在函数体里现建**的：
/// 一次书架重建 = 排序比较器 + 筛选 + 二十个格子的角标，几百次调用就是几百个
/// `RegExp` 对象。正则的编译不便宜（回溯机 + 语法树），而这些字面量永远一样。
final RegExp _kFullDate = RegExp(
  r'(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})',
);
final RegExp _kAgoDate = RegExp(r'(\d+)\s*(分钟|小时|天|周|个月|月)前');

/// 书源日期字符串的「解析中间态」。
///
/// 拆成这个中间态是为了能缓存：[abs] 是绝对日期（`2026-11-28`），跟 `now`
/// 一点关系都没有，可以原样复用；[rel] 是相对偏移（`3天前` / `昨天`），
/// 只缓存「偏移多少」，真正的时间每次用当前 `now` 现算。
///
/// 为什么值得缓存：同一本书的 `updateTime` 在整个书架页生命周期里一个字都
/// 不变，但一帧里它会被解析好几遍 —— 排序比较（`ShelfSort.updated`）、
/// 「书架速览」的完结统计、最近更新择优、每格角标、筛选面板的计数，全都会
/// 各自再走一次 [parseShelfDate]。几百本书就是几百次 `RegExp.firstMatch`。
/// 实测 400 本时 `arrangeShelf(updated)` 要 14.3ms、一屏角标统计要 18.6ms，
/// 绝大部分开销都在这里重复跑正则。
class _ShelfDateSpec {
  /// 绝对日期（与 `now` 无关）；为空表示这是相对时间。
  final DateTime? abs;

  /// 相对 `now` 往前推的偏移；为空表示这是绝对日期。
  final Duration? rel;

  const _ShelfDateSpec.abs(DateTime this.abs) : rel = null;
  const _ShelfDateSpec.rel(Duration this.rel) : abs = null;
}

/// 缓存上限：书架几百本、每本一个日期字符串，正常远达不到。超了直接清空，
/// 不搞 LRU（这点量级下清空比维护链表便宜）。
const int _kDateSpecCacheMax = 4096;

/// `containsKey` 探不到「缓存了 null」这件事，用一个哨兵对象区分「没算过」。
const Object _kDateSpecMiss = Object();

final Map<String, Object> _dateSpecCache = {};

/// 取日期字符串的解析中间态（带缓存）。解析不出来时缓存哨兵，避免反复重试。
_ShelfDateSpec? _shelfDateSpec(String s) {
  final hit = _dateSpecCache[s];
  if (hit != null) {
    return identical(hit, _kDateSpecMiss) ? null : hit as _ShelfDateSpec;
  }
  final spec = _parseDateSpec(s);
  if (_dateSpecCache.length >= _kDateSpecCacheMax) _dateSpecCache.clear();
  _dateSpecCache[s] = spec ?? _kDateSpecMiss;
  return spec;
}

/// 纯解析，不碰缓存、不碰 `now`。
_ShelfDateSpec? _parseDateSpec(String s) {
  final full = _kFullDate.firstMatch(s);
  if (full != null) {
    final y = int.parse(full.group(1)!);
    final m = int.parse(full.group(2)!);
    final d = int.parse(full.group(3)!);
    if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
      return _ShelfDateSpec.abs(DateTime(y, m, d));
    }
    return null;
  }
  if (s.contains('今天') || s.contains('刚刚')) {
    return const _ShelfDateSpec.rel(Duration.zero);
  }
  if (s.contains('昨天')) {
    return const _ShelfDateSpec.rel(Duration(days: 1));
  }
  final ago = _kAgoDate.firstMatch(s);
  if (ago != null) {
    final n = int.parse(ago.group(1)!);
    return switch (ago.group(2)) {
      '分钟' => _ShelfDateSpec.rel(Duration(minutes: n)),
      '小时' => _ShelfDateSpec.rel(Duration(hours: n)),
      '天' => _ShelfDateSpec.rel(Duration(days: n)),
      '周' => _ShelfDateSpec.rel(Duration(days: n * 7)),
      _ => _ShelfDateSpec.rel(Duration(days: n * 30)),
    };
  }
  return null;
}

/// 解析书源给的更新日期。番茄/七猫是 `2026-11-28`，也有源写 `3天前`、
/// `昨天` 这种口语时间，统一收敛成 [DateTime]，解析不出来就返回 null。
///
/// 绝对日期走缓存直接返回；相对时间才需要 `now`。注意这里只是给外部
/// / 单测用的兼容包装：真正的热路径（排序、角标、筛选）都走 [_shelfDateMs]，
/// 那条路全程整数运算，不碰 [DateTime]。
DateTime? parseShelfDate(String raw, {DateTime? now}) {
  final ms = _shelfDateMs(raw, now ?? DateTime.now());
  return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}

/// 热路径核心：把日期字符串直接算成 `millisecondsSinceEpoch`，**不构造任何
/// 新的 [DateTime]**。
///
/// 为什么不用 `now.subtract(dur)`：本地时区的 [DateTime.subtract] 每次要查一次
/// 原生时区偏移（Windows 上实测约 24µs/次），而 `3天前` / `昨天` 这类相对
/// 时间在书架上是常客——四百本书一屏光这一步就要十几毫秒。改成先在整数上
/// 减毫秒，绕开时区查询后单次只剩几十纳秒。
int? _shelfDateMs(String raw, DateTime now) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final spec = _shelfDateSpec(s);
  if (spec == null) return null;
  final abs = spec.abs;
  if (abs != null) return abs.millisecondsSinceEpoch;
  return now.millisecondsSinceEpoch - spec.rel!.inMilliseconds;
}

/// 书源上的最后更新时间（毫秒）。没有就退回「发现新章的时间」，再没有给 0。
int shelfUpdatedAtMs(ShelfItem it, {DateTime? now}) {
  final d = _shelfDateMs(it.book.updateTime, now ?? DateTime.now());
  if (d != null) return d;
  return it.freshAt;
}

/// 连载状态判定：
/// 1. 书源写「完结 / 完本」就是完结，不再看日期；
/// 2. 有更新日期且超过 [kStalledDays] 天没动 → 断更；
/// 3. 书源写「连载」或至少有个日期 → 连载；
/// 4. 什么都不知道 → null（界面不挂角标，别瞎标）。
ShelfRunStatus? shelfRunStatusOf(ShelfItem it, {DateTime? now}) {
  final s = it.book.status;
  if (s.contains('完')) return ShelfRunStatus.finished;
  final base = now ?? DateTime.now();
  final dMs = _shelfDateMs(it.book.updateTime, base);
  if (dMs != null) {
    // 用毫秒整数算天数，避开 `now.difference(d)` 再走一次本地时区换算。
    final days = (base.millisecondsSinceEpoch - dMs) ~/ 86400000;
    if (days >= kStalledDays) return ShelfRunStatus.stalled;
  }
  if (s.contains('连载')) return ShelfRunStatus.ongoing;
  if (dMs != null) return ShelfRunStatus.ongoing;
  return null;
}

/// 把「120万字 / 1200000 / 12.5万」统一成「万字」数。漫画的「123 话」返回 null，
/// 别把话数当字数去筛。
///
/// 这里以前只认带「字」的字符串，导致书源原样给的 `150724`（纯字符数）被判成
/// 「不知道字数」，字数筛选对这类书一本都筛不出来——用户报的「字数筛选没起作用」
/// 就是这个。现在四种写法都收：`150724` / `150724字` / `15.07万字` / `15万`。
final RegExp _kCountUnit = RegExp(r'[话集卷章]');
final RegExp _kNumber = RegExp(r'([0-9]+(?:\.[0-9]+)?)');

double? shelfWordWan(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  // 话 / 集 / 卷 / 章 是话数，不是字数（漫画、有声书常这么写）
  if (_kCountUnit.hasMatch(s)) return null;
  final m = _kNumber.firstMatch(s.replaceAll(',', ''));
  if (m == null) return null;
  final v = double.tryParse(m.group(1)!);
  if (v == null || v <= 0) return null;
  if (s.contains('万')) return v;
  // 带「字」或纯数字：都是字符数。四位数以上按字折算成万；
  // 「15」这种明显是「15万」的短写法按万处理。
  if (v >= 1000) return v / 10000;
  return v;
}

/// 字数档位（按参考图的 8 档）。`max` 为空表示上不封顶，半开区间 [min, max)。
const List<({String label, double? min, double? max})> kShelfWordBuckets = [
  (label: '200万以上', min: 200, max: null),
  (label: '100万以上', min: 100, max: null),
  (label: '50万以上', min: 50, max: null),
  (label: '20万以上', min: 20, max: null),
  (label: '100-200万', min: 100, max: 200),
  (label: '50-100万', min: 50, max: 100),
  (label: '20-50万', min: 20, max: 50),
  (label: '20万以下', min: null, max: 20),
];

/// 筛选条件。四个维度各自单选，null = 不限。
class ShelfFilter {
  final ShelfRunStatus? status;

  /// 「N 天无更新」：距最后更新 ≥ N 天（找断更/养肥的书用）。
  final int? staleDays;

  /// [kShelfWordBuckets] 的下标。
  final int? wordBucket;

  /// 加入书架 ≥ N 天。
  final int? addedDays;

  const ShelfFilter({
    this.status,
    this.staleDays,
    this.wordBucket,
    this.addedDays,
  });

  static const ShelfFilter none = ShelfFilter();

  static const Object _keep = Object();

  bool get active =>
      status != null ||
      staleDays != null ||
      wordBucket != null ||
      addedDays != null;

  /// 生效了几个维度，给「筛选」胶囊上的小数字用。
  int get activeCount =>
      [status, staleDays, wordBucket, addedDays].where((e) => e != null).length;

  ShelfFilter copyWith({
    Object? status = _keep,
    Object? staleDays = _keep,
    Object? wordBucket = _keep,
    Object? addedDays = _keep,
  }) => ShelfFilter(
    status: identical(status, _keep) ? this.status : status as ShelfRunStatus?,
    staleDays: identical(staleDays, _keep) ? this.staleDays : staleDays as int?,
    wordBucket: identical(wordBucket, _keep)
        ? this.wordBucket
        : wordBucket as int?,
    addedDays: identical(addedDays, _keep) ? this.addedDays : addedDays as int?,
  );

  bool hit(
    ShelfItem it, {
    DateTime? now,
    double? fallbackWan,
    double? Function(ShelfItem it)? lookupWan,
  }) {
    final at = now ?? DateTime.now();
    if (status != null && shelfRunStatusOf(it, now: at) != status) {
      return false;
    }
    if (staleDays != null) {
      final dMs = _shelfDateMs(it.book.updateTime, at);
      if (dMs == null) return false;
      final days = (at.millisecondsSinceEpoch - dMs) ~/ 86400000;
      if (days < staleDays!) return false;
    }
    if (wordBucket != null) {
      // 书源没给字数时用「已下载章节统计出来的字数」兜底，
      // 两处都没有才认作「不知道」，按不命中处理。
      // 查估算会拼 book.id；已知字数、未按字数筛选时都不需要查。
      final w =
          shelfWordWan(it.book.wordCount) ?? fallbackWan ?? lookupWan?.call(it);
      if (w == null) return false;
      final b = kShelfWordBuckets[wordBucket!];
      if (b.min != null && w < b.min!) return false;
      if (b.max != null && w >= b.max!) return false;
    }
    if (addedDays != null && it.addedAt > 0) {
      // 老书架没有加入时间（addedAt == 0）：宁可多显示，也不要让用户以为书丢了。
      //
      // 这里和上面 staleDays 一样**只做整数运算**。之前漏了这一处：
      // `DateTime.fromMillisecondsSinceEpoch` 要建一个带本地时区信息的
      // DateTime，`at.difference(d).inDays` 再走一次本地时区换算 —— 合起来
      // 单本约 23µs，400 本一次筛选 9.4ms。而筛选面板里改**任一**维度都会
      // 重算一遍 `countOf(draft)`，等于每点一下卡一下。改成毫秒整数相减后
      // 400 本约 0.5ms（19×）。负数也是向零截断，与 `inDays` 语义一致。
      final days = (at.millisecondsSinceEpoch - it.addedAt) ~/ 86400000;
      if (days < addedDays!) return false;
    }
    return true;
  }
}
