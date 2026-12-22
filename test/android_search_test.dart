// 原生安卓搜索栏 / 书源弹层的回归测试。
//
// 这一层替掉的是原先自绘的 `IosGlass` 搜索框 + Overlay 跟随定位的下拉：
// 那套在窄屏、软键盘、页面切换时会错位甚至整块不显示。现在钉死三件事：
// 1) 栏高恒为 56、圆角是全圆（= 高度的一半），不会被 M3 默认 48 行高撑歪；
// 2) 有内容才出现清除键，点了清空输入且只回调一次 onClear；
// 3) 弹层里「全部书源」要真的回到「全部」（null），不能被当成"取消"。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/android/material_search.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: child,
  ))),
);

void main() {
  setUp(() => AppColors.setDark(false));

  testWidgets('搜索栏 56 高、全圆、有内容才出现清除键', (tester) async {
    final c = TextEditingController();
    final focus = FocusNode();
    var submits = 0;
    var clears = 0;

    await tester.pumpWidget(
      _host(
        AndroidSearchBar(
          controller: c,
          focusNode: focus,
          hintText: '书名 / 作者',
          onSubmit: (_) => submits++,
          onClear: () => clears++,
        ),
      ),
    );

    expect(tester.getSize(find.byType(AndroidSearchBar)).height, 56);
    expect(find.text('书名 / 作者'), findsOneWidget);
    expect(find.byIcon(Icons.cancel), findsNothing);

    final clip = tester.widget<ClipRRect>(
      find.descendant(
        of: find.byType(AndroidSearchBar),
        matching: find.byType(ClipRRect),
      ),
    );
    expect(clip.borderRadius, BorderRadius.circular(28));

    await tester.enterText(find.byType(TextField), '斗破');
    await tester.pump();
    expect(find.byIcon(Icons.cancel), findsOneWidget);
    // 输入不该被布局挤走：栏高固定，文字换行也不撑高。
    expect(tester.getSize(find.byType(AndroidSearchBar)).height, 56);

    await tester.tap(find.byIcon(Icons.cancel));
    await tester.pump();
    expect(c.text, isEmpty);
    expect(clears, 1);

    await tester.enterText(find.byType(TextField), '凡人');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(submits, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书源弹层：过滤、选中单项、回到全部', (tester) async {
    final picked = <String?>[];
    String? selected = 'src-b';

    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (_, setState) => AndroidSourcePicker(
            options: const [
              AndroidSourceOption(id: 'src-a', name: '书源甲', subtitle: 'a.com'),
              AndroidSourceOption(id: 'src-b', name: '书源乙', subtitle: 'b.com'),
              AndroidSourceOption(id: 'src-c', name: '书源丙', subtitle: 'c.com'),
            ],
            selected: selected,
            onChanged: (v) {
              picked.add(v);
              setState(() => selected = v);
            },
          ),
        ),
      ),
    );

    // 触发件显示当前源名。
    expect(find.text('书源乙'), findsOneWidget);

    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pumpAndSettle();
    expect(find.text('选择书源'), findsOneWidget);
    expect(find.text('3 个已启用'), findsOneWidget);

    // 过滤：只留丙。
    await tester.enterText(find.byType(TextField).last, '丙');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '书源丙'), findsOneWidget);
    expect(find.widgetWithText(ListTile, '书源甲'), findsNothing);

    await tester.tap(find.widgetWithText(ListTile, '书源丙'));
    await tester.pumpAndSettle();
    expect(picked, ['src-c']);
    expect(selected, 'src-c');
    expect(find.text('选择书源'), findsNothing);

    // 再打开，点「全部书源」应回调 null 而不是"取消"。
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '全部书源'));
    await tester.pumpAndSettle();
    expect(picked, ['src-c', null]);
    expect(tester.takeException(), isNull);
  });
}
