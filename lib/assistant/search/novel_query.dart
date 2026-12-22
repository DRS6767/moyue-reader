/// 书名与章节的「同书同章」判定 + 检索降级变体。
///
/// 这套东西解决两个真实问题：
/// 1. **搜不到**：源站的搜索只认整串子串，用户书名带副标题、带「全文阅读」、
///    带一个「的」，就会一个结果都没有。降级变体按「去副标题 → 去尾缀 →
///    去标点」逐级放宽。
/// 2. **补章对不齐**：A 站缺第 137 章，B 站有，但两边标题写法不同
///    （`第137章 夜行` vs `137 夜行`）。这里按「章号优先、标题主干兜底」判定。
library;

/// 检索降级变体热路径的静态正则（每次现编会拖慢整批搜索候选打分）。
final RegExp _kSubtitleRe = RegExp(r'[：:（(]|——|\s-\s|\s\|\s');
final RegExp _kStripPunctRe =
    RegExp(r'[\s，。、！？：；""《》〈〉·\-—_（）()\[\]【】]');
final RegExp _kNormRe = RegExp(r'[\s《》〈〉·・_\-—–（）()\[\]【】:：,，.。!！?？]');
final RegExp _kChapterNoRe = RegExp(r'第\s*(\d{1,5})\s*[章节回]');
final RegExp _kBareNoRe = RegExp(r'^(\d{1,5})\s*[.、,，:：\s]');
final RegExp _kStemPrefixRe = RegExp(r'^第\s*\d{1,5}\s*[章节回]\s*');
final RegExp _kStemBareRe = RegExp(r'^\d{1,5}\s*[.、,，:：]?\s*');

class NovelQuery {
  NovelQuery._();

  /// 检索降级变体（含原文，按「越接近原文越靠前」排序，已去重）。
  static List<String> variants(String raw) {
    final out = <String>[];
    void add(String? s) {
      final t = (s ?? '').trim();
      if (t.length < 2) return;
      if (out.contains(t)) return;
      out.add(t);
    }

    final base = stripWraps(raw);
    add(base);
    final subs = _splitSubtitle(base);
    for (final s in subs) {
      add(s);
    }
    add(_stripTail(base));
    add(_stripPunct(base));
    // 副标题 + 尾缀叠加（「《某某》全文阅读：一个故事」这种）
    for (final s in subs) {
      add(_stripTail(s));
      add(_stripPunct(s));
    }
    return out;
  }

  /// 去掉书名号 / 引号包裹，别把「《三体》」整串丢给源站。
  static String stripWraps(String s) {
    var t = s.trim();
    const pairs = {'《': '》', '「': '」', '“': '”', '"': '"', '【': '】', '(': ')'};
    if (t.length >= 2 &&
        pairs.containsKey(t[0]) &&
        pairs[t[0]] == t[t.length - 1]) {
      t = t.substring(1, t.length - 1).trim();
    }
    return t;
  }

  /// 按副标题分隔符切：`：` `:` `——` ` - ` `（` `(` `·`。
  ///
  /// 只切「主标题 + 副标题」，切成两段就停 —— 标题里再出现冒号也不继续拆，
  /// 拆碎了就成了单字搜索，那正是要避免的。
  static List<String> _splitSubtitle(String s) {
    final m = _kSubtitleRe.firstMatch(s);
    if (m == null) return const <String>[];
    final head = s.substring(0, m.start).trim();
    if (head.length < 2) return const <String>[];
    return [head];
  }

  /// 去掉「全文阅读 / 完本 / 精校版 / TXT下载 / 无删减」这类电商式尾缀。
  static String _stripTail(String s) {
    var t = s.trim();
    const tails = [
      '全文阅读',
      '无删减',
      '精校版',
      '完整版',
      '最新章节',
      '免费阅读',
      'TXT下载',
      'txt下载',
      '完本',
      '全本',
    ];
    for (final tail in tails) {
      if (t.length > tail.length + 1 && t.endsWith(tail)) {
        t = t.substring(0, t.length - tail.length).trim();
      }
    }
    return t;
  }

  /// 去掉空白与标点，只留汉字/字母/数字（源站自己也会 strip，但有的不会）。
  static String _stripPunct(String s) => s.replaceAll(_kStripPunctRe, '');

  /// 归一化（用于相似度比较）：小写、去空格与常见标点。
  static String norm(String s) => s.toLowerCase().replaceAll(_kNormRe, '');

  /// 两个书名是不是同一本书（归一化后互含，或完全相等）。
  static bool sameTitle(String a, String b) {
    final x = norm(a);
    final y = norm(b);
    if (x.isEmpty || y.isEmpty) return false;
    if (x == y) return true;
    final shorter = x.length <= y.length ? x : y;
    final longer = x.length <= y.length ? y : x;
    // 太短的（两三个字）互含会把「三体」和「三体前传」当成一本，要求
    // 短的那个至少 4 个字才允许「包含」判定。
    return shorter.length >= 4 && longer.contains(shorter);
  }

  /// 章号：`第137章`、`137`、`137.` 都认；认不出返回 null。
  static int? chapterNo(String name) {
    final t = name.trim();
    final m1 = _kChapterNoRe.firstMatch(t);
    if (m1 != null) return int.tryParse(m1.group(1)!);
    final m2 = _kBareNoRe.firstMatch(t);
    if (m2 != null) return int.tryParse(m2.group(1)!);
    return null;
  }

  /// 章节标题主干：去掉「第 N 章 / 数字开头」和标点，只留文字。
  static String chapterStem(String name) {
    var t = name.trim();
    t = t.replaceFirst(_kStemPrefixRe, '');
    t = t.replaceFirst(_kStemBareRe, '');
    return norm(t);
  }

  /// 两章是不是同一章。
  ///
  /// 章号相同即算（网文里 `第137章 夜行` 与 `137 夜行` 是同章，标题可能被
  /// 源站改过）；章号都认不出时，退回标题主干相等。
  static bool sameChapter(String a, String b) {
    final na = chapterNo(a);
    final nb = chapterNo(b);
    if (na != null && nb != null) return na == nb;
    final sa = chapterStem(a);
    final sb = chapterStem(b);
    if (sa.isEmpty || sb.isEmpty) return false;
    return sa == sb;
  }
}
