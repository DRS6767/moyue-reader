/// 输入草稿按会话记账（v1.26.84）。
///
/// 修的是两件用户能直接碰到的事：
///   1. 在 A 打了半句切到 B，B 的输入框里挂着 A 的半句，回车就发进了 B；
///   2. 把 B 原来的草稿顶掉之后，切回 B 再也找不回自己那半句。
///
/// 页面那边的时序（先 stash 再 select）不好单测，所以把「按 id 记账」这件事
/// 抽成 [DraftBook] 这个纯数据结构，下面直接打它的边界。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/draft_book.dart';

void main() {
  group('各会话互不串味', () {
    test('给 A 存草稿，B 取出来还是空的', () {
      final book = DraftBook();
      book.set('A', '帮我找三体');
      expect(book.of('A'), '帮我找三体');
      expect(book.of('B'), '', reason: '这一句是 A 的，不能出现在 B');
      expect(book.has('B'), isFalse);
    });

    test('A、B 各存一句，各取各的', () {
      final book = DraftBook();
      book.set('A', '第一句');
      book.set('B', '第二句');
      expect(book.of('A'), '第一句');
      expect(book.of('B'), '第二句');
      expect(book.length, 2);
    });

    test('同一会话重复写 = 覆盖（不是追加）', () {
      final book = DraftBook();
      book.set('A', '旧');
      book.set('A', '新的这句');
      expect(book.of('A'), '新的这句');
      expect(book.length, 1);
    });

    test('null / 空 id 一律读成空串，不抛', () {
      final book = DraftBook();
      expect(book.of(null), '');
      expect(book.has(null), isFalse);
      book.set(null, '写不进去');
      book.set('', '也写不进去');
      expect(book.length, 0);
    });
  });

  group('空白草稿等于没有草稿', () {
    test('写成纯空格 → 这条草稿被删掉', () {
      final book = DraftBook();
      book.set('A', '有字');
      book.set('A', '   ');
      expect(book.of('A'), '');
      expect(book.has('A'), isFalse);
      expect(book.length, 0);
    });

    test('清空 / 删除会话后取不到字', () {
      final book = DraftBook();
      book.set('A', '半句');
      book.clear('A');
      expect(book.of('A'), '');

      book.set('B', '另一半');
      book.forget('B');
      expect(book.of('B'), '');
      expect(book.length, 0);
    });

    test('原文保留（不 trim）：行尾换行是用户打字的位置', () {
      final book = DraftBook();
      book.set('A', '第一行\n');
      expect(book.of('A'), '第一行\n');
      expect(book.has('A'), isTrue);
    });
  });

  group('prune 只留活着的会话', () {
    test('删掉的会话的草稿会被清掉，活着的留着', () {
      final book = DraftBook();
      book.set('A', 'a');
      book.set('B', 'b');
      book.set('C', 'c');
      final removed = book.prune(['A', 'C']);
      expect(removed, 1);
      expect(book.of('B'), '');
      expect(book.of('A'), 'a');
      expect(book.of('C'), 'c');
    });

    test('全都不在了就清空，返回条数', () {
      final book = DraftBook();
      book.set('A', 'a');
      book.set('B', 'b');
      expect(book.prune(const <String>[]), 2);
      expect(book.length, 0);
    });

    test('prune 之后还能接着写（不是一次性）', () {
      final book = DraftBook();
      book.set('A', 'a');
      book.prune(['A']);
      book.set('B', 'b');
      expect(book.of('B'), 'b');
      expect(book.of('A'), 'a');
    });
  });

  group('落盘 / 恢复', () {
    test('toJson → loadFrom 往返一致', () {
      final book = DraftBook();
      book.set('A', '帮我找《三体》');
      book.set('B', '第二句');
      final raw = book.toJson();

      final back = DraftBook();
      back.loadFrom(raw);
      expect(back.of('A'), '帮我找《三体》');
      expect(back.of('B'), '第二句');
      expect(back.length, 2);
    });

    test('脏数据一条条跳过，不连累其它草稿', () {
      final back = DraftBook();
      back.loadFrom({
        'good': '能读',
        'num': 42, // 值不是字符串
        '': 'id 是空串',
        7: '键不是字符串', // 键不是字符串
        'blank': '   ', // 空白
      });
      expect(back.length, 1);
      expect(back.of('good'), '能读');
      expect(back.of('blank'), '');
    });

    test('null / 非 Map 输入 = 空本草稿，不抛', () {
      final book = DraftBook();
      book.set('A', '原来有');
      book.loadFrom(null);
      expect(book.length, 0);
      book.loadFrom('这不是 map');
      expect(book.length, 0);
    });

    test('单条超长被截断（避免误粘整本书把 prefs.json 撑大）', () {
      final book = DraftBook();
      book.set('A', 'x' * 100);
      expect(book.toJson(maxChars: 10)['A'], 'x' * 10);
    });

    test('条数超上限只留最近写的', () {
      final book = DraftBook();
      for (var i = 0; i < 6; i++) {
        book.set('s$i', '草稿$i');
      }
      final raw = book.toJson(maxKeep: 3);
      expect(raw.length, 3);
      expect(raw.containsKey('s5'), isTrue, reason: '最后写的那条必须在');
      expect(raw.containsKey('s0'), isFalse, reason: '最早写的那条该被挤掉');
    });

    test('loadFrom 也守同样的上限', () {
      final back = DraftBook();
      back.loadFrom(
        {'s0': 'a', 's1': 'b', 's2': 'c', 's3': 'd'},
        maxKeep: 2,
      );
      expect(back.length, 2);
      expect(back.of('s3'), 'd');
    });
  });
}
