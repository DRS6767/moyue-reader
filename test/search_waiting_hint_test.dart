import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/search_page.dart';
import 'package:moyue_reader/ui/widgets.dart';

void main() {
  setUp(() => AppColors.setDark(false));

  testWidgets('搜索等待态给出关键词、来源进度说明和搜索图标', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SearchWaitingHint(keyword: '诡秘之主', sourceCount: 260),
        ),
      ),
    );

    expect(find.byType(EmptyHint), findsOneWidget);
    expect(find.text('正在搜索「诡秘之主」'), findsOneWidget);
    expect(find.text('结果会按书源陆续出现，先返回的先显示。'), findsOneWidget);
    expect(find.byIcon(IosIcons.travel_explore_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('尚无可用来源时仍明确告知正在连接书源', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SearchWaitingHint(keyword: '   ', sourceCount: 0)),
      ),
    );

    expect(find.text('正在搜索'), findsOneWidget);
    expect(find.text('正在连接书源，找到后会立即显示在这里。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp、2 倍字体、超长关键词下可滚动且无布局溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const keyword = '这是一本书名特别特别特别特别特别长的测试关键词用来验证换行和滚动表现';
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: ListView(
              padding: const EdgeInsets.only(top: 48, bottom: 20),
              children: const [
                SearchWaitingHint(keyword: keyword, sourceCount: 0),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('正在搜索「$keyword」'), findsOneWidget);
    expect(find.text('正在连接书源，找到后会立即显示在这里。'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(find.byType(ListView), const Offset(0, -240));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
