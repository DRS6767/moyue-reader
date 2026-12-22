import 'dart:collection';
import 'dart:convert';

import '../tools/tool.dart';

/// 工具结果解析缓存（B4 遗留项）。
///
/// 聊天页按可见行重建历史消息时，每条 tool 消息都会调用 JSON 解析
/// （抓书 / 搜索 / 网页结果可能几十 KB）。以前每次重建都重新 `jsonDecode`；
/// 这里按原文做有界 LRU 缓存：同一份结果只解析一次，原文一变（新结果）
/// 自然 miss；解析失败的结果也缓存（回落为 raw 作为 message）。
///
/// 缓存值是只读视图约定：调用方不得原地修改返回的 `data`。
class ToolResultParseCache {
  ToolResultParseCache({this.capacity = 64}) : assert(capacity > 0);

  final int capacity;
  final LinkedHashMap<String, (OpResult, Map<String, dynamic>?)> _entries =
      LinkedHashMap<String, (OpResult, Map<String, dynamic>?)>();

  int _hits = 0;
  int _misses = 0;

  /// 命中次数（含解析失败结果的命中）。
  int get hits => _hits;

  /// 实际执行解析的次数。
  int get misses => _misses;

  /// 当前缓存的条目数。
  int get length => _entries.length;

  (OpResult, Map<String, dynamic>?) parse(String raw) {
    final cached = _entries.remove(raw);
    if (cached != null) {
      _hits++;
      _entries[raw] = cached; // 移到最近使用
      return cached;
    }
    _misses++;
    final v = parseToolResult(raw);
    _entries[raw] = v;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
    return v;
  }

  void clear() {
    _entries.clear();
    _hits = 0;
    _misses = 0;
  }

  /// 纯解析：与旧 `_parseToolResult` 行为逐字段一致。
  static (OpResult, Map<String, dynamic>?) parseToolResult(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is Map) {
        final data = (j['data'] as Map?)?.cast<String, dynamic>();
        return (
          OpResult(
            ok: j['ok'] == true,
            message: j['message']?.toString() ?? '',
            data: data,
          ),
          data,
        );
      }
    } catch (_) {}
    return (OpResult(ok: true, message: raw), null);
  }
}