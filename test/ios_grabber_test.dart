import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/components.dart';

void main() {
  Future<void> openSheet(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showIosSheet<void>(
                  context,
                  const SizedBox(
                    key: ValueKey('sheet-content'),
                    height: 320,
                    width: double.infinity,
                    child: Center(child: Text('面板内容')),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsOneWidget);
  }

  testWidgets('showIosSheet 里拖抓手能关掉面板', (tester) async {
    await openSheet(tester);
    await tester.drag(find.byType(IosGrabber), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsNothing);
  });

  // 真机上那 30dp 抓手本身收不到指针，所以关闭手势必须铺在整张 sheet 上。
  testWidgets('拖面板正文（不是抓手）也能关掉', (tester) async {
    await openSheet(tester);
    await tester.drag(find.text('面板内容'), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsNothing);
  });

  testWidgets('PopScope 禁止关闭时下拉不会误关，程序化关闭仍生效', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showIosSheet<void>(
                context,
                Builder(
                  builder: (sheetContext) => PopScope(
                    canPop: false,
                    child: SizedBox(
                      height: 320,
                      width: double.infinity,
                      child: TextButton(
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        child: const Text('保存完成'),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('open protected'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open protected'));
    await tester.pumpAndSettle();

    await tester.drag(find.text('保存完成'), const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsOneWidget);

    await tester.tap(find.text('保存完成'));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsNothing);
  });
  testWidgets('轻拖一下不会误关', (tester) async {
    await openSheet(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(IosGrabber)),
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsOneWidget);
  });

  testWidgets('抓手本体只是视觉：30dp 高、不自己关页面', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: IosGrabber())),
      ),
    );
    expect(tester.getSize(find.byType(IosGrabber)).height, 30);
    await tester.drag(find.byType(IosGrabber), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(find.byType(IosGrabber), findsOneWidget);
  });
  testWidgets('键盘弹起时整张 sheet 跟着抬起（v1.33.x 修遮挡）', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await openSheet(tester);
    final content = find.byKey(const ValueKey('sheet-content'));
    final before = tester.getRect(content);
    tester.view.viewInsets = const FakeViewPadding(bottom: 900); // 300dp 键盘
    await tester.pumpAndSettle();
    final after = tester.getRect(content);
    expect(after.bottom, lessThanOrEqualTo(500));
    expect(
      after.bottom,
      closeTo(before.bottom - 300, 0.5),
      reason: 'sheet 底边必须跟着键盘上移；否则「导入书源」输入框下面的按钮会被盖住',
    );
  });
}
