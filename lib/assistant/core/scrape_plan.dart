/// AI 助手 · 扒书四步状态机（纯 Dart，无 Flutter / 无网络依赖）
///
/// 【为什么要有一个状态机】
/// 用户给的书本来就要走这条固定的四步：
///   ① 问清是哪本书（作者 / 章数 / 字数）→ ② 找到一个站、把链接交给用户点开确认
///   → ③ 用户说「对」就直接扒、扒完入书架 → ④ 请用户校对，对就换封面、不对就换站再扒。
///
/// 光靠提示词写一遍不够 —— 实测模型会「一边搜书源、一边上网搜」两路并发（双倍请求、
/// 双倍等待），或者在用户已经点过某个站之后**又去找第二个站**。所以把进度落成一个
/// 短状态：工具能写（`scrape_plan`）、提示词能读（`stageBrief`），每一轮只做下一步。
///
/// 这里全是不碰 I/O 的纯函数 + 一个进程内会话级容器，方便单测直接断言文案。
library;

import 'dart:collection';

/// 扒书走到哪一步了。
enum ScrapeStage {
  /// 还没开始（连书名都没确认）。
  idle,

  /// 已给书名，正在问作者 / 章数 / 字数，等用户回。
  verifying,

  /// 已找到候选站，等用户点开链接确认「对不对」。
  siteProposed,

  /// 用户确认了，正在扒。
  scraping,

  /// 已入库，等用户去书架校对。
  awaitingProof,

  /// 用户说「对」，这本收工（接下来只剩换封面）。
  done,
}

/// 一个会话内的扒书进度。
///
/// 放在 [ScrapePlanStore] 里的会话级容器 —— 不跟随单轮对话（Turn）生死，
/// 否则「用户回了一句『对』」就找不到上一轮记下的那个站了。
class ScrapeSession {
  ScrapeSession({
    this.bookName = '',
    this.author,
    this.chapterCount,
    this.wordCount,
    this.siteUrl,
    this.tocUrl,
    this.bookId,
    this.stage = ScrapeStage.idle,
    Set<String>? rejectedSites,
  }) : rejectedSites = rejectedSites ?? <String>{};

  /// 书名（用户给的原话整串）。
  String bookName;
  String? author;

  /// 用户说的「大概多少章」。
  int? chapterCount;

  /// 用户说的「大概多少字」，原样存（「三百万」「120万字」这类）。
  String? wordCount;

  /// 候选站的**详情页**地址（给用户点开确认的就是这个）。
  String? siteUrl;

  /// 目录页地址（`scrape_book` 的 `toc_url`）。
  String? tocUrl;

  /// 扒完入库后的书架 id。
  String? bookId;

  ScrapeStage stage;

  /// 用户说过「不对」的站，不许再提（按 host 去重）。
  final Set<String> rejectedSites;

  /// 是否已经问齐了三个确认项（作者 / 章数 / 字数里至少两样＋书名）。
  bool get hasEnoughDetail =>
      bookName.trim().isNotEmpty &&
      ((author?.trim().isNotEmpty ?? false) ||
          chapterCount != null ||
          (wordCount?.trim().isNotEmpty ?? false));

  Map<String, dynamic> toData() => {
    'bookName': bookName,
    'author': ?author,
    'chapterCount': ?chapterCount,
    'wordCount': ?wordCount,
    'siteUrl': ?siteUrl,
    'tocUrl': ?tocUrl,
    'bookId': ?bookId,
    'stage': stage.name,
    'rejectedSites': rejectedSites.toList(),
  };
}

/// 每个阶段给模型看的一句话 —— **只写下一步做什么**，不列全流程。
///
/// 写全流程会让弱模型「跳步」（比如在还等用户确认时就开扒）；只写下一步，
/// 它照着做就行。每句都带「下一步」，方便模型把这句话直接念给用户。
String stageBrief(ScrapeSession s) {
  final name = s.bookName.trim().isEmpty ? '这本书' : '《${s.bookName.trim()}》';
  switch (s.stage) {
    case ScrapeStage.idle:
      return '扒书还没开始：下一步先问用户要扒哪本（书名），'
          '拿到后调 `scrape_plan`（action=set, stage=verifying）记下来，'
          '再一次问清作者 / 章数 / 字数。';
    case ScrapeStage.verifying:
      return '正在确认书目：下一步等用户回作者 / 大概章数 / 大概字数；'
          '回齐后调 `scrape_plan`（stage=site_proposed），'
          '再用 `web_search`（或直接 `web_fetch` 打开搜索页）找一个站。'
          '**信息不全就不要开搜** —— 搜到同名书扒错，代价比多问一句大得多。';
    case ScrapeStage.siteProposed:
      final url = s.siteUrl?.trim();
      return '已找到候选站${url == null || url.isEmpty ? '' : '（$url）'}：'
          '下一步把**链接原样**发给用户，请他点进去看是不是这本书，然后就停下等回复。'
          '这一轮**不要**再用 `web_search` / `web_fetch` 去找第二个站；'
          '他说「对」就用 `scrape_book`（先 dry_run=true 验 3 章）直接开扒。';
    case ScrapeStage.scraping:
      return '正在扒$name：下一步调 `scrape_book`（先 dry_run=true 验 3 章，'
          '验过 dry_run=false 抓全书）；扒完调 `audit_book_chapters` 比对'
          '目录章数与书架章数，再交给用户校对。**不要再回头找别的站。**';
    case ScrapeStage.awaitingProof:
      return '$name已入书架：下一步先调 `audit_book_chapters` 把'
          '「目录 N 章 / 书架 M 章」念给用户，再请他去书架点开校对。'
          '他说「对」就调 `propose_book_covers` 拿内置源封面候选；'
          '他说「不对」就调 `scrape_plan`（action=reject_site）记下这个站、换**另一个**站。';
    case ScrapeStage.done:
      return '$name已交付：下一步用 `propose_book_covers` 找几张封面给用户挑，'
          '不要自己决定用哪张。用户要换书就调 `scrape_plan`（action=reset）重新开始。';
  }
}

/// 第 1 步要问的话：作者 / 章数 / 字数**一次问全**，不要挤牙膏。
String askDetailPrompt(ScrapeSession s) {
  final name = s.bookName.trim().isEmpty ? '这本书' : '《${s.bookName.trim()}》';
  final known = <String>[
    if (s.author?.trim().isNotEmpty ?? false) '作者「${s.author!.trim()}」',
    if (s.chapterCount != null) '大约 ${s.chapterCount} 章',
    if (s.wordCount?.trim().isNotEmpty ?? false) '大约 ${s.wordCount!.trim()}',
  ];
  final knownNote = known.isEmpty ? '' : '（你已经说了${known.join('、')}，差的我补上就行）';
  return '要扒$name$knownNote，先跟你确认三件事，免得扒错：\n'
      '① 作者是谁？② 大概多少章？③ 大概多少字？\n'
      '一次答齐就行，我记下来再去找站。';
}

/// 用户这一轮回的信息，是不是**同一本**书。
///
/// 宁可判「同一本」（少问一句），也不要因为一个字段对不上就把用户已经确认过的书丢掉；
/// 但「作者明显不同 **且** 章数差一倍」时一定判 false —— 那是两本书。
bool sameBook(ScrapeSession s, {String? author, int? chapters, String? name}) {
  final curName = _norm(s.bookName);
  final inName = _norm(name ?? '');
  if (inName.isNotEmpty && curName.isNotEmpty && inName == curName) {
    return true;
  }
  // 书名包含关系（用户常省掉副标题）也算同一本。
  if (inName.length >= 4 &&
      curName.length >= 4 &&
      (inName.contains(curName) || curName.contains(inName))) {
    return true;
  }
  bool? authorSame;
  final curAuthor = _norm(s.author ?? '');
  final inAuthor = _norm(author ?? '');
  if (inAuthor.isNotEmpty && curAuthor.isNotEmpty) {
    authorSame = inAuthor == curAuthor;
    if (authorSame) return true;
  }
  bool? chapterNear;
  if (chapters != null && (s.chapterCount ?? 0) > 0) {
    final base = s.chapterCount!.toDouble();
    final diff = (chapters - base).abs() / base;
    // 5% 以内算同一本（用户报的章数本来就是估的）。
    if (diff <= 0.05) return true;
    chapterNear = diff < 0.5;
    // 作者不同 **且** 章数差一倍 → 明确是两本书。
    if (authorSame == false && !chapterNear) return false;
  }
  if (authorSame == false && chapters != null && (s.chapterCount ?? 0) > 0) {
    final ratio = chapters / s.chapterCount!;
    if (ratio >= 1.8 || ratio <= 1 / 1.8) return false;
  }
  return true;
}

/// 这个站是不是被用户否过的。
///
/// 按 **host** 比：用户否掉 `a.com` 之后，`https://a.com/book/123`、
/// `https://www.a.com/x` 都不许再提。
bool isRejected(ScrapeSession s, String url) {
  final host = _hostOf(url);
  if (host.isEmpty) return false;
  for (final r in s.rejectedSites) {
    if (_hostOf(r) == host) return true;
  }
  return false;
}

/// 用户这一轮是不是在说「上网找，别用内置书源」。
///
/// 用在 `search_novels` 入口做**软拦**：不是硬拒绝合法用法，而是「这轮他说的是上网，
/// 就别两路并发」。所以判定要保守 —— 提到「书源」而没提「不用 / 别用」时一律 false。
bool userWantsWebOnly(String? userText) {
  final t = (userText ?? '').trim();
  if (t.isEmpty) return false;

  // 先看「明确排除内置源」的组合：这些含「书源」二字也必须判 true。
  const excludes = [
    '不用内置',
    '不要内置',
    '别用内置',
    '不内置',
    '别用书源',
    '不要书源',
    '不用书源',
    '别开书源',
    '不要开书源',
    '别用内置源',
    '不靠书源',
  ];
  for (final e in excludes) {
    if (t.contains(e)) return true;
  }

  // 只是提到书源（「网上有什么书源」「书源里搜一下」）→ 不是「只上网」。
  if (t.contains('书源')) return false;

  const webWords = [
    '上网',
    '网上',
    '网搜',
    '网上搜',
    '联网找',
    '联网搜',
    '上网找',
    '上网扒',
    '网上扒',
    '帮我扒',
    '扒下来',
  ];
  for (final w in webWords) {
    if (t.contains(w)) return true;
  }
  return false;
}

/// 会话级容器：一个会话一份 [ScrapeSession]。
///
/// 只留最近 8 个会话（内存里的一点点字符串，不值得为它做持久化；
/// 进程重启后重新问一遍书名也没关系）。
class ScrapePlanStore {
  ScrapePlanStore._();

  static final ScrapePlanStore instance = ScrapePlanStore._();
  static const int _keep = 8;

  final LinkedHashMap<String, ScrapeSession> _bySession = LinkedHashMap();

  String _key(String? sessionId) =>
      (sessionId == null || sessionId.trim().isEmpty) ? '_default' : sessionId;

  /// 取（没有就新建一个 idle 的空进度）。
  ScrapeSession of(String? sessionId) {
    final k = _key(sessionId);
    final hit = _bySession.remove(k);
    final s = hit ?? ScrapeSession();
    _bySession[k] = s; // 移到最后 = 最近使用
    while (_bySession.length > _keep) {
      _bySession.remove(_bySession.keys.first);
    }
    return s;
  }

  /// 只读一眼：没有记录或还在 idle 时返回 null（提示词里不必塞一段「还没开始」）。
  ScrapeSession? peek(String? sessionId) {
    final s = _bySession[_key(sessionId)];
    if (s == null || s.stage == ScrapeStage.idle) return null;
    return s;
  }

  /// 重开（用户换书 / 说「不扒了」）。
  void reset(String? sessionId) => _bySession.remove(_key(sessionId));

  /// 单测用：清空全部。
  void clearAll() => _bySession.clear();
}

/// 阶段名 ↔ 枚举。工具参数里两种写法都认（`site_proposed` 与 `siteProposed`）。
ScrapeStage? parseStage(String? raw) {
  final t = (raw ?? '')
      .trim()
      .toLowerCase()
      .replaceAll('_', '')
      .replaceAll('-', '');
  if (t.isEmpty) return null;
  for (final s in ScrapeStage.values) {
    if (s.name.toLowerCase() == t) return s;
  }
  switch (t) {
    case 'sitenproposed':
    case 'siteproposed':
    case 'proposed':
    case 'waitconfirm':
    case 'confirm':
      return ScrapeStage.siteProposed;
    case 'awaitproof':
    case 'audit':
    case 'proof':
      return ScrapeStage.awaitingProof;
  }
  return null;
}

/// 去掉空白与常见标点，用于「作者 / 书名」比对。
String _norm(String s) => s.trim().toLowerCase().replaceAll(
  RegExp(r'[\s·．.、，,：:；;（）()\[\]【】「」《》\-—_/]'),
  '',
);

/// 从地址里取 host（无 scheme 也认，去 `www.` 与端口）。
String _hostOf(String raw) {
  var t = raw.trim().toLowerCase();
  if (t.isEmpty) return '';
  final schemeAt = t.indexOf('://');
  if (schemeAt >= 0) t = t.substring(schemeAt + 3);
  for (final sep in ['/', '?', '#']) {
    final i = t.indexOf(sep);
    if (i >= 0) t = t.substring(0, i);
  }
  final colon = t.indexOf(':');
  if (colon >= 0) t = t.substring(0, colon);
  if (t.startsWith('www.')) t = t.substring(4);
  return t;
}
