/// AI 产物：模型生成的文件（Markdown / TXT / CSV …）。
///
/// 【用户口径 · v1.26.18】
/// 「加一个 AI 产物的选项，点进去可以看到 AI 生成的文件；和小说写作点进去可以
/// 看到 AI 生成的章节等；AI 也可以生成 md 文件等。」
///
/// 落盘：`<files>/assistant/artifacts/<id>__<安全文件名>`，索引 `index.json`。
/// 用真实文件而不是把内容塞进 json：用户能直接分享 / 导出 / 用别的 app 打开，
/// 索引只记元信息。
library;

import '../../core/recent_deletes.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/native.dart';

/// 一条产物。
class Artifact {
  final String id;

  /// 文件名（含扩展名），如 `第1章 落雪.md`。
  final String name;

  /// 绝对路径。
  final String path;

  /// 分类：`chat`（问答里生成）/ `writing`（小说写作章节）/ `note`。
  final String kind;

  /// 生成时间（毫秒）。
  final int at;

  final int bytes;

  const Artifact({
    required this.id,
    required this.name,
    required this.path,
    required this.kind,
    required this.at,
    required this.bytes,
  });

  /// 给人看的类型：`md` / `txt` / 其它扩展名。
  String get ext {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  String get sizeText {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'path': path,
    'kind': kind,
    'at': at,
    'bytes': bytes,
  };

  factory Artifact.fromJson(Map<String, dynamic> j) => Artifact(
    id: j['id']?.toString() ?? '',
    name: j['name']?.toString() ?? '',
    path: j['path']?.toString() ?? '',
    kind: j['kind']?.toString() ?? 'chat',
    at: (j['at'] as num?)?.toInt() ?? 0,
    bytes: (j['bytes'] as num?)?.toInt() ?? 0,
  );
}

/// 单个产物超过 [ArtifactStore.maxBytes]。
class ArtifactTooLarge implements Exception {
  const ArtifactTooLarge();
  @override
  String toString() =>
      '文件超过 ${ArtifactStore.maxBytes ~/ (1024 * 1024)}MB，没有再写下去';
}

class ArtifactStore extends ChangeNotifier {
  ArtifactStore._();
  static final ArtifactStore instance = ArtifactStore._();

  final List<Artifact> _items = <Artifact>[];
  Directory? _dir;
  File? _index;
  bool _loaded = false;

  /// 新的在前。
  List<Artifact> get items => List.unmodifiable(_items);
  bool get loaded => _loaded;

  List<Artifact> ofKind(String kind) =>
      _items.where((a) => a.kind == kind).toList(growable: false);

  /// 正在读盘的 Future。
  ///
  /// 两个页面同一帧打开时都会调 `load()`：没有这道闸，两边都会走到
  /// `_items.add(...)`，列表里每个文件出现两次（删一个还剩一个点不开的鬼影）。
  Future<void>? _loading;

  Future<void> load() async {
    if (_loaded) return;
    final pending = _loading;
    if (pending != null) return pending;
    final f = _loading = _loadFromDisk();
    try {
      await f;
    } finally {
      _loading = null;
    }
  }

  Future<void> _loadFromDisk() async {
    // 测试里 `useDirForTest` 先给了目录，就不要再问原生要（桌面没有那个通道）。
    final root =
        _dir ?? Directory('${await Native.filesDir()}/assistant/artifacts');
    if (!await root.exists()) await root.create(recursive: true);
    _dir = root;
    _index = File('${root.path}/index.json');
    try {
      if (await _index!.exists()) {
        final j = jsonDecode(await _index!.readAsString());
        if (j is List) {
          for (final e in j) {
            if (e is Map) {
              final a = Artifact.fromJson(e.cast<String, dynamic>());
              // 文件被外部删掉了就别再列出来（点进去只会报错）
              if (a.id.isNotEmpty && File(a.path).existsSync()) _items.add(a);
            }
          }
        }
      }
    } catch (_) {}
    _items.sort((a, b) => b.at.compareTo(a.at));
    _loaded = true;
    // 上一次写到一半被杀掉会留下 `.tmp`：它不在索引里，谁也点不到，
    // 但会一直占着空间。读盘时顺手清掉。
    try {
      for (final e in root.listSync()) {
        if (e is File && e.path.endsWith('.tmp')) {
          await e.delete();
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  /// 单个文件的上限：模型 append 失控时会一直长，8MB 够放几十万字。
  ///
  /// 卡在这里而不是卡在磁盘满：写满用户存储是最恶劣的一种失败，而模型
  /// 循环 append 是可以预见的——它看到「已更新」就接着写下一段。
  static const int maxBytes = 8 * 1024 * 1024;

  /// 新建一个产物文件。同名会自动加序号，不覆盖旧的。
  ///
  /// 序号是真加的（「第1章.md」→「第1章(2).md」）：文件路径本来就带 id 前缀，
  /// 不加序号照样能写，但列表里会出现两个一模一样的名字 —— 用户分不清，
  /// `update_artifact` 按名字找也会报歧义。
  Future<Artifact> save({
    required String name,
    required String content,
    String kind = 'chat',
  }) async {
    await load();
    final dir = _dir!;
    final safe = safeFileName(name);
    var finalName = safe.isEmpty ? '未命名.md' : safe;
    if (!finalName.contains('.')) finalName = '$finalName.md';
    finalName = _uniqueName(finalName);

    final id = 'a${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final f = File('${dir.path}/${id}__$finalName');
    final bytes = utf8.encode(content);
    if (bytes.length > maxBytes) throw const ArtifactTooLarge();
    await _writeAtomic(f, bytes);

    final a = Artifact(
      id: id,
      name: finalName,
      path: f.path,
      kind: kind,
      at: DateTime.now().millisecondsSinceEpoch,
      bytes: bytes.length,
    );
    _items.insert(0, a);
    await _persist();
    notifyListeners();
    return a;
  }

  Future<String> read(Artifact a) async {
    try {
      return await File(a.path).readAsString();
    } catch (_) {
      return '';
    }
  }

  /// 按「id / 完整文件名 / 名字片段」找产物，返回所有命中的（新的在前）。
  ///
  /// 三级匹配是刻意的：模型手里可能有 id（上一轮 `create_artifact` 的返回值），
  /// 也可能只有名字，还可能只记得半截（「第 3 章」）。三级都命中不到才叫没找到，
  /// 命中多个就由调用方决定是报歧义还是取第一个——**不在这里替它猜**。
  List<Artifact> match(String ref) {
    final q = ref.trim();
    if (q.isEmpty) return const <Artifact>[];
    for (final a in _items) {
      if (a.id == q) return [a];
    }
    final norm = normalizeName(q);
    if (norm.isEmpty) return const <Artifact>[];
    final exact = <Artifact>[];
    for (final a in _items) {
      if (normalizeName(a.name) == norm) exact.add(a);
    }
    if (exact.isNotEmpty) return exact;
    return [
      for (final a in _items)
        if (normalizeName(a.name).contains(norm)) a,
    ];
  }

  /// 原地改一个产物：不动 id、不新建副本。
  ///
  /// 【为什么要有它】v1.26.18 只有 `save`，让 AI「把刚才那章改一下」它只能再
  /// 存一份同名文件，改三次就是三个「第1章 落雪(2).md」。写长篇时这个会攒成
  /// 一堆分不清先后的副本——而用户要的语义明明是「改这一份」。
  ///
  /// [append] 为真时接在正文后面（长章节一次输出装不下，分两轮写）。
  /// 返回改完的对象；超过 [maxBytes] 时抛 [ArtifactTooLarge]。
  Future<Artifact> update(
    Artifact a, {
    String? name,
    String? content,
    bool append = false,
  }) async {
    await load();
    final dir = _dir!;

    var finalName = a.name;
    final wanted = name == null ? '' : safeFileName(name);
    if (wanted.isNotEmpty) {
      var n = wanted.contains('.') ? wanted : '$wanted.md';
      // 改成别人已经在用的名字 → 加序号。名字撞了以后 `match` 就是歧义，
      // 「把这章改个名」不该顺手制造一个分不清的副本。
      if (n.toLowerCase() != a.name.toLowerCase()) n = _uniqueName(n);
      finalName = n;
    }

    // content 为 null 表示「只改名 / 只动分类」：这时读回原文再写，
    // 绝不能拿空串去覆盖 —— 一个只带 rename 的调用会把整章正文抹成 0 字节。
    final String text;
    if (content == null) {
      text = await read(a);
    } else if (append) {
      text = '${await read(a)}$content';
    } else {
      text = content;
    }
    final bytes = utf8.encode(text);
    if (bytes.length > maxBytes) throw const ArtifactTooLarge();

    final f = File('${dir.path}/${a.id}__$finalName');
    await _writeAtomic(f, bytes);
    // 改了名字：旧文件必须删掉，否则磁盘上留一份再也点不到的孤儿。
    if (f.path != a.path) {
      try {
        final of = File(a.path);
        if (await of.exists()) await of.delete();
      } catch (_) {}
    }

    final next = Artifact(
      id: a.id,
      name: finalName,
      path: f.path,
      kind: a.kind,
      at: DateTime.now().millisecondsSinceEpoch,
      bytes: bytes.length,
    );
    final i = _items.indexWhere((x) => x.id == a.id);
    if (i >= 0) {
      _items.removeAt(i);
    }
    // 改完的排最前：用户刚让 AI 改的那份，下次进来应该第一眼看到。
    _items.insert(0, next);
    await _persist();
    notifyListeners();
    return next;
  }

  /// 同名加「(2)」「(3)」。
  static String numberedName(String name, int n) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return '$name($n)';
    return '${name.substring(0, dot)}($n)${name.substring(dot)}';
  }

  String _uniqueName(String name) {
    bool taken(String n) =>
        _items.any((a) => a.name.toLowerCase() == n.toLowerCase());
    if (!taken(name)) return name;
    for (var i = 2; i < 999; i++) {
      final cand = numberedName(name, i);
      if (!taken(cand)) return cand;
    }
    return numberedName(name, DateTime.now().millisecond);
  }

  /// 先写 `.tmp` 再改名。
  ///
  /// 直接 `writeAsBytes` 覆盖原文件时，写到一半被系统杀掉（低内存、用户清后台）
  /// 就留下一个截断的稿子——而这是用户让 AI 改了半天的东西，比没改更糟。
  /// 同目录 rename 在同一分区上是原子的。
  /// 同一个路径的写串成队列。
  ///
  /// 【为什么必须串行】记忆会「同时」写好几次：`scrape_book` 收尾时
  /// `rememberBook` + `rememberSourceHost` 是两个 unawaited 的调用，各自
  /// read-modify-write 同一份 `AI 记忆.md`。旧实现的临时文件名固定是
  /// `xxx.md.tmp`，两个写者用同一个临时文件：A 先 rename 走了，B 再
  /// rename 就找不到源文件 —— `PathNotFoundException`，用户的记忆、
  /// 产物更新全跟着坏掉（中文名只是那本书的文件名，跟编码无关）。
  static final Map<String, Future<void>> _writeQueues = {};

  /// 原子写：先写临时文件再 rename，避免写到一半断电留下半份文件。
  ///
  /// 三重保险：临时文件名唯一（并发写者不会互相踩）、同路径写入串行、
  /// rename 失败再退一步直接写目标（某些文件系统 / 杀软会锁住目标）。
  static Future<void> _writeAtomic(File f, List<int> bytes) {
    final key = f.path;
    final prev = _writeQueues[key] ?? Future<void>.value();
    final task = prev
        .then((_) {}, onError: (_) {})
        .then((_) => _writeNow(f, bytes));
    _writeQueues[key] = task;
    // 队列尾巴用完就收拾，别让一张表随着产物数量增长。
    task.then((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_writeQueues[key], task)) _writeQueues.remove(key);
    });
    return task;
  }

  static Future<void> _writeNow(File f, List<int> bytes) async {
    final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      try {
        await tmp.rename(f.path);
      } catch (_) {
        // 目标已存在且系统不肯直接覆盖（Windows 上偶发）：删掉再换。
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
        await tmp.rename(f.path);
      }
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      // 最后一条路：直接写目标。宁可放弃原子性，也不能让「记住这件事」失败。
      await f.writeAsBytes(bytes, flush: true);
    }
  }

  /// 名字归一：小写、去扩展名、去空白与书名号之类。
  static String normalizeName(String raw) {
    var s = raw.trim().toLowerCase();
    final dot = s.lastIndexOf('.');
    if (dot > 0) s = s.substring(0, dot);
    return s.replaceAll(RegExp(r'[\s《》〈〉·:：,，.。!！?？_\-—（）()\[\]【】]'), '');
  }

  Future<void> remove(Artifact a) async {
    final index = _items.indexWhere((x) => x.id == a.id);
    if (index < 0) return;
    Future<void> restore() async {
      if (!_items.any((x) => x.id == a.id)) {
        _items.insert(index.clamp(0, _items.length), a);
      }
      await _persist();
      notifyListeners();
    }
    final staged = await RecentDeletes.instance.stage('AI 产物', [File(a.path)],
      afterRestore: restore);
    if (staged == 0) RecentDeletes.instance.record('AI 产物索引', restore);
    _items.removeWhere((x) => x.id == a.id);
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      // 索引同样走原子写：直接 writeAsString 写一半被杀会留下截断的 index.json，
      // 下次 load 的 catch 会把整个列表清空（产物文件还在，却全成了孤儿）。
      await _writeAtomic(
        _index!,
        utf8.encode(jsonEncode([for (final a in _items) a.toJson()])),
      );
    } catch (_) {}
  }

  /// 文件名白名单：去掉路径分隔符与 Windows 非法字符，长度截断。
  ///
  /// 模型给的名字不可信（可能带 `/`、`:`、换行），直接拼进路径就是
  /// 目录穿越或写失败。
  static String safeFileName(String raw) {
    var s = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_');
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    if (s.length > 60) {
      // 保留扩展名：截断前半段
      final dot = s.lastIndexOf('.');
      if (dot > 0 && s.length - dot <= 8) {
        s = '${s.substring(0, 60 - (s.length - dot))}${s.substring(dot)}';
      } else {
        s = s.substring(0, 60);
      }
    }
    return s.trim();
  }

  /// 测试用：清空内存态。
  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _dir = null;
    _index = null;
    _loaded = false;
    _loading = null;
  }

  /// 测试用：把内存态丢掉、从磁盘重新读一遍（模拟下次启动）。
  @visibleForTesting
  Future<void> reloadForTest() async {
    _items.clear();
    _loaded = false;
    await load();
  }

  /// 测试用：直接指定目录，绕开 `Native.filesDir()`。
  ///
  /// 测试跑在桌面上，`filesDir` 通道不存在会退回 `Directory.systemTemp` ——
  /// 那是 C 盘，不能往里写。这里让测试自带一个目录（D:/Temp 下）。
  @visibleForTesting
  Future<void> useDirForTest(Directory dir) async {
    if (!await dir.exists()) await dir.create(recursive: true);
    _dir = dir;
    _index = File('${dir.path}/index.json');
    _items.clear();
    _loaded = true;
  }
}
