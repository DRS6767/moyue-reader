/// 离线中心：批量下载正文、批量合成音频、导出分享。
///
/// 一次只跑一个任务（网络和 CPU 都别抢），进度通过 [ChangeNotifier] 推给界面。
/// 下载 = 「把每一章都取一遍」：正文写进章节缓存，音频按块落到 TTS 缓存目录，
/// 之后断网也能看、也能听。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/error_log.dart';
import '../main.dart';
import 'chapter_error.dart';
import 'chapter_source.dart';
import 'export_format.dart';
import 'models.dart';
import 'renren_api.dart';
import 'task_board.dart';

/// 一次下载任务的实时进度
class OfflineProgress {
  const OfflineProgress({
    required this.title,
    required this.chapter,
    required this.chapters,
    required this.doneInChapter,
    required this.totalInChapter,
    required this.phase,
    this.finished = false,
    this.error,
    this.skipped = 0,
    this.skipNote,
    this.needsAuth = false,
    this.failedIndexes = const <int>[],
  });

  final String title;

  /// 当前第几章（1 开始）
  final int chapter;
  final int chapters;
  final int doneInChapter;
  final int totalInChapter;

  /// '下载正文' / '缓存音频' / '导出 TXT'
  final String phase;
  final bool finished;
  final String? error;
  final int skipped;

  /// 跳过第一张时那句话的原因（如「VIP 章节未购买」「站点要求登录」）。
  ///
  /// 下载会把单章失败吞成「跳过」，用户只看得到「3 章失败已跳过」，
  /// 完全不知道是没登录还是没买。这里留一句原文，界面直接给出来。
  final String? skipNote;

  /// 有章节是**因为没权限**（未登录 / 没买）被跳过的。
  ///
  /// 和「整本被拦停」不同：那时候下载停了、后面一章都没试；
  /// 这里下载是跑完的，只是有一部分章拿不到。两种情况都该给登录入口 ——
  /// 登录后重跑，已下好的章会秒过，只补真正缺的那些。
  final bool needsAuth;

  /// 这次任务里真正下载失败的章下标（去重、升序）。
  ///
  /// 界面上「重试失败章节（N 章）」按钮就靠它：点击后只补这几章，已下好的
  /// 章不再碰。失败清单只在「本次跑完」的进度里给出来；被权限连续拦停时
  /// 只收已试过的、还没试的章不算进来（它们不是「失败」而是没轮到）。
  final List<int> failedIndexes;

  double get ratio {
    if (chapters <= 0) return 0;
    final inChapter = totalInChapter <= 0
        ? 0.0
        : (doneInChapter / totalInChapter).clamp(0.0, 1.0);
    return ((chapter - 1) + inChapter) / chapters;
  }

  String get detail =>
      '第 $chapter/$chapters 章 · $phase${totalInChapter > 0 ? ' $doneInChapter/$totalInChapter' : ''}';
}

/// 进度通知要不要立刻发。
///
/// 缓存音频时每合成一句就报一次进度（`onProgress`），一本七百章的书能有
/// 上万次回调；每次都 `notifyListeners()` 就是上万次整块重建下载浮层 ——
/// 这正是「下载时下拉面板发滞」的来源。同一阶段内的细粒度进度按
/// [minGap] 合并即可（进度条肉眼看不出一百毫秒的差别），
/// 但**阶段切换 / 完成 / 出错必须立刻发**，否则界面会停在「下载正文」上
/// 等下一次心跳。
@visibleForTesting
bool shouldNotifyProgress({
  required DateTime now,
  required DateTime? lastAt,
  required String phase,
  required String? lastPhase,
  required bool urgent,
  Duration minGap = const Duration(milliseconds: 100),
}) {
  if (urgent) return true;
  if (lastAt == null) return true;
  if (phase != lastPhase) return true;
  return now.difference(lastAt) >= minGap;
}

/// 从「本次失败章」里剔除已经补上的（磁盘上已缓存），得到还需要重试的章。
///
/// 纯函数便于单测：去重、剔除已缓存、升序排列。界面「重试失败章节（N 章）」
/// 的 N 与数据层判定的「还需补的章」走的是同一套逻辑，不会两边对不上。
List<int> pendingFailedIndexes({
  required Iterable<int> failed,
  required Set<int> cached,
}) => failed.where((i) => !cached.contains(i)).toSet().toList()..sort();

/// 把一章音频合成到缓存的函数形态（默认实现见 [_warmChapterAudio]）；
/// 测试可以换成可控的假实现（性能卡 A4）。
typedef WarmChapterAudio =
    Future<void> Function(
      List<String> segments, {
      void Function(int done, int total)? onProgress,
      bool Function()? cancelled,
    });

Future<void> _warmChapterAudio(
  List<String> segments, {
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
}) => tts.warmChapterAudio(
  segments,
  onProgress: onProgress,
  cancelled: cancelled,
);

class OfflineCenter extends ChangeNotifier {
  OfflineCenter({
    DateTime Function()? now,
    WarmChapterAudio? warmAudio,
    Future<void> Function(Duration)? sleep,
  }) : _now = now ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed,
       _warmAudio = warmAudio ?? _warmChapterAudio;

  /// 进度限频用的时钟。测试传可控时钟，才能稳定复现「同一毫秒一万次回调」。
  final DateTime Function() _now;

  /// 合成一章音频的入口，默认走 [TtsService.warmChapterAudio]。
  final WarmChapterAudio _warmAudio;

  /// 重试前的等待。测试换成不等待的实现，用例不必真等几秒。
  final Future<void> Function(Duration) _sleep;

  OfflineProgress? _progress;
  OfflineProgress? get progress => _progress;

  bool _cancelled = false;
  bool _running = false;
  bool get running => _running;

  /// 正在收尾的那个任务。`cancel()` 会立刻把 [running] 放回 false 让界面
  /// 解锁，可循环还在处理手上这一章（多半卡在联网）。这期间再点「下载」
  /// 就会有两个循环同时往同一个缓存目录写 —— 新任务先等它退干净。
  Future<void>? _draining;

  /// 下载任务的串行门：从进入就排队，避免两个调用都在 ensureToc 等待
  /// 期间看到 `_draining == null`，然后同时开跑写同一份缓存。
  Future<void> _gate = Future<void>.value();

  DateTime? _lastNotifyAt;
  String? _lastPhase;

  void cancel() {
    _cancelled = true;
    _running = false;
  }

  /// 存下最新进度，并决定这一条要不要立刻推给界面。
  ///
  /// 返回 false 表示被限频合并了：界面不需要重建，任务看板也不需要更新
  /// （性能卡 A4 以前只合并了前者，看板仍被逐章推送）。
  bool _emit(OfflineProgress p) {
    _progress = p;
    final now = _now();
    final go = shouldNotifyProgress(
      now: now,
      lastAt: _lastNotifyAt,
      phase: p.phase,
      lastPhase: _lastPhase,
      urgent: p.finished || p.error != null,
    );
    if (!go) return false;
    _lastNotifyAt = now;
    _lastPhase = p.phase;
    notifyListeners();
    return true;
  }

  /// 下载 [from]~[to] 章（含端点）。
  Future<File?> downloadRange(
    ShelfItem item, {
    required int from,
    required int to,
    bool audio = false,
    ExportFormat? exportFormat,
  }) => downloadChapters(
    item,
    indexes: [for (var i = from; i <= to; i++) i],
    audio: audio,
    exportFormat: exportFormat,
  );

  /// 缓存任意一组章节（目录里勾选的那些）。
  ///
  /// 默认**只下正文**：文字才是「离线能看」的必需品，音频体积大、
  /// 而且要用户先启用过听书才有意义，所以由 [audio] 显式打开。
  /// [indexes] 可以是任意顺序、任意跳选，重复项自动去掉。
  ///
  /// [exportIndexes] 是「下完导出哪些章」——分享单章时只需要那一章，
  /// 不能因为顺手下了整本就导出一整本。默认跟 [indexes] 一致。
  Future<File?> downloadChapters(
    ShelfItem item, {
    required List<int> indexes,
    bool audio = false,
    ExportFormat? exportFormat,
    List<int>? exportIndexes,
  }) {
    final run = _gate.then(
      (_) => _downloadChapters(
        item,
        indexes: indexes,
        audio: audio,
        exportFormat: exportFormat,
        exportIndexes: exportIndexes,
      ),
    );
    _gate = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return run;
  }

  Future<File?> _downloadChapters(
    ShelfItem item, {
    required List<int> indexes,
    bool audio = false,
    ExportFormat? exportFormat,
    List<int>? exportIndexes,
  }) async {
    // 先把运行态立起来再等 ensureToc：这期间用户点取消必须生效，
    // 不能等回来又用 `_cancelled = false` 把取消请求吞掉，也不能让
    // `running` 还是 false 时界面放行第二个下载入口。
    _running = true;
    _cancelled = false;
    _lastNotifyAt = null;
    _lastPhase = null;
    // 章节表可能是冷启动后还没从 toc/ 读回来，先补一次。
    try {
      item = await app.ensureToc(item);
    } catch (_) {
      _running = false;
      rethrow;
    }
    final total0 = item.chapters.length;
    final picks = <int>{
      for (final i in indexes)
        if (i >= 0 && i < total0) i,
    }.toList()..sort();
    if (picks.isEmpty) {
      _running = false;
      return null;
    }

    final drained = Completer<void>();
    final drainFuture = drained.future;
    _draining = drainFuture;
    final total = picks.length;
    var skipped = 0;
    var needsAuth = false;
    String? skipNote;
    // 本次真正失败的章下标（网络/写入失败，不含「已缓存跳过」和「权限跳过」）。
    // 下载跑完后交给界面做「重试失败章节」，只补这几章。
    final failed = <int>{};
    // 失败清单的有序快照：只在集合真的变了时重排一次。以前每次 emit 都
    // `toList()..sort()`，一章上千段音频就是上千次复制排序。
    var failedList = const <int>[];
    void noteFailed(int i) {
      failed.add(i);
      failedList = failed.toList()..sort();
    }

    final title = item.book.name;
    final id = item.book.id;
    // 任务看板上这本书的任务只在进度真的发布出去时才写，而且每个任务只
    // 登记一次（【性能卡 A4】以前每次 emit 都无条件 begin，内部再
    // notifyListeners：一万章已缓存时进度只推两次，看板却被推一万次）。
    var begun = false;
    void syncBoard(
      int n,
      String phase, {
      required bool finished,
      String? error,
    }) {
      final board = TaskBoard.instance;
      final tid = 'download:$id';
      final kind = audio ? '合成音频' : '下载';
      if (!finished) {
        final detail = '第 $n/$total 章 · $phase';
        final done = n - 1;
        if (!begun) {
          begun = true;
          board.begin(
            id: tid,
            title: title,
            kind: kind,
            detail: detail,
            done: done,
            total: total,
          );
        } else {
          // 看板只显示「第几章 · 什么阶段」，章内的音频段数不在上面。
          // 字段没变就不必再推一次。
          final cur = board.byId(tid);
          if (cur == null ||
              cur.finished ||
              cur.detail != detail ||
              cur.done != done) {
            board.update(id: tid, detail: detail, done: done, total: total);
          }
        }
        return;
      }
      if (!begun) {
        begun = true;
        board.begin(
          id: tid,
          title: title,
          kind: kind,
          detail: phase,
          done: n,
          total: total,
        );
      } else {
        board.update(id: tid, detail: phase, done: n, total: total);
      }
      board.finish(tid, error: error, cancelled: phase == '已取消');
      board.sweep();
      // 【v1.26.73】下载失败上报到运行时错误日志，AI 的 app_diagnostics
      // 才能看到「用户那次下载到底为什么失败」。
      if (error != null && error.isNotEmpty) {
        ErrorLog.instance.record(
          source: kind,
          message: '《$title》$phase 失败：$error',
        );
      }
    }

    // 「这一章已经下过了吗」在循环里逐章判断。原先每章一次 `hasCached`：
    // 先 exists 再 length，两次磁盘往返。七百章的书点「补缺」时会串成
    // 上千次 stat，开头那几秒全耗在这上面。
    //
    // 只在「挑的章够多」时才开跑前扫一次目录拿全量集合（一次 list + 按
    // 本前缀 stat）。挑的章很少（比如分享某一章）时，扫整本书反而比逐章
    // exists+length 更贵，那种情况仍走 hasCached。
    Set<int>? preScanCached;

    void emit(
      int n,
      String phase, {
      int done = 0,
      int segTotal = 0,
      bool finished = false,
      String? error,
    }) {
      final published = _emit(
        OfflineProgress(
          title: title,
          chapter: n,
          chapters: total,
          doneInChapter: done,
          totalInChapter: segTotal,
          phase: phase,
          finished: finished,
          error: error,
          skipped: skipped,
          skipNote: skipNote,
          needsAuth: needsAuth,
          failedIndexes: failedList,
        ),
      );
      // 被限频合并的这一批不碰任务看板。看板的字段（第几章、什么阶段）只会
      // 随发布的进度变化，而阶段切换、需要登录、取消、失败、结束总是立刻发布。
      if (published) syncBoard(n, phase, finished: finished, error: error);
    }

    try {
      emit(1, '准备中');
      if (_cancelled) {
        emit(_progress?.chapter ?? 0, '已取消', finished: true);
        return null;
      }
      preScanCached = (!audio && picks.length >= 32)
          ? await app.cachedIndexSet(item, only: picks)
          : null;
      final exportPicks = exportIndexes ?? picks;
      // 人人书库有批量正文端点（一次 50 章）：一千章的书逐章要一千次往返 +
      // 每次 300ms 串行间隔，走批量只要二十次。先把缺的章灌进缓存，下面
      // 主循环就会秒过它们（进度条照样往前走，只是跳过的是真已下载的章）。
      final prefetched =
          !audio &&
              item.book.sourceUrl == kRenrenBookSourceUrl &&
              RenrenApi.bookIdOf(item.book.bookUrl) > 0
          ? await _renrenPrefetch(item, picks, preScanCached, emit)
          : const <int>{};
      // 被「付费章没买 / 要登录」连续拦停时置位：这时不导出、也不写「完成」，
      // 否则后面那条 emit(total,'完成') 会把真正的原因盖掉。
      String? stopNote;
      // 单章被拒只跳过、继续下一章：一本 748 章的书里夹一两章没买的付费章，
      // 不该让后面 600 章全部放弃。只有**连续**多章都因权限被拒，
      // 才说明这个账号对整本都没权限，那时再停。
      //
      // 参考实现（SFNovel-ReaderProject downloads/engine/text.rs）也是
      // 「记录原因、跳过这一章、继续」，风控才是中止条件。
      var fatalStreak = 0;
      const fatalStreakLimit = 10;
      for (var k = 0; k < picks.length; k++) {
        if (_cancelled) break;
        final i = picks[k];
        final n = k + 1;

        // 已经下过的章不再重复下（分享补缺就靠这条）：
        // 只补真正缺的，其余秒过，进度条也不会假装在下载。
        final alreadyCached =
            prefetched.contains(i) ||
            (preScanCached != null
                ? preScanCached.contains(i)
                : (!audio && await app.hasCached(item, i)));
        if (!audio && alreadyCached) {
          emit(n, '已下载，跳过');
          continue;
        }

        List<String>? lines;
        // 每章最多试 3 次：一次网络抖动不该让整本书缺一章，
        // 也不该把整次下载打断（「下载全本一定要下完」）。
        //
        // 但「付费章没买 / 站点要登录」是**权限**问题，不是网络问题：
        // 重试一万次结果一样。这类错误这一章只发一次请求就跳过，
        // 不浪费在 3 次重试上。
        String? chapterFatal;
        for (var attempt = 0; attempt < 3; attempt++) {
          if (_cancelled) break;
          try {
            lines = await loadChapterLines(item, i);
            break;
          } catch (e) {
            lines = null;
            // 留第一张失败的原因：重复 3 次只会把同一句话再抛一遍，
            // 有价值的是「为什么」，不是「试了几次」。
            skipNote ??= e
                .toString()
                .replaceFirst('Exception: ', '')
                .replaceFirst('Bad state: ', '');
            if (e is ChapterAccessException && e.fatal) {
              chapterFatal = e.message;
              break;
            }
            if (attempt < 2) {
              await _sleep(Duration(milliseconds: 500 * (attempt + 1)));
            }
          }
        }

        if (chapterFatal != null) {
          skipped++;
          needsAuth = true;
          skipNote ??= chapterFatal;
          // 权限章不算「网络失败」：登录后重跑整本时已下的章秒过、只补缺的，
          // 不需要单独进「重试失败章节」清单。这里只记 fatalStreak。
          fatalStreak++;
          if (fatalStreak >= fatalStreakLimit) {
            // 连续十章同一个权限拒绝：这个账号对整本都没权限，
            // 后面的章节必然是同一个结果，不再空跑。
            skipped += picks.length - k - 1;
            stopNote = chapterFatal;
            emit(n, '需要登录', finished: true, error: chapterFatal);
            break;
          }
          emit(n, '跳过（无权限）');
          continue;
        }
        // 只有成功拿到正文才清零：权限拒绝往往连成片（一整卷都是付费章），
        // 中间夹几章免费的不该让这个判断失效。
        fatalStreak = 0;
        if (lines == null || lines.isEmpty) {
          skipped++;
          noteFailed(i);
          emit(n, '本章失败');
          continue;
        }
        if (_cancelled) break;

        if (audio) {
          final segments = chapterSpeechSegments(
            lines,
            title: i < item.chapters.length ? item.chapters[i].name : '',
          );
          if (segments.isNotEmpty) {
            emit(n, '缓存音频');
            try {
              await _warmAudio(
                segments,
                onProgress: (done, segTotal) {
                  if (_cancelled) return;
                  emit(n, '缓存音频', done: done, segTotal: segTotal);
                },
                cancelled: () => _cancelled,
              );
            } catch (_) {
              // 音频缓存失败不算这一章失败：正文已经下好了，
              // 下次真要听时会边听边合成。
            }
          }
        } else {
          emit(n, '下载正文');
        }
      }

      // 给这次真下到的章打上「手动下载」记号（v1.26.49）。只认磁盘上确实
      // 有文件的那些：跳过 / 失败的章不该被算成「刻意下的」。
      //
      // 取消时也补一次 —— 用户点了「下载全本、中途取消」，已经下好的那几十
      // 章确实是他要的，记成阅读缓存下次清理就被顺手删了。
      final cachedNow = await app.cachedIndexSet(item, only: picks);
      await app.markDownloaded(item, cachedNow);

      // 用户取消后不再导出或自动分享半截文件。否则点的是「取消」，系统却
      // 弹出分享面板，容易把缺章的版本发出去。
      if (_cancelled) {
        emit(_progress?.chapter ?? 0, '已取消', finished: true);
        return null;
      }

      // 被权限拦停时不导出：半本书静默导出去分享，比直接报错更坑。
      //
      // 但「单章跳过」是正常结局：只把拿到的那些章导出去，并在进度里
      // 留着「N 章失败已跳过 + 原因」——这正是用户要的「能下的先下下来」。
      if (exportFormat != null && stopNote == null) {
        emit(total, '导出 ${exportFormat.label}');
        final file = await app.exportChapters(
          item,
          exportPicks,
          format: exportFormat,
        );
        if (_cancelled) {
          emit(_progress?.chapter ?? total, '已取消', finished: true);
          return null;
        }
        emit(total, '完成', finished: true);
        return file;
      }

      // 被权限拦停时不再发「完成」：那一条会把「需要登录」盖成成功。
      // 单章跳过仍然算正常完成，原因留在 skipNote 里给界面显示。
      if (stopNote == null) {
        emit(total, '完成', finished: true);
      }
      return null;
    } catch (e) {
      if (_cancelled) {
        emit(_progress?.chapter ?? 0, '已取消', finished: true);
      } else {
        emit(_progress?.chapter ?? 1, '失败', finished: true, error: '$e');
      }
      return null;
    } finally {
      _running = false;
      if (identical(_draining, drainFuture)) _draining = null;
      drained.complete();
    }
  }

  /// 人人书库批量预取：一次请求取 50 章正文，直接写进章节缓存。
  ///
  /// 只处理「还没缓存」的章；批量接口失败就把这些章留给下面的逐章循环
  /// 兜底（慢一点，但不会漏章）。返回真正写成功的章节下标。
  Future<Set<int>> _renrenPrefetch(
    ShelfItem item,
    List<int> picks,
    Set<int>? preScanned,
    void Function(int n, String phase) emit,
  ) async {
    final bookId = RenrenApi.bookIdOf(item.book.bookUrl);
    if (bookId <= 0) return const <int>{};
    // chapterId -> 章节下标。章节地址里带的就是 chapter_id（会断档，不能用
    // 「下标 + 1」推）。
    final need = <int, int>{};
    for (final i in picks) {
      if (_cancelled) return const <int>{};
      if (i < 0 || i >= item.chapters.length) continue;
      final has = preScanned != null
          ? preScanned.contains(i)
          : await app.hasCached(item, i);
      if (has) continue;
      final cid = RenrenApi.chapterIdOf(item.chapters[i].url);
      if (cid > 0) need[cid] = i;
    }
    if (need.isEmpty) return const <int>{};
    final ids = need.keys.toList();
    final done = <int>{};
    for (var start = 0; start < ids.length; start += 50) {
      if (_cancelled) break;
      final end = start + 50 > ids.length ? ids.length : start + 50;
      final chunk = ids.sublist(start, end);
      try {
        final lines = await RenrenApi.instance.offlineChunks(bookId, chunk);
        for (final cid in chunk) {
          final idx = need[cid];
          final body = lines[cid];
          if (idx == null || body == null || body.isEmpty) continue;
          if (await app.writeCached(item, idx, body)) done.add(idx);
        }
        // 进度按「已落盘章数」往前走；没预取到的章后面逐章补。
        final shown = done.length >= picks.length
            ? picks.length
            : done.length + 1;
        emit(shown, '批量下载');
      } catch (_) {
        // 批量端点异常：这些章交给逐章循环，不在这里报错。
      }
    }
    return done;
  }

  /// 这本书已经下载了多少章（用于「已下载 x/y 章」和分享前的判断）
  Future<int> downloadedCount(ShelfItem item) async =>
      (await app.cachedIndexSet(item)).length;

  /// 只重试 [indexes] 里那些章（「重试失败章节」按钮）。
  ///
  /// 内部就是一次 [downloadChapters]，已缓存的章会自动秒过；只补真正缺的。
  /// 返回值与 [downloadChapters] 一致（导出文件，没有则为 null）。
  Future<File?> retryChapters(
    ShelfItem item, {
    required List<int> indexes,
    bool audio = false,
    ExportFormat? exportFormat,
    List<int>? exportIndexes,
  }) => downloadChapters(
    item,
    indexes: indexes,
    audio: audio,
    exportFormat: exportFormat,
    exportIndexes: exportIndexes,
  );

  /// 整本书：先下载全部正文，再导出 TXT（分享用，确保不是「只有缓存的几章」）
  Future<File?> downloadWholeBookForShare(ShelfItem item) async {
    final ready = await app.ensureToc(item);
    if (ready.chapters.isEmpty) return null;
    return downloadRange(
      ready,
      from: 0,
      to: ready.chapters.length - 1,
      exportFormat: ExportFormat.txt,
    );
  }

  /// 单章导出 TXT 并返回文件（不经过下载队列，阅读页分享用）
  Future<File> shareSingleChapter(ShelfItem item, int index) async {
    await loadChapterLines(item, index);
    return app.exportTxt(item, wholeBook: false, singleIndex: index);
  }
}
