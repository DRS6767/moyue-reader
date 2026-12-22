// 网页下载 TXT 页的操作按钮布局回归。
//
// 用户报：设置里「网页下载 TXT」的「识别页面 / 粘贴地址 / 下载并入库」文字
// 比按钮本体还宽，release 下直接压到邻居上。窄屏使用两行布局，系统字体放大
// 或窗口更窄时改为三个全宽按钮。本测试钉住默认字号与系统大字号都不溢出。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/ui/web_txt_page.dart';

Future<void> _pumpPage(WidgetTester tester, TextScaler textScaler) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(size: const Size(360, 740), textScaler: textScaler),
          child: const WebTxtPage(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  await tester.scrollUntilVisible(
    find.text('识别页面'),
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('网页下载 TXT：360dp 窄屏上操作按钮不溢出', (tester) async {
    await _pumpPage(tester, TextScaler.noScaling);
    expect(
      tester.takeException(),
      isNull,
      reason: '按钮文字必须包在胶囊里；溢出会抛 RenderFlex overflow',
    );
    expect(find.text('识别页面'), findsOneWidget);
    expect(find.text('粘贴地址'), findsOneWidget);
    expect(find.text('下载并入库'), findsOneWidget);
  });

  for (final scale in [1.6, 2.0]) {
    testWidgets('网页下载 TXT：360dp 屏、$scale 倍系统字体下操作按钮不溢出', (tester) async {
      await _pumpPage(tester, TextScaler.linear(scale));
      expect(tester.takeException(), isNull, reason: '系统字体放大时按钮文字也必须完整可读');
      expect(find.text('识别页面'), findsOneWidget);
      expect(find.text('粘贴地址'), findsOneWidget);
      expect(find.text('下载并入库'), findsOneWidget);
    });
  }

  testWidgets('网页下载 TXT：剪贴板为空时给出页面内提示', (tester) async {
    await _pumpPage(tester, TextScaler.noScaling);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return null;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.tap(find.text('粘贴地址'));
    await tester.pumpAndSettle();
    expect(find.text('剪贴板里没有可粘贴的地址，请先复制网页链接'), findsOneWidget);
  });

  test('网页下载成功文案使用书架里的真实结果，不暴露 AI 工具说明', () {
    const result = OpResult.ok(
      '**下一步（重要）**：问我要不要配封面，并用 `scrape_book` 补章。',
      data: {'title': '星海归途', 'chapters': 42, 'chars': 123456},
    );
    final summary = webTxtResultSummary(result);
    expect(summary, contains('《星海归途》已经放进书架。'));
    expect(summary, contains('共 42 章，约 12.3 万字。'));
    expect(summary, contains('去书架点开翻几章'));
    expect(summary, isNot(contains('**')));
    expect(summary, isNot(contains('配封面')));
    expect(summary, isNot(contains('scrape_book')));
  });

  test('网页下载失败文案清理 Markdown 和内部工具名', () {
    const result = OpResult.fail(
      '这一页没找到入口。\n**下一步**：可用 `scrape_book` 逐章扒，或用 `fetch_txt_book`。',
    );
    final summary = webTxtResultSummary(result);
    expect(summary, contains('AI 助手的「扒书」功能逐章抓取'));
    expect(summary, contains('网页下载功能'));
    expect(summary, isNot(contains('**')));
    expect(summary, isNot(contains('`')));
    expect(summary, isNot(contains('scrape_book')));
    expect(summary, isNot(contains('fetch_txt_book')));
  });
}
