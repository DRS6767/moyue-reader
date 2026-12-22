/// 章节音频的「块」仓库：把一章切成若干块，每块是一个独立的音频文件。
///
/// 【为什么是块而不是整章一个文件】
/// 整章一个文件必须等全部合成完才能播。分块之后首块合成完就能出声，
/// 后面的块在后台继续合成——这就是「边合成边听」。
/// 块内的时间轴（哪一句从第几毫秒开始）随文件一起落盘，
/// 所以第二次打开这一块不用重新合成，连时间轴都不用重算。
///
/// 【缓存三级】
///   `seg_*`  一句话一个文件（跨章复用，下载/续传都靠它）
///   `chk_*`  一块一个文件（播放用，含时间轴清单）
///   `chap_*` 整章合并文件（只在导出/分享时生成）
///   `tts_*`  「文字转语音」导出 / 试听的文件
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import '../core/atomic_io.dart';
import 'audio_concat.dart';
import 'chapter_plan.dart';
import 'inflight_coalescer.dart';
import 'synthesizer.dart';

/// 一个已合成就绪的块
class AudioChunk {
  const AudioChunk({
    required this.start,
    required this.end,
    required this.path,
    required this.format,
    required this.durationMs,
    required this.bytes,
    required this.spans,
  });

  /// 起始段落下标（含）
  final int start;

  /// 结束段落下标（不含）
  final int end;
  final String path;
  final AudioContainer format;

  /// 本块时长（毫秒）
  final int durationMs;
  final int bytes;

  /// 每段在本块内的位置；[SegmentSpan.segment] 是整章里的绝对下标
  final List<SegmentSpan> spans;

  SegmentSpan? spanOf(int segment) {
    for (final s in spans) {
      if (s.segment == segment) return s;
    }
    return null;
  }

  /// 段落在本块内的起始毫秒（找不到就用下一段的起点，再找不到就从头）
  int localStartOf(int segment) {
    final exact = spanOf(segment);
    if (exact != null) return exact.startMs;
    var best = 0;
    for (final s in spans) {
      if (s.segment <= segment) {
        best = s.startMs + s.durationMs;
      }
    }
    return best;
  }

  /// 本块内 [ms] 对应第几句（绝对下标）
  int segmentAtLocal(int ms) {
    if (spans.isEmpty) return start;
    if (ms <= spans.first.startMs) return spans.first.segment;
    var best = spans.first.segment;
    for (final s in spans) {
      if (s.startMs <= ms) {
        best = s.segment;
      } else {
        break;
      }
    }
    return best;
  }

  Map<String, dynamic> toJson() => {
    'v': 1,
    'start': start,
    'end': end,
    'format': format == AudioContainer.mp3 ? 'mp3' : 'wav',
    'totalMs': durationMs,
    'bytes': bytes,
    'spans': [for (final s in spans) s.toJson()],
  };

  static AudioChunk? fromJson(Map<String, dynamic> j, String path) {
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
    final start = (j['start'] as num?)?.toInt() ?? 0;
    final end = (j['end'] as num?)?.toInt() ?? 0;
    if (end <= start) return null; // 坏清单：end<=start 会导致链式推进死循环
    return AudioChunk(
      start: start,
      end: end,
      path: path,
      format: format,
      durationMs: (j['totalMs'] as num?)?.toInt() ?? 0,
      bytes: (j['bytes'] as num?)?.toInt() ?? 0,
      spans: spans,
    );
  }
}

class ChunkStore {
  ChunkStore(this.dir, this.synth);

  final Directory dir;
  final SegmentSynthesizer synth;

  String _key(SpeechPlan plan, int start, int end) {
    final h = StringBuffer()
      ..write(synth.isEdge ? 'edge' : 'system')
      ..write('|')
      ..write(synth.isEdge ? synth.edgeVoice : synth.systemVoice)
      ..write('|')
      ..write(synth.pitch.toStringAsFixed(2))
      ..write('|');
    // 多角色模式下，块的键要带上**这一块里每一段的角色音色**。
    //
    // 【为什么必须带】
    // 换音色后听到的还是旧声音，是这条链路最容易出的 bug：音频文件里已经
    // 烘进了声音，键里不带音色就会命中旧的那一份。
    // 【为什么只在有分派时才加】
    // 没开多角色的书 `voiceBySegment` 恒为空 → 这里一个字节都不加，
    // 旧缓存键完全不变，升级后不会把已缓存音频全作废。
    final vs = synth.voiceBySegment;
    if (vs.isNotEmpty) {
      for (var i = start; i < end; i++) {
        final v = vs[i];
        if (v != null && v.isNotEmpty) {
          h.write('\u0003');
          h.write(v);
        }
        h.write('\u0002');
      }
    }
    for (var i = start; i < end; i++) {
      h.write(plan.segments[i]);
      h.write('\u0002');
    }
    return _sha1(h.toString());
  }

  static String _sha1(String raw) =>
      crypto.sha1.convert(utf8.encode(raw)).toString().substring(0, 24);

  File chunkFile(String key) => File('${dir.path}/chk_$key.${synth.extension}');

  File manifestFile(String key) => File('${dir.path}/chk_$key.json');

  /// 合成请求的优先级：数字越小越先跑。
  ///
  /// 用户拖动进度条 / 长按某段时要马上出声，这条请求必须能**插队**到
  /// 后台「补后面的块」和「预合成下一章」前面；否则跳着听时会卡在
  /// 一个正在合成的旧块上，等好几秒才轮到他要的那一块。
  static const int priorityNow = 0;
  static const int priorityAhead = 10;
  static const int priorityIdle = 20;

  static bool _locked = false;
  static final List<({int priority, Completer<void> gate})> _waiters = [];

  /// 抢占代号：每次来了 [priorityNow] 请求就 +1。
  ///
  /// 正在跑的合成（后台补块 / 离线缓存）看到代号变了就立刻收手——
  /// 用户点了「从本段听」，不能傻等一整块旧的合成完才轮到他。
  /// 120ms 内（synthesizer 的轮询粒度）锁就让出来了。
  static int _preempt = 0;

  /// 锁里正在跑的请求的优先级（-1 = 空）。
  ///
  /// 用来避免「两个前台请求互相打断」：章末自动衔接时，`loadChapter` 的
  /// 首块请求和用户刚点的那一句的请求都可能带 [priorityNow]，
  /// 谁后到就把先到的打断，先到的会拿到 null → 报「合成失败」。
  /// 只有**低优先级**在跑时才抢占。
  static int _runningPriority = -1;

  static Future<void> _acquire(int priority) {
    if (!_locked) {
      _locked = true;
      return Future<void>.value();
    }
    final c = Completer<void>();
    _waiters.add((priority: priority, gate: c));
    // 稳定排序：同优先级按到达顺序
    _waiters.sort((a, b) => a.priority.compareTo(b.priority));
    return c.future;
  }

  static void _release() {
    if (_waiters.isEmpty) {
      _locked = false;
      return;
    }
    // 锁直接移交，_locked 保持 true
    final next = _waiters.removeAt(0);
    if (!next.gate.isCompleted) next.gate.complete();
  }

  /// 串行执行，且**按优先级排队**。
  ///
  /// 播放时的后台补齐和「离线缓存」可能同时想要同一块：两个任务各自合成、
  /// 同时写同一个文件，读到的就是半截数据。串行化之后后一个直接吃前一个的结果。
  Future<T> _serialized<T>(
    Future<T> Function() body, {
    int priority = priorityAhead,
  }) async {
    await _acquire(priority);
    _runningPriority = priority;
    try {
      return await body();
    } finally {
      _runningPriority = -1;
      _release();
    }
  }

  /// 同一块的并发合成请求合并器（single-flight）。
  ///
  /// 后台补块正在合成的那一块，前台块切换直接搭车等结果——
  /// 以前是「抢占打断 + 自己重新合成一遍」，播放停在那里等两遍合成的
  /// 时间，听感就是「播几段就卡一下」。
  static final _coalescer = InflightCoalescer<String, AudioChunk?>();

  /// 取一块：命中清单就直接用，否则合成并落盘。
  ///
  /// [allowBuild] 为 false 时只查缓存，不联网（用于「这一块有没有下载好」的判断）。
  /// [priority] 见 [priorityNow] / [priorityAhead] / [priorityIdle]。
  Future<AudioChunk?> chunkFor(
    SpeechPlan plan,
    int start, {
    int? end,
    bool allowBuild = true,
    int priority = priorityAhead,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final stop = end ?? plan.endFor(start);
    if (stop <= start) return null;
    final key = _key(plan, start, stop);

    // 同一块正在合成（后台补块 / 离线缓存 / 另一个前台请求）：
    // 搭它的车，绝不打断。打断 = 同一块合成两遍 + 播放停顿。
    if (allowBuild && _coalescer.contains(key)) {
      final shared = await _coalescer.join(
        key,
        ifCancelled: null,
        cancelled: cancelled,
      );
      if (shared != null) return shared;
      if (cancelled?.call() ?? false) return null;
      // 搭的车是后台任务、又被别的请求抢占/外部取消时，共享 Future
      // 会以 null 收尾。此时不能把 null 当成“这块没内容”直接丢给前台，
      // 应当落下去自己发起一次请求（下面会按前台优先级重新排队）。
    }

    // 前台请求：先叫停所有正在跑的低优先级合成，再排队。
    // 注意必须「先加代号再取快照」，否则会把自己也当成被抢占的那个。
    // 只有**低优先级**（后台补块 / 离线缓存）在跑时才抢占：
    // 两个前台请求互相打断只会让两边都拿到 null；
    // 同一块在跑的情形已被上面的合并挡住，这里抢的一定是别的块。
    if (allowBuild && priority <= priorityNow && _runningPriority > priority) {
      _preempt++;
    }
    final myPreempt = _preempt;
    bool aborted() => (cancelled?.call() ?? false) || myPreempt != _preempt;
    Future<AudioChunk?> body() => _serialized(
      () => _chunkFor(
        plan,
        start,
        end: end,
        allowBuild: allowBuild,
        onProgress: onProgress,
        cancelled: aborted,
      ),
      priority: priority,
    );
    if (!allowBuild) return body();
    return _coalescer.run(key, body);
  }

  Future<AudioChunk?> _chunkFor(
    SpeechPlan plan,
    int start, {
    int? end,
    bool allowBuild = true,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final stop = end ?? plan.endFor(start);
    if (stop <= start) return null;
    final key = _key(plan, start, stop);
    final file = chunkFile(key);
    final mf = manifestFile(key);

    if (await file.exists() && await mf.exists()) {
      try {
        final j = jsonDecode(await mf.readAsString());
        if (j is Map<String, dynamic>) {
          final chunk = AudioChunk.fromJson(j, file.path);
          if (chunk != null && await file.length() == chunk.bytes) {
            onProgress?.call(stop - start, stop - start);
            return chunk;
          }
        }
      } catch (_) {
        // 清单损坏就当没缓存
      }
    }
    if (!allowBuild) return null;
    if (cancelled?.call() ?? false) return null;

    final parts = await synth.synthesizeRange(
      plan.segments,
      start,
      stop,
      dir,
      onProgress: onProgress,
      cancelled: cancelled,
    );
    if (parts.isEmpty) return null;
    if (cancelled?.call() ?? false) return null;

    final build = await ChapterAudioBuilder.build(parts: parts, output: file);
    final chunk = AudioChunk(
      start: start,
      end: stop,
      path: file.path,
      format: build.track.format,
      durationMs: build.track.totalMs,
      bytes: build.track.bytes,
      spans: build.track.spans,
    );
    try {
      await atomicWriteString(mf, jsonEncode(chunk.toJson()));
    } catch (_) {}
    return chunk;
  }

  /// 把整章合成并合并成一个文件（导出/分享/离线下载用）。
  ///
  /// 已经合成过的块直接复用，不会重复联网。
  Future<({File file, int totalMs, int skipped})> exportChapter(
    SpeechPlan plan,
    File output, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final parts = <({int segment, File file})>[];
    var chunkStart = 0;
    while (chunkStart < plan.count) {
      if (cancelled?.call() ?? false) throw StateError('已取消');
      final chunk = await chunkFor(
        plan,
        chunkStart,
        priority: priorityIdle,
        onProgress: onProgress,
        cancelled: cancelled,
      );
      if (chunk != null) {
        parts.add((segment: chunk.start, file: File(chunk.path)));
      }
      final next = plan.nextChunkStart(chunkStart);
      if (next == null) break;
      chunkStart = next;
    }
    if (parts.isEmpty) {
      throw const AudioConcatException('这一章没有可朗读的内容');
    }
    final build = await ChapterAudioBuilder.build(parts: parts, output: output);
    return (
      file: output,
      totalMs: build.track.totalMs,
      skipped: synth.skipped.length,
    );
  }

  /// 缓存自动清理：2 天过期删除 + 500MB 上限（LRU 裁到 75%）。
  ///
  /// 每次装载新章时调用一次（节流），保证缓存不会无限膨胀。
  /// 全程异步 IO，不阻塞 UI 线程。
  Future<void> trim({int maxBytes = 500 * 1024 * 1024}) async {
    try {
      final now = DateTime.now();
      const ttl = Duration(days: 2);
      final files = <File>[];
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        // tts_ 是「文字转语音」导出/试听的产物（generateSpeechFile 按时间戳命名），
        // 以前没算进清理范围，用一次就永久留一个文件。一并纳入 2 天 TTL / LRU。
        if (name.startsWith('chk_') ||
            name.startsWith('seg_') ||
            name.startsWith('chap_') ||
            name.startsWith('tts_')) {
          files.add(e);
        }
      }
      // 1. 先删过期文件（超过 2 天）
      final remaining = <({File f, int size, DateTime modified})>[];
      var total = 0;
      for (final f in files) {
        try {
          final stat = await f.stat();
          if (now.difference(stat.modified) > ttl) {
            await f.delete();
            continue;
          }
          total += stat.size;
          remaining.add((f: f, size: stat.size, modified: stat.modified));
        } catch (_) {}
      }
      // 2. 超出上限按最久未使用删到 75%
      if (total <= maxBytes) return;
      remaining.sort((a, b) => a.modified.compareTo(b.modified));
      final target = (maxBytes * 0.75).round();
      for (final r in remaining) {
        if (total <= target) break;
        try {
          total -= r.size;
          await r.f.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 听完一章后清理该章的音频缓存（「听过的自动清理」）。
  ///
  /// **只删块文件与清单，不删 `seg_*`**：段落文件是跨章复用的（同一句话
  /// 在别的章里出现时能直接命中），按文本删会把「下一章刚合成好的那一句」
  /// 一起删掉——章末自动衔接时正好撞上，表现就是「这一章合成失败，
  /// 手动翻过去再读又好了」。段落文件交给 [trim] 的 2 天 TTL / 500MB LRU。
  Future<void> purgeListened(SpeechPlan plan) async {
    // 块文件：遍历所有可能的块起点（常规网格 + 跳转块），计算各自的 key
    final keys = <String>{};
    for (var i = 0; i < plan.count; i++) {
      final end = plan.endFor(i);
      if (end <= i) continue;
      keys.add(_key(plan, i, end));
    }
    for (final key in keys) {
      try {
        await chunkFile(key).delete();
      } catch (_) {}
      try {
        await manifestFile(key).delete();
      } catch (_) {}
    }
  }
}
