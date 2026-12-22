/// AI 产物的「原地改」与「按名字找」。
///
/// 这两件事都是**改名/改内容**的语义：错了不会报错，只会让用户的稿件越改越多、
/// 或者改错了文件。所以逐条钉住：id 不变、旧文件删干净、append 不丢原文、
/// 超限不落盘。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/artifact_store.dart';

void main() {
  late Directory tmp;
  final store = ArtifactStore.instance;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('artifact_update_');
    await store.useDirForTest(tmp);
  });

  tearDown(() async {
    store.resetForTest();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  group('按名字找文件', () {
    test('id、完整名、不带扩展名、片段都能命中', () async {
      final a = await store.save(name: '第1章 落雪.md', content: '雪落下来。');
      final b = await store.save(name: '第2章 归途.md', content: '他回去了。');

      expect(store.match(a.id).single.id, a.id);
      expect(store.match('第1章 落雪.md').single.id, a.id);
      expect(store.match('第1章 落雪').single.id, a.id);
      expect(store.match('归途').single.id, b.id);
      // 书名号、空格、标点都不影响
      expect(store.match('《第1章 落雪》').single.id, a.id);
    });

    test('只给片段而命中多个：全部返回，交给调用方报歧义', () async {
      await store.save(name: '第1章 落雪.md', content: 'a');
      await store.save(name: '第1章 旧稿.md', content: 'b');
      final hits = store.match('第1章');
      expect(hits.length, 2);
    });

    test('找不到就是空的，不许瞎猜一个最像的', () async {
      await store.save(name: '第1章 落雪.md', content: 'a');
      expect(store.match('第9章'), isEmpty);
      expect(store.match(''), isEmpty);
      expect(store.match('   '), isEmpty);
    });

    test('完整名优先于片段：两个都有「第1章」时仍能精确指定', () async {
      final a = await store.save(name: '第1章 落雪.md', content: 'a');
      await store.save(name: '第1章 落雪 废稿.md', content: 'b');
      expect(store.match('第1章 落雪').single.id, a.id);
    });
  });

  group('原地改', () {
    test('替换：id 与路径不变，内容换掉，排到最前', () async {
      final a = await store.save(name: '第1章.md', content: '旧内容');
      await store.save(name: '第2章.md', content: '别的');
      await Future<void>.delayed(const Duration(milliseconds: 2));

      final next = await store.update(a, content: '新内容');
      expect(next.id, a.id);
      expect(next.path, a.path);
      expect(await File(next.path).readAsString(), '新内容');
      expect(next.name, '第1章.md');
      // 落盘的是 utf8 字节数（3 个汉字 = 9 字节），不是字符数
      expect(next.bytes, 9);
      expect(store.items.first.id, a.id);
      expect(store.items.length, 2, reason: '不能多出一个副本');
    });

    test('追加：接在原文后面，不是覆盖', () async {
      final a = await store.save(name: '第1章.md', content: '上');
      final next = await store.update(a, content: '下', append: true);
      expect(await File(next.path).readAsString(), '上下');
    });

    test('改名：文件跟着换路径，旧文件删干净', () async {
      final a = await store.save(name: '第1章.md', content: '正文');
      final oldPath = a.path;
      final next = await store.update(a, name: '第1章 落雪', content: '正文');

      expect(next.name, '第1章 落雪.md', reason: '没扩展名要补 .md');
      expect(next.path, isNot(oldPath));
      expect(await File(next.path).exists(), isTrue);
      expect(await File(oldPath).exists(), isFalse, reason: '旧文件不能留成孤儿');
      expect(store.items.length, 1);
    });

    test('超过 8MB 直接拒写，磁盘上的旧内容一个字不动', () async {
      final a = await store.save(name: 'big.md', content: '原文');
      final huge = 'a' * (ArtifactStore.maxBytes + 1);
      await expectLater(
        store.update(a, content: huge, append: true),
        throwsA(isA<ArtifactTooLarge>()),
      );
      expect(await File(a.path).readAsString(), '原文');
    });

    test('更新后索引落盘：重启还能读到新内容', () async {
      final a = await store.save(name: '第1章.md', content: '一');
      await store.update(a, content: '二');
      await store.reloadForTest();
      expect(store.items.single.id, a.id);
      expect(await File(store.items.single.path).readAsString(), '二');
    });
  });

  group('改稿时的几个坑', () {
    test('只改名、不给 content：正文必须原样保留（不能被空串抹掉）', () async {
      final a = await store.save(name: '第1章.md', content: '一整章的正文');
      final next = await store.update(a, name: '第1章 落雪');
      expect(next.name, '第1章 落雪.md');
      expect(await File(next.path).readAsString(), '一整章的正文');
    });

    test('同名再存一次：自动加 (2)，列表里不会出现两个一样的名字', () async {
      final a = await store.save(name: '第1章.md', content: '一');
      final b = await store.save(name: '第1章.md', content: '二');
      expect(a.name, '第1章.md');
      expect(b.name, '第1章(2).md');
      expect(await store.save(name: '第1章.md', content: '三'), isNotNull);
      expect(store.items.map((x) => x.name).toSet().length, 3);
    });

    test('改名撞上已有文件：自动加序号，不制造同名副本', () async {
      final a = await store.save(name: '第1章.md', content: '一');
      await store.save(name: '第2章.md', content: '二');
      final next = await store.update(a, name: '第2章');
      expect(next.name, '第2章(2).md');
      // 改成自己现在的名字：不动，也不加序号
      final same = await store.update(next, name: next.name);
      expect(same.name, '第2章(2).md');
    });

    test('写到一半断电也不该留下半个文件：同目录不再有 .tmp 残留', () async {
      final a = await store.save(name: '第1章.md', content: '正文');
      await store.update(a, content: '新正文');
      final leftovers = tmp
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
      expect(await File(a.path).readAsString(), '新正文');
    });
  });

  group('名字归一', () {
    test('大小写、扩展名、空白、书名号都吃掉', () {
      expect(ArtifactStore.normalizeName('第1章 落雪.MD'), '第1章落雪');
      expect(ArtifactStore.normalizeName('《第1章 落雪》'), '第1章落雪');
      expect(ArtifactStore.normalizeName('  A b  '), 'ab');
    });
  });
}
