# 耄耋阅读（moyue_reader）

[![License: CC BY-NC 4.0 + No Claude](https://img.shields.io/badge/License-CC%20BY--NC%204.0%20%2B%20No%20Claude-orange.svg)](LICENSE)

一个 Android 阅读器，支持 **小说 / 轻小说 / 漫画 / 文献 / 本地文件 / 听书**。

## 主要功能

- 小说、漫画多源搜索与书架管理（「找书」Tab 多源聚合）
- 统一「书城」：使用与「找书」相同的书源选择器，列出番茄 / 七猫 / 人人、第三方文库、漫画图源与全部启用书源（含登录/可用状态），单源浏览与站内搜索，不聚合；番茄搜索支持书名/曾用名与作者名
- 全量书源搜索兼容层：HTML 高亮与实体清理、曾用名/别名匹配、作者名搜索、JSON 字段名兜底、GBK/UTF-8 与 charset、分页、单源超时隔离、结果去重
- 七猫书城增强（匿名公开接口）：App + 网页搜索合并去重、网页详情/简介/首章试读/相关推荐、章节 VIP 标记（不绕过付费）、网页免费正文兜底与分类页兜底
- AI 找书/扒书失败提示：区分 401/403/404/429/502/503 等状态并给出换源、退避或浏览器打开建议
- 设置 →「第三方文库」分区：账号管理（番茄扫码、禁漫、文库、人人、SF、刺猬猫、书源 Cookie）与文库书城（顶部「全部书城/书源」选择器可切到番茄等全部平台，四个文库平台仍可单独切换）
- 支持 Legado 格式书源与 go-novel-dl 站点适配器
- 本地导入 TXT / EPUB / CBZ / ZIP
- 多种翻页模式、深色 / 浅色主题、沉浸阅读实时电量
- 后台听书：在线 / 系统语音、定时关闭、锁屏控制；修复段切换 `play()` 被残留 `playing` 标志短路导致的「读几句就停」，并加固段尾看门狗（回调丢失/短音频结束也能续读）与后台换章前台连续性
- 漫画阅读：条漫 / 单页 / 双页
- 内置 AI 阅读助手

## 安装

从 [Releases](https://github.com/DRS6767/moyue-reader/releases/latest) 下载最新的 `arm64` APK 安装。

## 构建

```bash
flutter pub get
flutter build apk --release --target-platform android-arm64
```

## 质量门禁

离线检查（不访问书源站）覆盖版本/资产预检、Rust `hanmap_rs` 单元测试与关键 Flutter 源库/回退链测试：

```bash
python tool/quality_gate.py
python tool/quality_gate.py --full   # 发版前跑全部 Flutter 测试
```

本机无 MSVC 链接器时用 `--rust-mode check` 做 Rust 编译检查；Flutter 不在 PATH 或需指定 SDK 时加 `--flutter <path>`。GitHub Actions 配置见 `.github/workflows/quality-gate.yml`，架构边界与发版清单见 `docs/架构决策-混合架构与维护门禁-20261230.md`。

## 许可证

采用 [CC BY-NC 4.0 + NO CLAUDE License](LICENSE)：仅限非商用，需保留署名与许可声明；禁止 Anthropic 及其关联方、Claude 系列产品使用。属于 source-available，非 OSI 认证开源许可证。
