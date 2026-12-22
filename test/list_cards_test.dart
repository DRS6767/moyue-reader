/// AI 助手 · 书签批注卡 & 书源清单卡（v1.26.77）渲染冒烟。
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
  testWidgets('NotesCard：章节/页码/批注正文 + 带批注计数', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const NotesCard(
          data: {
            'items': [
              {'id': 'b1', 'chapter': '第一章 陨落的天才', 'page': 3, 'note': '这里很精彩'},
              {'id': 'b2', 'chapter': '第二章 斗气大陆', 'page': 0, 'note': ''},
            ],
          },
        ),
      ),
    );
    expect(find.textContaining('书签批注 · 2 条'), findsOneWidget);
    expect(find.textContaining('1 条带批注'), findsOneWidget);
    expect(find.text('第一章 陨落的天才'), findsOneWidget);
    expect(find.text('这里很精彩'), findsOneWidget);
    expect(find.text('P3'), findsOneWidget);
  });

  testWidgets('NotesCard 空 items 不渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const NotesCard(data: {'items': []})),
    );
    expect(find.byType(NotesCard), findsOneWidget);
    expect(find.textContaining('书签批注'), findsNothing);
  });

  testWidgets('SourceListCard：启用态圆点 + 名称/分组/类型/需登录标签', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const SourceListCard(
          data: {
            'total': 40,
            'enabled': 12,
            'items': [
              {'name': '起点源', 'group': '官方', 'type': '小说', 'enabled': true, 'can_search': true},
              {'name': '某漫画站', 'group': '漫画', 'type': '漫画', 'enabled': false, 'can_search': true, 'needs_login': true},
              {'name': '仅详情站', 'type': '小说', 'enabled': true, 'can_search': false},
            ],
          },
        ),
      ),
    );
    expect(find.textContaining('书源清单 · 12/40 启用'), findsOneWidget);
    expect(find.text('起点源'), findsOneWidget);
    expect(find.text('某漫画站'), findsOneWidget);
    expect(find.text('需登录'), findsOneWidget);
    expect(find.text('仅详情'), findsOneWidget);
  });

  testWidgets('SourceListCard 空 items 不渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const SourceListCard(data: {'items': []})),
    );
    expect(find.byType(SourceListCard), findsOneWidget);
    expect(find.textContaining('书源清单'), findsNothing);
  });

  testWidgets('SourceListCard：条目多时默认折叠，只露前 5 条 + 展开入口', (tester) async {
    final many = [
      for (var i = 0; i < 12; i++)
        {'name': '源$i', 'group': 'g', 'type': '小说', 'enabled': true},
    ];
    await tester.pumpWidget(
      _wrap(SourceListCard(data: {'total': 12, 'enabled': 12, 'items': many})),
    );
    // 前 5 条可见，第 6 条起默认不渲染
    expect(find.text('源0'), findsOneWidget);
    expect(find.text('源4'), findsOneWidget);
    expect(find.text('源5'), findsNothing);
    // 折叠入口出现
    expect(find.textContaining('展开全部 12 条'), findsOneWidget);
    // 点开后第 6 条出现、入口变「收起」
    await tester.tap(find.textContaining('展开全部 12 条'));
    await tester.pumpAndSettle();
    expect(find.text('源5'), findsOneWidget);
    expect(find.text('源11'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('SourceListCard：条目少（≤5）时全部平铺、无折叠入口', (tester) async {
    final few = [
      for (var i = 0; i < 3; i++)
        {'name': '源$i', 'group': 'g', 'type': '小说', 'enabled': true},
    ];
    await tester.pumpWidget(
      _wrap(SourceListCard(data: {'total': 3, 'enabled': 3, 'items': few})),
    );
    expect(find.text('源2'), findsOneWidget);
    expect(find.textContaining('展开全部'), findsNothing);
  });
}
