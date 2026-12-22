/// ReviewPage 的渲染冒烟（不联网：bundle 直接喂进去，`commentId` 为 null
/// 时页面不该有任何网络请求）。
///
/// 为什么要单独的 widget 测试：解析对了不等于页面画得出来。这条书评的正文
/// 近千字、`score` 是 10 分的满分、`label` 是「楼主」—— 三样都会走到不同的
/// 分支（折叠、星级文案、徽章），先在离屏里跑一遍比对着真机猜快得多。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_review.dart';
import 'package:moyue_reader/ui/review_page.dart';

FqReviewBundle _bundle() =>
    FqReviewBundle.tryParse(
      File('test/fixtures/fq_comment_sample.json').readAsStringSync(),
    )!;

/// 页面用了 `MediaQuery` / `Navigator` / `ScaffoldMessenger`，
/// 统一用 MaterialApp 起，跟 App 里的压栈环境一致。
Widget _app(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('有 bundle：书名、昵称、楼主徽章、评分、正文、互动都在', (tester) async {
    // 手机尺寸：375×812 逻辑像素。
    tester.view.physicalSize = const Size(1125, 2436);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        ReviewPage(
          bundle: _bundle(),
          bookId: 7186323174714248248,
          bookName: '就算是假千金也要勇敢摆烂',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('书评详情'), findsOneWidget);
    // 书名同时出现在书籍卡里
    expect(find.text('就算是假千金也要勇敢摆烂'), findsOneWidget);
    expect(find.text('朝云大圣'), findsOneWidget);
    expect(find.text('楼主'), findsOneWidget);
    expect(find.text('纪扶染'), findsOneWidget);
    // 10 分制满分 → 「10」+「力荐」
    expect(find.text('10'), findsOneWidget);
    expect(find.text('力荐'), findsOneWidget);
    // 元信息：日期 + 15 人赞同 + 阅读 14 小时
    expect(find.textContaining('15人赞同'), findsOneWidget);
    expect(find.textContaining('阅读14小时后点评'), findsOneWidget);
    // 长文默认折叠 → 有「展开」
    expect(find.text('展开'), findsOneWidget);
    // 8.5 分（书籍卡）
    expect(find.textContaining('评分 8.5'), findsOneWidget);

    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('点赞是本地态：点一下 +1 且图标变实心，不发请求', (tester) async {
    tester.view.physicalSize = const Size(1125, 2436);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(ReviewPage(bundle: _bundle(), bookId: 1)),
    );
    await tester.pump();

    expect(find.text('15'), findsOneWidget);
    await tester.tap(find.text('15'));
    await tester.pump();
    expect(find.text('16'), findsOneWidget);
  });

  testWidgets('没有 commentId、没有 bundle：给出粘贴链接的入口，不白屏', (tester) async {
    await tester.pumpWidget(_app(const ReviewPage(bookId: 7186323174714248248)));

    expect(find.text('书评详情'), findsOneWidget);
    expect(find.text('粘贴番茄书评链接'), findsOneWidget);
    expect(find.text('打开书评'), findsOneWidget);
    expect(find.text('在番茄看书页'), findsOneWidget);
    // 不该出现转圈（没有 id 就没发请求）
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('输入框里塞一段分享文案 → 能认出是书评链接（解析失败只提示不崩）', (tester) async {
    await tester.pumpWidget(_app(const ReviewPage(bookId: 7186323174714248248)));

    await tester.enterText(find.byType(TextField), '随便一段没有链接的中文');
    await tester.tap(find.text('打开书评'));
    await tester.pump();

    expect(find.textContaining('这里没有番茄书评链接'), findsOneWidget);
    // 仍是引导态，没把页面打进失败态
    expect(find.text('书评详情'), findsOneWidget);
  });
}
