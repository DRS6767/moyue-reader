/// 「最近删除 / 可撤销」数据层（`RecentDeletes`）回归。
///
/// 对应验收口径第 4 条：删除要可撤销或进最近删除，连续删除、恢复、离页、异常都要能兜住，
/// 并且恢复时不许覆盖用户后来在原位置放的新内容。
/// 这里只测纯数据层（不碰任何真实用户数据）：记录、限额淘汰、单条恢复、
/// 恢复中互斥、失败重试、stage 暂存与回滚、启动清理遗留暂存目录。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/recent_deletes.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('recent_deletes_test_');
  });

  tearDown(() async {
    try {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    } catch (_) {
      // Windows 上偶发占用时不阻塞其它用例；系统会清临时目录。
    }
  });

  RecentDeletes fresh() => RecentDeletes();

  group('record', () {
    test('新条目放最前，通知监听者并回调 onDeleted', () {
      final rd = fresh();
      var notified = 0;
      rd.addListener(() => notified++);
      DeletedItem? lastDeleted;
      rd.onDeleted = (item) => lastDeleted = item;

      rd.record('书签 A', () async {});
      rd.record('书签 B', () async {});

      expect(rd.items.map((e) => e.label).toList(), ['书签 B', '书签 A']);
      expect(notified, 2);
      expect(lastDeleted?.label, '书签 B');
      expect(rd.restored.value, 0);
    });

    test('超过上限 30 条时淘汰最旧的一条并调用它的 discard', () async {
      final rd = fresh();
      final discarded = <String>[];
      for (var i = 0; i < RecentDeletes.limit + 1; i++) {
        rd.record(
          'item $i',
          () async {},
          discard: () async {
            discarded.add('item $i');
          },
        );
      }
      await Future<void>.delayed(Duration.zero);

      expect(rd.items.length, RecentDeletes.limit);
      expect(
        rd.items.any((e) => e.label == 'item 0'),
        isFalse,
        reason: '第 31 条进来时应淘汰最旧的 item 0',
      );
      expect(rd.items.first.label, 'item ${RecentDeletes.limit}');
      expect(discarded, ['item 0']);
    });
  });

  group('restore', () {
    test('成功：执行恢复动作、移除条目、restored 计数 +1', () async {
      final rd = fresh();
      var calls = 0;
      rd.record('书签 A', () async => calls++);
      final item = rd.items.single;

      expect(await rd.restore(item), isTrue);
      expect(calls, 1);
      expect(rd.items, isEmpty);
      expect(rd.restored.value, 1);
      expect(item.failed, isFalse);
      expect(item.restoring, isFalse);
    });

    test('失败：标记 failed、条目保留、修好后可重试成功', () async {
      final rd = fresh();
      var shouldFail = true;
      rd.record('书签 A', () async {
        if (shouldFail) throw StateError('磁盘写入失败（模拟）');
      });
      final item = rd.items.single;

      expect(await rd.restore(item), isFalse);
      expect(item.failed, isTrue);
      expect(rd.items.contains(item), isTrue, reason: '失败后不能把条目丢掉');

      shouldFail = false;
      expect(await rd.restore(item), isTrue);
      expect(rd.items, isEmpty);
      expect(rd.restored.value, 1);
    });

    test('已有条目在恢复中时拒绝并发的第二次恢复', () async {
      final rd = fresh();
      final gate = Completer<void>();
      rd.record('慢恢复', () => gate.future);
      rd.record('快恢复', () async {});
      final slow = rd.items[1];
      final fast = rd.items[0];

      final pending = rd.restore(slow);
      await Future<void>.delayed(Duration.zero);
      expect(slow.restoring, isTrue);

      expect(
        await rd.restore(fast),
        isFalse,
        reason: '同一时间只允许一条恢复在跑（恢复里可能弹确认框/搬文件）',
      );
      expect(rd.items.contains(fast), isTrue);

      gate.complete();
      expect(await pending, isTrue);
      expect(await rd.restore(fast), isTrue);
    });

    test('同一个条目不能重复恢复（已移除后第二次返回 false）', () async {
      final rd = fresh();
      var calls = 0;
      rd.record('书签 A', () async => calls++);
      final item = rd.items.single;

      expect(await rd.restore(item), isTrue);
      expect(await rd.restore(item), isFalse);
      expect(calls, 1);
    });
  });

  group('stage（真文件移入暂存区）', () {
    test('移走文件后可恢复回原路径，内容不变，暂存目录被清掉', () async {
      final rd = fresh();
      await rd.init(tmp);
      final file = File('${tmp.path}${Platform.pathSeparator}book.txt')
        ..writeAsStringSync('hello');

      final count = await rd.stage('本地书', [file]);
      expect(count, 1);
      expect(file.existsSync(), isFalse, reason: '原路径应已移走');
      expect(rd.items.length, 1);
      expect(rd.items.first.label, '本地书');

      expect(await rd.restore(rd.items.first), isTrue);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), 'hello');

      final stashRoot = Directory(
        '${tmp.path}${Platform.pathSeparator}.recent-deletes',
      );
      if (stashRoot.existsSync()) {
        final leftovers = stashRoot.listSync().whereType<Directory>().where(
          (d) => d.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .last
              .startsWith('undo_'),
        );
        expect(leftovers, isEmpty, reason: '恢复完成后暂存目录应被删除');
      }
    });

    test('多个文件 + 目录一次暂存，恢复后全部回原位', () async {
      final rd = fresh();
      await rd.init(tmp);
      final f1 = File('${tmp.path}${Platform.pathSeparator}a.txt')
        ..writeAsStringSync('A');
      final f2 = File('${tmp.path}${Platform.pathSeparator}b.txt')
        ..writeAsStringSync('B');
      final dir = Directory('${tmp.path}${Platform.pathSeparator}images')
        ..createSync();
      File('${dir.path}${Platform.pathSeparator}p1.bin')
          .writeAsBytesSync([1, 2, 3]);

      final count = await rd.stage('批量', [f1, f2, dir]);
      expect(count, 3);
      expect(f1.existsSync() || f2.existsSync() || dir.existsSync(), isFalse);

      expect(await rd.restore(rd.items.first), isTrue);
      expect(f1.readAsStringSync(), 'A');
      expect(f2.readAsStringSync(), 'B');
      expect(
        File('${dir.path}${Platform.pathSeparator}p1.bin').readAsBytesSync(),
        [1, 2, 3],
      );
    });

    test('原位置已有新内容时拒绝恢复：不覆盖新文件，条目保留并标记 failed', () async {
      final rd = fresh();
      await rd.init(tmp);
      final file = File('${tmp.path}${Platform.pathSeparator}book.txt')
        ..writeAsStringSync('old');
      await rd.stage('本地书', [file]);

      // 用户后来又下载了一份同名的新版本。
      file.writeAsStringSync('new');
      final item = rd.items.single;

      expect(await rd.restore(item), isFalse);
      expect(item.failed, isTrue);
      expect(rd.items.contains(item), isTrue);
      expect(file.readAsStringSync(), 'new', reason: '绝不能拿旧书覆盖用户的新同名文件');
    });

    test('空输入（没有实体）返回 0 且不记录条目', () async {
      final rd = fresh();
      await rd.init(tmp);
      expect(await rd.stage('空', const []), 0);
      expect(rd.items, isEmpty);
    });

    test('不存在的路径被跳过，不影响同批其它实体', () async {
      final rd = fresh();
      await rd.init(tmp);
      final good = File('${tmp.path}${Platform.pathSeparator}good.txt')
        ..writeAsStringSync('ok');
      final ghost = File('${tmp.path}${Platform.pathSeparator}ghost.txt');

      final count = await rd.stage('混合', [good, ghost]);
      expect(count, 1);
      expect(good.existsSync(), isFalse);
      expect(await rd.restore(rd.items.single), isTrue);
      expect(good.readAsStringSync(), 'ok');
    });

    test('链接实体被拒绝暂存，并把已移走的文件放回原位后抛出', () async {
      final rd = fresh();
      await rd.init(tmp);
      final good = File('${tmp.path}${Platform.pathSeparator}good2.txt')
        ..writeAsStringSync('ok');
      final link = Link('${tmp.path}${Platform.pathSeparator}link2');
      try {
        link.createSync(good.path);
      } on FileSystemException {
        // 没有创建符号链接的权限（Windows 未开开发者模式）时跳过这个用例。
        return;
      }

      await expectLater(rd.stage('含链接', [good, link]), throwsStateError);
      expect(good.existsSync(), isTrue, reason: '中途失败要把已移走的文件放回原位');
      expect(good.readAsStringSync(), 'ok');
    });
  });

  group('init', () {
    test('清理上次遗留的 undo_* 暂存目录，其它目录原样保留', () async {
      final root = Directory(
        '${tmp.path}${Platform.pathSeparator}.recent-deletes',
      );
      final stale = Directory(
        '${root.path}${Platform.pathSeparator}undo_abc123',
      )..createSync(recursive: true);
      File('${stale.path}${Platform.pathSeparator}0')
          .writeAsStringSync('staged');
      final keep = Directory('${root.path}${Platform.pathSeparator}keep')
        ..createSync(recursive: true);

      final rd = fresh();
      await rd.init(tmp);

      expect(stale.existsSync(), isFalse, reason: '上次会话的暂存文件不能一直占着空间');
      expect(keep.existsSync(), isTrue, reason: '不是 undo_ 前缀的目录不碰');
    });
  });
}
