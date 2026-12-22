/// AI 记忆工具：让模型**主动**把「以后还用得上」的事写进 AI 记忆.md，以及删掉过时的。
///
/// 【和自动总结的分工】
///   · 自动：每轮结束后台跑一次总结（见 [MemorySummarizer]），把这一轮里
///     值得记的东西分类塞进四个分区 —— 用户不用管，模型也不用显式调；
///   · 手动：模型在对话里发现「这条一定要记住」（用户明说「记住我只看完本」），
///     或「这条记错了，删掉」，就用这里的工具精确落笔，比等后台总结更及时。
///
/// 记忆开关关着时不注册这些工具，模型根本看不到。
library;

import '../core/agent_memory.dart';
import '../core/memory_doc.dart';
import 'tool.dart';

class MemoryTools {
  static List<Tool> all() => [
    FnTool(
      name: 'remember',
      description:
          '把一条**以后还用得上**的信息记进「AI 记忆」（用户点开 AI 产物能看到、能改）。'
          '典型场景：用户的阅读/找书习惯、「这几个站好用」「那个源是死的」、'
          '「这本书已经抓到第几卷了」。\n'
          '【section】只能是这四个之一：\n'
          '  · `用户习惯` —— 喜欢什么类型、讨厌什么、称呼习惯、常用说法；\n'
          '  · `资源站与入口` —— 哪个站/哪个 URL 能稳定抓到书、哪个站挂了；\n'
          '  · `抓过的书` —— 书名 + 抓到的进度/来源，避免下次重复抓、或从断点续；\n'
          '  · `其他备注` —— 不属于上面三类的长期事实。\n'
          '一条只记一件事，写成陈述句（「用户偏好黑暗向、无女主」而不是「偏好」）。'
          '已经记过同样内容会自动跳过，不会重复。',
      schema: objectSchema(
        {
          'section': {
            'type': 'string',
            'description': '用户习惯 | 资源站与入口 | 抓过的书 | 其他备注',
          },
          'content': {'type': 'string', 'description': '要记住的那一条（一句话）'},
        },
        required: ['section', 'content'],
      ),
      handler: (a) async {
        final raw = (a.str('section') ?? '').trim();
        final section = _resolveSection(raw);
        if (section == null) {
          return OpResult.fail(
            'section 只能是：${MemorySections.all.join(' / ')}。收到的是「$raw」。',
          );
        }
        final content = (a.str('content') ?? '').trim();
        if (content.isEmpty) return OpResult.fail('要记什么？内容不能为空。');
        final ok = await AgentMemory.instance.remember(section, content);
        return OpResult.ok(
          ok ? '已记进「AI 记忆 → $section」：$content' : '这条之前已经记过了，没重复记。',
          data: {'section': section, 'saved': ok},
        );
      },
    ),

    FnTool(
      name: 'forget',
      description:
          '从「AI 记忆」里删掉记错/过时的条目（按关键词匹配删除）。'
          '用户说「那条记错了删掉 / 别再记着 XX」时用它。'
          '不确定分区就先 `read_memory` 看一眼。',
      schema: objectSchema(
        {
          'section': {
            'type': 'string',
            'description': '用户习惯 | 资源站与入口 | 抓过的书 | 其他备注',
          },
          'query': {'type': 'string', 'description': '要删掉的那条里包含的关键词'},
        },
        required: ['section', 'query'],
      ),
      handler: (a) async {
        final section = _resolveSection((a.str('section') ?? '').trim());
        if (section == null) return OpResult.fail('section 不认识。');
        final q = (a.str('query') ?? '').trim();
        if (q.isEmpty) return OpResult.fail('要删哪条？给个关键词。');
        final n = await AgentMemory.instance.forget(section, q);
        return OpResult.ok(
          n > 0 ? '已从「$section」删掉 $n 条（关键词：$q）。' : '「$section」里没有匹配「$q」的条目。',
          data: {'removed': n},
        );
      },
    ),

    FnTool(
      name: 'read_memory',
      description:
          '读「AI 记忆」的当前全文。用户问「你记得我什么 / 看看你的记忆」时用它，'
          '或改记忆前先看一眼现状。',
      schema: objectSchema(const {}),
      handler: (_) async {
        final t = await AgentMemory.instance.read();
        if (t.trim().isEmpty) return OpResult.ok('现在还没有任何记忆。');
        return OpResult.ok(t, data: {'chars': t.length});
      },
    ),
  ];

  /// 把模型给的 section 名归一到固定分区。宽容一点：允许简称。
  static String? _resolveSection(String raw) {
    if (raw.isEmpty) return null;
    if (MemorySections.all.contains(raw)) return raw;
    final r = raw.toLowerCase();
    if (r.contains('习惯') || r.contains('偏好') || r.contains('habit')) {
      return MemorySections.habits;
    }
    if (r.contains('资源') ||
        r.contains('站') ||
        r.contains('入口') ||
        r.contains('源')) {
      return MemorySections.resources;
    }
    if (r.contains('书') || r.contains('抓') || r.contains('book')) {
      return MemorySections.books;
    }
    if (r.contains('备注') ||
        r.contains('其他') ||
        r.contains('其它') ||
        r.contains('note')) {
      return MemorySections.notes;
    }
    return null;
  }
}
