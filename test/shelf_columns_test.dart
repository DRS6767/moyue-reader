/// 书架网格列数策略：平板横屏必须正好 6 列，其余保持 120dp 自适应。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

int _columns(SliverGridDelegate d, double width) {
  // 两种 delegate 都按同样方式算列数：可铺满时取最大能放下的整数个。
  if (d is SliverGridDelegateWithFixedCrossAxisCount) {
    return d.crossAxisCount;
  }
  d as SliverGridDelegateWithMaxCrossAxisExtent;
  return (width / (d.maxCrossAxisExtent + d.crossAxisSpacing)).ceil();
}

void main() {
  test('平板横屏 1280x800 固定 6 列', () {
    const size = Size(1280, 800);
    final d = shelfGridDelegate(size);
    expect(d, isA<SliverGridDelegateWithFixedCrossAxisCount>());
    expect(_columns(d, size.width - 40), 6);
    final fixed = d as SliverGridDelegateWithFixedCrossAxisCount;
    final cellW = (size.width - 40 - 18 * 5) / 6;
    // 卡片高度 = 封面 3:4 + 85dp 文字区
    expect(cellW / fixed.childAspectRatio, closeTo(cellW * 4 / 3 + 85, 0.01));
  });

  test('平板竖屏 800x1280 走自适应，短边等于 6 列', () {
    const size = Size(800, 1280);
    final d = shelfGridDelegate(size);
    expect(d, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
    expect(_columns(d, size.width - 40), 6);
  });

  test('手机 393x852 仍走自适应（3 列）', () {
    const size = Size(393, 852);
    final d = shelfGridDelegate(size);
    expect(d, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
    expect(_columns(d, size.width - 40), 3);
  });

  test('超宽屏 1600x900 也是 6 列，不会摊成 10 列以上', () {
    const size = Size(1600, 900);
    final d = shelfGridDelegate(size);
    expect(_columns(d, size.width - 40), 6);
  });
}
