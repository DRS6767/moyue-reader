/// 一章朗读的「计划时间轴」与「分块策略」。
///
/// 【为什么需要计划】
/// 边合成边听必须回答两个问题：
///   1. 还没合成的那一段，进度条上应该占多长？
///   2. 用户把进度条拖到 70% 时，落在第几句？
/// 这两个问题都要求「在音频还没合成出来之前，就知道每一句大概多长」。
/// 于是这里用字数估一个时长，等真实音频合成出来后逐段替换成真实值。
///
/// 【为什么分块】
/// 整章合成完再播，长章节要等十几秒到几十秒。分块后**首块只有 2 段**，
/// 合成完立刻开播，后面的块在后台继续合成，于是「点开就出声」。
/// 块与块之间是同一个播放器换文件，不会出现两个声音同时响。
///
/// 全部是纯函数，可离线单测（见 `test/chapter_plan_test.dart`）。
library;

import 'audio_concat.dart';

class SpeechPlan {
  SpeechPlan(
    List<String> segments, {
    int msPerChar = 200,
    int minSegmentMs = 280,
  }) : segments = List<String>.unmodifiable(segments),
       // ignore: prefer_initializing_formals
       _msPerChar = msPerChar,
       // ignore: prefer_initializing_formals
       _minSegmentMs = minSegmentMs {
    _durations = [for (final s in this.segments) _estimate(s)];
    _totalMs = _durations.fold(0, (sum, ms) => sum + ms);
  }

  /// 与 `splitForSpeech()` 的输出一一对应（下标就是「第几句」）
  final List<String> segments;

  final int _msPerChar;
  final int _minSegmentMs;

  /// 每段的计划/真实时长（毫秒）
  late final List<int> _durations;

  /// 每段在整章里的起点（毫秒），长度 = count
  late final List<int> _starts = List<int>.filled(
    segments.length,
    0,
    growable: false,
  );

  /// 已换成真实时长的段数
  int _realCount = 0;

  int get count => segments.length;
  int get totalMs => _totalMs;
  late int _totalMs;

  /// 有多少段还是估算值（面板可以显示「预计」）
  bool get hasEstimate => _realCount < count;
  int get realCount => _realCount;

  /// 时长或真实状态每真的变一次就加一（性能卡 B3）。
  ///
  /// 缓冲统计据此判断缓存是否还有效：播放位置变化不影响它，不必重算。
  int get revision => _revision;
  int _revision = 0;

  int _estimate(String raw) {
    final chars = raw.trim().runes.length;
    if (chars == 0) return _minSegmentMs;
    final ms = chars * _msPerChar;
    return ms < _minSegmentMs ? _minSegmentMs : ms;
  }

  // 第 i 段的时长变化只影响它之后的起点。按需补齐前缀和，
  // 顺序播放时每段只算一次，回跳或重试则从最早的改动处重算。
  int _validThrough = 0;

  int startOf(int segment) {
    if (count == 0) return 0;
    final i = segment.clamp(0, count - 1);
    while (_validThrough < i) {
      final k = _validThrough++;
      _starts[k + 1] = _starts[k] + _durations[k];
    }
    return _starts[i];
  }

  int durationOf(int segment) {
    if (count == 0) return 0;
    return _durations[segment.clamp(0, count - 1)];
  }

  /// 播放到 [ms] 时应该是第几句（二分查找）
  int segmentAt(int ms) {
    if (count == 0) return 0;
    if (ms <= 0) return 0;
    if (ms >= _totalMs) return count - 1;
    var lo = 0;
    var hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (startOf(mid) <= ms) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// 合成出真实音频后用真实时长替换估计值。
  ///
  /// 只改这一段的时长，其它段的估算保持不变：它们会随着合成推进逐段被替换，
  /// 时间轴整体只会有小幅修正，不会出现「进度条突然跳一大截」。
  void applyReal(int segment, int durationMs) {
    if (segment < 0 || segment >= count) return;
    if (durationMs <= 0) return;
    if (_durations[segment] == durationMs) {
      // 时长没变也可能是第一次拿到真实音频：把状态从估算改成真实。
      // 以前这里直接 return，估值恰好猜中的段永远显示「预计」。
      if (_isReal[segment]) return;
      _isReal[segment] = true;
      _realCount++;
      _revision++;
      return;
    }
    _setDuration(segment, durationMs);
  }

  void _setDuration(int segment, int durationMs) {
    _totalMs += durationMs - _durations[segment];
    if (_validThrough > segment) _validThrough = segment;
    if (!_isReal[segment]) _realCount++;
    _durations[segment] = durationMs;
    _isReal[segment] = true;
    _revision++;
  }

  late final List<bool> _isReal = List<bool>.filled(
    segments.length,
    false,
    growable: false,
  );

  bool isReal(int segment) =>
      segment >= 0 && segment < count && _isReal[segment];

  /// 这一段彻底合成不出来（重试用尽）：把它的时长记成 0。
  ///
  /// 不这么做的话，进度条上会永久留一段「永远不会读」的空白，
  /// 而且拖动到那里会反复触发重试。
  void markMissing(int segment) {
    if (segment < 0 || segment >= count) return;
    if (_isReal[segment]) return;
    _setDuration(segment, 0);
  }

  /// 转成时间轴（和 `audio_concat` 里播放用的结构一致）
  List<SegmentSpan> toSpans() => [
    for (var i = 0; i < count; i++)
      SegmentSpan(segment: i, startMs: startOf(i), durationMs: _durations[i]),
  ];

  /// 本章实际字数，用来给下一章校准 `msPerChar`
  int get charCount {
    var n = 0;
    for (final s in segments) {
      n += s.trim().runes.length;
    }
    return n;
  }

  /// 用真实的「总毫秒 / 总字数」推算下一章每字多少毫秒。
  ///
  /// 章节之间语速基本一致，用上一章的真实值当下一章的初值，
  /// 进度条一开始就更接近真实长度。
  int calibratedMsPerChar() {
    var realMs = 0;
    var realChars = 0;
    for (var i = 0; i < count; i++) {
      if (!_isReal[i]) continue;
      // markMissing 把合成失败的段标成真实但时长为 0：它不贡献毫秒，
      // 若仍把它的字数计入分母，会把每字毫秒数稀释偏低，污染下一章语速校准。
      if (_durations[i] <= 0) continue;
      realMs += _durations[i];
      realChars += segments[i].trim().runes.length;
    }
    if (realChars < 40) return _msPerChar;
    final v = (realMs / realChars).round();
    return v.clamp(120, 400);
  }

  // ------------------------------------------------------------------ //
  // 分块策略
  // ------------------------------------------------------------------ //

  /// 首块只放 2 段：合成它大约 1~2 秒，用户点开就能听到声音。
  static const int firstChunk = 2;

  /// 之后每块 8 段（1 倍速下约 32 秒音频）。块越大越省切换（每次换文件
  /// 都有 100~200ms 的装载空档），但「跳到这一块」要等的时间也越长。
  /// 8 段是「切换空档可忽略」与「跳转等待可接受」的平衡点；
  /// 以前 6 段时高倍速下每 8~12 秒就切一次文件，「播几段卡一下」很可闻。
  static const int chunkSize = 8;

  /// 跳转块：用户拖到/长按中间某一段时，先只合成 2 段让他立刻听到，
  /// 剩下的等播到那儿之前再补。没有这个，跳一次要等一整块（以前是 10 段）。
  static const int jumpChunk = 2;

  /// [segment] 是否正好是某个「常规块」的起点
  bool isChunkStart(int segment) =>
      segment == 0 ||
      (segment >= firstChunk && (segment - firstChunk) % chunkSize == 0);

  /// 包含 [segment] 的块，其起始段落下标（仅用于对齐缓存，不含跳转块）
  int chunkStartOf(int segment) {
    final seg = segment.clamp(0, count == 0 ? 0 : count - 1);
    if (seg < firstChunk) return 0;
    return firstChunk + ((seg - firstChunk) ~/ chunkSize) * chunkSize;
  }

  /// 从 [start] 开始的块，其结束（不含）。[start] 必须是常规块起点。
  int chunkEndOf(int start) {
    if (start <= 0) {
      return count < firstChunk ? count : firstChunk;
    }
    final end = start + chunkSize;
    return end > count ? count : end;
  }

  /// 从**任意** [start] 开始切块的结束位置。
  ///
  /// - 常规块起点：整块；
  /// - 中间的临时起点（跳转）：只切 [jumpChunk] 段，且不越过所在常规块，
  ///   于是播完这一小块就自然回到常规网格上，不会重复播已听过的内容。
  int endFor(int start) {
    if (count == 0) return 0;
    final s = start.clamp(0, count - 1);
    if (isChunkStart(s)) return chunkEndOf(s);
    final gridEnd = chunkEndOf(chunkStartOf(s));
    final e = s + jumpChunk;
    return e < gridEnd ? e : gridEnd;
  }

  /// 从 [start] 开始的下一个块的起始段落下标；没有下一块时返回 null
  int? nextChunkStart(int start) {
    if (count == 0) return null;
    if (start <= 0) return count <= firstChunk ? null : firstChunk;
    final next = start + chunkSize;
    return next >= count ? null : next;
  }
}
