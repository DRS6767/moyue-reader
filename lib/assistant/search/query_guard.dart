/// AI 助手 · 检索词守卫
///
/// 【为什么要有这一层】实测反馈：用户拿完整书名去搜，模型把书名拆成一个字
/// 去搜（「恶役少爷怎么可能会是圣女」→ 搜「恶」），回来的全是字典条目与
/// 汉字百科，看着像无厘头。
///
/// 这不是提示词能完全治住的：模型在「整串没命中」时会自作聪明地退化成
/// 更短的词，而退化到单字时，源站与搜索引擎都「有结果」（字典页、同字
/// 小说），于是它以为自己成功了。所以除了改提示词，还要在**工具入口**
/// 加一道硬闸：单字检索一律拒绝，并把原话退回去，让它带着整串重来。
///
/// 边界（别误伤）：
///  · 两个字以上就是合法书名（「三体」「活着」「斗罗」都很短）；
///  · 作者名、章节名同样可能是两个字；
///  · 单字在某些场景真的有用（查一个字的意思）—— 但那不该走「搜书」
///    工具，走联网搜索时用户会明确说「查一下这个字」。
library;

/// 检索词的分类结果。
enum QueryVerdict {
  /// 可以用。
  ok,

  /// 空。
  empty,

  /// 单字（1 个汉字 / 1 个字母）。搜书、搜网文时一律拒绝。
  single,

  /// 只有标点或空白。
  punctuationOnly,
}

class QueryGuard {
  QueryGuard._();

  static final RegExp _kAskCharRe = RegExp(
    r'读音|拼音|怎么读|念什么|什么意思|释义|笔画|部首|字义',
  );
  static final RegExp _kMeaningfulRe = RegExp(
    r'[^\u4e00-\u9fffA-Za-z0-9\u3040-\u30ff\uac00-\ud7af]',
  );

  /// 一次检索至少要几个「有意义字符」。2 是下限：中文里两字书名很常见。
  static const int minChars = 2;

  /// 判断一个检索词能不能拿去搜书 / 搜网文。
  static QueryVerdict judge(String? raw) {
    final t = (raw ?? '').trim();
    if (t.isEmpty) return QueryVerdict.empty;
    final kept = _meaningful(t);
    if (kept.isEmpty) return QueryVerdict.punctuationOnly;
    if (kept.runes.length < minChars) return QueryVerdict.single;
    return QueryVerdict.ok;
  }

  static bool ok(String? raw) => judge(raw) == QueryVerdict.ok;

  /// 给模型的拒绝话术。**要能直接照着改**，所以把该传什么写清楚。
  ///
  /// [original] 是用户原来那句话（有就带上，让模型能照着抄整串）。
  static String rejectMessage(String raw, {String? original}) {
    final v = judge(raw);
    final why = switch (v) {
      QueryVerdict.empty => '检索词是空的',
      QueryVerdict.punctuationOnly => '检索词里只有标点',
      QueryVerdict.single => '「$raw」只有 1 个字',
      QueryVerdict.ok => '检索词可用',
    };
    final head = '$why —— 这个检索被拦下了，没有发出去。';
    // 用户真的在问一个字（「饕怎么读」「恶字什么意思」）时，给他一条能用的
    // 写法，而不是劈头让他抄整串 —— 那种情况下单字是对的，只是检索词不对。
    if (v == QueryVerdict.single && asksAboutChar(original)) {
      return '$head\n'
          '用户问的是这个字本身（读音 / 意思），不是找书。把检索词写成'
          '「$raw 拼音」或「$raw 什么意思」再搜一次，这样回来的才是字词典，'
          '不是一堆同名小说。';
    }
    final body = original == null || original.trim().isEmpty
        ? '把**书名整串原样**再传一次（例如「恶役少爷怎么可能会是圣女」整串传，'
              '不要传「恶」）。源站与搜索引擎都是按子串匹配的，整串才有意义；'
              '拆成单字只会搜到字典条目。'
        : '用户这一句里给的是「${original.trim()}」，照它**整串原样**传，'
              '不要拆字、不要只取一个字、也不要先解释其中某个字的意思。';
    return '$head\n$body';
  }

  /// 用户是不是在问「这个字怎么读 / 什么意思」。
  ///
  /// 只有这种场景单字检索才成立；否则单字一定是模型把书名拆坏了。
  static bool asksAboutChar(String? userText) {
    final t = (userText ?? '').trim();
    if (t.isEmpty) return false;
    return _kAskCharRe.hasMatch(t);
  }

  /// 只留「有意义字符」：汉字、字母、数字。标点、空白、装饰符全部丢掉。
  static String _meaningful(String s) => s.replaceAll(_kMeaningfulRe, '');
}
