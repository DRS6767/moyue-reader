/// 设置页几条点名的排版规则（v1.26.35），用断言钉住而不是靠注释：
///   · 「关于」永远在最下面；
///   · 「AI 助手」带「实验性」小字；
///   · 分组顺序表与页面里实际铺的顺序必须一致。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/settings_page.dart';

void main() {
  group('设置页分组顺序', () {
    test('「关于」是最后一个', () {
      expect(SettingsPage.kTitlesInOrder.last, '关于');
    });

    test('「AI 助手」紧挨在「关于」上面', () {
      final t = SettingsPage.kTitlesInOrder;
      expect(t[t.length - 2], 'AI 助手');
    });

    test('顺序表不含重复项（重复会让平板左栏出现两个同名分类）', () {
      final t = SettingsPage.kTitlesInOrder;
      expect(t.toSet().length, t.length);
    });

    test('常用项（书源）排在最前，不被 AI 挤下去', () {
      expect(SettingsPage.kTitlesInOrder.first, '书源');
    });

    test('页面实际铺出来的分组顺序 == kTitlesInOrder', () {
      // 光测常量表不够：有人改了 `_sections` 里的书写顺序、没动常量表，
      // 那种「表对了页错了」的情况必须也能抓到。
      //
      // 设置页依赖全局 `app`（书源计数）与主题信号，在纯 widget 测试里整页
      // pump 起来要伪造一堆环境；而顺序是**书写顺序**决定的，直接按源码里
      // `SettingsSection(` 的出现次序取第一个字符串字面量更直接，也更稳。
      final src = File('lib/ui/settings_page.dart').readAsStringSync();
      final re = RegExp(r"SettingsSection\(\s*\n?\s*'([^']+)'");
      final actual = <String>[
        for (final m in re.allMatches(src)) m.group(1)!,
      ];
      expect(
        actual,
        SettingsPage.kTitlesInOrder,
        reason: '分组书写顺序与 kTitlesInOrder 不一致 —— 改顺序要两边一起改',
      );
    });
  });

  group('分组标题的小字标签', () {
    test('IosGroup / IosSectionHeader 默认不带 badge', () {
      // 默认 null：既有调用点（书源 / 朗读 / 外观…）不该凭空多出小字。
      const g = IosGroup(children: <Widget>[]);
      expect(g.headerBadge, isNull);

      const h = IosSectionHeader('x');
      expect(h.badge, isNull);
    });

    test('badge 传进来能取到', () {
      const g = IosGroup(
        header: 'AI 助手',
        headerBadge: '实验性',
        children: <Widget>[],
      );
      expect(g.headerBadge, '实验性');

      const h = IosSectionHeader('AI 助手', badge: '实验性');
      expect(h.badge, '实验性');
    });

    test('设置页的实验性小字是「实验性」', () {
      expect(SettingsPage.kExperimentalBadge, '实验性');
    });
  });

  group('平板双窗格的左栏排版（v1.33.3）', () {
    final src = File('lib/ui/settings_page.dart').readAsStringSync();

    test('左栏列表底部预留整块 Dock 高度', () {
      // 手机端的单列列表是 `ListView(padding: top: topInset, bottom:
      // bottomInset)`；平板左栏一度只留了 `bottom: 8`，最后两项（AI 助手 /
      // 关于）被悬浮 Dock 永久压住，滚到底也露不出来。
      //
      // 判据直接读源码：左栏 `_tile(` 的循环与它同属一个 ListView，中间不许
      // 出现 `bottom: 8` 这种「只留 8dp」的写法。
      final left = RegExp(
        r'Expanded\(\s*child:\s*ListView\([\s\S]*?_tile\(sections\[k\]',
      ).firstMatch(src);
      expect(left, isNotNull, reason: '没找到左栏的分类列表');
      final body = left!.group(0)!;
      expect(
        body.contains('bottom: widget.bottomInset'),
        isTrue,
        reason: '左栏列表底部要留出悬浮 Dock 的高度，否则最后一项被压住',
      );
      expect(
        RegExp(r'bottom:\s*8\b').hasMatch(body),
        isFalse,
        reason: 'bottom: 8 不够——Dock 是覆盖层，不是布局层',
      );
    });

    test('左栏不再钉一行版本号', () {
      // 那一行本身占掉 Dock 上方的位置，把「关于」挤出可视区；用户要求直接
      // 显示内容，不要版本锚点。
      expect(
        src.contains('耄耋阅读 v'),
        isFalse,
        reason: '左栏的版本行已删；版本只在「关于」那一项里显示',
      );
    });
  });

  group('SettingsSection 的 badge 字段', () {
    test('不传时为 null', () {
      final s = SettingsSection(
        '书源',
        const IconData(0xe000, fontFamily: 'MaterialIcons'),
        const <Widget>[],
      );
      expect(s.badge, isNull);
    });

    test('传了能取到', () {
      final s = SettingsSection(
        'AI 助手',
        const IconData(0xe000, fontFamily: 'MaterialIcons'),
        const <Widget>[],
        badge: '实验性',
      );
      expect(s.badge, '实验性');
      expect(s.title, 'AI 助手');
    });
  });
}