import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../assistant/assistant.dart';
import '../data/adult_gate.dart';
import '../data/app_history.dart';
import '../data/cache_revision.dart';
import '../data/models.dart';
import '../data/reading_stats.dart';
import '../data/task_board.dart';
import '../data/txt_toc.dart';
import '../data/ciweimao_api.dart';
import '../data/content_cleaner.dart';
import '../data/sf_app_api.dart';
import '../data/source_cookies.dart';
import '../data/source_repo.dart';
import '../core/bus.dart';
import '../core/haptics.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../core/version.dart';
import '../lit/lit_repo.dart';
import '../main.dart';
import '../tts/rom_guard.dart';
import 'glass/glass_components.dart';
import 'glass/glass_surface.dart';
import 'about_page.dart';
import 'ios27/tablet.dart';
import 'clean_rules_page.dart';
import '../writing/writing_page.dart' show WritingPage;
import 'tts_studio_page.dart';
import 'bookmarks_page.dart';
import 'reading_report_page.dart';
import 'collections_page.dart';
import '../data/renren_api.dart';
import '../data/jm_api.dart';
import 'renren_account_page.dart';
import 'manga/jm_account_page.dart';
import '../data/book_collections.dart';
import 'download_page.dart';
import 'download_tasks_page.dart';
import 'health_page.dart';
import 'history_page.dart';
import 'lit_page.dart';
import 'manga/manga_search_page.dart';
import 'rom_setup_page.dart';
import 'settings_cache_stat.dart';
import 'sleep_timer.dart';
import 'txt_toc_page.dart';
import 'web_txt_page.dart';
import 'cwm_login_page.dart';
import 'sf_login_page.dart';
import 'source_login_page.dart';
import 'source_store_page.dart';
import 'ios27/components.dart';
import 'ios27/page_chrome.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'wenku/wenku_login_page.dart';
import 'wenku/wenku_page.dart';
import 'widgets.dart';

import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

/// 书源登录徽标：SF / 刺猬猫走各自的 App 会话，其余看网页 Cookie。
bool _goSiteLoggedIn(BookSource s) {
  if (s.goSite == 'sfacg') return SfApi.instance.session != null;
  if (s.goSite == 'ciweimao') return CwmApi.instance.session != null;
  return SourceCookies.canUseSource(s.url);
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  /// 全部分组标题，顺序即显示顺序（v1.26.35 抽出，测试据此断言）。
  ///
  /// 「关于」永远在最后一行（用户点名）：它是一个偶尔才点一次的信息项，
  /// 不是日常操作，放中间只会把设置项切碎。AI 助手在它上面 —— 那是实验性
  /// 功能，既不该挤在常用项里，也不该比「关于」更靠下。
  ///
  /// 顺序要是被人搬错了，光靠肉眼翻设置页很难发现，一条断言比一段注释牢。
  static const List<String> kTitlesInOrder = <String>[
    '书源',
    '轻小说文库',
    '漫画',
    '文献',
    '本地',
    '朗读',
    '外观',
    '写作',
    'AI 助手',
    '关于',
  ];

  /// 实验性分组的标题小字。
  static const String kExperimentalBadge = '实验性';

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// 「下载」一行的统计。只在页面真正可见时扫盘：设置页常驻在 Shell 的
  /// PageView 里，以前每一次全局通知都让这个看不见的页面重扫一遍磁盘
  /// （性能卡 A3，规则见 [CacheStatsController]）。
  late final CacheStatsController _stats = CacheStatsController(
    measure: _measureCache,
    revision: cacheContentRevision,
    active: settingsPageActive,
  );
  bool _routeBound = false;

  /// 文库登录状态：null 表示还在查
  bool? _wenkuLoggedIn;

  /// 机型标签（「小米 · HyperOS 2.0」这种）
  String _romLabel = '检测中…';

  /// 上次看到的定时分钟数（用来过滤 TtsService 250ms 的心跳通知）
  int _sleepShown = 0;

  @override
  void initState() {
    super.initState();
    // 这里不扫盘：页面可能只是被 PageView 预建、用户根本没进来。
    // 全局通知与可见性都交给 _stats，它只在台前时重建和统计。
    _stats.attach();
    _stats.addListener(_onStatsChanged);
    _refreshWenku();
    _detectRom();
    // 定时关闭的唯一事实来源是 TtsService（听书面板也改它）
    _sleepShown = tts.sleepMinutes;
    tts.addListener(_onTtsChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeBound) return;
    final route = ModalRoute.of(context);
    if (route != null) {
      _stats.bindRoute(route);
      _routeBound = true;
    }
  }

  @override
  void dispose() {
    _stats.removeListener(_onStatsChanged);
    _stats.dispose();
    tts.removeListener(_onTtsChanged);
    super.dispose();
  }

  /// 定时关闭可能从听书面板那边改（同一个 Timer），设置页要跟着刷新。
  ///
  /// TtsService 播放时每 250ms 通知一次（进度用），这里必须只在
  /// 「分钟数真的变了」时 setState，否则设置页会被心跳反复重建。
  void _onTtsChanged() {
    if (!mounted || tts.sleepMinutes == _sleepShown) return;
    _sleepShown = tts.sleepMinutes;
    setState(() {});
  }

  void _onStatsChanged() {
    if (mounted) setState(() {});
  }

  /// 「下载」一行的口径：正文缓存 + 漫画 + 文献 + 图片章，不含朗读音频。
  ///
  /// 任何一块读失败都抛给 [_stats]：半截数字不当完整统计发布。
  Future<CacheStatResult> _measureCache() async {
    var n = 0;
    var bytes = 0;
    // 章节缓存目录可能还不存在（只下过漫画/文献的新用户）。
    final dir = app.cacheDir;
    if (dir != null && await dir.exists()) {
      // 缓存目录里动辄上千个分章 .txt。原来逐个 `await e.length()` 是上千次
      // 串行 stat（每次一个磁盘往返），一次统计几百毫秒、界面主 isolate 上
      // 就是明显的一顿。改成分批并发：一次拿 64 个，失败按 0。
      final files = <File>[];
      await for (final e in dir.list()) {
        if (e is File) files.add(e);
      }
      n = files.length;
      const batch = 64;
      for (var i = 0; i < files.length; i += batch) {
        final end = i + batch > files.length ? files.length : i + batch;
        final sizes = await Future.wait([
          for (var j = i; j < end; j++)
            files[j].length().catchError((_) => 0),
        ]);
        for (final s in sizes) {
          bytes += s;
        }
      }
    }
    // 漫画与文献也是「下载」的一部分，计数要一致。
    //
    // 图片章（刺猬猫 VIP 章的整页 PNG）落在 `chapters/img/<key>_<i>/`、
    // 朗读音频落在临时目录 —— 这两块在下载管理页算进「下载占用」，设置页
    // 以前漏了它们，于是同一批文件在两个页面显示的总量对不上。
    final comicGroups = await app.listComicCache();
    for (final g in comicGroups) {
      n += g.chapters.length;
      bytes += g.bytes;
    }
    final lits = await LitRepo.instance.listFiles();
    for (final f in lits) {
      n++;
      bytes += f.bytes;
    }
    final img = await app.chapterImageCacheStat();
    n += img.count;
    bytes += img.bytes;
    // 朗读音频在下载管理页是单独一行（「· 音频 X」），这里同样不计入
    // 「下载」总量，两页的数字才对得上。
    return (files: n, bytes: bytes);
  }

  Future<void> _refreshWenku() async {
    final ok = await wenku.session.checkLoggedIn();
    if (!mounted) return;
    setState(() => _wenkuLoggedIn = ok);
  }

  Future<void> _detectRom() async {
    final rom = await RomInfo.detect();
    if (!mounted) return;
    setState(() => _romLabel = rom.displayName);
  }

  /// 定时关闭：无极调节（1 分钟 ~ 24 小时）+ 常设档位。
  ///
  /// 真正生效的是 `TtsService` 里的那把 Timer，所以这里直接读写
  /// `tts.sleepMinutes`（听书面板的定时关闭也是它），两处永远同步。
  Future<void> _pickSleep() async {
    await showSheet<void>(
      context,
      StatefulBuilder(
        builder: (ctx, setSheet) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                child: Row(
                  children: [
                    Text('定时关闭朗读', style: T.section),
                    const Spacer(),
                    Text(
                      tts.sleepMinutes > 0
                          ? '${sleepTimerLabel(tts.sleepMinutes)}后停止'
                          : '到点自动停止',
                      style: T.caption,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: SleepTimerControl(
                  minutes: tts.sleepMinutes,
                  showTitle: false,
                  onChanged: (m) {
                    tts.setSleepTimer(m);
                    setSheet(() {});
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      minimumSize: const Size(0, 44),
                      shape: Ios27Radii.shape(Ios27Radii.pill),
                    ),
                    child: const Text('完成'),
                  ),
                ),
              ),
              SizedBox(height: MediaQuery.of(context).padding.bottom + 14),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final enabled = sources.enabled.length;
    final total = sources.visibleAll.length;
    final sections = _sections(enabled: enabled, total: total);

    // Glasmio 大标题：和系统「设置」一样，标题常驻，滚动内容从标题下穿过。
    const headH = 61.0;
    // 只有**平板横屏**才走 ListDetail 双窗格：竖屏平板（800×1280）扣掉左栏
    // 右栏只剩 550 左右，一行标题加一段值就换行，还不如原来的单列。判据走
    // `Layout.isTabletLandscape`（短边 ≥600 且 宽 > 高），手机横屏也走单列。
    final wide = Layout.isTabletLandscape(context);
    final topInset = PageChrome.topInsetOf(context, headH) + 10;
    final bottomInset = PageChrome.bottomInsetOf(context) + 16;

    return PageChrome(
      headerHeight: headH,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('设置', style: T.display),
        ),
      ),
      // 平板上把分组列表收到 720 居中：iOS 的「设置」在 iPad 上也是定宽，
      // 一行的标题与右侧值隔开半个屏时阅读动线会断。手机上可用宽度本来就
      // 小于 720，这条等于没生效。双窗格时放开整宽（两栏自己分配）。
      contentMaxWidth: wide ? null : Layout.listMaxWidth,
      content: wide
          ? SettingsTwoPane(
              sections: sections,
              topInset: topInset,
              bottomInset: bottomInset,
            )
          : ListView(
              padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
              children: [
                // 【v1.32.0】分组错峰入场：整组按次序淡入 + 上移。
                for (var i = 0; i < sections.length; i++)
                  _group(
                    sections[i].title,
                    sections[i].children,
                    badge: sections[i].badge,
                    index: i,
                  ),
              ],
            ),
    );
  }

  /// 全部分组，顺序即显示顺序（口径见 [SettingsPage.kTitlesInOrder]）。
  List<SettingsSection> _sections({
    required int enabled,
    required int total,
  }) => [
    SettingsSection('书源', IosIcons.hub_outlined, [
      _row(
        icon: IosIcons.hub_outlined,
        title: '书源管理',
        value: '$enabled / $total 启用',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => SourcesPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(
        icon: IosIcons.add_link_rounded,
        title: '导入书源',
        value: 'Legado 格式',
        onTap: _importDialog,
      ),
      _row(
        icon: IosIcons.storefront_outlined,
        title: '源商店',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => SourceStorePage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(
        icon: IosIcons.monitor_heart_outlined,
        title: '书源体检',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => HealthPage())),
      ),
      // 正文清洗规则放在书源组，不放「AI 助手」：它洗的是书源正文
      // （`rule_engine.parseContent` 里那一层），用户遇到「这个站正文带广告」
      // 时打开的是书源设置，不是 AI 设置。
      _row(
        icon: IosIcons.cleaning_services_outlined,
        title: '正文清洗规则',
        value: ContentCleaner.userRules.isEmpty
            ? '未设置'
            : '${ContentCleaner.userRules.length} 条',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const CleanRulesPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
    ]),
    SettingsSection('轻小说文库', IosIcons.auto_stories_rounded, [
      _row(
        icon: IosIcons.auto_stories_rounded,
        title: '文库书城',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => WenkuPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(
        icon: IosIcons.person_outline_rounded,
        title: '文库账号',
        value: _wenkuLoggedIn == null ? '…' : (_wenkuLoggedIn! ? '已登录' : '未登录'),
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => WenkuLoginPage()))
                .then((_) => _refreshWenku()),
      ),
    ]),
    SettingsSection('漫画', IosIcons.photo_library_outlined, [
      _row(
        icon: IosIcons.photo_library_outlined,
        title: '漫画书城',
        value: manga.sourceName,
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const MangaSearchPage()))
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
      _row(
        icon: IosIcons.photo_library_outlined,
        title: '漫画图源',
        value: manga.sourceName,
        onTap: () => Navigator.of(context)
            .push(
              MaterialPageRoute(
                builder: (_) => const MangaSearchPage(openSourceManager: true),
              ),
            )
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
      _row(
        icon: IosIcons.vpn_key_outlined,
        title: '图片代理',
        value: manga.imageProxy.isEmpty ? '直连（默认）' : '已配置',
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const MangaSearchPage()))
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
    ]),
    SettingsSection('文献', IosIcons.library_books_outlined, [
      _row(
        icon: IosIcons.library_books_outlined,
        title: '文献库',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const LitPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(icon: IosIcons.sync_rounded, title: '整理文献', onTap: _syncLitShelf),
    ]),
    SettingsSection('本地', IosIcons.folder_open_rounded, [
      _row(
        icon: IosIcons.file_upload_outlined,
        title: '导入本地文件',
        value: 'TXT / EPUB / PDF / CBZ',
        onTap: _importLocal,
      ),
      // 【v1.30.1】用户要的「自动识别网页下载按钮」：粘一个书页地址，
      // 应用自己去页面上找「TXT下载」按钮、下整本、切章入库。
      _row(
        icon: IosIcons.download_outlined,
        title: '网页下载 TXT',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const WebTxtPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      // 【v1.26.90】目录识别规则改成可见可关的：认错章节时用户能自己
      // 定位是哪条规则，不用把整本书删了重下。
      _row(
        icon: IosIcons.format_list_bulleted_rounded,
        title: 'TXT 目录规则',
        value:
            '${TxtTocRules.builtin.length - app.settings.txtTocDisabled.length}'
            ' / ${TxtTocRules.builtin.length} 条启用',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const TxtTocPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      // 阅读报告：今天/本周/累计时长 + 连续天数，点开看详情。
      _row(
        icon: IosIcons.timer_outlined,
        title: '阅读报告',
        value: ReadingStats.instance.todaySeconds >= 60
            ? '今天 ${ReadingStats.short(ReadingStats.instance.todaySeconds)}'
            : '今天还没读',
        onTap: () => Navigator.of(context)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => const ReadingReportPage(),
              ),
            )
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
      AnimatedBuilder(
        animation: AppHistory.instance,
        builder: (context, _) => _row(
          icon: IosIcons.history_rounded,
          title: '历史记录',
          value: AppHistory.instance.count == 0
              ? '暂无记录'
              : '${AppHistory.instance.count} 条',
          onTap: () => Navigator.of(context)
              .push(
                MaterialPageRoute<void>(builder: (_) => const HistoryPage()),
              )
              .then((_) {
                if (mounted) setState(() {});
              }),
        ),
      ),
      _row(
        icon: IosIcons.collections_bookmark_rounded,
        title: '我的书单',
        value: '${BookCollections.instance.all.length} 个',
        onTap: () => Navigator.of(context)
            .push(
              MaterialPageRoute<void>(builder: (_) => const CollectionsPage()),
            )
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
      _row(
        icon: IosIcons.person_rounded,
        title: '人人书库账号',
        value: RenrenApi.instance.loggedIn
            ? (RenrenApi.instance.nickname.isEmpty
                  ? '已登录'
                  : RenrenApi.instance.nickname)
            : '未登录',
        onTap: () => Navigator.of(context)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => const RenrenAccountPage(),
              ),
            )
            .then((_) {
              if (mounted) setState(() {});
            }),
      ),
      if (sources.adultUnlocked)
        _row(
          icon: IosIcons.person_rounded,
          title: '禁漫账号',
          value: JmApi.instance.loggedIn
              ? (JmApi.instance.nickname.isEmpty
                    ? JmApi.instance.username
                    : JmApi.instance.nickname)
              : '未登录',
          onTap: () => Navigator.of(context)
              .push(
                MaterialPageRoute<void>(builder: (_) => const JmAccountPage()),
              )
              .then((_) {
                if (mounted) setState(() {});
              }),
        ),
      _row(
        icon: IosIcons.bookmark_border_rounded,
        title: '书签',
        value: '${app.bookmarks.length} 条',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => BookmarksPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(
        icon: IosIcons.folder_open_rounded,
        title: '下载',
        value: _stats.ready
            ? '${_stats.files} 项 · ${_fmt(_stats.bytes)}'
            : '统计中…',
        onTap: _openCacheManager,
      ),
      // 【v1.26.30】「下载任务」：后台在跑什么，一点就能看到，还能停。
      _row(
        icon: IosIcons.hourglass_bottom_rounded,
        title: '下载任务',
        value: _taskSummary,
        onTap: _openTaskBoard,
      ),
      _row(
        icon: IosIcons.auto_stories_outlined,
        title: '书架',
        value: '${app.shelf.length} 本',
      ),
    ]),
    SettingsSection('朗读', IosIcons.graphic_eq_rounded, [
      _row(
        icon: IosIcons.graphic_eq_rounded,
        title: '后台播放设置',
        value: _romLabel,
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => RomSetupPage()))
                .then((_) {
                  if (mounted) setState(() {});
                }),
      ),
      _row(
        icon: IosIcons.timer_outlined,
        title: '定时关闭',
        value: sleepTimerLabel(tts.sleepMinutes),
        onTap: _pickSleep,
      ),
      _row(
        icon: IosIcons.record_voice_over_rounded,
        title: '文字转语音',
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const TtsStudioPage())),
      ),
      _switchRow(
        icon: IosIcons.download_for_offline_outlined,
        title: '预合成下一章',
        value: app.settings.ttsPrefetchNext,
        onChanged: (v) async {
          tts.prefetchNext = v;
          app.settings.ttsPrefetchNext = v;
          await app.save();
          if (!mounted) return;
          setState(() {});
        },
      ),
      _switchRow(
        icon: IosIcons.text_fields_rounded,
        title: '中英混排自动换音色',
        value: app.settings.ttsLangAdaptive,
        onChanged: (v) async {
          await tts.setLangAdaptive(v);
          app.settings.ttsLangAdaptive = v;
          await app.save();
          if (!mounted) return;
          setState(() {});
        },
      ),
    ]),
    SettingsSection('外观', IosIcons.dark_mode_outlined, [
      _switchRow(
        icon: IosIcons.cleaning_services_outlined,
        title: '高级材质',
        value: app.settings.advancedGlass,
        onChanged: (v) async {
          GlassQuality.setAdvanced(v);
          app.settings.advancedGlass = v;
          await app.save();
          if (!mounted) return;
          setState(() {});
        },
      ),
      _row(
        icon: IosIcons.dark_mode_outlined,
        title: '深色模式',
        value: const ['跟随系统', '浅色', '深色'][app.themeMode],
        onTap: _pickTheme,
      ),
      _switchRow(
        icon: IosIcons.contrast_rounded,
        title: '阅读背景跟随外观',
        value: app.settings.readerFollowDark,
        onChanged: (v) async {
          app.settings.readerFollowDark = v;
          await app.save();
          if (!mounted) return;
          setState(() {});
        },
      ),
      // 【v1.26.37】音量键翻页。默认关：开了之后按音量键不再调音量，
      // 而系统音量本身也是很多人常用的东西，不能默认替用户做主。
      _switchRow(
        icon: IosIcons.volume_up_rounded,
        title: '音量键翻页',
        value: app.settings.volumeKeyPaging,
        onChanged: (v) async {
          app.updateSettings(volumeKeyPaging: v);
          if (!mounted) return;
          setState(() {});
        },
      ),
      // 【v1.26.41】正文字形：默认简体，打开后显示繁体。
      // 繁体书（台版轻小说 / 文库）在默认状态下直接转简，不需要先来拨开关。
      _switchRow(
        icon: IosIcons.text_fields_rounded,
        title: '繁体显示',
        value: app.settings.traditional,
        onChanged: (v) async {
          app.updateSettings(traditional: v);
          if (!mounted) return;
          setState(() {});
        },
      ),
      // 【v1.26.95】系统字体：内置 HarmonyOS Sans 是按它的字距行距调的版，
      // 但总有人看不惯某些字形。关掉内置字族、交给系统（Android 的
      // Noto Sans CJK / 厂商字体，iOS 的 PingFang SC），立刻生效、不用重启。
      _switchRow(
        icon: IosIcons.text_fields_rounded,
        title: '使用系统字体',
        value: app.settings.systemFont,
        onChanged: (v) async {
          // 顺序有讲究：先改全局字族，再落盘。save() 会通知根组件重建，
          // 而根组件读的是 Ios27Type.systemFont。
          Ios27Type.systemFont = v;
          app.updateSettings(systemFont: v);
          if (!mounted) return;
          setState(() {});
        },
      ),
      // 【v1.34】触感反馈：dock 栏与主要按钮的轻 / 中 / 重分级振动总开关。
      // 开的时候顺手震一下（轻档）当预览；关掉立刻静默，按压视觉反馈不受影响。
      _switchRow(
        icon: IosIcons.tune_rounded,
        title: '触感反馈',
        value: app.settings.hapticFeedback,
        onChanged: (v) async {
          app.updateSettings(hapticFeedback: v);
          if (v) AppHaptics.preview(HapticLevel.light);
          if (!mounted) return;
          setState(() {});
        },
      ),
    ]),
    SettingsSection(
      '写作',
      IosIcons.edit_note_rounded,
      [
        _row(
          icon: IosIcons.edit_note_rounded,
          title: '我的作品',
          onTap: () =>
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const WritingPage())),
        ),
      ],
      // 和「AI 助手」一样是实验性能力：工具可以改稿，行为还会变。
      badge: SettingsPage.kExperimentalBadge,
    ),
    SettingsSection(
      'AI 助手',
      IosIcons.cleaning_services_outlined,
      [
        _row(
          icon: IosIcons.auto_stories_rounded,
          title: '和 AI 聊聊',
          onTap: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const AssistantChatPage())),
        ),
        _row(
          icon: IosIcons.tune_rounded,
          title: 'AI 助手设置',
          value: ProfileStore.instance.active?.name ?? '未配置',
          onTap: () => Navigator.of(context)
              .push(
                MaterialPageRoute(
                  builder: (_) => const AssistantSettingsPage(),
                ),
              )
              .then((_) {
                if (mounted) setState(() {});
              }),
        ),
        // 【v1.26.46】正文清洗规则已移到「书源」组：它洗的是书源正文，
        // 入口跟着用户找它的地方走（见书源分组里的注释）。
      ],
      // 【v1.26.35】分组标题旁的「实验性」小字：这一整块的能力（模型对话、
      // 工具调用、抓整本）都还在试，行为可能一变就变，先明确说清楚。
      badge: SettingsPage.kExperimentalBadge,
    ),
    // 「关于」固定在最后：见 _sections 顶部注释。
    SettingsSection('关于', IosIcons.info_outline_rounded, [
      // 和 pubspec 的 version 手工保持一致；这里不放 package_info，
      // 为了一个只在「我的」页显示的字符串多引一个插件不划算
      _row(
        icon: IosIcons.info_outline_rounded,
        title: '版本',
        value: kAppVersion,
      ),
      // 原先这里是「书源来源」+ 一段弹窗文案。现在扩成独立一页：
      // 要交代「基于什么改的 / 借鉴了谁 / 谁负责 / 怎么反馈」四件事，
      // 一段 600 字的弹窗读起来就是一坨，iOS 也是独立一页。
      _row(
        icon: IosIcons.description_outlined,
        title: '关于',
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const AboutPage())),
      ),
    ]),
  ];

  Future<void> _pickTheme() async {
    final picked = await showSheet<int>(
      context,
      StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            12,
            16,
            MediaQuery.of(context).padding.bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 3; i++)
                Pressable(
                  onTap: () => Navigator.pop(context, i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 15,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: i == 2 ? Colors.transparent : AppColors.line,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Text(
                          const ['跟随系统', '浅色', '深色'][i],
                          style: const TextStyle(fontSize: 14.5),
                        ),
                        const Spacer(),
                        if (app.themeMode == i)
                          Icon(
                            IosIcons.check_rounded,
                            size: 19,
                            color: AppColors.accent,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) {
      await app.setThemeMode(picked);
      if (mounted) setState(() {});
    }
  }

  /// 「整理文献」：把下载目录里已经有、书架上却没有的文献补进书架。
  Future<void> _syncLitShelf() async {
    final n = await app.syncLitShelf();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(n > 0 ? '已补进书架 $n 篇文献' : '书架里的文献已经齐了'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    setState(() {});
  }

  Future<void> _importLocal() async {
    final picked = await Native.pickFile();
    if (picked == null) return;
    if (!mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const GlassAlertDialog(
        content: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 14),
            Text('正在解析…'),
          ],
        ),
      ),
    );

    try {
      final r = await app.importLocalFile(picked);
      if (!mounted) return;
      Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(r.message)));
        setState(() {});
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '导入失败：${e.toString().replaceFirst('FormatException: ', '')}',
            ),
          ),
        );
      }
    }
  }

  String _fmt(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Widget _group(
    String title,
    List<Widget> children, {
    String? badge,
    int? index,
    String? group,
  }) => IosGroup(
    header: title,
    headerBadge: badge,
    staggerIndex: index,
    staggerGroup: group ?? 'ios-group',
    children: children,
  );

  Widget _row({
    required IconData icon,
    required String title,
    String? value,
    VoidCallback? onTap,
  }) {
    return IosCell(
      icon: icon,
      title: title,
      value: value,
      onTap: onTap,
      showChevron: onTap != null,
    );
  }

  /// 带开关的设置行（开关本身由全局 switchTheme 统一成 iOS 细轨道样式）
  Widget _switchRow({
    required IconData icon,
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return IosCell(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: () => onChanged(!value),
      showChevron: false,
      trailing: GlassToggle(value: value, onChanged: onChanged),
    );
  }

  /// 进入下载管理页：可看具体章节、直接分享或删除
  Future<void> _openCacheManager() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const DownloadPage()));
    // 返回后刷新计数（校准一次，兜住未埋点的写入路径）
    _stats.calibrate();
  }

  /// 进「下载任务」：后台正在跑什么、跑到哪、还能停。
  Future<void> _openTaskBoard() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const DownloadTasksPage()));
    if (mounted) setState(() {});
  }

  /// 设置页这一行右侧的文案：`2 个在跑` / `空闲`。
  ///
  /// 用 [TaskBoard.runningCount] 而不是列表长度：已结束、还在留观期的任务
  /// 不该算「在跑」，否则用户会以为后台一直有事。
  String get _taskSummary {
    final n = TaskBoard.instance.runningCount;
    return n > 0 ? '$n 个在跑' : '空闲';
  }

  Future<void> _importDialog() async {
    final ctrl = TextEditingController();
    final n = await showSheet<int>(
      context,
      _ImportSourceSheet(controller: ctrl),
    );
    ctrl.dispose();
    if (n == null || !mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已导入 $n 个书源，已放进「书源管理」等你自己开启')));
  }
}

class _ImportSourceSheet extends StatefulWidget {
  const _ImportSourceSheet({required this.controller});

  final TextEditingController controller;

  @override
  State<_ImportSourceSheet> createState() => _ImportSourceSheetState();
}

class _ImportSourceSheetState extends State<_ImportSourceSheet> {
  String? _error;
  bool _busy = false;

  Future<void> _import() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final n = await sources.importFromJson(widget.controller.text);
      if (!mounted) return;
      if (n == 0) {
        setState(() {
          _busy = false;
          _error = '没有找到可导入的书源，请检查 JSON 中是否包含 bookSourceUrl';
        });
        return;
      }
      Navigator.of(context).pop(n);
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      final msg = switch (e) {
        FormatException() => raw.replaceFirst('FormatException: ', ''),
        FileSystemException() => '保存书源失败，请检查存储空间',
        _ => '书源格式不正确，请检查字段类型',
      };
      setState(() {
        _busy = false;
        _error = '导入失败：$msg';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('导入书源', style: T.section),
            const SizedBox(height: 6),
            Text('粘贴 Legado 书源 JSON（单条或数组均可）', style: T.caption),
            const SizedBox(height: 14),
            Container(
              height: 150,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.md),
              ),
              child: TextField(
                controller: widget.controller,
                readOnly: _busy,
                maxLines: null,
                expands: true,
                keyboardType: TextInputType.multiline,
                autocorrect: false,
                enableSuggestions: false,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                style: const TextStyle(fontSize: 12.5, height: 1.4),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '{"bookSourceName": "...", "bookSourceUrl": "..."}',
                  hintStyle: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.inkFaint,
                  ),
                ),
              ),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: ShapeDecoration(
                  color: AppColors.surfaceAlt,
                  shape: Ios27Radii.shape(Ios27Radii.md),
                ),
                child: Text(
                  error,
                  style: T.caption.copyWith(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: '从剪贴板粘贴',
                    dense: true,
                    icon: IosIcons.content_paste_rounded,
                    onTap: _busy
                        ? null
                        : () async {
                            final data = await Clipboard.getData(
                              Clipboard.kTextPlain,
                            );
                            if (!mounted) return;
                            final text = data?.text;
                            if (text == null || text.trim().isEmpty) {
                              setState(() => _error = '剪贴板里没有可粘贴的文本');
                              return;
                            }
                            setState(() {
                              widget.controller.text = text;
                              _error = null;
                            });
                          },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: PrimaryButton(
                    label: _busy ? '导入中…' : '导入',
                    dense: true,
                    onTap: _busy ? null : _import,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置页的一个分组：标题 + 图标 + 该组的设置行。
///
/// 手机端按顺序铺成一张长列表；平板端这两样东西分别变成左窗格的分类项
/// 和右窗格的详情内容，所以「分组的身份」必须独立成一个对象。
class SettingsSection {
  final String title;
  final IconData icon;
  final List<Widget> children;

  /// 标题旁的小字标签（v1.26.35），如「实验性」。为 null 不显示。
  final String? badge;

  const SettingsSection(this.title, this.icon, this.children, {this.badge});
}

/// 平板**横屏**上的「左分类 + 右详情」双窗格设置页。
///
/// 对应 Android 原生的 `SlidingPaneLayout` / Compose 的
/// `ListDetailPaneScaffold`：左窗格是分类列表，右窗格只显示选中分类的设置项。
/// Flutter 没有这两个组件，这里用 `Row` + 可拖动的分隔条实现等价交互：
///   · 分隔条左右拖动 → 左窗格 0~280dp 实时跟手；
///   · 松手按半程吸附：≥半宽展开，否则收起；
///   · 收起后标题左侧的开关（或左边缘 16dp 手势）能再展开；
///   · 选中项高亮，点分类即时换右窗格（选中状态只有这一份）。
///
/// 竖屏（含平板竖屏）不进这里 —— 见 `build` 里的 `wide` 判定。
class SettingsTwoPane extends StatefulWidget {
  final List<SettingsSection> sections;
  final double topInset;
  final double bottomInset;

  const SettingsTwoPane({
    super.key,
    required this.sections,
    required this.topInset,
    required this.bottomInset,
  });

  /// 左窗格展开宽度。Material 3 的 navigation drawer 标准宽度是 240~280；
  /// 这里取 272，16 号字 + 22 图标一行放得下「AI 助手（实验性）」不截断。
  static const double paneExpanded = 272;

  /// 双窗格从这个宽度起才启用（用户要求的最小宽度）。
  static const double minDualWidth = 600;

  @override
  State<SettingsTwoPane> createState() => _SettingsTwoPaneState();
}

class _SettingsTwoPaneState extends State<SettingsTwoPane> {
  double _paneW = SettingsTwoPane.paneExpanded;
  int _index = 0;

  bool get _collapsed => _paneW < 8;

  void _settle() {
    final target = _paneW >= SettingsTwoPane.paneExpanded * 0.5
        ? SettingsTwoPane.paneExpanded
        : 0.0;
    setState(() => _paneW = target);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final sections = widget.sections;
    if (sections.isEmpty) return const SizedBox.shrink();
    final i = _index.clamp(0, sections.length - 1);
    final selected = sections[i];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ---- 左窗格：分类 ----
        ClipRect(
          child: SizedBox(
            width: _paneW,
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      // 底部留出整块悬浮 Dock 的高度：Dock 是覆盖层，不给
                      // padding 的话最后两项（AI 助手 / 关于）会永远压在
                      // Dock 底下，滚到底也露不出来。
                      padding: EdgeInsets.only(
                        top: widget.topInset,
                        bottom: widget.bottomInset,
                        left: 14,
                        right: 10,
                      ),
                      children: [
                        for (var k = 0; k < sections.length; k++)
                          _tile(sections[k], k == i, () {
                            if (k != i) setState(() => _index = k);
                          }),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // ---- 分隔条：可拖动改宽度，松手吸附 ----
        MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (d) {
              setState(() {
                _paneW = (_paneW + d.delta.dx).clamp(0.0, 280.0);
              });
            },
            onHorizontalDragEnd: (_) => _settle(),
            onHorizontalDragCancel: _settle,
            onDoubleTap: () => setState(() {
              _paneW = _collapsed ? SettingsTwoPane.paneExpanded : 0;
            }),
            // 竖线从标题下面起，别从标题上横切过去
            child: Padding(
              padding: EdgeInsets.only(top: widget.topInset),
              child: SizedBox(
                width: 10,
                child: Center(
                  child: Container(width: 0.5, color: AppColors.line),
                ),
              ),
            ),
          ),
        ),

        // ---- 右窗格：选中分类的详情 ----
        Expanded(
          child: LayoutBuilder(
            builder: (context, cons) {
              // 详情内容限宽 720：平板上一行值被甩到屏幕最右边，眼睛要走
              // 半个屏才能对上「标题 → 值」。两侧居中缩进，和别的页一致。
              final hp = cons.maxWidth > 760 ? (cons.maxWidth - 720) / 2 : 0.0;
              return Stack(
                children: [
                  ListView(
                    padding: EdgeInsets.only(
                      top: widget.topInset,
                      bottom: widget.bottomInset,
                      left: hp,
                      right: hp,
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Ios27Spacing.gutter,
                          2,
                          Ios27Spacing.gutter,
                          10,
                        ),
                        child: Row(
                          children: [
                            // 分类栏的开关：常驻在标题左边（Material 3 的双窗格
                            // 也是这个位置），展开时点它收起、收起时点它展开，
                            // 位置不变，手不用重新找。
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Pressable(
                                onTap: () => setState(() {
                                  _paneW = _collapsed
                                      ? SettingsTwoPane.paneExpanded
                                      : 0;
                                }),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    IosIcons.format_list_bulleted_rounded,
                                    size: 20,
                                    color: _collapsed
                                        ? AppColors.inkSoft
                                        : AppColors.inkFaint,
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(selected.title, style: T.section),
                            ),
                            if (selected.badge != null) ...[
                              const SizedBox(width: 8),
                              // 与手机端 IosSectionHeader 里的小标签同观感。
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: ShapeDecoration(
                                  color: AppColors.surfaceAlt,
                                  shape: Ios27Radii.shape(Ios27Radii.pill),
                                ),
                                child: Text(
                                  selected.badge!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.35,
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.inkFaint,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      // 右窗格只用内容，不再重复分组标题（标题已经在上面）
                      // 【v1.32.0】选中哪一组就按那一组错峰入场：分组名带上
                      // 标题，切换分类时重新入场。
                      IosGroup(
                        staggerIndex: 0,
                        staggerGroup: 'ios-group:${selected.title}',
                        children: selected.children,
                      ),
                    ],
                  ),
                  // 左窗格收起时，左边缘留一条 16dp 的「拉出来」手势区
                  if (_collapsed)
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: 16,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (d) {
                          setState(() {
                            _paneW = (_paneW + d.delta.dx).clamp(0.0, 280.0);
                          });
                        },
                        onHorizontalDragEnd: (_) => _settle(),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// 分类项：Material 3 的 NavigationDrawerItem 观感 —— 选中实色药丸 +
  /// accent 文字，未选中透明。
  ///
  /// 尺寸对齐右栏的 `IosCell`（17/w600 标题）：左栏 16/w600、行高 56、
  /// 图标 22。早先 44 高 / 13.5 字在 12 寸横屏上偏小，点起来也费劲。
  Widget _tile(SettingsSection s, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Pressable(
        onTap: onTap,
        child: Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: ShapeDecoration(
            color: on ? AppColors.accentSoft : Colors.transparent,
            shape: Ios27Radii.shape(Ios27Radii.lg),
          ),
          child: Row(
            children: [
              Icon(
                s.icon,
                size: 22,
                color: on ? AppColors.accent : AppColors.inkSoft,
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Ios27Type.label.copyWith(
                        fontSize: 16,
                        fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                        color: on ? AppColors.accent : AppColors.ink,
                      ),
                    ),
                    // 左栏只有 272dp，「AI 助手」后面塞药丸必然把标题挤成省略号，
                    // 所以小字挂在第二行，字号也收一级。
                    if (s.badge != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          s.badge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            height: 1.2,
                            fontWeight: FontWeight.w500,
                            color: on
                                ? AppColors.accent.withValues(alpha: 0.75)
                                : AppColors.inkFaint,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  /// 成人源总开关 / 实测校正正在进行：防止连点重复弹窗或并发写盘。
  bool _adultBusy = false;
  bool _applyProbeBusy = false;

  /// all / on / novel / comic —— 批量导入后源数量到几百个，
  /// 不做筛选的话用户根本翻不到想找的那一类。
  String _filter = 'all';

  /// 搜索：几十上百个源里按名字 / 域名 / 分组 / 备注找某一家。
  /// 点右上角放大镜才展开输入框，平时不占一行高度。
  bool _searching = false;
  final TextEditingController _findCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _findCtrl.addListener(_onQueryChanged);
  }

  @override
  void dispose() {
    _findCtrl.removeListener(_onQueryChanged);
    _findCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    final q = _findCtrl.text.trim();
    if (q == _query) return;
    setState(() => _query = q);
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _findCtrl.clear();
        _query = '';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final all = sources.visibleAll;
    final onCount = all.where((s) => s.enabled).length;
    final q = _query.toLowerCase();
    final list = all.where((s) {
      final byKind = switch (_filter) {
        'on' => s.enabled,
        'novel' => s.type == MediaKind.novel,
        'comic' => s.type == MediaKind.comic,
        'audio' => s.type == MediaKind.audio,
        _ => true,
      };
      if (!byKind) return false;
      if (q.isEmpty) return true;
      // 搜名字、域名、分组名、备注：用户记得的往往是「那个 xx 站」或某个域名。
      final hay = <String>[
        s.name,
        s.host,
        s.effectiveUrl,
        _groupLabel(s.group),
        s.comment,
      ].join('\n').toLowerCase();
      return hay.contains(q);
    }).toList();

    // 【v1.30.3】同组内按实测等级排：能用、快的站排前面，4xx/连不上的沉底。
    //
    // 只排组内、不动组的先后 —— 下面的分组小标题靠「相邻同组」判断，
    // 全局按 rank 洗一遍会让同一个组名反复出现。
    // 没探过的源 rank = kRankUnknown(2)，夹在 0/1 与死源之间：不猜，但也不压过
    // 已经验证过的站。
    final order = List<int>.generate(list.length, (i) => i);
    order.sort((a, b) {
      final ga = list[a].group;
      final gb = list[b].group;
      if (ga != gb) return a.compareTo(b); // 跨组不比，保留资产顺序
      final ra = sources.rankOf(list[a].url);
      final rb = sources.rankOf(list[b].url);
      if (ra != rb) return ra.compareTo(rb);
      final ma = sources.probeMsOf(list[a].url);
      final mb = sources.probeMsOf(list[b].url);
      if (ma != mb) return ma.compareTo(mb);
      return a.compareTo(b);
    });
    final sorted = [for (final i in order) list[i]];

    return PageChrome(
      headerHeight: 96,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
            child: Row(
              children: [
                const NavBack(),
                const SizedBox(width: 4),
                Expanded(
                  child: _searching
                      ? TextField(
                          controller: _findCtrl,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          style: const TextStyle(fontSize: 16),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '搜书源名 / 域名 / 分组',
                            hintStyle: TextStyle(
                              fontSize: 16,
                              color: AppColors.inkFaint,
                            ),
                          ),
                        )
                      : Text('书源', style: T.title),
                ),
                IconButton(
                  tooltip: _searching ? '关闭搜索' : '搜索书源',
                  icon: Icon(
                    _searching
                        ? IosIcons.close_rounded
                        : IosIcons.search_rounded,
                    size: 20,
                  ),
                  onPressed: _toggleSearch,
                ),
              ],
            ),
          ),
          _filterBar(all.length, onCount),
        ],
      ),
      content: Builder(
        builder: (context) {
          const headH = 96.0;
          final topInset = PageChrome.topInsetOf(context, headH);
          if (sorted.isEmpty) {
            return Padding(
              padding: EdgeInsets.only(top: topInset),
              child: Center(
                child: Text(
                  q.isEmpty ? '这里还没有书源' : '没有匹配「$_query」的书源',
                  style: TextStyle(fontSize: 13, color: AppColors.inkFaint),
                ),
              ),
            );
          }
          return CustomScrollView(
            slivers: [
              if (q.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(20, topInset, 20, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      // 【v1.32.0 数字滚动】筛选结果数逐位滚。
                      child: RollingText(
                        '「$_query」匹配 ${sorted.length} 个书源',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.only(
                  top: q.isEmpty ? topInset : 0,
                  bottom: 24,
                ),
                sliver: SliverList.builder(
                  itemCount: sorted.length,
                  itemBuilder: (context, i) => StaggerItem.maybe(
                    index: i,
                    group: 'source-mgr:$_filter',
                    track: false,
                    child: _row(sorted, i),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _filterBar(int total, int onCount) {
    final items = <(String, String)>[
      ('all', '全部 $total'),
      ('on', '已启用 $onCount'),
      ('novel', '小说'),
      ('comic', '漫画'),
      // 【v1.30.6】音频源（Legado bookSourceType=1）单独一档。
      // 以前它被当成漫画，混在漫画里既搜不出东西也没法解释自己是什么；
      // 单列之后用户点进来就能看见「这条是音频站，不是书源」。
      ('audio', '音频'),
    ];
    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        children: [
          for (final (key, label) in items)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: _filter == key ? Colors.white : AppColors.ink,
                  ),
                ),
                selected: _filter == key,
                selectedColor: AppColors.accent,
                backgroundColor: AppColors.surfaceAlt,
                side: BorderSide.none,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _filter = key),
              ),
            ),
          // 【v1.30.3】「按实测校正开关」：把 source_ranks 的探活结论落到开关上。
          //
          // 全池 1242 条源、683 条实测 rank 0 能用，但其中 445 条默认是关的；
          // 反过来还有 24 条启用着的源实测连不上，每次搜索都在白烧 20 秒预算。
          // 用户要的是「优先那些网站」——得先让能用的站真的参与搜索。
          // 只动「有实测证据」的源，没探过的一律不碰。
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: Icon(
                IosIcons.tune_rounded,
                size: 13,
                color: AppColors.accent,
              ),
              label: Text(
                '按实测校正',
                style: TextStyle(fontSize: 12.5, color: AppColors.accent),
              ),
              backgroundColor: AppColors.accent.withValues(alpha: 0.10),
              side: BorderSide.none,
              visualDensity: VisualDensity.compact,
              onPressed: _applyProbeBusy ? null : _applyProbes,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              label: Text(
                sources.adultUnlocked
                    ? '关闭成人源'
                    : '开启成人源（${sources.hiddenAdultCount}）',
                style: TextStyle(
                  fontSize: 12.5,
                  color: sources.adultUnlocked
                      ? Colors.white
                      : AppColors.accent,
                ),
              ),
              backgroundColor: sources.adultUnlocked
                  ? AppColors.accent
                  : AppColors.accent.withValues(alpha: 0.10),
              side: BorderSide.none,
              visualDensity: VisualDensity.compact,
              onPressed: _adultBusy ? null : _toggleAdult,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleAdult() async {
    if (_adultBusy) return;
    _adultBusy = true;
    if (mounted) setState(() {});
    try {
      if (sources.adultUnlocked) {
        await setAdultGateUnlocked(false);
        if (!mounted) return;
        setState(() {});
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('成人书源与漫画图源已隐藏，开关状态会保留')));
        return;
      }
      final ctrl = TextEditingController();
      var ok = false;
      bool? confirm;
      try {
        confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setLocal) => GlassAlertDialog(
              title: const Text('开启成人书源'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      kAdultGateNotice,
                      style: TextStyle(fontSize: 12.5, height: 1.5),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: ctrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        hintText: kAdultGateConfirmPhrase,
                      ),
                      onChanged: (v) => setLocal(
                        () => ok = v.trim() == kAdultGateConfirmPhrase,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '请输入：$kAdultGateConfirmPhrase',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.inkSoft,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: ok ? () => Navigator.pop(ctx, true) : null,
                  child: const Text('确认开启'),
                ),
              ],
            ),
          ),
        );
      } finally {
        // 每次点「开启成人源」都会新建 controller；取消/点空白关闭时也要释放，
        // 否则反复点击会持续泄漏 TextField 监听。
        ctrl.dispose();
      }
      if (confirm != true || !mounted) return;
      await setAdultGateUnlocked(true);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已开启成人书源与漫画图源；JM 会参与推荐与搜索')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换成人源失败：$e')));
      }
    } finally {
      _adultBusy = false;
      if (mounted) setState(() {});
    }
  }

  /// 用实测分级校正开关：活的打开、死的关掉，只动有探活记录的源。
  ///
  /// 用户可见的后果要**说清楚**再执行 —— 打开 445 个源会让一次搜索发几百个请求，
  /// 所以这里先给一句「会打开 N 个、关掉 M 个」，让用户点头再动。
  Future<void> _applyProbes() async {
    if (_applyProbeBusy) return;
    _applyProbeBusy = true;
    if (mounted) setState(() {});
    try {
      final all = sources.visibleAll;
      final toOn = <BookSource>[];
      final toOff = <BookSource>[];
      for (final s in all) {
        final r = sources.rankOf(s.url);
        if (r == SourceRepo.kRankUnknown) continue; // 没探过：不动
        if (r <= 1 && !s.enabled) toOn.add(s);
        if (r >= 3 && s.enabled) toOff.add(s);
      }
      if (toOn.isEmpty && toOff.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('开关已经和实测结果一致，不用改')));
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => GlassAlertDialog(
          title: const Text('按实测校正书源开关'),
          content: Text(
            '· 打开 ${toOn.length} 个实测可用、但现在关着的源；\n'
            '· 关掉 ${toOff.length} 个现在开着、但实测连不上（4xx/超时）的源。\n'
            '没探过的源不动。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('就这样改'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final before = <BookSource, bool>{
        for (final s in [...toOn, ...toOff]) s: s.enabled,
      };
      for (final s in toOn) {
        s.enabled = true;
      }
      for (final s in toOff) {
        s.enabled = false;
      }
      try {
        await sources.persist();
      } catch (e) {
        // 写盘失败时把内存开关一起退回，并把错误告诉用户；否则界面停在
        // 旧状态（没 setState），重启后改动又凭空消失。
        for (final entry in before.entries) {
          entry.key.enabled = entry.value;
        }
        if (mounted) {
          setState(() {});
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('保存书源开关失败：$e')));
        }
        return;
      }
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已打开 ${toOn.length} 个、关掉 ${toOff.length} 个')),
      );
    } finally {
      _applyProbeBusy = false;
      if (mounted) setState(() {});
    }
  }

  Widget _row(List<BookSource> list, int i) {
    final s = list[i];
    final isCore = s.group == 'core';
    return Column(
      children: [
        if (i == 0 || list[i - 1].group != s.group)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
            child: Row(
              children: [
                Text(
                  _groupLabel(s.group),
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.4,
                    color: AppColors.inkFaint,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (!isCore) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: ShapeDecoration(
                              color: AppColors.surfaceAlt,
                              shape: Ios27Radii.shape(Ios27Radii.xs),
                            ),
                            child: Text(
                              '实验',
                              style: TextStyle(
                                fontSize: 9.5,
                                color: AppColors.inkFaint,
                              ),
                            ),
                          ),
                        ],
                        if (s.canLogin) ...[
                          const SizedBox(width: 6),
                          // 可登录的源随时能点进去录账号：needsLogin 的源默认已开启，
                          // 用户没机会靠拨开关触发登录；optionalLogin 的源（菠萝包）
                          // 不登录也能用，但这个入口是「读已购付费章」的唯一入口。
                          GestureDetector(
                            onTap: () async {
                              // 菠萝包走 App 接口：手机号 + 密码直接换会话，
                              // 不开 WebView（网页登录要过腾讯滑块，而且网页端
                              // 对付费章只返回一张「请订阅」的提示图）。
                              final Widget page = s.goSite == 'sfacg'
                                  ? const SfLoginPage()
                                  : s.goSite == 'ciweimao'
                                  ? const CwmLoginPage()
                                  : SourceLoginPage(src: s);
                              await Navigator.of(
                                context,
                              ).push(MaterialPageRoute(builder: (_) => page));
                              if (mounted) setState(() {});
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: ShapeDecoration(
                                color: _goSiteLoggedIn(s)
                                    ? AppColors.accent.withValues(alpha: 0.16)
                                    : AppColors.surfaceAlt,
                                shape: Ios27Radii.shape(Ios27Radii.xs),
                              ),
                              child: Builder(
                                builder: (_) {
                                  final loggedIn = _goSiteLoggedIn(s);
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        loggedIn
                                            ? IosIcons.check_circle_rounded
                                            : IosIcons.person_outline_rounded,
                                        size: 11,
                                        color: loggedIn
                                            ? AppColors.accent
                                            : AppColors.inkFaint,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        loggedIn ? '已登录' : '登录',
                                        style: TextStyle(
                                          fontSize: 9.5,
                                          color: loggedIn
                                              ? AppColors.accent
                                              : AppColors.inkFaint,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    _hostRow(s),
                    if (s.comment.isNotEmpty) ...[
                      SizedBox(height: 4),
                      Text(
                        s.comment,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.4,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              GlassToggle(
                value: s.enabled,
                onChanged: (v) async {
                  // 需要登录的源：先让用户在站内网页里登录，成功后才允许打开，
                  // 否则用户一开就是满屏「请登录」，还会以为源坏了。
                  if (v && s.needsLogin) {
                    final ok = await ensureSourceLogin(context, s);
                    if (!ok) return;
                  }
                  if (!mounted) return;
                  setState(() => s.enabled = v);
                  await sources.persist();
                },
              ),
            ],
          ),
        ),
        const Padding(padding: EdgeInsets.only(left: 20), child: Divider()),
      ],
    );
  }

  /// 域名行：有镜像的源显示成下拉，可手动选主域名或任一备用域名。
  /// 没有镜像的源保持原来的纯文本，不给用户多看一个没用的箭头。
  Widget _hostRow(BookSource s) {
    final style = TextStyle(fontSize: 11.5, color: AppColors.inkFaint);
    final badge = _probeBadge(s);
    if (!s.hasMirrors) {
      return Row(
        children: [
          if (badge != null) ...[badge, const SizedBox(width: 5)],
          Expanded(
            child: Text(
              s.host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        if (badge != null) ...[badge, const SizedBox(width: 5)],
        Expanded(
          child: Text(
            _hostLabel(s.effectiveUrl),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        const SizedBox(width: 4),
        DropdownButton<String>(
          value: s.effectiveUrl,
          isDense: true,
          underline: const SizedBox.shrink(),
          // 不传 style 会吃 Material 默认的 16-20 号黑字：镜像源那一行的域名
          // 比书名还大、还压在昵称中间。跟着行内的 11.5 号灰字走。
          style: style,
          dropdownColor: AppColors.surface,
          icon: Icon(
            IosIcons.expand_more_rounded,
            size: 14,
            color: AppColors.inkFaint,
          ),
          items: [
            for (final h in s.hostOptions)
              DropdownMenuItem<String>(value: h, child: Text(_hostLabel(h))),
          ],
          onChanged: (v) async {
            if (v == null) return;
            await sources.setMirror(s, v);
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }

  /// 实测探活徽标：`141ms` / `慢 3.2s` / `不通`。
  ///
  /// 数据来自 `assets/source_ranks.json`（`tool/_rank_sources.dart` 逐条真连）。
  /// 没探过的源不显示 —— 徽标只在有实测证据时出现，不猜。
  /// 用户要的是「哪些站真能用」，这个徽标就是那句排序结论的最小可见形态。
  Widget? _probeBadge(BookSource s) {
    final rank = sources.rankOf(s.url);
    if (rank == SourceRepo.kRankUnknown) return null;
    final ms = sources.probeMsOf(s.url);
    final (String text, Color color) = switch (rank) {
      0 => (
        ms > 0 && ms >= 1000 ? '${(ms / 1000).toStringAsFixed(1)}s' : '${ms}ms',
        AppColors.success,
      ),
      1 => (ms > 0 ? '备选 ${ms}ms' : '备选', AppColors.inkFaint),
      3 => ('不通', AppColors.warning),
      _ => ('连不上', AppColors.danger),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.12),
        shape: Ios27Radii.shape(Ios27Radii.xs),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 9.5, height: 1.3, color: color),
      ),
    );
  }

  /// 下拉项与行内都显示简洁域名（含路径前缀时只取 host）。
  String _hostLabel(String url) {
    final u = Uri.tryParse(url);
    return u?.host ?? url;
  }

  String _groupLabel(String g) {
    switch (g) {
      case 'core':
        return '实测可用';
      case 'no-search':
        return '无搜索功能';
      case 'rate-limit':
        return '限流严重';
      case 'cloudflare':
        return 'Cloudflare 拦截';
      case 'proxy':
        return '需要代理';
      case '小说·导入':
        return '小说源 · 批量导入';
      case '漫画·导入':
        return '漫画源 · 批量导入';
      default:
        return g;
    }
  }
}
