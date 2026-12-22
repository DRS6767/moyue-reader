/// 翻页模式档位与旧值迁移。
///
/// 档位（5 档）：
/// ```
/// 0 上下滚动   1 左右滑动   2 左右覆盖   3 无动画   4 书本翻页
/// ```
///
/// **迁移**：老版本存过 4 = 仿真翻页、5 = 书本翻页。仿真翻页已删，4 现在就是
/// 「书本翻页」，旧值 5 收敛到 4 —— 两者都是仿真类动画，观感上不算跳档。
/// 越界值仍收敛到 4，不能崩、不能跳回 0 档（0 是上下滚动，会突然变成滚动模式，
/// 观感上是「设置被重置」）。
library;

/// 上下滚动。
const int kPageModeScroll = 0;

/// 左右滑动（平移）。
const int kPageModeSlide = 1;

/// 左右覆盖。
const int kPageModeCover = 2;

/// 无动画。
const int kPageModeNone = 3;

/// 书本翻页（原版 harism/android_page_curl：单页右页卷曲 / 平板摊开成书，
/// 见 reader/page_turn/book_curl_view.dart）。
const int kPageModeBook = 4;

/// 现存档位数。UI 的胶囊列表按它取。
const int kPageModeCount = 5;

/// 把任意落盘值收敛到合法档位。
///
/// · 负数 → 1（左右滑动）；
/// · 越界（≥ 5，含老版本的 5=书本翻页）→ 4，保持「动画翻页」观感；
/// · 其余原样返回。
int normalizePageMode(int raw) {
  if (raw < kPageModeScroll) return kPageModeSlide;
  if (raw >= kPageModeCount) return kPageModeBook;
  return raw;
}