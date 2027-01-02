import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassThemeData, LiquidGlassWidgets;

import 'dart:async';

import 'core/recent_deletes.dart';
import 'ui/recent_deletes_page.dart';
import 'dart:io';

import 'assistant/config/profile_store.dart';
import 'assistant/config/ui_prefs.dart';
import 'assistant/core/session_store.dart';
import 'assistant/core/task_recovery.dart';
import 'assistant/search/index_warmer.dart';
import 'assistant/search/zlib_account.dart';
import 'assistant/tools/tool_patch.dart' show ToolPatchBook;
import 'core/bus.dart';
import 'core/error_log.dart';
import 'core/haptics.dart';
import 'core/ios27.dart';
import 'core/native.dart';
import 'core/tts.dart';
import 'core/theme.dart';
import 'data/app_state.dart';
import 'data/content_cleaner.dart';
import 'data/cover_store.dart';
import 'data/cover_warm.dart';
import 'data/fanqie_client.dart';
import 'data/offline.dart';
import 'data/qimao_client.dart';
import 'data/go_web_channel.dart';
import 'data/rule_eval.dart';
import 'data/ciweimao_api.dart';
import 'data/jm_api.dart';
import 'data/renren_api.dart';
import 'data/reading_stats.dart';
import 'data/reading_cache_cleaner.dart';
import 'data/app_history.dart';
import 'data/book_collections.dart';
import 'data/renren_store.dart';
import 'data/sf_app_api.dart';
import 'data/source_cookies.dart';
import 'data/source_repo.dart';
import 'manga/manga_repository.dart';
import 'manga/upscale_prefs.dart';
import 'recommend/explore_feed.dart';
import 'recommend/explore_loader.dart';
import 'recommend/recommend_repo.dart';
import 'shelf/shelf_sync.dart';
import 'ui/cover_scroll_guard.dart';
import 'ui/listen_floating.dart';
import 'ui/search_disclaimer.dart';
import 'ui/glass/glass_surface.dart';
import 'ui/ios27/system_bar_strip.dart';
import 'ui/shell.dart';
import 'wenku/wenku_bridge.dart';
import 'wenku/wenku_repository.dart';
import 'wenku/wenku_session.dart';

late final AppState app;
late final SourceRepo sources;

/// 离线下载中心（批量下载正文 / 批量合成音频 / 导出分享）
late final OfflineCenter offline;
late final TtsService tts;

/// 轻小说文库（wenku8）会话与抓取
late final WenkuRepository wenku;

/// 漫画图源（独立于小说书源体系）
late final MangaRepository manga;

/// 番茄搜索/详情/目录仓库；番茄书城数据层复用其多类型搜索网关。
late final FanqieRepository fanqieRepo;

/// 七猫搜索/详情/目录仓库；七猫书城数据层复用其多页搜索入口。
late final QimaoRepository qimaoRepo;

/// 推荐（3 天一轮，番茄新书榜 + 腾讯 / 快看 / 包子）
late final RecommendRepository recommend;

/// 探索页的分类聚合源（按分类把多家书源的书混排，12 小时一轮）
late final ExploreFeed exploreFeed;

/// 启动期被兜底吞掉的错误。写一份到 files/startup-errors.log，
/// 白屏 / 某功能失效时能查到根因，而不是只看到一片白。
/// 成人源总开关的联动版本号：设置页 / 图源管理 / 探索页共用。
///
/// 书源侧（sources）与漫画图源侧（manga）各有一份 adultUnlocked，
/// 统一由 [setAdultGateUnlocked] 同时切换，并在这里 +1 让探索页刷新 🔞 入口。
final ValueNotifier<int> adultGateRevision = ValueNotifier<int>(0);

/// 同时开关成人书源与成人漫画图源（两套持久化各写各的）。
Future<void> setAdultGateUnlocked(bool on) async {
  final prevSources = sources.adultUnlocked;
  final prevManga = manga.adultUnlocked;
  if (prevSources == on && prevManga == on) return;
  await sources.setAdultUnlocked(on);
  try {
    await manga.setAdultUnlocked(on);
  } catch (_) {
    // 两边各写各的盘：漫画侧写失败时把书源侧退回原值，
    // 避免出现「书源开了、漫画没开」的半开状态。
    if (prevSources != on) {
      try {
        await sources.setAdultUnlocked(prevSources);
      } catch (_) {}
    }
    rethrow;
  }
  // 禁漫只在成人开关开启后初始化（读凭据 + 刷新图床）；关闭时清掉内存态并保持静默。
  JmApi.instance.setGateEnabled(on);
  if (on) {
    try {
      await JmApi.instance.ensureInited();
    } catch (_) {}
  }
  adultGateRevision.value++;
}

final List<String> startupErrors = <String>[];

/// 逐项执行初始化：单项失败不阻塞其余项，更不让 runApp 跑不到（白屏）。
///
/// 【v1.26.2】覆盖安装后偶发白屏：Future.wait 里任何一项（含 AI 档案 /
/// 会话持久化读到旧数据）抛异常，main() 直接中断 → runApp 没执行 → 白屏。
/// 这里把每一项的异常吞掉并记录，主界面照常出来，坏掉的那项退化成默认值。
Future<void> _initStep(String label, Future<void> Function() fn) async {
  try {
    await fn();
  } catch (e, st) {
    final msg = '$label: $e\n${st.toString().split('\n').take(3).join('\n')}';
    startupErrors.add(msg);
    // ignore: avoid_print
    print('[startup] $msg');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 【v1.26.73】运行时错误环形日志：把未捕获异常收进内存 + 落盘，AI 通过
  // `app_diagnostics` 工具就能读到「最近到底哪里炸了」，帮用户定位 bug。
  // 钩子必须先于任何业务代码挂上，才能捕到启动期的异步错误。
  ErrorLog.instance.installGlobalHandlers();

  // 【v1.26.5】透明状态栏要求内容铺到系统栏底下。
  // Android 15（API 35，targetSdk 36 时）系统强制 edge-to-edge，这里再申明
  // 一次是无害的；但 API 35 **以下**默认不铺，`statusBarColor: transparent`
  // 会变成「栏位上方露一条系统默认灰」——所以低版本要显式打开 edge-to-edge。
  // 打开后页面内容贯穿整屏，顶部由 `PageChrome` 的模糊带 / 阅读页顶栏负责
  // 可读性，系统栏图标则按页面底色反相（见 `SystemBars`）。
  unawaited(
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
        .catchError((_) {}),
  );

  // 【v1.24.7】显式给全局 imageCache 设上限（对齐 Glide / cached_network_image
  // 这类成熟图片库都「有明确内存上限」的做法）。
  //
  // Flutter 默认 `maximumSize = 1000 张 / maximumSizeBytes = 100MB`。一本书架
  // 封面按显示宽度降采样解码后约 0.7~0.9MB（384×512×4），100MB 只装得下约
  // 120 张 —— 书多的书架滚一遍，前面解码好的就被挤掉，滑回来要重解。
  //
  // 这里把字节上限抬到 128MB（≈ 150 张书架封面，覆盖常见书架一整轮），张数
  // 上限保持 1000 不变（真正生效的是字节）。注意：这只是「多留住已解码的图」，
  // 并不能根治「同图不同实例 → key 对不上 → 重解」，后者靠 `CoverStore` 的
  // 稳定字节实例来保证（见 cover_store.dart 的 v1.24.7 说明）。
  PaintingBinding.instance.imageCache
    ..maximumSize = 1000
    ..maximumSizeBytes = 128 << 20;

  final dir = Directory(await Native.filesDir());
  if (!await dir.exists()) await dir.create(recursive: true);

  // 菠萝包正文恢复字典读 assets：这一层要留在 Flutter 侧，
  // sf_app_api 本身保持纯 Dart（tool/ 下的探针脚本要 import 它）。
  SfContentDictionary.loader = () =>
      rootBundle.loadString('assets/sfacg_content_dictionary.json');

  // 下面这些互不依赖（都只读写各自的配置文件 / 建各自的目录），
  // 串行 await 会让白屏时间累加，全部并发。
  sources = SourceRepo();
  app = AppState();
  final wenkuSession = WenkuSession();

  // 【v1.31.4】番茄 / 七猫 / 漫画 / 推荐四个仓库提前在这里 new 出来，
  // 只为让它们的 `init` 能并进下面这个 Future.wait。
  //
  // 原来它们是 `Future.wait` 之后**串行** await 的四个 `_initStep`
  // （fanqie 23ms + manga 1ms + recommend 2ms，实测），白丢 26ms 的启动时间。
  // 这四者的 init 只读各自的 JSON 文件（fanqie_profile.json / manga.json /
  // recommend.json，都不碰 sources），彼此无依赖，也没顺序要求：
  // 它们往 `sources` 里注册源的动作（registerBuiltin）全部放在 wait 之后。
  fanqieRepo = FanqieRepository(FanqieClient());
  manga = MangaRepository();
  recommend = RecommendRepository(
    mangaRepo: manga,
    // 探索页：随机挑多家书源 + 随机关键词，只要带封面的。不再钉死番茄榜单。
    loadNovels: () => exploreNovels(sources),
  );
  // 【v1.35.0】探索页改成「分类分区 + 多源聚合」，数据由 ExploreFeed 提供。
  // recommend 仍然保留（旧缓存 / 旧路径还在，assistant 也在读 recommend 订
  // 阅清单），但首屏不再拉它。
  exploreFeed = ExploreFeed(repo: sources, mangaRepo: manga);

  // 禁漫（JM）：只登记私有目录；未开启成人源时不读凭据、不刷新图床。
  JmApi.instance.attachRoot(dir);

  // 【v1.26.2】每项独立兜底：任何一项失败都不阻塞 runApp（白屏）。
  // 仍并发执行（ await Future.wait 包住各自的 _initStep ），保证启动速度不变。
  await Future.wait<void>([
    // 站内登录 Cookie 要在任何网络请求之前装好（书源/图源自动附带）
    _initStep('SourceCookies', () => SourceCookies.init(dir)),
    _initStep('errorLog', () => ErrorLog.instance.init(dir)),
    _initStep('sources', () => sources.init(dir)),
    _initStep('appState', () => app.init(dir)),
    _initStep('recentDeletes', () => RecentDeletes.instance.init(dir)),
    // 用户自定义的正文清洗规则（设置页 → AI 助手 → 正文清洗规则）。
    // 必须在任何正文解析之前读好：书源正文走 `ContentCleaner.matchesUser`，
    // 晚一步就是「第一本书按内置规则洗、第二本才吃到用户规则」。
    _initStep('cleanRules', () => ContentCleaner.loadPersisted(dir)),
    _initStep('searchDisclaimer', () => SearchDisclaimer.instance.init(dir)),
    // 封面字节的磁盘缓存（书架滚动不再每次冷启动都重下）
    _initStep(
      'coverStore',
      () => CoverStore.instance.init(Directory('${dir.path}/covers')),
    ),
    // 漫画「高清放大」开关（默认关）。落在 files/manga/upscale.json，
    // 与 ReaderSettings 分开存在，避免动 app_state 里那三处序列化。
    _initStep('mangaUpscalePrefs', () => mangaUpscalePrefs.load(dir)),
    _initStep('cache', () => app.prepareCache()),
    _initStep('imageCache', () => app.prepareImageCache()),
    _initStep('comicCache', () => app.prepareComicCache()),
    _initStep('localBooks', () => app.prepareLocalBooks()),
    // 文库会话（Cookie 落在 files/wenku 下，重启后保持登录）
    _initStep('wenkuSession', () => wenkuSession.init('${dir.path}/wenku')),
    // 菠萝包 App 会话：`POST /sessions` 换来的两个 Cookie 存在私有目录。
    _initStep('sfApp', () => SfApi.instance.init(dir)),
    // 刺猬猫 App 会话：登录后 VIP 章正文走这条接口（网页端只给拼图）。
    _initStep('cwm', () => CwmApi.instance.init(dir)),
    // 人人书库：did + devToken 落盘（重新注册会让旧令牌立刻失效，
    // 所以这两个值必须跨启动保持）。没有设备记录时首次请求会自动注册。
    _initStep('renren', () => RenrenApi.instance.init(dir)),
    // 人人书城（发现 / 榜单 / 分类 / 标签）：只读公开接口 + 落盘缓存，
    // 拉失败不影响阅读四链路，所以和 renren 设备初始化并进同一批。
    _initStep('renrenStore', () => RenrenStore.instance.init(dir)),
    // 阅读统计：按天记的本地时长（files/reading_stats.json），纯读本地文件。
    _initStep('readingStats', () => ReadingStats.instance.init(dir)),
    // 统一内容历史：小说 / 漫画 / 文献 / PDF / 听书共用一份可恢复记录。
    _initStep('appHistory', () => AppHistory.instance.init(dir)),
    _initStep('bookCollections', () => BookCollections.instance.init(dir)),
    // AI 助手：多档案接口配置 / 会话历史 / 界面偏好
    // 全部落在 files/assistant/ 下，删掉这个目录 = 彻底回退，不影响旧功能。
    _initStep('aiProfiles', () => ProfileStore.instance.load(dir)),
    // 【性能卡 C3】启动期只登记 / 创建会话目录、重置内存态，不读会话正文；
    // 正文在进入 AI 时由 SessionStore.ensureLoaded() 懒加载（首帧前少一次
    // 全量 list + readAsString）。
    _initStep('aiSessions', () => SessionStore.instance.prepare(dir)),
    _initStep('aiPrefs', () => AssistantPrefs.instance.load(dir)),
    // 上次没跑完的 AI 任务标记（重启后的恢复横幅用）；读的是小文件，很快。
    _initStep('aiRecovery', () => TaskRecovery.instance.load(dir)),
    // 【v1.26.88】工具的临时补丁（AI 改过的工具集）。必须在任何会话开跑之前读好，
    // 否则第一轮请求会按「默认工具集 + 空补丁」发出去 —— 用户刚改的东西失效一轮。
    _initStep('aiToolPatches', () => ToolPatchBook.instance.load(dir)),
    // Z-Library 账号（EAPI 凭证）：只有登录后「下载」才用得上，失败也不阻塞。
    _initStep('aiZlib', () => ZlibAccount.instance.load(dir)),
    // 下面四项原先写在 wait 之后串行 await，实测合计 26ms 的纯等待。
    // 全部只读各自配置文件，与 sources 无关，并进来即可，行为不变。
    _initStep('fanqie', () => fanqieRepo.init(dir)),
    _initStep('manga', () => manga.init(dir)),
    _initStep('recommend', () => recommend.init(dir)),
    // 只读缓存（12 小时一轮），联网在 runApp 之后的后台批次里做。
    _initStep('exploreFeed', () => exploreFeed.init(dir)),
  ]);

  // 旧「阅读足迹」按书名落盘；统一历史启动后一次性迁移，避免升级后记录清空。
  await _initStep(
    'appHistoryLegacy',
    () => AppHistory.instance.importLegacy(ReadingStats.instance, app.shelf),
  );

  // 【v1.26.95】字体开关在 runApp 之前套用：ThemeData 与所有语义字号
  // 都在首帧 build 时按这个值生成，晚一步就会「首帧内置字体、第二帧跳一下」。
  Ios27Type.systemFont = app.settings.systemFont;
  // 【v1.34】触感总开关同样要在 runApp 前套用：首帧的按压不能先震一下。
  AppHaptics.enabled = app.settings.hapticFeedback;

  // ---- 番茄小说 ----
  // 官方签名接口 + 网页回退；正文需要 registerkey + AES 解密，
  // 因此像漫画一样用钩子接管这四条链路，不塞进通用 HTML 规则引擎。
  // 实例在 wait 之前已 new 好、init 也已在 wait 里并发跑完，这里只做注册。
  sources.registerBuiltin(fanqieRepo.bookSource());
  SourceRepo.fanqieSearch = fanqieRepo.search;
  SourceRepo.fanqieBookInfo = fanqieRepo.bookInfo;
  SourceRepo.fanqieToc = fanqieRepo.toc;
  SourceRepo.fanqieContent = fanqieRepo.content;

  // ---- 七猫免费小说 ----
  // 同一个 App 公开接口：搜索/详情/目录带签名，正文 base64 + AES 解密。
  qimaoRepo = QimaoRepository(QimaoClient());
  sources.registerBuiltin(qimaoRepo.bookSource());
  SourceRepo.qimaoSearch = qimaoRepo.search;
  SourceRepo.qimaoBookInfo = qimaoRepo.bookInfo;
  SourceRepo.qimaoToc = qimaoRepo.toc;
  SourceRepo.qimaoContent = qimaoRepo.content;

  // ---- 人人书库 ----
  // 私有 REST 接口（X-Did / X-Dev-Token / HMAC 签名）。搜索/目录/正文
  // 由 GoSiteAdapters 按 `goSite == 'renren'` 分派到 RenrenApi，
  // 这里只把它挂进书源表，让它出现在「书源」页并参与默认搜索。
  sources.registerBuiltin(RenrenApi.instance.bookSource());

  // ---- 漫画图源 ----
  // 1) 注册一个虚拟书源，只为让 ComicPage 能拿到 sourceByUrl + Referer；
  // 2) 注入取图回调，虚拟章节地址全部走独立解析器。
  // manga 实例同理已 new + init 完，这里只注册。
  // 每个图源一个虚拟书源（Referer 各自独立），老书架里的漫画也能对上号
  manga.registerBuiltins(sources.registerBuiltin);
  SourceRepo.comicPageResolver = manga.pageUrlsByChapterUrl;
  SourceRepo.comicImageHeaders = manga.imageHeadersFor;
  // 反向：取图时要拿章节页规则里声明的 `@Header:`（防盗链 Referer）
  MangaRepository.ruleHeaderLookup = SourceRepo.ruleHeadersFor;

  // 两套成人开关在旧版本里各存各的：只要任意一边已确认开启，启动时同步到两边，
  // 避免「书源开了、漫画侧仍锁着 JM」导致推荐与搜索看不到解包图源。
  if (sources.adultUnlocked || manga.adultUnlocked) {
    await _initStep('adultGateSync', () async {
      await sources.setAdultUnlocked(true);
      await manga.setAdultUnlocked(true);
    });
  }
  // 成人开关已开启：此时才读回禁漫账号凭据并在后台刷新图床。
  JmApi.instance.setGateEnabled(sources.adultUnlocked);
  if (sources.adultUnlocked) {
    await _initStep('jm', () => JmApi.instance.ensureInited());
  }

  // ---- 推荐 ----
  // 只读缓存，不在这里联网；首帧先出页面，过期批次在后台换。
  // recommend 实例已在 wait 之前 new 好（它需要 manga 实例），init 也已并发跑完。
  wenku = WenkuRepository(wenkuSession);

  offline = OfflineCenter();

  // 书源里的 JS 规则要不要跑（设置页可关，排查某个源时有用）
  RuleEval.jsEnabled = app.settings.jsRulesEnabled;

  // 初始化朗读服务：它会注册成 Android 前台服务（MediaStyle 通知 + 锁屏控制）。
  //
  // 【v1.26.2】这里必须**保证 tts 一定被赋值**：`listen_floating` 在 widget 树里
  // 直接读 `tts`（`Listenable.merge([tts, ...])`），`late final` 一旦从未赋值，
  // 首次访问就抛 `LateInitializationError` —— 那本身就是一处白屏。
  // 因此恢复在 runApp 之前初始化，但整段包进 `_initStep`，并用 `createSafe()`
  // 保证失败时返回一个可用的降级实例（而不是让 main 中断 / 让 tts 留空）。
  tts = await TtsService.createSafe();
  await _initStep(
    'ttsRestore',
    () => tts.restore(
      rate: app.settings.ttsRate,
      pitch: app.settings.ttsPitch,
      voice: app.settings.ttsVoice,
      source: app.settings.ttsSource == 'system'
          ? SpeechSource.system
          : SpeechSource.edge,
      edgeVoice: app.settings.ttsEdgeVoice,
      langAdaptive: app.settings.ttsLangAdaptive,
    ),
  );

  // 书架封面预热改由书架自己按可见/近屏窗口触发（见 shelf_page），
  // 冷启动不再把全量书架 URL 一次性搬进内存。

  // 【v1.26.2】启动期被兜底吞掉的错误落盘：覆盖安装后若仍白屏 / 某功能失效，
  // 读 files/startup-errors.log 就能看到是哪一项初始化炸的，而不是只有一片白。
  if (startupErrors.isNotEmpty) {
    try {
      final log = File('${dir.path}/startup-errors.log');
      await log.writeAsString(
        '${DateTime.now().toIso8601String()}\n\n${startupErrors.join('\n\n')}\n',
      );
    } catch (_) {
      // 写日志失败本身不该影响启动。
    }
  }

  AppColors.setDark(_wantDark());
  GlassQuality.setAdvanced(app.settings.advancedGlass);
  _applySystemBars();

  RecentDeletes.instance.onDeleted = showUndo;
  runApp(const MoYueApp());

  // 未加入书架、只读过（历史里）的书，阅读结束 5 小时后自动清临时缓存。
  unawaited(
    Future<void>.delayed(const Duration(seconds: 8)).then((_) {
      ReadingCacheCleaner.start();
    }),
  );

  // 探索页的网络批次放后台，不占启动白屏；过期了自然换新。
  unawaited(exploreFeed.ensureFresh());

  // 【v1.26.19】夜间索引预热：23:00–07:00、App 在前台且 90 秒没人碰屏幕时，
  // 把上次没扫完的关键词接着补。放 runApp 之后，不占首帧，也不影响任何
  // 前台交互。
  unawaited(IndexWarmer.instance.start());

  // 书架封面预热：用户要求「打开应用就提前把封面图加载好，实在没有
  // 图片再用书名首字」。首帧出来后再起，先备前 60 本的字节，顺带回源
  // 补最多 8 本「地址已失效」的封面地址。只取字节不解码（解码档位归书架
  // 自己算），所以这一步不会抢首帧的 GPU。
  unawaited(
    Future<void>.delayed(const Duration(milliseconds: 900)).then((_) {
      CoverWarm.start();
    }),
  );

  // 书架更新检查：进应用先让首帧出来，4 秒后再悄悄比对每本书的最新章，
  // 有新章就在封面右上角挂「新」。只在后台跑，失败了下次启动再来。
  unawaited(
    Future<void>.delayed(const Duration(seconds: 4)).then((_) async {
      // 用 async + await：`then` 的回调返回 void，直接 return 一个 Future
      // 会被丢掉，runOnce 抛的异常就成了「无人处理的异步错误」。
      try {
        await ShelfSync.runOnce();
      } catch (_) {
        // 后台任务，失败下次启动再来。
      }
    }),
  );

  // 书源规则自动跟随上游：距上次同步超过 12 小时才联网。
  // 等首帧真正画出后再起：同步会拉起前台服务，启动很慢的设备若还没画完
  // 首帧，主线程来不及处理服务 Intent，Android 会在 5 秒后直接杀进程。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      Future<void>.delayed(const Duration(seconds: 2))
          .then((_) async {
            final r = await sources.syncSourcesIfDue();
            if (r == null || r.changed == 0) return;
            // 规则真的变了才让书架 / 搜索页重建一次（源列表已换过）
            app.saveSoon();
          })
          .catchError((Object _) {
            // 自动同步失败保持静默，不打断用户刚进入的页面。
          }),
    );
  });
}

bool _wantDark() {
  if (app.themeMode == 2) return true;
  if (app.themeMode == 1) return false;
  return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
      Brightness.dark;
}

void _applySystemBars() {
  // 【v1.26.5】顶部消息栏**透明**，只在模糊上叠文字图标：
  // 浅色页面 → 黑色文字图标；深色页面 → 白色文字图标。
  // 详见核心 `SystemBars`。阅读页会用自己的纸张底色覆盖（见 reader_page）。
  SystemBars.apply(SystemBars.forApp);
}

class MoYueApp extends StatefulWidget {
  const MoYueApp({super.key});

  @override
  State<MoYueApp> createState() => _MoYueAppState();
}

class _MoYueAppState extends State<MoYueApp> with WidgetsBindingObserver {
  /// 上一帧 build 时用的字族模式。设置页切了字体就靠它发现「该重建了」。
  bool _fontSys = Ios27Type.systemFont;

  @override
  void initState() {
    super.initState();
    app.addListener(_sync);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    app.removeListener(_sync);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // 【v1.24.6：不再有 didChangeAppLifecycleState 里的玻璃降级】
  // 1.24.1 曾在切后台 / 最近任务时把玻璃降级成纯色，怕系统缩略图每帧重跑
  // BackdropFilter + 折射 shader。用户实测后明确要求：退到后台（含 Dock 栏）
  // 的模糊也要保留，观感优先。这里整段删除，模糊在任何生命周期状态下都在。

  @override
  void didChangePlatformBrightness() {
    // 系统亮度变化时必须把静态色板和 ThemeData 一起重建；
    // _wantDark() 内部已尊重用户显式的浅/深设置，所以这里无条件同步。
    // 否则 force-dark 会把 Flutter 绘制层反色，而 AppColors 还停在旧色板，
    // 出现「页面变深、底部栏仍浅」的割裂。
    _sync();
  }

  void _sync() {
    // 【v1.26.95】字体开关变了：theme / TextTheme 都是在 build 里算的，
    // 只 bump 信号不会重建 MaterialApp，必须在这里 setState 一次。
    if (_fontSys != Ios27Type.systemFont) {
      _fontSys = Ios27Type.systemFont;
      themeSignal.bump();
      if (mounted) setState(() {});
      return;
    }
    final dark = _wantDark();
    if (dark == AppColors.isDark) {
      // 值没变也要推一次信号：`themeSignal` 还负责让玻璃 / 已压栈页面
      // 作废上一套主题的缓存，光看颜色是否相同会漏掉这些。
      themeSignal.bump();
      return;
    }
    AppColors.setDark(dark);
    themeSignal.bump();
    _applySystemBars();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 首帧补一次同步，保证「跟随系统」正确
    final want = _wantDark();
    if (want != AppColors.isDark) {
      AppColors.setDark(want);
      themeSignal.bump();
      WidgetsBinding.instance.addPostFrameCallback((_) => _applySystemBars());
    }

    return ThemeScope(
      signal: themeSignal,
      // MaterialApp 必须包在 ThemeScope **里面**：navigator 与所有 route
      // 都在 MaterialApp 之下，这样 push 出来的页面也能拿到依赖点。
      child: LiquidGlassWidgets.wrap(
        theme: const GlassThemeData.ios27(),
        adaptiveQuality: true,
        brightnessResolver: Theme.maybeBrightnessOf,
        child: MaterialApp(
          title: '耄耋阅读',
          debugShowCheckedModeBanner: false,
          // 【v1.30.1】长按选字的系统菜单本地化。
          // 之前完全没配 localizationsDelegates，Material 的文本选择菜单
          // （Copy / Select all / Share / Look up …）会退回英文默认语言。
          // 用户反馈「长按文字选择的时候，出来选项是英文」就是这个。
          //
          // 为什么不跟系统语言、而是**钉死中文**：
          //   · 应用是全中文界面，菜单突然按用户的英文系统语言变成英文，
          //     反而割裂；
          //   · 只挂 zh 一套，`supportedLocales` 也就一条，省得 flotter
          //     因为「系统是 en 但没有 en 资源」回退成英文。
          // 需要多语言时把 MaterialLocalizations 的 delegate 列表扩成多语言
          // 并把 localeResolutionCallback 一起补上即可。
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.build(),
          // 系统滚动手感：自然减速 + 边缘回弹，去掉安卓发光水波
          scrollBehavior: const Ios27ScrollBehavior(),
          // 亮/暗切换柔和过渡，避免亮度硬跳（apple-design skill §14）
          themeAnimationDuration: Ios27Motion.theme,
          themeAnimationCurve: Ios27Motion.standard,
          navigatorKey: rootNavKey,
          scaffoldMessengerKey: rootMessengerKey,
          // 【v1.28.1】未知路由兜底：外部推来的路由名（通知点开、其他 App
          // 的深度链接、系统「恢复上次页面」）如果没注册，Flutter 会走
          // `_WidgetsAppState._onUnknownRoute` —— 那里对空值做了 `!` 强解，
          // 结果是整进程闪退，用户只看到「点一下就退出来了」。
          //
          // 本项目所有页面都是直接 `Navigator.push(MaterialPageRoute(...))`，
          // 没有命名路由表；也就是说**任何**从平台侧推来的路由名都是未知的。
          // 这里统一回落：记一条诊断，然后把用户送回书架首屏，而不是崩掉。
          onUnknownRoute: (settings) {
            ErrorLog.instance.record(
              source: '路由',
              message: '收到未注册的路由名：${settings.name ?? '(空)'}，已回落到书架首页。',
            );
            return MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/'),
              builder: (_) => const ShellPage(),
            );
          },
          // 【v1.26.3】供阅读页感知「被别的页盖住 / 又回来」，切顶部条色。
          navigatorObservers: [appRouteObserver],
          home: Stack(
            children: const [
              ShellPage(),
              // 常驻透明 WebView：作为文库数据抓取的「浏览器通道」，绕过 Cloudflare
              WenkuBridgeWidget(),
              // go 源（菠萝包等）的浏览器通道：登录票据是 HttpOnly Cookie，
              // Dart 侧读不到，需要从已登录的 WebView 里发 fetch
              GoWebChannelWidget(),
            ],
          ),
          builder: (context, child) {
            // 系统亮度变化会重建 MediaQuery，在这里兜底同步静态色板：
            // 部分 ROM / AVD 的 uiMode 变化不走 didChangePlatformBrightness，
            // 只靠回调会出现「页面已换色板、直接读 AppColors 的组件还是旧的」。
            final systemDark =
                MediaQuery.platformBrightnessOf(context) == Brightness.dark;
            final wantDark = app.themeMode == 2
                ? true
                : app.themeMode == 1
                ? false
                : systemDark;
            if (wantDark != AppColors.isDark) {
              AppColors.setDark(wantDark);
              // 必须同步 bump：等到帧后再 bump，本帧里已经注册依赖的组件
              // 会先用旧色板 build 一遍，出现「一半新一半旧」的过渡帧。
              themeSignal.bump();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  _applySystemBars();
                  setState(() {});
                }
              });
            }
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                textScaler: mq.textScaler.clamp(
                  minScaleFactor: 1.0,
                  maxScaleFactor: 1.2,
                ),
              ),
              child: CoverScrollGuard(
                child: Stack(
                  children: [
                    child!,
                    // 听书悬浮小组件：覆盖在所有页面（含 push 出来的路由）之上
                    const ListenFloatingBar(),
                    // 【v1.26.5】状态栏同步器：**不画任何底色**，只按「当前页面
                    // 顶部实际底色」下发系统栏图标明暗（浅页黑图标 / 深页白图标）。
                    // v1.26.3 曾在这里自绘黑/白实心条兜底 edge-to-edge，用户否掉
                    // 了 —— 观感应是页面（含模糊带）一直铺到屏幕顶，只有字和图
                    // 标浮在上面。模糊带由各页自己提供（`PageChrome` / 阅读页顶栏）。
                    const SystemBarStrip(),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
