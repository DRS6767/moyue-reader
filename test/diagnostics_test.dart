/// AI 助手 · 运行时诊断（v1.26.73 加工具找 bug）
///
/// 两条链都要冒烟：
///  - `ErrorLog`：环形缓冲 / 计数 / 未读清零 / 堆栈截断 —— 纯逻辑，无 UI；
///  - `DiagnosticsCard`：把 app_diagnostics 的 data 画成卡片，堆栈默认折叠、
///    点一下展开 —— 渲染 + 交互。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/error_log.dart';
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
  group('ErrorLog', () {
    setUp(() => ErrorLog.instance.resetForTest());
    tearDown(() => ErrorLog.instance.resetForTest());

    test('record 累加 total/unseen，all() 新的在前', () {
      final log = ErrorLog.instance;
      log.record(message: '第一条', source: '下载');
      log.record(message: '第二条', source: '框架');

      expect(log.total, 2);
      expect(log.unseen, 2);

      final all = log.all();
      expect(all.length, 2);
      expect(all.first.message, '第二条'); // 新的在前
      expect(all.first.source, '框架');
      expect(all.last.message, '第一条');
    });

    test('markSeen 清零未读但不动 total', () {
      final log = ErrorLog.instance;
      log.record(message: 'x');
      expect(log.unseen, 1);
      log.markSeen();
      expect(log.unseen, 0);
      expect(log.total, 1);
    });

    test('空 message 被忽略', () {
      final log = ErrorLog.instance;
      log.record(message: '   ');
      expect(log.total, 0);
      expect(log.all(), isEmpty);
    });

    test('环形缓冲不超过 capacity', () {
      final log = ErrorLog.instance;
      for (var i = 0; i < ErrorLog.capacity + 5; i++) {
        log.record(message: 'e$i');
      }
      expect(log.all().length, ErrorLog.capacity);
      expect(log.total, ErrorLog.capacity + 5); // total 记累计，不受环形影响
    });

    test('堆栈只留前 6 非空行', () {
      final log = ErrorLog.instance;
      final stack = List.generate(12, (i) => '#$i frame').join('\n\n');
      log.record(message: 'boom', stack: stack);
      final r = log.all().first;
      expect(r.stack.split('\n').length, 6);
      expect(r.stack.startsWith('#0 frame'), isTrue);
    });

    test('clear 清空一切', () async {
      final log = ErrorLog.instance;
      log.record(message: 'a');
      log.record(message: 'b');
      await log.clear();
      expect(log.all(), isEmpty);
      expect(log.total, 0);
      expect(log.unseen, 0);
    });
  });

  group('DiagnosticsCard', () {
    testWidgets('有记录：标题计数 + 环境快照 + 来源标签 + 消息', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const DiagnosticsCard(
            data: {
              'total': 2,
              'items': [
                {
                  'at': '2026-12-05T10:11:12.000',
                  'source': '下载',
                  'message': '《斗破苍穹》第 1 章 失败：连接超时',
                },
                {
                  'at': '2026-12-05T10:10:00.000',
                  'source': '框架',
                  'message': 'setState() called after dispose()',
                  'stack': '#0 State.setState\n#1 Widget.build',
                },
              ],
              'env': {
                'version': '1.26.73',
                'sources': 40,
                'sources_enabled': 12,
                'shelf': 8,
                'running_tasks': 1,
              },
            },
          ),
        ),
      );

      expect(find.textContaining('运行时诊断 · 2 条记录'), findsOneWidget);
      expect(find.textContaining('v1.26.73'), findsOneWidget);
      expect(find.textContaining('书源 12/40'), findsOneWidget);
      expect(find.text('下载'), findsOneWidget);
      expect(find.text('框架'), findsOneWidget);
      expect(find.textContaining('连接超时'), findsOneWidget);
      // 堆栈默认折叠，不显示帧内容
      expect(find.textContaining('State.setState'), findsNothing);
    });

    testWidgets('点「堆栈」展开后显示帧内容', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const DiagnosticsCard(
            data: {
              'total': 1,
              'items': [
                {
                  'at': '2026-12-05T10:10:00.000',
                  'source': '异步',
                  'message': 'Unhandled exception',
                  'stack': '#0 main.<anonymous closure>\n#1 _rootRun',
                },
              ],
              'env': {'version': '1.26.73'},
            },
          ),
        ),
      );

      expect(find.textContaining('main.<anonymous'), findsNothing);
      await tester.tap(find.text('堆栈'));
      await tester.pumpAndSettle();
      expect(find.textContaining('main.<anonymous'), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);
    });

    testWidgets('无记录：显示提示文案与 0 条口径', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const DiagnosticsCard(
            data: {
              'total': 0,
              'items': <Map<String, dynamic>>[],
              'env': {'version': '1.26.73', 'shelf': 3},
            },
          ),
        ),
      );
      expect(find.textContaining('无错误记录'), findsOneWidget);
      expect(find.textContaining('没有捕获到未处理异常'), findsOneWidget);
    });

    testWidgets('记录多时默认折叠（前 6 条），可展开全部', (tester) async {
      final many = [
        for (var i = 0; i < 10; i++)
          {'source': '源', 'message': '错误$i', 'at': null},
      ];
      await tester.pumpWidget(
        _wrap(
          DiagnosticsCard(
            data: {
              'total': 10,
              'items': many,
              'env': {'version': '1.26.78'},
            },
          ),
        ),
      );
      expect(find.textContaining('运行时诊断 · 10 条记录'), findsOneWidget);
      // 前 6 条在，第 7 条默认不在
      expect(find.text('错误0'), findsOneWidget);
      expect(find.text('错误5'), findsOneWidget);
      expect(find.text('错误6'), findsNothing);
      expect(find.textContaining('展开全部 10 条'), findsOneWidget);
      // 展开
      await tester.tap(find.textContaining('展开全部 10 条'));
      await tester.pumpAndSettle();
      expect(find.text('错误9'), findsOneWidget);
    });
  });
}
