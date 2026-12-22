// 智能合章的判据回归。
//
// 合章是不可逆的（并错了只能重抓整本），所以这里每一条用例都在钉住
// 「什么情况下**不许**并」——漏并只是少一个优化，错并是把两章焊死。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_merge.dart';

String _long(int n) => '正文' * (n ~/ 2);

void main() {
  group('残片名', () {
    test('「分卷阅读12」并到上一章', () {
      final r = ChapterMerger.run(
        ['第6章 出发', '第7章 抵达', '分卷阅读12'],
        [_long(600), _long(600), _long(300)],
      );
      expect(r.merged, 1);
      expect(r.names, ['第6章 出发', '第7章 抵达']);
      expect(r.bodies[1], contains('正文正文')); // 两段拼在一起
      expect(r.note, contains('1 条分页残片'));
    });

    test('「(3/3)」尾巴并到上一章', () {
      final r = ChapterMerger.run(
        ['第7章 抵达', '…(3/3)'],
        [_long(600), _long(300)],
      );
      expect(r.merged, 1);
      expect(r.names.length, 1);
    });

    test('「终幕」是残片名', () {
      expect(ChapterMerger.isFragmentName('终幕'), isTrue);
      expect(ChapterMerger.isFragmentName('第7章 终幕'), isFalse);
    });

    test('正常章名不是残片', () {
      for (final n in ['第7章 抵达', '第七节 风起', '番外 一', '序章']) {
        expect(ChapterMerger.isFragmentName(n), isFalse, reason: n);
      }
    });
  });

  group('短章判据', () {
    test('60 字残片 + 前章 600 字 → 并', () {
      final r = ChapterMerger.run(
        ['第7章 抵达', '第1008节'],
        [_long(600), _long(60)],
      );
      expect(r.merged, 1);
    });

    test('60 字短章 + 前章只有 200 字 → 不并（本书天然就短）', () {
      final r = ChapterMerger.run(
        ['第7章 抵达', '第1008节'],
        [_long(200), _long(60)],
      );
      expect(r.merged, 0);
    });

    test('全书短章占比 > 30% → 关闭长度判据', () {
      // 10 章里 4 章是短章（40%），此时「短」不代表残片。
      final names = [for (var i = 0; i < 10; i++) '第${i + 1}章'];
      final bodies = [
        for (var i = 0; i < 10; i++) i.isEven ? _long(600) : _long(80),
      ];
      final r = ChapterMerger.run(names, bodies);
      expect(r.merged, 0);
    });
  });

  group('同主干与续篇', () {
    test('连续残片按累计长度判断，保留空片段的换行和独立缺章', () {
      final head = _long(398);
      final r = ChapterMerger.run(
        ['开头', '分卷阅读1', '短章', '终幕', '未抓到', '收尾'],
        [head, null, '短', '', null, _long(700)],
      );
      expect(r.merged, 3);
      expect(r.names, ['开头', '未抓到', '收尾']);
      expect(r.bodies, ['$head\n\n\n\n短\n\n', null, _long(700)]);
    });

    test('恰好 35% 时合并，超过时保留原列表与完整残片计数', () {
      final names = [
        '起',
        for (var i = 1; i <= 7; i++) '分卷阅读$i',
        for (var i = 8; i < 20; i++) '第$i章',
      ];
      final bodies = [for (var i = 0; i < 20; i++) '$i${_long(400)}'];
      final r = ChapterMerger.run(names, bodies);
      expect(r.merged, 7);
      expect(r.bodies, [bodies.take(8).join('\n\n'), ...bodies.skip(8)]);
      names[8] = '分卷阅读8';
      final rejected = ChapterMerger.run(names, bodies);
      expect(rejected.note, contains('8 条'));
      expect(rejected.bodies, same(bodies));
      expect(rejected.names, same(names));
    });

    test('「第7章」+「第7章(2/2)」主干相同 → 并', () {
      final r = ChapterMerger.run(
        ['第7章 抵达', '第7章 抵达(2/2)'],
        [_long(600), _long(600)],
      );
      expect(r.merged, 1);
    });
  });

  group('不许并', () {
    test('无残片时原样返回', () {
      final names = ['第1章 起', '第2章 承', '第3章 转'];
      final bodies = [_long(600), _long(600), _long(600)];
      final r = ChapterMerger.run(names, bodies);
      expect(r.merged, 0);
      expect(r.names, names);
      expect(r.note, isEmpty);
    });

    test('前一章没抓到正文时不并（否则残片跟着丢）', () {
      final r = ChapterMerger.run(['第7章 抵达', '分卷阅读12'], [null, _long(60)]);
      expect(r.merged, 0);
    });

    test('砍得太狠（>35%）整体放弃', () {
      // 20 条里 10 条是残片名 → 50%，说明这个站本来就这么命名。
      final names = [
        for (var i = 0; i < 20; i++) i.isEven ? '第${i + 1}章 正文' : '分卷阅读$i',
      ];
      final bodies = [for (var i = 0; i < 20; i++) _long(600)];
      final r = ChapterMerger.run(names, bodies);
      expect(r.merged, 0);
      expect(r.note, contains('占比过高'));
      expect(r.names.length, 20);
    });

    test('长度为 0 / 长度不一致时不动', () {
      expect(ChapterMerger.run([], []).merged, 0);
      expect(ChapterMerger.run(['第1章'], []).merged, 0);
    });
  });
}
