/// 文字转语音工具箱。
///
/// 听书设置里点进来：贴一段文字，选音源与音色，直接合成一个音频文件，
/// 可以试听、分享到别处。用的就是听书那套合成管线，因此：
///   - 在线语音 → MP3（24 kHz / 48 kbps 单声道），不需要设备语音引擎；
///   - 系统语音 → WAV（PCM），完全离线。
/// 长文本会自动按句切开分别合成再无缝拼接，所以几千字也不会一次请求就失败。
///
/// 试听用的是【本页独立的 AudioPlayer】，绝不碰听书 handler 里那个播放器；
/// 合成也走 `generateSpeech` 这条独立导出链路，不改听书的章节 / 进度 / 设置。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'ios27/spring_slider.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../core/native.dart';
import '../core/theme.dart';
import '../core/tts.dart';
import '../main.dart';
import '../tts/preview_sample.dart';
import '../tts/speech_params.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class TtsStudioPage extends StatefulWidget {
  const TtsStudioPage({super.key});

  @override
  State<TtsStudioPage> createState() => _TtsStudioPageState();
}

class _TtsStudioPageState extends State<TtsStudioPage> {
  final _text = TextEditingController();

  SpeechSource _source = SpeechSource.edge;
  String? _voice;
  double _rate = 1.0;
  double _pitch = 1.0;

  /// 工具箱【自己这份】音色列表。
  ///
  /// 以前直接读 `tts.voices`，而那份列表是按「听书当前的语音来源」加载的：
  /// 听书切到系统语音、设备又没装中文语音包时，这里就算点了「在线语音」也
  /// 还是空列表，看起来就像在线语音没显示。现在改成按本页选的源单独加载。
  List<TtsVoice> _voices = const [];
  bool _loadingVoices = false;
  int _voiceLoadGen = 0;

  bool _busy = false;
  int _done = 0;
  int _total = 0;
  String? _error;
  File? _result;
  int _resultMs = 0;
  bool _cancelled = false;

  // ---- 试听 ---------------------------------------------------------- //
  // 独立播放器：听书正在播时不会互相顶掉（也不会抢 handler 的 _player）。
  final AudioPlayer _previewPlayer = AudioPlayer();
  StreamSubscription<ProcessingState>? _previewStateSub;

  bool _previewBusy = false; // 正在合成试听短句
  bool _previewPlaying = false; // 正在播放试听音频
  bool _previewFromResult = false; // 这次播的是完整合成结果（而非短句）
  Duration _previewDur = Duration.zero;
  File? _previewTemp; // 短句试听生成的临时文件，用完删
  String? _previewError;
  bool _pausedTtsForPreview = false;

  /// 每次开始/取消都自增，让还在跑的异步合成自动作废，避免旧结果覆盖新状态。
  int _previewEpoch = 0;

  bool get _previewActive => _previewBusy || _previewPlaying;

  /// 合成进行中又改了正文：本次合成已不是用户当前要的文本，
  /// 立刻作废，避免旧文本的音频挂在新文本下面被分享出去。
  void _onTextChanged() {
    if (_busy && !_cancelled) _cancelled = true;
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // 默认值跟听书设置同步（源 / 音色 / 语速 / 音调），但进来之后可以独立改，
    // 改了不会反过来动听书的设置。
    _source = tts.source;
    _voice = _source == SpeechSource.edge ? tts.edgeVoice : tts.currentVoice;
    _rate = tts.rate;
    _pitch = tts.pitch;
    _text.addListener(_onTextChanged);
    _previewStateSub = _previewPlayer.processingStateStream.listen((s) {
      if (!mounted) return;
      // just_audio 的 play() 要到本次播放结束才 complete，所以收尾靠状态流；
      // 手动 stop() 也会走到这里，与 _stopPreview 互为幂等。
      if (s == ProcessingState.completed || s == ProcessingState.idle) {
        if (_previewActive) unawaited(_finishPreview());
      }
    });
    _loadVoices(_source);
  }

  /// 按当前选的来源重新拉音色。在线音色在服务端列表拉不到时有内置兜底，
  /// 所以「在线语音」这一路永远有得选，不会被听书的状态或网络状况卡住。
  Future<void> _loadVoices(SpeechSource source) async {
    // 来源来回切换（在线→系统→在线）时只认最新一次结果，
    // 旧请求晚回来不能把新列表盖掉或提前把 loading 放下。
    final gen = ++_voiceLoadGen;
    // 在线音色先用内置的 6 个中文音色铺上：不联网也能立刻看到、立刻合成，
    // 服务端完整列表拉到后再替换（拉不到就继续用内置的）。
    setState(() {
      _voices = source == SpeechSource.edge ? tts.builtInEdgeVoices : const [];
      _loadingVoices = true;
    });
    List<TtsVoice> list;
    try {
      list = await tts.voicesFor(source);
    } catch (_) {
      list = const [];
    }
    if (!mounted || gen != _voiceLoadGen || source != _source) return;
    final usable = source == SpeechSource.edge
        ? list
        : list.where((v) => v.installed).toList();
    final shown = usable.isEmpty && source == SpeechSource.edge
        ? tts.builtInEdgeVoices
        : usable;
    setState(() {
      _loadingVoices = false;
      _voices = shown;
      // 当前音色不属于这个来源时（或服务端没返回它），换成本列表里的第一个，
      // 保证永远有一个 pill 是选中的，不会出现「看着有音色却合成不了」。
      if (!shown.any((v) => v.name == _voice)) {
        _voice = shown.isEmpty ? null : shown.first.name;
      }
    });
  }

  void _switchSource(SpeechSource source) {
    if (_source == source) return;
    unawaited(_stopPreview());
    setState(() {
      _source = source;
      _result = null;
      _error = null;
      if (_busy) _cancelled = true;
    });
    _loadVoices(source);
  }

  /// 音色 / 语速 / 音调变了：之前合成的文件已经是旧参数，必须作废，
  /// 否则会出现「试听是新音色、分享出去却是旧音频」的错位。
  void _paramChanged(void Function() change) {
    if (_previewActive) unawaited(_stopPreview());
    setState(() {
      change();
      _result = null;
      _error = null;
      // 正在生成的音频用的是旧音色/语速，必须一并作废，
      // 否则完成后会把旧参数的文件显示在新参数下面。
      if (_busy) _cancelled = true;
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _previewStateSub?.cancel();
    // 页面退出后仍要把「因试听而暂停的听书」还回去，并删掉临时试听文件
    unawaited(_cleanupPreview());
    super.dispose();
  }

  Future<void> _cleanupPreview() async {
    await _stopPreview();
    await _previewPlayer.dispose();
  }

  bool get _isEdge => _source == SpeechSource.edge;
  String get _format => _isEdge ? 'MP3 · 24 kHz / 48 kbps' : 'WAV · PCM';

  int get _chars => _text.text.trim().runes.length;

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text ?? '';
    if (t.isEmpty) return;
    _text.text = t;
  }

  // ------------------------------------------------------------------ //
  // 试听
  // ------------------------------------------------------------------ //

  /// 点「试听当前设置」= 只合成开头一句；点结果卡片里的「试听」= 播完整文件。
  ///
  /// 两路共用同一个播放器，所以不会同时出声；正在试听时再点同一个按钮就是停止，
  /// 点另一个按钮则先停再切过去。
  Future<void> _togglePreview({required bool useResult}) async {
    if (_previewActive) {
      if (_previewFromResult == useResult) {
        await _stopPreview();
        return;
      }
      await _stopPreview();
    }
    if (_busy || _voice == null) return;
    final result = useResult ? _result : null;
    if (useResult && result == null) return;

    await _deletePreviewTemp();
    if (!mounted) return;
    final epoch = ++_previewEpoch;
    setState(() {
      _previewBusy = result == null;
      _previewFromResult = useResult;
      _previewError = null;
      _previewDur = Duration.zero;
    });

    File playFile;
    if (result != null) {
      playFile = result;
    } else {
      // 不贴文字也能试：内置例句。贴了文字就只取开头一句，几秒出声。
      final sample = previewSample(_text.text);
      try {
        final r = await tts.generateSpeech(
          sample,
          source: _source,
          voice: _voice!,
          rate: _isEdge ? _rate : 1.0, // 系统语音不支持变速
          pitch: _isEdge ? _pitch : 1.0, // 系统 WAV 也不支持变调，别白拆缓存键
          cancelled: () => epoch != _previewEpoch || !mounted,
        );
        if (epoch != _previewEpoch || !mounted) {
          await _silentDelete(r.file); // 已被新操作取消，产物直接丢掉
          return;
        }
        _previewTemp = r.file;
        playFile = r.file;
        _previewDur = Duration(milliseconds: r.totalMs);
      } catch (e) {
        if (epoch != _previewEpoch || !mounted) return; // 用户主动取消，不报错
        setState(() {
          _previewBusy = false;
          _previewError = '试听合成失败：$e';
        });
        return;
      }
    }

    if (epoch != _previewEpoch || !mounted) return;
    // 别和听书同时出声：先暂停听书，试听结束后自动恢复。
    if (tts.playing) {
      _pausedTtsForPreview = true;
      try {
        await tts.pause();
      } catch (_) {
        _pausedTtsForPreview = false;
      }
    }
    if (epoch != _previewEpoch || !mounted) {
      await _restoreTts();
      return;
    }
    try {
      final dur = await _previewPlayer.setFilePath(playFile.path);
      if (epoch != _previewEpoch || !mounted) {
        await _restoreTts();
        return;
      }
      if (dur != null) _previewDur = dur;
      setState(() {
        _previewBusy = false;
        _previewPlaying = true;
      });
      unawaited(_startPlayback(epoch));
    } catch (e) {
      if (epoch == _previewEpoch && mounted) {
        setState(() {
          _previewBusy = false;
          _previewPlaying = false;
          _previewError = '试听播放失败：$e';
        });
      }
      await _restoreTts();
    }
  }

  /// just_audio 的 play() 到播完才 complete，所以收尾靠 processingStateStream，
  /// 这里只兜住播放本身的异常。
  Future<void> _startPlayback(int epoch) async {
    try {
      await _previewPlayer.play();
    } catch (e) {
      if (epoch == _previewEpoch && mounted) {
        setState(() {
          _previewBusy = false;
          _previewPlaying = false;
          _previewError = '试听播放失败：$e';
        });
      }
      await _restoreTts();
    }
  }

  /// 自然播完：清状态 + 把听书还回去。临时文件留到下次试听 / 页面退出再删，
  /// 避免播放器还没松句柄就删文件。
  Future<void> _finishPreview() async {
    if (!_previewActive) return;
    _previewBusy = false;
    _previewPlaying = false;
    if (mounted) setState(() {});
    await _restoreTts();
  }

  /// 停止试听（幂等，可重复调）。epoch 自增会让还在跑的合成自动作废。
  Future<void> _stopPreview() async {
    _previewEpoch++;
    _previewBusy = false;
    _previewPlaying = false;
    try {
      await _previewPlayer.stop();
    } catch (_) {}
    await _deletePreviewTemp();
    await _restoreTts();
    if (mounted) setState(() => _previewError = null);
  }

  Future<void> _restoreTts() async {
    if (!_pausedTtsForPreview) return;
    _pausedTtsForPreview = false;
    // 试听期间用户可能自己从通知栏停了听书，就别又把它拉起来
    if (tts.playing || tts.stopped || !tts.hasSession) return;
    try {
      await tts.resume();
    } catch (_) {}
  }

  Future<void> _silentDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _deletePreviewTemp() async {
    final f = _previewTemp;
    _previewTemp = null;
    if (f != null) await _silentDelete(f);
  }

  Future<void> _generate() async {
    // 两条合成链路都往同一个 seg_ 缓存目录写，别并发跑
    if (_previewActive) await _stopPreview();
    if (_busy || _previewBusy) return;
    final text = _text.text.trim();
    if (text.isEmpty) return;
    if (_voice == null) {
      setState(() => _error = '还没有可用的音色，请先在听书设置里选一个');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _done = 0;
      _total = 0;
      _cancelled = false;
    });
    try {
      final r = await tts.generateSpeech(
        text,
        source: _source,
        voice: _voice!,
        // 导出的是文件、没有播放器，语速必须写进 SSML（以前这个滑块是空转的）
        rate: _isEdge ? _rate : 1.0,
        pitch: _isEdge ? _pitch : 1.0,
        onProgress: (d, t) {
          if (!mounted || _cancelled) return;
          setState(() {
            _done = d;
            _total = t;
          });
        },
        cancelled: () => _cancelled,
      );
      if (!mounted) return;
      if (_cancelled) {
        setState(() {
          _busy = false;
          _done = 0;
          _total = 0;
        });
        return;
      }
      setState(() {
        _result = r.file;
        _resultMs = r.totalMs;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (_cancelled) {
          _done = 0;
          _total = 0;
        } else {
          _error = '$e';
        }
      });
    }
  }

  Future<void> _share() async {
    final f = _result;
    if (f == null) return;
    final ok = await Native.shareFile(
      f.path,
      mime: _isEdge ? 'audio/mpeg' : 'audio/wav',
      subject: '文字转语音',
    );
    if (!ok && mounted) {
      _toast('没有找到可以接收音频的应用');
    }
  }

  void _toast(String s) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(s)));
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final voices = _voices;
    final err = _error ?? _previewError;

    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('文字转语音', style: T.title)),
          ],
        ),
      ),
      content: ListView(
        // 【v1.26.38】平板两侧补足让边，内容列 720 居中。
        padding: EdgeInsets.fromLTRB(
          18 + tabletSideInset(context),
          topInset + 8,
          18 + tabletSideInset(context),
          30,
        ),
        children: [
          Row(
            children: [
              Text('文字', style: T.label),
              const Spacer(),
              Text('$_chars 字', style: T.caption),
              const SizedBox(width: 10),
              Pressable(
                onTap: _paste,
                child: Text(
                  '粘贴',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: _text,
              minLines: 6,
              maxLines: 12,
              style: TextStyle(
                fontSize: 14.5,
                height: 1.7,
                color: AppColors.ink,
              ),
              decoration: InputDecoration(
                filled: false,
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                hintText: '在这里贴入要朗读的文字…',
                hintStyle: TextStyle(color: AppColors.inkFaint, fontSize: 14),
              ),
            ),
          ),
          const SizedBox(height: 18),

          Row(
            children: [
              Text('语音来源', style: T.label),
              const Spacer(),
              Text(
                _isEdge ? '需联网' : '离线 · 需设备语音包',
                style: T.caption,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _pill('在线语音', _isEdge, () => _switchSource(SpeechSource.edge)),
              const SizedBox(width: 8),
              _pill('系统语音', !_isEdge, () => _switchSource(SpeechSource.system)),
            ],
          ),
          const SizedBox(height: 16),

          Row(
            children: [
              Text('音色', style: T.label),
              const Spacer(),
              Text(
                _loadingVoices ? '正在读取…' : '${voices.length} 个可用 · $_format',
                style: T.caption,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (voices.isEmpty)
            Text(
              _loadingVoices
                  ? '正在读取${_isEdge ? '在线' : '系统'}音色…'
                  : (_isEdge ? '在线音色暂时拉不下来，稍后重试' : '没有可选音色，请先安装中文语音包'),
              style: T.caption,
            )
          else
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: voices.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final v = voices[i];
                  // 【v1.32.0 错峰入场】音色药丸一颗一颗落位。
                  return StaggerItem.maybe(
                    index: i,
                    group: 'tts-voices',
                    track: false,
                    child: _pill(v.label, _voice == v.name, () {
                      _paramChanged(() => _voice = v.name);
                    }),
                  );
                },
              ),
            ),
          const SizedBox(height: 16),

          Row(
            children: [
              Text('语速', style: T.label),
              const Spacer(),
              // 【v1.32.0 数字滚动】拖滑块时倍率逐位滚，不再整串重排。
              if (_isEdge)
                RollingNumber(
                  value: _rate,
                  fractionDigits: 2,
                  suffix: '×',
                  style: T.caption,
                ),
            ],
          ),
          SpringSlider(
            value: SpeechRange.clampRate(_rate),
            min: SpeechRange.minRate,
            max: SpeechRange.maxRate,
            divisions: SpeechRange.rateDivisions,
            activeColor: AppColors.accent,
            inactiveColor: AppColors.line,
            onChanged: _isEdge ? (v) => _paramChanged(() => _rate = v) : null,
          ),
          Row(
            children: [
              Text('音调', style: T.label),
              const Spacer(),
              if (_isEdge)
                RollingNumber(
                  value: _pitch,
                  fractionDigits: 2,
                  style: T.caption,
                ),
            ],
          ),
          SpringSlider(
            value: SpeechRange.clampPitch(_pitch),
            min: SpeechRange.minPitch,
            max: SpeechRange.maxPitch,
            divisions: SpeechRange.pitchDivisions,
            activeColor: AppColors.accent,
            inactiveColor: AppColors.line,
            onChanged: _isEdge ? (v) => _paramChanged(() => _pitch = v) : null,
          ),
          const SizedBox(height: 4),
          _previewCard(),

          if (err != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: ShapeDecoration(
                color: AppColors.danger.withValues(alpha: 0.08),
                shape: Ios27Radii.shape(Ios27Radii.sm),
              ),
              child: Text(
                err,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: AppColors.danger,
                ),
              ),
            ),
          ],

          const SizedBox(height: 14),
          if (_busy) ...[
            ClipPath(
              clipper: Ios27Radii.clipper(Ios27Radii.xs),
              child: LinearProgressIndicator(
                value: _total <= 0 ? null : (_done / _total).clamp(0.0, 1.0),
                minHeight: 6,
                backgroundColor: AppColors.line,
                valueColor: AlwaysStoppedAnimation(AppColors.accent),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (_total <= 0)
                  Text('正在合成…', style: T.caption)
                else
                  // 合成进度每秒都在涨：两个数字各自逐位滚。
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('正在合成 ', style: T.caption),
                      RollingNumber(value: _done, style: T.caption),
                      Text('/', style: T.caption),
                      RollingNumber(value: _total, style: T.caption),
                      Text(' 句', style: T.caption),
                    ],
                  ),
                const Spacer(),
                Pressable(
                  onTap: () => setState(() => _cancelled = true),
                  child: Text('取消', style: T.caption),
                ),
              ],
            ),
          ] else
            SizedBox(
              height: 48,
              child: FilledButton(
                onPressed: (_chars == 0 || _previewBusy) ? null : _generate,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  _result == null ? '合成音频' : '重新合成',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ),

          if (_result != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: ShapeDecoration(
                color: AppColors.surface,
                shape: Ios27Radii.shape(Ios27Radii.md),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: ShapeDecoration(
                      color: AppColors.accentSoft,
                      shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 14)),
                    ),
                    child: Icon(
                      IosIcons.graphic_eq_rounded,
                      color: AppColors.accent,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '合成完成 · ${_fmt(Duration(milliseconds: _resultMs))}',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _result!.path.split(Platform.pathSeparator).last,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Pressable(
                    onTap: () => _togglePreview(useResult: true),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: ShapeDecoration(
                        color: AppColors.accentSoft,
                        shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 14)),
                      ),
                      child: IosIcon(
                        (_previewActive && _previewFromResult)
                            ? IosIcons.stop_rounded
                            : IosIcons.play_arrow_rounded,
                        size: 19,
                        color: AppColors.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Pressable(
                    onTap: _share,
                    child: Row(
                      children: [
                        Icon(
                          IosIcons.ios_share_rounded,
                          size: 16,
                          color: AppColors.accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '分享',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _previewCard() {
    final active = _previewActive;
    final label = _previewBusy
        ? '正在合成试听…'
        : _previewPlaying
        ? (_previewFromResult ? '正在试听合成结果' : '正在试听当前设置')
        : '试听当前设置';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Pressable(
                onTap: (_voice == null || _busy)
                    ? null
                    : () => _togglePreview(useResult: false),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: active ? AppColors.accent : AppColors.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: _previewBusy
                      ? Padding(
                          padding: const EdgeInsets.all(10),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.accent,
                          ),
                        )
                      : IosIcon(
                          active
                              ? IosIcons.stop_rounded
                              : IosIcons.play_arrow_rounded,
                          color: active ? AppColors.bg : AppColors.accent,
                          size: 22,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (_previewPlaying)
                StreamBuilder<Duration>(
                  stream: _previewPlayer.positionStream,
                  initialData: Duration.zero,
                  builder: (_, snap) =>
                      Text(_fmt(snap.data ?? Duration.zero), style: T.caption),
                ),
            ],
          ),
          if (_previewPlaying) ...[
            const SizedBox(height: 10),
            ClipPath(
              clipper: Ios27Radii.clipper(Ios27Radii.xs),
              child: SizedBox(
                height: 4,
                child: StreamBuilder<Duration>(
                  stream: _previewPlayer.positionStream,
                  initialData: Duration.zero,
                  builder: (_, snap) {
                    final total = _previewDur.inMilliseconds;
                    final pos = (snap.data ?? Duration.zero).inMilliseconds;
                    return LinearProgressIndicator(
                      value: total <= 0 ? null : (pos / total).clamp(0.0, 1.0),
                      backgroundColor: AppColors.line,
                      valueColor: AlwaysStoppedAnimation(AppColors.accent),
                    );
                  },
                ),
              ),
            ),
          ],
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
          color: active ? AppColors.accentSoft : Colors.transparent,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: ConstrainedBox(
          // 音色名长短差别很大，限个宽度免得一个 pill 占掉半个屏幕
          constraints: const BoxConstraints(maxWidth: 220),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.2,
              height: 1.3,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }
}
