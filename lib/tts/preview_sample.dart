/// 「试听」用的短样本文字。
///
/// 试听只是想听音色 / 语速 / 音调，没必要把输入框里的整篇文字都合成一遍：
/// 只取开头一两句，在线语音一两秒就能出声。输入框为空时用一段内置例句，
/// 这样不贴文字也能直接试音色。
library;

/// 输入框为空时的默认试听文本。
const String kPreviewFallback = '这是一段试听示例，用来感受当前音色、语速和音调的效果。';

/// 取 [input] 开头的一句话作为试听文本，最长 [maxChars] 个字符。
///
/// - 整段本来就不长 → 原样返回；
/// - 在 [maxChars] 内找最后一个句末标点，尽量不把句子拦腰截断；
/// - 一句都没有（或结尾太靠前）→ 按 runes 硬截，不会切坏 emoji / 生僻字。
String previewSample(String input, {int maxChars = 60}) {
  final text = input.trim();
  if (text.isEmpty) return kPreviewFallback;

  final runes = text.runes.toList();
  if (runes.length <= maxChars) return text;

  var cut = -1;
  for (var i = 0; i < maxChars && i < runes.length; i++) {
    final c = runes[i];
    if (c == 0x3002 || // 。
        c == 0xFF01 || // ！
        c == 0xFF1F || // ？
        c == 0xFF1B || // ；
        c == 0x000A || // 换行
        c == 0x0021 || // !
        c == 0x003F || // ?
        c == 0x002E || // .
        c == 0x003B) {
      // ;
      cut = i + 1;
    }
  }
  // 只截到「好。」这种两三个字没有意义，至少留够一小句
  if (cut < 4) cut = maxChars;
  if (cut > maxChars) cut = maxChars;
  return String.fromCharCodes(runes.take(cut)).trim();
}
