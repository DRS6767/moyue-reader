import 'dart:async';

import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../data/app_state.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import '../data/response_reuse.dart';
import '../data/review_models.dart';
import '../data/source_diag.dart';
import '../data/source_repo.dart';
import '../main.dart';
import '../assistant/tools/cover_tools.dart';
import '../wenku/wenku_binder.dart';
import 'author_page.dart';
import 'detail_reviews_strip.dart';
import 'official_book_card.dart';
import 'book_recommend_strip.dart';
import 'qimao_preview_strip.dart';
import 'collections_page.dart';
import '../data/book_collections.dart';
import '../data/chapter_source.dart';
import 'browse_books_page.dart';
import 'ios27/page_chrome.dart';
import 'comic_page.dart';
import 'download_sheet.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'reader_page.dart';
import 'platform_review_page.dart';
import 'shelf_reading.dart';
import 'widgets.dart';

import 'package:moyue_reader/core/ios27.dart';

class DetailPage extends StatefulWidget {
  final Book book;
  final List<Book> alternatives;

  /// 封面 Hero 的标签。null 时用默认的 `book-cover:<book.id>`。
  ///
  /// 为什么要让调用方传：探索推荐页与搜索页在首页 `PageView` 里同时常驻，
  /// 同一本书可能两边都在，若都用裸 tag，home 子树里就会出现两个同 tag Hero
  /// （HeroController 直接 assert）。推荐页因此传带 `recommend:` 前缀的
  /// tag，详情页照单接收即可配对；搜索页与书架则沿用默认裸 tag。
  final Object? coverHeroTag;

  const DetailPage({
    super.key,
    required this.book,
    this.alternatives = const [],
    this.coverHeroTag,
  });

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late Book _book = widget.book;
  List<Chapter> _chapters = const [];
  bool _loading = true;
  String? _error;

  /// 每次 `_load()` 重新 new：源实现只往里填「走到哪一步 / 状态码 / 地址」，
  /// 收尾时交给 `diagnoseSourceLoad` 归类。见 `data/source_diag.dart`。
  SourceLoadDiag _diag = SourceLoadDiag();

  /// `_error` 对面的「可解释版本」：说人话的标题 + 实证 + 建议。
  SourceLoadProblem? _problem;
  int _loadGen = 0;

  /// 正在「重新找源」（跨源按书名搜）。只影响这一页的按钮与骨架屏：
  /// `_error` / `_problem` 一个字都不清，收尾时原样回到错误页。
  bool _hunting = false;
  bool _expandedIntro = false;
  bool _desc = false;
  bool _inShelf = false;
  bool _shelfBusy = false;
  int? _cacheDone;
  int _cacheTotal = 0;
  bool _opening = false;
  bool _caching = false;
  bool _sharing = false;
  bool _relocating = false;

  /// 倒序目录的缓存副本。
  ///
  /// `_chapters.reversed.toList()` 是**每次 build** 都复制一整张表：3000 章
  /// 的书一次约 30µs（3000 个元素 + 新 List 分配）。详情页开着的时候，
  /// 展开简介、切正倒序、下载进度每一下 setState 都会重跑一次——虽不算大，
  /// 但纯属白做。`_chapters` 只在 `_load()` / `_switchSource()` 里整体换新
  /// 实例，所以按它的 identity 记忆化即可，其余 build 直接复用。
  List<Chapter>? _revFor;
  List<Chapter> _revCache = const [];

  List<Chapter> get _reversedChapters {
    if (identical(_revFor, _chapters)) return _revCache;
    _revFor = _chapters;
    return _revCache = _chapters.reversed.toList();
  }

  @override
  void initState() {
    super.initState();
    _inShelf = app.contains(_book);
    // 打开书籍详情页即记入统一历史（与阅读页共用同一条记录，不覆盖已有进度）。
    AppHistory.instance.touchBook(_book, kind: AppHistory.kindOfBook(_book));
    _load();
  }

  Future<void> _load() async {
    // 进页加载、错误页重试、换源/重新找源都会走这里；只认最后一次请求。
    // 旧请求晚回来不能把已经换好的新书/新目录覆盖回旧源，也不能弹旧错误。
    final gen = ++_loadGen;
    final book = _book;
    setState(() {
      _loading = true;
      _error = null;
      _problem = null;
      _diag = SourceLoadDiag();
    });
    final diag = _diag;
    try {
      // 【三条通道，不能只有书源那条】
      // 详情页原来无条件走 `sources.sourceByUrl` + 规则引擎：本地书（local /
      // lit）压根没有书源，文库书（wenku）的源也不在书源注册表里 —— 两类都
      // 在第一步就抛「书源已被删除」。用户在阅读页点右上角「详情」看到的就是
      // 这句，而书和正文其实都好端端在手上。所以先按「正文在哪」分流。
      if (book.isLocal) {
        await _loadLocal(book, gen);
        return;
      }
      if (WenkuBinder.isWenku(book)) {
        await _loadWenku(book, gen);
        return;
      }
      final src = sources.sourceByUrl(book.sourceUrl);
      if (src == null) throw Exception('书源已被删除');
      // 本轮动作内的响应复用范围（D4）：详情与目录请求身份完全一致时，
      // 目录直接复用详情页已抓的页面；范围随本次 _load 结束即丢弃，不跨动作。
      final reuse = ActionResponseScope();
      final info = await sources.loadBookInfo(
        book,
        src,
        diag: diag,
        reuse: reuse,
      );
      final toc = await sources.loadToc(info, src, diag: diag, reuse: reuse);
      if (!mounted || gen != _loadGen) return;
      if (toc.isEmpty) throw Exception('目录为空，这个源可能已失效');
      // 【封面沿用列表飞进来的那张地址】`loadBookInfo` 用书源规则重新解析出的
      // `coverUrl` 与列表里的往往不是同一个字符串（换 CDN / 补尺寸参数）。
      // 一旦拿它去换封面，Hero 落地那帧就在解码一个全新的 key，而且还会把书架
      // 里好端端的地址改掉（返回书架又整屏重取）。用户要的是「动画到达位置了
      // 就到达位置了」—— 所以这里只在原本**没有**封面时才采用新地址，已有就
      // 沿用它，配合同一层 imageCache 的落地那帧零解码、也不闪。
      final keepCover = book.coverUrl.trim();
      final display = keepCover.isNotEmpty ? book : info;
      setState(() {
        _book = display;
        _chapters = toc;
        _loading = false;
        _desc = src.ruleToc['isDesc'] == 'true';
      });
      AppHistory.instance.touchBook(
        display,
        kind: AppHistory.kindOfBook(display),
      );
      // 已经把封面/简介抓到了，顺手回写书架（`updateBookMeta` 自己也会守住
      // 已有封面不被书源重新解析的地址覆盖）。
      app.updateBookMeta(display);
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      diag.errorText = e.toString();
      final problem = diagnoseSourceLoad(e, diag);
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _problem = problem;
        _loading = false;
      });
    }
  }

  /// 正文在本机（`local` 导入 / `lit` 文献）：目录从本地文件读，绝不联网。
  ///
  /// 本地书没有「书源」这个概念，所以也谈不上「书源已被删除」。章名在导入
  /// 时就写进了 `meta.json`；`localKeyOf` 对 `lit` 同样有效（两边共用
  /// `local://<key>` 这套目录，见 models.dart 里 `isLocal` 的说明）。
  Future<void> _loadLocal(Book book, int gen) async {
    _diag.stage = 'local';
    final key = AppState.localKeyOf(book.bookUrl);
    if (key.isEmpty) {
      throw Exception('这本书没有可读的本地文件，可能已被清理');
    }
    final toc = await app.readLocalChapters(key);
    if (!mounted || gen != _loadGen) return;
    if (toc.isEmpty) {
      // 目录读不出来但文件可能还在（老版本没写 meta.json 且还没生成章节）：
      // 报一句能指导下一步的话，而不是让用户对着「书源已被删除」发呆。
      throw Exception('本机找不到这本书的章节文件，请从系统里重新导入一次');
    }
    setState(() {
      _chapters = toc;
      _loading = false;
      _desc = false;
    });
  }

  /// 轻小说文库（`sourceUrl == 'wenku'`）：bookId 从 bookUrl 里反查，走文库通道。
  ///
  /// 文库源不在书源注册表里（它是独立的一套抓取），所以既不能 `sourceByUrl`
  /// 也不能 `loadToc`。这条通道一直存在——`WenkuDetailPage` 用的就是它，
  /// 只是阅读页点「详情」时以前没走到这儿。
  Future<void> _loadWenku(Book book, int gen) async {
    _diag.stage = 'wenku';
    final bid = WenkuBinder.bookIdOf(book);
    if (bid == null) {
      throw Exception('这本书的文库地址解析不出来，请从文库重新加入一次');
    }
    final info = await wenku.detail(bid);
    final chapters = await wenku.toc(info);
    if (!mounted || gen != _loadGen) return;
    if (chapters.isEmpty) {
      throw Exception('文库返回的目录是空的，这本书可能已被下架');
    }
    // 目录换成文库刚拉的这份（章节地址里带 gid，本地那份若算错过正好纠正）。
    final bound = WenkuBinder.toShelf(info, chapters);
    final keepCover = book.coverUrl.trim();
    final display = keepCover.isNotEmpty ? book : bound.book;
    setState(() {
      _book = display;
      _chapters = bound.chapters;
      _loading = false;
      _desc = false;
    });
    app.updateBookMeta(display.copyWith(lastChapter: bound.book.lastChapter));
  }

  void _switchSource(Book b) {
    setState(() {
      _book = b;
      _chapters = const [];
      _loading = true;
    });
    _load();
  }

  /// 换源的**唯一入口**：先把书架里那条**原地**换成本书，再切当前这一屏。
  ///
  /// 顺序不能反：`_switchSource` → `_load()` 会调 `app.updateBookMeta(display)`，
  /// 而 `updateBookMeta` 是按 `book.id`（`sourceUrl|bookUrl`）找条目的。不先换，
  /// 新 id 在书架上根本不存在，那次回写会静默落空，书架里仍旧是旧源那条坏记录
  /// —— 用户退出去再点进来，还是「加载失败」。
  ///
  /// `replaceBookEntry` 返回 null（不在书架上）是**正常路径**：用户从搜索结果
  /// 直接进详情、没加书架。不弹提示、不报错。
  Future<void> _switchSourceAndMigrate(Book b) async {
    final oldId = _book.id;
    await app.replaceBookEntry(oldId, b);
    if (!mounted) return;
    _switchSource(b);
  }

  Future<void> _startReading({int? index}) async {
    if (_chapters.isEmpty || _opening) return;
    _opening = true;
    try {
      // 默认只进入历史记录，不自动加入书架；用户主动点「加入书架」才入架。
      final item = await buildReadingShelfItem(
        _book,
        _chapters,
        startChapter: index,
      );
      if (!mounted) return;
      // 指定了章号就去那一章；点「开始阅读」则接着上次在看的那章（新书从头）
      final start = (index ?? item.chapterIndex).clamp(
        0,
        item.totalChapters == 0 ? 0 : item.totalChapters - 1,
      );
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => item.book.isComic
              ? ComicPage(item: item, startIndex: start)
              : ReaderPage(
                  item: item,
                  startIndex: start,
                  startPage: item.pageIndex > 0 ? item.pageIndex : null,
                ),
        ),
      );
      if (mounted) setState(() => _inShelf = app.contains(_book));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('打开失败：$e')));
      }
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final visible = _desc ? _reversedChapters : _chapters;
    // 加载中**不再整页只画一个转圈**：那样首帧树里没有 Hero，封面飞不进来。
    // HeroController 的配对发生在 push 之后的第一帧（那一帧把 toRoute 以
    // offstage 摆出来量尺寸），此时详情页还在等网络 —— 详情侧找不到
    // `book-cover:<id>` → manifest 为 null → 不会起飞，只有退出方向有动画。
    //
    // 改成首帧就按 `widget.book` 把骨架摆出来（封面 Hero 直接落在最终位置
    // 92×128），数据回来只把文字换成真值、目录换成真表，Hero 不重挂。
    // 这与漫画详情页 v1.23.90 的修法完全一致。
    const headH = 44.0;
    return Scaffold(
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: _navBar(),
        content: Builder(
          builder: (context) {
            final topInset = PageChrome.topInsetOf(context, headH);
            // 「重新找源」期间（[_hunting]）把错误页让位给下面那条既有的
            // 加载态：`_loading` 一为 true，目录位就画 `_TocSkeleton` ——
            // 用户看得见「在搜」，也不用为这次操作新造一套进度 UI。
            // `_error`/`_problem` 只在显示上让位，值一个都没动，搜完原样回来。
            return _error != null && !_hunting
                ? Padding(
                    padding: EdgeInsets.only(top: topInset),
                    child: _errorView(),
                  )
                // 【v1.26.38】平板上内容列收到 [Layout.listMaxWidth] 居中。
                : TabletFrame(
                    child: CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(child: SizedBox(height: topInset)),
                        SliverToBoxAdapter(child: _header()),
                        // 读者书评（人人书库公开接口）：自己加载、失败整块不出现，
                        // 不参与详情页主信息的错误态。
                        // 同类热门：按人人书库分类拉人气书，别的源整块不渲染。
                        SliverToBoxAdapter(
                          child: OfficialBookCard(book: _book),
                        ),
                        SliverToBoxAdapter(
                          child: DetailReviewsStrip(
                            book: _book,
                            fallbackRating: _book.rating,
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: BookRecommendStrip(book: _book),
                        ),
                        SliverToBoxAdapter(
                          child: QimaoPreviewStrip(book: _book),
                        ),
                        SliverToBoxAdapter(child: _tocHeader()),
                        if (_loading)
                          const SliverToBoxAdapter(child: _TocSkeleton())
                        else
                          SliverList.builder(
                            itemCount: visible.length,
                            itemBuilder: (context, i) {
                              // 【v1.32.0 错峰入场】只给头 12 行：目录动辄
                              // 两千章，每行都播一遍淡入（一个 saveLayer）是
                              // 白烧；头两屏足够交代「这是一张目录」。
                              final row = Pressable(
                                // visible 在倒序时就是 _chapters 反转后的副本，
                                // 第 i 行对应原表第 n-1-i 章。原来用 _indexOf 走
                                // 一遍 indexWhere（2000 章的书点一次扫 2000 次字符串
                                // 比较，且 2000 个闭包各自捕获 visible 整表），
                                // 这里直接换算下标，O(1) 且不再捕获多余状态。
                                onTap: () => _startReading(
                                  index: _desc ? _chapters.length - 1 - i : i,
                                ),
                                scale: 0.995,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 13,
                                  ),
                                  child: Row(
                                  children: <Widget>[
                                    if (visible[i].isVip) ...<Widget>[
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1.5,
                                        ),
                                        decoration: ShapeDecoration(
                                          color: AppColors.accentSoft,
                                          shape: Ios27Radii.shape(
                                            Ios27Radii.xs,
                                          ),
                                        ),
                                        child: Text(
                                          'VIP',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.accent,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Expanded(
                                      child: Text(
                                        visible[i].name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 14.5,
                                          height: 1.35,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                ),
                              );
                              return i < 12
                                  ? StaggerItem(
                                      index: i,
                                      group: 'detail-toc',
                                      child: row,
                                    )
                                  : row;
                            },
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: 110)),
                      ],
                    ),
                  );
          },
        ),
      ),
      bottomNavigationBar: _loading || _error != null ? null : _bottomBar(),
    );
  }

  Widget _navBar() {
    return SizedBox(
      height: NavBack.hitSize,
      child: Row(
        children: [
          // 【v1.26.38】返回键统一走 [NavBack]：点击区 44×44、图标 18，
          // 整行左边距 [NavBack.leading] —— 与书架、设置、AI 助手等页面
          // 落在同一个像素上。之前这里是「6 + Padding(10) + 18 图标」，
          // 图标中心在 25dp，别的页面在 28dp，切页时能看出箭头横向跳一下。
          const Padding(
            padding: EdgeInsets.only(left: NavBack.leading),
            child: NavBack(),
          ),
          const Spacer(),
          if (_chapters.isNotEmpty && _cacheDone == null)
            Pressable(
              onTap: _shareAll,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                child: Icon(IosIcons.ios_share_rounded, size: 19),
              ),
            ),
          if (_chapters.isNotEmpty && _cacheDone == null)
            Pressable(
              onTap: _cacheAll,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                child: Icon(IosIcons.download_rounded, size: 19),
              ),
            ),
          if (widget.alternatives.length > 1)
            Pressable(
              onTap: _showSources,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      IosIcons.swap_horiz_rounded,
                      size: 18,
                      color: AppColors.inkSoft,
                    ),
                    SizedBox(width: 5),
                    Text('换源', style: T.caption),
                  ],
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  /// 连载状态独立徽标（v1.26.99）。
  ///
  /// 颜色语义按中国读者习惯：**连载中**用主题强调色（继续更新的活，值得关注）；
  /// **完结**用绿色系（尘埃落定、可以放心追完），**绝不用红色**——红色在国
  /// 内语境里是「停更 / 断了 / 危险」，拿来标完结会被误读成坏消息。其它未
  /// 知状态退回中性灰。
  Widget _statusBadge() {
    final s = _book.status.trim();
    final finished = s.contains('完结') || s.contains('完本') || s.contains('已完');
    final ongoing = !finished && (s.contains('连载') || s.contains('连更'));
    // 绿色没有主题常量，就近用系统绿（=iOS 系统成功色，与 switch 轨道同源）；
    // 其余全部走 AppColors，不硬编码。
    final Color fg;
    final Color bg;
    if (finished) {
      // 完结 = 语义成功色（AppColors.success，随浅/暗切换；不再写死系统绿）。
      fg = AppColors.success;
      bg = AppColors.success.withValues(alpha: 0.14);
    } else if (ongoing) {
      fg = AppColors.accent;
      bg = AppColors.accentSoft;
    } else {
      fg = AppColors.inkSoft;
      bg = AppColors.surfaceAlt;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: ShapeDecoration(
        color: bg,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(
        s,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }

  /// 「来源 · 平台名」一行（v1.26.99）。
  ///
  /// 原来只有一行 `T.caption` 的 `sourceName`，读者分不清这是「谁提供的内容」
  /// 还是别的东西。补一个「来源 · 」前缀点明语义。若 `sourceUrl2`（AI 扒书时
  /// 存下的原始详情页网址）非空，则整行可点——交系统浏览器打开，与文献详情
  /// 页 `_openLanding` 同一套约定（`Native.openUrl`，失败退剪贴板）。
  Widget _sourceRow() {
    final link = _book.sourceUrl2.trim();
    final clickable = link.isNotEmpty;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            '来源 · ${_book.sourceName}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption,
          ),
        ),
        if (clickable) ...[
          const SizedBox(width: 3),
          Icon(
            IosIcons.chevron_right_rounded,
            size: 13,
            color: AppColors.inkFaint,
          ),
        ],
      ],
    );
    if (!clickable) return row;
    return Pressable(
      onTap: () => _openSourcePage(link),
      scale: 0.99,
      child: row,
    );
  }

  /// 番茄书 id（雪花 id，纯数字）；非番茄来源、或抠不出来时返回 null
  /// （书评入口整块不显示）。
  ///
  /// 为什么只看 `book.source == 'fanqie'`：书旗（`shuqi`）的 book id 与番茄
  /// 不是同一套命名空间，拿书旗 id 拼 `fanqienovel.com/page/<id>` 会打开一本
  /// 完全不相干的书（或 404），所以在源头就拦住。
  ///
  /// id 从 `book.bookUrl` 取：番茄书的 bookUrl 固定是
  /// `https://fanqienovel.com/page/<纯数字 id>`（见 fanqie_client.dart 的
  /// `_bookIdOf` 正则与 `bookUrl: '$sourceUrl/page/$id'` 两处赋值）。正则先抠
  /// `/page/(\d+)`，抠不到再兜底读 `?book_id=` 查询参数；两者都拿不到就返回
  /// null —— 入口隐藏、绝不崩。
  ///
  /// 【v1.27 修】这里原来返回的是 `fanqienovel.com/page/<id>` 整串 URL，交给
  /// `_openReviews` 塞进内置 WebView —— 那是**书籍详情页**，评论区在首屏之外
  /// 还要登录，所以才会有「点书评只是跳网页、看不到评论」。现在只出 id，
  /// 由 [PlatformReviewPage] 走 SSDK 评分概览加分页书评（失败回退旧
  /// fqnovel 接口）做原生渲染。
  int? get _fanqieBookId {
    if (_book.source != 'fanqie') return null;
    final url = _book.bookUrl.trim();
    var id = _kDetailFqPageRe.firstMatch(url)?.group(1) ?? '';
    if (id.isEmpty) {
      id = Uri.tryParse(url)?.queryParameters['book_id'] ?? '';
    }
    if (id.isEmpty || !_kDetailDigitsRe.hasMatch(id)) return null;
    // 雪花 id 是 18 位：放进 int（64 位）不会溢出，非法串返回 null 不抛。
    final v = int.tryParse(id);
    return (v == null || v <= 0) ? null : v;
  }

  /// 七猫书 id（`qimao.com/book/<id>/`）；非七猫来源返回 null。
  String? get _qimaoBookId {
    final url = _book.bookUrl.trim();
    if (!url.contains('qimao.com/book/')) return null;
    final id = QimaoRepository.bookIdOf(_book);
    return RegExp(r'^\d+$').hasMatch(id) ? id : null;
  }

  /// 打开七猫原生书评页（v2 全量书评首屏 + 游标翻页，失败回退讨论池）。
  Future<void> _openQimaoReviews() async {
    final id = _qimaoBookId;
    if (id == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlatformReviewPage(
          bookTitle: _book.name,
          platform: ReviewPlatform.qimao,
          bookId: id,
          fallbackScore: double.tryParse(_book.rating.trim()) ?? 0,
        ),
      ),
    );
  }

  /// 打开番茄原生书评页：评分概览 + 分页书评（首屏并发拉取）。
  ///
  /// 主入口不再依赖剪贴板里的单条书评分享链接——旧逻辑只能打开用户刚好
  /// 复制过的那一条，而且每次进入都要读剪贴板（部分系统会给权限提示）。
  /// 现在直接按书 id 拉评分与评论列表；若用户手里有某条书评的分享链接，
  /// 仍可在单条书评页（ReviewPage）的粘贴框里手动打开，该页保持不变。
  Future<void> _openReviews() async {
    final id = _fanqieBookId;
    if (id == null) return;
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlatformReviewPage(
          bookTitle: _book.name,
          platform: ReviewPlatform.fanqie,
          bookId: '$id',
          fallbackScore: double.tryParse(_book.rating.trim()) ?? 0,
        ),
      ),
    );
  }

  /// 把来源详情页交给系统浏览器（无浏览器时地址留剪贴板）。
  Future<void> _openSourcePage(String url) async {
    final ok = await Native.openUrl(url);
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已用浏览器打开来源页')));
    } else {
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有可用的浏览器，来源页地址已复制')));
    }
  }

  Widget _header() {
    final wordCount = _formatWordCount(_book.wordCount);
    // 【v1.26.99】连载状态不再混进通用标签里当普通灰块 —— 它是读者最先想知道
    // 的「这本书还更不更」，单独做成带色胶囊（见下方 `_statusBadge`）。
    final tags = <String>[
      if (_book.kind.isNotEmpty) _book.kind,
      // 字数提到这里（原来只在平板 `_tabletFacts()` 里出现，手机端看不到）：
      // 它是纯字符串拼接出的第 3 项，只要 `_book.wordCount` 非空就一定显示。
      if (wordCount.isNotEmpty) wordCount,
      for (final t in _book.tags.split(_kTagSep))
        if (t.trim().isNotEmpty) t.trim(),
    ];
    // 番茄的 tags 可能有十几个，详情页只留前 6 个，剩下的看简介就够了。
    final visibleTags = tags.toSet().take(6).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 封面 Hero：与书架 / 搜索列表 / 探索推荐页的小封面共用同一个
              // tag（`book-cover:<book.id>`）。两侧尺寸不同（这里是 92×128，
              // 列表里 62×86、推荐页更宽），Hero 自带 Rect 插值，飞行过程
              // 天然就是「放大进入 / 缩小退回」，不用手写 Tween。
              //
              // tag 用 `widget.book.id` 而不是 `_book.id`：加载完成后 `_book`
              // 会被换成 `loadBookInfo` 返回的新实例（书名/封面/简介都可能被
              // 补全），若 tag 跟着变，飞行途中就会「换了一张票」，配对失效。
              Hero(
                tag: widget.coverHeroTag ?? 'book-cover:${widget.book.id}',
                flightShuttleBuilder: heroFlightCover,
                createRectTween: heroCoverRectTween(
                  widget.coverHeroTag ?? 'book-cover:${widget.book.id}',
                ),
                // 封面即入口：点一下就去内置书源找一轮带编号的候选。
                // `_book` 还没加载完也能点 —— collect 只用书名和来源。
                child: Pressable(
                  onTap: _pickCoverCandidates,
                  child: Cover(
                    url: _book.coverUrl,
                    title: _book.name,
                    width: kBookDetailCoverWidth,
                    height: 128,
                    referer: _book.bookUrl,
                    // 【v1.30.5】Hero 落地那一帧才第一次 build 这个 Cover，
                    // 默认要过 `CoverFlowGate` 排队（一次只出一张），落地瞬间
                    // 屏幕上是灰底占位；这张是独占大图，直接上屏。
                    immediate: true,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                // 【v1.32.0 错峰入场】封面飞进来落位之后，标题/作者/评分/标签
                // 这一整列再淡入上移。**不能**把封面那一侧也包进去：Hero 的
                // 飞行矩形取的是它自己 render box 的屏幕位置，祖先上挂 Transform
                // 会让落点跟着入场动画漂。
                child: StaggerItem(
                  index: 0,
                  group: 'detail-head',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 2),
                      Text(
                        _book.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: T.title,
                      ),
                      SizedBox(height: 7),
                      if (_loading) ...[
                        // 骨架态：封面/书名已有（来自 widget.book），作者与来源
                        // 要等 loadBookInfo 回来，先用两条灰线占位，避免首帧
                        // 视觉上「只剩半张卡」。
                        const _SkelLine(width: 88),
                        const SizedBox(height: 6),
                        const _SkelLine(width: 60),
                        const SizedBox(height: 10),
                        const _SkelLine(width: 120),
                      ] else ...[
                        Pressable(
                          onTap: _book.author.trim().isEmpty
                              ? null
                              : () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => AuthorPage(
                                      name: _book.author,
                                      seed: _book,
                                    ),
                                  ),
                                ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _book.author.isEmpty ? '佚名' : _book.author,
                                style: T.caption,
                              ),
                              if (_book.author.trim().isNotEmpty) ...[
                                const SizedBox(width: 3),
                                Icon(
                                  IosIcons.chevron_right_rounded,
                                  size: 12,
                                  color: AppColors.inkFaint,
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (_book.sourceName.trim().isNotEmpty) ...[
                          SizedBox(height: 4),
                          _sourceRow(),
                        ],
                      ],
                      // 【v1.26.99】评分 / 连载状态 / 热度同排：先看「好不好」
                      // （★9.9），再看「还更不更」（连载中/完结），最后「多少人看」。
                      if (_book.rating.isNotEmpty ||
                          _book.status.trim().isNotEmpty ||
                          _book.heat.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            // 评分胶囊：「★ 9.9」+「分」，比单串「9.9 分」更像榜单分。
                            if (_book.rating.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: ShapeDecoration(
                                  color: AppColors.accentSoft,
                                  shape: Ios27Radii.shape(Ios27Radii.pill),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      IosIcons.star_rounded,
                                      size: 12,
                                      color: AppColors.accent,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      _book.rating,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.accent,
                                      ),
                                    ),
                                    Text(
                                      ' 分',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: AppColors.accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            // 【v1.26.99】连载状态独立徽标（原先是 tags 第 2 项）。
                            if (_book.status.trim().isNotEmpty) _statusBadge(),
                            if (_book.heat.isNotEmpty)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    IosIcons.visibility_outlined,
                                    size: 12,
                                    color: AppColors.inkFaint,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(_book.heat, style: T.caption),
                                ],
                              ),
                          ],
                        ),
                      ],
                      // 加入书单（自定义合集）：书单是用户自建的收藏夹，与书架独立。
                      const SizedBox(height: 8),
                      Pressable(
                        onTap: () async {
                          await showAddToCollectionSheet(context, _book);
                          if (mounted) setState(() {});
                        },
                        scale: 0.95,
                        child: Builder(
                          builder: (context) {
                            final n = BookCollections.instance
                                .containing(_book)
                                .length;
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: n > 0
                                    ? AppColors.accentSoft
                                    : AppColors.surfaceAlt,
                                borderRadius: Ios27Radii.radius(Ios27Radii.xs),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    IosIcons.collections_bookmark_rounded,
                                    size: 12,
                                    color: n > 0
                                        ? AppColors.accent
                                        : AppColors.inkSoft,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    n > 0 ? '已在 $n 个书单' : '加入书单',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: n > 0
                                          ? AppColors.accent
                                          : AppColors.inkSoft,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      if (visibleTags.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final t in visibleTags)
                              Pressable(
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => BrowseBooksPage(
                                      title: t,
                                      tag: t,
                                      subtitle: '标签 · 人人书库',
                                    ),
                                  ),
                                ),
                                scale: 0.95,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: ShapeDecoration(
                                    color: AppColors.accentSoft,
                                    shape: Ios27Radii.shape(Ios27Radii.xs),
                                  ),
                                  child: Text(
                                    t,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: AppColors.accent,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      // 【书评入口】仅番茄书（`source == 'fanqie'` 且 bookUrl 能
                      // 抠出纯数字 id）显示；点开是**分页原生书评页**
                      // （PlatformReviewPage：评分概览 + 评论列表，失败回退
                      // 旧接口），不再把 `fanqienovel.com/page/<id>` 塞进
                      // WebView —— 那是书籍详情页，根本没有书评。
                      // 书旗与本地书不出现。
                      if (_fanqieBookId != null || _qimaoBookId != null) ...[
                        const SizedBox(height: 10),
                        Pressable(
                          onTap: _fanqieBookId != null
                              ? _openReviews
                              : _openQimaoReviews,
                          scale: 0.97,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: ShapeDecoration(
                              color: AppColors.accentSoft,
                              shape: Ios27Radii.shape(Ios27Radii.pill),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  IosIcons.edit_note_rounded,
                                  size: 14,
                                  color: AppColors.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '看读者书评',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.accent,
                                  ),
                                ),
                                const SizedBox(width: 1),
                                Icon(
                                  IosIcons.chevron_right_rounded,
                                  size: 13,
                                  color: AppColors.accent,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_chapters.isNotEmpty) ...[
            SizedBox(height: 16),
            // 目录加载完成后章数从 0 跳到 N：数字逐位滚一下。
            RollingText(
              '共 ${_chapters.length} ${_book.isComic ? '话' : '章'}'
              '${_book.lastChapter.isEmpty ? '' : ' · 最新 ${_book.lastChapter}'}',
              style: T.caption,
            ),
            if (_book.updateTime.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text('最近更新 ${_book.updateTime}', style: T.caption),
            ],
          ],
          // 【v1.26.38】平板补信息：手机这一屏只有「封面 + 书名 + 三行元信息
          // + 简介」，平板上左右会各空出 200 多 dp —— 空着不如把这本书
          // 的「读到哪里 / 缓存了多少 / 有几个源可用」摊出来。这些恰好也是
          // 手机上没地方放、必须点进别的页面才能看到的内容。
          _tabletFacts(),
          if (_book.intro.trim().isNotEmpty) ...[
            const SizedBox(height: 18),
            GestureDetector(
              onTap: () => setState(() => _expandedIntro = !_expandedIntro),
              child: AnimatedSize(
                duration: Motion.base,
                curve: Motion.easeOut,
                alignment: Alignment.topCenter,
                child: Text(
                  _plainIntro(_book.intro),
                  maxLines: _expandedIntro ? 40 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.7,
                    color: AppColors.inkSoft,
                  ),
                ),
              ),
            ),
            // 【v1.26.99】原来只切 maxLines，用户看不出这块能点：截断时补
            // 「展开全文」、展开后补「收起」，配上下箭头，暗示「可点」。
            const SizedBox(height: 6),
            GestureDetector(
              onTap: () => setState(() => _expandedIntro = !_expandedIntro),
              behavior: HitTestBehavior.opaque,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _expandedIntro ? '收起' : '展开全文',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.accent,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    _expandedIntro
                        ? IosIcons.keyboard_arrow_up_rounded
                        : IosIcons.keyboard_arrow_down_rounded,
                    size: 15,
                    color: AppColors.accent,
                  ),
                ],
              ),
            ),
          ],
          // 简介区与目录头之间用留白分组，不叠加 1px 硬线。
          // _tocHeader 自带 16px 上间距，这里 24px 已足够形成呼吸感。
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  /// 平板专属的「这本书还差什么」信息条（手机端整块不渲染）。
  ///
  /// 为什么这些字段值得单列：手机上它们分别藏在书架卡片（阅读进度）、
  /// 下载页（缓存进度）、换源弹层（可用源数）里，用户要横向跳三个页面才凑齐；
  /// 平板上本来就有空位，摊在一行里最省事。
  ///
  /// 只对**平板**生效（[Layout.isTablet]）：手机横屏虽然也宽，但那一屏高度
  /// 只有 390，多一块信息就会把目录挤到屏幕外。
  Widget _tabletFacts() {
    if (!Layout.isTablet(context)) return const SizedBox.shrink();

    final item = app.find(_book);
    final facts = <(String, String)>[
      (
        '阅读进度',
        item == null || item.chapterCount <= 0
            ? '未开始'
            : '${item.chapterIndex + 1} / ${item.chapterCount} 章',
      ),
      if (widget.alternatives.length > 1)
        ('可用书源', '${widget.alternatives.length} 个'),
      if (_book.wordCount.trim().isNotEmpty)
        ('字数', _formatWordCount(_book.wordCount)),
      if (_book.updateTime.trim().isNotEmpty) ('最近更新', _book.updateTime),
      if (_book.sourceName.trim().isNotEmpty) ('来源', _book.sourceName),
      if (_cacheTotal > 0) ('已下载', '$_cacheDone / $_cacheTotal'),
    ];
    if (facts.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Wrap(
        spacing: 22,
        runSpacing: 10,
        children: [
          for (final f in facts)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  f.$1,
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
                const SizedBox(height: 3),
                Text(
                  f.$2,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _tocHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
      child: Row(
        children: [
          Text('目录', style: T.section),
          const Spacer(),
          Pressable(
            onTap: () => setState(() => _desc = !_desc),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                children: [
                  Text(_desc ? '倒序' : '正序', style: T.caption),
                  SizedBox(width: 3),
                  Icon(
                    _desc
                        ? IosIcons.arrow_downward_rounded
                        : IosIcons.arrow_upward_rounded,
                    size: 13,
                    color: AppColors.inkSoft,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_cacheDone != null) ...[
                Row(
                  children: [
                    Text('下载中 $_cacheDone / $_cacheTotal', style: T.caption),
                    SizedBox(width: 10),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: Ios27Radii.radius(Ios27Radii.xs),
                        child: LinearProgressIndicator(
                          value: _cacheTotal == 0
                              ? 0
                              : (_cacheDone! / _cacheTotal),
                          minHeight: 3,
                          backgroundColor: AppColors.line,
                          valueColor: AlwaysStoppedAnimation(AppColors.accent),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
              // 【v1.26.38】按钮不再拉长：手机上两颗平分整宽（拇指够得着），
              // 平板上各 240 居中。之前平板上这两颗会变成两条 500dp 的长条，
              // 就是用户说的「特别长的按钮」。
              TabletActionRow(
                children: [
                  GhostButton(
                    label: _inShelf ? '已在书架' : (_shelfBusy ? '正在加入…' : '加入书架'),
                    icon: _inShelf
                        ? IosIcons.check_rounded
                        : IosIcons.add_rounded,
                    onTap: _inShelf || _shelfBusy ? null : _addToShelf,
                  ),
                  PrimaryButton(
                    label: '开始阅读',
                    icon: IosIcons.play_arrow_rounded,
                    onTap: _chapters.isEmpty ? null : () => _startReading(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _errorView() {
    final p = _problem;
    final title = p?.title ?? '加载失败';
    final hint = p == null ? _error : '${p.hint}\n${p.advice}';
    final actions = <Widget>[];
    // 【书源没了就别给「重试」】`sourceByUrl` 返回 null，重试一百次还是 null。
    // 这类书的第一条出路是「重新找源」（跨源按书名搜）；「换源」只在这本书
    // 还带着 alternatives 时才有，很多升级上来的书架条目并没有。
    final noSource = p?.kind == SourceLoadKind.noSource;
    if (noSource) {
      actions.add(
        GhostButton(
          label: '重新找源',
          icon: IosIcons.travel_explore_rounded,
          dense: true,
          onTap: _hunting ? null : _huntSource,
        ),
      );
    }
    if (!noSource && (p == null || p.retryable)) {
      actions.add(
        GhostButton(
          label: '重试',
          icon: IosIcons.refresh_rounded,
          dense: true,
          onTap: _load,
        ),
      );
    }
    final other = _anotherSource();
    if (p != null && p.tryOtherSource && other != null) {
      actions.add(
        GhostButton(
          label: '换源',
          icon: IosIcons.swap_horiz_rounded,
          dense: true,
          onTap: () => _switchSourceAndMigrate(other),
        ),
      );
    }
    // 「重搜这本书」只给这两类：作者页/分类页/首页被当成书页存进来时，目录
    // 规则当然抓不到条目（tocEmpty），或者那条地址早就 404 了（notFound）。
    // 这两类的原因都在「地址不对」，换个地址（而不是换个源）就能救回来；
    // 连不上、被风控、超时这些是网络层的，重搜只会再失败一次。
    if (p != null &&
        (p.kind == SourceLoadKind.tocEmpty ||
            p.kind == SourceLoadKind.notFound)) {
      actions.add(
        GhostButton(
          label: '重搜这本书',
          icon: IosIcons.search_rounded,
          dense: true,
          onTap: _relocate,
        ),
      );
    }
    return Center(
      child: EmptyHint(
        icon: _errorIconOf(p?.kind),
        title: title,
        hint: hint,
        action: actions.isEmpty
            ? null
            : Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: actions,
              ),
      ),
    );
  }

  /// 错误卡片图标。这里用到的常量都已在 `ios27/icons.dart` 里核对过。
  IconData _errorIconOf(SourceLoadKind? kind) {
    switch (kind) {
      case SourceLoadKind.unreachable:
        return IosIcons.wifi_off_rounded;
      case SourceLoadKind.timedOut:
        return IosIcons.timer_outlined;
      case SourceLoadKind.blocked:
        return IosIcons.lock_outline_rounded;
      case SourceLoadKind.tocEmpty:
        return IosIcons.list_alt_rounded;
      case SourceLoadKind.localMissing:
        return IosIcons.folder_open_rounded;
      case SourceLoadKind.noSource:
      case SourceLoadKind.notFound:
      case SourceLoadKind.serverError:
      case SourceLoadKind.unknown:
      case null:
        // 没有 link_off 常量，「书源已不在」「书没了」共用这个。
        return IosIcons.error_outline_rounded;
    }
  }

  /// 「换源」的目标：第一条与当前 `sourceUrl` 不同的候选。
  ///
  /// 不自动换 —— 用户点之前，谁也不知道下一个源能不能用。
  Book? _anotherSource() {
    for (final b in widget.alternatives) {
      if (b.sourceUrl != _book.sourceUrl) return b;
    }
    return null;
  }

  /// 「重搜这本书」：在**同一个源**里按书名重搜，把书页地址换成正经的那条。
  ///
  /// 【为什么需要】最常见的一种「加载失败」不是源坏了，而是当初存进书架的地址
  /// 根本不是书页 —— 搜索把 `/author/2818/`、`/sort/4/1/` 或别站首页当成了书，
  /// 详情本身能打开，`loadToc` 在那张页面上抓不到目录。换源能治，但用户刚在这
  /// 个源里看到过这本书，先让他在原源里把地址找回来更省事。
  ///
  /// 三个刻意的选择：
  ///  · **只用书名搜，不拼作者**：站内搜索拼上作者常常 0 结果（书名一栏是全文
  ///    匹配，作者是另一个字段）。
  ///  · **只认 `looksLikeBookPage` 为真的第一条**：否则就是把另一条栏目页再存
  ///    一遍，用户点一次白等一次。
  ///  · **`_problem` 全程不清空**：清空会让用户看到一张空无一物的页面，连刚才
  ///    为什么失败都忘了。
  Future<void> _relocate() async {
    if (_relocating) return;
    final src = sources.sourceByUrl(_book.sourceUrl);
    if (src == null) return;
    _relocating = true;
    setState(() => _loading = true);
    try {
      List<Book> hits;
      try {
        hits = await sources.searchOne(src, _book.name);
      } catch (_) {
        hits = const [];
      }
      if (!mounted) return;
      for (final b in hits) {
        if (!looksLikeBookPage(b.bookUrl)) continue;
        // `searchOne` 一般会带上 sourceUrl，个别通道（内置适配器）可能留空 ——
        // 留空就沿用当前这个源，否则 `_load()` 里 `sourceByUrl('')` 会判成
        // 「书源已被删除」，比原来的报错更难懂。
        final found = b.sourceUrl.trim().isEmpty
            ? b.copyWith(
                sourceUrl: src.url,
                sourceName: b.sourceName.trim().isEmpty
                    ? src.name
                    : b.sourceName,
              )
            : b;
        await _switchSourceAndMigrate(found);
        return;
      }
      // 循环里现在有一次 await（换书架条目），所以 SnackBar 前重新确认一次
      // 本 State 还挂着。
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这个源里搜不到同名的书页地址，换个源吧')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('重搜失败：$e')));
    } finally {
      _relocating = false;
    }
  }

  /// 「重新找源」：书源整个被裁掉时（`sourceByUrl` 返回 null），只能在**当前
  /// 全部启用的源**里按书名把这本书重新找一遍。
  ///
  /// 为什么这条路必须存在：上一版源包 104 条、当前只剩 62 条，其中 42 条的
  /// bookSourceUrl 在当前池里连「同 host 的源」都没有。用户升级上来后，书架里
  /// 用这些源存下的书，`sourceByUrl` 永远是 null ——「重试」点一百次还是 null，
  /// 「换源」又没有 alternatives。唯一的出路是换到当前池里的某个源。
  ///
  /// 并发与预算照搜书页（`search_page.dart:_search`）的写法：直接复用
  /// `sources.search()`（内部就是遍历 `enabled`、按 concurrency 排队、单源
  /// 16s 超时、onCancel 真停），这里取 **concurrency 6**（只找一本书，不需要
  /// 搜索页那样的 12 条并发去抢带宽）、**总预算 20 秒**（搜索页是 18s；这条
  /// 路上用户只等一个结果、没有「先到先显示」的中间态，宽 2s 给慢站一点机会）。
  /// 命中即取消订阅，不等全部跑完。
  ///
  /// 匹配：`normalizeBookTitle` 后相等。作者**只做校验、不拼进关键词**（站内
  /// 搜索拼作者常常 0 结果）；双方作者都非空且对不上就跳过 —— 同名的另一本书
  /// 切过去比「搜不到」更糟。
  Future<void> _huntSource() async {
    if (_hunting) return;
    final key = _book.name.trim();
    if (key.isEmpty) return;
    final want = normalizeBookTitle(key);
    setState(() {
      _hunting = true;
      _loading = true;
    });

    Book? hit;
    StreamSubscription<SourceSearchResult>? sub;
    final stop = Completer<void>();
    void end() {
      if (!stop.isCompleted) stop.complete();
    }

    bool authorOk(Book b) {
      final a = _normAuthorOf(b.author);
      final w = _normAuthorOf(_book.author);
      // 一方没作者（`佚名`、源里没抓）就没法校验，按书名认。
      if (a.isEmpty || w.isEmpty || w == '佚名') return true;
      return a == w || a.contains(w) || w.contains(a);
    }

    void take(BookSource src, Book b) {
      if (hit != null) return;
      if (normalizeBookTitle(b.name) != want) return;
      if (!looksLikeBookPage(b.bookUrl)) return;
      if (!authorOk(b)) return;
      // 换源后 `_load()` 要靠 `sourceUrl` 找回书源；内置适配器/番茄七猫这类
      // 通道偶尔漏填 —— 留空等于把这本书又存成「书源已被删除」。
      hit = b.sourceUrl.trim().isEmpty
          ? b.copyWith(sourceUrl: src.url, sourceName: src.name)
          : b;
    }

    // 预算到点就收口：一条结果都没等到，也要把「搜过了」明确告诉用户。
    final budget = Timer(const Duration(seconds: 20), () {
      sub?.cancel();
      end();
    });

    sub = sources
        .search(key, concurrency: 6)
        .listen(
          (r) {
            if (hit != null) return;
            final src = r.source;
            if (r.failed || src == null) return;
            for (final b in r.books) {
              take(src, b);
              if (hit != null) break;
            }
            if (hit != null) {
              // 命中即停：剩下的源不再发请求（`search()` 的 onCancel 会真正停）。
              budget.cancel();
              sub?.cancel();
              end();
            }
          },
          onError: (_) {},
          onDone: () {
            budget.cancel();
            end();
          },
        );

    await stop.future;
    budget.cancel();
    // 命中/预算到点时已经 cancel 过一次；这里再 cancel 一次是幂等的，
    // 覆盖「流自己 onDone」那条路（那时订阅还没被取消）。
    sub.cancel();
    if (!mounted) return;
    final found = hit;
    setState(() {
      _hunting = false;
      _loading = false;
    });
    if (found != null) {
      await _switchSourceAndMigrate(found);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('当前 ${sources.enabled.length} 个源里没搜到这本书，可能已经下架了')),
    );
  }

  /// 作者的比较用归一：去空白（含全角）、转小写。
  static String _normAuthorOf(String a) =>
      a.replaceAll(_kDetailAuthorSpaceRe, '').toLowerCase();

  /// 详情页主动加入书架：防连点，失败给出提示而不是抛出未捕获异常。
  Future<void> _addToShelf() async {
    if (_shelfBusy || _inShelf) return;
    setState(() => _shelfBusy = true);
    try {
      await addToShelfWithHistory(_book, _chapters);
      if (mounted) setState(() => _inShelf = true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('加入书架失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _shelfBusy = false);
    }
  }

  /// 确保这本书在书架上（下载 / 分享都以书架条目为载体）
  Future<ShelfItem?> _ensureItem() async {
    if (_chapters.isEmpty) return null;
    if (!app.contains(_book)) {
      await addToShelfWithHistory(_book, _chapters);
    } else {
      await app.touch(_book, chapters: _chapters);
    }
    if (!mounted) return null;
    setState(() => _inShelf = true);
    return app.find(_book);
  }

  /// 分享整本：和书架、下载页走同一个出口。
  ///
  /// 已经下过的书不会再下一遍，直接把本机那份 TXT 发出去。
  Future<void> _shareAll() async {
    if (_sharing) return;
    _sharing = true;
    try {
      final item = await _ensureItem();
      if (item == null || !mounted) return;
      await shareBook(context, item);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('分享失败：$e')));
      }
    } finally {
      _sharing = false;
    }
  }

  /// 下载整本：正文先缓存下来，音频可选（音频很占空间，默认不开）。
  ///
  /// 漫画不走这套：它的「正文」是图片列表，逐话抓图仍然是原来的逻辑。
  Future<void> _cacheAll() async {
    if (_caching) return;
    _caching = true;
    try {
      final item = await _ensureItem();
      if (item == null || !mounted) return;

      if (_book.isComic) {
        final src = sources.sourceByUrl(_book.sourceUrl);
        if (src == null) return;
        await _cacheComic(item);
        return;
      }

      await showBookIo(context, item);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('下载失败：$e')));
      }
    } finally {
      _caching = false;
      if (mounted && _cacheDone != null) {
        setState(() => _cacheDone = null);
      }
    }
  }

  Future<void> _cacheComic(ShelfItem item) async {
    setState(() {
      _cacheDone = 0;
      _cacheTotal = _chapters.length;
    });
    const workers = 3;
    var cursor = 0;
    var finished = 0;
    var lastPaint = 0;
    // 进度节流：每下完一话都 setState 会让整页（连目录）重建几百次。
    // 压到最多 10Hz；计数靠 finished 累计，节流只决定「何时刷屏」，
    // 「记了几话」不受影响——所以不会漏数。
    void bumpProgress() {
      if (!mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastPaint < 100) return;
      lastPaint = now;
      setState(() => _cacheDone = finished);
    }

    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= _cacheTotal) return;
        if (!mounted) return;
        try {
          // 与阅读页 / 预取 / 下载共享同一笔正文请求，不重复拉同一话。
          await loadChapterLines(item, i);
        } catch (_) {}
        if (!mounted) return;
        finished++;
        bumpProgress();
      }
    }

    await Future.wait(List.generate(workers, (_) => worker()));
    if (!mounted) return;
    setState(() => _cacheDone = null);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已下载 $_cacheTotal 话')));
  }

  /// 点封面 → 去全部内置书源找一轮候选，带编号摆出来让用户点。
  ///
  /// 【为什么详情页要有自己的入口】用户不是每次都想先开 AI 对话说「帮我换
  /// 封面」——人已经在书的详情页了，「这张封面不好看」的第一反应就是点它。
  /// 数据与 AI 的 `propose_book_covers` 完全同源（[CoverTools.collect]），
  /// 落地也走同一个 [CoverTools.apply]，只是把「说话」换成了「点」。
  Future<void> _pickCoverCandidates() async {
    var busy = false;
    // 上一轮找过的先顶上，省得同一本书反复点还要从「转圈」重新等一遍。
    var items = CoverTools.lastProposed(_book.id);
    var loading = items.isEmpty;
    StateSetter? setSheet;
    var started = false;
    // 面板是否已经关掉。`collect` 最长 14 秒，用户很可能中途关面板走人；
    // 此时 `await sheet` 先返回，但 load()/pick() 还在跑。它们回来时必须
    // 认这个标记 —— 否则会对已经 dispose 的 StatefulBuilder 调 setState，
    // 抛「setState() called after dispose」，用户看到的就是点封面报错/卡住。
    var closed = false;

    // 安全地改面板状态：面板关了 / 页没了就丢弃，绝不对死 State 动手。
    void safeSet(void Function() fn) {
      if (closed || !mounted) return;
      try {
        setSheet?.call(fn);
      } catch (_) {
        // 极端竞态（面板正在 dispose 的那一帧）也吞掉，不让它冒泡。
      }
    }

    Future<void> load() async {
      // collect 是重网络操作（原站详情页 + 全源搜索 + 逐张验真），任何一步
      // 抛出、或面板中途被关掉，都不能让 loading 永远停在 true —— 那会让
      // 面板卡在「正在去内置书源找封面…」，点封面像没反应。
      List<CoverCandidate> found;
      try {
        found = await CoverTools.collect(_book, limit: 9);
      } catch (_) {
        found = const <CoverCandidate>[];
      }
      safeSet(() {
        items = found;
        loading = false;
      });
    }

    Future<void> pick(CoverCandidate c) async {
      if (busy) return;
      safeSet(() => busy = true);
      final r = await CoverTools.apply(_book, c.url, referer: c.referer);
      if (!mounted) return;
      if (!r.ok) {
        safeSet(() => busy = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(r.message)));
        return;
      }
      // apply 写进书里的是本地 file:// 地址，书架上那份 Book 才是最新真值；
      // 不在书架（搜到还没加入）的书就拿返回的地址自己更新展示。
      final latest = app.shelfItemForId(_book.id)?.book;
      final fileUrl = r.data?['cover']?.toString() ?? '';
      setState(() {
        _book =
            latest ??
            (fileUrl.isEmpty ? _book : _book.copyWith(coverUrl: fileUrl));
      });
      // 只在面板还开着时才 pop（关的是这个 sheet）；用户若已在 apply 期间
      // 自己关掉了面板，closed 为真，此时再 pop 会误退到详情页。
      if (!closed) Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已换封面：第 ${c.index} 张')));
    }

    final sheet = showSheet<void>(
      context,
      StatefulBuilder(
        builder: (ctx, setSt) {
          ThemeScope.watch(ctx);
          setSheet = setSt;
          if (!started) {
            started = true;
            // build 期间不能改状态：首帧把面板（含「正在找」）画出来之后才出发。
            WidgetsBinding.instance.addPostFrameCallback((_) => load());
          }
          return _coverPickView(
            loading: loading,
            items: items,
            busy: busy,
            onPick: pick,
          );
        },
      ),
    );
    await sheet;
    closed = true;
    setSheet = null;
  }

  /// 换封面面板：「正在去内置书源找封面…」→ 带编号的候选（或空态）。
  Widget _coverPickView({
    required bool loading,
    required List<CoverCandidate> items,
    required bool busy,
    required ValueChanged<CoverCandidate> onPick,
  }) {
    final empty = items.isEmpty;
    return TabletFrame(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 10),
              child: Text(
                loading && empty ? '正在去内置书源找封面…' : '选一张封面',
                style: T.section,
              ),
            ),
            if (loading && empty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (empty)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '没找到可用封面：原站详情页和内置书源都没给出能显示的图。',
                      style: T.caption,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Pressable(
                    onTap: () => Navigator.of(context).pop(),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Text(
                        '关闭',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              )
            else ...[
              // 最多 9 张：不横向滑，直接换行铺开，一屏能看全再挑。
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 430),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 14,
                    children: [
                      for (final c in items)
                        _coverPickCell(c, busy: busy, onTap: onPick),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text('点哪张就用哪张；也可以直接跟 AI 说「用第几张」。', style: T.caption),
            ],
          ],
        ),
      ),
    );
  }

  Widget _coverPickCell(
    CoverCandidate c, {
    required bool busy,
    required ValueChanged<CoverCandidate> onTap,
  }) {
    return SizedBox(
      width: 86,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Pressable(
            onTap: busy ? null : () => onTap(c),
            child: Stack(
              children: [
                ClipRRect(
                  borderRadius: Ios27Radii.radius(Ios27Radii.md),
                  child: Cover(
                    url: c.url,
                    title: c.source,
                    width: 86,
                    height: 116,
                    referer: c.referer.isEmpty ? null : c.referer,
                  ),
                ),
                // 序号徽标：位置/样式和 AI 对话里的封面卡一致，数字就是 index，
                // 用户说「用第 3 个」时眼睛看到的就是这个 3。
                Positioned(
                  left: 5,
                  top: 5,
                  child: Container(
                    width: 18,
                    height: 18,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.bg.withValues(alpha: 0.82),
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '${c.index > 0 ? c.index : '?'}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                ),
                if (busy)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.bg.withValues(alpha: 0.45),
                        borderRadius: Ios27Radii.radius(Ios27Radii.md),
                      ),
                      child: const Center(
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 1.6),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            c.source.isEmpty ? '封面 ${c.index}' : c.source,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }

  void _showSources() {
    final alternatives = SourceRepo.sortByWeight(
      widget.alternatives,
      SourceRepo.weightOfBook,
    );
    showSheet(
      context,
      Builder(
        builder: (sheetCtx) {
          ThemeScope.watch(sheetCtx);
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(left: 12, bottom: 8),
                  child: Text('选择来源', style: T.section),
                ),
                for (final b in alternatives)
                  Pressable(
                    onTap: () {
                      Navigator.pop(context);
                      if (b.sourceUrl != _book.sourceUrl) {
                        _switchSourceAndMigrate(b);
                      }
                    },
                    scale: 0.99,
                    child: Container(
                      margin: EdgeInsets.only(bottom: 6),
                      padding: EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 13,
                      ),
                      decoration: ShapeDecoration(
                        color: b.sourceUrl == _book.sourceUrl
                            ? AppColors.accentSoft
                            : AppColors.surface,
                        shape: Ios27Radii.shape(Ios27Radii.md),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  b.sourceName,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                if (b.lastChapter.isNotEmpty) ...[
                                  SizedBox(height: 3),
                                  Text(
                                    b.lastChapter,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: T.caption,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (b.sourceUrl == _book.sourceUrl)
                            Icon(
                              IosIcons.check_rounded,
                              size: 18,
                              color: AppColors.accent,
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 番茄/七猫的字数是纯数字，显示成「320.1 万字」；已经是「320万字」的原样返回。
String _formatWordCount(String raw) {
  final t = raw.trim();
  final n = int.tryParse(t);
  if (n == null || n <= 0) return t;
  if (n >= 10000) {
    final w = n / 10000;
    return '${w >= 100 ? w.toStringAsFixed(0) : w.toStringAsFixed(1)} 万字';
  }
  return '$n 字';
}

/// 简介里可能带 HTML / 转义（部分源用 @html 规则），渲染前转成纯文本。
///
/// 正则全部提到顶层：原来它们都在函数体里现建，而 `_plainIntro` 在
/// `_header()` 里**每次 build 都调一次**——十几条正则每次重编译 + 整段简介
/// 的 `split/map/where/join`，1200 字的简介一次约 100µs。详情页开着的时候，
/// 「展开简介 / 切正倒序 / 下载进度」每一下 setState 都会白白重跑一遍。
/// 现在正则只编译一次，结果按输入串缓存（简介在整个页面生命周期里不变）。
final RegExp _kBrTag = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _kBlockCloseTag = RegExp(r'</(p|div)\s*>', caseSensitive: false);
final RegExp _kAnyTag = RegExp(r'<[^>]+>');
final RegExp _kAdPrefix = RegExp(r'^手机阅读《[^》]*》[^。！？]{0,30}免费阅读[\s，,。]*');

final RegExp _kDetailFqPageRe = RegExp(r'/page/(\d+)');
final RegExp _kDetailDigitsRe = RegExp(r'^\d+$');
final RegExp _kDetailAuthorSpaceRe = RegExp(r'[\s\u3000\u00A0]+');

/// 标签分隔符：半角 / 全角逗号。`_header()` 每次 build 都会 split，
/// 正则提到顶层只编译一次。
final RegExp _kTagSep = RegExp(r'[,，]');

String? _introCacheKey;
String? _introCacheValue;

String _plainIntro(String s) {
  if (identical(s, _introCacheKey)) return _introCacheValue!;
  var t = s
      .replaceAll(_kBrTag, '\n')
      .replaceAll(_kBlockCloseTag, '\n')
      .replaceAll(_kAnyTag, '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"');
  t = t.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).join('\n');
  // 站点普遍在简介开头塞一句「手机阅读《X》无弹窗纯文字全文免费阅读」
  t = t.replaceFirst(_kAdPrefix, '');
  _introCacheKey = s;
  _introCacheValue = t;
  return t;
}

/// 骨架态占位细线（详情页加载中，作者/来源/字数位置用）。
class _SkelLine extends StatelessWidget {
  final double width;
  const _SkelLine({required this.width});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      width: width,
      height: 10,
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.xs),
      ),
    );
  }
}

/// 目录骨架：加载中先把十来行等高占位摆出来。
///
/// 为什么不用「整页转圈」：那会让首帧树里没有封面 Hero（见 build 里注释）。
/// 这里只占目录段，上方 `_header()` 的封面 Hero 照常落在最终位置。
/// 用 SliverToBoxAdapter + Column 而不是 SliverList.builder，是因为骨架行
/// 数量固定（12 行），不需要懒建的复杂度；12 行占位建出来约一帧即可忽略。
class _TocSkeleton extends StatelessWidget {
  const _TocSkeleton();

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < 12; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Container(
                // 宽度按行错落一点，别做成 12 条一模一样的长条
                width: 120.0 + ((i * 37) % 130),
                height: 12,
                decoration: ShapeDecoration(
                  color: AppColors.surfaceAlt,
                  shape: Ios27Radii.shape(Ios27Radii.xs),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
