/// 听书面板：播放控制常驻首屏，快捷入口只展开对应的一组设置。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'ios27/spring_slider.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../core/tts.dart';
import '../tts/rom_guard.dart';
import '../tts/speech_params.dart';
import 'glass/glass_components.dart';
import 'ios27/components.dart' show IosCell, IosIconTile, IosSurface;
import 'ios27/icons.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'sleep_timer.dart';
import 'widgets.dart';

class ListenPanel extends StatefulWidget {
  final TtsService tts;
  final String chapterName;
  final String chapterNo;

  /// 阅读页当前章号：和会话章号一致时播放键才是「暂停/继续」，
  /// 不一致（会话还停在别的章）时点播放会先切回本章。
  final int chapterIndex;

  /// 这一面板属于哪本书（Book.id）。只有「会话就是这一本」时，
  /// 播放键才直接接管播放/暂停，否则会被别的书的会话误判。
  final String bookId;
  final bool listening;
  final int sleepMinutes;

  /// 系统有没有可用的语音引擎
  final bool available;

  /// 预合成下一章
  final bool prefetch;
  final ValueChanged<bool> onPrefetch;

  /// 中英混排自动换音色
  final ValueChanged<bool> onLangAdaptive;

  /// 打开「文字转语音」工具箱
  final VoidCallback onOpenStudio;

  /// 下载本章音频（离线）
  final VoidCallback onDownload;

  /// 收起面板（不停止朗读）。
  final VoidCallback? onClose;

  final VoidCallback onToggle;

  /// 停止朗读（不是暂停）：面板收起前想彻底停下来时用
  final VoidCallback? onStop;
  final ValueChanged<double> onRate;
  final ValueChanged<double> onPitch;
  final ValueChanged<String> onVoice;
  final ValueChanged<int> onSleep;
  final ValueChanged<SpeechSource> onSource;

  const ListenPanel({
    super.key,
    required this.tts,
    required this.chapterName,
    required this.chapterNo,
    required this.chapterIndex,
    this.bookId = '',
    required this.listening,
    required this.sleepMinutes,
    this.available = true,
    required this.onToggle,
    required this.onRate,
    required this.onPitch,
    required this.onVoice,
    required this.onSleep,
    required this.onSource,
    required this.prefetch,
    required this.onPrefetch,
    required this.onLangAdaptive,
    required this.onOpenStudio,
    required this.onDownload,
    this.onClose,
    this.onStop,
  });

  @override
  State<ListenPanel> createState() => _ListenPanelState();
}

enum _ListenSection { rate, voice, sleep, more }

class _ListenPanelState extends State<ListenPanel> {
  static const _gap = Ios27Spacing.tight;
  static const _inset = Ios27Spacing.cell;
  static const _hit = Ios27Sizes.touchTarget;
  static const _playSize = Ios27Sizes.dockInner;
  static const _rates = SpeechRange.ratePresets;
  final _shortcutsKey = GlobalKey();
  _ListenSection? _section;
  int? _sleepDraft;

  double? _dragging;

  /// 松手后到音频真正装载完成之间，先把这个位置钉在滑块上。
  /// 否则 `seekTo` 还在合成目标句时，界面已经拿旧的 `tts.position` 重绘，
  /// 滑块会瞬间弹回原处，看起来就像「拖不动、没反应」。
  double? _pendingSeekMs;
  Timer? _seekGuard;
  late (String, int) _track;
  late int _panelChapter;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  void _subscribe() {
    // showSheet 不会随阅读页重建，位置、自动换章和错误由面板自己订阅。
    final t = widget.tts;
    _track = (t.bookId, t.activeChapterIndex);
    _panelChapter = widget.chapterIndex;
    t.addListener(_onTtsChanged);
    if (t.voices.isEmpty) t.loadVoices().ignore();
  }

  @override
  void didUpdateWidget(covariant ListenPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tts != widget.tts) {
      oldWidget.tts.removeListener(_onTtsChanged);
      _resetSeek();
      _subscribe();
    } else if (oldWidget.bookId != widget.bookId ||
        oldWidget.chapterIndex != widget.chapterIndex) {
      _panelChapter = widget.chapterIndex;
      _resetSeek();
    }
  }

  void _resetSeek() {
    _seekGuard?.cancel();
    _seekGuard = null;
    _pendingSeekMs = null;
    _dragging = null;
  }

  void _onTtsChanged() {
    if (!mounted) return;
    final t = widget.tts;
    final track = (t.bookId, t.activeChapterIndex);
    if (track != _track) {
      // 只跟随已接管的这本书。打开时就停在别章，仍由阅读页启动本章。
      if (_track == (widget.bookId, _panelChapter) &&
          t.bookId == widget.bookId) {
        _panelChapter = t.activeChapterIndex;
      }
      _track = track;
      _resetSeek();
    }
    final target = _pendingSeekMs;
    // 换到目标句时文件可能还没装载，位置真正到达后才能撤掉 pending。
    if (target != null && (t.position.inMilliseconds - target).abs() <= 1500) {
      _resetSeek();
    }
    setState(() {});
  }

  Future<void> _seek(double ms) async {
    setState(() {
      _resetSeek();
      _pendingSeekMs = ms;
      _seekGuard = Timer(const Duration(seconds: 12), () {
        if (mounted) setState(_resetSeek);
      });
    });
    await widget.tts.seekTo(Duration(milliseconds: ms.round()));
  }

  @override
  void dispose() {
    _seekGuard?.cancel();
    widget.tts.removeListener(_onTtsChanged);
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    final h = d.inHours;
    if (h > 0) {
      return '$h:${(m % 60).toString().padLeft(2, '0')}:'
          '${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  String _spokenTime(Duration d) => [
    if (d.inHours > 0) '${d.inHours}小时',
    if (d.inMinutes % 60 != 0) '${d.inMinutes % 60}分',
    '${d.inSeconds % 60}秒',
  ].join();

  // 不能把 0.75、1.25 等档位在快捷条上四舍五入成 0.8、1.3。
  static final _trailingZeros = RegExp(r'\.?0+$');

  String _rateText(double rate) =>
      rate.toStringAsFixed(2).replaceFirst(_trailingZeros, '');

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final t = widget.tts;
    final online = t.source == SpeechSource.edge;
    final mine = t.bookId == widget.bookId;
    final hasTrack = mine && t.duration.inMilliseconds > 0;
    final building = mine && t.building && !t.stopped;
    final running = mine && t.playing;
    final canToggle = hasTrack && t.activeChapterIndex == _panelChapter;
    final preparing =
        building && !running && t.buildDone == 0 && t.lastError == null;
    String status() {
      if (running) return '正在朗读';
      if (preparing) return '正在合成第一段音频';
      if (!hasTrack) return '点播放开始朗读';
      return t.stopped ? '已停止' : '已暂停';
    }

    // 有限高度只留一条纵向滚动路径；横屏、大字以及长角色列表都能滚到底。
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context)
          .copyWith(overscroll: false, physics: const ClampingScrollPhysics()),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            _inset,
            _gap,
            _inset,
            MediaQuery.paddingOf(context).bottom + _inset,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StaggerItem(
                index: 0,
                group: 'listen-panel',
                track: false,
                child: _header(
                  t,
                  mine: mine,
                  online: online,
                  status: status(),
                  canStop: (hasTrack || building) && !t.stopped,
                ),
              ),
              if (hasTrack)
                _progress(t)
              else if (building && t.lastError == null) ...[
                const SizedBox(height: _inset),
                LinearProgressIndicator(
                  value:
                      t.buildRatio == 0 &&
                          !MediaQuery.disableAnimationsOf(context)
                      ? null
                      : t.buildRatio,
                  semanticsLabel: '音频合成进度',
                  backgroundColor: AppColors.line,
                  color: AppColors.accent,
                ),
                const SizedBox(height: _gap),
                Text(
                  '已合成 ${t.buildDone} / ${t.buildTotal > 0 ? t.buildTotal : '?'} 段',
                  style: T.caption,
                ),
              ],
              const SizedBox(height: _inset),
              StaggerItem(
                index: 1,
                group: 'listen-panel',
                track: false,
                child: _controls(
                  t,
                  hasTrack: hasTrack,
                  canToggle: canToggle,
                  preparing: preparing,
                  running: running,
                ),
              ),
              const SizedBox(height: _inset),
              StaggerItem(
                key: _shortcutsKey,
                index: 2,
                group: 'listen-panel',
                track: false,
                child: _shortcuts(t, online),
              ),
              if (t.sleepMinutes > 0)
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: _gap,
                  children: [
                    Text(
                      '${sleepTimerLabel(t.sleepMinutes)}后停止',
                      style: T.caption,
                    ),
                    _button(
                      '取消定时关闭',
                      () => widget.onSleep(0),
                      child: Text(
                        '取消定时',
                        style: T.label.copyWith(color: AppColors.ink),
                      ),
                    ),
                  ],
                ),
              if (!widget.available && !online && !t.ready)
                _noticeCard(
                  '这台设备还没有启用语音引擎。',
                  action: '去开启 / 安装语音引擎',
                  onTap: RomGuard.openTtsSettings,
                ),
              if (t.lastError != null)
                _noticeCard(
                  t.lastError!,
                  action: online ? '换系统语音' : '去装语音包',
                  onTap: online
                      ? () => widget.onSource(SpeechSource.system)
                      : t.openSystemSpeechSettings,
                )
              else if (t.sourceIssue != null &&
                  (widget.available || online || t.ready))
                _noticeCard(
                  t.sourceIssue!,
                  action: online ? '换系统语音' : '去语音设置',
                  onTap: online
                      ? () => widget.onSource(SpeechSource.system)
                      : t.openSystemSpeechSettings,
                )
              else if (t.suggestSystemVoice)
                _noticeCard(
                  '在线语音缓冲较慢',
                  action: '换系统语音',
                  onTap: () => widget.onSource(SpeechSource.system),
                ),
              if (_section case final section?) ...[
                const SizedBox(height: _gap),
                IosSurface(
                  padding: const EdgeInsets.all(_inset),
                  child: switch (section) {
                    _ListenSection.rate => _rateSettings(t),
                    _ListenSection.voice => _voiceSettings(t, online),
                    _ListenSection.sleep => _sleepSettings(t.sleepMinutes),
                    _ListenSection.more => _moreSettings(t, online),
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    TtsService t, {
    required bool mine,
    required bool online,
    required String status,
    required bool canStop,
  }) {
    final useSession = mine && t.chapterName.isNotEmpty;
    final title = useSession ? t.chapterName : widget.chapterName;
    final chapterNo = useSession
        ? '${t.activeChapterIndex + 1}'
        : widget.chapterNo;
    final info = '第 $chapterNo 章 · ${online ? '在线语音' : '系统语音'}';
    final uri = mine ? t.cover : null;
    return LayoutBuilder(
      builder: (context, box) {
        final compact =
            box.maxWidth < 300 ||
            MediaQuery.textScalerOf(context)
                    .scale(Ios27Type.headline.fontSize!) >
                21;
        final side = compact ? _hit : _playSize;
        final details = Text(info, style: T.caption);
        final state = Semantics(
          liveRegion: true,
          child: Text(status, style: T.caption),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: uri == null
                      ? IosIconTile(
                          IosIcons.headphones_rounded,
                          boxSize: side,
                          iconSize: Ios27Sizes.iconDock,
                          tint: AppColors.accentSoft,
                        )
                      : Cover(
                          url: uri.toString(),
                          title: title,
                          width: side,
                          height: side,
                          radius: AppleSquircle.radiusFor(side),
                          immediate: true,
                        ),
                ),
                const SizedBox(width: _gap),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          title.isEmpty ? '未命名章节' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Ios27Type.headline.copyWith(
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (!compact) ...[
                        const SizedBox(height: Ios27Spacing.unit),
                        details,
                        state,
                      ],
                    ],
                  ),
                ),
                if (canStop && widget.onStop != null)
                  _iconButton(
                    IosIcons.stop_circle_outlined,
                    '停止朗读',
                    widget.onStop,
                  ),
                _iconButton(
                  IosIcons.keyboard_arrow_down_rounded,
                  '收起听书面板',
                  widget.onClose ?? () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
            if (compact) ...[
              const SizedBox(height: _gap),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: _gap,
                  alignment: WrapAlignment.spaceBetween,
                  children: [details, state],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _progress(TtsService t) {
    final duration = t.duration;
    final max = duration.inMilliseconds.toDouble();
    final pos =
        (_dragging ?? _pendingSeekMs ?? t.position.inMilliseconds.toDouble())
            .clamp(0.0, max);
    final total = t.totalSegments;
    final estimate = t.planEstimate ? '预计' : '';
    final style = T.caption.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
          ),
          child: Slider(
            key: ValueKey(_track),
            value: pos,
            max: max,
            activeColor: AppColors.accent,
            inactiveColor: AppColors.line,
            semanticFormatterCallback: (v) =>
                '播放进度，${_spokenTime(Duration(milliseconds: v.round()))}，'
                '${estimate}共${_spokenTime(duration)}',
            onChangeStart: (v) => setState(() {
              _resetSeek();
              _dragging = v;
            }),
            onChanged: (v) => setState(() => _dragging = v),
            onChangeEnd: _seek,
          ),
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: _gap,
          children: [
            ExcludeSemantics(
              child: Text(
                _fmt(Duration(milliseconds: pos.round())),
                style: style,
              ),
            ),
            if (total > 0)
              Text(
                '第 ${(t.activeSegment + 1).clamp(1, total)} / $total 句',
                style: style,
              ),
            ExcludeSemantics(
              child: Text('$estimate${_fmt(duration)}', style: style),
            ),
          ],
        ),
      ],
    );
  }

  Widget _controls(
    TtsService t, {
    required bool hasTrack,
    required bool canToggle,
    required bool preparing,
    required bool running,
  }) {
    final pause = canToggle && running;
    final playLabel = pause
        ? '暂停朗读'
        : canToggle
        ? '继续朗读'
        : '播放本章';
    final canPlay = canToggle || !preparing;
    final play = _button(
      playLabel,
      !canPlay
          ? null
          : canToggle
          ? t.togglePlay
          : widget.onToggle,
      child: Container(
        width: _playSize,
        height: _playSize,
        decoration: ShapeDecoration(
          color: canPlay ? AppColors.accent : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: IosIcon(
          pause ? IosIcons.pause_solid_rounded : IosIcons.play_solid_rounded,
          color: canPlay
              ? Theme.of(context).colorScheme.onPrimary
              : AppColors.inkSoft,
          size: 30,
        ),
      ),
    );
    final previous = _iconButton(
      IosIcons.skip_previous_rounded,
      hasTrack && t.position.inSeconds > 3 ? '回到本章开头，再按切换上一章' : '上一章',
      hasTrack ? t.skipToPrevious : null,
    );
    final next = _iconButton(
      IosIcons.skip_next_rounded,
      '下一章',
      hasTrack ? t.skipToNext : null,
    );
    // 图标库只有带「10」的快进/退图标。直接写秒数，避免和实际跳转量冲突。
    Widget jump(int seconds) => _button(
      seconds < 0 ? '快退 15 秒' : '快进 15 秒',
      hasTrack ? () => t.seekBy(seconds) : null,
      child: Text(
        seconds < 0 ? '−15 秒' : '+15 秒',
        textAlign: TextAlign.center,
        style: T.label.copyWith(
          color: hasTrack ? AppColors.ink : AppColors.inkFaint,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final text = MediaQuery.textScalerOf(context).scale(T.label.fontSize!);
        final split =
            box.maxWidth <
            _playSize +
                2 * _hit +
                2 * (text * 3.5).clamp(_hit, double.infinity);
        return Column(
          children: [
            Row(
              children: [
                if (!split) previous,
                Expanded(child: jump(-15)),
                play,
                Expanded(child: jump(15)),
                if (!split) next,
              ],
            ),
            if (split)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [previous, next],
              ),
          ],
        );
      },
    );
  }

  void _toggleSection(_ListenSection section) {
    setState(() {
      _section = _section == section ? null : section;
      _sleepDraft = null;
    });
    if (_section == null) return;
    // 短屏展开时把快捷条连同选项带进视口，不让用户猜下面还有一页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _shortcutsKey.currentContext;
      if (anchor == null || _section != section) return;
      Scrollable.ensureVisible(
        anchor,
        duration: MediaQuery.disableAnimationsOf(anchor)
            ? Duration.zero
            : Ios27Motion.fast,
        curve: Ios27Motion.easeOut,
      );
    });
  }

  Widget _shortcuts(TtsService t, bool online) {
    final rate = _rateText(t.rate);
    return LayoutBuilder(
      builder: (context, box) {
        final text = MediaQuery.textScalerOf(context).scale(T.label.fontSize!);
        final columns = box.maxWidth >= 4 * (text * 3.2 + _gap) + 3 * _gap
            ? 4
            : 2;
        final width = (box.maxWidth - (columns - 1) * _gap) / columns;
        Widget shortcut(
          _ListenSection section,
          String label,
          IconData? icon, {
          String? value,
        }) {
          final open = section == _section;
          return SizedBox(
            width: width,
            child: _button(
              label,
              () => _toggleSection(section),
              value: value,
              expanded: open,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: _gap),
                decoration: ShapeDecoration(
                  color: open ? AppColors.accentSoft : AppColors.surfaceAlt,
                  shape: Ios27Radii.shape(Ios27Radii.md),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon == null)
                      RollingText(
                        '$rate×',
                        style: T.label.copyWith(color: AppColors.ink),
                      )
                    else
                      IosIcon(icon, size: Ios27Sizes.iconLg, color: AppColors.ink),
                    const SizedBox(height: Ios27Spacing.unit),
                    Text(
                      label,
                      style: T.caption.copyWith(
                        color: AppColors.ink,
                        fontWeight: open ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Wrap(
          spacing: _gap,
          runSpacing: _gap,
          children: [
            shortcut(_ListenSection.rate, '倍速', null, value: '$rate 倍'),
            shortcut(
              _ListenSection.voice,
              '音色',
              IosIcons.graphic_eq_rounded,
              value: online ? '在线语音' : '系统语音',
            ),
            shortcut(
              _ListenSection.sleep,
              '定时',
              IosIcons.timer_outlined,
              value: sleepTimerLabel(t.sleepMinutes),
            ),
            shortcut(_ListenSection.more, '更多', IosIcons.tune_rounded),
          ],
        );
      },
    );
  }

  Widget _heading(String label, {String? value}) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: _gap,
    children: [
      Semantics(
        header: true,
        child: Text(label, style: T.label.copyWith(color: AppColors.ink)),
      ),
      if (value != null) Text(value, style: T.caption),
    ],
  );

  Widget _rateSettings(TtsService t) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _heading('播放倍速', value: '${_rateText(t.rate)}×'),
      const SizedBox(height: _gap),
      Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: [
          for (final r in _rates)
            _choice(
              '${_rateText(r)}×',
              (t.rate - r).abs() < 0.01,
              () => widget.onRate(r),
              semantics: '${_rateText(r)} 倍速',
            ),
        ],
      ),
    ],
  );

  Widget _voiceSettings(TtsService t, bool online) {
    final current = online ? t.edgeVoice : t.currentVoice;
    final voice = t.voices.where((v) => v.name == current).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('语音来源', value: online ? '需联网' : '离线 · 需设备语音包'),
        const SizedBox(height: _gap),
        Wrap(
          spacing: _gap,
          runSpacing: _gap,
          children: [
            _choice(
              '系统语音（推荐）',
              !online,
              () => widget.onSource(SpeechSource.system),
            ),
            _choice('在线语音', online, () => widget.onSource(SpeechSource.edge)),
          ],
        ),
        const SizedBox(height: _inset),
        _heading('音色', value: '${t.voices.length} 个可用'),
        if (voice != null) Text('当前：${voice.label}', style: T.caption),
        const SizedBox(height: _gap),
        if (t.voices.isEmpty)
          Text(
            online ? '在线音色列表暂时不可用，已用内置中文音色' : '没有可选音色，可安装中文语音包',
            style: T.caption,
          )
        else
          _voices(t, current, widget.onVoice),
        const SizedBox(height: _inset),
        _heading('音调', value: online ? t.pitch.toStringAsFixed(2) : '仅在线语音可调'),
        SpringSlider(
          value: SpeechRange.clampPitch(t.pitch),
          min: SpeechRange.minPitch,
          max: SpeechRange.maxPitch,
          divisions: SpeechRange.pitchDivisions,
          activeColor: AppColors.accent,
          inactiveColor: AppColors.line,
          semanticFormatterCallback: (v) => '音调 ${v.toStringAsFixed(2)}',
          onChanged: online ? widget.onPitch : null,
        ),
      ],
    );
  }

  Widget _voices(
    TtsService t,
    String? current,
    ValueChanged<String> onPick, {
    String? speaker,
  }) {
    // 在线音色可能有数百种，保留横向惰性列表。高度随系统字号增长。
    final style = T.caption;
    final height =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            style.height! +
        _gap * 2;
    return SizedBox(
      height: height < _hit ? _hit : height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: t.voices.length + (speaker == null ? 0 : 1),
        separatorBuilder: (_, _) => const SizedBox(width: _gap),
        itemBuilder: (context, i) {
          if (speaker != null && i == 0) {
            return _choice(
              '默认',
              current == null || current.isEmpty,
              () => onPick(''),
              semantics: '$speaker，默认音色',
            );
          }
          final voice = t.voices[speaker == null ? i : i - 1];
          return _choice(
            voice.label,
            current == voice.name,
            () => onPick(voice.name),
            semantics: speaker == null
                ? voice.label
                : '$speaker，${voice.label}',
          );
        },
      ),
    );
  }

  Widget _sleepSettings(int minutes) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(
          '定时关闭',
          value: minutes == 0 ? '未设置' : sleepTimerLabel(minutes),
        ),
        const SizedBox(height: _gap),
        LayoutBuilder(
          builder: (context, box) {
            // 共用控件的分钟微调行不可折行。宽度不足或使用读屏时，把步进和
            // 档位拆成可换行的大按钮，仍用同一套档位、上限和服务端定时器。
            final stepWidth =
                72 + MediaQuery.textScalerOf(context).scale(11.5) * 19;
            if (box.maxWidth >= stepWidth &&
                !MediaQuery.accessibleNavigationOf(context)) {
              return SleepTimerControl(
                minutes: minutes,
                onChanged: widget.onSleep,
                showTitle: false,
                compact: true,
              );
            }
            final draft =
                _sleepDraft ?? (minutes > 0 ? minutes : kSleepPresets.first);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SpringSlider(
                  min: 1,
                  max: kSleepMaxMinutes.toDouble(),
                  value: draft.toDouble(),
                  semanticFormatterCallback: (v) =>
                      '定时关闭，${sleepTimerLabel(v.round())}',
                  onChanged: (v) => setState(() => _sleepDraft = v.round()),
                  onChangeEnd: (v) {
                    setState(() => _sleepDraft = null);
                    widget.onSleep(v.round());
                  },
                ),
                Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _iconButton(
                      IosIcons.remove_rounded,
                      '减少 1 分钟',
                      draft > 1 ? () => widget.onSleep(draft - 1) : null,
                    ),
                    Text(
                      sleepTimerLabel(draft),
                      style: T.label.copyWith(color: AppColors.ink),
                    ),
                    _iconButton(
                      IosIcons.add_rounded,
                      '增加 1 分钟',
                      draft < kSleepMaxMinutes
                          ? () => widget.onSleep(draft + 1)
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: _gap),
                Wrap(
                  spacing: _gap,
                  runSpacing: _gap,
                  children: [
                    for (final m in [0, ...kSleepPresets])
                      _choice(
                        sleepTimerLabel(m),
                        minutes == m,
                        () => widget.onSleep(m),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _moreSettings(TtsService t, bool online) {
    final speakers = t.speakers;
    final voices = t.speakerVoices;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _switchRow('预合成下一章', widget.prefetch, widget.onPrefetch),
        if (online)
          _switchRow('中英混排自动换音色', t.langAdaptive, widget.onLangAdaptive),
        _switchRow(
          '多角色朗读',
          t.speakerMode,
          t.setSpeakerMode,
          hint: !t.speakerMode
              ? null
              : speakers.isEmpty
              ? '本章未认出角色'
              : '已识别 ${speakers.length} 个角色',
        ),
        if (t.speakerMode && speakers.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerRight,
            child: _button(
              '自动分配角色音色',
              t.autoAssignSpeakerVoices,
              child: Text(
                '自动分配',
                style: T.label.copyWith(color: AppColors.ink),
              ),
            ),
          ),
          for (final s in speakers) ...[
            Text('${s.name}（${s.lines} 句）', style: T.caption),
            const SizedBox(height: Ios27Spacing.unit),
            _voices(
              t,
              voices[s.id],
              (name) => t.setSpeakerVoice(s.id, name),
              speaker: s.name,
            ),
            const SizedBox(height: _gap),
          ],
        ],
        const SizedBox(height: _gap),
        Semantics(
          button: true,
          child: IosCell(
            icon: IosIcons.download_rounded,
            title: '下载本章',
            onTap: widget.onDownload,
          ),
        ),
        Semantics(
          button: true,
          child: IosCell(
            icon: IosIcons.record_voice_over_rounded,
            title: '文字转语音',
            onTap: widget.onOpenStudio,
          ),
        ),
      ],
    );
  }

  Widget _switchRow(
    String label,
    bool value,
    ValueChanged<bool> onChanged, {
    String? hint,
  }) {
    void toggle() => onChanged(!value);
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: label,
      hint: hint,
      toggled: value,
      onTap: toggle,
      child: Pressable(
        onTap: toggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _hit),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: T.label.copyWith(color: AppColors.ink)),
                    if (hint != null) Text(hint, style: T.caption),
                  ],
                ),
              ),
              const SizedBox(width: _gap),
              GlassToggle(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }

  Widget _noticeCard(
    String text, {
    required String action,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: _gap),
      child: IosSurface(
        color: AppColors.accentSoft,
        radius: Ios27Radii.md,
        padding: const EdgeInsets.symmetric(horizontal: _inset, vertical: _gap),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: _gap,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                text,
                style: T.caption.copyWith(color: AppColors.ink),
              ),
            ),
            _button(
              action,
              onTap,
              child: Text(
                action,
                style: T.label.copyWith(color: AppColors.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _choice(
    String label,
    bool active,
    VoidCallback onTap, {
    String? semantics,
  }) {
    return _button(
      semantics ?? label,
      onTap,
      selected: active,
      child: Container(
        constraints: const BoxConstraints(minWidth: _hit, minHeight: _hit),
        padding: const EdgeInsets.symmetric(horizontal: _gap),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill).copyWith(
            side: active
                ? BorderSide(color: AppColors.accent)
                : BorderSide.none,
          ),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: T.caption.copyWith(
              color: AppColors.ink,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _iconButton(IconData icon, String label, VoidCallback? onTap) =>
      Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: _button(
          label,
          onTap,
          child: IosIcon(
            icon,
            size: Ios27Sizes.iconDock,
            color: onTap == null ? AppColors.inkFaint : AppColors.ink,
          ),
        ),
      );

  // 按压反馈仍交给 Pressable；读屏只聚焦一次，并保留真正可执行的点击动作。
  Widget _button(
    String label,
    VoidCallback? onTap, {
    required Widget child,
    String? value,
    bool? selected,
    bool? expanded,
  }) {
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      enabled: onTap != null,
      label: label,
      value: value,
      selected: selected,
      expanded: expanded,
      onTap: onTap,
      child: Pressable(
        scale: 0.95,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _hit, minWidth: _hit),
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      ),
    );
  }
}
