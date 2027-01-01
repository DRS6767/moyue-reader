/// 朗读模块的对外门面。
///
/// 界面只认识这个类：它把「整章合成一个音频文件 → 单播放器播放」包起来，
/// 对外暴露播放状态、进度、章节信息与设置项。
///
/// 【为什么要重构】
/// 原来是「一段一个文件、两个播放器轮流播」，段间切换靠事件回调，
/// 结果出现两个声音同时响、高亮和声音对不上、也没法拖进度。
/// 现在整章是一个音频文件，位置只有一个来源（播放器），
/// 「读到哪句」= 拿当前毫秒去时间轴里查表，天然一一对应。
library;

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../core/bus.dart';
import 'audio_concat.dart';
import 'edge_speech.dart';
import 'speaker.dart';
import 'speaker_detect.dart';
import 'speech_params.dart';
import 'tts_audio_handler.dart';
import 'tts_events.dart';
import 'voice_cast.dart';

export 'split.dart'
    show
        splitForSpeech,
        speechRanges,
        isSpeakable,
        withSpokenTitle,
        spokenTitlePrepended,
        spokenKey,
        firstLineIsTitle;

export 'speaker.dart' show Speaker, SpeakerBook, SpeakerMark;

export 'speaker_detect.dart'
    show
        SpeakerDetection,
        SpeakerLayout,
        detectSpeakers,
        detectCast,
        buildSpeakerBook,
        assignSpeakersToSegments,
        assignSpeakersToSegmentsAsync,
        splitRangesBySpeaker;

class TtsVoice {
  final String name;
  final String label;
  final String locale;

  /// 系统源专用：语音数据是否已安装。在线源恒为 true。
  final bool installed;
  const TtsVoice(this.name, this.label, this.locale, {this.installed = true});
}

class TtsService extends ChangeNotifier with WidgetsBindingObserver {
  TtsService._(this.handler) {
    _sub = handler.events.listen(_onEvent);
    // 播放状态以 handler 的 playbackState 为准：从通知栏 / 耳机线控 / 锁屏
    // 改变播放状态时立刻同步过来，不再靠常驻定时器盲轮询。
    _stateSub = handler.playbackState.listen(_onPlaybackState);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  final TtsAudioHandler handler;

  /// 单测可注入受控处理器，验证语音源状态而不启动真实音频服务。
  @visibleForTesting
  TtsService.test(TtsAudioHandler handler) : this._(handler);

  StreamSubscription<TtsEvent>? _sub;
  StreamSubscription<PlaybackState>? _stateSub;
  Timer? _ticker;
  bool _playingNow = false;
  bool _disposed = false;

  /// 是否在前台。只有「前台且正在播放」才需要 250ms 心跳刷新进度；
  /// 退后台听书时停掉心跳，避免持续唤醒 Dart 主线程。
  bool _foreground = true;

  void _onPlaybackState(PlaybackState state) {
    final live = state.playing;
    if (_playingNow == live) return;
    _playingNow = live;
    notifyListeners();
  }

  /// 按需开关 250ms 进度心跳：只是刷新界面用的，后台/暂停都没有存在意义。
  void _syncTicker() {
    if (_foreground && _playingNow) {
      _ticker ??= Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (_foreground && _playingNow) notifyListeners();
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void notifyListeners() {
    // 迟到的设置回调也不能在销毁后重开心跳。
    if (_disposed) return;
    _syncTicker();
    super.notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!_foreground) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    // 回到前台立刻补一帧最新状态，界面不必等下一次心跳或事件。
    _playingNow = handler.isPlaying;
    notifyListeners();
  }

  /// 是否已被明确停止（区别于暂停）。停止后悬浮小组件自动收起。
  bool _stopped = false;
  bool get stopped => _stopped;

  bool _ready = false;
  bool get ready => _ready;

  double rate = 1.0;
  double pitch = 1.0;

  List<TtsVoice> voices = const [];
  String? currentVoice;
  String edgeVoice = kDefaultEdgeVoice;

  SpeechSource get source => _targetSource ?? handler.source;

  /// 中英（日韩）混排时自动切音色。关掉就一律用当前音色。
  bool get langAdaptive => handler.langAdaptive;
  Future<void> setLangAdaptive(bool v) async {
    await handler.setLangAdaptive(v);
    notifyListeners();
  }

  int _cursor = 0;

  // ------------------------------------------------------------------ //
  // 多角色（角色分派 / 角色音色）
  // ------------------------------------------------------------------ //

  /// 是否按角色换音色。关掉 = 一律用当前全局音色（旧的听感，缓存的默认链路）。
  ///
  /// 【为什么默认关】
  /// 打开后语段会被重切（换人处切一刀），段落下标与旧的 `seg_*` 缓存对不上，
  /// 用户升级后第一次听会重新合成。这是**有意的**：只有用户主动按下这个开关，
  /// 才付这份代价。没开过的书永远走老链路，缓存键一个字节都不变。
  bool _speakerMode = false;
  bool get speakerMode => _speakerMode;

  /// 多角色开关的操作串行链：打开要跑 isolate 识别并等待 handler 装载，
  /// 期间若又点了关闭/重开，不能交错执行导致「开关已关但语段仍是重切版」。
  Future<void> _speakerChain = Future<void>.value();

  /// 最近一次识别出的角色分派（界面用来显示「识别到 N 个角色」）。
  SpeakerBook _book = SpeakerBook.empty;
  SpeakerBook get speakerBook => _book;

  /// 角色 id → 用户挑的音色。优先级高于 [Speaker.voice]。
  final Map<String, String> _speakerVoices = {};
  Map<String, String> get speakerVoices => Map.unmodifiable(_speakerVoices);

  /// 「细段 → 原始段」对照表（关掉时清空）。当前实际装载的语段在 handler 里。
  List<int> _segMap = const [];

  /// 开启多角色之前的语段（关闭时原样还回去，界面坐标回到起点）。
  List<String> _origSegments = const [];

  /// 重切后的语段数是否真的变了（变了才有必要让 handler 换 plan）。
  bool get resplit => _segMap.isNotEmpty;

  /// 打开 / 关闭多角色朗读。
  ///
  /// 打开时会**就地**对当前这一章的语段做识别与重切，并从当前位置续读 ——
  /// 不重新从第一章开始，用户不会因为点了一下开关就丢掉进度。
  Future<void> setSpeakerMode(bool on) {
    if (_disposed || _speakerMode == on) return Future<void>.value();
    _speakerMode = on;
    final run = _speakerChain.then((_) => _applySpeakerMode(on));
    _speakerChain = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _applySpeakerMode(bool on) async {
    if (_disposed) return;
    final epoch = _sourceEpoch;
    if (!on) {
      _book = SpeakerBook.empty;
      await _restoreSegments();
      notifyListeners();
      return;
    }
    // 拿**原始**语段：重切过的 `_chapter.segments` 再切一次会丢失界面坐标
    // （切点位置不再对应 `speechRanges`），所以优先用记下来的那一份。
    final segments = _origSegments.isNotEmpty
        ? _origSegments
        : handler.currentSegments;
    if (segments.isNotEmpty) {
      final layout = await _layoutFor(segments);
      if (epoch != _sourceEpoch) return;
      if (layout != null) {
        _lastNotice = _book.isEmpty ? '这一章没认出角色（可能整章都是旁白）' : null;
        // 语段被重切了：先把新语段与对照表交给 handler，再让它从同一句续读。
        // 顺序不能颠倒 —— reload 会用 `_chapter.segments` 重建 plan。
        if (layout.segments.length != segments.length) {
          await handler.setSegments(layout.segments, segMap: layout.segMap);
        }
      }
    }
    if (epoch == _sourceEpoch) await _reloadSpeakerVoices();
  }

  /// 把一批**原始**语段按多角色偏好处理成「真正要装载的那一批」。
  ///
  /// 没开多角色时原样返回，一个字节都不动（缓存键因此与旧版完全一致）。
  /// 开了就重切并返回新的 `segMap`，调用方必须把它塞进 `TtsChapterData`
  /// 一起下发，否则 handler 报出去的下标会与界面错位。
  ///
  /// 【为什么用 Async 版】识别本身是纯 CPU（正则 + 逐字扫描），一章 ~3000 字
  /// 要 100~170ms。以前同步跑在这里，开多角色 / 切章那一下主 isolate 直接卡住
  /// 一个帧以上。现在扔到后台 isolate，界面照常响应；判据完全不变，结果一致。
  Future<SpeakerLayout?> _layoutFor(
    List<String> segments, {
    int? playEpoch,
  }) async {
    final sourceEpoch = _sourceEpoch;
    bool stale() =>
        _disposed ||
        sourceEpoch != _sourceEpoch ||
        (playEpoch != null && playEpoch != _playEpoch);
    if (stale()) return null;
    if (!_speakerMode || segments.isEmpty) {
      _origSegments = segments;
      return null;
    }
    final layout = await assignSpeakersToSegmentsAsync(segments, resplit: true);
    if (stale() || !_speakerMode) return null;
    await handler.setVoiceBySegment(layout.book.voiceBySegment(_speakerVoices));
    if (stale() || !_speakerMode) return null;
    _origSegments = segments;
    _book = layout.book;
    _segMap = layout.segMap;
    return layout;
  }

  /// 关闭多角色：把语段还原成界面那一份，再从当前句续读。
  Future<void> _restoreSegments() async {
    final epoch = _sourceEpoch;
    final original = _origSegments;
    _segMap = const [];
    _book = SpeakerBook.empty;
    await handler.setVoiceBySegment(const {});
    if (epoch != _sourceEpoch) return;
    if (original.isNotEmpty) {
      await handler.setSegments(original, segMap: const []);
    }
    if (epoch == _sourceEpoch) await handler.reloadForSpeakers();
  }

  /// 给某个角色单独指定音色（传空串 = 恢复成用全局音色）。
  ///
  /// **换音色必须重合成**，因为音频里已经烘进了声音。为了不听到旧声音，
  /// 块缓存键与段缓存键都带音色（见 `chunk_store._key` / `synthesizer.cacheKey`）。
  Future<void> setSpeakerVoice(String speakerId, String voice) async {
    if (speakerId.isEmpty) return;
    if (voice.isEmpty) {
      _speakerVoices.remove(speakerId);
    } else {
      _speakerVoices[speakerId] = voice;
    }
    _book = SpeakerBook(
      speakers: [
        for (final s in _book.speakers)
          s.id == speakerId ? s.copyWith(voice: voice) : s,
      ],
      assignment: _book.assignment,
    );
    await _reloadSpeakerVoices();
  }

  Future<void> _reloadSpeakerVoices() async {
    final epoch = _sourceEpoch;
    notifyListeners();
    if (_disposed || !_speakerMode || epoch != _sourceEpoch) return;
    await handler.setVoiceBySegment(_book.voiceBySegment(_speakerVoices));
    if (epoch != _sourceEpoch) return;
    await handler.reloadForSpeakers();
    if (epoch == _sourceEpoch) notifyListeners();
  }

  /// 给本章所有角色**自动**分一副音色（同角色每次都一样，互不撞车）。
  ///
  /// 用 [buildVoiceCast]：稳定哈希 + 性别优先 + 已占用的让开，结果可复现。
  /// 用户已经手挑过的角色不会被覆盖（作为 hints 传进去）。
  Future<void> autoAssignSpeakerVoices() async {
    if (_book.speakers.isEmpty) return;
    final pool = [for (final v in voices) v.name];
    if (pool.isEmpty) {
      toast('音色列表还没取到，等联网后再试');
      return;
    }
    final map = buildVoiceCast(
      _book.speakers,
      pool,
      base: source == SpeechSource.edge ? edgeVoice : (currentVoice ?? ''),
      hints: Map<String, String>.from(_speakerVoices),
    );
    _speakerVoices
      ..clear()
      ..addAll(map);
    _book = SpeakerBook(
      speakers: [
        for (final s in _book.speakers)
          map.containsKey(s.id) ? s.copyWith(voice: map[s.id]) : s,
      ],
      assignment: _book.assignment,
    );
    await _reloadSpeakerVoices();
  }

  /// 当前这一章有哪些角色、各自几句 —— 面板直接渲染这张表。
  List<Speaker> get speakers => _book.speakers;

  /// 当前读到第几句（阅读页用来高亮）
  int get cursor => _cursor;

  /// 正在播的是哪一本书（Book.id）。界面用它区分「这一本的会话」。
  String get bookId => handler.bookId;

  /// 正在播的书名（悬浮控件 / 面板显示）。
  String get bookName => handler.bookName;

  int get activeSegment => handler.segmentIndex;
  int get activeChapterIndex => handler.chapterIndex;

  /// 当前正在读的章节名（跟着自动换章走）。
  ///
  /// 面板的标题必须读这里，而不是打开面板时传进来的那一份：一章读完会自动
  /// 接下一章，传进来的旧值会让面板一直显示上一章。
  String get chapterName => handler.chapterName;

  /// 还有没合成好的部分（首块之外，播放中也在后台补）
  bool get building => handler.building;
  int get buildDone => handler.buildDone;
  int get buildTotal => handler.buildTotal;
  double get buildRatio => handler.buildTotal <= 0
      ? 0
      : (handler.buildDone / handler.buildTotal).clamp(0.0, 1.0);

  /// 当前这一章一共有多少句（进度条按句推进）
  int get totalSegments => handler.totalSegments;

  /// 总时长里有没有估算成分（面板会标「预计」）
  bool get planEstimate => handler.planEstimate;

  /// 已经缓冲（合成好）的时长，用于在进度条上画已缓冲段
  Duration get buffered => handler.buffered;
  double get bufferedRatio {
    final total = handler.duration.inMilliseconds;
    if (total <= 0) return 0;
    return (handler.buffered.inMilliseconds / total).clamp(0.0, 1.0);
  }

  /// 是否已经有可播放的音频（首块合成完就有）
  bool get hasTrack => handler.duration > Duration.zero;

  Duration get position => handler.position;
  Duration get duration => handler.duration;
  List<SegmentSpan> get spans => handler.spans;

  /// 预合成下一章：听完这一章切过去就是秒开
  bool get prefetchNext => handler.prefetchNextChapter;
  set prefetchNext(bool v) => handler.prefetchNextChapter = v;

  /// 封面（听书面板/通知栏用）
  Uri? get cover => handler.coverUri;

  /// 后台服务真实的播放状态
  bool get playing => handler.isPlaying;

  /// 兼容旧字段名
  bool get speaking => handler.isPlaying;

  /// 是否已经有装载好的章节（暂停/停止之后仍然为真）
  bool get hasSession => handler.duration > Duration.zero;

  /// 在线语音卡过：面板会提示「可以换成离线系统语音」
  bool get suggestSystemVoice =>
      source == SpeechSource.edge && handler.slowNetwork;

  Stream<TtsEvent> get events => handler.events;

  // ------------------------------------------------------------------ //
  // 启动
  // ------------------------------------------------------------------ //

  /// 必须在 runApp 之前调用一次：它会把朗读服务注册成 Android 前台服务。
  static Future<TtsService> create() async {
    final handler = await AudioService.init(
      builder: () => TtsAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.writer.assistant.tts',
        androidNotificationChannelName: '耄耋朗读',
        androidNotificationChannelDescription: '朗读小说时的播放控制',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
        androidNotificationIcon: 'mipmap/ic_launcher',
        androidShowNotificationBadge: false,
        androidNotificationClickStartsActivity: true,
        androidResumeOnClick: true,
      ),
    );
    return TtsService._(handler);
  }

  /// 启动安全版：创建朗读服务，**永不抛异常、永不返回未初始化**。
  ///
  /// 【v1.26.2】覆盖安装白屏排查中发现：原来的 [create] 直接
  /// `AudioService.init()`，插件 / 前台服务在个别 ROM 或覆盖安装后首次拉起时
  /// 可能抛异常。若在 `runApp` 之前 `await` 它，异常冒泡会中断 `main()` →
  /// `runApp` 没执行 → 整机白屏。这里把失败兜住：拿不到 AudioService handler
  /// 就退化为一个本地 [TtsAudioHandler]（通知栏 / 锁屏控制失效，但 App 照常
  /// 启动，第一次点「听书」时面板会显示 `lastNotice`），绝不白屏。
  static Future<TtsService> createSafe() async {
    try {
      return await create();
    } catch (e) {
      // ignore: avoid_print
      print('[tts] AudioService.init 失败，降级为本地 handler：$e');
      return TtsService._(TtsAudioHandler());
    }
  }

  /// 注入「取第 delta 章」的回调。由阅读页在 initState 里设置。
  ///
  /// 【为什么要包一层而不是直接透传】
  /// 阅读页给的是**原始**语段（它自己那份 `speechRanges`）。多角色开着时
  /// 自动连播的下一章也必须同样重切，否则「换了一章，声音又变回一个人」。
  /// 这里顺便把 `segMap` 塞进 [TtsChapterData]，handler 才能把下标换算回界面坐标。
  set chapterLoader(TtsChapterLoader? loader) {
    if (_disposed) return;
    _rawLoader = loader;
    handler.chapterLoader = loader == null ? null : _chaptersForSpeakers;
  }

  TtsChapterLoader? _rawLoader;

  /// 包装后的取章回调：原始章数据 → （必要时）重切 + 分派。
  Future<TtsChapterData?> _chaptersForSpeakers(int delta) async {
    final epoch = _sourceEpoch;
    final raw = await _rawLoader?.call(delta);
    if (raw == null || epoch != _sourceEpoch) return null;
    final layout = await _layoutFor(raw.segments);
    if (epoch != _sourceEpoch) return null;
    if (layout == null) return raw;
    return TtsChapterData(
      chapterIndex: raw.chapterIndex,
      chapterName: raw.chapterName,
      segments: layout.segments,
      bookName: raw.bookName,
      bookId: raw.bookId,
      coverUri: raw.coverUri,
      segMap: layout.segMap,
    );
  }

  // ------------------------------------------------------------------ //
  // 初始化 / 音色
  // ------------------------------------------------------------------ //

  // 首播和面板可同时请求初始化 / 音色。只复用同一轮的请求；切源再切回来时，
  // 旧列表即使来源相同，也不能覆盖新选择或清掉新请求。
  int _sourceEpoch = 0;
  // 手选音色不能作废共享的初始化；只禁止旧列表替用户回退音色。
  int _voiceEpoch = 0;
  // 等待初始化、角色识别时还没进入 handler，暂停/停止也必须能撤销起播。
  int _playEpoch = 0;
  int? _startingEpoch;
  Future<void>? _stopping;
  Completer<void>? _stopAck;
  Future<bool>? _initializing;
  Future<void>? _loadingVoices;
  SpeechSource? _targetSource;
  Future<void>? _changingSource;

  void _invalidateSourceRequests() {
    _sourceEpoch++;
    _voiceEpoch++;
    _playEpoch++;
    _ready = false;
    _initializing = null;
    _loadingVoices = null;
  }

  Future<bool> init() {
    if (_disposed) return Future<bool>.value(false);
    if (_ready) return Future<bool>.value(true);
    final epoch = _sourceEpoch;
    return _initializing ??= _initialize(epoch).whenComplete(() {
      if (epoch == _sourceEpoch) _initializing = null;
    });
  }

  bool get _usesBuiltInVoice =>
      source == SpeechSource.edge && kEdgeVoices.any((v) => v.id == edgeVoice);

  Future<bool> _initialize(int epoch) async {
    _sourceIssue = null;
    try {
      final change = _changingSource;
      if (change != null) {
        await change;
        if (epoch != _sourceEpoch) return false;
      }
      await handler.ensureEngine();
      if (epoch != _sourceEpoch) return false;
      final hasZh = await handler.hasChineseVoice();
      if (epoch != _sourceEpoch) return false;
      if (source == SpeechSource.edge) {
        _lastNotice = '在线语音由服务端合成，需要联网；不需要设备语音引擎。';
      } else if (!hasZh) {
        _lastNotice = '系统语音引擎里没有中文发音人，请在系统设置里安装中文语音包。';
        _sourceIssue = _lastNotice;
      }
      await applySettings();
      if (epoch != _sourceEpoch) return false;
      if (_usesBuiltInVoice) {
        // 合成已有内置音色和语种映射，不必等在线列表。系统音色仍须核对安装
        // 状态；用户保存的非内置音色也要先按完整列表校验，不能误换成默认音色。
        currentVoice = edgeVoice;
        if (voices.isEmpty) voices = builtInEdgeVoices;
        // 这次刷新只补列表，失败仍可用内置音色，不能重载已经起播的章节。
        _requestVoices(refreshOnly: true).ignore();
      } else {
        await _requestVoices(refreshOnly: false);
        if (epoch != _sourceEpoch) return false;
      }
      _ready = true;
    } catch (e) {
      if (epoch != _sourceEpoch) return false;
      _ready = false;
      _lastNotice = source == SpeechSource.edge
          ? '在线语音初始化失败，请检查网络，或切换到系统语音。'
          : '这台设备没有可用的系统语音引擎（或没有中文语音包）。'
                '请到「系统设置 → 文字转语音」里安装并启用引擎，或切换回在线语音。';
      _sourceIssue = _lastNotice;
    }
    notifyListeners();
    return _ready;
  }

  // handler 在 await _halt() 之后才真正换源。这个窗口内不能借用旧的 ready，
  // 也不能按旧源查音色。只串行化实际换源，不等上一轮的初始化或在线列表。
  void _beginSourceChange(SpeechSource value, Future<void> Function() apply) {
    final previous = _changingSource;
    _invalidateSourceRequests();
    final epoch = _sourceEpoch;
    _targetSource = value;
    _lastError = null;
    _lastNotice = null;
    _sourceIssue = null;
    voices = const [];

    Future<void> change() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // 前一个源失败不妨碍用户换到可用的源。
        }
        if (epoch != _sourceEpoch) return;
      }
      await apply();
    }

    _changingSource = change().whenComplete(() {
      if (epoch != _sourceEpoch) return;
      _targetSource = null;
      _changingSource = null;
      _playingNow = handler.isPlaying;
      _syncTicker();
    });
  }

  Future<void> setSource(SpeechSource value) async {
    if (_disposed) return;
    if (source == value) {
      await (_initializing ?? _changingSource);
      return;
    }
    currentVoice = value == SpeechSource.edge ? edgeVoice : null;
    _beginSourceChange(value, () => handler.setSource(value));
    // init 接管换源 Future，失败也走统一的 sourceIssue 提示。
    await init();
  }

  String? _lastNotice;
  String? get lastNotice => _lastNotice;

  /// 当前语音源需要用户处理时的说明。
  ///
  /// 与 [lastNotice] 分开：后者还承载在线语音介绍、定时结束、角色识别等
  /// 瞬时消息；这个只在当前源不可用或缺中文语音包时非空，便于听书面板
  /// 稳定展示“换源 / 去语音设置”的入口。
  String? _sourceIssue;
  String? get sourceIssue => _sourceIssue;

  /// 最近一次朗读失败的原因（toast 会消失，面板里常驻显示）
  String? _lastError;
  String? get lastError => _lastError;

  // ------------------------------------------------------------------ //
  // 睡眠定时（放在服务里：退出阅读页后照样生效）
  // ------------------------------------------------------------------ //

  Timer? _sleepTimer;
  int _sleepMinutes = 0;

  /// 睡眠定时代数与「正在收尾的睡眠停止」代数。
  ///
  /// 睡眠到点会先清空 `_sleepTimer` 再异步 `stop()`，随后 handler 发出的
  /// `TtsStopped` 才到达。若用户在这个窗口里重新设了定时，旧事件不能把
  /// 新定时误清掉——用代数区分「自己的停止」与「过期的睡眠停止」。
  int _sleepEpoch = 0;
  int _sleepStopEpoch = 0;

  /// 睡眠定时分钟数（0 = 未设置）。
  ///
  /// **唯一事实来源**：听书面板和「设置 → 朗读 → 定时关闭」都读写它，
  /// 所以两处显示永远一致（以前设置页只存 app.settings，Timer 根本没起）。
  int get sleepMinutes => _sleepMinutes;

  /// 睡眠定时：到点自动停止朗读。传 0 取消；精度 1 分钟，上限 24 小时。
  ///
  /// 放在服务里而不是阅读页：退出阅读页、切到别的界面后定时照样生效。
  /// 停止朗读（任何路径）都会顺带把它清掉。
  void setSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    final epoch = ++_sleepEpoch;
    _sleepMinutes = minutes <= 0 ? 0 : minutes.clamp(1, 1440);
    if (_sleepMinutes > 0) {
      _sleepTimer = Timer(Duration(minutes: _sleepMinutes), () {
        if (epoch != _sleepEpoch) return;
        _sleepTimer = null;
        _sleepMinutes = 0;
        _sleepStopEpoch = epoch;
        _lastNotice = '定时结束，已停止朗读';
        toast('定时结束，已停止朗读');
        unawaited(stop());
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> openSystemSpeechSettings() => handler.openSystemSpeechSettings();

  /// 朗读音频缓存占了多少（离线能听的那些 MP3 / WAV）
  Future<int> audioCacheBytes() async {
    try {
      final base = await getTemporaryDirectory();
      final dir = Directory('${base.path}/moyue_tts');
      if (!await dir.exists()) return 0;
      var total = 0;
      await for (final e in dir.list(followLinks: false)) {
        if (e is File) total += await e.length();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> clearAudioCache() => handler.clearAudioCache();

  Future<List<({String id, String name})>> systemEngines() =>
      handler.systemEngines();

  Future<void> loadVoices() async {
    if (_disposed) return;
    final epoch = _sourceEpoch;
    final initializing = _initializing;
    if (initializing != null && !_ready) {
      // 面板先于引擎就绪：初始化会发起列表请求，不要在旧源上抢跑。
      await initializing;
      if (epoch == _sourceEpoch) await _loadingVoices;
      return;
    }
    final change = _changingSource;
    if (change != null) {
      await change;
      if (epoch != _sourceEpoch) return;
    }
    await _requestVoices(refreshOnly: !_ready && _usesBuiltInVoice);
  }

  Future<void> _requestVoices({required bool refreshOnly}) {
    final epoch = _sourceEpoch;
    return _loadingVoices ??= _loadVoices(epoch, refreshOnly).whenComplete(() {
      if (epoch == _sourceEpoch) _loadingVoices = null;
    });
  }

  Future<void> _loadVoices(int epoch, bool refreshOnly) async {
    final voiceEpoch = _voiceEpoch;
    final list = await handler.voices();
    if (epoch != _sourceEpoch) return;
    // 普通列表请求也可能比手选音色更早发出，此时只能补列表，不能触发重载。
    final listOnly = refreshOnly || voiceEpoch != _voiceEpoch;
    if (listOnly && list.isEmpty) return;
    voices = [
      for (final v in list)
        TtsVoice(v.name, v.label, v.locale, installed: v.installed),
    ];
    if (listOnly) {
      if (source == SpeechSource.edge &&
          !voices.any((v) => v.name == edgeVoice)) {
        voices.addAll(builtInEdgeVoices.where((v) => v.name == edgeVoice));
      }
    } else if (source == SpeechSource.edge) {
      if (voices.isNotEmpty && !voices.any((v) => v.name == edgeVoice)) {
        edgeVoice = voices.first.name;
        await handler.setVoice(edgeVoice);
        if (epoch != _sourceEpoch) return;
      }
      currentVoice = edgeVoice;
    } else {
      final valid = voices.any((v) => v.name == currentVoice && v.installed);
      if (!valid) {
        final zh = voices.where(
          (v) => v.installed && v.locale.startsWith('zh'),
        );
        currentVoice = zh.isEmpty ? null : zh.first.name;
        if (currentVoice != null) await handler.setVoice(currentVoice!);
      }
    }
    if (epoch == _sourceEpoch) notifyListeners();
  }

  /// 按【指定来源】列出音色，给「文字转语音」工具箱用。
  ///
  /// 故意不写回本服务的 `voices`：工具箱只是临时切源做一次导出，
  /// 不该把听书面板的音色列表/当前音色也带着改掉。
  Future<List<TtsVoice>> voicesFor(SpeechSource value) async {
    final list = await handler.voicesFor(value);
    return [
      for (final v in list)
        TtsVoice(v.name, v.label, v.locale, installed: v.installed),
    ];
  }

  /// 内置在线音色：不联网也能立刻列出来，用来在拉服务端列表期间先铺界面。
  List<TtsVoice> get builtInEdgeVoices => [
    for (final v in kEdgeVoices) TtsVoice(v.id, v.label, v.locale),
  ];

  Future<void> setVoice(String name) async {
    if (_disposed) return;
    final epoch = ++_voiceEpoch;
    final change = _changingSource;
    if (change != null) {
      await change;
      if (epoch != _voiceEpoch) return;
    }
    if (source == SpeechSource.edge) edgeVoice = name;
    currentVoice = name;
    await handler.setVoice(name);
    if (epoch == _voiceEpoch) notifyListeners();
  }

  Future<void> setRate(double v) async {
    rate = SpeechRange.clampRate(v);
    await handler.setRate(rate);
    notifyListeners();
  }

  Future<void> setPitch(double v) async {
    pitch = SpeechRange.clampPitch(v);
    await handler.setPitch(pitch);
    notifyListeners();
  }

  Future<void> applySettings() async {
    final epoch = _sourceEpoch;
    await handler.setRate(rate);
    if (epoch != _sourceEpoch) return;
    await handler.setPitch(pitch);
    if (epoch != _sourceEpoch) return;
    if (source == SpeechSource.edge) {
      await handler.setVoice(edgeVoice);
    } else if (currentVoice != null) {
      await handler.setVoice(currentVoice!);
    }
  }

  Future<void> restore({
    required double rate,
    required double pitch,
    String? voice,
    SpeechSource source = SpeechSource.system,
    String? edgeVoice,
    bool langAdaptive = true,
  }) async {
    if (_disposed) return;
    final wasReady = _ready;
    this.rate = SpeechRange.clampRate(rate);
    this.pitch = SpeechRange.clampPitch(pitch);
    this.edgeVoice = edgeVoice ?? kDefaultEdgeVoice;
    currentVoice = source == SpeechSource.edge ? this.edgeVoice : voice;
    _beginSourceChange(source, () {
      handler.configureSource(source, voice: this.edgeVoice);
      return handler.setLangAdaptive(langAdaptive);
    });
    // 冷启动只恢复配置，不提前启动引擎；已有会话则按新配置重新校验。
    if (wasReady) {
      await init();
    } else {
      await _changingSource;
    }
  }

  // ------------------------------------------------------------------ //
  // 播放
  // ------------------------------------------------------------------ //

  // 各起播入口共享初始化，但只允许最后一次播放意图进入 handler、回写状态。
  Future<bool> _startPlayback(Future<void> Function(int epoch) start) async {
    if (_disposed) return false;
    final epoch = ++_playEpoch;
    _startingEpoch = epoch;
    try {
      // stop 的事件异步回流；等它收尾再启动，不能让旧停止盖掉新的播放。
      final stopping = _stopping;
      if (stopping != null) {
        await stopping;
        if (epoch != _playEpoch) return false;
      }
      if (!_ready && !await init()) return false;
      if (epoch != _playEpoch) return false;
      await start(epoch);
      if (epoch != _playEpoch) return false;
      _playingNow = handler.isPlaying;
      if (_playingNow) _stopped = false;
      notifyListeners();
      return true;
    } finally {
      if (_startingEpoch == epoch) _startingEpoch = null;
    }
  }

  /// 朗读一整章的若干句，从 [from] 句开始。
  Future<bool> speakAll(
    List<String> segments, {
    int from = 0,
    int chapterIndex = 0,
    String chapterName = '',
    String bookName = '',
    String bookId = '',
    Uri? coverUri,
  }) {
    if (segments.isEmpty) return Future<bool>.value(false);
    return _startPlayback((epoch) async {
      final layout = await _layoutFor(segments, playEpoch: epoch);
      if (epoch != _playEpoch) return;
      _cursor = from;
      _lastError = null;
      _playingNow = true;
      // 新章正式装载时才复活会话，取消的请求不改上一次的续听位置。
      _stopped = false;
      notifyListeners();
      if (epoch != _playEpoch) return;
      await handler.loadChapter(
        TtsChapterData(
          chapterIndex: chapterIndex,
          chapterName: chapterName.isEmpty
              ? '第 ${chapterIndex + 1} 章'
              : chapterName,
          segments: layout?.segments ?? segments,
          bookName: bookName,
          bookId: bookId,
          coverUri: coverUri,
          segMap: layout?.segMap ?? const [],
        ),
        startSegment: from,
      );
    });
  }

  /// 长按某一段：立刻从这一句开始读（不等整章合成完也行，会显示进度）。
  Future<void> startFromSegment(
    List<String> segments,
    int segment, {
    int chapterIndex = 0,
    String chapterName = '',
    String bookName = '',
    String bookId = '',
    Uri? coverUri,
  }) async {
    await speakAll(
      segments,
      from: segment,
      chapterIndex: chapterIndex,
      chapterName: chapterName,
      bookName: bookName,
      bookId: bookId,
      coverUri: coverUri,
    );
  }

  Future<void> togglePlay() =>
      handler.isPlaying || _startingEpoch == _playEpoch ? pause() : resume();

  Future<void> pause() async {
    if (_disposed) return;
    final epoch = ++_playEpoch;
    _playingNow = false;
    await handler.pause();
    if (epoch == _playEpoch) notifyListeners();
  }

  Future<void> resume() async {
    await _startPlayback((_) => handler.play());
  }

  /// 停止之后接着听：从上次停下的那一句继续，不重新从头合成。
  Future<void> resumeLast() async {
    await _startPlayback((_) => handler.resumeLast());
  }

  /// 停止朗读。
  ///
  /// **故意不清 [_cursor]**：用户「停止 → 再点听书」应该是接着听，
  /// 而不是回到本章开头（那正是最让人抓狂的一个 bug）。
  Future<void> stop() async {
    if (_disposed) return;
    final epoch = ++_playEpoch;
    _playingNow = false;
    _stopped = true;
    final stopping = _stopping ??= _stopAndWaitForEvent();
    try {
      await stopping;
    } finally {
      if (identical(_stopping, stopping)) _stopping = null;
    }
    if (epoch == _playEpoch) notifyListeners();
  }

  // handler.stop() 先把 TtsStopped 投到异步广播流，再等 super.stop() 的
  // idle 状态。两个 Future/流互不保证回调顺序，重播必须等两边都收尾。
  Future<void> _stopAndWaitForEvent() async {
    final ack = _stopAck = Completer<void>();
    try {
      await handler.stop();
      await ack.future;
    } finally {
      _stopAck = null;
    }
  }

  Future<void> seekTo(Duration d) async {
    if (_disposed) return;
    final epoch = _playEpoch;
    await handler.seek(d);
    if (epoch != _playEpoch) return;
    _cursor = handler.segmentIndex;
    notifyListeners();
  }

  Future<void> seekBy(int seconds) async {
    final target = handler.position + Duration(seconds: seconds);
    await seekTo(target);
  }

  /// 跳到第 [segment] 句。
  ///
  /// [autoPlay] 为 null 时沿用当前播放状态（面板里拖进度条不该自己响起来）；
  /// 传 true 表示「跳过去就开始读」——阅读页胶囊的「从本页听」用它，
  /// 否则用户在暂停态点一下，进度挪了但没声音，还得再点一次播放键。
  Future<void> seekToSegment(int segment, {bool? autoPlay}) async {
    if (_disposed) return;
    if (autoPlay == true) {
      await _startPlayback((epoch) async {
        await handler.seekToSegment(segment, autoPlay: true);
        if (epoch == _playEpoch) _cursor = segment;
      });
      return;
    }
    final epoch = _playEpoch;
    await handler.seekToSegment(segment, autoPlay: autoPlay);
    if (epoch != _playEpoch) return;
    _cursor = segment;
    notifyListeners();
  }

  Duration segmentStartOf(int segment) {
    for (final s in handler.spans) {
      if (s.segment == segment) return Duration(milliseconds: s.startMs);
    }
    return Duration.zero;
  }

  /// 把一章的音频缓存到本地（离线听用）。只落块缓存，不生成合并文件。
  Future<void> warmChapterAudio(
    List<String> segments, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final epoch = _sourceEpoch;
    if (!_ready && !await init()) return;
    if (epoch != _sourceEpoch) return;
    await handler.warmChapterAudio(
      segments,
      onProgress: onProgress,
      cancelled: () => epoch != _sourceEpoch || (cancelled?.call() ?? false),
    );
  }

  /// 把一章合成成一个音频文件（长章节可能要几十秒，界面要给进度）
  Future<File> exportChapterAudio(
    List<String> segments, {
    required int chapterIndex,
    required String chapterName,
    String bookName = '',
    void Function(int done, int total)? onProgress,
  }) {
    return handler.exportChapterAudio(
      TtsChapterData(
        chapterIndex: chapterIndex,
        chapterName: chapterName,
        segments: segments,
        bookName: bookName,
      ),
      onProgress: onProgress,
    );
  }

  /// 「文字转语音」工具箱：把一段文字合成成音频文件，不影响正在播放的章节
  Future<({File file, int totalMs, int skipped})> generateSpeech(
    String text, {
    required SpeechSource source,
    required String voice,
    double rate = 1.0,
    double pitch = 1.0,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) => handler.generateSpeechFile(
    text,
    source: source,
    voice: voice,
    rate: rate,
    pitch: pitch,
    onProgress: onProgress,
    cancelled: cancelled,
  );

  Future<void> skipToNext() => handler.skipToNext();
  Future<void> skipToPrevious() => handler.skipToPrevious();

  /// 改语速/音色后从当前位置续读。
  ///
  /// 语速现在由播放器直接改（不重合成），音色/音调由 handler 自己重载，
  /// 所以这里通常什么都不用做；只有阅读页换了正文（重新分页）时才需要重载。
  Future<void> resumeFrom(List<String> segments) async {
    if (segments.isEmpty) return;
    await _startPlayback((epoch) async {
      // 阅读页传的是原始语段；多角色开着就得重切，起点仍按原始下标传。
      final layout = await _layoutFor(segments, playEpoch: epoch);
      if (epoch != _playEpoch) return;
      final at = handler.segmentIndex.clamp(0, segments.length - 1);
      _cursor = at;
      await handler.loadChapter(
        TtsChapterData(
          chapterIndex: handler.chapterIndex,
          chapterName: handler.chapterName,
          segments: layout?.segments ?? segments,
          bookName: handler.bookName,
          bookId: handler.bookId,
          coverUri: handler.coverUri,
          segMap: layout?.segMap ?? const [],
        ),
        startSegment: at,
        autoPlay: handler.isPlaying,
      );
    });
  }

  // ------------------------------------------------------------------ //
  // 事件回流
  // ------------------------------------------------------------------ //

  void _onEvent(TtsEvent e) {
    switch (e) {
      case TtsSegmentStarted(:final segmentIndex):
        _cursor = segmentIndex;
        _lastError = null;
        _stopped = false;
        _playingNow = handler.isPlaying;
      case TtsBuildProgress():
        _stopped = false;
        _playingNow = handler.isPlaying;
      case TtsChapterFinished():
        _playingNow = false;
      case TtsChapterChangeRequested():
        break;
      case TtsStopped(:final reason):
        // 一次本地 stop 只认领一个回执；其余停止（如通知栏）仍要撤销待起播。
        final ack = _stopAck;
        if (ack != null && !ack.isCompleted) {
          ack.complete();
        } else {
          _playEpoch++;
        }
        _playingNow = false;
        _stopped = true;
        _lastError = null;
        // 任何停止路径（面板、通知栏、睡眠定时、读完最后一章）都清掉睡眠定时。
        // 唯一例外：这是睡眠定时自己触发的那次 stop 回放的事件，而用户在
        // 事件到达前已经设了新的定时（代数变了）——此时不能清掉新定时。
        final staleSleepStop =
            _sleepStopEpoch != 0 && _sleepStopEpoch != _sleepEpoch;
        _sleepStopEpoch = 0;
        if (!staleSleepStop) {
          _sleepTimer?.cancel();
          _sleepTimer = null;
          _sleepMinutes = 0;
        }
        // 带原因的停止（如「已经读到最后一章」）给全局提示：
        // 阅读页可能已经退出，不能只靠界面里的 toast
        if (reason.isNotEmpty) toast(reason);
      case TtsFailed(:final message):
        _playingNow = false;
        _lastNotice = message;
        _lastError = message;
        toast(message);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _invalidateSourceRequests();
    // 取消订阅后收不到停止回执，放行等待者，由播放代数拦下已排队的请求。
    final ack = _stopAck;
    if (ack != null && !ack.isCompleted) ack.complete();
    _targetSource = null;
    _changingSource = null;
    if (_rawLoader != null && handler.chapterLoader == _chaptersForSpeakers) {
      handler.chapterLoader = null;
    }
    _rawLoader = null;
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _ticker = null;
    _sleepTimer?.cancel();
    _sub?.cancel();
    _stateSub?.cancel();
    super.dispose();
  }
}
