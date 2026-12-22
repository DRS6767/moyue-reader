///
/// 对标番茄小说的听书页：封面 + 章节名、可拖动的进度条、上一章/下一章、
/// ±15 秒、倍速、音色、定时关闭。区别是这里的音频由我们自己合成：
/// 第一次听要先「把整章合成成一个文件」，所以有进度提示；之后直接读缓存。
library;

import 'dart:async';

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/tts.dart';
import '../tts/rom_guard.dart';
import '../tts/speech_params.dart';
import 'glass/glass_components.dart';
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

  /// 收起面板（不停止朗读）。以前 ✕ 绑的是 onToggle，
  /// 结果点「关闭」只会暂停/恢复播放，面板根本关不掉。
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

class _ListenPanelState extends State<ListenPanel> {
  // 快捷倍速档统一取自 SpeechRange，含 3.5× / 4× 极速档（横向可滚）。
  static const _rates = SpeechRange.ratePresets;
  bool _more = false;
  double? _dragging;

  /// 松手后到音频真正装载完成之间，先把这个位置钉在滑块上。
  /// 否则 `seekTo` 还在合成目标句时，界面已经拿旧的 `tts.position` 重绘，
  /// 滑块会瞬间弹回原处，看起来就像「拖不动、没反应」。
  double? _pendingSeekMs;
  Timer? _seekGuard;

  @override
  void initState() {
    super.initState();
    // showSheet 的 builder 直接返回传入的 child：父页面 setState 不会重建这个面板。
    // 所以播放位置、合成进度、错误提示都必须由面板自己订阅。
    widget.tts.addListener(_onTtsChanged);
    if (widget.tts.voices.isEmpty) {
      widget.tts.loadVoices().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  void _onTtsChanged() {
    if (!mounted) return;
    _clearPendingSeekIfReached();
    setState(() {});
  }

  void _clearPendingSeekIfReached() {
    final target = _pendingSeekMs;
    if (target == null) return;
    final t = widget.tts;
    // 不能只看 activeSegment 变了就撤 pending：seekToSegment 会先把
    // _segmentIndex 改到目标句，再现场合成/装载文件；那一瞬间 position
    // 还是旧句的位置，撤掉 pending 会让滑块立刻弹回原处，看起来仍是
    // 「拖不动」。只认「播放位置真的落到目标附近」。
    final reached = (t.position.inMilliseconds - target).abs() <= 1500;
    if (reached) {
      _pendingSeekMs = null;
      _seekGuard?.cancel();
      _seekGuard = null;
    }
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

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final t = widget.tts;
    final online = t.source == SpeechSource.edge;
    final hasTrack = t.duration > Duration.zero;
    final building = t.building;
    final running = t.playing;
    final totalMs = t.duration.inMilliseconds;
    final posMs =
        (_dragging ??
                _pendingSeekMs ??
                (t.position.inMilliseconds.clamp(
                  0,
                  totalMs == 0 ? 1 : totalMs,
                )))
            .toDouble();
    // 章节名/章号跟着播放器走：读完一章会自动接下一章，
    // 用打开面板时传进来的旧值会一直显示上一章。
    final title = t.chapterName.isEmpty ? widget.chapterName : t.chapterName;
    final chapterNo = t.chapterName.isEmpty
        ? widget.chapterNo
        : '${t.activeChapterIndex + 1}';

    // 面板内容比以前长（音色、音调、倍速、睡眠定时都在下面），
    // 必须给滚动视图一个有限高度：否则外层 Column 是 minSize，
    // SingleChildScrollView 拿到的是无穷高，永远滚不动，只能拖整个 sheet。
    // 上下滑到顶/底直接停住：BouncingScrollPhysics 在 Android 上会在边界
    // 继续回弹再弹回，手指一松整页跳一下，体感很卡；这里统一用夹紧物理 +
    // 关掉 overscroll 指示器，到极限位置就是静止。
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
            20,
            10,
            20,
            MediaQuery.of(context).padding.bottom + 14,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!widget.available && !online) ...[
                _noticeCard(
                  '这台设备还没有启用语音引擎。',
                  action: '去开启 / 安装语音引擎',
                  onTap: RomGuard.openTtsSettings,
                ),
                const SizedBox(height: 12),
              ],

              // ---- 封面 + 标题 ----
              // 【v1.32.0 错峰入场】面板里的四块（封面 / 进度 / 控制键 / 快捷条）
              // 依次落位；每开一次面板播一次。
              StaggerItem(
                index: 0,
                group: 'listen-panel',
                track: false,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _cover(t),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 2),
                          Text(
                            title.isEmpty ? '未命名章节' : title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _statusLine(building, running, hasTrack),
                            style: T.caption,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '第 $chapterNo 章 · ${online ? '在线语音' : '系统语音'}',
                            style: T.caption,
                          ),
                        ],
                      ),
                    ),
                    if (hasTrack && widget.onStop != null)
                      Pressable(
                        onTap: widget.onStop!,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            IosIcons.stop_circle_outlined,
                            size: 19,
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    Pressable(
                      onTap: widget.onClose ?? widget.onToggle,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          IosIcons.close_rounded,
                          size: 18,
                          color: AppColors.inkSoft,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              if (t.lastError != null) ...[
                const SizedBox(height: 12),
                _noticeCard(
                  t.lastError!,
                  action: online ? '换系统源' : '去装语音包',
                  onTap: online
                      ? () => widget.onSource(SpeechSource.system)
                      : () => t.openSystemSpeechSettings(),
                ),
              ] else if (t.sourceIssue != null &&
                  (widget.available || online)) ...[
                const SizedBox(height: 12),
                _noticeCard(
                  t.sourceIssue!,
                  action: online ? '换系统语音' : '去语音设置',
                  onTap: online
                      ? () => widget.onSource(SpeechSource.system)
                      : () => t.openSystemSpeechSettings(),
                ),
              ] else if (t.suggestSystemVoice) ...[
                const SizedBox(height: 12),
                _noticeCard(
                  '当前为在线语音',
                  action: '换系统语音',
                  onTap: () => widget.onSource(SpeechSource.system),
                ),
              ],

              const SizedBox(height: 14),

              // ---- 进度 ----
              // 现在首块合成完就能播，所以进度条从一开始就是整章长度；
              // 未合成的部分用字数估算，合成后自动校正。下面那条细线是「已缓冲」。
              if (!hasTrack) ...[
                ClipRRect(
                  borderRadius: Ios27Radii.radius(Ios27Radii.xs),
                  child: LinearProgressIndicator(
                    value: t.buildRatio == 0 ? null : t.buildRatio,
                    minHeight: 6,
                    backgroundColor: AppColors.line,
                    valueColor: AlwaysStoppedAnimation(AppColors.accent),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (building) ...[
                      // 【v1.32.0 数字滚动】合成进度逐位滚。
                      Text('正在合成第一段音频 ', style: T.caption),
                      RollingNumber(value: t.buildDone, style: T.caption),
                      Text('/', style: T.caption),
                      if (t.buildTotal <= 0)
                        Text('?', style: T.caption)
                      else
                        RollingNumber(value: t.buildTotal, style: T.caption),
                    ],
                    const Spacer(),
                  ],
                ),
              ] else ...[
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 8,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 18,
                    ),
                  ),
                  child: Slider(
                    value: totalMs == 0
                        ? 0
                        : posMs.clamp(0, totalMs.toDouble()),
                    max: totalMs == 0 ? 1 : totalMs.toDouble(),
                    activeColor: AppColors.accent,
                    inactiveColor: AppColors.line,
                    onChangeStart: totalMs == 0
                        ? null
                        : (v) {
                            _seekGuard?.cancel();
                            _seekGuard = null;
                            _pendingSeekMs = null;
                            setState(() => _dragging = v);
                          },
                    onChanged: totalMs == 0
                        ? null
                        : (v) => setState(() => _dragging = v),
                    onChangeEnd: totalMs == 0
                        ? null
                        : (v) async {
                            final t = widget.tts;
                            setState(() {
                              _dragging = null;
                              _pendingSeekMs = v;
                            });
                            // 目标句要现场合成时可能等几秒；先用 pending 位置
                            // 顶住 UI，等 TTS 的 position 真到了再撤。
                            _seekGuard?.cancel();
                            _seekGuard = Timer(const Duration(seconds: 12), () {
                              if (!mounted) return;
                              setState(() {
                                _pendingSeekMs = null;
                              });
                            });
                            await t.seekTo(Duration(milliseconds: v.round()));
                            if (mounted) setState(() {});
                          },
                  ),
                ),
                // 已缓冲段：一眼看出「能拖到哪儿」和「还有多少在合成」
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Text(
                        _fmt(Duration(milliseconds: posMs.round())),
                        style: T.caption,
                      ),
                      if (t.planEstimate) ...[
                        const SizedBox(width: 4),
                        Text('（预计）', style: T.caption),
                      ],
                      const Spacer(),
                      Text(_fmt(t.duration), style: T.caption),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, top: 2),
                  child: Row(
                    children: [
                      Text('第 ', style: T.caption),
                      RollingNumber(
                        value: (t.activeSegment + 1).clamp(
                          1,
                          t.totalSegments <= 0 ? 1 : t.totalSegments,
                        ),
                        style: T.caption,
                      ),
                      Text(' / ', style: T.caption),
                      RollingNumber(value: t.totalSegments, style: T.caption),
                      Text(' 句', style: T.caption),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 6),

              // ---- 主控制键 ----
              StaggerItem(
                index: 1,
                group: 'listen-panel',
                track: false,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _ctrl(
                      IosIcons.skip_previous_rounded,
                      '上一章',
                      () => t.skipToPrevious(),
                    ),
                    _ctrl(
                      IosIcons.replay_10_rounded,
                      '−15 秒',
                      () => t.seekBy(-15),
                      size: 26,
                    ),
                    Pressable(
                      onTap: () async {
                        // 有本章的音轨：这个键就是暂停/继续。
                        // 没有（或会话停在别的章）：交给阅读页「开始听本章」。
                        if (hasTrack &&
                            t.bookId == widget.bookId &&
                            t.activeChapterIndex == widget.chapterIndex) {
                          await t.togglePlay();
                          return;
                        }
                        widget.onToggle();
                      },
                      scale: 0.93,
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: widget.available || online
                              ? AppColors.accent
                              : AppColors.line,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          // 只看「有没有在播」。以前还要求「这一章都合成完了」，
                          // 结果边听边补的时候永远显示成三角形，点一下反而暂停。
                          running
                              ? IosIcons.pause_solid_rounded
                              : IosIcons.play_solid_rounded,
                          color: Colors.white,
                          size: 30,
                        ),
                      ),
                    ),
                    _ctrl(
                      IosIcons.forward_10_rounded,
                      '+15 秒',
                      () => t.seekBy(15),
                      size: 26,
                    ),
                    _ctrl(
                      IosIcons.skip_next_rounded,
                      '下一章',
                      () => t.skipToNext(),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 10),

              // ---- 快捷条 ----
              StaggerItem(
                index: 2,
                group: 'listen-panel',
                track: false,
                child: Row(
                  children: [
                    _pill(
                      '${t.rate.toStringAsFixed(t.rate == t.rate.round() ? 0 : 1)}×',
                      true,
                      () => setState(() => _more = !_more),
                    ),
                    const SizedBox(width: _gapItem),
                    _pill(
                      online ? '在线' : '系统',
                      false,
                      () => setState(() => _more = !_more),
                    ),
                    const SizedBox(width: _gapItem),
                    if (t.sleepMinutes > 0)
                      // 快捷条位置窄，只写分钟数（最长 1440 分钟，不会溢出）
                      _pill('${t.sleepMinutes} 分钟', true, () {
                        widget.onSleep(0);
                      }),
                    const Spacer(),
                    Pressable(
                      onTap: () => setState(() => _more = !_more),
                      child: Row(
                        children: [
                          Text(_more ? '收起设置' : '更多设置', style: T.caption),
                          Icon(
                            _more
                                ? IosIcons.keyboard_arrow_down_rounded
                                : IosIcons.keyboard_arrow_up_rounded,
                            size: 16,
                            color: AppColors.inkSoft,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              if (_more) ...[
                const SizedBox(height: 16),
                StaggerItem(
                  index: 3,
                  group: 'listen-panel',
                  track: false,
                  child: _moreSettings(online, t),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _statusLine(bool building, bool running, bool hasTrack) {
    if (!hasTrack) {
      return building ? '正在合成第一段音频…' : '点播放开始朗读';
    }
    // 后台补块是「隐形」的：用户只关心在不在读，不关心缓冲进度
    return running ? '正在朗读' : '已暂停';
  }

  Widget _cover(TtsService t) {
    final uri = t.cover;
    return ClipPath(
      clipper: Ios27Radii.clipper(AppleSquircle.radiusFor(74)),
      child: SizedBox(
        width: 74,
        height: 74,
        child: uri == null
            ? Container(
                color: AppColors.accentSoft,
                child: Icon(
                  IosIcons.headphones_rounded,
                  color: AppColors.accent,
                  size: 28,
                ),
              )
            : Image.network(
                uri.toString(),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  color: AppColors.accentSoft,
                  child: Icon(
                    IosIcons.headphones_rounded,
                    color: AppColors.accent,
                    size: 28,
                  ),
                ),
              ),
      ),
    );
  }

  /// 设置区的统一纵向节奏。
  ///
  /// 【为什么要定成常量】旧版这里 8 / 12 / 16 三种间距混着写：倍速前是 8，
  /// 音色前是 8，音调前是 16，开关行前干脆没有。眼看着就是「间隔忽大忽小」。
  static const double _gapGroup = 18;
  static const double _gapRow = 10;

  /// 同一组内**重复列表项**之间的间距（角色行、并排按钮）。
  ///
  /// 它比 `_gapRow` 小 2px 是故意的：18 是「换一组了」的信号，10 是
  /// 「换一行了」，8 是「同一件事的第 2、3、4 项」。三层节奏各自成体系，
  /// 但如果这里裸写 8，下一处再裸写 8.5 就散了 —— 收进常量才算真统一。
  static const double _gapItem = 8;
  static const double _pillRowH = 32;

  /// 设置区的一行：标题 + 右侧值/开关，说明文字另起一行。
  ///
  /// 【为什么说明不能横排在右边】旧写法是
  /// `标题 + Spacer + 说明 + Toggle` 一路横排。「切过去秒开，会多占一点空间」
  /// 14 个字在 13 号字下约 182px，加上 15 号标题的 ~90px、6px 间隙、64px 的
  /// Toggle，合计 342px —— 而 360dp 机器上面板内容区只有 320px（左右各 20
  /// 内边距）。Row 撑爆后溢出绘制，黄黑条之外那部分直接压在下一行上，
  /// 看着就是「两个开关重叠错位」。
  ///
  /// 现在改成：**开关永远和标题在同一行的最右端**，说明降到第二行。
  /// 于是所有开关的右边缘都落在面板内容区右边界、y 都落在各行标题基线上，
  /// 天然对齐；说明再长也只是往下换行，不会去挤开关。
  Widget _settingRow(
    String label, {
    String? hint,
    String? value,
    Widget? trailing,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.label,
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 10),
              Text(value, style: T.caption),
            ],
            if (trailing != null) ...[const SizedBox(width: 10), trailing],
          ],
        ),
        if (hint != null && hint.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(hint, style: T.caption),
        ],
      ],
    );
  }

  Widget _moreSettings(bool online, TtsService t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _settingRow('语音来源', value: online ? '需联网' : '离线 · 需设备语音包'),
        const SizedBox(height: _gapRow),
        // 【必须和倍速 / 音色那两行同高】`_pill` 的实际高度是
        // `6+6 padding + 12.2 号字 × 1.06 ≈ 25`，装进 32 的槽里要靠外层
        // SizedBox 撑。旧版这一行没撑高度，于是「语音来源」组比「倍速」组
        // 矮 4px —— 实测标题间距 76 vs 80，肉眼就是「这一格间隔小一点」。
        SizedBox(
          height: _pillRowH,
          child: Row(
            children: [
              _pill(
                '系统语音（推荐）',
                !online,
                () => widget.onSource(SpeechSource.system),
              ),
              const SizedBox(width: _gapItem),
              _pill('在线语音', online, () => widget.onSource(SpeechSource.edge)),
            ],
          ),
        ),
        const SizedBox(height: _gapGroup),

        _settingRow('倍速', value: '${t.rate.toStringAsFixed(2)}×'),
        const SizedBox(height: _gapRow),
        SizedBox(
          height: _pillRowH,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _rates.length,
            separatorBuilder: (_, __) => const SizedBox(width: _gapItem),
            itemBuilder: (context, i) {
              final r = _rates[i];
              return _pill(
                '${r == r.roundToDouble() ? r.toInt() : r}×',
                (t.rate - r).abs() < 0.01,
                () => widget.onRate(r),
              );
            },
          ),
        ),
        const SizedBox(height: _gapGroup),

        _settingRow('音色', value: '${t.voices.length} 个可用'),
        const SizedBox(height: _gapRow),
        SizedBox(
          height: _pillRowH,
          child: t.voices.isEmpty
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    online ? '在线音色列表暂时不可用，已用内置中文音色' : '没有可选音色，可安装中文语音包',
                    style: T.caption,
                  ),
                )
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: t.voices.length,
                  separatorBuilder: (_, __) => const SizedBox(width: _gapItem),
                  itemBuilder: (context, i) {
                    final v = t.voices[i];
                    return _pill(
                      v.label,
                      t.currentVoice == v.name,
                      () => widget.onVoice(v.name),
                    );
                  },
                ),
        ),
        const SizedBox(height: _gapGroup),

        _settingRow('音调', value: online ? t.pitch.toStringAsFixed(2) : null),
        // Slider 内部自带约 12px 的轨道内缩（留给拇指圆），直接放会比
        // 上面的标题、下面的开关各向内收一点，看着就是「没对齐」。
        // 这里用 SliderTheme 把轨道铺满，不改内缩常量 —— 负 padding 在
        // RenderPadding 里有断言，不能用来抵消。
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            trackShape: const RoundedRectSliderTrackShape(),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
          ),
          child: Slider(
            value: SpeechRange.clampPitch(t.pitch),
            min: SpeechRange.minPitch,
            max: SpeechRange.maxPitch,
            divisions: SpeechRange.pitchDivisions,
            activeColor: AppColors.accent,
            inactiveColor: AppColors.line,
            onChanged: online ? widget.onPitch : null,
          ),
        ),
        const SizedBox(height: _gapGroup),

        _settingRow(
          '预合成下一章',
          trailing: GlassToggle(
            value: widget.prefetch,
            onChanged: widget.onPrefetch,
          ),
        ),
        if (online) ...[
          const SizedBox(height: _gapRow),
          _settingRow(
            '中英混排自动换音色',
            // 面板上直接给判据，用户能对上「这句为什么用英文音色」
            trailing: GlassToggle(
              value: t.langAdaptive,
              onChanged: widget.onLangAdaptive,
            ),
          ),
        ],
        const SizedBox(height: _gapGroup),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: widget.onDownload,
                icon: const Icon(IosIcons.download_rounded, size: 17),
                label: const Text('下载本章', style: TextStyle(fontSize: 13)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.ink,
                  backgroundColor: AppColors.surfaceAlt,
                  side: BorderSide.none,
                  elevation: 0,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
              ),
            ),
            const SizedBox(width: _gapItem),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: widget.onOpenStudio,
                icon: const Icon(IosIcons.record_voice_over_rounded, size: 17),
                label: const Text('文字转语音', style: TextStyle(fontSize: 13)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.ink,
                  backgroundColor: AppColors.surfaceAlt,
                  side: BorderSide.none,
                  elevation: 0,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: _gapGroup),
        // 多角色朗读：识别到几个角色 + 给每个角色挑音色
        _speakerSection(t),
        const SizedBox(height: _gapGroup),
        // 定时关闭：与「设置 → 朗读 → 定时关闭」是同一个控件、同一把定时器
        SleepTimerControl(
          minutes: t.sleepMinutes,
          onChanged: widget.onSleep,
          compact: true,
        ),
      ],
    );
  }

  Widget _speakerSection(TtsService t) {
    final speakers = t.speakers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _settingRow(
          '多角色朗读',
          hint: !t.speakerMode
              ? '关闭'
              : (speakers.isEmpty
                    ? '已开启 · 本章未认出角色'
                    : '已识别 ${speakers.length} 个角色'),
          trailing: GlassToggle(
            value: t.speakerMode,
            onChanged: (v) async {
              await t.setSpeakerMode(v);
              if (mounted) setState(() {});
            },
          ),
        ),
        if (t.speakerMode && speakers.isNotEmpty) ...[
          const SizedBox(height: _gapRow),
          Row(
            children: [
              // 让用户能对上「为什么这个角色是这个声音」：先给判据，再给设置
              const Spacer(),
              Pressable(
                onTap: () async {
                  await t.autoAssignSpeakerVoices();
                  if (mounted) setState(() {});
                },
                child: Text('自动分配', style: T.caption),
              ),
            ],
          ),
          const SizedBox(height: _gapRow),
          for (final s in speakers)
            Padding(
              padding: const EdgeInsets.only(bottom: _gapItem),
              child: Row(
                children: [
                  // 角色名固定 84px 会让「费尔特（12 句）」这类长名截断，
                  // 而右边音色条是可滚的，不一定需要那么宽。改成按内容占，
                  // 上限 108px —— 超过就省略，音色条仍有足够空间。
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 108),
                    child: Text(
                      '${s.name}（${s.lines} 句）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ),
                  const SizedBox(width: _gapItem),
                  Expanded(
                    child: SizedBox(
                      height: _pillRowH - 2,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: t.voices.length + 1,
                        separatorBuilder: (_, __) =>
                            const SizedBox(width: 6), // 角色行更密：3 颗 pill 挤一行
                        itemBuilder: (context, i) {
                          if (i == 0) {
                            return _pill(
                              '默认',
                              (t.speakerVoices[s.id] ?? '').isEmpty,
                              () => _pickSpeakerVoice(t, s.id, ''),
                            );
                          }
                          final v = t.voices[i - 1];
                          final sel = t.speakerVoices[s.id] == v.name;
                          return _pill(
                            v.label,
                            sel,
                            () => _pickSpeakerVoice(t, s.id, v.name),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Future<void> _pickSpeakerVoice(
    TtsService t,
    String speakerId,
    String voice,
  ) async {
    await t.setSpeakerVoice(speakerId, voice);
    if (mounted) setState(() {});
  }

  Widget _ctrl(
    IconData icon,
    String tip,
    VoidCallback onTap, {
    double size = 24,
  }) {
    return Pressable(
      onTap: onTap,
      scale: 0.92,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: size, color: AppColors.ink),
            const SizedBox(height: 2),
            Text(
              tip,
              style: TextStyle(fontSize: 9.5, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  Widget _noticeCard(
    String text, {
    required String action,
    required VoidCallback onTap,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.sm),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: AppColors.inkSoft,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Pressable(
            onTap: onTap,
            child: Text(
              action,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, bool active, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(
          shape: Ios27Radii.shape(Ios27Radii.pill),
          color: active ? AppColors.accent : AppColors.surfaceAlt,
        ),
        child: RollingText(
          label,
          style: Ios27Type.label.copyWith(
            fontSize: 12.2,
            color: active ? Colors.white : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }
}
