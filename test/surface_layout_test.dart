// 回归：玻璃表面与页面骨架在「无界高度约束」下的行为。
//
// 背景：找书页的搜索框整块消失过。根因是 `GlassSurface` 用
// `LayoutBuilder` 取 `constraints.maxHeight`，而它当时被放在 `Column` 里，
// 竖直约束是 unbounded → `Size(w, infinity)` → RRect 半径 infinity →
// ClipPath 变成无效路径，child 被整个裁掉。
//
// 这两条断言把「无界时直接让位、有界时才开玻璃」钉死。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/glass/glass_surface.dart';
import 'package:moyue_reader/ui/ios27/page_chrome.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('GlassSurface 在无界高度约束下按 child 固有高度成形', (tester) async {
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            GlassSurface(
              radius: 12,
              child: const SizedBox(height: 46, child: Text('搜索框')),
            ),
          ],
        ),
      ),
    );

    // Column 给的竖直约束是 unbounded；这里必须用固有高度重算，
    // 否则 Size(w, infinity) 会让 ClipPath 变成无效路径、整块消失。
    expect(find.text('搜索框'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GlassSurface),
        matching: find.byType(ClipPath),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(GlassSurface)).height, 46);
    expect(tester.takeException(), isNull);
  });

  testWidgets('GlassSurface 放进 ListView 也能成形（设置页行高场景）', (tester) async {
    await tester.pumpWidget(
      _host(
        ListView(
          children: [
            GlassSurface(
              radius: 10,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const Text('一行'),
              ),
            ),
          ],
        ),
      ),
    );

    expect(find.text('一行'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GlassSurface),
        matching: find.byType(ClipPath),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(GlassSurface)).height, greaterThan(24));
    expect(tester.takeException(), isNull);
  });

  testWidgets('GlassSurface 在有界约束下正常开玻璃', (tester) async {
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 240,
            height: 64,
            child: GlassSurface(
              radius: 32,
              live: true,
              child: const Center(child: Text('玻璃')),
            ),
          ),
        ),
      ),
    );

    expect(find.text('玻璃'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GlassSurface),
        matching: find.byType(ClipPath),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageChrome 的 header 只占自身高度，不撑满整屏', (tester) async {
    const key = ValueKey('hdr');
    await tester.pumpWidget(
      _host(
        PageChrome(
          headerHeight: 120,
          header: const Column(
            key: key,
            mainAxisSize: MainAxisSize.min,
            children: [SizedBox(height: 44), SizedBox(height: 36)],
          ),
          content: const SizedBox.expand(),
        ),
      ),
    );

    final screenH = tester.getSize(find.byType(PageChrome)).height;
    final headerH = tester.getSize(find.byKey(key)).height;

    // 精确等于自身内容高度 80，而不是整屏。
    expect(headerH, 80);
    expect(headerH, lessThan(screenH));
  });

  testWidgets('PageChrome 不传 background 时整页透明（Dock tab 要透过它看壁纸）', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        PageChrome(
          headerHeight: 60,
          header: const SizedBox(height: 40),
          content: const SizedBox.expand(),
        ),
      ),
    );

    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(PageChrome),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(material.type, MaterialType.transparency);
    // 栈里不该有**不透明**的铺满底色 —— 有的话壁纸就被盖住了。
    // （磨砂带本身就是个带渐变的 DecoratedBox，且它一定半透明，不算。）
    final boxes = tester.widgetList<DecoratedBox>(
      find.descendant(
        of: find.byType(PageChrome),
        matching: find.byType(DecoratedBox),
      ),
    );
    for (final b in boxes) {
      final d = b.decoration;
      if (d is! BoxDecoration) continue;
      final g = d.gradient;
      if (g is! LinearGradient) continue;
      for (final c in g.colors) {
        expect(c.a, lessThan(1.0), reason: '透明模式下不该出现不透明底色');
      }
    }
  });

  testWidgets('PageChrome 传了 background 就自带整页不透明底', (tester) async {
    // 回归：二级页（文献库 / 文献详情）用 MaterialPageRoute 压栈时，
    // 整页透明会让下层 tab 的内容在滑入过程中透上来 —— 观感是
    // 「几套组件同时出现、互相重叠」，而不是「一页新纸推上来」。
    await tester.pumpWidget(
      MaterialApp(
        home: PageChrome(
          headerHeight: 60,
          background: const Color(0xFFF8FAFC),
          header: const SizedBox(height: 40),
          content: const SizedBox.expand(),
        ),
      ),
    );

    final boxes = tester.widgetList<DecoratedBox>(
      find.descendant(
        of: find.byType(PageChrome),
        matching: find.byType(DecoratedBox),
      ),
    );
    // 至少一层铺满的渐变底：从 background 色渐变到 bgEnd。
    final full = boxes.where((b) {
      final d = b.decoration;
      if (d is! BoxDecoration) return false;
      final g = d.gradient;
      return g is LinearGradient && g.colors.first == const Color(0xFFF8FAFC);
    });
    expect(full, isNotEmpty);
    // 底色的渐变色必须完全不透明，否则照样透光。
    for (final b in full) {
      final g = (b.decoration as BoxDecoration).gradient! as LinearGradient;
      for (final c in g.colors) {
        expect(c.a, 1.0, reason: '底色不能带透明度');
      }
    }
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, const Color(0xFFF8FAFC));
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageChrome 无外层 Scaffold 且不传 background 时宿主保持透明', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PageChrome(
          headerHeight: 60,
          header: const SizedBox(height: 40),
          content: const SizedBox.expand(),
        ),
      ),
    );

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, Colors.transparent);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageChrome 的底色在内容之下、磨砂带之下（层序不能反）', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PageChrome(
          headerHeight: 60,
          background: const Color(0xFFF8FAFC),
          header: const SizedBox(height: 40),
          content: const SizedBox.expand(),
        ),
      ),
    );

    // 结构：外层 Stack = [底色(铺满), layers]；layers 内部 = [内容, 磨砂带, header]。
    final stacks = tester.widgetList<Stack>(find.byType(Stack)).toList();
    final outer = stacks.first;
    expect(outer.children.length, 2);
    final base = outer.children.first;
    expect(base, isA<Positioned>());
    // Positioned.fill(DecoratedBox(...)) —— 铺满的渐变底。
    final baseWidget = (base as Positioned).child;
    expect(baseWidget, isA<DecoratedBox>());
    final g = (baseWidget as DecoratedBox).decoration as BoxDecoration;
    expect(g.gradient, isA<LinearGradient>());
    // 底色必须是**第一层**：它在内容之下，磨砂带才采得到「内容 + 底」这块面；
    // 底色若在上面，整页先糊掉再画字，字会发虚。
    //
    // 第二层从 v1.23.6 起是 `LayoutBuilder`（平板定宽要读可用宽度），
    // 它内部才是正题的那个 Stack，所以这里按「第一个前置 Positioned 为
    // content 的 Stack」定位，而不是按下标硬取。
    final inner = tester
        .widgetList<Stack>(find.byType(Stack))
        .firstWhere(
          (s) => s.children.length == 3 && s.children.first is Positioned,
          orElse: () => throw StateError('找不到 layers 里的 Stack'),
        );
    expect(inner.children[0], isA<Positioned>()); // content
    // 磨砂带排第二：BackdropFilter 只能看到它之前已绘制的像素。
    expect((inner.children[1] as Positioned).child, isA<IgnorePointer>());
  });
}
