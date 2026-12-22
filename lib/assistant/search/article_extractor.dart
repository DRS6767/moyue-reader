/// 通用正文识别：从**任意**网页里把「正文」抠出来，顺手把广告剃掉。
///
/// 【为什么不用书源规则】
/// 书源规则（`ruleContent`）要求站点结构稳定、而且要人先写对选择器。
/// 用户要的是「这站没有下载按钮，你就一页一页读下来自己拼一本书」——
/// 那就不能假设有规则。这里做的是 Readability 的简化版：按「文本密度 ×
/// 链接密度 × class 语义」给候选容器打分，选最高分的那个当正文容器。
///
/// 【为什么一定要去广告】
/// 盗版站的正文页几乎都掺料：段落中间插「请记住本站域名」、章尾挂
/// 「本章未完，点击下一页」、正文被拆成两页、推荐位串进正文流。直接
/// 把所有文本拼起来，读起来就是一堆噪声。这里按行剃：只在**短行**上
/// 匹配广告特征，避免把正文里的长句误杀。
///
/// 【不做什么】
/// 不执行 JS（`flutter_js` 只用于规则脚本，不跑整页）。纯 CSR 站点拿不到
/// 正文 —— 这种情况工具会返回「抓到的字太少」，让 AI 换页面或换站，而不是
/// 编一本书出来。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/clean_rule.dart';
import 'article_native.dart';
import 'article_quality.dart';
import 'article_tidy_native.dart';

/// 正文抽取热路径的静态正则（每行/每候选容器都会调用，不能每次现编）。
final RegExp _kWsRe = RegExp(r'\s+');
final RegExp _kBrRe = RegExp(r'<br\s*/?>', caseSensitive: false);
/// 含整文档结构标签的输入不交给原生片段解析（`parseFragment` 与整页建树
/// 在这些标签上的归属不同），直接走原 Dart 路径保证语义一致。
final RegExp _kDocTagRe = RegExp(
  r'<(?:html|head|body|title|frameset)\b',
  caseSensitive: false,
);
final RegExp _kSpaceTabRe = RegExp(r'[ \t]+');
final RegExp _kHasWordCharRe = RegExp(r'[\u4e00-\u9fffA-Za-z0-9]');
final RegExp _kBreadcrumbSplitRe = RegExp(r'\s*(?:>|›|»|→)\s*');
final RegExp _kWordCountLineRe = RegExp(
  r'^[\s(（]*(本章)?字数[:：\s]*\d+\s*字?[\s)）]*$',
);
final RegExp _kPageMarkerOnlyRe = RegExp(
  r'^第?\s*[（(【\[]\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页?$',
);
final RegExp _kPageMarkerTailRe = RegExp(
  r'[（(【\[]\s*第?\s*\d+\s*/\s*\d+\s*[）)】\]]\s*页?\s*$',
);
final RegExp _kUrlRe = RegExp(r'(www\.|https?://)');
final RegExp _kTitleSplitRe = RegExp(r'[_|\-—–·]');

/// 正文抽取结果。
class ArticleResult {
  const ArticleResult({
    required this.title,
    required this.paragraphs,
    required this.containerHint,
    required this.score,
    required this.rawChars,
    this.pageCount = 1,
    this.containersTried = 1,
    this.trialScores = const [],
  });

  final String title;
  final List<String> paragraphs;

  /// 选中容器的 `tag#id.class` 摘要。AI 拿它反过来写书源的
  /// `ruleContent` 选择器，比再抓一次页面更省。
  final String containerHint;
  final double score;

  /// 抽取前容器里的原始字符数（用来判断「这页是不是空壳」）。
  final int rawChars;

  /// 这一章正文由几页拼成（盗版站常把一章拆成 2~4 页；1 表示整章在一页里）。
  final int pageCount;

  /// 【v1.26.89】为了拿到像样的正文，一共试了几个候选容器。
  ///
  /// 1 = 首选容器直接过关；>1 说明首选抽出来是控件条 / 导航残渣，抽取器
  /// **自己往下换了容器**。AI 与用户都该知道这一点：它意味着这个站的
  /// 「正文 class」名不可信，但内容仍然抓得到（不用换源）。
  final int containersTried;

  /// 各候选的质检分（从高到低），给 dry_run 用来解释「为什么换」。
  final List<int> trialScores;

  String get text => paragraphs.join('\n\n');
  int get chars => text.length;
  bool get ok => paragraphs.isNotEmpty && chars >= 60;

  /// 这一坨东西像不像正文（0~100，判据见 `article_quality.dart`）。
  ///
  /// `ok` 只回答「抽到了东西」，[quality] 才回答「抽对了吗」——
  /// 抽到一整页导航条也能 `ok == true`。
  ArticleQuality get quality => judgeArticle(paragraphs);

  Map<String, dynamic> toJson() => {
    'title': title,
    'chars': chars,
    'paragraphs': paragraphs.length,
    'container': containerHint,
    'pages': pageCount,
    'containers_tried': containersTried,
    if (trialScores.isNotEmpty) 'trial_scores': trialScores,
    'quality': quality.toJson(),
  };
}

/// 把**同一章**拆成多页抽出来的结果拼成一条。
///
/// 盗版站常把一章拆成 `12345.html` / `12345_2.html` / `12345_3.html`，
/// 只抓第一页会得到半章正文，而且不会有任何报错 —— 用户读到一半发现断了，
/// 这是最难发现的一类「假成功」。
///
/// 【跨页重复段怎么处理】
/// 有的站在第 2 页开头把第 1 页的末段重发一遍（防「读者以为漏了」）。
/// 拼接时逐段比对**上一段**，完全相同的丢弃。只比上一段而不做全文去重：
/// 小说里同一句话在相隔很远的两处出现是正常的（「他笑了」），全局去重会丢正文。
ArticleResult combinePages(List<ArticleResult> parts) {
  if (parts.isEmpty) {
    return const ArticleResult(
      title: '',
      paragraphs: [],
      containerHint: '',
      score: 0,
      rawChars: 0,
    );
  }
  if (parts.length == 1) return parts.first;
  final paras = <String>[];
  String? prev;
  for (final p in parts) {
    for (final s in p.paragraphs) {
      if (prev != null && s == prev) continue; // 跨页重发的接缝段
      paras.add(s);
      prev = s;
    }
  }
  final first = parts.first;
  var tried = 1;
  final trials = <int>[];
  for (final p in parts) {
    if (p.containersTried > tried) tried = p.containersTried;
    trials.addAll(p.trialScores);
  }
  return ArticleResult(
    title: first.title,
    paragraphs: paras,
    containerHint: '${first.containerHint}（${parts.length} 页）',
    score: first.score,
    rawChars: parts.fold<int>(0, (a, b) => a + b.rawChars),
    pageCount: parts.length,
    containersTried: tried,
    trialScores: trials,
  );
}

/// 抽正文。
///
/// [titleHint] 是调用方已知的章节名：抽不出标题时用它兜底。
ArticleResult extractArticle(String html, {String? titleHint}) {
  final native = ArticleNative.plan(html);
  if (native != null) {
    final r = _extractFromNative(native, titleHint: titleHint);
    if (r != null) return r;
  }
  return _extractArticleDart(html, titleHint: titleHint);
}

/// Rust 已建好 DOM、删完噪声/链接墙并给出候选与原始段落；这里只做
/// `_tidy` / 质检 / 去重 / 标题与提示拼装，保持与原实现逐字段一致。
ArticleResult? _extractFromNative(ArticlePlanData plan, {String? titleHint}) {
  final triedText = <int, List<List<String>>>{};
  var firstScore = -1.0;
  var firstRaw = 0;
  final trials = <int>[];
  ArticleResult? best;
  var bestQ = -1;
  var stop = false;

  void consider({
    required int raw,
    required double score,
    required String hint,
    required String h1Raw,
    required List<String> rawParas,
  }) {
    final sig = raw;
    final prev = triedText[sig];
    final paras = _tidy(rawParas);
    if (prev != null && prev.any((p) => _sameLines(p, paras))) return;
    (triedText[sig] ??= <List<String>>[]).add(paras);

    final q = judgeArticle(paras);
    trials.add(q.score);
    if (firstScore < 0) {
      firstScore = score;
      firstRaw = raw;
    }
    if (best == null || q.score > bestQ) {
      bestQ = q.score;
      best = ArticleResult(
        title: _titleFromNative(plan.docTitle, h1Raw, titleHint),
        paragraphs: paras,
        containerHint: hint,
        score: score < 0 ? 0 : score,
        rawChars: raw,
        containersTried: trials.length,
        trialScores: const [],
      );
    }
    if (q.score >= 70 || trials.length >= 5) stop = true;
  }

  for (final c in plan.candidates) {
    if (stop) break;
    consider(
      raw: c.raw,
      score: c.score,
      hint: _hintFromNative(c.tag, c.id, c.className),
      h1Raw: c.h1,
      rawParas: c.paragraphs,
    );
  }
  if (!stop) {
    // 还有未返回的普通候选，当前候选又没让质检收工：无法保证跳过顺序安全，整条回落。
    if (plan.more) return null;
    consider(
      raw: plan.bodyRaw,
      score: 0.0,
      hint: 'body',
      h1Raw: plan.bodyH1,
      rawParas: plan.bodyParagraphs,
    );
  }
  if (best == null) {
    if (plan.more) return null;
    final paras = _tidy(plan.bodyParagraphs);
    final q = judgeArticle(paras);
    trials.add(q.score);
    if (firstScore < 0) {
      firstScore = 0.0;
      firstRaw = plan.bodyRaw;
    }
    best = ArticleResult(
      title: _titleFromNative(plan.docTitle, plan.bodyH1, titleHint),
      paragraphs: paras,
      containerHint: 'body',
      score: 0,
      rawChars: plan.bodyRaw,
      containersTried: trials.length,
      trialScores: const [],
    );
  }

  final picked = best!;
  return ArticleResult(
    title: picked.title,
    paragraphs: _dedupeHead(picked.paragraphs, picked.title),
    containerHint: picked.containerHint,
    score: firstScore < 0 ? 0 : firstScore,
    rawChars: firstRaw > 0 ? firstRaw : picked.rawChars,
    containersTried: trials.length,
    trialScores: trials,
  );
}

String _hintFromNative(String tag, String id, String className) {
  if (tag == 'body') return 'body';
  final idPart = id.isEmpty ? '' : '#$id';
  final cls = className.trim();
  final firstClass = cls.isEmpty ? '' : '.${cls.split(_kWsRe).first}';
  return '$tag$idPart$firstClass';
}

String _titleFromNative(String docTitle, String h1Raw, String? titleHint) {
  final h1Text = _cleanLine(h1Raw);
  if (h1Text.length >= 2 && h1Text.length <= 60) return h1Text;
  final t = _cleanLine(docTitle);
  if (t.isNotEmpty) {
    final parts = t.split(_kTitleSplitRe);
    for (final p in parts) {
      final v = p.trim();
      if (v.length >= 2) return v;
    }
  }
  return titleHint ?? '';
}

ArticleResult _extractArticleDart(String html, {String? titleHint}) {
  final root = html_parser.parse(html);
  for (final sel in const [
    'script',
    'style',
    'noscript',
    'iframe',
    'svg',
    'form',
    'nav',
    'header',
    'footer',
    'aside',
  ]) {
    for (final n in root.querySelectorAll(sel)) {
      n.remove();
    }
  }

  // 正文长度 / 链接字数 / 链接数 / <p> 数只算一次：以前每个候选容器都各自
  // `e.text` + `querySelectorAll('a')` + `querySelectorAll('p')`，页面上几百个
  // 嵌套 div 就是平方级遍历。这里先按子树后序预处理一次供 `_dropLinkWalls`
  // 判形状；真的删掉了链接墙时再重算一次，否则祖先候选的 raw / linkLen /
  // pCount 会继续把已删子树算进去，既虚高 rawChars 也污染链接密度打分。
  final stats = <dom.Element, _SubtreeStats>{};
  final docEl = root.documentElement;
  if (docEl != null) _collectStats(docEl, stats);

  final body = root.body ?? docEl;
  if (body != null) {
    final dropped = _dropLinkWalls(root, body, stats);
    if (dropped && docEl != null) {
      stats.clear();
      _collectStats(docEl, stats);
    }
  }
  if (body == null) {
    return ArticleResult(
      title: titleHint ?? '',
      paragraphs: const [],
      containerHint: '',
      score: 0,
      rawChars: 0,
    );
  }

  // ---- 1. 给候选容器打分，**留一串**候选（不只留第一名）----
  //
  // 【v1.26.89】以前只留 1 个：`div.content_read` 这种名字太像正文，
  // class 加分把一套「字体 / 颜色 / 滚屏」控件条顶到第一，全量抓 800 章
  // 都是这一堆控件 —— 质检能算出来（45 分、67/76 段只有几个字），却没人
  // 拿它去做决定。现在按分数排好一串，抽完质检不过关就换下一个。
  final cands = <_Cand>[];
  for (final e in root.querySelectorAll('div,article,section,main,td,center')) {
    final st = stats[e];
    final raw = st?.textLen ?? e.text.length;
    if (raw < 120) continue;
    final linkLen = st?.linkTextLen ?? _linkTextLen(e);
    final pCount = st?.pCount ?? e.querySelectorAll('p').length;
    final s = _score(
      e,
      textLen: raw,
      linkLen: linkLen,
      pCount: pCount,
      controlHits: _controlHits(e.text),
    );
    cands.add(_Cand(e, s, raw));
  }
  cands.sort((a, b) => b.score.compareTo(a.score));
  // 整页兜底永远在最后：宁可多留一点导航，也别把正文切掉。
  cands.add(_Cand(body, 0, body.text.length));

  // 同一个文本只会被抽出来一次：祖先 / 子节点在「只有它自己在家」时内容
  // 完全一致，试第二遍纯属浪费时间（一页有几百个 div）。
  // 【修】旧实现往 `List<String>` 里塞的是 `'段数:首段'` 单条指纹，再拿它和
  // 真正的段落列表 `_sameLines(fp, paras)` 比，长度/元素永远对不上 → 去重
  // 从未生效，控件条 / 导航容器一失败就会把同样的文本重复清洗、重复质检
  // （直到试满 5 个候选）。这里直接保存每次尝试的段落列表。
  final triedText = <int, List<List<String>>>{};
  var firstScore = -1.0;
  var firstRaw = 0;
  final trials = <int>[];
  ArticleResult? best;
  var bestQ = -1;

  for (final c in cands) {
    if (c.raw < 200 && c.e != body) continue;
    final sig = c.raw;
    final prev = triedText[sig];
    final paras = _tidy(_paragraphsOf(c.e));
    if (prev != null && prev.any((p) => _sameLines(p, paras))) continue;
    (triedText[sig] ??= <List<String>>[]).add(paras);

    final q = judgeArticle(paras);
    trials.add(q.score);
    if (firstScore < 0) {
      firstScore = c.score;
      firstRaw = c.raw;
    }
    // 首选容器只要像正文就收工；不像（控件条 / 导航残渣）就继续往下换，
    // 最多试 5 个 —— 再多就是整页链接的目录页了，试也试不出正文。
    if (best == null || q.score > bestQ) {
      bestQ = q.score;
      best = ArticleResult(
        title: _titleOf(root, c.e, titleHint),
        paragraphs: paras,
        containerHint: _hint(c.e),
        score: c.score < 0 ? 0 : c.score,
        rawChars: c.raw,
        containersTried: trials.length,
        trialScores: const [],
      );
    }
    if (q.score >= 70 || trials.length >= 5) break;
  }

  final picked = best!;
  return ArticleResult(
    title: picked.title,
    paragraphs: _dedupeHead(picked.paragraphs, picked.title),
    containerHint: picked.containerHint,
    score: firstScore < 0 ? 0 : firstScore,
    rawChars: firstRaw > 0 ? firstRaw : picked.rawChars,
    containersTried: trials.length,
    trialScores: trials,
  );
}

/// 去掉开头与章名重复的行。
///
/// 很多站的正文容器把 `<h1>序章~撞大运的倒霉蛋</h1>` 一起框进来，抽取后就
/// 变成正文的第一段 —— 阅读页顶上已经显示了章名，再重复一遍是噪声，而且
/// 会被「整章重复段」之类的规则误判。只看开头两行，且必须保留至少两段。
List<String> _dedupeHead(List<String> paras, String title) {
  if (title.isEmpty || paras.length <= 3) return paras;
  final t = title.replaceAll(_kWsRe, '');
  if (t.length < 2) return paras;
  var i = 0;
  while (i < 2 && i < paras.length - 2) {
    final p = paras[i].replaceAll(_kWsRe, '');
    if (p == t ||
        (p.length >= 4 &&
            (t.startsWith(p) || p.startsWith(t) || t.contains(p)))) {
      i++;
      continue;
    }
    break;
  }
  return i == 0 ? paras : paras.sublist(i);
}

/// 候选容器：元素 + 打分 + 原始字数。
class _Cand {
  const _Cand(this.e, this.score, this.raw);
  final dom.Element e;
  final double score;
  final int raw;
}

/// 两批段落是否「同一坨内容」（用来跳过祖先/子节点的重复尝试）。
bool _sameLines(List<String> a, List<String> b) {
  if (a.isEmpty && b.isEmpty) return true;
  if (a.length != b.length) return false;
  return a.first == b.first && a.last == b.last;
}

/// 只清洗、不抽容器：调用方已经拿到了片段（比如书源 `ruleContent` 的结果）。
///
/// 与 [extractArticle] 共用同一套剃广告规则，保证「AI 扒的书」和「手动下
/// 的书」读起来一个味。
List<String> cleanBodyLines(String raw) {
  // 批 119：无用户清洗规则且是普通片段时整条链路走 Rust（br 替换 + 片段建树 +
  // 块级换行 + _tidy）；原生缺失/输入像整页文档/异常时回落下面的 Dart 实现。
  if (userCleanRules.isEmpty && !_kDocTagRe.hasMatch(raw)) {
    final native = ArticleTidyNative.cleanBodyLines(raw);
    if (native != null) return native;
  }
  final frag = html_parser.parseFragment(raw.replaceAll(_kBrRe, '\n'));
  final buf = StringBuffer();
  _walk(frag, buf);
  return _tidy(buf.toString().split('\n'));
}

// ---------------- 打分 ----------------

const List<String> _positiveHints = [
  'content',
  'article',
  'chapter',
  'read',
  'txt',
  'text',
  'main',
  'novel',
  'book',
  'post',
  'entry',
  '正文',
  '内容',
  '阅读',
];

const List<String> _negativeHints = [
  'comment',
  'footer',
  'header',
  'nav',
  'menu',
  'sidebar',
  'side',
  'advert',
  'banner',
  'recommend',
  'related',
  'share',
  'copyright',
  'toolbar',
  'pager',
  'crumb',
  'breadcrumb',
  'vote',
  'hot',
  'rank',
  'list',
];

double _score(
  dom.Element e, {
  required int textLen,
  required int linkLen,
  required int pCount,
  int controlHits = 0,
}) {
  final attr = '${e.id} ${e.className}'.toLowerCase();
  var bonus = 0.0;
  for (final w in _positiveHints) {
    if (attr.contains(w)) bonus += 0.30;
  }
  for (final w in _negativeHints) {
    if (attr.contains(w)) bonus -= 0.45;
  }
  // 链接密度是关键信号：目录页与推荐位几乎全是链接，正文页几乎不是。
  final density = textLen == 0 ? 1.0 : (linkLen / textLen).clamp(0.0, 1.0);
  final base = textLen * (1 - density);
  final shaped = base * (1 + bonus);
  // 控件条降权：容器里塞满「字体 / 颜色 / 滚屏 / 背景」时，它是不是正文
  // 一目了然。这里不用精细质检（那是抽完之后的事），只要让它在排序里
  // 往后排 —— 后续的「质检不过就换下一个候选」再兜底。
  final ctrlPenalty = (controlHits * 0.12).clamp(0.0, 0.92);
  return shaped * (1 - ctrlPenalty) + pCount * 30.0;
}

/// 粗算一段文本里「阅读设置控件词」出现的次数（每百字归一后再乘个字长因子）。
int _controlHits(String text) {
  if (text.isEmpty) return 0;
  var n = 0;
  for (final w in const [
    '字体',
    '字号',
    '背景色',
    '滚屏',
    '翻页',
    '护眼',
    '阅读设置',
    '行距',
    '亮度',
  ]) {
    var from = 0;
    while (true) {
      final at = text.indexOf(w, from);
      if (at < 0) break;
      n++;
      from = at + w.length;
      if (n > 12) return n; // 够多了，不用数到底
    }
  }
  return n;
}

/// 先剃「链接墙」：榜单 / 热门推荐 / 友情链接这一类的块。
///
/// 真事（2026-12，xiaoxiaoshuo8）：正文页的 `div.content_read` 里，正文前面
/// 挂着一块 `div.lm 热门推荐：`，八个别的书的书名。抽取器按「文字多 + p 多」
/// 选了外层 `.content_read`（外层比 `#content` 多这一块），于是**每一章**的
/// 第一段都是另一本书的书名，质检还给 100 分 —— 它是通顺中文，只有看过页面
/// 的人知道那不是正文。
///
/// 判据只认「链接墙」的形状：块不大（≤1200 字）、里面 ≥4 个链接、链接文字
/// 占了大半。正文本体几乎不满足第三条，所以不会误伤。
/// 元素子树的文本长度、链接文字长度、链接数量和 `<p>` 数量。
class _SubtreeStats {
  int textLen = 0;
  int linkTextLen = 0;
  int linkCount = 0;
  int pCount = 0;
}

_SubtreeStats _collectStats(
  dom.Element e,
  Map<dom.Element, _SubtreeStats> out,
) {
  final st = _SubtreeStats();
  for (final node in e.nodes) {
    if (node is dom.Text) {
      st.textLen += node.text.length;
    } else if (node is dom.Element) {
      final cs = _collectStats(node, out);
      st.textLen += cs.textLen;
      st.linkTextLen += cs.linkTextLen;
      st.linkCount += cs.linkCount;
      st.pCount += cs.pCount;
    }
  }
  if (e.localName == 'a') {
    st.linkTextLen += st.textLen;
    st.linkCount += 1;
  } else if (e.localName == 'p') {
    st.pCount += 1;
  }
  out[e] = st;
  return st;
}

bool _dropLinkWalls(
  dom.Document root,
  dom.Element body,
  Map<dom.Element, _SubtreeStats> stats,
) {
  var dropped = false;
  for (final e in root.querySelectorAll('div,section,ul,ol,p,dl,aside,table')) {
    if (e == body) continue;
    final st = stats[e];
    final len = st?.textLen ?? e.text.length;
    if (len < 40 || len > 1200) continue;
    final linkCount = st?.linkCount ?? e.querySelectorAll('a').length;
    if (linkCount < 4) continue;
    final linkLen = st?.linkTextLen ?? _linkTextLen(e);
    if (linkLen * 10 < len * 6) continue;
    e.remove();
    dropped = true;
  }
  return dropped;
}

int _linkTextLen(dom.Element e) {
  var n = 0;
  for (final a in e.querySelectorAll('a')) {
    n += a.text.length;
  }
  return n;
}

String _hint(dom.Element e) {
  if (e.localName == 'body') return 'body';
  final id = e.id.isEmpty ? '' : '#${e.id}';
  final cls = e.className.trim();
  final firstClass = cls.isEmpty ? '' : '.${cls.split(_kWsRe).first}';
  return '${e.localName}$id$firstClass';
}

// ---------------- 段落 ----------------

List<String> _paragraphsOf(dom.Element container) {
  final ps = container.querySelectorAll('p');
  if (ps.length >= 3) {
    return [
      for (final p in ps)
        if (p.text.trim().isNotEmpty) p.text,
    ];
  }
  // 没有成段的 `<p>`：多半是「一段一 `<br>`」的老式排版，按 br 切。
  final buf = StringBuffer();
  _walk(container, buf);
  return buf.toString().split('\n');
}

const Set<String> _blockTags = {
  'div',
  'p',
  'li',
  'tr',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'section',
  'article',
  'blockquote',
  'pre',
};

void _walk(dom.Node node, StringBuffer out) {
  if (node is dom.Text) {
    out.write(node.text);
    return;
  }
  if (node is dom.Element) {
    final tag = node.localName ?? '';
    if (tag == 'br') {
      out.write('\n');
      return;
    }
    final block = _blockTags.contains(tag);
    if (block) out.write('\n');
    for (final c in node.nodes) {
      _walk(c, out);
    }
    if (block) out.write('\n');
    return;
  }
  for (final c in node.nodes) {
    _walk(c, out);
  }
}

// ---------------- 剃广告 ----------------

/// 只在**短行**上匹配的噪声特征。
///
/// 长句里出现「笔趣阁」是正文在吐槽，短行里出现就是站名水印。
const List<String> _junkHints = [
  '本章未完',
  '本章完',
  '点击下一页',
  '下一页继续',
  '请记住本站',
  '记住本站',
  '记住网址',
  '最新网址',
  '本站域名',
  '手机用户请',
  '手机阅读',
  '加入书签',
  '投推荐票',
  '求月票',
  '推荐票',
  '一秒记住',
  '天才一秒',
  '请收藏',
  '无弹窗',
  '全文阅读',
  '热门推荐',
  '相关推荐',
  '猜你喜欢',
  '推荐阅读',
  '返回目录',
  '章节目录',
  '上一章',
  '下一章',
  '上一篇',
  '下一篇',
  '返回书页',
  '章节报错',
  '温馨提示',
  '广告',
  '下载APP',
  '打开APP',
  '扫码',
  '关注公众号',
  'copyright',
  'all rights reserved',
  '笔趣阁',
  '小说网',
  '首发',
  '更新最快',
  'www.',
  'http://',
  'https://',
];

/// `_junkHints` 的小写副本：原实现每行对 44 个词各调一次 `w.toLowerCase()`，
/// 但列表里除「下载APP / 打开APP」外本来就全是小写 —— 预计算一次后直接
/// 在已小写的 `line.toLowerCase()` 上 `contains(w)`，省掉每行 44 次分配。
final List<String> _junkHintsLower = [
  for (final w in _junkHints) w.toLowerCase(),
];

const List<String> _junkShortExact = [
  '目录',
  '书架',
  '首页',
  '登录',
  '注册',
  '上一页',
  '下一页',
  '章节目录',
  '章节列表',
  '推荐本书',
  'TXT下载',
  '下载TXT',
  '返回',
  '顶部',
];

/// 清洗一批行：去噪、去重、合并。
///
/// 批 105：无用户清洗规则时优先走 Rust `han_article_tidy`（同一套判据的
/// 原生实现，省掉每行的多次正则匹配与小写分配）；原生不可用 / 段落含 NUL /
/// 返回异常时落回下面的 Dart 实现。
List<String> _tidy(List<String> input) {
  if (userCleanRules.isEmpty) {
    final native = ArticleTidyNative.tidy(input);
    if (native != null) return native;
  }
  final out = <String>[];
  final seen = <String, int>{};
  for (final raw in input) {
    // 用户规则先跑：它可能把整行删空（那行就该消失），也可能把两句并成一句。
    final line = applyUserCleanRules(_cleanLine(raw));
    if (!_keep(line)) continue;
    // 整章逐字重复（有些站把段落发两遍）：连续重复直接丢。
    if (out.isNotEmpty && out.last == line) continue;
    // 短行反复出现（导航 / 水印）超过 3 次就整类丢掉。
    final c = (seen[line] ?? 0) + 1;
    seen[line] = c;
    if (c > 3 && line.length < 30) continue;
    out.add(line);
  }
  return out;
}

String _cleanLine(String s) => s
    .replaceAll('\u00a0', ' ')
    .replaceAll('\u3000', ' ')
    .replaceAll(_kSpaceTabRe, ' ')
    .trim();

bool _keep(String line) {
  if (line.isEmpty || line.length <= 1) return false;
  // 纯符号行（分隔线、箭头、装饰）
  if (!_kHasWordCharRe.hasMatch(line)) return false;
  // 面包屑：`站名 > 玄幻小说 > 书名 > 第一卷 序章`。
  // 这类行被正文容器一起框进来时，会成为**每章的第一句** —— 用户读到的
  // 第一行是「千白羽的小说站 > 玄幻小说 > ...」，质检还给满分（它是正经
  // 中文），只能在这里按形状剃掉。判据要窄：≥3 段、段段都短才算。
  if (line.length <= 90) {
    final parts = line.split(_kBreadcrumbSplitRe);
    if (parts.length >= 3 && parts.every((p) => p.trim().length <= 24)) {
      return false;
    }
    if (parts.length == 2 &&
        line.length <= 30 &&
        parts.every((p) => p.trim().length <= 16)) {
      return false;
    }
  }
  if (line.length <= 6) {
    for (final w in _junkShortExact) {
      if (line.contains(w)) return false;
    }
  }
  // 站点插在正文首行的「元信息」：`作者：X 更新时间：2024/12/27 字数：9959`。
  // 杰奇系把它写进 `#content` 里，长度 40+ 字，躲过了短行过滤。
  if (line.length <= 140 &&
      line.contains('更新时间') &&
      (line.contains('字数') || line.contains('作者'))) {
    return false;
  }
  // 章节页尾常见的纯字数标注：`字数：3280` / `本章字数 3280 字` / `(3280字)`。
  // 只认「整行基本只有一个数字 + 字数」这种极短行，避免误杀正文里提到字数。
  if (line.length <= 24 && _kWordCountLineRe.hasMatch(line)) {
    return false;
  }
  // 分页模板站挂在章名 / 页脚的页码标记：`第(1/2)页` / `第 2/3 页` / `(第1/2页)`。
  // 只认两种形状，避免误杀正文：
  //   ① 整行就是一个页码标记；
  //   ② 「短章名 + 括号页码」——如 `第三百六十二章 如此厚颜无耻！ (第1/2页)`。
  // 不匹配「他看了 1/2 的进度」这类没有「第…页」/括号的正常句子。
  if (_kPageMarkerOnlyRe.hasMatch(line)) {
    return false;
  }
  if (line.length <= 80 && _kPageMarkerTailRe.hasMatch(line)) {
    return false;
  }

  // 广告特征只在短行上生效：正常段落几乎不可能只有 45 字还带这些词。
  if (line.length <= 45) {
    final low = line.toLowerCase();
    for (final w in _junkHintsLower) {
      if (low.contains(w)) return false;
    }
  }
  // 长行里夹网址（"本章未完，请点击... www.xxx.com"）也要剃掉尾巴。
  if (line.length <= 90 && _kUrlRe.hasMatch(line.toLowerCase())) {
    return false;
  }
  return true;
}

String _titleOf(dom.Document root, dom.Element container, String? hint) {
  final h1 = container.querySelector('h1') ?? root.querySelector('h1');
  final h1Text = _cleanLine(h1?.text ?? '');
  if (h1Text.length >= 2 && h1Text.length <= 60) return h1Text;
  final t = _cleanLine(root.querySelector('title')?.text ?? '');
  if (t.isNotEmpty) {
    // 站点标题常写成「书名_章节名_站名」，取第一段最像章节名的。
    final parts = t.split(_kTitleSplitRe);
    for (final p in parts) {
      final v = p.trim();
      if (v.length >= 2) return v;
    }
  }
  return hint ?? '';
}
