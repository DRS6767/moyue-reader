/// 取某一章正文的唯一入口。
///
/// 阅读页、离线下载、分享、听书都要「拿到第 N 章的正文」。这些逻辑以前只写在
/// 阅读页里（还写了两份），离线下载没法复用。现在集中在这里：
///   1. 本地导入的书 → 私有目录里的 txt
///   2. 轻小说文库 → 缓存优先，没有再按 bid/gid/cid 从站点取
///   3. 普通书源 → 缓存优先，没有再走规则引擎
/// 取到后都会写回章节缓存，所以「下载」就是把这些章节跑一遍。
library;

import '../core/tts.dart';
import '../main.dart';
import '../wenku/wenku_binder.dart';
import 'app_state.dart';
import 'chapter_images.dart';
import 'models.dart';
import 'source_cookies.dart';

/// 只读缓存，不联网。用于判断「这一章下载过没有」。
Future<List<String>?> cachedChapterLines(ShelfItem item, int index) async {
  if (item.book.isLocal) {
    final lines = await app.readLocalChapter(
      AppState.localKeyOf(item.book.bookUrl),
      index,
    );
    return lines.isEmpty ? null : lines;
  }
  return app.readCached(item, index);
}

/// 只读缓存里的**原文**，不切段。全书搜索的第一遍用这个。
///
/// 与 [cachedChapterLines] 的唯一差别是不切行：搜索要先在整章里 `contains`
/// 一次，命中了才需要行号。读不到（没下载 / 文件坏了）返回 null。
Future<String?> cachedChapterRaw(ShelfItem item, int index) =>
    app.readChapterRaw(item, index);

/// 一次正文请求的结果。
///
/// [lines] 是调用方可以马上拿去展示/朗读的正文；[persisted] 表示它同时已经
/// 落进了章节缓存。前台阅读允许「拿到正文但写盘失败」（旧版就是这样，不能
/// 因为缓存盘写不进去就整章打不开）；离线下载则必须要求 [persisted]。
class ChapterLinesResult {
  const ChapterLinesResult({
    required this.lines,
    required this.persisted,
    this.fromCache = false,
  });

  final List<String> lines;
  final bool persisted;
  final bool fromCache;

  bool get usable => lines.isNotEmpty;
}

/// 同一份在途请求：身份键包含书、章号、实际章址、来源规则版本、登录代次和
/// 是否强制刷新。只有身份一致的调用者才共享同一笔网络请求与同一次写盘。
final Map<String, Future<ChapterLinesResult>> _inflightChapters =
    <String, Future<ChapterLinesResult>>{};

/// 同一「书 + 章」的请求序号（全局递增，清掉登记也不回绕）。
///
/// 同一目标同时只允许最新一次启动的请求提交缓存：例如普通读取还在路上时
/// 用户点了强制刷新，旧请求回来只能把正文交给自己的调用方，不能覆盖新结果。
int _targetSeqCounter = 0;
final Map<String, int> _latestTargetSeq = <String, int>{};

String _wenkuEpoch() {
  try {
    return '${wenku.session.sessionEpoch}';
  } catch (_) {
    return '0';
  }
}

/// 书源正文规则指纹：规则、清洗、UA、镜像等任何会影响正文的字段变化，
/// 都会得到不同的请求身份，不和旧规则的在途请求合并。
String _sourceRuleStamp(BookSource? src) {
  if (src == null) return 'missing';
  final rules = src.ruleContent.entries
      .map((e) => '${e.key}=${e.value}')
      .toList()
    ..sort();
  return [
    src.url,
    src.effectiveUrl,
    src.goSite,
    src.cleanTxt,
    src.cleanTag,
    src.paragraphTag,
    src.paragraphTagClosed ? '1' : '0',
    src.jsLib,
    src.userAgent,
    ...rules,
  ].join('\u0001');
}

/// 章节请求身份键。规则版本 / 登录代次 / 章址任一不同都不共享在途请求。
String _chapterRequestKey(
  ShelfItem item,
  int index, {
  required bool force,
}) {
  final b = item.book;
  final url = index >= 0 && index < item.chapters.length
      ? item.chapters[index].url
      : '';
  final tail = force ? '#force' : '';
  if (b.isLocal) {
    return '${b.id}#$index#$url#local#${AppState.localKeyOf(b.bookUrl)}$tail';
  }
  if (WenkuBinder.isWenku(b)) {
    return '${b.id}#$index#$url#wenku#${_wenkuEpoch()}$tail';
  }
  final src = sources.sourceByUrl(b.sourceUrl);
  return '${b.id}#$index#$url#${b.sourceUrl}#${SourceCookies.revision}'
      '#${_sourceRuleStamp(src)}$tail';
}

String _targetKey(ShelfItem item, int index) =>
    '${item.book.id}#$index';

/// 取第 [index] 章正文（必要时联网），返回「正文可用」与「是否落盘」两项状态。
///
/// 空正文、书源缺失、权限/网络异常仍然抛出并让共享的所有调用方看到同一个
/// 错误；写缓存失败不抛，交给 [persisted] 区分前台阅读和离线下载。失败的
/// 请求不会留在在途表里，下一次调用会重新发起。
Future<ChapterLinesResult> fetchChapterLines(
  ShelfItem item,
  int index, {
  bool force = false,
}) {
  if (index < 0 || index >= item.chapters.length) {
    return Future<ChapterLinesResult>.value(
      const ChapterLinesResult(lines: <String>[], persisted: false),
    );
  }
  final key = _chapterRequestKey(item, index, force: force);
  final pending = _inflightChapters[key];
  if (pending != null) return pending;

  final target = _targetKey(item, index);
  final seq = ++_targetSeqCounter;
  _latestTargetSeq[target] = seq;
  final version = item.book.isLocal ? null : app.cacheVersionOf(item, index);

  late final Future<ChapterLinesResult> f;
  f = _fetchChapterLines(
    item,
    index,
    requestKey: key,
    target: target,
    seq: seq,
    version: version,
    force: force,
  ).whenComplete(() {
    // 只移除仍指向本次 Future 的登记；并且只移除自己那一代的 target 序号。
    if (identical(_inflightChapters[key], f)) _inflightChapters.remove(key);
    if (_latestTargetSeq[target] == seq) _latestTargetSeq.remove(target);
  });
  _inflightChapters[key] = f;
  return f;
}

Future<ChapterLinesResult> _fetchChapterLines(
  ShelfItem item,
  int index, {
  required String requestKey,
  required String target,
  required int seq,
  required String? version,
  required bool force,
}) async {
  if (item.book.isLocal) {
    final lines = await app.readLocalChapter(
      AppState.localKeyOf(item.book.bookUrl),
      index,
    );
    if (lines.isEmpty) throw StateError('这一章没有内容');
    return ChapterLinesResult(lines: lines, persisted: true);
  }

  if (!force) {
    final cached = await app.readCached(item, index);
    if (cached != null && cached.isNotEmpty) {
      return ChapterLinesResult(
        lines: cached,
        persisted: true,
        fromCache: true,
      );
    }
  }

  List<String> lines;
  if (WenkuBinder.isWenku(item.book)) {
    final ref = WenkuBinder.parseChapterUrl(item.chapters[index].url);
    if (ref == null) throw StateError('章节地址异常');
    lines = await wenku.chapterLines(
      bookId: ref.bookId,
      groupId: ref.groupId,
      chapterId: ref.chapterId,
    );
  } else {
    final src = sources.sourceByUrl(item.book.sourceUrl);
    if (src == null) throw StateError('书源已被删除');
    lines = await sources.loadContent(item.chapters[index], src);
  }
  if (lines.isEmpty) throw StateError('这一章没有内容');

  // 写盘前、提交处、提交后都核对：目标版本没变（没清缓存/换目录），
  // 仍是这个目标最新一次请求，且登录态/规则/章址没有在使用途中变掉。
  bool stillCurrent() {
    if (_latestTargetSeq[target] != seq) return false;
    if (_chapterRequestKey(item, index, force: force) != requestKey) {
      return false;
    }
    if (version != null && app.cacheVersionOf(item, index) != version) {
      return false;
    }
    return true;
  }

  var persisted = false;
  if (version != null && stillCurrent()) {
    persisted = await app.writeCachedGuarded(
      item,
      index,
      lines,
      expectedVersion: version,
      stillValid: stillCurrent,
    );
  }
  return ChapterLinesResult(lines: lines, persisted: persisted);
}

/// 取第 [index] 章正文（必要时联网），并写回缓存。
///
/// 失败时抛异常，由调用方决定是「跳过这一章」还是「整本失败」。
/// 并发的同一章只发一次请求，所有调用方拿到同一份结果（含同一个异常）；
/// 写盘失败也按失败抛出 —— 离线下载不能谎报「已下载」。
Future<List<String>> loadChapterLines(
  ShelfItem item,
  int index, {
  bool force = false,
}) async {
  if (index < 0 || index >= item.chapters.length) {
    return const <String>[];
  }
  final result = await fetchChapterLines(item, index, force: force);
  if (!result.persisted) {
    throw StateError('正文写入缓存失败');
  }
  return result.lines;
}

/// 把一章正文切成朗读用的句子（与正文高亮共用同一个切分函数）。
///
/// [title] 是章节名（阅读页顶部那行「第X章 标题」）。很多书源的正文里
/// 不含这一行，听书就会漏掉标题；传进来后作为首段朗读。正文首行若已经
/// 是同一个标题（多数本地书如此），则不重复插入，避免念两遍。
///
/// 图片段（`image://`）直接跳过：它没有文字可朗读，塞进切分只会被拆成
/// 一堆无意义的碎片。整章都是图片时返回空列表，听书侧会当作「无内容」。
List<String> chapterSpeechSegments(List<String> lines, {String title = ''}) {
  final out = <String>[];
  for (final line in lines) {
    if (isImageLine(line)) continue;
    out.addAll(splitForSpeech(line));
  }
  return withSpokenTitle(out, title);
}