// 简 → 繁 转换（v1.26.41）。
//
// 和 [T2S] 镜像：那个把繁体读成简体，这个把简体显示成繁体。
// 词表来自 OpenCC 的 ST 表，产物见 `s2t_data.dart`（生成脚本 `tool/gen_s2t.py`）。
//
// 两条与 T2S 不同的坑：
// 1. 简→繁是一对多（发 → 發/髮、干 → 幹/乾），单字表只给首候选，
//    「头髮」「乾淨」这类靠 9823 条例外词组纠正 —— 所以词组优先这一层不能省。
// 2. 对已经是繁体的原文跑这个只会有零星误伤（繁体字不在单字表的 key 里），
//    但词组表里有锁定条目（`皇后:皇后`），正是用来挡住单字层误判的。
//    调用方仍应先判方向，别拿繁体原文往这里送 —— 见 `TextVariant.toTarget`。
import 'han_map.dart';
import 'han_native.dart' as native;
import 's2t_data.dart';

/// 简→繁 转换器。首次调用时解析词表，之后全进程复用。
///
/// 【Rust 加速】同 [T2S]：Android 上 `convert` 走 `libhanmap.so`，其它平台
/// 自动回退纯 Dart。简→繁的词组表最大（7.8 万条），长章在纯 Dart 里要
/// 30ms 量级，原生实现是这一条的主要收益点。
class S2T {
  S2T._();

  static final HanMap _map = HanMap(
    charsRaw: kS2TChars,
    phrasesRaw: kS2TPhrases,
    maxPhraseRaw: kS2TMaxPhrase,
  );

  /// 词表是否已就绪（测试用）。
  static bool get ready => _map.ready || native.nativeReady;

  /// 预热词表：繁体模式是用户手动开的，进阅读页时先付掉解析开销。
  static void warmUp() {
    native.nativeWarmUp();
    if (!native.nativeReady) _map.warmUp();
  }

  /// 词表规模（单字 / 词组），测试与诊断用。
  static (int, int) get size => _map.size;

  /// 把 [text] 里的简体字转成繁体。
  ///
  /// 与 [T2S.convert] 同样的契约：没改动时原样返回同一个对象。
  static String convert(String text) {
    final nativeOut = native.nativeS2TConvert(text);
    if (nativeOut != null) return nativeOut;
    if (native.nativeReady) return text;
    return _map.convert(text);
  }
}
