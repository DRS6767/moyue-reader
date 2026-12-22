/// 书架条目定位（纯函数，可单测）
///
/// 为什么单独抽出来：书架里**同名多本**是常态（同一本书从起点、番茄各抓一份，
/// 或者两个作者写了同名的书）。旧代码 `_findByTitle` 里 `exact.first` /
/// `fuzzy.first` 是「猜」——用户说「删《斗破苍穹》」，它闷头删掉第一本，
/// 既不告诉 AI 还有另外两本，也不给 id 让 AI 追问。
///
/// 这里把判据收成一条明确的顺序链：先命中先返回；命中多本就返回
/// [ShelfPickAmbiguous]（=**不许猜，回去问用户**）。不 import Flutter、
/// 不 import `app_state.dart`，只吃一个轻量的 [ShelfCand]。
library;

/// 书架上的一本候选书（从 `ShelfItem` 映射而来）。
class ShelfCand {
  final String id;
  final String name;
  final String author;
  final String source;

  const ShelfCand({
    required this.id,
    required this.name,
    this.author = '',
    this.source = '',
  });
}

/// [pickShelfItem] 的结论。
sealed class ShelfPick {
  const ShelfPick();
}

/// 确定唯一一本。
class ShelfPickOne extends ShelfPick {
  final ShelfCand cand;

  const ShelfPickOne(this.cand);

  String get id => cand.id;
}

/// 没找到。
class ShelfPickNone extends ShelfPick {
  /// 只在「给了 bookId 但书架上没这个 id」时非空 —— 文案要能和
  /// 「书名没找到」区分开，否则 AI 以为用户说错了书名。
  final String? missingId;

  const ShelfPickNone({this.missingId});
}

/// 命中多本，**不能替用户决定**。
class ShelfPickAmbiguous extends ShelfPick {
  /// 最多留前 5 条（够 AI 追问，也不至于把上下文撑爆）。
  final List<ShelfCand> candidates;

  /// 命中总数（可能大于 [candidates].length）。
  final int total;

  const ShelfPickAmbiguous(this.candidates, {required this.total});
}

/// 按 [bookId] → 书名+作者 → 书名（精确 → 包含）的顺序定位一本书。
///
/// 先命中先返回；多本命中时只有 [source] 能把它筛成唯一才返回
/// [ShelfPickOne]，否则一律 [ShelfPickAmbiguous]。
ShelfPick pickShelfItem(
  List<ShelfCand> cands, {
  String? bookId,
  String? title,
  String? author,
  String? source,
}) {
  final id = (bookId ?? '').trim();
  final t = (title ?? '').trim();
  final au = (author ?? '').trim();
  final src = (source ?? '').trim();

  // 1) book_id 优先，且**只在 id 里找** —— 找不到就是不存在的 id，
  //    绝不悄悄退回按书名删（那样 AI 传错 id 会误删同名书）。
  if (id.isNotEmpty) {
    for (final c in cands) {
      if (c.id == id) return ShelfPickOne(c);
    }
    return ShelfPickNone(missingId: id);
  }

  if (t.isEmpty) return const ShelfPickNone();

  // 2) 书名 + 作者：两者都精确对上的那几本
  if (au.isNotEmpty) {
    final both = [
      for (final c in cands)
        if (_sameName(c.name, t) && _sameAuthor(c.author, au)) c,
    ];
    final hit = _resolve(both, src);
    if (hit != null) return hit;
    // 零本 → 继续往下（作者写错了不该让整次删除失败）
  }

  // 3) 只要书名：先精确
  final exact = [
    for (final c in cands)
      if (_sameName(c.name, t)) c,
  ];
  final exactHit = _resolve(exact, src);
  if (exactHit != null) return exactHit;

  // 4) 再包含
  final fuzzy = [
    for (final c in cands)
      if (_containsName(c.name, t)) c,
  ];
  final fuzzyHit = _resolve(fuzzy, src);
  if (fuzzyHit != null) return fuzzyHit;

  // 5) 全落空
  return const ShelfPickNone();
}

/// 空列表 → null（表示「这一档没命中，继续往下一档找」）。
ShelfPick? _resolve(List<ShelfCand> matches, String source) {
  if (matches.isEmpty) return null;
  if (matches.length == 1) return ShelfPickOne(matches.single);

  var pool = matches;
  if (source.isNotEmpty) {
    final bySource = [
      for (final c in matches)
        if (c.source.trim().toLowerCase() == source.toLowerCase()) c,
    ];
    if (bySource.length == 1) return ShelfPickOne(bySource.single);
    if (bySource.isNotEmpty) pool = bySource;
  }
  return ShelfPickAmbiguous(pool.take(5).toList(), total: pool.length);
}

bool _sameName(String a, String b) => a.trim() == b.trim();

bool _sameAuthor(String a, String b) =>
    a.trim().toLowerCase() == b.trim().toLowerCase();

bool _containsName(String name, String key) =>
    name.trim().toLowerCase().contains(key.trim().toLowerCase());
