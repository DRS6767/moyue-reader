import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/bus.dart';
import 'package:moyue_reader/data/cache_revision.dart';
import 'package:moyue_reader/ui/settings_cache_stat.dart';

/// 设置页「下载」统计的调度（性能卡 A3 两次交付）。
///
/// 第一次交付：只有设置页真正可见时才扫盘，隐藏期间只记脏标记。
/// 第二次交付：触发条件从「全局 app 通知」收窄成「缓存内容版本变化」
/// （[cacheContentRevision]）；重新进入 / 回前台 / 二级页返回 / 手动刷新
/// 走 [CacheStatsController.calibrate] 校准。
class _Probe {
  int scans = 0;
  int files = 0;
  int bytes = 0;
  bool fail = false;
  final List<Completer<void>> _gates = <Completer<void>>[];
  Completer<void>? _pending;

  void blockNextScan() => _gates.add(Completer<void>());
  void release() {
    _pending!.complete();
    _pending = null;
  }

  Future<CacheStatResult> measure() async {
    scans++;
    final f = files;
    final b = bytes;
    if (_gates.isNotEmpty) {
      final g = _pending = _gates.removeAt(0);
      await g.future;
    }
    if (fail) throw StateError('目录不可读');
    return (files: f, bytes: b);
  }
}

class _Handle {
  _Handle(
    this.probe,
    this.stats,
    this.active,
    this.revision,
    this.rebuilds,
    this.app,
  );

  final _Probe probe;
  final CacheStatsController stats;
  final ValueNotifier<bool> active;
  final ValueNotifier<int> revision;
  final ValueNotifier<int> rebuilds;

  /// 模拟「与缓存无关的全局通知」。
  final ChangeNotifier app;
}

class _Host extends StatefulWidget {
  const _Host({
    required this.probe,
    required this.active,
    required this.revision,
    required this.rebuilds,
    required this.created,
  });

  final _Probe probe;
  final ValueNotifier<bool> active;
  final ValueNotifier<int> revision;
  final ValueNotifier<int> rebuilds;
  final void Function(CacheStatsController) created;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  CacheStatsController? _stats;
  bool _bound = false;

  @override
  void initState() {
    super.initState();
    final s = CacheStatsController(
      measure: widget.probe.measure,
      revision: widget.revision,
      active: widget.active,
    )..attach();
    s.addListener(() => widget.rebuilds.value++);
    _stats = s;
    widget.created(s);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bound) return;
    final route = ModalRoute.of(context);
    if (route != null) {
      _stats!.bindRoute(route);
      _bound = true;
    }
  }

  @override
  void dispose() {
    _stats!.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

const _debounce = Duration(milliseconds: 400);

Future<_Handle> _mount(WidgetTester tester) async {
  final probe = _Probe();
  final active = ValueNotifier<bool>(false);
  final revision = ValueNotifier<int>(0);
  final rebuilds = ValueNotifier<int>(0);
  final app = ChangeNotifier();
  CacheStatsController? created;
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: <NavigatorObserver>[appRouteObserver],
      home: Scaffold(
        body: _Host(
          probe: probe,
          active: active,
          revision: revision,
          rebuilds: rebuilds,
          created: (s) => created = s,
        ),
      ),
    ),
  );
  addTearDown(() {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    app.dispose();
    active.dispose();
    revision.dispose();
    rebuilds.dispose();
  });
  return _Handle(probe, created!, active, revision, rebuilds, app);
}

/// 选中设置页并等第一次统计跑完。
Future<void> _enter(WidgetTester tester, _Handle h) async {
  h.active.value = true;
  await tester.pump(_debounce);
  expect(h.probe.scans, 1);
  expect(h.stats.ready, isTrue);
}

/// 模拟缓存内容真的变了（版本自增）。
void _bump(_Handle h) => h.revision.value = h.revision.value + 1;

/// 100 次与缓存无关的全局通知，每次间隔 500ms。
Future<void> _notifyUnrelatedHundred(WidgetTester tester, _Handle h) async {
  for (var i = 0; i < 100; i++) {
    h.app.notifyListeners();
    await tester.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  setUp(resetCacheContentRevisionForTest);

  testWidgets('没被选中时只是预建：不扫盘；选中后防抖过去统计一次', (tester) async {
    final h = await _mount(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(h.probe.scans, 0);
    expect(h.stats.ready, isFalse);

    h.active.value = true;
    await tester.pump(const Duration(milliseconds: 399));
    expect(h.probe.scans, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(h.probe.scans, 1);
    expect(h.stats.ready, isTrue);
    expect(h.rebuilds.value, 1, reason: '首次拿到数字重建一次');
  });

  testWidgets('可见时 100 次无关全局通知：新增统计 0 次（第二次交付核心）', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);
    final before = h.rebuilds.value;
    await _notifyUnrelatedHundred(tester, h);
    expect(h.probe.scans, 1, reason: '普通 app 通知不再触发扫盘');
    expect(h.rebuilds.value, before);
  });

  testWidgets('缓存内容版本变化：防抖 400ms 后统计一次，数字变了才重建', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);
    final before = h.rebuilds.value;

    h.probe..files = 3;
    _bump(h);
    await tester.pump(const Duration(milliseconds: 399));
    expect(h.probe.scans, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(h.probe.scans, 2);
    expect(h.stats.files, 3);
    // 版本变化本身算一次界面变化（有未刷新的显示），数字变了再重建一次
    expect(h.rebuilds.value, before + 2);

    // 版本变了但数字没变：依然统计一次，但不重建
    final after = h.rebuilds.value;
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);
    expect(h.rebuilds.value, lessThanOrEqualTo(after + 1));
    await tester.pump(const Duration(seconds: 3));
    expect(h.probe.scans, 3);
  });

  testWidgets('可见时 100 次连发版本变化：防抖只统计 1 次', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);
    for (var i = 0; i < 100; i++) {
      _bump(h);
      await tester.pump(const Duration(milliseconds: 3));
    }
    expect(h.probe.scans, 1);
    // 最后一次自增在第 297ms，防抖到第 697ms 才到点（现在 300ms）。
    await tester.pump(const Duration(milliseconds: 396));
    expect(h.probe.scans, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(h.probe.scans, 2);
    await tester.pump(const Duration(seconds: 3));
    expect(h.probe.scans, 2);
  });

  testWidgets('切走后 100 次无关通知 + 100 次版本变化：新增统计 0 次、重建 0 次；回来只补 1 次', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);
    final before = h.rebuilds.value;

    h.active.value = false;
    await tester.pump();
    expect(h.stats.visible, isFalse);
    await _notifyUnrelatedHundred(tester, h);
    for (var i = 0; i < 100; i++) {
      h.probe.files = i + 1;
      _bump(h);
    }
    await tester.pump(const Duration(seconds: 3));
    expect(h.probe.scans, 1);
    expect(h.rebuilds.value, before);

    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 2, reason: '回到台前只校准 1 次');
    expect(h.stats.files, 100);
    // 隐藏期间攒下的一次界面刷新 + 数字变了再来一次
    expect(h.rebuilds.value, before + 2);
  });

  testWidgets('重新进入 / 回前台 / 二级页返回都会校准（兜住未埋点的写入口）', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    // 切走再回来：没有版本变化也要补一次
    h.active.value = false;
    await tester.pump();
    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);

    // 退后台再回来
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(h.stats.visible, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);

    // 手动校准（从下载管理页返回）
    h.stats.calibrate();
    await tester.pump(_debounce);
    expect(h.probe.scans, 4);
  });

  testWidgets('切走时撤销还没触发的刷新', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);
    _bump(h);
    await tester.pump(const Duration(milliseconds: 100));
    h.active.value = false;
    await tester.pump(const Duration(seconds: 3));
    expect(h.probe.scans, 1);

    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);
  });

  testWidgets('统计卡住期间 100 次版本变化：放行后只补 1 次，且是最新值', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    h.probe.blockNextScan();
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 2, reason: '第 2 次统计卡在闸门上');
    for (var i = 0; i < 100; i++) {
      h.probe.files = i + 1;
      _bump(h);
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(h.probe.scans, 2);

    h.probe.release();
    await tester.pump();
    // 卡住的那份是启动时的旧值，先发布；随后补一次拿到最新的
    expect(h.probe.scans, 2);
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);
    expect(h.stats.files, 100);
    await tester.pump(const Duration(seconds: 5));
    expect(h.probe.scans, 3, reason: '补完这一次就停');
  });

  testWidgets('统计卡住期间切走：放行后不再追加；回来只补 1 次', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    h.probe.blockNextScan();
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);
    h.active.value = false;
    await tester.pump();
    for (var i = 0; i < 100; i++) {
      h.probe.files = i + 1;
      _bump(h);
    }
    h.probe.release();
    await tester.pump(const Duration(seconds: 5));
    expect(h.probe.scans, 2, reason: '隐藏时不补扫');

    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);
    expect(h.stats.files, 100);
  });

  testWidgets('被别的路由盖住时不统计（含版本变化），返回后校准 1 次', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('二级页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('二级页'), findsOneWidget);
    expect(h.stats.visible, isFalse);

    await _notifyUnrelatedHundred(tester, h);
    _bump(h);
    await tester.pump(const Duration(seconds: 2));
    expect(h.probe.scans, 1);

    nav.pop();
    await tester.pumpAndSettle();
    expect(h.stats.visible, isTrue);
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);
  });

  testWidgets('退到后台不统计；回前台只补 1 次；inactive 不算离开', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    // 权限弹窗 / 下拉通知栏只会走到 inactive，页面还看得见
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(h.stats.visible, isTrue);
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(h.stats.visible, isFalse);
    await _notifyUnrelatedHundred(tester, h);
    _bump(h);
    expect(h.probe.scans, 2);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('统计失败保留上次有效值，不自己定时重试，下次变化再试', (tester) async {
    final h = await _mount(tester);
    await _enter(tester, h);

    h.probe
      ..fail = true
      ..files = 7;
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 2);
    expect(h.stats.files, 0, reason: '失败不发布半截数字');
    expect(h.stats.ready, isTrue);

    await tester.pump(const Duration(seconds: 30));
    expect(h.probe.scans, 2, reason: '出错后不能无间隔循环重试');

    h.probe.fail = false;
    _bump(h);
    await tester.pump(_debounce);
    expect(h.probe.scans, 3);
    expect(h.stats.files, 7);
  });

  testWidgets('第一次就失败：保持未就绪，不发布 0 项', (tester) async {
    final h = await _mount(tester);
    h.probe.fail = true;
    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 1);
    expect(h.stats.ready, isFalse);
    expect(h.rebuilds.value, 0);
  });

  testWidgets('页面销毁后在途统计跑完不再通知', (tester) async {
    final h = await _mount(tester);
    h.probe.blockNextScan();
    h.active.value = true;
    await tester.pump(_debounce);
    expect(h.probe.scans, 1);

    await tester.pumpWidget(const SizedBox());
    h.probe.release();
    await tester.pump(const Duration(seconds: 2));
    expect(h.rebuilds.value, 0);
    expect(h.probe.scans, 1);
    expect(tester.takeException(), isNull);
  });

  group('页面接线（读源码）', () {
    late String page;
    late String shell;

    setUp(() {
      page = File('lib/ui/settings_page.dart').readAsStringSync();
      shell = File('lib/ui/shell.dart').readAsStringSync();
    });

    test('Shell 在三处切页时机同步 settingsPageActive', () {
      expect('settingsPageActive.value ='.allMatches(shell).length, 3);
      expect('searchPageActive.value ='.allMatches(shell).length, 3);
      final pair = RegExp(
        r'searchPageActive\.value =\s*(\w+) == _searchTab;\s*'
        r'(?://[^\n]*\n\s*)*'
        r'settingsPageActive\.value =\s*\1 == _settingsTab;',
      );
      expect(pair.allMatches(shell).length, 3);
      expect(shell, contains('int _settingsTab = 3'));
    });

    test('设置页用缓存内容版本触发，不再监听全局 app 通知', () {
      expect(page, contains('CacheStatsController('));
      expect(page, contains('revision: cacheContentRevision'));
      expect(page, contains('active: settingsPageActive'));
      expect(page, contains('measure: _measureCache'));
      expect(page, contains("import '../data/cache_revision.dart';"));
      expect(page, isNot(contains('changes: app')));
    });

    test('initState 不再直接扫盘', () {
      final body = RegExp(r'void initState\(\) \{([\s\S]*?)\n  \}')
          .firstMatch(page)!
          .group(1)!;
      expect(body, isNot(contains('_measureCache')));
      expect(body, isNot(contains('markDirty')));
      expect(body, isNot(contains('calibrate')));
      expect(body, contains('_stats.attach()'));
    });

    test('订阅路由、销毁时释放', () {
      expect(page, contains('_stats.bindRoute(route)'));
      final dispose = RegExp(r'void dispose\(\) \{([\s\S]*?)\n  \}')
          .firstMatch(page)!
          .group(1)!;
      expect(dispose, contains('_stats.dispose()'));
    });

    test('「下载」一行读控制器，未就绪显示占位', () {
      expect(page, contains('value: _stats.ready'));
      expect(page, contains(r'${_stats.files} 项 · ${_fmt(_stats.bytes)}'));
      expect(page, contains("'统计中…'"));
      expect(page, isNot(contains('_cacheFiles')));
    });

    test('下载管理页返回后校准', () {
      final body = RegExp(
        r'Future<void> _openCacheManager\(\) async \{([\s\S]*?)\n  \}',
      ).firstMatch(page)!
          .group(1)!;
      expect(body, contains('_stats.calibrate()'));
      expect(body, isNot(contains('_calcCache')));
    });
  });
}