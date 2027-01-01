# 耄耋阅读 v1.35.27（versionCode 503）— 搜索输入与空态体验

> 基线：v1.35.26+502。只改 `lib/ui/search_page.dart` 一处，不触碰网络层、书源与存储格式。

## 搜索体验
- **输入法预编辑不联网**：拼音/日文假名还在下划线预编辑阶段时，立即清掉旧结果与旧联想并撤掉待发计时器，选词上屏后才发起在线联想，避免每敲一个字母打一轮书源。
- **上屏补联想**：预编辑字符串被原样提交、文字恰好未变化时（`q == _draft`）仍会补发一次联想；移动光标、切换输入法不会重复触发。
- **清空更彻底**：点击搜索框清空按钮时无条件撤销旧联想与旧结果，并复位草稿；输入框只有空格或预编辑串时也不再残留旧结果。保持焦点，空文本时仍显示历史记录，不失焦跳到热词/发现页。
- **空态可重试**：全部来源成功但零结果时也给出「重新搜索」；漫画无结果新增「重试」，复用原有 `_search` 按原词重跑。
- **保留**：手动停止继续保留已返回结果与计数，不记为失败；自动降级重搜、超时提示与兜底逻辑不变。

## 验证
- `dart analyze lib/ui/search_page.dart`：No issues found。
- 搜索相关 6 个测试文件共 64 项全部通过：`chapter_images_test`、`accounts_bookstore_test`、`manga_search_ui_regression_test`、`search_manga_stream_test`、`search_page_all_sources_test`、`team03_search_ux_deterministic_test`。
- 全量 Flutter 测试 4035 项：1 项为并发加载测试套件时的 `Connection closed before test suite loaded`，单独复跑 `chapter_images_test.dart` 通过。
- Release APK 继续使用调试符号分离，产物与签名校验通过。

## 版本
- `pubspec.yaml` / `lib/core/version.dart` / `android/local.properties` → `1.35.27+503`。
