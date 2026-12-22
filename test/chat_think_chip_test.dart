/// 输入框动作条（批 81 新版）：左侧「深度思考 / 智能搜索」胶囊，
/// 右侧「换模型」下拉 + 附件加号 + 发送键。
///
/// 这里锁四件事：① 两个开关胶囊在左、换模型下拉在右且同一水平轴；
/// ② 没有语音接口，不该出现麦克风；③ 390dp 屏不溢出；
/// ④ 换模型下拉项是大字型号 + 小字供应商，点选即切换当前档案。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/config/profile.dart';
import 'package:moyue_reader/assistant/config/profile_store.dart';
import 'package:moyue_reader/assistant/config/ui_prefs.dart';
import 'package:moyue_reader/assistant/core/agent_runner.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

Future<void> _pumpChat(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390 * 3, 900 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      home: const Scaffold(body: AssistantChatPage()),
    ),
  );
  await _settle(tester);
}

void main() {
  testWidgets('动作条：左胶囊 / 右换模型下拉 + 附件 + 发送，无麦克风、不溢出', (tester) async {
    await AssistantPrefs.instance.setModelThinking(true);
    await _pumpChat(tester);

    final think = find.text('深度思考');
    final web = find.text('智能搜索');
    final dropdown = find.byType(DropdownMenu<String>);
    final add = find.byTooltip('添加附件');
    final send = find.byTooltip('发送');

    expect(think, findsOneWidget, reason: '左侧应有「深度思考」胶囊');
    expect(web, findsOneWidget, reason: '左侧应有「智能搜索」胶囊');
    expect(dropdown, findsOneWidget, reason: '右侧应有「换模型」DropdownMenu');
    expect(find.text('换模型'), findsOneWidget, reason: '下拉触发器应显示「换模型」');
    expect(add, findsOneWidget, reason: '应有附件加号');
    expect(send, findsOneWidget, reason: '应有发送键（禁用态也带 Tooltip）');
    expect(find.byIcon(IosIcons.mic_none_rounded), findsNothing,
        reason: '没有语音接口，不该有麦克风图标');
    expect(find.byIcon(IosIcons.auto_awesome_outlined), findsNothing,
        reason: '「深度思考」前面不应带图标');
    expect(find.byIcon(IosIcons.language_rounded), findsNothing,
        reason: '「智能搜索」前面不应带图标');
    expect(find.text('选择模型'), findsNothing, reason: '旧的「选择模型」胶囊应已移除');
    expect(
      find.ancestor(of: think, matching: find.byType(SingleChildScrollView)),
      findsNothing,
      reason: '胶囊固定在输入框里，不再横向滚动',
    );

    final rThink = tester.getRect(think);
    final rWeb = tester.getRect(web);
    final rDrop = tester.getRect(dropdown);
    final rAdd = tester.getRect(add);
    final rSend = tester.getRect(send);

    // 左右分区：两个胶囊整体在换模型下拉左侧。
    expect(rWeb.right, lessThanOrEqualTo(rDrop.left + 0.5),
        reason: '深度思考/智能搜索胶囊应排在换模型下拉左侧');
    expect(rThink.left, lessThan(rWeb.left));
    // 右侧顺序：下拉 → 附件 → 发送。
    expect(rDrop.right, lessThanOrEqualTo(rAdd.left + 0.5));
    expect(rAdd.right, lessThanOrEqualTo(rSend.left + 0.5));

    // 同一水平轴。
    expect((rThink.center.dy - rWeb.center.dy).abs(), lessThan(1.0));
    expect((rWeb.center.dy - rDrop.center.dy).abs(), lessThan(1.0),
        reason: '三个胶囊排在同一水平轴');
    expect((rDrop.center.dy - rAdd.center.dy).abs(), lessThan(2.0));
    expect((rAdd.center.dy - rSend.center.dy).abs(), lessThan(2.0));

    expect(tester.takeException(), isNull, reason: '390dp 屏动作条不应溢出');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });

  testWidgets('换模型下拉项：大字型号 + 小字供应商，点选即切换当前档案', (tester) async {
    final store = ProfileStore.instance;
    final p1 = AiProfile(
      id: 'batch81_chip_a',
      name: '渠道甲',
      baseUrl: 'http://127.0.0.1:1',
      model: 'model-alpha-81',
    );
    final p2 = AiProfile(
      id: 'batch81_chip_b',
      name: '渠道乙',
      baseUrl: 'http://127.0.0.1:2',
      model: 'model-beta-81',
    );
    await store.upsert(p1);
    await store.upsert(p2);
    await store.setActive(p1.id);
    addTearDown(() async {
      // 只恢复激活项；不 remove（remove 到空会触发 seedFreeSources 补预设，
      // 反而污染同一进程里后续测试的档案列表）。
      await store.setActive(p1.id);
    });

    await _pumpChat(tester);

    await tester.tap(find.byType(DropdownMenu<String>));
    await _settle(tester);

    final modelA = find.text('model-alpha-81');
    final provA = find.text('渠道甲');
    final modelB = find.text('model-beta-81');
    final provB = find.text('渠道乙');
    expect(modelA, findsWidgets, reason: '下拉项应显示大字模型型号');
    expect(provA, findsWidgets, reason: '下拉项应显示小字供应商名');
    expect(modelB, findsWidgets);
    expect(provB, findsWidgets);

    final modelStyle = tester.widget<Text>(modelA.last).style;
    final provStyle = tester.widget<Text>(provA.last).style;
    expect(modelStyle?.fontSize, greaterThan(provStyle?.fontSize ?? 99),
        reason: '型号字号应大于供应商字号');

    await tester.tap(modelB.last);
    await _settle(tester);
    expect(store.active?.id, p2.id, reason: '点选下拉项后当前档案应切到选中的那份');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });
}