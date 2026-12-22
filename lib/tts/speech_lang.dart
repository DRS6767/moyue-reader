/// 朗读文本的语言识别：判断一句该用哪种语言的音色去念。
///
/// 【为什么需要它】
/// 在线音色是**按语种**训练的：`zh-CN-XiaoxiaoNeural` 念中文自然，念纯英文
/// 会拖长音、数字读成中文；`en-US-AvaNeural` 念中文直接合成不出音频（实测
/// 端点返回空）。以前全链路只有中文音色，正文里一出现英文单词就是「中文腔
/// 念英文」；整章英文书（引进版、外文原版）则完全没法听。
///
/// 【为什么不用 SSML 的 `<lang>` 标签】
/// 实测 Edge read-aloud 端点会**拒绝**含 `<lang>` / `<s>` / `<break>` 的 SSML
/// （turn.end 都不返回，连接被掐）。所以「一句话里换音色」做不到，只能在
/// **句的粒度**上分流：一句话整体判一次语言，整句送给对应语种的音色。
///
/// 【分流规则】
///   纯中文 / 中文为主（汉字占有效字符 ≥ [zhRatio]）→ 中文音色
///   纯英文 / 英文为主                          → 英文音色
///   中文里夹少量英文（`OK`、`iPhone`、人名）    → 仍是中文音色
///   日文假名 / 韩文谚文占比够高                → 对应语种音色
///
/// 判定只看「字母类字符」的比例，不数标点、空格、数字：
/// 一句「1984 年，他 30 岁。」里数字占一半，若把它们算进分母就会误判。
///
/// 纯函数，可离线单测（见 `test/speech_lang_test.dart`）。
library;

/// 音色所属语种。只保留朗读场景真正用得到的几种。
enum SpeechLang {
  zh('zh-CN', '中文'),
  en('en-US', '英文'),
  ja('ja-JP', '日文'),
  ko('ko-KR', '韩文');

  const SpeechLang(this.locale, this.label);

  /// 传给 SSML `xml:lang` 与系统 TTS `setLanguage()` 的 BCP-47 值
  final String locale;

  /// 界面上显示的名字
  final String label;

  static SpeechLang fromLocale(String locale) {
    if (locale.startsWith('ja')) return SpeechLang.ja;
    if (locale.startsWith('ko')) return SpeechLang.ko;
    if (locale.startsWith('en')) return SpeechLang.en;
    return SpeechLang.zh;
  }
}

/// 语言判定结果
class LangVerdict {
  const LangVerdict({
    required this.lang,
    required this.zhChars,
    required this.enChars,
    required this.jaChars,
    required this.koChars,
    required this.otherChars,
  });

  /// 按「谁的字符最多」直接给出的粗判语种（不做门槛处理）。
  /// 真正的分流门槛在 [detectSpeechLang] 里，本类只负责统计。
  final SpeechLang lang;

  /// 各类字符数（只有这几类是判据，标点数字不算）
  final int zhChars;
  final int enChars;
  final int jaChars;
  final int koChars;
  final int otherChars;

  /// 「有效字符」总数 = 上面四类之和（不含标点/数字/空白）
  int get total => zhChars + enChars + jaChars + koChars + otherChars;

  /// 主语言占比（0~1）
  double get ratio {
    if (total == 0) return 1;
    return switch (lang) {
      SpeechLang.zh => zhChars / total,
      SpeechLang.en => enChars / total,
      SpeechLang.ja => jaChars / total,
      SpeechLang.ko => koChars / total,
    };
  }

  @override
  String toString() =>
      '${lang.name}(${(ratio * 100).round()}% '
      'zh=$zhChars en=$enChars ja=$jaChars ko=$koChars other=$otherChars)';
}

/// 判定一句话的语言。
///
/// [zhRatio] 是「算作中文」的最低汉字占比。0.28 这个值的来由：
/// 中文句子里夹一个英文单词（`他打开 iPhone 看了一眼`）汉字仍占七成以上，
/// 而英文句子里夹一个中文词（`他说 hello`）汉字只占两成——把门槛放在
/// 0.28 能稳定区分这两种情况，同时不会因为一句里出现两个英文专有名词
/// 就把整句判成英文。
///
/// [enRatio] 同理用于判英文：英文句子里夹中文极少见，门槛可以低一些。
SpeechLang detectSpeechLang(
  String text, {
  double zhRatio = 0.28,
  double enRatio = 0.30,
}) {
  final v = inspectLang(text);
  if (v.total == 0) return SpeechLang.zh; // 纯标点/数字：按中文处理
  // 假名是强信号，但**只有假名不输给汉字时**才算日文。
  //
  // 中文里夹一句日文（`他念叨着「ありがとう」走了`）时假名有 5 个、
  // 汉字有 7 个，若只比占比会把整句判成日文，然后中文部分被日文音色
  // 按音读念出来——比「日文词用中文腔念」更糟。
  if (v.jaChars > 0 && v.jaChars >= v.zhChars * 0.5) {
    if (v.jaChars / v.total >= 0.18) return SpeechLang.ja;
  }
  if (v.koChars > 0 && v.koChars / v.total >= 0.18) return SpeechLang.ko;
  final zh = v.zhChars / v.total;
  final en = v.enChars / v.total;
  if (zh >= zhRatio) return SpeechLang.zh;
  if (en >= enRatio) return SpeechLang.en;
  // 都不够门槛：谁多算谁。英文书里混一堆中文译名属于这种。
  return en > zh ? SpeechLang.en : SpeechLang.zh;
}

/// 只统计，不做判断。面板上要显示「这一句被判成英文」的依据时用。
LangVerdict inspectLang(String text) {
  var zh = 0, en = 0, ja = 0, ko = 0, other = 0;
  for (final r in text.runes) {
    if (_isKana(r)) {
      ja++;
    } else if (_isHangul(r)) {
      ko++;
    } else if (_isCjk(r)) {
      // 假名已被上面挑走，剩下的 CJK 统一表意区就是汉字
      zh++;
    } else if (_isLatin(r)) {
      en++;
    } else if (_isOtherLetter(r)) {
      other++;
    }
    // 标点、数字、空白、emoji 一律不计入分母
  }
  return LangVerdict(
    lang: _dominantOf(zh: zh, en: en, ja: ja, ko: ko),
    zhChars: zh,
    enChars: en,
    jaChars: ja,
    koChars: ko,
    otherChars: other,
  );
}

/// 谁最多算谁（并列时按 中 → 英 → 日 → 韩 的偏好）
SpeechLang _dominantOf({
  required int zh,
  required int en,
  required int ja,
  required int ko,
}) {
  if (zh == 0 && en == 0 && ja == 0 && ko == 0) return SpeechLang.zh;
  if (zh >= en && zh >= ja && zh >= ko) return SpeechLang.zh;
  if (en >= ja && en >= ko) return SpeechLang.en;
  if (ja >= ko) return SpeechLang.ja;
  return SpeechLang.ko;
}

/// 把一段文本按「连续同语言」切成若干片，用于「中英混排的一段话」。
///
/// 此前一句话只能整句交给一个音色；但一段里常常是
/// `他说：This is not what I meant. 然后就走了。`
/// 整句给中文音色，那句英文会读成中文腔。切成三片、中/英/中各用各的音色，
/// 听感才对。
///
/// 切分规则：遇到「语言切换」就断开，但**短于 [minRun] 个字符的片段不单独切**
/// ——`iPhone`、`OK`、单个英文人名的长度都在 4 以内，切成独立片会让一段话被
/// 拆成七八个碎片，每片一次合成请求，反而更慢更顿。
List<({String text, SpeechLang lang})> splitByLang(
  String text, {
  int minRun = 5,
  double zhRatio = 0.28,
  double enRatio = 0.30,
}) {
  if (text.trim().isEmpty) return const [];

  // 先按「字符的语言类别」逐个打标，再合并成连续段
  final labels = <SpeechLang?>[];
  final runes = text.runes.toList();
  for (var i = 0; i < runes.length; i++) {
    final r = runes[i];
    if (_isKana(r)) {
      labels.add(SpeechLang.ja);
    } else if (_isHangul(r)) {
      labels.add(SpeechLang.ko);
    } else if (_isCjk(r)) {
      labels.add(SpeechLang.zh);
    } else if (_isLatin(r)) {
      labels.add(SpeechLang.en);
    } else {
      // 标点/数字/空白：跟随上下文，暂记 null
      labels.add(null);
    }
  }

  // 把每个中立字符归给它最近的「有语言」邻居（优先左侧，其次右侧）
  for (var i = 0; i < labels.length; i++) {
    if (labels[i] != null) continue;
    SpeechLang? left;
    for (var j = i - 1; j >= 0; j--) {
      if (labels[j] != null) {
        left = labels[j];
        break;
      }
    }
    if (left != null) {
      labels[i] = left;
      continue;
    }
    SpeechLang? right;
    for (var j = i + 1; j < labels.length; j++) {
      if (labels[j] != null) {
        right = labels[j];
        break;
      }
    }
    labels[i] = right;
  }
  if (labels.every((e) => e == null)) {
    // 全句没有字母类字符（纯数字/纯标点）：整句一次，按中文
    return [(text: text, lang: SpeechLang.zh)];
  }

  final out = <({String text, SpeechLang lang})>[];
  var start = 0;
  for (var i = 1; i <= labels.length; i++) {
    final switchHere = i == labels.length || labels[i] != labels[start];
    if (!switchHere) continue;
    final slice = String.fromCharCodes(runes.sublist(start, i));
    out.add((text: slice, lang: labels[start] ?? SpeechLang.zh));
    start = i;
  }

  // 合并过短的片段：不足 minRun 个有效字符的，并进前一片（没有前一片就并后一片）
  if (out.length <= 1) {
    // 单片时用整句重判：`zhRatio` 的门槛在这里才起作用
    return [
      (
        text: text,
        lang: detectSpeechLang(text, zhRatio: zhRatio, enRatio: enRatio),
      ),
    ];
  }
  final merged = <({String text, SpeechLang lang})>[];
  for (final piece in out) {
    final eff = inspectLang(piece.text).total;
    if (eff < minRun && merged.isNotEmpty) {
      final prev = merged.removeLast();
      merged.add((text: '${prev.text}${piece.text}', lang: prev.lang));
    } else {
      merged.add(piece);
    }
  }
  // 合并后可能又出现「同语言相邻」，再压一次
  final tight = <({String text, SpeechLang lang})>[];
  for (final piece in merged) {
    if (tight.isNotEmpty && tight.last.lang == piece.lang) {
      final prev = tight.removeLast();
      tight.add((text: '${prev.text}${piece.text}', lang: prev.lang));
    } else {
      tight.add(piece);
    }
  }
  // 首片太短时并进后一片（否则「OK。」单独成片，念出来是个孤零零的调子）
  if (tight.length > 1 && inspectLang(tight.first.text).total < minRun) {
    final head = tight.removeAt(0);
    final next = tight.removeAt(0);
    tight.insert(0, (text: '${head.text}${next.text}', lang: next.lang));
  }
  return tight;
}

// ---------------------------------------------------------------------- //
// 字符分类
// ---------------------------------------------------------------------- //

bool _isCjk(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) || // 基本区
    (r >= 0x3400 && r <= 0x4DBF) || // 扩展 A
    (r >= 0xF900 && r <= 0xFAFF) || // 兼容表意
    (r >= 0x20000 && r <= 0x2FA1F); // 扩展 B~F（生僻字）

bool _isKana(int r) =>
    (r >= 0x3040 && r <= 0x309F) || // 平假名
    (r >= 0x30A0 && r <= 0x30FF) || // 片假名
    (r >= 0x31F0 && r <= 0x31FF) || // 片假名扩展
    (r >= 0xFF66 && r <= 0xFF9F); // 半角片假名

bool _isHangul(int r) =>
    (r >= 0xAC00 && r <= 0xD7AF) || // 音节
    (r >= 0x1100 && r <= 0x11FF) || // 字母
    (r >= 0x3130 && r <= 0x318F); // 兼容字母

bool _isLatin(int r) =>
    (r >= 0x41 && r <= 0x5A) || // A-Z
    (r >= 0x61 && r <= 0x7A) || // a-z
    (r >= 0xC0 && r <= 0x24F && !_isLatinExtendedMark(r)) || // 带音标拉丁
    (r >= 0x1E00 && r <= 0x1EFF); // 拉丁扩展附加

/// 0x200C-0x200F 之类是格式控制符，不是字母，别算进拉丁区
bool _isLatinExtendedMark(int r) => r >= 0x200 && r <= 0x24F;

bool _isOtherLetter(int r) =>
    (r >= 0x400 && r <= 0x52F) || // 西里尔
    (r >= 0x370 && r <= 0x3FF) || // 希腊
    (r >= 0x590 && r <= 0x5FF) || // 希伯来
    (r >= 0x600 && r <= 0x6FF) || // 阿拉伯
    (r >= 0x900 && r <= 0x97F) || // 天城文
    (r >= 0xE00 && r <= 0xE7F); // 泰文
