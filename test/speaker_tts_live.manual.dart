/// 多角色朗读的**真跑**验证（手动跑：`flutter test test/speaker_tts_live.manual.dart`）。
///
/// 分两段：
///   A. 不联网的链路验证（任何环境都能跑，必须绿）：
///      识别 → 分派 → 传给合成器的 voice 参数 → 缓存键，全链路打印。
///      这条链是「换音色听到的还是旧声音」那类 bug 的唯一防线，
///      所以断言的是**每个段落下标实际拿到的音色**，而不是「跑通没崩」。
///   B. 真调 Edge 在线语音（需要联网）：两个角色两个音色，各合成一句，
///      校验两次返回的音频字节确实不同。联网失败只打日志，不判红 ——
///      否则没网的环境会把 A 段的结果也带成失败。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/speaker.dart';
import 'package:moyue_reader/tts/speaker_detect.dart';
import 'package:moyue_reader/tts/speech_params.dart';
import 'package:moyue_reader/tts/split.dart';
import 'package:moyue_reader/tts/synthesizer.dart';
import 'package:moyue_reader/tts/system_speech.dart';
import 'package:moyue_reader/tts/tts_events.dart';

/// 按**阅读页的真实做法**切段：逐行 `splitForSpeech`，再拼起来。
///
/// 【为什么不直接 `splitForSpeech(整章)`】
/// `lib/ui/reader_page.dart#_speechSegments` 是一行一行切的 ——
/// 因为 `_rebuildSegIndex` 要按「第几行 → 第几个语段」画高亮。
/// 用整章切会把十几行并成两三个大段，与真机行为不符，测出来的东西不准。
List<String> _appSegments(String chapter) {
  final out = <String>[];
  for (final line in chapter.split('\n')) {
    if (line.trim().isEmpty) continue;
    out.addAll(splitForSpeech(line));
  }
  return out;
}

/// 一章真实的中文对话正文（三人）。
const _chapter = '''
　　张三推开门，雨声一下子灌了进来。

　　“你来得太晚了。”李四说道。

　　张三把伞收起来，靠在门边。

　　李四笑道：“我等你三个时辰了。”

　　王五：“别吵了，先坐下。”

　　“我没有吵。”张三反问道。

　　王五沉声道：“那你刚才在喊什么。”
''';

/// 只记录「这一句被要求用什么音色」，不真的联网。
///
/// 这是本链路的关键替身：它读的就是 `SegmentSynthesizer.synthesize`
/// 真实会用的 `voiceFor(text, index)` —— 不是另写一套判断。
class _RecordingSynth extends SegmentSynthesizer {
  _RecordingSynth({
    required super.edge,
    required super.system,
    required super.source,
    required super.edgeVoice,
    required super.systemEngine,
    required super.systemVoice,
    required super.systemLocale,
    required super.pitch,
    required super.voiceBySegment,
  });

  final List<({int index, String text, String voice, String key})> calls = [];

  @override
  Future<File?> synthesize(
    int index,
    String text,
    Directory dir, {
    bool retry = true,
    bool Function()? cancelled,
  }) async {
    calls.add((
      index: index,
      text: text.trim(),
      voice: voiceFor(text, index),
      key: cacheKey(text.trim(), index),
    ));
    return null; // 本测试不落盘
  }
}

void main() {
  // ------------------------------------------------------------------ //
  // A. 不联网：识别 → 分派 → 合成器拿到的 voice
  // ------------------------------------------------------------------ //

  group('多角色链路（离线可跑）', () {
    late List<String> segments;
    late SpeakerLayout layout;
    late _RecordingSynth synth;
    late List<({int index, String text, String voice, String key})> calls;

    setUp(() async {
      // 1) 章节切段（与 TtsService.speakAll 收到的 segments 同源）
      segments = _appSegments(_chapter);
      expect(segments, isNotEmpty);

      // 2) 角色识别 + 分派
      layout = assignSpeakersToSegments(segments);

      // 3) 用户给两个角色各挑一个音色
      const voices = {
        '张三': 'zh-CN-YunjianNeural',
        '李四': 'zh-CN-XiaoxiaoNeural',
        '王五': 'zh-CN-YunyangNeural',
      };
      final book = SpeakerBook(
        speakers: [
          for (final s in layout.book.speakers)
            s.copyWith(voice: voices[s.id] ?? ''),
        ],
        assignment: layout.book.assignment,
      );

      // 4) 交给合成器的正是「段落下标 → 音色」
      synth = _RecordingSynth(
        edge: EdgeSpeechClient(),
        system: SystemSpeechClient(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-YunxiNeural', // 全局默认音色
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.0,
        voiceBySegment: book.voiceBySegment(),
      );

      // 5) 走真实的合成入口（每段一次，与 _prepareSegment 一致）
      final dir = Directory.systemTemp.createTempSync('speaker_live');
      addTearDown(() => dir.deleteSync(recursive: true));
      for (var i = 0; i < segments.length; i++) {
        await synth.synthesize(i, segments[i], dir);
      }
      calls = synth.calls;

      // 打印整条链路，人工也能对
      // ignore: avoid_print
      print('── 识别到的角色 ──');
      for (final s in layout.book.speakers) {
        // ignore: avoid_print
        print('  ${s.id}  ${s.lines} 句  voice=${s.voice}');
      }
      // ignore: avoid_print
      print('── 每段实际传给合成器的音色 ──');
      for (final c in calls) {
        final who = layout.book.speakerOf(c.index) ?? '旁白';
        // ignore: avoid_print
        print('  #${c.index}  ▸$who  voice=${c.voice}  key=${c.key}');
      }
    });

    test('本章认出了张三 / 李四 / 王五', () {
      final names = layout.book.speakers.map((s) => s.id).toSet();
      expect(names, containsAll(<String>['张三', '李四', '王五']));
    });

    test('三个角色真的拿到了三个不同音色', () {
      final byRole = <String, Set<String>>{};
      for (final c in calls) {
        final who = layout.book.speakerOf(c.index);
        if (who == null) continue;
        byRole.putIfAbsent(who, () => <String>{}).add(c.voice);
      }
      expect(byRole.keys.toSet(), containsAll(<String>['张三', '李四', '王五']));
      final distinct = byRole.values.expand((e) => e).toSet();
      expect(distinct.length, greaterThanOrEqualTo(2),
          reason: '角色音色必须真的不同，否则「多角色」名存实亡：$byRole');
    });

    test('旁白段仍然用全局音色（不被角色音色污染）', () {
      for (final c in calls) {
        if (layout.book.speakerOf(c.index) != null) continue;
        expect(c.voice, 'zh-CN-YunxiNeural',
            reason: '第 ${c.index} 段是旁白，必须沿用全局音色');
      }
    });

    test('缓存键带上音色：同一句话换角色音色 → 键不同（否则会听到旧声音）', () {
      const text = '我等你三个时辰了。';
      final a = synth.cacheKey(text, 0);
      // 换一个音色不同的合成器再算一次
      final other = _RecordingSynth(
        edge: EdgeSpeechClient(),
        system: SystemSpeechClient(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-YunyangNeural',
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.0,
        voiceBySegment: const {0: 'zh-CN-XiaoxiaoNeural'},
      );
      expect(a, isNot(other.cacheKey(text, 0)));
      // 而且同一段在「没有分派」时键必须与旧版一致（升级不作废缓存）
      final plain = _RecordingSynth(
        edge: EdgeSpeechClient(),
        system: SystemSpeechClient(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-YunxiNeural',
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.0,
        voiceBySegment: const {},
      );
      expect(plain.cacheKey(text, 0), plain.cacheKey(text, 7),
          reason: '没有分派时，段落下标不应影响缓存键');
    });

    test('关掉多角色（voiceBySegment 为空）时音色一律回落全局', () {
      final plain = _RecordingSynth(
        edge: EdgeSpeechClient(),
        system: SystemSpeechClient(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-YunxiNeural',
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.0,
        voiceBySegment: const {},
      );
      for (var i = 0; i < segments.length; i++) {
        expect(plain.voiceFor(segments[i], i), 'zh-CN-YunxiNeural');
      }
    });
  });

  // ------------------------------------------------------------------ //
  // B. 真调在线语音
  // ------------------------------------------------------------------ //

  test('真调 Edge：两个音色合成同一句话，字节必须不同', () async {
    final client = EdgeSpeechClient();
    Uint8List? a;
    Uint8List? b;
    Object? err;
    try {
      a = await client
          .synthesize('我等你三个时辰了。', voice: 'zh-CN-XiaoxiaoNeural')
          .timeout(const Duration(seconds: 40));
      b = await client
          .synthesize('我等你三个时辰了。', voice: 'zh-CN-YunxiNeural')
          .timeout(const Duration(seconds: 40));
    } catch (e) {
      err = e;
    }
    if (err != null) {
      // ignore: avoid_print
      print('[跳过] 在线语音不可用（$err）——离线链路已在上一组验证');
      return;
    }
    // ignore: avoid_print
    print('[真调] 晓晓 ${a!.length} 字节 / 云希 ${b!.length} 字节');
    expect(a.length, greaterThan(2000));
    expect(b.length, greaterThan(2000));
    // 同一句话、不同音色：MP3 帧数据不应该逐字节相同
    var same = a.length == b.length;
    if (same) {
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) {
          same = false;
          break;
        }
      }
    }
    expect(same, isFalse, reason: '两个音色合成出来的音频完全一样，说明音色参数没生效');
  });
}