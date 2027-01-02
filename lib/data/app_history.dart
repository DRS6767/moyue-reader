import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../core/atomic_io.dart';
import 'models.dart';
import 'reading_stats.dart';

/// 全局内容历史的类型。搜索词和 AI 会话各自已有独立历史，不混在这里。
enum HistoryKind { novel, comic, literature, pdf, audio }

extension HistoryKindLabel on HistoryKind {
  String get label => switch (this) {
    HistoryKind.novel => '小说',
    HistoryKind.comic => '漫画',
    HistoryKind.literature => '文献',
    HistoryKind.pdf => 'PDF',
    HistoryKind.audio => '听书',
  };
}

/// 一条可恢复的内容历史快照。
///
/// 键使用稳定内容 ID（书籍为 `kind:book.id`，PDF 为 `pdf:路径`），而不是书名。
/// 同名书、从书架移除的书以及本地文献都能各自保留独立记录。
class HistoryEntry {
  final String id;
  final HistoryKind kind;
  final String title;
  final String author;
  final String coverUrl;
  final String sourceName;
  final Book? book;
  final String path;
  final String chapterTitle;
  final int chapterIndex;
  final int pageIndex;
  final int scrollOffset;
  final int chapterCount;
  final int positionMs;
  final int durationMs;
  final int updatedAt;
  final String localCover;

  const HistoryEntry({
    required this.id,
    required this.kind,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.sourceName = '',
    this.book,
    this.path = '',
    this.chapterTitle = '',
    this.chapterIndex = 0,
    this.pageIndex = 0,
    this.scrollOffset = 0,
    this.chapterCount = 0,
    this.positionMs = 0,
    this.durationMs = 0,
    required this.updatedAt,
    this.localCover = '',
  });

  String get progressLabel {
    switch (kind) {
      case HistoryKind.pdf:
        if (chapterCount > 0) return '第 ${pageIndex + 1} / $chapterCount 页';
        return pageIndex > 0 ? '第 ${pageIndex + 1} 页' : '已打开';
      case HistoryKind.audio:
        final pos = _clock(positionMs);
        if (durationMs > 0) {
          return '${chapterIndex >= 0 ? '第 ${chapterIndex + 1} 集 · ' : ''}'
              '$pos / ${_clock(durationMs)}';
        }
        if (chapterIndex < 0) return '已打开';
        return pos == '00:00'
            ? '第 ${chapterIndex + 1} 集'
            : '第 ${chapterIndex + 1} 集 · $pos';
      case HistoryKind.comic:
        final parts = <String>[];
        if (chapterIndex >= 0) parts.add('第 ${chapterIndex + 1} 话');
        if (pageIndex > 0) parts.add('第 ${pageIndex + 1} 页');
        return parts.isEmpty ? '已打开' : parts.join(' · ');
      case HistoryKind.novel:
      case HistoryKind.literature:
        final parts = <String>[];
        if (chapterIndex >= 0) parts.add('第 ${chapterIndex + 1} 章');
        if (chapterTitle.trim().isNotEmpty) parts.add(chapterTitle.trim());
        return parts.isEmpty ? '已打开' : parts.join(' · ');
    }
  }

  double get progress {
    switch (kind) {
      case HistoryKind.pdf:
        if (chapterCount <= 0) return 0;
        return (pageIndex / chapterCount).clamp(0.0, 1.0).toDouble();
      case HistoryKind.audio:
        if (durationMs <= 0) return 0;
        return (positionMs / durationMs).clamp(0.0, 1.0).toDouble();
      case HistoryKind.comic:
      case HistoryKind.novel:
      case HistoryKind.literature:
        if (chapterCount <= 0) return 0;
        return (chapterIndex / chapterCount).clamp(0.0, 1.0).toDouble();
    }
  }

  Map<String, dynamic> toJson() {
    final b = book;
    return <String, dynamic>{
      'id': id,
      'kind': kind.name,
      'title': title,
      if (author.isNotEmpty) 'author': author,
      if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
      if (sourceName.isNotEmpty) 'sourceName': sourceName,
      if (b != null) 'book': _bookToJson(b),
      if (path.isNotEmpty) 'path': path,
      if (chapterTitle.isNotEmpty) 'chapterTitle': chapterTitle,
      'chapterIndex': chapterIndex,
      'pageIndex': pageIndex,
      'scrollOffset': scrollOffset,
      'chapterCount': chapterCount,
      'positionMs': positionMs,
      'durationMs': durationMs,
      'updatedAt': updatedAt,
      if (localCover.isNotEmpty) 'localCover': localCover,
    };
  }

  static Map<String, dynamic> _bookToJson(Book book) {
    final m = book.toJson();
    // Book.toJson 只认识 comic/novel；音频必须显式保留，否则重开后会被当小说。
    m['mediaType'] = book.mediaType.name;
    return m;
  }

  factory HistoryEntry.fromJson(Map<String, dynamic> j) {
    final kindName = j['kind'] as String? ?? HistoryKind.novel.name;
    final kind = HistoryKind.values.firstWhere(
      (e) => e.name == kindName,
      orElse: () => HistoryKind.novel,
    );
    Book? book;
    final rawBook = j['book'];
    if (rawBook is Map) {
      book = Book.fromJson(rawBook.cast<String, dynamic>());
      if (kind == HistoryKind.audio) {
        book = book.copyWith(mediaType: MediaKind.audio);
      } else if (kind == HistoryKind.comic) {
        book = book.copyWith(mediaType: MediaKind.comic);
      }
    }
    int numInt(Object? v) {
      final n = (v as num?)?.toInt() ?? 0;
      return n < 0 ? 0 : n;
    }

    final title = (j['title'] as String?) ?? book?.name ?? '';
    return HistoryEntry(
      id: (j['id'] as String?) ?? '',
      kind: kind,
      title: title.isEmpty ? '未命名内容' : title,
      author: (j['author'] as String?) ?? book?.author ?? '',
      coverUrl: (j['coverUrl'] as String?) ?? book?.coverUrl ?? '',
      sourceName: (j['sourceName'] as String?) ?? book?.sourceName ?? '',
      book: book,
      path: (j['path'] as String?) ?? '',
      chapterTitle: (j['chapterTitle'] as String?) ?? '',
      chapterIndex: numInt(j['chapterIndex']),
      pageIndex: numInt(j['pageIndex']),
      scrollOffset: numInt(j['scrollOffset']),
      chapterCount: numInt(j['chapterCount']),
      positionMs: numInt(j['positionMs']),
      durationMs: numInt(j['durationMs']),
      updatedAt: numInt(j['updatedAt']),
      localCover: (j['localCover'] as String?) ?? '',
    );
  }
}

String _clock(int ms) {
  final total = ms < 0 ? 0 : ms ~/ 1000;
  final m = total ~/ 60;
  final s = total % 60;
  if (m >= 60) {
    final h = m ~/ 60;
    final mm = m % 60;
    return '${h.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}';
  }
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// 全 App 的统一内容历史：小说、漫画、文献、PDF、听书共用一份记录。
///
/// 独立落在 `files/app_history.json`；写盘走原子替换、串行链和 1.2 秒防抖，
/// 退后台 / 退出页面时也会补写。最多保留最近 300 条。
class AppHistory extends ChangeNotifier with WidgetsBindingObserver {
  AppHistory._();

  static final AppHistory instance = AppHistory._();

  static const String fileName = 'app_history.json';
  static const int maxEntries = 300;
  static const int saveDelayMs = 1200;

  File? _file;
  bool _loaded = false;
  bool _dirty = false;
  bool _legacyImported = false;
  Timer? _saveTimer;
  bool _observerRegistered = false;
  Future<void> _writeChain = Future<void>.value();

  final List<HistoryEntry> _entries = <HistoryEntry>[];

  List<HistoryEntry> get entries => List<HistoryEntry>.unmodifiable(_entries);

  int get count => _entries.length;

  bool get loaded => _loaded;

  HistoryEntry? entryForId(String id) {
    for (final e in _entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  static HistoryKind kindOfBook(Book book) {
    if (book.mediaType == MediaKind.comic) return HistoryKind.comic;
    if (book.mediaType == MediaKind.audio) return HistoryKind.audio;
    if (book.sourceUrl == 'lit') return HistoryKind.literature;
    return HistoryKind.novel;
  }

  static String bookEntryId(Book book, HistoryKind kind) =>
      '${kind.name}:${book.id}';

  static String pdfEntryId(String path) => 'pdf:$path';

  Future<void> init(Directory dir) async {
    if (_loaded) return;
    _loaded = true;
    _registerLifecycleObserver();
    try {
      await dir.create(recursive: true);
      final f = File('${dir.path}${Platform.pathSeparator}$fileName');
      _file = f;
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map) _apply(raw.cast<String, dynamic>());
      }
    } catch (_) {
      // 历史文件损坏不能挡住启动，按空记录继续即可。
    }
    notifyListeners();
  }

  void _apply(Map<String, dynamic> m) {
    _entries.clear();
    _legacyImported = m['legacyImported'] == true;
    final raw = m['entries'];
    if (raw is! List) return;
    final byId = <String, HistoryEntry>{};
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        final e = HistoryEntry.fromJson(item.cast<String, dynamic>());
        if (e.id.isEmpty) continue;
        final old = byId[e.id];
        if (old == null || e.updatedAt >= old.updatedAt) byId[e.id] = e;
      } catch (_) {
        // 单条坏数据跳过，不拖累其余记录。
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _entries.addAll(list.take(maxEntries));
  }

  void recordBook(
    Book book, {
    required HistoryKind kind,
    int chapterIndex = 0,
    int pageIndex = 0,
    int scrollOffset = 0,
    int chapterCount = 0,
    String chapterTitle = '',
    int positionMs = 0,
    int durationMs = 0,
    String localCover = '',
  }) {
    final id = bookEntryId(book, kind);
    final existing = entryForId(id);
    final oldCount = existing?.chapterCount ?? 0;
    final oldCover = existing?.localCover ?? '';
    // 听书从历史恢复时，新音轨的时长可能还没回来；保留旧时长，避免进度比例瞬间归零。
    final nextDurationMs = durationMs > 0
        ? durationMs
        : (positionMs > 0 ? (existing?.durationMs ?? 0) : 0);
    final now = DateTime.now().millisecondsSinceEpoch;
    final entry = HistoryEntry(
      id: id,
      kind: kind,
      title: book.name.isEmpty ? '未命名内容' : book.name,
      author: book.author,
      coverUrl: book.coverUrl,
      sourceName: book.sourceName,
      book: book,
      chapterTitle: chapterTitle,
      chapterIndex: chapterIndex < 0 ? 0 : chapterIndex,
      pageIndex: pageIndex < 0 ? 0 : pageIndex,
      scrollOffset: scrollOffset < 0 ? 0 : scrollOffset,
      chapterCount: chapterCount > 0 ? chapterCount : oldCount,
      positionMs: positionMs < 0 ? 0 : positionMs,
      durationMs: nextDurationMs < 0 ? 0 : nextDurationMs,
      updatedAt: now,
      localCover: localCover.isEmpty ? oldCover : localCover,
    );
    _upsert(entry);
  }

  void recordPdf({
    required String path,
    required String title,
    String author = '',
    int pageIndex = 0,
    int pageCount = 0,
  }) {
    if (path.trim().isEmpty) return;
    final id = pdfEntryId(path);
    final existing = entryForId(id);
    final oldCount = existing?.chapterCount ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    _upsert(
      HistoryEntry(
        id: id,
        kind: HistoryKind.pdf,
        title: title.trim().isEmpty ? '未命名 PDF' : title.trim(),
        author: author.trim(),
        sourceName: '文献',
        path: path,
        chapterIndex: pageIndex < 0 ? 0 : pageIndex,
        pageIndex: pageIndex < 0 ? 0 : pageIndex,
        chapterCount: pageCount > 0 ? pageCount : oldCount,
        updatedAt: now,
      ),
    );
  }

  /// 记一次打开，但保留已有的章、页、播放位置等进度。
  void touchBook(Book book, {required HistoryKind kind}) {
    final old = entryForId(bookEntryId(book, kind));
    if (old == null) {
      recordBook(book, kind: kind);
      return;
    }
    recordBook(
      book,
      kind: kind,
      chapterIndex: old.chapterIndex,
      pageIndex: old.pageIndex,
      scrollOffset: old.scrollOffset,
      chapterCount: old.chapterCount,
      chapterTitle: old.chapterTitle,
      positionMs: old.positionMs,
      durationMs: old.durationMs,
      localCover: old.localCover,
    );
  }

  /// 把旧版按书名记的「阅读足迹」一次性迁入统一历史，避免升级后页面清空。
  ///
  /// 同名书目只在书架里唯一匹配时才迁移；迁移完成后会落盘标记，用户主动清空历史后
  /// 不会在下次启动又被旧统计重新灌回来。
  Future<void> importLegacy(ReadingStats stats, List<ShelfItem> shelf) async {
    if (_legacyImported) return;
    _legacyImported = true;

    final byName = <String, List<ShelfItem>>{};
    for (final item in shelf) {
      if (item.book.name.trim().isEmpty) continue;
      byName.putIfAbsent(item.book.name, () => <ShelfItem>[]).add(item);
    }
    final ids = _entries.map((e) => e.id).toSet();
    var changed = false;
    for (final recent in stats.recentBooks(maxEntries)) {
      final matches = byName[recent.key];
      if (matches == null || matches.length != 1) continue;
      final item = matches.single;
      final kind = kindOfBook(item.book);
      final id = bookEntryId(item.book, kind);
      if (!ids.add(id)) continue;
      final total = item.totalChapters;
      final index = total > 0
          ? item.chapterIndex.clamp(0, total - 1)
          : item.chapterIndex;
      final title = index >= 0 && index < item.chapters.length
          ? item.chapters[index].name
          : '';
      _entries.add(
        HistoryEntry(
          id: id,
          kind: kind,
          title: item.book.name,
          author: item.book.author,
          coverUrl: item.book.coverUrl,
          sourceName: item.book.sourceName,
          book: item.book,
          chapterTitle: title,
          chapterIndex: index < 0 ? 0 : index,
          pageIndex: item.pageIndex < 0 ? 0 : item.pageIndex,
          scrollOffset: item.scrollOffset < 0 ? 0 : item.scrollOffset,
          chapterCount: total,
          updatedAt: recent.value,
          localCover: item.localCover ?? '',
        ),
      );
      changed = true;
    }
    if (changed) {
      _entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (_entries.length > maxEntries) {
        _entries.removeRange(maxEntries, _entries.length);
      }
      notifyListeners();
    }
    _dirty = true;
    await flush();
  }

  bool _samePayload(HistoryEntry a, HistoryEntry b) =>
      a.kind == b.kind &&
      a.title == b.title &&
      a.author == b.author &&
      a.coverUrl == b.coverUrl &&
      a.sourceName == b.sourceName &&
      a.path == b.path &&
      a.chapterTitle == b.chapterTitle &&
      a.chapterIndex == b.chapterIndex &&
      a.pageIndex == b.pageIndex &&
      a.scrollOffset == b.scrollOffset &&
      a.chapterCount == b.chapterCount &&
      a.positionMs == b.positionMs &&
      a.durationMs == b.durationMs &&
      a.localCover == b.localCover;

  void _upsert(HistoryEntry entry) {
    final i = _entries.indexWhere((e) => e.id == entry.id);
    if (i >= 0) {
      final old = _entries[i];
      // 同一位置连续回调时省掉通知；超过 30 秒仍刷新最近时间。
      if (i == 0 &&
          _samePayload(old, entry) &&
          entry.updatedAt - old.updatedAt < 30000) {
        return;
      }
      _entries.removeAt(i);
    }
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    final before = _entries.length;
    _entries.removeWhere((e) => e.id == id);
    if (_entries.length == before) return;
    _dirty = true;
    notifyListeners();
    await flush();
  }

  /// 给单条删除后的「撤销」用：按原来的时间戳放回正确分组。
  void restore(HistoryEntry entry) {
    // 删除后可能已重新打开同一本书，撤销不能回退刚更新的进度。
    if (entryForId(entry.id) != null) return;
    _entries.add(entry);
    _entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  /// 清空全部历史，返回被清掉的条目。
  ///
  /// 返回值给「撤销」用：调用方拿它调 [restoreAll] 就能把整份历史原样放回去
  /// （时间戳、分组位置都由 [HistoryEntry.updatedAt] 恢复）。只是确认弹窗
  /// 不算真的可撤销 —— 这里把恢复所需的原始内容一并交出去。
  Future<List<HistoryEntry>> clear() async {
    if (_entries.isEmpty) return const <HistoryEntry>[];
    final removed = List<HistoryEntry>.of(_entries);
    _entries.clear();
    _dirty = true;
    notifyListeners();
    await flush();
    return removed;
  }

  /// 「清空历史」的撤销：把 [clear] 返回的条目放回去。
  ///
  /// 清空之后用户又读过同一本（同 id 已重新出现）→ 保留**新的**那条，
  /// 不用旧快照覆盖更新的进度；其余条目全部按原时间戳排回去。
  /// 返回实际恢复的条数。
  int restoreAll(List<HistoryEntry> entries) {
    if (entries.isEmpty) return 0;
    var restored = 0;
    for (final e in entries) {
      if (entryForId(e.id) != null) continue;
      _entries.add(e);
      restored++;
    }
    if (restored == 0) return 0;
    _entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    _dirty = true;
    _scheduleSave();
    notifyListeners();
    return restored;
  }

  void _scheduleSave() {
    if (_file == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: saveDelayMs), () {
      unawaited(flush());
    });
  }

  void _registerLifecycleObserver() {
    if (_observerRegistered) return;
    try {
      WidgetsBinding.instance.addObserver(this);
      _observerRegistered = true;
    } catch (_) {
      // 纯 Dart 测试环境没有 WidgetsBinding；手动 flush 仍然可用。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    scheduleMicrotask(() => unawaited(flush()));
  }

  String _encodePayload() => jsonEncode(<String, Object?>{
    'version': 1,
    'legacyImported': _legacyImported,
    'entries': _entries.map((e) => e.toJson()).toList(growable: false),
  });

  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final f = _file;
    if (f == null || !_dirty) return _writeChain;
    _dirty = false;
    final String text;
    try {
      text = _encodePayload();
    } catch (_) {
      _dirty = true;
      return Future<void>.value();
    }
    final next = _writeChain.then((_) async {
      try {
        await atomicWriteString(f, text);
      } catch (_) {
        _dirty = true;
        _scheduleSave();
      }
    });
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  @visibleForTesting
  Future<void> resetForTest() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observerRegistered = false;
    }
    await _writeChain;
    _writeChain = Future<void>.value();
    _file = null;
    _loaded = false;
    _dirty = false;
    _legacyImported = false;
    _entries.clear();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observerRegistered = false;
    }
    unawaited(flush());
    super.dispose();
  }
}
