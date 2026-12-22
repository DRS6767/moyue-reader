import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/layout.dart';

void main() {
  group('Layout 断点', () {
    test('手机竖屏 / 横屏都算 compact', () {
      // 短边判据：手机横屏 844×390 的宽度 844 超过 600，
      // 但短边 390 挡住它，不能误判成平板。
      expect(Layout.classOf(const Size(390, 844)), LayoutClass.compact);
      expect(Layout.classOf(const Size(844, 390)), LayoutClass.compact);
      expect(Layout.isTabletSize(const Size(844, 390)), isFalse);
    });

    test('7.9 / 10.9 寸平板竖横屏都是平板', () {
      expect(Layout.classOf(const Size(820, 1180)), LayoutClass.medium);
      expect(Layout.classOf(const Size(1180, 820)), LayoutClass.medium);
      expect(Layout.classOf(const Size(600, 960)), LayoutClass.medium);
    });

    test('大平板与桌面进 expanded', () {
      expect(Layout.classOf(const Size(1024, 1366)), LayoutClass.expanded);
      expect(Layout.classOf(const Size(1366, 1024)), LayoutClass.expanded);
      expect(Layout.classOf(const Size(840, 840)), LayoutClass.expanded);
    });

    test('分档边界是闭区间下界', () {
      expect(Layout.classOf(const Size(599, 900)), LayoutClass.compact);
      expect(Layout.classOf(const Size(600, 900)), LayoutClass.medium);
      expect(Layout.classOf(const Size(839, 900)), LayoutClass.medium);
      expect(Layout.classOf(const Size(840, 900)), LayoutClass.expanded);
    });
  });

  group('Dock 定宽', () {
    // v1.23.98 起照 demo 的 `width(IntrinsicSize.Min)`：宽度由格数撑开，
    // 4 格 × 76 + 两侧各 4 = 312，屏幕再宽也不拉长。
    test('默认 4 格撑开 312', () {
      expect(Layout.dockWidthFor(366), 4 * Layout.dockTabMinWidth + 8);
      expect(Layout.dockWidthFor(744), 312);
      expect(Layout.dockWidthFor(1156), 312);
      expect(Layout.dockWidthFor(1156), lessThan(Layout.dockMaxWidth));
    });

    test('可用宽度不够时收紧到可用宽度（小屏不溢出）', () {
      expect(Layout.dockWidthFor(296), 296);
      expect(Layout.dockWidthFor(240), 240);
    });

    test('格数变化时跟着变', () {
      expect(Layout.dockWidthFor(600, tabs: 3), 3 * Layout.dockTabMinWidth + 8);
      expect(Layout.dockWidthFor(600, tabs: 5), 5 * Layout.dockTabMinWidth + 8);
    });
  });

  group('阅读区定宽', () {
    test('手机上不额外让边距', () {
      expect(
        Layout.readingExtraInset(available: 360, marginX: 22),
        0,
      );
    });

    test('边距已经吃掉上限时也不让', () {
      // 660 + 22*2 = 704 > 690，不产生负的 side
      expect(
        Layout.readingExtraInset(available: 690, marginX: 22),
        0,
      );
    });

    test('平板横屏把文本列压到 660，两侧均分', () {
      final side = Layout.readingExtraInset(available: 1180, marginX: 22);
      expect(side, closeTo((1180 - 44 - 660) / 2, 0.001));
      // 收窄后正文宽度正好是上限
      expect(1180 - (22 + side) * 2, closeTo(660, 0.001));
    });

    test('关掉平板判定时原样返回', () {
      expect(
        Layout.readingExtraInset(available: 1180, marginX: 22, tablet: false),
        0,
      );
    });

    test('换更大的屏仍是 660 一列，不会越收越宽', () {
      final a = Layout.readingExtraInset(available: 1180, marginX: 22);
      final b = Layout.readingExtraInset(available: 1600, marginX: 22);
      expect(1180 - (22 + a) * 2, closeTo(660, 0.001));
      expect(1600 - (22 + b) * 2, closeTo(660, 0.001));
    });
  });

  group('单列定宽', () {
    test('手机返回 null（不限）', () {
      expect(Layout.listWidthFor(360), isNull);
      expect(Layout.listWidthFor(720), isNull);
    });

    test('平板收窄到 720', () {
      expect(Layout.listWidthFor(768), Layout.listMaxWidth);
      expect(Layout.listWidthFor(1024), Layout.listMaxWidth);
    });
  });

  group('网格列数', () {
    test('手机 3 列（保持原行为）', () {
      // 360 - 32 = 328；328/104 = 3.15 → 3
      expect(Layout.gridColumnsFor(328, minCell: 104), 3);
    });

    test('平板按宽度递增', () {
      expect(Layout.gridColumnsFor(568, minCell: 104), 5); // 600 宽小平板
      expect(Layout.gridColumnsFor(992, minCell: 104), 8); // 1024 大平板封顶
    });

    test('不会低于 min、不会高于 max', () {
      expect(Layout.gridColumnsFor(100, minCell: 104), 2);
      expect(Layout.gridColumnsFor(9999, minCell: 80, max: 8), 8);
    });

    test('非法输入回落到 min 而不是崩', () {
      expect(Layout.gridColumnsFor(0, minCell: 104), 2);
      expect(Layout.gridColumnsFor(-100, minCell: 104), 2);
      expect(Layout.gridColumnsFor(328, minCell: 0), 2);
    });

    test('每个格子都不会窄于 minCell', () {
      for (final w in <double>[320, 360, 390, 568, 768, 992, 1180]) {
        final cols = Layout.gridColumnsFor(w, minCell: 104);
        final cell = (w - (cols - 1) * 0) / cols;
        expect(cell, greaterThanOrEqualTo(104 * 0.99), reason: '宽度 $w');
      }
    });
  });

  group('内容区定宽（v1.26.35 找书页）', () {    test('手机返回 null，两个分段都不额外收窄', () {
      expect(Layout.contentMaxWidthFor(360), isNull);
      expect(Layout.contentMaxWidthFor(360, dense: true), isNull);
      // 599 仍在手机区间（短边 < 600）
      expect(Layout.contentMaxWidthFor(599), isNull);
    });

    test('中等平板：网格比列表宽，但都有上限', () {
      // 600–840：非网格 720（单列舒适），网格 900（格子等分，不怕宽）
      expect(Layout.contentMaxWidthFor(600), Layout.listMaxWidth);
      expect(Layout.contentMaxWidthFor(600, dense: true), 900);
      expect(Layout.contentMaxWidthFor(839), Layout.listMaxWidth);
    });

    test('大平板给到 1000 / 1120，不再拉满整屏', () {
      expect(Layout.contentMaxWidthFor(1024), Layout.contentTypeMaxWidth);
      expect(
        Layout.contentMaxWidthFor(1024, dense: true),
        Layout.contentTypeDenseMaxWidth,
      );
      // 再宽的屏也封顶，不会一路涨到 2000
      expect(Layout.contentMaxWidthFor(2000), Layout.contentTypeMaxWidth);
    });

    test('非平板设备（如桌面窗口按 compact 传 tablet:false）不设上限', () {
      expect(Layout.contentMaxWidthFor(1200, tablet: false), isNull);
    });

    test('网格上限一定 ≥ 列表上限，否则分段落切换会横向抖动', () {
      expect(
        Layout.contentTypeDenseMaxWidth,
        greaterThanOrEqualTo(Layout.contentTypeMaxWidth),
      );
    });
  });

  group('按尺寸判设备的内容上限（v1.26.39）', () {
    test('手机横屏 844×390：短边 390 不是平板，不设上限', () {
      // 只传 width 的旧重载会把 844 当平板算出 1000 —— 虽然 cap>屏宽时
      // 等于没生效，但契约上就该先判短边。这是 v1.26.39 修的。
      expect(Layout.contentMaxWidthForSize(const Size(844, 390)), isNull);
      expect(
        Layout.contentMaxWidthForSize(const Size(926, 428), dense: true),
        isNull,
      );
      // 对照：旧重载确实会算出一个「错误的」非空上限
      expect(Layout.contentMaxWidthFor(844), isNotNull);
    });

    test('手机竖屏不设上限', () {
      expect(Layout.contentMaxWidthForSize(const Size(360, 800)), isNull);
      expect(Layout.contentMaxWidthForSize(const Size(599, 1000)), isNull);
    });

    test('平板竖/横都生效，且与只传宽度的重载一致', () {
      const sizes = <Size>[
        Size(768, 1024),
        Size(1024, 768),
        Size(1280, 800),
        Size(1600, 1000),
      ];
      for (final s in sizes) {
        expect(
          Layout.contentMaxWidthForSize(s),
          Layout.contentMaxWidthFor(s.width),
          reason: '$s 竖横应与按宽度算的一致',
        );
        expect(Layout.contentMaxWidthForSize(s), isNotNull);
      }
    });

    test('tablet:false 时一律不设上限（桌面小窗）', () {
      expect(
        Layout.contentMaxWidthForSize(const Size(1200, 900), tablet: false),
        isNull,
      );
    });
  });

  group('找书结果网格列数（v1.26.36）', () {
    /// 某个屏宽下：内容宽度、列数、格宽、格高、封面高。
    ({double content, int cols, double cellW, double cellH, double coverH})
    at(double screen, {double aspect = 0.58, double gap = 12}) {
      final cap = Layout.contentMaxWidthFor(screen);
      final content = (cap == null ? screen : math.min(screen, cap)) - 32;
      final cols = Layout.bookGridColumnsFor(content);
      final cellW = (content - (cols - 1) * gap) / cols;
      final cellH = cellW / aspect;
      return (
        content: content,
        cols: cols,
        cellW: cellW,
        cellH: cellH,
        coverH: cellH - 40,
      );
    }

    test('手机一律 3 列（用户点名的 3 横 × n 竖）', () {
      for (final s in <double>[320, 360, 390, 414, 480, 540]) {
        expect(at(s).cols, 3, reason: '屏宽 $s 应该还是 3 列');
      }
    });

    test('手机 3 列时封面落在 3:4 的合理区间，不是瘦长条', () {
      for (final s in <double>[320, 360, 390, 414]) {
        final v = at(s);
        // 封面 = 格宽 × 4 / 3 附近（允许两行文字的误差）
        final want = v.cellW * 4 / 3;
        expect(
          v.coverH,
          closeTo(want, v.cellW * 0.25),
          reason: '屏宽 $s：封面 ${v.coverH.toStringAsFixed(0)} 与格宽推得的 '
              '${want.toStringAsFixed(0)} 差太多，封会被裁',
        );
      }
    });

    test('平板不再死守 3 列，否则一格 325 宽、封面拉成竖条', () {
      // 这是 v1.26.35 的真实缺陷：固定 3 列 + aspect 0.58 → 格高大到封面变形
      for (final s in <double>[768, 800, 1024, 1180]) {
        final v = at(s);
        expect(v.cols, greaterThan(3), reason: '屏宽 $s 应该多给几列');
        expect(
          v.cellW,
          lessThanOrEqualTo(180),
          reason: '屏宽 $s 格宽 ${v.cellW.toStringAsFixed(0)} 过宽，封面会变形',
        );
        expect(v.cellW, greaterThanOrEqualTo(98), reason: '屏宽 $s 格宽太窄');
      }
    });

    test('列数递增、不跳变（相邻档最多差 2 列）', () {
      var prev = at(360).cols;
      for (final s in <double>[480, 600, 768, 900, 1024, 1180, 1440]) {
        final c = at(s).cols;
        expect(c, greaterThanOrEqualTo(prev), reason: '屏宽 $s 列数回退了');
        expect(c - prev, lessThanOrEqualTo(2), reason: '屏宽 $s 列数跳了');
        prev = c;
      }
    });

    test('每个格子都不会窄于 bookCellMinWidth', () {
      for (final s in <double>[360, 600, 768, 1024, 1440]) {
        final v = at(s);
        expect(
          v.cellW,
          greaterThanOrEqualTo(Layout.bookCellMinWidth * 0.95),
          reason: '屏宽 $s',
        );
      }
    });

    test('非法 / 零宽度回落到 3 列而不是崩', () {
      expect(Layout.bookGridColumnsFor(0), Layout.bookCellColumnsPhone);
      expect(Layout.bookGridColumnsFor(-100), Layout.bookCellColumnsPhone);
    });

    test('漫画分段（dense 上限）不会算多列被裁掉最后一列', () {
      for (final s in <double>[600, 768, 800, 1024, 1180, 1440]) {
        final cap = Layout.contentMaxWidthFor(s, dense: true);
        final content = (cap == null ? s : math.min(s, cap)) - 32;
        final cols = Layout.gridColumnsForGaps(
          content,
          minCell: 104,
          gap: 12,
          max: 8,
        );
        final cellW = (content - (cols - 1) * 12) / cols;
        expect(
          cellW,
          greaterThanOrEqualTo(104 * 0.95),
          reason: '屏宽 $s：$cols 列 × ${cellW.toStringAsFixed(1)} 宽，最后一列会被裁',
        );
      }
    });

    test('间隙感知的列数：真的把 (cols-1)*gap 扣掉了', () {
      // 868 宽：8 列要吃掉 84 的间隙，剩 784 → 每格 98，比下限还窄。
      // 老算法给 8 列（会被裁），间隙感知后应当降到 7 列（每格 112）。
      expect(Layout.gridColumnsFor(868, minCell: 104), 8);
      final c = Layout.gridColumnsForGaps(868, minCell: 104, gap: 12);
      expect(c, lessThan(8));
      final w = (868 - (c - 1) * 12) / c;
      expect(w, greaterThanOrEqualTo(104));
    });

    test('手机网格列数与旧行为一致（不能把 3 列悄悄压成 2 列）', () {
      // 328 宽、minCell 104、gap 12 的精确解是 2.93，纯 floor 会得 2 ——
      // 那会把手机上一直是 3 列的封面图压成 2 列。5% 容差要保住 3。
      //
      // 320 屏（内容 288）不在这个清单里：那里 3 列只有 84 宽，连封面都看不清，
      // 2 列 138 才对。所以只钉住 ≥360 的主流手机宽度。
      for (final w in <double>[328, 358, 382, 406]) {
        expect(
          Layout.gridColumnsForGaps(w, minCell: 104, gap: 12),
          3,
          reason: '内容宽 $w 应该仍是 3 列',
        );
      }
      // 320 这种极窄屏允许退到 2 列（每格 84 太窄，宁可少一列）
      expect(Layout.gridColumnsForGaps(288, minCell: 104, gap: 12), 2);
    });
  });
}