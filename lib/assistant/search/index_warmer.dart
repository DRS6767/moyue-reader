/// 夜间索引预热：趁没人用的时候，把「上次没扫完的关键词」悄悄补完。
///
/// 【为什么需要】
/// 搜索是两段式的：第一段只跑权重最高的 60 个源，20 秒内必返回；剩下两千
/// 多个源在后台慢慢扫（最长 10 分钟）。用户搜完就走的话，后台通常只跑完
/// 三四百个源就断了——**冷门书正好藏在没扫的那部分里**，下次再搜还是只有
/// 第一段的结果。
///
/// 索引里本来就记着「每个关键词扫到了哪个源」（`scanned`），所以补扫的
/// 代价只是时间，不重复消耗：跳过已扫的，只打剩下的。
///
/// 【什么时候跑】
///   · 23:00–07:00，**或者插着电**（v1.26.21）：白天用户可能正在搜书、看书、
///     听书，抢带宽只会让人多等几秒；但插着电不啃电池，随时可以补；
///   · App 在前台：Android 上退到后台的 Dart 定时器很快会被冻结，写了也是
///     假的，不如老实停；
///   · 连续 90 秒没有任何触摸：手指一动就重新计时——用户在滑动书架时网络
///     不该被占着。
///
/// 三个条件同时满足才开跑，跑的时候每处理一个源都回头问一次「还能不能
/// 继续」，退后台 / 天亮 / 拔电 / 关开关都能当场收工。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../core/atomic_io.dart';
import '../../core/native.dart';
import 'web_novel_service.dart';

class IndexWarmer extends ChangeNotifier with WidgetsBindingObserver {
  IndexWarmer._();

  /// 全局单例：状态要跨页面（设置页读进度、main 里启停）。
  static final IndexWarmer instance = IndexWarmer._();

  // ---------------- 可调参数 ----------------

  /// 预热窗口：晚上 11 点到早上 7 点（跨零点，所以是「或」不是「与」）。
  static const int startHour = 23;
  static const int endHour = 7;

  /// 多久没摸屏幕算「没人用」。
  static const Duration idleBefore = Duration(seconds: 90);

  /// 单个关键词一轮最多扫多久。到点停下，剩下的源留到下一轮。
  static const Duration budgetPerKeyword = Duration(minutes: 4);

  /// 一轮补几个关键词。两个约 8 分钟，够短，不会把整夜占满。
  static const int keywordsPerRound = 2;

  /// 一轮结束后隔多久再看有没有新活。
  static const Duration retryAfter = Duration(minutes: 3);

  // ---------------- 状态 ----------------

  bool _enabled = true;

  /// 开关本身存在独立的小文件里，不塞进 `ReaderSettings`。
  ///
  /// 那份设置是把**所有字段手写一遍**构造出来的（字号、语音、外观……），
  /// 加字段就得改四处拷贝，漏一处就会把用户的其它设置重置回默认值——
  /// 代码里已经为此留过注释。一个布尔值不值得冒这个险。
  bool get enabled => _enabled;

  bool _started = false;
  bool _foreground = true;
  bool _busy = false;
  int _abortSeq = 0;

  /// 是否插着电（v1.26.21）。插电时时间窗放开，白天也能补——反正不啃电池。
  bool _charging = false;
  DateTime _batteryAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 电池状态多久查一次。粘性广播本身是免费的，但每根手指都查一次没必要。
  static const Duration batteryTtl = Duration(minutes: 5);

  /// 窗口外、又没插电时，隔多久回来看一眼（可能插上电了，也可能快到点）。
  static const Duration wakePoll = Duration(minutes: 5);

  Timer? _idleTimer;
  Timer? _retryTimer;
  Timer? _windowTimer;
  final Stopwatch _watch = Stopwatch()..start();
  int _lastTouchMs = 0;

  int _pending = 0;
  int _warmed = 0;
  String _status = '';

  /// 索引里还有几个关键词没扫完。
  int get pendingKeywords => _pending;

  /// 本次启动以来预热补到了多少条候选。
  int get warmedCount => _warmed;

  /// 给设置页看的一句话状态。
  String get status => _status;

  bool get running => _busy;

  /// 当前是否插着电（设置页显示用）。
  bool get charging => _charging;

  File? _cfgFile;

  Future<File> _file() async {
    final f = _cfgFile;
    if (f != null) return f;
    final dir = Directory('${await Native.filesDir()}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    return _cfgFile = File('${dir.path}/index_warm.json');
  }

  Future<void> _loadConfig() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is Map && j['enabled'] is bool) _enabled = j['enabled'] as bool;
    } catch (_) {
      // 配置坏了就用默认值（开），不值得为此挡住整个流程。
    }
  }

  Future<void> _saveConfig() async {
    try {
      final f = await _file();
      await atomicWriteString(f, jsonEncode({'enabled': _enabled}));
    } catch (_) {}
  }

  // ---------------- 窗口判定 ----------------

  /// [t] 是否落在预热窗口里。提成静态方法是为了能直接测。
  static bool inWindowAt(DateTime t) => t.hour >= startHour || t.hour < endHour;

  /// 这个时刻允许不允许预热：深夜窗口内，或者插着电（不啃电池就随时能干）。
  ///
  /// 插电放开窗口是用户在半句话里提过的诉求：「插着电其实什么时候都可以补」。
  /// 代价只有一个——白天插着电、又 90 秒没人碰屏幕，会占一点带宽。
  static bool allowedAt(DateTime t, {required bool charging}) =>
      inWindowAt(t) || charging;

  /// 下一个窗口开始时刻（今天 23:00 已过就是明天 23:00）。
  static DateTime nextWindowStart(DateTime t) {
    var c = DateTime(t.year, t.month, t.day, startHour);
    if (!c.isAfter(t)) c = c.add(const Duration(days: 1));
    return c;
  }

  // ---------------- 生命周期 ----------------

  /// 启动监听。重复调用无副作用。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    await _loadConfig();
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    await _refreshPending();
    await _refreshBattery(force: true);
    _arm();
  }

  Future<void> setEnabled(bool v) async {
    if (_enabled == v) return;
    _enabled = v;
    notifyListeners();
    await _saveConfig();
    if (!v) {
      _abortSeq++; // 正在跑的那一轮当场收工
      _idleTimer?.cancel();
      _retryTimer?.cancel();
      _windowTimer?.cancel();
      _windowTimer = null;
      _status = '';
      notifyListeners();
    } else {
      await _refreshPending();
      await _refreshBattery(force: true);
      _arm();
    }
  }

  /// 设置页进来时刷一下「还有多少没补」和插电状态。
  ///
  /// 电池缓存 5 分钟，不强制刷的话刚插上充电器进来会看不到「已插电」。
  Future<void> refresh() async {
    await _refreshBattery(force: true);
    await _refreshPending();
  }

  /// 设置页的「现在补一轮」：不等 90 秒，也不管是不是深夜。
  Future<void> runNow() async {
    if (_busy) return;
    await _refreshPending();
    if (_pending == 0) {
      _status = '索引里没有要补的关键词';
      notifyListeners();
      return;
    }
    await _runRound(force: true);
  }

  void _onPointer(PointerEvent event) {
    // 只要有人在碰屏幕就重新计时，不管碰的是哪一页。
    if (!_started || _busy) return;
    _lastTouchMs = _watch.elapsedMilliseconds;
    // 已有计时器就只更新时间戳，不在每次 pointer move 时 cancel + new Timer。
    if (_idleTimer != null) return;
    if (!_shouldRun) return;
    if (!allowedAt(DateTime.now(), charging: _charging)) {
      _scheduleWake();
      return;
    }
    _windowTimer?.cancel();
    _windowTimer = null;
    _idleTimer = Timer(idleBefore, _checkIdle);
  }

  void _checkIdle() {
    _idleTimer = null;
    if (!_shouldRun) return;
    final remain =
        idleBefore.inMilliseconds - (_watch.elapsedMilliseconds - _lastTouchMs);
    if (remain > 0) {
      _idleTimer = Timer(Duration(milliseconds: remain), _checkIdle);
      return;
    }
    unawaited(_runRound());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final was = _foreground;
    _foreground = state == AppLifecycleState.resumed;
    if (was == _foreground) return;
    if (!_foreground) {
      // 退到后台：立刻停。不停的话会一直啃电，而且随时可能被系统掐掉。
      _abortSeq++;
      _idleTimer?.cancel();
      _retryTimer?.cancel();
      _windowTimer?.cancel();
      _windowTimer = null;
      _status = '已暂停（App 在后台）';
      notifyListeners();
    } else {
      // 回前台顺手查一次电池：可能就是在后台这段时间插上 / 拔掉的。
      unawaited(
        _refreshBattery(force: true)
            .then((_) => _refreshPending())
            .then((_) => _arm()),
      );
    }
  }

  bool get _shouldRun => _enabled && _foreground && !_busy && _pending > 0;

  void _arm() {
    _idleTimer?.cancel();
    if (!_shouldRun) return;
    if (allowedAt(DateTime.now(), charging: _charging)) {
      _windowTimer?.cancel();
      _windowTimer = null;
      _lastTouchMs = _watch.elapsedMilliseconds;
      _idleTimer = Timer(idleBefore, _checkIdle);
    } else {
      _scheduleWake();
      const hint = '等深夜窗口（或插上充电器）再补';
      if (_status.isEmpty || _status == hint) {
        _status = hint;
        notifyListeners();
      }
    }
  }

  /// 窗口外又没插电：定时回来重新判一次。
  ///
  /// 没有这个定时器的话，`_arm` 在窗口外直接返回，之后就**再也没人叫醒它**
  /// ——晚上 22:50 打开 App 的人，整夜都不会预热（v1.26.19 的漏洞）。
  void _scheduleWake() {
    if (_windowTimer != null) return;
    final now = DateTime.now();
    var wait = nextWindowStart(now).difference(now);
    if (wait > wakePoll) wait = wakePoll;
    if (wait < const Duration(seconds: 30)) wait = const Duration(seconds: 30);
    _windowTimer = Timer(wait, () {
      _windowTimer = null;
      unawaited(_refreshBattery(force: true).then((_) => _arm()));
    });
  }

  /// 查电池（默认 5 分钟内不重复查）。充电状态变了才通知界面。
  Future<void> _refreshBattery({bool force = false}) async {
    final now = DateTime.now();
    if (!force && now.difference(_batteryAt) < batteryTtl) return;
    _batteryAt = now;
    final st = await Native.batteryState();
    final next = st?.charging ?? false;
    if (next == _charging) return;
    _charging = next;
    notifyListeners();
  }

  Future<void> _refreshPending() async {
    final list = await WebNovelService.instance.backlogKeywords();
    _pending = list.length;
    notifyListeners();
  }

  /// 跑一轮：按最近搜索顺序补 [keywordsPerRound] 个关键词。
  ///
  /// [force] 是设置页手动触发——跳过窗口和空闲判定，但仍然受开关约束。
  Future<void> _runRound({bool force = false}) async {
    if (_busy) return;
    if (!force && !_shouldRun) return;
    if (!_enabled) return;

    _busy = true;
    final seq = ++_abortSeq;
    notifyListeners();

    var added = 0;
    try {
      final list = await WebNovelService.instance.backlogKeywords();
      _pending = list.length;
      if (list.isEmpty) {
        _status = '索引已经补齐了';
        return;
      }
      for (final kw in list.take(keywordsPerRound)) {
        if (seq != _abortSeq) break;
        if (!_enabled) break;
        // 每换一个关键词重新看一眼电池：拔掉充电器就该收工。
        await _refreshBattery();
        if (!force &&
            (!_foreground || !allowedAt(DateTime.now(), charging: _charging))) {
          break;
        }

        _status = '正在补「$kw」的剩余书源…';
        notifyListeners();
        added += await WebNovelService.instance.warmKeyword(
          kw,
          budget: budgetPerKeyword,
          // 每处理一个源问一次：关开关、退后台、天亮 / 拔电，立刻收工。
          stop: () =>
              seq != _abortSeq ||
              !_enabled ||
              !_foreground ||
              (!force && !allowedAt(DateTime.now(), charging: _charging)),
        );
      }
      _warmed += added;
      _status = added > 0 ? '这一轮补到 $added 条新候选' : '这一轮没有新候选';
    } catch (e) {
      _status = '预热中断：$e';
    } finally {
      _busy = false;
      await _refreshPending();
      notifyListeners();
    }

    if (_pending > 0 && _enabled && _foreground) {
      _retryTimer?.cancel();
      _retryTimer = Timer(retryAfter, () {
        if (_shouldRun && allowedAt(DateTime.now(), charging: _charging)) {
          unawaited(_runRound());
        } else if (_shouldRun) {
          _scheduleWake();
        }
      });
    }
  }

  // 这是个进程级单例，不实现 dispose：`ChangeNotifier.dispose()` 之后
  // `notifyListeners()` 会抛，而 `WidgetsBinding` 的观察者一旦被移除就再也
  // 装不回来（`_started` 已经是 true）。它的寿命就该和进程一样长。
}
