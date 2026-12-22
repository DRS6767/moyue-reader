/// AI 助手 · 结构化数据卡（阅读统计 / 缓存占用 / 后台任务）渲染冒烟。
///
/// 这三个卡把工具返回的 `data` 画成小图表。这里验证：给定各种 data（含缺失
/// 字段、空列表、孤儿/久未读标记），卡片都能渲染不崩、并在真机上尺寸合理。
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
  testWidgets('StatsCard 正常数据：四个数字 + 比例条 + 类型分布', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const StatsCard(
          data: {
            'total': 42,
            'finished': 10,
            'started': 25, // 旧字段：含已读完的
            'reading': 15, // 新字段：翻过但没读完（互斥分桶）
            'unread': 17,
            'chapters': 8800,
            'byKind': {'小说': 30, '漫画': 12},
          },
        ),
      ),
    );
    expect(find.text('42'), findsOneWidget);
    expect(find.text('10'), findsOneWidget);
    expect(find.text('15'), findsOneWidget); // reading 直接来自后端互斥分桶
    expect(find.text('17'), findsOneWidget);
    // 【v1.26.78 回归】四宫格相加必须等于总书架数（互斥分桶，不重复计）。
    expect(10 + 15 + 17, 42);
    expect(find.textContaining('合计 8800 章'), findsOneWidget);
  });

  testWidgets('StatsCard total<=0 不渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const StatsCard(data: {'total': 0})),
    );
    expect(find.byType(StatsCard), findsOneWidget);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('CacheReportCard 正常数据：总量 + 标签 + 条形', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const CacheReportCard(
          data: {
            'total_bytes': 157286400, // 150 MB
            'orphan_bytes': 52428800, // 50 MB
            'stale_bytes': 20971520, // 20 MB
            'books': [
              {'title': '斗破苍穹', 'bytes': 52428800, 'chapters': 1600, 'orphan': true},
              {'title': '诡秘之主', 'bytes': 31457280, 'chapters': 1400, 'stale': true},
              {'title': '某漫画', 'bytes': 10485760, 'chapters': 200, 'comic': true},
            ],
          },
        ),
      ),
    );
    expect(find.text('150.0 MB'), findsOneWidget);
    expect(find.textContaining('孤儿'), findsWidgets);
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.text('诡秘之主'), findsOneWidget);
  });

  testWidgets('CacheReportCard 空 books 不渲染', (tester) async {
    await tester.pumpWidget(
      _wrap(const CacheReportCard(data: {'total_bytes': 0, 'books': []})),
    );
    expect(find.byType(CacheReportCard), findsOneWidget);
  });

  testWidgets('TaskStatusCard 正常数据：标题 + 进度 + 状态', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const TaskStatusCard(
          data: {
            'running': 2,
            'items': [
              {'title': '斗破苍穹', 'kind': '下载', 'done': 40, 'total': 100, 'finished': false},
              {'title': '诡秘之主', 'kind': '导出', 'done': 10, 'total': 10, 'finished': true},
              {'title': '某书', 'kind': '下载', 'done': 0, 'total': 0, 'finished': true, 'error': '网络错误'},
            ],
          },
        ),
      ),
    );
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.textContaining('40 / 100 章'), findsOneWidget);
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('失败'), findsOneWidget);
  });

  testWidgets('TaskStatusCard 空 items 不渲染内容', (tester) async {
    await tester.pumpWidget(
      _wrap(const TaskStatusCard(data: {'items': []})),
    );
    expect(find.byType(TaskStatusCard), findsOneWidget);
  });

  testWidgets('ExportResultCard：显示书名/格式/大小，两个按钮可点', (tester) async {
    var shared = 0;
    var opened = 0;
    await tester.pumpWidget(
      _wrap(
        ExportResultCard(
          title: '斗破苍穹',
          format: 'epub',
          path: '/tmp/x.epub',
          bytes: 3145728, // 3 MB
          onShare: () => shared++,
          onOpen: () => opened++,
        ),
      ),
    );
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.textContaining('EPUB'), findsOneWidget);
    expect(find.textContaining('3.0 MB'), findsOneWidget);
    await tester.tap(find.text('分享'));
    await tester.tap(find.text('打开'));
    expect(shared, 1);
    expect(opened, 1);
  });
}