/// 后台任务登记簿。
///
/// 用户的原话是「添加下载任务的按钮，点击可以看到后台在进行什么任务」。
/// 但后台其实不止「下载」一件事：全源扫描、AI 抓整本、批量合成音频、
/// 缓存整本漫画、共享导出……都各跑各的，彼此之间没有任何公共视图 ——
/// 用户能从界面上看到的只有「某个卡片上有一条进度条」。
///
/// 所以这里不改任何业务代码，只做**一座登记簿**：谁在后台干活，就在
/// 开始 / 进度 / 结束时写一条；任务面板读这张表。好处是新增任务类型
/// 不用再改面板的渲染逻辑，只要在开始处 [TaskBoard.begin] 一次。
///
/// 设计约束：
/// - **不持有业务对象**，只存文案与数字，避免面板把业务生命周期拖长；
/// - 同 [id] 的任务重复 begin 视为「更新」（覆盖标题、保留开始时间），
///   这样「同一本书重新下载」不会在列表里出现两条；
/// - 已结束的任务保留一小段时间（[keepFinished]），用户点开面板能看到
///   「刚才那个下载完了」，而不是一闪就没。
library;

import 'package:flutter/foundation.dart';

/// 一个正在（或刚刚）在后台跑的任务。
@immutable
class BackgroundTask {
  const BackgroundTask({
    required this.id,
    required this.title,
    required this.kind,
    required this.startedAt,
    this.detail = '',
    this.done = 0,
    this.total = 0,
    this.finished = false,
    this.finishedAt = 0,
    this.cancelled = false,
    this.error,
  });

  /// 身份：同一类任务用稳定 key（如 `download:<bookId>`），
  /// 重复 begin 不会产生两条。
  final String id;

  /// 主标题（书名 / 关键词 / 任务名）。
  final String title;

  /// 归类文案：「下载」「扫描」「抓取」「合成」「导出」。
  final String kind;

  /// 开始时间（毫秒）。
  final int startedAt;

  /// 细分进度文案（「第 3/120 章」「已扫 40/2100 个源」）。
  final String detail;

  final int done;
  final int total;

  /// 已结束（成功或失败）。结束后还会在列表里留一会儿。
  final bool finished;

  /// 结束时刻（毫秒）。未结束为 0。
  ///
  /// 【为什么不用 startedAt 判超期】一个跑了 2 分钟才下完的任务，它的
  /// startedAt 已经在 2 分钟前；若拿 startedAt 算「结束后保留多久」，
  /// 它一 finish 就会被下一次 sweep 当成「超期」清掉 —— 用户点开面板
  /// 想看的正是「刚才那个下完了」，结果空的。保留时长必须从**结束时刻**
  /// 起算。
  final int finishedAt;

  /// 用户主动停止。与成功、失败分开，避免任务列表给取消项画绿色对勾。
  final bool cancelled;

  /// 失败原因。null = 没出错。
  final String? error;

  /// 进度比例。`total <= 0` 时返回 null —— 界面画不确定态进度条，
  /// 而不是画一条恒为 0 的假进度。
  double? get ratio {
    if (total <= 0) return null;
    return (done / total).clamp(0.0, 1.0);
  }

  BackgroundTask copyWith({
    String? title,
    String? kind,
    String? detail,
    int? done,
    int? total,
    bool? finished,
    int? finishedAt,
    bool? cancelled,
    Object? error = _sentinel,
  }) => BackgroundTask(
    id: id,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    startedAt: startedAt,
    detail: detail ?? this.detail,
    done: done ?? this.done,
    total: total ?? this.total,
    finished: finished ?? this.finished,
    finishedAt: finishedAt ?? this.finishedAt,
    cancelled: cancelled ?? this.cancelled,
    // 用哨兵区分「没传」与「显式置 null」：重新 begin 一个同名任务时要能
    // 把上一次的失败原因真正清掉，否则面板会挂着一条早就没了的旧错误。
    error: identical(error, _sentinel) ? this.error : error as String?,
  );
}

/// `copyWith` 的哨兵：`null` 本身是有意义的取值（清空错误），
/// 不能再用 `null` 表示「这个参数没传」。私有顶层常量，不导出。
const Object _sentinel = Object();

/// 任务登记簿（进程级单例）。
class TaskBoard extends ChangeNotifier {
  TaskBoard._();
  static final TaskBoard instance = TaskBoard._();

  /// 已结束的任务在列表里保留多久。
  ///
  /// 太短（<3s）用户点开面板时可能已经空了，「刚才明明下完了」；
  /// 太长又会让面板越积越多。10 秒够看一眼结果。
  static const Duration keepFinished = Duration(seconds: 10);

  final Map<String, BackgroundTask> _tasks = <String, BackgroundTask>{};

  /// 当前所有任务（正在跑的在前，同组按开始时间倒序）。
  List<BackgroundTask> get tasks {
    final list = _tasks.values.toList()
      ..sort((a, b) {
        if (a.finished != b.finished) return a.finished ? 1 : -1;
        return b.startedAt.compareTo(a.startedAt);
      });
    return list;
  }

  /// 有没有正在跑的任务（面板入口是否要亮起来）。
  bool get hasRunning => _tasks.values.any((t) => !t.finished);

  int get runningCount => _tasks.values.where((t) => !t.finished).length;

  BackgroundTask? byId(String id) => _tasks[id];

  /// 各入口被调用的次数。测试用来证明任务看板不再被下载逐章推送
  /// （性能卡 A4）；生产代码不读。
  int debugBegins = 0;
  int debugUpdates = 0;
  int debugFinishes = 0;
  int debugSweeps = 0;

  /// 登记 / 更新一个任务。
  ///
  /// [kind] 只在第一次登记时决定归类；后续进度更新不用再传。
  void begin({
    required String id,
    required String title,
    required String kind,
    String detail = '',
    int done = 0,
    int total = 0,
  }) {
    debugBegins++;
    final old = _tasks[id];
    if (old != null) {
      _tasks[id] = old.copyWith(
        title: title,
        detail: detail,
        done: done,
        total: total,
        // 重新开始一个同名任务：把「已结束」与上一次的错误都清掉
        finished: false,
        finishedAt: 0,
        cancelled: false,
        error: null,
      );
    } else {
      _tasks[id] = BackgroundTask(
        id: id,
        title: title,
        kind: kind,
        startedAt: DateTime.now().millisecondsSinceEpoch,
        detail: detail,
        done: done,
        total: total,
      );
    }
    notifyListeners();
  }

  /// 更新进度（任务必须已经 [begin] 过；没登记过就静默忽略，
  /// 免得某个业务忘了 begin 却在每章调一次 update，凭空造出任务）。
  void update({required String id, String? detail, int? done, int? total}) {
    debugUpdates++;
    final old = _tasks[id];
    if (old == null || old.finished) return;
    _tasks[id] = old.copyWith(detail: detail, done: done, total: total);
    notifyListeners();
  }

  /// 结束任务。[error] 非空表示失败，[cancelled] 表示用户主动停止。
  ///
  /// 结束后不立刻删：留着让面板能显示「刚完成」。定时清理见 [sweep]。
  void finish(String id, {String? error, bool cancelled = false}) {
    debugFinishes++;
    final old = _tasks[id];
    if (old == null) return;
    _tasks[id] = old.copyWith(
      finished: true,
      finishedAt: DateTime.now().millisecondsSinceEpoch,
      cancelled: cancelled,
      error: error,
    );
    notifyListeners();
  }

  /// 清理超期的已结束任务。面板打开时、以及每次 finish 之后各调一次。
  ///
  /// 判据是「**结束**已过 keepFinished」，不是「开始已过 keepFinished × 3」
  /// —— 后者会让一个跑得久、刚下完的任务当场被清掉（见 [BackgroundTask.finishedAt]）。
  void sweep() {
    debugSweeps++;
    final now = DateTime.now().millisecondsSinceEpoch;
    final dead = <String>[];
    for (final t in _tasks.values) {
      if (!t.finished) continue;
      if (now - t.finishedAt > keepFinished.inMilliseconds) dead.add(t.id);
    }
    if (dead.isEmpty) return;
    for (final id in dead) {
      _tasks.remove(id);
    }
    notifyListeners();
  }

  @visibleForTesting
  void reset() {
    _tasks.clear();
    debugBegins = 0;
    debugUpdates = 0;
    debugFinishes = 0;
    debugSweeps = 0;
    notifyListeners();
  }
}
