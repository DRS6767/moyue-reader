/// 我的书单：用户自建的自定义合集（与「书架」互不影响）。
///
/// 书架回答「我在读什么」，书单回答「我想一起收着的书」——比如「待读」
/// 「神作安利」「某个作者全部」。数据独立落在 files/book_collections.json，
/// 书对象整条存下来，书不在书架、离线也能看封面和简介。
library;

import '../core/recent_deletes.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';
import 'models.dart';

class BookCollection {
  BookCollection({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.books,
  });

  final String id;
  String name;
  final int createdAt;
  int updatedAt;
  final List<Book> books;

  int get count => books.length;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'books': [for (final b in books) b.toJson()],
  };

  factory BookCollection.fromJson(Map<String, dynamic> j) {
    final raw = j['books'];
    return BookCollection(
      id: '${j['id'] ?? ''}',
      name: '${j['name'] ?? ''}',
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      books: [
        if (raw is List)
          for (final e in raw)
            if (e is Map) Book.fromJson(Map<String, dynamic>.from(e)),
      ],
    );
  }
}

class BookCollections extends ChangeNotifier {
  BookCollections._();
  static final BookCollections instance = BookCollections._();

  static const String fileName = 'book_collections.json';

  final List<BookCollection> _lists = <BookCollection>[];
  Directory? _dir;
  int _seq = 0;

  List<BookCollection> get all => List<BookCollection>.unmodifiable(_lists);
  bool get isEmpty => _lists.isEmpty;

  BookCollection? byId(String id) {
    for (final c in _lists) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// 某本书被收进了哪些书单。
  List<BookCollection> containing(Book book) =>
      [for (final c in _lists) if (c.books.any((b) => b.id == book.id)) c];

  Future<void> init(Directory dir) async {
    _dir = dir;
    final f = File('${dir.path}/$fileName');
    if (!await f.exists()) return;
    try {
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      final raw = j['lists'];
      _lists.clear();
      if (raw is List) {
        for (final e in raw) {
          if (e is Map) {
            _lists.add(BookCollection.fromJson(Map<String, dynamic>.from(e)));
          }
        }
      }
      notifyListeners();
    } catch (_) {
      // 坏文件不阻塞启动，下次保存会覆盖。
    }
  }

  void resetForTest() {
    _lists.clear();
    _dir = null;
  }

  Future<BookCollection> create(String name, {List<Book>? initial}) async {
    final n = name.trim();
    final now = DateTime.now().millisecondsSinceEpoch;
    final c = BookCollection(
      id: 'c${now}_${_seq++}',
      name: n.isEmpty ? '未命名书单' : n,
      createdAt: now,
      updatedAt: now,
      books: [...?initial],
    );
    _lists.insert(0, c);
    notifyListeners();
    await _save();
    return c;
  }

  Future<void> rename(String id, String name) async {
    final c = byId(id);
    final n = name.trim();
    if (c == null || n.isEmpty || c.name == n) return;
    c.name = n;
    c.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _save();
  }

  Future<void> remove(String id) async {
    final i = _lists.indexWhere((c) => c.id == id);
    if (i < 0) return;
    final old = _lists.removeAt(i);
    RecentDeletes.instance.record('书单和收录书目', () async {
      if (byId(id) == null) _lists.insert(i.clamp(0, _lists.length), old);
      notifyListeners();
      await _save();
    });
    notifyListeners();
    await _save();
  }

  /// 返回 true 表示新加入；已在书单里则返回 false（不重复）。
  Future<bool> addBook(String id, Book book) async {
    final c = byId(id);
    if (c == null || c.books.any((b) => b.id == book.id)) return false;
    c.books.insert(0, book);
    c.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _save();
    return true;
  }

  Future<void> removeBook(String id, String bookId) async {
    final c = byId(id);
    if (c == null) return;
    final i = c.books.indexWhere((b) => b.id == bookId);
    if (i < 0) return;
    final book = c.books.removeAt(i);
    RecentDeletes.instance.record('书单中的书', () async {
      final list = byId(id);
      if (list == null) throw StateError('请先恢复书单');
      if (!list.books.any((b) => b.id == bookId)) {
        list.books.insert(i.clamp(0, list.books.length), book);
      }
      notifyListeners();
      await _save();
    });
    c.updatedAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final dir = _dir;
    if (dir == null) return;
    final f = File('${dir.path}/$fileName');
    // 同一路径串行 + 唯一临时文件 + 原子改名：连续添加/删除书单时不会抢
    // 同一个 .tmp，也不会在「先删旧文件、还没改名」的空窗里把书单弄丢。
    await atomicWriteString(
      f,
      jsonEncode(<String, dynamic>{
        'version': 1,
        'lists': [for (final c in _lists) c.toJson()],
      }),
    );
  }
}
