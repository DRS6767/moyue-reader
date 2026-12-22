// 书架分组弹层在窄屏、大字体、长分组名、多分组与键盘弹起时的回归。
//
// 用户路径：长按书架里的书 → 移动到分组（或批量移动到分组）。
// 之前的不可滚动 Column 在分组多或键盘弹起时会把输入框 / 移出分组裁掉，
// 长分组名也会在「当前」标签旁触发横向溢出。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

Future<Future<String?>> _openGroupSheet(
  WidgetTester tester, {
  required List<String> groups,
  String? currentGroup,
  TextScaler textScaler = TextScaler.noScaling,
  double keyboardHeight = 0,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
  addTearDown(tester.view.reset);

  late Future<String?> result;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: const Size(360, 740), textScaler: textScaler),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () {
                result = showIosSheet<String>(
                  context,
                  ShelfGroupSheet(groups: groups, currentGroup: currentGroup),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );

  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(find.byType(ShelfGroupSheet), findsOneWidget);
  return result;
}

void main() {
  testWidgets('窄屏大字体、长分组名且分组很多时：不溢出，列表可滚，输入与移出分组仍可达', (tester) async {
    const longGroup = '这是一个故意写得非常非常长的睡前历史考据与每日复盘专属分组名称';
    const lastGroup = '最后一个分组';
    final groups = <String>[
      longGroup,
      for (var i = 1; i <= 16; i++) '分组 $i',
      lastGroup,
    ];

    final pending = await _openGroupSheet(
      tester,
      groups: groups,
      currentGroup: longGroup,
      textScaler: TextScaler.linear(1.6),
      keyboardHeight: 300,
    );

    expect(
      tester.takeException(),
      isNull,
      reason: '长分组名与窄屏不能触发 RenderFlex overflow',
    );
    expect(find.text('当前'), findsOneWidget);

    final groupLabel = tester.widget<Text>(
      find.byWidgetPredicate((w) => w is Text && w.data == longGroup),
    );
    expect(groupLabel.maxLines, 1);
    expect(groupLabel.overflow, TextOverflow.ellipsis);

    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('shelf-group-name-field')),
    );
    expect(field.maxLength, kShelfGroupNameMaxLength);
    expect(field.controller?.text, longGroup);

    final list = find.byKey(const ValueKey('shelf-group-list'));
    final remove = find.byKey(const ValueKey('shelf-group-remove'));
    expect(list, findsOneWidget);
    expect(remove, findsOneWidget);

    // 键盘 300dp 弹起后，面板底边在 440dp；两个固定控件必须都在其上。
    final inputRect = tester.getRect(
      find.byKey(const ValueKey('shelf-group-name-field')),
    );
    final removeRect = tester.getRect(remove);
    expect(inputRect.bottom, lessThanOrEqualTo(440));
    expect(removeRect.bottom, lessThanOrEqualTo(440));
    expect(inputRect.overlaps(removeRect), isFalse);

    final scrollable = find.descendant(
      of: list,
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text(lastGroup),
      120,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(lastGroup));
    await tester.pumpAndSettle();

    expect(await pending, lastGroup);
    expect(find.byType(ShelfGroupSheet), findsNothing);
  });

  testWidgets('单本已有分组：移出分组把空字符串作为选择结果返回', (tester) async {
    final pending = await _openGroupSheet(
      tester,
      groups: const ['睡前', '考据'],
      currentGroup: '睡前',
    );

    final remove = find.byKey(const ValueKey('shelf-group-remove'));
    expect(remove, findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();

    expect(await pending, '');
    expect(find.byType(ShelfGroupSheet), findsNothing);
  });

  testWidgets('单本未分组：不显示移出分组，清洗首尾空格后提交新名称', (tester) async {
    final pending = await _openGroupSheet(
      tester,
      groups: const ['睡前'],
      currentGroup: '',
    );

    expect(find.byKey(const ValueKey('shelf-group-remove')), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('shelf-group-name-field')),
      '  考据  ',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(await pending, '考据');
  });

  testWidgets('批量移动：直接回车空名按取消关闭，不误把所有书移出分组', (tester) async {
    final pending = await _openGroupSheet(
      tester,
      groups: const ['睡前'],
      currentGroup: null,
    );

    expect(find.byKey(const ValueKey('shelf-group-remove')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shelf-group-name-field')));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(await pending, isNull);
    expect(find.byType(ShelfGroupSheet), findsNothing);
  });
}
