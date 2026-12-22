// 繁 → 简 转换（v1.26.37）。
//
// 只给「读」用：把正文送去排版 / 朗读之前过一遍，不落盘、不改原始章节内容。
// 引擎在 [HanMap]（同一个算法简→繁也在用），这里只挑繁→简那套词表。
//
// 方向选择、开关语义见 `text_variant.dart`：默认显示简体，用户在设置里
// 打开「繁体显示」后才转另一头。
import 'han_map.dart';
import 'han_native.dart' as native;
import 't2s_data.dart';

/// 繁→简 转换器。首次调用时解析词表，之后全进程复用。
///
/// 【Rust 加速】Android 上打包了 `libhanmap.so`，`convert` / `mayContain`
/// 走原生实现（词表在 .so 内解析一次，长文快一个数量级）。其它平台
/// （iOS / 桌面 / `flutter test`）加载不到 .so，自动回退下面的纯 Dart，
/// 行为与以前完全一致 —— 见 `han_native.dart` 的降级设计。
class T2S {
  T2S._();

  static final HanMap _map = HanMap(
    charsRaw: kT2SChars,
    phrasesRaw: kT2SPhrases,
    maxPhraseRaw: kT2SMaxPhrase,
  );

  /// 词表是否已就绪（测试用）。
  static bool get ready => _map.ready || native.nativeReady;

  /// 预热词表。进阅读页前调一次，避免首屏那几个字里现解析 3700 条。
  static void warmUp() {
    native.nativeWarmUp();
    if (!native.nativeReady) _map.warmUp();
  }

  /// 词表规模（单字 / 词组），测试与诊断用。
  static (int, int) get size => _map.size;

  /// 把 [text] 里的繁体字转成简体。
  ///
  /// 整段没有任何可转换字符时**原样返回同一个对象**，调用方可用 `identical`
  /// 判定「没变」，从而跳过重排 / 重新朗读。
  static String convert(String text) {
    // 原生返回 null = 未改变，原样返回入参对象（保持 identical 语义）。
    final nativeOut = native.nativeT2SConvert(text);
    if (nativeOut != null) return nativeOut;
    if (native.nativeReady) return text;
    return _map.convert(text);
  }

  /// 这段文字里有没有可能被转换的字（不分配、不建缓冲）。
  ///
  /// 全文搜索的逐章粗筛用它：简体正文占绝大多数，没有可转字就不必逐行
  /// 再做一次繁简比对。
  static bool mayContain(String text) {
    final nativeOut = native.nativeT2SMayContain(text);
    if (nativeOut != null) return nativeOut;
    return _map.mayContain(text);
  }
}
