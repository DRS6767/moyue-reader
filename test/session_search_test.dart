/// 会话搜索纯逻辑（v1.26.81）单测。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/session_search.dart';

void main() {
  group('sessionHit', () {
    test('空 query 不过滤', () {
      expect(sessionHit(title: '随便', corpus: '', query: ''), isTrue);
      expect(sessionHit(title: '随便', corpus: '', query: '   '), isTrue);
    });

    test('标题命中（大小写不敏感）', () {
      expect(sessionHit(title: 'DeepSeek 用法', corpus: '', query: 'deepseek'),
          isTrue);
      expect(sessionHit(title: '斗破苍穹', corpus: '', query: '斗破'), isTrue);
    });

    test('标题不中但正文中', () {
      expect(
        sessionHit(title: '新对话', corpus: '关于萧炎的讨论', query: '萧炎'),
        isTrue,
      );
    });

    test('两边都不中', () {
      expect(sessionHit(title: '新对话', corpus: '别的内容', query: '萧炎'),
          isFalse);
    });
  });

  group('sessionTitleHit', () {
    test('只判标题，不看正文', () {
      expect(sessionTitleHit(title: '读书笔记', query: '读书'), isTrue);
      expect(sessionTitleHit(title: '新对话', query: '读书'), isFalse);
    });

    test('首尾空格被忽略', () {
      expect(sessionTitleHit(title: '读书笔记', query: '  读书  '), isTrue);
    });
  });

  group('sessionSnippet', () {
    test('截取关键词前后片段并压成一行', () {
      const corpus = '第一段内容\n第二段提到萧炎在这里出现\n第三段';
      final s = sessionSnippet(corpus, '萧炎', radius: 6);
      expect(s.contains('萧炎'), isTrue);
      expect(s.contains('\n'), isFalse);
    });

    test('未命中返回空串', () {
      expect(sessionSnippet('没有那个词', '萧炎'), '');
    });

    test('空 query 返回空串', () {
      expect(sessionSnippet('内容', ''), '');
    });

    test('命中在开头时不越界', () {
      final s = sessionSnippet('萧炎开头就在这里', '萧炎', radius: 30);
      expect(s.startsWith('萧炎'), isTrue);
    });
  });
}