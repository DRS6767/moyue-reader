/// 写作模块 · 存储层（真落盘，`files/writing/<workId>/`）
///
/// 目录结构：
/// ```
/// files/writing/<workId>/work.json          作品元信息
/// files/writing/<workId>/<chapterId>.json   一章一个文件
/// files/writing/<workId>/characters.json    人物卡（一本书一个文件）
/// ```
///
/// 【为什么一章一个文件】写第 20 章不该重写前 19 章：整本一个 json 的话，
/// 一本 200 章、每章 3000 字就是 60 万字的字符串，每次保存都要重新编码
/// 一大坨 JSON，关机被杀的窗口也变长。
///
/// 【为什么每条写都走 atomicWriteString】见 `lib/core/atomic_io.dart`：
/// 裸 `writeAsString` 写到一半被杀 = 半份 JSON = 整章打不开。这里一条
/// `writeAsString` 都不直接用。
///
/// 【乐观锁】`updateChapter(ch, baseRevision: r)` 里 r 与盘上版本不一致就抛
/// [StaleRevisionException]。这条专门对付「AI 读了一章、想了 40 秒、期间用户
/// 自己改了两句，AI 再把整章覆盖回去」—— 静默覆盖是最难查的那类丢稿。
library;

import '../core/recent_deletes.dart';
import 'dart:convert';
import 'dart:io';

import '../core/atomic_io.dart';
import '../core/native.dart' show Native;
import 'models.dart';

final RegExp _kPathSepRe = RegExp(r'[/\\]');

/// 版本冲突。
class StaleRevisionException implements Exception {
  StaleRevisionException(
    this.what, {
    required this.expected,
    required this.actual,
  });

  /// 哪个对象冲突（给模型/用户看的一句话）。
  final String what;

  /// 调用方手上的版本。
  final int expected;

  /// 盘上的版本。
  final int actual;

  @override
  String toString() =>
      'stale_revision: $what 已被改过（你手上的版本 $expected，现在是 $actual），请重读后再改。';
}

/// 写作数据仓库。
class WritingStore {
  WritingStore({Directory? root}) : _rootOverride = root;

  /// 测试用：直接给根目录，绕开 `Native.filesDir()`。
  final Directory? _rootOverride;

  Directory? _root;
  bool _loaded = false;

  final List<Work> _works = <Work>[];

  /// workId → (chapterId → Chapter)
  final Map<String, List<Chapter>> _chapters = <String, List<Chapter>>{};

  /// workId → 人物卡
  final Map<String, List<WritingCharacter>> _characters =
      <String, List<WritingCharacter>>{};

  List<Work> get works => List.unmodifiable(_works);
  bool get loaded => _loaded;

  /// 根目录（`<files>/writing`）。
  Future<Directory> rootDir() async {
    if (_root != null) return _root!;
    final override = _rootOverride;
    if (override != null) {
      if (!await override.exists()) await override.create(recursive: true);
      return _root = override;
    }
    final base = Directory('${await _filesDir()}/writing');
    if (!await base.exists()) await base.create(recursive: true);
    return _root = base;
  }

  // 只有 Android 上有 `moyue/native` 通道；桌面测试里退回临时目录。
  Future<String> _filesDir() async {
    try {
      // `Native.filesDir()` 在桌面会退回 systemTemp，所以这里极轻。
      return await Native.filesDir();
    } catch (_) {
      return Directory.systemTemp.path;
    }
  }

  Future<Directory> _workDir(String workId) async {
    final root = await rootDir();
    final d = Directory('${root.path}/$workId');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  File _workFile(Directory d) => File('${d.path}/work.json');
  File _chapterFile(Directory d, String chapterId) =>
      File('${d.path}/$chapterId.json');
  File _charFile(Directory d) => File('${d.path}/characters.json');

  // ---------------------------------------------------------------------------
  // 读
  // ---------------------------------------------------------------------------

  /// 从盘上重新读一遍（幂等；测试里用来模拟「杀掉进程后重启」）。
  Future<void> loadAll() async {
    _works.clear();
    _chapters.clear();
    _characters.clear();
    _loaded = false;

    final root = await rootDir();
    List<FileSystemEntity> entries;
    try {
      entries = await root.list().toList();
    } catch (_) {
      entries = const <FileSystemEntity>[];
    }
    for (final e in entries) {
      if (e is! Directory) continue;
      final workId = e.path.split(_kPathSepRe).last;
      final wf = _workFile(e);
      if (!await wf.exists()) continue;
      Work? w;
      try {
        final j = jsonDecode(await wf.readAsString());
        if (j is Map) w = Work.fromJson(Map<String, dynamic>.from(j));
      } catch (_) {}
      if (w == null || w.id.isEmpty) continue;
      _works.add(w);
      _chapters[workId] = await _readChapters(e, workId);
      _characters[workId] = await _readCharacters(e);
    }
    _works.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _loaded = true;
  }

  Future<List<Chapter>> _readChapters(Directory dir, String workId) async {
    final out = <Chapter>[];
    try {
      await for (final f in dir.list()) {
        if (f is! File) continue;
        final name = f.path.split(_kPathSepRe).last;
        if (!name.endsWith('.json')) continue;
        if (name == 'work.json' || name == 'characters.json') continue;
        try {
          final j = jsonDecode(await f.readAsString());
          if (j is! Map) continue;
          final c = Chapter.fromJson(Map<String, dynamic>.from(j));
          if (c.id.isEmpty) continue;
          // 章文件里的 work_id 缺了就补上（手改 / 迁移过的老文件）。
          final fixed = c.workId.isEmpty ? _withWorkId(c, workId) : c;
          out.add(fixed);
        } catch (_) {
          // 单个章文件坏了不该让整本书打不开。
        }
      }
    } catch (_) {}
    out.sort((a, b) => a.order.compareTo(b.order));
    return out;
  }

  Chapter _withWorkId(Chapter c, String workId) => Chapter(
    id: c.id,
    workId: workId,
    title: c.title,
    order: c.order,
    body: c.body,
    card: c.card,
    characterState: c.characterState,
    handoff: c.handoff,
    wordCountRequirement: c.wordCountRequirement,
    revision: c.revision,
    updatedAt: c.updatedAt,
  );

  Future<List<WritingCharacter>> _readCharacters(Directory dir) async {
    final f = _charFile(dir);
    if (!await f.exists()) return <WritingCharacter>[];
    try {
      final j = jsonDecode(await f.readAsString());
      if (j is! List) return <WritingCharacter>[];
      return [
        for (final e in j)
          if (e is Map) WritingCharacter.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (_) {
      return <WritingCharacter>[];
    }
  }

  /// 全部作品（最近更新的在前）。
  List<Work> listWorks() => _works;

  Work? work(String id) {
    for (final w in _works) {
      if (w.id == id) return w;
    }
    return null;
  }

  /// 按书名找（工具里模型常给书名而不是 id）。先精确、再包含。
  Work? findWork(String key) {
    final k = key.trim();
    if (k.isEmpty) return null;
    for (final w in _works) {
      if (w.id == k) return w;
    }
    for (final w in _works) {
      if (w.title == k) return w;
    }
    final lower = k.toLowerCase();
    for (final w in _works) {
      if (w.title.toLowerCase().contains(lower)) return w;
    }
    return null;
  }

  /// 某作品的章节，按 `order` 排好。
  List<Chapter> chapters(String workId) =>
      List.unmodifiable(_chapters[workId] ?? const <Chapter>[]);

  Chapter? chapter(String workId, String chapterId) {
    for (final c in _chapters[workId] ?? const <Chapter>[]) {
      if (c.id == chapterId) return c;
    }
    return null;
  }

  /// 按章序号（1 起）或章名片段找章。
  Chapter? findChapter(String workId, String key) {
    final list = _chapters[workId] ?? const <Chapter>[];
    if (list.isEmpty) return null;
    final k = key.trim();
    if (k.isEmpty) return null;
    // 1) 章 id
    for (final c in list) {
      if (c.id == k) return c;
    }
    // 2) 纯数字 = 章序（1 起）；超出范围就夹到最近的一章，别让模型卡死。
    final asInt = int.tryParse(k);
    if (asInt != null) {
      final i = (asInt - 1).clamp(0, list.length - 1);
      return list[i];
    }
    // 3) 章名精确
    for (final c in list) {
      if (c.title == k) return c;
    }
    // 4) 章名包含
    for (final c in list) {
      if (c.title.contains(k)) return c;
    }
    return null;
  }

  /// 某作品的人物卡。
  List<WritingCharacter> characters(String workId) =>
      List.unmodifiable(_characters[workId] ?? const <WritingCharacter>[]);

  // ---------------------------------------------------------------------------
  // 写
  // ---------------------------------------------------------------------------

  /// 新建作品。id 缺省自动生成。
  Future<Work> createWork({
    String? id,
    required String title,
    String genre = '',
    WorkType type = WorkType.long,
    int plannedChapterCount = 0,
    String synopsis = '',
    String worldContext = '',
  }) async {
    final w = Work(
      id: id ?? newId('w'),
      title: title.trim().isEmpty ? '未命名' : title.trim(),
      genre: genre.trim(),
      type: type,
      plannedChapterCount: plannedChapterCount < 0 ? 0 : plannedChapterCount,
      synopsis: synopsis,
      worldContext: worldContext,
    );
    _works.insert(0, w);
    _chapters[w.id] = <Chapter>[];
    await _saveWork(w);
    return w;
  }

  /// 改作品元信息（整对象覆盖；版本不对就以盘上为准 +1 后覆盖）。
  ///
  /// 作品的并发冲突比章节少得多（页面只有一个入口），
  /// 但**章节**的冲突必须挡，见 [updateChapter]。
  Future<Work> updateWork(Work w) async {
    w.bumpRevision();
    final idx = _works.indexWhere((e) => e.id == w.id);
    if (idx < 0) {
      _works.insert(0, w);
    } else {
      _works[idx] = w;
    }
    await _saveWork(w);
    return w;
  }

  Future<void> _saveWork(Work w) async {
    final d = await _workDir(w.id);
    await atomicWriteString(
      _workFile(d),
      const JsonEncoder.withIndent('  ').convert(w.toJson()),
    );
  }

  /// 删作品（连同目录里所有章节）。返回是否删掉了。
  Future<bool> deleteWork(String workId) async {
    if (!_works.any((w) => w.id == workId)) return false;
    try {
      final root = await rootDir();
      final d = Directory('${root.path}/$workId');
      final count = await RecentDeletes.instance.stage('作品和全部章节', [d],
          afterRestore: loadAll);
      if (count == 0) return false;
      _works.removeWhere((w) => w.id == workId);
      _chapters.remove(workId);
      _characters.remove(workId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 新建章节。
  ///
  /// [afterOrder] 给了就插到那一章后面（其后各章的 order 依次 +1），
  /// 不给就追加到末尾。
  Future<Chapter> createChapter(
    String workId,
    String title, {
    int? afterOrder,
    String body = '',
    String card = '',
    int wordCountRequirement = 0,
  }) async {
    final list = _chapters[workId] ??= <Chapter>[];
    final insertAt = _insertIndex(list, afterOrder);
    final c = Chapter(
      id: newId('c'),
      workId: workId,
      title: title.trim().isEmpty ? '第 ${insertAt + 1} 章' : title.trim(),
      order: insertAt,
      body: body,
      card: card,
      wordCountRequirement: wordCountRequirement,
    );
    // 插在中间：后面各章往后挪一位。
    for (var i = insertAt; i < list.length; i++) {
      list[i].order += 1;
    }
    list.insert(insertAt, c);
    // 挪动过的章要落盘（否则重启后 order 回到旧值、两章抢同一个序）。
    for (var i = insertAt + 1; i < list.length; i++) {
      await _saveChapter(list[i]);
    }
    await _saveChapter(c);
    return c;
  }

  int _insertIndex(List<Chapter> list, int? afterOrder) {
    if (afterOrder == null) return list.length;
    var idx = -1;
    for (var i = 0; i < list.length; i++) {
      if (list[i].order == afterOrder) {
        idx = i;
        break;
      }
    }
    return idx < 0 ? list.length : idx + 1;
  }

  /// 保存一章。
  ///
  /// [baseRevision] 非空且与盘上版本不符 → 抛 [StaleRevisionException]，**不写盘**。
  Future<Chapter> updateChapter(Chapter ch, {int? baseRevision}) async {
    final list = _chapters[ch.workId] ??= <Chapter>[];
    final idx = list.indexWhere((e) => e.id == ch.id);
    final disk = idx >= 0 ? list[idx] : null;
    if (baseRevision != null && disk != null && disk.revision != baseRevision) {
      throw StaleRevisionException(
        '《${work(ch.workId)?.title ?? ch.workId}》· ${disk.title}',
        expected: baseRevision,
        actual: disk.revision,
      );
    }
    ch.bumpRevision();
    if (idx < 0) {
      list.add(ch);
    } else {
      list[idx] = ch;
    }
    list.sort((a, b) => a.order.compareTo(b.order));
    await _saveChapter(ch);
    // 作品「最近更新」要跟着动，作品列表的排序才对。
    final w = work(ch.workId);
    if (w != null) {
      w.updatedAt = DateTime.now();
      await _saveWork(w);
    }
    return ch;
  }

  Future<void> _saveChapter(Chapter c) async {
    final d = await _workDir(c.workId);
    await atomicWriteString(
      _chapterFile(d, c.id),
      const JsonEncoder.withIndent('  ').convert(c.toJson()),
    );
  }

  /// 删一章。后面的章序自动前移。
  Future<bool> deleteChapter(String workId, String chapterId) async {
    final list = _chapters[workId];
    if (list == null) return false;
    final idx = list.indexWhere((c) => c.id == chapterId);
    if (idx < 0) return false;
    final removed = list.removeAt(idx);
    RecentDeletes.instance.record('作品章节', () async {
      final chapters = _chapters[workId];
      if (chapters == null) throw StateError('请先恢复作品');
      final at = idx.clamp(0, chapters.length);
      if (!chapters.any((c) => c.id == removed.id)) chapters.insert(at, removed);
      for (var i = at; i < chapters.length; i++) {
        chapters[i].order = removed.order + i - at;
        await _saveChapter(chapters[i]);
      }
    });
    for (var i = idx; i < list.length; i++) {
      list[i].order -= 1;
      await _saveChapter(list[i]);
    }
    try {
      final d = await _workDir(workId);
      final f = _chapterFile(d, chapterId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    // 万一 removed 没在盘上，也没别的要做的了。
    if (removed.id.isEmpty) return true;
    return true;
  }

  /// 按给定 id 顺序重排章序（顺序表里没提到的章排在后面、保持原相对次序）。
  Future<List<Chapter>> reorderChapters(
    String workId,
    List<String> orderedIds,
  ) async {
    final list = _chapters[workId];
    if (list == null) return const <Chapter>[];
    final byId = {for (final c in list) c.id: c};
    final next = <Chapter>[];
    for (final id in orderedIds) {
      final c = byId.remove(id);
      if (c != null) next.add(c);
    }
    // 没提到的按原顺序补在后面。
    for (final c in list) {
      if (byId.containsKey(c.id)) next.add(c);
    }
    for (var i = 0; i < next.length; i++) {
      if (next[i].order != i) {
        next[i].order = i;
        await _saveChapter(next[i]);
      }
    }
    _chapters[workId] = next;
    return List.unmodifiable(next);
  }

  /// 整本替换人物卡（一本书一个文件，不分章）。
  Future<void> saveCharacters(
    String workId,
    List<WritingCharacter> items,
  ) async {
    _characters[workId] = List<WritingCharacter>.from(items);
    final d = await _workDir(workId);
    await atomicWriteString(
      _charFile(d),
      const JsonEncoder.withIndent('  ')
          .convert([for (final c in items) c.toJson()]),
    );
  }

  /// 测试用：清内存态（像刚启动）。
  void resetMemoryForTest() {
    _works.clear();
    _chapters.clear();
    _characters.clear();
    _loaded = false;
  }
}

/// 生成 id：`前缀_时间戳36_随机`。不引依赖，够本地唯一。
String newId(String prefix) {
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final r = (DateTime.now().microsecond & 0xffffff).toRadixString(36);
  return '${prefix}_${t}_$r';
}

/// 全局唯一的那一个仓库（App 运行时 / AI 工具都用它）。
///
/// 测试里别用它 —— 它落 `files/writing/`，测试自己 `WritingStore(root: 临时目录)`。
final WritingStore writingStore = WritingStore();

/// 幂等载入：AI 工具每条都可能先调它，不用管有没有载过。
Future<WritingStore> ensureWritingStore() async {
  if (!writingStore.loaded) await writingStore.loadAll();
  return writingStore;
}
