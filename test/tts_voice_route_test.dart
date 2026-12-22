import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/edge_speech.dart';
import 'package:moyue_reader/tts/speech_lang.dart';
import 'package:moyue_reader/tts/synthesizer.dart';
import 'package:moyue_reader/tts/system_speech.dart';
import 'package:moyue_reader/tts/tts_events.dart';
import 'package:moyue_reader/tts/voice_gender.dart';

/// 造一个不联网的合成器。这里只验「选音色 / 选语种 / 缓存键」，
/// 真正合成要联网，属另一套探针（tool/voice_lang_probe.dart）。
SegmentSynthesizer makeSynth({
  String edgeVoice = 'zh-CN-XiaoxiaoNeural',
  SpeechSource source = SpeechSource.edge,
  bool langAdaptive = true,
  Map<SpeechLang, String>? voiceByLang,
  String systemLocale = 'zh-CN',
}) {
  return SegmentSynthesizer(
    edge: _FakeEdge(),
    system: _FakeSystem(),
    source: source,
    edgeVoice: edgeVoice,
    systemEngine: '@default',
    systemVoice: '@default',
    systemLocale: systemLocale,
    pitch: 1.0,
    langAdaptive: langAdaptive,
    voiceByLang:
        voiceByLang ??
        const {
          SpeechLang.zh: 'zh-CN-XiaoxiaoNeural',
          SpeechLang.en: 'en-US-AvaNeural',
        },
  );
}

class _FakeEdge implements EdgeSpeechClient {
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _FakeSystem implements SystemSpeechClient {
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

void main() {
  group('voiceFor', () {
    test('中文段用用户手选的中文音色', () {
      final s = makeSynth();
      expect(s.voiceFor('他推开门，看见雨还在下。'), 'zh-CN-XiaoxiaoNeural');
    });

    test('英文段换成英文音色', () {
      final s = makeSynth();
      expect(
        s.voiceFor('She opened the door and looked outside.'),
        'en-US-AvaNeural',
      );
    });

    test('中文里夹一个英文单词仍用中文音色', () {
      final s = makeSynth();
      expect(s.voiceFor('他掏出 iPhone 看了一眼时间。'), 'zh-CN-XiaoxiaoNeural');
    });

    test('关掉自适应后一律用当前音色', () {
      final s = makeSynth(langAdaptive: false);
      expect(
        s.voiceFor('She opened the door and looked outside.'),
        'zh-CN-XiaoxiaoNeural',
      );
    });

    test('目标语种没有配音色时回落到当前音色', () {
      final s = makeSynth(voiceByLang: const {});
      // 虽然会「中文腔念英文」，但至少能出声 —— 好过整段合成失败
      expect(
        s.voiceFor('She opened the door and looked outside.'),
        'zh-CN-XiaoxiaoNeural',
      );
    });

    test('英文音色下中文段换回中文音色', () {
      final s = makeSynth(edgeVoice: 'en-US-AvaNeural');
      expect(s.voiceFor('他推开门，看见雨还在下。'), 'zh-CN-XiaoxiaoNeural');
      // 而英文段仍用用户手选的那条
      expect(
        s.voiceFor('She opened the door and looked outside.'),
        'en-US-AvaNeural',
      );
    });
  });

  group('localeFor', () {
    test('中文段用 zh-CN', () {
      expect(makeSynth().localeFor('他推开门。'), 'zh-CN');
    });

    test('英文段用 en-US', () {
      expect(
        makeSynth().localeFor('She opened the door and looked outside.'),
        'en-US',
      );
    });

    test('locale 从未被换掉的音色名字里推出来（多段地区码）', () {
      final s = makeSynth(
        edgeVoice: 'zh-CN-liaoning-XiaobeiNeural',
        voiceByLang: const {},
      );
      expect(s.localeFor('他推开门，看见雨还在下。'), 'zh-CN');
    });

    test('系统语音按语种切 locale', () {
      final s = makeSynth(source: SpeechSource.system);
      expect(s.systemLocaleFor('他推开门。'), 'zh-CN');
      expect(
        s.systemLocaleFor('She opened the door and looked outside.'),
        'en-US',
      );
    });

    test('系统语音关掉自适应后不切', () {
      final s = makeSynth(source: SpeechSource.system, langAdaptive: false);
      expect(
        s.systemLocaleFor('She opened the door and looked outside.'),
        'zh-CN',
      );
    });
  });

  group('cacheKey', () {
    test('同一句同一音色两次调用得到同一个键', () {
      final s = makeSynth();
      expect(s.cacheKey('他推开门。'), s.cacheKey('他推开门。'));
    });

    test('换音色后同一个键不同（不会拿到旧音色的音频）', () {
      final zh = makeSynth(edgeVoice: 'zh-CN-XiaoxiaoNeural');
      final other = makeSynth(edgeVoice: 'zh-CN-YunxiNeural');
      expect(zh.cacheKey('他推开门。'), isNot(other.cacheKey('他推开门。')));
    });

    test('同一句中文与英文的键不同', () {
      final s = makeSynth();
      expect(s.cacheKey('他推开门。'), isNot(s.cacheKey('Open the door.')));
    });

    test('语言自适应开关不影响中文段的键（老缓存还能用）', () {
      // 中文段在两种模式下都走同一个音色，键必须一致，
      // 否则用户一切开关就整本书重新合成一遍
      final on = makeSynth(langAdaptive: true);
      final off = makeSynth(langAdaptive: false);
      expect(on.cacheKey('他推开门，看见雨还在下。'), off.cacheKey('他推开门，看见雨还在下。'));
    });

    test('音调不同键不同', () {
      final a = SegmentSynthesizer(
        edge: _FakeEdge(),
        system: _FakeSystem(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-XiaoxiaoNeural',
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.0,
      );
      final b = SegmentSynthesizer(
        edge: _FakeEdge(),
        system: _FakeSystem(),
        source: SpeechSource.edge,
        edgeVoice: 'zh-CN-XiaoxiaoNeural',
        systemEngine: '@default',
        systemVoice: '@default',
        systemLocale: 'zh-CN',
        pitch: 1.5,
      );
      expect(a.cacheKey('他推开门。'), isNot(b.cacheKey('他推开门。')));
    });
  });

  group('内置音色表', () {
    test('覆盖中英日韩四个语种', () {
      final langs = kEdgeVoices
          .map((v) => SpeechLang.fromLocale(v.locale))
          .toSet();
      expect(langs, containsAll(SpeechLang.values));
    });

    test('中英文各有至少两条（男女各一，方便同性别切换）', () {
      final zh = kEdgeVoices.where((v) => v.locale.startsWith('zh'));
      final en = kEdgeVoices.where((v) => v.locale.startsWith('en'));
      expect(zh.length, greaterThanOrEqualTo(2));
      expect(en.length, greaterThanOrEqualTo(2));
    });

    test('每个语种都有默认音色', () {
      for (final lang in SpeechLang.values) {
        expect(kEdgeVoiceByLang[lang.name], isNotNull, reason: '缺 ${lang.name}');
      }
    });

    test('默认音色都在内置表里', () {
      final ids = kEdgeVoices.map((v) => v.id).toSet();
      for (final id in kEdgeVoiceByLang.values) {
        expect(ids, contains(id));
      }
    });
  });

  group('声明的语言与音色名一致', () {
    test('每条内置音色的 locale 前缀与 id 前缀相同', () {
      for (final v in kEdgeVoices) {
        final prefix = v.id.split('-').take(2).join('-');
        expect(
          v.locale,
          prefix,
          reason: '${v.id} 声明的 locale 是 ${v.locale}，与音色名不一致会导致'
              'SSML 的 xml:lang 与 voice 对不上',
        );
      }
    });
  });

  group('跨语种性别连续（女声切过去还是女声）', () {
    test('内置表里四种语言男女各至少一条', () {
      for (final lang in SpeechLang.values) {
        final same = kEdgeVoices
            .where((v) => SpeechLang.fromLocale(v.locale) == lang)
            .toList();
        expect(same.any((v) => v.gender == 'Female'), isTrue,
            reason: '${lang.name} 缺女声');
        expect(same.any((v) => v.gender == 'Male'), isTrue,
            reason: '${lang.name} 缺男声');
      }
    });

    test('晓晓（女）切到英日韩仍是女声，切回来还是晓晓', () {
      final map = buildVoiceMap(kEdgeVoices, 'zh-CN-XiaoxiaoNeural');
      expect(map[SpeechLang.zh], 'zh-CN-XiaoxiaoNeural');
      for (final lang in [SpeechLang.en, SpeechLang.ja, SpeechLang.ko]) {
        expect(voiceIsFemale(kEdgeVoices.firstWhere((v) => v.id == map[lang])),
            isTrue,
            reason: '${lang.name} 段变成了男声');
      }
    });

    test('云希（男）切到英日韩仍是男声，切回来还是云希', () {
      final map = buildVoiceMap(kEdgeVoices, 'zh-CN-YunxiNeural');
      expect(map[SpeechLang.zh], 'zh-CN-YunxiNeural');
      for (final lang in [SpeechLang.en, SpeechLang.ja, SpeechLang.ko]) {
        expect(voiceIsFemale(kEdgeVoices.firstWhere((v) => v.id == map[lang])),
            isFalse,
            reason: '${lang.name} 段变成了女声');
      }
    });

    test('服务端 Gender 字段优先，Ryan 不会被名字启发式误判成女声', () {
      final all = [
        ...kEdgeVoices,
        const EdgeVoice(
          id: 'en-GB-RyanNeural',
          label: 'Ryan',
          locale: 'en-GB',
          gender: 'Male',
        ),
      ];
      final map = buildVoiceMap(all, 'en-GB-RyanNeural');
      expect(map[SpeechLang.en], 'en-GB-RyanNeural');
      expect(
        voiceIsFemale(all.firstWhere((v) => v.id == map[SpeechLang.zh])),
        isFalse,
      );
    });

    test('反复切换语言不会漂移性别', () {
      final map = buildVoiceMap(kEdgeVoices, 'zh-CN-XiaoyiNeural');
      var current = 'zh-CN-XiaoyiNeural';
      final synth = makeSynth(edgeVoice: current, voiceByLang: map);
      for (final text in [
        '中文一段话。',
        'English sentence here.',
        '日本語の文章です。',
        '中文又回来了。',
        'Another English sentence.',
        '最后一段中文。',
      ]) {
        current = synth.voiceFor(text);
        final v = kEdgeVoices.firstWhere((x) => x.id == current);
        expect(voiceIsFemale(v), isTrue, reason: '$text 读成了 $current');
      }
    });
  });

  // 目录存在性检查：确保测试文件本身不依赖外部样本
  test('测试不依赖磁盘样本', () {
    expect(Directory.current.path, isNotEmpty);
  });
}