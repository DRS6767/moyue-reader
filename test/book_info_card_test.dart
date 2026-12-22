/// AI 助手 · 单本书信息卡（v1.26.76）渲染冒烟。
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
  testWidgets('BookInfoCard：封面/书名/作者/进度条文案/继续读按钮', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      _wrap(
        BookInfoCard(
          data: const {
            'bookId': 'b1',
            'title': '斗破苍穹',
            'author': '天蚕土豆',
            'cover': '',
            'chapter_index': 511,
            'chapter_count': 1648,
            'progress': 0.31,
            'source': '起点源',
            'isComic': false,
          },
          onOpen: () => opened++,
        ),
      ),
    );
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.text('天蚕土豆'), findsOneWidget);
    expect(find.textContaining('第 512 / 1648 章'), findsOneWidget);
    expect(find.textContaining('31%'), findsOneWidget);
    expect(find.textContaining('来源 · 起点源'), findsOneWidget);
    await tester.tap(find.text('继续读'));
    expect(opened, 1);
  });

  testWidgets('BookInfoCard 无目录：显示暂无目录 + 开始阅读', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BookInfoCard(
          data: const {
            'bookId': 'b2',
            'title': '新书',
            'chapter_index': 0,
            'chapter_count': 0,
            'progress': 0.0,
          },
          onOpen: () {},
        ),
      ),
    );
    expect(find.text('暂无目录'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
  });

  testWidgets('BookInfoCard 漫画：显示漫画角标', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BookInfoCard(
          data: const {
            'bookId': 'b3',
            'title': '某漫画',
            'chapter_index': 3,
            'chapter_count': 100,
            'progress': 0.04,
            'isComic': true,
          },
        ),
      ),
    );
    expect(find.text('漫画'), findsOneWidget);
    expect(find.textContaining('第 4 / 100 章'), findsOneWidget);
  });

  testWidgets('BookInfoCard 未开始：共 N 章 · 还没开始 + 开始阅读', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BookInfoCard(
          data: const {
            'bookId': 'b4',
            'title': '刚加入',
            'chapter_index': 0,
            'chapter_count': 300,
            'progress': 0.0,
          },
          onOpen: () {},
        ),
      ),
    );
    // 不再出现「第 1 章 · 0%」的误导文案
    expect(find.textContaining('还没开始'), findsOneWidget);
    expect(find.textContaining('第 1 / 300 章'), findsNothing);
    expect(find.text('开始阅读'), findsOneWidget);
  });

  testWidgets('BookInfoCard 已读完：共 N 章 · 已读完 + 重新读', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BookInfoCard(
          data: const {
            'bookId': 'b5',
            'title': '读完了',
            'chapter_index': 299,
            'chapter_count': 300,
            'progress': 1.0,
            'readBucket': 'finished',
          },
          onOpen: () {},
        ),
      ),
    );
    expect(find.textContaining('已读完'), findsOneWidget);
    expect(find.text('重新读'), findsOneWidget);
  });
}
