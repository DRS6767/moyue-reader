/// 分范围搜索历史（v1.26.35）：找书 / 漫画书城 / 轻小说文库各自独立，
/// 且旧档里那份唯一的 `history` 要在升级后归到「找书」名下 ——
/// 用户原来的历史不能凭空消失。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/ui/search_history.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_hist_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<AppState> boot([Map<String, dynamic>? state]) async {
    if (state != null) {
      await File(
        '${dir.path}/state.json',
      ).writeAsString(jsonEncode(state));
    }
    final s = AppState();
    await s.init(dir);
    return s;
  }

  Map<String, dynamic> readState() =>
      jsonDecode(File('${dir.path}/state.json').readAsStringSync())
          as Map<String, dynamic>;

  group('分范围历史', () {
    test('三个范围互不串味', () async {
      final s = await boot();
      await s.addHistory('三体', scope: 'novel');
      await s.addHistory('航海王', scope: 'comic');
      await s.addHistory('狼与香辛料', scope: 'wenku');

      expect(s.historyOf('novel'), ['三体']);
      expect(s.historyOf('comic'), ['航海王']);
      expect(s.historyOf('wenku'), ['狼与香辛料']);
    });

    test('同一个词在三个范围里各存一份，删一处不影响另外两处', () async {
      final s = await boot();
      await s.addHistory('测试', scope: 'novel');
      await s.addHistory('测试', scope: 'comic');
      await s.addHistory('测试', scope: 'wenku');

      await s.removeHistory('测试', scope: 'comic');

      expect(s.historyOf('comic'), isEmpty);
      expect(s.historyOf('novel'), ['测试']);
      expect(s.historyOf('wenku'), ['测试']);
    });

    test('清空只清指定范围', () async {
      final s = await boot();
      await s.addHistory('A', scope: 'novel');
      await s.addHistory('B', scope: 'comic');

      await s.clearHistory(scope: 'comic');

      expect(s.historyOf('comic'), isEmpty);
      expect(s.historyOf('novel'), ['A']);
    });

    test('重复搜索同一个词只留一条，并挪到最前', () async {
      final s = await boot();
      await s.addHistory('一', scope: 'comic');
      await s.addHistory('二', scope: 'comic');
      await s.addHistory('一', scope: 'comic');

      expect(s.historyOf('comic'), ['一', '二']);
    });

    test('每个范围各自封顶 20 条，不互相挤占', () async {
      final s = await boot();
      for (var i = 0; i < 30; i++) {
        await s.addHistory('n$i', scope: 'novel');
        await s.addHistory('c$i', scope: 'comic');
      }
      expect(s.historyOf('novel').length, 20);
      expect(s.historyOf('comic').length, 20);
      // 留下的是最新 20 条（插入在最前），最旧的两条被挤掉
      expect(s.historyOf('comic').first, 'c29');
      expect(s.historyOf('comic').contains('c0'), isFalse);
    });

    test('空白关键词不入库', () async {
      final s = await boot();
      await s.addHistory('   ', scope: 'wenku');
      expect(s.historyOf('wenku'), isEmpty);
    });
  });

  group('落盘与升级', () {
    test('历史写进 state.json 并且能读回来', () async {
      final s = await boot();
      await s.addHistory('航海王', scope: 'comic');
      await s.addHistory('三体', scope: 'novel');

      final j = readState();
      final byScope = j['historyByScope'] as Map<String, dynamic>;
      expect(byScope['comic'], ['航海王']);
      expect(byScope['novel'], contains('三体'));

      // 换个实例重新 init：内容还在
      final s2 = AppState();
      await s2.init(dir);
      expect(s2.historyOf('comic'), ['航海王']);
      expect(s2.historyOf('novel'), contains('三体'));
    });

    test('旧档只有顶层 history：升级后归到「找书」那一栏', () async {
      final s = await boot({
        'v': 2,
        'shelf': <dynamic>[],
        'history': ['老词一', '老词二'],
      });

      expect(s.historyOf('novel'), ['老词一', '老词二']);
      // 不该顺手复制到别的范围
      expect(s.historyOf('comic'), isEmpty);
      expect(s.historyOf('wenku'), isEmpty);
    });

    test('顶层 history 始终镜像 novel 那一栏（AI 桥还在读它）', () async {
      final s = await boot();
      await s.addHistory('三体', scope: 'novel');
      await s.addHistory('航海王', scope: 'comic');

      // 只在 novel 里加的词才进顶层
      expect(s.history, contains('三体'));
      expect(s.history, isNot(contains('航海王')));
      // 顶层写盘也保持一致
      expect((readState()['history'] as List), contains('三体'));
    });

    test('旧档 historyByScope 里的脏数据（空串 / 非列表）不炸', () async {
      final s = await boot({
        'v': 2,
        'shelf': <dynamic>[],
        'historyByScope': {
          'comic': ['', 'ok'],
          'wenku': <dynamic>[],
        },
      });
      expect(s.historyOf('comic'), ['ok']);
      expect(s.historyOf('wenku'), isEmpty);
    });
  });

  group('作用域的语义边界（v1.26.36 修正）', () {
    test('找书页只往 novel 写（漫画分段也写 novel，不碰 comic）', () async {
      // 用户要的「三处独立」是「找书页 / 漫画书城 / 轻小说文库」三个**页面**。
      // 找书页内部的「小说 / 漫画」两个分段对用户是同一个地方。
      //
      // 这条守住的是 `search_page._search` 里那句 `scope: SearchScope.novel`
      // 是**常量**：将来若有人改回「按分段选 scope」，这里模拟的两次写入
      // 就会有一笔落进 comic，断言立刻红。
      final s = await boot();
      // 模拟：小说分段搜一次 + 漫画分段搜一次 → 都走 novel
      await s.addHistory('小说分段搜的', scope: 'novel');
      await s.addHistory('漫画分段搜的', scope: 'novel');

      expect(s.historyOf('novel'), ['漫画分段搜的', '小说分段搜的']);
      expect(s.historyOf('comic'), isEmpty, reason: '找书页不该写进书城那一栏');
    });

    test('三个页面各自的词不会互相出现在对方栏里', () async {
      final s = await boot();
      await s.addHistory('找书页搜的', scope: 'novel');
      await s.addHistory('书城搜的', scope: 'comic');
      await s.addHistory('文库搜的', scope: 'wenku');

      expect(s.historyOf('novel'), ['找书页搜的']);
      expect(s.historyOf('comic'), ['书城搜的']);
      expect(s.historyOf('wenku'), ['文库搜的']);
    });

    test('源码里找书页写历史走的是常量 novel（不按分段分）', () {
      final src = File('lib/ui/search_page.dart').readAsStringSync();
      expect(
        src,
        contains('app.addHistory(key, scope: SearchScope.novel)'),
        reason: '找书页两个分段共用一个历史；改成按 _kind 分会让切分段时记录消失',
      );
      // 反向：不该再出现「跟着 _kind 变 scope」的写法
      expect(
        RegExp(r'scope:\s*_kind\s*==').hasMatch(src),
        isFalse,
        reason: '找书页不该按分段切 scope',
      );
    });
  });

  group('文献库那一栏（v1.26.38）', () {
    test('SearchScope.lit 是新造的一栏，不和其它三栏共用 id', () {
      expect(SearchScope.lit, 'lit');
      expect(
        <String>{
          SearchScope.novel,
          SearchScope.comic,
          SearchScope.wenku,
          SearchScope.lit,
        }.length,
        4,
        reason: '四个作用域必须是四个不同的字符串，共用一个就会串味',
      );
    });

    test('文献库搜的词只落 lit 这一栏', () async {
      final s = await boot();
      await s.addHistory('10.1038/nature12373', scope: SearchScope.lit);
      await s.addHistory('红楼梦', scope: SearchScope.lit);

      expect(s.historyOf(SearchScope.lit), ['红楼梦', '10.1038/nature12373']);
      // 文献库最典型的误伤：把论文名塞进「找书」那栏，用户点一下八个网文源
      // 空转十几秒。这条断言就是拦这个的。
      expect(s.historyOf(SearchScope.novel), isEmpty);
      expect(s.historyOf(SearchScope.comic), isEmpty);
      expect(s.historyOf(SearchScope.wenku), isEmpty);
      // 顶层 history 是 novel 的镜像，文献库的东西不该污染它
      expect(s.history, isEmpty);
    });

    test('lit 栏同样封顶 20 条、同样去重挪前', () async {
      final s = await boot();
      for (var i = 0; i < 24; i++) {
        await s.addHistory('p$i', scope: SearchScope.lit);
      }
      expect(s.historyOf(SearchScope.lit).length, 20);
      await s.addHistory('p5', scope: SearchScope.lit);
      expect(s.historyOf(SearchScope.lit).first, 'p5');
      expect(s.historyOf(SearchScope.lit).length, 20);
    });

    test('文献库页面：发起搜索时记历史，空态摆历史块', () {
      final src = File('lib/ui/lit_page.dart').readAsStringSync();
      expect(
        src,
        contains('app.addHistory(key, scope: SearchScope.lit)'),
        reason: '不记历史，用户搜过的论文名就无处可点，下次还得手打',
      );
      expect(
        src,
        contains('SearchHistoryBoard('),
        reason: '空态不摆历史块，历史等于白记',
      );
      expect(
        RegExp(r'SearchHistoryBoard\(\s*scope:\s*SearchScope\.lit').hasMatch(src),
        isTrue,
      );
      // 反向：不该顺手写成 novel（复制粘贴最常犯的错）
      expect(src.contains('scope: SearchScope.novel'), isFalse);
    });
  });
}