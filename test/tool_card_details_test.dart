/// AI 助手 · 工具卡展开层（v1.26.81）与网页搜索卡内嵌渲染。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_search.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/theme.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: AppColors.bg,
    body: SingleChildScrollView(child: Column(children: [child])),
  ),
);

void main() {
  group('ToolTraceTile 展开层', () {
    testWidgets('折叠态只有一行；点开后 details 渲染出来', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.ok('联网搜索完成，命中 2 条。'),
            details: const Text('DETAILS-BODY'),
          ),
        ),
      );
      // 收起时详情不在树里
      expect(find.text('DETAILS-BODY'), findsNothing);
      expect(
        find.textContaining('联网搜索'),
        findsWidgets, // 折叠行标题 + 摘要里都可能出现这个词
      );

      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      // 再点一次收回
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);
    });

    testWidgets('只有 details、没有 message 时也能展开', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.ok(''),
            details: const Text('ONLY-DETAILS'),
          ),
        ),
      );
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('ONLY-DETAILS'), findsOneWidget);
    });
  });

  group('ToolTraceTile 折叠摘要', () {
    testWidgets('网页搜索折叠态显示「关键词」+ 命中数，不露 message 首行', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.ok(
              '联网搜索「萧炎 斗破苍穹」找到 8 条结果：\n1. 斗破苍穹 wiki — https://…',
              data: {
                'query': '萧炎 斗破苍穹',
                'items': [
                  for (var i = 0; i < 8; i++) {'title': 't$i'},
                ],
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('「萧炎 斗破苍穹」命中 8 条'), findsOneWidget);
      // 折叠态只占一行，不该把 message 首行整段铺出来
      expect(find.textContaining('联网搜索「萧炎'), findsNothing);
    });

    testWidgets('0 命中时摘要说「没有搜到结果」', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.fail(
              '没有搜到「冷门词」的结果。',
              data: {'query': '冷门词', 'items': const []},
            ),
          ),
        ),
      );
      expect(find.textContaining('「冷门词」没有搜到结果'), findsOneWidget);
    });

    testWidgets('关键词过长会截断到 18 字 + 省略号', (tester) async {
      final long = '一二三四五六七八九十一二三四五六七八九十超出部分';
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.ok(
              'x',
              data: {
                'query': long,
                'items': [
                  {'title': 'a'},
                ],
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('「一二三四五六七八九十一二三四五六七八…」命中 1 条'), findsOneWidget);
    });

    testWidgets('非 web_search 工具仍走通用摘要', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ToolTraceTile(
            name: 'search_books',
            result: OpResult.ok('找到 3 本', data: {'count': 3}),
          ),
        ),
      );
      expect(find.textContaining('搜索书源  3 条'), findsOneWidget);
    });
  });

  group('WebSourceStrip 紧凑模式', () {
    const items = [
      WebResult(
        title: '斗破苍穹 wiki',
        url: 'https://example.com/a',
        snippet: '萧炎是主角',
        site: 'example.com',
      ),
      WebResult(
        title: '第二条结果',
        url: 'https://example.org/b',
        snippet: '摘要二',
        site: 'example.org',
      ),
    ];

    testWidgets('显示关键词 + 标题，超过 3 条才有展开入口', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const WebSourceStrip(
            items: items,
            compact: true,
            query: '萧炎 斗破苍穹',
          ),
        ),
      );
      expect(find.textContaining('关键词'), findsOneWidget);
      expect(find.textContaining('萧炎 斗破苍穹'), findsOneWidget);
      expect(find.text('斗破苍穹 wiki'), findsOneWidget);
      // 只有 2 条，不该出现「还有 N 个来源」
      expect(find.textContaining('还有'), findsNothing);
    });

    testWidgets('4 条时默认露 3 条，可展开', (tester) async {
      final many = [
        for (var i = 0; i < 4; i++)
          WebResult(
            title: '结果$i',
            url: 'https://e.com/$i',
            snippet: '',
            site: 'e.com',
          ),
      ];
      await tester.pumpWidget(
        _wrap(WebSourceStrip(items: many, compact: true)),
      );
      expect(find.text('结果2'), findsOneWidget);
      expect(find.text('结果3'), findsNothing);
      expect(find.textContaining('还有 1 个来源'), findsOneWidget);

      await tester.tap(find.textContaining('还有 1 个来源'));
      await tester.pumpAndSettle();
      expect(find.text('结果3'), findsOneWidget);
    });
  });
}