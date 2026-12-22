import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/glass/glass_components.dart';

void main() {
  setUp(() => AppColors.setDark(false));

  testWidgets('GlassButton 可点击并带文字', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassButton(label: '开始阅读', onTap: () => taps++),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('开始阅读'), findsOneWidget);

    await tester.tap(find.text('开始阅读'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(taps, 1);
  });

  testWidgets('GlassToggle 点击切换并回调', (tester) async {
    var value = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 56,
              child: StatefulBuilder(
                builder: (context, setState) => GlassToggle(
                  value: value,
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(value, isFalse);

    await tester.tap(find.byType(GlassToggle));
    await tester.pump(const Duration(milliseconds: 400));
    expect(value, isTrue);

    await tester.tap(find.byType(GlassToggle));
    await tester.pump(const Duration(milliseconds: 400));
    expect(value, isFalse);
  });

  testWidgets('GlassSlider 拖动改变数值', (tester) async {
    var value = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: StatefulBuilder(
                builder: (context, setState) => GlassSlider(
                  value: value,
                  min: 0,
                  max: 40,
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));

    final slider = find.byType(GlassSlider);
    expect(slider, findsOneWidget);

    await tester.drag(slider, const Offset(120, 0));
    await tester.pump(const Duration(milliseconds: 60));
    expect(value, greaterThan(0));
    expect(value, lessThanOrEqualTo(40));
  });
}
