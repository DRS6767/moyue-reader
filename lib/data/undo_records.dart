/// 「最近删除」记录：一次删除操作的完整快照，用来真正撤销。
///
/// 设计要点：
///  · 跟着所属的 store 持久化（AppState → `state.json` 的 `recentDeletes`），
///    所以杀进程重启之后仍然能恢复，不只在 SnackBar 那几秒里有效。
///  · 只记录恢复所需的**原始内容**（书架条目整条、书签/划线整条、搜索词与位次），
///    不记录任何派生缓存；恢复时原样插回去，进度、置顶、分组、备注、想法都回来。
///  · 上限 [maxItems] 条 / [ttlMs] 7 天，超出的旧记录在写入时丢弃，避免越积越大。
library;

/// 「最近删除」覆盖的删除类型。
enum UndoKind { shelf, bookmark, underline, searchHistory }

/// 一条可撤销的删除记录。
///
/// [items] 是各类型自己的载荷（list of map）：
///  · [UndoKind.shelf]          —— `{id, index, item: ShelfItem.toJson()}`
///  · [UndoKind.bookmark]       —— `{id, index, mark: Bookmark.toJson()}`
///  · [UndoKind.underline]      —— `{id, index, mark: UnderlineMark.toJson()}`
///  · [UndoKind.searchHistory]  —— `{scope, kw, index}`
class UndoRecord {
  const UndoRecord({
    required this.id,
    required this.kind,
    required this.label,
    required this.at,
    required this.items,
  });

  /// 唯一 id（删除瞬间的毫秒时间戳 + 序号，同一毫秒内连续删也不会撞）。
  final String id;

  final UndoKind kind;

  /// 给人看的名字：`《书名》`、`《书名》· 第 3 章`、`搜索词「xxx」` ……
  final String label;

  /// 删除时刻（DateTime.millisecondsSinceEpoch）。
  final int at;

  final List<Map<String, dynamic>> items;

  int get count => items.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind.name,
        'label': label,
        'at': at,
        'items': items,
      };

  /// 宽松解析：坏数据返回 null，绝不让一条脏记录挡住启动。
  static UndoRecord? tryParse(Object? raw) {
    if (raw is! Map) return null;
    try {
      final m = raw.cast<String, dynamic>();
      final id = m['id'];
      final kindName = m['kind'];
      final at = m['at'];
      final rawItems = m['items'];
      if (id is! String || id.isEmpty) return null;
      if (kindName is! String) return null;
      if (at is! int) return null;
      if (rawItems is! List) return null;
      final kind = UndoKind.values.asNameMap()[kindName];
      if (kind == null) return null;
      final items = <Map<String, dynamic>>[];
      for (final e in rawItems) {
        if (e is Map) items.add(e.cast<String, dynamic>());
      }
      if (items.isEmpty) return null;
      return UndoRecord(
        id: id,
        kind: kind,
        label: m['label'] is String ? m['label'] as String : '',
        at: at,
        items: items,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 「最近删除」的保留策略（AppState 与 AppHistory 共用）。
class UndoPolicy {
  const UndoPolicy._();

  /// 最多保留多少条删除记录。
  static const int maxItems = 30;

  /// 最多保留多久（毫秒）。
  static const int ttlMs = 7 * 24 * 60 * 60 * 1000;
}
