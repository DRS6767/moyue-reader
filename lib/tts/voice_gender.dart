/// 跨语种换音色时的**性别连续性**：中文女声切英文还是女声，切回来也还是同一条。
///
/// 以前用「音色名不以 i 结尾就是女声」猜性别，`Ryan` / `Guy` / `Keita`
/// 这类男声全被猜成女声，于是中文晓晓读到英文段突然变成男声。
/// 现在优先用服务端 `voices/list` 的 `Gender` 字段，内置表也写了明确性别。
library;

import 'edge_speech.dart';
import 'speech_lang.dart';

/// 服务端性别字段值归一化为 `Female` / `Male` / ''（未知）。
String normalizedGender(String? raw) {
  final g = (raw ?? '').trim().toLowerCase();
  if (g == 'female' || g == 'woman' || g == '女') return 'Female';
  if (g == 'male' || g == 'man' || g == '男') return 'Male';
  return '';
}

/// 这条音色是不是女声。优先取显式 Gender，其次内置表，最后按名字猜。
bool voiceIsFemale(EdgeVoice v) {
  final g = normalizedGender(v.gender);
  if (g.isNotEmpty) return g == 'Female';
  return _nameIsFemale(v.id);
}

/// 只有 id 时判断性别：先查内置表，再查服务端缓存，最后按名字猜。
bool idIsFemale(String id, [Iterable<EdgeVoice>? remote]) {
  for (final v in kEdgeVoices) {
    if (v.id == id) return voiceIsFemale(v);
  }
  if (remote != null) {
    for (final v in remote) {
      if (v.id == id) return voiceIsFemale(v);
    }
  }
  return _nameIsFemale(id);
}

bool _nameIsFemale(String id) {
  final name = id.split('-').last.replaceAll('Neural', '').toLowerCase();
  // 明确的男声名。只列常见的，判不出来时按女声处理（与旧行为一致）。
  const males = {
    'yunxi',
    'yunjian',
    'yunyang',
    'yunhe',
    'yunfeng',
    'yunjhe',
    'andrew',
    'brian',
    'christopher',
    'eric',
    'guy',
    'roger',
    'steffan',
    'ryan',
    'thomas',
    'daniel',
    'david',
    'george',
    'mark',
    'michael',
    'william',
    'keita',
    'injoon',
    'jaejin',
    'liam',
    'noah',
    'oliver',
    'james',
    'john',
    'jack',
    'kai',
  };
  if (males.contains(name)) return false;
  return true;
}

/// 主流地区优先：zh-CN / en-US 这类两段式地区码排在方言与 en-GB 前。
int localePriority(String locale) {
  if (locale == 'zh-CN' || locale == 'en-US') return 0;
  if (locale == 'zh-TW' || locale == 'en-GB') return 1;
  if (locale.startsWith('zh-HK')) return 2;
  return 3;
}

/// 按「用户当前音色的性别」为四种语言各挑一条音色。
///
/// 当前音色所在语种强制用它自己（保留用户手选），其余语种按
/// 地区优先 → 同性别优先 → 任意一条的顺序挑。
Map<SpeechLang, String> buildVoiceMap(
  Iterable<EdgeVoice> all,
  String baseVoice,
) {
  final candidates = all.toList(growable: false);
  final baseFemale = idIsFemale(baseVoice, candidates);
  final out = <SpeechLang, String>{};

  for (final lang in SpeechLang.values) {
    final same =
        candidates
            .where((v) => SpeechLang.fromLocale(v.locale) == lang)
            .toList()
          ..sort((a, b) {
            final pa = localePriority(a.locale), pb = localePriority(b.locale);
            if (pa != pb) return pa.compareTo(pb);
            final fa = voiceIsFemale(a) ? 0 : 1;
            final fb = voiceIsFemale(b) ? 0 : 1;
            if (fa != fb) return fa.compareTo(fb);
            return a.id.compareTo(b.id);
          });
    if (same.isEmpty) continue;
    final sameGender = same.where((v) => voiceIsFemale(v) == baseFemale);
    out[lang] = (sameGender.isNotEmpty ? sameGender.first : same.first).id;
  }

  final base = SpeechLang.fromLocale(
    baseVoice.split('-').length >= 2
        ? '${baseVoice.split('-')[0]}-${baseVoice.split('-')[1]}'
        : 'zh-CN',
  );
  out[base] = baseVoice;
  return out;
}
