/// 分卷目录的「展开」逻辑（纯函数，不碰网络，可单测）。
///
/// 【为什么要单独一个文件】
/// 老站（尤其出版向、以及把目录做成折叠面板的站）的目录页长这样：
///
/// ```
/// 第一卷 龙城
/// 第二卷 雪原
/// 第三卷 归途
/// ```
///
/// 章节全在各自的卷页里。只读目录页，认出来的是三个「卷名」，照它扒，
/// 一章正文都抽不到。
///
/// 还有一种更容易骗过判据的：**只有第一卷的章节渲染在目录页上**，
/// 后两卷只有一个空标题（其余卷走 AJAX / 折叠后懒加载）：
///
/// ```
/// 第一卷 龙城     ← 下面跟着 50 章
/// 第二卷 雪原     ← 下面一个章节都没有
/// 第三卷 归途     ← 下面一个章节都没有
/// ```
///
/// 【v1.26.99】「只抓到第一卷就停了」的根因就在第二种：旧判据是
/// `volumes.length * 2 >= entries.length`（卷要占条目一半以上才认作分卷目录）。
/// 上例是 3 卷 + 50 章，3*2=6 < 53，判据不成立 → 不展开 → 做出来的书只有
/// 第一卷的 50 章。判据必须看「**哪些卷下面没有章节**」，而不是数比例。
///
/// 这里只做三件不依赖网络的事：
///   1. [planVolumeExpansion]：判断这页是不是分卷目录、该展开哪几卷、按什么顺序；
///   2. [mergeVolumeExpansion]：把抓回来的「卷页章节」按卷序接回目录；
///   3. 顺手做去重、以及「卷页里又出现卷名链接就不递归」的过滤。
library;

import '../search/toc_reader.dart';

/// 一次分卷展开的方案。
class VolumePlan {
  const VolumePlan({
    required this.isVolumeToc,
    this.volumesToExpand = const [],
    this.totalVolumes = 0,
    this.truncated = false,
    this.reason = '',
  });

  /// 这页是不是「分卷目录」（需要展开卷页才拿得到章节）。
  final bool isVolumeToc;

  /// 要展开的卷，**已按卷号正序**排好（新卷在上的站也能翻正）。
  final List<TocEntry> volumesToExpand;

  /// 目录页上认到的卷总数（可能大于 [volumesToExpand]，见 [truncated]）。
  final int totalVolumes;

  /// 卷数超过上限被截断了 —— 调用方要把这件事**如实写进 message**，
  /// 不能让用户以为整本都在。
  final bool truncated;

  /// 判定的中文理由，直接拼进工具的 note。
  final String reason;
}

/// 一卷在目录页上「现成的章节数」（按 DOM 位置归属：卷名之后的章节算这一卷）。
Map<String, int> _inlineCounts(List<TocEntry> entries, List<bool> isVol) {
  final counts = <String, int>{};
  String? cur;
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    if (isVol[i]) {
      cur = e.url;
      counts.putIfAbsent(cur, () => 0);
      continue;
    }
    if (cur != null) counts[cur] = (counts[cur] ?? 0) + 1;
  }
  return counts;
}

/// 判断这页是不是分卷目录，并给出要展开的卷（正序）。
///
/// [maxVolumes] 是硬上限：分卷站常见几十卷，旧实现写死 24，第 25 卷之后
/// 静默消失。现在放到 200，真截断了就置 [VolumePlan.truncated] 让调用方说明。
VolumePlan planVolumeExpansion(List<TocEntry> entries, {int maxVolumes = 200}) {
  if (entries.isEmpty) return const VolumePlan(isVolumeToc: false);

  // 整页目录只分类一次：过去在 chapterUrls / volumes / inlineCounts 里对每条
  // 标题重复调 3 次 isVolumeTitle，2700 条目录光分类就要 20ms+。现在交给
  // Rust 批量分类（失败自动回落 Dart），同一份结果贯穿整个规划流程。
  final classes = classifyTocTitles([for (final e in entries) e.title]);
  final isVol = [for (final c in classes) c.isVolume];

  // 【v1.29.2】同名卷只算一卷：分页目录的每页顶部都会重印一遍卷名。
  // 卷条目 URL 与章节「平级」的，本身就是一条章节（不是卷页）。
  final chapterUrls = [
    for (var i = 0; i < entries.length; i++)
      if (!isVol[i]) entries[i].url,
  ];
  final volumes = <TocEntry>[];
  final volOrds = <int?>[];
  final volTitles = <String>{};
  for (var i = 0; i < entries.length; i++) {
    if (!isVol[i]) continue;
    final e = entries[i];
    if (!volTitles.add(e.title.trim())) continue;
    if (_siblingOfChapters(e.url, chapterUrls)) continue;
    volumes.add(e);
    volOrds.add(classes[i].ordinal);
  }
  if (volumes.isEmpty) return const VolumePlan(isVolumeToc: false);

  final counts = _inlineCounts(entries, isVol);
  final withChapters = volumes.where((v) => (counts[v.url] ?? 0) > 0).length;

  // ① 整页只有卷名（章节全在卷页里）。
  //    注意不能写成 `entries.length == volumes.length`：同名卷去重后 volumes
  //    会比 entries 少，重复印卷名 / 单卷多页重印时会被误判成「不是分卷目录」。
  final onlyVolumeTitles = isVol.every((v) => v);
  // ② 部分卷下面有章节、部分卷下面是空的 —— 目录页只渲染了其中几卷。
  //    这是「只抓到第一卷就停了」的那一类，旧的比例判据恰好把它排除。
  final partial = withChapters > 0 && withChapters < volumes.length;
  // ③ 老判据（卷占比过半）保留：纯分卷站、或卷名远多于散章的站。
  final ratioGate = volumes.length >= 2 && volumes.length * 2 >= entries.length;

  if (!onlyVolumeTitles && !partial && !ratioGate) {
    return const VolumePlan(isVolumeToc: false);
  }

  final ordered = _sortVolumesAscending(volumes, volOrds);
  final take = ordered.length > maxVolumes ? maxVolumes : ordered.length;
  final reason = switch (true) {
    _ when onlyVolumeTitles => '目录页只列了 ${volumes.length} 个卷名，章节在卷页里，已逐卷展开',
    _ when partial =>
      '目录页只渲染了 $withChapters/${volumes.length} 卷的章节，'
          '其余卷已到卷页里展开（否则会只剩前几卷）',
    _ => '分卷目录：${volumes.length} 卷已逐卷展开',
  };
  return VolumePlan(
    isVolumeToc: true,
    volumesToExpand: ordered.take(take).toList(growable: false),
    totalVolumes: volumes.length,
    truncated: ordered.length > maxVolumes,
    reason: reason,
  );
}

/// 「卷条目」的 URL 是不是和章节 URL 平级（同一父目录、同一层）。
///
/// 真·卷页的地址通常是章节的**祖先**（`/v1/` ← `/v1/1.html`），
/// 而 readnovel 那种「把每一章都写成第X卷…」的站，两者是 `/chapter/A/B`
/// 与 `/chapter/A/C` —— 平级。平级的「卷」是一条章节，不能拿去当目录展开。
bool _siblingOfChapters(String url, List<String> chapterUrls) {
  if (url.isEmpty || chapterUrls.isEmpty) return false;
  final u = Uri.tryParse(url);
  if (u == null || u.path.isEmpty) return false;
  final parent = _parentPath(u.path);
  for (final c in chapterUrls) {
    final cu = Uri.tryParse(c);
    if (cu == null || cu.host != u.host) continue;
    if (cu.path == u.path) continue;
    // 卷页是章节的**祖先**（`/v1/` ← `/v1/1.html`）：这是真分卷站，放行。
    if (cu.path.startsWith(u.path)) return false;
    if (_parentPath(cu.path) == parent && _depth(cu.path) == _depth(u.path)) {
      return true;
    }
  }
  return false;
}

String _parentPath(String p) {
  final i = p.lastIndexOf('/');
  return i <= 0 ? '/' : p.substring(0, i);
}

int _depth(String p) => '/'.allMatches(p).length;

/// 把卷页展开的结果接回目录，**并且同步 `entries` 与 `seen` 两个集合**。
///
/// 【为什么不能直接 `entries.clear()..addAll(merged)`】两个真坑，都在调用点：
///
///   1. [mergeVolumeExpansion] 在「一卷都没换成」时**原样返回同一个列表**
///      （见它的两处 `return entries`）。这时 `merged.length` 是**含卷名**的
///      条目数，而调用点的闸门比的是 `before`（不含卷名的章节数），
///      `merged.length > before` 于是一卷都没换成的场景也恒成立 ——
///      `clear()` 之后 `addAll(自己)` 加进去的是空列表 → **目录被清空**。
///      表现：「6 个卷页全 403」时报「这个页面里没认出章节链接」，而不是
///      「N 个卷页抓取失败，暂时只有目录页上现成的章节」。
///   2. 替换之后 `seen`（收录 URL 的去重集）还停在**替换前**的 URL 上。
///      随后 `findTocPages` 顺着首页的分页地址继续抓，分页页上出现的正是
///      已经由卷页收进来的同一批 URL，去重挡不住 → 同一章在目录里出现两次
///      → 720 章的书变成 840 章，中间还重复几十章。
///
/// [entries] 被就地改写、[seen] 被就地换成「新章节表里的全部 URL」——
/// 调用点里的闭包捕获的是同一个列表，不能换对象。
///
/// 返回 true 表示这次**真的**采用了卷页的章节（调用方据此决定要不要写 note）。
bool adoptVolumeExpansion(
  List<TocEntry> entries,
  Set<String> seen,
  VolumePlan plan,
  Map<String, List<TocEntry>> chaptersByVolumeUrl,
) {
  final classes = classifyTocTitles([for (final e in entries) e.title]);
  final before = classes.where((c) => !c.isVolume).length;
  final merged = mergeVolumeExpansion(entries, plan, chaptersByVolumeUrl);
  // identical：一卷都没换成 → 原样返回，绝不能 clear+addAll（会把目录清空）。
  if (identical(merged, entries) || merged.length <= before) return false;
  entries
    ..clear()
    ..addAll(merged);
  // 去重集必须跟着换成新章节表，否则分页页会把卷页章节再收一遍。
  seen
    ..clear()
    ..addAll([for (final e in entries) e.url]);
  return true;
}

/// 把卷按卷号正序排（新卷在上的站：`第三卷 / 第二卷 / 第一卷` → 翻正）。
///
/// 只要有一卷认不出卷号就**不动**：宁可保持 DOM 顺序，也别凭半个序号乱排。
/// 顺序本来就正序时原样返回（不制造无谓的重排）。
List<TocEntry> _sortVolumesAscending(List<TocEntry> vols, [List<int?>? preOrds]) {
  final ords = (preOrds != null && preOrds.length == vols.length)
      ? preOrds
      : [for (final v in vols) chapterOrdinal(v.title)];
  if (ords.any((o) => o == null)) return vols;
  var ascending = true;
  for (var i = 1; i < ords.length; i++) {
    if (ords[i]! <= ords[i - 1]!) {
      ascending = false;
      break;
    }
  }
  if (ascending) return vols;
  final pairs =
      [
        for (var i = 0; i < vols.length; i++)
          (ord: ords[i]!, at: i, entry: vols[i]),
      ]..sort((a, b) {
        final c = a.ord.compareTo(b.ord);
        return c != 0 ? c : a.at.compareTo(b.at);
      });
  return [for (final p in pairs) p.entry];
}

/// 把「卷页里抓到的章节」按卷序接回目录，返回最终的章节表。
///
/// [chaptersByVolumeUrl]：卷 url → 该卷的章节（卷页里再出现的卷名由这里过滤）。
///
/// 【怎么合并不丢东西】
///   · 某卷拿到了章节 → 用卷页的章节，**目录页上那一小截同卷章节丢掉**（重复）；
///   · 某卷没抓到 / 抓到的比目录页上现成的还少 → 保留目录页上的现成章节；
///   · 卷名本身不进章节表（它不是章），但**卷的顺序决定章节的顺序** ——
///     输出按 [VolumePlan.volumesToExpand] 的正序走，所以「新卷在上」的站
///     也能翻正；超出上限没展开的卷按 DOM 顺序接在后面；
///   · 第一个卷名之前的散章（序章、番外）原样留在最前面。
List<TocEntry> mergeVolumeExpansion(
  List<TocEntry> entries,
  VolumePlan plan,
  Map<String, List<TocEntry>> chaptersByVolumeUrl,
) {
  if (!plan.isVolumeToc) return entries;

  final classes = classifyTocTitles([for (final e in entries) e.title]);
  final isVol = [for (final c in classes) c.isVolume];

  // 按 DOM 顺序分组：卷前散章 + 每卷下面现成的章节。
  final loose = <TocEntry>[];
  final inlineByVolume = <String, List<TocEntry>>{};
  final domVolumes = <TocEntry>[];
  final domSeen = <String>{};
  String? cur;
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    if (isVol[i]) {
      cur = e.url;
      if (domSeen.add(cur)) {
        domVolumes.add(e);
        inlineByVolume[cur] = <TocEntry>[];
      }
      continue;
    }
    if (cur == null) {
      loose.add(e);
    } else {
      (inlineByVolume[cur] ??= <TocEntry>[]).add(e);
    }
  }

  // 哪些卷用「卷页抓到的」替换掉目录页上的现成章节。
  final replaced = <String>{};
  for (final v in plan.volumesToExpand) {
    final got = chaptersByVolumeUrl[v.url];
    if (got == null || got.isEmpty) continue;
    // 卷页解析出问题（比如只认到「最新章节」那一小块）时，别拿它盖掉更多的现成章节。
    if (got.length < (inlineByVolume[v.url]?.length ?? 0)) continue;
    replaced.add(v.url);
  }
  if (replaced.isEmpty) return entries;

  final out = <TocEntry>[];
  final seen = <String>{};
  void add(TocEntry e) {
    if (e.url.isEmpty) return;
    if (!seen.add(e.url)) return;
    out.add(TocEntry(title: e.title, url: e.url, index: out.length));
  }

  for (final e in loose) {
    add(e);
  }
  // 展开顺序由 plan 决定（正序），没进 plan 的卷按 DOM 顺序接在后面。
  final planned = {for (final v in plan.volumesToExpand) v.url};
  final ordered = [
    ...plan.volumesToExpand,
    for (final v in domVolumes)
      if (!planned.contains(v.url)) v,
  ];
  for (final v in ordered) {
    if (replaced.contains(v.url)) {
      final got = chaptersByVolumeUrl[v.url]!;
      final gotClasses = classifyTocTitles([for (final c in got) c.title]);
      for (var i = 0; i < got.length; i++) {
        // 卷页里又出现卷名链接：不递归、不当章节（否则会把整站抓成一本书）。
        if (gotClasses[i].isVolume) continue;
        add(got[i]);
      }
    } else {
      for (final c in inlineByVolume[v.url] ?? const <TocEntry>[]) {
        add(c);
      }
    }
  }
  return out;
}
