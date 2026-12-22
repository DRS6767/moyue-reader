/// 性能卡 B4：带版本号的列表。
///
/// 任何一次改动都要让版本前进；没改动时不能白升。内容与普通列表逐项一致。
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/versioned_list.dart';

void main() {
  test('读取不升版本：遍历、下标、长度、查询', () {
    final v = VersionedList<int>([3, 1, 2]);
    final r0 = v.revision;
    for (final _ in v) {}
    expect(v[1], 1);
    expect(v.length, 3);
    expect(v.indexOf(2), 2);
    expect(v.where((e) => e > 1).toList(), [3, 2]);
    expect(v.revision, r0);
  });

  test('增、删、改下标、清空各升一次', () {
    final v = VersionedList<int>([1, 2, 3]);
    final r0 = v.revision;
    v.add(4);
    expect(v.revision, greaterThan(r0));
    expect(v, [1, 2, 3, 4]);

    var r = v.revision;
    v[1] = 9;
    expect(v.revision, greaterThan(r));
    expect(v, [1, 9, 3, 4]);

    r = v.revision;
    expect(v.removeAt(0), 1);
    expect(v.revision, greaterThan(r));
    expect(v, [9, 3, 4]);

    r = v.revision;
    v.clear();
    expect(v.revision, greaterThan(r));
    expect(v, isEmpty);
  });

  test('没改动就不升：换成同一个对象、长度不变、本来就有序', () {
    final a = Object(), b = Object();
    final v = VersionedList<Object>([a, b]);
    final r0 = v.revision;
    v[0] = a;
    expect(v.revision, r0, reason: '换成同一个对象不算改动');

    v.length = 2;
    expect(v.revision, r0);

    v.sort((x, y) => identical(x, a) ? -1 : 1);
    expect(v.revision, r0, reason: '顺序没变');

    v.length = 1;
    expect(v.revision, greaterThan(r0), reason: '截短是改动');
    expect(v, [a]);
  });

  test('原地替换、等长替换、回填、排序都算变化（条数不变也一样）', () {
    final v = VersionedList<String>(['甲', '乙', '丙']);
    var r = v.revision;
    v[1] = '乙（改）';
    expect(v.revision, greaterThan(r), reason: '同长度编辑');
    expect(v, ['甲', '乙（改）', '丙']);

    r = v.revision;
    v.replaceRange(0, 3, ['a', 'b']);
    expect(v.revision, greaterThan(r));
    expect(v, ['a', 'b']);

    r = v.revision;
    v.insert(1, 'x');
    expect(v.revision, greaterThan(r));
    expect(v, ['a', 'x', 'b']);

    r = v.revision;
    v.removeWhere((e) => e == 'x');
    expect(v.revision, greaterThan(r));
    expect(v, ['a', 'b']);

    r = v.revision;
    v.removeWhere((e) => false);
    expect(v.revision, r, reason: '一个都没删掉');

    v.addAll(['c', 'd']);
    r = v.revision;
    v.sort((x, y) => y.compareTo(x));
    expect(v.revision, greaterThan(r));
    expect(v, ['d', 'c', 'b', 'a']);
  });

  test('区间写入：对象没换不升，换了才升；自己拷自己（重叠）内容正确', () {
    const a = 'a', b = 'b', c = 'c', d = 'd';
    final v = VersionedList<String>([a, b, c, d]);
    final r0 = v.revision;
    v.setAll(1, [b, c]);
    expect(v.revision, r0, reason: '写入同样的对象');
    v.setAll(1, [c, b]);
    expect(v.revision, greaterThan(r0));
    expect(v, [a, c, b, d]);

    var r = v.revision;
    v.setRange(0, 4, v, 0);
    expect(v.revision, r, reason: '原样写回自己');
    v.setRange(0, 3, v, 1);
    expect(v, [c, b, d, d], reason: '重叠区间整体左移一位');
    expect(v.revision, greaterThan(r));

    r = v.revision;
    v.fillRange(0, 2, c);
    expect(v, [c, c, d, d]);
    expect(v.revision, greaterThan(r));
    r = v.revision;
    v.fillRange(0, 2, c);
    expect(v.revision, r, reason: '填的是同一个对象');

    r = v.revision;
    v.replaceRange(1, 3, [c, d]);
    expect(v.revision, r, reason: '等长替换成同样的对象');
    v.replaceRange(1, 3, [d]);
    expect(v, [c, d, d]);
    expect(v.revision, greaterThan(r), reason: '长度变了');

    r = v.revision;
    v.insertAll(1, const []);
    expect(v.revision, r, reason: '插入空集合');
    v.insertAll(1, [a, b]);
    expect(v, [c, a, b, d, d]);
    v.removeRange(1, 3);
    expect(v, [c, d, d]);
    expect(v.removeLast(), d);
    expect(v.remove(d), isTrue);
    expect(v, [c]);
    expect(v.remove('zzz'), isFalse);
    v.shuffle(Random(1));
    expect(v, [c], reason: '不到两个元素，洗牌不升也不乱');
    v.addAll(const []);
    expect(v, [c]);
  });

  test('固定种子 2000 步随机操作：与普通列表逐项一致，版本只增不减', () {
    final rand = Random(158);
    final plain = <int>[5, 3, 8];
    final versioned = VersionedList<int>(List<int>.of(plain));
    var last = versioned.revision;
    for (var i = 0; i < 2000; i++) {
      final op = rand.nextInt(9);
      final n = plain.length;
      switch (op) {
        case 0:
          final x = rand.nextInt(10);
          plain.add(x);
          versioned.add(x);
        case 1:
          if (n == 0) break;
          final k = rand.nextInt(n);
          expect(versioned.removeAt(k), plain.removeAt(k));
        case 2:
          if (n == 0) break;
          final k = rand.nextInt(n);
          final x = rand.nextInt(10);
          plain[k] = x;
          versioned[k] = x;
        case 3:
          final k = rand.nextInt(n + 1);
          final x = rand.nextInt(10);
          plain.insert(k, x);
          versioned.insert(k, x);
        case 4:
          if (n == 0) break;
          final k = rand.nextInt(n);
          expect(versioned.remove(plain[k]), plain.remove(plain[k]));
        case 5:
          plain.sort();
          versioned.sort();
        case 6:
          plain.removeWhere((e) => e.isEven);
          versioned.removeWhere((e) => e.isEven);
        case 7:
          plain.clear();
          versioned.clear();
        case 8:
          final k = rand.nextInt(n + 1);
          final xs = [rand.nextInt(10), rand.nextInt(10)];
          plain.insertAll(k, xs);
          versioned.insertAll(k, xs);
      }
      expect(versioned, plain, reason: '第 $i 步（操作 $op）之后');
      expect(
        versioned.revision,
        greaterThanOrEqualTo(last),
        reason: '版本只增不减（第 $i 步）',
      );
      last = versioned.revision;
    }
  });
}
