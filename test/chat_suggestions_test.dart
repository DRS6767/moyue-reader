/// 推荐问句的解析与「一天一组」判定。
///
/// 免费源的输出不可控：包 ```json、前面加一句「好的」、带 1. 2. 3. 编号、
/// 用中文引号。解析要是松一点，否则用户看到的就是一组兜底文案 —— 功能
/// 看起来像没生效。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/chat_suggestions.dart';

void main() {
  test('标准 JSON 数组', () {
    final r = ChatSuggestions.parseSuggestions('["现在读到哪一章了？","找一下《三体》的电子书"]');
    expect(r, ['现在读到哪一章了？', '找一下《三体》的电子书']);
  });

  test('包在 ```json 代码块里、前面还有一句客套话', () {
    final r = ChatSuggestions.parseSuggestions(
      '好的，以下是 6 条：\n```json\n["翻到下一章","导出成 EPUB"]\n```\n希望有帮助。',
    );
    expect(r, ['翻到下一章', '导出成 EPUB']);
  });

  test('带 1. / 2、 编号与中文引号也能认', () {
    final r = ChatSuggestions.parseSuggestions(
      '["1. 现在读到哪一章了？","2、书架里搜索「科幻」"]',
    );
    expect(r, ['现在读到哪一章了？', '书架里搜索「科幻」']);
  });

  test('去重、丢超长、最多留 8 条', () {
    final long = '这是一条特别特别长的问句用来确认它不会变成快捷按钮';
    final r = ChatSuggestions.parseSuggestions(
      '["A问句","A问句","$long","B问句","C","D","E","F","G","H","I"]',
    );
    expect(r.contains(long), isFalse, reason: '超过 22 字的不当快捷句');
    expect(r.where((e) => e == 'A问句').length, 1);
    expect(r.length, lessThanOrEqualTo(8));
    expect(r.first, 'A问句');
  });

  test('不是数组 / 空 / 乱码 → 空列表（调用方走兜底，不崩）', () {
    expect(ChatSuggestions.parseSuggestions(''), isEmpty);
    expect(ChatSuggestions.parseSuggestions('抱歉，我不能'), isEmpty);
    expect(ChatSuggestions.parseSuggestions('["未闭合"'), isEmpty);
    expect(ChatSuggestions.parseSuggestions('{"items":[]}'), isEmpty);
  });

  test('数组里混进非字符串元素，跳过而不是整组作废', () {
    final r = ChatSuggestions.parseSuggestions('["正常一条", 42, null, "另一条"]');
    expect(r, ['正常一条', '另一条']);
  });

  test('日期键按本地自然日，跨天才会换一组', () {
    expect(ChatSuggestions.dayKey(DateTime(2026, 12, 3, 23, 59)), '2026-12-3');
    expect(
      ChatSuggestions.dayKey(DateTime(2026, 12, 3, 0, 1)),
      ChatSuggestions.dayKey(DateTime(2026, 12, 3, 23, 59)),
    );
    expect(
      ChatSuggestions.dayKey(DateTime(2026, 12, 4, 0, 1)),
      isNot(ChatSuggestions.dayKey(DateTime(2026, 12, 3, 23, 59))),
    );
  });

  test('兜底问句覆盖真实工具，且不超长', () {
    expect(ChatSuggestions.fallback.length, greaterThanOrEqualTo(4));
    for (final s in ChatSuggestions.fallback) {
      expect(s.trim(), isNotEmpty);
      expect(s.length, lessThanOrEqualTo(22));
    }
  });
}
