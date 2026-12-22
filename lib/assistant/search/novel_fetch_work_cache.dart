/// AI 抓书的断点工作目录：身份校验、单次枚举、按需读取。
///
/// 旧实现每次开抓都先覆盖 `meta.json`，然后让多个 worker 对全部章节逐个
/// `readAsString()`，靠异常判断「这章上次没抓」。万章新书等于上万次缺失文件
/// 读取，目录重排或换书后还可能把旧章内容套到新目录上。
///
/// 这里把工作目录的恢复逻辑收成两类操作：
///  - [NovelFetchWorkCache.open]：先核对元数据身份（源、书址、目录 URL/章名），
///    身份一致才恢复；旧版只有章名的元数据、目录变化或元数据缺失一律把旧目录
///    改名隔离（不删除，保留恢复可能），绝不复用；
///  - 已有目录只 `list()` 一次，挑出规范命名的 `c_<补零章号>.txt`，后续只读
///    真正存在的章；新建目录直接跳过枚举。
///
/// 写入仍走 [atomicWriteString]，保留「写半截不会污染续传」和同路径写排队。
library;

import 'dart:convert';
import 'dart:io';

import '../../core/atomic_io.dart';

/// 目录里一章的身份：章名 + 章址（新元数据保存，旧元数据没有 URL）。
class NovelFetchChapterId {
  const NovelFetchChapterId({required this.name, required this.url});

  final String name;
  final String url;
}

/// 工作目录 `meta.json` 的 v2 结构。
class NovelFetchWorkMeta {
  const NovelFetchWorkMeta({
    required this.version,
    required this.key,
    required this.title,
    required this.author,
    required this.source,
    required this.bookUrl,
    required this.chapters,
  });

  static const int currentVersion = 2;

  final int version;
  final String key;
  final String title;
  final String author;
  final String source;
  final String bookUrl;
  final List<NovelFetchChapterId> chapters;

  Map<String, dynamic> toJson() => {
    'version': currentVersion,
    'key': key,
    'title': title,
    'author': author,
    'source': source,
    'bookUrl': bookUrl,
    'at': DateTime.now().millisecondsSinceEpoch,
    'chapters': [
      for (final c in chapters) {'name': c.name, 'url': c.url},
    ],
  };

  /// 读不出、版本过旧或结构不完整的元数据统一当作「无法证明身份」。
  static NovelFetchWorkMeta? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final m = Map<String, dynamic>.from(decoded);
      final version = m['version'];
      if (version is! int || version < currentVersion) return null;
      final rawChapters = m['chapters'];
      if (rawChapters is! List) return null;
      final chapters = <NovelFetchChapterId>[];
      for (final entry in rawChapters) {
        if (entry is! Map) return null;
        final cm = Map<String, dynamic>.from(entry);
        final name = cm['name'];
        final url = cm['url'];
        if (name is! String || url is! String) return null;
        chapters.add(NovelFetchChapterId(name: name, url: url));
      }
      String str(String k) => m[k] is String ? m[k] as String : '';
      return NovelFetchWorkMeta(
        version: version,
        key: str('key'),
        title: str('title'),
        author: str('author'),
        source: str('source'),
        bookUrl: str('bookUrl'),
        chapters: chapters,
      );
    } catch (_) {
      return null;
    }
  }

  /// 是否仍是同一本书的同一份目录。
  ///
  /// 目录长度必须一致；章节优先比 URL（稳定标识），任一端没有 URL 时才退回
  /// 比章名。旧版只有章名的元数据在 [tryParse] 就已被判为不可信。
  bool matches({
    required String key,
    required String source,
    required String bookUrl,
    required List<NovelFetchChapterId> chapters,
  }) {
    if (version < currentVersion) return false;
    if (this.key.isEmpty || this.key != key) return false;
    if (this.source != source || this.bookUrl != bookUrl) return false;
    if (this.chapters.length != chapters.length) return false;
    for (var i = 0; i < chapters.length; i++) {
      final a = this.chapters[i];
      final b = chapters[i];
      if (a.url.isNotEmpty && b.url.isNotEmpty) {
        if (a.url != b.url) return false;
      } else if (a.name != b.name) {
        return false;
      }
    }
    return true;
  }
}

/// 一本书的抓取工作目录句柄。
class NovelFetchWorkCache {
  NovelFetchWorkCache._(this.dir, this._available, this._readText, this._writeText);

  final Directory dir;
  final Set<int> _available;
  final Future<String> Function(File file) _readText;
  final Future<void> Function(File file, String text) _writeText;

  static const String metaName = 'meta.json';

  static String fileNameFor(int index) =>
      'c_${index.toString().padLeft(4, '0')}.txt';

  File fileFor(int index) => File('${dir.path}/${fileNameFor(index)}');

  int get availableCount => _available.length;

  List<int> get availableIndexes {
    final list = _available.toList()..sort();
    return list;
  }

  bool hasAvailable(int index) => _available.contains(index);

  /// 打开/准备一本书的工作目录。
  ///
  /// [root] 是 `.work` 根目录；[dirName] 是已算好的书键哈希目录名。
  /// 可选 IO 入参只给测试注入计数包装，生产不传。
  static Future<NovelFetchWorkCache> open({
    required Directory root,
    required String dirName,
    required String key,
    required String title,
    required String author,
    required String source,
    required String bookUrl,
    required List<NovelFetchChapterId> chapters,
    Future<List<FileSystemEntity>> Function(Directory dir)? listDir,
    Future<String> Function(File file)? readText,
    Future<void> Function(File file, String text)? writeText,
    DateTime Function()? now,
  }) async {
    final read = readText ?? (File f) => f.readAsString();
    final write = writeText ?? atomicWriteString;
    final list =
        listDir ?? (Directory d) => d.list(followLinks: false).toList();

    if (!await root.exists()) await root.create(recursive: true);
    final dir = Directory('${root.path}/$dirName');
    final existed = await dir.exists();

    NovelFetchWorkMeta? old;
    if (existed) {
      try {
        old = NovelFetchWorkMeta.tryParse(
          await read(File('${dir.path}/$metaName')),
        );
      } catch (_) {
        old = null;
      }
    }

    final want = NovelFetchWorkMeta(
      version: NovelFetchWorkMeta.currentVersion,
      key: key,
      title: title,
      author: author,
      source: source,
      bookUrl: bookUrl,
      chapters: chapters,
    );
    final trusted =
        existed &&
        old != null &&
        old.matches(
          key: key,
          source: source,
          bookUrl: bookUrl,
          chapters: chapters,
        );

    if (trusted) {
      // 已有目录只枚举一次。枚举失败必须抛出，不能当成「确认空目录」。
      final entries = await list(dir);
      final available = <int>{};
      final re = RegExp(r'^c_(\d+)\.txt$');
      for (final e in entries) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.isEmpty
            ? ''
            : e.uri.pathSegments.last;
        final m = re.firstMatch(name);
        if (m == null) continue;
        final digits = m.group(1)!;
        if (digits.length < 4) continue; // 四位是最小宽度，兼容 10001 这种 5 位
        final idx = int.tryParse(digits);
        if (idx == null || idx < 0 || idx >= chapters.length) continue;
        if (name != fileNameFor(idx)) continue; // 只认规范文件名
        available.add(idx);
      }
      // 刷新 at 时间即可；写失败不影响已确认身份。
      try {
        await write(File('${dir.path}/$metaName'), jsonEncode(want.toJson()));
      } catch (_) {}
      return NovelFetchWorkCache._(dir, available, read, write);
    }

    if (existed) {
      // 旧进度无法证明属于当前目录：改名隔离而不是删除，人工还能找回。
      final stamp = (now ?? DateTime.now)().millisecondsSinceEpoch;
      var target = '${dir.path}.stale-$stamp';
      var n = 1;
      while (await Directory(target).exists()) {
        target = '${dir.path}.stale-$stamp-${n++}';
      }
      await dir.rename(target);
    }
    await dir.create(recursive: true);
    await write(File('${dir.path}/$metaName'), jsonEncode(want.toJson()));
    return NovelFetchWorkCache._(dir, <int>{}, read, write);
  }

  /// 只读枚举时确认存在的章；不存在的章不碰磁盘直接返回 null。
  Future<List<String>?> readChapter(int index) async {
    if (!_available.contains(index)) return null;
    try {
      final text = await _readText(fileFor(index));
      if (text.trim().isEmpty) return null;
      return const LineSplitter().convert(text);
    } catch (_) {
      return null;
    }
  }

  /// 写入一章临时缓存；失败返回 false，由调用方记入失败并保留可恢复状态。
  Future<bool> writeChapter(int index, List<String> lines) async {
    try {
      await _writeText(fileFor(index), lines.join('\n'));
      _available.add(index);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> drop() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}