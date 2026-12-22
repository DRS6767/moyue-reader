/// 「视口是不是贴在最新内容上」的判据（纯函数，便于单测）。
///
/// 对话页流式输出时每帧都想把视口拉到最底，但用户上滑看历史时不能拽他。
/// 分界线就是这个函数：下方剩余可滚距离 ≤ [kStickSlack] 视为贴底。
///
/// 为什么不是 `pixels >= maxScrollExtent`：
///  - 内容不足一屏时 `maxScrollExtent == 0`、`pixels == 0`，两者相等；
///    但一旦列表被 `padding` 撑出一点（底部 12dp），`pixels` 会停在
///    `maxScrollExtent` 上，`>=` 也成立 —— 真正的问题在别处：Bouncing 滚动物理
///    允许 `pixels` 超过 `maxScrollExtent`，回弹途中会连续误判。
///  - `extentAfter` 在回弹与越界时都被夹在合法区间，读数稳定。
///
/// 为什么留 28dp：`jumpTo` 之后封面卡、代码块这些异步定高的内容还会再长几像素，
/// 停在「差 3~5dp」是常态；不留余量会让跟随状态在最后一屏反复开关，
/// 小圆钮一明一灭。
library;

/// 判定为贴底的容差（逻辑像素）。
const double kStickSlack = 28;

/// 下方剩余可滚距离 → 是否贴底。
///
/// 负数（越界回弹）也算贴底：那时用户手还按在底部往上拖，
/// 松手就回去了，这时把跟随关掉反而会让内容停住不动。
bool sticksToBottom(double extentAfter, {double slack = kStickSlack}) {
  return extentAfter <= slack;
}
