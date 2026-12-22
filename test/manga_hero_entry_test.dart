/// 回归：漫画详情页「进入方向」的封面 Hero 飞行。
///
/// 事故形态：从详情页退出回搜索页时封面飞得回去，点进去却没有进入动画，
/// 封面是「啪」地出现在详情页左上角。
///
/// 根因不在 Hero 配置——两侧 tag 一直是同一个 `manga-cover:<id>`。问题在
/// 详情页首帧：`_loading == true` 时 build 出来的是
/// `Center(child: CircularProgressIndicator())`，**整棵树里没有 Hero**。
/// 而 HeroController 的配对发生在 push 之后的第一帧（那一帧把 toRoute 以
/// offstage 摆出来量尺寸，量完才恢复 onstage），此时详情页还在等网络：
/// `toHeroes` 里根本找不到那个 tag → manifest 为 null → 不会起飞。退出时
/// 详情页早已加载完、Hero 在树里，双向才凑得齐，所以只有退出有动画。
///
/// 修法是让首帧就把封面 Hero 摆到最终位置（骨架态），数据回来只换文字。
/// 这两条断言把「首帧必须有 Hero、且不能是整页转圈」钉死。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/main.dart' show manga;
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/ui/manga/manga_detail_page.dart';

const MangaBrief _brief = MangaBrief(
  id: '424242',
  title: '海边的书店',
  cover: 'https://example.invalid/cover.jpg',
  sourceId: 'qq',
  url: 'https://example.invalid/comic/424242',
  latest: '第 12 话',
);

Widget _host(Widget child) => MaterialApp(
  home: child,
  // 不挂 ThemeScope 也能跑（watch 会退回全局 themeSignal），
  // 但页面里读的是 AppColors 可变调色板，挂上更贴近真实运行环境。
  builder: (context, child) => child ?? const SizedBox.shrink(),
);

void main() {
  setUpAll(() {
    // MangaDetailPage 用的是 main.dart 里的全局仓储；测试里给它一个空实例，
    // 详情请求会走网络并在测试环境中失败，正好保持「加载中」的骨架态。
    manga = MangaRepository();
  });

  testWidgets('详情页首帧就带封面 Hero（tag 与搜索页一致），不是整页转圈', (tester) async {
    await tester.pumpWidget(_host(const MangaDetailPage(brief: _brief)));
    // ⚠️ 必须在 pumpWidget 之后**立刻**取：那一帧正是 push 后 HeroController
    // 用来配对尺寸的那一帧。再 pump 一次，网络失败会把这里换成 errorView。
    final heroes = tester.widgetList<Hero>(find.byType(Hero)).toList();
    expect(heroes, isNotEmpty, reason: '首帧必须已经挂上 Hero，否则进入方向永远配不上对');
    expect(
      heroes.map((h) => h.tag).toList(),
      contains('manga-cover:${_brief.id}'),
      reason: 'tag 必须与搜索页 `manga-cover:<id>` 完全一致，Hero 才认得出是同一张封面',
    );

    // 整页转圈是这次事故的元凶：它把详情页首帧变成「没有 Hero 的一帧」。
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: '首帧不允许只剩一个转圈，否则封面飞不进来',
    );

    // 骨架期间也应当能从 brief 读到标题，避免空白页。
    expect(find.text(_brief.title), findsWidgets);

    // 加载完之前按钮是禁用的：骨架态点了也不能崩（onTap == null）。
    final shelfBtn = find.text('加入书架');
    if (shelfBtn.evaluate().isNotEmpty) {
      await tester.tap(shelfBtn.first);
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  });
}
