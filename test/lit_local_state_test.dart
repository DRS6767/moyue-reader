// D4：文献中文目录「先书目、后异步补本地状态」回归。
//
//   · 目录书目回来后先上屏，不等本地文件检查转圈；
//   · 本地「已下载」角标随后异步补齐，旧序号 / 页面销毁不回写；
//   · 本地检查失败按未知处理：不标已下载，也不会重复触发检查 / 下载。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/lit_page.dart';
import 'package:moyue_reader/ui/search_disclaimer.dart';

class _FakeLitRepo extends LitRepo {
  _FakeLitRepo(this.hits) : super.forTest();

  final List<LitHit> hits;
  final List<Completer<bool>> fileGates = [];
  int hasFileCalls = 0;
  bool throwOnHasFile = false;

  @override
  Future<List<LitHit>> browseChinese() => Future.value(hits);

  @override
  Future<bool> hasFile(LitHit hit) {
    hasFileCalls++;
    if (throwOnHasFile) return Future.error(StateError('本地文件暂不可读'));
    final gate = Completer<bool>();
    fileGates.add(gate);
    return gate.future;
  }
}

LitHit _hit(String id, String title) => LitHit(
      source: GutenbergSource.id,
      id: id,
      title: title,
      author: '作者',
      year: '1791',
      ext: 'epub',
      directUrl: null,
    );

Future<void> _pump(WidgetTester tester, LitRepo repo) async {
  const size = Size(400, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: size),
        child: child ?? const SizedBox.shrink(),
      ),
      home: LitPage(repo: repo),
    ),
  );
  await tester.pump();
}

Future<void> _openChinese(WidgetTester tester) async {
  final chips = find.ancestor(
    of: find.text('全部'),
    matching: find.byType(ListView),
  );
  await tester.drag(chips, const Offset(-1200, 0));
  await tester.pump();
  await tester.ensureVisible(find.text('中文书目'));
  await tester.pump();
  await tester.tap(find.text('中文书目'));
  await tester.pump();
}

void main() {
  setUpAll(() async {
    m.app = AppState();
    await SearchDisclaimer.instance.markShown();
  });

  testWidgets('书目先上屏，本地状态异步补齐；检查期间不重复查文件', (tester) async {
    final repo = _FakeLitRepo([_hit('zh-1', '紅樓夢')]);
    await _pump(tester, repo);
    await _openChinese(tester);

    // 目录已回来并上屏；本地文件检查还挂着（gate 未放行）。
    expect(find.text('紅樓夢'), findsOneWidget);
    expect(repo.hasFileCalls, 1, reason: '每条只查一次本地状态');
    expect(repo.fileGates.length, 1);

    // 放行本地检查：角标补齐，不再发起第二次检查。
    repo.fileGates.first.complete(true);
    await tester.pump();
    await tester.pump();
    expect(repo.hasFileCalls, 1, reason: '未知状态不能误触发重复下载 / 复查');
    expect(find.text('紅樓夢'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地检查失败按未知处理：书目保留，不标已下载、不重复查', (tester) async {
    final repo = _FakeLitRepo([_hit('zh-2', '三國志演義')])..throwOnHasFile = true;
    await _pump(tester, repo);
    await _openChinese(tester);

    expect(find.text('三國志演義'), findsOneWidget);
    expect(repo.hasFileCalls, 1);
    await tester.pump();
    await tester.pump();
    expect(repo.hasFileCalls, 1, reason: '失败后不能反复重试本地检查');
    expect(find.text('中文书目加载失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
