/// 朗读语段切分：**多句合并成一段**，一个语段 = 一个音频文件。
///
/// 【为什么不再「一句一段」】
/// 中文小说的对话短句只有 8~20 字（约 1~3 秒音频）。一句一个文件时，
/// 每 1~3 秒就要重新走一遍「合成请求 → setFilePath → 解码 → play」：
///   - 在线语音：每句新建一条 WebSocket（TLS 握手 + 首包延迟）；
///   - 系统朗读：每句调一次原生 `synthesizeToFile`，引擎准备开销以秒计。
/// 合成速度永远追不上播放，听感就是「播几句停 3~4 秒」——加大预取窗口
/// 只能延后见底，不能改变消耗/生产的比例。
///
/// Wenku8_Flutter 的做法（`speechSegments(maximum: 240)`）是**按字数合并**：
/// 一个语段 80~240 字 ≈ 15~50 秒音频，3 段预取就是好几分钟的储备，
/// 串行合成也绰绰有余。这里用更保守的 100~180 字：对 Edge SSML 与
/// 各厂商系统 TTS 引擎的文本长度限制都留足余量，同时把文件切换频率
/// 降低一个数量级。
///
/// [speechRanges] 是唯一事实来源：朗读文本与正文高亮区间都由它生成，
/// 两边不可能因规则漂移而错位。
library;

import 'speech_lang.dart';
import 'speech_ranges_native.dart';

/// 目标下限：累计到这个字数后，遇到句末标点才切段。
const int kSpeechMinChars = 100;

/// 硬上限：到了这个字数必须切（在窗口内挑最后一个自然断点）。
const int kSpeechMaxChars = 180;

const String _endMarks = '。！？；…!?;';
const String _sentenceEnd = '$_endMarks\n';
const String _clauseEnd = '，,：:';
const String _closingQuotes = '」』”’）】〉》';
const String _openingQuotes = '「『“‘（【〈《';
final _dialogue = RegExp(r'“[^“”\n]*”|‘[^‘’\n]*’|「[^「」\n]*」|『[^『』\n]*』');
final _numberSeparator = RegExp(r'\d[,:：]\d');
// 原生库尚未合并连续句末，也不识别扩展区汉字。
final _needsDart = RegExp(
  '[$_sentenceEnd.$_closingQuotes][$_sentenceEnd]| [$_closingQuotes$_endMarks]'
  r'|[\u{20000}-\u{2FA1F}]',
  unicode: true,
);

// 长度切分与换语种共用，避免把「……？！」拆成多个句子，闭引号也归前句。
int _sentenceTail(String text, int cut, int end) {
  while (cut < end &&
      (_sentenceEnd.contains(text[cut]) ||
          _closingQuotes.contains(text[cut]) ||
          text[cut] == ' ')) {
    cut++;
  }
  return cut;
}

// 上限正落在「字？！」中间时，把字和标点一起留给下一段，不向后越界。
int _hardLimit(String text, int from, int maximum) {
  final end = from + maximum;
  if (end >= text.length) return text.length;
  var cut = end;
  while (cut > from &&
      (_openingQuotes.contains(text[cut - 1]) ||
          _closingQuotes.contains(text[cut]) ||
          '$_endMarks$_clauseEnd、'.contains(text[cut]) ||
          (text[cut] == '—' && text[cut - 1] == '—'))) {
    cut--;
  }
  // UTF-16 下标不能切在生僻字的代理对中间。
  if (cut > from && (text.codeUnitAt(cut) & 0xfc00) == 0xdc00) cut--;
  return cut > from ? cut : end; // 整窗都是符号也要向前推进。
}

/// 把 [text] 切成朗读语段，返回**原始字符区间** `[start, end)`。
///
/// 区间已去掉首尾空白；空文本返回空列表。调用方用 `text.substring()`
/// 取文本，或直接用区间画高亮，两者保证一一对应。
List<(int, int)> speechRanges(
  String text, {
  int minimum = kSpeechMinChars,
  int maximum = kSpeechMaxChars,
}) {
  // 原生库仍按单个标点切。普通行沿用原生缓存；复合句末、跨句对白和
  // 可能触发硬切的长行统一走 Dart，保证 Android 上也使用相同边界。
  if (text.length < maximum &&
      !_needsDart.hasMatch(text) &&
      (text.length < minimum || !_dialogue.hasMatch(text))) {
    final native = SpeechRangesNative.ranges(
      text,
      minimum: minimum,
      maximum: maximum,
    );
    if (native != null) return native;
  }
  return _speechRangesDart(text, minimum: minimum, maximum: maximum);
}

List<(int, int)> _speechRangesDart(
  String text, {
  int minimum = kSpeechMinChars,
  int maximum = kSpeechMaxChars,
}) {
  final base = _lengthRanges(text, minimum: minimum, maximum: maximum);
  // 语段按字数合并后，还要在「语言切换的那句话」上再切一刀：
  // 一句话判一次语种，整句送给对应音色的音色。Edge 的 read-aloud 端点
  // 拒绝 SSML 的 <lang> 标签，句内换音色做不到，只能靠这里的切分。
  // 中文段不受影响（相邻句同语种会重新合成一整段，区间与以前一致）。
  final pieces = <({int start, int end, SpeechLang lang})>[];
  for (final r in base) {
    for (final p in _languageRanges(text, r.$1, r.$2, maximum)) {
      // 字数分段与语言分段会在边界上产生「相邻的两个中文小段」，跨段合并回去。
      // 只修碎片（前一段不足 minimum*0.6）：正常的两段（如 110 字 + 40 字）
      // 不能被合并，否则会退回「一章一大段」的旧行为。
      final fragmentLimit = (minimum * 0.6).round();
      if (pieces.isNotEmpty) {
        final prev = pieces.last;
        if (p.lang == prev.lang &&
            prev.end - prev.start < fragmentLimit &&
            p.end - prev.start <= maximum) {
          pieces.last = (start: prev.start, end: p.end, lang: prev.lang);
          continue;
        }
      }
      pieces.add(p);
    }
  }
  return [for (final p in pieces) (p.start, p.end)];
}

List<(int, int)> _lengthRanges(
  String text, {
  required int minimum,
  required int maximum,
}) {
  assert(minimum >= 20, 'minimum 太小会退化回「一句一段」');
  assert(maximum >= minimum, 'maximum 必须 >= minimum');
  final n = text.length;
  final out = <(int, int)>[];
  var from = 0;

  void push(int to) {
    var s = from;
    var e = to;
    while (s < e && text[s].trim().isEmpty) {
      s++;
    }
    while (e > s && text[e - 1].trim().isEmpty) {
      e--;
    }
    if (e > s && isSpeakable(text.substring(s, e))) {
      out.add((s, e));
    }
    from = to;
  }

  final minPart = (minimum * 0.6).round();
  final quotes = _dialogue.allMatches(text).iterator;
  var quote = quotes.moveNext() ? quotes.current : null;
  while (from < n) {
    final limit = _hardLimit(text, from, maximum);
    // 只有超长句才回看下限前的候选；逗号和破折号比并列词间的顿号更适合换段。
    int? sentence, clause, listPause;
    for (var i = from + (limit < n ? minPart : minimum) - 1; i < limit; i++) {
      final ch = text[i];
      if (_isSentenceEndAt(text, i, n)) {
        sentence = i + 1;
        if (sentence - from >= minimum) break;
      } else if (limit < n) {
        if ((_clauseEnd.contains(ch) &&
                _numberSeparator.matchAsPrefix(text, i - 1) == null) ||
            (ch == '—' && text[i - 1] == '—')) {
          clause = i + 1;
        } else if (ch == '、') {
          listPause = i + 1;
        }
      }
    }
    final pause = sentence ?? clause ?? listPause ?? limit;
    var cut = _sentenceTail(text, pause, limit);
    // 能容纳整句对白就等到闭引号；否则尽量在开引号前换段。缺引号不阻塞。
    while (quote != null && quote.end <= cut) {
      quote = quotes.moveNext() ? quotes.current : null;
    }
    if (quote != null && quote.start < cut) {
      if (quote.end <= limit) {
        cut = _sentenceTail(text, quote.end, limit);
      } else if (quote.start - from >= minPart &&
          quote.end - quote.start <= maximum) {
        cut = quote.start;
      }
    }
    while (cut < n && (text[cut] == ' ' || text[cut] == '\n')) {
      cut++;
    }
    push(cut);
  }
  return out;
}

/// 把一个语段按句子切开，相邻同语种的句子重新合成一段。
///
/// 只有真的换了语种才会多出一个段：纯中文 / 纯英文的整段会原样返回，
/// 所以中文章节的段数、时间戳和高亮区间完全不变。
List<({int start, int end, SpeechLang lang})> _languageRanges(
  String text,
  int from,
  int end,
  int maximum,
) {
  ({int start, int end, SpeechLang lang})? pieceOf(
    int s,
    int e,
    SpeechLang lang,
  ) {
    final t = _trimRange(text, s, e);
    if (t == null || !isSpeakable(text.substring(t.$1, t.$2))) return null;
    return (start: t.$1, end: t.$2, lang: lang);
  }

  final sentences = _sentenceSlices(text, from, end);
  if (sentences.length < 2) {
    final one = pieceOf(from, end, detectSpeechLang(text.substring(from, end)));
    return one == null ? const [] : [one];
  }

  final out = <({int start, int end, SpeechLang lang})>[];
  var runStart = sentences.first.$1;
  var runEnd = sentences.first.$2;
  var runLang = detectSpeechLang(text.substring(runStart, runEnd));

  for (var i = 1; i < sentences.length; i++) {
    final s = sentences[i].$1;
    final e = sentences[i].$2;
    final lang = detectSpeechLang(text.substring(s, e));
    final tooLong = e - runStart > maximum;
    if (lang == runLang && !tooLong) {
      runEnd = e;
      continue;
    }
    final piece = pieceOf(runStart, runEnd, runLang);
    if (piece != null) out.add(piece);
    runStart = s;
    runEnd = e;
    runLang = lang;
  }
  final last = pieceOf(runStart, runEnd, runLang);
  if (last != null) out.add(last);
  return out;
}

(int, int)? _trimRange(String text, int from, int end) {
  var s = from, e = end;
  while (s < e && text[s].trim().isEmpty) {
    s++;
  }
  while (e > s && text[e - 1].trim().isEmpty) {
    e--;
  }
  return e > s ? (s, e) : null;
}

/// 句末切点。中文标点沿用 [_sentenceEnd]；英文的 `.` 要避开小数
/// （`3.14`）和缩写（`Mr.`、`U.S.`），否则会把一个词切成两段。
List<(int, int)> _sentenceSlices(String text, int from, int end) {
  final out = <(int, int)>[];
  var start = from;
  for (var i = from; i < end; i++) {
    if (!_isSentenceEndAt(text, i, text.length)) continue;
    final cut = _sentenceTail(text, i + 1, end);
    out.add((start, cut));
    start = cut;
    i = cut - 1;
  }
  if (start < end) out.add((start, end));
  return out;
}

bool _isSentenceEndAt(String text, int i, int end) =>
    _sentenceEnd.contains(text[i]) ||
    (text[i] == '.' && _isEnglishPeriod(text, i, end));

bool _isEnglishPeriod(String text, int i, int end) {
  if (i == 0) return false;
  if (i + 1 < end) {
    final next = text[i + 1].runes.first;
    // `3.14` / `v2.0` / `example.com` 里的点不是句末。
    // 英文句号后面直接跟汉字是常见排版（「…empty.他笑了。」），必须切开。
    if (_isLatinLetter(next) || (next >= 0x30 && next <= 0x39)) {
      return false;
    }
  }
  final prev = text[i - 1];
  // 小数点前面的字符是数字就绝不当句末（`1984.5`）
  if (prev.codeUnitAt(0) >= 0x30 && prev.codeUnitAt(0) <= 0x39) return false;
  // 缩写：往前数这个单词，只有 1~2 个字母（`Mr.` / `Dr.` / `A.`）
  var j = i - 1;
  while (j >= 0 && _isLatinLetter(text[j].codeUnitAt(0))) {
    j--;
  }
  return i - 1 - j >= 3;
}

bool _isLatinLetter(int r) =>
    (r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A);

/// 一个语段是否「可读」：至少含一个**字母类字符**（不限语种）。
///
/// 以前这里要求「必须含汉字」，结果是整章英文书、日文原版、韩文原版
/// 全被过滤成空，`ChapterAudioBuilder` 直接抛「这一章没有可朗读的内容」。
/// 现在中英日韩以及常见拼音文字都算可读。
///
/// 小说正文里常夹着纯符号行（`……`、`——`、`***`、`◆◆◆`、空格分隔的
/// 装饰符），它们不是内容，交给 TTS 只会念出「省略号」或直接静音 timeout。
/// 判定放在这里（唯一事实来源），朗读段与正文高亮一起跳过，不会错位。
bool isSpeakable(String text) {
  for (final r in text.runes) {
    if (_isLetterRune(r)) return true;
  }
  return false;
}

/// 主要文字系统的字母区。纯数字行（`12345`）不算可读——交给 TTS 只会
/// 念一串数字，通常是页码/分隔符，不是正文。
bool _isLetterRune(int r) {
  if (_isLatinLetter(r)) return true;
  if (r >= 0xC0 && r <= 0x24F) return true; // 拉丁扩展
  if (r >= 0x370 && r <= 0x52F) return true; // 希腊 / 西里尔
  if (r >= 0x590 && r <= 0x6FF) return true; // 希伯来 / 阿拉伯
  if (r >= 0x900 && r <= 0x97F) return true; // 天城文
  if (r >= 0xE00 && r <= 0xE7F) return true; // 泰文
  if (r >= 0x1E00 && r <= 0x1EFF) return true; // 拉丁附加
  if (r >= 0x3040 && r <= 0x30FF) return true; // 日文假名
  if (r >= 0x3400 && r <= 0x9FFF) return true; // CJK
  if (r >= 0xAC00 && r <= 0xD7AF) return true; // 韩文谚文
  if (r >= 0xF900 && r <= 0xFAFF) return true; // CJK 兼容
  if (r >= 0x20000 && r <= 0x2FA1F) return true; // 与 detectSpeechLang 一致
  return false;
}

/// 朗读/高亮共用的语段文本列表（与 [speechRanges] 严格一一对应）。
///
/// [title] 非空时作为首段插入：阅读页把章节名单独渲染成标题、正文第一行
/// 也可能重复它，所以调用方传进来的 [title] 只在正文里没有同名段时才加，
/// 避免「第X章 标题」被念两遍（见 chapterSpeechSegments）。
List<String> splitForSpeech(String text) => <String>[
  for (final range in speechRanges(text)) text.substring(range.$1, range.$2),
];

/// 过滤掉纯符号 / 装饰行后的语段。
List<String> speakableSegments(Iterable<String> segments) =>
    segments.where(isSpeakable).toList(growable: false);

/// 章节标题规范化：只保留字母和数字，容忍空格 / 标点 / 「第X章」前后差异。
///
/// 原来只留汉字 + 数字，导致英文原版书的标题（`Chapter One`）归一化后是空串，
/// 既不会被朗读也不会被阅读页当标题画出来——与 `isSpeakable` 的修复配套。
String spokenKey(String s) {
  final buf = StringBuffer();
  for (final r in s.runes) {
    if (_isLetterRune(r) || (r >= 0x30 && r <= 0x39)) {
      buf.writeCharCode(r);
    }
  }
  return buf.toString();
}

/// 若 [title] 有中文且正文首段还没包含它，就把它作为朗读首段。
///
/// 阅读页把章节名单独渲染成标题，很多书源正文却不含这一行——听书会漏掉
/// 标题。正文首行若已是同一个标题（多数本地书如此），不重复插入。
List<String> withSpokenTitle(List<String> segments, String title) {
  final t = title.trim();
  if (t.isEmpty || !isSpeakable(t)) return segments;
  final key = spokenKey(t);
  if (key.isEmpty) return segments;
  if (segments.isNotEmpty && spokenKey(segments.first).contains(key)) {
    return segments;
  }
  return <String>[t, ...segments];
}

/// [lines] 这一章听书时会不会把标题当朗读首段念出来。
///
/// 阅读页靠它决定 `_segStarts` 要不要整体偏移一位（标题占 segment 0）；
/// 判据与 [withSpokenTitle] 完全一致，但**不切句**——只看首行，省掉整章
/// 一遍 `splitForSpeech`。空标题 / 纯符号标题 / 首行已含标题，都不插。
///
/// 为什么不直接 `withSpokenTitle(切句结果, title).length != 切句结果.length`：
/// 那条要先对整章切一遍句才知道首段是什么，正是阅读页换章时想省掉的开销。
bool spokenTitlePrepended(List<String> lines, String title) {
  final t = title.trim();
  if (t.isEmpty || !isSpeakable(t)) return false;
  final key = spokenKey(t);
  if (key.isEmpty) return false;
  return !(lines.isNotEmpty && spokenKey(lines.first).contains(key));
}

/// [lines] 的第一行是不是就是这一章的标题行。
///
/// 界面与听书必须对「标题已经写在正文里了吗」给出同一个答案：
/// 听书靠它决定要不要把章名念一遍（[withSpokenTitle]），阅读页靠它
/// 决定要不要在正文顶上再画一个标题块。两边分头判断就会出现
/// 「界面显示两遍、只念一遍」这种偏差，所以判据只写在这里。
///
/// 判据和 [withSpokenTitle] 完全一致：拿 [spokenKey] 归一化后做包含比较，
/// 空格 / 标点 / 「第 3 章」与「第3章」的差异都能容忍。
bool firstLineIsTitle(List<String> lines, String title) {
  final t = title.trim();
  if (t.isEmpty || lines.isEmpty) return false;
  final key = spokenKey(t);
  if (key.isEmpty) return false;
  return spokenKey(lines.first).contains(key);
}
