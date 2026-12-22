/// 逐段语音合成（带磁盘缓存、重试与并发控制）。
///
/// 朗读播放和「导出/下载音频」都走这里，保证同一个音色下同一句话只合成一次：
/// 缓存键 = 来源 + 音色 + 音调 + 文本，与章节无关。
///
/// 【长章节为什么会失败，以及这里怎么处理】
/// 在线语音是长连接 WebSocket，一章几十段一起发会被服务端限流甚至掐连接，
/// 以前只要有**一段**失败，整章就报错、一个字都听不到。现在：
///   - 每段最多重试 3 次（300 / 900 / 1800 ms 退避）；
///   - 仍然失败的段**跳过**，而不是让整章失败（其余段落照常能听）；
///   - 并发固定 3 条连接，并加少量随机抖动，避免同一瞬间打成一片；
///   - 每次请求都有超时，不会卡死在半开的连接上。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

import '../core/atomic_io.dart';
import 'edge_speech.dart';
import 'speech_lang.dart';
import 'system_speech.dart';
import 'tts_events.dart';

/// 一段合成失败（重试后仍然失败）
class SegmentSynthException implements Exception {
  const SegmentSynthException(this.segment, this.message);
  final int segment;
  final String message;
  @override
  String toString() => '第 ${segment + 1} 句合成失败：$message';
}

class SegmentSynthesizer {
  SegmentSynthesizer({
    required this.edge,
    required this.system,
    required this.source,
    required this.edgeVoice,
    required this.systemEngine,
    required this.systemVoice,
    required this.systemLocale,
    required this.pitch,
    // 导出音频没有播放器，语速必须写进 SSML；听书链路恒为 1.0（由 setSpeed 控制）。
    this.rate = 1.0,
    this.langAdaptive = true,
    this.voiceByLang = const {},
    this.voiceBySegment = const {},
  });

  final EdgeSpeechClient edge;
  final SystemSpeechClient system;
  final SpeechSource source;
  final String edgeVoice;
  final String systemEngine;
  final String systemVoice;
  final String systemLocale;
  final double pitch;
  final double rate;

  /// 中英混排时给英文句/段换音色（默认开）。
  ///
  /// 关掉就退回「一律用当前音色」的旧行为——有些书里的英文是专有名词，
  /// 用户可能觉得换来换去反而出戏。
  final bool langAdaptive;

  /// 语种 → 音色 的候选表（语言自适应用）。
  ///
  /// 由上层从「服务端拉到的音色列表」里按语种挑好再注入，这样这里不必
  /// 联网，单测也能离线跑。缺某个语种时回落到 [edgeVoice]（当前音色）。
  final Map<SpeechLang, String> voiceByLang;

  /// 段落下标 → 音色（多角色分派用）。
  ///
  /// 【为什么是段落下标而不是句子】
  /// 播放链路按语段推进，一个语段 = 一个音频文件 = 一次合成请求。
  /// 所以「第 N 段用哪个音色」就够了，不需要第二套句号。
  ///
  /// **默认为空**：没开多角色的书永远拿到空表，缓存键一个字节都不变，
  /// 升级后不会把已有音频全部作废。
  final Map<int, String> voiceBySegment;

  /// 已经因为失败被跳过的段落下标（面板可以提示「有 N 段没合成出来」）
  final Set<int> skipped = <int>{};

  bool get isEdge => source == SpeechSource.edge;

  /// 文件扩展名：在线是 MP3，系统是 WAV（两者不能混着拼）
  String get extension => isEdge ? 'mp3' : 'wav';

  /// 在线语音可以并行几条连接；系统 TTS 的原生实现是串行的
  int get concurrency => isEdge ? 3 : 1;

  /// 当前音色属于哪个语种（用户手选的那一条）。
  ///
  /// 用作「自适应」的锚点：中文书切成英文段时，英文音色要延续当前音色的
  /// 性别气质，不能上一句还是晓晓、下一句变成低音男声。
  SpeechLang get _baseLang => SpeechLang.fromLocale(_localeOfVoice());

  String _localeOfVoice() {
    if (isEdge) {
      for (final v in kEdgeVoices) {
        if (v.id == edgeVoice) return v.locale;
      }
      // 服务端拉来的音色名本身带语种前缀（en-GB-RyanNeural），直接读前缀
      final parts = edgeVoice.split('-');
      return parts.length >= 2 ? '${parts[0]}-${parts[1]}' : 'zh-CN';
    }
    return systemLocale;
  }

  /// 这一段该用哪个语种。
  ///
  /// 只有**整段明显是另一种语言**才切换：一段 100~180 字的正文里夹一个
  /// `OK`、一个品牌名，`detectSpeechLang` 的占比门槛自然把它判回中文，
  /// 不会因为一个词就换音色。
  SpeechLang langOf(String text) {
    if (!langAdaptive) return _baseLang;
    return detectSpeechLang(text);
  }

  /// 这一段实际用的在线音色。
  ///
  /// 与 [_baseLang] 同语种时用用户手选的那条（保留他挑的性别与地区）；
  /// 跨语种时用 [voiceByLang] 里配好的默认音色，没配就退回用户手选的
  /// ——退回虽然会「中文腔念英文」，但至少能出声，好过整段读不出来。
  ///
  /// [segment] 非负且 [voiceBySegment] 有这一条时，**角色音色优先**：
  /// 多角色模式下同一个语种里 A、B 两个人必须听起来是两个声音。
  String voiceFor(String text, [int segment = -1]) {
    final assigned = voiceBySegment[segment];
    if (assigned != null && assigned.isNotEmpty) return assigned;
    if (!isEdge) return systemVoice;
    final lang = langOf(text);
    if (lang == _baseLang) return edgeVoice;
    return voiceByLang[lang] ?? edgeVoice;
  }

  /// 这一段实际用的地区码（写进 SSML 的 `xml:lang`）。
  String localeFor(String text) {
    if (!isEdge) return systemLocale;
    final lang = langOf(text);
    if (lang == _baseLang) return _localeOfVoice();
    final v = voiceByLang[lang];
    if (v == null) return _localeOfVoice();
    final parts = v.split('-');
    if (parts.length >= 2) return '${parts[0]}-${parts[1]}';
    return lang.locale;
  }

  /// 这一段实际用的系统音色（语言自适应时让原生侧按语种 setLanguage）。
  String systemLocaleFor(String text) {
    if (isEdge) return systemLocale;
    if (!langAdaptive) return systemLocale;
    final lang = detectSpeechLang(text);
    if (lang == SpeechLang.fromLocale(systemLocale)) return systemLocale;
    return lang.locale;
  }

  /// 同一段文本在同一音色/音调下的缓存键。
  ///
  /// 【为什么要带语种】
  /// 自适应之后同一句话可能被两条不同音色念（用户切了语言识别开关、
  /// 或者正文改了一个词导致判定翻转）。键里不带语种就会拿到另一条音色
  /// 的旧音频，听起来像「音色设置没生效」。
  String cacheKey(String text, [int segment = -1]) => crypto.sha1
      .convert(
        utf8.encode(
          [
            isEdge ? 'edge' : 'system',
            isEdge
                ? voiceFor(text, segment)
                : '$systemEngine|${systemLocaleFor(text)}',
            pitch.toStringAsFixed(2),
            // 听书链路 rate 恒为 1.0，保持旧缓存键不变，避免升级后把已缓存音频全作废；
            // 只有导出的变速音频才单独建缓存。
            if (rate != 1.0) 'rate=${rate.toStringAsFixed(2)}',
            // 音调最终是「映射后的 Hz 偏移」写进 SSML 的：键里记实际 Hz，
            // 以后调整映射会自动作废旧变调缓存（不会拿到旧听感的音频）。
            // pitch==1.0 时不加段，听书默认链路的缓存完全保留。
            if (pitch != 1.0)
              'ph=${EdgeSpeechClient.prosody(1.0, pitch).pitch}',
            text,
          ].join('\u0001'),
        ),
      )
      .toString()
      .substring(0, 24);

  Future<File> segmentFile(
    Directory dir,
    String text, [
    int segment = -1,
  ]) async => File('${dir.path}/seg_${cacheKey(text, segment)}.$extension');

  /// 合成一段；命中缓存直接返回。失败会重试，重试用尽返回 null（该段被跳过）。
  ///
  /// [cancelled] 用户拖动/换章时返回 true：立刻撒手，不再重试——
  /// 否则一条卡住的连接会把「他要听的那一块」堵在后面好几秒。
  Future<File?> synthesize(
    int index,
    String text,
    Directory dir, {
    bool retry = true,
    bool Function()? cancelled,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;

    final file = await segmentFile(dir, trimmed, index);
    if (await file.exists()) {
      try {
        if (await file.length() > 100) return file;
      } catch (_) {}
    }

    final attempts = retry ? 3 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (cancelled?.call() ?? false) return null;
      if (attempt > 0) {
        await Future<void>.delayed(
          Duration(milliseconds: 300 * attempt * attempt),
        );
      }
      try {
        if (isEdge) {
          // 听书链路语速交给播放器 setSpeed（rate 固定 1.0，调速不用重新合成）；
          // 「文字转语音」导出的是文件、没有播放器，rate 必须写进 SSML。
          //
          // 音色与语种按**这一段自己的语言**取：中文书里整段英文用英文音色，
          // 否则是「中文腔念英文」。判定在同一句上只做一次，音色、locale、
          // 缓存键三处共用同一个结果，不会出现「用了英文音色却按中文 locale 合成」。
          final bytes = await edge
              .synthesize(
                trimmed,
                voice: voiceFor(trimmed, index),
                locale: localeFor(trimmed),
                rate: rate,
                pitch: pitch,
              )
              .timeout(const Duration(seconds: 45));
          // 原子写：半截音频若落到正式缓存名上，下次看到长度 >100 就会
          // 当成功命中，这一段以后永远播不出来。
          await atomicWriteBytes(file, bytes);
        } else {
          final wav = await system
              .synthesize(
                trimmed,
                engine: systemEngine,
                // 系统引擎按语种切：不切的话英文段会被中文引擎读成
                // 「一个字母一个字母地念」或者直接跳过。
                // 多角色模式下这里带上角色音色（voiceBySegment 命中时）。
                voice: voiceFor(trimmed, index),
                locale: systemLocaleFor(trimmed),
              )
              .timeout(const Duration(seconds: 60));
          final bytes = await wav.readAsBytes();
          await atomicWriteBytes(file, bytes);
          try {
            await wav.delete();
          } catch (_) {}
        }
        if (await file.length() > 100) return file;
      } catch (_) {
        // 换下一次重试
      }
    }
    skipped.add(index);
    return null;
  }

  /// 合成 [start, end) 区间的若干段，按并发上限推进。
  ///
  /// 返回按段落下标升序排列的 (段落下标, 文件)。空段与最终失败的段会被跳过，
  /// 因此返回的数量可能少于区间长度——时间轴按实际返回的段来算，不会错位。
  Future<List<({int segment, File file})>> synthesizeRange(
    List<String> segments,
    int start,
    int end,
    Directory dir, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final total = end - start;
    if (total <= 0) return const [];
    final files = List<File?>.filled(total, null);
    var cursor = 0;
    var done = 0;
    final rnd = Random();

    // 取消信号：用户拖动/换章后，正在等网络的那一段不再拖住整条队列。
    // 只靠 worker 循环里查 `cancelled()` 是不够的——一条请求最长能挂 45 秒，
    // 期间锁一直被它握着，用户点「从本段听」就要等这么久才出声。
    final aborted = Completer<void>();
    Timer? poll;
    if (cancelled != null) {
      poll = Timer.periodic(const Duration(milliseconds: 120), (t) {
        if (cancelled()) {
          t.cancel();
          if (!aborted.isCompleted) aborted.complete();
        }
      });
    }

    Future<void> worker() async {
      while (true) {
        if (cancelled?.call() ?? false) return;
        if (aborted.isCompleted) return;
        final i = cursor++;
        if (i >= total) return;
        final segIndex = start + i;
        // 一点抖动，避免 3 条连接同一毫秒一起发
        if (i > 0 && isEdge) {
          await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(80)));
        }
        try {
          final job = synthesize(
            segIndex,
            segments[segIndex],
            dir,
            cancelled: cancelled,
          );
          files[i] = await Future.any<File?>([
            job,
            aborted.future.then<File?>((_) => null),
          ]);
        } catch (_) {
          files[i] = null;
        }
        if (aborted.isCompleted) return;
        done++;
        onProgress?.call(done, total);
      }
    }

    try {
      await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    } finally {
      poll?.cancel();
    }
    if (aborted.isCompleted) return const [];

    // 第二轮：把第一轮失败的段再补一次。
    //
    // 在线语音的失败大多是瞬时断流（同一句话手动重读就正常）。以前直接
    // 判死跳过，用户听到的是「这一句凭空消失」+ 面板上一句「有 N 句没能合成」。
    // 章末自动衔接时最容易触发：上一章刚读完，连接恰好被服务端收掉。
    final failed = <int>[];
    for (var i = 0; i < total; i++) {
      if (files[i] == null && segments[start + i].trim().isNotEmpty) {
        failed.add(start + i);
      }
    }
    for (final segIndex in failed) {
      if (cancelled?.call() ?? false) break;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (cancelled?.call() ?? false) break;
      try {
        final file = await synthesize(
          segIndex,
          segments[segIndex],
          dir,
          cancelled: cancelled,
        );
        files[segIndex - start] = file;
        if (file != null) skipped.remove(segIndex);
      } catch (_) {}
    }

    final out = <({int segment, File file})>[];
    for (var i = 0; i < total; i++) {
      final f = files[i];
      if (f != null) out.add((segment: start + i, file: f));
    }
    return out;
  }
}
