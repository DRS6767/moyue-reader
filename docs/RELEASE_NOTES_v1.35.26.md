# 耄耋阅读 v1.35.26（versionCode 502）— 朗读、视觉与高频路径打磨

> 基线：v1.35.25+501（`9635faf`）。本次只改有回归测试覆盖的路径，未调整网络协议、书源数据与存储格式。

## 朗读与听书
- 断句：长句优先在逗号、顿号等自然停顿处折句；连续标点与闭引号归属前句；避开时间、千分位与 UTF-16 代理对，原文高亮坐标不变（`lib/tts/split.dart`）。
- 首播：内置在线音色不再等待远端音色列表；合并并发初始化与刷新，防止旧请求覆盖切换后的音源或手选音色（`lib/tts/tts_service.dart`）。
- 听书面板：突出播放、前后章与 ±15 秒；倍速、音色、定时直达对应设置；补齐读屏语义与 44dp 热区，适配小屏和大字号（`lib/ui/listen_panel.dart`）。
- 悬浮听书操作：改进防误触、边界与无障碍（`lib/ui/listen_floating.dart`）。

## 性能与视觉
- 分页：复用相邻页原文边界，正常 P 页的偏移查询由 2P−1 降至 P 次，异常时回退重新查询，分页结果不变（`lib/ui/paging.dart`）。
- 书架：筛选按需匹配、已排序时跳过排序、进度比例每本只算一次；筛选候选快照复用（`lib/shelf/shelf_view.dart`、`lib/ui/shelf_page.dart`）。
- 主题：统一标题、正文、说明字阶、分组卡片与列表留白，保留自定义色板与深浅色（`lib/core/theme.dart`）。
- 目录搜索：长目录定位与高亮同步改进（`lib/ui/toc_search_pane.dart`）。
- 动效：`StaggerItem` 仅在进度变化时重建，运行中开启"减弱动态效果"直接落位（`lib/ui/motion/stagger.dart`）。

## 搜索
- 相关度排序：书名号 `《》` 内按完整书名精确命中优先，书名前缀与作者分不再反超完整书名；保留源权重与到达顺序兜底（`lib/ui/search_result_index.dart`）。

## 验证
- `dart analyze lib test`：无 error。
- 定向回归：`search_relevance_sort_test`、`speech_grouping_test`、`paging_offsets_test`、`tts_service_startup_test`、`listen_controls_layout_test` 全部通过。
- 未纳入：搜索页的大规模交互改写因未完成且无法编译，已回退到 v1.35.25 实现，不随本版发布。

## 版本
- `pubspec.yaml` / `lib/core/version.dart` / `android/local.properties` → `1.35.26+502`。
