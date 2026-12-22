// 测量书架每帧「重新排序 + 重新筛」的成本，以及每格角标的日期解析成本。
import 'package:moyue_reader/data/book_query.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

List<ShelfItem> makeShelf(int n) {
  final now = DateTime(2026, 12, 1, 11, 0).millisecondsSinceEpoch;
  return [
    for (var i = 0; i < n; i++)
      ShelfItem(
        book: Book(
          name: '书${i}号 一个有长度的书名样例',
          author: '作者${i % 97}',
          coverUrl: 'https://img.example.com/$i.jpg',
          intro: '简介' * 100,
          kind: '玄幻',
          lastChapter: '第 ${300 + i} 章',
          updateTime: ['2026-11-28', '3天前', '昨天', ''][i % 4],
          status: ['连载', '完结', ''][i % 3],
          wordCount: ['120万', '150724', '15.07万字', ''][i % 4],
          rating: '9.${i % 10}',
          heat: '${i % 90}.1万人在读',
          tags: 'a,b,c',
          bookUrl: 'https://example.com/book/$i',
          sourceUrl: 'source-$i',
          sourceName: '书源${i % 8}',
        ),
        chapterCount: 300 + i,
        chapterIndex: i % 200,
        updatedAt: now - i * 3600_000,
        addedAt: now - i * 86400_000,
        freshAt: i % 7 == 0 ? now : 0,
        checkedAt: now,
      ),
  ];
}

void main() {
  final shelf = makeShelf(400);
  const n = 30;

  // 预热要足够长。AOT/JIT 在头几百次调用后才会把热路径彻底编译好，
  // 预热不足会出现「后面测的项目全部变快」的假象（先测的 291µs，
  // 后测的同样参数只有 37µs），那种数据没法当基线比。
  for (var i = 0; i < 200; i++) {
    arrangeShelf(shelf, sort: ShelfSort.recent);
    arrangeShelf(shelf, sort: ShelfSort.updated);
    arrangeShelf(shelf, sort: ShelfSort.recent, query: '书1');
    arrangeShelf(shelf, sort: ShelfSort.recent, filter: const ShelfFilter(wordBucket: 0));
    arrangeShelf(shelf, sort: ShelfSort.recent, filter: const ShelfFilter(addedDays: 30));
  }

  /// 正反两轮各测一次取小值：单轮偶尔会被 GC 打断，取小值更接近真实成本。
  double best(void Function() body) {
    var lo = double.infinity;
    for (var round = 0; round < 2; round++) {
      final sw = Stopwatch()..start();
      for (var i = 0; i < n; i++) {
        body();
      }
      sw.stop();
      final v = sw.elapsedMicroseconds / n;
      if (v < lo) lo = v;
    }
    return lo;
  }

  void report(String label, double us) =>
      print('$label: ${us.toStringAsFixed(1)} µs/次');

  report(
    'arrangeShelf(recent, 无查询/筛选) 400 本',
    best(() => arrangeShelf(shelf, sort: ShelfSort.recent)),
  );
  report(
    'arrangeShelf(updated) 400 本',
    best(() => arrangeShelf(shelf, sort: ShelfSort.updated)),
  );
  report(
    'arrangeShelf(带查询) 400 本',
    best(() => arrangeShelf(shelf, sort: ShelfSort.recent, query: '书1')),
  );

  // ── 筛选（v1.23.94 回归项）─────────────────────────────────────────
  //
  // `addedDays` 曾经是 v1.23.91 的漏网之鱼：仍用
  // `DateTime.fromMillisecondsSinceEpoch` + `difference().inDays`。
  // 单次 `fromMs + difference` 在 Windows/Dart VM 上要 **32µs**（建带本地
  // 时区的 DateTime，再走一次时区换算），400 本一次 **12.8ms**；而改写成
  // 毫秒整数相减后 400 本只要 **4.4µs**（≈2900×，两边语义都是向零截断）。
  // 筛选面板里改**任一**维度都会重算一遍 `countOf(draft)` → 不清这一处
  // 就是每点一下卡十几毫秒。
  //
  // 下面这行是回归哨兵：`addedDays` 的耗时必须和「无筛选」同一量级
  // （几十 µs）。跑出四位数就说明有人把它写回了 DateTime 版本。
  for (final f in [
    const ShelfFilter(),
    const ShelfFilter(addedDays: 30),
    const ShelfFilter(wordBucket: 0),
    const ShelfFilter(
      status: ShelfRunStatus.ongoing,
      staleDays: 30,
      wordBucket: 0,
      addedDays: 30,
    ),
  ]) {
    report(
      'arrangeShelf(筛选 ${_filterName(f)}) 400 本',
      best(() => arrangeShelf(shelf, sort: ShelfSort.recent, filter: f)),
    );
  }

  // ── 文本归一化（v1.23.94 回归项）───────────────────────────────────
  //
  // 旧实现三遍扫描（_width + toLowerCase + 正则 replaceAll）单串 2.67µs；
  // 融合成单遍 runes + 手写分隔符 switch 后真算 ≈0.41µs，再叠加缓存命中
  // ≈0.08µs。`relevanceOf` 每本调两次、搜索框每敲一个字就对整个书架跑一遍，
  // 这条路径退化的表现是「输入框跟手感变差」。
  final names = [for (var i = 0; i < 400; i++) shelf[i].book.name];
  final authors = [for (var i = 0; i < 400; i++) shelf[i].book.author];
  // 预热：把缓存灌满
  for (final s in [...names, ...authors]) {
    normalizeBookText(s);
  }
  final hit = best(() {
    for (final s in names) {
      normalizeBookText(s);
    }
    for (final s in authors) {
      normalizeBookText(s);
    }
  });
  print(
    'normalizeBookText ×800（书名+作者，缓存命中）: '
    '${(hit / 800 * 1000).toStringAsFixed(0)} ns/次',
  );

  // 无缓存路径：每轮换一批没见过的串，逼它真算。
  final miss = best(() {
    for (var j = 0; j < 100; j++) {
      normalizeBookText('Ｓｏｌｏ　Ｌｅｖｅｌｉｎｇ・$j，第1卷');
    }
  });
  print('normalizeBookText（唯一串，无缓存命中）: ${(miss / 100 * 1000).toStringAsFixed(0)} ns/次');

  // 每格角标：shelfRunStatusOf + shelfUpdatedAtMs
  report(
    '每格 shelfRunStatusOf+shelfUpdatedAtMs ×400',
    best(() {
      for (final it in shelf) {
        shelfRunStatusOf(it);
        shelfUpdatedAtMs(it);
      }
    }),
  );
}

String _filterName(ShelfFilter f) {
  final parts = <String>[
    if (f.status != null) 'status',
    if (f.staleDays != null) 'staleDays=${f.staleDays}',
    if (f.wordBucket != null) 'wordBucket=${f.wordBucket}',
    if (f.addedDays != null) 'addedDays=${f.addedDays}',
  ];
  return parts.isEmpty ? '无' : parts.join('+');
}
