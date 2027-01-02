// 「最近删除 / 撤销」契约测试。
//
// 用户路径：长按书 → 移出书架（或多选批量移除 / 删书签 / 删划线 / 清空搜索历史 /
// 清空阅读历史）→ 底部弹「撤销」→ 点一下就原样回来。
//
// 这里锁住的不只是「点了能回来」，而是几件容易在实现里偷懒的事：
//  · 恢复的是**原内容**：书架上的位置（不是追加到末尾）、阅读进度、置顶、分组、
//    书签备注、划线里写下的想法，一个字都不能丢；
//  · 连续删除：连删好几样，后删的先撤，再撤前一条，顺序仍然对；
//  · 已经手动加回来的不覆盖：用户重新加了同一本（进度更新过），撤销不能把它改回旧的；
//  · 移除不删文件：toc/ 还在，撤销之后 `ensureToc` 照样能把章节表读回来；
//  · 重启：快照写进 state.json，杀进程重开之后「最近删除」还在，仍然能恢复；
//  · 坏数据不拖垮启动，未知/失效记录点了只返回 null 不抛错。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/bus.dart';
import 'package:moyue_reader/core/undo_ui.dart';
import 'package:moyue_reader/data/app_history.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/undo_records.dart';

Book _book(String name, {String source = 'https://s.example'}) => Book(
      name: name,
      author: '某作者',
      bookUrl: '/b/$name',
      sourceUrl: source,
      sourceName: '源',
    );

List<Chapter> _chs(int n) => [
      for (var i = 0; i < n; i++) Chapter(name: '第${i + 1}章', url: '/c/$i'),
    ];

ShelfItem _item(
  String name, {
  int chapterCount = 100,
  int chapterIndex = 0,
  bool pinned = false,
  String group = '',
}) =>
    ShelfItem(
      book: _book(name),
      chapterCount: chapterCount,
      chapterIndex: chapterIndex,
      pinned: pinned,
      group: group,
    );

Bookmark _bm(String book, int ch, String note) => Bookmark(
      bookId: _book(book).id,
      bookName: book,
      sourceName: '源',
      chapterIndex: ch,
      chapterName: '第${ch + 1}章',
      pageIndex: 2,
      note: note,
      createdAt: 1700000000000 + ch,
    );

UnderlineMark _mark(String book, int ch, int line, String text, String note) =>
    UnderlineMark(
      bookId: _book(book).id,
      bookName: book,
      chapterIndex: ch,
      chapterName: '第${ch + 1}章',
      lineIndex: line,
      text: text,
      note: note,
      createdAt: 1700000000000 + line,
    );

void main() {
  group('书架移除：单删撤销', () {
    test('恢复原位、内容一字不差（进度 / 置顶 / 分组 / 章数）', () async {
      final a = AppState();
      a.shelf.addAll([
        _item('甲', chapterIndex: 3).copyWith(pinned: true),
        _item('乙', chapterIndex: 57, chapterCount: 300, group: '睡前'),
        _item('丙', chapterIndex: 1),
      ]);
      final target = a.shelf[1];
      final rec = await a.removeFromShelf(target.book);
      expect(rec, isNotNull);
      expect(rec!.kind, UndoKind.shelf);
      expect(a.shelf.map((e) => e.book.name), ['甲', '丙']);
      expect(a.recentDeletes.length, 1);

      final done = await a.undoDelete(rec);
      expect(done, isNotNull);
      expect(a.shelf.map((e) => e.book.name), ['甲', '乙', '丙'],
          reason: '撤销必须插回原来的位次，而不是追加到末尾');
      final back = a.shelf[1];
      expect(back.book.id, target.book.id);
      expect(back.chapterIndex, 57);
      expect(back.chapterCount, 300);
      expect(back.group, '睡前');
      expect(back.pinned, false);
      expect(a.shelf[0].pinned, true, reason: '别的书不能被顺手改掉');
      expect(a.recentDeletes, isEmpty, reason: '撤销完这条记录要消费掉');
    });

    test('不传 record 时撤销最近一条', () async {
      final a = AppState();
      a.shelf.addAll([_item('甲'), _item('乙')]);
      await a.removeFromShelf(_book('甲'));
      await a.removeFromShelf(_book('乙'));
      expect(a.shelf, isEmpty);
      expect(a.lastDelete!.label, '《乙》');
      await a.undoDelete();
      expect(a.shelf.map((e) => e.book.name), ['乙']);
      await a.undoDelete();
      expect(a.shelf.map((e) => e.book.name), ['甲', '乙']);
      expect(await a.undoDelete(), isNull, reason: '空栈再撤返回 null，不抛错');
    });
  });

  group('书架移除：批量撤销与连续删除', () {
    test('批量（不连续位置）撤销后相对顺序不变', () async {
      final a = AppState();
      a.shelf.addAll([
        for (var i = 0; i < 5; i++) _item('书$i', chapterIndex: i * 10),
      ]);
      // 选 0、2、4 三本（中间夹着没删的 1、3）
      final ids = {a.shelf[0].book.id, a.shelf[2].book.id, a.shelf[4].book.id};
      final rec = await a.removeShelfItems(ids);
      expect(rec, isNotNull);
      expect(rec!.count, 3);
      expect(a.shelf.map((e) => e.book.name), ['书1', '书3']);

      await a.undoDelete(rec);
      expect(
        a.shelf.map((e) => e.book.name),
        ['书0', '书1', '书2', '书3', '书4'],
      );
      expect(
        [for (final e in a.shelf) e.chapterIndex],
        [0, 10, 20, 30, 40],
      );
    });

    test('连续删两次：先撤后删的那条，再撤前一条，两条都在原位', () async {
      final a = AppState();
      a.shelf.addAll([_item('甲'), _item('乙'), _item('丙')]);
      final r1 = await a.removeFromShelf(_book('甲'));
      final r2 = await a.removeFromShelf(_book('丙'));
      expect(a.shelf.map((e) => e.book.name), ['乙']);
      expect(a.recentDeletes.length, 2);

      await a.undoDelete(); // 最近一条 = 丙
      expect(a.shelf.map((e) => e.book.name), ['乙', '丙']);
      await a.undoDelete(r1); // 再撤更早的甲
      expect(a.shelf.map((e) => e.book.name), ['甲', '乙', '丙']);
    });

    test('删空整架再撤销：全部回来', () async {
      final a = AppState();
      a.shelf.addAll([_item('甲'), _item('乙')]);
      final rec = await a.removeShelfItems(a.shelf.map((e) => e.book.id).toSet());
      expect(a.shelf, isEmpty);
      await a.undoDelete(rec);
      expect(a.shelf.map((e) => e.book.name), ['甲', '乙']);
    });

    test('移出后手动加回同一本（进度更新）：撤销保留新条目，不覆盖，同批其它照常恢复', () async {
      final a = AppState();
      a.shelf.addAll([_item('甲', chapterIndex: 5), _item('乙', chapterIndex: 9)]);
      final rec = await a.removeShelfItems(
        {_book('甲').id, _book('乙').id},
      );
      // 删完用户自己又加回「甲」，进度已经读到 88
      await a.addToShelf(_book('甲'), chapterCount: 100, chapterIndex: 88);
      expect(a.shelf.single.chapterIndex, 88);

      await a.undoDelete(rec);
      expect(a.shelf.map((e) => e.book.name), ['甲', '乙']);
      expect(a.shelf[0].chapterIndex, 88, reason: '不能把更新的阅读进度用旧快照盖回去');
      expect(a.shelf[1].chapterIndex, 9, reason: '同批其它本应照常恢复');
    });

    test('内容全都在了：撤销返回 null、记录被消费，不再留僵尸项', () async {
      final a = AppState();
      a.shelf.add(_item('甲'));
      final rec = await a.removeFromShelf(_book('甲'));
      await a.addToShelf(_book('甲'), chapterCount: 10);
      expect(await a.undoDelete(rec), isNull);
      expect(a.recentDeletes, isEmpty);
      expect(a.shelf.single.chapterCount, 10);
    });

    test('移除不碰文件：toc 章节表还在，撤销后 ensureToc 能读回整张目录', () async {
      final dir = await Directory.systemTemp.createTemp('maodie_undo_toc_');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      final a = AppState();
      await a.init(dir);
      await a.addToShelf(_book('甲'), chapters: _chs(12), chapterIndex: 4);
      await a.save();
      final tocDir = Directory('${dir.path}/toc');
      final before = tocDir.listSync().length;
      expect(before, 1, reason: '章节表应独立落盘到 toc/');

      final rec = await a.removeFromShelf(_book('甲'));
      await a.save();
      expect(a.shelf, isEmpty);
      expect(tocDir.listSync().length, before, reason: '移出书架不能删 toc 文件');

      await a.undoDelete(rec);
      final back = a.shelf.single;
      expect(back.chapterIndex, 4);
      final loaded = await a.ensureToc(back);
      expect(loaded.chapters.length, 12, reason: 'toc 文件还在，撤销后目录应完整读回');
      expect(loaded.chapters.first.name, '第1章');
    });

    test('没命中任何 id：不产生记录、不改书架', () async {
      final a = AppState();
      a.shelf.add(_item('甲'));
      expect(await a.removeShelfItems({'不存在'}), isNull);
      expect(a.shelf.length, 1);
      expect(a.recentDeletes, isEmpty);
    });
  });

  group('书签 / 划线：删除撤销', () {
    test('删书签（带备注）：撤销恢复备注与原来的位次', () async {
      final a = AppState();
      await a.toggleBookmark(_bm('甲', 1, '开头这句'));
      await a.toggleBookmark(_bm('甲', 2, '中间那句'));
      await a.toggleBookmark(_bm('甲', 3, '结尾那句'));
      final target = a.bookmarks[1]; // 中间那条
      expect(target.note, '中间那句');
      final rec = await a.removeBookmark(target);
      expect(rec, isNotNull);
      expect(a.bookmarks.length, 2);
      expect(a.bookmarksOf(_book('甲').id).length, 2);

      await a.undoDelete(rec);
      expect(a.bookmarks.length, 3);
      expect(a.bookmarks[1].id, target.id);
      expect(a.bookmarks[1].note, '中间那句');
      expect(a.bookmarks[1].pageIndex, 2);
    });

    test('点书签图标取消（toggle）也进最近删除', () async {
      final a = AppState();
      final bm = _bm('甲', 1, '备注');
      await a.toggleBookmark(bm);
      await a.toggleBookmark(bm); // 取消
      expect(a.bookmarks, isEmpty);
      expect(a.recentDeletes.length, 1);
      await a.undoDelete();
      expect(a.bookmarks.single.note, '备注');
    });

    test('删划线（带想法）：撤销后想法与段落原文都还在', () async {
      final a = AppState();
      final m1 = _mark('甲', 3, 10, '第一段原文', '写下的想法');
      final m2 = _mark('甲', 3, 11, '第二段原文', '');
      await a.toggleUnderline(m1);
      await a.toggleUnderline(m2);
      final rec = await a.removeUnderline(m1);
      expect(rec, isNotNull);
      expect(a.underlines.length, 1);
      expect(a.hasUnderline(_book('甲').id, 3, 10), false);

      await a.undoDelete(rec);
      final back = a.underlineAt(_book('甲').id, 3, 10);
      expect(back, isNotNull);
      expect(back!.text, '第一段原文');
      expect(back.note, '写下的想法', reason: '划线里的想法不能丢');
      expect(a.underlines.length, 2);
    });

    test('不存在的书签 / 划线：返回 null，不产生空记录', () async {
      final a = AppState();
      expect(await a.removeBookmark(_bm('不存在', 0, '')), isNull);
      expect(await a.removeUnderline(_mark('不存在', 0, 0, '', '')), isNull);
      expect(a.recentDeletes, isEmpty);
    });
  });

  group('搜索历史：单删 / 清空撤销', () {
    test('清空后撤销：整栏按原顺序回来，互不串栏', () async {
      final a = AppState();
      for (final k in ['斗破', '诡秘', '凡修']) {
        await a.addHistory(k, scope: 'novel');
        await a.addHistory('漫画$k', scope: 'comic');
      }
      final rec = await a.clearHistory(scope: 'novel');
      expect(rec, isNotNull);
      expect(a.historyOf('novel'), isEmpty);
      expect(a.historyOf('comic').length, 3, reason: '别的范围不能被牵连');
      expect(a.history, isEmpty, reason: '顶层镜像 history 同步清空');

      await a.undoDelete(rec);
      expect(a.historyOf('novel'), ['凡修', '诡秘', '斗破']);
      expect(a.history, ['凡修', '诡秘', '斗破']);
      expect(a.historyOf('comic').length, 3);
    });

    test('单删一条后撤销：插回原位（不是顶到最前）', () async {
      final a = AppState();
      for (final k in ['一', '二', '三']) {
        await a.addHistory(k);
      }
      final rec = await a.removeHistory('二');
      expect(a.history, ['三', '一']);
      await a.undoDelete(rec);
      expect(a.history, ['三', '二', '一']);
    });

    test('清空后用户已经搜了新词：撤销合并保留新词，不丢任何一条', () async {
      final a = AppState();
      for (final k in ['旧1', '旧2']) {
        await a.addHistory(k);
      }
      final rec = await a.clearHistory();
      await a.addHistory('新词');
      await a.undoDelete(rec);
      final h = a.historyOf('novel');
      expect(h.contains('新词'), true);
      expect(h.contains('旧1'), true);
      expect(h.contains('旧2'), true);
      expect(h.toSet().length, h.length, reason: '不能出现重复词');
      expect(h.length <= 20, true);
    });
  });

  group('重启 / 坏数据 / 上限', () {
    test('state.json 持久化：重开之后仍能撤销，撤销结果也落盘', () async {
      final dir = await Directory.systemTemp.createTemp('maodie_undo_dir_');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      final a1 = AppState();
      await a1.init(dir);
      await a1.addToShelf(_book('甲'), chapterCount: 50, chapterIndex: 12);
      await a1.addToShelf(_book('乙'), chapterCount: 50, chapterIndex: 3);
      await a1.toggleBookmark(_bm('甲', 7, '重开后还我'));
      await a1.addHistory('搜索词A');
      final orderBefore = a1.shelf.map((e) => e.book.name).toList();
      final recShelf = await a1.removeFromShelf(_book('乙'));
      final recBm = await a1.removeBookmark(a1.bookmarks.single);
      final recHist = await a1.clearHistory();
      expect(recShelf, isNotNull);
      expect(recBm, isNotNull);
      expect(recHist, isNotNull);

      // 「杀进程重开」：同一目录新建一个 AppState
      final a2 = AppState();
      await a2.init(dir);
      expect(a2.shelf.map((e) => e.book.name),
          orderBefore.where((n) => n != '乙').toList());
      expect(a2.bookmarks, isEmpty);
      expect(a2.historyOf('novel'), isEmpty);
      expect(a2.recentDeletes.length, 3);
      expect(a2.recentDeletes.map((r) => r.kind),
          [UndoKind.searchHistory, UndoKind.bookmark, UndoKind.shelf]);

      // 重开之后从「最近删除」恢复
      await a2.undoDelete(a2.recentDeletes[2]); // 书架
      await a2.undoDelete(a2.recentDeletes[1]); // 书签
      await a2.undoDelete(a2.recentDeletes[0]); // 搜索历史
      expect(a2.shelf.map((e) => e.book.name), orderBefore);
      expect(
        a2.shelf.firstWhere((e) => e.book.name == '乙').chapterIndex,
        3,
      );
      expect(a2.bookmarks.single.note, '重开后还我');
      expect(a2.historyOf('novel'), ['搜索词A']);
      expect(a2.recentDeletes, isEmpty);

      final a3 = AppState();
      await a3.init(dir);
      expect(a3.shelf.map((e) => e.book.name), orderBefore);
      expect(a3.bookmarks.single.note, '重开后还我');
      expect(a3.recentDeletes, isEmpty, reason: '已撤销的记录不能再出现在重启后');
    });

    test('坏记录 / 旧记录：加载不崩，过期被丢，未知类型撤销返回 null', () async {
      final dir = await Directory.systemTemp.createTemp('maodie_undo_bad_');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      final now = DateTime.now().millisecondsSinceEpoch;
      final good = UndoRecord(
        id: '$now-shelf-0',
        kind: UndoKind.shelf,
        label: '《甲》',
        at: now,
        items: [
          {'id': _book('甲').id, 'index': 0, 'item': _item('甲').toJson()},
        ],
      );
      final expired = UndoRecord(
        id: '${now - UndoPolicy.ttlMs - 1000}-shelf-1',
        kind: UndoKind.shelf,
        label: '《旧》',
        at: now - UndoPolicy.ttlMs - 1000,
        items: [
          {'id': _book('旧').id, 'index': 0, 'item': _item('旧').toJson()},
        ],
      );
      await File('${dir.path}/state.json').writeAsString(
        jsonEncode(<String, dynamic>{
          'v': 2,
          'shelf': <Object?>[],
          'history': <Object?>[],
          'bookmarks': <Object?>[],
          'underlines': <Object?>[],
          'recentDeletes': <Object?>[
            good.toJson(),
            expired.toJson(),
            {'id': '坏', 'kind': 'no_such_kind', 'at': 1, 'items': []},
            {
              'id': '',
              'kind': 'shelf',
              'at': 1,
              'items': [<String, dynamic>{}],
            },
            '不是对象',
            {'id': '缺字段', 'kind': 'shelf', 'at': '$now', 'items': [{}]},
          ],
        }),
      );
      final a = AppState();
      await a.init(dir); // 不抛错
      expect(a.recentDeletes.length, 1, reason: '只留未过期、结构完整的那条');
      expect(a.recentDeletes.single.label, '《甲》');

      // 伪造一条不认识的 kind 记录直接喂给 undoDelete
      final fake = UndoRecord.tryParse({
        'id': 'x',
        'kind': 'removedInFuture',
        'at': now,
        'items': [
          {'a': 1}
        ],
      });
      expect(fake, isNull, reason: '未知类型在解析阶段就丢掉');
      expect(await a.undoDelete(), isNotNull);
      expect(a.shelf.single.book.name, '甲');
    });

    test('最多保留 UndoPolicy.maxItems 条：再多删几个，最老的被挤掉', () async {
      final a = AppState();
      final n = UndoPolicy.maxItems + 5;
      for (var i = 0; i < n; i++) {
        a.shelf.add(_item('书$i'));
        await a.removeFromShelf(_book('书$i'));
      }
      expect(a.recentDeletes.length, UndoPolicy.maxItems);
      expect(a.recentDeletes.first.label, '《书${n - 1}》');
      expect(a.recentDeletes.last.label, '《书${n - UndoPolicy.maxItems}》');
    });
  });

  group('阅读历史：清空撤销', () {
    setUp(() async => AppHistory.instance.resetForTest());
    tearDown(() async => AppHistory.instance.resetForTest());

    test('清空返回被清掉的整份条目，restoreAll 原样放回（含时间顺序）', () async {
      final h = AppHistory.instance;
      h.recordBook(_book('甲'), kind: HistoryKind.novel, chapterIndex: 2);
      h.recordBook(_book('乙'), kind: HistoryKind.novel, chapterIndex: 9);
      h.recordPdf(path: '/tmp/a.pdf', title: '论文A', pageIndex: 3, pageCount: 20);
      expect(h.count, 3);

      final removed = await h.clear();
      expect(removed.length, 3);
      expect(h.count, 0);

      final n = h.restoreAll(removed);
      expect(n, 3);
      expect(h.count, 3);
      final pdf = h.entries.firstWhere((e) => e.path == '/tmp/a.pdf');
      expect(pdf.pageIndex, 3);
      expect(h.entries.firstWhere((e) => e.title == '甲').chapterIndex, 2);
    });

    test('清空后同书又读了新进度：撤销保留新进度，其余条目照常回来', () async {
      final h = AppHistory.instance;
      h.recordBook(_book('甲'), kind: HistoryKind.novel, chapterIndex: 2);
      h.recordBook(_book('乙'), kind: HistoryKind.novel, chapterIndex: 9);
      final removed = await h.clear();
      h.recordBook(_book('甲'), kind: HistoryKind.novel, chapterIndex: 77);

      final n = h.restoreAll(removed);
      expect(n, 1, reason: '甲已有新记录，跳过；乙恢复');
      expect(h.count, 2);
      expect(h.entries.firstWhere((e) => e.title == '甲').chapterIndex, 77);
      expect(h.entries.firstWhere((e) => e.title == '乙').chapterIndex, 9);
    });

    test('空历史清空：返回空表、restoreAll 返回 0，不抛错', () async {
      final h = AppHistory.instance;
      expect(await h.clear(), isEmpty);
      expect(h.restoreAll(const []), 0);
    });
  });

  group('撤销提示条', () {
    testWidgets('显示文案与撤销按钮；点撤销调用恢复，并提示结果', (tester) async {
      UndoRecord? asked;
      await tester.pumpWidget(
        MaterialApp(
          scaffoldMessengerKey: rootMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      final rec = UndoRecord(
        id: '1',
        kind: UndoKind.shelf,
        label: '《甲》',
        at: 1,
        items: [
          {'id': 'x'}
        ],
      );
      showUndoSnack(
        rec: rec,
        message: '已将《甲》移出书架',
        onUndo: (r) async {
          asked = r;
          return r;
        },
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已将《甲》移出书架'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);

      await tester.tap(find.text('撤销'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(asked?.id, '1');
      expect(find.textContaining('已恢复'), findsOneWidget);
    });

    testWidgets('恢复失败（onUndo 返回 null）：提示「已无法恢复」', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          scaffoldMessengerKey: rootMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      final rec = UndoRecord(
        id: '2',
        kind: UndoKind.bookmark,
        label: '书签 · 《甲》',
        at: 1,
        items: [
          {'id': 'y'}
        ],
      );
      showUndoSnack(
        rec: rec,
        message: '已删除书签',
        onUndo: (r) async => null,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('撤销'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('无法恢复'), findsOneWidget);
    });
  });
}
