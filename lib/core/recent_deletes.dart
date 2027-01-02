import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef RecoveryAction = Future<void> Function();

class DeletedItem {
  DeletedItem(this.label, this._restore, this._discard);
  final String label;
  final RecoveryAction _restore;
  final RecoveryAction? _discard;
  bool restoring = false;
  bool failed = false;
}

/// Session-local undo. No page contexts or account details on disk. Each call
/// captures a delta, never a snapshot of the entire application state.
class RecentDeletes extends ChangeNotifier {
  static final instance = RecentDeletes();
  static const limit = 30;
  final _items = <DeletedItem>[];
  List<DeletedItem> get items => List.unmodifiable(_items);
  final restored = ValueNotifier<int>(0);
  ValueChanged<DeletedItem>? onDeleted;
  Directory? _root;

  Future<void> init(Directory privateFiles) async {
    final root = Directory('${privateFiles.path}/.recent-deletes');
    await root.create(recursive: true);
    _root = root;
    // Only our own expired, generated staging folders, never followed links.
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Directory &&
          RegExp(r'^undo_[A-Za-z0-9]+$').hasMatch(entry.uri.pathSegments.where((v) => v.isNotEmpty).last)) {
        await _discard(entry);
      }
    }
  }

  static Future<void> _discard(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // A locked file can be cleaned on the next launch.
    }
  }

  void record(String label, RecoveryAction restore, {RecoveryAction? discard}) {
    final item = DeletedItem(label, restore, discard);
    _items.insert(0, item);
    if (_items.length > limit) {
      final index = _items.lastIndexWhere((e) => !e.restoring);
      if (index > 0) {
        final expired = _items.removeAt(index);
        if (expired._discard != null) unawaited(expired._discard());
      }
    }
    notifyListeners();
    onDeleted?.call(item);
  }

  Future<bool> restore(DeletedItem item) async {
    if (!_items.contains(item) || _items.any((e) => e.restoring)) return false;
    item.restoring = true;
    notifyListeners();
    try {
      await item._restore();
      _items.remove(item);
      restored.value++;
      return true;
    } catch (_) {
      item.failed = true;
      return false;
    } finally {
      item.restoring = false;
      notifyListeners();
    }
  }

  /// Rename on the same volume. On partial failure, roll back in reverse order.
  /// Retrying a restore skips entries already returned to their original path.
  Future<int> stage(String label, Iterable<FileSystemEntity> entities,
      {RecoveryAction? afterRestore}) async {
    final paths = entities.map((e) => e.absolute.path).toSet();
    if (paths.isEmpty) return 0;
    final root = _root ?? Directory.systemTemp;
    final stash = await root.createTemp('undo_');
    final moved = <String, FileSystemEntity>{};
    Future<void> putBack() async {
      for (final path in moved.keys) {
        if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.notFound) {
          throw StateError('原位置已有新内容');
        }
      }
      for (final path in moved.keys.toList().reversed) {
        await File(path).parent.create(recursive: true);
        await moved[path]!.rename(path);
        moved.remove(path);
      }
      await _discard(stash);
    }
    try {
      for (final path in paths) {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) continue;
        if (type != FileSystemEntityType.directory && type != FileSystemEntityType.file) {
          throw StateError('不能暂存链接');
        }
        final FileSystemEntity entry = type == FileSystemEntityType.directory
            ? Directory(path) : File(path);
        moved[path] = await entry.rename('${stash.path}/${moved.length}');
      }
    } catch (_) {
      try {
        await putBack();
      } catch (_) {
        record(label, putBack, discard: () => _discard(stash));
      }
      rethrow;
    }
    if (moved.isEmpty) {
      await _discard(stash);
      return 0;
    }
    final count = moved.length;
    record(label, () async {
      await putBack();
      await afterRestore?.call();
    }, discard: () => _discard(stash));
    return count;
  }
}
