/// 正文质量判据：判断「抽出来的这一坨东西像不像小说正文」。
///
/// 【为什么需要它】
/// 上一版把「正文抽得对不对」这件事交给了大模型目测 —— `dry_run` 返回前
/// 700 字，让 AI 自己看「像不像正文」。这不可靠：导航区、目录页、书评区
/// 也可能是一大段通顺中文，AI 很容易点头；而且全量抓 800 章时没有人会
/// 逐章看，抽错了也照样入库。
///
/// 这里把「像不像正文」拆成**能算的**几件事。全部是统计量，不看语义，
/// 所以不依赖站点、不依赖语言模型，跑 800 章也就几十毫秒：
///
/// | 指标 | 正文的样子 | 抽错的典型形态 |
/// |---|---|---|
/// | 超短行占比 | 很低（网文段落 10~80 字） | 高（「上一章」「目录」每个一行） |
/// | 导航词短行 | 几乎没有 | 成片（站点在正文区塞了翻页条） |
/// | 标点密度 | 每百字 4~12 个 | 极低（列表 / 纯链接文字） |
/// | 平均段长 | 20~60 字 | 个位数（一堆链接文字） |
/// | 重复段占比 | 接近 0 | 高（水印模板每段重发一遍） |
/// | 广告短行 | 已被抽取器剃掉 | 仍有残留（说明容器里混进了推荐位） |
///
/// 用途有三处：`dry_run` 给出机器结论而不是「我觉得像」；全量抓完统计有
/// 多少章可疑；极端情况下（大多数章都判不像）宁可报失败也别入库一本烂书。
library;

import 'article_quality_native.dart';

/// 单章质检结果。
class ArticleQuality {
  const ArticleQuality(this.score, this.issues);

  /// 0~100。≥70 当正文用；40~69 可疑；<40 基本不是正文。
  final int score;

  /// 人话问题清单（最多 4 条），直接拼进工具结果给模型看。
  final List<String> issues;

  bool get looksLikeArticle => score >= 70;
  bool get suspicious => score < 40;

  /// 一行结论，按分数分档。
  String get verdict => score >= 85
      ? '干净正文'
      : (score >= 70 ? '像正文' : (score >= 40 ? '可疑（建议看一眼预览）' : '不像正文'));

  Map<String, dynamic> toJson() => {
    'score': score,
    'verdict': verdict,
    'issues': issues,
  };
}

/// 短行判定线：≤ 这个字数的段落视为「一行」，用来分辨正文段落与导航条目。
///
/// 网文段落短的一行十几个字，但不会只有 4 个字；「上一章」「加入书架」
/// 「返回目录」恰好都在这条线以下。
const int _kShortLine = 5;

/// 导航 / 站点功能词。只在**短行**上匹配 —— 正文长句里出现「他翻到下一
/// 章」是正常的，不该扣分。
final List<RegExp> _navWords = [
  RegExp(r'^(上一章|下一章|上一页|下一页|上章|下章)'),
  RegExp(r'^(返回目录|章节目录|目录|回目录|返回书页|书页)'),
  RegExp(r'^(加入书架|书架|我的书架|收藏|加入收藏|加入书签)'),
  RegExp(r'^(推荐阅读|猜你喜欢|相关推荐|热门推荐|推荐本书)'),
  RegExp(r'^(最新章节|最新网址|全文阅读|无弹窗|手机阅读|手机版)'),
  RegExp(r'^(章节报错|报错|举报|投推荐票|投月票|求月票|求收藏)'),
  RegExp(r'^(首页|登录|注册|搜索|排行|排行榜|分类)$'),
];

/// 广告残留词。抽取器已经剃过一轮，这里若还命中，说明容器选区把推荐位 /
/// 页脚一起框进来了 —— 是「容器选错」的强信号。
final List<RegExp> _adWords = [
  RegExp(r'请记住本站|记住本站|一秒记住|本站域名|最新网址'),
  RegExp(r'本章未完|点击下一页|下一页继续|未完待续.*点击'),
  RegExp(r'手机版阅读|手机阅读网址|wap\.|m\.\w+\.(com|net|cc)'),
  RegExp(r'(笔趣阁|新笔趣|燃文|顶点|八零|书趣阁|33言情)'),
  RegExp(r'https?://|www\.'),
];

/// 阅读器 / 站点**控件文字**：字体、字号、颜色、滚屏、翻页速度……
///
/// 【为什么单列一类】盗版站常把一套「阅读设置」嵌在正文容器里（甚至就放在
/// 正文上方），`div.content_read` 这类名字又骗过了 class 打分。实测
/// `mcxs.la`：`div.content_read` 里前 60 段全是「字体 颜色 字号 滚屏速度
/// 背景色 宽度 翻页」，真正文被压到后面，抽取器按文本量选了它，整章抽成
/// 一堆控件。控件词的密度是这类误判最直接的证据。
final List<RegExp> _controlWords = [
  RegExp(r'^(字体|字号|字体大小|字色|颜色|背景|背景色|护眼|护眼色|亮度|宽度|行距|排版)$'),
  RegExp(r'^(滚屏|滚屏速度|翻页|翻页速度|自动滚屏|自动翻页|阅读设置|阅读模式)$'),
  RegExp(r'^(默认|大|中|小|特大|日间|夜间|白天|黑夜|简约|仿真)$'),
  RegExp(r'^(加入书架|投推荐票|求月票|打赏|举报|章节报错)$'),
];

/// 中文标点。密度低 = 不像叙事文本。
final RegExp _punct = RegExp(r'[，。！？；：、…—～“”‘’（）《》]');

/// 给一章的段落打分。段落应是「已经过抽取器清洗」的结果。
ArticleQuality judgeArticle(List<String> paragraphs) {
  final native = ArticleQualityNative.counts(paragraphs);
  if (native != null) return judgeArticleFromCounts(native);
  return _judgeArticleDart(paragraphs);
}

/// 由 8 项统计指标按原公式打分 / 拼问题文案（与 `_judgeArticleDart` 逐字一致）。
ArticleQuality judgeArticleFromCounts(ArticleQualityCounts c) {
  final n = c.n;
  if (n == 0) return const ArticleQuality(0, ['一段正文都没有抽到']);
  final total = c.total;

  var score = 100;
  final issues = <String>[];

  // ---- ① 超短行占比：导航条 / 目录 / 列表的共同特征 ----
  final short = c.short;
  final shortRatio = short / n;
  if (shortRatio > 0.35) {
    score -= 35;
    issues.add('$n 段里有 $short 段只有几个字，像导航或目录');
  } else if (shortRatio > 0.20) {
    score -= 18;
    issues.add('短行偏多（$short/$n 段），正文里混了别的东西');
  }

  // ---- ② 导航词：不是「有几个」，而是「占多大比例」 ----
  final navHit = c.navHit;
  final navRatio = navHit / n;
  if (navRatio > 0.15) {
    score -= 30;
    issues.add('有 $navHit 行是「上一章 / 目录 / 加入书架」这类站内导航');
  } else if (navRatio > 0.06) {
    score -= 12;
    issues.add('$navHit 行导航文字混进了正文区');
  }

  // ---- ③ 标点密度：叙事文本必然有标点 ----
  final punctRatio = total == 0 ? 0.0 : c.punctCount / total;
  if (punctRatio < 0.008) {
    score -= 25;
    issues.add('几乎不带标点（每百字 ${(punctRatio * 100).toStringAsFixed(1)} 个），不像叙事文字');
  } else if (punctRatio < 0.02) {
    score -= 8;
    issues.add('标点偏少，像列表而不是段落');
  }

  // ---- ④ 平均段长 ----
  final avg = total / n;
  if (avg < 8) {
    score -= 20;
    issues.add('平均每段只有 ${avg.toStringAsFixed(1)} 字，像链接列表');
  }

  // ---- ⑤ 重复段：水印模板整段重发 ----
  final uniq = c.uniq;
  final dupRatio = (n - uniq) / n;
  if (dupRatio > 0.50) {
    // 过半段落一模一样，只可能是模板 / 水印重发 —— 这不是「有点脏」，
    // 是整章内容都没有。小说里不会有这种事。
    score -= 40;
    issues.add('${(dupRatio * 100).round()}% 的段落完全相同（模板或水印重发）');
  } else if (dupRatio > 0.20) {
    score -= 20;
    issues.add('${(dupRatio * 100).round()}% 的段落是重复的（水印或模板重发）');
  } else if (dupRatio > 0.10) {
    score -= 8;
    issues.add('有 ${n - uniq} 段完全重复');
  }

  // ---- ⑥ 广告残留：说明容器把推荐位 / 页脚框进来了 ----
  final adHit = c.adHit;
  final adRatio = adHit / n;
  if (adRatio > 0.05) {
    score -= 15;
    issues.add('仍残留 $adHit 行广告 / 网址，说明选中的容器包含了推荐位');
  } else if (adHit > 0) {
    score -= 5;
    issues.add('有 $adHit 行广告残留');
  }

  // ---- ⑦ 控件文字：抽到的是「阅读设置」而不是正文 ----
  // 只认**独立成行**的控件词（≤10 字），正文里写「他把字号调大」不会命中。
  final ctrlHit = c.ctrlHit;
  final ctrlRatio = ctrlHit / n;
  if (ctrlRatio > 0.10) {
    // 这一条给重罚：控件条几乎不可能是正文，留着它只会让用户读到一堆
    // 「字体 颜色 滚屏」；抽取器看到这个信号会**换下一个候选容器**重抽。
    score -= 30;
    issues.add('$ctrlHit 行是「字体 / 颜色 / 滚屏」这类阅读设置控件，抽错容器了');
  }

  // ---- ⑧ 整章太短：多半抽到的是简介 / 提示页 ----
  if (total < 200) {
    score -= 20;
    issues.add('整章只有 $total 字，可能是简介或提示页');
  }

  if (score > 100) score = 100;
  if (score < 0) score = 0;
  return ArticleQuality(score, issues.take(4).toList());
}

ArticleQuality _judgeArticleDart(List<String> paragraphs) {
  final paras = [
    for (final p in paragraphs)
      if (p.trim().isNotEmpty) p.trim(),
  ];
  if (paras.isEmpty) return const ArticleQuality(0, ['一段正文都没有抽到']);

  final n = paras.length;
  final total = paras.fold<int>(0, (a, p) => a + p.length);

  var score = 100;
  final issues = <String>[];

  // ---- ① 超短行占比：导航条 / 目录 / 列表的共同特征 ----
  final short = paras.where((p) => p.length <= _kShortLine).length;
  final shortRatio = short / n;
  if (shortRatio > 0.35) {
    score -= 35;
    issues.add('$n 段里有 $short 段只有几个字，像导航或目录');
  } else if (shortRatio > 0.20) {
    score -= 18;
    issues.add('短行偏多（$short/$n 段），正文里混了别的东西');
  }

  // ---- ② 导航词：不是「有几个」，而是「占多大比例」 ----
  var navHit = 0;
  for (final p in paras) {
    if (p.length > 12) continue; // 长句里出现导航词是剧情，不算
    if (_navWords.any((r) => r.hasMatch(p))) navHit++;
  }
  final navRatio = navHit / n;
  if (navRatio > 0.15) {
    score -= 30;
    issues.add('有 $navHit 行是「上一章 / 目录 / 加入书架」这类站内导航');
  } else if (navRatio > 0.06) {
    score -= 12;
    issues.add('$navHit 行导航文字混进了正文区');
  }

  // ---- ③ 标点密度：叙事文本必然有标点 ----
  final punctRatio = total == 0 ? 0.0 : _punct.allMatches(paras.join()).length / total;
  if (punctRatio < 0.008) {
    score -= 25;
    issues.add('几乎不带标点（每百字 ${(punctRatio * 100).toStringAsFixed(1)} 个），不像叙事文字');
  } else if (punctRatio < 0.02) {
    score -= 8;
    issues.add('标点偏少，像列表而不是段落');
  }

  // ---- ④ 平均段长 ----
  final avg = total / n;
  if (avg < 8) {
    score -= 20;
    issues.add('平均每段只有 ${avg.toStringAsFixed(1)} 字，像链接列表');
  }

  // ---- ⑤ 重复段：水印模板整段重发 ----
  final uniq = paras.toSet().length;
  final dupRatio = (n - uniq) / n;
  if (dupRatio > 0.50) {
    // 过半段落一模一样，只可能是模板 / 水印重发 —— 这不是「有点脏」，
    // 是整章内容都没有。小说里不会有这种事。
    score -= 40;
    issues.add('${(dupRatio * 100).round()}% 的段落完全相同（模板或水印重发）');
  } else if (dupRatio > 0.20) {
    score -= 20;
    issues.add('${(dupRatio * 100).round()}% 的段落是重复的（水印或模板重发）');
  } else if (dupRatio > 0.10) {
    score -= 8;
    issues.add('有 ${n - uniq} 段完全重复');
  }

  // ---- ⑥ 广告残留：说明容器把推荐位 / 页脚框进来了 ----
  var adHit = 0;
  for (final p in paras) {
    // 45 字以内：广告句通常就在这个量级（「请记住本站域名 www.xxx.com，
    // 一秒记住。」32 字），而正文长句里出现站名的概率极低。
    if (p.length > 45) continue;
    if (_adWords.any((r) => r.hasMatch(p))) adHit++;
  }
  final adRatio = adHit / n;
  if (adRatio > 0.05) {
    score -= 15;
    issues.add('仍残留 $adHit 行广告 / 网址，说明选中的容器包含了推荐位');
  } else if (adHit > 0) {
    score -= 5;
    issues.add('有 $adHit 行广告残留');
  }

  // ---- ⑦ 控件文字：抽到的是「阅读设置」而不是正文 ----
  // 只认**独立成行**的控件词（≤10 字），正文里写「他把字号调大」不会命中。
  var ctrlHit = 0;
  for (final p in paras) {
    if (p.length > 10) continue;
    if (_controlWords.any((r) => r.hasMatch(p))) ctrlHit++;
  }
  final ctrlRatio = ctrlHit / n;
  if (ctrlRatio > 0.10) {
    // 这一条给重罚：控件条几乎不可能是正文，留着它只会让用户读到一堆
    // 「字体 颜色 滚屏」；抽取器看到这个信号会**换下一个候选容器**重抽。
    score -= 30;
    issues.add('$ctrlHit 行是「字体 / 颜色 / 滚屏」这类阅读设置控件，抽错容器了');
  }

  // ---- ⑧ 整章太短：多半抽到的是简介 / 提示页 ----
  if (total < 200) {
    score -= 20;
    issues.add('整章只有 $total 字，可能是简介或提示页');
  }

  if (score > 100) score = 100;
  if (score < 0) score = 0;
  return ArticleQuality(score, issues.take(4).toList());
}

/// 一批章节的整体质检摘要（全量抓完用）。
class BatchQuality {
  const BatchQuality({
    required this.total,
    required this.good,
    required this.weak,
    required this.bad,
    required this.worst,
  });

  final int total;
  final int good;
  final int weak;
  final int bad;

  /// 分数最低的那一章（章名 + 分数），用来说「这几章可能不对」。
  final List<String> worst;

  bool get mostlyBad => total > 0 && bad * 2 > total;

  String get note {
    if (total == 0) return '';
    if (bad == 0 && weak == 0) return '质检：$total 章全部判定为正文。';
    final parts = <String>[
      if (good > 0) '$good 章干净',
      if (weak > 0) '$weak 章可疑',
      if (bad > 0) '$bad 章不像正文',
    ];
    var s = '质检：${parts.join('，')}。';
    if (worst.isNotEmpty) s += '同目录里最不像的是 ${worst.join('、')}。';
    return s;
  }
}

/// 汇总一批（章名, 分数）对。
BatchQuality summarizeQuality(List<(String, int)> scored) {
  if (scored.isEmpty) {
    return const BatchQuality(total: 0, good: 0, weak: 0, bad: 0, worst: []);
  }
  var good = 0;
  var weak = 0;
  var bad = 0;
  for (final s in scored) {
    if (s.$2 >= 70) {
      good++;
    } else if (s.$2 >= 40) {
      weak++;
    } else {
      bad++;
    }
  }
  final sorted = [...scored]..sort((a, b) => a.$2.compareTo(b.$2));
  return BatchQuality(
    total: scored.length,
    good: good,
    weak: weak,
    bad: bad,
    worst: [
      for (final s in sorted.take(3))
        if (s.$2 < 70) '${s.$1}（${s.$2} 分）',
    ],
  );
}
