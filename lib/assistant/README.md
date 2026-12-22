# lib/assistant/ · 目录契约

> 这是 AI 助手（C 端对话面板）的**独立模块**。目标：完全解耦，最小侵入旧业务。

## 依赖方向（单向，禁止回环）

```
ui/  ──▶  core/  ──▶  tools/  ──▶  bridge/  ──▶  (旧) AppState / ReaderPage / lib/lit
                         ▲
              config/ ───┘
```

| 层 | 允许 import | 严禁 import |
|---|---|---|
| `ui/` | `core/` `bridge/` `config/` `tools/` `../core/*`（设计令牌） | 旧业务页 |
| `core/` | `config/` `tools/` `bridge/` `./*` | 旧业务页、`../ui/` |
| `tools/` | `bridge/` `search/` `./tool.dart` `../config/` | 旧业务页、`../ui/` |
| `bridge/` | **旧代码**（`../data/app_state.dart`、`../lit/*`、`../main.dart`）、`../tools/tool.dart` | `../ui/` |
| `search/` | `../../lit/*`、`../../core/native.dart`、`../tools/tool.dart` | 旧 UI |

## 旧代码只碰这三处（全部是「新增」，没有「修改」）

| 文件 | 改了什么 | 行数 |
|---|---|---|
| `lib/ui/reader_page.dart` | 末尾新增 `_ReaderOpsImpl extends ReaderHostOps`（转发类）；`initState` 加 `attach`、`dispose` 加 `detach`；字段区加 1 行 `_assistantOps`；`_rebuildUnderlines()` 后加 `_assistantRelayout()`（3 行，等价于「排版」面板里的 `apply`）；段落长按菜单加 1 个「AI」按钮；底栏加 1 个「AI」项；新增 `_openParaAi` / `_openChapterAi` 两个入口方法 | +约 210 |
| `lib/ui/settings_page.dart` | 新增一个 `SettingsSection('AI 助手')`（2 行入口）；v1.26.0 原「AI 写作（实验性）」整段已删除，提示词迁入 `config/writing_presets.dart` | +14 |
| `lib/main.dart` | `Future.wait` 里加 3 行初始化（`ProfileStore` / `SessionStore` / `AssistantPrefs`） | +6 |

**零 method body 改动**：`_load` / `_go` / `_turn` / `_gotoPage` / `_openToc` / `_addBookmark` /
`_persistNow` / `updateSettings` 全部原样调用，没有一行被改。

## 三个铁律

1. **不改旧方法体**：阅读器/书架的已有实现一行不改，只加 public 转发方法。
2. **不引第三方依赖**：全部 dart:io + flutter。LLM 走 `dart:io HttpClient`。
3. **可回退**：删除 `lib/assistant/` 并还原上面 3 处集成点，App 立即回到「AI 写作」状态。

## 工具清单

见 `docs/AI助手-方案与架构.md` 第 5 节。共 **32 个工具**（有单测守名字唯一性与 schema 合法性）：

| 组 | 数量 | 覆盖 |
|---|---|---|
| 阅读器导航 | 10 | 翻页 ×2 / 换章 ×2 / 跳章 / 跳页 / 跳位置 / 开目录 / 回上次进度 / 查书籍信息 |
| 阅读器设置 | 4 | 字号 / 行距 / 翻页模式 / 字体（明确返回不支持，不假装成功） |
| 书签批注 | 5 | 加书签 / 写批注 / 列笔记 / 删书签 / 删批注 |
| 阅读进度 | 3 | 记录进度 / 标记已读 / 标记在读 |
| 书架 | 8 | 搜索 / 书籍信息 / 导入 / 删除 / 排序 / 设进度 / 历史 / 换外观 |
| 搜书下载 | 2 | `search_books`（只返回书单）/ `download_book`（用户确认后才下） |

## 默认接口

不填任何配置也能用：`FreeSources.direct` 预置 4 档公益免费源（首要 apiaifree）。
设置页顶部**常驻**不稳定性提示，明确建议用户换成自己的 API；对话页同一提示可关闭。
依据与实测数据见 `docs/免费源.md`。
