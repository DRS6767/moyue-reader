import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../core/atomic_io.dart';

/// 本地阅读统计：按天记「读了多少秒」，给书架打卡条、阅读报告页用。
///
/// 只写本地文件（files/reading_stats.json），不联网、不掺任何估算：
/// 时长由阅读器在前台时按秒累计，切走就停 —— 书架上看书不算。
class ReadingStats extends ChangeNotifier with WidgetsBindingObserver {
  ReadingStats._();

  static final ReadingStats instance = ReadingStats._();

  static const String fileName = 'reading_stats.json';

  /// 只留最近 400 天，再老的没意义还占文件。
  static const int keepDays = 400;

  /// 写盘节流：翻页一两秒就写一次太费，攒 20 秒一次。
  static const int saveDelayMs = 20000;

  File? _file;
  bool _loaded = false;
  bool _dirty = false;
  Timer? _saveTimer;
  bool _observerRegistered = false;

  /// 所有落盘写串行化：并发 flush（防抖 Timer / 生命周期 / setGoal）不会
  /// 交错写同一个文件。
  Future<void> _writeChain = Future<void>.value();

  /// yyyy-MM-dd -> 秒
  final Map<String, int> _days = <String, int>{};

  /// 书名 -> 秒
  final Map<String, int> _books = <String, int>{};

  /// 书名 -> 翻过的章节数
  final Map<String, int> _chapters = <String, int>{};

  /// 书名 -> 最近一次阅读的时刻（毫秒时间戳）
  final Map<String, int> _bookLast = <String, int>{};

  int _total = 0;
  int _opened = 0;
  DateTime? _lastAt;
  String _lastBook = '';

  /// 每日阅读目标（分钟）。默认 30，范围 5 – 480。
  int _goalMin = 30;

  bool get loaded => _loaded;

  /// 每日目标（分钟）。
  int get goalMin => _goalMin;

  /// 每日目标（秒）。
  int get goalSeconds => _goalMin * 60;

  /// 今天距目标还差多少秒（已达标为 0）。
  int get goalLeftSeconds {
    final left = goalSeconds - todaySeconds;
    return left < 0 ? 0 : left;
  }

  /// 今天目标完成比例，0 – 1。
  double get todayGoalRatio {
    final total = goalSeconds;
    if (total <= 0) return 0;
    final v = todaySeconds / total;
    return v >= 1 ? 1.0 : v;
  }

  /// 今天是否已达标。
  bool get goalMet => todaySeconds >= goalSeconds;

  /// 改每日目标：夹在 5 – 480 分钟，立刻落盘。
  Future<void> setGoal(int minutes) async {
    final v = minutes < 5 ? 5 : (minutes > 480 ? 480 : minutes);
    if (v == _goalMin) return;
    _goalMin = v;
    _dirty = true;
    notifyListeners();
    await flush();
  }

  /// 累计秒数（含今天）。
  int get totalSeconds => _total;

  /// 打开过多少次阅读页。
  int get openCount => _opened;

  DateTime? get lastReadAt => _lastAt;

  String get lastBook => _lastBook;

  /// 今天读到多少秒。
  int get todaySeconds => secondsOn(DateTime.now());

  /// 本周（周一算起）读到多少秒。
  int get weekSeconds {
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: now.weekday - 1));
    var sum = 0;
    for (final e in _days.entries) {
      final d = tryParseDay(e.key);
      if (d != null && !d.isBefore(monday)) sum += e.value;
    }
    return sum;
  }

  /// 有阅读记录（≥60 秒）的天数，只统计保留窗口（近 keepDays 天）内，不是连续天数。
  int get activeDays => _days.values.where((v) => v >= 60).length;

  int secondsOn(DateTime t) => _days[dayKey(t)] ?? 0;

  /// 连续阅读天数：今天读了就从今天数，今天还没读就从昨天数（过了零点
  /// 还没开书不该把连续记录清掉）。
  int get streakDays {
    final today = DateTime.now();
    var cursor = _has(today) ? today : today.subtract(const Duration(days: 1));
    if (!_has(cursor)) return 0;
    var n = 0;
    while (_has(cursor)) {
      n++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return n;
  }

  bool _has(DateTime t) => secondsOn(t) >= 60;

  /// 最近 [n] 天每天秒数，末尾是今天。
  List<int> lastDays(int n) {
    final now = DateTime.now();
    return List<int>.generate(
      n,
      (i) => secondsOn(now.subtract(Duration(days: n - 1 - i))),
    );
  }

  /// 最近 [n] 天每天的日期（与 [lastDays] 对齐）。
  List<DateTime> lastDayDates(int n) {
    final now = DateTime.now();
    final base = DateTime(now.year, now.month, now.day);
    return List<DateTime>.generate(
      n,
      (i) => base.subtract(Duration(days: n - 1 - i)),
    );
  }

  int bookSeconds(String book) => _books[book] ?? 0;

  int bookChapters(String book) => _chapters[book] ?? 0;

  /// 某本书最近一次被阅读的时刻（毫秒时间戳），没读过返回 0。
  int lastReadOf(String book) => _bookLast[book] ?? 0;

  /// 最近读过的书：按最近一次阅读时间倒序，最多 [n] 本。
  List<MapEntry<String, int>> recentBooks([int n = 30]) {
    final list = _bookLast.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(n).toList();
  }

  /// 读得最久的书（秒数降序），最多 [n] 本。
  List<MapEntry<String, int>> topBooks([int n = 5]) {
    final list = _books.entries.where((e) => e.value >= 60).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(n).toList();
  }

  static String dayKey(DateTime t) {
    final m = t.month < 10 ? '0${t.month}' : '${t.month}';
    final d = t.day < 10 ? '0${t.day}' : '${t.day}';
    return '${t.year}-$m-$d';
  }

  static DateTime? tryParseDay(String key) {
    final p = key.split('-');
    if (p.length != 3) return null;
    final y = int.tryParse(p[0]);
    final m = int.tryParse(p[1]);
    final d = int.tryParse(p[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  /// 「1 小时 23 分」/「23 分钟」/「42 秒」。
  static String human(int seconds) {
    if (seconds < 60) return '$seconds 秒';
    final min = seconds ~/ 60;
    if (min < 60) return '$min 分钟';
    final h = min ~/ 60;
    final m = min % 60;
    return m == 0 ? '$h 小时' : '$h 小时 $m 分';
  }

  /// 紧凑版：「2h14m」/「14m」/「<1m」。
  static String short(int seconds) {
    final min = seconds ~/ 60;
    if (min < 1) return '<1m';
    if (min < 60) return '${min}m';
    return '${min ~/ 60}h${min % 60}m';
  }

  Future<void> init(Directory dir) async {
    if (_loaded) return;
    _loaded = true;
    _registerLifecycleObserver();
    try {
      await dir.create(recursive: true);
      final f = File('${dir.path}${Platform.pathSeparator}$fileName');
      _file = f;
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map) _apply(raw.cast<String, dynamic>());
      }
    } catch (_) {
      // 统计坏了不该挡住开 App：当作空表继续。
    }
    notifyListeners();
  }

  void _apply(Map<String, dynamic> m) {
    _total = (m['total'] as num?)?.toInt() ?? 0;
    _opened = (m['opened'] as num?)?.toInt() ?? 0;
    _lastBook = (m['lastBook'] as String?) ?? '';
    final g = (m['goal'] as num?)?.toInt();
    _goalMin = g == null ? 30 : (g < 5 ? 5 : (g > 480 ? 480 : g));
    final at = m['lastAt'];
    if (at is String) _lastAt = DateTime.tryParse(at);
    final days = m['days'];
    if (days is Map) {
      days.forEach((k, v) {
        final n = (v as num?)?.toInt();
        if (n != null && n > 0) _days['$k'] = n;
      });
    }
    final books = m['books'];
    if (books is Map) {
      books.forEach((k, v) {
        final n = (v as num?)?.toInt();
        if (n != null && n > 0) _books['$k'] = n;
      });
    }
    final chs = m['chapters'];
    if (chs is Map) {
      chs.forEach((k, v) {
        final n = (v as num?)?.toInt();
        if (n != null && n > 0) _chapters['$k'] = n;
      });
    }
    final lasts = m['bookLast'];
    if (lasts is Map) {
      lasts.forEach((k, v) {
        final n = (v as num?)?.toInt();
        if (n != null && n > 0) _bookLast['$k'] = n;
      });
    }
    _prune();
  }

  void _prune() {
    if (_days.length <= keepDays) return;
    final keys = _days.keys.toList()..sort();
    final drop = keys.length - keepDays;
    for (var i = 0; i < drop; i++) {
      _days.remove(keys[i]);
    }
  }

  /// 记一次打开阅读页。
  void noteOpen(String book) {
    _opened++;
    if (book.isNotEmpty) _lastBook = book;
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  /// 累计阅读时长。[chapters] 是这段时间翻过的章数（退出时结算用）。
  ///
  /// [at] 是这段时长归属的时刻（默认当前时间）。阅读跨零点时由 [addSpan]
  /// 按零点拆成两段分别传入，避免把零点前的时长全记到新的一天。
  void addSeconds(
    int seconds, {
    String book = '',
    int chapters = 0,
    DateTime? at,
  }) {
    if (seconds <= 0) {
      if (chapters > 0 && book.isNotEmpty) {
        _chapters[book] = (_chapters[book] ?? 0) + chapters;
        _bookLast[book] = (at ?? DateTime.now()).millisecondsSinceEpoch;
        _dirty = true;
        _scheduleSave();
        notifyListeners();
      }
      return;
    }
    final now = at ?? DateTime.now();
    final key = dayKey(now);
    _days[key] = (_days[key] ?? 0) + seconds;
    _prune();
    _total += seconds;
    _lastAt = now;
    if (book.isNotEmpty) {
      _books[book] = (_books[book] ?? 0) + seconds;
      _bookLast[book] = now.millisecondsSinceEpoch;
      _lastBook = book;
      if (chapters > 0) {
        _chapters[book] = (_chapters[book] ?? 0) + chapters;
      }
    }
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  /// 记一段 [start] → [end] 的连续阅读时长；跨零点时按自然日拆开记账，
  /// 每段分别归到各自的日期（[ReadingStats] 的阅读计时一次最多结算 20 秒，
  /// 正常只会拆成两段；这里用循环兼容长时间跨度）。[chapters] 记在首段。
  void addSpan(
    DateTime start,
    DateTime end, {
    String book = '',
    int chapters = 0,
  }) {
    var remaining = end.difference(start).inSeconds;
    if (remaining <= 0) return;
    final sameDay =
        start.year == end.year &&
        start.month == end.month &&
        start.day == end.day;
    if (sameDay) {
      addSeconds(remaining, book: book, chapters: chapters, at: end);
      return;
    }
    var cursor = start;
    var first = true;
    while (remaining > 0) {
      final nextMidnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final untilMidnight = nextMidnight.difference(cursor).inSeconds;
      final take = untilMidnight < remaining ? untilMidnight : remaining;
      final isLast = remaining == take;
      if (take > 0) {
        addSeconds(
          take,
          book: book,
          chapters: first ? chapters : 0,
          // 【v1.34.113】终点恰好是次日 00:00:00 时，`take == untilMidnight`，
          // 这一整段仍然属于 cursor 当天；旧写法用 `isLast ? end : cursor`
          // 会把零点前读的时长全记到新的一天。只有最后一段没走到午夜
          // （take < untilMidnight）才用 end 归属。
          at: isLast && take < untilMidnight ? end : cursor,
        );
        remaining -= take;
      }
      cursor = nextMidnight;
      first = false;
      if (take <= 0) break;
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: saveDelayMs), () {
      unawaited(flush());
    });
  }

  void _registerLifecycleObserver() {
    if (_observerRegistered) return;
    try {
      WidgetsBinding.instance.addObserver(this);
      _observerRegistered = true;
    } catch (_) {
      // 纯 Dart 测试环境没有 WidgetsBinding：生命周期回调不可用，
      // 定时落盘与手动 flush 仍正常工作。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    // 延迟到当前这一轮所有观察者回调跑完再 flush：阅读页的
    // didChangeAppLifecycleState 会同步 force 结算最后一段时长（addSeconds），
    // 而本观察者在 main 启动时就注册、顺序更早，直接 flush 会写在最后一段
    // 入账之前。microtask 保证读到的是结算后的最新数据。
    scheduleMicrotask(() => unawaited(flush()));
  }

  /// 把当前统计序列化成不可变 JSON 字符串（同步完成，避免写入期间 map 被改）。
  String _encodePayload() => jsonEncode(<String, Object?>{
    'version': 1,
    'total': _total,
    'opened': _opened,
    'lastAt': _lastAt?.toIso8601String(),
    'lastBook': _lastBook,
    'goal': _goalMin,
    'days': _days,
    'books': _books,
    'chapters': _chapters,
    'bookLast': _bookLast,
  });

  /// 立即落盘。
  ///
  /// 「摘脏标记 + 串行链 + 原子改名」：
  /// * 摘脏后本次写覆盖的是当前快照；写入期间新增的时长会重新置脏，不丢；
  /// * 链保证多个 flush 不会交错写同一个文件；
  /// * 原子写（临时文件 + rename）保证写一半被杀也不会留下截断 JSON。
  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final f = _file;
    if (f == null || !_dirty) return Future<void>.value();
    _dirty = false;
    final String text;
    try {
      text = _encodePayload();
    } catch (_) {
      _dirty = true;
      return Future<void>.value();
    }
    final next = _writeChain.then((_) async {
      try {
        await atomicWriteString(f, text);
      } catch (_) {
        // 写失败：保留脏标记并安排重试，避免静默丢统计。
        _dirty = true;
        _scheduleSave();
      }
    });
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  /// 测试隔离：取消定时器 / 注销观察者 / 等在途写盘结束 / 清空内存状态。
  @visibleForTesting
  Future<void> resetForTest() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observerRegistered = false;
    }
    await _writeChain;
    _writeChain = Future<void>.value();
    _file = null;
    _loaded = false;
    _dirty = false;
    _days.clear();
    _books.clear();
    _chapters.clear();
    _bookLast.clear();
    _total = 0;
    _opened = 0;
    _lastAt = null;
    _lastBook = '';
    _goalMin = 30;
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observerRegistered = false;
    }
    unawaited(flush());
    super.dispose();
  }
}
