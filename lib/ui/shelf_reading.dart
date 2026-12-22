/// 阅读入口与「首次退出加入书架」提示的共用逻辑。
///
/// 详情页点击开始阅读 / 章节时不再偷偷把书塞进书架，而是构造一份临时
/// [ShelfItem] 直接打开阅读器；阅读进度由 `AppHistory` 承担。作者只有
/// 用户在详情页主动点「加入书架」才会真正入架，退出阅读器时才对一个
/// 还没入架、也没提示过的书问一次要不要加入。
library;

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../data/app_history.dart';
import '../data/models.dart';
import '../main.dart';

/// 构造一次阅读用的条目：已在书架返回书架条目（并刷新目录），不在书架则
/// 用临时条目 + 历史记录的阅读进度（若这本书读过）。
Future<ShelfItem> buildReadingShelfItem(
  Book book,
  List<Chapter> chapters, {
  int? startChapter,
}) async {
  final existing = app.find(book);
  if (existing != null) {
    await app.touch(book, chapters: chapters);
    final updated = app.find(book) ?? existing.copyWith(
      chapters: chapters,
      chapterCount: chapters.length > 0 ? chapters.length : existing.chapterCount,
    );
    // 明确点了别的章节：只借用当前书架条目，不改书架里的原进度；这一趟
    // 从新章的头部开始，不能把上一章的页码/滚动位置带过去。
    if (startChapter != null) {
      final total = updated.totalChapters;
      final target = total > 0
          ? startChapter.clamp(0, total - 1)
          : (startChapter < 0 ? 0 : startChapter);
      if (target != updated.chapterIndex) {
        return updated.copyWith(
          chapterIndex: target,
          pageIndex: 0,
          scrollOffset: 0,
        );
      }
    }
    return updated;
  }
  final entry = AppHistory.instance.entryForId(
    AppHistory.bookEntryId(book, AppHistory.kindOfBook(book)),
  );
  final total = chapters.length;
  var chapter = startChapter ?? entry?.chapterIndex ?? 0;
  if (total > 0) chapter = chapter.clamp(0, total - 1);
  final sameChapter = entry != null && chapter == entry.chapterIndex;
  final now = DateTime.now().millisecondsSinceEpoch;
  return ShelfItem(
    book: book,
    chapters: chapters,
    chapterCount: total > 0 ? total : (entry?.chapterCount ?? 0),
    chapterIndex: chapter,
    pageIndex: sameChapter ? entry.pageIndex : 0,
    scrollOffset: sameChapter ? entry.scrollOffset : 0,
    updatedAt: now,
    addedAt: now,
  );
}

/// 详情页主动「加入书架」：若这本书之前只读过（在历史里），把历史进度
/// 一起带进书架，避免刚加架就从第 0 章 / 第 1 页重新开始。
Future<void> addToShelfWithHistory(
  Book book,
  List<Chapter> chapters, {
  int chapterCount = 0,
}) async {
  if (app.contains(book)) {
    await app.touch(book, chapters: chapters);
    return;
  }
  final entry = AppHistory.instance.entryForId(
    AppHistory.bookEntryId(book, AppHistory.kindOfBook(book)),
  );
  await app.addToShelf(
    book,
    chapters: chapters,
    chapterCount: chapterCount > 0 ? chapterCount : chapters.length,
    chapterIndex: entry?.chapterIndex ?? 0,
    pageIndex: entry?.pageIndex ?? 0,
    scrollOffset: entry?.scrollOffset ?? 0,
  );
}

/// 阅读器退出时调用：若这本书还没加入书架且从未提示过，弹一次
/// 「暂不加入 / 加入」对话框；选择加入则把当前目录和阅读进度一并写进书架。
///
/// 每本书只提示一次 —— 在弹窗前就落盘记录，即使用户杀进程也不会重复问；
/// 弹窗强制二选一（点遮罩不关闭），入架失败时回滚标记，下次退出还能再问。
Future<void> maybePromptShelfOnExit(
  BuildContext context, {
  required Book book,
  List<Chapter> chapters = const [],
  int chapterCount = 0,
  int chapterIndex = 0,
  int pageIndex = 0,
  int scrollOffset = 0,
}) async {
  if (app.contains(book) || app.hasShelfPromptShown(book)) return;
  await app.markShelfPromptShown(book);
  if (!context.mounted || app.contains(book)) return;
  final rootNav = Navigator.of(context, rootNavigator: true);
  var closed = false;
  bool close(bool v) {
    if (closed) return closed;
    closed = true;
    if (rootNav.canPop()) rootNav.pop(v);
    return closed;
  }

  final ok = await GlassDialog.show<bool>(
    context: context,
    title: '加入书架？',
    message: '《${book.name}》还没有加入书架，要加入吗？\n'
        '暂不加入也会保留在历史记录里，下次可以从历史继续读。',
    actions: [
      GlassDialogAction(
        label: '暂不加入',
        onPressed: () => close(false),
      ),
      GlassDialogAction(
        label: '加入',
        isPrimary: true,
        onPressed: () => close(true),
      ),
    ],
  );
  if (ok == true) {
    try {
      await app.addToShelf(
        book,
        chapters: chapters,
        chapterCount: chapterCount > 0 ? chapterCount : chapters.length,
        chapterIndex: chapterIndex,
        pageIndex: pageIndex,
        scrollOffset: scrollOffset,
      );
    } catch (_) {
      // 入架没写成功：撤销「已提示」标记，让用户下次退出还能再选一次。
      try {
        await app.unmarkShelfPromptShown(book);
      } catch (_) {}
      rethrow;
    }
  }
}