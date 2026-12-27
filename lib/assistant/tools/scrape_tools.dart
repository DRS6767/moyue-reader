/// AI 助手 · 整站抓书（不靠书源规则）
///
/// 【用户的原话】
/// 「他自己会上网找，没有下载按钮就直接一章一章阅读扒下来，自己做一本书，
/// 删掉那些广告自我识别正文。」
///
/// 所以这条链路刻意**不碰书源规则**：给一个目录页地址，剩下的全自动——认章节、
/// 逐页抓、从每页里认出正文容器、剃掉广告、按顺序拼成一本 TXT、走本地导入入库。
/// 它和 `fetch_novel` 的分工：
///   · `fetch_novel`：书在**已有书源**上 → 走源站规则，拿到的是「源书」（有详情页、
///     有封面、章节缓存按源站目录）；
///   · `scrape_book`（这里）：书在**任何**站上 → 直接读页面，拿到的是「本地书」
///     （离线可读，不依赖源站还在不在）。
///
/// 【为什么先 dry_run】
/// 一站一个样。全量抓 800 章花几分钟，如果第 1 章就抽错了（把导航当正文），
/// 后面 799 章全是废的。所以默认让你先看 3 章样例，验过再抓全书。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;

import '../../core/atomic_io.dart';
import '../../core/native.dart';
import '../../core/source_line.dart';
import '../search/chapter_alias.dart';
import '../search/chapter_compare.dart';
import '../search/chapter_merge.dart';
import '../../data/app_state.dart';
import '../../data/go_html_native.dart';
import '../../data/models.dart';
import '../../data/net.dart';
import '../../main.dart' show app, sources;
import '../core/agent_memory.dart';
import '../search/article_extractor.dart';
import '../search/book_detail.dart';
import '../search/article_quality.dart';
import '../search/chapter_verify.dart';
import '../search/page_pager.dart';
import '../search/toc_reader.dart';
import '../search/toc_sanity.dart';
import '../search/web_http_error.dart';
import 'book_url_scope.dart';
import 'tool.dart';
import 'volume_expand.dart';

class ScrapeTools {
  static List<Tool> all() => [_ScrapeBookTool(), _AuditBookChaptersTool()];
}

/// 抓页用的 UA：不少盗版站直接 403 默认 Dart UA。
const String _kUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/// 逐章抓取之间留的间隔。
///
/// 【用户原话】「慢点没所谓，要的是稳定」。串行 + 每章之间歇 300ms，站方基本
/// 不会把你当爬虫限流；代价是 800 章多等 4 分钟，比抓出半本残书强。
const Duration kScrapeChapterGap = Duration(milliseconds: 300);

/// 全量抓取的并发路数。**默认 1（串行）** —— 见 [kScrapeChapterGap]。
///
/// 旧版是 5 路并发猛打；并发下「某一章被判不合格、要回详情页重定位」与其他
/// 章的进度交织在一起，很难保证「核完一章再动下一章」这个顺序。串行还顺带
/// 解决了站方限流导致的整片失败。
const int kScrapeConcurrency = 1;

/// 抓书/审计热路径的静态正则（书名归一化、章节过滤、标题清洗每章/每条都会用）。
final RegExp _kUnsafeFileNameRe = RegExp(r'[\\/:*?"<>|\r\n]');
final RegExp _kUnsafeHostRe = RegExp(r'[^\w.\-]');
final RegExp _kTitlePartSplitRe = RegExp(r'[_|\-—–]+');
final RegExp _kTitleNoiseRe = RegExp(r'最新章节|全文阅读|无弹窗|免费阅读|小说网|笔趣阁|目录');
final RegExp _kBookTitleAngleRe = RegExp(r'《([^》]{1,40})》');
final RegExp _kTitleStripPipeRe = RegExp(r'[_|].*$');
final RegExp _kTitleStripTailRe = RegExp(r'(最新章节列表|全文阅读|无弹窗|免费阅读|小说).*$');
final RegExp _kChapterWatermarkRe = RegExp(
  r'[_\|]\s*[^\s_|]{2,12}(网|阁|吧|书屋|文学|小说)$',
);
final RegExp _kOnlySplitRe = RegExp(r'[,，、\s]+');
final RegExp _kOnlyRangeRe = RegExp(r'^(\d+)\s*[-~～]\s*(\d+)$');
final RegExp _kBookNameNormRe = RegExp(r'[《》\s　]');

class _ScrapeBookTool extends Tool {
  @override
  String get name => 'scrape_book';

  @override
  String get description =>
      '把**任意站点**上的一本书整本扒下来，做成一本能离线读的书加入书架。'
      '不需要那个站有下载按钮，也不需要书源规则。\n'
      '它做的事：读目录页 → 认出哪一串链接是章节 → 一章一章抓正文页面 → '
      '**自动识别正文容器** → **剃掉广告/导航/水印**（「本章未完请点下一页」、'
      '「请记住本站域名」、站名尾巴、重复段落）→ 按目录顺序拼成一本书入库。\n'
      '【两种抓法，选一种】\n'
      '  · **目录页**（默认）：给 `toc_url` = 详情页/目录页。工具自己找完整目录、合并分页。\n'
      '  · **顺「下一章」串**（目录认不准时最稳）：给 `start_url` = **第一章**的正文地址，'
      '工具从这一页开始，跟着页面上的「下一章」一路串到底，**完全不依赖目录页**。'
      '目录页倒序、分页是「1-100章 / 101-200章」这种查不到、或者一页两簇章节'
      '（顶部「最新章节」+ 下面真目录）时，直接用它 —— 做出来的必然是正序全书。\n'
      '  也可以只给 `toc_url`：如果那地址本身就是第一章（页面上没有「上一章」、'
      '也没有回目录的入口），工具会自动按「下一章」串。\n'
      '【三件它会自己处理的事，你不用操心】\n'
      '  · **目录分页**：`index_2.html` / `?page=2` / `1-100章` 区间式，都会把后面几页'
      '一并抓回、按页码顺序合并；\n'
      '  · **一页两簇**：顶部「最新章节」是倒序预览块，会被识别并跳过，只取完整目录；\n'
      '  · **正文分页**：一章被拆成 `12345_2.html` 的，顺着「下一页」拼回整章'
      '（不会把「下一章」拼进来）；\n'
      '  · **缺章补抓**：某几章抓失败时传 `only` 指定章号重跑，只重抓那几章，其余沿用上次正文；\n'
      '  · **逐章核对**：每抓完一章先核字数与残章特征（「本章未完请点下一页」「订阅后阅读」\n'
      '    这类提示页、分卷索引页都判不合格），**核过才动下一章**；不合格就回详情页按\n'
      '    章序号重新定位这一章再抓一次。抓取默认**串行**、每章之间歇 300ms —— 慢一点\n'
      '    换稳定，不会做出「第一卷正常、后面每卷只进几章」的残书；\n'
      '  · **来源行**：第 1 章正文最前面自动写一行「本书抓取自 <站名> <详情页地址>」。\n'
      '  · **增量更新**：同一本书再跑一次，已抓好的章直接复用，只抓新更的章。\n'
      '【顺序性 · 必须从第 1 章开始】默认从目录第 1 章顺序往后抓。若用户说「抓乱了 / '
      '目录倒着 / 从第 1 章重抓」，先看返回里有没有「第 1 章不像开头」的警告：\n'
      '  · 有 → 换 `start_url`（第一章地址）重抓，这是最干净的修法；\n'
      '  · 已经抓进去一本乱的 → `trim_book` 截断后再用 `start_url` 重抓。\n'
      '【流程建议】\n'
      '  1. 先 `dry_run=true`：返回前 3 章正文 + **目录体检**（第 1 章是不是开头、'
      '章数和最大章号对不对得上、分页合并了几页）。体检说「大概率是错的」就别全量；\n'
      '  2. 验过之后 `dry_run=false` 抓全书。几百章会跑几分钟，抓之前先告诉用户要跑一会儿。\n'
      '【参数怎么给】\n'
      '  · `toc_url`：目录页/详情页地址（别给单章地址，除非那是第一章）。\n'
      '  · `start_url`：第一章正文地址 → 改用「顺『下一章』串行」模式。\n'
      '  · `chapter_selector`：可选。默认按「第X章 / 序章 / 番外」这类文字特征自动认；'
      '给的容器只圈到「最新章节」短块时，会自动改用页面上的完整目录。\n'
      '  · `max_chapters`：0=全部；只想先看前 N 章就传 N。\n'
      '  · `restart`：要从第 1 章**彻底重抓**（不沿用上次正文、并忽略「和上次对不上」的拦截）时传 true。\n'
      '【抓不到 / 抓不全的情况】\n'
      '  · 纯 JS 渲染的站（源码里没有正文）会返回「抽到的字太少」，换站，别硬编；\n'
      '  · 返回里说「目录只有 N 章、没有分页链接」时，说明这页是滚动加载的，'
      '全量会顺着「下一章」把后面串下来；串不动就用 `start_url` 从第一章走；\n'
      '  · 返回里说「连续 N 章抓不下来、提前收工」时：若只是限流，等一会儿再跑一次'
      '（增量会接着补）；**若重试后还是停在同一章，说明这个站免费只放到这儿'
      '（后面要登录/付费），不要在同一站反复重抓 —— 先把前面章节交付，再换源补后面。**\n'
      '【不许进推荐页】只能抓「这本书自己的」页面：目录页、章节正文页、卷页。\n'
      '页面上出现的「推荐 / 猜你喜欢 / 同类好书 / 更多精彩 / 排行榜」一律不点、不抓。\n'
      '「下一章」如果指向的不是这本书的章节（路径里的书 ID 变了），立刻停，别跟。\n'
      '点不进去详情页的站点，不要顺着它去探索推荐页 —— 直接告诉用户这个站扒不了。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema({
    'toc_url': {
      'type': 'string',
      'description':
          '目录页 / 详情页 / 甚至某一章的地址都行（http/https）。给的是章节页时，'
          '会自动沿「返回目录 / 书籍详情」回到详情页、再从完整目录（或「开始阅读」）'
          '定位到第 1 章，然后按顺序往下抓 —— 不会从你给的那一章开始。',
    },
    'start_url': {
      'type': 'string',
      'description':
          '可选：**第一章**的正文地址。给了就走「顺『下一章』串行抓」——'
          '不依赖目录页，天然正序整本。目录倒序 / 分页认不全 / 一页两簇章节时用它。',
    },
    'chapter_selector': {
      'type': 'string',
      'description': '可选：目录里章节链接的 CSS 选择器（如 `#list a`、`.chapter-list a`）',
    },
    'max_chapters': {
      'type': 'integer',
      'description': '可选：最多抓几章，0=全部（上限 1500），默认 0',
    },
    'only': {
      'type': 'string',
      'description':
          '可选：只补这几章，如 `137` / `137-150` / `137,138,300`。'
          '用于「书里某几章抓失败了」时单独补 —— 其余章直接沿用上次抓好的正文，'
          '不会重下。目标章一律重抓（哪怕上次抓过）。',
    },
    'restart': {
      'type': 'boolean',
      'description': '可选：true=忽略上次的正文缓存，从第 1 章重新顺序抓一遍。默认 false（增量复用）。',
    },
    'dry_run': {
      'type': 'boolean',
      'description': '可选：true=只抓前 3 章给你验货 + 目录体检，不入库。默认 false',
    },
    'skip_compare': {
      'type': 'boolean',
      'description':
          '可选：跳过「和权威源对目录」这一步。默认不跳 —— 会去番茄/七猫等'
          '官方源搜同一本书，比章数与抽查标题；本站章数不到权威源的 70%、'
          '或抽查标题大面积对不上时直接不扒（盗版停更/挂错书的典型症状）。',
    },
    'title': {'type': 'string', 'description': '可选：书名（不给就从页面标题推）'},
    'author': {'type': 'string', 'description': '可选：作者'},
  }, required: const <String>[]);

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    var tocUrl = (args.str('toc_url') ?? '').trim();
    var startUrl = (args.str('start_url') ?? '').trim();
    if (tocUrl.isEmpty && startUrl.isEmpty) {
      return OpResult.fail(
        '要抓哪本书？给我目录页地址（`toc_url`），或者**第一章**的地址（`start_url`）。',
      );
    }
    String fixUrl(String u) =>
        (u.startsWith('http://') || u.startsWith('https://')) ? u : 'http://$u';
    if (tocUrl.isNotEmpty) tocUrl = fixUrl(tocUrl);
    if (startUrl.isNotEmpty) startUrl = fixUrl(startUrl);
    // 【v1.26.86】显式 start_url = 用户点名「从第一章顺下一章串」。这条路不碰
    // 目录页，因此天然正序、天然完整 —— 目录页倒序 / 分页认不全 / 一页两簇
    // 章节这些毛病全都绕开了。
    final chainRequested = startUrl.isNotEmpty;
    if (tocUrl.isEmpty) tocUrl = startUrl;
    final selector = (args.str('chapter_selector') ?? '').trim();
    final maxChapters = (args.integer('max_chapters') ?? 0).clamp(0, 1500);
    final dryRun = args.boolean('dry_run') ?? false;
    // 【v1.26.46】只补指定章。缺章补抓是连载书的日常操作（某个站抽风，
    // 800 章里坏了 5 章，全量重跑要几分钟），这里只重抓那 5 章。
    final only = parseOnlyArg(args.str('only') ?? '');
    // 【v1.26.61】restart=true：忽略上次的正文缓存，从第 1 章重新顺序抓一遍。
    // 用户说「重抓 / 抓乱了 / 从第一卷开始」时用。默认 false = 增量（已有章复用）。
    final restart = args.boolean('restart') ?? false;
    final skipCompare = args.boolean('skip_compare') ?? false;

    // 【v1.26.44】进度上报（节流 250ms）。
    // 不节流的话每个 worker 一秒钟能刷几十条，界面文字会跳成一片模糊；但也
    // 不能太稀，用户要看到「它在动」。250ms 约每秒 4 次。串行下每章至少 300ms
    // （[kScrapeChapterGap]），这个节流不会吞掉「核对通过」这类关键信息 ——
    // 它距离上一条「正在扒取…」本来就隔了一个请求往返。
    var lastReportAt = 0;
    void report(String text) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastReportAt < 250) return;
      lastReportAt = now;
      args.progress(text);
    }

    /// 必须送达的进度（**不受节流影响**）：核对结论、重定位、失败原因。
    ///
    /// 【为什么单独一条】节流是按时间抽样的，快的站两三章能挤在 250ms 内，
    /// 「第 N 章核对通过：M 字」就被整条吞掉 —— 而这条正是用户要在界面上看到
    /// 的「每章都核过了」的证据。抽样只该用来压「正在扒取…」这类高频行。
    void reportKey(String text) {
      lastReportAt = DateTime.now().millisecondsSinceEpoch;
      args.progress(text);
    }

    report(chainRequested ? '从第一章顺「下一章」开始串：$tocUrl' : '正在读取目录：$tocUrl');

    FetchResult tocRes;
    // 【v1.30.1】目录页单独给更宽的超时 + 一次重试。
    //
    // 用户报的现场：「`get_toc` 抽 165KB 目录页 25 秒超时」。700 多章的站，
    // 目录页动辄十几万字节、后端还要现查，25 秒卡在边缘上很容易踩线；而目录页
    // 一旦拿不到，整本书就抓不了 —— 它比任何一张正文页都值得多等一轮。
    // 正文页仍是 15 秒（有它自己的 700ms 重试），这里只放宽目录这一处。
    Future<FetchResult> fetchToc() => Net.get(
      tocUrl,
      timeout: const Duration(seconds: 45),
      headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
    );
    try {
      tocRes = await fetchToc();
    } catch (e) {
      report('目录页第一次超时/失败，重试一次…');
      try {
        await Future<void>.delayed(const Duration(milliseconds: 900));
        tocRes = await fetchToc();
      } catch (e2) {
        return OpResult.fail(
          '目录页抓不下来：$e2\n'
          '（已重试一次。这本的目录页可能特别大或站方限流——稍等一会儿再抓，'
          '或换一个镜像站。）',
        );
      }
    }
    if (tocRes.status >= 400) {
      return OpResult.fail(
        '目录页抓不下来：${webHttpErrorHint(tocRes.status, url: tocUrl, body: tocRes.body)}',
      );
    }

    var tocBase = tocRes.finalUrl.isEmpty ? tocUrl : tocRes.finalUrl;
    var tocBody = tocRes.body;

    // 【v1.26.45】给的是「随便点开的一章」时，先顺着页面上的站内导航回到目录。
    //
    // 这是最常见的给错地址的方式：搜索结果点进去是第 237 章、排行榜点进去是
    // 番外。章节页上「上一章 / 下一章」成对出现，`readToc` 会欢天喜地地把它们
    // 当成目录 —— 做出来的是一本从第 237 章开始、只有两三章的书，**而且工具
    // 不会报错**。
    //
    // 章节页一定带着「返回目录」。顺着它回去才是真目录。某些站没有「返回目录」
    // 但有「开始阅读 / 第一章」，那也一样 —— 从第一章再找目录。最多跳三次。
    //
    // 【v1.26.92】补一条最常缺的路：**章节页 → 书籍详情页 → 详情页上的
    // 「完整目录」**。用户说得对：「搜到某一章不该直接抓，应该先回详情页，
    // 从详情页点进目录、从第一卷第一章开始」。有的站章节页上根本没有
    // 「返回目录」四个字，导航只有「书籍详情 / 作品详情 / 返回书页」——
    // 以前遇到这种就直接放弃了，现在顺着详情页再找一次目录入口。
    var givenWasChapter = false;
    // 【v1.26.92】提前声明：详情页那条路可能直接把「第一章地址」定成起点。
    String? chainStart = chainRequested ? startUrl : null;
    for (var hop = 0; hop < 3 && !chainRequested; hop++) {
      final hint = readChapterPage(tocBody, baseUrl: tocBase);
      if (!hint.isChapterPage) break;
      givenWasChapter = true;
      var back = hint.tocUrl ?? hint.firstUrl;
      if (back == null) {
        // 这一页既没有「返回目录」也没有「开始阅读」：找「书籍详情」。
        final detail = findBookPageLink(tocBody, baseUrl: tocBase);
        if (detail == null || detail == tocBase) break;
        report('这像是一章的正文，先点「书籍详情」回到这本书的详情页');
        final d = await _get(detail, referer: tocBase);
        if (d == null) break;
        final detailBase = d.finalUrl.isEmpty ? detail : d.finalUrl;
        final toc2 = findTocEntryLink(d.body, baseUrl: detailBase);
        if (toc2 == null) {
          // 详情页上连「完整目录」都没有（常见：目录在 JS 里滚出来）：
          // 退一步用它页内的「开始阅读 / 第一章」，从第一章顺「下一章」串到底。
          // 这条路天然正序、天然完整 —— 正是用户说的「点第一卷第一章开始扒」。
          final first = findFirstChapterLink(d.body, baseUrl: detailBase);
          if (first == null) break;
          report('详情页里没有完整目录，改为从第一章顺「下一章」往下串');
          chainStart = first;
          tocBase = first;
          break;
        }
        back = toc2;
        tocBody = d.body;
        tocBase = detailBase;
      }
      if (back == tocBase) break;
      report('这像是一章的正文，先沿页面上的「目录」回到目录');
      final r = await _get(back, referer: tocBase);
      if (r == null) break;
      tocBody = r.body;
      tocBase = r.finalUrl.isEmpty ? back : r.finalUrl;
    }

    // 【v1.26.86】自动识别「给的就是第一章」：页面上既没有「上一章」、也没有
    // 回目录的入口 —— 这一页就是开头本身，顺势往下串才是唯一正确的抓法。
    if (chainStart == null && givenWasChapter) {
      final hint = readChapterPage(tocBody, baseUrl: tocBase);
      if (hint.isChapterPage && hint.prevUrl == null && !hint.hasWayBack) {
        chainStart = tocBase;
      }
    }

    // 跳完还是章节页、又不是第一章 —— 说明这站没有能回目录的站内导航（常见于
    // JS 渲染的站：导航是图标、源码里没有文字链接）。**不能将就着抓**。
    if (chainStart == null &&
        givenWasChapter &&
        readChapterPage(tocBody, baseUrl: tocBase).isChapterPage) {
      return OpResult.fail(
        '你给的这个地址是某一章的正文，页面上也没找到能回到目录的站内导航'
        '（「返回目录 / 目录 / 开始阅读 / 书籍详情」都没有）。继续抓只会做出一本'
        '从这一章开始的残缺书，所以我停了。\n'
        '两条路：\n'
        '  · 给我**目录页**的地址（详情页里点「查看完整目录」）；\n'
        '  · 或者给我**第一章**的地址、用 `start_url` —— 我从第一章顺「下一章」'
        '一路串到底，不需要目录页。',
      );
    }

    _TocHarvest harvest;
    var preloaded = const <String, String>{};
    var chainArts = const <ArticleResult>[];
    // 【v1.29.3】「这本书自己的页面」的范围，**在第一次请求之前**就学出来。
    // 起点是目录页 / 第一章地址；链式延展时再用已知章节补一遍（见下）。
    var guard = OffBookGuard(
      BookUrlScope.forBook(
        tocUrl: tocBase,
        chapterUrls: [?chainStart],
        mirrorUrls: _mirrorsForRun(tocBase),
      ),
    );
    if (chainStart != null) {
      final walk = await _walkChain(
        chainStart,
        cap: dryRun ? 3 : (maxChapters > 0 ? maxChapters : 1500),
        report: report,
        referer: tocBase,
        guard: guard,
      );
      if (walk.entries.isEmpty) {
        return OpResult.fail(
          '从 $chainStart 开始顺「下一章」没走通：${walk.note}\n'
          '先确认这个地址打开就是一章正文（不是目录、不是 JS 空壳）。',
        );
      }
      harvest = _TocHarvest(
        walk.entries,
        TocPagePlan.none,
        walk.pages,
        note: walk.note,
      );
      preloaded = {
        for (var i = 0; i < walk.entries.length; i++)
          walk.entries[i].title: walk.texts[i],
      };
      chainArts = walk.arts;
    } else {
      harvest = await _harvestToc(tocBase, tocBody, selector, maxChapters);
    }
    final toc = harvest.entries;
    if (toc.isEmpty) {
      // 目录一页都没认出章节，但页面有「下一页」——说明连第一页都不是目录。
      return OpResult.fail(
        givenWasChapter
            ? '你给的这个地址是一章的正文，页面里也没找到「返回目录 / 目录」的入口 —— '
                  '抓不了整本。请给我**目录页**的地址（书的详情页里点「查看完整目录」，'
                  '或者章节页顶部的「目录」）。'
            : '这个页面里没认出章节链接。先用 web_fetch 打开这个地址看结构：\n'
                  '  · 如果目录是一大串 `<a>`，把容器选择器传进 `chapter_selector`（如 `#list a` / `dl dd a`）；\n'
                  '  · 如果这个页面只是书的简介页，它的目录在另一个地址（找「查看目录 / 章节目录」那个链接）；\n'
                  '  · 如果一页上有两簇章节（顶部「最新章节」+ 下面真目录）还是一团乱，'
                  '改用 `start_url` = 第一章地址，从第一章顺「下一章」串。',
      );
    }

    final titleArg = (args.str('title') ?? '').trim();
    final title = titleArg.isNotEmpty
        ? titleArg
        : (chainStart != null
              ? _bookTitleFromChapterPage(tocRes.body, tocUrl)
              : _guessTitle(tocRes.body, tocUrl));
    final author = (args.str('author') ?? '').trim();
    final pagerNote = describeTocPlan(harvest.plan, fetched: harvest.pages);
    final noteParts = <String>[
      if (pagerNote.isNotEmpty) pagerNote,
      if (harvest.note.isNotEmpty) harvest.note,
    ];
    // 【v1.26.86】目录体检（第 1 章是不是开头、章数和最大章号对不对得上）。
    // 串行模式天生正序，不做这套统计 —— 它只认到 3 章时统计必然误报。
    final sanity = chainStart != null
        ? TocSanity.clean
        : judgeTocTitles([for (final e in toc) e.title]);
    // 【v1.26.95】开抓之前先跟权威源对一次目录。
    //
    // 用户的原话是「盗版站更新慢，正版 700 章、盗版才 200 章，差这么大就
    // 不要扒了」，以及「随机抽查几张看看标题对不对」。这两条都在这里做，
    // 而且是在**下载之前** —— 抓完 200 章再告诉用户「这书不全」等于白等。
    //
    // 三种情况不比对：
    //   · 补章模式（`only`）：目录已经在书架里，用户要的是把那几章补齐；
    //   · 限了 `max_chapters`：只抓前 N 章，章数天然对不上；
    //   · 串行模式 + dry_run：串行只走 3 步，章数同样不是全书。
    CompareVerdict? cmp;
    if (!skipCompare &&
        only == null &&
        maxChapters == 0 &&
        !(chainStart != null && dryRun)) {
      args.progress('正在和权威书源对目录（章数 / 抽样标题）');
      cmp = await Compare.check(title: title, author: author, toc: toc);
      if (cmp.blocked) {
        final a = cmp.authority!;
        final bad = cmp.samples.where((x) => !x.hit).take(3).toList();
        return OpResult.fail(
          '先别扒：这个站的目录不像这本书。\n'
          '· ${a.sourceName}《${a.bookName}》${a.count} 章，本站 ${toc.length} 章'
          '（${(cmp.ratio * 100).round()}%）。\n'
          '· 抽查 ${cmp.samples.length} 章，只对上 ${cmp.hitCount} 章。\n'
          '${bad.isEmpty ? '' : '· 对不上的例子：${bad.map((x) => '第 ${x.index + 1} 章「${x.mine}」vs 原站「${x.theirs}」').join('；')}\n'}'
          '标题大面积错位，多半是镜像挂了别人的目录。换一个源，或者把 '
          '`toc_url` 换成另一个站的目录页再试。\n'
          '（章数比只用于提示更新快慢，不再据此拦截 —— 盗版正版章数本来就可能不同。）',
        );
      }
      if (cmp.short) noteParts.add(cmp.summary);
      // 【v1.26.97】映射得出「缺哪几章」，摊给用户。抽样只说「对了 4/5」，
      // 用户拿到手还是不知道下一步该补哪里；这里给出具体章号段。
      final m = cmp.map;
      if (m != null && cmp.authority != null) {
        final miss = m.missingInAuthority(cmp.authority!.count);
        if (miss.isNotEmpty && miss.length <= cmp.authority!.count) {
          noteParts.add(
            '原站有、本站没有的章节：${ChapterMap.describeMissing(miss)}'
            '（共 ${miss.length} 章）',
          );
        }
      }
    }
    args.progress('目录共 ${toc.length} 章，从${toc.first.title}开始');

    // ---- 试抓：验的不只是「抽到了字」，而是「抽对了正文」+「目录是对的」----
    if (dryRun) {
      final n = toc.length < 3 ? toc.length : 3;
      final buf = StringBuffer(
        '目录里认出 ${toc.length} 章${pagerNote.isEmpty ? '' : '（$pagerNote）'}，先试抓前 $n 章：\n',
      );
      var okCount = 0;
      var multiPage = 0;
      var swapped = 0;
      final scored = <int>[];
      for (var i = 0; i < n; i++) {
        args.progress('试抓第 ${i + 1}/$n 章 · ${toc[i].title}');
        // 串行模式走链时已经抓过了，别再打一次站。
        final art = i < chainArts.length
            ? chainArts[i]
            : await _fetchChapter(
                toc[i].url,
                toc[i].title,
                referer: tocBase,
                guard: guard,
              );
        buf.writeln('\n———— 第 ${i + 1} 章 · ${toc[i].title} ————');
        // 【逐章核对】试抓也走同一道验收线：用户看到的结论就是全量抓时会
        // 得到的结论，而不是「试抓看着还行、全量抓出一本残书」。
        final v = _judgeChapter(art, toc[i].title);
        if (art == null || !v.ok) {
          buf.writeln('（这一章不合格：${v.reason}；全量抓会回详情页按章序号重新定位再抓一次）');
          continue;
        }
        okCount++;
        if (art.pageCount > 1) multiPage++;
        if (art.containersTried > 1) swapped++;
        final q = art.quality;
        scored.add(q.score);
        final preview = art.text.length > 700
            ? '${art.text.substring(0, 700)}…'
            : art.text;
        buf
          ..writeln('核对：${v.chars} 字 · 合格（正文完整）')
          ..writeln(
            '容器：${art.containerHint} · ${art.chars} 字 / '
            '${art.paragraphs.length} 段${art.pageCount > 1 ? ' · **原站把这一章拆成 ${art.pageCount} 页，已拼好**' : ''}'
            '${art.containersTried > 1 ? ' · 首选容器抽出来是控件/导航，自动换到第 ${art.containersTried} 个候选' : ''}',
          )
          ..writeln(
            '质检：${q.score}/100 ${q.verdict}'
            '${q.issues.isEmpty ? '' : '\n  · ${q.issues.join('\n  · ')}'}',
          )
          ..writeln(preview);
      }
      // 目录只认出几十章、又没有任何分页链接 —— 长篇连载几乎不可能是这种
      // 体量，多半是这一页只渲染了前一段（JS 滚动加载）。
      final shortWarn = (toc.length < 120 && !harvest.plan.isPaged)
          ? '\n\nℹ️ 目录页只有 ${toc.length} 章、也没有分页链接 —— 多半是滚动加载的目录'
                '（页面源码里只渲染了一部分）。全量抓（dry_run=false）时会顺着'
                '每章页脚的「下一章」把后面的章节一路串下来，直到全书末尾。'
          : '';
      final checks = [
        if (noteParts.isNotEmpty) '（${noteParts.join('；')}）',
        if (sanity.hasIssues) sanity.note,
      ].join('\n');
      final worst = scored.isEmpty ? 0 : scored.reduce((a, b) => a < b ? a : b);
      final swapNote = swapped == 0
          ? ''
          : '\n\nℹ️ $swapped 章的首选容器抽出来是「字体/颜色/滚屏」这类控件条，'
                '已自动换到后面的候选容器重抽（这是本站在正文区塞了阅读设置，'
                '不是你的选择器写错了）。返回的预览就是换完之后的结果。';
      final verdict = okCount == 0
          ? '三章都没抽到正文：这站可能是 JS 渲染或拦了抓取，换个站吧。'
          : (worst < 40
                ? '抽到了字，但质检判定**不像正文**（最低 $worst 分，原因见上）——'
                      '**这个源不适合整本抓**（自动换容器也救不回来）。先用 web_fetch 看'
                      '一章的结构；仍然只有控件/导航，就换一个书源，别在这里反复调选择器。'
                : (worst < 70
                      ? '抽到了正文，但有章只有 $worst 分（可疑）。看一眼预览确认是剧情，'
                            '再 dry_run=false 全量；预览里仍是导航或控件，就换源。'
                      : '三章都抽到干净正文（最低 $worst 分），可以 dry_run=false 抓全书了。'));
      return OpResult.ok(
        '$verdict$swapNote$checks$shortWarn\n\n${buf.toString().trim()}',
        data: {
          'chaptersFound': toc.length,
          'probed': n,
          'ok': okCount,
          'multiPageChapters': multiPage,
          'containerSwaps': swapped,
          'qualityScores': scored,
          'minQuality': worst,
          'dryRun': true,
          'title': title,
          'firstUrl': toc.first.url,
          'tocPaged': harvest.pages,
          'chainMode': chainStart != null,
          'tocIssues': [for (final i in sanity.issues) i.text],
          'tocFatal': sanity.fatal,
        },
      );
    }

    // ---- 全量 ----
    // `total` 是**可变的**：目录只给了前面一部分时，后面靠「下一章」链式
    // 延展会一章一章往里加（见下）。
    var total = maxChapters > 0
        ? (maxChapters < toc.length ? maxChapters : toc.length)
        : toc.length;

    // 【补章模式】目标章号超出目录范围 → 直接说清楚，别默默抓了个寂寞。
    if (only != null) {
      final over = only.where((n) => n > total).toList()..sort();
      if (over.isNotEmpty) {
        return OpResult.fail(
          '目录里只有 $total 章，你点的第 ${over.join('、')} 章超出了范围。'
          '（章号是目录里的序号，从 1 开始。）',
        );
      }
    }

    // 章名先在本地算好：写入 TXT 与缓存锚点必须用同一个字符串，否则重抓
    // 时按名字对不上，缓存整本作废。
    final names = [
      for (var i = 0; i < total; i++)
        _cleanChapterName(toc[i].title).isEmpty
            ? '第 ${i + 1} 章'
            : _cleanChapterName(toc[i].title),
    ];

    // 【v1.26.86】体检的硬拦截：第 1 章是末章、后面还有第 1 章 —— 这种目录
    // 做出来的书一定是从结尾开始的，入库只是给下一轮返工铺路。
    if (sanity.issues.any((i) => i.blocking)) {
      return OpResult.fail(
        '这份目录明显不对，我没入库：\n${sanity.note}\n\n'
        '最稳的修法：用 `start_url` 给我**第一章**的地址（打开就是序章/第1章那一页），'
        '我从第一页顺「下一章」一路串到底，完全不看目录页 —— 串出来的必然正序、'
        '也必然包含中间每一章。\n'
        '想先搞清楚目录错在哪，就 `dry_run=true` 看结构，再给准 `chapter_selector`。',
      );
    }

    // 落盘位置提前算：全量阶段要先读上次的 TXT 当缓存。
    final host = Uri.tryParse(tocUrl)?.host ?? '站点';
    final safeName = title.replaceAll(_kUnsafeFileNameRe, '_').trim();
    // 文件名带 host：同一本书在不同站的章节可能完全不同，共用一个缓存会
    // 把 A 站的正文当成 B 站的已有章。
    final hostTag = host.replaceAll(_kUnsafeHostRe, '_');
    final stem = safeName.isEmpty ? 'scraped' : '$safeName@$hostTag';
    final dir = Directory('${await Native.filesDir()}/assistant/scrape');
    try {
      await dir.create(recursive: true);
    } catch (_) {}
    final file = File('${dir.path}/$stem.txt');

    // 【v1.26.86】「再抓一次」不能越抓越乱。
    //
    // 真事：同一本书连抓三遍，章数 201 → 387 → 767，顺序还全是反的 —— 因为
    // 每次都是「按章名补/覆盖」，旧的多余章一条不删，新认出来的又接在后面。
    // 所以留一份 sidecar 记录「上次这本的目录长什么样」，这次对不上就先停下来
    // 问一句，而不是闷头把一本好书覆盖成残书。
    final metaFile = File(
      '${dir.path}/${_stableId(chainStart ?? tocUrl)}.meta.json',
    );
    final prevMeta = await _readBookMeta(metaFile);
    if (!restart &&
        only == null &&
        prevMeta != null &&
        prevMeta.chapters.isNotEmpty) {
      final prevFirst = prevMeta.chapters.first.name;
      final newFirst = names.isEmpty ? '' : names.first;
      final moved =
          prevFirst.isNotEmpty && newFirst.isNotEmpty && prevFirst != newFirst;
      final shrunk = names.length * 10 < prevMeta.chapters.length * 8;
      if ((moved && names.length <= prevMeta.chapters.length) || shrunk) {
        return OpResult.fail(
          '这次的目录和上次对不上，我先停了，没入库：\n'
          '  · 上次第 1 章：${prevFirst.isEmpty ? '（空）' : '「$prevFirst」'}'
          '　这次第 1 章：${newFirst.isEmpty ? '（空）' : '「$newFirst」'}\n'
          '  · 上次 ${prevMeta.chapters.length} 章　这次 ${names.length} 章\n'
          '接着跑只会按章名补/覆盖，旧的多余章不会删 —— 越抓越乱。\n'
          '要么确认整本换掉（带 `restart=true`），要么先用 `trim_book` 把上次那本'
          '截到该有的章数。若上次就是因为目录错了才抓乱的，直接带 `restart=true` '
          '并改用 `start_url`（第一章地址）重抓，一步到位。',
        );
      }
    }

    // 【增量】上次抓过的章直接复用正文，只抓新增的。
    // 连载书每更几章就重扒一遍是常态，800 章全重跑要几分钟、几百次请求。
    Map<String, String> cache = const {};
    var reused = 0;
    try {
      // restart：跳过读旧缓存，等于「整本从第 1 章重新抓一遍」。
      // 注意这不删磁盘上的旧 TXT，只是不用它 —— 全量抓完会用新内容覆盖整本。
      if (!restart && await file.exists()) {
        final prev = await file.readAsString();
        final got = readChapterCache(prev, names);
        if (got != null) cache = got;
      }
    } catch (_) {
      // 读旧文件失败就当没有缓存，不影响抓取。
    }
    // 串行模式：刚才走链时正文已经在手里了，直接当缓存用，别再下一遍。
    // 磁盘上的旧正文垫在下面补缺口（走链中断时能救回后面几章）。
    if (preloaded.isNotEmpty) {
      cache = {...cache, ...preloaded};
    }

    final bodies = List<String?>.filled(total, null, growable: true);
    // 【v1.29.3】目录认出来之后重学一次范围：链式延展只拿到第一章地址时，
    // 这里的整本目录能学到「哪些路径形状 / 书 ID 是这本书的」。
    guard.updateScope(
      BookUrlScope.forBook(
        tocUrl: tocBase,
        chapterUrls: [for (final e in toc) e.url],
        mirrorUrls: _mirrorsForRun(tocBase),
      ),
    );
    // 第 i 章正文页上的「下一章」地址。抓取时顺手记下（不额外发请求），
    // 用来判断「目录是不是只给了前面一部分」。
    final nextHops = <int, String>{};
    var next = 0;
    var failed = 0;
    var attempted = 0;
    var multiPage = 0;
    var containerSwaps = 0;
    var okCount = 0;
    var consecutiveFail = 0;
    var aborted = false;
    // 【逐章核对】不合格的章：章号（1 基）→ 原因。最后摊给用户，让「补第 N 章」
    // 有的放矢，而不是一句笼统的「有章抓失败」。
    final badChapters = <int, String>{};
    var refound = 0;
    const concurrency = kScrapeConcurrency;
    // 串行下连续失败 5 章就收手：正常站点不会连错 5 次，且每章之间本来就歇
    // 300ms，这多半是站方限流或封了 UA。继续打只会把 800 章全打一遍、每个都
    // 等 15 秒超时，用户的电和流量全白烧。
    const tripAt = 5;

    // 【自适应降速】熔断只有「停止」一档，太粗：连续错 3 次时站方多半只是
    // 嫌你太快，此时把请求串成一条、每两次之间留间隔，往往就过去了；真到
    // 12 次才收手。正常站 gap=0，不排队，5 并发全速。
    var gate = Future<void>.value();
    Future<void> throttle(int fails) {
      final gap = _backoffGap(fails);
      if (gap <= 0) return Future<void>.value();
      final chained = gate.then(
        (_) => Future<void>.delayed(Duration(milliseconds: gap)),
      );
      gate = chained;
      return chained;
    }

    // 质检样本：章名 + 分数。缓存复用的章也记（它是上次抓的，同样可能抽错）。
    final scored = <(String, int)>[];

    // 已有正文的章先填进去，worker 只会碰真正缺的那些。
    //
    // 【补章模式的两条硬规矩】
    // 1. **没缓存就拒绝**。补章只重抓目标几章、其余靠上次的 TXT 拼回来；如果
    //    上次根本没成功抓过整本，拼出来的是一本只剩这几章的书 —— 把一本好书
    //    覆盖成残书，比不补更糟。
    // 2. **目标章一律重抓**，哪怕缓存里有。用户是来修它的，复用等于没修。
    final queue = <int>[];
    for (var i = 0; i < total; i++) {
      final targeted = only == null || only.contains(i + 1);
      final hit = cache[names[i]];
      if (targeted) {
        queue.add(i);
        continue;
      }
      if (hit != null) {
        bodies[i] = hit;
        reused++;
        okCount++;
        scored.add((names[i], judgeArticle(hit.split('\n\n')).score));
      }
    }

    if (only != null) {
      if (cache.isEmpty) {
        return OpResult.fail(
          '这本还没有抓好的正文（找不到上次的缓存），补章会把书覆盖成只剩这几章。\n'
          '先用完整模式跑一遍（不带 only），成功之后再补。',
        );
      }
      final noCache = [
        for (var i = 0; i < total; i++)
          if (!only.contains(i + 1) && bodies[i] == null) i + 1,
      ];
      if (noCache.isNotEmpty) {
        // 上次那本本来就有空洞（比如熔断过）—— 补完这几章还是会留洞，
        // 与其让用户以为「补好了」，不如先把话说清楚。
        args.progress('提示：另有 ${noCache.length} 章在旧文件里也没有正文');
      }
    }

    Future<void> worker() async {
      while (true) {
        if (aborted) return;
        final qi = next++;
        if (qi >= queue.length) return;
        final i = queue[qi];
        // 排队点放在取号之后：降速时每个 worker 手里的章都等同一道闸门，
        // 而不是各自睡一觉（那样并发还在，只是整体变慢，照样打站方）。
        await throttle(consecutiveFail);
        if (aborted) return;
        attempted++;
        // 带上地址：用户在界面上能直接点进去看那一页，判断到底在扒什么。
        report(
          only == null
              ? '正在扒取第 ${i + 1}/$total 章 · ${toc[i].url}'
              : '正在补抓第 ${i + 1}/$total 章 · ${toc[i].url}',
        );
        // 【逐章核对】抓到不算数，**核过字数和残章特征**才算这一章完成；
        // 不合格就回目录页按章序号重新定位这一章再抓一次（用户原话：
        // 「没有正文就去书籍详情页找到那一章的按钮点击去扒取」）。
        final got = await _fetchVerifiedChapter(
          toc[i].url,
          toc[i].title,
          tocBase,
          i,
          selector: selector,
          guard: guard,
          onNextChapter: (u) => nextHops[i] = u,
          report: report,
          reportKey: reportKey,
        );
        final art = got.art;
        final verdict = got.verdict;
        if (art == null || !verdict.ok) {
          failed++;
          badChapters[i + 1] = verdict.reason;
          if (++consecutiveFail >= tripAt) aborted = true;
        } else {
          if (got.url != toc[i].url) refound++;
          consecutiveFail = 0; // 一次成功就恢复全速
          okCount++;
          if (art.pageCount > 1) multiPage++;
          if (art.containersTried > 1) containerSwaps++;
          bodies[i] = art.text;
          scored.add((names[i], art.quality.score));
          reportKey('第 ${i + 1} 章核对通过：${verdict.chars} 字');
        }
        // 【慢点没所谓，要的是稳定】串行时每章之间歇一会儿再动下一章。
        if (concurrency <= 1 && qi + 1 < queue.length && !aborted) {
          await Future<void>.delayed(kScrapeChapterGap);
        }
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);

    // ==== 熔断后的补救 ====
    //
    // 熔断停的是「连打」这个节奏，不是这个站。连续 5 章失败通常是站方嫌快，
    // 把节奏放更慢、每章之间留 1.5 秒，多数站就放行了。
    //
    // 只补「少量缺口」：缺几十章是限流，缺几百章是封了或站挂了，慢速补也
    // 补不回来 —— 那种情况如实说，让用户过一会儿用同一个地址重跑（增量只
    // 补新章，不会重下）。
    if (aborted) {
      final pending = [
        for (var i = 0; i < total; i++)
          if (bodies[i] == null) i,
      ];
      if (pending.isNotEmpty && pending.length <= 60) {
        report('连续失败触发了保护，改成慢速把缺的 ${pending.length} 章补回来');
        aborted = false;
        consecutiveFail = 0;
        for (final i in pending) {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          report('慢速补抓 第 ${i + 1}/$total 章 · ${toc[i].url}');
          attempted++;
          final got = await _fetchVerifiedChapter(
            toc[i].url,
            toc[i].title,
            tocBase,
            i,
            selector: selector,
            guard: guard,
            report: report,
            reportKey: reportKey,
          );
          final art = got.art;
          if (art == null || !got.verdict.ok) {
            if (++consecutiveFail >= tripAt) {
              aborted = true;
              break;
            }
            continue; // 第一遍已经算过这次失败，不重复计
          }
          consecutiveFail = 0;
          bodies[i] = art.text;
          okCount++;
          failed--; // 这一章第一遍失败过，现在补上了
          badChapters.remove(i + 1);
          if (art.pageCount > 1) multiPage++;
          if (art.containersTried > 1) containerSwaps++;
          scored.add((names[i], art.quality.score));
        }
      }
    }

    // ==== 链式延展：目录只给了前面一部分时，顺着「下一章」往下串 ====
    //
    // 真站反例：`book.sfacg.com/Novel/730611/MainIndex/` 的目录是 JS 懒加载，
    // 源码里只渲染前 63 章，剩下的七百多章既不在页面里、也没有页码分页可点。
    // 按目录建书，做出来是一本「63 章的书」——用户读到第 63 章就断了，还以为
    // 作者断更。这类站没有别的入口，但**每一章的正文页上都有「下一章」**。
    //
    // 这条相邻关系是站方自己给的，不依赖目录结构，所以能救所有「滚动加载
    // 目录 / 目录只渲染一页」的站。目录完整的书零开销：最后一章的「下一章」
    // 只会是「下一本书」或「完结」，串一次抽不到正文就停，代价一个请求。
    var extended = 0;
    final extEntries = <TocEntry>[];
    if (only == null && maxChapters == 0 && okCount > 0 && !aborted) {
      final tocUrls = {for (final e in toc) e.url};
      // 【v1.26.86】整本都从缓存复用时，手里一条「下一章」记录都没有 ——
      // 探一次尾章把它拿到，否则新更的章永远发现不了（增量更新就是这么哑掉的）。
      // 代价一个请求，换「连载书点一下就能补上新章」。
      if (total > 0 && !nextHops.containsKey(total - 1)) {
        report('核对尾章后面有没有新章');
        await _fetchChapterRetry(
          toc[total - 1].url,
          toc[total - 1].title,
          referer: tocBase,
          onNextChapter: (u) => nextHops[total - 1] = u,
          guard: guard,
        );
      }
      // 从目录末尾往前找第一个「下一章指向目录之外」的章。倒着找是因为
      // 熔断时末尾几章没抓到（nextHops 里没有），靠前的才是真尾巴。
      String? tail;
      for (var i = toc.length - 1; i >= 0; i--) {
        final hop = nextHops[i];
        if (hop == null) continue;
        if (tocUrls.contains(hop)) break; // 下一章是目录里的已知章 → 目录本身是完整的
        tail = hop;
        break;
      }
      if (tail != null) {
        final extSeen = {...tocUrls};
        final extCap = 1500 - total; // 与 max_chapters 的硬上限一致
        var extFail = 0;
        String? cur = tail;
        while (cur != null && extended < extCap) {
          if (!extSeen.add(cur)) break; // 尾章的「下一章」指回第一章 → 环，停
          // 【v1.29.3】「下一章」指向的不是这本书的章节（书 ID 变了 / 跳到推荐位）
          // 就**不发请求**，直接收尾。以前是抓回来看质检分，白烧一次请求。
          if (!guard.scope.accepts(cur)) {
            guard.skipped++;
            if (guard.samples.length < 3) guard.samples.add(cur);
            break;
          }
          report('目录只到第 $total 章，正顺着「下一章」往后串：第 ${total + 1} 章 · $cur');
          String? hop;
          final art = await _fetchChapterRetry(
            cur,
            '',
            referer: tocBase,
            onNextChapter: (u) => hop = u,
            guard: guard,
          );
          if (art == null || !art.ok) {
            if (++extFail >= 6) break;
            cur = hop;
            continue;
          }
          // 「下一章」指到推荐页、下一本书的简介、或者广告页时，抽出来的
          // 是一堆导航文字。质检一票否决 —— 宁可少串，不能把垃圾串成书。
          final q = judgeArticle(art.paragraphs);
          if (q.score < 45) break;
          extFail = 0;
          final nm = _cleanChapterName(art.title);
          names.add(
            nm.isEmpty
                ? '第 ${total + 1} 章'
                : (nm.length > 60 ? nm.substring(0, 60) : nm),
          );
          bodies.add(art.text);
          extEntries.add(
            TocEntry(
              title: names.last,
              url: cur,
              index: toc.length + extEntries.length,
            ),
          );
          scored.add((names.last, q.score));
          okCount++;
          total++;
          extended++;
          cur = hop;
        }
      }
    }

    // 【v1.26.86】去脏章：剥掉来源行之后只剩几十个字的一律当「没抓到」。
    //
    // 真事：某本书的第 1 章正文只有 72 字，内容就是那行「本书抓取自 …」——
    // 因为这一章的正文页本身是空壳（防盗页 / 广告页 / 只有导航），抽出来只有
    // 残渣。把它当一章写进书里，读者看到的就是「第一章 = 一句话」，还以为
    // 作者在玩意识流。宁可留一句「本章没抓到」（可以单独补抓），也不要假章。
    var dirty = 0;
    for (var i = 0; i < total; i++) {
      final t = bodies[i];
      if (t == null) continue;
      final plain = stripSourceLines(t).trim();
      // chapterBodyTooThin 就是「剥来源行 + trim 后不足 80 字」；上面已算过
      // plain，不再把整章正文重新 split/join/trim 一遍。
      if (plain.length < 80) {
        bodies[i] = null;
        okCount--;
        dirty++;
        badChapters[i + 1] = '剥掉来源行后只剩几十字（空壳页/防盗页）';
        continue;
      }
      bodies[i] = plain;
    }
    // 串行模式的正文是刚走链抓下来的，别在结果里说成「复用上次的」。
    if (chainStart != null) reused = 0;

    // 【计数必须数「手里真有正文的章」】
    // 旧写法 `okCount = total - failed` 在熔断时会把**从没抓过的章**算成成功：
    // 800 章抓到 100 章后中止，failed=12，于是报「788 章成功」—— 用户在书架
    // 上看到 788 章，翻开一半往后全是空的。这类数字不能猜，只能数。
    final missing = total - okCount;
    final unreached = missing - failed - dirty; // 熔断后没派出去、也没被去脏章剔掉的章
    final qc = summarizeQuality(scored);
    if (okCount == 0) {
      return OpResult.fail(
        '$total 章一章都没抽到正文，没做成书。'
        '${aborted ? '（连续失败 $tripAt 次已中止 —— 多半是被限流或拦了，过一会儿再试或换个站）' : ''}'
        '先用 dry_run 定位问题。',
      );
    }
    // 多数章都被判「不像正文」时，做出来的是一本错书，宁可不入库。
    if (qc.mostlyBad) {
      return OpResult.fail(
        '抓到的 ${qc.total} 章里有 ${qc.bad} 章被判定为「不像正文」，'
        '这不是缺章，是抽错了容器 —— 没入库。\n'
        '${qc.worst.isEmpty ? '' : '最不像的是 ${qc.worst.join('、')}。\n'}'
        '用 dry_run 看一章的结构，调 `chapter_selector` 或换站。',
      );
    }
    // 比例门槛只看**真正发过请求**的章：熔断导致的大片空缺不是「抓不对」，
    // 而是「抓不完」，两种情况该给不同的建议。
    final okFetched = okCount - reused;
    if (!aborted && attempted > 0 && okFetched * 10 < attempted * 4) {
      return OpResult.fail(
        '这一轮试了 $attempted 章，只成功 $okFetched 章，比例太低。'
        '这是「抓不全」而不是「抓不对」：检查目录是不是还有分页，或把章节选择器给准一点。',
      );
    }

    // 【v1.26.66】正文首页写一行来源：连回这本书在源站的详情页。
    //
    // 用户原话：「让 AI 在书本内容的第一页的前面写上来源的网址地址，可点进去的
    // 网址那个指向那个网站书籍详情页」。写在**第 1 章正文最前面**（不是元信息），
    // 这样导出、分享、换设备都带着；阅读器把裸 URL 画成可点链接，点进去是详情页
    // 而不是又一屏章节列表。重抓时 withSourceLine 会先剥旧行，不会叠成两三行。
    final detailUrl = detailUrlFrom(tocUrl);
    final sourceLine = sourceLineOf(
      sourceName: 'AI 扒取 · $host',
      url: detailUrl,
    );
    var anchor = -1;
    for (var i = 0; i < total; i++) {
      if (bodies[i] != null) {
        anchor = i;
        break;
      }
    }
    if (anchor >= 0) {
      bodies[anchor] = withSourceLine(bodies[anchor]!, sourceLine);
    }

    // ---- 智能合章 ----
    //
    // 【v1.30.6】用户原话：「他本来正文就只有 500 多章，硬要分成 700 多章」。
    // 盗版镜像为了插广告、绕过单页字数上限，会把一章切成
    // `分卷阅读12` / `第1008节` / `…(2/2)` 几条，目录里各算一章 —— 读者翻到
    // 那条是 60 个字，剧情断在中间。这里在**拼书之前**按相邻关系并回去。
    //
    // 判据与全局守门见 `chapter_merge.dart`：宁可漏并不可错并（并错了只能
    // 重抓整本），所以只在「名字就写着残片 / 短得离谱且前一章很长 /
    // 与前一章同主干」三种情况下动手。
    final merge = ChapterMerger.run(names, bodies);
    final outNames = merge.names;
    final outBodies = merge.bodies;

    // ---- 拼书 ----
    final book = StringBuffer();
    book
      ..writeln(title)
      ..writeln(author.isEmpty ? '' : author)
      ..writeln();
    for (var i = 0; i < outNames.length; i++) {
      final text = outBodies[i];
      book
        ..writeln(outNames[i])
        ..writeln();
      // 没抓到的章也要留位置。旧写法 `if (text == null) continue` 会让这一章
      // **整条消失**：读者从第 200 章直接跳到第 202 章，剧情断了却看不出断在
      // 哪，只会以为是作者写漏了。留一行占位，至少让人知道缺的是这一章。
      if (text == null) {
        book
          ..writeln('（本章没抓到。跟 AI 说「补第 ${i + 1} 章」，它只重抓这一章，不会重下整本）')
          ..writeln();
        continue;
      }
      book
        ..writeln(text)
        ..writeln();
    }
    final content = book.toString();
    // 字数只数真正文：缺章占位那几行不算「写进书里的字」。
    final chars = outBodies.fold<int>(0, (s, e) => s + (e?.length ?? 0));
    if (chars < 500) {
      return OpResult.fail('拼出来的正文只有 $chars 字，太少，没入库。先用 dry_run 看看抽到了什么。');
    }

    await file.writeAsString(content, flush: true);

    try {
      final r = await app.importLocalFile(
        PickedFile(file.path, '$stem.txt'),
        sourceName: 'AI 扒取 · $host',
        titleOverride: title.isEmpty ? null : title,
        authorOverride: author.isEmpty ? null : author,
        // 详情页地址存进 Book.sourceUrl2：换封面时拿它当 Referer 回原站找图。
        sourceUrl2Override: detailUrl,
      );
      final notes = <String>[
        ...noteParts,
        if (chainStart != null) '按「下一章」串行抓的，不依赖目录页（天然正序）',
        if (only != null) '补章模式：只重抓了 ${only.length} 章，其余沿用上次的正文',
        if (extended > 0)
          '目录页只给了 ${toc.length} 章，剩下 $extended 章是顺着每章页脚的「下一章」'
              '一路串下来的',
        if (multiPage > 0) '$multiPage 章原站拆成了多页，已全部拼回整章',
        // 合章结果要明说：用户看到书架上的章数比源站目录少，得知道是
        // 「并了残片」而不是「丢章了」。
        if (merge.note.isNotEmpty) merge.note,
        if (containerSwaps > 0)
          '$containerSwaps 章的首选容器抽到的是阅读控件/导航残渣，已自动换候选容器重抽'
              '（这个站的正文 class 名不可信，但正文抓到了）',
        if (dirty > 0) '$dirty 章正文只有几十字（空壳页/防盗页），已留成「没抓到」占位，可单独补',
        if (reused > 0) '其中 $reused 章复用上次抓好的正文（只补了新章，没重下）',
        if (refound > 0)
          '$refound 章的原地址没有完整正文（多半指向了分卷索引页），已回详情页按章序号'
              '重新定位后补齐',
        if (badChapters.isNotEmpty)
          '有 ${badChapters.length} 章反复抓不到完整正文，章号：'
              '${_describeBadChapters(badChapters)}'
              '（它们留成了「没抓到」占位；跟 AI 说「补第 N 章」只重抓那几章）',
        if (failed > 0) '$failed 章抓取失败，已跳过',
        if (unreached > 0) '$unreached 章因为中止**根本没去抓**',
        if (guard.skipped > 0)
          '跳过了 ${guard.skipped} 个指向别的书的链接（推荐位/广告/别书简介），'
              '这些页面不抓、没去探索',
        if (qc.note.isNotEmpty) qc.note,
      ];
      // 【v1.26.86】把这次的目录写进 sidecar：下次再抓同一本时，用来核对
      // 「第 1 章还是不是那一章、章数有没有突然变少」，也是串行模式的增量依据。
      await _writeBookMeta(
        metaFile,
        _BookMeta(
          title: title,
          tocUrl: tocUrl,
          startUrl: chainStart ?? '',
          chapters: [
            for (var i = 0; i < toc.length; i++)
              _MetaChapter(name: names[i], url: toc[i].url),
            for (final e in extEntries) _MetaChapter(name: e.title, url: e.url),
          ],
        ),
      );
      // 【v1.26.61】把「这本书从哪个站抓的、抓到第几章」记进 AI 记忆，下次
      // 用户再提「续抓/补抓那本」时，AI 不用再问一遍站点和进度。记忆开关关着
      // 时这里什么都不做（remember 内部按开关短路由 runner 层控制，这里仅在
      // 抓取已经发生、且是正常全量抓时记一笔）。
      _rememberScrapedBook(title, host, tocUrl, okCount, total);
      // 【v1.26.64】部分成功时的提示要「可操作」而不是「再试一次」。
      // 很多站免费只放前几章、后面要登录/付费 —— 这时反复重抓同一个站是纯浪费。
      // 明确给出两条路：先确认是不是限流（等一会重试仍停在同一章 = 站里没有），
      // 然后就换源补后面，而不是在同一个抓不到的地址上死磕。
      final tailGap = okCount > 0 && missing > 0;
      // 【v1.29.2】交付前先自己核一遍账：目录里有多少章、真正写进 TXT 的有多少章。
      //
      // 用户的原话是「AI 明明扒取了 700 多章，入库的只有第一卷」—— 抓取侧
      // 到底完整没有，不能靠「okCount 看着挺大」来自证。这里把三个数字摊开：
      //   · `tocChapters`：目录条目数（已含卷展开与链式延展）；
      //   · `writtenChapters`：真正写进 TXT 的章数（`names` 的长度，缺章占位也算）；
      //   · `tocVolumes`：认到的卷数，没分卷时为 0。
      // 两个章数不等就**显式报警**，绝不静默 —— 后面的 `importLocalFile`
      // 会按章名重新切一遍 TXT，那一步丢章时用户只能靠这句话去查。
      final tocChapters = toc.length + extEntries.length;
      // 合章会让「写进 TXT 的章数」比目录条目少 —— 被并掉的那几条已经
      // 跟在上一章正文里了，不是丢章。把合并数加回来再核对，免得每次都
      // 误报「差 N 章，入库后可能缺章」。
      final writtenChapters = outNames.length + merge.merged;
      final gapChapters = writtenChapters - tocChapters;
      return OpResult.ok(
        '${r.message}\n本轮入库 $okCount/$total 章、${(chars / 10000).toStringAsFixed(1)} 万字，'
        '已按章节切好，离线可读。'
        '\n目录 $tocChapters 章${harvest.tocVolumes > 0 ? '（${harvest.tocVolumes} 卷）' : ''}，'
        '写进 TXT $writtenChapters 章。'
        '${gapChapters == 0 ? '' : '\n⚠️ 写进 TXT 的章数和目录不一致（差 $gapChapters 章），'
                  '入库后可能缺章 —— 入库完成再核对一次书架章数。'}'
        '${notes.isEmpty ? '' : '\n${notes.join('；')}。'}'
        '${aborted ? '\n⚠️ 连续 $tripAt 章抓不下来，提前收工了 —— 这本书先做到了第 $okCount 章附近，'
                  '后面 $unreached 章还没抓。' : ''}'
        '\n**下一步（重要）**：'
        '1. 去「书架」点开这本书，翻几章看看正文对不对（首章、中间一章、末章）。'
        '2. 校对没问题后，**问我要不要配封面** —— 我会去内置书源里搜同名书，拿它的封面。别自己乱试接口。'
        '3. 有章节读不出正文就告诉我章号，我用 `audit_book_chapters` 定位 + 本次 `only` 只补那几章。'
        '${tailGap ? '\n👉 这本书现在**能读前面 $okCount 章**了（已入库，先交付）。'
                  '缺的 $missing 章不要在同一站反复重抓：'
                  '① 若是限流，等一会儿拿同一 toc_url 再跑一次，已抓的会复用、只补缺的；'
                  '② 若重试后**还是停在同一章**，说明这个站免费只给到这儿（后面要登录/付费），'
                  '换一个源补后面 —— 用 `fetch_novel` 抓同名书（它自带跨源补章），'
                  '或换另一个 `toc_url`。别在抓不到的同一页上死磕。' : ''}',
        data: {
          'title': title,
          'chapters': okCount,
          'failed': failed,
          'unreached': unreached,
          'skippedOffBook': guard.skipped,
          if (guard.samples.isNotEmpty) 'skippedOffBookSamples': guard.samples,
          'reused': reused,
          'chars': chars,
          'extended': extended,
          if (only != null) 'only': only.toList()..sort(),
          'multiPageChapters': multiPage,
          'containerSwaps': containerSwaps,
          'refound': refound,
          if (badChapters.isNotEmpty)
            'badChapters': [
              for (final k in badChapters.keys.toList()..sort())
                {'no': k, 'reason': badChapters[k]},
            ],
          'tocPages': harvest.pages,
          'tocChapters': tocChapters,
          'writtenChapters': writtenChapters,
          'tocVolumes': harvest.tocVolumes,
          'aborted': aborted,
          'partial': tailGap,
          'quality': {'good': qc.good, 'weak': qc.weak, 'bad': qc.bad},
          'path': file.path,
          'bookId': r.book.id,
        },
      );
    } catch (e) {
      return OpResult.fail(
        '正文抓好了（${(chars / 10000).toStringAsFixed(1)} 万字，存在 ${file.path}），'
        '但入库失败：$e',
      );
    }
  }

  /// 抓全目录：读首页，再按分页方案把剩下的页抓回来，按 URL 去重合并。
  ///
  /// 【为什么要翻页】真站反例：SF 的 `MainIndex/` 只渲染前 63 章，其余在
  /// 分页 / 滚动加载里；不少盗版站把 1000 章切成 `index_1..index_40.html`，
  /// 还有写成「1-100章 / 101-200章」区间链接的。只读首页就当成全书，
  /// 做出来的是「63 章的书」，用户读到最后以为作者断更。
  ///
  /// 【页序是硬的】`page-links` 模式并发抓没问题，但**必须按页码顺序合并**：
  /// 旧实现谁先抓完谁先插，第 3 页插到第 2 页前面，目录就天然错位了。
  ///
  /// [maxChapters] 只用来早停：只要前 50 章时没必要把 40 页目录全抓一遍。
  Future<_TocHarvest> _harvestToc(
    String firstUrl,
    String firstBody,
    String selector,
    int maxChapters,
  ) async {
    final entries = <TocEntry>[];
    final seen = <String>{};
    final notes = <String>[];
    var skipped = 0;
    var trustworthy = true;

    /// 读一页目录，返回这一页认到的章节（批内已按 URL 去重）。
    List<TocEntry> readPage(String html, String base) {
      // 【v1.29.3】SF / 菠萝包优先：目录是 `div.mulu` + `ul.mulu_list`，章节
      // 地址 `/c/<章ID>/` 每章都不同 —— 通用「同目录才算同一本书」的判据
      // 会把整卷当噪声丢掉（实测 765 章只剩 648，第四、六卷全没）。这里按
      // 站方给的卷结构直接收，不猜形状。
      if (isSfHost(firstUrl) || isSfHost(base)) {
        final sf = sfTocEntries(html, baseUrl: base);
        if (sf.length >= 3) {
          // SF 的卷结构是站方自己排的，按卷顺序直接信 DOM，不再按序号翻。
          return sf;
        }
      }
      final r = readTocFull(
        html,
        baseUrl: base,
        selector: selector.isEmpty ? null : selector,
      );
      skipped += r.skipped;
      if (r.overrodeSelector) {
        notes.add('你给的 chapter_selector 只圈到「最新章节」那种短块，已改用页面上的完整目录');
      }
      if (!r.trusted) trustworthy = false;
      return r.entries;
    }

    int addBatch(List<TocEntry> batch) {
      var n = 0;
      for (final e in batch) {
        // 硬上限 3000：再多的目录多半是把整站链接收进来了。
        if (entries.length >= 3000) break;
        if (!seen.add(e.url)) continue;
        entries.add(
          TocEntry(title: e.title, url: e.url, index: entries.length),
        );
        n++;
      }
      return n;
    }

    addBatch(readPage(firstBody, firstUrl));
    var pages = 1;
    var tocHtml = firstBody;
    var tocBase = firstUrl;

    // 【v1.26.44】「只会扒最新一章」的根因：AI 给的常常是书的**详情页**，
    // 页面上那十来条链接全是「最新章节」（还倒序）。只按这一页建目录，
    // 做出来的书从第 800 章开始、往后只有 10 章。详情页里那个「查看完整
    // 目录」的链接才是真目录，先跟过去再说。
    if (entries.length < 30) {
      final link = findTocEntryLink(firstBody, baseUrl: firstUrl);
      if (link != null && link != firstUrl) {
        final r = await _get(link, referer: firstUrl);
        if (r != null) {
          final actual = r.finalUrl.isEmpty ? link : r.finalUrl;
          final before = entries.length;
          final fresh = readPage(r.body, actual);
          // 只有真的多出章节才认这个页面 —— 有的站「目录」链接指回详情页。
          if (fresh.isNotEmpty) {
            pages++;
            tocHtml = r.body;
            tocBase = actual;
            if (before < 30) {
              // 【v1.26.86】详情页那十几条是**预览**，不是目录。用完整目录整个
              // 替掉，而不是拼在前面 —— 拼上去就是「从第 812 章开始，然后被
              // 笨拙地接回第 1 章」，一本书两种顺序。
              entries.clear();
              seen.clear();
              addBatch(fresh);
              notes.add('详情页上的「最新章节」预览块已被完整目录整体替换');
            } else {
              addBatch(fresh);
            }
          }
        }
      }
    }

    // 【v1.26.44】分卷目录：目录页只列「第一卷 / 第二卷 …」，章节在卷页里。
    // 光看首页只有三五个链接，照它扒一章正文都抽不到 —— 用户看到的是
    // 「这书扒不下来」。这里把卷页展开成章节，顺序按卷的顺序接起来。
    //
    // 【v1.26.99】「只抓到第一卷就停了」的根因在判据上，不在抓取上：
    //   · 旧判据 `volumes.length * 2 >= entries.length`（卷要占条目一半以上）
    //     把「第一卷标题 + 50 章 + 第二卷标题 + 第三卷标题」这种**只渲染了
    //     第一卷章节**的目录页排除掉了（3*2=6 < 53）→ 不展开 → 书只有 50 章；
    //   · 旧循环 `volumes.take(24)` 硬上限 24 卷，第 25 卷之后静默消失。
    // 判据与展开顺序都搬进 volume_expand.dart 的纯函数里，可以离线单测。
    final volPlan = planVolumeExpansion(entries);
    var tocVolumes = 0;
    if (volPlan.isVolumeToc) {
      final chaptersByVolume = <String, List<TocEntry>>{};
      var failedVolumes = 0;
      for (final v in volPlan.volumesToExpand) {
        final r = await _get(v.url, referer: tocBase);
        if (r == null) {
          failedVolumes++;
          continue;
        }
        pages++;
        final sub = readToc(
          r.body,
          baseUrl: r.finalUrl.isEmpty ? v.url : r.finalUrl,
          selector: selector.isEmpty ? null : selector,
        );
        // 卷页里再出现卷名就跳过（不做多层递归，避免抓成整站）。
        final subClasses = classifyTocTitles([for (final e in sub) e.title]);
        chaptersByVolume[v.url] = [
          for (var i = 0; i < sub.length; i++)
            if (!subClasses[i].isVolume) sub[i],
        ];
      }
      // 【v1.29.2】旧写法 `merged.length > before` + `entries.clear()..addAll(merged)`：
      //   · `mergeVolumeExpansion` 在「一卷都没换成」时原样返回**同一个列表**，
      //     这时 merged.length 是含卷名的条目数、闸门比的 before 不含卷名 →
      //     恒成立 → clear 之后 addAll 自己是个空表 → **目录被清空**；
      //   · 换掉之后 `seen` 还停着替换前的 URL，随后 findTocPages 抓分页页时
      //     去重挡不住卷页已收的章节 → 同一章进目录两次（720 变 840）。
      // 两件事都收进 `adoptVolumeExpansion`（纯函数，可单测）。
      final adopted = adoptVolumeExpansion(
        entries,
        seen,
        volPlan,
        chaptersByVolume,
      );
      if (adopted) {
        tocVolumes = volPlan.totalVolumes;
        notes.add(volPlan.reason);
        if (volPlan.truncated) {
          notes.add(
            '这本书共 ${volPlan.totalVolumes} 卷，本次只展开了前 '
            '${volPlan.volumesToExpand.length} 卷 —— 后面几卷的章节还没抓，'
            '要整本得再跑一次并指定后面的卷页地址',
          );
        }
        if (failedVolumes > 0) {
          notes.add('$failedVolumes 个卷页没抓到，这几卷的章节暂时缺失（可重跑补上）');
        }
        // 卷页里的章节各自是正序的，但卷的顺序可能是倒的（新卷在上）。
        // 这一支不走「信 DOM」，最后统一按序号翻正一次。
        trustworthy = false;
      } else if (failedVolumes > 0) {
        // 【v1.29.2】采用失败也要把卷数报出去 —— 「6 个卷页全 403」时
        // 用户至少要知道这是本 6 卷的书、不是这一页没章节。
        tocVolumes = volPlan.totalVolumes;
        notes.add(
          '这是分卷目录（共 ${volPlan.totalVolumes} 卷），但 $failedVolumes 个卷页抓取失败，'
          '暂时只有目录页上现成的章节',
        );
      }
    }

    if (skipped > 0 && !notes.any((n) => n.contains('预览块'))) {
      notes.add('页面顶部的「最新章节」短块已跳过，取的是下面完整目录的顺序');
    }

    final plan = findTocPages(tocHtml, baseUrl: tocBase);
    List<TocEntry> finish() {
      // 【v1.26.86】认对了目录容器（一页几十上百章）就**完全信它的 DOM 顺序**。
      // 这本书的章名混着「序章 / 1~德行？ / 第五卷 207~亲笔信 / 第66章 /
      // 上架感言 / 终幕」，序号解析不出谁在前；按数字翻只会把正序翻成倒序。
      final ordered = trustworthy ? entries : normalizeTocOrder(entries);
      return _reindex2(ordered);
    }

    final note = notes.isEmpty ? '' : notes.join('；');
    if (!plan.isPaged) {
      return _TocHarvest(
        finish(),
        plan,
        pages,
        note: note,
        tocVolumes: tocVolumes,
      );
    }

    bool enough() => maxChapters > 0 && entries.length >= maxChapters;

    if (plan.mode == 'range-links' || plan.mode == 'next-link') {
      // 区间式（`1-100章`）与单链式都必须**串行**：后者要顺着「下一页」找下
      // 一页，前者虽然一次给全 9 个地址，但并发抓回来谁先到谁先插，目录顺序
      // 就跟着请求完成顺序抖了。
      var cur = plan.pages.first;
      var ref = tocBase;
      final visited = <String>{tocBase};
      final queue = [...plan.pages];
      var qi = 0;
      for (var hop = 0; hop < 60; hop++) {
        if (enough()) break;
        cur = qi < queue.length ? queue[qi] : cur;
        qi++;
        if (!visited.add(cur)) break;
        final r = await _get(cur, referer: ref);
        if (r == null) {
          if (plan.mode == 'range-links') continue; // 区间页偶发失败，接着下一段
          break;
        }
        final actual = r.finalUrl.isEmpty ? cur : r.finalUrl;
        addBatch(readPage(r.body, actual));
        pages++;
        ref = actual;
        if (plan.mode == 'range-links') {
          if (qi >= queue.length) break; // 区间地址是一次性给全的，走完就完
          continue;
        }
        final p = findTocPages(r.body, baseUrl: actual);
        if (!p.isPaged) break;
        cur = p.pages.first;
      }
    } else {
      // 页码组：并发抓，但按页码顺序合并。
      final targets = plan.pages;
      final gotBodies = List<String?>.filled(targets.length, null);
      final gotUrls = List<String>.filled(targets.length, '');
      var cursor = 0;
      Future<void> worker() async {
        while (true) {
          if (enough()) return;
          final k = cursor++;
          if (k >= targets.length) return;
          final r = await _get(targets[k], referer: tocBase);
          if (r == null) continue;
          gotBodies[k] = r.body;
          gotUrls[k] = r.finalUrl.isEmpty ? targets[k] : r.finalUrl;
          pages++;
        }
      }

      await Future.wait([for (var t = 0; t < 3; t++) worker()]);
      for (var k = 0; k < targets.length; k++) {
        final body = gotBodies[k];
        if (body == null) continue;
        addBatch(readPage(body, gotUrls[k]));
      }
    }

    return _TocHarvest(
      finish(),
      plan,
      pages,
      note: note,
      tocVolumes: tocVolumes,
    );
  }

  /// 从第一章开始，顺着每页的「下一章」一路串到底。
  ///
  /// 【为什么这是最稳的一条路】目录页是不可靠的：它可能把顶部「最新章节」
  /// 倒序块当目录、可能把 822 章切成 9 页区间链接、也可能一页里两簇章节。
  /// 但**章节页上的「下一章」是站方自己写的相邻关系**，指向唯一、顺序唯一，
  /// 顺着它走出来的必然是从序章到末章的整本。代价是必须串行（下一页地址要
  /// 从上一页里读），所以只在目录认不准时才用 —— 由 `start_url` 触发。
  ///
  /// [cap] 是硬上限（`max_chapters` 或 1500）。dry_run 时传 3，只走三步。
  Future<_ChainWalk> _walkChain(
    String startUrl, {
    required int cap,
    required void Function(String) report,
    String? referer,
    OffBookGuard? guard,
  }) async {
    final entries = <TocEntry>[];
    final texts = <String>[];
    final arts = <ArticleResult>[];
    final visited = <String>{};
    String? cur = startUrl;
    var ref = referer;
    var stopped = 'end';
    // 跨卷索引页最多跳过几次：再多说明「下一章」这条链本身坏了，别硬追。
    var skippedIndex = 0;
    while (cur != null && entries.length < cap) {
      if (!visited.add(cur)) {
        stopped = 'loop';
        break;
      }
      report('顺「下一章」抓第 ${entries.length + 1} 章 · $cur');
      String? next;
      final art = await _fetchChapter(
        cur,
        '',
        referer: ref,
        onNextChapter: (u) => next ??= u,
        guard: guard,
      );
      if (art == null || !art.ok) {
        // 这一页被跨书守卫挡下来了（返回 null）→ 说明「下一章」已经跳到
        // 别的书的详情页 / 推荐位，不是这本书的章节了。
        stopped =
            guard != null && guard.skipped > 0 && !guard.scope.accepts(cur)
            ? (entries.isEmpty ? 'empty-start' : 'offbook')
            : (entries.isEmpty ? 'empty-start' : 'empty');
        break;
      }
      // 「下一章」指到推荐页 / 下一本书简介时，抽出来的是一堆导航文字。
      // 宁可提前收尾，也不能把垃圾串成书。
      if (judgeArticle(art.paragraphs).score < 35) {
        stopped = entries.isEmpty ? 'garbage-start' : 'garbage';
        break;
      }
      // 【跨卷索引页】串到卷末时「下一章」经常指到下一卷的索引页，那一页成片
      // 是「第N章」条目。以前它会当正文记下来（一章正文 = 200 条目录），后面
      // 的串行也随之乱。这里**不记它**，顺着它自己的「下一章」跳过去继续串。
      if (looksLikeChapterIndex(art.text) && next != null && skippedIndex < 5) {
        skippedIndex++;
        report('第 ${entries.length + 1} 章的「下一章」指到了分卷索引页，跳过它继续串');
        cur = next;
        continue;
      }
      final nm = _cleanChapterName(art.title);
      final name = nm.isEmpty
          ? '第 ${entries.length + 1} 章'
          : (nm.length > 60 ? nm.substring(0, 60) : nm);
      entries.add(TocEntry(title: name, url: cur, index: entries.length));
      texts.add(art.text);
      arts.add(art);
      ref = cur;
      if (next == null) {
        stopped = 'end';
        break;
      }
      if (entries.length >= cap) {
        stopped = 'cap';
        break;
      }
      cur = next;
    }
    final note = switch (stopped) {
      'end' => '${entries.length} 章走到底（最后一章的「下一章」指向尾页/完结）',
      'cap' => '${entries.length} 章到了上限就停了',
      'loop' => '「下一章」绕回了已经抓过的章，串了 ${entries.length} 章停下',
      'empty' => '第 ${entries.length + 1} 章的页面抽不到正文，串到这里断了',
      'offbook' =>
        '第 ${entries.length + 1} 章要串的「下一章」已经不是这本书的地址'
            '（指到了推荐位 / 别书简介 / 广告），没去抓，串到这里断了',
      'garbage' => '第 ${entries.length + 1} 章抽出来不像正文（多半是推荐页/广告页），串到这里断了',
      'empty-start' => '起始页没抽到正文（JS 渲染或防盗页）',
      'garbage-start' => '起始页抽出来不像正文（可能给的不是章节页）',
      _ => '${entries.length} 章',
    };
    return _ChainWalk(entries, texts, arts, entries.length, note);
  }

  /// 章节页的 `<title>` 里推书名：「书名_序章_站名」→ 取最像书名那一段。
  ///
  /// 串行模式拿到的第一页是**正文**，不是详情页，不能直接用 `_guessTitle`
  /// （那样算出来的书名会带章节名，落盘文件名跟着难看，还可能一天一个名）。
  static String _bookTitleFromChapterPage(String html, String url) {
    String raw;
    final native = GoHtmlNative.query(html, const [
      GoQuery.firstRawText('title'),
    ]);
    if (native != null && native.length == 1) {
      raw = native[0].isEmpty ? '' : native[0][0];
    } else {
      raw = html_parser.parse(html).querySelector('title')?.text ?? '';
    }
    final parts = raw
        .split(_kTitlePartSplitRe)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    String? best;
    for (final p in parts) {
      if (chapterOrdinal(p) != null || looksLikeFirstChapter(p)) continue;
      if (p.length < 2 || p.length > 40) continue;
      if (_kTitleNoiseRe.hasMatch(p)) continue;
      if (best == null || p.length > best.length) best = p;
    }
    if (best != null) return best;
    return _guessTitle(html, url);
  }

  /// 抓一章 → 抽正文。失败返回 null。
  ///
  /// 【正文分页】盗版站常把一章拆成 `12345.html` / `12345_2.html` /
  /// `12345_3.html`。只抓第一页会得到**半章正文**，而且不会有任何报错 ——
  /// 用户读到一半发现剧情断了。所以这里顺着「下一页」把同章剩下的页抓回来
  /// 拼成一条（[findContentNextPage] 用「同模板 + 页码 +1」两条硬判据，
  /// 避免把「下一章」拼进来）。
  Future<ArticleResult?> _fetchChapter(
    String url,
    String title, {
    String? referer,
    void Function(String url)? onNextChapter,
    OffBookGuard? guard,
  }) async {
    // 【v1.29.3】发请求之前先判「这是不是这本书的页面」。
    // 用户在界面上点「下一章」点到推荐位、链式延展在末章跳到下一本书的简介时，
    // 那些页面抽出来是一堆导航文字 —— 白烧流量，还可能把垃圾串成书。
    // 这里在**发请求前**就挡下来，连一次站都不打。
    if (guard != null && !guard.allows(url)) return null;
    final parts = <ArticleResult>[];
    final visited = <String>{};
    var cur = url;
    var ref = referer;
    // 一章最多 8 段。正常 2~4 页；超过 8 无非两种：站把整本书切页了，
    // 或者「下一页」链接指到了下一章 —— 都该停。
    for (var i = 0; i < 8; i++) {
      if (!visited.add(cur)) break;
      final r = await _get(cur, referer: ref);
      if (r == null) break;
      final art = extractArticle(r.body, titleHint: title);
      if (!art.ok) break;
      final actual = r.finalUrl.isEmpty ? cur : r.finalUrl;
      // 顺手记下这一章的「下一章」：目录只给了前面几十章时，靠这条相邻
      // 关系把后面几百章串出来（见全量阶段的「链式延展」）。这一次抓取
      // 反正要做，多扫一遍 `<a>` 不额外发请求。
      //
      // 放在「索引页判定」之前：跨卷时这一页可能就是索引页，它自己页脚的
      // 「下一章」才是下一卷第一章 —— 记下来才能跨过去，而不是停在索引页。
      if (onNextChapter != null) {
        final nxt = findNextChapterLink(r.body, currentUrl: actual);
        // 【v1.29.3】「下一章」指向别的书（书 ID 变了）就不记 —— 记了下一轮
        // 就会去抓那本书的简介页，抽出一堆导航文字。
        if (nxt != null && (guard == null || guard.scope.accepts(nxt))) {
          onNextChapter(nxt);
        }
      }
      // 【跨卷「下一章」指向索引页】第一页如果是「下一卷的索引/目录」，它抽出来
      // 的一堆「第N章」条目会被当成正文拼进这一章。这里直接判它不是正文、返回
      // null，交给上层 `_refindChapterUrl` 回详情页按章序号重新定位。
      // 同章拆多页（`findContentNextPage`）的情况不受影响：那是同一个模板的
      // 后半段，拼完再整体 verify。
      if (i == 0 && looksLikeIndexPage(r.body, text: art.text)) break;
      parts.add(art);
      final next = findContentNextPage(r.body, currentUrl: actual);
      if (next == null) break;
      // 同章「下一页」也会指到别处（改版后的皮肤把下一页做成推荐位入口）：
      // 同一道守卫，不对就不再打站。
      if (guard != null && !guard.scope.accepts(next)) {
        guard.skipped++;
        if (guard.samples.length < 3) guard.samples.add(next);
        break;
      }
      cur = next;
      // 同站抓后续页要带 Referer，否则一部分站直接 403。
      ref = actual;
    }
    if (parts.isEmpty) return null;
    return combinePages(parts);
  }

  /// 取一个页面。失败返回 null（含 4xx/5xx）。
  Future<FetchResult?> _get(String url, {String? referer}) async {
    try {
      final r = await Net.get(
        url,
        timeout: const Duration(seconds: 15),
        headers: const {'User-Agent': _kUa, 'Accept': 'text/html,*/*'},
        referer: referer,
      );
      if (r.status >= 400) return null;
      return r;
    } catch (_) {
      return null;
    }
  }

  /// 带一次重试的抓章：网络抖一下不该让一章永久丢掉。
  ///
  /// 重试前等 700ms —— 连续失败的场合多半是站方限流，立刻重试只会把封禁
  /// 时间拖长。
  Future<ArticleResult?> _fetchChapterRetry(
    String url,
    String title, {
    String? referer,
    void Function(String url)? onNextChapter,
    OffBookGuard? guard,
    bool trusted = false,
  }) async {
    // 跨书链接连第一次都不打：重试只会给推荐页多烧两次流量。
    // [trusted] = 地址是刚从**本站目录页 DOM** 里读出来的（`_refindChapterUrl`），
    // 它是这本书的章节，不该被「形状不认」的旧判据挡掉（见那边的说明）。
    if (!trusted && guard != null && !guard.scope.accepts(url)) {
      guard.skipped++;
      if (guard.samples.length < 3) guard.samples.add(url);
      return null;
    }
    final first = await _fetchChapter(
      url,
      title,
      referer: referer,
      onNextChapter: onNextChapter,
      guard: trusted ? null : guard,
    );
    if (first != null && first.ok) return first;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    return _fetchChapter(
      url,
      title,
      referer: referer,
      onNextChapter: onNextChapter,
      guard: trusted ? null : guard,
    );
  }

  /// 【逐章核对】抓一章 → 核字数 → 不合格就回目录页按章序号重定位再抓一次。
  ///
  /// 用户原话：「每扒一章，就核对一章，核对字数，再进行下一章」「没有（正文）
  /// 就去书籍详情页找到那一章的按钮点击去扒取」。
  ///
  /// 为什么不能只看 [ArticleResult.ok]（≥60 字）：一页「本章未完，请点击下一页
  /// 继续阅读」+ 几行导航就超过 60 字，会被当成功写进书里，读者拿到的是残章。
  ///
  /// 结果里的 [url] 是**实际用的正文地址**：重定位成功时可能与目录里那条不同
  /// （站点把章节地址改了 / 目录那条指到索引页）。
  Future<_VerifiedFetch> _fetchVerifiedChapter(
    String url,
    String title,
    String tocBase,
    int index, {
    String selector = '',
    OffBookGuard? guard,
    void Function(String url)? onNextChapter,
    void Function(String text)? report,
    void Function(String text)? reportKey,
  }) async {
    final first = await _fetchChapterRetry(
      url,
      title,
      referer: tocBase,
      onNextChapter: onNextChapter,
      guard: guard,
    );
    final v1 = _judgeChapter(first, title);
    if (v1.ok) return _VerifiedFetch(art: first, verdict: v1, url: url);

    final say = reportKey ?? report;
    say?.call('第 ${index + 1} 章正文不合格（${v1.reason}），回详情页重新定位这一章');
    final found = await _refindChapterUrl(
      tocBase,
      index,
      title,
      guard: guard,
      selector: selector,
    );
    if (found == null || found == url) {
      return _VerifiedFetch(art: first, verdict: v1, url: url);
    }
    say?.call('已按目录第 ${index + 1} 条重新定位：$found');
    final second = await _fetchChapterRetry(
      found,
      title,
      referer: tocBase,
      onNextChapter: onNextChapter,
      guard: guard,
      trusted: true,
    );
    final v2 = _judgeChapter(second, title);
    if (v2.ok) return _VerifiedFetch(art: second, verdict: v2, url: found);
    // 两次都不合格：把字数多的那个留着当「这次到底抓到了什么」的证据，
    // 但**不写进书**（上层按 verdict.ok 判失败，只留「没抓到」占位）。
    final keepSecond = (second?.chars ?? 0) >= (first?.chars ?? 0);
    return _VerifiedFetch(
      art: keepSecond ? second : first,
      verdict: ChapterVerdict(
        ok: false,
        chars: keepSecond ? (second?.chars ?? 0) : (first?.chars ?? 0),
        reason: '${v1.reason}；按目录重新定位后仍不合格（${v2.reason}）',
      ),
      url: found,
    );
  }

  /// 一章的核对结论：先排除「这一页根本不是正文」（索引页/目录页），再核字数。
  ChapterVerdict _judgeChapter(ArticleResult? art, String title) {
    if (art == null || !art.ok) {
      return ChapterVerdict(
        ok: false,
        chars: art?.chars ?? 0,
        reason: art == null
            ? '页面没有正文（打不开，或这一页是分卷索引页/广告页）'
            : '抽到的字太少（${art.chars} 字）',
      );
    }
    if (looksLikeChapterIndex(art.text)) {
      return ChapterVerdict(
        ok: false,
        chars: countChapterChars(art.text),
        reason: '这一页成片是「第N章」条目，是分卷索引/目录而不是正文',
      );
    }
    // verifyChapter 内部自己会算字数；旧实现在这里先 countChapterChars 一次，
    // 正常章节紧接着 verifyChapter 又整章扫一遍，白做一次全文切分。
    return verifyChapter(art.text, titleHint: title);
  }

  /// 从**详情页/目录页**重新定位第 [index] 章的正文地址。
  ///
  /// 为什么需要它：页脚「下一章」是站方给的相邻关系，跨卷时它经常指到
  /// 「下一卷的索引页」而不是下一章正文，那一页没有正文。这时唯一可靠的办法
  /// 是回到书籍详情页，按**章序号**重新拿这一章的链接（用户原话：「回书籍
  /// 详情页找到那一章的按钮点击去扒取」）。
  ///
  /// 返回值：找到就返回该章正文 url；找不到返回 null。
  Future<String?> _refindChapterUrl(
    String tocBase,
    int index,
    String title, {
    OffBookGuard? guard,
    String selector = '',
  }) async {
    final r = await _get(tocBase, referer: tocBase);
    if (r == null) return null;
    var base = r.finalUrl.isEmpty ? tocBase : r.finalUrl;
    var body = r.body;
    var entries = _readTocAny(body, base, selector);
    // 详情页上通常只有十几条「最新章节」预览（还是倒序）—— 跟着「完整目录」
    // 的入口再读一次，才能按章序号定位。
    if (entries.length < 30) {
      final link = findTocEntryLink(body, baseUrl: base);
      if (link != null && link != base) {
        final t = await _get(link, referer: base);
        if (t != null) {
          final tb = t.finalUrl.isEmpty ? link : t.finalUrl;
          final more = _readTocAny(t.body, tb, selector);
          if (more.length > entries.length) {
            entries = more;
            base = tb;
            body = t.body;
          }
        }
      }
    }
    if (entries.isEmpty) return null;
    final picked = pickChapterUrl(
      [for (final e in entries) TocPick(e.title, e.url)],
      index: index,
      titleHint: title,
    );
    if (picked == null) return null;
    if (guard != null && !guard.scope.accepts(picked)) {
      // 【别用「形状不认」否掉目录页自己给的地址】这里 picked 是**刚从这个站的
      // 目录页 DOM 里读出来的**，它就是这本书的章节 —— 站方改版后地址形状
      // 会变（`/c/3.html` → `/c/3-fixed.html`、加前缀、改后缀），旧形状判据
      // 不认，重定位就永远失败，表现出来就是「每卷进几章就停」。
      // 只保留一条硬闸：host 必须还是同一台站（防止目录页里混了别站镜像）。
      final host = Uri.tryParse(base)?.host.toLowerCase() ?? '';
      final pickedHost = Uri.tryParse(picked)?.host.toLowerCase() ?? '';
      if (host.isEmpty || pickedHost != host) return null;
    }
    return picked;
  }

  /// 读一页目录（不翻分页、不展开卷）：SF 走站方的卷结构，其余走通用解析。
  List<TocEntry> _readTocAny(String html, String base, String selector) {
    if (isSfHost(base)) {
      final sf = sfTocEntries(html, baseUrl: base);
      if (sf.length >= 3) return sf;
    }
    return readToc(
      html,
      baseUrl: base,
      selector: selector.isEmpty ? null : selector,
    );
  }

  /// 从目录页推书名：「《书名》最新章节列表_笔趣阁」这类标题取书名号里的。
  static String _guessTitle(String html, String url) {
    String raw;
    String h1;
    final native = GoHtmlNative.query(html, const [
      GoQuery.firstRawText('title'),
      GoQuery.firstRawText('h1'),
    ]);
    if (native != null && native.length == 2) {
      raw = native[0].isEmpty ? '' : native[0][0];
      h1 = native[1].isEmpty ? '' : native[1][0];
    } else {
      final doc = html_parser.parse(html);
      raw = doc.querySelector('title')?.text ?? '';
      h1 = doc.querySelector('h1')?.text ?? '';
    }
    final m = _kBookTitleAngleRe.firstMatch(raw);
    if (m != null) return m.group(1)!.trim();
    var t = h1.trim().isEmpty ? raw : h1.trim();
    t = t
        .replaceAll(_kTitleStripPipeRe, '')
        .replaceAll(_kTitleStripTailRe, '')
        .trim();
    if (t.isNotEmpty) return t;
    final host = Uri.tryParse(url)?.host ?? '未命名';
    return host;
  }

  /// 章名清洗：去掉目录里常见的水印尾巴。
  static String _cleanChapterName(String s) =>
      s.replaceAll(_kChapterWatermarkRe, '').trim();

  /// 【v1.26.61】抓完一本书后，顺手把「书名 + 站点 + 抓到第几章」记进 AI 记忆。
  ///
  /// 不 await、失败不管：记忆是锦上添花，绝不能因为写记忆出错而让「书抓好了」
  /// 这件事报错。记忆开关关着时 [AgentMemory.remember] 仍会写文件 —— 但那没用，
  /// 因为记忆只有在开关打开时才会被注入到系统提示；这里只在「抓取成功」时记，
  /// 与开关无关地留一份事实，用户之后打开开关就能用上。
  void _rememberScrapedBook(
    String title,
    String host,
    String tocUrl,
    int okCount,
    int total,
  ) {
    final t = title.trim();
    if (t.isEmpty || okCount <= 0) return;
    final progress = okCount >= total ? '$okCount 章（全）' : '$okCount/$total 章';
    final line = '《$t》来自 $host，目录 $tocUrl，已抓 $progress';
    // 覆盖式：同一本书只保留最新进度（重抓会更新，不会攒出一堆旧进度）。
    unawaited(AgentMemory.instance.rememberBook(line));
    if (host.isNotEmpty) {
      // 同一个 host 也只留最新一条，避免每次抓书都给同一个站追加。
      unawaited(
        AgentMemory.instance.rememberSourceHost(
          '$host 能抓到《$t》（目录 $tocUrl）',
          host,
        ),
      );
    }
  }
}

/// 把「反复抓不到完整正文的章」压成一行人话：`3、4、17（原因）…`。
///
/// 章号多时只列前 8 个 + 「等」。原因只给第一条 —— 800 章里每章一句原因，
/// 用户读不下去，而这一条通常就是共性（同一个站的同一类残章）。
String _describeBadChapters(Map<int, String> bad) {
  if (bad.isEmpty) return '';
  final keys = bad.keys.toList()..sort();
  final head = keys.take(8).map((n) => '$n').join('、');
  final more = keys.length > 8 ? ' 等 ${keys.length} 章' : '';
  final why = bad[keys.first] ?? '';
  return '$head$more${why.isEmpty ? '' : '；例：$why'}';
}

/// 解析 `only` 参数：`137` / `137-150` / `137,138,300`（全角逗号也认）。
///
/// 返回空集合表示「没指定」—— 调用方按 null 处理。非法片段直接忽略，不报错：
/// 用户手打的内容，「137-」这种半截输入不该让整次抓取失败。
Set<int>? parseOnlyArg(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  final out = <int>{};
  for (final part in t.split(_kOnlySplitRe)) {
    if (part.isEmpty) continue;
    final range = _kOnlyRangeRe.firstMatch(part);
    if (range != null) {
      final a = int.tryParse(range.group(1) ?? '') ?? 0;
      final b = int.tryParse(range.group(2) ?? '') ?? 0;
      if (a <= 0 || b < a) continue;
      // 一段最多 200 章：`1-9999` 那是想全抓，不是补章。
      for (var i = a; i <= b && i - a < 200; i++) {
        out.add(i);
      }
      continue;
    }
    final n = int.tryParse(part);
    if (n != null && n > 0) out.add(n);
  }
  return out.isEmpty ? null : out;
}

/// 正文太薄：剥掉来源行之后不到 80 字。
///
/// 【为什么是 80】空壳页（防盗页 / 广告页 / 只有导航）抽出来的通常只有
/// 「本章未完，请点击下一页继续阅读」这类十几二十字；正常章节——哪怕是最短的
/// 上架感言、终幕——都在几百字以上。80 是个宽到不会误伤剧情的门槛。
bool chapterBodyTooThin(String body) =>
    stripSourceLines(body).trim().length < 80;

/// 连续失败 → 请求间隔（毫秒）。0 表示不排队、保持满并发。
///
/// 分档而不是一刀切：正常站的偶发超时降速只会白白多花一倍时间；但连续
/// 三次错基本就不是网络抖了，是站方开始不耐烦 —— 这时放慢节奏往往能过去，
/// 比直接熔断（整本抓一半）划算得多。
int _backoffGap(int consecutiveFails) {
  if (consecutiveFails < 3) return 0;
  if (consecutiveFails < 6) return 300;
  if (consecutiveFails < 9) return 900;
  return 2000;
}

/// 目录抓取结果：章节表 + 分页方案 + 实际抓了几页 + 「怎么认出这个目录的」。
class _TocHarvest {
  const _TocHarvest(
    this.entries,
    this.plan,
    this.pages, {
    this.note = '',
    this.tocVolumes = 0,
  });
  final List<TocEntry> entries;
  final TocPagePlan plan;
  final int pages;

  /// 分卷目录认到的卷数；没分卷时 0。给「目录 N 章（M 卷），写进 TXT K 章」用。
  final int tocVolumes;

  /// 关于目录本身的一句话（跳过了「最新章节」块 / 选择器被改用 / 详情页预览
  /// 被替换 …）。空串表示没什么可说的。
  final String note;
}

/// 顺「下一章」串行的结果。
class _ChainWalk {
  const _ChainWalk(this.entries, this.texts, this.arts, this.pages, this.note);
  final List<TocEntry> entries;
  final List<String> texts;
  final List<ArticleResult> arts;
  final int pages;

  /// 怎么停的（走到底 / 到上限 / 某页空了 / 绕圈了）。
  final String note;
}

/// 逐章核对的返回：正文 + 核对结论 + 实际用的地址。
class _VerifiedFetch {
  const _VerifiedFetch({
    required this.art,
    required this.verdict,
    required this.url,
  });
  final ArticleResult? art;
  final ChapterVerdict verdict;

  /// 实际抓的正文地址（重定位成功时与目录里那条不同）。
  final String url;
}

/// 上次抓这本书记下的目录（sidecar）。用来做「增量」和「这次和上次对不对得上」。
class _MetaChapter {
  const _MetaChapter({required this.name, required this.url});
  final String name;
  final String url;
  Map<String, dynamic> toJson() => {'n': name, 'u': url};
}

class _BookMeta {
  const _BookMeta({
    required this.title,
    required this.tocUrl,
    required this.startUrl,
    required this.chapters,
  });
  final String title;
  final String tocUrl;
  final String startUrl;
  final List<_MetaChapter> chapters;

  Map<String, dynamic> toJson() => {
    'v': 1,
    'title': title,
    'tocUrl': tocUrl,
    'startUrl': startUrl,
    'chapters': [for (final c in chapters) c.toJson()],
  };

  static _BookMeta? fromJson(String s) {
    try {
      final m = jsonDecode(s) as Map<String, dynamic>;
      final list = (m['chapters'] as List?) ?? const [];
      return _BookMeta(
        title: m['title']?.toString() ?? '',
        tocUrl: m['tocUrl']?.toString() ?? '',
        startUrl: m['startUrl']?.toString() ?? '',
        chapters: [
          for (final e in list)
            if (e is Map)
              _MetaChapter(
                name: e['n']?.toString() ?? '',
                url: e['u']?.toString() ?? '',
              ),
        ],
      );
    } catch (_) {
      return null;
    }
  }
}

Future<_BookMeta?> _readBookMeta(File f) async {
  try {
    if (!await f.exists()) return null;
    return _BookMeta.fromJson(await f.readAsString());
  } catch (_) {
    return null;
  }
}

/// 写 sidecar。失败一律吞掉：它只是「下次更聪明」的辅助，不该让抓书失败。
Future<void> _writeBookMeta(File f, _BookMeta meta) async {
  try {
    // 唯一临时文件 + 原子改名，不再「先删旧 sidecar 再改名」留出丢文件的窗口。
    await atomicWriteString(f, jsonEncode(meta.toJson()));
  } catch (_) {}
}

/// 稳定的短 id（FNV-1a 32 位）：给 sidecar 起名用，同一地址永远同一个 id。
String _stableId(String s) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(s)) {
    h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// 重排 index：翻转 / 合并之后旧下标已经不代表位置了。
List<TocEntry> _reindex2(List<TocEntry> es) => [
  for (var i = 0; i < es.length; i++)
    TocEntry(title: es[i].title, url: es[i].url, index: i),
];

/// 这本书的官方镜像域（同一个站在别的域名上也一样是这本书）。
///
/// 判据：书源的 `bookSourceUrl` 或任一 `mirrorUrls` 与 [url] 的 host 相同。
/// 找不到书源（用户直接给了一个裸地址）就返回空 —— [BookUrlScope] 自己会把
/// SF 一族和 `www.`/裸域互认补上，不需要这里兜。
List<String> _mirrorsForRun(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  if (host.isEmpty) return const [];
  for (final s in sources.all) {
    final srcHost = Uri.tryParse(s.effectiveUrl)?.host.toLowerCase() ?? '';
    final hosts = {
      if (srcHost.isNotEmpty) srcHost,
      for (final m in s.mirrorUrls)
        if (Uri.tryParse(m)?.host.toLowerCase() case final h? when h.isNotEmpty)
          h,
    };
    if (hosts.contains(host)) return [s.effectiveUrl, ...s.mirrorUrls];
  }
  return const [];
}

/// 一次「抓取目录 vs 书架章节」的比对结果（纯数据，可离线单测）。
class ChapterAudit {
  const ChapterAudit({
    required this.sidecarCount,
    required this.shelfCount,
    this.sidecarFirst = '',
    this.sidecarLast = '',
    this.shelfFirst = '',
    this.shelfLast = '',
    this.sidecarTitle = '',
  });

  /// 抓取 sidecar 里记下的目录章数（抓到了多少）。
  final int sidecarCount;

  /// 书架上现在有多少章。
  final int shelfCount;

  final String sidecarFirst;
  final String sidecarLast;
  final String shelfFirst;
  final String shelfLast;
  final String sidecarTitle;

  /// 少了多少章（正数=书架比抓取目录少）。
  int get fewer => sidecarCount - shelfCount;

  /// 第一章章名是否一致（两边都有章才有意义）。
  bool get firstSame => _sameName(sidecarFirst, shelfFirst);

  /// 最后一章章名是否一致。
  bool get lastSame => _sameName(sidecarLast, shelfLast);

  static bool _sameName(String a, String b) =>
      _normChapterName(a) == _normChapterName(b);

  static String _normChapterName(String s) =>
      s.replaceAll(_kBookNameNormRe, '').toLowerCase();
}

/// 把比对结果翻成一句「AI 能直接念给用户」的结论。
///
/// 三种口径（与系统提示里「目录 N 章 / 书架 M 章」的说法对齐）：
///   1. 数目与首末章全对得上 → 一致；
///   2. 书架少了 → 明说差多少、首末章是否对得上，并给出两条修法；
///   3. 书架多了 / 章名对不上 → 明说「章节表被换过」，别让人以为是这次抓的。
String auditChapterMessage(ChapterAudit a) {
  if (a.sidecarCount <= 0 && a.shelfCount <= 0) {
    return '书架上这本书一章都没有，抓取记录里也没有目录 —— 先跑一次 `scrape_book`。';
  }
  if (a.sidecarCount <= 0) {
    return '没有《${a.sidecarTitle}》的抓取记录（可能是旧版本抓的、或换了设备）。'
        '书架上这本现在有 ${a.shelfCount} 章。';
  }
  if (a.shelfCount == a.sidecarCount && a.firstSame && a.lastSame) {
    return '书架 ${a.shelfCount} 章与抓取目录一致，第一章/最后一章都对得上。';
  }
  if (a.shelfCount < a.sidecarCount) {
    return '书架只有 ${a.shelfCount} 章，抓取目录有 ${a.sidecarCount} 章，'
        '少了 ${a.fewer} 章（第一章一致=${a.firstSame}，末章一致=${a.lastSame}）'
        '→ 让用户跑一次 `scrape_book` 同 `toc_url` 重抓，或直接用 `title` 让 AI 重新入库。';
  }
  if (a.shelfCount > a.sidecarCount) {
    return '书架有 ${a.shelfCount} 章、比抓取目录的 ${a.sidecarCount} 章还多 '
        '${a.shelfCount - a.sidecarCount} 章（第一章一致=${a.firstSame}，末章一致=${a.lastSame}）'
        '→ 章节表被换过，不是这次抓的那份目录。';
  }
  // 章数相同但首末章对不上。
  return '书架 ${a.shelfCount} 章与抓取目录的 ${a.sidecarCount} 章数一样，但章名对不上'
      '（第一章一致=${a.firstSame}，末章一致=${a.lastSame}）→ 章节表被换过，'
      '不是这次抓的那份目录。';
}

/// 【v1.29.2】扒完必调的自查工具：比对「书架上的书」和「抓取 sidecar 目录」。
///
/// 用户的原话是「AI 要校对扒取书的章节跟书架上的章节是否吻合」。光报
/// 「okCount 700+」不算核对 —— 那只是抓到了多少，入库那一步（TXT 按章名
/// 重新切分）丢章时它看不出来。这里拿三个独立数字对账：
///   · sidecar 里记下的目录（抓取时写的那份，最接近「站上到底有多少章」）；
///   · 书架上现在的章数；
///   · 两边第一章 / 最后一章的章名。
class _AuditBookChaptersTool extends Tool {
  @override
  String get name => 'audit_book_chapters';

  @override
  String get description =>
      '核对「抓取到的目录」和「书架上的这本书」到底吻合不吻合。\n'
      '【什么时候调】**扒完 / 入库完必调一次**，把结论原样念给用户：'
      '「目录 809 章，书架 802 章，少了 7 章」。\n'
      '【它比什么】① 抓取时记下的 sidecar 目录章数；② 书架这本书现在的章数；'
      '③ 两边第一章、最后一章的章名是否一致。\n'
      '【三种结论】\n'
      '  · 吻合 → 直接交付，请用户点开校对；\n'
      '  · 书架少了 → **先补抓再交付**，不要拿一本缺章的书让用户校对：'
      '`scrape_book` 带同一 `toc_url` 重跑（已抓的会复用，只补缺的），'
      '或用 `scrape_book` 的 `title` 重新入库一次；\n'
      '  · 书架多了 / 章名对不上 → 说明章节表被换过（不是这次抓的那份目录），'
      '先查清楚再交付。\n'
      '【找不到抓取记录】会说「没有这本书的抓取记录」，并只报书架章数 —— '
      '老版本抓的、或换了设备都会这样，不算错。\n'
      '参数：`title`（书名，模糊匹配即可）或 `book_id`（书架 id，更准）。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema({
    'title': {'type': 'string', 'description': '书架上的书名（模糊匹配，例如只给「幼龙姬」也能中）'},
    'book_id': {'type': 'string', 'description': '可选：书架的 book id（比书名更准）'},
  }, required: const <String>[]);

  @override
  Future<OpResult> run(ToolArgs args) async {
    final rawTitle = (args.str('title') ?? '').trim();
    final rawId = (args.str('book_id') ?? '').trim();
    if (rawTitle.isEmpty && rawId.isEmpty) {
      return OpResult.fail('要核对哪一本？给我书名（title）或 book_id。');
    }

    // 1) 书架上找这本书。
    ShelfItem? item;
    if (rawId.isNotEmpty) item = app.shelfItemForId(rawId);
    item ??= _findShelfItem(rawTitle.isNotEmpty ? rawTitle : rawId);
    if (item == null) {
      return OpResult.fail(
        '书架上没有${rawTitle.isEmpty ? '这个 book_id' : '叫《$rawTitle》的书'}'
        '（${rawTitle.isEmpty ? rawId : rawTitle}）。先用书名搜一下，或确认它已经入库。',
      );
    }
    final bookTitle = item.book.name;

    // 2) 书架章节表（懒加载：chapters 空时先读本地目录，再退到 toc 缓存）。
    final shelfNames = await _shelfChapterNames(item);
    final shelfCount = shelfNames.isNotEmpty
        ? shelfNames.length
        : item.chapterCount;

    // 3) 抓取 sidecar 目录：扫整个 scrape 目录，按书名挑那份。
    final sidecar = await _findScrapeSidecar(bookTitle);

    final audit = ChapterAudit(
      sidecarCount: sidecar?.chapters.length ?? 0,
      shelfCount: shelfCount,
      sidecarFirst: sidecar == null || sidecar.chapters.isEmpty
          ? ''
          : sidecar.chapters.first.name,
      sidecarLast: sidecar == null || sidecar.chapters.isEmpty
          ? ''
          : sidecar.chapters.last.name,
      shelfFirst: shelfNames.isEmpty ? '' : shelfNames.first,
      shelfLast: shelfNames.isEmpty ? '' : shelfNames.last,
      sidecarTitle: bookTitle,
    );
    final message = auditChapterMessage(audit);
    final ok =
        sidecar != null &&
        audit.shelfCount == audit.sidecarCount &&
        audit.firstSame &&
        audit.lastSame;
    final data = <String, dynamic>{
      'book': bookTitle,
      'bookId': item.book.id,
      'sidecarFound': sidecar != null,
      'tocUrl': sidecar?.tocUrl ?? '',
      'sidecarChapters': audit.sidecarCount,
      'shelfChapters': audit.shelfCount,
      'fewer': audit.fewer,
      'firstSame': audit.firstSame,
      'lastSame': audit.lastSame,
      'sidecarFirst': audit.sidecarFirst,
      'sidecarLast': audit.sidecarLast,
      'shelfFirst': audit.shelfFirst,
      'shelfLast': audit.shelfLast,
    };
    return ok
        ? OpResult.ok(message, data: data)
        : OpResult.fail(message, data: data);
  }

  /// 书名模糊匹配（与 `convert_book` 同口径：去书名号/空白、小写）。
  static ShelfItem? _findShelfItem(String raw) {
    final q = raw.replaceAll(_kBookNameNormRe, '').toLowerCase();
    if (q.isEmpty) return null;
    ShelfItem? loose;
    for (final it in app.shelf) {
      final n = it.book.name.replaceAll(_kBookNameNormRe, '').toLowerCase();
      if (n == q) return it;
      if (n.contains(q) || q.contains(n)) {
        if (loose == null || n.length < loose.book.name.length) loose = it;
      }
    }
    return loose;
  }

  /// 书架的章名表。`chapters` 是懒加载的，本地书优先读 `meta.json`。
  static Future<List<String>> _shelfChapterNames(ShelfItem item) async {
    if (item.chapters.isNotEmpty) {
      return [for (final c in item.chapters) c.name];
    }
    try {
      final key = AppState.localKeyOf(item.book.bookUrl);
      if (key.isNotEmpty) {
        final ch = await app.readLocalChapters(key);
        if (ch.isNotEmpty) return [for (final c in ch) c.name];
      }
    } catch (_) {}
    try {
      final ensured = await app.ensureToc(item);
      if (ensured.chapters.isNotEmpty) {
        return [for (final c in ensured.chapters) c.name];
      }
    } catch (_) {}
    return const [];
  }

  /// 在 `${filesDir}/assistant/scrape/` 里找书名对得上的那份 sidecar。
  ///
  /// sidecar 的文件名是 `_stableId(url).meta.json`（书名不在文件名里），
  /// 所以必须逐个读出来按 `title` 匹配。目录通常只有几十份，代价可接受。
  static Future<_BookMeta?> _findScrapeSidecar(String title) async {
    final q = title.replaceAll(_kBookNameNormRe, '').toLowerCase();
    if (q.isEmpty) return null;
    try {
      final dir = Directory('${await Native.filesDir()}/assistant/scrape');
      if (!await dir.exists()) return null;
      _BookMeta? exact;
      _BookMeta? loose;
      for (final e in dir.listSync()) {
        if (e is! File || !e.path.endsWith('.meta.json')) continue;
        final m = await _readBookMeta(e);
        if (m == null || m.chapters.isEmpty || m.title.trim().isEmpty) continue;
        final t = m.title.replaceAll(_kBookNameNormRe, '').toLowerCase();
        if (t == q) {
          // 同名多份（不同站抓过）：取章数最多的那份，别拿残缺小样压掉整本。
          if (exact == null || m.chapters.length > exact.chapters.length) {
            exact = m;
          }
          continue;
        }
        if ((t.contains(q) || q.contains(t)) &&
            (loose == null || m.chapters.length > loose.chapters.length)) {
          loose = m;
        }
      }
      return exact ?? loose;
    } catch (_) {
      return null; // 老版本 / 权限问题：如实说「没有抓取记录」
    }
  }
}
