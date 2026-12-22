/// AI 助手 · 批量操作汇总卡（v1.26.75）渲染冒烟。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: AppColors.bg,
    body: SingleChildScrollView(
      child: Column(children: [child]),
    ),
  ),
);

void main() {
  testWidgets('BulkActionCard 清缓存：大字 + 两个指标 + 书名 chip + 脚注', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BulkActionCard(
          title: '缓存清理完成',
          icon: IosIcons.cleaning_services_outlined,
          headline: '128.0 MB',
          caption: '已释放',
          accent: const Color(0xFF34C759),
          stats: const {'本书': '3', '章节文件': '420'},
          chipsLabel: '已清理的书',
          chips: const ['斗破苍穹', '诡秘之主', '完美世界'],
          footnote: '阅读进度、书签、划线都没动。',
        ),
      ),
    );
    expect(find.text('缓存清理完成'), findsOneWidget);
    expect(find.text('128.0 MB'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('420'), findsOneWidget);
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.text('完美世界'), findsOneWidget);
    expect(find.textContaining('阅读进度'), findsOneWidget);
  });

  testWidgets('BulkActionCard 补封面：filled 大字 + 没找到 chip + 待处理脚注', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BulkActionCard(
          title: '补封面完成',
          icon: IosIcons.image_outlined,
          headline: '7',
          caption: '本已补上',
          accent: AppColors.accent,
          stats: const {'没找到': '2', '待处理': '0'},
          chipsLabel: '这几本没找到封面',
          chips: const ['无名书A', '无名书B'],
          footnote: '书架里没封面的书都处理过了。',
        ),
      ),
    );
    expect(find.text('补封面完成'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('无名书A'), findsOneWidget);
    expect(find.textContaining('都处理过了'), findsOneWidget);
  });

  testWidgets('BulkActionCard chips 超 8 个折叠成 +N', (tester) async {
    await tester.pumpWidget(
      _wrap(
        BulkActionCard(
          title: '缓存清理完成',
          icon: IosIcons.cleaning_services_outlined,
          headline: '1.0 GB',
          caption: '已释放',
          accent: const Color(0xFF34C759),
          chips: List.generate(12, (i) => '书$i'),
        ),
      ),
    );
    expect(find.text('书0'), findsOneWidget);
    expect(find.text('书7'), findsOneWidget);
    expect(find.text('书8'), findsNothing);
    expect(find.text('+4'), findsOneWidget);
  });
}
