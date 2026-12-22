/// 把「一段一句」的语音小文件拼成「一章一个大文件」。
///
/// 【为什么要这么做】
/// 以前的实现是「两个播放器轮流播每一段」，靠 `processingState.completed` 切段。
/// 段与段之间存在竞态：预装载的播放器和正在播的播放器可能同时在发声，
/// 于是出现「读到某一段时另一段也在响」的两条声线；而且没法拖动进度、
/// 没法精确对应正文。
///
/// 现在改成：整章合成 → 拼成一个音频文件 → 用**一个**播放器播。
/// 因为每段在文件里的字节偏移是已知的，还能算出每段的起始毫秒，
/// 于是「拖进度条」和「读到哪句亮哪句」都变成一次查表。
///
/// 【格式】
/// - 在线语音：Edge 返回 CBR 48 kbps / 24 kHz 的 MPEG-2 Layer III。
///   帧长固定 144 字节、每帧 576 采样 = 24 ms，直接按帧拼接即可（MP3 帧本身
///   就是独立的，播放器逐帧解码）。每段开头的 Xing/Info 信息帧要跳过，
///   否则每段都会多出 24 ms 静音，且中间夹一堆元数据帧容易让部分播放器出错。
/// - 系统语音：Android `synthesizeToFile` 产出 PCM WAV。WAV 不能直接首尾相接
///   （data 长度写在头里），必须重新算头，因此按 fmt 校验后只拼 PCM 数据。
///
/// 全部是纯函数，可离线单测（见 `test/audio_concat_test.dart`）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'audio_concat_native.dart';

/// 音频容器格式
enum AudioContainer { mp3, wav }

/// 一段在整章音频里的位置
class SegmentSpan {
  const SegmentSpan({
    required this.segment,
    required this.startMs,
    required this.durationMs,
  });

  /// 对应正文里的第几句（`splitForSpeech` 之后的下标）
  final int segment;
  final int startMs;
  final int durationMs;

  int get endMs => startMs + durationMs;

  Map<String, dynamic> toJson() => {
    's': segment,
    't': startMs,
    'd': durationMs,
  };

  static SegmentSpan fromJson(Map<String, dynamic> j) => SegmentSpan(
    segment: (j['s'] as num).toInt(),
    startMs: (j['t'] as num).toInt(),
    durationMs: (j['d'] as num).toInt(),
  );
}

/// 一整章的音频文件 + 时间轴。
class ChapterAudioTrack {
  const ChapterAudioTrack({
    required this.path,
    required this.format,
    required this.sampleRate,
    required this.totalMs,
    required this.spans,
    required this.bytes,
    this.mismatched = const [],
  });

  final String path;
  final AudioContainer format;
  final int sampleRate;
  final int totalMs;
  final List<SegmentSpan> spans;

  /// 文件字节数，用于缓存淘汰与「文件是否被截断」的判断
  final int bytes;

  /// 参数不一致被跳过的段落下标（正常恒为空）
  final List<int> mismatched;

  Duration get duration => Duration(milliseconds: totalMs);

  /// 播放到 [positionMs] 时应该是第几句。二分查找，UI 每帧调用也不心疼。
  int segmentAt(int positionMs) {
    if (spans.isEmpty) return 0;
    var lo = 0;
    var hi = spans.length - 1;
    if (positionMs <= spans.first.startMs) return spans.first.segment;
    if (positionMs >= spans.last.endMs) return spans.last.segment;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (spans[mid].startMs <= positionMs) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return spans[lo].segment;
  }

  SegmentSpan? spanOf(int segment) {
    for (final s in spans) {
      if (s.segment == segment) return s;
    }
    return null;
  }

  /// 缓存清单：重启后不必重新合成整章
  Map<String, dynamic> toJson() => {
    'v': 1,
    'format': format == AudioContainer.mp3 ? 'mp3' : 'wav',
    'sampleRate': sampleRate,
    'totalMs': totalMs,
    'bytes': bytes,
    'spans': [for (final s in spans) s.toJson()],
  };

  static ChapterAudioTrack? fromJson(Map<String, dynamic> j, String path) {
    final format = switch (j['format']) {
      'mp3' => AudioContainer.mp3,
      'wav' => AudioContainer.wav,
      _ => null,
    };
    if (format == null) return null;
    final spans = <SegmentSpan>[];
    for (final raw in (j['spans'] as List? ?? const [])) {
      if (raw is Map<String, dynamic>) spans.add(SegmentSpan.fromJson(raw));
    }
    if (spans.isEmpty) return null;
    return ChapterAudioTrack(
      path: path,
      format: format,
      sampleRate: (j['sampleRate'] as num?)?.toInt() ?? 0,
      totalMs: (j['totalMs'] as num?)?.toInt() ?? 0,
      spans: spans,
      bytes: (j['bytes'] as num?)?.toInt() ?? 0,
    );
  }
}

class AudioConcatException implements Exception {
  const AudioConcatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 单帧 MP3 头信息
class Mp3Frame {
  const Mp3Frame({
    required this.offset,
    required this.length,
    required this.sampleRate,
    required this.samplesPerFrame,
    required this.mpeg1,
    required this.isMetadata,
  });

  final int offset;
  final int length;
  final int sampleRate;
  final int samplesPerFrame;
  final bool mpeg1;

  /// 这一帧是 Xing/Info/LAME 之类的信息帧，不含真正的音频
  final bool isMetadata;

  double get durationMs => samplesPerFrame * 1000.0 / sampleRate;

  // MPEG-1 Layer III
  static const _brV1 = <int>[
    0,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    160,
    192,
    224,
    256,
    320,
    0,
  ];

  // MPEG-2 / 2.5 Layer III（低采样率用这张表，不是上面那张！）
  static const _brV2 = <int>[
    0,
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    144,
    160,
    0,
  ];

  static const _srV1 = <int>[44100, 48000, 32000, 0];
  static const _srV2 = <int>[22050, 24000, 16000, 0];
  static const _srV25 = <int>[11025, 12000, 8000, 0];

  /// 从 [offset] 解析一帧；不是合法帧头时返回 null。
  static Mp3Frame? parse(Uint8List b, int offset) {
    if (offset + 4 > b.length) return null;
    if (b[offset] != 0xFF || (b[offset + 1] & 0xE0) != 0xE0) return null;
    final version = (b[offset + 1] >> 3) & 0x03; // 0=2.5 1=保留 2=2 3=1
    final layer = (b[offset + 1] >> 1) & 0x03; // 1 = Layer III
    if (version == 1 || layer != 1) return null;
    final brIndex = (b[offset + 2] >> 4) & 0x0F;
    final srIndex = (b[offset + 2] >> 2) & 0x03;
    final padding = (b[offset + 2] >> 1) & 0x01;
    final mpeg1 = version == 3;
    final sr = switch (version) {
      0 => _srV25[srIndex],
      2 => _srV2[srIndex],
      _ => _srV1[srIndex],
    };
    final brKbps = (mpeg1 ? _brV1 : _brV2)[brIndex];
    if (sr == 0 || brKbps == 0) return null;
    final br = brKbps * 1000;
    final length = (mpeg1 ? 144 : 72) * br ~/ sr + padding;
    if (length < 24 || offset + length > b.length) return null;
    final samples = mpeg1 ? 1152 : 576;
    return Mp3Frame(
      offset: offset,
      length: length,
      sampleRate: sr,
      samplesPerFrame: samples,
      mpeg1: mpeg1,
      isMetadata: _isMetadataFrame(b, offset, length),
    );
  }

  /// 帧头后的 side info 里如果出现 Xing/Info/VBRI 就是编码器信息帧。
  static bool _isMetadataFrame(Uint8List b, int offset, int length) {
    final end = offset + (length < 64 ? length : 64);
    for (var i = offset + 4; i + 4 <= end; i++) {
      final c0 = b[i], c1 = b[i + 1], c2 = b[i + 2], c3 = b[i + 3];
      // Xing / Info / VBRI / LAME
      if ((c0 == 0x58 && c1 == 0x69 && c2 == 0x6E && c3 == 0x67) ||
          (c0 == 0x49 && c1 == 0x6E && c2 == 0x66 && c3 == 0x6F) ||
          (c0 == 0x56 && c1 == 0x42 && c2 == 0x52 && c3 == 0x49) ||
          (c0 == 0x4C && c1 == 0x41 && c2 == 0x4D && c3 == 0x45)) {
        return true;
      }
    }
    return false;
  }
}

/// WAV 头信息
class WavInfo {
  const WavInfo({
    required this.formatTag,
    required this.channels,
    required this.sampleRate,
    required this.bitsPerSample,
    required this.dataOffset,
    required this.dataLength,
  });

  final int formatTag;
  final int channels;
  final int sampleRate;
  final int bitsPerSample;
  final int dataOffset;
  final int dataLength;

  int get bytesPerSecond => sampleRate * channels * (bitsPerSample ~/ 8);
  int get durationMs =>
      bytesPerSecond == 0 ? 0 : dataLength * 1000 ~/ bytesPerSecond;

  /// 同一章里必须完全一致，否则拼出来的文件会跳变
  bool sameFormat(WavInfo o) =>
      formatTag == o.formatTag &&
      channels == o.channels &&
      sampleRate == o.sampleRate &&
      bitsPerSample == o.bitsPerSample;
}

class AudioConcat {
  AudioConcat._();

  static String _ascii(Uint8List b, int offset, int len) =>
      String.fromCharCodes(b.sublist(offset, offset + len));

  /// 去掉 ID3v2 标签（在线语音目前不带，但别假设）
  static int skipId3(Uint8List b) {
    if (b.length < 10) return 0;
    if (_ascii(b, 0, 3) != 'ID3') return 0;
    final size =
        ((b[6] & 0x7F) << 21) |
        ((b[7] & 0x7F) << 14) |
        ((b[8] & 0x7F) << 7) |
        (b[9] & 0x7F);
    final footer = (b[5] & 0x10) != 0 ? 10 : 0;
    final end = 10 + size + footer;
    return end > b.length ? b.length : end;
  }

  /// 扫描一段 MP3，返回真正的音频帧（跳过信息帧与垃圾字节）。
  static List<Mp3Frame> mp3Frames(Uint8List b) {
    final out = <Mp3Frame>[];
    var i = skipId3(b);
    while (i + 4 <= b.length) {
      final f = Mp3Frame.parse(b, i);
      if (f == null) {
        i++;
        continue;
      }
      if (!f.isMetadata) out.add(f);
      i = f.offset + f.length;
    }
    return out;
  }

  /// 解析 WAV 头
  static WavInfo? parseWav(Uint8List b) {
    if (b.length < 44 || _ascii(b, 0, 4) != 'RIFF') return null;
    if (_ascii(b, 8, 4) != 'WAVE') return null;
    var i = 12;
    int? fmtTag, channels, sampleRate, bits;
    int? dataOffset, dataLength;
    while (i + 8 <= b.length) {
      final id = _ascii(b, i, 4);
      final size =
          b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24);
      final body = i + 8;
      if (size < 0 || body + size > b.length) break;
      if (id == 'fmt ') {
        if (size >= 16) {
          fmtTag = b[body] | (b[body + 1] << 8);
          channels = b[body + 2] | (b[body + 3] << 8);
          sampleRate =
              b[body + 4] |
              (b[body + 5] << 8) |
              (b[body + 6] << 16) |
              (b[body + 7] << 24);
          bits = b[body + 14] | (b[body + 15] << 8);
        }
      } else if (id == 'data') {
        dataOffset = body;
        dataLength = size;
        // data 一般就是最后一块；长度可能被写成 0/超长，兜底到文件尾
        if (dataOffset + dataLength > b.length) {
          dataLength = b.length - dataOffset;
        }
        break;
      }
      i = body + size + (size & 1);
    }
    if (fmtTag == null ||
        channels == null ||
        sampleRate == null ||
        bits == null ||
        dataOffset == null ||
        dataLength == null) {
      return null;
    }
    return WavInfo(
      formatTag: fmtTag,
      channels: channels,
      sampleRate: sampleRate,
      bitsPerSample: bits,
      dataOffset: dataOffset,
      dataLength: dataLength,
    );
  }

  /// 生成标准 44 字节 WAV 头 + PCM 数据
  static Uint8List buildWav({
    required int sampleRate,
    required int channels,
    required int bitsPerSample,
    required Uint8List pcm,
  }) {
    final byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    final blockAlign = channels * (bitsPerSample ~/ 8);
    final out = Uint8List(44 + pcm.length);
    final d = ByteData.view(out.buffer);
    out.setRange(0, 4, ascii.encode('RIFF'));
    d.setUint32(4, 36 + pcm.length, Endian.little);
    out.setRange(8, 12, ascii.encode('WAVE'));
    out.setRange(12, 16, ascii.encode('fmt '));
    d.setUint32(16, 16, Endian.little);
    d.setUint16(20, 1, Endian.little); // PCM
    d.setUint16(22, channels, Endian.little);
    d.setUint32(24, sampleRate, Endian.little);
    d.setUint32(28, byteRate, Endian.little);
    d.setUint16(32, blockAlign, Endian.little);
    d.setUint16(34, bitsPerSample, Endian.little);
    out.setRange(36, 40, ascii.encode('data'));
    d.setUint32(40, pcm.length, Endian.little);
    out.setRange(44, 44 + pcm.length, pcm);
    return out;
  }

  // ---------- 句间静音裁剪（v1.26.49） ----------
  //
  // 【为什么必须剪】每一句都是单独合成的。合成器在句首句尾都会留一段
  // 空白：WAV 是引擎自己的起播/收尾静音，MP3 是编码器按整帧对齐补的
  // padding。一句多出 100~300ms，一章 40 句就是 4~12 秒的「喘气」，
  // 听感上是每句之间都要顿一下 —— 这是合成听书最明显的机器味来源。
  //
  // 剪法是「保留一小段、其余去掉」：句首留 24ms（一个字都不吃掉，但也不
  // 空等），句尾留 72ms（句子之间的自然停顿要留着，剪光就变成连读）。
  // 两侧都不许剪超过 40% —— 省略号、破折号那种长停顿是真的停顿，整段
  // 吃光会让这一句凭空消失。

  /// WAV 的 PCM 静音判定阈值：16 位采样下绝对幅度不超过 200（约 -44 dBFS）。
  /// 更高会把气声当成静音，更低则剪不动引擎垫的那点底噪。
  static const int _silenceAmp16 = 200;

  /// 一帧 PCM（所有声道）是否都是静音。
  static bool _silentFrame(
    Uint8List b,
    int at,
    int channels,
    int bytesPerSample,
  ) {
    for (var c = 0; c < channels; c++) {
      final o = at + c * bytesPerSample;
      if (bytesPerSample == 2) {
        var v = b[o] | (b[o + 1] << 8);
        if (v >= 0x8000) v -= 0x10000;
        if (v.abs() > _silenceAmp16) return false;
      } else if (bytesPerSample == 1) {
        // 8 位 PCM 是无符号，中点是 128
        if ((b[o] - 128).abs() * 256 > _silenceAmp16) return false;
      } else if (bytesPerSample == 3) {
        var v = b[o] | (b[o + 1] << 8) | (b[o + 2] << 16);
        if (v >= 0x800000) v -= 0x1000000;
        if (v.abs() >> 8 > _silenceAmp16) return false;
      } else if (bytesPerSample >= 4) {
        final d = ByteData.view(b.buffer, b.offsetInBytes + o, 4);
        final v = d.getInt32(0, Endian.little);
        if (v.abs() >> 16 > _silenceAmp16) return false;
      }
    }
    return true;
  }

  /// 算出 WAV 里真正该保留的 PCM 区间，返回 (起始字节, 字节数)，坐标相对
  /// `data` 块起点。判不出来（全静音 / 头损坏）时原样返回整段。
  static (int, int) trimWavSilence(
    Uint8List b,
    WavInfo info, {
    int keepLeadMs = 24,
    int keepTailMs = 72,
  }) {
    final bytesPerSample = info.bitsPerSample ~/ 8;
    final align = info.channels * bytesPerSample;
    if (bytesPerSample <= 0 || align <= 0 || info.sampleRate <= 0) {
      return (0, info.dataLength);
    }
    final frames = info.dataLength ~/ align;
    if (frames <= 2) return (0, info.dataLength);

    final base = info.dataOffset;
    var first = -1;
    var last = -1;
    for (var i = 0; i < frames; i++) {
      if (!_silentFrame(b, base + i * align, info.channels, bytesPerSample)) {
        if (first < 0) first = i;
        last = i;
      }
    }
    // 整段静音：这一句大概率是纯标点，剪成 0 字节会让时间轴断档，
    // 保留原样（播放时是一小段安静，好过错位）。
    if (first < 0) return (0, info.dataLength);

    final leadFrames = info.sampleRate * keepLeadMs ~/ 1000;
    final tailFrames = info.sampleRate * keepTailMs ~/ 1000;
    var start = first - leadFrames;
    var end = last + 1 + tailFrames;
    // 两侧都不许吃掉超过 40%：长停顿是真的停顿
    final cap = frames * 4 ~/ 10;
    if (start > cap) start = cap;
    if (end < frames - cap) end = frames - cap;
    if (start < 0) start = 0;
    if (end > frames) end = frames;
    if (end <= start) return (0, info.dataLength);
    return (start * align, (end - start) * align);
  }

  /// MP3 帧体里零字节占比超过这个值就当作静音帧。
  ///
  /// MP3 是熵编码，静音帧的残差几乎全 0，帧体被 0x00 填满；有语音的帧
  /// 字节分布很散。阈值取得很紧（0.92）—— 合成语音电平稳定，真正的静音
  /// 帧是「几乎是零」，取松了会剪掉弱起音。
  static const double _mp3SilentZeroRatio = 0.92;

  /// 单帧是否静音。只用于拼接时剪句首句尾，不参与任何解码判断。
  static bool isSilentMp3Frame(Uint8List b, Mp3Frame f) {
    final start = f.offset + 4; // 跳过帧头
    final end = f.offset + f.length;
    if (end - start < 16) return false;
    var zeros = 0;
    for (var i = start; i < end; i++) {
      if (b[i] == 0) zeros++;
    }
    return zeros / (end - start) >= _mp3SilentZeroRatio;
  }

  /// 算出 MP3 段落该保留的帧区间 [start, end)。判不出来时返回全区间。
  ///
  /// 只有「边界上连续两帧以上都是静音」才动手：单帧模棱两可说明它可能
  /// 是弱起音，剪掉就是吃字。
  static (int, int) trimMp3Silence(
    Uint8List b,
    List<Mp3Frame> frames, {
    int keepLead = 1,
    int keepTail = 3,
  }) {
    if (frames.length < 6) return (0, frames.length);
    final silent = [for (final f in frames) isSilentMp3Frame(b, f)];

    var lead = 0;
    while (lead < frames.length && silent[lead]) {
      lead++;
    }
    var tail = frames.length - 1;
    while (tail >= 0 && silent[tail]) {
      tail--;
    }
    if (lead >= frames.length || tail < 0) return (0, frames.length);

    final leadRun = lead; // 开头连续静音帧数
    final tailRun = frames.length - 1 - tail;
    var start = leadRun >= 2 ? lead - keepLead : 0;
    var end = tailRun >= 2 ? tail + 1 + keepTail : frames.length;
    final cap = frames.length * 4 ~/ 10;
    if (start > cap) start = cap;
    if (end < frames.length - cap) end = frames.length - cap;
    if (start < 0) start = 0;
    if (end > frames.length) end = frames.length;
    if (end <= start) return (0, frames.length);
    return (start, end);
  }

  /// 读取一段音频的时长（毫秒），不做拼接，用于校验/调试。
  static int durationMsOf(Uint8List b) {
    final wav = parseWav(b);
    if (wav != null) return wav.durationMs;
    final frames = mp3Frames(b);
    if (frames.isEmpty) return 0;
    var ms = 0.0;
    for (final f in frames) {
      ms += f.durationMs;
    }
    return ms.round();
  }
}

/// 一章的音频拼装结果
class ChapterAudioBuild {
  const ChapterAudioBuild(this.track, this.segmentCount);

  final ChapterAudioTrack track;

  /// 真正参与拼接的段数（空段会被跳过）
  final int segmentCount;

  /// 因为音频参数与首段不一致而被跳过的段落下标（换音色后理论值一致，
  /// 留这个列表是为了「万一真的不一致」时能查清是哪几句没进来）。
  List<int> get mismatched => track.mismatched;
}

/// 把多段音频拼成一个文件。
///
/// [parts] 每项是 (段落下标, 文件)。段落下标可以跳号：正文里空行/纯标点会被
/// 跳过，但阅读页的高亮仍然按原下标走。
class ChapterAudioBuilder {
  ChapterAudioBuilder._();

  static Future<ChapterAudioBuild> build({
    required List<({int segment, File file})> parts,
    required File output,
  }) async {
    if (parts.isEmpty) {
      throw const AudioConcatException('这一章没有可朗读的内容');
    }

    // 先看第一段是什么格式，整章必须同源同参数
    final first = await parts.first.file.readAsBytes();
    final isWav = AudioConcat.parseWav(first) != null;
    if (!isWav && AudioConcat.mp3Frames(first).isEmpty) {
      throw const AudioConcatException('语音合成返回的不是可播放的音频');
    }

    // 先把各段字节读出（原生与回落共用，避免回落时二次读盘）
    final partBytes = <Uint8List>[first];
    for (var i = 1; i < parts.length; i++) {
      final p = parts[i];
      if (identical(p.file, parts.first.file)) {
        partBytes.add(first);
      } else {
        partBytes.add(await p.file.readAsBytes());
      }
    }

    // 原生拼接优先；失败（损坏/格式不一致/缺符号）返回 null 走原 Dart 实现抛错或回落
    final nativeParts = [
      for (var i = 0; i < parts.length; i++)
        (segment: parts[i].segment, bytes: partBytes[i]),
    ];
    final native = isWav
        ? nativeConcatWav(nativeParts)
        : nativeConcatMp3(nativeParts);
    if (native != null) {
      await output.writeAsBytes(native.audio, flush: false);
      final nativeSpans = [
        for (final s in native.spans)
          SegmentSpan(
            segment: s.segment,
            startMs: s.startMs,
            durationMs: s.durationMs,
          ),
      ];
      return ChapterAudioBuild(
        ChapterAudioTrack(
          path: output.path,
          format: isWav ? AudioContainer.wav : AudioContainer.mp3,
          sampleRate: native.sampleRate,
          totalMs: native.totalMs,
          spans: nativeSpans,
          bytes: await output.length(),
          mismatched: native.mismatched,
        ),
        nativeSpans.length,
      );
    }

    final spans = <SegmentSpan>[];
    final out = BytesBuilder(copy: false);
    final mismatched = <int>[];
    var cursorMs = 0;

    if (isWav) {
      final ref = AudioConcat.parseWav(first)!;
      final pcm = BytesBuilder(copy: false);
      for (var idx = 0; idx < parts.length; idx++) {
        final p = parts[idx];
        final bytes = partBytes[idx];
        final info = AudioConcat.parseWav(bytes);
        if (info == null) {
          throw const AudioConcatException('系统语音返回了损坏的 WAV 文件');
        }
        if (!info.sameFormat(ref)) {
          throw const AudioConcatException(
            '这一章的语音参数发生了变化（采样率/声道不同），请换一个音色或重新合成。',
          );
        }
        // 剪掉引擎垫的句首/句尾静音，只留够听的余量（见 trimWavSilence）。
        final cut = AudioConcat.trimWavSilence(bytes, info);
        final ms = info.bytesPerSecond <= 0
            ? 0
            : cut.$2 * 1000 ~/ info.bytesPerSecond;
        spans.add(
          SegmentSpan(segment: p.segment, startMs: cursorMs, durationMs: ms),
        );
        cursorMs += ms;
        pcm.add(
          Uint8List.sublistView(
            bytes,
            info.dataOffset + cut.$1,
            info.dataOffset + cut.$1 + cut.$2,
          ),
        );
      }
      out.add(
        AudioConcat.buildWav(
          sampleRate: ref.sampleRate,
          channels: ref.channels,
          bitsPerSample: ref.bitsPerSample,
          pcm: pcm.takeBytes(),
        ),
      );
      await output.writeAsBytes(out.takeBytes(), flush: false);
      return ChapterAudioBuild(
        ChapterAudioTrack(
          path: output.path,
          format: AudioContainer.wav,
          sampleRate: ref.sampleRate,
          totalMs: cursorMs,
          spans: spans,
          bytes: await output.length(),
          mismatched: mismatched,
        ),
        spans.length,
      );
    }

    final frames0 = AudioConcat.mp3Frames(first);
    final sampleRate = frames0.first.sampleRate;
    final mpeg1 = frames0.first.mpeg1;
    // 用累计浮点算时间轴：每段单独四舍五入会让误差越滚越大，
    // 到第 30 段时高亮可能已经偏了一整个句子。
    var accMs = 0.0;
    for (var idx = 0; idx < parts.length; idx++) {
      final p = parts[idx];
      final bytes = partBytes[idx];
      final frames = AudioConcat.mp3Frames(bytes);
      if (frames.isEmpty) {
        throw const AudioConcatException('在线语音返回了空的音频数据');
      }
      // 【为什么不抛异常了】
      // 语言自适应后同一章里可能同时出现中文音色与英文音色的音频。
      // 实测 Edge 所有音色都是 24kHz / MPEG-2，参数一致；但万一某个音色
      // 换了参数，抛异常会让**整章**一个字都听不到。这里改成跳过这一句，
      // 其余照常播 —— 少一句远好过整章报废。
      if (frames.first.sampleRate != sampleRate ||
          frames.first.mpeg1 != mpeg1) {
        mismatched.add(p.segment);
        continue;
      }
      final startMs = accMs.round();
      // 只拼保留区间：编码器在每段首尾补的整帧静音会一句一句累加成
      // 「每句前都要等一下」，这是合成听书最明显的机器味（见 trimMp3Silence）。
      final cut = AudioConcat.trimMp3Silence(bytes, frames);
      for (var k = cut.$1; k < cut.$2; k++) {
        final f = frames[k];
        out.add(Uint8List.sublistView(bytes, f.offset, f.offset + f.length));
        accMs += f.durationMs;
      }
      spans.add(
        SegmentSpan(
          segment: p.segment,
          startMs: startMs,
          durationMs: accMs.round() - startMs,
        ),
      );
    }
    final totalMs = accMs.round();
    await output.writeAsBytes(out.takeBytes(), flush: false);
    return ChapterAudioBuild(
      ChapterAudioTrack(
        path: output.path,
        format: AudioContainer.mp3,
        sampleRate: sampleRate,
        totalMs: totalMs,
        spans: spans,
        bytes: await output.length(),
        mismatched: mismatched,
      ),
      spans.length,
    );
  }
}
