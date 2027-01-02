/// 听书页：播放音频源（Legado `bookSourceType=1`）里的音频。
///
/// 和「朗读」是两条不同的路：朗读是 TTS 把小说正文念出来（见 listen_panel），
/// 这里播的是站点上现成的音频文件（广播剧 / 有声书 / 音乐）。
///
/// 页面结构照番茄听书页：封面 + 当前章节 + 进度条 + 上下章 + 倍速 + 定时，
/// 下半屏是目录，点哪章播哪章。地址解析交给 [AudioResolver]：
/// 章节页 → 音频直链，解析失败就在原地给「重试」，不把整页打成错误页。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../data/audio_source.dart';
import '../data/models.dart';
import '../data/reading_cache_cleaner.dart';
import '../main.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

/// 听书控制条的状态判断。抽成纯函数，避免首尾章节重播当前章，
/// 也避免音轨尚未载入时点击快进 / 快退看起来毫无反应。
@visibleForTesting
bool listenCanGoPrevious(int index) => index > 0;

@visibleForTesting
bool listenCanGoNext(int index, int chapterCount) =>
    index >= 0 && index + 1 < chapterCount;

@visibleForTesting
bool listenCanSeek(int index, Duration duration) =>
    index >= 0 && duration.inMilliseconds > 0;

class ListenBookPage extends StatefulWidget {
  const ListenBookPage({
    super.key,
    required this.book,
    this.source,
    this.startIndex = 0,
    this.startPositionMs = 0,
    this.resume = false,
  });

  final Book book;

  /// 已知的源可以直接传；不传就按 `book.sourceUrl` 回查。
  final BookSource? source;

  /// 从历史记录回来时恢复到这一集和这个播放位置（不自动出声）。
  final int startIndex;
  final int startPositionMs;
  final bool resume;

  @override
  State<ListenBookPage> createState() => _ListenBookPageState();
}

class _ListenBookPageState extends State<ListenBookPage> {
  static const List<double> _rates = [0.75, 1.0, 1.25, 1.5, 2.0];

  final AudioPlayer _player = AudioPlayer();
  final ScrollController _scroll = ScrollController();
  final List<StreamSubscription<dynamic>> _subs = [];

  BookSource? _src;
  List<Chapter> _chapters = const [];

  bool _loading = true;
  String? _error;

  int _index = -1;
  bool _tuning = false; // 正在解析地址 / 装载音频
  String? _trackError;
  int _startGen = 0;
  int _tocGen = 0;

  bool _playing = false;
  /// 播放位置单独走 ValueNotifier：进度流约 200ms 一条，只让进度条/时间文字
  /// 刷新，不再把整页（含目录列表）每 200ms 重建一次。
  final ValueNotifier<Duration> _pos = ValueNotifier(Duration.zero);
  Duration _dur = Duration.zero;

  double _rate = 1.0;
  int _sleepMin = 0;
  Timer? _sleepTimer;
  int _lastHistoryMs = 0;

  @override
  void initState() {
    super.initState();
    ReadingCacheCleaner.enter(widget.book);
    _src = widget.source ?? sources.sourceByUrl(widget.book.sourceUrl);

    _subs.add(
      _player.positionStream.listen((p) {
        if (!mounted || _tuning) return;
        _pos.value = p;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (_index >= 0 && now - _lastHistoryMs >= 2000) {
          _lastHistoryMs = now;
          _recordHistory();
        }
      }),
    );
    _subs.add(
      _player.durationStream.listen((d) {
        if (!mounted || _tuning || d == null || d == _dur) return;
        setState(() => _dur = d);
      }),
    );
    _subs.add(
      _player.playerStateStream.listen((s) {
        if (!mounted) return;
        if (s.playing != _playing) setState(() => _playing = s.playing);
        if (s.processingState == ProcessingState.completed) {
          _onCompleted();
        }
      }),
    );

    if (!widget.resume) {
      // 只记一次「打开」，不能把上次听到的集数和秒数冲回第 1 集。
      AppHistory.instance.touchBook(widget.book, kind: HistoryKind.audio);
    }
    _loadToc();
  }

  @override
  void dispose() {
    ReadingCacheCleaner.leave(widget.book);
    _recordHistory();
    unawaited(AppHistory.instance.flush());
    _sleepTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _pos.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadToc() async {
    final gen = ++_tocGen;
    final src = _src;
    setState(() {
      _loading = true;
      _error = null;
    });
    if (src == null) {
      setState(() {
        _loading = false;
        _error = '找不到这个音频所属的书源，可能已被删除。\n去「我的 → 书源」重新添加后再试。';
      });
      return;
    }
    try {
      final toc = await sources.loadToc(widget.book, src);
      if (!mounted || gen != _tocGen) return;
      setState(() {
        _chapters = toc;
        _loading = false;
        if (toc.isEmpty) {
          _error =
              '这个源没有给出可播放的目录。\n'
              '音频源需要 ruleToc；如果它只有搜索规则，就播不了。';
        }
      });
      if (widget.resume && toc.isNotEmpty) {
        unawaited(_resumeSaved());
      }
    } catch (e) {
      if (!mounted || gen != _tocGen) return;
      setState(() {
        _loading = false;
        _error = '目录没抓下来：$e';
      });
    }
  }

  void _onCompleted() {
    if (_index < 0 || _tuning) return;
    if (_index + 1 < _chapters.length) {
      // 自动续播下一章：听书时手里通常不空，停下来点一下很烦。
      unawaited(_start(_index + 1));
    } else {
      // 最后一章播完回到开头，保持「暂停」语义，不自动重播。
      unawaited(_player.seek(Duration.zero));
      unawaited(_player.pause());
    }
  }

  Future<void> _resumeSaved() async {
    if (!widget.resume || _chapters.isEmpty) return;
    final i = widget.startIndex.clamp(0, _chapters.length - 1);
    await _start(i, autoPlay: false, startAtMs: widget.startPositionMs);
  }

  Future<void> _start(int i, {bool autoPlay = true, int startAtMs = 0}) async {
    if (i < 0 || i >= _chapters.length) return;
    final src = _src;
    if (src == null) return;
    final gen = ++_startGen;
    final ch = _chapters[i];
    _pos.value = Duration(milliseconds: startAtMs < 0 ? 0 : startAtMs);
    setState(() {
      _index = i;
      _tuning = true;
      _trackError = null;
      _dur = Duration.zero;
    });
    try {
      // 朗读和这里会抢同一个音频输出：先停掉朗读，否则两边同时出声。
      await tts.stop();
      if (!mounted || gen != _startGen) return;
      // 切集时先把旧的那一集停住：解析新地址期间旧音频继续播的话，
      // 进度事件会按新章节号写进历史，解析失败还会出现「标题换了声音没换」。
      if (_player.playing) {
        await _player.pause();
        if (!mounted || gen != _startGen) return;
      }
      final url = await AudioResolver.resolve(src: src, chapterUrl: ch.url);
      if (!mounted || gen != _startGen) return;
      await _player.setUrl(url);
      if (!mounted || gen != _startGen) return;
      await _player.setSpeed(_rate);
      if (!mounted || gen != _startGen) return;
      final loadedMs = (_player.duration ?? Duration.zero).inMilliseconds;
      final atMs = loadedMs > 0 && startAtMs > loadedMs ? loadedMs : startAtMs;
      if (atMs > 0) {
        await _player.seek(Duration(milliseconds: atMs));
        if (!mounted || gen != _startGen) return;
      }
      setState(() {
        _tuning = false;
        _dur = _player.duration ?? Duration.zero;
      });
      _pos.value = Duration(milliseconds: atMs < 0 ? 0 : atMs);
      if (autoPlay) unawaited(_player.play());
      _recordHistory();
    } catch (e) {
      if (!mounted || gen != _startGen) return;
      setState(() {
        _tuning = false;
        _trackError = e is AudioResolveError ? e.message : '$e';
      });
    }
  }

  void _toggle() {
    if (_tuning || _chapters.isEmpty) return;
    // 加载失败后，大播放键直接重试当前章，比静默调用 play() 更符合直觉。
    if (_trackError != null && _index >= 0) {
      unawaited(_start(_index));
      return;
    }
    if (_index < 0) {
      unawaited(_start(0));
      return;
    }
    if (_player.playing) {
      unawaited(_player.pause());
    } else {
      // 播完 / 刚打开：从头开始，不然点播放没反应。
      if (_player.processingState == ProcessingState.completed) {
        unawaited(_player.seek(Duration.zero));
      }
      unawaited(_player.play());
    }
  }

  void _seekBy(int seconds) {
    if (_tuning || !listenCanSeek(_index, _dur)) return;
    final target = _pos.value + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > _dur ? _dur : target);
    unawaited(_player.seek(clamped));
  }

  void _recordHistory() {
    if (_index < 0 || _index >= _chapters.length) return;
    AppHistory.instance.recordBook(
      widget.book,
      kind: HistoryKind.audio,
      chapterIndex: _index,
      chapterCount: _chapters.length,
      chapterTitle: _chapters[_index].name,
      positionMs: _pos.value.inMilliseconds,
      durationMs: _dur.inMilliseconds,
    );
  }

  void _cycleRate() {
    final i = _rates.indexOf(_rate);
    final next = _rates[(i < 0 ? 1 : i + 1) % _rates.length];
    setState(() => _rate = next);
    unawaited(_player.setSpeed(next));
  }

  void _setSleep(int minutes) {
    _sleepTimer?.cancel();
    setState(() => _sleepMin = minutes);
    if (minutes <= 0) return;
    _sleepTimer = Timer(Duration(minutes: minutes), () {
      if (!mounted) return;
      unawaited(_player.pause());
      setState(() => _sleepMin = 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = NavBack.hitSize;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      scrollController: _scroll,
      header: _navBar(),
      content: _body(topInset),
    );
  }

  Widget _navBar() {
    return SizedBox(
      height: NavBack.hitSize,
      child: Row(
        children: [
          const Padding(
            padding: EdgeInsets.only(left: NavBack.leading),
            child: NavBack(),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              widget.book.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          if (_chapters.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text('${_chapters.length} 章', style: T.caption),
            ),
        ],
      ),
    );
  }

  Widget _body(double topInset) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_error != null && _chapters.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, topInset + 40, 24, 24),
        child: Column(
          children: [
            Icon(
              IosIcons.headphones_rounded,
              size: 34,
              color: AppColors.inkFaint,
            ),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: T.caption.copyWith(height: 1.6),
            ),
            const SizedBox(height: 18),
            GhostButton(label: '重新加载', onTap: _loadToc, dense: true),
          ],
        ),
      );
    }
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: topInset)),
        SliverToBoxAdapter(child: _playerCard()),
        SliverToBoxAdapter(child: _controls()),
        SliverToBoxAdapter(child: _tocHeader()),
        SliverList.builder(
          itemCount: _chapters.length,
          itemBuilder: (context, i) {
            final on = i == _index;
            final row = Pressable(
              scale: 0.995,
              onTap: () => _start(i),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                decoration: ShapeDecoration(
                  color: on ? AppColors.accentSoft : Colors.transparent,
                  shape: Ios27Radii.shape(Ios27Radii.sm),
                ),
                child: Row(
                  children: [
                    if (on)
                      Icon(
                        _playing
                            ? IosIcons.graphic_eq_rounded
                            : IosIcons.pause_rounded,
                        size: 15,
                        color: AppColors.accent,
                      )
                    else
                      Text('${i + 1}', style: T.caption.copyWith(fontSize: 12)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _chapters[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.2,
                          height: 1.3,
                          color: on ? AppColors.accent : AppColors.ink,
                          fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
            // 【v1.32.0 错峰入场】头两屏逐行落位（目录可能有几百章）。
            return StaggerItem.maybe(
              index: i,
              group: 'listen-toc',
              track: false,
              child: row,
            );
          },
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: PageChrome.bottomInsetOf(context) + 20),
        ),
      ],
    );
  }

  Widget _playerCard() {
    final ch = _index >= 0 && _index < _chapters.length
        ? _chapters[_index]
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
      child: Column(
        children: [
          Stack(
            alignment: Alignment.bottomRight,
            children: [
              Cover(
                url: widget.book.coverUrl,
                title: widget.book.name,
                width: 148,
                height: 198,
                referer: widget.book.bookUrl,
                radius: Ios27Radii.lg,
                immediate: true,
              ),
              if (_tuning)
                Positioned.fill(
                  child: Container(
                    decoration: ShapeDecoration(
                      color: Colors.black.withValues(alpha: 0.25),
                      shape: Ios27Radii.shape(Ios27Radii.lg),
                    ),
                    child: const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            widget.book.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          Text(
            [
              if (widget.book.author.trim().isNotEmpty)
                widget.book.author.trim(),
              if (_src != null) _src!.name,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption,
          ),
          const SizedBox(height: 8),
          Text(
            ch?.name ?? '选一章开始听',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.2,
              color: AppColors.inkSoft,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (_trackError != null) ...[
            const SizedBox(height: 8),
            Text(
              _trackError!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.danger,
              ),
            ),
            const SizedBox(height: 6),
            GhostButton(
              label: '重试这一章',
              dense: true,
              onTap: _index >= 0 ? () => _start(_index) : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _controls() {
    final big = _playing && !_tuning;
    final canPrev = !_tuning && listenCanGoPrevious(_index);
    final canNext = !_tuning && listenCanGoNext(_index, _chapters.length);
    final canSeek = !_tuning && listenCanSeek(_index, _dur);
    final canPlay = !_tuning && _chapters.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
      child: Column(
        children: [
          _ListenProgress(
            pos: _pos,
            dur: _dur,
            onSeek: (ms) =>
                unawaited(_player.seek(Duration(milliseconds: ms))),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _iconBtn(
                IosIcons.skip_previous_rounded,
                26,
                canPrev ? () => _start(_index - 1) : null,
                label: '上一章',
              ),
              const SizedBox(width: 14),
              _iconBtn(
                IosIcons.replay_10_rounded,
                24,
                canSeek ? () => _seekBy(-10) : null,
                label: '快退 10 秒',
              ),
              const SizedBox(width: 14),
              Semantics(
                button: true,
                enabled: canPlay,
                label: big ? '暂停' : (_trackError != null ? '重试并播放' : '播放'),
                excludeSemantics: true,
                child: Opacity(
                  opacity: canPlay ? 1 : 0.55,
                  child: Pressable(
                    scale: 0.94,
                    onTap: canPlay ? _toggle : null,
                    child: Container(
                      width: 58,
                      height: 58,
                      decoration: ShapeDecoration(
                        color: AppColors.accent,
                        shape: Ios27Radii.shape(Ios27Radii.pill),
                      ),
                      child: IosIcon(
                        big
                            ? IosIcons.pause_rounded
                            : IosIcons.play_arrow_rounded,
                        size: 30,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              _iconBtn(
                IosIcons.forward_10_rounded,
                24,
                canSeek ? () => _seekBy(10) : null,
                label: '快进 10 秒',
              ),
              const SizedBox(width: 14),
              _iconBtn(
                IosIcons.skip_next_rounded,
                26,
                canNext ? () => _start(_index + 1) : null,
                label: '下一章',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _chip(
                label: _rate == 1.0
                    ? '倍速'
                    : '${_rate.toString().replaceAll('.0', '')}×',
                active: _rate != 1.0,
                onTap: _cycleRate,
              ),
              const SizedBox(width: 10),
              _chip(
                label: _sleepMin > 0 ? '$_sleepMin 分钟后停' : '定时关闭',
                active: _sleepMin > 0,
                onTap: _pickSleep,
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _iconBtn(
    IconData icon,
    double size,
    VoidCallback? onTap, {
    required String label,
  }) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        scale: 0.92,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: IosIcon(
            icon,
            size: size,
            color: enabled ? AppColors.ink : AppColors.inkFaint,
          ),
        ),
      ),
    );
  }

  Widget _chip({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Pressable(
      scale: 0.96,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.2,
            fontWeight: FontWeight.w500,
            color: active ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Future<void> _pickSleep() async {
    const options = [0, 15, 30, 60, 90];
    final picked = await showSheet<int>(
      context,
      Builder(
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  '播多久后停',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              for (final m in options)
                Pressable(
                  onTap: () => Navigator.of(ctx).pop(m),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 13,
                    ),
                    child: Row(
                      children: [
                        Text(
                          m == 0 ? '不设定时' : '$m 分钟',
                          style: TextStyle(
                            fontSize: 14.5,
                            color: m == _sleepMin
                                ? AppColors.accent
                                : AppColors.ink,
                          ),
                        ),
                        const Spacer(),
                        if (m == _sleepMin)
                          Icon(
                            IosIcons.check_rounded,
                            size: 17,
                            color: AppColors.accent,
                          ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
    if (picked != null) _setSleep(picked);
  }

  Widget _tocHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      child: Row(
        children: [
          Text(
            '目录',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const Spacer(),
          Text('共 ${_chapters.length} 章', style: T.caption),
        ],
      ),
    );
  }
}

/// 进度条独立成小部件：位置流每 200ms 一跳、拖动时每帧 setState 都只重建
/// 这一小块，不再带着整页目录列表一起重建。
class _ListenProgress extends StatefulWidget {
  const _ListenProgress({
    required this.pos,
    required this.dur,
    required this.onSeek,
  });

  final ValueListenable<Duration> pos;
  final Duration dur;
  final ValueChanged<int> onSeek;

  @override
  State<_ListenProgress> createState() => _ListenProgressState();
}

class _ListenProgressState extends State<_ListenProgress> {
  double? _dragMs;

  @override
  Widget build(BuildContext context) {
    final maxMs = widget.dur.inMilliseconds <= 0
        ? 1.0
        : widget.dur.inMilliseconds.toDouble();
    final enabled = widget.dur.inMilliseconds > 0;
    return ValueListenableBuilder<Duration>(
      valueListenable: widget.pos,
      builder: (context, pos, _) {
        final cur = (_dragMs ?? pos.inMilliseconds.toDouble()).clamp(
          0.0,
          maxMs,
        );
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              ),
              child: Slider(
                value: cur,
                max: maxMs,
                activeColor: AppColors.accent,
                inactiveColor: AppColors.line,
                onChanged: enabled
                    ? (v) => setState(() => _dragMs = v)
                    : null,
                onChangeEnd: enabled
                    ? (v) {
                        setState(() => _dragMs = null);
                        widget.onSeek(v.round());
                      }
                    : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  Text(
                    _fmtListenTime(pos),
                    style: T.caption.copyWith(fontSize: 11),
                  ),
                  const Spacer(),
                  Text(
                    widget.dur == Duration.zero
                        ? '--:--'
                        : _fmtListenTime(widget.dur),
                    style: T.caption.copyWith(fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

String _fmtListenTime(Duration d) {
  final total = d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}
