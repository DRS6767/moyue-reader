/// 「AI 记忆」文档的纯逻辑层：分区解析、去重追加、体积裁剪。
///
/// 【设计原则】记忆必须**人能读、人能改**。所以它不是一段藏在变量里的黑盒，
/// 而是一份 Markdown —— 用户点进「AI 产物 → AI 记忆.md」就能直接看到、直接改，
/// 改完下一次对话模型读到的就是他改过的版本。
///
/// 这里只做字符串运算，不碰文件、不碰 Flutter：文件读写交给
/// [AgentMemory]，这样分区合并这类容易出错的规则可以独立单测。
library;

import 'dart:convert' show LineSplitter;

/// 记忆文档里固定的几个分区。顺序即渲染顺序。
///
/// 固定分区而不是让模型自由发挥，是因为「下次 AI 一进来就能扫到关键信息」
/// 依赖结构稳定：模型往「用户习惯」里塞一句、往「资源站」里塞一句，读的时候
/// 按标题定位，不会被一段散乱的自由文本淹没。
class MemorySections {
  static const habits = '用户习惯';
  static const resources = '资源站与入口';
  static const books = '抓过的书';
  static const notes = '其他备注';

  static const all = <String>[habits, resources, books, notes];
}

/// 空文档的骨架（带标题与说明，用户点进去就知道能改什么）。
String emptyMemoryDoc() {
  final sb = StringBuffer()
    ..writeln('# AI 记忆')
    ..writeln()
    ..writeln('> 这份文件是你的 AI 助手的长期记忆。它会往下面几个分区里记东西，')
    ..writeln('> 你也可以直接在这里改、删、加 —— 下一次对话它就照这份内容办事。')
    ..writeln('> 关掉「AI 记忆」开关后，它不会再读写这里（内容仍然保留）。')
    ..writeln();
  for (final s in MemorySections.all) {
    sb
      ..writeln('## $s')
      ..writeln();
  }
  return sb.toString();
}

/// 一行记忆的归一化：去首尾空白、压掉多余空格、去掉列表前缀与句末标点。
///
/// 用来判重：`- 用户喜欢黑暗向` 与 `用户喜欢黑暗向。` 应视为同一条，
/// 否则模型每次总结都追加一句几乎一样的话，记忆很快就成了复读机。
final RegExp _kBulletPrefixRe = RegExp(r'^[-*+•]\s*');
final RegExp _kOrderedPrefixRe = RegExp(r'^\d+[.、)]\s*');
final RegExp _kWsRunRe = RegExp(r'\s+');
final RegExp _kTrailingPunctRe = RegExp(r'[。.！!；;，,、\s]+$');
final RegExp _kSectionHeadRe = RegExp(r'^##\s+(.+?)\s*$');
final RegExp _kBookTitleRe = RegExp(r'《([^》]{1,40})》');
final RegExp _kBlankRunsRe = RegExp(r'\n{3,}');

String normalizeMemoryLine(String raw) {
  var s = raw.trim();
  s = s.replaceFirst(_kBulletPrefixRe, ''); // 列表前缀
  s = s.replaceFirst(_kOrderedPrefixRe, ''); // 有序列表前缀
  s = s.replaceAll(_kWsRunRe, ' ');
  s = s.replaceFirst(_kTrailingPunctRe, '');
  return s.toLowerCase();
}

/// 把 Markdown 拆成「标题 → 若干行」。返回保持出现顺序的有序表。
///
/// 只认 `## ` 二级标题作为分区（一级标题是文档名 `# AI 记忆`）。标题前的
/// 内容、以及不属于任何分区的行，归到 `''` 这个虚拟分区里，序列化时原样
/// 放回，保证用户手写的内容不会被吞掉。
({List<String> order, Map<String, List<String>> body}) parseMemoryDoc(
  String text,
) {
  final order = <String>[];
  final body = <String, List<String>>{};
  final preamble = <String>[];
  String? cur;
  for (final line in const LineSplitter().convert(text)) {
    final m = _kSectionHeadRe.firstMatch(line);
    if (m != null) {
      cur = m.group(1)!.trim();
      if (!body.containsKey(cur)) {
        body[cur] = <String>[];
        order.add(cur);
      }
      continue;
    }
    if (cur == null) {
      preamble.add(line);
    } else {
      body[cur]!.add(line);
    }
  }
  body[''] = preamble;
  return (order: order, body: body);
}

/// 往指定分区追加一行（已存在则跳过）。返回新全文。
///
/// - 分区不存在就按 [MemorySections.all] 的位置新建；
/// - 判重用 [normalizeMemoryLine]；
/// - 行本身写成 `- xxx` 的列表项；
/// - 空行不影响结构。
String appendMemoryLine(String text, String section, String line) {
  final item = line.trim();
  if (item.isEmpty) return text;
  final doc = parseMemoryDoc(text);
  final key = normalizeMemoryLine(item);

  final existing = doc.body[section] ?? const <String>[];
  for (final l in existing) {
    if (normalizeMemoryLine(l) == key) return text; // 已有同样内容，不重复记
  }

  // 分区不存在：新建，并补齐中间缺失的固定分区，保持顺序整齐。
  if (!doc.body.containsKey(section)) {
    doc.body[section] = <String>[];
    // 插到「正确位置」：固定分区按 all 顺序；自定义分区排最后。
    final target = MemorySections.all.indexOf(section);
    if (target >= 0) {
      var insertAt = doc.order.length;
      for (var i = 0; i < doc.order.length; i++) {
        final p = MemorySections.all.indexOf(doc.order[i]);
        if (p > target) {
          insertAt = i;
          break;
        }
      }
      doc.order.insert(insertAt, section);
    } else {
      doc.order.add(section);
    }
  }

  // 找到分区最后一行非空位置，插在它后面；分区是空的就紧跟标题。
  final lines = doc.body[section]!;
  var lastNonEmpty = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim().isNotEmpty) lastNonEmpty = i;
  }
  final entry = '- $item';
  if (lastNonEmpty < 0) {
    // 空分区：去掉开头的空行，直接顶到标题下。
    lines
      ..clear()
      ..add(entry)
      ..add('');
  } else {
    lines.insert(lastNonEmpty + 1, entry);
  }

  return _serialize(doc);
}

/// 从一行记忆里取出《书名号》里的书名，没有则返回空串。
///
/// 「抓过的书」用「《书名》」标识一本实体，重复抓取时靠它判同一本书并覆盖旧进度。
String bookTitleOf(String line) {
  final m = _kBookTitleRe.firstMatch(line);
  return m == null ? '' : m.group(1)!.trim();
}

/// 「同一本书」判据：两行都能取到书名且相同 → 视为同一实体。
///
/// 取不到书名的（用户手写的自由条目）一律不认作同实体，避免误删无关笔记。
bool sameBookEntity(String oldLine, String newLine) {
  final a = bookTitleOf(oldLine);
  final b = bookTitleOf(newLine);
  return a.isNotEmpty && a == b;
}

String removeMemoryLines(String text, String section, String query) {
  final q = normalizeMemoryLine(query);
  if (q.isEmpty) return text;
  final doc = parseMemoryDoc(text);
  final lines = doc.body[section];
  if (lines == null) return text;
  final before = lines.length;
  lines.removeWhere(
    (l) => l.trim().isNotEmpty && normalizeMemoryLine(l).contains(q),
  );
  if (lines.length == before) return text;
  return _serialize(doc);
}

/// 往某分区「覆盖式」写一条：先删掉所有能与 [line] 归为同一实体的旧行，
/// 再插入新行；内容没变（连格式归一化后都一样）就原样返回。
///
/// 【为什么需要 upsert，而不是 append】
/// 「抓过的书」这类记忆的**实体是书**，进度是它的属性。同一本书抓第 2 次、
/// 第 3 次时进度会变（50/800 → 120/800 → 800/800 全），如果只 append，
/// 判重（整行归一化相等）拦不住，记忆里会攒出好几条互相矛盾的旧进度，用户
/// 点开一看就是一团乱。这里用 [sameEntity] 把「同一本书的两条」认出来，
/// 保留最新那条、丢掉旧的。
///
/// [sameEntity] 判「旧行与新行是不是同一个实体」。为空则退化成 append 的去重
/// 语义（归一化相等才算同一条）。
String upsertMemoryLine(
  String text,
  String section,
  String line, {
  bool Function(String oldLine, String newLine)? sameEntity,
}) {
  final item = line.trim();
  if (item.isEmpty) return text;
  final doc = parseMemoryDoc(text);
  final key = normalizeMemoryLine(item);

  // 分区不存在：和 append 一样，按固定顺序补建。
  if (!doc.body.containsKey(section)) {
    return appendMemoryLine(text, section, item);
  }

  final lines = doc.body[section]!;
  final entry = '- $item';
  final pred = sameEntity ?? ((a, b) => normalizeMemoryLine(a) == key);
  var replacedIndex = -1;
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.trim().isEmpty) continue;
    if (normalizeMemoryLine(l) == key) {
      // 已经有一模一样的一行：不用再插。
      return text;
    }
    if (pred(l, item)) {
      if (replacedIndex < 0) {
        // 第一条命中的位置就地替换成最新内容，其余命中的删掉。
        replacedIndex = i;
      } else {
        lines.removeAt(i);
        i--;
      }
    }
  }
  if (replacedIndex >= 0) {
    lines[replacedIndex] = entry;
    return _serialize(doc);
  }
  // 没有旧实体：走普通追加（含插入位置计算）。
  return appendMemoryLine(text, section, item);
}

String _serialize(({List<String> order, Map<String, List<String>> body}) doc) {
  final sb = StringBuffer();
  // 前言（文档名 + 说明）原样放回。
  for (final l in doc.body[''] ?? const <String>[]) {
    sb.writeln(l);
  }
  var firstSection = true;
  for (final section in doc.order) {
    // 保证每个分区标题前有且仅有一个空行（第一个分区除外）。
    var out = sb.toString();
    while (out.endsWith('\n\n\n')) {
      out = out.substring(0, out.length - 1);
    }
    if (!firstSection && !out.endsWith('\n\n')) {
      if (!out.endsWith('\n')) out = '$out\n';
      out = '$out\n';
    }
    sb
      ..clear()
      ..write(out)
      ..writeln('## $section')
      ..writeln();
    // 去掉分区内开头与结尾多余的空行，中间保留。
    final lines = (doc.body[section] ?? const <String>[]).toList();
    while (lines.isNotEmpty && lines.first.trim().isEmpty) {
      lines.removeAt(0);
    }
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    for (final l in lines) {
      sb.writeln(l);
    }
    firstSection = false;
  }
  var s = sb.toString().replaceAll(_kBlankRunsRe, '\n\n');
  if (!s.endsWith('\n')) s = '$s\n';
  return s;
}

/// 注入系统提示前裁剪：只保留前 [maxChars] 个字，超出部分截断并提示。
///
/// 【为什么要裁】记忆是用户放任长的，而它每一轮都要塞进 system prompt。
/// 一份几万字的记忆会把上下文预算吃光，反而害了正常对话。裁剪优先级：
/// 分区靠前的先保住（用户习惯 > 资源站 > 抓过的书 > 备注），这里简单地按
/// 顺序截断即可 —— 因为 [emptyMemoryDoc] 的骨架就是按这个优先级排的。
///
/// 【v1.26.62】不再切在**半行中间**：直接 `substring(0, maxChars)` 会把一条
/// 记忆砍成「用户偏好黑暗向、无女…」，模型读到的就是半句话，比不注入还糟。
/// 改成退回到最后一个换行（只在退得不多时退，否则宁可硬切），保证留下的是
/// 完整的条目。分区标题都排在前面，所以它们天然优先保住。
String clipMemoryForPrompt(String text, {int maxChars = 2400}) {
  final t = text.trim();
  if (t.length <= maxChars) return t;
  var cut = t.substring(0, maxChars);
  final nl = cut.lastIndexOf('\n');
  // 只有「退到换行」不会砍掉太多内容（不超过 20%）时才退，否则硬切。
  if (nl > 0 && nl >= (maxChars * 0.8).floor()) {
    cut = cut.substring(0, nl);
  }
  return '$cut\n…（记忆过长已截断，完整内容见 AI 产物 → AI 记忆.md，可自行删减）';
}

/// 判断一份记忆是否「基本为空」（只有骨架、没有任何条目）。
///
/// 空记忆不值得每轮注入一大段标题和说明。
bool memoryIsEmpty(String text) {
  final doc = parseMemoryDoc(text);
  for (final s in MemorySections.all) {
    for (final l in doc.body[s] ?? const <String>[]) {
      if (normalizeMemoryLine(l).isNotEmpty) return false;
    }
  }
  // 自定义分区里有内容也算非空
  for (final s in doc.order) {
    if (MemorySections.all.contains(s)) continue;
    for (final l in doc.body[s] ?? const <String>[]) {
      if (normalizeMemoryLine(l).isNotEmpty) return false;
    }
  }
  return true;
}
