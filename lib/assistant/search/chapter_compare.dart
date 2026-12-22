/// 「盗版站 vs 正版原站」对照。
///
/// 为什么要这一步：盗版镜像会**停更**、会**缺卷**、也会把另一本书的目录
/// 挂到这本书名下。用户看到的第一个信号总是「怎么只有 200 章」或者
/// 「第 30 章的标题对不上」—— 这些都是抓完之后才发现，白等几分钟。
///
/// 这里在**开抓之前**先做一次对照：
///   1. 去权威源（内置番茄 / 七猫优先，其次其它启用源）搜同一本书，读它的
///      目录，拿到真实章数；
///   · 章数比 = 本站章数 / 权威章数。**只用来提示「这站更新慢」，不再一票否决**。
///     正版与盗版的章数本来就可能不一样（盗版延迟更新、还把一卷拆成几十节），
///     硬拿正版章数当标准，只会把「本来就只有 500 章」的好源判死。
///   3. 随机抽 5 章，比标题。标题大面积错位说明这本书的目录根本不是同一本，
///      这才是真正该拦的情况。
///
///
/// 判据只用于「整本抓」。补抓单章（`only`）不跑这套 —— 那时目录已经在书架
/// 里，用户要的是把那几章补齐。
library;

import '../../data/models.dart';
import '../../data/source_repo.dart';
import '../../main.dart' show sources;
import 'chapter_alias.dart' as alias;
import 'toc_reader.dart';

/// 书名/章节标题归一化热路径的静态正则。
final RegExp _kNormRe = RegExp(
  r'[\s\-—_·,，。．.！!？?：:；;（）()\[\]【】《》「」"“”’]',
);

/// 权威源目录快照。
class AuthorityToc {
  final String sourceName;
  final String bookName;
  final String author;
  final int count;
  final List<String> titles;

  const AuthorityToc({
    required this.sourceName,
    required this.bookName,
    this.author = '',
    required this.count,
    required this.titles,
  });
}

/// 一章的抽查结果。
class SampleCheck {
  final int index; // 从 0 起
  final String mine;
  final String theirs;
  final bool hit;

  const SampleCheck(this.index, this.mine, this.theirs, this.hit);
}

/// 对照结论。
class CompareVerdict {
  /// 找不到权威源（没这本 / 网络不通）时为 null —— 此时不拦，只在结果里提一句。
  final AuthorityToc? authority;
  final int scrapedCount;
  final List<SampleCheck> samples;

  /// 【v1.26.97】整本逐章映射的对齐情况。没做映射时为 null。
  ///
  /// 抽样只回答「这书对不对」，映射才回答「差哪几章」。用户真正的动作是
  /// 「第 200 章之后这个站没了，换一个源把后面补上」—— 那需要知道具体缺
  /// 哪些章，而不是知道「抽查 5 处对上 4 处」。
  final alias.ChapterMap? map;

  const CompareVerdict({
    this.authority,
    required this.scrapedCount,
    this.samples = const [],
    this.map,
  });

  double get ratio => authority == null || authority!.count == 0
      ? 1
      : scrapedCount / authority!.count;

  int get hitCount => samples.where((s) => s.hit).length;

  /// 「别扒了」。
  ///
  /// 【v1.30.5】只保留一条硬判据：**抽查标题大面积错位**。
  /// 以前还有「章数不到权威源 70% 就拦」，实测是误杀的主因 ——
  /// 用户碰到的书正版 700+ 章、盗版正文只有 500 多章（还没算把一卷拆成
  /// 几十节的那种），比例天然低于 0.7，于是一个能读的源被判死，接着工具
  /// 反过来去「凑」正版的章数，越凑越乱。章数差异改成 [short] 提醒，
  /// 让用户自己判断这本是不是就这么多章。
  bool get blocked {
    final a = authority;
    if (a == null || a.count < 30) return false;
    // 标题都对不上，说明挂的是别人的目录 —— 这个必须拦。
    if (samples.length >= 4 && hitCount * 2 < samples.length) return true;
    return false;
  }

  /// 放行但要提醒（盗版更新慢、少几十章是常态）。
  bool get short => authority != null && !blocked && ratio < Compare.warnRatio;

  String get summary {
    final a = authority;
    if (a == null) return '没有可供对照的权威目录（没搜到这本），本次跳过章数对照。';
    final pct = (ratio * 100).round();
    final buf = StringBuffer(
      '对照「${a.sourceName}」：它 ${a.count} 章，本站 $scrapedCount 章（$pct%）。',
    );
    if (samples.isNotEmpty) {
      buf.write('抽查 ${samples.length} 章、对上 $hitCount 章');
      final bad = samples.where((s) => !s.hit).take(3).toList();
      if (bad.isNotEmpty) {
        buf.write('：');
        buf.write(
          bad
              .map(
                (s) =>
                    '第 ${s.index + 1} 章「${_clip(s.mine)}」vs「${_clip(s.theirs)}」',
              )
              .join('；'),
        );
      }
      buf.write('。');
    }
    final m = map;
    if (m != null && m.unmapped.isNotEmpty) {
      final head = m.unmapped.take(5).map((i) => i + 1).join('、');
      buf.write(
        '逐章映射：${m.aligned} 章有对应，${m.unmapped.length} 章对不上'
        '（第 $head 章${m.unmapped.length > 5 ? ' 等' : ''}）。',
      );
    }
    return buf.toString();
  }

  static String _clip(String s) =>
      s.length <= 18 ? s : '${s.substring(0, 18)}…';
}

class Compare {
  Compare._();

  /// 【v1.30.5】保留常量但**不再参与拦截**：它现在只用于说明文案里
  /// 「差得多不多」。真正的一票否决改由 [CompareVerdict.blocked] 里的
  /// 标题抽查承担，理由见那里的注释。
  static const double blockRatio = 0.70;

  /// 90% 以下提醒「这站更新慢」。
  static const double warnRatio = 0.90;

  /// 抽查几章。
  static const int sampleCount = 5;

  static String _norm(String s) =>
      s.toLowerCase()
      // 引号类字符也一并去掉；原串里放 `\'` 会把原始字符串截断，这里只留双引号
      .replaceAll(_kNormRe, '');

  /// 标题是否算对上：去掉标点/序号后互相包含，或者字面重合度过半。
  ///
  /// 【v1.26.97】改用 `chapter_alias.aliasHit`：原实现把「同一章」的判据压在
  /// 整串上，于是「第12章 X」和「第十二章 X」永远对不上（章号写法不同就等于
  /// 标题不同），而盗版站恰恰最爱改写章号写法。新实现先把章号剥掉再比纯标题，
  /// 并保留双向包含与字面重合兜底。参考实现见 `ma6254/FictionDown` 的
  /// `matching.TitleAlias()` + `download.go` 双路 `Contains`。
  static bool titleMatch(String a, String b) => alias.aliasHit(a, b);

  /// 去权威源找这本书。
  ///
  /// 只认「书名对得上」的结果：搜索结果里同名书一堆，随便拿一本的目录来对照
  /// 比不对照更糟。作者能对上时优先。
  static Future<AuthorityToc?> findAuthority(
    String title, {
    String? author,
    Duration budget = const Duration(seconds: 25),
  }) async {
    final t = _norm(title);
    if (t.length < 2) return null;
    final deadline = DateTime.now().add(budget);

    // 优先内置官方源：它们的目录最全、更新最快。
    final pool = <BookSource>[
      for (final s in sources.all)
        if (s.url == SourceRepo.fanqieSourceUrl ||
            s.url == SourceRepo.qimaoSourceUrl)
          s,
      for (final s in sources.enabledOf(MediaKind.novel))
        if (s.url != SourceRepo.fanqieSourceUrl &&
            s.url != SourceRepo.qimaoSourceUrl)
          s,
    ];
    final tried = <String>{};
    var attempts = 0;
    for (final src in pool) {
      if (attempts >= 4 || DateTime.now().isAfter(deadline)) break;
      if (!tried.add(src.url)) continue;
      attempts++;
      try {
        final books = await sources
            .searchOne(src, title)
            .timeout(const Duration(seconds: 10));
        Book? best;
        var bestScore = 0;
        for (final b in books) {
          final n = _norm(b.name);
          var sc = 0;
          if (n == t) {
            sc = 100;
          } else if (n.contains(t) || t.contains(n)) {
            sc = 60;
          } else {
            continue;
          }
          if (author != null &&
              author.trim().isNotEmpty &&
              b.author.contains(author.trim())) {
            sc += 30;
          }
          if (sc > bestScore) {
            bestScore = sc;
            best = b;
          }
        }
        if (best == null) continue;
        final toc = await sources
            .loadToc(best, src)
            .timeout(const Duration(seconds: 12));
        if (toc.length < 10) continue;
        return AuthorityToc(
          sourceName: src.name,
          bookName: best.name,
          author: best.author,
          count: toc.length,
          titles: [for (final c in toc) c.name],
        );
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// 抽查：取 5 个位置，和权威目录的位置比标题。
  ///
  /// [map] 由调用方传进来复用时不再重算；不传就自己建一份（单独调用的场合）。
  static List<SampleCheck> sample(
    List<TocEntry> mine,
    AuthorityToc auth, [
    alias.ChapterMap? map,
  ]) {
    if (mine.isEmpty || auth.titles.isEmpty) return const [];
    final out = <SampleCheck>[];
    final n = sampleCount;

    // 【v1.26.97】先做整本逐章映射，再按映射抽查。
    //
    // 老实现按**比例**折算两边位置：盗版站少 200 章，那么在 80% 处它对的是
    // 权威源 80% 处，中间 160 章的差值均匀摊到每处 —— 于是「只少末尾新章」
    // 的正常站会被判成「全书错位、挂错了书」。实测：88% 的章数、前 88% 内容
    // 完全一致的一本，抽查 5 处对上 2 处，直接被拦下不让抓。
    //
    // 逐章映射（`chapter_alias.buildChapterMap`）是按章号 + 标题逐条锁的，
    // 章数差多少都不影响前面对齐。抽查搭在它上面：映射到哪就比哪。
    final m = map ?? alias.buildChapterMap(mine, auth.titles);

    for (var k = 0; k < n; k++) {
      // 从 5% 到 95% 均匀取，避开首末章（首章常是「序章」，末章常是「上架感言」）
      final frac = 0.05 + 0.9 * (k / (n - 1));
      final i = (frac * (mine.length - 1)).round();
      final j = m.pairs[i];
      if (j == null) {
        // 这一章没映射上 —— 要么本站多出来（抢先章），要么标题被改写太狠。
        // 记一条未命中，但把「对着谁」写成空，报告里不说「对不上某某标题」，
        // 免得用户以为原站那一章叫这个名字。
        out.add(SampleCheck(i, mine[i].title, '', false));
        continue;
      }
      out.add(SampleCheck(i, mine[i].title, auth.titles[j], true));
    }
    return out;
  }

  /// 一步到位：找权威源 → 抽查 → 出结论。找不到权威源时返回空结论（不拦）。
  static Future<CompareVerdict> check({
    required String title,
    String? author,
    required List<TocEntry> toc,
  }) async {
    final auth = await findAuthority(title, author: author);
    if (auth == null) {
      return CompareVerdict(authority: null, scrapedCount: toc.length);
    }
    final map = alias.buildChapterMap(toc, auth.titles);
    return CompareVerdict(
      authority: auth,
      scrapedCount: toc.length,
      samples: sample(toc, auth, map),
      map: map,
    );
  }
}
