/// 语速 / 音调的统一范围。
///
/// 以前这些数字散落在「文字转语音」滑块、听书面板、TtsService、
/// TtsAudioHandler 和 Edge SSML 映射五处，只改一处就会出现
/// 「滑块拖得动，却被下一层 clamp 回去」的假调节。现在一律从这里取。
///
/// 最终写进 SSML 的百分比 / Hz 由 `EdgeSpeechClient.prosody` 负责，
/// 这里只管用户可见的倍率与取值边界。
library;

class SpeechRange {
  const SpeechRange._();

  /// 语速 0.5× ~ 4.0×。
  /// 听书靠播放器 `setSpeed`（不重合成），导出则写进 SSML rate；
  /// 两条链路共用这个上限。
  static const double minRate = 0.5;
  static const double maxRate = 4.0;

  /// 音调 0.2 ~ 2.2（1.0 是原音）。
  /// 原来只有 0.6~1.8，而且对应 SSML 仅 -8~+16Hz，几乎听不出差别；
  /// 现在两端都能明显听出低沉 / 尖细（约 -48~+72Hz）。
  static const double minPitch = 0.2;
  static const double maxPitch = 2.2;

  /// 滑块档位：语速步长 0.1×，音调步长 0.05，比原来的 12 档细得多。
  static const int rateDivisions = 35;
  static const int pitchDivisions = 40;

  /// 听书面板的快捷倍速档（横向可滚），一直排到极速档。
  static const List<double> ratePresets = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.25,
    2.5,
    2.75,
    3.0,
    3.5,
    4.0,
  ];

  static double clampRate(double v) => v.clamp(minRate, maxRate);
  static double clampPitch(double v) => v.clamp(minPitch, maxPitch);
}
