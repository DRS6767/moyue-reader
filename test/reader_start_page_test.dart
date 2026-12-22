// 书签回跳到「正确的页」的回归测试（原定任务④ 阅读体验深化）。
//
// 起因（用户天天遇到的具体现象）：
//   阅读页底部「书签」在翻页模式下记的是「第几页」，可书签页点进来时
//   `bookmarks_page._open()` 只把章节传给了 `ReaderPage`，没把页号带进去，
//   于是无论点哪个书签都落在「阅读进度页 / 第 1 页」，而不是书签记录的那页。
//   「点第 37 页的书签，进去却在第 1 页」就是这个。
//
// 修法：新增 `ReaderPage.startPage` + 抽成纯函数 `readerInitialPageIndex`，
// 让「初始落第几页」有三档优先级并集中在一处判定。本文件钉住这段判定逻辑。
//
// 判别力：把 `readerInitialPageIndex` 改回「永远 0」或漏掉 `chapter ==
// bookmarkChapter` 的守卫，下面的用例立刻红。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader_page.dart';

void main() {
  group('readerInitialPageIndex · 书签页号优先', () {
    test('书签所在章：用书签页号，压过阅读进度', () {
      expect(
        readerInitialPageIndex(
          chapter: 12,
          bookmarkChapter: 12,
          startPage: 37,
          restoreProgress: true,
          savedPage: 5,
        ),
        37,
      );
    });

    test('书签页号 = 0（滚动模式/第 1 页）不干预，仍按阅读进度', () {
      // 滚动模式下 pageIndex 恒为 0，进来应恢复进度，而不是被按到第 0 页
      expect(
        readerInitialPageIndex(
          chapter: 3,
          bookmarkChapter: 3,
          startPage: 0,
          restoreProgress: true,
          savedPage: 8,
        ),
        8,
      );
    });

    test('startPage 为空：退回阅读进度逻辑', () {
      expect(
        readerInitialPageIndex(
          chapter: 3,
          bookmarkChapter: 3,
          startPage: null,
          restoreProgress: true,
          savedPage: 8,
        ),
        8,
      );
    });
  });

  group('readerInitialPageIndex · 章不匹配不能乱用书签页号', () {
    test('书签在别的章、当前是恢复进度章：用进度页，不用书签页号', () {
      // 例如：用户在详情页继续阅读（恢复第 20 章第 5 页），但 startPage
      // 残留的是另一章书签的 37 —— 绝不能翻到第 37 页。
      expect(
        readerInitialPageIndex(
          chapter: 20,
          bookmarkChapter: 7,
          startPage: 37,
          restoreProgress: true,
          savedPage: 5,
        ),
        5,
      );
    });

    test('书签在别的章、且不是恢复章：回第 0 页', () {
      expect(
        readerInitialPageIndex(
          chapter: 20,
          bookmarkChapter: 7,
          startPage: 37,
          restoreProgress: false,
          savedPage: 5,
        ),
        0,
      );
    });
  });

  group('readerInitialPageIndex · 普通打开', () {
    test('不恢复、无书签：第 0 页', () {
      expect(
        readerInitialPageIndex(
          chapter: 0,
          bookmarkChapter: 0,
          startPage: null,
          restoreProgress: false,
          savedPage: 99,
        ),
        0,
      );
    });

    test('恢复但落盘页号为负（脏数据）：夹回第 0 页', () {
      expect(
        readerInitialPageIndex(
          chapter: 2,
          bookmarkChapter: 2,
          startPage: null,
          restoreProgress: true,
          savedPage: -3,
        ),
        0,
      );
    });
  });
}
