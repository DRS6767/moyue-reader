/// 全书搜索：在一本书**已经落到本机**的正文里找词（v1.26.47）。
///
/// 【为什么不联网】
/// 八百章的书逐章请求，等于把整本书再下一遍：慢、打站方、还容易被风控。
/// 这里只读本机已有的章节文件（本地导入的书是全本，书源书是下载过的那些）。
/// 没下载的章搜不到，**要说清楚**——结果为空时用户会以为「书里没这个词」，
/// 而真相是「那几百章根本没下过」。所以 [BookSearchResult.cached] 与
/// [BookSearchResult.total] 都带出去，界面据此说人话。
///
/// 【繁简】
/// 正文在繁体书里是「頭髮」，用户可能搜「头发」。两边都先过一遍 T2S 归到
/// 简体侧再比对；因为 T2S 是汉字到汉字的等长映射，归一化后长度不变时
/// 位置可以直接用回原文，片段截的仍是原文（不会把繁体书的结果显示成简体）。
/// 长度变了（遇到词组级映射）就放弃这条捷径，退回原文精确匹配 —— 宁可漏，
/// 不可错位。
library;

import '../core/t2s.dart';
import 'chapter_source.dart';
import 'models.dart';
import 'search_native.dart';

/// 一条命中
class BookSearchHit {
  const BookSearchHit({
    required this.chapterIndex,
    required this.chapterName,
    required this.snippet,
    required this.matchStart,
    required this.matchLength,
    this.lineIndex = -1,
    this.charInLine = 0,
    this.inTitle = false,
  });

  final int chapterIndex;
  final String chapterName;

  /// 命中处前后各带一点上下文，行首/行尾被截断时加省略号
  final String snippet;

  /// 命中词在 [snippet] 里的起点（渲染高亮用）
  final int matchStart;
  final int matchLength;

  /// 命中所在的段落下标（与章节 `lines` 同一套下标）。章名命中为 -1。
  ///
  /// 阅读页靠它把「点了哪条结果」变成「跳到第几段、页内第几个字」。
  /// 没有这个值，跳过去只能落在章首，用户还得自己翻几十屏。
  final int lineIndex;

  /// 命中在这段里的字符位置（不含片段前后省略号）
  final int charInLine;

  /// 命中的是章节名而不是正文
  final bool inTitle;
}

/// 一次搜索的结果
class BookSearchResult {
  const BookSearchResult({
    required this.hits,
    required this.scanned,
    required this.cached,
    required this.total,
    required this.truncated,
    this.candidates = const <int>{},
    this.narrowed = false,
  });

  /// 按章号升序
  final List<BookSearchHit> hits;

  /// 实际读过正文的章数
  final int scanned;

  /// 本机有正文的章数
  final int cached;

  /// 目录总章数
  final int total;

  /// 命中数触到上限，后面的没再收
  final bool truncated;

  /// 「这些章里**有可能**出现更长的词」：正文粗筛为真，或章名命中。
  ///
  /// 【用途】边打边搜时，用户把「李」改成「李七」再改成「李七夜」。
  /// 长词只可能出现在短词出现过的地方 —— 上一轮的候选章一定是下一轮的超集，
  /// 所以下一轮只扫这几十章就够，**不用再翻全书、也不用再读一次硬盘**。
  ///
  /// 这里刻意记「可能」而不是「确实命中」：粗筛为真但没定位到行的章也算进来，
  /// 否则会漏。章名命中的章也要算 —— 它的正文里没有「李」，但章名里有，
  /// 下一轮搜「李七夜」时章名还得再比一次。
  final Set<int> candidates;

  /// 本次只扫了上一轮的候选章（不是全书）
  final bool narrowed;

  List<BookSearchHit> get titleHits =>
      hits.where((h) => h.inTitle).toList(growable: false);
  List<BookSearchHit> get bodyHits =>
      hits.where((h) => !h.inTitle).toList(growable: false);
}

/// 这一次能不能只扫上一轮的候选章。
///
/// 条件是「新一轮的问句比上一轮更长，且以它开头」（`李` → `李七`）。
/// 只有这种情况下「长词的章 ⊆ 短词的章」成立：
/// 一章里若含「李七」，必然也含「李」，上一轮的粗筛不可能把它漏掉。
///
/// 反过来（`李七夜` → `李七`，删字）不成立：含「李七」的章未必含「李七夜」。
/// 改写、换词更不成立。这些一律返回 null，老老实实重扫全书。
///
/// 上一轮被截断（结果只收了前 200 条）时也不能窄化：候选集本身不完整，
/// 窄化会把真正的命中挡在外面。
///
/// 返回空集合是有意义的：上一轮扫遍全书一个「可能」都没有，加字只会更少，
/// 这一轮连硬盘都不用碰。
Set<int>? narrowCandidates({
  required String previousQuery,
  required Set<int> previousCandidates,
  required bool previousTruncated,
  required String nextQuery,
  required int totalChapters,
}) {
  final p = previousQuery.trim();
  final q = nextQuery.trim();
  if (p.isEmpty || q.length <= p.length) return null;
  if (!q.startsWith(p)) return null;
  if (previousTruncated) return null;
  // 候选集跟全书一样大：窄化没有意义，还要多付一次集合构造
  if (previousCandidates.length >= totalChapters) return null;
  return previousCandidates;
}

/// 一次搜索会话里的章节原文缓存。
///
/// 【为什么需要】一本 3000 章的书全文读盘要一两秒（桌面基准：58 MB /
/// 3000 个文件 1.3 秒）。而搜索面板是**边打边搜**的：搜「张三」没搜到，
/// 接着改成「张三丰」，就要把整本书再读一遍硬盘。CPU 那头已经压到 0.2 秒，
/// 读盘却还在原地 —— 用户改一次词等一次读盘，这是最难受的地方。
///
/// 缓存只在面板打开期间有效（`TocSearchPane` 的 State 持有），关掉就回收，
/// 不需要处理「下载完一章后缓存过期」这种跨模块失效。
///
/// 【装不下就不再放，不做淘汰】
/// 第一版按 FIFO 淘汰，实测反而更慢：整本 19 M 字的书每读一章都挤掉最早
/// 的一章，等改词重搜时缓存里只剩「最后 800 万字」，从头扫又要一路读盘、
/// 一路把后面挤掉 —— 命中率几乎为零，还多付了淘汰的开销。
/// 现在的规矩是：**先到先得，装满为止**。装得下的书（9 M 字以内，也就是
/// 大多数网文）改词重搜完全不读盘；装不下的书保住前 [maxChars] 字，
/// 至少省掉前面那一截。
///
/// [maxChars] 是字符数（UTF-16），中文一本 1000 万字约占 20 MB 内存。
/// 面板关掉就释放，不跨书累积。
class SearchTextCache {
  SearchTextCache({this.maxChars = 10000000});

  final int maxChars;
  final Map<int, String> _byIndex = <int, String>{};
  int _chars = 0;

  /// 当前缓存的章数（诊断 / 测试用）
  int get length => _byIndex.length;

  /// 当前缓存的字符总数
  int get chars => _chars;

  /// 已经装满（后面读到的章不再缓存）
  bool get isFull => _chars >= maxChars;

  String? operator [](int index) => _byIndex[index];

  void put(int index, String text) {
    if (text.isEmpty || maxChars <= 0) return;
    final old = _byIndex[index];
    if (old != null) {
      // 同一章重复放入（两次搜索并发读到同一章）：只更新，不重复记账
      _chars += text.length - old.length;
      _byIndex[index] = text;
      return;
    }
    // 装不下就停手：宁可少缓存，也不要把已经缓存的挤出去
    if (_chars + text.length > maxChars) return;
    _byIndex[index] = text;
    _chars += text.length;
  }

  void clear() {
    _byIndex.clear();
    _chars = 0;
  }
}

/// 搜一本书。
///
/// [onProgress] 每扫完一章回调一次（在 UI 里更新「已扫 N/M 章」）。
/// [isCancelled] 返回 true 时尽快停下，已找到的结果照常返回（`truncated` 为 false）。
/// [cache] 传入面板级的 [SearchTextCache] 后，改词重搜不必再读一遍硬盘。
/// [onlyChapters] 是收窄后的候选章号（见 [narrowCandidates]）：只扫这些章，
/// 结果里的 `candidates` 仍是「这批章里可能命中的那些」，供下一轮继续收窄。
/// [cachedBodyIndexes] 是**真实文件核验过**的本机正文章号集合（生产侧来自
/// `AppState.cachedIndexSet`：枚举缓存目录并查文件长度，不是下载清单）。
/// 传了集合：正文只读集合内的章；章名命中仍对全部候选章匹配。集合里多报的章
/// 读不到正文照样不计入 `cached`；集合拿不到 / 不可靠时传 null，退回逐章探测。
Future<BookSearchResult> searchBook(
  ShelfItem item,
  String rawQuery, {
  int maxHits = 200,
  int perChapter = 3,
  int concurrency = 6,
  void Function(int scanned, int cached)? onProgress,
  bool Function()? isCancelled,
  SearchTextCache? cache,
  Set<int>? onlyChapters,

  /// 取一章的正文**行**。默认读本机缓存（本地书直接读 txt）。
  ///
  /// 留这个接缝是为了测试能塞几章假正文进来 —— 真跑一遍要造目录、造缓存
  /// 文件、起 AppState，单测里不值当。
  Future<List<String>?> Function(ShelfItem item, int index)? reader,

  /// 取一章的正文**原文**（不切段）。默认走 [cachedChapterRaw]。
  ///
  /// 搜索的第一遍只需要一次 `contains`：以前这里拿的是切好的行、再 join
  /// 回去判，等于白切一遍。3000 章实测省 300ms、少建三十多万个字符串。
  Future<String?> Function(ShelfItem item, int index)? rawReader,

  /// 可信的本机正文章号集合（真实文件核验）。见参数说明。
  Set<int>? cachedBodyIndexes,
}) async {
  final query = rawQuery.trim();
  final total = item.chapters.length;
  final readLines = reader;
  // 测试只给了「切好的行」：拼回原文用，不必再维护第三套接缝
  final readRaw = rawReader ?? cachedChapterRaw;
  final useLinesOnly = readLines != null && rawReader == null;

  // 收窄搜索：只走候选章号。为空集合表示「上一轮一个可能都没有」——
  // 加字只会更少，连硬盘都不用碰。
  final targets = onlyChapters == null ? null : (onlyChapters.toList()..sort());
  final scanCount = targets?.length ?? total;
  if (query.isEmpty || scanCount == 0) {
    return BookSearchResult(
      hits: const [],
      scanned: 0,
      cached: 0,
      total: total,
      truncated: false,
      narrowed: onlyChapters != null,
    );
  }

  // 简体侧的问句。用户搜繁体词时它自己可能就是繁体，T2S 顺手归一下。
  final folded = T2S.convert(query);

  // 可信正文集合：只收落在目录范围内的章号。集合本身必须由真实文件核验
  // 得来（生产侧 `AppState.cachedIndexSet`）；下载清单 / 章节已下载标记不能
  // 代替文件。越界章号先丢掉，避免拿脏索引去读盘。
  final bodyScope = cachedBodyIndexes == null
      ? null
      : <int>{
          for (final i in cachedBodyIndexes)
            if (i >= 0 && i < total) i,
        };

  final hitsByChapter = <int, List<BookSearchHit>>{};
  // 粗筛为真（或章名命中）的章号。下一轮「加字」的搜索只在这些章里找。
  final candidates = <int>{};
  var scanned = 0;
  var cachedCount = 0;
  var hitCount = 0;
  var truncated = false;
  var next = 0;

  void addHit(BookSearchHit h) {
    candidates.add(h.chapterIndex);
    final list = hitsByChapter.putIfAbsent(h.chapterIndex, () => []);
    if (list.length >= perChapter) return;
    list.add(h);
    hitCount++;
    if (hitCount >= maxHits) truncated = true;
  }

  /// 取一章原文：先看会话缓存，再读盘。读不到返回 null。
  Future<String?> obtain(int i) async {
    if (useLinesOnly) {
      final lines = await readLines(item, i);
      return lines == null || lines.isEmpty ? null : lines.join('\n');
    }
    final hit = cache?[i];
    if (hit != null) return hit;
    final raw = await readRaw(item, i);
    if (raw == null || raw.trim().isEmpty) return null;
    cache?.put(i, raw);
    return raw;
  }

  Future<void> worker() async {
    while (true) {
      if (isCancelled?.call() ?? false) return;
      if (truncated) return;
      final k = next++;
      if (k >= scanCount) return;
      // 收窄时 `targets` 是章号列表；不收窄时就是自己的下标
      final i = targets == null ? k : targets[k];

      // 目录里先找一遍：章名命中比正文命中更该被看到，而且不用读文件。
      final name = item.chapters[i].name;
      final inName = _findAll(name, query, folded);
      if (inName != null) {
        for (final m in inName.take(perChapter)) {
          addHit(
            BookSearchHit(
              chapterIndex: i,
              chapterName: name,
              snippet: name,
              matchStart: m.$1,
              matchLength: m.$2,
              inTitle: true,
            ),
          );
        }
      }

      // 正文收窄：不在可信集合里的章不读盘（章名上面已经比过）。集合为 null
      // 时是旧逻辑，逐章探测读不读得到。
      final inBodyScope = bodyScope == null || bodyScope.contains(i);
      String? raw;
      if (inBodyScope) {
        try {
          raw = await obtain(i);
        } catch (_) {
          // 单章读不出来（文件被删 / 编码坏了）不该让整次搜索失败
          raw = null;
        }
      }
      if (raw != null) {
        cachedCount++;
        // 整章先粗筛一次，命中了才切段找位置。
        //
        // 【为什么】以前这里是逐行 `_findAll`：一行要做一次 `indexOf`，
        // 失败后还要判繁简。1080 万字（3000 章 × 120 行 × 30 字）实测
        // **17 秒**——搜一个全书只有几处的配角名字，用户要干等 17 秒。
        // `contains` 一次 + 位图扫一次，把「不命中」的章压到微秒级；
        // 命中章（通常个位数）才付切段的钱。同一个基准降到毫秒。
        var maybe = raw.contains(query);
        if (!maybe && folded != query) maybe = raw.contains(folded);
        // 正文是繁体、问句是简体时，原文两次都搜不到，但转完就有了。
        // 【批 91】粗筛 + 逐行匹配合并成一次 `han_search_chapter`：以前
        // 每章要两次 FFI（`T2S.mayContain` 一次 UTF-8 编码拷贝，`nativeSearchLines`
        // 再编码拷贝一次）。合并后只编码一次，粗筛不过直接返回；旧 so 没有新
        // 符号时返回 null，仍走原来的 `T2S.mayContain` + `nativeSearchLines`。
        List<SearchLineHit>? nativeHits;
        if (!maybe) {
          final probed = nativeSearchChapter(
            raw,
            query,
            folded,
            skipEmpty: item.book.isLocal,
          );
          if (probed != null) {
            maybe = probed.maybe;
            if (maybe) nativeHits = probed.hits;
          } else if (T2S.mayContain(raw)) {
            maybe = true;
          }
        }

        // 粗筛为真就记进候选集：这一章里可能还有更长的写法（「李」→「李七」）
        if (maybe) candidates.add(i);

        if (maybe) {
          var used = hitsByChapter[i]?.length ?? 0;
          // 章名已经占满每章上限（或整次搜索已被上限截断）时，正文不用再扫。
          if (used < perChapter && !truncated) {
            // 整章交给 Rust 逐行匹配（与 `_findAll` 逐条等价，一次 FFI）：
            // 繁体书 / 命中章以前逐行一次 `T2S.convert` 的 FFI，是全文搜索
            // 粗筛之后剩下的最大头。粗筛那一步如果已经用
            // `han_search_chapter` 顺带算完，这里就不再重复调 FFI。
            // 原生不可用时返回 null，走下面的纯 Dart 循环。
            nativeHits ??= nativeSearchLines(
              raw,
              query,
              folded,
              skipEmpty: item.book.isLocal,
            );
            if (nativeHits != null) {
              // 没有命中就不切行：粗筛为真的章（尤其繁体书搜简体词时整本
              // 每章 maybe=true）绝大多数其实无命中，切行纯属白做。
              if (nativeHits.isNotEmpty) {
                // 本地书阅读页的行号按「滤掉空行」编号（见 `readLocalChapter`），
                // 这里必须用同一套编号，否则跳过去会落在上一段。
                final lines = _splitSearchLines(raw, item.book.isLocal);
                for (final h in nativeHits) {
                  if (used >= perChapter || truncated) break;
                  final line = lines[h.line];
                  final s = _snippet(line, h.start, h.len);
                  addHit(
                    BookSearchHit(
                      chapterIndex: i,
                      chapterName: name,
                      snippet: s.$1,
                      matchStart: s.$2,
                      matchLength: s.$3,
                      lineIndex: h.line,
                      charInLine: h.start,
                    ),
                  );
                  used++;
                }
              }
            } else {
              final lines = _splitSearchLines(raw, item.book.isLocal);
              for (var ln = 0; ln < lines.length; ln++) {
                if (used >= perChapter || truncated) break;
                final line = lines[ln];
                // 图片段（漫画书）没有文字可搜，白扫一遍
                if (line.startsWith('image://')) continue;
                final found = _findAll(line, query, folded);
                if (found == null) continue;
                for (final m in found) {
                  if (used >= perChapter) break;
                  final s = _snippet(line, m.$1, m.$2);
                  addHit(
                    BookSearchHit(
                      chapterIndex: i,
                      chapterName: name,
                      snippet: s.$1,
                      matchStart: s.$2,
                      matchLength: s.$3,
                      lineIndex: ln,
                      charInLine: m.$1,
                    ),
                  );
                  used++;
                }
              }
            }
          }
        }
      }
      scanned++;
      // 进度节流：UI 侧每收一次 `onProgress` 就 setState 重建整个搜索面板
      // （含已找到的几百条结果）。3000 章逐章回调，等于一帧里塞进几十次
      // 重建请求——搜索本身已经只要几百毫秒，界面却会卡一下。每 16 章
      // 报一次足够让「已扫 N/M 章」看起来在动，收尾再补最后一条。
      if (scanned % 16 == 0 || scanned >= scanCount) {
        onProgress?.call(scanned, cachedCount);
      }
    }
  }

  final n = concurrency < 1
      ? 1
      : (concurrency > scanCount ? scanCount : concurrency);
  await Future.wait([for (var i = 0; i < n; i++) worker()]);

  final keys = hitsByChapter.keys.toList()..sort();
  final flat = <BookSearchHit>[for (final k in keys) ...hitsByChapter[k]!];
  return BookSearchResult(
    hits: flat,
    scanned: scanned,
    cached: cachedCount,
    total: total,
    truncated: truncated,
    candidates: candidates,
    narrowed: onlyChapters != null,
  );
}

/// 在同一行里找全部命中（含重叠写法，如「哈哈」在「哈哈哈」里命中一次即可）。
///
/// 返回 null 表示这一行没有命中。原始问句先试，不行再用简体侧试 ——
/// 繁体书里搜简体词、简体书里搜繁体词都靠第二步兜住。
List<(int, int)>? _findAll(String line, String query, String folded) {
  final direct = _scan(line, query);
  if (direct != null) return direct;
  final norm = T2S.convert(line);
  // 归一化后长度变了就不能把位置用回原文，只能按原文精确匹配
  if (norm.length != line.length) return null;
  // 正文没被 T2S 动过、问句也没变 —— 上面那次搜索就是最终答案，
  // 再把同一段扫一遍只是白烧 CPU。
  if (norm == line && folded == query) return null;
  return _scan(norm, folded);
}

List<(int, int)>? _scan(String line, String needle) {
  if (needle.isEmpty) return null;
  var at = line.indexOf(needle);
  if (at < 0) return null;
  final out = <(int, int)>[];
  while (at >= 0) {
    out.add((at, needle.length));
    at = line.indexOf(needle, at + needle.length);
    if (out.length > 32) break; // 一段里几十次命中没有信息量
  }
  return out;
}

/// 截一段上下文。返回 (片段, 命中在片段里的起点, 命中长度)。
///
/// 片段里的换行/连续空格压成单个空格（正文里有全角缩进、制表符，原样带进来
/// 会让结果卡成一大块）。压缩会改变长度，所以命中位置按「命中之前那段压缩
/// 后的长度」重算，而不是沿用原文下标 —— 差一个字符就会高亮错位。
final _wsRun = RegExp(r'\s+');

/// 把整章原文切成搜索用的行；本地书与阅读页一致，滤掉空行。
List<String> _splitSearchLines(String raw, bool skipEmpty) {
  final rawLines = raw.split('\n');
  if (!skipEmpty) return rawLines;
  return [for (final l in rawLines) if (l.trim().isNotEmpty) l];
}

(String, int, int) _snippet(String line, int at, int len) {
  const pad = 16;
  var s = at - pad;
  if (s < 0) s = 0;
  var e = at + len + pad;
  if (e > line.length) e = line.length;

  final body = line.substring(s, e).replaceAll(_wsRun, ' ');
  final before = line.substring(s, at).replaceAll(_wsRun, ' ');
  final hitText = line.substring(at, at + len).replaceAll(_wsRun, ' ');
  final head = s > 0 ? '…' : '';
  final start = (head.length + before.length).clamp(
    0,
    head.length + body.length,
  );
  return ('$head$body${e < line.length ? '…' : ''}', start, hitText.length);
}
