/// 网络小说源检索 + 整本抓取（给 AI 助手的「第三种书」）。
///
/// 本 App 里其实有三类书，AI 以前只认识前两类：
///   1. **文献** —— lib/lit 的六个学术源（只认书名的英文书 / 论文）；
///   2. **电子书** —— Z-Library / Anna's（要登录、要过质询）；
///   3. **网络小说** —— `assets/sources.json` + `sources_extra.json` 里那几百个
///      书源，这是**中文网文的主战场**，也是用户真正想下「付费书」的地方。
///
/// 以前第三类**完全没接给 AI**：`search_books` 只往 LibGen/Gutenberg/arXiv 这些
/// 地方找，中文网文自然一本都搜不到，模型只能答「没找到」。用户看到的
/// 「搜不到，只能在线看」就是这么来的。
///
/// 【这一层做什么】
///  · [search]：把关键词同时打到**当前启用的全部书源**（几百个，按权重排序、
///    并发限流、单源超时不拖累整轮），把命中的书合并成一份候选；
///  · [downloadBook]：选定一本之后，**逐章抓正文 → 拼成本地 TXT → 走既有的
///    导入管线入库**。抓完就是一本离线可读的普通书，不依赖源站还在不在。
///
/// 【为什么不复用「在线书」那条路】
/// 在线书的章节地址是远端 URL，读一章要连一次源站；源站一挂、一改版、一上
/// 付费墙，书就废了。用户要的是「爬下来变成通用小说格式」，所以这里必须
/// **落成本地文件**，而不是在书架上挂一个指向源站的条目。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';
import '../../core/native.dart';
import '../../core/source_line.dart';
import '../../data/cover_store.dart' show CoverStore, looksLikeImage;
import '../../data/importer.dart' show looksLikeChapterTitle;
import '../../data/models.dart';
import '../../data/source_repo.dart';
import '../../data/task_board.dart';
import '../../main.dart' show app, sources;
import 'novel_fetch_work_cache.dart';
import 'novel_query.dart';
import 'shuqi_client.dart';

/// 一个可下载的网络小说候选（来自某个书源）。
class WebNovelHit {
  final String sourceName;
  final String sourceUrl;

  /// 书在源内的地址（详情页）。
  final String bookUrl;
  final String title;
  final String author;
  final String coverUrl;
  final String intro;
  final String lastChapter;

  const WebNovelHit({
    required this.sourceName,
    required this.sourceUrl,
    required this.bookUrl,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.intro = '',
    this.lastChapter = '',
  });

  /// 跨源唯一键（同一本书在不同源上算不同结果，下载时按这个反查）。
  String get key => 'web:$sourceUrl#$bookUrl';

  Map<String, dynamic> toJson() => {
    'key': key,
    'source': sourceName,
    'sourceUrl': sourceUrl,
    'bookUrl': bookUrl,
    'title': title,
    'author': author,
    'intro': intro,
    'lastChapter': lastChapter,
    'cover': coverUrl,
  };
}

/// 整本抓取的进度回调。
typedef FetchProgress = void Function({
  required int done,
  required int total,
  required String note,
});

/// 抓取结果。
class FetchedNovel {
  final String title;
  final String author;
  final int chapters;
  final int failed;
  final int bytes;
  final String path;

  /// 入库后的书架条目 id（`Book.id` = `书源|书址`）。界面据此能精确定位这本
  /// 刚下的书，不需要再拿书名去反查。
  final String? bookId;

  /// 工作目录里已落临时缓存的章数（含本次续传命中的章）。
  final int tempSaved;

  /// 真正写进正式章节缓存（`writeCached` 返回 true）的章数。
  final int formalSaved;

  /// 正式缓存写入失败的章数；大于 0 时工作目录会保留供下次恢复。
  final int saveFailed;

  const FetchedNovel({
    required this.title,
    required this.author,
    required this.chapters,
    required this.failed,
    required this.bytes,
    required this.path,
    this.bookId,
    this.tempSaved = 0,
    this.formalSaved = 0,
    this.saveFailed = 0,
  });
}

/// 一次搜索的结果。
///
/// [cached] 是「上一次搜过、索引里直接拿出来的条数」，[pending] 是「这一轮
/// 没轮到、留给后台继续扫的源数」。两个数字都要如实告诉用户和模型：
/// 前者说明这次为什么这么快，后者说明「还没搜完，别急着下结论」。
class NovelSearchResult {
  final List<WebNovelHit> hits;
  final int landed;
  final int failed;
  final int pending;
  final int cached;

  /// 后台这一轮要扫多少个源（0 = 没有后台任务，比如只搜单一源）。
  final int bgTotal;

  const NovelSearchResult({
    required this.hits,
    required this.landed,
    required this.failed,
    required this.pending,
    this.cached = 0,
    this.bgTotal = 0,
  });
}

/// 搜索索引里存的一个关键词条目。
class _KeywordIndex {
  _KeywordIndex({
    required this.at,
    Set<String>? scanned,
    List<WebNovelHit>? hits,
  }) : scanned = scanned ?? <String>{},
       hits = hits ?? <WebNovelHit>[];
  int at;
  final Set<String> scanned; // 已经扫过的书源 url（断点续扫用）
  final List<WebNovelHit> hits;

  Map<String, dynamic> toJson() => {
    'at': at,
    'scanned': scanned.toList(),
    'hits': [for (final h in hits) h.toJson()],
  };

  factory _KeywordIndex.fromJson(Map<String, dynamic> j) => _KeywordIndex(
    at: (j['at'] as num?)?.toInt() ?? 0,
    scanned: {
      for (final s in (j['scanned'] as List? ?? const []))
        if (s != null) s.toString(),
    },
    hits: [
      for (final h in (j['hits'] as List? ?? const []))
        if (h is Map) hitFromJson(Map<String, dynamic>.from(h)),
    ],
  );
}

WebNovelHit hitFromJson(Map<String, dynamic> j) => WebNovelHit(
  sourceName: j['source']?.toString() ?? '',
  sourceUrl: j['sourceUrl']?.toString() ?? '',
  bookUrl: j['bookUrl']?.toString() ?? '',
  title: j['title']?.toString() ?? '',
  author: j['author']?.toString() ?? '',
  coverUrl: j['cover']?.toString() ?? '',
  intro: j['intro']?.toString() ?? '',
  lastChapter: j['lastChapter']?.toString() ?? '',
);

/// 网络小说搜索服务（单例）。
///
/// 【两段式】2460 个源不可能在模型的一次调用里跑完：单源 1.5~3 秒、6 并发，
/// 20 秒只够跑 40~80 个。以前的做法是到点全掐，排在队列后面的源永远轮不到，
/// 冷门书因此「搜不到」。
///
/// 现在拆成两段：
///   · **第一段**（前台，20 秒）：只跑权重最高的 [headSources] 个源，先把
///     能确定的结果交出去，模型立刻能回话；
///   · **第二段**（后台，最长 10 分钟）：把剩下的源扫完，进一个就 notify 一次，
///     界面能看到「已扫 1200/2460，新增 5 条」。命中写进本地索引，
///     下次搜同一个关键词直接秒出。
///
/// 索引按关键词存，一条记三样：上次扫到哪（`scanned`，断点续扫用）、
/// 命中了哪些书（`hits`）、什么时候扫的（`at`）。
/// 一轮后台扫描的**归档快照**。
///
/// 【v1.26.89】用户实测：`search_novels` 刚返回 `pending=12`，紧接着调
/// `novel_scan_status` 却说「这个对话里没有后台扫描任务」。原因是状态只存在
/// 那一组 `_bg*` 界面字段里：对话页发下一句时会 `clearScanUi()` 把它们抹掉，
/// 「所有源都扫过」的分支也会抹掉 —— 于是「扫过什么、扫到哪、为什么停」
/// 这些**事实**跟着界面的清屏一起没了。
///
/// 现在按会话留一份不可变的快照：界面清屏不动它，工具读它。
class ScanSnapshot {
  const ScanSnapshot({
    required this.keyword,
    required this.sessionId,
    required this.running,
    required this.done,
    required this.total,
    required this.scanned,
    required this.added,
    required this.stopReason,
    required this.startedAt,
    required this.finishedAt,
  });

  final String keyword;
  final String sessionId;
  final bool running;
  final bool done;
  final int total;
  final int scanned;
  final int added;
  final String stopReason;
  final int startedAt;
  final int finishedAt;

  int get pending => total > scanned ? total - scanned : 0;

  String get stateLabel => running ? '正在扫' : (done ? '已结束' : '待开始');

  Map<String, dynamic> toJson() => {
    'keyword': keyword,
    'session_id': sessionId,
    'running': running,
    'done': done,
    'total': total,
    'scanned': scanned,
    'added': added,
    'pending': pending,
    'stop_reason': stopReason,
    'started_at': startedAt,
    'finished_at': finishedAt,
  };
}

/// 网文搜索结果书名归一化热路径的静态正则（每条结果都会调用）。
final RegExp _kNormRe = RegExp(r'[\s《》〈〉·・_\-—–（）()\[\]【】]');

class WebNovelService extends ChangeNotifier {
  WebNovelService._();
  static final WebNovelService instance = WebNovelService._();

  final Map<String, WebNovelHit> _registry = {};

  // ---------------- 后台续跑状态（界面直接监听这几个 getter） ----------------
  String _bgKeyword = '';
  int _bgTotal = 0;
  int _bgScanned = 0;
  int _bgAdded = 0;
  bool _bgRunning = false;
  bool _bgDone = false;
  int _bgStartedAt = 0;
  int _bgFinishedAt = 0;

  /// 【v1.26.27】这一轮后台扫描是**哪个会话**发起的。
  ///
  /// 扫描状态是单例上的全局字段，但界面卡片只应该出现在「发起它的那个对话」里。
  /// 以前没有归属，`_NovelScanTile` 在每个对话都渲染 —— 用户切到别的书、别的
  /// 项目，照样看到一条「全源扫描已结束」的残留卡片。空串 = 无归属（老数据）。
  String _bgSessionId = '';

  /// 【v1.26.29】这一轮后台扫描为什么停的：''=没停、'user'=用户手动、
  /// 'auto'=已经够多了自主收工、'budget'=到时间预算、'done'=源都扫完了。
  ///
  /// 用户要求「AI 能自主判断任务的进行，不要已经完成了还让后台持续扫源」：
  /// 一旦后台新命中数到了阈值（说明已经够用户挑了），就主动停，而不是把
  /// 剩下两千个源全跑一遍空耗电量。停下来的原因要如实告诉界面。
  String _bgStopReason = '';

  /// 【v1.26.29】后台扫描的「够用就停」阈值：后台新增命中达到这个数就自主
  /// 收工。默认 24（探索页一屏的量，足够用户挑了）。0 或负数 = 关闭自动停。
  final int _bgAutoStopAt = 24;

  /// 后台正在为哪个关键词扫源（空串 = 没在扫）。
  String get scanKeyword => _bgKeyword;

  /// 【v1.26.89】按会话归档的扫描快照（界面清屏不影响它）。
  ///
  /// 只保留最近 8 个会话，够用户来回切着问「刚才那个扫完了吗」。
  final Map<String, ScanSnapshot> _scanArchive = {};

  /// 归档一份当前进度。每次状态变化（开扫 / 节流 tick / 收工）调一次。
  void _captureScan() {
    if (_bgKeyword.isEmpty) return;
    final key = _bgSessionId;
    _scanArchive[key] = ScanSnapshot(
      keyword: _bgKeyword,
      sessionId: _bgSessionId,
      running: _bgRunning,
      done: _bgDone,
      total: _bgTotal,
      scanned: _bgScanned,
      added: _bgAdded,
      stopReason: _bgStopReason,
      startedAt: _bgStartedAt,
      finishedAt: _bgFinishedAt,
    );
    if (_scanArchive.length > 8) {
      final oldest = _scanArchive.keys.first;
      if (oldest != key) _scanArchive.remove(oldest);
    }
  }

  /// 某个会话最近一轮扫描的事实（没有就 null）。
  ///
  /// `novel_scan_status` 读这个，而不是读 `_bg*` 那组会被清屏抹掉的界面字段。
  ScanSnapshot? scanFor(String? sessionId) {
    final k = sessionId ?? '';
    final hit = _scanArchive[k];
    if (hit != null) return hit;
    // 老数据没有归属（空 key）时，兜底给最近一轮 —— 宁可多报一个，
    // 也别让用户问「搜完了吗」时得到「你没有任务」。
    return _scanArchive[''];
  }

  /// 最新一轮扫描（不分会话），设置页 / 诊断用。
  ScanSnapshot? get latestScan {
    ScanSnapshot? last;
    for (final s in _scanArchive.values) {
      if (last == null || s.startedAt >= last.startedAt) last = s;
    }
    return last;
  }

  /// 这一轮为什么停的（见 [_bgStopReason]）。
  String get scanStopReason => _bgStopReason;

  /// 是不是「已经够多、自主收工」停的（界面据此说一句「已找到足够多的书」）。
  bool get scanStoppedEnough => _bgStopReason == 'auto';
  int get scanTotal => _bgTotal;
  int get scanScanned => _bgScanned;

  /// 发起这一轮扫描的会话 id（空串 = 无归属）。
  String get scanSessionId => _bgSessionId;

  /// 这一轮扫描是不是「[viewerSessionId] 这个会话发起的」。
  ///
  /// 界面进度卡与 `novel_scan_status` 工具都按它过滤：不是自己发起的，
  /// 一概不显示 / 不汇报。没有归属（老状态、或 `search` 没带 sessionId）
  /// 时保守判否 —— 宁可少显示，也不把任务卡串到无关对话里。
  bool scanBelongsTo(String? viewerSessionId) {
    if (_bgKeyword.isEmpty) return false;
    if (_bgSessionId.isEmpty) return false;
    return _bgSessionId == viewerSessionId;
  }

  /// 用户点「停止」：立刻掐掉后台续扫。
  ///
  /// 【v1.26.29】用户要求「所有后台任务都要有用户手动停止的按钮」。这里置
  /// 取消标志 + 让正在跑的那个 loop 下一轮就退（`_scanRest` 的 `stop` 回调
  /// 每处理一个源问一次）。已经扫出来的候选全留着，下次搜同一个词直接秒出。
  void stopScan({String reason = 'user'}) {
    if (!_bgRunning) return;
    _bgStopReason = reason;
    _bgCancel = true;
  }

  /// 内部取消标志。`_scanRest` 每处理一个源读一次。
  bool _bgCancel = false;

  /// 【v1.26.31】正在进行的「AI 抓整本」可被用户打断。
  ///
  /// 用户要求「所有后台任务都要有停止按钮」。下载 / 合成音频走 `offline`、
  /// 扫描走 `stopScan`，唯独「抓取整本」以前没有中断入口 —— 面板上连按钮
  /// 都不给。这里按 `fetch:<hitKey>` 记一个取消标志，worker 每章检查一次；
  /// 停下时保留已抓好的分章缓存（断点续传），并把看板那条标成「已停止」。
  final Set<String> _fetchCancelled = <String>{};

  /// 停止某个「抓取」任务（taskId 形如 `fetch:<hitKey>`）。
  void cancelFetch(String taskId) {
    if (taskId.startsWith('fetch:')) _fetchCancelled.add(taskId);
  }

  @visibleForTesting
  void debugSeedScan({
    required String keyword,
    required String sessionId,
    bool running = false,
    bool done = false,
    int total = 0,
    int scanned = 0,
    int added = 0,
    String stopReason = '',
  }) {
    _bgKeyword = keyword;
    _bgSessionId = sessionId;
    _bgRunning = running;
    _bgDone = done;
    _bgTotal = total;
    _bgScanned = scanned;
    _bgAdded = added;
    _bgStopReason = stopReason;
    _bgFinishedAt = done ? DateTime.now().millisecondsSinceEpoch : 0;
    _captureScan();
  }

  /// 清掉后台扫描那一组界面状态（换会话 / 新提问时让旧卡彻底消失）。
  ///
  /// 【v1.26.29】用户要求「全源扫描已结束后，在一个会话内发起下一次提问就
  /// 不要再出现了」：对话页在发起新一轮提问时调它，把上一轮残留的「已结束」
  /// 卡彻底抹掉。只清显示态，不动索引里的命中（那些还要用来秒出）。
  void clearScanUi({String? sessionId}) {
    // 只清属于指定会话的（null = 无条件清）
    if (sessionId != null &&
        _bgSessionId.isNotEmpty &&
        _bgSessionId != sessionId) {
      return;
    }
    _bgKeyword = '';
    _bgSessionId = '';
    _bgRunning = false;
    _bgDone = false;
    _bgTotal = 0;
    _bgScanned = 0;
    _bgAdded = 0;
    _bgStartedAt = 0;
    _bgFinishedAt = 0;
    _bgStopReason = '';
    _bgCancel = false;
    notifyListeners();
  }

  /// 后台这一轮**新增**了几条第一段没找到的候选。
  int get scanAdded => _bgAdded;
  bool get scanning => _bgRunning;
  bool get scanFinished => _bgDone && _bgKeyword.isNotEmpty;
  int get scanStartedAt => _bgStartedAt;
  int get scanFinishedAt => _bgFinishedAt;

  /// 当前后台关键词搜到的全部候选（含第一段的）。界面「查看」用。
  List<WebNovelHit> get scanHits =>
      _index[_bgKeyword]?.hits ?? const <WebNovelHit>[];

  // ---------------- 索引 ----------------
  final Map<String, _KeywordIndex> _index = {};
  bool _indexLoaded = false;
  Future<void>? _indexLoading;
  Timer? _saveTimer;
  static const int _maxKeywords = 30;

  File? _indexFile;

  Future<File> _file() async {
    final f = _indexFile;
    if (f != null) return f;
    final dir = Directory('${await Native.filesDir()}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    return _indexFile = File('${dir.path}/novel_index.json');
  }

  /// 确保索引只加载一次；并发调用共享同一个 Future。
  ///
  /// 旧实现先置 `_indexLoaded = true` 再 await 读文件，第二个调用会直接返回，
  /// 在索引还没读进来时拿空 `_index` 去搜索/保存（甚至把旧索引覆盖掉）。
  Future<void> _loadIndex() {
    if (_indexLoaded) return Future<void>.value();
    return _indexLoading ??= _loadIndexOnce();
  }

  Future<void> _loadIndexOnce() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      final kw = j['keywords'];
      if (kw is! Map) return;
      for (final e in kw.entries) {
        final v = e.value;
        if (v is Map) {
          _index[e.key.toString()] = _KeywordIndex.fromJson(
            Map<String, dynamic>.from(v),
          );
        }
      }
      for (final ix in _index.values) {
        for (final h in ix.hits) {
          _registry.putIfAbsent(h.key, () => h);
        }
      }
    } catch (_) {
      // 索引坏了不影响搜索，只是少了一次「秒出」。
    } finally {
      _indexLoaded = true;
    }
  }

  /// 防抖落盘：后台每命中一条就写一次会把磁盘打满。
  void _scheduleSave() {
    if (_saveTimer?.isActive ?? false) return;
    _saveTimer = Timer(const Duration(milliseconds: 1200), () {
      unawaited(_saveNow());
    });
  }

  Future<void> _saveNow() async {
    try {
      // 必须先等索引读进来，否则加载期间的一次定时保存会拿半份/空索引
      // 覆盖掉磁盘上的完整索引。
      await _loadIndex();
      final f = await _file();
      // 只留最近 30 个关键词：每个条目装着几千个源地址，全留着文件会长到几 MB。
      final keys = _index.keys.toList()
        ..sort((a, b) => _index[b]!.at.compareTo(_index[a]!.at));
      final trimmed = keys.take(_maxKeywords).toList();
      final payload = {
        'version': 1,
        'keywords': {for (final k in trimmed) k: _index[k]!.toJson()},
      };
      // 串行 + 唯一临时文件 + 原子改名，避免两次保存互相覆盖或写截断。
      await atomicWriteString(f, jsonEncode(payload));
    } catch (_) {}
  }

  _KeywordIndex _indexFor(String kw) {
    final ix = _index.putIfAbsent(
      kw,
      () => _KeywordIndex(at: DateTime.now().millisecondsSinceEpoch),
    );
    // 【v1.26.34】内存里也裁一下：`_saveNow` 只裁落盘的那份，运行期的
    // `_index` 以前无界增长 —— 每次新关键词都留一份（每个装着几千个源地址 +
    // 命中），搜得多了常驻内存会一直涨。这里保留 [maxKeywords] 的 2 倍余量，
    // 超了丢最久没碰过的（按 `at`）。丢掉只是下次搜同一个词要重扫，无副作用。
    if (_index.length > _maxKeywords * 2) {
      final keys = _index.keys.toList()
        ..sort((a, b) => _index[b]!.at.compareTo(_index[a]!.at));
      for (final k in keys.skip(_maxKeywords * 2)) {
        if (k != kw) _index.remove(k);
      }
    }
    return ix;
  }

  WebNovelHit? hitByKey(String key) {
    final hit = _registry[key];
    if (hit != null) return hit;
    // 重启后 registry 是空的，但索引里还在：按 key 反查一遍，
    // 否则用户点历史会话里的旧候选会被告知「已过期」。
    for (final ix in _index.values) {
      for (final h in ix.hits) {
        if (h.key == key) return _registry[key] = h;
      }
    }
    return null;
  }

  /// 【v1.26.31】登记一条命中（UI 从卡片字段重建后回填，避免「重启/换会话
  /// 后点卡片就说过期」）。登记后 `downloadBook(key)` 才查得到它。
  ///
  /// 【v1.26.34】加一个软上限：`_registry` 以前只增不减（每次搜索 / 后台扫描
  /// 命中都往里塞），长时间用能攒上千条。改为**插入顺序 FIFO**：重新登记会
  /// 把它挪到队尾（刷新「新鲜度」），超过 [maxRegistry] 就丢队首最旧的。
  /// 一定保留刚登记的那条，不会出现「刚搜到、立刻点却说已过期」。
  /// 索引（`_index`）才是重启后还能反查的持久来源，这里丢的只是内存里的热缓存。
  static const int maxRegistry = 2000;
  void register(WebNovelHit hit) {
    _registry.remove(hit.key);
    _registry[hit.key] = hit;
    while (_registry.length > maxRegistry) {
      _registry.remove(_registry.keys.first);
    }
  }

  /// 两段式搜索。
  ///
  /// 第一段只跑权重最高的 [headSources] 个源（[budget] 内必返回），把确定的
  /// 结果和「还有多少源没扫」一起交出去，模型立刻能回话；剩下的源由
  /// [_startBackground] 在后台继续扫，进来一条 notify 一次。
  Future<NovelSearchResult> search(
    String keyword, {
    int limitPerSource = 3,
    Duration budget = const Duration(seconds: 20),
    String? onlySourceUrl,
    int headSources = 60,
    bool background = true,
    String? sessionId,
    bool includeDisabled = false,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const NovelSearchResult(
        hits: [],
        landed: 0,
        failed: 0,
        pending: 0,
      );
    }
    await _loadIndex();
    final idx = _indexFor(kw);

    final out = <WebNovelHit>[];
    final seen = <String>{};
    void take(WebNovelHit h) {
      if (!seen.add('${_norm(h.title)}|${_norm(h.author)}')) return;
      out.add(h);
    }

    // ① 索引先摆上：上次搜过（含后台扫出来的）的结果直接给，
    //    常见书名这一次几乎是毫秒级。索引不是"真相来源"，第一段仍会重跑，
    //    源站下架了的结果会被后面的排序压下去，但也可能留在列表里 ——
    //    这是有意的：能点、能试，比"明明搜到过却搜不到了"强。
    for (final h in idx.hits) {
      take(h);
      _registry[h.key] = h;
    }
    final cached = out.length;

    // ② 第一段：只打头部源，到点必返回。
    final head = await _collect(
      kw,
      limitPerSource: limitPerSource,
      budget: budget,
      onlySourceUrl: onlySourceUrl,
      maxSources: onlySourceUrl == null ? headSources : 0,
      includeDisabled: includeDisabled,
    );
    for (final h in head.hits) {
      take(h);
      _registry[h.key] = h;
    }
    idx.scanned.addAll(head.scanned);

    // 【v1.26.32】相关性排序，与文献搜索（BookSearchService.rankByRelevance）
    // 统一口径。以前这里是 `out.sort((a,b) => _score(b).compareTo(_score(a)))`
    // —— Dart 的 `List.sort` **不稳定**，同分条目的相对顺序在每个源回来的
    // 顺序略有不同时会乱跳（同一本书这次第一、下次第七），用户会以为搜索
    // 结果在随机洗牌。现在改成「评分 → 用 index 兜底」，同分严格保持到达顺序。
    sortHitsByRelevance(out, kw);

    // ③ 剩余源交给后台。只搜单一源时没有"剩余"可言，不启动。
    var bgTotal = 0;
    if (background && onlySourceUrl == null) {
      final rest = <String>{for (final s in sources.enabled) s.url}
        ..removeAll(idx.scanned);
      bgTotal = rest.length;
      if (rest.isEmpty) {
        // 所有源都已扫过（索引命中）——没有后台任务可言。别写一条「已结束」
        // 的卡出来：用户看到「全源扫描已结束」会以为有什么在跑。
        // 只在这个关键词真的一条都没搜到、且确实没有后台时，才提示。
        _bgKeyword = '';
        _bgSessionId = '';
        _bgDone = false;
        _bgRunning = false;
        _bgTotal = 0;
        _bgScanned = 0;
        _bgAdded = 0;
        _bgStopReason = '';
        notifyListeners();
      } else {
        _startBackground(kw, limitPerSource, sessionId: sessionId);
      }
    }

    return NovelSearchResult(
      hits: out,
      landed: head.landed,
      failed: head.failed,
      pending: bgTotal,
      cached: cached,
      bgTotal: bgTotal,
    );
  }

  /// 跑一段源，到 [budget] 就带着已到的结果返回。
  ///
  /// 每个源**无论有没有结果**都恰好上报一次（空结果也发事件）。所以「跑了
  /// 多少源」只能按事件数算，不能拿 landed（= 有命中的源）去减 —— 一本冷门
  /// 书在几百个源里都没命中时，landed 会一直是 0，界面就会谎报「还有几百个
  /// 源没跑完」，看起来像卡死。
  Future<
    ({List<WebNovelHit> hits, int landed, int failed, Set<String> scanned})
  >
  _collect(
    String kw, {
    required int limitPerSource,
    required Duration budget,
    String? onlySourceUrl,
    int maxSources = 0,
    int concurrency = 6,
    bool includeDisabled = false,
  }) async {
    final out = <WebNovelHit>[];
    final seenTitle = <String>{};
    final scanned = <String>{};
    var landed = 0;
    var failed = 0;
    var done = false;

    final completer = Completer<void>();
    late final StreamSubscription<SourceSearchResult> sub;
    Timer? deadline;

    void finish() {
      if (done) return;
      done = true;
      deadline?.cancel();
      deadline = null;
      if (!completer.isCompleted) completer.complete();
    }

    sub = sources
        .search(
          kw,
          onlySource: onlySourceUrl,
          maxSources: maxSources,
          concurrency: concurrency,
          includeDisabled: includeDisabled,
        )
        .listen(
          (r) {
            if (done) return;
            final url = r.source?.url;
            if (url != null) scanned.add(url);
            if (r.failed) {
              failed++;
              return;
            }
            if (r.books.isEmpty) return;
            landed++;
            var taken = 0;
            for (final b in r.books) {
              if (taken >= limitPerSource) break;
              final name = b.name.trim();
              if (name.isEmpty) continue;
              // 同一本书在镜像站群上会重复出现：按「书名 + 作者」去重，
              // 保留先到的那条（排序按权重，先到的通常是主站）。
              if (!seenTitle.add('${_norm(name)}|${_norm(b.author)}')) {
                continue;
              }
              final src = r.source!;
              out.add(
                WebNovelHit(
                  sourceName: src.name,
                  sourceUrl: src.url,
                  bookUrl: b.bookUrl,
                  title: name,
                  author: b.author,
                  coverUrl: b.coverUrl,
                  intro: b.intro,
                  lastChapter: b.lastChapter,
                ),
              );
              taken++;
            }
          },
          onError: (_) {
            if (done) return;
            failed++;
          },
          onDone: finish,
          cancelOnError: false,
        );

    // 源提前扫完时，旧实现留下的 Future.delayed 到点还会继续持有 sub/闭包；
    // 改成可取消的 Timer，finish 时一并取消。
    if (!done) {
      deadline = Timer(budget, () async {
        try {
          await sub.cancel();
        } catch (_) {}
        finish();
      });
    }

    await completer.future;
    return (hits: out, landed: landed, failed: failed, scanned: scanned);
  }

  /// 启动后台续扫。已经为同一个关键词在扫时不重开。
  void _startBackground(String kw, int limitPerSource, {String? sessionId}) {
    if (_bgRunning && _bgKeyword == kw) return;
    _bgKeyword = kw;
    // 【v1.26.27】记住发起会话：这条进度卡只在该对话里显示，不串到别处。
    _bgSessionId = sessionId ?? '';
    _bgRunning = true;
    _bgDone = false;
    _bgAdded = 0;
    _bgScanned = 0;
    _bgStartedAt = DateTime.now().millisecondsSinceEpoch;
    _bgFinishedAt = 0;
    _bgTotal = 0;
    _bgStopReason = '';
    _bgCancel = false; // 【v1.26.29】新一轮清掉上一轮的取消标志
    _captureScan(); // 【v1.26.89】开扫就归档：界面清屏也不丢
    notifyListeners();
    unawaited(_runBackground(kw, limitPerSource));
  }

  /// 后台把剩余源扫完（最长 10 分钟，到点停下，下次从断点续）。
  Future<void> _runBackground(String kw, int limitPerSource) =>
      _scanRest(kw, limitPerSource, visible: true);

  /// 静默补扫一个关键词的剩余源，返回新增候选数。
  ///
  /// 和搜索第二段共用 [_scanRest]，唯一的区别是 `visible: false`：不碰
  /// `_bg*` 那组界面状态。夜间预热可能在用户正搜别的书时跑起来，进度条
  /// 不能被它顶掉。
  Future<int> warmKeyword(
    String kw, {
    int limitPerSource = 2,
    Duration budget = const Duration(minutes: 4),
    bool Function()? stop,
  }) =>
      _scanRest(kw, limitPerSource, visible: false, budget: budget, stop: stop);

  /// 从断点续扫一个关键词剩下的源。
  ///
  /// [visible] 决定要不要更新界面那组 `_bg*` 状态；[budget] 是这一轮的硬
  /// 预算，到点就停（已扫的源记在索引里，下次接着来）；[stop] 每处理一个
  /// 源问一次，返回 true 就立刻收工——App 退到后台、天亮、用户关掉开关，
  /// 都靠它打断。
  Future<int> _scanRest(
    String kw,
    int limitPerSource, {
    required bool visible,
    Duration budget = const Duration(minutes: 10),
    bool Function()? stop,
  }) async {
    await _loadIndex();
    // 同一个词已经有一条可见的第二段在跑时，别再开一条抢同样的源。
    if (!visible && _bgRunning && _bgKeyword == kw) return 0;

    final idx = _indexFor(kw);
    final all = <String>{for (final s in sources.enabled) s.url};
    final rest = all.difference(idx.scanned);
    if (visible) {
      _bgTotal = rest.length;
      notifyListeners();
      // 【v1.26.30】开扫就登记：任务面板里立刻能看到「正在扫全部书源」，
      // 而不是等第一个源回来才出现（两千个源的第一轮往往要好几秒）。
      TaskBoard.instance.begin(
        id: 'scan:all',
        title: '全源扫描 · $kw',
        kind: '扫描',
        detail: '正在准备源列表…（${rest.length} 个源待扫）',
        done: 0,
        total: rest.length,
      );
    }
    if (rest.isEmpty) {
      if (visible) _finishBackground(kw, 0, 0);
      return 0;
    }

    final seen = <String>{
      for (final h in idx.hits) '${_norm(h.title)}|${_norm(h.author)}',
    };
    var scanned = 0;
    var added = 0;
    var done = false;
    var lastNotify = DateTime.now();
    // 【v1.26.29】怎么结束的。'budget' 到点 / 'user' 用户停 / 'auto' 够多了
    // 自主收工 / 'done' 源扫完了。收尾时写进 `_bgStopReason` 给界面交代。
    var endReason = 'done';

    final completer = Completer<void>();
    late final StreamSubscription<SourceSearchResult> sub;

    void finish() {
      if (done) return;
      done = true;
      if (!completer.isCompleted) completer.complete();
    }

    /// 收工。先记下原因，取消订阅，放行 await。
    void finishWith(String reason) {
      if (done) return;
      endReason = reason;
      unawaited(sub.cancel());
      finish();
    }

    void tick() {
      if (!visible) return; // 静默预热不改界面状态
      if (_bgKeyword != kw) return;
      _bgScanned = scanned;
      _bgAdded = added;
      _captureScan();
      notifyListeners();
      // 【v1.26.30】顺手把进度推给任务看板（设置页「下载任务」里能看见
      // 「正在扫全部书源 40/2100」）。看板内部自己节流，这里不用管频率。
      TaskBoard.instance.begin(
        id: 'scan:all',
        title: '全源扫描 · $kw',
        kind: '扫描',
        detail: added > 0
            ? '已扫 $scanned/${rest.length} 个源 · 新增 $added 条'
            : '已扫 $scanned/${rest.length} 个源',
        done: scanned,
        total: rest.length,
      );
    }

    // 2460 源 × 平均 2 秒 / 10 并发 ≈ 8 分钟，给到 10 分钟。到点停下不是
    // 失败：已扫的源记在 `scanned` 里，下次搜同一个词从断点继续。
    final deadline = Timer(budget, () => finishWith('budget'));

    sub = sources
        .search(kw, maxSources: 0, skipUrls: {...idx.scanned}, concurrency: 10)
        .listen(
          (r) {
            if (done) return;
            if (stop?.call() ?? false) {
              finishWith('user');
              return;
            }
            // 【v1.26.29】用户手动停止。
            if (visible && _bgCancel) {
              finishWith('user');
              return;
            }
            scanned++;
            final url = r.source?.url;
            if (url != null) idx.scanned.add(url);
            if (!r.failed && r.books.isNotEmpty) {
              var taken = 0;
              for (final b in r.books) {
                if (taken >= limitPerSource) break;
                final name = b.name.trim();
                if (name.isEmpty) continue;
                if (!seen.add('${_norm(name)}|${_norm(b.author)}')) continue;
                final src = r.source!;
                final h = WebNovelHit(
                  sourceName: src.name,
                  sourceUrl: src.url,
                  bookUrl: b.bookUrl,
                  title: name,
                  author: b.author,
                  coverUrl: b.coverUrl,
                  intro: b.intro,
                  lastChapter: b.lastChapter,
                );
                idx.hits.add(h);
                _registry[h.key] = h;
                added++;
                taken++;
              }
              idx.at = DateTime.now().millisecondsSinceEpoch;
            }
            // 通知要节流：2460 个源逐条 notify 会把整页重建两千次。
            final due =
                DateTime.now().difference(lastNotify) >
                const Duration(seconds: 2);
            if ((added > 0 && due) || scanned % 30 == 0) {
              lastNotify = DateTime.now();
              tick();
            }
            // 【v1.26.29】AI 自主判断：后台已经捞到足够多的候选（够用户挑了），
            // 就不再空跑剩下两千个源白耗电。命中阈值后立刻收工。
            if (visible && _bgAutoStopAt > 0 && added >= _bgAutoStopAt) {
              finishWith('auto');
            }
          },
          onError: (_) {
            if (done) return;
            scanned++;
          },
          onDone: finish,
          cancelOnError: false,
        );

    await completer.future;
    deadline.cancel();
    if (visible) {
      _finishBackground(kw, scanned, added, endReason);
    } else {
      _scheduleSave();
    }
    return added;
  }

  /// 一个关键词值不值得预热。
  ///
  /// 三个条件：扫过至少一部分（`scanned > 0`，否则等于从头扫一遍全源）、
  /// 还没扫满（`scanned < total`）、而且是最近两周搜过的。提成静态纯函数
  /// 是为了能直接测——真跑一遍两千个源太贵。
  static bool worthWarming({
    required int scanned,
    required int total,
    required int atMs,
    required int nowMs,
    int maxAgeDays = 14,
  }) {
    if (total <= 0 || scanned <= 0 || scanned >= total) return false;
    return nowMs - atMs <= maxAgeDays * Duration.millisecondsPerDay;
  }

  /// 还没扫完的关键词，最近搜的在前（夜间预热按这个顺序补）。
  Future<List<String>> backlogKeywords({int maxAgeDays = 14}) async {
    await _loadIndex();
    final total = sources.enabled.length;
    if (total == 0) return const [];
    final now = DateTime.now().millisecondsSinceEpoch;
    final keys = _index.keys.toList()
      ..sort((a, b) => _index[b]!.at.compareTo(_index[a]!.at));
    final out = <String>[];
    for (final k in keys) {
      final ix = _index[k]!;
      if (!worthWarming(
        scanned: ix.scanned.length,
        total: total,
        atMs: ix.at,
        nowMs: now,
        maxAgeDays: maxAgeDays,
      )) {
        continue;
      }
      out.add(k);
    }
    return out;
  }

  /// 某个关键词还剩多少源没扫（设置页显示进度用）。
  Future<({int done, int total})> progressOf(String kw) async {
    await _loadIndex();
    final total = sources.enabled.length;
    final done = _index[kw]?.scanned.length ?? 0;
    return (done: done > total ? total : done, total: total);
  }

  void _finishBackground(
    String kw,
    int scanned,
    int added, [
    String reason = 'done',
  ]) {
    _scheduleSave();
    // 【v1.26.30】任务看板：扫描结束就把这条摘掉（失败也摘，原因写进 error）。
    const tid = 'scan:all';
    final board = TaskBoard.instance;
    if (board.byId(tid) != null) {
      board.update(id: tid, detail: reasonTextOf(reason), done: scanned);
      board.finish(tid, cancelled: reason == 'user');
      board.sweep();
    }
    if (_bgKeyword != kw) return; // 已经被下一个关键词接管，别覆盖新状态
    _bgScanned = scanned;
    _bgAdded = added;
    _bgRunning = false;
    _bgDone = true;
    _bgStopReason = reason;
    _bgCancel = false;
    _bgFinishedAt = DateTime.now().millisecondsSinceEpoch;
    _captureScan();
    notifyListeners();
  }

  /// 收工原因 → 给人看的一句话（任务看板上显示）。
  static String reasonTextOf(String reason) => switch (reason) {
    'user' => '已手动停止',
    'auto' => '候选够多了，自主收工',
    'budget' => '到时间上限，先收工',
    _ => '全部源已扫完',
  };

  /// 按与 [keyword] 的相关性**就地**排序（稳定：同分保持原有到达顺序）。
  ///
  /// 公开静态方法是为了能单测打分口径，不必真去联网跑几千个源。
  ///
  /// 【v1.26.32】口径对齐文献搜索，并修一个真问题：
  ///   1. 补上「前缀命中」档。以前「三体」搜出来，「三体」（完全一致）、
  ///      「三体全集」（前缀）、「我的三体笔记」（包含）里，前缀那本只能
  ///      靠 `contains` 那档的「命中长度加分」勉强排上去，遇到更长的无关
  ///      书名反而被压下去。前缀 = 几乎肯定就是这本书，该单列一档。
  ///   2. 「书名是关键词的子串」不再要求长度 ≥ 3。用户把副标题一起打进来
  ///      （搜「三体 黑暗森林」而书名就叫「三体」）时，`t.length == 2`
  ///      的短书名恰恰是正主，旧条件把最匹配的那本踢到最后一档。
  ///   3. 排序改稳定（`List.sort` 本身不稳定），同分按到达顺序。
  static void sortHitsByRelevance(List<WebNovelHit> hits, String keyword) {
    final kwNorm = _norm(keyword);
    final scored = <(int, int, WebNovelHit)>[
      for (var i = 0; i < hits.length; i++)
        (_score(hits[i], kwNorm), i, hits[i]),
    ];
    scored.sort((a, b) {
      final d = b.$1.compareTo(a.$1);
      return d != 0 ? d : a.$2.compareTo(b.$2);
    });
    for (var i = 0; i < hits.length; i++) {
      hits[i] = scored[i].$3;
    }
  }

  /// 一条命中的相关性分数。纯函数，便于单测。
  ///
  /// 档位与文献搜索一致：书名全等 1000 > 前缀 760 > 包含 620 > 反包含 360
  /// > 沾边 120；再叠「命中长度」与「有作者」。
  static int _score(WebNovelHit h, String kwNorm) {
    final t = _norm(h.title);
    var s = 0;
    if (t == kwNorm) {
      s += 1000; // 书名完全一致
    } else if (t.startsWith(kwNorm)) {
      s += 760; // 以关键词开头（「三体」→「三体全集」）
    } else if (t.contains(kwNorm)) {
      s += 620; // 关键词是书名的子串
    } else if (kwNorm.contains(t) && t.length >= 2) {
      s += 360; // 书名是关键词的子串（用户把副标题也打进来了）
    } else {
      s += 120; // 只在作者 / 简介里沾边 —— 排后面但保留
    }
    // 命中越长越像同一本书（短关键词会匹配到一堆无关的）
    if (t.contains(kwNorm)) s += (kwNorm.length * 5).clamp(0, 180);
    // 信息完整度：有作者更像正主
    if (h.author.trim().isNotEmpty) s += 24;
    return s;
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(_kNormRe, '');

  /// 抓取整本并入库。
  ///
  /// 流程：详情页 → 目录 → 每章正文 → 拼 TXT（UTF-8）→ `importLocalFile`。
  ///
  /// [maxChapters] 是安全阀（默认 0 = 不限）；[concurrency] 控制并发，
  /// 太高会被源站限流甚至封 IP，4~6 是实测比较稳的档位。
  Future<FetchedNovel> downloadBook(
    String hitKey, {
    int maxChapters = 0,
    int concurrency = 5,
    FetchProgress? onProgress,
  }) async {
    final hit = _registry[hitKey];
    if (hit == null) {
      throw StateError('这条结果已过期，请重新搜索一次。');
    }
    final src = sources.sourceByUrl(hit.sourceUrl);
    if (src == null) {
      throw StateError('书源「${hit.sourceName}」已被删除，换一个来源再试。');
    }

    onProgress?.call(done: 0, total: 0, note: '正在打开详情页…');
    // 【v1.26.30】AI 抓整本也是一条后台长任务（几百章要跑好几分钟），
    // 同样登记到任务看板，用户能在「下载任务」里看到它在跑、跑到第几章。
    final taskId = 'fetch:$hitKey';
    // 每次开抓先清掉上一次可能残留的取消标志（同一本重抓要能正常跑）
    _fetchCancelled.remove(taskId);
    TaskBoard.instance.begin(
      id: taskId,
      title: hit.title,
      kind: '抓取',
      detail: '正在打开详情页…',
    );

    // 任务看板收到异常时必须收尾：否则「下载任务」里这条会永久挂在「抓取中」。
    void failTask(Object e) {
      final cur = TaskBoard.instance.byId(taskId);
      if (cur == null || cur.finished) return;
      var msg = '$e'
          .replaceFirst('Bad state: ', '')
          .replaceFirst('Exception: ', '')
          .trim();
      if (msg.isEmpty) msg = '抓取失败';
      if (msg.length > 140) msg = '${msg.substring(0, 140)}…';
      TaskBoard.instance.finish(taskId, error: msg);
      TaskBoard.instance.sweep();
    }

    // 【v1.34.113】`TaskBoard.begin` 之后的所有阶段统一包在一个异常出口里：
    // 之前只有目录 / 工作目录 / 补章三处 catch 了 failTask，读缓存、写封面、
    // addToShelf/touch、写章节缓存等任何一步抛错都会让看板永久停在「抓取中」。
    Future<FetchedNovel> run() async {
      // 1) 详情页补全元信息（作者 / 简介 / 封面常常只在详情页有）
      var book = Book(
        name: hit.title,
        author: hit.author,
        intro: hit.intro,
        coverUrl: hit.coverUrl,
        bookUrl: hit.bookUrl,
        sourceUrl: src.url,
        sourceName: src.name,
      );
      try {
        final fuller = await sources.loadBookInfo(book, src);
        if (fuller.name.trim().isNotEmpty) book = fuller;
      } catch (_) {
        // 详情页打不开不影响抓正文：搜索页给的书名/地址已经够用。
      }

      // 1.5) 第二源兜底：番茄/主源详情拿不全（没简介 / 没封面 / 没作者）时，
      //      用书旗同名同作者的公开详情页补一补，只填空、不覆盖已有字段。
      //      书旗无对应作者则跳过，避免把 A 书的封面/简介错配到 B 书。
      if (book.intro.trim().isEmpty ||
          book.coverUrl.trim().isEmpty ||
          book.author.trim().isEmpty) {
        try {
          final hits = await ShuqiClient().search(book.name);
          final author = book.author.trim();
          final match = hits.where(
            (h) =>
                h.name.trim() == book.name.trim() &&
                (author.isEmpty || h.author.trim() == author),
          );
          if (match.isNotEmpty) {
            final full = await ShuqiClient().fetchDetail(match.first.bookUrl);
            if (full != null) {
              // 搜索页/主源没给作者时，书旗详情页的作者也要补上；
              // 之前只补了简介/封面/分类/标签，漏了这里判断里的 author。
              if (book.author.trim().isEmpty) {
                book = book.copyWith(author: full.author);
              }
              if (book.intro.trim().isEmpty) {
                book = book.copyWith(intro: full.intro);
              }
              if (book.coverUrl.trim().isEmpty) {
                book = book.copyWith(coverUrl: full.coverUrl);
              }
              if (book.kind.trim().isEmpty)
                book = book.copyWith(kind: full.kind);
              if (book.tags.trim().isEmpty)
                book = book.copyWith(tags: full.tags);
            }
          }
        } catch (_) {
          // 书旗只是兜底，打不通就照常走番茄，不影响主链路。
        }
      }

      // 2) 目录
      onProgress?.call(done: 0, total: 0, note: '正在获取目录…');
      List<Chapter> toc;
      try {
        toc = await sources.loadToc(book, src);
      } catch (e) {
        failTask(e);
        rethrow;
      }
      if (toc.isEmpty) {
        // 登记簿上这条也要收掉：不然任务面板会永远挂一条「抓取中」。
        TaskBoard.instance.finish(taskId, error: '没有取到目录');
        TaskBoard.instance.sweep();
        throw StateError('没有取到目录。这个源可能需要登录，或目录规则失效了。');
      }
      if (maxChapters > 0 && toc.length > maxChapters) {
        toc = toc.sublist(0, maxChapters);
      }

      final total = toc.length;
      onProgress?.call(done: 0, total: total, note: '共 $total 章，开始抓取…');

      // 3) 逐章抓正文（并发 + 保序 + **断点续传**）
      //
      // 780 章要抓七八分钟，用户中途退出、切后台被杀、源站突然限流都会让这轮
      // 白干。所以每抓成一章就落一个 `c_0007.txt`，下次同一个 key 进来先扫一遍
      // 已有的，只补缺的。
      late final NovelFetchWorkCache work;
      try {
        final root = Directory('${await Native.filesDir()}/novel_fetch/.work');
        final dirName =
            sha1.convert(utf8.encode(hit.key)).toString().substring(0, 16);
        work = await NovelFetchWorkCache.open(
          root: root,
          dirName: dirName,
          key: hit.key,
          title: book.name,
          author: book.author,
          source: book.sourceUrl,
          bookUrl: book.bookUrl,
          chapters: [
            for (final c in toc)
              NovelFetchChapterId(name: c.name, url: c.url),
          ],
        );
      } catch (e) {
        failTask(e);
        rethrow;
      }

      final bodies = List<List<String>?>.filled(total, null);
      var done = 0;
      final workerCount = concurrency < 1 ? 1 : concurrency;
      // 只读枚举阶段确认存在的章（升序），缺席的章直接跳过，不再逐章 try
      // 文件读取；并行读盘结果仍按原下标写回，不改变章节顺序与统计口径。
      final resumedIndexes = work.availableIndexes;
      var readNext = 0;
      Future<void> scanCache() async {
        while (true) {
          if (_fetchCancelled.contains(taskId)) return;
          if (readNext >= resumedIndexes.length) return;
          final i = resumedIndexes[readNext++];
          final cached = await work.readChapter(i);
          if (cached != null) {
            bodies[i] = cached;
            done++;
          }
        }
      }

      await Future.wait([for (var i = 0; i < workerCount; i++) scanCache()]);
      final resumed = done;
      if (resumed > 0) {
        onProgress?.call(
          done: done,
          total: total,
          note: '接着上次的进度：已有 $resumed/$total 章，继续补剩下的…',
        );
      }

      var failed = 0;
      var next = 0;

      Future<void> worker() async {
        while (true) {
          // 用户点了停止：不再领新章，手上这一章抓完就退出。
          if (_fetchCancelled.contains(taskId)) return;
          final i = next++;
          if (i >= total) return;
          if (bodies[i] != null) continue; // 续传：这章上次就抓好了
          final ch = toc[i];
          try {
            final lines = await sources.loadContent(ch, src);
            // 空正文当失败：很多源对「已下架 / 需订阅」的章返回一句提示语，
            // 直接收进来会让整本书里混进一堆「本章内容为空」。
            if (lines.isNotEmpty && !_looksLikePlaceholder(lines)) {
              bodies[i] = lines;
              // 写盘在 worker 内等待：每个 worker 最多一笔在途，写入跟不上
              // 时自然暂停领新章，待写任务不会再无限累计；取消时也会把当前
              // 章写完再退出，工作目录保持可续传。
              await work.writeChapter(i, lines);
            } else {
              failed++;
            }
          } catch (_) {
            failed++;
          }
          done++;
          onProgress?.call(
            done: done,
            total: total,
            note:
                '正在抓第 $done/$total 章'
                '${failed > 0 ? '（失败 $failed）' : ''}',
          );
          TaskBoard.instance.update(
            id: taskId,
            detail: '第 $done/$total 章${failed > 0 ? '（失败 $failed）' : ''}',
            done: done,
            total: total,
          );
        }
      }

      await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

      // 用户中途点了停止：已抓好的章已经在工作目录里（下次同 key 进来续传），
      // 这里不补章、不入库、不写「完成」，把看板那条标成「已停止」后返回。
      if (_fetchCancelled.remove(taskId)) {
        TaskBoard.instance.update(
          id: taskId,
          detail: '已停止，已抓 $done/$total 章（下次续传）',
          done: done,
          total: total,
        );
        TaskBoard.instance.finish(taskId, cancelled: true);
        TaskBoard.instance.sweep();
        throw StateError('已停止抓取。已抓好的 $done 章已缓存，下次继续会接着抓。');
      }

      // 3.5) 跨源补章：本源缺的章（付费墙 / 需登录 / 已下架），去别的源按
      // 「章号优先、标题兜底」对齐补进来。补完再统计失败数。
      var gaps = <int>[
        for (var i = 0; i < total; i++)
          if (bodies[i] == null) i,
      ];
      if (gaps.isNotEmpty) {
        onProgress?.call(
          done: done,
          total: total,
          note: '有 ${gaps.length} 章本源没给，正在换源补章…',
        );
        int filled;
        try {
          filled = await _fillGaps(
            book: book,
            toc: toc,
            bodies: bodies,
            onProgress: onProgress,
            saveTemp: (i, lines) => work.writeChapter(i, lines),
            isCancelled: () => _fetchCancelled.contains(taskId),
          );
        } catch (e) {
          failTask(e);
          rethrow;
        }
        // 补章期间用户也可能点了停止：补章写盘已在任务内等待完，工作目录保留
        // 供下次续传，不进入入库阶段，并把看板明确收成「已停止」。
        if (_fetchCancelled.contains(taskId)) {
          _fetchCancelled.remove(taskId);
          final saved = bodies.where((b) => b != null).length;
          TaskBoard.instance.update(
            id: taskId,
            detail: '已停止，已抓 $saved/$total 章（下次续传）',
            done: saved,
            total: total,
          );
          TaskBoard.instance.finish(taskId, cancelled: true);
          TaskBoard.instance.sweep();
          throw StateError('已停止抓取。已抓好的 $saved 章已缓存，下次继续会接着抓。');
        }
        if (filled > 0) done = bodies.where((b) => b != null).length;
        gaps = [
          for (var i = 0; i < total; i++)
            if (bodies[i] == null) i,
        ];
      }
      failed = gaps.length;

      // 4) 入库：**按「书源书」入库，和用户手动下载一模一样**。
      //
      // 【为什么不再拼成一个 `sourceUrl='local'` 的 TXT】
      // 以前这里是「拼整本 TXT → importLocalFile」。那样落下来是一本纯本地书：
      //   · 点进去只能读缓存，进不了详情页（详情页靠 `sourceByUrl(book.sourceUrl)`
      //     拉目录/信息，`local` 查不到源就直接报「书源已被删除」）；
      //   · 抓的时候明明拿到了封面地址和正文，却全丢了 —— 书架上一个封面都没有。
      // 用户要的是「AI 下的书 = 手动下的书」：能进详情页、有封面。
      //
      // 所以改走与详情页「加入书架」同一条路：Book 带上真实的 sourceUrl /
      // bookUrl / coverUrl，章节表用源站目录；正文逐章写进**章节缓存**
      // （阅读器缓存优先，离线照样能读）；封面字节落成本地文件（file:// 优先级
      // 最高，永远不会被源站换 CDN 弄丢）。
      // 【v1.26.66】正文首页写一行来源（连回这本书的详情页）。
      //
      // 和 `scrape_book` 同一套规则、同一个 helper：写进第 1 章正文最前，
      // 导出/分享都带着；重抓时先剥旧行，不会叠成两三行。
      // 源书这边详情页地址就是 `hit.bookUrl`，不用再推。
      for (var i = 0; i < total; i++) {
        if (bodies[i] == null || bodies[i]!.isEmpty) continue;
        final line = sourceLineOf(sourceName: src.name, url: hit.bookUrl);
        if (line.isEmpty) break;
        // 拼回字符串处理来源行后必须再拆回行列表：直接包成单元素会把
        // 第 1 章里的 image:// 标记行和后面的正文粘成同一行，导致
        // writeCached 认不出插图（混排章节的图会丢）。
        bodies[i] = withSourceLine(bodies[i]!.join('\n'), line).split('\n');
        break;
      }

      onProgress?.call(done: total, total: total, note: '正在加入书架…');

      // 封面先落本地：这样 addToShelf 一开始写进去的就是 `file://…`，
      // 不依赖「已有网络地址就不覆盖」那套保护（那条保护会拒掉 file:// 改写）。
      final shelfBook = await _persistCover(book, hit) ?? book;
      final chapters = <Chapter>[
        for (var i = 0; i < total; i++)
          Chapter(name: toc[i].name, url: toc[i].url),
      ];
      final item = ShelfItem(
        book: shelfBook,
        chapters: chapters,
        chapterCount: chapters.length,
      );
      // 已在架上（重下一次）时 addToShelf 会直接返回，章节表可能是旧的/空的；
      // 用 touch 把最新的源站目录补上去，保证点进阅读页/详情页拿得到目录。
      if (app.contains(item.book)) {
        await app.touch(item.book, chapters: item.chapters);
      } else {
        await app.addToShelf(item.book, chapters: item.chapters);
      }

      // 正文写进章节缓存。缓存键是 `item.book.id`，所以必须先入库拿到条目，
      // 再逐章写 —— 顺序反了会写到「还没进书架的 id」上，读的时候全是空。
      final onShelf = app.find(item.book);
      var formalSaved = 0;
      var saveFailed = 0;
      if (onShelf != null) {
        for (var i = 0; i < total; i++) {
          final lines = bodies[i];
          if (lines == null || lines.isEmpty) continue;
          if (await app.writeCached(onShelf, i, lines)) {
            formalSaved++;
          } else {
            saveFailed++;
          }
        }
        if (formalSaved > 0) {
          await app.touch(onShelf.book, chapters: onShelf.chapters);
        }
      } else {
        // 没能定位到刚入库的书架条目：所有抓到的章视为正式写入失败，工作目录保留。
        for (final lines in bodies) {
          if (lines != null && lines.isNotEmpty) saveFailed++;
        }
      }

      // 只有确认所有抓到的章都已进正式缓存才清理工作目录；任何正式写入失败
      // 都保留原样（混排原文不动，不靠移动省一次写，下次可恢复）。
      if (saveFailed == 0) {
        await work.drop();
      }

      var byteTotal = 0;
      for (final b in bodies) {
        if (b == null || b.isEmpty) continue;
        // 原实现逐行 utf8.encode 分配（整本几万行就是几万次临时 List）；
        // 按章拼一次再编码，字节数完全等价（join 的 '\n' + 末尾 +1 等于逐行 +1）。
        byteTotal += utf8.encode(b.join('\n')).length + 1;
      }

      TaskBoard.instance.update(
        id: taskId,
        detail: saveFailed > 0
            ? '完成，$saveFailed 章写缓存失败（临时进度已保留）'
            : failed > 0
            ? '完成，$failed 章没抓到'
            : '完成，共 $total 章',
        done: total,
        total: total,
      );
      TaskBoard.instance.finish(taskId);
      TaskBoard.instance.sweep();

      return FetchedNovel(
        title: shelfBook.name,
        author: shelfBook.author,
        chapters: total,
        failed: failed,
        bytes: byteTotal,
        path: shelfBook.coverUrl,
        bookId: shelfBook.id,
        tempSaved: work.availableCount,
        formalSaved: formalSaved,
        saveFailed: saveFailed,
      );
    }

    try {
      return await run();
    } catch (e) {
      // 已主动 finish（停止/无目录）的任务 failTask 不会覆盖它的状态。
      failTask(e);
      rethrow;
    }
  }

  /// 抓到的封面字节落成本地文件，返回带 `file://` 封面地址的 Book；没有就原样返回 null。
  ///
  /// 落盘到 `files/local/covers/<book.id 的短哈希>.img`，用 `book.id`
  /// （= 书源|书址）做键，不同源的同名书不会互相覆盖。
  /// 只收 `looksLikeImage` 认得的真图 —— 源站给 404 页时绝不能写进去。
  Future<Book?> _persistCover(Book book, WebNovelHit hit) async {
    final u = book.coverUrl.trim().isNotEmpty
        ? book.coverUrl.trim()
        : hit.coverUrl.trim();
    if (u.isEmpty || u.startsWith('file://')) return null;
    try {
      final bytes = await CoverStore.netFetch(u, book.bookUrl);
      if (bytes == null || bytes.length < 32 || !looksLikeImage(bytes)) {
        return null;
      }
      final dir = Directory('${await Native.filesDir()}/local/covers');
      if (!await dir.exists()) await dir.create(recursive: true);
      final key = sha1
          .convert(utf8.encode(book.id))
          .toString()
          .substring(0, 16);
      final f = File('${dir.path}/$key.img');
      await atomicWriteBytes(f, bytes);
      return book.copyWith(coverUrl: 'file://${f.path}');
    } catch (_) {
      return null;
    }
  }

  // ---------------- 跨源补章 ----------------

  /// 跨源补章：本源缺的章，去别的源按「章号优先、标题兜底」对齐补上。
  ///
  /// 这是「付费书」最实际的收益点 —— 付费墙通常只锁一部分章，另一家站可能
  /// 全放。补章只认**同名书**（`NovelQuery.sameTitle`），否则会把同名的另一本
  /// 书混进来，那比缺章更糟。
  Future<int> _fillGaps({
    required Book book,
    required List<Chapter> toc,
    required List<List<String>?> bodies,
    FetchProgress? onProgress,
    required Future<bool> Function(int index, List<String> lines) saveTemp,
    bool Function()? isCancelled,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    if (cancelled()) return 0;
    var gaps = [
      for (var i = 0; i < toc.length; i++)
        if (bodies[i] == null) i,
    ];
    if (gaps.isEmpty) return 0;

    // 找同名书的候选源。限 60 个源 / 25 秒：补章是「顺手多拿一点」，
    // 不该再把整个源列表扫一遍。
    final found = <WebNovelHit>[];
    final done = Completer<void>();
    var closed = false;
    Timer? timer;
    Timer? cancelPoll;
    void finish() {
      if (closed) return;
      closed = true;
      timer?.cancel();
      cancelPoll?.cancel();
      if (!done.isCompleted) done.complete();
    }

    late final StreamSubscription<SourceSearchResult> sub;
    sub = sources
        .search(book.name, concurrency: 5, maxSources: 60)
        .listen(
          (r) {
            final src = r.source;
            if (r.failed || src == null || r.books.isEmpty) return;
            if (src.url == book.sourceUrl) return;
            for (final b in r.books) {
              if (!NovelQuery.sameTitle(b.name, book.name)) continue;
              found.add(
                WebNovelHit(
                  sourceName: src.name,
                  sourceUrl: src.url,
                  bookUrl: b.bookUrl,
                  title: b.name,
                  author: b.author,
                  coverUrl: b.coverUrl,
                  intro: b.intro,
                ),
              );
            }
          },
          onError: (_) => finish(),
          onDone: finish,
          cancelOnError: false,
        );
    if (!closed) {
      timer = Timer(const Duration(seconds: 25), () {
        unawaited(sub.cancel());
        finish();
      });
      if (isCancelled != null) {
        // 同名书搜索最多等 25 秒；用户点停止时每 250ms 检查一次，
        // 立刻取消订阅并退出，不再白跑其余候选源请求。
        cancelPoll = Timer.periodic(const Duration(milliseconds: 250), (_) {
          if (!cancelled()) return;
          unawaited(sub.cancel());
          finish();
        });
      }
    }
    await done.future;
    timer?.cancel();
    cancelPoll?.cancel();
    if (cancelled()) return 0;

    var filled = 0;
    for (final cand in found.take(6)) {
      if (gaps.isEmpty || cancelled()) break;
      final altSrc = sources.sourceByUrl(cand.sourceUrl);
      if (altSrc == null) continue;
      List<Chapter> altToc;
      try {
        final altBook = Book(
          name: cand.title,
          author: cand.author,
          intro: cand.intro,
          coverUrl: cand.coverUrl,
          bookUrl: cand.bookUrl,
          sourceUrl: altSrc.url,
          sourceName: altSrc.name,
        );
        altToc = await sources.loadToc(altBook, altSrc);
      } catch (_) {
        continue;
      }
      if (altToc.isEmpty) continue;
      if (cancelled()) break;

      // 预建「章号 / 标题主干」索引：缺章可能有几百个、目录可能有几千章，
      // 以前每缺一章都线性扫一遍 altToc 并重新跑标题正则（O(N×M)）；
      // 现在每个候选源只解析一次目录，查表 O(1)，同时保留「原目录里第一个
      // 命中」的语义（章号命中和无章号标题命中选择下标更靠前的那个）。
      final noIdx = <int, int>{};
      final stemAnyIdx = <String, int>{};
      final stemUnnumIdx = <String, int>{};
      for (var j = 0; j < altToc.length; j++) {
        final name = altToc[j].name;
        final no = NovelQuery.chapterNo(name);
        if (no != null) noIdx.putIfAbsent(no, () => j);
        final stem = NovelQuery.chapterStem(name);
        if (stem.isEmpty) continue;
        stemAnyIdx.putIfAbsent(stem, () => j);
        if (no == null) stemUnnumIdx.putIfAbsent(stem, () => j);
      }

      final remaining = <int>[];
      for (final i in gaps) {
        if (cancelled()) break;
        final targetName = toc[i].name;
        final no = NovelQuery.chapterNo(targetName);
        int? mi;
        if (no != null) {
          final a = noIdx[no];
          final stem = NovelQuery.chapterStem(targetName);
          final b = stem.isEmpty ? null : stemUnnumIdx[stem];
          mi = (a != null && b != null) ? (a < b ? a : b) : (a ?? b);
        } else {
          final stem = NovelQuery.chapterStem(targetName);
          if (stem.isNotEmpty) mi = stemAnyIdx[stem];
        }
        final match = mi == null ? null : altToc[mi];
        if (match == null) {
          remaining.add(i);
          continue;
        }
        try {
          final lines = await sources.loadContent(match, altSrc);
          if (lines.isEmpty || _looksLikePlaceholder(lines)) {
            remaining.add(i);
            continue;
          }
          bodies[i] = lines;
          await saveTemp(i, lines);
          filled++;
          onProgress?.call(
            done: toc.length - remaining.length,
            total: toc.length,
            note: '正在补章：已补 $filled 章（${cand.sourceName}）',
          );
        } catch (_) {
          remaining.add(i);
        }
      }
      gaps = remaining;
    }
    return filled;
  }

  /// 拼 TXT 时用的章节标题行。
  /// 导入管线是按「章节标记正则」切章的，源站的标题名像 `1~前世今生`、
  /// `☆ 序`、`正文` 这些认不出来 —— 直接写进去会导致整本书被当成没有章节，
  /// 退化成一串「第 N 部分」。认不出来就补一个 `第 N 章` 前缀：多几个字，
  /// 但目录是真的。
  static String _headingOf(String raw, int index) {
    final name = raw.trim();
    if (looksLikeChapterTitle(name)) return name;
    if (name.isEmpty) return '第 ${index + 1} 章';
    return '第 ${index + 1} 章 $name';
  }

  /// 仅供测试：钉住「认不出来的标题要补前缀」这条。
  static String headingOfForTest(String raw, int index) =>
      _headingOf(raw, index);

  /// 源站对「拿不到正文」的章常返回一句固定提示，不能当正文收。
  static bool _looksLikePlaceholder(List<String> lines) {
    if (lines.isEmpty) return true;
    final joined = lines.join().trim();
    if (joined.length > 40) return false;
    for (final k in const [
      '本章内容为空',
      '内容加载失败',
      '请先登录',
      '订阅',
      '购买',
      'VIP',
      '已下架',
      '章节不存在',
      '404',
    ]) {
      if (joined.contains(k)) return true;
    }
    return false;
  }
}
