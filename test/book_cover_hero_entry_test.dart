/// 回归：小说封面「书架 / 搜索结果 / 探索推荐 → 详情页」的进入 & 退出 Hero。
///
/// 事故形态与 `manga_hero_entry_test` 同源：详情页首帧是整页转圈时，
/// `HeroController`（在 push 后第一帧收集两侧 tag）在详情侧找不到
/// `book-cover:<id>`，配对失败 —— 退出有动画、进入没动画。
///
/// 本文件钉三条：
///   1. 详情页首帧就挂上封面 Hero，且不再有整页 `CircularProgressIndicator`；
///   2. 详情页接受调用方传入的自定义 tag（推荐页用带前缀的 tag 以避免和
///      搜索页在首页 PageView 里重复）；
///   3. `BookRow` 只在调用方显式给 `heroTag` 时才挂 Hero（书架行不受影响）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/detail_page.dart';
import 'package:moyue_reader/ui/widgets.dart';

const Book _book = Book(
  name: '测试之书',
  author: '某作者',
  coverUrl: 'https://example.invalid/c.jpg',
  bookUrl: 'https://example.invalid/book/1',
  sourceUrl: 'https://example.invalid',
  sourceName: '示例源',
);

Widget _host(Widget child) => MaterialApp(home: child);

void main() {
  setUpAll(() {
    // DetailPage 在 initState 里读 `app.contains`、在 _load 里读 `sources`。
    // 必须注册一个 url 能命中的源：否则 `sourceByUrl` 同步返回 null，_load
    // 在第一个 await 之前就抛「书源已被删除」→ 首帧直接进 errorView，测不到
    // 骨架态。给了源之后 `loadBookInfo` 会走到 await 网络（测试里必然失败），
    // 首帧停在骨架态，正是要验的帧。
    m.app = AppState();
    m.sources = SourceRepo();
    m.sources.registerBuiltin(
      BookSource(name: '示例源', url: _book.sourceUrl),
    );
  });

  testWidgets('详情页首帧就带封面 Hero（默认 tag book-cover:<id>），不是整页转圈', (tester) async {
    await tester.pumpWidget(_host(const DetailPage(book: _book)));
    // ⚠️ pumpWidget 之后**立刻**取：那一帧正是 HeroController 配对尺寸的帧。
    final heroes = tester.widgetList<Hero>(find.byType(Hero)).toList();
    expect(heroes, isNotEmpty, reason: '首帧必须已挂 Hero，否则进入方向永远配不上对');
    expect(
      heroes.map((h) => h.tag),
      contains('book-cover:${_book.id}'),
      reason: '默认 tag 必须是 book-cover:<id>，与 BookRow / 书架一致',
    );
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: '首帧不允许只剩一个转圈，否则封面飞不进来',
    );
    // 骨架态也要能读到书名（来自 widget.book），避免空白页。
    expect(find.text(_book.name), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页接受自定义 coverHeroTag（推荐页靠它避开首页同 tag 冲突）', (tester) async {
    await tester.pumpWidget(
      _host(
        DetailPage(book: _book, coverHeroTag: 'recommend:book-cover:${_book.id}'),
      ),
    );
    final tags = tester.widgetList<Hero>(find.byType(Hero)).map((h) => h.tag);
    expect(tags, contains('recommend:book-cover:${_book.id}'));
    expect(tags, isNot(contains('book-cover:${_book.id}')));
  });

  testWidgets('BookRow 不给 heroTag 时不挂 Hero；给了才挂', (tester) async {
    await tester.pumpWidget(_host(BookRow(book: _book)));
    expect(find.byType(Hero), findsNothing);

    await tester.pumpWidget(
      _host(BookRow(book: _book, heroTag: 'book-cover:${_book.id}')),
    );
    final tags = tester.widgetList<Hero>(find.byType(Hero)).map((h) => h.tag);
    expect(tags, contains('book-cover:${_book.id}'));
  });

  testWidgets('列表封面 → 详情页 push 双向配得上对，且不 assert 重复 tag', (tester) async {
    const tag = 'recommend:book-cover';
    final fullTag = '$tag:${_book.id}';
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        DetailPage(book: _book, coverHeroTag: fullTag),
                  ),
                ),
                child: Hero(
                  tag: fullTag,
                  child: const SizedBox(width: 60, height: 84, key: ValueKey('src')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('src')));
    await tester.pump(); // 起飞帧：HeroController 在这一帧配对
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    // 飞行期间两棵树各有一个同 tag Hero 是正常的，不允许抛任何异常
    // （重复 tag、配对失败都会在这里炸出来）。
    expect(tester.takeException(), isNull);
    // 落地后详情页仍在（数据没回来/失败，停在骨架或错误态都算正常）。
    expect(find.byType(DetailPage), findsOneWidget);
  });
}
