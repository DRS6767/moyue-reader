import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/android/material_search.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/search_feedback.dart';
import 'package:moyue_reader/ui/search_sort.dart';

Widget _host(Widget child) => MaterialApp(
  theme: AppTheme.build(),
  home: Scaffold(body: child),
);

Future<void> _usePhone(
  WidgetTester tester, {
  Size size = const Size(360, 640),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: size, textScaler: TextScaler.linear(textScale)),
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: SizedBox.expand()),
    ),
  );
}

void main() {
  setUp(() => AppColors.setDark(false));

  testWidgets('结果头在 360dp 与 2 倍字体下不溢出，排序入口保持 44dp 并可切换', (tester) async {
    await _usePhone(tester, textScale: 2);
    var value = SearchSortMode.timeAsc;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: const Size(360, 640),
            textScaler: const TextScaler.linear(2),
          ),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: StatefulBuilder(
              builder: (_, setState) => SearchResultHeader(
                summary: '找到 128 本/专辑 · 已查 246 个来源 · 仍在继续查找更多结果',
                value: value,
                onChanged: (next) {
                  value = next;
                  setState(() {});
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    final trigger = find.byType(SearchFilterButton);
    expect(tester.getSize(trigger).height, greaterThanOrEqualTo(44));
    expect(tester.getRect(trigger).right, lessThanOrEqualTo(360));

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.text('排序方式'), findsOneWidget);
    await tester.tap(find.widgetWithText(SearchOptionTile, '热度评分'));
    await tester.pumpAndSettle();
    expect(value, SearchSortMode.hot);
    expect(find.text('热度评分'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不支持评分的页面不展示无意义的热度档位', (tester) async {
    await tester.pumpWidget(
      _host(
        SearchResultHeader(
          summary: '共 12 条',
          value: SearchSortMode.timeAsc,
          allowHot: false,
          onChanged: (_) {},
        ),
      ),
    );
    await tester.tap(find.byType(SearchFilterButton));
    await tester.pumpAndSettle();

    expect(find.text('时间正序'), findsNWidgets(2));
    expect(find.text('时间倒序'), findsOneWidget);
    expect(find.text('热度评分'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图源弹层支持分组过滤、无结果清空、惰性构建和自定义文案', (tester) async {
    await _usePhone(tester);
    var buildCalls = 0;
    String? picked = 'src-b';
    const options = [
      AndroidSourceOption(
        id: 'src-a',
        name: '番茄图源',
        subtitle: 'fanqie.com',
        group: '热门',
      ),
      AndroidSourceOption(
        id: 'src-b',
        name: '轻小说图源',
        subtitle: 'light.example',
        group: '会员',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (_, setState) => AndroidSourcePicker(
                selected: picked,
                selectedName: '已选图源',
                allLabel: '全部图源',
                sourceLabel: '图源',
                optionsBuilder: () {
                  buildCalls++;
                  return options;
                },
                onChanged: (value) => setState(() => picked = value),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(buildCalls, 0);
    expect(find.text('已选图源'), findsOneWidget);
    expect(
      tester.getSize(find.byType(AndroidSourcePicker)).height,
      greaterThanOrEqualTo(44),
    );

    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pumpAndSettle();
    expect(buildCalls, 1);
    expect(find.text('选择图源'), findsOneWidget);
    expect(find.textContaining('名称或域名'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '会员');
    await tester.pumpAndSettle();
    expect(find.text('轻小说图源'), findsOneWidget);
    expect(find.text('番茄图源'), findsNothing);
    expect(find.text('全部图源'), findsNothing);

    await tester.enterText(find.byType(TextField), '完全不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的图源'), findsOneWidget);
    expect(find.text('清空筛选'), findsOneWidget);

    await tester.tap(find.text('清空筛选'));
    await tester.pumpAndSettle();
    expect(find.text('番茄图源'), findsOneWidget);
    expect(find.text('全部图源'), findsOneWidget);
    expect(find.text('轻小说图源'), findsOneWidget);

    final tomato = find.widgetWithText(SearchOptionTile, '番茄图源');
    await tester.ensureVisible(tomato);
    await tester.pumpAndSettle();
    await tester.tap(tomato);
    await tester.pumpAndSettle();
    expect(picked, 'src-a');
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有启用图源时给出明确空态且不显示筛选框', (tester) async {
    await tester.pumpWidget(
      _host(
        AndroidSourcePicker(
          options: const [],
          selected: null,
          allLabel: '全部图源',
          sourceLabel: '图源',
          onChanged: (_) {},
        ),
      ),
    );
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pumpAndSettle();

    expect(find.text('还没有启用的图源'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图源弹层在窄屏、2 倍字体和软键盘下仍可输入与滚动', (tester) async {
    await _usePhone(tester, textScale: 2);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    final options = [
      for (var i = 1; i <= 12; i++)
        AndroidSourceOption(
          id: 'src-$i',
          name: '一个名字比较长的测试图源 $i',
          subtitle: 'source-$i.long.example.com',
          group: i.isEven ? '会员图源' : '免费图源',
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: const Size(360, 640),
            textScaler: const TextScaler.linear(2),
            viewInsets: const EdgeInsets.only(bottom: 220),
          ),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: Center(
            child: AndroidSourcePicker(
              options: options,
              selected: null,
              sourceLabel: '图源',
              allLabel: '全部图源',
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), '会员图源');
    await tester.pumpAndSettle();
    expect(find.textContaining('匹配 6 个'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索失败反馈在横屏 2 倍字体下可滚动到重试按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 240));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: const Size(360, 240),
            textScaler: const TextScaler.linear(2),
          ),
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 240,
            child: SearchFeedback(
              top: 12,
              bottom: 12,
              icon: IosIcons.search_off_rounded,
              title: '这次没有找到「一个特别长的测试关键词」',
              hint: '部分来源可能暂时不可用，可以稍后重新搜索。',
              retry: () => retries++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final retry = find.text('重新搜索');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });
}
