/// 动效层统一入口：共享元素转场 / 错峰入场 / 数字滚动。
///
/// 三者都只读 [AppleMotion] 里的令牌（时长、曲线、弹簧、错峰步长），
/// 也都统一尊重系统的「减弱动态效果」。页面按需 import 其中一个文件即可，
/// 这个 barrel 只是为了「不想记文件名」的场景。
library;

export 'apple_motion.dart';
export 'rolling_number.dart';
export 'shared_element.dart';
export 'stagger.dart';
