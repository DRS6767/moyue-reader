/// 自动上下文压缩：估 token、找切点、拼转写、摘要落盘。
///
/// 切点算错就是 400（`tool` 结果和它的 `assistant(tool_calls)` 被拆到两边），
/// 估算偏低就是请求顶穿上下文。这两条都不会在界面上报错，只会在某一天突然
/// 「AI 不回话了」，所以逐条钉住。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/context_compactor.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

ChatMessage _user(String t) => ChatMessage.user(t);
ChatMessage _ai(String t) => ChatMessage(role: 'assistant', content: t);

/// 造一段「assistant 调工具 → tool 结果」的配对。
List<ChatMessage> _toolPair(String name, String result) => [
  ChatMessage(
    role: 'assistant',
    content: '',
    toolCalls: [ToolCallReq(id: 'c1', name: name, arguments: '{}')],
  ),
  ChatMessage(role: 'tool', content: result, toolCallId: 'c1'),
];

void main() {
  group('token 估算', () {
    test('中文按 1 字 1 token，英文按 3.6 字符 1 token', () {
      expect(ContextCompactor.estimateTokens(''), 0);
      expect(ContextCompactor.estimateTokens('你好'), 2);
      expect(ContextCompactor.estimateTokens('abcd'), 2); // 4/3.6 向上取整
      expect(ContextCompactor.estimateTokens('你好世界hello'), greaterThan(4));
    });

    test('宁可高估也不低估：混排按字数起步', () {
      final s = '这是一段中文 mixed with english words 和标点，。！';
      expect(ContextCompactor.estimateTokens(s), greaterThanOrEqualTo(8));
    });

    test('消息估算把工具参数也算进去', () {
      final plain = [ChatMessage(role: 'tool', content: 'abc')];
      final withCall = [
        ChatMessage(
          role: 'assistant',
          content: '',
          toolCalls: [
            ToolCallReq(
              id: 'c1',
              name: 'read_book_text',
              arguments: '{"title":"某本书","chapter":12}',
            ),
          ],
        ),
      ];
      expect(
        ContextCompactor.estimateMessages(withCall),
        greaterThan(ContextCompactor.estimateMessages(plain)),
      );
    });
  });

  group('什么时候不用压', () {
    test('短历史：直接返回 null，一次摘要的钱都不花', () {
      final tail = [for (var i = 0; i < 6; i++) _user('第 $i 句')];
      expect(ContextCompactor.nextSplit(tail), isNull);
    });

    test('条数够多但字少：不压（条数不是预算）', () {
      final tail = [for (var i = 0; i < 30; i++) _user('嗯')];
      expect(ContextCompactor.nextSplit(tail), isNull);
    });
  });

  group('切点', () {
    List<ChatMessage> bigTail() => [
      for (var i = 0; i < 40; i++)
        i.isEven ? _user('第 $i 轮：${'设' * 800}') : _ai('答 $i：${'文' * 800}'),
    ];

    test('超预算时切一段出来，且最近 8 条一条不动', () {
      final tail = bigTail();
      final split = ContextCompactor.nextSplit(tail);
      expect(split, isNotNull);
      expect(split!, greaterThan(0));
      expect(
        tail.length - split,
        greaterThanOrEqualTo(ContextCompactor.keepRecent),
        reason: '最近 8 条是「这一问 + 刚拿到的结果」，不能压',
      );
    });

    test('一次最多读 18000 字：单条就超也不许切 0 条', () {
      final tail = [
        _user('长' * 30000),
        for (var i = 0; i < 10; i++) _user('补 $i'),
      ];
      final split = ContextCompactor.nextSplit(tail);
      expect(split, 1, reason: '超长单条也要吃掉，否则永远推进不了游标');
    });

    test('绝不让 tool 结果和它的 assistant(tool_calls) 分家', () {
      // 12 条 × 1500 字 = 18000 字（正好撞上单次上限），后面紧跟一对
      // assistant(tool_calls) + tool 结果 —— 切点会先落在 tool 上，必须回退。
      final tail = <ChatMessage>[
        for (var i = 0; i < 12; i++) _user('铺垫 $i：${'字' * 1493}'),
        ..._toolPair('search_novels', '结果' * 3000),
        for (var i = 0; i < 8; i++) _user('后面 $i'),
      ];
      final split = ContextCompactor.nextSplit(tail);
      expect(split, isNotNull);
      expect(split, 12, reason: '撞到 tool 就退一条，落到 assistant 之前');
      expect(tail[split!].role, isNot('tool'), reason: '切点后第一条不能是孤儿 tool');
      expect(
        tail[split - 1].toolCalls,
        isEmpty,
        reason: 'chunk 不能以带 tool_calls 的 assistant 结尾',
      );
    });
  });

  group('转写', () {
    test('拼上旧摘要，标好角色', () {
      final input = ContextCompactor.buildInput('【用户目标】写一本武侠', [
        _user('继续写第二章'),
        _ai('好的'),
      ]);
      expect(input, contains('【已有摘要】'));
      expect(input, contains('写一本武侠'));
      expect(input, contains('用户：继续写第二章'));
      expect(input, contains('AI：好的'));
    });

    test('没有旧摘要时不出现「已有摘要」段', () {
      final input = ContextCompactor.buildInput('', [_user('你好')]);
      expect(input, isNot(contains('【已有摘要】')));
      expect(input, contains('用户：你好'));
    });

    test('单条超过 700 字截断并注明，长工具结果不把摘要请求撑爆', () {
      final input = ContextCompactor.buildInput('', [_user('长' * 2000)]);
      expect(input, contains('后略 1300 字'));
      expect(input.length, lessThan(2000));
    });

    test('带 tool_calls 的消息标出工具名', () {
      final input = ContextCompactor.buildInput('', _toolPair('read_book_text', '正文'));
      expect(input, contains('调用工具：read_book_text'));
      expect(input, contains('工具结果：正文'));
    });
  });

  group('指纹', () {
    test('同一条消息稳定，内容变了就变', () {
      final a = _user('第一句');
      final b = _user('第一句');
      final c = _user('第二句');
      expect(ContextCompactor.fingerprint(a), ContextCompactor.fingerprint(b));
      expect(
        ContextCompactor.fingerprint(a),
        isNot(ContextCompactor.fingerprint(c)),
      );
    });
  });

  group('指纹跨进程稳定', () {
    test('用的是 FNV-1a，不是 Dart 的进程随机 hashCode', () {
      // 这个常量必须写死：`Object.hash` / `hashCode` 每次启动都变，
      // 而指纹要落盘，变了就等于每次冷启动都重压一遍。
      expect(ContextCompactor.stableHash('abc'), 440920331);
    });

    test('同内容同角色 → 同值；差一个字就变', () {
      final a = _user('第一句');
      expect(ContextCompactor.fingerprint(a), ContextCompactor.fingerprint(_user('第一句')));
      expect(
        ContextCompactor.fingerprint(a),
        isNot(ContextCompactor.fingerprint(_ai('第一句'))),
        reason: '角色不同也要算不同',
      );
    });
  });

  group('窗口起点不能落在孤儿 tool 上', () {
    test('起点是 tool 结果：往前挪到有对应调用的位置之后', () {
      final all = <ChatMessage>[
        _user('问题'),
        ..._toolPair('read_book_text', '正文'),
        _ai('答'),
      ];
      // 硬切在 index 2（tool 消息）上
      expect(ContextCompactor.dropOrphanTools(all, 2), 3);
      // 正常位置不动
      expect(ContextCompactor.dropOrphanTools(all, 3), 3);
      // 全剩下 tool：直接到头（宁可不带历史也不能发孤儿）
      expect(ContextCompactor.dropOrphanTools(all, all.length), all.length);
      expect(ContextCompactor.dropOrphanTools(all, -5), 0);
    });
  });

  group('尾巴的硬预算', () {
    test('不超预算：起点不动', () {
      final all = [for (var i = 0; i < 20; i++) _user('第 $i 句')];
      expect(ContextCompactor.fitBudget(all, 10), 10);
    });

    test('超预算：切到最近 keepRecent 条，且不落在孤儿 tool 上', () {
      final all = <ChatMessage>[
        for (var i = 0; i < 14; i++) _user('铺垫 $i：${'字' * 3000}'),
        ..._toolPair('read_book_text', '正文' * 2000),
        for (var i = 0; i < 8; i++) _user('后面 $i'),
      ];
      final s = ContextCompactor.fitBudget(all, 0);
      expect(all.length - s, greaterThanOrEqualTo(ContextCompactor.keepRecent));
      // 起点不能是孤儿 tool
      expect(all[s].role, isNot('tool'));
    });

    test('起点已经在很后面：不会被往前拉（摘要过的不重发）', () {
      final all = [for (var i = 0; i < 30; i++) _user('第 $i 句')];
      expect(ContextCompactor.fitBudget(all, 25), 25);
      expect(ContextCompactor.fitBudget(all, 30), 30);
    });
  });

  group('摘要落盘', () {
    late Directory tmp;
    final store = ContextSummaryStore.instance;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('ctx_summary_');
      await store.useDirForTest(tmp);
    });

    tearDown(() async {
      store.resetForTest();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    test('存了能读回来，换了会话互不影响', () async {
      await store.put(
        's1',
        const ContextSummary(covered: 12, text: '摘要一', hash: 7, at: 1),
      );
      await store.put(
        's2',
        const ContextSummary(covered: 3, text: '摘要二', hash: 9, at: 2),
      );
      final a = await store.get('s1');
      expect(a!.covered, 12);
      expect(a.text, '摘要一');
      expect((await store.get('s2'))!.text, '摘要二');
      expect(await store.get('s3'), isNull);
    });

    test('drop 之后读不到（删会话时不用留垃圾）', () async {
      await store.put(
        's1',
        const ContextSummary(covered: 1, text: 'x', hash: 1, at: 1),
      );
      await store.drop('s1');
      expect(await store.get('s1'), isNull);
    });
  });

  group('按上游上下文窗口算预算', () {
    test('没检测到 → 默认 128K，预算约 109K（不再固定 24K）', () {
      final b = ContextCompactor.budgetForWindow(null);
      expect(b, greaterThan(100000));
      expect(b, lessThan(128000));
      expect(
        b,
        ContextCompactor.budgetForWindow(
          ContextCompactor.defaultContextWindow,
        ),
      );
    });

    test('1M 窗口 → 可用预算约 850K', () {
      final b = ContextCompactor.budgetForWindow(1000000);
      expect(b, 850000);
    });

    test('32K 小窗口也不顶穿：预算小于窗口并留出输出余量', () {
      final b = ContextCompactor.budgetForWindow(32000, maxOutputTokens: 4096);
      expect(b, lessThan(32000));
      expect(b, greaterThan(15000));
    });

    test('异常超大窗口被硬上限截住，预算不超过 2M', () {
      final b = ContextCompactor.budgetForWindow(100000000);
      expect(b, lessThanOrEqualTo(ContextCompactor.maxContextWindow));
      expect(b, lessThan(2000000));
    });
  });
}
