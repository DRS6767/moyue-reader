/// 全局状态：设置、书架、章节缓存、TXT 导出
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';
import '../core/clean_rule.dart';
import '../core/haptics.dart';
import '../core/native.dart';
import 'download_manifest.dart';
import '../lit/lit_models.dart';
import '../lit/lit_repo.dart';
import '../shelf/shelf_view.dart' show shelfWordWan;
import 'cache_revision.dart';
import 'cbz_stream_writer.dart';
import 'chapter_images.dart';
import 'cover_store.dart' show looksLikeImage;
import 'export_format.dart';
import 'file_kind.dart';
import 'importer.dart';
import 'models.dart';
import 'net.dart';
import 'undo_records.dart';
import 'zip_native.dart' as zn;

final RegExp _kBadFileNameRe = RegExp(r'[\\/:*?"<>|]');

/// 一批文献的描述。`syncLitShelf` 与外部批量导入共用。
typedef LitEntrySpec = ({String path, String title, String author, String ext});

/// 【v1.30.3 已废弃 · 保留仅为兼容旧测试】同名本地书去重判据。
///
/// 用户原话：「那个去重机制删掉，根本没有用，重复就重复了，AI 反而因为你那个
/// 入不了库」。实测就是这个后果：AI 扒完一本书走去重，把**刚扒好、还没等到
/// 入架**的那份删掉了，于是「说入库成功、书架上看不见」。
///
/// 现在**不再调用**它（`_dropLocalDuplicates` 已删）。函数留着是因为旧单测还在
/// 断言它的语义；新代码一律不要用。【重复就重复，用户自己删。】
bool isLocalDuplicate(Book b, String title, {String author = ''}) {
  // 只清本 App 自己解析生成的本地书（`local://<key>`，正文在 files/books/ 下）。
  // 远端源书（http://）与文献（lit://，用户拖进来的原件）永远不在这里删。
  if (!b.bookUrl.startsWith('local://')) return false;
  if (b.name != title) return false;
  final a = author.trim();
  return a.isEmpty || b.author == a;
}

class ReaderSettings {
  double fontSize;
  double lineHeight;
  int themeIndex; // 0 纸白 1 牛皮 2 夜间 3 纯黑

  /// 0 上下滚动 / 1 左右滑动 / 2 左右覆盖 / 3 左右翻页(无动画)
  int pageMode;

  /// 正文左右边距
  double marginX;

  /// 平板 / 折叠屏是否双页排版。
  ///
  /// null = 跟随设备（短边 ≥ 600dp 默认双页）；true / false = 用户手动选过。
  /// 手机端不显示这个入口，始终单页。
  bool? twoPage;

  /// 漫画阅读模式：0 条漫（纵向连续）/ 1 单页 / 2 双页
  int comicMode;

  /// 漫画从右往左翻（日漫习惯）
  bool comicRtl;

  /// 漫画单页/双页使用书本卷曲翻页（复用小说的 BookCurlView）
  bool comicCurl;

  /// ---- 朗读设置（持久化，重启后沿用）----
  double ttsRate = 1.0;
  double ttsPitch = 1.0;
  String? ttsVoice;

  /// 语音来源：'system' = 系统 TTS（默认，离线不卡）/ 'edge' = 在线合成
  String ttsSource = 'system';

  /// 在线语音音色（Edge Neural voice 的 ShortName）
  String ttsEdgeVoice = 'zh-CN-XiaoxiaoNeural';

  /// 中英（日韩）混排时自动切换对应语种的音色。
  ///
  /// 关掉后一律用用户手选的那一条：中文书里整段英文会读成「中文腔」，
  /// 但胜在音色统一、不会来回跳。
  bool ttsLangAdaptive = true;

  /// 每次自动换章后是否继续读（番茄式的「自动连播」）
  bool ttsAutoNext = true;

  /// 定时关闭分钟数，0 表示不定时
  int ttsSleepMinutes = 0;

  /// 阅读背景是否跟随外观的深色模式（选了纸白/牛皮时，深色外观下自动用夜间）
  bool readerFollowDark = true;

  /// 听完一章是否顺手把下一章的音频也合成好（切过去秒开）
  bool ttsPrefetchNext = true;

  /// 用户是否真的用过听书。
  ///
  /// 下载面板靠它决定「要不要提供『同时缓存朗读音频』这个选项」：
  /// 从来没听过书的人只需要正文 TXT，不该被一个默认打开的音频开关
  /// 拖着多下几百兆。
  bool ttsEnabled = false;

  /// 是否执行书源里的 JS 规则（`@js:` / `<js>` / `{{表达式}}`）。
  ///
  /// 关掉后这些规则按「不支持」回落，只留纯 CSS / JSONPath 的源能用——
  /// 排查某个源时可以先关掉确认是不是 JS 在捣乱。
  bool jsRulesEnabled = true;

  /// 是否开启完整液态玻璃（折射 + 色散 + 轮廓高光）。
  ///
  /// 默认关：只留一层低 sigma 模糊，省电、低端机也不掉帧；
  /// 想要 Glasmio 同款实时折射，再在「我的 → 外观」里打开。
  bool advancedGlass = false;

  /// 正文字形：true = 显示繁体，false = 显示简体（v1.26.41）。
  ///
  /// 只影响「读」：缓存里的原文不动，转换在排版 / 朗读前做一遍。
  /// **默认简体**——繁体书（台版轻小说 / 文库）进来直接显示简体，
  /// 不用用户先去找开关。要读原字形才打开这个开关，那时简体书转繁。
  /// 方向判定见 `core/text_variant.dart`。
  bool traditional = false;

  /// 音量键是否用来翻页（v1.26.37）。
  ///
  /// 默认关 —— 打开就得接管音量键，用户按音量不再是调音量。
  /// 这是「进去了才知道改了系统行为」的典型，所以要显式让用户勾。
  /// 小说与漫画共用同一个开关：两边都是「翻一页」的语义，分两个开关
  /// 只会让设置页多一行没人看得懂的选项。
  bool volumeKeyPaging = false;

  /// PDF 是否双页排布（v1.26.49）。
  ///
  /// 默认单页。手机竖屏两页并排每页只有半个屏宽，字看不清；横过来看论文
  /// 或平板看文献时才该摊开。这个开关由 PDF 顶栏的按钮改，跟正文字号之类
  /// 的排版设置无关，落盘后下次打开同一份 PDF 仍是上次的样子。
  bool pdfSpread = false;

  /// 是否改用系统字体（v1.26.95）。
  ///
  /// 默认 false = 用包里的 HarmonyOS Sans SC（排版阶梯按它调的字距行距）。
  /// 打开后 TextStyle 不再指定字族，交给系统：Android 是 Noto Sans CJK /
  /// 厂商字体，iOS 是 PingFang SC。关掉立刻切回内置字体，不需要重启。
  /// 真正生效在 `core/ios27.dart` 的 `Ios27Type.systemFont`。
  bool systemFont = false;

  /// 触感反馈总开关（v1.34）：dock 栏与主要按钮的轻 / 中 / 重分级振动。
  ///
  /// 默认开。关掉后 `AppHaptics` 全部静默（按压视觉反馈仍保留）；
  /// 启动时同步到 `AppHaptics.enabled`，`updateSettings` 里即时写回。
  bool hapticFeedback = true;

  /// 正文清洗规则（v1.26.46）：用户自己写的「正则 → 替换」。
  ///
  /// 内置的剃广告规则是按「短行 + 站名词」猜的，追不上每个站的花样。这里让
  /// 用户自己补：一条规则配好，抓书和书源两条路都生效（见
  /// `core/clean_rule.dart` 的全局表）。
  List<CleanRule> cleanRules = [];

  /// 关掉的 TXT 目录规则 id（v1.26.90）。
  ///
  /// 存「关掉」的而不是「打开」的：默认只关 `bare_number` 一条，这样将来
  /// 版本新增内置规则时，老用户的配置不会把新规则挡在外面。
  /// 规则表见 `data/txt_toc.dart` 的 `TxtTocRules.builtin`。
  List<String> txtTocDisabled = ['bare_number'];

  ReaderSettings({
    this.fontSize = 18,
    this.lineHeight = 1.75,
    this.themeIndex = 0,
    this.pageMode = 1,
    this.marginX = 22,
    this.twoPage,
    this.comicMode = 0,
    this.comicRtl = false,
    this.comicCurl = false,
    this.ttsRate = 1.0,
    this.ttsPitch = 1.0,
    this.ttsVoice,
    this.ttsSource = 'system',
    this.ttsEdgeVoice = 'zh-CN-XiaoxiaoNeural',
    this.ttsLangAdaptive = true,
    this.ttsAutoNext = true,
    this.ttsSleepMinutes = 0,
    this.readerFollowDark = true,
    this.ttsPrefetchNext = true,
    this.ttsEnabled = false,
    this.jsRulesEnabled = true,
    this.advancedGlass = false,
    this.volumeKeyPaging = false,
    this.traditional = false,
    this.pdfSpread = false,
    this.systemFont = false,
    this.hapticFeedback = true,
    this.cleanRules = const [],
    this.txtTocDisabled = const ['bare_number'],
  });

  /// 设置结构版本。老版本没有这个字段，加载时做一次性迁移（见 fromJson）。
  static const int currentVersion = 2;

  /// 【v1.26.95】按字段覆盖。
  ///
  /// 以前每个「改一项」的调用方都要手抄一份完整的 `ReaderSettings(...)`，
  /// 漏一个字段就把那项设置重置成默认值 —— 这个坑已经踩过三次
  /// （改字号清空语音设置、改字号清空清洗规则）。以后新增字段只改这里。
  ReaderSettings copyWith({
    double? fontSize,
    double? lineHeight,
    int? themeIndex,
    int? pageMode,
    double? marginX,
    bool? twoPage,
    int? comicMode,
    bool? comicRtl,
    bool? comicCurl,
    double? ttsRate,
    double? ttsPitch,
    String? ttsVoice,
    String? ttsSource,
    String? ttsEdgeVoice,
    bool? ttsLangAdaptive,
    bool? ttsAutoNext,
    int? ttsSleepMinutes,
    bool? readerFollowDark,
    bool? ttsPrefetchNext,
    bool? ttsEnabled,
    bool? jsRulesEnabled,
    bool? advancedGlass,
    bool? volumeKeyPaging,
    bool? traditional,
    bool? pdfSpread,
    bool? systemFont,
    bool? hapticFeedback,
    List<CleanRule>? cleanRules,
    List<String>? txtTocDisabled,
  }) => ReaderSettings(
    fontSize: fontSize ?? this.fontSize,
    lineHeight: lineHeight ?? this.lineHeight,
    themeIndex: themeIndex ?? this.themeIndex,
    pageMode: pageMode ?? this.pageMode,
    marginX: marginX ?? this.marginX,
    twoPage: twoPage ?? this.twoPage,
    comicMode: comicMode ?? this.comicMode,
    comicRtl: comicRtl ?? this.comicRtl,
    comicCurl: comicCurl ?? this.comicCurl,
    ttsRate: ttsRate ?? this.ttsRate,
    ttsPitch: ttsPitch ?? this.ttsPitch,
    ttsVoice: ttsVoice ?? this.ttsVoice,
    ttsSource: ttsSource ?? this.ttsSource,
    ttsEdgeVoice: ttsEdgeVoice ?? this.ttsEdgeVoice,
    ttsLangAdaptive: ttsLangAdaptive ?? this.ttsLangAdaptive,
    ttsAutoNext: ttsAutoNext ?? this.ttsAutoNext,
    ttsSleepMinutes: ttsSleepMinutes ?? this.ttsSleepMinutes,
    readerFollowDark: readerFollowDark ?? this.readerFollowDark,
    ttsPrefetchNext: ttsPrefetchNext ?? this.ttsPrefetchNext,
    ttsEnabled: ttsEnabled ?? this.ttsEnabled,
    jsRulesEnabled: jsRulesEnabled ?? this.jsRulesEnabled,
    advancedGlass: advancedGlass ?? this.advancedGlass,
    volumeKeyPaging: volumeKeyPaging ?? this.volumeKeyPaging,
    traditional: traditional ?? this.traditional,
    pdfSpread: pdfSpread ?? this.pdfSpread,
    systemFont: systemFont ?? this.systemFont,
    hapticFeedback: hapticFeedback ?? this.hapticFeedback,
    cleanRules: cleanRules ?? this.cleanRules,
    txtTocDisabled: txtTocDisabled ?? this.txtTocDisabled,
  );

  Map<String, dynamic> toJson() => {
    'settingsVersion': currentVersion,
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'themeIndex': themeIndex,
    'pageMode': pageMode,
    'marginX': marginX,
    'twoPage': twoPage,
    'comicMode': comicMode,
    'comicRtl': comicRtl,
    'comicCurl': comicCurl,
    'ttsRate': ttsRate,
    'ttsPitch': ttsPitch,
    'ttsVoice': ttsVoice,
    'ttsSource': ttsSource,
    'ttsEdgeVoice': ttsEdgeVoice,
    'ttsLangAdaptive': ttsLangAdaptive,
    'ttsAutoNext': ttsAutoNext,
    'ttsSleepMinutes': ttsSleepMinutes,
    'readerFollowDark': readerFollowDark,
    'ttsPrefetchNext': ttsPrefetchNext,
    'ttsEnabled': ttsEnabled,
    'jsRulesEnabled': jsRulesEnabled,
    'advancedGlass': advancedGlass,
    'volumeKeyPaging': volumeKeyPaging,
    'traditional': traditional,
    'pdfSpread': pdfSpread,
    'systemFont': systemFont,
    'hapticFeedback': hapticFeedback,
    'cleanRules': [for (final r in cleanRules) r.toJson()],
    'txtTocDisabled': txtTocDisabled,
  };

  factory ReaderSettings.fromJson(Map<String, dynamic> j) {
    // v2 起默认「系统语音 + 左右翻页」。老配置里的 'edge' / 0 是
    // 上一版的硬编码默认值，用户大概率没动过，所以遇到老配置就换到新默认；
    // 迁移后写回 settingsVersion，之后用户再怎么选都原样保留。
    final legacy = (j['settingsVersion'] as int? ?? 0) < 2;
    final pageMode = j['pageMode'] as int? ?? 1;
    final ttsSource = j['ttsSource'] as String? ?? 'system';
    return ReaderSettings(
      fontSize: (j['fontSize'] as num?)?.toDouble() ?? 18,
      lineHeight: (j['lineHeight'] as num?)?.toDouble() ?? 1.75,
      themeIndex: j['themeIndex'] as int? ?? 0,
      pageMode: legacy && pageMode == 0 ? 1 : pageMode,
      marginX: (j['marginX'] as num?)?.toDouble() ?? 22,
      twoPage: j['twoPage'] as bool?,
      comicMode: j['comicMode'] as int? ?? 0,
      comicRtl: j['comicRtl'] as bool? ?? false,
      comicCurl: j['comicCurl'] as bool? ?? false,
      ttsRate: (j['ttsRate'] as num?)?.toDouble() ?? 1.0,
      ttsPitch: (j['ttsPitch'] as num?)?.toDouble() ?? 1.0,
      ttsVoice: j['ttsVoice'] as String?,
      ttsSource: legacy && ttsSource == 'edge' ? 'system' : ttsSource,
      ttsEdgeVoice: j['ttsEdgeVoice'] as String? ?? 'zh-CN-XiaoxiaoNeural',
      ttsLangAdaptive: j['ttsLangAdaptive'] as bool? ?? true,
      ttsAutoNext: j['ttsAutoNext'] as bool? ?? true,
      ttsSleepMinutes: j['ttsSleepMinutes'] as int? ?? 0,
      readerFollowDark: j['readerFollowDark'] as bool? ?? true,
      ttsPrefetchNext: j['ttsPrefetchNext'] as bool? ?? true,
      ttsEnabled: j['ttsEnabled'] as bool? ?? false,
      jsRulesEnabled: j['jsRulesEnabled'] as bool? ?? true,
      advancedGlass: j['advancedGlass'] as bool? ?? false,
      volumeKeyPaging: j['volumeKeyPaging'] as bool? ?? false,
      traditional: j['traditional'] as bool? ?? false,
      pdfSpread: j['pdfSpread'] as bool? ?? false,
      systemFont: j['systemFont'] as bool? ?? false,
      hapticFeedback: j['hapticFeedback'] as bool? ?? true,
      cleanRules: [
        for (final e in (j['cleanRules'] as List? ?? const []))
          if (e is Map) CleanRule.fromJson(Map<String, dynamic>.from(e)),
      ],
      txtTocDisabled: [
        for (final e in (j['txtTocDisabled'] as List? ?? const ['bare_number']))
          if (e is String) e,
      ],
    );
  }
}

class AppState extends ChangeNotifier {
  final List<ShelfItem> shelf = [];

  // ---------- 最近删除（撤销） ----------
  //
  // 每次可撤销的删除都在这里留一条完整快照（书架条目 / 书签 / 划线 / 搜索历史），
  // 随 state.json 一起落盘：SnackBar 那几秒过去、换了页面、甚至杀进程重开之后，
  // 仍然可以从书架页的「最近删除」里恢复。只存恢复所需的内容，不存任何缓存。
  final List<UndoRecord> _recentDeletes = <UndoRecord>[];
  List<UndoRecord> get recentDeletes =>
      List<UndoRecord>.unmodifiable(_recentDeletes);
  int _undoSeq = 0;

  /// 最近一条可撤销的删除（没有就是 null）。
  UndoRecord? get lastDelete =>
      _recentDeletes.isEmpty ? null : _recentDeletes.first;

  UndoRecord _recordDelete(
    UndoKind kind,
    String label,
    List<Map<String, dynamic>> items,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rec = UndoRecord(
      id: '$now-${kind.name}-${_undoSeq++}',
      kind: kind,
      label: label,
      at: now,
      items: items,
    );
    _recentDeletes.insert(0, rec);
    _pruneRecentDeletes(now);
    return rec;
  }

  void _pruneRecentDeletes(int now) {
    _recentDeletes.removeWhere((r) => now - r.at > UndoPolicy.ttlMs);
    if (_recentDeletes.length > UndoPolicy.maxItems) {
      _recentDeletes.removeRange(UndoPolicy.maxItems, _recentDeletes.length);
    }
  }

  // 书架 ID 和磁盘缓存键是两套命名空间。只有下载管理才需要算哈希。
  Map<String, ShelfItem>? _keyIndex;
  Map<String, ShelfItem>? _byIdIndex;

  void _invalidateShelfIndex() {
    _keyIndex = _byIdIndex = null;
  }

  Map<String, ShelfItem> _indexShelf(String Function(ShelfItem) key) {
    final index = <String, ShelfItem>{};
    for (final item in shelf) {
      index[key(item)] ??= item; // 旧数据重复时保留第一本。
    }
    return index;
  }

  ShelfItem? shelfItemForId(String id) =>
      (_byIdIndex ??= _indexShelf((it) => it.book.id))[id];

  int _positionOf(String id) => shelf.indexWhere((e) => e.book.id == id);

  /// 搜索历史，最近的在前。
  ///
  /// 【v1.26.35】只留给「找书」页用。漫画书城 / 轻小说文库 / 找书三处
  /// 各自独立（见 [historyOf]），互不串味：在书城搜过的漫画名不该出现在
  /// 「找书」的历史里，那会让「找书」的空态混进一批小说源里没有的词。
  final List<String> history = [];

  /// 各页独立的搜索历史（v1.26.35）。
  ///
  /// key = 范围名（`novel` / `comic` / `wenku`），value = 最近的在前、上限 20。
  /// 旧版本只有一份 `history`，加载时统一并进 `novel` 那一栏 —— 用户原来的
  /// 历史不会凭空消失，只是归到「找书」名下（它本来就是那里产生的）。
  final Map<String, List<String>> searchHistoryByScope =
      <String, List<String>>{};

  /// 取某个范围的搜索历史（永远非 null；没有就返回空表并登记）。
  List<String> historyOf(String scope) =>
      searchHistoryByScope.putIfAbsent(scope, () => <String>[]);

  // 原列表保留落盘和展示顺序。索引只在阅读器首次查询时建立，
  // 写入时只丢弃对应的索引，阅读进度和设置更新都不影响它们。
  final _bookmarks = <Bookmark>[];
  final _underlines = <UnderlineMark>[];
  late final List<Bookmark> bookmarks = UnmodifiableListView(_bookmarks);
  late final List<UnderlineMark> underlines = UnmodifiableListView(_underlines);
  Map<String, List<Bookmark>>? _bookmarksByBook;
  Map<(String, int), List<UnderlineMark>>? _marksByChapter;

  List<Bookmark> _bookmarksFor(String bookId) {
    final index = _bookmarksByBook ??= _groupMarks(_bookmarks, (b) => b.bookId);
    return index[bookId] ?? const [];
  }

  List<UnderlineMark> _marksFor(String bookId, int chapter) {
    final index = _marksByChapter ??= _groupMarks(
      _underlines,
      (m) => (m.bookId, m.chapterIndex),
    );
    return index[(bookId, chapter)] ?? const [];
  }

  static Map<K, List<V>> _groupMarks<K, V>(List<V> entries, K Function(V) key) {
    final result = <K, List<V>>{};
    for (final entry in entries) {
      (result[key(entry)] ??= <V>[]).add(entry);
    }
    return result;
  }

  ReaderSettings settings = ReaderSettings();

  /// 全局外观：0 跟随系统 / 1 浅色 / 2 深色
  int themeMode = 0;

  /// 书架排序方式，见 `shelf/shelf_view.dart` 的 [ShelfSort]。
  /// 存 index 而不是 enum 名：枚举名改一次用户配置就串，index 只是数值。
  int shelfSort = 0;

  /// 书架是否用列表模式（一行一本）。格子太占地方时用户会想换回来。
  bool shelfListMode = false;

  /// 已经弹过「读完后加入书架？」提示的书籍 id。
  ///
  /// 每本书只提示一次，即使用户选了「暂不加入」也不再骚扰；用户主动在详情页
  /// 点「加入书架」本来就不走这个提示。持久化进 state.json，重启后仍有效。
  final Set<String> shelfPromptShown = <String>{};

  bool hasShelfPromptShown(Book b) => shelfPromptShown.contains(b.id);

  Future<void> markShelfPromptShown(Book b) async {
    if (!shelfPromptShown.add(b.id)) return;
    await save();
  }

  /// 入架失败时回滚「已提示过」标记，下次退出还能再问一次。
  Future<void> unmarkShelfPromptShown(Book b) async {
    if (!shelfPromptShown.remove(b.id)) return;
    await save();
  }

  bool get isDark => themeMode == 2;

  Directory? _dir;

  /// 章节表目录：`files/toc/<bookKey>.json`
  Directory? _tocDir;

  /// 每本书目录（`toc/<bookKey>.json`）的变更版本：只有 `chapters` 内容真的
  /// 变了（任意一章改名 / 换 URL 也算，不再只看长度和首尾）才自增。
  /// 旧实现按「长度|首 URL|尾 URL」做签名，中间章节改名 / 换 URL 永远
  /// 不会重写磁盘，重启后目录还是旧的（性能卡 D2）。
  final Map<String, int> _tocRev = <String, int>{};

  /// 已经成功落盘的目录版本。版本相等 = 干净，`_flushTocs` 不碰它。
  final Map<String, int> _tocCleanRev = <String, int>{};

  /// 测试用：替换 `toc/*.json` 的落盘动作，用来计数 / 阻断 / 注入失败。
  @visibleForTesting
  static Future<void> Function(File file, String text)? debugWriteToc;

  /// 写盘串行链：并发 rename 同一个文件会互相踩掉。
  Future<void> _writeChain = Future<void>.value();

  Timer? _saveDebounce;

  Future<void> init(Directory dir) async {
    _dir = dir;
    _tocDir = Directory('${dir.path}/toc');
    if (!await _tocDir!.exists()) await _tocDir!.create(recursive: true);
    final f = File('${dir.path}/state.json');
    if (await f.exists()) {
      try {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final raw = (j['shelf'] as List? ?? []);
        final migrations = <Future<void>>[];
        _invalidateShelfIndex();
        shelf.clear();
        final byId = <String, ShelfItem>{};
        for (final e in raw) {
          final m = e as Map<String, dynamic>;
          final item = ShelfItem.fromJson(m);
          // 首条决定进度和旧目录迁移，后续同 ID 的条目不参与。
          final id = item.book.id;
          if (byId.containsKey(id)) continue;
          byId[id] = item;
          shelf.add(item);
          // 旧版把整张章节表塞在 state.json 里，这里一次性搬到 toc/，
          // 之后 state.json 就只剩元数据。
          final legacy = ShelfItem.legacyChapters(m);
          if (legacy.isNotEmpty) {
            migrations.add(_writeToc(item.book, legacy, skipIfExists: true));
          }
        }
        _byIdIndex = byId;
        if (migrations.isNotEmpty) await Future.wait(migrations);
        history
          ..clear()
          ..addAll((j['history'] as List? ?? []).cast<String>());
        // 【v1.26.35】分范围历史。旧档只有顶层 `history` 一份 → 归到 `novel`。
        searchHistoryByScope.clear();
        final byScope = j['historyByScope'] as Map?;
        if (byScope != null) {
          for (final e in byScope.entries) {
            final k = e.key?.toString() ?? '';
            if (k.isEmpty) continue;
            searchHistoryByScope[k] = (e.value as List? ?? [])
                .map((x) => x?.toString() ?? '')
                .where((x) => x.isNotEmpty)
                .take(_historyMax)
                .toList();
          }
        }
        final novelHist = historyOf('novel');
        if (novelHist.isEmpty && history.isNotEmpty) {
          novelHist.addAll(history.take(_historyMax));
        }
        _bookmarksByBook = null;
        _bookmarks
          ..clear()
          ..addAll(
            (j['bookmarks'] as List? ?? []).map(
              (e) => Bookmark.fromJson(e as Map<String, dynamic>),
            ),
          );
        _marksByChapter = null;
        _underlines
          ..clear()
          ..addAll(
            (j['underlines'] as List? ?? []).map(
              (e) => UnderlineMark.fromJson(e as Map<String, dynamic>),
            ),
          );
        _recentDeletes.clear();
        final rawUndo = j['recentDeletes'];
        if (rawUndo is List) {
          for (final e in rawUndo) {
            final r = UndoRecord.tryParse(e);
            if (r != null) _recentDeletes.add(r);
          }
          _pruneRecentDeletes(DateTime.now().millisecondsSinceEpoch);
        }
        themeMode = j['themeMode'] as int? ?? 0;
        shelfSort = j['shelfSort'] as int? ?? 0;
        shelfListMode = j['shelfListMode'] as bool? ?? false;
        shelfPromptShown
          ..clear()
          ..addAll(
            (j['shelfPromptShown'] as List? ?? const [])
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty),
          );
        if (j['settings'] != null) {
          settings = ReaderSettings.fromJson(
            j['settings'] as Map<String, dynamic>,
          );
        }
      } catch (_) {}
    }
    // 把清洗规则灌进全局表。正文抽取是纯函数、不认识 AppState，只能靠这张
    // 表拿到用户规则 —— 漏了这一步，规则在设置页看得见、抓书时却不生效。
    setUserCleanRules(settings.cleanRules);
    // 触感总开关跟着设置走（main 里也会同步一次；这里保证不经过 main 的调用方同样生效）。
    AppHaptics.enabled = settings.hapticFeedback;
    // 下载目录里已经有、书架上却没有的文献，补齐条目。
    // 这一步是「隐式入库」的事后补救：以前版本的文献下载完只落在
    // `files/lit/`，条目从没进过书架，用户看到的就是「文献不见了」。
    await syncLitShelf();
  }

  /// 把 `files/lit/` 里已有的文献补进书架（已存在的不重复加）。
  ///
  /// 返回补进来的条数。启动时跑一次，文献库 / 下载页也可以手动调。
  ///
  /// 【v1.26.1】批量写盘：原来逐本走 `addLitEntry → addToShelf → save()`，
  /// 每本一次完整 state.json 编码 + 原子写 + 全库 toc 遍历。实测 200 本 /
  /// 500 库：逐本 3799ms，批量 1 次 save 仅 28ms（135×）。冷启动的
  /// `Future.wait` 要等它，用户看到的就是「每次进应用都重新加载很久」。
  /// 现在文件搬迁仍逐本做（那步是必要的磁盘 IO），但入库与写盘攒到最后
  /// 一次完成，界面只在收尾时收到一次通知。
  /// [snapshot] 给定时复用调用方刚枚举到的文献清单，不再重新列 `files/lit/`；
  /// 只有 [snapshotRevision] 仍等于 [LitRepo.revision]（期间没有任何入口改过
  /// 文献目录）才可信，否则快照作废、回退重新枚举。保留 `reversed` 顺序、
  /// 标题回退（文件名去扩展名）与按路径去重，行为与无参调用一致。
  Future<int> syncLitShelf({
    List<LitFile>? snapshot,
    int? snapshotRevision,
  }) async {
    List<LitFile> files;
    final usable =
        snapshot != null &&
        snapshotRevision != null &&
        snapshotRevision == LitRepo.revision;
    if (usable) {
      files = snapshot;
    } else {
      try {
        files = await LitRepo.instance.listFiles();
      } catch (_) {
        return 0;
      }
    }
    return addLitEntriesBatch([
      for (final f in files.reversed)
        (
          path: f.path,
          title: f.title.trim().isEmpty ? _stripFileExt(f.filename) : f.title,
          author: f.author,
          ext: f.ext,
        ),
    ]);
  }

  /// 批量入库：搬文件 + 建条目逐本做，但**只在最后 save 一次**。
  ///
  /// 与逐本调 [addLitEntry] 行为一致：已存在的路径跳过，不产生重复条目。
  Future<int> addLitEntriesBatch(Iterable<LitEntrySpec> entries) async {
    // 已在架的文献路径集：O(1) 去重，替代原来逐本 `shelf.any` 线性扫。
    final known = litPathSet();
    final added = <ShelfItem>[];
    for (final e in entries) {
      final p = e.path.trim();
      if (p.isEmpty || known.contains(p)) continue;

      final stable = await _persistLitFile(p, e.ext);
      if (!known.add(stable)) continue;
      known.add(p);
      final now = DateTime.now().millisecondsSinceEpoch;
      added.add(
        ShelfItem(
          book: _litBook(stable, e.title, e.author, e.ext),
          updatedAt: now,
          addedAt: now,
        ),
      );
    }
    if (added.isNotEmpty) {
      // 保持逐本插到最前面的顺序。搬文件时可能有别的入口也加了书。
      final current = litPathSet();
      added.removeWhere((it) => current.contains(it.book.bookUrl.substring(6)));
      if (added.isNotEmpty) {
        shelf.insertAll(0, added.reversed);
        await save();
        markCacheContentChanged();
      }
    }
    return added.length;
  }

  Book _litBook(
    String path,
    String title,
    String author,
    String ext, {
    String intro = '',
  }) => Book(
    name: title.trim().isEmpty ? '未命名文献' : title.trim(),
    author: author.trim(),
    intro: intro.trim(),
    kind: ext.toUpperCase(),
    bookUrl: 'lit://$path',
    sourceUrl: 'lit',
    sourceName: '文献',
  );

  /// 已在架的文献路径集（`lit://<path>` 的 `<path>` 部分），O(1) 判定。
  ///
  /// 原来 `hasLitEntry` 每次线性扫全库，冷启动 N 本文献 × M 条目 = O(N×M)。
  Set<String> litPathSet() {
    final s = <String>{};
    for (final e in shelf) {
      if (e.book.sourceUrl == 'lit' && e.book.bookUrl.startsWith('lit://')) {
        s.add(e.book.bookUrl.substring(6));
      }
    }
    return s;
  }

  /// 保存状态。
  ///
  /// 两件事分开了：`state.json` 只写书架元数据（几十 KB），章节表按书
  /// 增量写进 `toc/`。原来每滚一下就要序列化几 MB 的章节表 + 同步写盘，
  /// 大书架上每次 150ms 以上，滚动必然掉帧。
  Future<void> save() {
    // 显式 save 已包含最新状态，撤掉在途的防抖写，避免 260ms 后重复落盘。
    _saveDebounce?.cancel();
    _saveDebounce = null;
    _invalidateShelfIndex();
    if (_dir == null) return Future<void>.value();
    notifyListeners();
    return _enqueueWrite();
  }

  Future<void> _enqueueWrite() {
    final next = _writeChain.then((_) => _writeNow());
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  /// 合并 260ms 内的进度更新。静默模式只推迟通知，索引必须立即失效。
  void saveSoon({bool notify = true}) {
    _invalidateShelfIndex();
    if (_dir == null) return;
    if (notify) notifyListeners();
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 260), () {
      _saveDebounce = null;
      _enqueueWrite();
    });
  }

  Future<void> _writeNow() async {
    if (_dir == null) return;
    final f = File('${_dir!.path}/state.json');
    final text = await _encodeState();
    // 原子写：先落临时文件再 rename，写一半被杀掉也不会留下半份 JSON。
    await atomicWriteString(f, text);
    await _flushTocs();
  }

  /// 序列化 `state.json`。
  ///
  /// 原来 `jsonEncode(...)` 是**同步**跑在 UI 线程上的：书架带上简介（每本
  /// 常 1–2KB，几百本），400 本的书架一次 `state.json` ≈ 455KB、编码约
  /// **5.2ms** —— 占一帧预算的 31%。而它发生在每次阅读进度落盘（260ms
  /// 一次）、加书签、改设置、切排序……每次都是一整帧的卡顿。
  ///
  /// 现在把编码扔到后台 isolate（[Isolate.run]）：map 构造仍在主线程（几百
  /// µs，且[保存的 ShelfItem] 引用安全），真正吃 CPU 的 `jsonEncode` 挪到
  /// 别的核上跑，UI 线程只等在途的 Future。测试环境 / 无 isolate 的平台
  /// 自动退回同线程编码，行为不变。
  Future<String> _encodeState() async {
    final map = <String, Object?>{
      'v': 2,
      'shelf': [for (final e in shelf) e.toJson()],
      'history': history,
      'historyByScope': {
        for (final e in searchHistoryByScope.entries) e.key: e.value,
      },
      'bookmarks': [for (final e in _bookmarks) e.toJson()],
      'underlines': [for (final e in _underlines) e.toJson()],
      'recentDeletes': [for (final e in _recentDeletes) e.toJson()],
      'themeMode': themeMode,
      'shelfSort': shelfSort,
      'shelfListMode': shelfListMode,
      'shelfPromptShown': shelfPromptShown.toList(),
      'settings': settings.toJson(),
    };
    try {
      return await Isolate.run(() => jsonEncode(map));
    } catch (_) {
      // isolate 不可用（测试 / 受限平台 / fork 失败）：退回同步编码。
      return jsonEncode(map);
    }
  }

  Future<void> _flushTocs() async {
    final dir = _tocDir;
    if (dir == null) return;
    // 只写脏目录：版本推进过且还没成功落盘的书。只翻页 / 改元数据的保存
    // 不写任何 toc 文件。
    for (final it in shelf) {
      if (it.chapters.isEmpty) continue;
      final key = _bookKey(it);
      final rev = _tocRev[key] ?? 0;
      if ((_tocCleanRev[key] ?? -1) == rev) continue;
      try {
        await _writeToc(it.book, it.chapters, dirtyRev: rev);
      } catch (_) {
        // 写盘失败：保持脏，下一次保存重试；绝不把这一版标干净。
      }
    }
  }

  Future<void> _writeToc(
    Book book,
    List<Chapter> chapters, {
    bool skipIfExists = false,
    int? dirtyRev,
  }) async {
    final dir = _tocDir;
    if (dir == null || chapters.isEmpty) return;
    final key = _stableHash(book.id);
    final f = File('${dir.path}/$key.json');
    if (skipIfExists && await f.exists()) {
      // 磁盘上已经有这份：以磁盘为准，标成干净。
      _tocCleanRev[key] = _tocRev[key] ?? 0;
      return;
    }
    final revAtStart = dirtyRev ?? _tocRev[key] ?? 0;
    final text = jsonEncode(chapters.map((c) => c.toJson()).toList());
    final hook = debugWriteToc;
    if (hook != null) {
      await hook(f, text);
    } else {
      await atomicWriteString(f, text);
    }
    // 写盘期间目录又变了（版本推进）→ 不标干净，让新一轮继续写。
    // 旧写入完成不得抹去新版本。
    if ((_tocRev[key] ?? 0) == revAtStart) {
      _tocCleanRev[key] = revAtStart;
    }
  }

  /// 章节表按需加载：打开书之前调一次，`item.chapters` 就有值了。
  Future<ShelfItem> ensureToc(ShelfItem item) async {
    if (item.chapters.isNotEmpty) return item;
    if (item.totalChapters == 0) return item;
    final dir = _tocDir;
    if (dir == null) return item;
    final f = File('${dir.path}/${_bookKey(item)}.json');
    if (!await f.exists()) return item;
    try {
      final raw = jsonDecode(await f.readAsString()) as List;
      final chapters = raw
          .map((e) => Chapter.fromJson(e as Map<String, dynamic>))
          .toList();
      final i = _positionOf(item.book.id);
      if (i < 0) return item.copyWith(chapters: chapters);
      shelf[i] = shelf[i].copyWith(
        chapters: chapters,
        chapterCount: chapters.length,
      );
      // 刚从磁盘加载完 = 当前内存里的目录和磁盘一致，标干净，下次保存不重写。
      _tocCleanRev[_bookKey(shelf[i])] = _tocRev[_bookKey(shelf[i])] ?? 0;
      _invalidateShelfIndex();
      notifyListeners();
      return shelf[i];
    } catch (_) {
      return item;
    }
  }

  // ---------- 外观 ----------

  Future<void> setThemeMode(int mode) async {
    if (themeMode == mode) return;
    themeMode = mode;
    await save();
  }

  // ---------- 书签 ----------

  bool hasBookmark(String bookId, int chapterIndex, int pageIndex) =>
      _bookmarksFor(
        bookId,
      ).any((b) => b.chapterIndex == chapterIndex && b.pageIndex == pageIndex);

  Future<void> toggleBookmark(Bookmark bm) async {
    final id = bm.id;
    final i = _bookmarks.indexWhere((e) => e.id == id);
    _bookmarksByBook = null;
    if (i >= 0) {
      _bookmarks.removeAt(i);
      _recordDelete(
        UndoKind.bookmark,
        '书签 · 《${bm.bookName}》${bm.chapterName.isEmpty ? '' : ' · ${bm.chapterName}'}',
        [{'id': id, 'index': i, 'mark': bm.toJson()}],
      );
    } else {
      _bookmarks.insert(0, bm);
    }
    await save();
  }

  /// 删除一条书签（含备注）。返回「最近删除」记录，供撤销；没找到返回 null。
  Future<UndoRecord?> removeBookmark(Bookmark bm) async {
    final id = bm.id;
    final i = _bookmarks.indexWhere((e) => e.id == id);
    if (i < 0) return null;
    _bookmarks.removeAt(i);
    _bookmarksByBook = null;
    final rec = _recordDelete(
      UndoKind.bookmark,
      '书签 · 《${bm.bookName}》${bm.chapterName.isEmpty ? '' : ' · ${bm.chapterName}'}',
      [{'id': id, 'index': i, 'mark': bm.toJson()}],
    );
    await save();
    return rec;
  }

  Future<void> updateBookmarkNote(Bookmark bm, String note) async {
    final id = bm.id;
    final i = _bookmarks.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final c = _bookmarks[i];
    _bookmarksByBook = null;
    _bookmarks[i] = Bookmark(
      bookId: c.bookId,
      bookName: c.bookName,
      sourceName: c.sourceName,
      chapterIndex: c.chapterIndex,
      chapterName: c.chapterName,
      pageIndex: c.pageIndex,
      note: note,
      createdAt: c.createdAt,
      isComic: c.isComic,
    );
    await save();
  }

  List<Bookmark> bookmarksOf(String bookId) => _bookmarksFor(bookId).toList();

  // ---------- 划线 ----------

  bool hasUnderline(String bookId, int chapterIndex, int lineIndex) =>
      underlineAt(bookId, chapterIndex, lineIndex) != null;

  /// 返回 true 表示这次是「加上划线」，false 表示「取消」
  Future<bool> toggleUnderline(UnderlineMark mark) async {
    final id = mark.id;
    final i = _underlines.indexWhere((e) => e.id == id);
    _marksByChapter = null;
    if (i >= 0) {
      _underlines.removeAt(i);
      _recordDelete(
        UndoKind.underline,
        '划线 · 《${mark.bookName}》${mark.note.trim().isEmpty ? '' : '（含想法）'}',
        [{'id': id, 'index': i, 'mark': mark.toJson()}],
      );
      await save();
      return false;
    }
    _underlines.insert(0, mark);
    await save();
    return true;
  }

  List<UnderlineMark> underlinesOf(String bookId, int chapterIndex) =>
      _marksFor(bookId, chapterIndex).toList();

  /// 删除一条划线（连同写下的想法）。返回「最近删除」记录，供撤销；没找到返回 null。
  Future<UndoRecord?> removeUnderline(UnderlineMark mark) async {
    final id = mark.id;
    final i = _underlines.indexWhere((e) => e.id == id);
    if (i < 0) return null;
    _underlines.removeAt(i);
    _marksByChapter = null;
    final rec = _recordDelete(
      UndoKind.underline,
      '划线 · 《${mark.bookName}》${mark.note.trim().isEmpty ? '' : '（含想法）'}',
      [{'id': id, 'index': i, 'mark': mark.toJson()}],
    );
    await save();
    return rec;
  }

  /// 这一段当前的划线记录（没划过 / 不在当前章则为 null）。
  UnderlineMark? underlineAt(String bookId, int chapterIndex, int lineIndex) {
    for (final e in _marksFor(bookId, chapterIndex)) {
      if (e.lineIndex == lineIndex) return e;
    }
    return null;
  }

  /// 改某条划线的想法（空串 = 清除想法，划线本身保留）。
  Future<void> setUnderlineNote(UnderlineMark mark, String note) async {
    final id = mark.id;
    final i = _underlines.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final v = note.trim();
    if (_underlines[i].note == v) return;
    _underlines[i] = _underlines[i].copyWith(note: v);
    _marksByChapter = null;
    await save();
  }

  // ---------- 搜索历史 ----------

  /// 每条范围历史最多留多少条。
  static const int _historyMax = 20;

  /// 加一条历史到指定范围（默认 `novel` = 「找书」页）。
  ///
  /// 同步写回顶层 `history`：它只镜像 `novel` 那一栏，别的代码（AI 桥的
  /// `list_history`）还在读它，保持语义不变。
  Future<void> addHistory(String kw, {String scope = 'novel'}) async {
    final k = kw.trim();
    if (k.isEmpty) return;
    final list = historyOf(scope);
    list.removeWhere((e) => e == k);
    list.insert(0, k);
    if (list.length > _historyMax) list.removeRange(_historyMax, list.length);
    if (scope == 'novel') {
      history
        ..clear()
        ..addAll(list);
    }
    await save();
  }

  Future<UndoRecord?> removeHistory(String kw, {String scope = 'novel'}) async {
    final list = historyOf(scope);
    final i = list.indexOf(kw);
    if (i < 0) return null;
    list.removeAt(i);
    if (scope == 'novel') {
      history
        ..clear()
        ..addAll(list);
    }
    final rec = _recordDelete(
      UndoKind.searchHistory,
      '搜索词「$kw」',
      [{'scope': scope, 'kw': kw, 'index': i}],
    );
    await save();
    return rec;
  }

  Future<UndoRecord?> clearHistory({String scope = 'novel'}) async {
    final list = historyOf(scope);
    if (list.isEmpty) return null;
    final snap = <Map<String, dynamic>>[
      for (var i = 0; i < list.length; i++)
        {'scope': scope, 'kw': list[i], 'index': i},
    ];
    list.clear();
    if (scope == 'novel') history.clear();
    final rec = _recordDelete(
      UndoKind.searchHistory,
      '搜索历史 ${snap.length} 条',
      snap,
    );
    await save();
    return rec;
  }

  // ---------- 书架 ----------

  bool contains(Book b) => find(b) != null;

  ShelfItem? find(Book b) => shelfItemForId(b.id);

  Future<void> addToShelf(
    Book book, {
    List<Chapter> chapters = const [],
    int chapterCount = 0,
    int chapterIndex = 0,
    int pageIndex = 0,
    int scrollOffset = 0,
  }) async {
    if (contains(book)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final total = chapters.isNotEmpty ? chapters.length : chapterCount;
    final safeChapter = total > 0
        ? chapterIndex.clamp(0, total - 1)
        : (chapterIndex < 0 ? 0 : chapterIndex);
    final safePage = pageIndex < 0 ? 0 : pageIndex;
    final safeOffset = scrollOffset < 0 ? 0 : scrollOffset;
    shelf.insert(
      0,
      ShelfItem(
        book: book,
        chapters: chapters,
        chapterCount: total,
        chapterIndex: safeChapter,
        pageIndex: safePage,
        scrollOffset: safeOffset,
        updatedAt: now,
        addedAt: now,
      ),
    );
    if (chapters.isNotEmpty) _markTocChanged(_stableHash(book.id));
    await save();
  }

  /// 启动时联网检查完一本书：回写最新的书名/封面/状态，必要时换掉章节表。
  ///
  /// [chapters] 为空表示这次只看详情没拉目录（章节数没变）。
  /// [fresh] 为 true 时打上「新」角标，直到用户读到最后一章。
  Future<void> applyShelfCheck(
    Book book, {
    List<Chapter>? chapters,
    bool fresh = false,
  }) async {
    final i = _positionOf(book.id);
    if (i < 0) return;
    final cur = shelf[i];
    if (chapters != null &&
        chapters.isNotEmpty &&
        !_sameChapterList(cur.chapters, chapters)) {
      // 目录被替换：旧目录下发出的正文请求不能再往同一章的文件里写。
      _bumpBookCacheVersion(cur);
      _markTocChanged(_bookKey(cur));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final count = chapters?.isNotEmpty == true
        ? chapters!.length
        : cur.totalChapters;
    // 源上删了章节时，进度不能停在越界的位置上。
    final index = count > 0
        ? cur.chapterIndex.clamp(0, count - 1)
        : cur.chapterIndex;
    shelf[i] = cur.copyWith(
      book: book,
      chapters: chapters?.isNotEmpty == true ? chapters : null,
      chapterCount: count,
      chapterIndex: index,
      freshAt: fresh ? now : cur.freshAt,
      checkedAt: now,
    );
    // 一次检查会连着回写二三十本。`saveSoon()` 虽然把写盘合并成一次，但它
    // 是**立刻** `notifyListeners()` —— 书架页（keepAlive 在 PageView 里）
    // 就会被重建二三十遍，再排二三十遍序，正好压在用户第一次滑书架那几秒。
    // 启动检查属于后台动作，界面此刻看到的是「上一次」的元数据也完全正确，
    // 所以整轮检查只静默落盘、攒一次通知由 [flushShelfCheckNotices] 收尾。
    saveSoon(notify: false);
  }

  /// 一轮批量检查结束后调一次：真正通知界面刷新。
  ///
  /// 与 [applyShelfCheck] / [markShelfChecked] 配套 —— 那两个只静默落盘，
  /// 不逐本叫醒书架。调用方在一轮 `ShelfSync.runOnce` 收尾时统一调它。
  void flushShelfCheckNotices() => notifyListeners();

  /// 检查失败也要记下时间，否则每次冷启动都会对着一本死书重试。
  ///
  /// 同样静默：失败的检查只改了 `checkedAt`，界面完全看不出差别，
  /// 没必要为它重建一遍书架（见 [flushShelfCheckNotices]）。
  Future<void> markShelfChecked(Book book) async {
    final i = _positionOf(book.id);
    if (i < 0) return;
    shelf[i] = shelf[i].copyWith(
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    saveSoon(notify: false);
  }

  Future<void> setShelfPinned(Book book, bool pinned) =>
      editShelf({book.id}, pinned: pinned);

  Future<void> setShelfGroup(Book book, String group) =>
      editShelf({book.id}, group: group);

  /// 只改选中的元数据。整批共用一次状态序列化、原子写入和界面通知。
  Future<void> editShelf(Set<String> ids, {bool? pinned, String? group}) async {
    if (ids.isEmpty) return;
    var changed = false;
    for (var i = 0; i < shelf.length; i++) {
      final it = shelf[i];
      if (!ids.contains(it.book.id)) continue;
      if ((pinned != null && pinned != it.pinned) ||
          (group != null && group != it.group)) {
        shelf[i] = it.copyWith(pinned: pinned, group: group);
        changed = true;
      }
      if (ids.length == 1) break;
    }
    if (changed) await save();
  }

  /// 保留首次出现的顺序。
  List<String> get shelfGroups => {
    for (final it in shelf)
      if (it.group.trim().isNotEmpty) it.group.trim(),
  }.toList();

  Future<UndoRecord?> removeFromShelf(Book book) =>
      removeShelfItems({book.id});

  /// 从书架移除（可撤销）。
  ///
  /// 只移书架条目，不删任何东西：`toc/` 章节表、封面与正文缓存、下载文件、
  /// 书签、划线、阅读历史全部原样保留。所以撤销时把快照插回原来的位次，
  /// 阅读进度、置顶、分组、更新时间会一起回来。
  ///
  /// 返回这次的「最近删除」记录（没有任何命中的 id 时返回 null）。
  Future<UndoRecord?> removeShelfItems(Set<String> ids) async {
    final snap = <Map<String, dynamic>>[];
    final names = <String>[];
    for (var i = 0; i < shelf.length; i++) {
      final it = shelf[i];
      if (!ids.contains(it.book.id)) continue;
      snap.add({'id': it.book.id, 'index': i, 'item': it.toJson()});
      names.add(it.book.name);
    }
    if (snap.isEmpty) return null;
    shelf.removeWhere((e) => ids.contains(e.book.id));
    _invalidateShelfIndex();
    final label = names.length == 1
        ? '《${names.first}》'
        : '《${names.first}》等 ${names.length} 本';
    final rec = _recordDelete(UndoKind.shelf, label, snap);
    await save();
    return rec;
  }

  /// 撤销一条「最近删除」。不传 [record] 就撤销最近一条。
  ///
  /// 返回真正撤销掉的记录（调用方据此提示）；没有可撤销的返回 null。
  /// · 已经手动回到书架（或书签/划线已重新加过）的条目**不会**用旧快照覆盖，
  ///   保留用户更新的那份，其余条目照常恢复；
  /// · 恢复后立即 `save()`：落盘的是恢复后的状态，同时把这条记录从
  ///   「最近删除」里拿掉；
  /// · 找不到内容 / 数据损坏：不抛错，丢掉这条记录返回 null。
  Future<UndoRecord?> undoDelete([UndoRecord? record]) async {
    final rec = record ?? lastDelete;
    if (rec == null) return null;
    final pos = _recentDeletes.indexWhere((r) => r.id == rec.id);
    if (pos < 0) return null;
    var restored = 0;
    switch (rec.kind) {
      case UndoKind.shelf:
        final items = [...rec.items]..sort(
            (a, b) => ((a['index'] as int?) ?? 0)
                .compareTo((b['index'] as int?) ?? 0),
          );
        for (final m in items) {
          try {
            final raw = m['item'];
            if (raw is! Map) continue;
            final item = ShelfItem.fromJson(raw.cast<String, dynamic>());
            // 已经手动加回来了：保留用户现在这份（进度可能更新），不覆盖。
            if (shelfItemForId(item.book.id) != null) continue;
            final at = ((m['index'] as int?) ?? shelf.length)
                .clamp(0, shelf.length);
            shelf.insert(at, item);
            restored++;
          } catch (_) {
            // 单条坏数据跳过，不拖累同批其它书。
          }
        }
        _invalidateShelfIndex();
        break;
      case UndoKind.bookmark:
        final items = [...rec.items]..sort(
            (a, b) => ((a['index'] as int?) ?? 0)
                .compareTo((b['index'] as int?) ?? 0),
          );
        for (final m in items) {
          try {
            final raw = m['mark'];
            if (raw is! Map) continue;
            final bm = Bookmark.fromJson(raw.cast<String, dynamic>());
            if (_bookmarks.any((e) => e.id == bm.id)) continue;
            final at = ((m['index'] as int?) ?? _bookmarks.length)
                .clamp(0, _bookmarks.length);
            _bookmarks.insert(at, bm);
            restored++;
          } catch (_) {}
        }
        _bookmarksByBook = null;
        break;
      case UndoKind.underline:
        final items = [...rec.items]..sort(
            (a, b) => ((a['index'] as int?) ?? 0)
                .compareTo((b['index'] as int?) ?? 0),
          );
        for (final m in items) {
          try {
            final raw = m['mark'];
            if (raw is! Map) continue;
            final mk = UnderlineMark.fromJson(raw.cast<String, dynamic>());
            if (_underlines.any((e) => e.id == mk.id)) continue;
            final at = ((m['index'] as int?) ?? _underlines.length)
                .clamp(0, _underlines.length);
            _underlines.insert(at, mk);
            restored++;
          } catch (_) {}
        }
        _marksByChapter = null;
        break;
      case UndoKind.searchHistory:
        final byScope = <String, List<Map<String, dynamic>>>{};
        for (final m in rec.items) {
          final scope = (m['scope'] as String?) ?? 'novel';
          byScope.putIfAbsent(scope, () => []).add(m);
        }
        for (final e in byScope.entries) {
          final list = historyOf(e.key);
          final ms = [...e.value]..sort(
              (a, b) => ((a['index'] as int?) ?? 0)
                  .compareTo((b['index'] as int?) ?? 0),
            );
          for (final m in ms) {
            final kw = (m['kw'] as String?) ?? '';
            if (kw.isEmpty || list.contains(kw)) continue;
            final at = ((m['index'] as int?) ?? list.length)
                .clamp(0, list.length);
            list.insert(at, kw);
            restored++;
          }
          while (list.length > _historyMax) {
            list.removeLast();
          }
          if (e.key == 'novel') {
            history
              ..clear()
              ..addAll(list);
          }
        }
        break;
    }
    // 无论恢复了几条，这条记录都消费掉：反复点同一条没有意义，
    // 也会让「最近删除」里留一堆点了没反应的僵尸项。
    _recentDeletes.removeAt(pos);
    await save();
    return restored > 0 ? rec : null;
  }

  /// 详情页抓到新的书名/封面/简介后回写书架，让书架也能显示真实封面。
  ///
  /// 【为什么不许用「书源重新解析出的封面地址」覆盖已有封面】
  /// 详情页 `_load` 走的是 `loadBookInfo`，书源规则解析出的 `coverUrl` 与书架
  /// 里当初抓到的**往往不是同一个字符串**（换 CDN 域名、补上 `?w=..` 尺寸参数、
  /// 规则命中另一张）。一返回书架，整屏 `Cover` 的 url 全变了 → 每一格
  /// `didUpdateWidget` 重新取字节、重新解码，书架直接卡住 —— 这正是用户报的
  /// 「去别的页面再返回书架，封面重新加载就卡」。封面一旦有了就沿用旧地址，
  /// 三层缓存（字节 LRU / 磁盘 / imageCache）全部照旧命中；只有原本**没有**
  /// 封面时，才用新地址补上。
  Future<void> updateBookMeta(Book book) async {
    final i = _positionOf(book.id);
    if (i < 0) return;
    final cur = shelf[i];
    final keep = cur.book.coverUrl.trim();
    var next = book;
    if (keep.isNotEmpty && keep != book.coverUrl.trim()) {
      next = book.copyWith(coverUrl: keep);
    }
    // 一个字都没变就别 save：`save()` 会 `notifyListeners()`，书架整页重建。
    // 详情页每次进来都会调这里，白通知一次等于白重建一屏格子。
    if (_sameMeta(cur.book, next)) return;
    shelf[i] = cur.copyWith(book: next);
    await save();
  }

  /// 把书架里 `oldId` 这一条**原地**换成 [newBook]：位置不变、进度保留、
  /// 旧缓存清掉。返回换上去的条目；`oldId` 不在书架上返回 null。
  ///
  /// 【为什么必须有这个方法】`Book.id` 是 `'$sourceUrl|$bookUrl'`。换源 / 重新
  /// 找源之后这两个字段**都变了** → id 变了 → [updateBookMeta] 里
  /// `indexWhere((e) => e.book.id == book.id)` 直接 -1 返回。也就是：详情页里
  /// 看着已经换好了，书架里那条坏条目一个字都没动；用户退出再点进来，
  /// `sourceByUrl` 拿到的还是旧的 sourceUrl，于是又是「加载失败」。
  ///
  /// 语义：
  ///  · **位置不变**：`shelf[i] = ...`，不是 remove+add —— 后者会把这本书挪到
  ///    书架末尾，用户会以为书丢了；
  ///  · **重复合并**：架上已经有一条 `book.id == newBook.id`（用户以前自己换过
  ///    源）就删掉那一条，只留 `oldId` 这个位置上的，避免同一本出现两次；
  ///  · **进度保留 + clamp**：章节序号语义随源改变（老源第 100 章不是新源第
  ///    100 章），但相对位置比清零有用；上界用新条目的章节数 clamp，否则章节
  ///    变少（3000 → 2800）时 `chapterIndex` 会指到不存在的一章；
  ///  · **缓存不迁、只删**：正文/图片/漫画缓存都按 `_stableHash(book.id)` 分组，
  ///    序号语义已变，迁过去就是把 A 章正文当 B 章读。旧 id 那份留着只白占空间。
  Future<ShelfItem?> replaceBookEntry(String oldId, Book newBook) async {
    final i = _positionOf(oldId);
    if (i < 0) return null;
    final old = shelf[i];
    // 同一个 id 就没有「换」这件事：不 save、不动进度（幂等）。
    if (newBook.id == oldId) return old;

    // 新条目的章节上界：优先信「架上已有的那条新书」（它有真章节数），
    // 否则只能用旧条目的章节数当上界 —— 详情页随后 `loadToc` 回来会把真正的
    // 章节表写进去（`ensureToc` / `updateBookMeta` 之后的保存路径）。
    final prevNew = _positionOf(newBook.id);
    final dup = prevNew >= 0 ? shelf[prevNew] : null;
    final ceiling = (dup != null && dup.totalChapters > 0)
        ? dup.totalChapters
        : old.totalChapters;
    final maxIndex = ceiling > 0 ? ceiling - 1 : 0;

    final next = old.copyWith(
      book: newBook,
      // 章节表属于老源，必须清空：第 N 条的 URL 已经不是同一章了。
      chapters: const [],
      chapterCount: ceiling,
      chapterIndex: old.chapterIndex.clamp(0, maxIndex),
      // 页码 / 滚动位置同样属于老源的排版：新源章节长短不同，旧 offset 指到
      // 别处甚至越界，清零比「保留一个错的位置」诚实。
      scrollOffset: 0,
      pageIndex: 0,
    );
    shelf[i] = next;
    // 重复条目合并：删掉另一条，保留 `oldId` 的位置。
    if (prevNew >= 0 && prevNew != i) shelf.removeAt(prevNew);

    await save();
    // 删缓存放在 save 之后：先把书架改对，删文件失败也不影响正确性。
    await _dropCachesOf(old);
    return next;
  }

  /// 换源后清掉旧 id 名下的全部派生数据：正文 txt、图片章目录、漫画目录、
  /// 章节表、下载清单。**只删这一本**，不动 cache 根目录。
  Future<void> _dropCachesOf(ShelfItem old) async {
    final key = _bookKey(old);
    // 正文 txt + `chapters/img/<key>_<n>/`（clearCache 内部按前缀删）+
    // 字数统计缓存。
    try {
      await clearCache(old);
    } catch (_) {}
    // 漫画：`comic/<key>/<n>/`。clearComicGroup 按目录名直接删，不需要条目。
    try {
      await clearComicGroup(key);
    } catch (_) {}
    // 章节表：`toc/<key>.json`。不删的话换源后就成了孤儿文件（几百 KB）。
    final dir = _tocDir;
    if (dir != null) {
      try {
        final f = File('${dir.path}/$key.json');
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    _tocRev.remove(key);
    _tocCleanRev.remove(key);
    // 下载清单：`dl_<key>.json`。序号已变，旧清单会让「已下载」误判。
    if (_cacheDir != null) {
      try {
        final m = _manifestOf(key);
        if (await m.exists()) await m.delete();
      } catch (_) {}
    }
  }

  /// 换封面：直接改这本书的 `coverUrl` 并落盘。
  /// 【和 updateBookMeta 的区别】updateBookMeta 会**守住已有封面**不被书源
  /// 重新解析的地址覆盖；这里恰恰是要**主动替换**成用户选的封面，所以不复用
  /// 那条保护。同时把新封面字节并入「钉住」名单，避免磁盘 LRU 把它当冷门淘汰。
  Future<void> setBookCover(String bookId, String coverUrl) async {
    final i = _positionOf(bookId);
    if (i < 0) return;
    final cur = shelf[i];
    if (cur.book.coverUrl.trim() == coverUrl.trim()) return;
    shelf[i] = cur.copyWith(book: cur.book.copyWith(coverUrl: coverUrl));
    await save();
  }

  /// 书架展示用到的元信息是否完全一致（id 相同 ⇒ `bookUrl`/`sourceUrl` 同）。
  static bool _sameMeta(Book a, Book b) =>
      a.name == b.name &&
      a.author == b.author &&
      a.coverUrl == b.coverUrl &&
      a.intro == b.intro &&
      a.kind == b.kind &&
      a.lastChapter == b.lastChapter &&
      a.updateTime == b.updateTime &&
      a.status == b.status &&
      a.wordCount == b.wordCount &&
      a.rating == b.rating &&
      a.heat == b.heat &&
      a.tags == b.tags;

  /// 记录阅读位置。
  ///
  /// [notify] 决定要不要**叫醒整个界面**。翻页 / 听书这类高频路径传 false：
  /// 书架页在 PageView 里是 keepAlive 的，一次 `notifyListeners()` 就会让
  /// 它整页重建（重排全部书 + 重新构建一屏 20 个格子 + 每格封面 widget），
  /// 而这时候用户正在阅读页里，书架根本看不见 —— 白做。
  ///
  /// 静默的写入照样防抖落盘；真正离开阅读页时（`dispose`）会走一次带通知的
  /// `touch`，那时书架才刷新，进度不会丢。
  Future<void> touch(
    Book book, {
    int? chapterIndex,
    int? offset,
    int? pageIndex,
    List<Chapter>? chapters,
    bool notify = true,
  }) async {
    final i = _positionOf(book.id);
    if (i < 0) return;
    final cur = shelf[i];
    if (chapters != null &&
        chapters.isNotEmpty &&
        !_sameChapterList(cur.chapters, chapters)) {
      // 目录刷新/换源替换了章址：推进版本，挡住在途旧正文写进新目录的文件。
      _bumpBookCacheVersion(cur);
      // 目录内容真的变了（任意一章改名 / 换 URL）→ 推进目录版本，
      // 下次保存只重写这一本的 toc；只翻页不改目录则版本不动。
      _markTocChanged(_bookKey(cur));
    }
    final total = chapters?.isNotEmpty == true
        ? chapters!.length
        : (cur.totalChapters > 0 ? cur.totalChapters : cur.chapterCount);
    final at = chapterIndex ?? cur.chapterIndex;
    // 读到最后一章就把「新」角标摘掉：用户已经把最新章看完了。
    final finished = total > 0 && at >= total - 1;
    shelf[i] = cur.copyWith(
      chapterIndex: at,
      scrollOffset: offset ?? cur.scrollOffset,
      pageIndex: pageIndex ?? cur.pageIndex,
      chapters: chapters ?? cur.chapters,
      chapterCount: total > 0 ? total : null,
      freshAt: finished ? 0 : null,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    // 连续翻页时书通常已在首位，无需搬动整张表。
    if (i != 0) shelf.insert(0, shelf.removeAt(i));
    saveSoon(notify: notify);
  }

  Future<void> updateSettings({
    double? fontSize,
    double? lineHeight,
    int? themeIndex,
    int? pageMode,
    double? marginX,
    bool? twoPage,
    bool? pdfSpread,
    int? comicMode,
    bool? comicRtl,
    bool? comicCurl,
    bool? volumeKeyPaging,
    bool? traditional,
    bool? systemFont,
    bool? hapticFeedback,
    bool? readerFollowDark,
  }) async {
    // 【v1.26.95】改走 copyWith：不再手抄全字段。
    // 以前这段是全字段重建，新增一项设置忘了写名字就会在「改字号」时
    // 被重置回默认值 —— 已经出过两次（语音设置、清洗规则）。
    settings = settings.copyWith(
      fontSize: fontSize,
      lineHeight: lineHeight,
      themeIndex: themeIndex,
      pageMode: pageMode,
      marginX: marginX,
      twoPage: twoPage,
      pdfSpread: pdfSpread,
      comicMode: comicMode,
      comicRtl: comicRtl,
      comicCurl: comicCurl,
      volumeKeyPaging: volumeKeyPaging,
      traditional: traditional,
      systemFont: systemFont,
      hapticFeedback: hapticFeedback,
      readerFollowDark: readerFollowDark,
    );
    // 触感总开关即时生效：不用等下次启动。
    AppHaptics.enabled = settings.hapticFeedback;
    await save();
  }

  /// 换一套正文清洗规则（设置页保存时调）。
  ///
  /// 除了落盘，还要同步全局表 —— 抓书走的是 `article_extractor`，它只认
  /// `setUserCleanRules` 灌进来的那一份。
  Future<void> updateCleanRules(List<CleanRule> rules) async {
    settings.cleanRules = List<CleanRule>.from(rules);
    setUserCleanRules(settings.cleanRules);
    await save();
  }

  /// 记下「用户用过听书」。下载面板据此决定是否提供音频缓存选项。
  Future<void> markTtsEnabled() async {
    if (settings.ttsEnabled) return;
    settings = settings.copyWith(ttsEnabled: true);
    await save();
  }

  // ---------- 章节缓存 ----------

  Directory? _cacheDir;
  Directory? get cacheDir => _cacheDir;

  /// 每个缓存目标的版本：整本清缓存 / 换目录推进 book 段，单章清缓存推进
  /// chapter 段。在途正文请求在写入前、提交处和提交后都要核对它，
  /// 防止清缓存或目录替换之后旧结果又把文件写回来。
  final Map<String, int> _bookCacheEpoch = <String, int>{};
  final Map<String, int> _chapterCacheEpoch = <String, int>{};

  String cacheVersionOf(ShelfItem item, int index) {
    final key = _stableHash(item.book.id);
    return '${_bookCacheEpoch[key] ?? 0}:${_chapterCacheEpoch['$key#$index'] ?? 0}';
  }

  void _bumpBookCacheVersion(ShelfItem item) {
    final key = _stableHash(item.book.id);
    _bookCacheEpoch[key] = (_bookCacheEpoch[key] ?? 0) + 1;
  }

  void _bumpChapterCacheVersion(ShelfItem item, int index) {
    final key = '${_stableHash(item.book.id)}#$index';
    _chapterCacheEpoch[key] = (_chapterCacheEpoch[key] ?? 0) + 1;
  }

  /// 目录内容变了：版本 +1，下次保存会把这一本标脏重写。
  void _markTocChanged(String key) {
    _tocRev[key] = (_tocRev[key] ?? 0) + 1;
  }

  static bool _sameChapterList(List<Chapter> a, List<Chapter> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].url != b[i].url || a[i].name != b[i].name) return false;
    }
    return true;
  }

  /// 同一章缓存的写入串行化：旧请求即使已经进入写盘流程，也要等它退出后
  /// 新请求才能写；配合版本核对，旧请求不会覆盖刚写好的新正文。
  final Map<String, Future<void>> _cacheWriteChains = <String, Future<void>>{};

  /// 正在批量清理临时缓存的书写键：同书的缓存写入先等清理结束，
  /// 清理开始前若已有在途写入则推迟这一本（见 [executeEphemeralCacheClear]）。
  final Map<String, Completer<void>> _cacheCleanGuards =
      <String, Completer<void>>{};

  /// 只读清单扫描计数（测试用）：遍历过的目录项数 / 根目录遍历次数。
  @visibleForTesting
  static int debugCacheScanEntries = 0;
  @visibleForTesting
  static int debugCacheRootScans = 0;

  /// 测试用：拦截实际删除动作（抛错 = 注入删除失败；返回 = 正常删）。
  @visibleForTesting
  static Future<void> Function(String path, bool dir)? debugDeleteOverride;

  /// 书的稳定缓存键（`_stableHash(book.id)`），供清理任务等外部模块使用。
  String bookKeyOf(Book b) => _stableHash(b.id);

  /// 这本书当前是否有在途的章节缓存写入（`_cacheWriteChains` 里挂着）。
  bool isCacheWritingFor(String key) {
    final prefix = '$key#';
    for (final k in _cacheWriteChains.keys) {
      if (k.startsWith(prefix)) return true;
    }
    return false;
  }

  Future<T> _withCacheWriteLock<T>(String key, Future<T> Function() action) {
    final prev = _cacheWriteChains[key];
    final bookKey = key.split('#').first;
    final completer = Completer<T>();
    Future<void> run() async {
      // 这本书正在被批量清理：等它清完再写（新写进来的是清理之后的新数据）。
      final guard = _cacheCleanGuards[bookKey];
      if (guard != null) {
        try {
          await guard.future;
        } catch (_) {}
      }
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    }

    final task = run();
    _cacheWriteChains[key] = task;
    task.whenComplete(() {
      if (identical(_cacheWriteChains[key], task)) {
        _cacheWriteChains.remove(key);
      }
    });
    return completer.future;
  }

  Future<void> prepareCache() async {
    _cacheDir = Directory('${_dir!.path}/chapters');
    if (!await _cacheDir!.exists()) await _cacheDir!.create(recursive: true);
  }

  String _bookKey(ShelfItem item) => _stableHash(item.book.id);

  /// 缓存分组里的 bookKey → 书架上的那本书（已移出书架时为 null）。
  /// 下载管理页要「分享整本」就得拿回完整的 ShelfItem。
  ///
  /// 走索引表，O(1)；以前是每帧线性扫全书架 + 逐本 `_stableHash`。
  ShelfItem? shelfItemForKey(String bookKey) =>
      (_keyIndex ??= _indexShelf(_bookKey))[bookKey];

  File _chapterFile(ShelfItem item, int index) =>
      File('${_cacheDir!.path}/${_bookKey(item)}_$index.txt');

  /// 图片化章节的正文图目录：`files/chapters/img/<bookKey>_<index>/`。
  ///
  /// 图片章（刺猬猫 VIP 章）正文是一整页 800×1900 的 PNG，实测 115 KB。
  /// 塞进 `.txt` 缓存有两处硬伤：正文缓存被撑到几百兆；导出 / 分享 /
  /// 朗读那条链路全按「一行一段的纯文本」处理，base64 会被当成正文念出来。
  /// 所以正文里只留一行 `image://<章号>` 引用，PNG 单独落盘。
  Directory? _imgRoot;

  Future<void> prepareImageCache() async {
    _imgRoot = Directory('${_dir!.path}/chapters/img');
    if (!await _imgRoot!.exists()) await _imgRoot!.create(recursive: true);
  }

  Directory? _imageDir(ShelfItem item, int index) => _imgRoot == null
      ? null
      : Directory('${_imgRoot!.path}/${_bookKey(item)}_$index');

  /// 图片章缓存占用（设置页「下载」一行要对得上下载管理页的总量）。
  ///
  /// 返回「章数 + 字节」：一章一个目录，目录里是若干张 PNG。整本扫一遍。
  Future<({int count, int bytes})> chapterImageCacheStat() async {
    final root = _imgRoot;
    if (root == null || !await root.exists()) return (count: 0, bytes: 0);
    var count = 0;
    // 先收齐文件再分批并发 stat，避免几百张图逐个 await 串成一条长 IO。
    final files = <File>[];
    await for (final dir in root.list()) {
      if (dir is! Directory) continue;
      count++; // 一个目录 = 一章
      await for (final f in dir.list()) {
        if (f is File) files.add(f);
      }
    }
    final bytes = await _sumBytes(files);
    return (count: count, bytes: bytes);
  }

  // 同时最多 32 个文件请求。扫描时被清理的文件按零字节处理。
  static Future<int> _sumBytes(List<File> files) async {
    var total = 0;
    for (var i = 0; i < files.length; i += 32) {
      final sizes = await Future.wait([
        for (var j = i; j < i + 32 && j < files.length; j++)
          files[j].length().catchError((_) => 0),
      ]);
      for (final size in sizes) {
        total += size;
      }
    }
    return total;
  }

  /// 猜图片格式，只用于挑文件后缀。
  ///
  /// 图片章的 PNG 全是站点生成的，但**轻小说文库 / EPUB 的插图多为 JPEG**，
  /// 一律存成 `.png` 会让字节与后缀不符：`Image.file` 靠内容嗅探所以能显示，
  /// 但导出 / 分享 / 上传按后缀给 MIME 的下游会拿到错误的类型。
  static String imageExtOf(List<int> bytes) {
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return 'png';
  }

  /// 写一章的正文图（一页一张，文件名是页序号）。
  ///
  /// 【v1.26.27】只收 `looksLikeImage` 认得的真图（封面那边早就这么干了）。
  /// 站点图床 / 风控页也常回 HTTP 200 + HTML，老实现照存不误：`readChapterImages`
  /// 按 `.png` 后缀挑文件，于是这坨 HTML 被阅读页当插图渲染 —— 破图，而且
  /// 每次重下都命中盘上那份垃圾，永不自愈。写盘前按魔数挡一道，读的时候再
  /// 自愈（见 [readChapterImages]）。
  ///
  /// 过滤后**紧密重新编号**。阅读页是按下标取的（`files[idx]`，见
  /// `reader_page._figureFile`），留洞会越界或错位；而正常链路里上游
  /// （文库 `_attachImages`、刺猬猫图片章）已经在取图阶段就把废图剔掉了，
  /// 这里收到的本就是「全是真图」的密集列表，压缩等于原样。
  Future<bool> writeChapterImages(
    ShelfItem item,
    int index,
    List<List<int>> pages,
  ) async {
    final dir = _imageDir(item, index);
    if (dir == null || pages.isEmpty) return false;
    final good = <List<int>>[
      for (final p in pages)
        if (p.isNotEmpty && looksLikeImage(p)) p,
    ];
    // 全是垃圾就不建目录：下次还能重试（建个空目录只会让人以为「已下载」）
    if (good.isEmpty) return false;
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
      // 先记下已有文件名：写完新图后统一删掉这次没写到的旧文件（正文换源 /
      // 重下后页数变少时，旧的 3.png、4.png… 不能继续留在目录里被读出来）。
      final existing = <String>[];
      await for (final e in dir.list()) {
        if (e is File) existing.add(_baseName(e.path));
      }
      final written = <String>{};
      for (var i = 0; i < good.length; i++) {
        final ext = imageExtOf(good[i]);
        final keep = '$i.$ext';
        await atomicWriteBytes(File('${dir.path}/$keep'), good[i]);
        written.add(keep);
      }
      for (final name in existing) {
        if (written.contains(name)) continue;
        try {
          await File('${dir.path}/$name').delete();
        } catch (_) {}
      }
      markCacheContentChanged();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 读一章的正文图；没下载过返回 null。
  ///
  /// 【v1.26.27】读到不像图的文件（旧版本落下的 HTML 错误页 / 风控页）当场删掉并
  /// 跳过 —— 这就是自愈：升级后再打开这一章，垃圾不会再被当插图渲染，下次
  /// 重新下载也不会把盘上那份垃圾当成「已存在」。只读文件头十几字节判魔数，
  /// 大图也不会整份读进来。
  Future<List<File>?> readChapterImages(ShelfItem item, int index) async {
    final dir = _imageDir(item, index);
    if (dir == null || !await dir.exists()) return null;
    final files = <File>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = _baseName(e.path).toLowerCase();
      if (name.endsWith('.png') ||
          name.endsWith('.jpg') ||
          name.endsWith('.jpeg') ||
          name.endsWith('.webp') ||
          name.endsWith('.gif')) {
        if (await _fileLooksLikeImage(e)) {
          files.add(e);
        } else {
          // 脏文件（HTTP 200 + HTML 被存成了 .png）：删掉，别让它一直挡住重下
          try {
            await e.delete();
            markCacheContentChanged();
          } catch (_) {}
        }
      }
    }
    if (files.isEmpty) return null;
    files.sort((a, b) {
      final na = int.tryParse(_baseName(a.path).split('.').first) ?? 0;
      final nb = int.tryParse(_baseName(b.path).split('.').first) ?? 0;
      return na.compareTo(nb);
    });
    return files;
  }

  /// 只读文件头判魔数，避免把整张大图读进内存。任何异常一律判否。
  static Future<bool> _fileLooksLikeImage(File f) async {
    try {
      final raf = await f.open();
      try {
        final head = await raf.read(16);
        return looksLikeImage(head);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  Future<void> clearChapterImages(ShelfItem item, int index) async {
    final dir = _imageDir(item, index);
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
        markCacheContentChanged();
      } catch (_) {}
    }
  }

  /// 只取一章的正文**原文**，不切段。
  ///
  /// 【与 [readCached] / [readLocalChapter] 的差别只在「不切段」】
  /// 全书搜索的第一遍只关心「这章里有没有这个词」，`contains` 一次就够；
  /// 切行只有命中那几章才需要。3000 章的书实测这一步省掉 300ms，还少建
  /// 三十六万个短字符串 —— 手机上的分配与 GC 比桌面贵得多。
  ///
  /// 本地书读 `files/books/<key>/<i>.txt`，书源书读章节缓存。没有这章时
  /// 返回 null（文件不存在、读不出来、或者全是空白）。
  Future<String?> readChapterRaw(ShelfItem item, int index) async {
    try {
      final File f;
      if (item.book.isLocal) {
        final root = _localRoot;
        final key = localKeyOf(item.book.bookUrl);
        if (root == null || key.isEmpty || index < 0) return null;
        f = File('${root.path}/$key/$index.txt');
      } else {
        if (_cacheDir == null) return null;
        f = _chapterFile(item, index);
      }
      // 不用先 exists()：多一次 stat 换来的只是「少抛一次异常」，
      // 而每章都要付这次 stat（3000 章就是 3000 次系统调用）。
      final t = await f.readAsString();
      return t.trim().isEmpty ? null : t;
    } catch (_) {
      // 文件被删 / 权限 / 编码坏了：这一章当作没下载，不要让整次搜索失败
      return null;
    }
  }

  /// 读章节正文。
  ///
  /// 缓存里形如 `image://<章号>` 的一行是图片章的引用：真实的 PNG 在
  /// [readChapterImages] 那边，这里保持引用原样返回，由阅读器决定怎么渲染。
  /// 之前把 base64 直接写进同一条缓存的做法已经废弃，旧缓存仍然可读
  /// （`image://` 后面跟的不再是章号而是整段 base64时也一样能解析）。
  Future<List<String>?> readCached(ShelfItem item, int index) async {
    if (_cacheDir == null) return null;
    final f = _chapterFile(item, index);
    if (!await f.exists()) return null;
    final t = await f.readAsString();
    if (t.trim().isEmpty) return null;
    return t.split('\n');
  }

  /// 写章节缓存。返回是否真的落盘成功——写失败必须让上层知道，
  /// 以前这里把异常吞了，下载「完成」了但盘上什么都没有，
  /// 于是「下完一本却识别不出已下载的章节」。
  ///
  /// 图片段落（正文里的 `image://…` 行）在这里把暂存的图落到
  /// `files/chapters/img/<bookKey>_<index>/`，正文只留引用行。
  /// 图写失败按整章失败处理：只剩引用的 `.txt` 会被 `hasCached` 认成
  /// 「已下载」，读的时候是空白页，比直接失败更难查。
  ///
  /// 【v1.26.7】支持**混排章节**：正文里文字与 `image://` 行交替出现
  /// （轻小说文库的章节插图、EPUB 正文插图都是这种排版）。以前只处理
  /// 「整章只有一行 `image://`」的纯图片章，混排章节的图永远落不了盘 ——
  /// 阅读页拿不到文件，只能显示「插图缺失」。
  Future<bool> writeCached(
    ShelfItem item,
    int index,
    List<String> lines,
  ) async {
    if (_cacheDir == null) return false;
    // 同书正在被批量清理临时缓存：等清理结束再落盘。
    final cleanGuard = _cacheCleanGuards[_bookKey(item)];
    if (cleanGuard != null) {
      try {
        await cleanGuard.future;
      } catch (_) {}
    }
    final slot = '${_bookKey(item)}#$index';
    bool valid() => _writeCommitValidators[slot]?.call() ?? true;
    Future<void> dropImages() async {
      try {
        await clearChapterImages(item, index);
      } catch (_) {}
    }

    Future<void> dropText() async {
      try {
        final f = _chapterFile(item, index);
        if (await f.exists()) {
          await f.delete();
          markCacheContentChanged();
        }
      } catch (_) {}
    }

    try {
      if (!valid()) return false;
      final imageLines = hasImageLine(lines);
      if (imageLines) {
        if (!await _storeImageLines(item, index, lines)) return false;
        if (!valid()) {
          await dropImages();
          return false;
        }
      }
      if (!valid()) {
        if (imageLines) await dropImages();
        return false;
      }
      // 原子写：先落 `.tmp` 再改名。并发写同一章（阅读页预取 + 下载）时
      // 直接 `writeAsString` 有可能让读的那一边拿到「写了一半」的正文，
      // 那就是一章永久残缺 —— 阅读页看到半章、导出也是半章，而且它
      // 长度非 0，`hasCached` 认它是已下载，不会重下。
      // 目录扫描按 `<bookKey>_<index>.txt` 精确取号，`.tmp` 会被跳过。
      final f = _chapterFile(item, index);
      await atomicWriteString(f, lines.join('\n'));
      if (!valid()) {
        // 提交期间被清缓存 / 换目录 / 更新的请求顶掉：把刚写的这一份撤掉，
        // 别让它冒充当前缓存。写入锁还在手里，不会误删新请求的内容。
        await dropText();
        if (imageLines) await dropImages();
        return false;
      }
      // 多了一章缓存，之前估的字数就偏小了，清掉让它下次重算
      forgetWordCount(item);
      final ok = await hasCached(item, index);
      if (ok) markCacheContentChanged();
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// 带版本/请求有效性校验的写缓存入口：同一章写入串行，写前、图片落盘后、
  /// 正文提交前后都会调用 [stillValid] 与版本核对；任何一步发现已过期就
  /// 撤掉本次写入并返回 false。
  ///
  /// 具体写文件仍走虚方法 [writeCached]：测试里覆写 [writeCached] 的假 App
  /// 仍然能截住写盘，而真实 App 通过 [_writeCommitValidators] 在提交前核对。
  final Map<String, bool Function()> _writeCommitValidators =
      <String, bool Function()>{};

  Future<bool> writeCachedGuarded(
    ShelfItem item,
    int index,
    List<String> lines, {
    String? expectedVersion,
    bool Function()? stillValid,
  }) {
    if (_cacheDir == null) return writeCached(item, index, lines);
    final key = _bookKey(item);
    final slot = '$key#$index';
    return _withCacheWriteLock(slot, () async {
      bool valid() =>
          (expectedVersion == null ||
              cacheVersionOf(item, index) == expectedVersion) &&
          (stillValid?.call() ?? true);
      if (!valid()) return false;
      final prev = _writeCommitValidators[slot];
      _writeCommitValidators[slot] = valid;
      try {
        final ok = await writeCached(item, index, lines);
        if (!ok) return false;
        if (!valid()) {
          try {
            final f = _chapterFile(item, index);
            if (await f.exists()) await f.delete();
          } catch (_) {}
          if (hasImageLine(lines)) {
            try {
              await clearChapterImages(item, index);
            } catch (_) {}
          }
          markCacheContentChanged();
          return false;
        }
        return true;
      } finally {
        if (prev == null) {
          _writeCommitValidators.remove(slot);
        } else {
          _writeCommitValidators[slot] = prev;
        }
      }
    });
  }

  /// 把正文里的 `image://` 行对应的图落盘，返回是否成功。
  ///
  /// 两类标记共用一个落盘目录，按「正文里出现的顺序」统一编号，
  /// 这样 `readChapterImages` 按文件名数字排序的结果与正文顺序一致。
  /// - `image://<章号>`（纯图片章，刺猬猫）：图在 [PendingChapterImages] 里；
  /// - `image://<章键>:<序号>`（混排章，轻小说文库 / EPUB）：按章键取，
  ///   序号是取图时定下的（见 `WenkuRepository._attachImages`）。
  Future<bool> _storeImageLines(
    ShelfItem item,
    int index,
    List<String> lines,
  ) async {
    // 已经落过盘（重复写同一章 / 打开已下载的书）就不再覆盖：
    // 重写会把「图已被清理」的章写坏，也会让图顺序在新旧正文间错位
    final existing = await readChapterImages(item, index);
    final tags = <String>[];
    for (final line in lines) {
      if (isImageLine(line)) tags.add(imageLineTag(line));
    }

    final pages = <List<int>>[];
    final seenGroups = <String>{};
    for (final tag in tags) {
      final group = imageGroupKey(tag);
      // 同一章的图暂存在一条记录里，取一次就够；重复 take 只会拿到 null
      if (seenGroups.add(group)) {
        final stored = PendingChapterImages.take(group);
        if (stored != null && stored.isNotEmpty) pages.addAll(stored);
      }
    }
    if (pages.isEmpty) {
      // 没有新图可取：要么是别人存过（旧缓存 / 已下载），要么是取图失败。
      // 有旧图就沿用它（重写同一章不该把已落盘的图弄丢）；
      // 一张都没有则整章失败 —— 留一个引用行会读出空白页。
      return existing != null && existing.isNotEmpty;
    }
    return writeChapterImages(item, index, pages);
  }

  Future<int> cachedCount(ShelfItem item) async =>
      (await cachedIndexSet(item)).length;

  // ---------- 字数（书架筛选用） ----------

  /// 书源没给字数的书，按「已下载章节缓存的字节数 ÷ 3」估一个中文字数。
  ///
  /// 为什么不全靠书源：老书 / 自建源常常不写字数规则，筛选面板里点了「20 万以上」
  /// 一本都不出来，等于没做这个功能。已下载的章节是手上最实在的数据。
  /// key 是 `book.id`，单位「万字」，与 [shelfWordWan] 同口径。
  final Map<String, double> _wordFallbackWan = <String, double>{};

  double? wordFallbackWan(Book b) => _wordFallbackWan[b.id];

  /// 一次只收集缺字数的书。文件消失或目录不可读时不覆盖现有估算。
  Future<Map<String, List<File>>> _wordFiles(Set<String> keys) async {
    final files = <String, List<File>>{};
    final dir = _cacheDir;
    if (dir == null || keys.isEmpty) return files;
    try {
      await for (final e in dir.list()) {
        if (e is! File || !e.path.endsWith('.txt')) continue;
        final start = e.path.lastIndexOf(Platform.pathSeparator) + 1;
        final cut = e.path.lastIndexOf('_');
        if (cut <= start) continue;
        final key = e.path.substring(start, cut);
        if (keys.contains(key)) (files[key] ??= <File>[]).add(e);
      }
    } catch (_) {}
    return files;
  }

  Future<double?> downloadedWordWan(ShelfItem item) async {
    final key = _bookKey(item);
    final files = (await _wordFiles({key}))[key];
    if (files == null) return null;
    final bytes = await _sumBytes(files);
    return bytes > 0 ? bytes / 30000 : null;
  }

  bool _wordsScanning = false;
  final Set<String> _wordCountBusy = <String>{};
  final List<String> _wordCountExtra = <String>[];
  int debugWordScanSections = 0;

  /// 给书架里「书源没写字数」的书补一份估算字数，补到就通知界面重排。
  ///
  /// [onlyIds] 给定时只算当前可见/近屏窗口里的书（书架首屏和滚动停稳时传入），
  /// 不再无条件把整架几百本一次扫完；不传才处理整个书架。
  ///
  /// 目录只列一次，书按每片 16 本切开、片间让出事件循环，结果写进
  /// [_wordFallbackWan] 缓存，下次只剩真正缺的。扫描中再次调用不会另起一轮：
  /// 已在算的书直接跳过，新出现的可见书并入当前轮。
  Future<void> ensureWordCounts({Iterable<String>? onlyIds}) async {
    final dir = _cacheDir;
    if (dir == null) return;
    final byId = <String, ShelfItem>{for (final it in shelf) it.book.id: it};
    final targets = <String>[];
    final seen = <String>{};
    void consider(String id) {
      final it = byId[id];
      if (it == null) return;
      if (shelfWordWan(it.book.wordCount) != null) return;
      if (_wordFallbackWan.containsKey(id)) return;
      if (_wordCountBusy.contains(id) || !seen.add(id)) return;
      targets.add(id);
    }

    if (onlyIds == null) {
      for (final it in shelf) {
        consider(it.book.id);
      }
    } else {
      for (final id in onlyIds) {
        consider(id);
      }
    }
    if (targets.isEmpty) return;
    if (_wordsScanning) {
      for (final id in targets) {
        if (!_wordCountExtra.contains(id)) _wordCountExtra.add(id);
      }
      return;
    }

    _wordsScanning = true;
    _wordCountBusy.addAll(targets);
    final pending = Queue<String>.of(targets);
    try {
      var files = await _wordFiles({for (final id in pending) _stableHash(id)});
      while (pending.isNotEmpty) {
        final slice = <String>[];
        while (pending.isNotEmpty && slice.length < 16) {
          slice.add(pending.removeFirst());
        }
        var changed = false;
        for (final id in slice) {
          final fs = files[_stableHash(id)];
          if (fs != null) {
            final bytes = await _sumBytes(fs);
            if (bytes > 0) {
              _wordFallbackWan[id] = bytes / 30000;
              changed = true;
            }
          }
          _wordCountBusy.remove(id);
        }
        debugWordScanSections++;
        if (changed) notifyListeners();
        if (_wordCountExtra.isNotEmpty) {
          final extra = <String>[];
          for (final id in _wordCountExtra) {
            if (_wordFallbackWan.containsKey(id)) continue;
            if (_wordCountBusy.add(id)) extra.add(id);
          }
          _wordCountExtra.clear();
          if (extra.isNotEmpty) {
            final more = await _wordFiles({
              for (final id in extra) _stableHash(id),
            });
            files.addAll(more);
            pending.addAll(extra);
          }
        }
        if (pending.isNotEmpty) await Future<void>.delayed(Duration.zero);
      }
    } finally {
      _wordCountBusy.clear();
      _wordCountExtra.clear();
      _wordsScanning = false;
    }
  }

  /// 下载/删除章节后字数会变，清掉这一本的估算让它下次重算。
  void forgetWordCount(ShelfItem item) => _wordFallbackWan.remove(item.book.id);

  /// 清掉一章的缓存（`.txt` + 图片章的 PNG 目录）。
  ///
  /// 「重新下载本章」必须先调这个再重新 `loadContent`：只删图不删 `.txt`，
  /// 正文缓存里那行 `image://` 引用还在，下一次 `readCached` 直接命中，
  /// 按钮按了等于没按。
  Future<void> clearChapterCache(ShelfItem item, int index) async {
    _bumpChapterCacheVersion(item, index);
    await clearChapterImages(item, index);
    final dir = _cacheDir;
    if (dir == null) return;
    try {
      final f = _chapterFile(item, index);
      if (await f.exists()) {
        await f.delete();
        markCacheContentChanged();
      }
    } catch (_) {}
  }

  Future<void> clearCache(ShelfItem item) async {
    _bumpBookCacheVersion(item);
    if (_cacheDir == null) return;
    forgetWordCount(item);
    final prefix = '${_bookKey(item)}_';
    var changed = false;
    await for (final e in _cacheDir!.list()) {
      if (e is File &&
          e.path.split(Platform.pathSeparator).last.startsWith(prefix)) {
        try {
          await e.delete();
          changed = true;
        } catch (_) {}
      }
    }
    // 图片章的 PNG 不在 `_cacheDir` 里，而是一章一个目录放在 `chapters/img/`。
    // 只删 `.txt` 会留下一整本几百兆的孤儿图，而且下次重新下载时
    // `writeCached` 会把旧图当成「已经存过」直接跳过，等于清缓存清不掉。
    final imgRoot = _imgRoot;
    if (imgRoot != null && await imgRoot.exists()) {
      await for (final e in imgRoot.list()) {
        if (e is Directory &&
            e.path.split(Platform.pathSeparator).last.startsWith(prefix)) {
          try {
            await e.delete(recursive: true);
            changed = true;
          } catch (_) {}
        }
      }
    }
    if (changed) markCacheContentChanged();
  }

  /// 清除「只在历史里读过、没加入书架」的书的临时缓存：
  /// 正文 txt、图片章目录、漫画章节缓存、下载清单。
  ///
  /// 保留章节表 `toc/` 与历史记录本身，这样从历史重新打开仍能按上次进度续读，
  /// 只是正文需要重新拉取；避免把用户的历史进度也当成缓存清掉。
  Future<void> clearEphemeralBookCache(Book book) async {
    final stub = ShelfItem(book: book);
    final key = _bookKey(stub);
    var changed = false;
    try {
      await clearCache(stub);
      changed = true;
    } catch (_) {}
    try {
      await clearComicGroup(key);
      changed = true;
    } catch (_) {}
    if (_cacheDir != null) {
      try {
        final m = _manifestOf(key);
        if (await m.exists()) {
          await m.delete();
          changed = true;
        }
      } catch (_) {}
    }
    if (changed) markCacheContentChanged();
  }

  static final RegExp _kChapterCacheNameRe = RegExp(
    r'^([0-9a-f]+)_(\d+)\.txt$',
  );
  static final RegExp _kImageDirNameRe = RegExp(r'^([0-9a-f]+)_(\d+)$');

  /// 临时书清理的**只读**清单（性能卡 B1）。
  ///
  /// [keys] 是待清理书的缓存键集合。只遍历一次正文根 `chapters/` 与图片章根
  /// `chapters/img/`，用精确文件名集合命中候选书；不跟随符号链接；只认
  /// 当前命名 `<bookKey>_<数字>.txt` 与 `<bookKey>_<数字>` 图片目录，
  /// `.tmp`、畸形名、相似前缀、目录本身、链接一律不碰。漫画组
  /// `<comicRoot>/<key>/` 与下载清单 `dl_<key>.json` 走确定路径逐个确认。
  /// [keys] 为空时 0 次枚举。
  Future<EphemeralCachePlan> planEphemeralCacheClear(Set<String> keys) async {
    final plan = EphemeralCachePlan();
    if (keys.isEmpty) return plan;
    final dir = _cacheDir;
    if (dir != null && await dir.exists()) {
      debugCacheRootScans++;
      await for (final e in dir.list(followLinks: false)) {
        debugCacheScanEntries++;
        if (e is! File) continue;
        final name = _baseName(e.path);
        final m = _kChapterCacheNameRe.firstMatch(name);
        if (m == null) continue;
        final key = m.group(1)!;
        if (!keys.contains(key)) continue;
        (plan.chapterFiles[key] ??= <String>[]).add(name);
      }
      for (final key in keys) {
        final p = '${dir.path}${Platform.pathSeparator}dl_$key.json';
        if (await FileSystemEntity.type(p, followLinks: false) ==
            FileSystemEntityType.file) {
          plan.manifests.add(key);
        }
      }
    }
    final imgRoot = _imgRoot;
    if (imgRoot != null && await imgRoot.exists()) {
      debugCacheRootScans++;
      await for (final e in imgRoot.list(followLinks: false)) {
        debugCacheScanEntries++;
        if (e is! Directory) continue;
        final name = _baseName(e.path);
        final m = _kImageDirNameRe.firstMatch(name);
        if (m == null) continue;
        final key = m.group(1)!;
        if (!keys.contains(key)) continue;
        (plan.imageDirs[key] ??= <String>[]).add(name);
      }
    }
    final comicRoot = _comicRoot;
    if (comicRoot != null && await comicRoot.exists()) {
      for (final key in keys) {
        final p = '${comicRoot.path}${Platform.pathSeparator}$key';
        if (await FileSystemEntity.type(p, followLinks: false) ==
            FileSystemEntityType.directory) {
          plan.comicGroups.add(key);
        }
      }
    }
    return plan;
  }

  /// 按只读清单删除，逐本重新核对授权并按结果分类回报（性能卡 B1）。
  ///
  /// - [canProceed]：调用方给出的「现在仍允许删」判据（最新历史时间、在架、
  ///   活跃、下载中……）。它在**每一次删除前**都会重新调用；异步等待期间
  ///   情况变了就立刻停下，这一本记 deferred，留待下一轮。
  /// - [isBusy]：额外的占用判据（例如后台下载任务在跑）；在途缓存写入由
  ///   [isCacheWritingFor] 自动检查。
  /// - 删除阶段这本书持有清理保护 [Completer]，同书新的缓存写入会等它结束；
  ///   清理开始前已有在途写入的书写记为 deferred。
  /// - 删除失败（权限 / 占用）不会吞掉，记入 [EphemeralClearReport.failedKeys]；
  ///   只有整本全部成功才进 [EphemeralClearReport.clearedKeys]，由调用方决定
  ///   是否写入「已清理」标记。
  Future<EphemeralClearReport> executeEphemeralCacheClear(
    EphemeralCachePlan plan,
    Set<String> keys, {
    bool Function(String key)? canProceed,
    bool Function(String key)? isBusy,
  }) async {
    final report = EphemeralClearReport();
    final cacheDir = _cacheDir;
    final imgRoot = _imgRoot;
    final comicRoot = _comicRoot;
    final sep = Platform.pathSeparator;
    for (final key in keys) {
      // 这一段没有 await：检查 + 登记保护在同一次事件循环里完成，
      // 期间不会有新的同书写入挤进来。
      if (_cacheCleanGuards.containsKey(key) ||
          isCacheWritingFor(key) ||
          (isBusy?.call(key) ?? false) ||
          (canProceed != null && !canProceed(key))) {
        report.deferredKeys.add(key);
        continue;
      }
      _cacheCleanGuards[key] = Completer<void>();
      var failed = false;
      var deferred = false;

      Future<void> deleteOne(String path, {required bool dir}) async {
        if (deferred || failed) return;
        if (canProceed != null && !canProceed(key)) {
          deferred = true;
          return;
        }
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) return;
        // 类型对不上（被换成链接 / 目录变成文件等）：更保守地跳过，不算失败。
        if (dir
            ? type != FileSystemEntityType.directory
            : type != FileSystemEntityType.file) {
          return;
        }
        try {
          final hook = debugDeleteOverride;
          if (hook != null) {
            await hook(path, dir);
          } else if (dir) {
            await Directory(path).delete(recursive: true);
          } else {
            await File(path).delete();
          }
          report.deletedEntries++;
        } catch (_) {
          failed = true;
          report.failures.add(path);
        }
      }

      try {
        if (cacheDir != null) {
          for (final name in plan.chapterFiles[key] ?? const <String>[]) {
            await deleteOne('${cacheDir.path}$sep$name', dir: false);
          }
          if (plan.manifests.contains(key)) {
            await deleteOne('${cacheDir.path}${sep}dl_$key.json', dir: false);
          }
        }
        if (imgRoot != null) {
          for (final name in plan.imageDirs[key] ?? const <String>[]) {
            await deleteOne('${imgRoot.path}$sep$name', dir: true);
          }
        }
        if (comicRoot != null && plan.comicGroups.contains(key)) {
          await deleteOne('${comicRoot.path}$sep$key', dir: true);
        }
      } finally {
        _cacheCleanGuards.remove(key)?.complete();
      }
      if (failed) {
        report.failedKeys.add(key);
      } else if (deferred) {
        report.deferredKeys.add(key);
      } else {
        report.clearedKeys.add(key);
        // 清完推进整本版本，挡住在途请求把旧正文再写回来。
        _bookCacheEpoch[key] = (_bookCacheEpoch[key] ?? 0) + 1;
      }
    }
    if (report.deletedEntries > 0) markCacheContentChanged();
    return report;
  }

  /// 列出缓存清单，按书分组。书已移出书架时仍会列出（orphan = true）。
  Future<List<CachedBookGroup>> listCache() async {
    if (_cacheDir == null) return const [];
    final byKey = <String, List<CachedChapter>>{};

    // 先一遍 list 把「文件 + 大小」收下来（File.length 是异步 stat，几千个
    // 文件逐个 await 会串成一条几千次的 IO 往返，下载管理页一打开就转半天
    // 圈）。收集后再并发取长度，把墙钟时间压到一批里。
    final files = <(String, int, File)>[];
    await for (final e in _cacheDir!.list()) {
      if (e is! File) continue;
      final name = e.path.split(Platform.pathSeparator).last;
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      final sep = stem.lastIndexOf('_');
      if (sep <= 0) continue;
      final key = stem.substring(0, sep);
      final idx = int.tryParse(stem.substring(sep + 1));
      if (idx == null) continue;
      files.add((key, idx, e));
    }

    // 手动下载清单：一本书一个 json、量很少，一次并发读完。
    // 只读书架上还认得的那些键，孤儿清单（书已删）不读也不清。
    final dlByKey = <String, Set<int>>{};
    await Future.wait(
      {for (final t in files) t.$1}
          .map((k) async => dlByKey[k] = await downloadedOfKey(k)),
    );

    // 分批（每批 64）并发 stat：既不会一次开出几千个 Future，又比逐个 await
    // 快一个量级。单文件取长度失败按 0 处理，不影响其余清单。
    //
    // 【v1.26.30】同一批里顺手把 mtime 也取回来（`stat` 一次给长度和时间，
    // 不用再多一轮 IO）—— 下载管理页按「最近下载」排序就靠它。
    const batch = 64;
    final mtimeByKey = <String, int>{};
    for (var start = 0; start < files.length; start += batch) {
      final end = (start + batch).clamp(0, files.length);
      final chunk = files.sublist(start, end);
      final stats = await Future.wait(
        chunk.map((t) async {
          try {
            final st = await t.$3.stat();
            return (st.size, st.modified.millisecondsSinceEpoch);
          } catch (_) {
            return (0, 0);
          }
        }),
      );
      for (var j = 0; j < chunk.length; j++) {
        final (key, idx, f) = chunk[j];
        final (len, mtime) = stats[j];
        byKey
            .putIfAbsent(key, () => [])
            .add(
              CachedChapter(
                bookKey: key,
                index: idx,
                path: f.path,
                bytes: len,
                bookName: '',
                chapterName: '',
                downloaded: dlByKey[key]?.contains(idx) ?? false,
              ),
            );
        if (mtime > (mtimeByKey[key] ?? 0)) mtimeByKey[key] = mtime;
      }
    }

    final groups = <CachedBookGroup>[];
    for (final entry in byKey.entries) {
      final item = shelfItemForKey(entry.key);
      final chapters = entry.value..sort((a, b) => a.index.compareTo(b.index));
      final filled = chapters.map((c) {
        final chName = (item != null && c.index < item.chapters.length)
            ? item.chapters[c.index].name
            : '第 ${c.index + 1} 章';
        return c.copyWith(
          bookName: item?.book.name ?? '已移出书架',
          chapterName: chName,
        );
      }).toList();
      groups.add(
        CachedBookGroup(
          bookKey: entry.key,
          bookName: item?.book.name ?? '已移出书架',
          orphan: item == null,
          chapters: filled,
          lastDownloadedAt: mtimeByKey[entry.key] ?? 0,
        ),
      );
    }
    // 【v1.26.30】最近下载的排前面。用户要的就是这个顺序：
    // 刚下的那一本在顶上，很久以前下的沉到下面。时间相同（同一批导入）
    // 再按书名稳定排序，避免每次刷新顺序跳动。
    groups.sort((a, b) {
      final d = b.lastDownloadedAt.compareTo(a.lastDownloadedAt);
      return d != 0 ? d : a.bookName.compareTo(b.bookName);
    });
    return groups;
  }

  /// 按文件路径精确删除，用于缓存管理页的勾选删除。
  Future<int> deleteCacheFiles(Iterable<String> paths) async {
    var n = 0;
    // 被删掉的文件要同步从「手动下载」清单里去掉：文件都不在了，清单还留着
    // 就是脏数据，下次同一章被顺手缓存回来会被错当成「刻意下的」。
    final removed = <String, Set<int>>{};
    for (final p in paths) {
      try {
        final f = File(p);
        if (await f.exists()) {
          await f.delete();
          n++;
          final stem = p
              .split(Platform.pathSeparator)
              .last
              .replaceAll('.txt', '');
          final sep = stem.lastIndexOf('_');
          final idx = sep > 0 ? int.tryParse(stem.substring(sep + 1)) : null;
          if (sep > 0 && idx != null) {
            removed.putIfAbsent(stem.substring(0, sep), () => {}).add(idx);
          }
        }
      } catch (_) {}
    }
    for (final e in removed.entries) {
      await _pruneDownloaded(e.key, e.value);
    }
    if (n > 0) markCacheContentChanged();
    return n;
  }

  // ---------- 手动下载清单（v1.26.49） ----------

  /// `chapters/dl_<书键>.json`。名字里带 `_`，会被 [listCache] 的
  /// `<书键>_<章号>` 规则扫到，但章号解析失败自然被跳过。
  File _manifestOf(String key) => File('${_cacheDir!.path}/dl_$key.json');

  /// 这本书里哪些章是用户**主动下载**的（不是翻书时顺手缓存的）。
  Future<Set<int>> downloadedOfKey(String key) async {
    if (_cacheDir == null) return <int>{};
    try {
      final f = _manifestOf(key);
      if (!await f.exists()) return <int>{};
      return parseDownloadManifest(await f.readAsString());
    } catch (_) {
      return <int>{};
    }
  }

  Future<Set<int>> downloadedIndexSet(ShelfItem item) =>
      downloadedOfKey(_bookKey(item));

  /// 给这些章打上「手动下载」记号。已记过的不会再写盘。
  Future<void> markDownloaded(ShelfItem item, Iterable<int> indexes) async {
    if (_cacheDir == null) return;
    final key = _bookKey(item);
    final add = indexes.where((i) => i >= 0).toSet();
    if (add.isEmpty) return;
    final cur = await downloadedOfKey(key);
    if (add.every(cur.contains)) return;
    await _writeManifest(key, cur..addAll(add));
  }

  Future<void> _pruneDownloaded(String key, Set<int> gone) async {
    final cur = await downloadedOfKey(key);
    if (cur.isEmpty) return;
    final left = cur.difference(gone);
    if (left.length == cur.length) return;
    if (left.isEmpty) {
      try {
        await _manifestOf(key).delete();
      } catch (_) {}
      return;
    }
    await _writeManifest(key, left);
  }

  Future<void> _writeManifest(String key, Set<int> idx) async {
    try {
      final f = _manifestOf(key);
      await atomicWriteString(f, encodeDownloadManifest(idx));
    } catch (_) {}
  }

  // ---------- 导出 / 分享 ----------

  /// 这一章是不是已经落盘了（只看文件在不在，不读内容）。
  ///
  /// 「分享时别重复下载」就靠它判断；[readCached] 会把整个文件读进来，
  /// 判断存在性用不着这么贵。
  ///
  /// 本地导入的书正文本来就在设备上，永远算「已下载」。
  Future<bool> hasCached(ShelfItem item, int index) async {
    if (item.book.isLocal) return index >= 0 && index < item.chapters.length;
    if (_cacheDir == null) return false;
    try {
      final f = _chapterFile(item, index);
      // 直接 length()：文件不存在会抛异常进 catch，省掉前面一次 exists() stat。
      return await f.length() > 0;
    } catch (_) {
      return false;
    }
  }

  /// 某一章已落盘的文件（没下载则为 null）。
  ///
  /// 注意不能复用 [hasCached]：本地导入的书永远算「已下载」，
  /// 但它并没有章节缓存文件，这里必须真的看一眼文件在不在，
  /// 否则导出时会拿到一个不存在的路径，拼出只有抬头的空 TXT。
  Future<File?> cachedFile(ShelfItem item, int index) async {
    if (_cacheDir == null) return null;
    try {
      final f = _chapterFile(item, index);
      if (await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  /// [cachedIndexSet] 的两个 I/O 入口。生产环境就是真实文件系统；测试换成
  /// 计数实现，用来证明「小范围预检不扫全库」（test/share_precheck_scope_test.dart）。
  @visibleForTesting
  static Stream<FileSystemEntity> Function(Directory dir) listChapterCache =
      listChapterCacheIo;
  @visibleForTesting
  static Future<int> Function(File file) chapterCacheLength =
      chapterCacheLengthIo;

  static Stream<FileSystemEntity> listChapterCacheIo(Directory dir) =>
      dir.list();
  static Future<int> chapterCacheLengthIo(File file) => file.length();

  /// 整本口径的 memo（D1 遗留项）：目录搜索的「正文可用范围」在缓存内容
  /// 不变时会被反复请求，每次都要枚举整个缓存目录。这里按书键缓存结果；
  /// 版本由 [cacheContentRevision] + 该书缓存 epoch + 缓存目录路径组成，
  /// 任一变化即视为 miss 并重新枚举。`only != null` 永不进 memo（分享预检
  /// 必须 0 枚举，只查目标文件）。上限 64 本，超出丢最早项。
  final Map<String, ({int rev, int epoch, String dir, Set<int> indices})>
  _cachedIndexMemo =
      <String, ({int rev, int epoch, String dir, Set<int> indices})>{};
  static const int _cachedIndexMemoCap = 64;

  /// 仅供测试观察整本 memo 的命中 / 未命中次数。
  @visibleForTesting
  int cachedIndexMemoHits = 0;
  @visibleForTesting
  int cachedIndexMemoMisses = 0;

  /// 小范围操作直接查目标文件，整本下载按目录筛选。零字节文件不能算成功。
  ///
  /// 分享 / 单章操作务必传 [only]：不传就枚举整个缓存目录（整本口径会按
  /// 缓存内容版本做 memo，见 [_cachedIndexMemo]）。
  Future<Set<int>> cachedIndexSet(ShelfItem item, {List<int>? only}) async {
    if (item.book.isLocal) {
      final n = item.chapters.length;
      if (only == null) return {for (var i = 0; i < n; i++) i};
      return {
        for (final i in only)
          if (i >= 0 && i < n) i,
      };
    }
    final dir = _cacheDir;
    final out = <int>{};
    if (dir == null) return out;
    final bookKey = _bookKey(item);
    final rev = cacheContentRevision.value;
    final epoch = _bookCacheEpoch[bookKey] ?? 0;
    if (only == null) {
      final hit = _cachedIndexMemo.remove(bookKey);
      if (hit != null &&
          hit.rev == rev &&
          hit.epoch == epoch &&
          hit.dir == dir.path) {
        cachedIndexMemoHits++;
        _cachedIndexMemo[bookKey] = hit; // 移到最近使用
        return Set<int>.of(hit.indices);
      }
    }
    final prefix = '${bookKey}_';
    final pending = <Future<int?>>[];
    Future<void> flush() async {
      out.addAll((await Future.wait(pending)).whereType<int>());
      pending.clear();
    }

    Future<int?> check(File file, int index) async {
      try {
        if (await chapterCacheLength(file) > 0) return index;
      } catch (_) {}
      return null;
    }

    if (only != null && only.length <= 32) {
      for (final i in only) {
        if (i >= 0) pending.add(check(File('${dir.path}/$prefix$i.txt'), i));
      }
    } else {
      final wanted = only?.toSet();
      try {
        await for (final e in listChapterCache(dir)) {
          if (e is! File) continue;
          final start = e.path.lastIndexOf(Platform.pathSeparator) + 1;
          if (!e.path.startsWith(prefix, start)) continue;
          final tail = e.path.substring(start + prefix.length);
          final i = int.tryParse(tail.replaceAll('.txt', ''));
          if (i == null || (wanted != null && !wanted.contains(i))) continue;
          pending.add(check(e, i));
          if (pending.length == 32) await flush();
        }
      } catch (_) {}
    }
    if (pending.isNotEmpty) await flush();
    if (only == null) {
      cachedIndexMemoMisses++;
      // 枚举期间缓存若被改写（版本 / epoch 变了）就不写 memo，避免把旧集合
      // 挂在新版本号上。
      if (cacheContentRevision.value == rev &&
          (_bookCacheEpoch[bookKey] ?? 0) == epoch) {
        _cachedIndexMemo[bookKey] = (
          rev: rev,
          epoch: epoch,
          dir: dir.path,
          indices: Set<int>.unmodifiable(out),
        );
        while (_cachedIndexMemo.length > _cachedIndexMemoCap) {
          _cachedIndexMemo.remove(_cachedIndexMemo.keys.first);
        }
      }
    }
    return out;
  }

  /// 用磁盘上已有的章节导出成 [format]。
  ///
  /// 分享优先走这里：内容就是用户已经下载下来的那份，不再联网重取。
  /// [parts] 每项是「章节标题 + 章节文件路径」，所以已经移出书架、
  /// 只剩缓存文件的书也能导出。
  Future<File> exportCached({
    required String bookName,
    required List<TxtPart> parts,
    String author = '',
    String sourceName = '',
    String intro = '',
    String? fileName,
    ExportFormat format = ExportFormat.txt,
    Uint8List? coverBytes,
    String coverName = 'cover.jpg',
  }) async {
    final shareDir = Directory('${_dir!.path}/share');
    if (!await shareDir.exists()) await shareDir.create(recursive: true);
    final safe = (fileName ?? bookName).replaceAll(_kBadFileNameRe, '_');
    final file = File('${shareDir.path}/$safe.${format.ext}');

    // 先把每段正文读出来，再交给纯函数渲染 —— 渲染层不碰文件系统，
    // 单测能直接比对字节，不必造临时目录。
    final chapters = <ExportChapter>[];
    for (final p in parts) {
      var text = p.text;
      if (text == null) {
        try {
          text = await File(p.path!).readAsString();
        } catch (_) {
          continue;
        }
      }
      if (text.trim().isEmpty) continue;
      chapters.add(ExportChapter(p.name, text));
    }

    final bytes = await renderExportAsync(
      format: format,
      bookName: bookName,
      chapters: chapters,
      author: author,
      sourceName: sourceName,
      intro: intro,
      coverBytes: coverBytes,
      coverName: coverName,
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// 导出指定的若干章（分享单章 / 多章 / 整本都走它）。
  ///
  /// 只导出**已经下载**的章：分享不该为了凑内容偷偷联网，
  /// 缺的部分由调用方先下完再来。
  Future<File> exportChapters(
    ShelfItem item,
    List<int> indexes, {
    ExportFormat format = ExportFormat.txt,
  }) async {
    final picks = <int>{
      for (final i in indexes)
        if (i >= 0 && i < item.chapters.length) i,
    }.toList()..sort();
    final parts = <TxtPart>[];
    for (final i in picks) {
      final f = await cachedFile(item, i);
      if (f != null) {
        parts.add(TxtPart.file(item.chapters[i].name, f.path));
        continue;
      }
      if (item.book.isLocal) {
        // 本地导入的书正文在私有目录里，直接读进来，不再复制进章节缓存
        final lines = await readLocalChapter(localKeyOf(item.book.bookUrl), i);
        if (lines.isNotEmpty) {
          parts.add(TxtPart.text(item.chapters[i].name, lines.join('\n')));
        }
      }
    }

    final String name;
    if (picks.length == 1) {
      name = '${item.book.name} - ${item.chapters[picks.first].name}';
    } else if (picks.length == item.chapters.length) {
      name = item.book.name;
    } else {
      name = '${item.book.name} - 第 ${picks.first + 1}-${picks.last + 1} 章';
    }
    // EPUB 的封面只有「整本」才有意义：单章 / 断章导出塞一张封面很奇怪。
    final whole = picks.length == item.chapters.length;
    return exportCached(
      bookName: item.book.name,
      author: item.book.author,
      sourceName: item.book.sourceName,
      intro: whole && format == ExportFormat.epub ? item.book.intro : '',
      parts: parts,
      fileName: name,
      format: format,
      coverBytes: whole ? await _coverFor(item) : null,
    );
  }

  /// 取封面字节（EPUB 用）。失败返回 null —— 没封面的 EPUB 仍然valid。
  Future<Uint8List?> _coverFor(ShelfItem item) async {
    final url = item.book.coverUrl;
    if (url.isEmpty) return null;
    try {
      if (url.startsWith('http')) return await Net.fetchBytes(url);
      final f = File(url);
      if (await f.exists()) return await f.readAsBytes();
    } catch (_) {}
    return null;
  }

  /// 兼容旧调用点：导出 TXT 的若干章。
  Future<File> exportTxtChapters(ShelfItem item, List<int> indexes) =>
      exportChapters(item, indexes);

  /// 生成 [format]。wholeBook=true 时导出全部已缓存章节。
  Future<File> exportBook(
    ShelfItem item, {
    required bool wholeBook,
    int? singleIndex,
    ExportFormat format = ExportFormat.txt,
  }) {
    final idx = singleIndex ?? item.chapterIndex;
    return exportChapters(
      item,
      wholeBook ? [for (var i = 0; i < item.chapters.length; i++) i] : [idx],
      format: format,
    );
  }

  /// 兼容旧调用点：生成 TXT。
  Future<File> exportTxt(
    ShelfItem item, {
    required bool wholeBook,
    int? singleIndex,
  }) => exportBook(item, wholeBook: wholeBook, singleIndex: singleIndex);

  // ---------- 漫画图片缓存 ----------

  Directory? _comicRoot;
  Directory? get comicRoot => _comicRoot;

  Future<void> prepareComicCache() async {
    _comicRoot = Directory('${_dir!.path}/comic');
    if (!await _comicRoot!.exists()) await _comicRoot!.create(recursive: true);
  }

  /// 一章漫画的图片目录：files/comic/<bookKey>/<index>/
  Directory _comicChapterDir(ShelfItem item, int index) =>
      Directory('${_comicRoot!.path}/${_bookKey(item)}/$index');

  /// 读已下载的章节图片（按文件名数字排序）
  ///
  /// 【v1.26.27】同 `readChapterImages`：读到不像图的文件当场删掉并跳过，
  /// 让漫画也不会把「HTTP 200 + HTML」的伪图当页面渲染，且下次重下能真正补上。
  Future<List<File>?> readCachedImages(ShelfItem item, int index) async {
    if (_comicRoot == null) return null;
    final dir = _comicChapterDir(item, index);
    if (!await dir.exists()) return null;
    final files = <File>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      if (await _fileLooksLikeImage(e)) {
        files.add(e);
      } else {
        try {
          await e.delete();
          markCacheContentChanged();
        } catch (_) {}
      }
    }
    if (files.isEmpty) return null;
    files.sort((a, b) {
      final na = int.tryParse(_baseName(a.path)) ?? 0;
      final nb = int.tryParse(_baseName(b.path)) ?? 0;
      return na.compareTo(nb);
    });
    return files;
  }

  /// 写一章的漫画图。
  ///
  /// 【v1.26.27】只收真图（魔数校验）；全垃圾就不建目录，让 `readCachedImages`
  /// 读到 null，下次还能重试 —— 与正文图同一条口径。
  Future<void> writeCachedImages(
    ShelfItem item,
    int index,
    List<List<int>> images,
  ) async {
    if (_comicRoot == null) return;
    final dir = _comicChapterDir(item, index);
    var wrote = 0;
    var dirReady = false;
    final written = <String>{};
    final existing = <String>[];
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is File) existing.add(_baseName(e.path));
      }
    }
    for (var i = 0; i < images.length; i++) {
      final b = images[i];
      if (b.isEmpty || !looksLikeImage(b)) continue;
      try {
        if (!dirReady) {
          if (!await dir.exists()) await dir.create(recursive: true);
          dirReady = true;
        }
        // 缓存图不需要逐张 fsync（一话几十上百张，flush:true 会等每次落盘）；
        // 正常写完后系统缓存仍可见，异常中断时 readCachedImages 也会校验魔数丢掉坏图。
        // 按实际写成功的张数紧密编号，别让过滤掉的废图留下编号空洞。
        final name = '$wrote';
        await File('${dir.path}/$name').writeAsBytes(b, flush: false);
        written.add(name);
        wrote++;
      } catch (_) {}
    }
    if (wrote == 0) {
      // 一张都没写成功、目录又是这次新建的空壳：删掉，别留一个空目录让后续
      // `readCachedImages` 白跑一趟（它本来就会返回 null，但空目录也是垃圾）。
      try {
        if (await dir.exists() && (await dir.list().isEmpty)) {
          await dir.delete();
        }
      } catch (_) {}
      return;
    }
    // 新图比旧缓存少（站点修图 / 换源 / 重下）时，把这次没写到的旧页清掉，
    // 否则多出来的旧图会被 readCachedImages 一起读出来接在新图后面。
    for (final name in existing) {
      if (written.contains(name)) continue;
      try {
        await File('${dir.path}/$name').delete();
      } catch (_) {}
    }
    if (wrote > 0) markCacheContentChanged();
  }

  /// 按书键删掉**单话**下载（不要求这本书还在书架）。
  ///
  /// 下载管理页里已移出书架的漫画也能逐话删除；删完最后一话顺手清掉空的
  /// 书目录，避免列表里残留一个 0 字节的空分组。
  Future<void> clearComicCacheAt(String bookKey, int index) async {
    final root = _comicRoot;
    if (root == null || bookKey.isEmpty) return;
    final dir = Directory('${root.path}/$bookKey/$index');
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
        markCacheContentChanged();
      } catch (_) {}
    }
    final parent = Directory('${root.path}/$bookKey');
    try {
      if (await parent.exists() && await parent.list().isEmpty) {
        await parent.delete();
      }
    } catch (_) {}
  }

  Future<void> clearComicCache(ShelfItem item, int index) async {
    if (_comicRoot == null) return;
    await clearComicCacheAt(_bookKey(item), index);
  }

  /// 按书键删掉**整本**漫画的缓存目录。
  ///
  /// 【为什么需要】`clearComicCache` 要一个 `ShelfItem`，而下载管理页里
  /// 「已移出书架」的分组恰恰没有它 —— 于是那颗删除按钮按下去什么也不会发生，
  /// 几百兆的图永远留在盘上，用户只能在系统设置里清应用数据。这里按目录名
  /// 直接删，不依赖书架。
  Future<void> clearComicGroup(String bookKey) async {
    final root = _comicRoot;
    if (root == null || bookKey.isEmpty) return;
    final dir = Directory('${root.path}/$bookKey');
    if (!await dir.exists()) return;
    try {
      await dir.delete(recursive: true);
      markCacheContentChanged();
    } catch (_) {}
  }

  /// 已下载的漫画：一本书一组（下载管理页用）。
  Future<List<CachedComicGroup>> listComicCache() async {
    final root = _comicRoot;
    if (root == null || !await root.exists()) return const [];
    final out = <CachedComicGroup>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final key = _baseName(e.path);
      final item = shelfItemForKey(key);
      final idx = <int>[];
      var bytes = 0;
      var newest = 0;
      await for (final c in e.list()) {
        if (c is! Directory) continue;
        final i = int.tryParse(_baseName(c.path));
        if (i == null) continue;
        // 一话里几十张图，逐个 await stat 串行很慢；先收集再并发。
        final files = <File>[];
        await for (final f in c.list()) {
          if (f is File) files.add(f);
        }
        var size = 0;
        const batch = 64;
        for (var start = 0; start < files.length; start += batch) {
          final end = (start + batch).clamp(0, files.length);
          final stats = await Future.wait(
            files.sublist(start, end).map((f) async {
              try {
                final st = await f.stat();
                return (st.size, st.modified.millisecondsSinceEpoch);
              } catch (_) {
                return (0, 0);
              }
            }),
          );
          for (final (s, t) in stats) {
            size += s;
            if (t > newest) newest = t;
          }
        }
        if (size <= 0) continue;
        idx.add(i);
        bytes += size;
      }
      if (idx.isEmpty) continue;
      idx.sort();
      out.add(
        CachedComicGroup(
          bookKey: key,
          bookName: item?.book.name ?? '未知漫画',
          chapters: idx,
          bytes: bytes,
          lastDownloadedAt: newest,
        ),
      );
    }
    // 【v1.26.30】与小说一致：最近下载的排前面。
    out.sort((a, b) {
      final d = b.lastDownloadedAt.compareTo(a.lastDownloadedAt);
      return d != 0 ? d : a.bookName.compareTo(b.bookName);
    });
    return out;
  }

  /// 测试用：CBZ 导出过程观测（mode: 'stream'/'memory'；heldBytes 当前同时
  /// 持有的图片字节；pageIndex 已处理页数）。
  @visibleForTesting
  static void Function(String mode, int heldBytes, int pageIndex)?
  debugCbzProbe;

  /// 测试用：让流式导出在第 N 页失败一次，验证会回退旧的整包路径。
  @visibleForTesting
  static int? debugCbzFailStreamAtPage;

  /// 测试用：强制直接走旧的整包内存路径（对照峰值 / 解包内容）。
  @visibleForTesting
  static bool debugForceCbzFallback = false;

  /// 把已下载的漫画章打包成 CBZ 供分享。图片按数字顺序排页。
  ///
  /// 性能卡 D5：优先逐页写临时 `.cbz.part`（[CbzStreamWriter]），写完校验
  /// 中央目录 / local header 一致后再 rename 发布——任何时刻只持有当前
  /// 这一页的原始字节与压缩结果；流式失败时回退到旧的整包内存导出，
  /// 顺序、扩展名与产物内容保持一致。
  Future<File?> exportComicCbz(ShelfItem item, List<int> indexes) async {
    if (_comicRoot == null) return null;
    final picked = <int>{...indexes}.toList()..sort();
    final shareDir = Directory('${_dir!.path}/share');
    if (!await shareDir.exists()) await shareDir.create(recursive: true);
    final safe = item.book.name.replaceAll(_kBadFileNameRe, '_');
    final file = File('${shareDir.path}/$safe.cbz');

    // 1) 逐页写临时归档 → 校验 → 发布。
    if (!debugForceCbzFallback) {
      final tmp = File('${shareDir.path}/.$safe.cbz.part');
      CbzStreamWriter? w;
      try {
        if (await tmp.exists()) await tmp.delete();
        w = await CbzStreamWriter.open(tmp);
        final names = <String>[];
        var pages = 0;
        var peakHeld = 0;
        for (final i in picked) {
          final images = await readCachedImages(item, i);
          if (images == null) continue;
          for (final f in images) {
            final bytes = await f.readAsBytes();
            if (bytes.isEmpty) continue;
            pages++;
            if (debugCbzFailStreamAtPage == pages) {
              throw StateError('injected cbz stream failure');
            }
            if (bytes.length > peakHeld) peakHeld = bytes.length;
            debugCbzProbe?.call('stream', peakHeld, pages);
            final name =
                '${i.toString().padLeft(4, '0')}_'
                '${pages.toString().padLeft(4, '0')}${_imageExt(bytes)}';
            await w.addPage(name, bytes);
            names.add(name);
          }
        }
        if (pages == 0) {
          await w.abort();
          w = null;
          return null;
        }
        await w.finish();
        w = null;
        final ok = await ZipVerify.verify(tmp, expectedNames: names);
        if (ok) {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
          await tmp.rename(file.path);
          return file;
        }
        try {
          await tmp.delete();
        } catch (_) {}
      } catch (_) {
        try {
          await w?.abort();
        } catch (_) {}
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
    }

    // 2) 回退：旧的整包内存导出（原生优先，失败回落纯 Dart archive）。
    final archive = Archive();
    final nativeEntries = <zn.ZipEntry>[];
    var pages = 0;
    var held = 0;
    for (final i in picked) {
      final images = await readCachedImages(item, i);
      if (images == null) continue;
      for (final f in images) {
        final bytes = await f.readAsBytes();
        if (bytes.isEmpty) continue;
        pages++;
        held += bytes.length;
        debugCbzProbe?.call('memory', held, pages);
        final name =
            '${i.toString().padLeft(4, '0')}_'
            '${pages.toString().padLeft(4, '0')}${_imageExt(bytes)}';
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
        nativeEntries.add(zn.ZipEntry(name, bytes));
      }
    }
    if (pages == 0) return null;

    final zipped =
        zn.nativeZipBuild(nativeEntries) ?? ZipEncoder().encode(archive);
    if (zipped == null) return null;
    await file.writeAsBytes(zipped, flush: true);
    return file;
  }

  /// 按文件头猜图片后缀，CBZ 里的文件名得有扩展名才能被外部阅读器识别。
  static String _imageExt(List<int> b) {
    if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8) return '.jpg';
    if (b.length > 4 && b[0] == 0x89 && b[1] == 0x50) return '.png';
    if (b.length > 12 && b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57) {
      return '.webp';
    }
    if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49) return '.gif';
    return '.jpg';
  }

  static String _baseName(String p) => p.split(Platform.pathSeparator).last;

  /// 去掉文件名末尾的扩展名（`a.b.pdf` → `a.b`）。
  static String _stripFileExt(String name) {
    final i = name.lastIndexOf('.');
    return i <= 0 ? name : name.substring(0, i);
  }

  // ---------- 本地导入的书 ----------

  Directory? _localRoot;

  Future<void> prepareLocalBooks() async {
    _localRoot = Directory('${_dir!.path}/local');
    if (!await _localRoot!.exists()) await _localRoot!.create(recursive: true);
  }

  /// 写入一本本地书：每章一个文件，附 meta.json
  ///
  /// [onWrite] 在章节文件写完时回调 `(已完成, 总数)`，导入对话框靠它把
  /// 「正在解析…」换成「正在写入 800/2500 章…」。2500 章的书光写盘就要好几秒，
  /// 一直转圈不给数字，用户会以为卡死。
  Future<Book> saveLocalBook({
    required String title,
    required String author,
    required List<String> chapterNames,
    required List<String> chapterBodies,
    String intro = '',
    MediaKind mediaType = MediaKind.novel,
    String sourceUrl = 'local',
    String sourceName = '本地导入',
    String sourceUrl2 = '',
    String kind = '',
    void Function(int done, int total)? onWrite,
  }) async {
    final key = _stableHash('$title|${DateTime.now().millisecondsSinceEpoch}');
    final dir = Directory('${_localRoot!.path}/$key');
    await dir.create(recursive: true);
    await _writeChapterFiles(dir, chapterBodies, onWrite: onWrite);
    // meta.json 才是「这本书导进来了」的提交点：章节正文不逐文件 fsync，
    // 但这一份必须落稳 —— 它带着章名表，缺了就等于一本书只有一堆散文件。
    await atomicWriteString(
      File('${dir.path}/meta.json'),
      jsonEncode({
        'title': title,
        'author': author,
        'chapters': chapterNames,
        'intro': intro,
      }),
    );
    return Book(
      name: title,
      author: author,
      intro: intro,
      kind: kind,
      bookUrl: 'local://$key',
      sourceUrl: sourceUrl,
      sourceName: sourceName,
      sourceUrl2: sourceUrl2,
      mediaType: mediaType,
    );
  }

  // ---------- 手工扒书：增量写入（一次一章） ----------
  //
  // 【为什么不能复用 saveLocalBook】它是「一次性整本建」的：每次都用
  // `_stableHash('$title|milliseconds')` 造一个新 key，重复调就会在书架上留下
  // 一堆同名书。用户要的是「进书架建好章数 → 抓到一章写一章」，必须是**同一个
  // 目录、同一本书**增删改，所以另起一套增量接口。

  /// 按书名找一本「手工扒的书」，没有就建一个空壳（0 章）。返回 book。
  ///
  /// 幂等：同名 + 同 [sourceName] 的书已存在直接返回它（沿用原 key 与目录），
  /// 不会 hash 出一个新 key 造出第二本。判断用 [find]，走索引表 O(1)。
  Future<Book> ensureLocalBook(
    String title, {
    String author = '',
    String intro = '',
    String sourceUrl = 'manual',
    String sourceName = '手工扒取',
  }) async {
    if (_localRoot == null) throw StateError('本地书目录未就绪（先 prepareLocalBooks）');
    final t = title.trim();
    if (t.isEmpty) throw ArgumentError('书名不能为空');
    // 幂等：架上已有同名 + 同来源入口的手工书，直接返回。
    for (final it in shelf) {
      if (it.book.bookUrl.startsWith('local://') &&
          it.book.name == t &&
          it.book.sourceName == sourceName) {
        return it.book;
      }
    }
    // 新目录：key 只由「书名 + 来源名」决定（不含时间戳）——
    // 同一本书无论 ensure 几次都是同一个目录，天然幂等。
    final key = _stableHash('manual|$sourceName|$t');
    final dir = Directory('${_localRoot!.path}/$key');
    if (!await dir.exists()) await dir.create(recursive: true);
    final meta = File('${dir.path}/meta.json');
    if (!await meta.exists()) {
      await atomicWriteString(
        meta,
        jsonEncode({
          'title': t,
          'author': author,
          'chapters': const <String>[],
          'intro': intro,
        }),
      );
    }
    final book = Book(
      name: t,
      author: author,
      intro: intro,
      bookUrl: 'local://$key',
      sourceUrl: sourceUrl, // 'manual' → isLocal 为真，阅读/详情走本地通道
      sourceName: sourceName,
    );
    await addToShelf(book);
    return book;
  }

  /// 读某本手工书的章名表（meta.json 的 `chapters`）。缺失时返回空表。
  Future<List<String>> _readManualChapterNames(String key) async {
    try {
      final f = File('${_localRoot!.path}/$key/meta.json');
      final raw = jsonDecode(await f.readAsString());
      if (raw is Map && raw['chapters'] is List) {
        return [for (final e in raw['chapters'] as List) e?.toString() ?? ''];
      }
    } catch (_) {}
    return <String>[];
  }

  /// 把某本手工书的 meta.json 章名表落盘（原子写）。
  Future<void> _writeManualMeta(String key, List<String> names) async {
    final f = File('${_localRoot!.path}/$key/meta.json');
    Map<String, dynamic> meta = {};
    try {
      final raw = jsonDecode(await f.readAsString());
      if (raw is Map) meta = Map<String, dynamic>.from(raw);
    } catch (_) {}
    meta['chapters'] = names;
    await atomicWriteString(f, jsonEncode(meta));
  }

  /// 给这本书写入/覆盖第 [index] 章（0 基）。超出当前章数就自动补空壳章。
  Future<void> setLocalChapter(
    Book book,
    int index,
    String title,
    String body,
  ) async {
    if (_localRoot == null || !book.isLocal) {
      throw StateError('只能写入本机书（local/manual）');
    }
    final key = localKeyOf(book.bookUrl);
    if (key.isEmpty) throw StateError('这本书没有本地目录');
    if (index < 0) throw RangeError('章号不能为负');
    final dir = Directory('${_localRoot!.path}/$key');
    if (!await dir.exists()) await dir.create(recursive: true);

    final names = await _readManualChapterNames(key);
    // 补空壳章：章名表长度不足 index+1 就填空名/占位名。
    while (names.length <= index) {
      names.add('第 ${names.length + 1} 章');
    }
    // 章名：给了就用给的；否则保留原有占位名。
    final name = title.trim();
    names[index] = name.isEmpty ? '第 ${index + 1} 章' : name;

    // 正文写到 <index>.txt（原子写）。空正文不建 0 字节文件（与导入一致：
    // 「文件不存在」= 空章）。
    final f = File('${dir.path}/$index.txt');
    if (body.isEmpty) {
      if (await f.exists()) await f.delete();
    } else {
      await atomicWriteString(f, body);
    }
    await _writeManualMeta(key, names);

    // 同步书架：章数变多时章节表要跟着变长（否则详情页/进度条显示旧章数）。
    final item = find(book);
    if (item == null) {
      await addToShelf(
        book,
        chapters: [
          for (var i = 0; i < names.length; i++)
            Chapter(name: names[i], url: 'local://$i'),
        ],
      );
    } else {
      await touch(
        book,
        chapters: [
          for (var i = 0; i < names.length; i++)
            Chapter(name: names[i], url: 'local://$i'),
        ],
      );
    }
    notifyListeners();
  }

  /// 一次性把章名表铺满 [count] 章（空正文），AI 先建目录再逐章填。
  Future<void> fillLocalChapterSlots(Book book, List<String> names) async {
    if (_localRoot == null || !book.isLocal) {
      throw StateError('只能写入本机书（local/manual）');
    }
    final key = localKeyOf(book.bookUrl);
    if (key.isEmpty) throw StateError('这本书没有本地目录');
    final dir = Directory('${_localRoot!.path}/$key');
    if (!await dir.exists()) await dir.create(recursive: true);

    final existing = await _readManualChapterNames(key);
    final merged = <String>[];
    for (var i = 0; i < names.length; i++) {
      final n = names[i].trim();
      if (n.isNotEmpty) {
        merged.add(n);
      } else {
        // 空名沿用旧章名（若有），否则用占位名。
        merged.add(
          i < existing.length && existing[i].isNotEmpty
              ? existing[i]
              : '第 ${i + 1} 章',
        );
      }
    }
    // 如果传进来的比现有短，保留多出来的旧章（只补不削，避免误删已扒的章）。
    if (merged.length < existing.length) {
      merged.addAll(existing.sublist(merged.length));
    }
    await _writeManualMeta(key, merged);

    final item = find(book);
    final chapterList = [
      for (var i = 0; i < merged.length; i++)
        Chapter(name: merged[i], url: 'local://$i'),
    ];
    if (item == null) {
      await addToShelf(book, chapters: chapterList);
    } else {
      await touch(book, chapters: chapterList);
    }
    notifyListeners();
  }

  /// 把章节正文写成 `<i>.txt`（一本一个目录）。
  ///
  /// 【为什么是并发 4 + 不逐文件 fsync】
  /// 一章一个文件，2500 章的书就是 2500 次 `open / write / close`。桌面基准
  /// （1200 章 × 1.6 KB，同一块盘）：串行 + `flush: true` 5336ms、串行不 flush
  /// 4212ms、4 并发不 flush 2386ms。也就是说一半以上的时间花在「一个一个排队」
  /// 上，而不是真的写数据。手机 eMMC / UFS 上一次 fsync 比桌面 NVMe 贵得多，
  /// 逐文件 flush 在这条路径上纯亏 —— 章节正文丢了可以重导，而 `meta.json`
  /// （章名表，本书的提交点）在写完章节后单独 fsync。
  ///
  /// 并发取 4：实测 4 / 8 / 16 三个档分别是 2386 / 2434 / 2519ms，多开没有收益，
  /// 4 对闪存压力最小。
  ///
  /// 空正文（漫画：正文在图片缓存里）不建 0 字节文件 —— 读的时候「文件不存在」
  /// 与「空文件」是同一件事（`readLocalChapter` 都返回空表），而几百个空文件
  /// 既占目录项又拖慢导入；`cachedFile` 本来就要求长度 > 0，不受影响。
  static Future<void> _writeChapterFiles(
    Directory dir,
    List<String> bodies, {
    void Function(int done, int total)? onWrite,
  }) async {
    final total = bodies.length;
    if (total == 0) return;
    var next = 0;
    var done = 0;
    // 进度节流：调用方每次都 setState / 改 ValueNotifier，2500 次回调没必要。
    // 32 章一报，2500 章也只有 79 次。
    const step = 32;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= total) return;
        final body = bodies[i];
        if (body.isNotEmpty) {
          await File('${dir.path}/$i.txt').writeAsString(body);
        }
        done++;
        if (onWrite != null && (done % step == 0 || done == total)) {
          onWrite(done, total);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
  }

  /// 直接落盘一本已解析好的本地书（TXT/EPUB 导入用）**并加入书架**。
  ///
  /// 【v1.30.3 修的是真 bug】以前这里只调 [saveLocalBook] 写磁盘就返回，**从不
  /// 入架**。手动导入走的是 [importLocalFile]（那里面有 `addToShelf`），所以只有
  /// AI 工具这条链坏：`fetch_txt_book` / `scrape_book` 都回「已下载并入库、N 章」，
  /// 书也确实在 `files/books/<key>/` 下躺着，但书架上一片空白 —— 用户永远看不到
  /// 那本书。名字叫 import 就必须保证「调完它在书架上」，这是这条链的提交语义。
  Future<Book> importParsed({
    required String title,
    required String author,
    required String intro,
    required List<String> chapterNames,
    required List<String> chapterBodies,
    List<int>? cover,
    String sourceUrl = 'local',
    String sourceName = '本地导入',
    String sourceUrl2 = '',
    String kind = '',
    void Function(int done, int total)? onWrite,
  }) async {
    final book = await saveLocalBook(
      title: title,
      author: author,
      intro: intro,
      chapterNames: chapterNames,
      chapterBodies: chapterBodies,
      sourceUrl: sourceUrl,
      sourceName: sourceName,
      sourceUrl2: sourceUrl2,
      kind: kind,
      onWrite: onWrite,
    );
    // 入架：本地书用 `local://<i>` 的章节地址（和 [importLocalFile] 同一口径）。
    await addToShelf(
      book,
      chapters: [
        for (var i = 0; i < chapterNames.length; i++)
          Chapter(name: chapterNames[i], url: 'local://$i'),
      ],
    );
    if (cover != null && cover.isNotEmpty) {
      final key = localKeyOf(book.bookUrl);
      try {
        final f = File('${_localRoot!.path}/$key/cover.img');
        await f.writeAsBytes(cover, flush: true);
        final withCover = book.copyWith(coverUrl: 'file://${f.path}');
        final i = _positionOf(book.id);
        if (i >= 0) {
          shelf[i] = shelf[i].copyWith(book: withCover);
          await save();
        }
        return withCover;
      } catch (_) {}
    }
    return book;
  }

  /// 落盘一本本地漫画：图片直接写进漫画缓存目录，阅读页无需联网
  ///
  /// [onWrite] 按「话」回调：一话几十张图，按张报太密，而且用户关心的是
  /// 「还有几话没倒完」。
  Future<Book> importComic({
    required String title,
    required List<String> chapterNames,
    required List<List<List<int>>> chapterImages,
    void Function(int done, int total)? onWrite,
  }) async {
    final book = await saveLocalBook(
      title: title,
      author: '',
      intro: '',
      chapterNames: chapterNames,
      chapterBodies: List.generate(chapterNames.length, (i) => ''),
      mediaType: MediaKind.comic,
    );
    final item = ShelfItem(
      book: book,
      chapters: [
        for (var i = 0; i < chapterNames.length; i++)
          Chapter(name: chapterNames[i], url: 'local://$i'),
      ],
    );
    for (var i = 0; i < chapterImages.length; i++) {
      await writeCachedImages(item, i, chapterImages[i]);
      onWrite?.call(i + 1, chapterImages.length);
    }
    return book;
  }

  /// 【v1.26.89】删掉指定的几章并**重排文件序号**（修书用）。
  ///
  /// 用户实测口径：「`book_health` 只诊断不修 —— 修法写得清楚，但要手动串
  /// 三个工具」。`trim_book` 只能截尾，删不了中间的「版权页 / 空壳章」；
  /// 这里按**章号集合**删，剩下的顺序前移，`0.txt` 永远是第 1 章。
  ///
  /// 安全措施：
  ///   · 先整体读进内存（一本 800 章的书也就两三 MB），读失败直接放弃，
  ///     绝不在读不全的情况下动磁盘；
  ///   · 新内容写 `fix_<i>.txt`，全部写完才删旧文件再改名 —— 中途崩了，
  ///     旧文件还在，最多留下一堆 `fix_*.txt` 垃圾；
  ///   · `meta.json` 先备份成 `meta.json.bak`。
  ///
  /// 返回真正删掉的章数（0 = 没动）。
  Future<int> dropLocalBookChapters(Book book, Set<int> drop) async {
    if (_localRoot == null || !book.isLocal) return 0;
    final key = localKeyOf(book.bookUrl);
    if (key.isEmpty) return 0;
    final dir = Directory('${_localRoot!.path}/$key');
    if (!await dir.exists()) return 0;
    final item = find(book);
    final names = <String>[];
    final meta = File('${dir.path}/meta.json');
    Map<String, dynamic> metaJson = {};
    if (await meta.exists()) {
      try {
        final raw = jsonDecode(await meta.readAsString());
        if (raw is Map) {
          metaJson = Map<String, dynamic>.from(raw);
          if (raw['chapters'] is List) {
            names.addAll([
              for (final e in raw['chapters'] as List) e?.toString() ?? '',
            ]);
          }
        }
      } catch (_) {}
    }
    final total = names.isNotEmpty
        ? names.length
        : (item?.chapters.length ?? 0);
    if (total == 0) return 0;
    final dropSet = {
      for (final i in drop)
        if (i >= 0 && i < total) i,
    };
    if (dropSet.isEmpty) return 0;
    // 全删光等于把书删了 —— 不干这种事。
    if (dropSet.length >= total) return 0;

    // ---- ① 全量读进内存 ----
    final bodies = <int, String>{};
    for (var i = 0; i < total; i++) {
      final f = File('${dir.path}/$i.txt');
      String t;
      try {
        t = await f.readAsString();
      } catch (_) {
        t = '';
      }
      if (!dropSet.contains(i)) bodies[i] = t;
    }
    final keptNames = [
      for (var i = 0; i < total; i++)
        if (!dropSet.contains(i))
          (i < names.length ? names[i] : '第 ${i + 1} 章'),
    ];

    // ---- ② 写新文件（换名，不动旧文件）----
    final staged = <int, File>{};
    var n = 0;
    for (final i in bodies.keys) {
      final f = File('${dir.path}/fix_$n.txt');
      await f.writeAsString(bodies[i]!, flush: true);
      staged[n] = f;
      n++;
    }

    // ---- ③ 提交：删旧、改名 ----
    for (var i = 0; i < total; i++) {
      try {
        final f = File('${dir.path}/$i.txt');
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    for (final e in staged.entries) {
      try {
        await e.value.rename('${dir.path}/${e.key}.txt');
      } catch (_) {}
    }
    // 末尾可能残留旧的 fix_ 之外的高号文件：已在上一步统一清掉了。

    // ---- ④ meta + 书架章节表 ----
    if (await meta.exists()) {
      try {
        await meta.copy('${meta.path}.bak');
      } catch (_) {}
    }
    metaJson['chapters'] = keptNames;
    try {
      await atomicWriteString(meta, jsonEncode(metaJson));
    } catch (_) {}
    if (item != null) {
      await touch(
        item.book,
        chapters: [
          for (var i = 0; i < keptNames.length; i++)
            Chapter(name: keptNames[i], url: 'local://$i'),
        ],
      );
    }
    return dropSet.length;
  }

  /// 读本地书的一章正文
  Future<List<String>> readLocalChapter(String bookKey, int index) async {
    if (_localRoot == null) return const [];
    final f = File('${_localRoot!.path}/$bookKey/$index.txt');
    // 先 exists 再读要两次系统调用，而「文件不存在」本来就只是异常的一种。
    // 换章的路径上一章一次，手机上这几百微秒也不白花。
    try {
      final t = await f.readAsString();
      return t.split('\n').where((e) => e.trim().isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 【v1.26.61】把一本**本地书**的章节表截断到前 [keep] 章，并删掉多余的正文文件。
  ///
  /// 这是「AI 抓书抓多了」时的收尾动作之一：AI 从第 1 章顺序抓某一卷，
  /// 结果多抓了后面几卷，用户叫它重新抓 —— 修好顺序、删掉多出来的章。
  ///
  /// 只动**本地书**（`bookUrl = local://<key>` 且 sourceUrl 为 local/lit）：
  /// 书源书的目录由源站决定，截断没有意义（下次同步又长回来）。返回真正删掉的章数。
  Future<int> trimLocalBookChapters(Book book, int keep) async {
    if (_localRoot == null || !book.isLocal) return 0;
    final key = localKeyOf(book.bookUrl);
    if (key.isEmpty) return 0;
    final dir = Directory('${_localRoot!.path}/$key');
    if (!await dir.exists()) return 0;
    final item = find(book);
    final names = <String>[];
    final meta = File('${dir.path}/meta.json');
    if (await meta.exists()) {
      try {
        final raw = jsonDecode(await meta.readAsString());
        if (raw is Map && raw['chapters'] is List) {
          names.addAll([
            for (final e in raw['chapters'] as List) e?.toString() ?? '',
          ]);
        }
      } catch (_) {}
    }
    // 没有 meta 章名表就按现存文件数估一个上限，至少不让 keep 越界。
    final total = names.isNotEmpty
        ? names.length
        : (item?.chapters.length ?? 0);
    if (keep >= total) return 0;
    if (keep < 0) keep = 0;
    // 删正文文件：第 keep..total-1 个
    var removed = 0;
    for (var i = keep; i < total + 32; i++) {
      final f = File('${dir.path}/$i.txt');
      try {
        if (await f.exists()) {
          await f.delete();
          removed++;
        }
      } catch (_) {}
    }
    // 重写 meta 章名表
    final keptNames = names.isEmpty
        ? [for (var i = 0; i < keep; i++) '第 ${i + 1} 章']
        : names.sublist(0, keep);
    if (await meta.exists()) {
      try {
        final raw = jsonDecode(await meta.readAsString());
        final j = raw is Map ? Map<String, dynamic>.from(raw) : {};
        j['chapters'] = keptNames;
        await atomicWriteString(meta, jsonEncode(j));
      } catch (_) {}
    }
    // 同步书架条目的章节表（否则详情页还显示旧章数）
    if (item != null) {
      await touch(
        item.book,
        chapters: [
          for (var i = 0; i < keptNames.length; i++)
            Chapter(name: keptNames[i], url: 'local://$i'),
        ],
      );
    }
    return removed;
  }

  /// 读本地书的章节目录（只拿章名，不读正文）。
  ///
  /// 详情页对「正文在本机的书」不能走书源规则（没有书源），但目录还得显示。
  /// 章名在落盘时就写进了 `meta.json` 的 `chapters` 数组（见 [saveLocalBook]），
  /// 这里读回来即可，不用把几百个 `.txt` 逐个打开。
  ///
  /// 返回的 `Chapter.url` 用 `local://<序号>` —— 与 `importLocalFile` 建书架条目
  /// 时给的地址完全一致，后面的阅读、缓存、下载都按同一套约定走。
  ///
  /// 【兼容老书】`meta.json` 缺 `chapters` 时退化成「数一下有几个 `.txt`」，
  /// 章名用「第 N 章」顶上。宁可名字不好看，也不能让详情页报「目录为空」。
  Future<List<Chapter>> readLocalChapters(String bookKey) async {
    final root = _localRoot;
    if (root == null || bookKey.isEmpty) return const [];
    final dir = Directory('${root.path}/$bookKey');
    if (!await dir.exists()) return const [];
    final meta = File('${dir.path}/meta.json');
    if (await meta.exists()) {
      try {
        final raw = jsonDecode(await meta.readAsString());
        if (raw is Map) {
          final list = raw['chapters'];
          if (list is List && list.isNotEmpty) {
            return [
              for (var i = 0; i < list.length; i++)
                Chapter(
                  name: list[i]?.toString() ?? '第 ${i + 1} 章',
                  url: 'local://$i',
                ),
            ];
          }
        }
      } catch (_) {
        // 元数据坏了走下面的兜底，不要因为一个坏文件让整本书打不开
      }
    }
    final idx = <int>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = _baseName(e.path);
      if (!name.endsWith('.txt')) continue;
      final n = int.tryParse(name.substring(0, name.length - 4));
      if (n != null) idx.add(n);
    }
    idx.sort();
    return [
      for (final i in idx) Chapter(name: '第 ${i + 1} 章', url: 'local://$i'),
    ];
  }

  // 【v1.30.3 已删除 `_dropLocalDuplicates`】
  //
  // 用户原话：「那个去重机制删掉，根本没有用，重复就重复了，AI 反而因为你那个
  // 入不了库」。删它是为了修**真故障**：AI 扒完一本书，去重把刚落盘的那份删掉，
  // 于是「提示入库成功、书架上看不见」。重复就重复，用户自己在书架里删。
  //
  // 旧方法做的事（供后来者对照）原本是：找书架上同名同作者且 `local://` 的书，
  // 从书架移除并 `delete(recursive:true)` 它的正文目录。现在一律不做。

  /// 哪些扩展名归「文献」：不在应用内解析成章节，只挂条目。
  ///
  /// TXT / EPUB 有正文，走内置阅读器；CBZ / ZIP 是漫画；剩下这些是版式
  /// 文档，切章节没有意义，全当文献处理（PDF 应用内翻页，其余交给系统）。
  static const Set<String> litExts = <String>{
    'pdf',
    'doc',
    'docx',
    'caj',
    'djvu',
    'mobi',
    'azw3',
    'chm',
    'xps',
    'epub3',
  };

  /// 这个扩展名是不是文献类文档。
  static bool isLitExt(String ext) => litExts.contains(ext.toLowerCase());

  /// 导入一个本地文件并上架，返回新书与给用户看的提示文案
  ///
  /// [onWrite] 是写盘进度（`(已完成, 总数)`）：TXT 按章、漫画按话。只在真正
  /// 落盘那一段回调 —— 解析那一段是同步的，插不进进度。
  Future<({Book book, String message})> importLocalFile(
    PickedFile pf, {
    String sourceUrl = 'local',
    String sourceName = '本地导入',
    String? titleOverride,
    String? authorOverride,
    String? introOverride,
    String? sourceUrl2Override,
    String? kindOverride,
    void Function(int done, int total)? onWrite,
  }) async {
    // 【v1.26.50】先判真实类型，再决定走哪条路。
    //
    // 只看后缀是不够的：站点下去的 EPUB 常被存成 `.txt`（过滤脚本改后缀），
    // 网盘给的文件叫 `download`，记事本存的 TXT 是 UTF-16。判一次文件头
    // 就能在入口改道，而不是产出「有目录但正文全乱码」的假书。
    final sides = await _readSides(pf.path);
    final sniff = judgeImport(
      head: sides.head,
      tail: sides.tail,
      declaredExt: pf.ext,
    );
    final changed = sniff.rewrittenFrom(pf.ext);
    final ext = changed ? sniff.ext : pf.ext;
    // 换后缀只为让下游（isComicArchive / parseFile / 文献 ext）走对分支，
    // 文件本身不动，路径不变。
    final file = changed
        ? PickedFile(pf.path, swapExtension(pf.name, ext))
        : pf;
    final tail = sniff.note.isEmpty ? '' : ' · ${sniff.note}';

    if (sides.head.isEmpty && sides.tail.isEmpty) {
      throw const ImportException('这个文件是空的，或者读不了。');
    }
    if (sniff.kind == FileKind.image) {
      throw ImportException(sniff.note.isEmpty ? '这是图片，不是书。' : sniff.note);
    }
    // 【v1.26.87】安装包 / 可执行文件不进书架。
    // 旧链路：`.apk` 内容是 ZIP，`isComicArchive` 只按后缀认（改判成 .zip 后
    // 正好命中），`parseComicArchive` 把 res/drawable-*/*.png 当成三话漫画 →
    // 书架上多了一本 3 章、66% 进度的「漫画」，reading_stats 也跟着脏。
    if (sniff.kind == FileKind.apk) {
      throw ImportException(
        sniff.note.isEmpty ? '这是一个安卓安装包，不是书，没导入。' : sniff.note,
      );
    }
    if (sniff.kind == FileKind.unknown && ext.isEmpty) {
      throw ImportException(
        sniff.note.isEmpty ? '认不出这是什么文件，导入不了。' : sniff.note,
      );
    }

    // 版式文档（PDF / DOC / CAJ…）：解析成章节没有意义，直接当文献挂上。
    // 之前这里会硬走 parseFile → 按 TXT 乱码喂给正文，结果书架上多出一本
    // 「有目录但正文是乱码」的假书，而真正的文献条目从来没出现过。
    if (isLitExt(ext)) {
      final title = (titleOverride?.trim().isNotEmpty ?? false)
          ? titleOverride!.trim()
          : stripExtension(pf.name);
      final book = await addLitEntry(
        path: pf.path,
        title: title,
        author: authorOverride ?? '',
        intro: introOverride ?? '',
        ext: ext,
      );
      return (
        book: book,
        message: '已加入书架《${book.name}》· 文献 ${ext.toUpperCase()}$tail',
      );
    }

    // RAR / 7Z 解不开：以前会按 TXT 读出满本乱码，不如直说怎么办。
    if (ext == 'rar' || ext == 'cbr' || ext == '7z') {
      throw ImportException(
        '${ext.toUpperCase()} 压缩包暂不支持直接导入：'
        '解压后选文件夹里的图片（打包成 CBZ），或转成 ZIP 再传。',
      );
    }

    if (isComicArchive(file)) {
      // CBZ 解压可能几十上百 MB：文件读取和 ZIP 解析都放后台 isolate，
      // 主线程不再卡住；结果通过 Isolate.exit 零拷贝带回来。
      final comic = await Isolate.run(
        () => parseComicArchive(file, File(file.path).readAsBytesSync()),
      );
      final book = await importComic(
        title: comic.title,
        chapterNames: comic.chapterNames,
        // 直接把 Uint8List 交给落盘，不再逐张 toList() 复制成大 List<int>。
        chapterImages: comic.chapterImages,
        onWrite: onWrite,
      );
      await addToShelf(
        book,
        chapters: [
          for (var i = 0; i < comic.chapterNames.length; i++)
            Chapter(name: comic.chapterNames[i], url: 'local://$i'),
        ],
      );
      return (
        book: book,
        message:
            '已导入漫画《${book.name}》，${comic.chapterNames.length} 话 / ${comic.pages} 页$tail',
      );
    }

    final parsed = await parseFile(
      file,
      tocDisabled: settings.txtTocDisabled.toSet(),
    );
    final title = (titleOverride?.trim().isNotEmpty ?? false)
        ? titleOverride!.trim()
        : parsed.title;
    // 作者只算一次，同一份交给「去重判据」和 importParsed：两处算法漂移过一次
    // 就会出现「去重按 A 作者判、入库写成 B 作者」。
    final author = (authorOverride?.trim().isNotEmpty ?? false)
        ? authorOverride!.trim()
        : parsed.author;
    final book = await importParsed(
      title: title,
      author: author,
      intro: (introOverride?.trim().isNotEmpty ?? false)
          ? introOverride!.trim()
          : parsed.intro,
      chapterNames: parsed.chapterNames,
      chapterBodies: parsed.chapterBodies,
      cover: parsed.cover,
      sourceUrl: sourceUrl,
      sourceName: sourceName,
      sourceUrl2: (sourceUrl2Override ?? '').trim(),
      kind: kindOverride ?? '',
      onWrite: onWrite,
    );
    final item = ShelfItem(
      book: book,
      chapters: [
        for (var i = 0; i < parsed.chapterNames.length; i++)
          Chapter(name: parsed.chapterNames[i], url: 'local://$i'),
      ],
    );
    await addToShelf(item.book, chapters: item.chapters);
    // 【v1.26.7】EPUB 正文插图：按章写到 files/chapters/img/<key>_<i>/，
    // 阅读页按「图片章」的同一套读图逻辑渲染（和刺猬猫图片章共用）。
    var figCount = 0;
    if (parsed.chapterFigures.isNotEmpty) {
      for (var i = 0; i < parsed.chapterFigures.length; i++) {
        final pages = parsed.chapterFigures[i];
        if (pages.isEmpty) continue;
        figCount += pages.length;
        await writeChapterImages(item, i, pages);
      }
    }
    final figTail = figCount > 0 ? '，含 $figCount 张插图' : '';
    // 【入库章数核对硬闸】`_parseTxt` 在 tocNote 里写了 ⚠️ 警告（目录没认出来 /
    // 章数对不上 / 有标题行没切成章）。用户报的就是「700 多章入库只剩第一卷」，
    // 这种时候如果只在解析层记一笔、不进 message，等于没修 —— 书架上有书、
    // 能读、看起来正常，没有任何人会发现目录是假的。
    //
    // 只挑 ⚠️ 开头的行拼进 message：正常的「目录：720 章 / 6 卷（规则 …）」
    // 是诊断信息，不该占用户的提示位。
    final warnLines = (parsed.tocNote ?? '')
        .split('\n')
        .where((l) => l.trim().startsWith('⚠️'))
        .map((l) => '\n$l')
        .join();
    return (
      book: book,
      message:
          '已加入书架《${book.name}》，共 ${parsed.chapterNames.length} 章$figTail$tail'
          '$warnLines',
    );
  }

  /// 读文件头尾两段判类型。
  ///
  /// 头 4KB 够所有魔数：ZIP 的条目名紧跟 30 字节固定头，PDF 规范只允许
  /// 文件标识出现在前 1024 字节内。尾 64KB 是给 ZIP 的中央目录留的——
  /// EPUB 的 `mimetype` 条目被压缩时，头部看不到 `application/epub+zip`，
  /// 只能靠末尾中央目录里明文的 `META-INF/container.xml` 认出来。
  static Future<({List<int> head, List<int> tail})> _readSides(
    String path,
  ) async {
    const headLen = 4096;
    const tailLen = 64 * 1024;
    RandomAccessFile? raf;
    try {
      raf = await File(path).open();
      final total = await raf.length();
      final head = await raf.read(total < headLen ? total : headLen);
      if (total <= headLen) {
        return (head: head, tail: const <int>[]);
      }
      final from = total > tailLen ? total - tailLen : 0;
      await raf.setPosition(from);
      final tail = await raf.read(total - from);
      return (head: head, tail: tail);
    } catch (_) {
      return (head: const <int>[], tail: const <int>[]);
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  /// 把文献从临时目录（cache/picked）搬到 `files/lit`，返回稳定的绝对路径。
  ///
  /// 已经在 `files/` 下的（文献库自己下载的）原样返回，不做无意义的复制。
  Future<String> _persistLitFile(String path, String ext) async {
    final base = _dir;
    if (base == null) return path;
    try {
      final src = File(path);
      if (!await src.exists()) return path;
      final litDir = Directory('${base.path}/lit');
      if (!await litDir.exists()) await litDir.create(recursive: true);
      // 已在目标目录里就不用再搬
      if (src.parent.path == litDir.path) return path;

      final name = _baseName(path);
      final target = File('${litDir.path}/$name');
      // 同名的已存在且大小一致：认为是同一份，直接复用（重导入不产生副本）
      if (await target.exists()) {
        if (await target.length() == await src.length()) return target.path;
        // 大小不同视为不同文件，加个短哈希避免互相覆盖
        final h = _stableHash('$path|${await src.length()}');
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final tail = dot > 0 ? name.substring(dot) : '';
        final alt = File('${litDir.path}/${stem}_${h.substring(0, 6)}$tail');
        if (!await alt.exists()) {
          await src.copy(alt.path);
          markCacheContentChanged();
        }
        return alt.path;
      }
      await src.copy(target.path);
      markCacheContentChanged();
      return target.path;
    } catch (_) {
      // 搬迁失败（权限 / 空间）就退回原路径，至少这次能读。
      return path;
    }
  }

  /// 把一份文献文件挂到书架（PDF 应用内翻页，DOC / CAJ 交给系统应用）。
  ///
  /// 同一路径已经在架上就直接返回旧条目，不重复插一条——文献库反复点
  /// 「加入书架」不该让书架长出两本一模一样的。
  Future<Book> addLitEntry({
    required String path,
    required String title,
    String author = '',
    String intro = '',
    String ext = '',
    int pageCount = 0,
  }) async {
    // 从系统选择器进来的文件在 cache 里，系统随时会清（低存储、重启）。
    // 挂在书架上的文献必须是稳定副本，否则过几天点开就是「文件不存在」。
    final stable = await _persistLitFile(path, ext);
    final existing = litEntry(stable);
    if (existing != null) return existing.book;
    final book = _litBook(stable, title, author, ext, intro: intro);
    // 页数（PDF 打开后才知道）存进 chapterCount：书架格子的进度条和白底
    // 占位都能用上，不必为文献再造一个字段。
    await addToShelf(book, chapterCount: pageCount);
    return book;
  }

  ShelfItem? litEntry(String path) => shelfItemForId('lit|lit://$path');

  bool hasLitEntry(String path) => litEntry(path) != null;

  /// 回写 PDF 的总页数与读到第几页（页码从 0 开始）。
  Future<void> updateLitProgress(
    String path, {
    int? pageCount,
    int? pageIndex,
  }) async {
    final i = _positionOf('lit|lit://$path');
    if (i < 0) return;
    final cur = shelf[i];
    shelf[i] = cur.copyWith(
      chapterCount: pageCount ?? cur.chapterCount,
      chapterIndex: pageIndex ?? cur.chapterIndex,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    saveSoon();
  }

  /// 从 local://<key> 取出 key
  static String localKeyOf(String bookUrl) =>
      bookUrl.startsWith('local://') ? bookUrl.substring(8) : '';

  static String _stableHash(String s) {
    var h = 0xcbf29ce484222325;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return h.toRadixString(16);
  }
}

/// 临时书清理的只读清单：每本书键命中了哪些正文文件 / 图片章目录 /
/// 下载清单 / 漫画组。只存文件名，不长期持有 File 对象。
class EphemeralCachePlan {
  final Map<String, List<String>> chapterFiles = <String, List<String>>{};
  final Map<String, List<String>> imageDirs = <String, List<String>>{};
  final Set<String> manifests = <String>{};
  final Set<String> comicGroups = <String>{};

  bool get isEmpty =>
      chapterFiles.isEmpty &&
      imageDirs.isEmpty &&
      manifests.isEmpty &&
      comicGroups.isEmpty;

  int get totalTargets =>
      chapterFiles.values.fold<int>(0, (s, l) => s + l.length) +
      imageDirs.values.fold<int>(0, (s, l) => s + l.length) +
      manifests.length +
      comicGroups.length;

  /// 命中的完整路径集合（测试对照旧逻辑的参照目标用）。
  List<String> allPathsFor(
    String key, {
    required String cacheRoot,
    required String imgRoot,
    required String comicRoot,
  }) {
    final sep = Platform.pathSeparator;
    return <String>[
      for (final name in chapterFiles[key] ?? const <String>[])
        '$cacheRoot$sep$name',
      if (manifests.contains(key)) '$cacheRoot${sep}dl_$key.json',
      for (final name in imageDirs[key] ?? const <String>[])
        '$imgRoot$sep$name',
      if (comicGroups.contains(key)) '$comicRoot$sep$key',
    ];
  }
}

/// 一轮批量清理的结果分类。
class EphemeralClearReport {
  final Set<String> clearedKeys = <String>{};
  final Set<String> deferredKeys = <String>{};
  final Set<String> failedKeys = <String>{};
  int deletedEntries = 0;
  final List<String> failures = <String>[];

  bool get ok => failedKeys.isEmpty && deferredKeys.isEmpty;
}
