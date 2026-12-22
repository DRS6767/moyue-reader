/// AI 助手 · 书源健康卡（v1.26.74）渲染冒烟。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/theme.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: AppColors.bg,
    body: SingleChildScrollView(
      child: Column(children: [child]),
    ),
  ),
);

void main() {
  testWidgets('SourceHealthCard 正常数据：源名/战绩/分数/垫底标签', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const SourceHealthCard(
          data: {
            'worst': 2,
            'items': [
              {'name': '起点源', 'score': -41, 'ok': 2, 'fail': 9, 'avg_ms': 1800, 'enabled': true},
              {'name': '晋江源', 'score': -12, 'ok': 5, 'fail': 6, 'avg_ms': 900, 'enabled': true},
              {'name': '笔趣阁', 'score': 28, 'ok': 20, 'fail': 1, 'avg_ms': 300, 'enabled': false},
            ],
          },
        ),
      ),
    );
    expect(find.textContaining('书源健康 · 3 个有战绩'), findsOneWidget);
    expect(find.textContaining('2 个垫底'), findsOneWidget);
    expect(find.text('起点源'), findsOneWidget);
    expect(find.text('晋江源'), findsOneWidget);
    expect(find.text('笔趣阁'), findsOneWidget);
    expect(find.text('成2 / 败9'), findsOneWidget);
    expect(find.text('-41'), findsOneWidget);
    expect(find.text('已关'), findsOneWidget); // 笔趣阁 enabled=false
  });

  testWidgets('SourceHealthCard 空 items 不渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const SourceHealthCard(data: {'items': []})),
    );
    expect(find.byType(SourceHealthCard), findsOneWidget);
    expect(find.textContaining('书源健康'), findsNothing);
  });

  testWidgets('SourceHealthCard 条目多（>8）默认折叠，可展开', (tester) async {
    final many = [
      for (var i = 0; i < 12; i++)
        {'name': '源$i', 'score': i, 'ok': i, 'fail': 1, 'avg_ms': 100, 'enabled': true},
    ];
    await tester.pumpWidget(
      _wrap(SourceHealthCard(data: {'items': many})),
    );
    expect(find.text('源0'), findsOneWidget);
    expect(find.text('源7'), findsOneWidget); // 前 8 条可见
    expect(find.text('源8'), findsNothing);
    expect(find.textContaining('展开全部 12 条'), findsOneWidget);
    await tester.tap(find.textContaining('展开全部 12 条'));
    await tester.pumpAndSettle();
    expect(find.text('源11'), findsOneWidget);
  });
}
