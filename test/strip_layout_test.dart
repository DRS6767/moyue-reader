import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/manga/strip_layout.dart';

void main() {
  group('canPrepend', () {
    test('第一话不能再往前', () {
      expect(
        canPrepend(
          headChapter: 0,
          busy: false,
          ended: false,
          loading: false,
          prependBusy: false,
        ),
        isFalse,
      );
    });

    test('不是第一话时可以', () {
      expect(
        canPrepend(
          headChapter: 3,
          busy: false,
          ended: false,
          loading: false,
          prependBusy: false,
        ),
        isTrue,
      );
    });

    test('正在装载整章时不插（流还没建好，插进去会错位）', () {
      expect(
        canPrepend(
          headChapter: 3,
          busy: false,
          ended: false,
          loading: true,
          prependBusy: false,
        ),
        isFalse,
      );
    });

    test('已有一次前插在跑时不重入', () {
      expect(
        canPrepend(
          headChapter: 3,
          busy: false,
          ended: false,
          loading: false,
          prependBusy: true,
        ),
        isFalse,
      );
    });

    test('失败过就停手，等用户点重试', () {
      // 否则每次滚动都重新联网打一遍，滑到顶会连续打十几次
      expect(
        canPrepend(
          headChapter: 3,
          busy: false,
          ended: true,
          loading: false,
          prependBusy: false,
        ),
        isFalse,
      );
    });
  });

  group('prependShift', () {
    test('单话单张：补偿量 = 屏宽/宽高比', () {
      final head = leavesOf(0, 1);
      final shift = prependShift(
        head: head,
        screenWidth: 400,
        averageAspect: 0.7,
        aspectOf: (_) => 0.5, // 400 / 0.5 = 800
      );
      expect(shift, closeTo(800, 1e-9));
    });

    test('多张累加', () {
      final head = leavesOf(0, 3);
      final shift = prependShift(
        head: head,
        screenWidth: 400,
        averageAspect: 0.7,
        aspectOf: (_) => 0.5,
      );
      expect(shift, closeTo(2400, 1e-9));
    });

    test('换话处的分隔标题也被算进去', () {
      // 两话各一张 → 一张 + 分隔 62 + 一张
      final head = [const StripLeaf(0, 0), const StripLeaf(1, 0)];
      final shift = prependShift(
        head: head,
        screenWidth: 400,
        averageAspect: 0.5,
        aspectOf: (_) => 0.5,
      );
      expect(shift, closeTo(800 + 62 + 800, 1e-9));
    });

    test('同一话内部不加分隔', () {
      final head = leavesOf(3, 4);
      final shift = prependShift(
        head: head,
        screenWidth: 100,
        averageAspect: 0.5,
        aspectOf: (_) => 0.5,
      );
      expect(shift, closeTo(4 * 200, 1e-9)); // 没有 62 的加成
    });

    test('宽高比未知时用均值', () {
      final head = leavesOf(0, 2);
      final shift = prependShift(
        head: head,
        screenWidth: 400,
        averageAspect: 0.8,
        aspectOf: (_) => double.nan, // 没量到
      );
      expect(shift, closeTo(2 * 500, 1e-9));
    });

    test('异常宽高比（0 或极端值）回落到均值，不会算出 inf', () {
      final head = leavesOf(0, 1);
      for (final bad in [0.0, -1.0, 1e9]) {
        final shift = prependShift(
          head: head,
          screenWidth: 400,
          averageAspect: 0.5,
          aspectOf: (_) => bad,
        );
        expect(shift.isFinite, isTrue, reason: 'aspect=$bad 时算出了非有限值');
        expect(shift, closeTo(800, 1e-9));
      }
    });

    test('屏宽为 0 时返回 0（布局首帧）', () {
      expect(
        prependShift(
          head: leavesOf(0, 3),
          screenWidth: 0,
          averageAspect: 0.5,
          aspectOf: (_) => 0.5,
        ),
        0,
      );
    });

    test('空列表返回 0', () {
      expect(
        prependShift(
          head: const [],
          screenWidth: 400,
          averageAspect: 0.5,
          aspectOf: (_) => 0.5,
        ),
        0,
      );
    });
  });

  group('prependLeaves / appendLeaves', () {
    test('前插后新内容在最前', () {
      final stream = leavesOf(5, 2);
      final head = leavesOf(4, 2);
      final out = prependLeaves(stream, head);
      expect(out.map((e) => e.chapter), [4, 4, 5, 5]);
    });

    test('前插不修改原列表（可回滚）', () {
      final stream = leavesOf(5, 1);
      final orig = List<StripLeaf>.from(stream);
      prependLeaves(stream, leavesOf(4, 1));
      expect(stream, orig);
    });

    test('追加后新内容在最后', () {
      final out = appendLeaves(leavesOf(5, 2), leavesOf(6, 1));
      expect(out.map((e) => e.chapter), [5, 5, 6]);
    });

    test('连续前插两次，顺序正确', () {
      var s = leavesOf(5, 1);
      s = prependLeaves(s, leavesOf(4, 1));
      s = prependLeaves(s, leavesOf(3, 1));
      expect(s.map((e) => e.chapter), [3, 4, 5]);
    });

    test('页码保持从 0 递增（不能因为插到头部就重编号）', () {
      final head = leavesOf(4, 3);
      final out = prependLeaves(leavesOf(5, 2), head);
      expect(out.where((e) => e.chapter == 4).map((e) => e.page), [0, 1, 2]);
      expect(out.where((e) => e.chapter == 5).map((e) => e.page), [0, 1]);
    });
  });

  group('headerSlotHeight', () {
    test('第一话没有头部占位', () {
      expect(headerSlotHeight(headChapter: 0), 0);
    });

    test('非第一话有固定高度的占位', () {
      // 必须是**固定**高度：如果占位随加载状态变高变矮，滚动补偿就白算了
      expect(headerSlotHeight(headChapter: 1), kStripHeaderSlotHeight);
      expect(headerSlotHeight(headChapter: 99), kStripHeaderSlotHeight);
    });
  });

  group('leavesOf', () {
    test('页数正确时生成对应数量', () {
      expect(leavesOf(2, 5).length, 5);
      expect(leavesOf(2, 5).first, const StripLeaf(2, 0));
      expect(leavesOf(2, 5).last, const StripLeaf(2, 4));
    });

    test('页数为 0 返回空（这一话取图失败）', () {
      expect(leavesOf(2, 0), isEmpty);
    });
  });

  group('stripBottoms / visibleLeafIndex', () {
    // 屏宽 400、宽高比 0.5 → 每张高 800
    List<double> bottomsOf(List<StripLeaf> s, {double? aspect}) => stripBottoms(
      stream: s,
      screenWidth: 400,
      averageAspect: 0.5,
      aspectOf: (_) => aspect ?? 0.5,
    );

    test('单话多张：底边逐张累加', () {
      final b = bottomsOf(leavesOf(0, 3));
      expect(b, [800, 1600, 2400]);
    });

    test('换话处底边额外加一条分隔（62）', () {
      // 第 0 话 1 张、第 1 话 1 张：800、(800+62+800)
      final b = bottomsOf([const StripLeaf(0, 0), const StripLeaf(1, 0)]);
      expect(b, [800, 1662]);
    });

    test('宽高比未知（0）时用均值', () {
      final b = stripBottoms(
        stream: leavesOf(0, 2),
        screenWidth: 400,
        averageAspect: 0.8, // 400 / 0.8 = 500
        aspectOf: (_) => 0,
      );
      expect(b, [500, 1000]);
    });

    test('屏宽为 0 返回空表', () {
      expect(bottomsOf(leavesOf(0, 3)).isEmpty, isFalse);
      expect(
        stripBottoms(
          stream: leavesOf(0, 3),
          screenWidth: 0,
          averageAspect: 0.5,
          aspectOf: (_) => 0.5,
        ),
        isEmpty,
      );
    });

    test('空流返回空表 → 索引 -1', () {
      final b = bottomsOf(const []);
      expect(b, isEmpty);
      expect(visibleLeafIndex(b, 0), -1);
    });

    test('二分：偏移落在某张内部时返回该张', () {
      final b = bottomsOf(leavesOf(0, 3)); // [800,1600,2400]
      expect(visibleLeafIndex(b, 0), 0);
      expect(visibleLeafIndex(b, 799), 0);
      expect(visibleLeafIndex(b, 800), 1); // 恰好在边界 → 下一张
      expect(visibleLeafIndex(b, 1599), 1);
      expect(visibleLeafIndex(b, 1600), 2);
    });

    test('偏移越过全部图返回最后一张', () {
      final b = bottomsOf(leavesOf(0, 3));
      expect(visibleLeafIndex(b, 100000), 2);
    });

    test('与旧线性算法逐点等价（随机抽查）', () {
      // 复刻 commit 前的实现，验证抽表 + 二分结果一字不差
      final stream = [
        ...leavesOf(0, 5),
        ...leavesOf(1, 3),
        ...leavesOf(2, 7),
      ];
      double aspectOf(StripLeaf l) => (l.page % 3 == 0) ? 0.6 : 0.0;
      const w = 411.0;
      const avg = 0.72;
      final bottoms = stripBottoms(
        stream: stream,
        screenWidth: w,
        averageAspect: avg,
        aspectOf: aspectOf,
      );
      int oldAlgo(double off) {
        var y = 0.0;
        for (var i = 0; i < stream.length; i++) {
          final a = aspectOf(stream[i]);
          final h = w / ((a.isFinite && a > 0) ? a : avg);
          if (i > 0 && stream[i - 1].chapter != stream[i].chapter) y += 62;
          if (y + h > off) return i;
          y += h;
        }
        return stream.length - 1;
      }

      for (var off = -100.0; off < bottoms.last + 200; off += 37.0) {
        expect(
          visibleLeafIndex(bottoms, off),
          oldAlgo(off),
          reason: 'offset=$off 时新旧算法不一致',
        );
      }
    });
  });

  group('prependCompensation', () {
    test('普通头插保留顶部占位：只补内容高度', () {
      expect(
        prependCompensation(
          contentHeight: 1200,
          oldHeadChapter: 3,
          newHeadChapter: 2,
        ),
        1200,
      );
    });

    test('头插到第 0 话：顶部占位消失要扣掉 176', () {
      expect(
        prependCompensation(
          contentHeight: 1200,
          oldHeadChapter: 1,
          newHeadChapter: 0,
        ),
        1200 - kStripHeaderSlotHeight,
      );
    });
  });
}