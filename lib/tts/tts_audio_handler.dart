/// 后台朗读服务（audio_service 的 AudioHandler）。
///
/// 【设计：边合成边听，一章切成若干块】
/// v1.7 是「整章合成成一个文件再播」，长章节要等十几到几十秒才出声。
/// 现在改成**分块**：首块只有 2 段，合成完立刻开播；后面的块在后台按顺序
/// 合成，用户听的同时在补。块与块之间是**同一个播放器换文件**，
/// 因此物理上不可能出现两条声线（这正是最早那个 bug 的根因）。
///
///   - 进度条：总长来自 [SpeechPlan]（未合成的段用字数估算，合成后换成真实值），
///     所以从第一秒起就是**整章**的长度，拖动不会「拖到一半没内容」；
///   - 拖动 / 长按某段：直接以那一段为起点重新装载——目标块没合成过就从那里开始合成，
///     已合成过就是一次 seek，几乎瞬时；
///   - 系统通知栏 / 锁屏的进度条读的是同一个 position，拖它等价于拖界面进度条；
///   - 整章合成到本地后，可以导出成单文件用于下载与分享。
///
/// 【语音来源】
///   - edge：Edge read-aloud 协议合成 MP3（不依赖设备引擎，需联网）；
///   - system：Kotlin 原生 `TextToSpeech.synthesizeToFile` 合成 WAV（离线）。
library;

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'audio_concat.dart';
import 'buffered_cache.dart';
import 'chapter_plan.dart';
import 'chunk_store.dart';
import 'edge_speech.dart';
import 'inflight_coalescer.dart';
import 'prefetch_window.dart';
import 'speech_lang.dart';
import 'speech_params.dart';
import 'split.dart';
import 'synthesizer.dart';
import 'system_speech.dart';
import 'tts_events.dart';
import 'voice_gender.dart';

class TtsAudioHandler extends BaseAudioHandler with WidgetsBindingObserver {
  TtsAudioHandler() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null) _foreground = lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  /// 是否前台。后台时取消高频位置订阅、缩减预取，避免听书发热。
  bool _foreground = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!_foreground) {
      // 后台不需要靠 200ms 位置事件刷新通知栏：系统按 updatePosition + speed
      // 自行外推进度，这里把订阅整个停掉。
      _posSub?.cancel();
      _posSub = null;
      if (_watchdog != null) {
        _disarmWatchdog();
        _armWatchdog();
      }
      return;
    }
    if (_watchdog != null) {
      _disarmWatchdog();
      _armWatchdog();
    }
    if (_boundEpoch == _epoch && _plan != null) {
      _lastPosPublishMs = 0;
      _bindPosition(_epoch);
      _publishState(
        playing: _playing,
        processing: _mapProcessing(_player.processingState),
        position: position,
      );
      // 后台只保留少量缓冲，回前台后把整章预热续上。
      unawaited(_prefetch(_epoch));
    }
  }

  final EdgeSpeechClient _edgeClient = EdgeSpeechClient();
  final SystemSpeechClient _systemClient = SystemSpeechClient();
  final AudioPlayer _player = AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: false,
  );

  /// 默认在线语音：装好 App 就能听，不要求设备有 TTS 引擎。
  SpeechSource _source = SpeechSource.system;
  SpeechSource get source => _source;

  String _edgeVoice = kDefaultEdgeVoice;
  String get edgeVoice => _edgeVoice;
  static const String _systemEngine = '@default';
  String _systemVoice = '@default';
  String _systemLocale = 'zh-CN';
  double _rate = 1.0;
  double _pitch = 1.0;
  bool _ready = false;

  /// 中英（日韩）混排时自动换音色。
  ///
  /// 关掉后一律用 `_edgeVoice` / `_systemVoice`，即「中文腔念英文」的旧行为。
  bool _langAdaptive = true;
  bool get langAdaptive => _langAdaptive;
  Future<void> setLangAdaptive(bool value) async {
    if (_langAdaptive == value) return;
    _langAdaptive = value;
    // 缓存键里带语种，切换后旧音频不会被错用，但整章需要重新合成：
    // 中文段不受影响（键里的音色还是原来那条），只有换语种的段会重合成。
    await _reload();
  }

  /// 语种 → 音色（语言自适应用）。惰性构造一次，音色列表变了再重建。
  Map<SpeechLang, String>? _voiceByLang;
  Object? _voiceByLangSeed;

  /// 换音色/换语种/拉到新列表时必须清掉，否则女声切男声后
  /// 英文段还在用旧的女声映射（性别连续性失效）。
  void _invalidateVoiceMap() {
    _voiceByLang = null;
    _voiceByLangSeed = null;
    _voiceByLangFallback = null;
  }

  /// 选音色的规则：
  ///   1. 优先找**同性别**的音色（用户选晓晓=女声，切英文也应是女声）；
  ///   2. 同性别没有就同语种任意一条；
  ///   3. 都没有就回落到该语种的默认内置音色。
  ///
  /// 不用服务端列表也能跑：内置 [kEdgeVoices] 已含四个语种各至少一条。
  Future<Map<SpeechLang, String>> _resolveVoiceMap() async {
    final seed = '$_edgeVoice|${_edgeClient.hashCode}';
    final cached = _voiceByLang;
    if (cached != null && _voiceByLangSeed == seed) return cached;

    var all = kEdgeVoices;
    try {
      final remote = await _edgeClient.voices();
      if (remote.isNotEmpty) all = remote;
    } catch (_) {
      // 没网就用内置表，够覆盖中英日韩
    }

    // 性别连续性由 voice_gender.dart 统一处理：优先服务端 Gender 字段，
    // 中文女声切到英文/日文仍是女声，切回来还是用户手选的那一条。
    final out = buildVoiceMap(all, _edgeVoice);
    _voiceByLang = out;
    _voiceByLangSeed = seed;
    return out;
  }

  /// 是否自动预合成下一章（读的时候顺手把下一章也合成好，切过去就是秒开）
  bool prefetchNextChapter = true;

  /// 上一章学到的「每字多少毫秒」，给下一章的进度条当初始估值
  int _msPerChar = 200;

  final StreamController<TtsEvent> _events =
      StreamController<TtsEvent>.broadcast();

  Directory? _cacheDir;

  /// 服务发给界面的事件
  Stream<TtsEvent> get events => _events.stream;

  /// 界面注入：取第 delta 章内容。为 null 时上下章按钮退化为「只广播不管」。
  TtsChapterLoader? chapterLoader;

  /// 书名 / 书 id / 章节名 / 封面，供通知栏与界面判断「在读哪本书」。
  String bookName = '';
  String bookId = '';
  String chapterName = '';
  Uri? coverUri;

  // ---- 当前状态 ----
  TtsChapterData? _chapter;
  SpeechPlan? _plan;
  ChunkStore? _store;

  /// 后台预取好的句子音频，键 = 句子下标（播到即取，取走即删）。
  ///
  /// 带版本号：增删清空都会让 [BufferedCache] 知道该重算缓冲时长了。
  final _preparedAhead = VersionedFileMap();

  /// 「已缓冲」的后缀和缓存（性能卡 B3）：位置变化不再从当前段扫到章末。
  final _buffered = BufferedCache();

  /// 当前预取循环的代号（新循环起来时旧的自动收工）
  Object? _prefetchRun;

  /// 同句合成合并：预取与现场合成撞上同一句时共用一条连接，
  /// 不开两条 WebSocket 合成两遍。键 = `cacheKey@epoch`（跨章不合并：
  /// 换章会把旧合成取消，新章不能搭旧车拿到 null）。
  final InflightCoalescer<String, File?> _inflight =
      InflightCoalescer<String, File?>();

  /// 换句装载的流水号：快速连点/拖动/自然推进撞车时，
  /// 只有最新一次装载说了算，旧的在每个 await 后作废。
  int _loadSeq = 0;

  /// 正在装载（合成/切文件）的 `_loadSegment` 数。
  /// 装载中收到的 completed 属于**旧句**，不能触发推进（否则跳句）。
  int _loadsInFlight = 0;

  /// 当前句是否已经播完（completed 是持续状态，暂停竞态时只记标志）
  bool _atSegmentEnd = false;

  /// 用户想要播放（区别于播放器实际状态：合成中/换句间隙也算「想要」）
  bool _desiredPlaying = false;

  /// 连续合成失败的句数（3 句连败才停，单句失败跳过）
  int _consecutiveFailures = 0;

  int _segmentIndex = 0;

  /// 多角色重切段的「细化下标 → 原始下标」对照表（空 = 没重切）。
  ///
  /// 【为什么要它】多角色要在换人处切段，语段数会变多；而阅读页的高亮是
  /// 拿它自己那份 `speechRanges()` 算出的「行 → 语段下标」表画的。
  /// 只要对外报的 `segmentIndex` 一律换算回原始下标，界面就一行都不用改，
  /// 也不会出现「读第 5 段，高亮在第 9 行」这种错位。
  List<int> _segMap = const [];

  bool _playing = false;

  /// 当前是否处在「被压低」状态（导航播报 / 提示音）
  bool _ducked = false;

  /// duck 的兜底计时器：部分车机只发 begin 不发 end
  Timer? _duckTimer;
  bool _advancing = false;

  /// 正在播放最后一章末尾的完本提示音。期间禁止推进/重入，也不接受播放键。
  bool _playingOutro = false;
  int _epoch = 0;

  /// 句尾看门狗。
  ///
  /// just_audio 的 `completed` 是**持续状态**：某些机型 / 竞态下
  /// processingStateStream 那一下不会送到（比如启动瞬间就 finished、
  /// 或播放器刚从暂停恢复），播放器就永远停在句尾不动 ——
  /// 表现就是「听了一句就停下，两种引擎都一样」。
  /// 这里每 2 秒兜底检查一次：想播、没在播、也没在装载/推进、
  /// 且已经到句尾，就手动推进。
  Timer? _watchdog;
  DateTime _lastWatchdogAdvance = DateTime.fromMillisecondsSinceEpoch(0);

  /// 上次自动清理缓存的时间（节流：每 5 分钟最多清一次）
  DateTime _lastTrim = DateTime.fromMillisecondsSinceEpoch(0);

  String? _lastNotice;

  /// 在线语音出现过明显等待（合成跟不上播放）。
  ///
  /// 面板据此提示「网络卡的话可以换成离线系统语音」——只在真的卡过才提示，
  /// 不然每次打开听书都弹一条提示很烦。
  bool _slowNetwork = false;
  bool get slowNetwork => _slowNetwork;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<ProcessingState>? _stateSub;

  /// 两条订阅绑在哪个 epoch 上。换章会 `_epoch++`，旧订阅即使还在也
  /// 会丢弃所有事件——必须按 epoch 重绑，否则「看着有监听、其实全被忽略」。
  int _boundEpoch = -1;

  int get chapterIndex => _chapter?.chapterIndex ?? 0;

  /// 当前读到第几段 —— **原始语段下标**（界面坐标）。
  ///
  /// 多角色重切后在内部是细段下标，对外一律换回原始下标：阅读页的
  /// `_segStarts` 是按原始 `speechRanges()` 算的，报细段下标就会高亮到别的行。
  int get segmentIndex => _segMap.isEmpty
      ? _segmentIndex
      : _segMap[_segmentIndex.clamp(0, _segMap.length - 1)];
  bool get isPlaying => _playing;

  /// 用户主动暂停过（合成还没结束就按了暂停）。
  ///
  /// 首块合成要一两秒，这期间按暂停如果只置 `_playing=false`，
  /// 合成完成后 `_loadSegment(autoplay: true)` 又会把声音放出来——
  /// 表现为「点了暂停，过两秒自己开始读」。
  bool _pausedByUser = false;

  /// 是否还有没合成好的部分（此时进度条右上角会显示「缓冲中」）
  bool get building => _plan != null && _plan!.realCount < _plan!.count;
  int get buildDone => _plan?.realCount ?? 0;
  int get buildTotal => _plan?.count ?? 0;
  int get bufferDone => _plan?.realCount ?? 0;
  int get bufferTotal => _plan?.count ?? 0;

  /// 原始下标 → 细段下标（多角色重切后第一条属于它的细段）。
  ///
  /// 没重切时恒等返回。找不到（越界）就返回 0，绝不抛异常 ——
  /// 这条路径由用户手势驱动，抛出来就是「点一下正文就崩」。
  int _fineIndexOf(int original) {
    if (_segMap.isEmpty) return original;
    for (var i = 0; i < _segMap.length; i++) {
      if (_segMap[i] >= original) return i;
    }
    return _segMap.length - 1;
  }

  int _origIndexOf(int fine) =>
      _segMap.isEmpty ? fine : _segMap[fine.clamp(0, _segMap.length - 1)];

  int get totalSegments =>
      _segMap.isEmpty ? (_plan?.count ?? 0) : (_segMap.last + 1);

  /// 整章时长。未合成的段用字数估算，所以从第一秒起就有完整长度。
  Duration get duration => Duration(milliseconds: _plan?.totalMs ?? 0);

  /// 已经合成出来的音频时长（用于在进度条上画「已缓冲」）
  ///
  /// 口径不变：从当前段到章末，已预备或已知真实时长的段的总时长。只是不再
  /// 每次读都重扫——预备表或计划时长没变就直接取缓存（性能卡 B3）。
  Duration get buffered {
    final plan = _plan;
    if (plan == null) return Duration.zero;
    return Duration(
      milliseconds: _buffered.msFrom(
        _segmentIndex,
        plan: plan,
        preparedRevision: _preparedAhead.revision,
        isReady: _preparedAhead.containsKey,
      ),
    );
  }

  bool get planEstimate => _plan?.hasEstimate ?? false;

  /// 全局位置 = 当前句的起点 + 句内播放位置
  Duration get position {
    final plan = _plan;
    if (plan == null) return Duration.zero;
    final base = plan.startOf(_segmentIndex < 0 ? 0 : _segmentIndex);
    return Duration(milliseconds: base + _player.position.inMilliseconds);
  }

  List<SegmentSpan> get spans => _plan?.toSpans() ?? const <SegmentSpan>[];

  String? get lastNotice => _lastNotice;

  AudioSession? _session;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _becomingNoisySub;
  bool _pausedByInterruption = false;

  SegmentSynthesizer get _synth => SegmentSynthesizer(
    edge: _edgeClient,
    system: _systemClient,
    source: _source,
    edgeVoice: _edgeVoice,
    systemEngine: _systemEngine,
    systemVoice: _systemVoice,
    systemLocale: _systemLocale,
    pitch: _pitch,
    langAdaptive: _langAdaptive && _source == SpeechSource.edge,
    // 音色表是异步解析的；还没解析好时用内置默认（四个语种都有），
    // 不会因为「列表还没回来」就把英文段退回中文音色。
    voiceByLang: _voiceByLang ?? _builtinVoiceMap(),
    // 多角色分派：空表 = 不走多角色（缓存键与旧版一致）。
    voiceBySegment: _voiceBySegment,
  );

  /// 段落下标 → 角色音色（多角色模式，由 TtsService 注入）。
  Map<int, String> _voiceBySegment = const {};
  Map<int, String> get voiceBySegment => _voiceBySegment;

  /// 注入角色分派表。**不重载**：调用方自己决定什么时候重载。
  Future<void> setVoiceBySegment(Map<int, String> map) async {
    _voiceBySegment = Map<int, String>.unmodifiable(map);
  }

  /// 当前这一章的语段（TtsService 做角色识别要用）。
  List<String> get currentSegments => _chapter?.segments ?? const [];

  /// 换一批语段（多角色重切后长度变了）。只换正文与对照表，**不装载、不播放**。
  ///
  /// 【为什么单独一个方法而不是改 [loadChapter] 的参数】
  /// 重切发生在「正在播」的时候：用户点了「多角色朗读」。此时不能走
  /// `loadChapter`（它会 `_halt` + 从第 0 句开始重新装载，听感上是断一下再从头）。
  /// 这里只把数据换掉，由调用方接着调 [reloadForSpeakers] 从同一句续读。
  Future<void> setSegments(
    List<String> segments, {
    List<int> segMap = const [],
  }) async {
    final ch = _chapter;
    if (ch == null || segments.isEmpty) return;
    // 先记下「现在读到原始第几段」再换表：换完 _segMap 就换了坐标系，
    // 必须趁旧表还在时换算，否则「点了多角色朗读」会让用户跳回别处。
    final anchor = _origIndexOf(_segmentIndex);
    _chapter = TtsChapterData(
      chapterIndex: ch.chapterIndex,
      chapterName: ch.chapterName,
      segments: segments,
      bookName: ch.bookName,
      bookId: ch.bookId,
      coverUri: ch.coverUri,
      segMap: segMap,
    );
    _segMap = segMap;
    _preparedAhead.clear();
    _prefetchRun = null;
    _plan = SpeechPlan(segments, msPerChar: _msPerChar);
    _segmentIndex = _fineIndexOf(anchor).clamp(0, segments.length - 1);
  }

  /// 换了角色音色之后，从当前这一句重新合成续读。
  ///
  /// 不能只改表不重载：已经合成好的音频里烘的是旧声音，表改了只会对
  /// 「下一段」生效，用户听到的是「这一段还是原来的人」。重载把
  /// `_preparedAhead` 与 epoch 一起作废，重新按新音色合成。
  Future<void> reloadForSpeakers() async {
    final ch = _chapter;
    if (ch == null) return;
    final at = _segmentIndex;
    final wasPlaying = _playing;
    await loadChapter(
      ch,
      startSegment: at,
      startFine: true, // at 来自内部 _segmentIndex，已是细段下标
      autoPlay: wasPlaying,
    );
  }

  /// 立即可用的语种→音色表（内置表，不需要联网）。
  ///
  /// 与 [_resolveVoiceMap] 的差别只是候选集：这里只有内置的十几条，
  /// 但已经覆盖中/英/日/韩，足够在首章合成时就把语言分流做对。
  Map<SpeechLang, String> _builtinVoiceMap() {
    if (_voiceByLangFallback != null) return _voiceByLangFallback!;
    final out = buildVoiceMap(kEdgeVoices, _edgeVoice);
    _voiceByLangFallback = out;
    return out;
  }

  Map<SpeechLang, String>? _voiceByLangFallback;

  // ------------------------------------------------------------------ //
  // 初始化
  // ------------------------------------------------------------------ //

  Future<void> ensureEngine() async {
    if (_ready) return;
    await _ensureCacheDir();
    if (_source == SpeechSource.system) {
      final engines = await _systemClient.engines();
      if (engines.isEmpty) {
        throw StateError(
          '这台设备没有可用的系统语音引擎。请到「系统设置 → 文字转语音」'
          '安装并启用一个引擎与中文语音包，或切换回在线语音。',
        );
      }
    }
    await _player.setSpeed(_rate);
    _ready = true;
  }

  Future<Directory> _ensureCacheDir() async {
    final d = _cacheDir;
    if (d != null) return d;
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/moyue_tts');
    if (!await dir.exists()) await dir.create(recursive: true);
    _cacheDir = dir;
    return dir;
  }

  /// 系统里是否有可用的中文语音（在线语音恒为 true）。
  Future<bool> hasChineseVoice() async {
    if (_source == SpeechSource.edge) return true;
    try {
      final list = await _systemClient.voices(_systemEngine);
      return list.any((v) => v.locale.startsWith('zh') && v.installed);
    } catch (_) {
      return false;
    }
  }

  /// 启动期直接指定语音来源（runApp 之前调用）。
  void configureSource(SpeechSource value, {String voice = kDefaultEdgeVoice}) {
    _source = value;
    _edgeVoice = voice;
    _invalidateVoiceMap();
  }

  /// 切换语音来源。已合成的音频按来源分文件缓存，切回来不用重新合成。
  Future<void> setSource(SpeechSource value) async {
    if (_source == value) return;
    _pitchReloadTimer?.cancel();
    _pitchReloadTimer = null;
    final wasPlaying = _playing;
    final at = _segmentIndex;
    await _halt();
    _source = value;
    _ready = false;
    _slowNetwork = false;
    _systemVoice = '@default';
    _invalidateVoiceMap();
    _lastNotice = value == SpeechSource.edge
        ? '已切换到在线语音，无需设备语音引擎，但需要联网。'
        : '已切换到系统语音，将用系统引擎合成音频文件播放，需要已安装中文语音包。';
    final ch = _chapter;
    if (ch != null && wasPlaying) {
      await loadChapter(ch, startSegment: at, startFine: true, autoPlay: true);
    }
  }

  /// 列出可用音色（听书当前来源）。
  Future<List<({String name, String label, String locale, bool installed})>>
  voices() => voicesFor(_source);

  /// 按【指定来源】列出音色。
  ///
  /// 「文字转语音」工具箱可以在不动听书设置的前提下单独切到在线/系统，
  /// 音色列表必须跟着它自己选的源走。以前只有 voices()（绑死 _source），
  /// 于是听书切到系统语音、设备又没装中文语音包时，工具箱就算点了「在线语音」
  /// 也拿不到在线音色，看起来就像「在线语音没显示」。
  Future<List<({String name, String label, String locale, bool installed})>>
  voicesFor(SpeechSource source) async {
    if (source == SpeechSource.edge) {
      try {
        final list = await _edgeClient.voices();
        // 拿到服务端列表就顺手把「语种 → 音色」表刷新一遍：
        // 服务端音色的音质与自然度比内置表里的旧音色好，而且
        // 语言自适应要选「同性别、同地区」的音色，候选集越大越准。
        _invalidateVoiceMap();
        unawaited(_resolveVoiceMap());
        return [
          for (final v in list)
            (name: v.id, label: v.label, locale: v.locale, installed: true),
        ];
      } catch (_) {
        // 拉不到就用内置表（含中英日韩），不影响任何功能
        return [
          for (final v in kEdgeVoices)
            (name: v.id, label: v.label, locale: v.locale, installed: true),
        ];
      }
    }
    try {
      final list = await _systemClient.voices(_systemEngine);
      return [
        for (final v in list)
          (
            name: v.id,
            label: v.installed ? v.label : '${v.label}（未安装）',
            locale: v.locale,
            installed: v.installed,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<List<SystemEngine>> systemEngines() => _systemClient.engines();

  Future<void> openSystemSpeechSettings() => _systemClient.openSettings();

  /// 把朗读音量压到背景，或不压。
  ///
  /// 0.2 不是随手取的：语音内容压到 -14 dB 左右还听得清，压太多等于静音、
  /// 压太少盖不住提示音。8 秒兜底是因为一部分车机 / 蓝牙设备只发 duck
  /// begin、不发 end —— 没有兜底就会整章都在「蚊子叫」。
  void _duck(bool on) {
    if (on == _ducked) return;
    _ducked = on;
    _duckTimer?.cancel();
    if (on) {
      unawaited(_player.setVolume(0.2));
      _duckTimer = Timer(const Duration(seconds: 8), () {
        if (_ducked) _duck(false);
      });
    } else {
      unawaited(_player.setVolume(1.0));
    }
  }

  Future<void> configureAudioSession() async {
    if (_session != null) return;
    try {
      _session = await AudioSession.instance;
      await _session!.configure(AudioSessionConfiguration.speech());

      _interruptionSub = _session!.interruptionEventStream.listen((event) {
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              // 导航播报 / 来电提示音这类「短暂让路」，以前是空实现什么都不做，
              // 提示音直接盖着朗读在响。现在压音量，不停 —— 停了就得用户
              // 自己去点恢复，而提示音通常只有两三秒。
              _duck(true);
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              if (_playing) {
                _pausedByInterruption = true;
                pause();
              }
          }
          return;
        }
        _duck(false);
        if (_pausedByInterruption) {
          _pausedByInterruption = false;
          play();
        }
      });

      _becomingNoisySub = _session!.becomingNoisyEventStream.listen((_) {
        if (_playing) {
          _pausedByInterruption = true;
          pause();
        }
      });
    } catch (_) {
      // 音频会话配置失败不影响朗读，只是失去自动暂停能力
    }
  }

  // ------------------------------------------------------------------ //
  // 装载一章（只等首句，不等整章）
  // ------------------------------------------------------------------ //

  /// 装载一章并（可选）开始播放。
  ///
  /// [startSegment] 是「从第几句开始」。首句合成完就返回并开播，
  /// 后面的句子由 [_prefetch] 在后台预取——这就是「边合成边听」。
  ///
  /// [startSegment] 默认按**原始下标**（界面坐标）解释；[startFine] 为 true
  /// 时按细段下标（多角色重切后内部续读用，见 [_fineIndexOf]）。
  Future<void> loadChapter(
    TtsChapterData data, {
    int startSegment = 0,
    bool startFine = false,
    bool autoPlay = true,
  }) async {
    // 先清掉上一轮的暂停标记，再开始异步装载：这样装载过程中用户按暂停
    // 会被 _loadSegmentBody 看到，不会被后面的 await 结束覆盖回去。
    _pausedByUser = false;
    final wantedPlay = autoPlay;
    await _halt();
    final epoch = ++_epoch;
    if (kDebugMode) {
      debugPrint(
        'TTS|loadChapter epoch=$epoch start=$startSegment '
        'play=$autoPlay segs=${data.segments.length}',
      );
    }
    await ensureEngine();
    if (epoch != _epoch) return;
    await configureAudioSession();
    if (epoch != _epoch) return;

    _chapter = data;
    // 先把上一章学到的「每字多少毫秒」接过来，再按它估这一章的时间轴。
    // 章节之间语速基本一致，进度条一开始就接近真实长度，不会先显示
    // 「总时长 8 分钟」再一路往下缩。上一章真实样本太少时它原样返回
    // 当前值（见 SpeechPlan.calibratedMsPerChar）。
    final prevPlan = _plan;
    if (prevPlan != null) _msPerChar = prevPlan.calibratedMsPerChar();
    _plan = SpeechPlan(data.segments, msPerChar: _msPerChar);
    _preparedAhead.clear();
    _prefetchRun = null;
    _atSegmentEnd = false;
    _consecutiveFailures = 0;
    final cacheDir = await _ensureCacheDir();
    if (epoch != _epoch) return;
    _store = ChunkStore(cacheDir, _synth);
    // 节流自动清理：2 天过期 + 500MB 上限（不会每次切章都跑）
    if (DateTime.now().difference(_lastTrim).inMinutes >= 5) {
      _lastTrim = DateTime.now();
      unawaited(_store!.trim());
    }
    _segMap = data.segMap;
    _segmentIndex = (startFine ? startSegment : _fineIndexOf(startSegment))
        .clamp(0, data.segments.isEmpty ? 0 : data.segments.length - 1);
    if (data.bookName.isNotEmpty) bookName = data.bookName;
    if (data.bookId.isNotEmpty) bookId = data.bookId;
    if (data.chapterName.isNotEmpty) chapterName = data.chapterName;
    if (data.coverUri != null) coverUri = data.coverUri;

    _publishMedia();
    _lastNotice = null;
    // 装载首段期间按「打算播」的状态发布（processing=buffering）：如果播报
    // playing:false，audio_service 会退出前台服务并释放唤醒锁；后台/锁屏时
    // 再想从 playing:false 变回 true 会被 Android 12+ 限制，听书就在这里
    // 悄无声息地停掉。用户中途按暂停时 pause() 会立刻发布 false。
    final play = wantedPlay && !_pausedByUser;
    _publishState(
      playing: play,
      processing: AudioProcessingState.buffering,
    );
    _events.add(TtsBuildProgress(0, data.segments.length));

    try {
      // 合成期间用户按了暂停：合成完也不许自动开声
      _desiredPlaying = play;
      // 首段先独占合成通道：预取由 _loadSegmentBody 装载完成后再启动。
      // 以前「预取先行」会和首段现场合成抢在线连接 / 撞系统 TTS 的
      // 单任务引擎（TTS_BUSY → 退避重试），开头就要白等几秒。
      await _loadSegment(_segmentIndex, epoch, autoplay: play);
    } catch (e) {
      if (epoch != _epoch) return;
      _playing = false;
      _lastNotice = '$e';
      _events.add(TtsFailed('语音合成失败：$e'));
      _publishState(playing: false, processing: AudioProcessingState.error);
    }
  }

  // ------------------------------------------------------------------ //
  // 段级合成与播放：一个语段 = 100~180 字的多句合并，12 段优先窗口 +
  // 向后预热 48 段 + 并发合成 + completed 驱动推进。
  //
  // 【v1.22.4 对照 Wenku8_Flutter 的关键修正】
  // 他们的预取只有 3 段、还是串行，却比我们流畅——差别不在预取量，
  // 在「一段」有多大：Wenku8 的 speechSegments(maximum: 240) 把多句
  // 合成一个 80~240 字语段（15~50 秒音频），我们以前是一句一段，
  // 对话短句只有 1~3 秒。每 1~3 秒就要重开 WebSocket / 重调原生
  // synthesizeToFile / 重新 setFilePath，生产速度永远追不上消耗，
  // 预取窗口再大也只是把「见底」往后挪几秒。
  //
  // 现在 splitForSpeech() 按字数合并多句，切换频率降一个数量级；
  // 系统 TTS 原生调用经 SerialTaskQueue 串行化（不再 TTS_BUSY 退避）；
  // 首段装载完成后才启动预取，不与现场合成抢通道。
  // ------------------------------------------------------------------ //

  /// 优先预取窗口：当前语段之后的 12 段（≈ 4~7 分钟音频）。
  ///
  /// 窗口只是**优先级**：补满后 [_prefetch] 再向后预热 [_warmLimit] 段，
  /// 随播放推进不断续上，不一口气把整章几百条请求打出去。
  static const int _lookAhead = 12;
  static const int _warmLimit = 48;

  /// 后台听书时的预取窗口：保留 8 段（约 3~4 分钟音频）足够防卡顿，
  /// 不再把后面的 48 段持续合成完，减少后台联网 / 系统 TTS / CPU 发热。
  static const int _backgroundLookAhead = 8;

  /// 取一句的音频文件（`seg_*` 缓存命中直接用；否则合成落盘）。
  ///
  /// 同句并发请求（预取 vs 现场）经 [InflightCoalescer] 合并成一次合成。
  Future<File?> _prepareSegment(int index, int epoch) async {
    final plan = _plan;
    if (plan == null || index < 0 || index >= plan.count) return null;
    final text = plan.segments[index];
    if (text.trim().isEmpty) return null;
    final dir = await _ensureCacheDir();
    final started = DateTime.now();
    try {
      final file = await _inflight.run(
        '${_synth.cacheKey(text.trim(), index)}@$epoch',
        () => _synth.synthesize(
          index,
          text,
          dir,
          cancelled: () => epoch != _epoch,
        ),
      );
      // 等这一句的时间过长，说明网络跟不上，面板据此提示换离线语音
      if (file != null && _source == SpeechSource.edge) {
        final ms = DateTime.now().difference(started).inMilliseconds;
        if (ms > 2200) _slowNetwork = true;
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  /// 装载并播放第 [index] 句——段级播放的核心入口。
  ///
  /// [restore] 是句内偏移（拖进度条落进这一句的中间时用）。
  Future<void> _loadSegment(
    int index,
    int epoch, {
    Duration restore = Duration.zero,
    bool? autoplay,
  }) async {
    final plan = _plan;
    if (plan == null) return;
    if (index >= plan.count) {
      await _onChapterEnd(epoch);
      return;
    }
    if (epoch != _epoch) return;
    final seq = ++_loadSeq;
    _loadsInFlight++;
    var crashed = false;
    try {
      await _loadSegmentBody(
        index,
        epoch,
        seq,
        restore: restore,
        autoplay: autoplay,
      );
    } catch (e) {
      crashed = true;
      if (epoch == _epoch) {
        // 文件被清掉 / 平台返回错误：丢掉这条缓存，当成本句失败处理。
        // 以前这里直接把异常抛进 unawaited 的推进链，整本书就静默停在这一句。
        _preparedAhead.remove(index);
        _consecutiveFailures++;
        _lastNotice = '第 ${index + 1} 句装载失败，已跳过（$e）';
        _events.add(TtsBuildProgress(index + 1, plan.count));
      }
    } finally {
      _loadsInFlight--;
    }
    if (!crashed || epoch != _epoch) return;
    if (_consecutiveFailures >= 3) {
      _playing = false;
      _desiredPlaying = false;
      _disarmWatchdog();
      _lastNotice = '连续三句合成失败，已暂停（可重试或切换音色）';
      _events.add(TtsFailed(_lastNotice!));
      _publishState(playing: false, processing: AudioProcessingState.error);
      return;
    }
    // 跳过坏句继续读，不让一句失败终结整本
    await _loadSegment(index + 1, epoch, autoplay: autoplay ?? _desiredPlaying);
  }

  Future<void> _loadSegmentBody(
    int index,
    int epoch,
    int seq, {
    Duration restore = Duration.zero,
    bool? autoplay,
  }) async {
    final plan = _plan!;
    final play = autoplay ?? _desiredPlaying;

    // 1. 拿音频：预取命中秒开，否则现场合成（与预取共用同一次合成）
    File? file = _preparedAhead.remove(index);
    if (file == null) {
      // 现场合成要等网络：先报 buffering，别让界面看起来像卡死。
      // 这里必须按「打算播」的 play 发布，不能读 _playing：刚换章时它是
      // false，一发布 playing:false 前台服务就被撤掉，下一章在后台起不来。
      _publishState(
        playing: play && !_pausedByUser,
        processing: AudioProcessingState.buffering,
        position: position,
      );
      file = await _prepareSegment(index, epoch);
      if (epoch != _epoch || seq != _loadSeq) return;
    }
    if (file == null) {
      // 时长归零：不留「永远不会读」的空白（拖动到那里会反复重试）
      plan.markMissing(index);
      if (plan.segments[index].trim().isEmpty) {
        await _loadSegment(index + 1, epoch, autoplay: play);
        return;
      }
      // 单句失败不整本停：跳过这一句继续（「加载失败保留正文」），
      // 连续 3 句失败才认输——瞬时断流不该让用户听不了书。
      if (++_consecutiveFailures >= 3) {
        _playing = false;
        _desiredPlaying = false;
        _lastNotice = '连续三句合成失败，已暂停（可重试或切换音色）';
        _events.add(TtsFailed(_lastNotice!));
        _publishState(playing: false, processing: AudioProcessingState.error);
        return;
      }
      _lastNotice = '第 ${_origIndexOf(index) + 1} 句没能合成，已跳过';
      _events.add(TtsBuildProgress(index + 1, plan.count));
      await _loadSegment(index + 1, epoch, autoplay: play);
      return;
    }
    _consecutiveFailures = 0;

    // 2. 切到这一语段：一次调用带初始位置，省掉 setFilePath + seek 两次平台往返
    _atSegmentEnd = false;
    _segmentIndex = index;
    final dur =
        await _player.setFilePath(
          file.path,
          initialPosition: restore > Duration.zero ? restore : null,
        ) ??
        _player.duration;
    await _player.setSpeed(_rate);
    if (epoch != _epoch || seq != _loadSeq) return;

    // 3. 用真实时长校正时间轴（进度条越听越准）
    if (dur != null && dur.inMilliseconds > 0) {
      plan.applyReal(index, dur.inMilliseconds);
    }
    _emitSegment(index);
    // 合成期间用户按了暂停：装载完也不许自动开声
    final shouldPlay = play && !_pausedByUser;
    _playing = shouldPlay;
    _desiredPlaying = shouldPlay;
    _publishState(
      playing: shouldPlay,
      processing: AudioProcessingState.ready,
      position: position,
    );
    if (shouldPlay) {
      if (_atSegmentEnd || (dur != null && restore >= dur)) {
        // 恢复位置恰好在句尾：直接推进到下一句
        unawaited(_runAdvance(epoch));
      } else {
        _startPlayback();
      }
    }
    unawaited(_prefetch(epoch));
  }

  /// 后台预取：并发 worker 把「优先窗口 + 整章」补进 [_preparedAhead]。
  ///
  /// 三个要点（v1.22.3，旧版「3 句串行 + 失败 return」是卡顿根因）：
  ///   - 并发 `_synth.concurrency` 条（在线 3 / 系统 1）；
  ///   - 单句失败只跳过（记 tried），**绝不掐整条预取链**；
  ///   - 窗口补满后继续向后整章预热——用户「预存多点」的诉求。
  Future<void> _prefetch(int epoch) async {
    if (_prefetchRun != null) return;
    final run = Object();
    _prefetchRun = run;
    final tried = <int>{};
    try {
      Future<void> worker() async {
        while (epoch == _epoch && identical(_prefetchRun, run)) {
          final plan = _plan;
          if (plan == null) return;
          final fg = _foreground;
          final next = nextPrefetchTarget(
            count: plan.count,
            current: _segmentIndex,
            lookAhead: fg ? _lookAhead : _backgroundLookAhead,
            warmLimit: fg ? _warmLimit : _backgroundLookAhead,
            isReady: _preparedAhead.containsKey,
            isTried: tried.contains,
          );
          if (next == null) return;
          tried.add(next); // 认领：并发 worker 不会抢同一句
          final file = await _prepareSegment(next, epoch);
          if (epoch != _epoch || !identical(_prefetchRun, run)) return;
          if (file != null) _preparedAhead[next] = file;
          // 失败只跳过这一句（本轮 tried 不再挑），下一轮会重新尝试
        }
      }

      final workers = _foreground
          ? _synth.concurrency
          : (_synth.concurrency > 2 ? 2 : _synth.concurrency);
      await Future.wait([
        for (var i = 0; i < workers; i++) worker(),
      ]);
    } finally {
      if (identical(_prefetchRun, run)) _prefetchRun = null;
    }
  }

  /// 把一章的音频缓存到本地（目录勾选「同时缓存朗读音频」时用）。
  ///
  /// 直接落 `seg_*` 段缓存——播放链路就是按句读 `seg_*` 的，预缓存即命中。
  /// 以前落块缓存（chk_*）在段级播放下根本不会被读到，纯浪费空间。
  Future<int> warmChapterAudio(
    List<String> segments, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (segments.isEmpty) return 0;
    final dir = await _ensureCacheDir();
    var done = 0;
    for (var i = 0; i < segments.length; i++) {
      if (cancelled?.call() ?? false) break;
      try {
        await _synth.synthesize(i, segments[i], dir, cancelled: cancelled);
      } catch (_) {}
      done = i + 1;
      onProgress?.call(done, segments.length);
    }
    return done;
  }

  /// 取消正在进行的预合成（切章、停播时）
  void cancelWarm() {
    _prefetchRun = null;
  }

  /// 开始播放，**不等待**。
  ///
  /// just_audio 的 `Future play()` 要到本次播放结束（读完 / 被暂停 / 被 stop）
  /// 才会 complete。谁要是 `await` 它，就会一直卡在这一行直到这章读完。
  void _startPlayback() {
    _armWatchdog();
    // 每次开声都要确认监听在：`_halt()`（换章 / 切源 / 停播）会把两条
    // 订阅一起 cancel 掉，而自动开播走的是 `loadChapter → _loadSegment`，
    // 不经过 `play()`。以前只在 play() 里绑，于是「装载完第一句就直接开声」
    // 的路径上根本没有 completed 监听 —— 第一句放完就静默停住，
    // 在线与系统引擎一模一样（这正是「听一句就停」的根因）。
    _ensurePlayerStreams(_epoch);
    _player.play().catchError((Object e) {
      _playing = false;
      _lastNotice = '$e';
      _events.add(TtsFailed('播放失败：$e'));
      _publishState(playing: false, processing: AudioProcessingState.error);
    });
  }

  /// 开播后挂上看门狗（已在跑就复用）。
  void _armWatchdog() {
    if (_watchdog != null) return;
    // 后台只当兜底看门狗，间隔从 2 秒放宽到 5 秒，少唤醒 CPU。
    _watchdog = Timer.periodic(
      Duration(seconds: _foreground ? 2 : 5),
      (_) {
        if (!_desiredPlaying || _pausedByUser) return;
        if (_loadsInFlight > 0 || _advancing) return;
        if (_player.playing) return;
        final ps = _player.processingState;
        final dur = _player.duration;
        final pos = _player.position;
        final atEnd =
            _atSegmentEnd ||
            ps == ProcessingState.completed ||
            (dur != null &&
                dur > Duration.zero &&
                pos >= dur - const Duration(milliseconds: 120));
        if (!atEnd) return;
        // 推进失败会立刻回到这里，看门狗节奏内别打转
        final now = DateTime.now();
        if (now.difference(_lastWatchdogAdvance) <
            const Duration(milliseconds: 1500)) {
          return;
        }
        _lastWatchdogAdvance = now;
        unawaited(_runAdvance(_epoch));
      },
    );
  }

  void _disarmWatchdog() {
    _watchdog?.cancel();
    _watchdog = null;
  }

  // ------------------------------------------------------------------ //
  // 播放控制
  // ------------------------------------------------------------------ //

  int _lastPosPublishMs = 0;

  /// 只在前台订阅播放器位置流，并限制到最多约 1 秒发布一次。
  ///
  /// just_audio 的 positionStream 在播放时约 200ms 一次；通知栏 / 锁屏进度
  /// 本来就会按 updatePosition + speed 自行外推，没必要每 200ms 跨平台重建
  /// PlaybackState（后台听书时还会持续唤醒 Dart 与 MediaSession）。
  void _bindPosition(int epoch) {
    _posSub?.cancel();
    _posSub = _player.positionStream.listen((p) {
      if (epoch != _epoch) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastPosPublishMs < 1000) return;
      _lastPosPublishMs = now;
      _publishState(
        playing: _playing,
        processing: _mapProcessing(_player.processingState),
        position: position,
      );
    });
  }

  void _bindPlayerStreams(int epoch) {
    _boundEpoch = epoch;
    _posSub?.cancel();
    _posSub = null;
    _stateSub?.cancel();
    if (_foreground) _bindPosition(epoch);
    _stateSub = _player.processingStateStream.listen((s) {
      if (epoch != _epoch) return;
      if (s != ProcessingState.completed) return;
      _onSegmentCompleted();
    });
  }

  /// 确保当前 epoch 的播放状态监听已挂上；后台时不强求位置订阅。
  void _ensurePlayerStreams(int epoch) {
    if (_boundEpoch == epoch && _stateSub != null) {
      if (_foreground && _posSub == null) {
        _lastPosPublishMs = 0;
        _bindPosition(epoch);
      }
      return;
    }
    _bindPlayerStreams(epoch);
  }

  /// 当前句播完：推进到下一句。
  ///
  /// completed 在 just_audio 里是**持续状态**，暂停/竞态期间也可能收到：
  /// 不该自动开声时只记 [_atSegmentEnd]，用户点播放时再推进
  /// （否则 resume 会让已 completed 的播放器干等，永远没有新事件——「停住」）。
  void _onSegmentCompleted() {
    final plan = _plan;
    if (plan == null) return;
    if (_playingOutro) return;
    // 装载/换句进行中：这个 completed 属于旧句，不许推进
    // （否则会跳句——seek 到第 N 句的现场合成期间旧句播完，直接跳到 N+1）
    if (_loadsInFlight > 0) return;
    _atSegmentEnd = true;
    final pos = plan.durationOf(_segmentIndex);
    if (pos > 0) {
      _publishState(
        playing: _playing,
        processing: AudioProcessingState.completed,
        position: position,
      );
    }
    if (!_desiredPlaying || !_playing) return;
    unawaited(_runAdvance(_epoch));
  }

  /// 推进到下一句（同一时间只允许一条推进链，防 completed 竞态重入）。
  Future<void> _runAdvance(int epoch) async {
    if (_advancing) return;
    _advancing = true;
    try {
      await _advance(epoch);
    } finally {
      _advancing = false;
    }
  }

  /// 自然推进：下一句 / 章末衔接。失败重试一次，绝不一次失败就整本停。
  Future<void> _advance(int epoch) async {
    if (epoch != _epoch) return;
    if (_playingOutro) return;
    final plan = _plan;
    if (plan == null) return;
    if (_segmentIndex + 1 < plan.count) {
      await _loadSegment(_segmentIndex + 1, epoch);
      return;
    }
    await _onChapterEnd(epoch);
  }

  /// 最后一章读完时的收尾播报：当前音色、原 1 倍速念完再停。
  static const String _completionNotice = '已播完最新章节，去听听其他内容吧';

  /// 用当前选中的音色、固定 1 倍速播放完本提示，播完返回 true。
  ///
  /// 这里不经过正文 plan，也不高亮：只借用同一个播放器和当前音源合成一句
  /// 提示音频。期间 [_playingOutro] 会挡住正文的 completed 推进与播放键重入。
  Future<bool> _playCompletionPrompt(int epoch) async {
    if (epoch != _epoch) return false;
    _playingOutro = true;
    _playing = false;
    _desiredPlaying = false;
    _disarmWatchdog();
    try {
      final dir = await _ensureCacheDir();
      if (epoch != _epoch) return false;
      // _synth 的 rate 默认 1.0（听书链路语速不写进合成参数），音色取当前设置；
      // 多角色分派在 index=-1 时不会命中，固定用当前全局音色。
      final file = await _synth.synthesize(
        -1,
        _completionNotice,
        dir,
        cancelled: () => epoch != _epoch,
      );
      if (epoch != _epoch || file == null) return false;
      await _player.setFilePath(file.path);
      if (epoch != _epoch) return false;
      // 播报固定原 1 倍速，不受用户当前倍速影响。
      await _player.setSpeed(1.0);
      if (epoch != _epoch) return false;
      await _player.play();
      if (epoch != _epoch) return false;
      _playing = false;
      _desiredPlaying = false;
      try {
        await _player.setSpeed(_rate);
      } catch (_) {}
      if (epoch != _epoch) return false;
      _publishState(playing: false, processing: AudioProcessingState.completed);
      return true;
    } catch (_) {
      if (epoch == _epoch) {
        _playing = false;
        _desiredPlaying = false;
        try {
          await _player.setSpeed(_rate);
        } catch (_) {}
      }
      return false;
    } finally {
      if (epoch == _epoch) _playingOutro = false;
    }
  }

  /// 本章读完：换下一章或收尾。
  Future<void> _onChapterEnd(int epoch) async {
    if (epoch != _epoch) return;
    _disarmWatchdog();
    _events.add(TtsChapterFinished(chapterIndex));
    // 「听过的自动清理」：听完一章就把该章的块缓存删掉（seg_* 保留给 TTL）。
    // 延后 8 秒：别和下一章首句的合成撞车。
    final store = _store;
    final plan = _plan;
    if (store != null && plan != null) {
      unawaited(
        Future<void>.delayed(
          const Duration(seconds: 8),
          () => store.purgeListened(plan),
        ),
      );
    }
    final loader = chapterLoader;
    if (loader == null) {
      _playing = false;
      _desiredPlaying = false;
      _publishState(playing: false, processing: AudioProcessingState.completed);
      _events.add(const TtsStopped());
      return;
    }
    // 换章空隙里不要先发布 playing:false：audio_service 会因此退出前台服务、
    // 释放唤醒锁；锁屏/后台下等下一章正文回来再发布 playing:true 时，
    // Android 12+ 禁止后台重新拉起前台服务，播放器就停在这里了。
    // 这里保持「播放中 + buffering」，等下一章首段真正装载后再自然衔接。
    _playing = true;
    _desiredPlaying = true;
    _publishState(
      playing: true,
      processing: AudioProcessingState.buffering,
      position: position,
    );
    // 取下一章正文要走网络（书源 / 文库），偶发超时很常见。
    // 以前一次失败就整本停下，用户在「最后一句话读完」之后听到的
    // 就是一句「合成失败」——重试两次能挡掉绝大多数抖动。
    TtsChapterData? next;
    Object? err;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (epoch != _epoch) return;
      try {
        next = await loader(1);
        err = null;
        break;
      } catch (e) {
        err = e;
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: 600 + attempt * 900),
          );
        }
      }
    }
    if (epoch != _epoch) return;
    if (next != null) {
      // 等正文期间用户按过暂停的话，装好也不自动开声；loadChapter 默认会清掉
      // 暂停标记，所以用 autoPlay 把「保持暂停」传进去。
      final auto = !_pausedByUser;
      await loadChapter(next, autoPlay: auto);
      return;
    }
    if (err != null) {
      _playing = false;
      _desiredPlaying = false;
      _publishState(playing: false, processing: AudioProcessingState.error);
      _events.add(TtsFailed('下一章内容没能加载（$err），已暂停'));
      return;
    }
    // loader 对「没有下一章」返回 null：整本读完，先用当前音色 1 倍速
    // 播报完本提示，再收尾停止。界面不在也能自己走完。
    final played = await _playCompletionPrompt(epoch);
    if (epoch != _epoch) return;
    _playing = false;
    _desiredPlaying = false;
    _publishState(
      playing: false,
      processing: AudioProcessingState.completed,
    );
    _events.add(TtsStopped(reason: played ? '' : '已经读到最后一章'));
  }

  void _emitSegment(int seg) {
    // 对外报**原始下标**：阅读页的高亮、面板的「第 N 句 / 共 M 句」都按
    // 它自己那份 `speechRanges()` 算，报细段下标会高亮到别的行。
    _events.add(TtsSegmentStarted(chapterIndex, _origIndexOf(seg)));
    _publishState(
      playing: _playing,
      processing: _mapProcessing(_player.processingState),
      position: position,
    );
  }

  /// 从第 [segment] 句开始播（长按段落、点句子、拖进度条都走这里）。
  ///
  /// 段级播放：直接装载那一句的音频文件（预取命中秒开，否则现场合成），
  /// 不存在「等一整块」的问题。
  ///
  /// [segment] 一律按**原始下标**（界面坐标）解释。多角色重切后内部是细段
  /// 下标，这里只在此处换算一次 —— 界面传进来的永远是它自己那份
  /// `speechRanges()` 的下标，不需要知道重切的存在。
  Future<void> seekToSegment(
    int segment, {
    bool? autoPlay,
    Duration restore = Duration.zero,
    bool fine = false,
  }) async {
    final plan = _plan;
    final ch = _chapter;
    if (plan == null || ch == null) return;
    // 用户主动跳：预取目标变了，旧的预取跑作废
    _prefetchRun = null;
    // 按绝对时间定位时（seek），调用方给的就是细段下标；其余一律从界面坐标换算。
    final seg = (fine ? segment : _fineIndexOf(segment)).clamp(
      0,
      plan.count - 1,
    );
    final play = autoPlay ?? _playing;
    // 先落位再预取：目标句现场合成的同时，后面的句子并行补
    _segmentIndex = seg;
    unawaited(_prefetch(_epoch));
    await _loadSegment(seg, _epoch, restore: restore, autoplay: play);
    if (_playing) unawaited(_prefetch(_epoch));
  }

  /// 停止/暂停之后从原位置继续。
  ///
  /// 停止会把播放器卸掉，位置归零；如果直接 `play()` 就会从头读这一块。
  /// 这里重新装载当前块并 seek 回「第几句」，于是「停止 → 再点听书」
  /// 是接着上次听的地方，而不是从本章开头重来。
  Future<void> resumeLast() async {
    _pausedByUser = false;
    final ch = _chapter;
    final plan = _plan;
    if (ch == null || plan == null) return;
    await ensureEngine();
    await configureAudioSession();
    final seg = _segmentIndex.clamp(0, plan.count - 1);
    await _loadSegment(seg, _epoch, autoplay: true);
    unawaited(_prefetch(_epoch));
  }

  @override
  Future<void> seek(Duration position) async {
    final plan = _plan;
    if (plan == null) return;
    final ms = position.inMilliseconds.clamp(0, plan.totalMs);
    final seg = plan.segmentAt(ms);
    await seekToSegment(
      seg,
      restore: Duration(milliseconds: ms - plan.startOf(seg)),
      fine: true, // plan.segmentAt 给的是细段下标
    );
  }

  @override
  Future<void> play() async {
    if (_playingOutro) return;
    _pausedByUser = false;
    final ch = _chapter;
    if (ch == null) return;
    final plan = _plan;
    if (plan == null) {
      await loadChapter(
        ch,
        startSegment: _segmentIndex,
        startFine: true,
        autoPlay: true,
      );
      return;
    }
    await ensureEngine();
    await configureAudioSession();
    _ensurePlayerStreams(_epoch);
    // completed 是**持续状态**不是新事件：这一句已经播完时点播放，
    // 必须显式推进到下一句，否则播放器停在 completed 上永远不动。
    if (_atSegmentEnd || _player.processingState == ProcessingState.completed) {
      _atSegmentEnd = false;
      _desiredPlaying = true;
      _playing = true;
      _armWatchdog();
      unawaited(_runAdvance(_epoch));
      return;
    }
    _desiredPlaying = true;
    _playing = true;
    _startPlayback();
    _publishState(
      playing: true,
      processing: _mapProcessing(_player.processingState),
      position: position,
    );
    unawaited(_prefetch(_epoch));
  }

  @override
  Future<void> pause() async {
    _pausedByUser = true;
    _playing = false;
    _disarmWatchdog();
    // 装载/合成进行中时也要记下「用户不想播了」——否则装载完成的瞬间
    // 会按装载前捕获的 play=true 自动开声（「点了暂停过两秒自己开始读」）
    _desiredPlaying = false;
    try {
      await _player.pause();
    } catch (_) {}
    _publishState(
      playing: false,
      processing: _mapProcessing(_player.processingState),
      position: position,
    );
  }

  @override
  Future<void> stop() async {
    await _halt();
    // 故意**不清** `_chapter` / `_plan`：读完最后一章会走到这里，
    // 面板还要显示「刚才读的是哪一章、这一章多长」。
    _publishState(playing: false, processing: AudioProcessingState.idle);
    _events.add(const TtsStopped());
    await super.stop();
  }

  /// 清空朗读音频缓存（`seg_*` / `chk_*` / `chap_*` 全删，目录留着）。
  ///
  /// 先停播再删：播放器还指着这些文件，
  /// 不先停下就跟一边播一边把文件抽掉一样。
  Future<void> clearAudioCache() async {
    await stop();
    _store = null;
    final dir = await _ensureCacheDir();
    try {
      await for (final e in dir.list()) {
        if (e is File) await e.delete();
      }
    } catch (_) {}
  }

  /// 停播并作废本轮合成（切章 / 切源 / 停止时调用）。
  Future<void> _halt() async {
    _disarmWatchdog();
    _pitchReloadTimer?.cancel();
    _pitchReloadTimer = null;
    _playing = false;
    _desiredPlaying = false;
    _atSegmentEnd = false;
    _playingOutro = false;
    _prefetchRun = null;
    _preparedAhead.clear();
    _epoch++;
    await _posSub?.cancel();
    await _stateSub?.cancel();
    _posSub = null;
    _stateSub = null;
    _boundEpoch = -1;
    try {
      await _player.stop();
    } catch (_) {}
  }

  @override
  Future<void> skipToNext() async {
    _events.add(const TtsChapterChangeRequested(1));
    await _switchChapter(1);
  }

  @override
  Future<void> skipToPrevious() async {
    // 已经听了一会儿就先回到本章开头，再点才切上一章（和音乐播放器一致）
    if (_plan != null && position.inSeconds > 3) {
      await seekToSegment(0);
      return;
    }
    _events.add(const TtsChapterChangeRequested(-1));
    await _switchChapter(-1);
  }

  Future<void> _switchChapter(int delta) async {
    final loader = chapterLoader;
    if (loader == null) return;
    try {
      final next = await loader(delta);
      if (next == null) {
        _events.add(const TtsFailed('没有下一章了'));
        return;
      }
      await loadChapter(next, autoPlay: _playing);
    } catch (e) {
      _events.add(TtsFailed('切换章节失败：$e'));
    }
  }

  // ------------------------------------------------------------------ //
  // 导出 / 离线
  // ------------------------------------------------------------------ //

  /// 把一章合成并合并成一个音频文件（分享、离线下载用）。
  Future<File> exportChapterAudio(
    TtsChapterData data, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final dir = await _ensureCacheDir();
    final store = ChunkStore(dir, _synth);
    final plan = SpeechPlan(data.segments, msPerChar: _msPerChar);
    final name =
        'chap_${_sha(data.chapterName)}_${data.chapterIndex}.${_synth.extension}';
    final out = File('${dir.path}/$name');
    final r = await store.exportChapter(
      plan,
      out,
      onProgress: onProgress,
      cancelled: cancelled,
    );
    return r.file;
  }

  /// 「文字转语音」：把任意文本合成成一个音频文件。
  ///
  /// 完全独立于当前正在播放的章节，不改动播放器状态，也不影响听书进度。
  Future<({File file, int totalMs, int skipped})> generateSpeechFile(
    String text, {
    required SpeechSource source,
    required String voice,
    double rate = 1.0,
    double pitch = 1.0,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final dir = await _ensureCacheDir();
    final synth = SegmentSynthesizer(
      edge: _edgeClient,
      system: _systemClient,
      source: source,
      edgeVoice: voice,
      systemEngine: _systemEngine,
      systemVoice: source == SpeechSource.system ? voice : _systemVoice,
      systemLocale: _systemLocale,
      rate: rate,
      pitch: pitch,
    );
    final plan = SpeechPlan(splitForSpeech(text));
    if (plan.count == 0) throw StateError('没有可合成的文字');
    final out = File(
      '${dir.path}/tts_${DateTime.now().millisecondsSinceEpoch}.${synth.extension}',
    );
    final store = ChunkStore(dir, synth);
    final r = await store.exportChapter(
      plan,
      out,
      onProgress: onProgress,
      cancelled: cancelled,
    );
    return (file: r.file, totalMs: r.totalMs, skipped: synth.skipped.length);
  }

  static String _sha(String s) => s.hashCode.toRadixString(16).padLeft(8, '0');

  /// 这一章已经合成到什么程度（0~1），供下载进度显示
  double downloadedRatio(TtsChapterData data) {
    final plan = _plan;
    if (plan == null || _chapter == null) return 0;
    if (plan.segments.join('\u0001') != data.segments.join('\u0001')) return 0;
    return plan.realCount / (plan.count == 0 ? 1 : plan.count);
  }

  // ------------------------------------------------------------------ //
  // 设置项
  // ------------------------------------------------------------------ //

  Future<void> setRate(double rate) async {
    _rate = SpeechRange.clampRate(rate);
    await _player.setSpeed(_rate);
  }

  /// 音调写进 SSML，必须重新合成；系统 WAV 不支持变调，只记录值。
  ///
  /// 音调滑块现在有 40 档，拖动会连发几十次 setPitch；每档都 loadChapter
  /// 会把 UI 拖死。数值立刻生效（面板显示跟着手指走），重载防抖到手停再做。
  Timer? _pitchReloadTimer;

  Future<void> setPitch(double pitch) async {
    final old = _pitch;
    _pitch = SpeechRange.clampPitch(pitch);
    if (_source != SpeechSource.edge || old == _pitch) return;
    _pitchReloadTimer?.cancel();
    _pitchReloadTimer = Timer(const Duration(milliseconds: 260), () {
      _pitchReloadTimer = null;
      unawaited(_reload());
    });
  }

  Future<void> setVoice(String name) async {
    // 这次重载会用上最新的 _pitch，挂着的防抖重载就不必再跑一遍
    final hadPendingPitch = _pitchReloadTimer != null;
    _pitchReloadTimer?.cancel();
    _pitchReloadTimer = null;
    if (_source == SpeechSource.edge) {
      if (_edgeVoice == name && !hadPendingPitch) return;
      _edgeVoice = name;
    } else {
      if (_systemVoice == name) return;
      _systemVoice = name;
    }
    _invalidateVoiceMap();
    await _reload();
  }

  Future<void> setLanguage(String lang) async {
    if (_systemLocale == lang) return;
    _systemLocale = lang;
    await _reload();
  }

  /// 音色/音调变了：按新参数重新合成，并从当前这一句接着播。
  Future<void> _reload() async {
    final ch = _chapter;
    if (ch == null) return;
    final at = _segmentIndex;
    final wasPlaying = _playing;
    await loadChapter(
      ch,
      startSegment: at,
      startFine: true, // at 来自内部 _segmentIndex，已是细段下标
      autoPlay: wasPlaying,
    );
  }

  @override
  Future<void> onTaskRemoved() async {
    // 从最近任务划掉界面不等于「停止听书」：只要还在播（或正在换章缓冲），
    // 就保持前台服务继续读；暂停/停止状态下才顺手收掉通知。
    if (_playing || _desiredPlaying) return;
    await stop();
  }

  Future<void> disposeHandler() async {
    WidgetsBinding.instance.removeObserver(this);
    _disarmWatchdog();
    _pitchReloadTimer?.cancel();
    _pitchReloadTimer = null;
    _duckTimer?.cancel();
    await _interruptionSub?.cancel();
    await _becomingNoisySub?.cancel();
    await _posSub?.cancel();
    await _stateSub?.cancel();
    await _events.close();
    await _player.dispose();
  }

  // ------------------------------------------------------------------ //
  // 对外发布
  // ------------------------------------------------------------------ //

  /// 通知栏 / 锁屏的标题、封面、总时长
  void _publishMedia() {
    final ch = _chapter;
    if (ch == null) return;
    mediaItem.add(
      ch
          .toMediaItem(bookName, fallbackTitle: chapterName)
          .copyWith(duration: duration),
    );
  }

  /// just_audio 的 ProcessingState → audio_service 的 AudioProcessingState。
  /// 两者名字一样但类型不同，直接传会编译不过。
  static AudioProcessingState _mapProcessing(ProcessingState s) => switch (s) {
    ProcessingState.idle => AudioProcessingState.idle,
    ProcessingState.loading => AudioProcessingState.loading,
    ProcessingState.buffering => AudioProcessingState.buffering,
    ProcessingState.ready => AudioProcessingState.ready,
    ProcessingState.completed => AudioProcessingState.completed,
  };

  void _publishState({
    required bool playing,
    AudioProcessingState processing = AudioProcessingState.ready,
    Duration? position,
  }) {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: playing,
        updatePosition: position ?? this.position,
        // 让系统进度条知道「已经缓冲到哪儿」。注意不能小于当前位置，
        // 否则部分 ROM 的锁屏进度条会来回跳。
        bufferedPosition: Duration(
          milliseconds:
              buffered.inMilliseconds >
                  (position ?? this.position).inMilliseconds
              ? buffered.inMilliseconds
              : (position ?? this.position).inMilliseconds,
        ),
        speed: _rate,
      ),
    );
  }

  @visibleForTesting
  void debugEmit(TtsEvent e) => _events.add(e);
}
