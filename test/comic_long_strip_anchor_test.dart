/// C5 · 长漫画前插锚点补偿。
///
/// 条漫连读滑到顶部会把上一话头插到流首，旧内容整体下移。旧补偿按
/// 「新插入部分的估算高度」补差量；宽高比还没量到时估算有几十像素误差，
/// 两帧收敛之间画面会抽一下。新路径先记下当前可见图位 + 图内相对位置，
/// 插入后按锚点在新流里重算目标偏移，钉住原来可见的那张图。
///
/// 这里只钉纯算术（[strip_layout.dart]）；ComicPage 接线回归由
/// comic_resume_progress / comic_pinch_peek 既有用例覆盖，两话前插的
/// 真机表现列入交接报告的待验证项。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/manga/strip_layout.dart';

const _w = 100.0;

/// 全部图宽高比 1.0（正方形），每张高 100，换话分隔 62。
List<double> _bottoms(List<StripLeaf> stream) => stripBottoms(
  stream: stream,
  screenWidth: _w,
  averageAspect: 1.0,
  aspectOf: (_) => 1.0,
);

void main() {
  group('前插锚点定位（纯算术）', () {
    // 初始流：第 0 话 3 张 + 第 1 话 2 张。
    final before = [
      const StripLeaf(0, 0),
      const StripLeaf(0, 1),
      const StripLeaf(0, 2),
      const StripLeaf(1, 0),
      const StripLeaf(1, 1),
    ];
    final beforeBottoms = _bottoms(before);

    test('初始底边表：换话处计入 62px 分隔', () {
      expect(beforeBottoms, [100, 200, 300, 462, 562]);
    });

    test('前插两章后：锚点图被钉在原可见位置（图内相对偏移保留）', () {
      // 锚点：第 0 话第 3 张，图内向下 20px。
      const anchor = StripAnchor(leaf: StripLeaf(0, 2), relY: 20);
      // 插入上一话（第 -1 话）两张在流首。
      final after = [
        const StripLeaf(-1, 0),
        const StripLeaf(-1, 1),
        ...before,
      ];
      final afterBottoms = _bottoms(after);

      final target = anchorTargetOffset(
        stream: after,
        bottoms: afterBottoms,
        anchor: anchor,
      );

      // 锚点图在新流下标 4，顶边 = bottoms[3] = 462（含插入章与旧章之间
      // 的 62px 分隔条），+ relY 20 = 482。
      expect(target, closeTo(482, 1e-9));
      // 旧偏移 220（底边 200 + 20）；插入两张高 200 + 分隔 62 = 262 → 482。
      expect(target! - 220, closeTo(262, 1e-9));
    });

    test('锚点图已不在流里：返回 null，调用方退回高度差补偿', () {
      final after = [
        const StripLeaf(-1, 0),
        const StripLeaf(-1, 1),
        ...before,
      ];
      final target = anchorTargetOffset(
        stream: after,
        bottoms: _bottoms(after),
        anchor: const StripAnchor(leaf: StripLeaf(9, 9), relY: 10),
      );
      expect(target, isNull);
    });

    test('空流 / 底边表长度不一致：返回 null', () {
      expect(
        anchorTargetOffset(
          stream: const [],
          bottoms: const [],
          anchor: const StripAnchor(leaf: StripLeaf(0, 0), relY: 0),
        ),
        isNull,
      );
      expect(
        anchorTargetOffset(
          stream: before,
          bottoms: beforeBottoms.sublist(0, 4),
          anchor: const StripAnchor(leaf: StripLeaf(0, 0), relY: 0),
        ),
        isNull,
      );
    });

    test('锚点在第一张图：目标偏移就是图内相对偏移（顶边 0）', () {
      const anchor = StripAnchor(leaf: StripLeaf(0, 0), relY: 35);
      final target = anchorTargetOffset(
        stream: before,
        bottoms: beforeBottoms,
        anchor: anchor,
      );
      expect(target, closeTo(35, 1e-9));
    });
  });
}
