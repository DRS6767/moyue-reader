/// AI 记忆的存储层：把记忆文档作为一份**特殊的 AI 产物**落盘。
///
/// 【为什么要复用 AI 产物，而不是另存一个 json】
/// 用户的原话是「整理成 md 文件放到 AI 产物里面，用户可点进去修改整理」。
/// 那就必须是一份**真的、可编辑的 .md 文件**，出现在「AI 产物」列表里，
/// 点进去能读、能改、能分享。所以它就是一个 [Artifact]，只是名字固定为
/// [memName]，[ArtifactStore] 保证同名只有一个 —— 每次总结都是 `update`
/// 原地改，不会攒出一堆「AI 记忆(2).md」「AI 记忆(3).md」。
///
/// 这份文件之外没有任何隐藏状态：删掉它、或用户把它改空，记忆就没了。
/// 用户关掉开关后我们不再读写它，但文件仍在，随时能再打开。
library;

import 'artifact_store.dart';
import 'memory_doc.dart';

class AgentMemory {
  AgentMemory._();
  static final AgentMemory instance = AgentMemory._();

  /// 产物里用的固定文件名。带扩展名是因为它真的是一份 md 文件。
  static const String memName = 'AI 记忆.md';

  /// 产物分类：和普通问答整理一样归 `chat`，不混进写作章节。
  static const String memKind = 'chat';

  /// 读当前记忆全文。文件不存在时返回空串（调用方按「没有记忆」处理）。
  Future<String> read() async {
    final store = ArtifactStore.instance;
    await store.load();
    final hits = store.match(memName);
    if (hits.isEmpty) return '';
    return store.read(hits.first);
  }

  /// 记忆文件对应的产物（没有则 null）。UI 用它决定是否置顶、能否预览。
  Future<Artifact?> existing() async {
    final store = ArtifactStore.instance;
    await store.load();
    final hits = store.match(memName);
    return hits.isEmpty ? null : hits.first;
  }

  /// 整体覆盖写入（用户手改后保存 / 首次创建骨架）。
  Future<Artifact> writeAll(String text) async {
    final store = ArtifactStore.instance;
    await store.load();
    final hits = store.match(memName);
    final body = text.trim().isEmpty ? emptyMemoryDoc() : text;
    if (hits.isNotEmpty) {
      return store.update(hits.first, content: body);
    }
    return store.save(name: memName, content: body, kind: memKind);
  }

  /// 追加一条记忆到某分区（自动去重）。返回是否真的写进去了。
  ///
  /// 记忆文件还不存在时，先建骨架再写。
  Future<bool> remember(String section, String line) async {
    final cur = await read();
    final base = cur.trim().isEmpty ? emptyMemoryDoc() : cur;
    final next = appendMemoryLine(base, section, line);
    if (next == cur) return false; // 内容已存在，没变化
    await writeAll(next);
    return true;
  }

  /// 覆盖式写「抓过的书」：同一本书（按《书名》判）只保留最新一条进度。
  ///
  /// 【为什么不用 remember】重抓同一本书时进度会变，`remember` 的整行判重拦
  /// 不住，会攒出一堆旧进度。这里用书名做实体键，覆盖旧的。返回是否写入。
  Future<bool> rememberBook(String line) async {
    final cur = await read();
    final base = cur.trim().isEmpty ? emptyMemoryDoc() : cur;
    final next = upsertMemoryLine(
      base,
      MemorySections.books,
      line,
      sameEntity: sameBookEntity,
    );
    if (next == cur) return false;
    await writeAll(next);
    return true;
  }

  /// 覆盖式写「资源站与入口」：同一个 host 只保留最新一条（避免每次抓书都
  /// 给同一个站追加一行几乎一样的描述）。
  Future<bool> rememberSourceHost(String line, String host) async {
    final h = host.trim();
    if (h.isEmpty) return false;
    final cur = await read();
    final base = cur.trim().isEmpty ? emptyMemoryDoc() : cur;
    final next = upsertMemoryLine(
      base,
      MemorySections.resources,
      line,
      sameEntity: (oldLine, _) => oldLine.contains(h),
    );
    if (next == cur) return false;
    await writeAll(next);
    return true;
  }

  /// 从某分区删掉匹配的行。返回删掉几条。
  Future<int> forget(String section, String query) async {
    final cur = await read();
    if (cur.trim().isEmpty) return 0;
    final next = removeMemoryLines(cur, section, query);
    if (next == cur) return 0;
    // 统计删了几行（对比分区行数）
    final before = (parseMemoryDoc(cur).body[section] ?? const []).length;
    final after = (parseMemoryDoc(next).body[section] ?? const []).length;
    await writeAll(next);
    return before - after;
  }

  /// 系统提示用：返回可注入的记忆摘要；空记忆返回空串（不注入）。
  Future<String> promptBlock({int maxChars = 2400}) async {
    final t = await read();
    if (t.trim().isEmpty || memoryIsEmpty(t)) return '';
    return clipMemoryForPrompt(t, maxChars: maxChars);
  }
}
