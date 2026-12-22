import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/task_board.dart';
import 'package:moyue_reader/ui/download_tasks_page.dart';

void main() {
  setUp(TaskBoard.instance.reset);
  tearDown(TaskBoard.instance.reset);

  testWidgets('失败和取消的任务保留真实进度，不误显示 100%', (tester) async {
    final board = TaskBoard.instance;
    board.begin(
      id: 'failed',
      title: '下到一半网络断开',
      kind: '下载',
      done: 35,
      total: 100,
    );
    board.finish('failed', error: '网络中断');
    board.begin(
      id: 'cancelled',
      title: '中途停止',
      kind: '下载',
      done: 12,
      total: 30,
    );
    board.finish('cancelled', cancelled: true);

    await tester.pumpWidget(const MaterialApp(home: DownloadTasksPage()));
    await tester.pumpAndSettle();

    expect(find.text('35%'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('100%'), findsNothing);
    expect(find.text('网络中断'), findsOneWidget);
    expect(find.text('中途停止'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('真正成功的任务仍显示 100%', (tester) async {
    final board = TaskBoard.instance;
    board.begin(id: 'ok', title: '下完了', kind: '下载', done: 100, total: 100);
    board.finish('ok');

    await tester.pumpWidget(const MaterialApp(home: DownloadTasksPage()));
    await tester.pumpAndSettle();

    expect(find.text('100%'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
