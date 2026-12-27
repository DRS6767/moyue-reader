/// AI 助手 · 联网搜索工具
///
/// 用户在对话框里打开「联网搜索」开关时，才会把这一个工具注册给模型
/// （见 `AssistantAgent(webSearchEnabled: ...)`）。关着的时候模型根本看不到它，
/// 也就不会瞎调——这是「按需联网」的落地方式，不是靠提示词劝阻。
///
/// 搜索走免费接口（Bing HTML，见 `search/web_search.dart`），不需要任何 key。
/// 结果同时以两种形式返回：
///  - `message`：给模型看的多行摘要（标题 / 站点 / 摘要 / 链接），模型据此
///    组织带出处的答复；
///  - `data.items`：给界面看的结构化列表（渲染成来源卡 / 引用角标）。
library;

import '../../data/net.dart';
import '../core/turn_fetch_log.dart';
import '../core/url_canon.dart';
import '../search/article_extractor.dart';
import '../search/page_reader.dart';
import '../search/query_guard.dart';
import '../search/toc_reader.dart' show findTocEntryLink;
import '../search/web_http_error.dart';
import '../search/web_search.dart';
import 'download_probe.dart' show DownloadProbeTools, findDownloadTargets;
import 'tool.dart';

class WebTools {
  /// 只暴露一个 `web_search`。带 [service] 便于单测注入假实现；
  /// 带 [fetchLog] 时同一关键词本轮只真正搜一次（模型常把同一个词搜三五遍）。
  static List<Tool> all({WebSearchApi? service, TurnFetchLog? fetchLog}) => [
    _WebSearchTool(service ?? WebSearchService.instance, fetchLog),
  ];

  /// 【v1.26.42】`web_fetch` 单独一组，**不受「联网搜索」开关管**。
  ///
  /// 理由：它的主用途不是聊天答疑，是「找书 / 造书源」这条链路的地基 ——
  /// 要让 AI 看见陌生站点的 HTML 才能写规则。搜书本来就联网，没必要再让
  /// 用户为它多拨一次开关；而 `web_search`（把关键词发给搜索引擎）仍然
  /// 只在用户显式打开联网时注册。
  ///
  /// 带 [fetchLog] 时同一个页面本轮只真正抓一次 —— 见 [TurnFetchLog]。
  ///
  /// 【v1.27.0】`probe_downloads` 也挂在这一组：正文藏在「下载」按钮后面的
  /// 站，模型得先探一眼入口才不至于认定「这页没正文」。
  static List<Tool> fetch({TurnFetchLog? fetchLog}) => [
    _WebFetchTool(fetchLog),
    ...DownloadProbeTools.all(),
  ];

  /// 【手工扒一章】`web_article` 单独一组：**只留正文**，不带页内链接 / 表单 /
  /// 导航这些噪声。AI 一页一页手工扒书时，`web_fetch` 返回的那一大堆「本页共有
  /// N 个链接」全是干扰，一页多烧几千 token。这个工具把它剥到只剩正文。
  ///
  /// 与 `web_fetch` 并列注册（同一个 `fetchLog`），两者共享「本轮同页只抓一次」
  /// 的台账 —— 模型用 `web_fetch` 看过结构后，再用 `web_article` 拿正文不会被
  /// 拦，但反过来用 `web_article` 反复抓同一页会命中缓存提醒，不会原地转圈。
  static List<Tool> article({TurnFetchLog? fetchLog}) => [
    _WebArticleTool(fetchLog),
  ];
}

class _WebSearchTool extends Tool {
  _WebSearchTool(this.service, this.fetchLog);
  final WebSearchApi service;
  final TurnFetchLog? fetchLog;

  @override
  String get name => 'web_search';

  @override
  String get description =>
      '联网搜索公开网页。用户问及时事、最新消息、你不确定的事实，或需要站外资料'
      '（书评、作者生平、作品简介等）时调用。返回若干条结果（标题、站点、摘要、链接），'
      '请综合这些结果作答，并在用到时把链接给用户。不要凭记忆编造搜索结果。\n'
      '【用户已经说了「上网搜 / 网上找」时，就用这个，不要去翻本机书源】'
      '拿他给的那串词**原样**去搜（书名就整串传），不要拆词、不要只取一个字。'
      '长度不足 2 个字的检索词会被直接拒绝。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'query': {'type': 'string', 'description': '搜索关键词，尽量具体（中文或英文都行）'},
      'limit': {'type': 'integer', 'description': '最多返回几条，1~10，默认 6'},
    },
    required: ['query'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    final q = args.str('query');
    if (q == null) return OpResult.fail('请告诉我要搜索什么。');
    // 【v1.26.92】单字检索硬闸。用户报过「搜《恶役少爷怎么可能会是圣女》
    // 结果它搜了一个『恶』」—— 那是模型整串没命中后自作聪明地退化，而单字
    // 在搜索引擎里一定有结果（字典页），于是它以为成功了。这里直接拦下。
    if (!QueryGuard.ok(q)) {
      return OpResult.fail(
        QueryGuard.rejectMessage(q, original: args.userText),
      );
    }
    final limit = (args.integer('limit') ?? 6).clamp(1, 10);
    // 【同轮去重】同一个关键词本轮只搜一次。模型执行长任务时常反复搜同一句，
    // 每次都重打搜索引擎既慢又可能被限流。命中缓存直接返回上次结果，并明说
    // 「别重复搜了，换关键词或去抓具体页面」。
    final qKey = 'search:${q.toLowerCase()}';
    final cached = fetchLog?.lookup(qKey);
    if (cached != null) {
      return OpResult.ok(
        '（本轮的缓存）「$q」刚才已经搜过了，结果与上次相同 —— 不要再重复搜同一个词。'
        '要更多信息就换一个更具体的关键词，或者直接 web_fetch 打开某条结果页读正文。\n\n'
        '${cached.message}',
        data: cached.data,
      );
    }
    try {
      final results = await service.search(q, limit: limit);
      if (results.isEmpty) {
        final miss = OpResult.fail(
          '没有搜到「$q」的结果。可以换个更具体的关键词再试。',
          data: {'items': const []},
        );
        fetchLog?.record(qKey, miss, ok: false);
        return miss;
      }
      // 给模型的 message 只列「序号 + 标题 + 链接」，摘要放 data（省 token，
      // 弱模型也能顺着标题和链接作答）。data.items 同时给界面渲染来源。
      final buf = StringBuffer('联网搜索「$q」找到 ${results.length} 条结果：\n');
      for (var i = 0; i < results.length; i++) {
        final r = results[i];
        buf.writeln('${i + 1}. ${r.title} — ${r.url}');
      }
      final ok = OpResult.ok(
        buf.toString().trim(),
        data: {
          'query': q,
          'items': [for (final r in results) r.toJson()],
        },
      );
      fetchLog?.record(qKey, ok, ok: true);
      return ok;
    } catch (e) {
      return OpResult.fail('联网搜索失败：$e');
    }
  }
}

class _WebFetchTool extends Tool {
  _WebFetchTool(this.fetchLog);
  final TurnFetchLog? fetchLog;

  @override
  String get name => 'web_fetch';

  @override
  String get description =>
      '抓取任意网页并读它的内容（标题、正文、页内链接、表单）。这是「我不用你预置的源，'
      '自己上网找书 / 造书源」的那一步：\n'
      '  · 想看某个站点怎么搜书：抓它的首页或搜索页，看 `forms` 里的搜索框动作与字段名，'
      '    以及 `links` 里的目录结构；\n'
      '  · 想确认一本书在不在某个站：抓 `站点/search.html?关键词=书名` 这类地址，'
      '    看返回里有没有书名和详情页链接；\n'
      '  · 想写一条书源：先抓搜索页拿到 bookList 的容器结构，再抓一本书的详情页拿目录规则，'
      '    最后用 source_add 落库、source_test 试跑。\n'
      '返回的 `text` 是净化后的正文（脚本/样式已去），`links` 是绝对地址，'
      '`forms` 是搜索表单。页面太大时会保留头尾两段、中间省略。\n'
      '【注意】只抓公开页面。需要登录/付费墙的内容抓不到正文，别硬试。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'url': {'type': 'string', 'description': '完整地址（http/https）'},
      'max_chars': {
        'type': 'integer',
        'description': '正文最多返回多少字，2000~20000，默认 8000',
      },
    },
    required: ['url'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    var url = (args.str('url') ?? '').trim();
    if (url.isEmpty) return OpResult.fail('要抓哪个地址？');
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    final maxChars = (args.integer('max_chars') ?? 8000).clamp(2000, 20000);

    // 【同一页面本轮只抓一次】模型常对着同一个（或仅差 #锚点 / ?utm 的）地址
    // 反复抓。命中缓存直接回上次内容，并明确让它别再重抓 —— 这一句是给模型
    // 看的，能显著减少「在同一个网页上转圈」。
    final key = canonUrl(url);
    final cached = fetchLog?.lookup(key);
    if (cached != null) {
      return OpResult.ok(
        '（本轮的缓存 · 同一页面不重复抓取）这个地址刚才已经抓过了，内容与上次完全相同 —— '
        '**不要再用这个地址抓第二次**。如果信息还不够，就抓页面里「页内链接」指向的其它页面，'
        '或者换一个地址；抓同一个页面不会得到新东西。\n\n'
        '${cached.message}',
        data: cached.data,
      );
    }

    FetchResult res;
    try {
      res = await Net.get(
        url,
        timeout: const Duration(seconds: 25),
        headers: const {
          'Accept': 'text/html,application/xhtml+xml,application/json,*/*',
        },
      );
    } catch (e) {
      return OpResult.fail('抓取失败：$e（地址：$url）');
    }
    if (res.status >= 400) {
      return OpResult.fail(webHttpErrorHint(res.status, url: url, body: res.body));
    }

    final head = res.body.trimLeft();
    // 不是 HTML 的（json / txt / xml）就没有结构可抽，原样给出前一段更实在。
    if (!head.startsWith('<')) {
      final cut = res.body.length > maxChars
          ? res.body.substring(0, maxChars)
          : res.body;
      final r = OpResult.ok(
        '抓到了 ${res.body.length} 字纯文本（${res.finalUrl}）：\n${cut.trim()}',
        data: {
          'url': url,
          'finalUrl': res.finalUrl,
          'bytes': res.body.length,
          'kind': 'text',
        },
      );
      fetchLog?.record(key, r, ok: true);
      return r;
    }

    final d = digestHtml(
      res.body,
      baseUrl: res.finalUrl.isEmpty ? url : res.finalUrl,
      maxChars: maxChars,
    );

    final buf = StringBuffer()
      ..writeln('【${d.title.isEmpty ? '(无标题)' : d.title}】 ${d.finalUrl}')
      ..writeln(
        '页面 ${d.bytes} 字节${d.charset.isEmpty ? '' : '，编码 ${d.charset}'}'
        '${d.truncated ? '，正文已截断' : ''}',
      );
    if (d.forms.isNotEmpty) {
      buf.writeln('\n搜索表单（写 searchUrl 直接用这个）：');
      for (final f in d.forms) {
        buf.writeln(
          '  ${f.method} ${f.action}  字段：${f.fields.keys.join(' / ')}',
        );
      }
    }
    // 详情页里那个「查看完整目录」的链接，是「从第一章开始扒」的钥匙。
    // 详情页自己只挂着十来条最新章节，照它扒出来是一本从结尾开始的书。
    final tocLink = findTocEntryLink(
      res.body,
      baseUrl: d.finalUrl.isEmpty ? url : d.finalUrl,
    );
    if (tocLink != null) {
      buf
        ..writeln('\n📖 完整目录入口：$tocLink')
        ..writeln(
          '   这是一个目录页。抓书要用这个地址（`scrape_book` 的 `toc_url`），'
          '不要拿当前页 —— 当前页多半只挂着最新章节。',
        );
    }
    // 【v1.27.0】页面上的「下载」按钮：`digestHtml` 会把 `javascript:` 链接
    // 整条丢掉、把 `onclick` 连同脚本一起剃掉，模型于是看不见「正文其实在
    // 下载按钮后面」。这里从原始 HTML 再捞一遍，直接给地址。
    final downloads = findDownloadTargets(
      res.body,
      baseUrl: d.finalUrl.isEmpty ? url : d.finalUrl,
    );
    if (downloads.isNotEmpty) {
      buf.writeln('\n🔽 下载入口（不用点按钮，直接抓这个地址）：');
      for (final t in downloads.take(6)) {
        buf.writeln(
          '  [${t.kind}] ${t.label} — ${t.url.isEmpty ? t.note : t.url}',
        );
      }
      if (downloads.any((t) => t.kind == 'js')) {
        buf.writeln('  （js 型靠页面脚本生成地址，抓不到直链，别硬试）');
      }
    }
    if (d.links.isNotEmpty) {
      buf.writeln('\n页内链接（前 ${d.links.length} 条）：');
      for (final l in d.links.take(25)) {
        buf.writeln('  ${l.text} — ${l.url}');
      }
      if (d.links.length > 25) buf.writeln('  …共 ${d.links.length} 条');
    }
    buf
      ..writeln('\n正文：')
      ..write(d.text);

    final result = OpResult.ok(
      buf.toString().trim(),
      data: {
        'url': url,
        'finalUrl': d.finalUrl,
        'title': d.title,
        'bytes': d.bytes,
        'charset': d.charset,
        'truncated': d.truncated,
        'textChars': d.text.length,
        'linkCount': d.links.length,
        'links': [for (final l in d.links.take(25)) l.toJson()],
        'forms': [for (final f in d.forms) f.toJson()],
        'downloads': [for (final t in downloads.take(6)) t.toJson()],
        'tocLink': ?tocLink,
      },
    );
    fetchLog?.record(key, result, ok: true);
    return result;
  }
}

/// 【手工扒一章专用】`web_article`：**只返回正文**，删掉一切无用东西。
///
/// 用户的原话：「（逐章）扒取要优化一下，去掉无用东西，只留下正文的工具
/// 要做一个」。AI 手工一章一章扒书时，`web_fetch` 返回的页内链接 / 表单 /
/// 下载入口 / 「本页共有 N 个链接」全是噪声 —— 它只要拿正文去 `manual_chapter_write`。
/// 这里复用同一个抽取器（[extractArticle]），但输出只有「正文」两样东西：
/// 一行字数/质量元信息 + 章名 + 正文本身，一个多余的字都没有。
///
/// 【失败要说补救】抽不到正文是常态（iframe / 登录墙 / 纯 JS 渲染）。失败时
/// 必须告诉模型「为什么」和「下一步怎么办」，否则它会在同一个死页上反复重试。
class _WebArticleTool extends Tool {
  _WebArticleTool(this.fetchLog);
  final TurnFetchLog? fetchLog;

  @override
  String get name => 'web_article';

  @override
  String get description =>
      '抓取一个网页，**只返回正文**（自动识别正文容器、剃掉广告/导航/水印），'
      '不带页内链接、表单这些干扰。这是「AI 一页一页手工扒书」时用来读一章正文的：\n'
      '  · 拿到正文后，用 `manual_chapter_write` 按章号写进书架那本书；\n'
      '  · 章名不确定时把目录页看到的章名传进 `title_hint`，能帮它定位标题。\n'
      '【只抓正文，别拿它看站点结构】想看搜索框/表单/链接结构（造书源用）请用 `web_fetch`。\n'
      '【不要循环扒整本】这个工具是「一次一章」的口子；要整本自动抓请用 `scrape_book`。\n'
      '【抓不到时】返回里会说试了几个容器、最长一段多少字，以及怎么补救（换 web_fetch 看结构 / '
      '把正文里最特别的一句话贴过来）。纯 JS 渲染或登录墙的页面抓不到，别硬试。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'url': {'type': 'string', 'description': '完整地址（http/https）'},
      'title_hint': {
        'type': 'string',
        'description': '可选：这一章的章名（从目录页看到的）。传进来能帮抽取器认标题。',
      },
      'max_chars': {
        'type': 'integer',
        'description': '正文最多返回多少字，1000~100000，默认 30000（一章两三万字别截断）',
      },
    },
    required: ['url'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    var url = (args.str('url') ?? '').trim();
    if (url.isEmpty) return OpResult.fail('要抓哪个地址？');
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    final titleHint = args.str('title_hint') ?? '';
    final maxChars = (args.integer('max_chars') ?? 30000).clamp(1000, 100000);

    // 【同一页面本轮只抓一次】与 web_fetch 共享台账 —— 同一 URL 这一轮真抓过
    // 就把上次结果回给它，并明说「别原地转圈，换下一页」。
    final key = canonUrl(url);
    final cached = fetchLog?.lookup(key);
    if (cached != null) {
      return OpResult.ok(
        '（本轮的缓存 · 同一页面不重复抓取）这个地址刚才已经抓过了，正文与上次完全相同 —— '
        '**别再抓这一页**，接着扒下一章（换地址）。\n\n'
        '${cached.message}',
        data: cached.data,
      );
    }

    FetchResult res;
    try {
      res = await Net.get(
        url,
        timeout: const Duration(seconds: 25),
        headers: const {
          'Accept': 'text/html,application/xhtml+xml,application/json,*/*',
        },
      );
    } catch (e) {
      return OpResult.fail('抓取失败：$e（地址：$url）');
    }
    if (res.status >= 400) {
      return OpResult.fail(webHttpErrorHint(res.status, url: url, body: res.body));
    }

    final head = res.body.trimLeft();
    // 非 HTML（txt / json）没有结构可抽，直接给正文（原始文本就是正文）。
    if (!head.startsWith('<')) {
      final cut = res.body.length > maxChars
          ? res.body.substring(0, maxChars)
          : res.body;
      final r = OpResult.ok(
        '正文 ${res.body.length} 字（纯文本）\n\n${cut.trim()}',
        data: {
          'url': url,
          'finalUrl': res.finalUrl,
          'chars': res.body.length,
          'quality': 100,
          'title': titleHint,
          'kind': 'article',
        },
      );
      fetchLog?.record(key, r, ok: true);
      return r;
    }

    final art = extractArticle(res.body, titleHint: titleHint);
    final q = art.quality;
    final title = art.title.trim().isEmpty
        ? titleHint.trim()
        : art.title.trim();

    // ---- 抽不到 / 质量太低：必须说清「为什么 + 怎么补救」----
    // 「抽到一点但很差」也算失败：宁可让模型换页/换法，也别把导航垃圾当成
    // 正文写进书架（一章一堆「上一章 / 目录 / 加入书架」）。
    if (!art.ok || q.score < 40) {
      final longest = art.paragraphs.isEmpty
          ? 0
          : art.paragraphs.map((p) => p.length).reduce((a, b) => a > b ? a : b);
      final tried = art.containersTried;
      final head2 = art.paragraphs.isEmpty
          ? '这一页没抽出正文（试了 $tried 个容器，全是空的）。'
          : '这一页没抽出正文（试了 $tried 个容器，最长的一段只有 $longest 字，质量 ${q.score} 分）。';
      final why = StringBuffer(head2);
      if (q.issues.isNotEmpty) {
        // 只挑最有说服力的 2 条，别把质检清单整段倒给模型（省 token）。
        why.writeln('诊断：${q.issues.take(2).join('；')}。');
      } else {
        why.writeln('可能原因：正文在 <iframe> 里 / 需要登录 / 整页是 JS 渲染。');
      }
      why.write(
        '补救：① 用 web_fetch 抓同一地址看页面结构（正文到底在哪）；'
        '② 或者把正文里最特别的一句话贴给我，我按它反查容器；'
        '③ 都不行就换下一个镜像站/章节页，别在这一页反复重试。',
      );
      fetchLog?.record(key, OpResult.fail(why.toString()), ok: false);
      return OpResult.fail(
        why.toString(),
        data: {
          'url': url,
          'finalUrl': res.finalUrl,
          'chars': art.chars,
          'quality': q.score,
          'title': title,
          'kind': 'article',
          'failed': true,
          'containersTried': tried,
          'longestPara': longest,
        },
      );
    }

    // ---- 成功：极简输出。一行元信息 + 章名 + 正文，别的一概不给 ----
    final body = art.text;
    final cut = body.length > maxChars ? body.substring(0, maxChars) : body;
    final truncated = body.length > maxChars;
    final buf = StringBuffer()
      ..writeln(
        '正文 ${art.chars} 字（质量 ${(q.score / 100).toStringAsFixed(2)}）'
        '${truncated ? ' · 已按 max_chars 截断到 $maxChars' : ''}',
      );
    if (title.isNotEmpty) buf.writeln('标题：$title');
    buf
      ..writeln()
      ..write(cut);

    final r = OpResult.ok(
      buf.toString().trimRight(),
      data: {
        'url': url,
        'finalUrl': res.finalUrl,
        'chars': art.chars,
        'quality': q.score,
        'title': title,
        'kind': 'article',
      },
    );
    fetchLog?.record(key, r, ok: true);
    return r;
  }
}
