/// AI 助手 v1.26.7 · 分支 / 富文本 / 会话导入导出
///
/// 全部离线：不联网、不起 WebView、不碰 Android 原生通道。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/core/session_transfer.dart';
import 'package:moyue_reader/assistant/ui/render/markdown_view.dart';

void main() {
  group('会话轮次与分支', () {
    test('旧数据（扁平 messages）迁移成按 user 切分的轮次', () {
      final j = {
        'id': 's_old',
        'title': '旧会话',
        'created_at': 1,
        'updated_at': 2,
        'messages': [
          {'role': 'user', 'content': '第一问'},
          {'role': 'assistant', 'content': '第一答'},
          {'role': 'user', 'content': '第二问'},
          {'role': 'assistant', 'content': '第二答'},
        ],
      };
      final s = AssistantSession.fromJson(j);
      expect(s.turns.length, 2);
      expect(s.turns[0].userText, '第一问');
      expect(s.turns[1].current.messages.length, 2);
      // 扁平视图仍是 4 条，旧调用方语义不变
      expect(s.messages.length, 4);
    });

    test('一轮多分支：current 跟着 active 变，扁平视图只取当前分支', () {
      final turn = SessionTurn(
        branches: [
          TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答1')]),
          TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答2')]),
        ],
        active: 1,
      );
      expect(turn.current.messages.last.content, '答2');
      turn.active = 0;
      expect(turn.current.messages.last.content, '答1');
      expect(turn.hasReply, isTrue);
      expect(turn.userText, '问');
    });

    test('active 越界不崩（夹紧到合法范围）', () {
      final turn = SessionTurn(
        branches: [TurnBranch(messages: [ChatMessage.user('q')])],
        active: 99,
      );
      expect(turn.current.messages.length, 1);
    });

    test('序列化往返：turns 里的分支与 active 都保留', () {
      final s = AssistantSession(
        id: 's1',
        title: 't',
        createdAt: 1,
        updatedAt: 2,
        turns: [
          SessionTurn(
            active: 1,
            branches: [
              TurnBranch(messages: [ChatMessage.user('q'), ChatMessage.assistant('a1')]),
              TurnBranch(messages: [ChatMessage.user('q'), ChatMessage.assistant('a2')]),
            ],
          ),
        ],
      );
      final back = AssistantSession.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(s.toJson())) as Map),
      );
      expect(back.turns.length, 1);
      expect(back.turns[0].branches.length, 2);
      expect(back.turns[0].active, 1);
      expect(back.turns[0].current.messages.last.content, 'a2');
    });

    test('tool 消息在分支里保留 tool_call_id 与调用链', () {
      final turn = SessionTurn(
        branches: [
          TurnBranch(
            messages: [
              ChatMessage.user('找书'),
              ChatMessage(
                role: 'assistant',
                content: '',
                toolCalls: [
                  const ToolCallReq(
                    id: 'c1',
                    name: 'search_books',
                    arguments: '{"query":"x"}',
                  ),
                ],
              ),
              ChatMessage.tool('c1', '{"ok":true}'),
              ChatMessage.assistant('找到这些'),
            ],
          ),
        ],
      );
      final back = SessionTurn.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(turn.toJson())) as Map),
      );
      final msgs = back.current.messages;
      expect(msgs.length, 4);
      expect(msgs[1].toolCalls.single.name, 'search_books');
      expect(msgs[2].toolCallId, 'c1');
    });
  });

  group('Markdown / 数学渲染（纯解析，不出 Widget）', () {
    test('代码块语言能抽出来（用于分流 mermaid / latex）', () {
      final src = '''
正文

```dart
void main() {}
```

```mermaid
graph TD; A-->B;
```

```latex
E = mc^2
```
''';
      final langs = debugCodeLangs(src);
      expect(langs, ['dart', 'mermaid', 'latex']);
    });

    test('\$..\$ 行内公式被切成公式片段', () {
      final parts = debugSplitMath(r'质能方程 $E=mc^2$ 就是这么来的');
      expect(parts.length, 3);
      expect(parts[0].text, '质能方程 ');
      expect(parts[1].tex, 'E=mc^2');
      expect(parts[2].text, ' 就是这么来的');
    });

    test('\$\$..\$\$ 块公式优先于行内（贪婪匹配整段）', () {
      final parts = debugSplitMath(r'$$\int_0^1 x^2\,dx$$');
      expect(parts.length, 1);
      expect(parts.single.tex, r'\int_0^1 x^2\,dx');
    });

    test('反斜杠定界符 \\(..\\) 也认', () {
      final parts = debugSplitMath(r'结果是 \(a+b\) 对吧');
      expect(parts[1].tex, 'a+b');
    });

    test('没有公式的文本原样一整段', () {
      final parts = debugSplitMath('就是普通一句话，没有数学');
      expect(parts.length, 1);
      expect(parts.single.text, '就是普通一句话，没有数学');
    });

    test('不成对的 \$ 不当作公式（保留原文）', () {
      final parts = debugSplitMath('价格是 \$100 元');
      // `\$100 元` 没有闭合，应该整体当文本
      expect(parts.length, 1);
      expect(parts.single.text, '价格是 \$100 元');
    });
  });

  group('会话 ZIP 导入导出', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('moyue_ai_zip_');
    });

    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    AssistantSession sample(String id, String text) => AssistantSession(
      id: id,
      title: AssistantSession.titleOf(text),
      createdAt: 1,
      updatedAt: 2,
      turns: [
        SessionTurn(
          branches: [
            TurnBranch(
              messages: [
                ChatMessage.user(text),
                ChatMessage.assistant('答：$text'),
              ],
            ),
          ],
        ),
      ],
    );

    test('导出 → 读回，会话内容一致', () async {
      final f = await SessionTransfer.exportZip(
        [sample('s_a', '第一问'), sample('s_b', '第二问')],
        outDir: tmp,
        appVersion: '1.26.7',
      );
      expect(await f.exists(), isTrue);
      expect(f.path.endsWith('.zip'), isTrue);

      final back = await SessionTransfer.readZip(f);
      expect(back.length, 2);
      final titles = back.map((e) => e['title']).toSet();
      expect(titles.contains('第一问'), isTrue);
      expect(titles.contains('第二问'), isTrue);
    });

    test('manifest.json 不会被当成会话读出来', () async {
      final f = await SessionTransfer.exportZip(
        [sample('s_a', '只有一条')],
        outDir: tmp,
      );
      final back = await SessionTransfer.readZip(f);
      // 一个会话文件 + manifest，读出来必须只有 1 条
      expect(back.length, 1);
      expect(back.single['app'], isNull);
    });

    test('空列表导出也是合法 zip（只有 manifest）', () async {
      final f = await SessionTransfer.exportZip([], outDir: tmp);
      final back = await SessionTransfer.readZip(f);
      expect(back, isEmpty);
    });

    test('导入旧格式（扁平 messages）也能落地', () async {
      final j = {
        'id': 's_legacy',
        'title': '老的',
        'created_at': 1,
        'updated_at': 2,
        'messages': [
          {'role': 'user', 'content': '老问题'},
          {'role': 'assistant', 'content': '老回答'},
        ],
      };
      final s = AssistantSession.fromJson(j);
      expect(s.turns.length, 1);
      expect(s.turns.single.current.messages.length, 2);
    });
  });
}
