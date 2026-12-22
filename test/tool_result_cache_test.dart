import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/tool_result_cache.dart';

/// B4 遗留项：聊天页工具结果解析缓存。
///
/// 历史列表重建时同一条 tool 消息会被反复 `_parseToolResult`；缓存按原文
/// 做有界 LRU，同一份原文只解析一次，容量超了丢最久未用，解析失败也缓存。
void main() {
  test('合法 JSON：字段解析与旧实现一致，且第二次命中缓存', () {
    final cache = ToolResultParseCache();
    const raw = '{"ok":true,"message":"找到 2 本","data":{"items":[{"bookName":"甲"}]}}';

    final first = cache.parse(raw);
    expect(first.$1.ok, isTrue);
    expect(first.$1.message, '找到 2 本');
    expect(first.$1.data, first.$2);
    expect(first.$2?['items'], isA<List>());
    expect(cache.misses, 1);
    expect(cache.hits, 0);

    final second = cache.parse(raw);
    expect(identical(second.$1, first.$1), isTrue);
    expect(identical(second.$2, first.$2), isTrue);
    expect(cache.misses, 1);
    expect(cache.hits, 1);
    expect(cache.length, 1);
  });

  test('ok=false 与缺失 message 归一化', () {
    final cache = ToolResultParseCache();
    final r = cache.parse('{"ok":false}');
    expect(r.$1.ok, isFalse);
    expect(r.$1.message, '');
    expect(r.$1.data, isNull);
    expect(r.$2, isNull);

    final r2 = cache.parse('{"ok":true,"message":123}');
    expect(r2.$1.message, '123');
    expect(r2.$1.ok, isTrue);
  });

  test('非对象 JSON / 非法 JSON：回落为 raw，且可被缓存', () {
    final cache = ToolResultParseCache();
    for (final raw in ['[1,2,3]', 'plain text', '{"ok":']) {
      final r = cache.parse(raw);
      expect(r.$1.ok, isTrue);
      expect(r.$1.message, raw);
      expect(r.$2, isNull);
    }
    expect(cache.misses, 3);
    final again = cache.parse('plain text');
    expect(again.$1.message, 'plain text');
    expect(cache.hits, 1);
  });

  test('data 不是 Map 时按 null 处理', () {
    final cache = ToolResultParseCache();
    final r = cache.parse('{"ok":true,"message":"m","data":[1,2]}');
    expect(r.$1.data, isNull);
    expect(r.$2, isNull);
  });

  test('容量上限：超了丢最久未用（LRU）', () {
    final cache = ToolResultParseCache(capacity: 2);
    final a = cache.parse('{"ok":true,"message":"a"}');
    cache.parse('{"ok":true,"message":"b"}');
    // 触碰 a，使 b 成为最久未用
    expect(identical(cache.parse('{"ok":true,"message":"a"}').$1, a.$1), isTrue);
    cache.parse('{"ok":true,"message":"c"}');
    expect(cache.length, 2);

    final missesBefore = cache.misses;
    cache.parse('{"ok":true,"message":"b"}');
    expect(cache.misses, missesBefore + 1, reason: 'b 已被淘汰');
    final hitsBefore = cache.hits;
    cache.parse('{"ok":true,"message":"c"}');
    expect(cache.hits, hitsBefore + 1, reason: 'c 仍在缓存');
  });

  test('clear 清空条目与计数', () {
    final cache = ToolResultParseCache();
    cache.parse('{"ok":true,"message":"x"}');
    cache.parse('{"ok":true,"message":"x"}');
    cache.clear();
    expect(cache.length, 0);
    expect(cache.hits, 0);
    expect(cache.misses, 0);
  });
}