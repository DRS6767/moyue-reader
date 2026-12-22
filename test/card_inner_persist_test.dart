/// 卡内折叠列表 / 诊断行的展开态持久化（v1.26.83）。
///
/// 与 `ToolTraceTile` 同一问题，只是这些组件在卡片**内部**，键要由卡片身份
/// 拼出来。这里通过 `PersistScope` 提供身份，验证：
///   · 同身份卸载重建后恢复；
///   · 换身份（换一张卡）不继承。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/assistant/ui/widgets/persist_scope.dart';
import 'package:moyue_reader/core/theme.dart';

Widget _host(ValueNotifier<bool> alive, Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: AppColors.bg,
    body: ValueListenableBuilder<bool>(
      valueListenable: alive,
      builder: (_, on, __) =>
          on ? SingleChildScrollView(child: child) : const SizedBox.shrink(),
    ),
  ),
);

Map<String, dynamic> _diagData(int n) => {
  'items': [
    for (var i = 0; i < n; i++)
      {
        'source': 'reader',
        'message': '错误 $i',
        'stack': 'stack line $i',
        'at': '2026-12-06T10:00:00Z',
      },
  ],
  'total': n,
};

Map<String, dynamic> _sources(int n) => {
  'items': [
    for (var i = 0; i < n; i++)
      {'name': '源$i', 'enabled': true, 'kind': 'html'},
  ],
  'total': n,
};

void main() {
  group('DiagnosticsCard 内层堆栈展开跨销毁存活', () {
    testWidgets('展开第一条堆栈 → 卸载 → 回来仍展开', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(
        _host(
          alive,
          PersistScope(
            id: 's:0:1',
            child: DiagnosticsCard(data: _diagData(2)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('stack line 0'), findsNothing);
      await tester.tap(find.text('堆栈').first);
      await tester.pumpAndSettle();
      expect(find.text('stack line 0'), findsOneWidget);

      alive.value = false;
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(
        find.text('stack line 0'),
        findsOneWidget,
        reason: '用户展开过的那条堆栈不该自己收起来',
      );
    });

    testWidgets('换一个卡片身份不继承上一张的展开态', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(
        _host(
          alive,
          PersistScope(
            id: 's:0:1',
            child: DiagnosticsCard(data: _diagData(2)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('堆栈').first);
      await tester.pumpAndSettle();
      expect(find.text('stack line 0'), findsOneWidget);

      // 换身份 = 另一条消息里的另一张卡
      await tester.pumpWidget(
        _host(
          alive,
          PersistScope(
            id: 's:0:9',
            child: DiagnosticsCard(data: _diagData(2)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('stack line 0'), findsNothing);
    });
  });

  group('SourceListCard 展开全部跨销毁存活', () {
    testWidgets('展开全部 → 卸载 → 回来仍展开', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(
        _host(
          alive,
          PersistScope(
            id: 's:0:2',
            child: SourceListCard(data: _sources(8)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 默认只露 5 条，第 8 条（源7）不该出现
      expect(find.textContaining('源7'), findsNothing);
      await tester.tap(find.textContaining('展开全部'));
      await tester.pumpAndSettle();
      expect(find.textContaining('源7'), findsOneWidget);

      alive.value = false;
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(
        find.textContaining('源7'),
        findsOneWidget,
        reason: '「展开全部」是用户的选择，滚动回来不该被重置',
      );
    });
  });
}