/// 设置行的右箭头必须落在同一条竖线上。
///
/// 这条以前是坏的、而且很显眼：`IosCell` 右侧的文案用的是 `Flexible`
/// （`FlexFit.loose`），它分到半个槽位却只用到文字那么宽，**槽位里剩下的
/// 空白就留在文案和箭头之间** —— 于是「已下载 12 本」这类长文案把箭头顶到
/// 左边，「3」这种短文案又让箭头贴着文案，一屏里七上八下。
///
/// 修法是把文案改成非 flex 的定宽上限盒子：剩余空间全归标题（`Expanded`），
/// 箭头自然贴右。这个测试直接量箭头的右边缘。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

void main() {
  testWidgets('文案长短不同，箭头右边缘仍然对齐', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: Column(
              children: [
                IosCell(
                  icon: IosIcons.tune_rounded,
                  title: '字重',
                  value: '3',
                  onTap: () {},
                ),
                IosCell(
                  icon: IosIcons.tune_rounded,
                  title: '缓存',
                  value: '已下载 12 本 · 8.4 MB',
                  onTap: () {},
                ),
                IosCell(icon: IosIcons.tune_rounded, title: '关于', onTap: () {}),
                // 只有开关、没有文案的行：开关也应该在右边，不是跟着标题走
                IosCell(
                  icon: IosIcons.tune_rounded,
                  title: '自动缓存',
                  showChevron: false,
                  trailing: const SizedBox(width: 40, height: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final chevrons = find.byIcon(IosIcons.chevron_right_rounded);
    expect(chevrons, findsNWidgets(3));

    final right = [
      for (var i = 0; i < 3; i++) tester.getTopRight(chevrons.at(i)).dx,
    ];
    // 三行在同一条竖线上（允许亚像素误差）
    for (var i = 1; i < right.length; i++) {
      expect(
        (right[i] - right[0]).abs(),
        lessThan(0.5),
        reason: '第 $i 行的箭头没对齐',
      );
    }

    // 而且真的贴到了行的右内边距上（16dp），不是被文案顶到左边
    final cellRight = tester.getRect(find.byType(IosCell).at(0)).right;
    expect(cellRight - right[0], closeTo(16, 0.5));

    // 开关行：开关的右边缘同样贴内边距
    final toggle = tester.getRect(find.byType(SizedBox).last);
    expect(cellRight - toggle.right, closeTo(16, 0.5));
  });
}
