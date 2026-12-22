/// AI 助手 · 书内搜索 / 产物 / 历史 / 书源试跑 四张卡（v1.26.80）渲染冒烟。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/theme.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: AppColors.bg,
    body: SingleChildScrollView(child: Column(children: [child])),
  ),
);

void main() {
  group('FindInBookCard', () {
    testWidgets('命中：头部摘要 + 章节行 + 片段 + 读这章回调', (tester) async {
      var openedChapter = -1;
      await tester.pumpWidget(
        _wrap(
          FindInBookCard(
            data: const {
              'book': '斗破苍穹',
              'query': '萧炎',
              'scanned': 120,
              'chapter_count': 1648,
              'hit_chapters': 2,
              'hit_total': 5,
              'hits': [
                {
                  'chapter_index': 12,
                  'chapter_name': '陨落的天才',
                  'count': 3,
                  'snippets': ['萧炎微微一笑', '萧炎抬手'],
                },
                {
                  'chapter_index': 40,
                  'chapter_name': '药老现身',
                  'count': 2,
                  'snippets': ['萧炎问道'],
                },
              ],
            },
            onOpenChapter: (i) => openedChapter = i,
          ),
        ),
      );
      expect(find.textContaining('书内搜索 · 斗破苍穹'), findsOneWidget);
      expect(find.textContaining('扫了 120/1648 章'), findsOneWidget);
      expect(find.textContaining('2 章命中'), findsOneWidget);
      expect(find.textContaining('共 5 处'), findsOneWidget);
      expect(find.text('第 12 章 · 陨落的天才'), findsOneWidget);
      expect(find.textContaining('萧炎微微一笑'), findsOneWidget);
      await tester.tap(find.text('读这章').first);
      expect(openedChapter, 12);
    });

    testWidgets('0 命中：显示未找到提示', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const FindInBookCard(
            data: {
              'book': '某书',
              'query': '不存在',
              'scanned': 50,
              'chapter_count': 50,
              'hit_chapters': 0,
              'hits': [],
            },
          ),
        ),
      );
      expect(find.textContaining('没找到「不存在」'), findsOneWidget);
      expect(find.textContaining('换几个更具体的关键词'), findsOneWidget);
    });
  });

  group('ArtifactsCard', () {
    testWidgets('正常：文件名 + 类型 + 大小', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const ArtifactsCard(
            data: {
              'total': 2,
              'items': [
                {'id': 'a1', 'name': '第3章.md', 'kind': 'writing', 'bytes': 2048, 'at': 0},
                {'id': 'a2', 'name': '笔记.txt', 'kind': 'note', 'bytes': 512, 'at': 0},
              ],
            },
          ),
        ),
      );
      expect(find.textContaining('AI 产物 · 2 个'), findsOneWidget);
      expect(find.text('第3章.md'), findsOneWidget);
      expect(find.text('章节'), findsOneWidget);
      expect(find.text('笔记'), findsOneWidget);
      expect(find.textContaining('2 KB'), findsOneWidget);
    });

    testWidgets('空 items 不渲染', (tester) async {
      await tester.pumpWidget(_wrap(const ArtifactsCard(data: {'items': []})));
      expect(find.textContaining('AI 产物'), findsNothing);
    });
  });

  group('HistoryCard', () {
    testWidgets('正常：历史 chips', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const HistoryCard(
            data: {
              'history': ['斗破苍穹', '凡人修仙传', '诡秘之主'],
            },
          ),
        ),
      );
      expect(find.textContaining('历史记录 · 3 条'), findsOneWidget);
      expect(find.text('斗破苍穹'), findsOneWidget);
      expect(find.text('诡秘之主'), findsOneWidget);
    });

    testWidgets('空历史不渲染', (tester) async {
      await tester.pumpWidget(_wrap(const HistoryCard(data: {'history': []})));
      expect(find.textContaining('历史记录'), findsNothing);
    });
  });

  group('SourceTestCard', () {
    testWidgets('命中：源名 + 命中数 + 书目', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const SourceTestCard(
            data: {
              'source': '起点源',
              'keyword': '斗破苍穹',
              'count': 2,
              'books': [
                {'name': '斗破苍穹', 'author': '天蚕土豆', 'lastChapter': '第1648章'},
                {'name': '斗破苍穹外传', 'author': '某人'},
              ],
            },
          ),
        ),
      );
      expect(find.textContaining('书源试跑 · 起点源'), findsOneWidget);
      expect(find.textContaining('命中 2 条'), findsOneWidget);
      expect(find.text('斗破苍穹'), findsOneWidget);
      expect(find.textContaining('天蚕土豆'), findsOneWidget);
    });

    testWidgets('0 命中：显示失败提示', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const SourceTestCard(
            data: {
              'source': '烂源',
              'keyword': '随便',
              'count': 0,
              'books': [],
            },
          ),
        ),
      );
      expect(find.textContaining('0 条命中'), findsOneWidget);
      expect(find.textContaining('选择器写错了'), findsOneWidget);
    });
  });
}
