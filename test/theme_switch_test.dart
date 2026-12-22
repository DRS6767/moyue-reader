/// 深色 / 浅色切换的「全量一起换」回归测试。
///
/// 事故形态：切到深色后，标题栏、卡片底、正文都变深了，但某几块
/// （Dock、书架格子、分类条、二级页整页）还停在旧色板 —— 同一屏里
/// 两种主题并存。
///
/// 根因不是「某个组件忘了写颜色」，而是**重建链路断了**：
/// `AppColors` 是可变静态色板，切换时它已经改好了；可读它的 Element
/// 只有在「父级给出不同 widget 实例」或「自己依赖了变更中的
/// InheritedWidget」时才会重跑 build。而
///   * `IndexedStack(children: const [...])`、`Stack(children: const [...])`
///     的 const 实例是规范化的同一个对象，`updateChild` 里
///     `child.widget == newWidget` 直接 return，整棵子树一次 build 都不跑；
///   * `MaterialPageRoute` 压栈的页面更彻底：route 的 page widget 早就在
///     push 时缓存好了，主题变化根本传不进去。
/// 于是只有「碰巧依赖了 `Theme`」的 Material 组件（Switch / Slider /
/// FilledButton）跟着变，其余全部留在旧色板。
///
/// 修法是给色板加一个显式的 [ThemeScope]，读 [AppColors] 的 build 一律
/// `ThemeScope.watch(context)`：注册了依赖之后，即使自身 widget 实例
/// 与上一帧完全相同，InheritedNotifier 也会强制这个 Element 重跑。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/core/theme.dart';

/// 一个**故意保持 const** 的页面：模拟 IndexedStack / Stack 里那种
/// 「规范化之后永远不会换实例」的子项。
class _ConstPage extends StatelessWidget {
  const _ConstPage();

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return ColoredBox(
      color: AppColors.bg,
      child: Text('page', style: TextStyle(color: AppColors.ink)),
    );
  }
}

/// 反例：不 watch 的同款页面，用来证明「不注册依赖就不重建」。
class _BlindPage extends StatelessWidget {
  const _BlindPage();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.bg,
      child: Text('blind', style: TextStyle(color: AppColors.ink)),
    );
  }
}

class _Host extends StatefulWidget {
  const _Host({required this.child});

  final Widget child;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  void toggle(bool dark) {
    AppColors.setDark(dark);
    themeSignal.bump();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      builder: (context, child) => ThemeScope(
        signal: themeSignal,
        child: child ?? const SizedBox.shrink(),
      ),
      home: widget.child,
    );
  }
}

Color _boxColor(WidgetTester tester, String text) {
  // 不能取第一个 ColoredBox：MaterialApp 内部也有透明的 ColoredBox。
  final box = tester.widget<ColoredBox>(
    find
        .ancestor(of: find.text(text), matching: find.byType(ColoredBox))
        .first,
  );
  return box.color;
}

void main() {
  tearDown(() => AppColors.setDark(false));

  testWidgets('const 页面不 watch 时确实不跟着切换（事故现场）', (tester) async {
    await tester.pumpWidget(const _Host(child: _BlindPage()));
    expect(_boxColor(tester, 'blind'), Ios27Colors.light['bg']);

    final host = tester.state<_HostState>(find.byType(_Host));
    host.toggle(true);
    await tester.pumpAndSettle();

    // 色板已经换过了，但这一块还是旧色 —— 这就是用户看到的现象。
    expect(AppColors.isDark, isTrue);
    expect(_boxColor(tester, 'blind'), Ios27Colors.light['bg']);
  });

  testWidgets('const 页面注册 ThemeScope 依赖后跟着切换', (tester) async {
    await tester.pumpWidget(const _Host(child: _ConstPage()));
    expect(_boxColor(tester, 'page'), Ios27Colors.light['bg']);

    final host = tester.state<_HostState>(find.byType(_Host));
    host.toggle(true);
    await tester.pumpAndSettle();
    expect(_boxColor(tester, 'page'), Ios27Colors.dark['bg']);

    host.toggle(false);
    await tester.pumpAndSettle();
    expect(_boxColor(tester, 'page'), Ios27Colors.light['bg']);
  });

  testWidgets('themeSignal.bump 会自增版本号（外部可据此重抓玻璃快照）', (tester) async {
    final before = themeSignal.revision;
    themeSignal.bump();
    expect(themeSignal.revision, before + 1);
  });
}