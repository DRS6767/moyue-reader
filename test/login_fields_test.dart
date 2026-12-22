import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/login_fields.dart';

void main() {
  testWidgets('密码栏保持输入并响应显示切换、提交、等待和错误状态', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var obscure = true;
    var submits = 0;
    Future<void> show({bool busy = false, String? error}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: passwordLoginFields(
              password: controller,
              passwordHint: '密码（可含符号）',
              obscure: obscure,
              toggleVisibility: () => obscure = !obscure,
              busy: busy,
              onSubmit: () => submits++,
              error: error,
              status: busy ? '正在登录…' : null,
            ),
          ),
        ),
      ),
    );

    await show();
    TextField field() => tester.widget<TextField>(find.byType(TextField));
    expect(field().obscureText, isTrue);
    expect(field().decoration!.hintText, '密码（可含符号）');
    await tester.enterText(find.byType(TextField), 'sample');
    await tester.tap(find.byType(IconButton));
    await show();
    expect(field().obscureText, isFalse);
    expect(field().controller!.text, 'sample');
    await tester.tap(find.text('登录'));
    expect(submits, 1);
    await show(busy: true);
    expect(field().enabled, isFalse);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.text('正在登录…'), findsOneWidget);
    await show(error: '请检查输入');
    expect(field().enabled, isTrue);
    expect(find.text('请检查输入'), findsOneWidget);
    expect(find.text('正在登录…'), findsNothing);
  });
}
