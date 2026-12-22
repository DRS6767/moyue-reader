/// AI 产物工具：让模型把「生成的文档 / 章节」落成真文件，以及**原地改**它们。
///
/// 【用户口径 · v1.26.18】「AI 也可以生成 md 文件等；点进 AI 产物能看到
/// AI 生成的文件，和小说写作点进去能看到 AI 生成的章节」。
///
/// 以前模型的产出只活在聊天气泡里：几百字还行，上万字的稿子既不能导出、
/// 也没法在别处打开。这里给一个真落盘的口子，文件进「AI 产物」列表。
///
/// 【v1.26.21 补的两个】
///   · `list_artifacts`：模型得先知道有什么，才谈得上「把刚才那章改一下」。
///     没有它，模型只能靠上下文里的文件名猜，猜错就是新建一份垃圾。
///   · `update_artifact`：以前只有 `save`，改一次存一份副本，改三次磁盘上
///     就是「第1章(2).md」「第1章(3).md」。现在按 id / 文件名原地改。
library;

import '../core/artifact_store.dart';
import 'tool.dart';

class ArtifactTools {
  static List<Tool> all() => [
    FnTool(
      name: 'create_artifact',
      description:
          '把一段内容**存成文件**，出现在「AI 产物」里（用户能预览、分享、导出）。'
          '写文章 / 写小说章节 / 整理笔记 / 生成表格数据时用它，而不是只在聊天里'
          '回一大段。\n'
          '【name】带扩展名，默认 .md（Markdown，支持标题、列表、表格）；纯文本用 .txt；'
          '表格数据用 .csv。\n'
          '【kind】写作章节传 `writing`，问答里整理的资料传 `chat`，笔记传 `note`。\n'
          '写完告诉用户「已存到 AI 产物 → 文件名」，不要再把全文重复贴一遍。\n'
          '要改已有的文件用 `update_artifact`，别再用本工具存一份同名副本。',
      schema: objectSchema(
        {
          'name': {'type': 'string', 'description': '文件名，如「第1章 落雪.md」'},
          'content': {'type': 'string', 'description': '完整文件内容（Markdown 或纯文本）'},
          'kind': {
            'type': 'string',
            'description': 'chat（默认）| writing（小说章节）| note（笔记）',
          },
        },
        required: ['name', 'content'],
      ),
      handler: (a) async {
        final name = a.str('name')?.trim() ?? '';
        final content = a.str('content') ?? '';
        if (content.trim().isEmpty) {
          return OpResult.fail('内容为空，没有生成文件。');
        }
        final kind = switch (a.str('kind')?.trim()) {
          'writing' => 'writing',
          'note' => 'note',
          _ => 'chat',
        };
        try {
          final art = await ArtifactStore.instance.save(
            name: name.isEmpty ? '未命名.md' : name,
            content: content,
            kind: kind,
          );
          return OpResult.ok(
            '已保存：${art.name}（${art.sizeText}），在「AI 产物」里可以看到。',
            data: {
              'id': art.id,
              'name': art.name,
              'path': art.path,
              'kind': art.kind,
              'bytes': art.bytes,
            },
          );
        } on ArtifactTooLarge {
          return OpResult.fail(
            '内容太大（超过 ${ArtifactStore.maxBytes ~/ (1024 * 1024)}MB），'
            '拆成几个文件写。',
          );
        } catch (e) {
          return OpResult.fail('保存失败：$e');
        }
      },
    ),

    FnTool(
      name: 'list_artifacts',
      description:
          '列出「AI 产物」里已有的文件（名字、大小、时间、id）。'
          '用户提到「刚才那章 / 之前那个文件 / 我上次让你写的」，先调这个确认'
          '它在不在、叫什么，再决定是新建还是 `update_artifact`。\n'
          '【query】按名字片段过滤，可省。【kind】writing 只看章节，chat 只看'
          '其它文件，可省。【limit】默认 20。',
      schema: objectSchema({
        'query': {'type': 'string', 'description': '名字片段，如「第3章」'},
        'kind': {'type': 'string', 'description': 'writing | chat | note，可省'},
        'limit': {'type': 'integer', 'description': '最多列几个，默认 20，上限 50'},
      }),
      handler: (a) async {
        final store = ArtifactStore.instance;
        await store.load();
        final q = ArtifactStore.normalizeName(a.str('query') ?? '');
        final kind = a.str('kind')?.trim() ?? '';
        final limit = (a.integer('limit') ?? 20).clamp(1, 50);

        var list = store.items;
        if (kind.isNotEmpty) {
          list = list.where((x) => x.kind == kind).toList(growable: false);
        }
        if (q.isNotEmpty) {
          list = list
              .where((x) => ArtifactStore.normalizeName(x.name).contains(q))
              .toList(growable: false);
        }
        if (list.isEmpty) {
          return OpResult.ok(
            q.isEmpty && kind.isEmpty
                ? '「AI 产物」里还没有文件。'
                : '没有匹配的文件（共 ${store.items.length} 个）。',
          );
        }

        final shown = list.take(limit).toList(growable: false);
        final sb = StringBuffer();
        for (final x in shown) {
          sb.writeln(
            '- ${x.name} · ${x.sizeText} · ${_timeText(x.at)} · '
            '${x.kind} · id=${x.id}',
          );
        }
        if (list.length > shown.length) {
          sb.writeln('（还有 ${list.length - shown.length} 个没列出来）');
        }
        return OpResult.ok(
          sb.toString().trimRight(),
          data: {
            'total': list.length,
            'items': [
              for (final x in shown)
                {
                  'id': x.id,
                  'name': x.name,
                  'bytes': x.bytes,
                  'kind': x.kind,
                  'at': x.at,
                },
            ],
          },
        );
      },
    ),

    FnTool(
      name: 'update_artifact',
      description:
          '**原地修改**已有的产物文件（不新建副本）。用户说「把刚才那章改一下 / '
          '第二段重写 / 结尾再补一段」时用它。\n'
          '【name】文件名或 id，可以只给片段（「第3章」）。不确定叫什么就先 '
          '`list_artifacts`。\n'
          '【mode】`replace`（默认，整篇替换成新内容）或 `append`（接在文末，'
          '一章太长分两次写时用这个）。\n'
          '【content】要写入的正文；`replace` 时是**完整全文**，不是差异片段。\n'
          '【rename】可选，同时改名（要带扩展名）。',
      schema: objectSchema(
        {
          'name': {'type': 'string', 'description': '文件名 / id / 名字片段'},
          'content': {'type': 'string', 'description': '要写入的正文'},
          'mode': {'type': 'string', 'description': 'replace（默认）| append'},
          'rename': {'type': 'string', 'description': '可选：改成这个新文件名'},
        },
        required: ['name', 'content'],
      ),
      handler: (a) async {
        final ref = a.str('name')?.trim() ?? '';
        final content = a.str('content') ?? '';
        final append = (a.str('mode')?.trim() ?? '') == 'append';
        final rename = a.str('rename')?.trim() ?? '';
        if (ref.isEmpty) return OpResult.fail('要给我文件名或 id。');
        if (content.trim().isEmpty && rename.isEmpty) {
          return OpResult.fail('内容为空，没有改任何东西。');
        }

        final store = ArtifactStore.instance;
        await store.load();
        final hits = store.match(ref);
        if (hits.isEmpty) {
          final names = store.items.take(8).map((x) => x.name).join('、');
          return OpResult.fail(
            '没找到「$ref」${names.isEmpty ? '（产物是空的）' : '。现在有：$names'}。'
            '要新建就用 create_artifact。',
          );
        }
        if (hits.length > 1) {
          final names = hits.take(6).map((x) => x.name).join('、');
          return OpResult.fail('「$ref」匹配到多个文件：$names。用完整文件名或 id 指定一个。');
        }

        final target = hits.first;
        try {
          final next = await store.update(
            target,
            name: rename.isEmpty ? null : rename,
            content: content,
            append: append,
          );
          return OpResult.ok(
            rename.isEmpty
                ? '已${append ? '追加' : '更新'}：${next.name}（${next.sizeText}），'
                      '没有新建副本。'
                : '已${append ? '追加' : '更新'}并改名为：${next.name}'
                      '（${next.sizeText}）。',
            data: {
              'id': next.id,
              'name': next.name,
              'bytes': next.bytes,
              'path': next.path,
            },
          );
        } on ArtifactTooLarge {
          return OpResult.fail(
            '这个文件会超过 ${ArtifactStore.maxBytes ~/ (1024 * 1024)}MB，没有再写。'
            '拆成几个文件，或者先删掉不要的部分。',
          );
        } catch (e) {
          return OpResult.fail('修改失败：$e');
        }
      },
    ),
  ];

  /// 工具结果里的时间：只给人看个大概，「12月3日 21:04」。
  static String _timeText(int ms) {
    if (ms <= 0) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final hm =
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return hm;
    }
    return '${t.month}月${t.day}日 $hm';
  }
}
