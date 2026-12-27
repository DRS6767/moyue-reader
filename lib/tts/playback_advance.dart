import 'package:just_audio/just_audio.dart';

/// 句尾容差：位置外推到距结尾 120ms 以内就视为这一句已经播完。
const Duration kSegmentEndTolerance = Duration(milliseconds: 120);

/// 看门狗是否应该推进到下一段（纯函数，状态机单测覆盖）。
///
/// 不能检查 `_player.playing`：just_audio 自然播完后 Dart 侧 `playing`
/// 仍保持 true；更关键的是 Android ExoPlayer 在下一段 `load()` 时被
/// `player.stop()` 重置 playWhenReady 后，Dart 侧 playing 也可能残留 true。
/// 此时 `position` 会按「playing + ready」的公式外推到 duration 并在
/// 结尾停住——旧条件 `if (playing && ps != completed) return;` 会永远
/// 拦住看门狗，表现为「读几句就停下来，进度停在句尾」。只要用户仍想播、
/// 不在暂停/装载/推进中，并且状态到句尾（completed、已记录句尾、
/// 或位置到时长末尾），就必须放行推进，不能依赖那一次可能丢失的
/// processingStateStream 回调。
bool shouldAdvanceSegment({
  required bool desiredPlaying,
  required bool pausedByUser,
  required int loadsInFlight,
  required bool advancing,
  required ProcessingState processingState,
  required Duration? duration,
  required Duration position,
  required bool atSegmentEnd,
}) {
  if (!desiredPlaying || pausedByUser) return false;
  if (loadsInFlight > 0 || advancing) return false;
  if (atSegmentEnd || processingState == ProcessingState.completed) {
    return true;
  }
  if (duration == null || duration <= Duration.zero) return false;
  return position >= duration - kSegmentEndTolerance;
}