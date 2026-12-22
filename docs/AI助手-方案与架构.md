# AI 助手（C 端对话面板）· 方案与架构

> 目标：把现有「AI 写作」整体替换为**内置 AI 对话面板**——一句话既聊天、找书下载，又直接控制阅读器全部原生操作。
> 硬约束：**严禁重构、大面积改动**原有书架 / 本地阅读器 / 文件打开 / 阅读设置核心逻辑；新增代码全部独立目录，旧代码只加「对外可调用接口」薄适配层。
>
> 本文是需求第五项点名的交付物（选型评估 + 解耦方案 + 集成点位），代码分批落地见文末「落地批次」。

---

## 0. 一句话结论

**不引入 MCP、不嵌入 Go 二进制、不跑 JS 运行时。** 用 **Dart 原生 Function Calling（OpenAI tools 协议）+ 全局桥接层（ReaderBridge / AppBridge）** 实现。原因后文第 2 节逐条对比。

新增代码全部落在 `lib/assistant/`（新目录），旧代码改动只有 **3 个点位、合计约 150 行适配**：
1. `lib/ui/reader_page.dart`：加一个 `ReaderOps` 适配器（把命令映射到已有私有方法）+ attach/detach 各一行。
2. `lib/ui/settings_page.dart`：「AI 写作」入口改成「AI 助手」入口（换一个 `MaterialPageRoute`）。
3. `lib/main.dart`：初始化 `AssistantConfigStore`（1 行，与现有 `AiConfigStore.load(dir)` 并排）。

---

## 1. 现状盘点（决定「复用什么」）

| 能力 | 现有实现 | 结论 |
|---|---|---|
| OpenAI 兼容 LLM 客户端（流式 SSE） | `lib/ai/llm_client.dart`（`complete` / `stream` / `ping`） | **扩**：加 tools 协议与 tool_calls 解析，保留旧方法不动 |
| 接口配置持久化 | `lib/ai/ai_config.dart`（`AiConfigStore`，落 `ai_config.json`） | **新增多档案层**，旧的单配置保留兼容 |
| 书架 / 书签 / 划线 / 进度 全量操作 | `AppState`（`addToShelf` / `removeFromShelf` / `toggleBookmark` / `bookmarksOf` / `touch` / `shelf` / `history` / `updateSettings` / `setThemeMode` …） | **零改动复用**，只读包装成 `AppBridge` |
| 多源搜书 / 下载（镜像、断点续传、类型闸门、重试） | `lib/lit/`（`LitRepo` + `libgen/gutenberg/standardebooks/arxiv/crossref/scihub` 六源） | **复用**，补 Z-Library / Anna's Archive 两个适配器 |
| 下载完成后入库 | `AppState.importLocalFile(PickedFile)` | **零改动复用** |
| 本地文件打开 / 解析（TXT/EPUB/CBZ） | `lib/data/importer.dart` | **零改动复用** |
| 阅读器翻页 / 跳章 / 目录 / 设置面板 | `ReaderPage` 私有方法（`_go` / `_load` / `_gotoPage` / `_openToc` / `_openStyle`） | **只加适配器**，内部实现一行不改 |
| 阅读设置全局态 | `ReaderSettings` + `app.updateSettings` | **零改动复用** |
| 设计令牌 | `lib/core/ios27.dart`（`AppColors` / `T` / `Ios27Radii` / `IosIcons`） | 新 UI 全部走令牌，深浅色自动跟随 |

结论：**需求里 80% 的「能力」项目里已经有了**，缺的是「一层让 LLM 能调用的工具编排 + 一个对话 UI」。

---

## 2. 方案选型评估（MCP / CLI / Go 二进制 / JS MCP）

### 2.1 候选方案逐条对比

| 方案 | 是什么 | 移动端代价 | 结论 |
|---|---|---|---|
| **A. Dart 原生 Function Calling** | LLM 返回 `tool_calls`，Dart 直接分发到本地函数 | 零额外依赖、零进程、零二进制 | ✅ **采用** |
| **B. MCP（Model Context Protocol）** | 独立 MCP server 进程，App 作为 MCP client 通过 stdio/SSE 通信 | 需常驻子进程；Android 上 Flutter 无法 fork 受控子进程（`Process.start` 在 release 里被杀后台、无稳定 supervisor）；需自带 runtime | ❌ 不适合 C 端单体 App |
| **C. CLI 子进程** | 打包一个命令行程序，`Process.run` 调用 | Android APK 只能带 `lib*.so`，可执行文件放 `assets` 无法直接 exec（无执行权限目录 + SELinux）；进程管理、超时、僵尸回收全要自己写 | ❌ 高成本低收益 |
| **D. Go 二进制嵌入（gomobile / FFI）** | Go 编译成 `.aar`/`.so`，Dart 走 FFI 或 MethodChannel | gomobile 绑定生成 Java 胶水，需 CGO 与 NDK 全链；每个 ABI 多 8~15MB；调试困难；**但**若「搜书下载」的重活确需 Go，才值得 | ⚠️ 仅当确有大计算量时才考虑，本项目不需要 |
| **E. 移动端 JS MCP** | 在 `flutter_js`(QuickJS) 里跑 JS 版 MCP client | QuickJS 无 Node API（无 `child_process`/`net`/`fs`），主流 MCP SDK 依赖 Node 内置模块 → 大量 polyfill 也跑不起来；`flutter_js` 只适合纯计算脚本 | ❌ 坑最深 |
| **F. 复用现有 `flutter_js` 跑工具脚本** | 用 QuickJS 跑书源 JS 规则 | 项目已有（`lib/data/js_engine.dart`），但那是**书源规则**不是 LLM 工具 | 与本需求无关 |

### 2.2 为什么 A 是唯一合理路线

1. **协议就是 HTTP。** OpenAI 兼容接口的 tools/function calling 是纯 JSON over HTTPS，`dart:io HttpClient` 直接发，一个依赖都不用加。
2. **零进程。** 所有工具都是**当前进程内的 Dart 函数**，直接读写 `AppState`、直接操作 `ReaderPage`——这正是「AI 全量控制阅读器」需要的**同进程内存态**。任何跨进程方案（MCP/CLI）都拿不到阅读器的实时私有状态（当前页、当前章、滚动偏移）。
3. **体积零增长。** 现有 APK 27.9MB；方案 B/C/D 最少 +8MB（Go）到 +20MB（Node runtime）。
4. **可测。** 工具分发是纯 Dart，可写单测逐条钉死（见 `test/assistant_tools_test.dart` 规划）。

### 2.3 「如果将来一定要 MCP」的预留

`assistant/tools/tool.dart` 的工具描述用**标准 JSON Schema**（与 MCP `inputSchema` 同构）。若未来要同时对接 MCP server，只需再加一个 `McpToolAdapter implements Tool`（把远端 `tools/list` 映射成本地 `Tool`），**上层 Agent 循环与 UI 完全不用改**。这就是选 A 但不锁死架构的原因。

---

## 3. 严格解耦：目录结构

```
lib/assistant/                     ← 全新目录，旧代码零依赖它（除了 3 个集成点）
├── assistant.dart                 ← 唯一对外 barrel（旧代码只 import 这一个）
├── README.md                      ← 目录契约（谁能 import 谁）
├── config/
│   ├── profile.dart               ← AiProfile 模型（baseUrl/apiKey/model/temperature/ctxLimit）
│   ├── profile_store.dart         ← 多档案持久化（profiles.json，密钥只落本地）
│   ├── free_sources.dart          ← 内置免费源表（默认预置 4 档 + 受限源说明 + 提示文案）
│   └── ui_prefs.dart              ← 界面偏好（提示条是否已关、上次会话）
├── core/
│   ├── llm_fc.dart                ← OpenAI 兼容 + tools 协议（流式 + tool_calls 聚合）
│   ├── agent.dart                 ← Function Calling 主循环（闲聊/找书/控制 三分类）
│   ├── session.dart               ← 会话模型（消息、工具调用记录）
│   ├── session_store.dart         ← 会话历史落盘（sessions/*.json）
│   └── quick_ask.dart             ← 一次性速问（阅读内嵌 AI 用，不带工具、不进会话）
├── bridge/
│   ├── reader_bridge.dart         ← 阅读器桥（命令模型 + 注册表 + 状态快照）★旧代码只碰这个
│   ├── app_bridge.dart            ← 书架/书签/进度/设置桥（薄包装 AppState，零改旧代码）
│   └── reader_ops.dart            ← ReaderOps 抽象接口（reader_page 实现它）
├── tools/
│   ├── tool.dart                  ← Tool 抽象 + JSON Schema + OpResult
│   ├── reader_tools.dart          ← 一、导航 二、设置 三、书签批注 五、进度（阅读器域）
│   ├── shelf_tools.dart           ← 四、书架管理
│   └── search_tools.dart          ← 三、搜书下载（复用 lib/lit + 补 zlib/annas）
├── search/
│   ├── book_search_service.dart   ← 多源聚合（包 LitRepo + zlib/annas），书单卡片数据
│   ├── zlib_source.dart           ← Z-Library 适配器（镜像探测 + 登录态）
│   └── anna_source.dart           ← Anna's Archive 适配器
├── ui/
│   ├── chat_page.dart             ← 对话面板（流式气泡 + 工具轨迹 + 书单卡片 + 历史会话）
│   ├── settings_page.dart         ← AI 设置（多档案切换 / 温度 / 上下文 / 连通测试 / 免费源提示）
│   ├── widgets/
│   │   └── assistant_widgets.dart ← 提示条、PanelCard、工具轨迹、书单卡、下载进度、确认弹窗
│   └── embedded/
│       └── inline_ai_sheet.dart   ← 四、阅读内嵌 AI（段落概括/翻译/解析/写批注 + 整章总结答疑）
```

### 3.1 依赖方向（单向，禁止回环）

```
ui/ ──▶ core/ ──▶ tools/ ──▶ bridge/ ──▶ (旧) AppState / ReaderPage / lib/lit
                 ▲
        config/ ─┘
```

- `bridge/` 是**唯一**允许 import 旧代码（`../data/app_state.dart`、`../lit/lit_repo.dart`、`../main.dart`）的层。
- `ui/`、`core/`、`tools/` **严禁** import 旧业务目录，只依赖 `bridge/`。
- 旧代码（`reader_page.dart` 等）**只许** import `assistant/bridge/reader_bridge.dart` 与 `assistant/assistant.dart` 的初始化函数。

---

## 4. 集成点位清单（旧代码到底改哪几行）

### 4.1 阅读器 `lib/ui/reader_page.dart`（约 +110 行，全部是新类，不改任何已有方法体）

在 `_ReaderPageState` 里：

```dart
late final _ReaderOpsImpl _ops = _ReaderOpsImpl(this);

@override
void initState() {
  super.initState();
  // ...原有代码不动...
  ReaderBridge.instance.attach(_ops);   // ← 新增 1 行
}

@override
void dispose() {
  ReaderBridge.instance.detach(_ops);   // ← 新增 1 行
  // ...原有代码不动...
}
```

文件末尾新增一个**独立类**（不改类体）：

```dart
/// 只做「命令 → 已有私有方法」的映射。不含业务逻辑，不含状态机。
class _ReaderOpsImpl implements ReaderOps {
  _ReaderOpsImpl(this._s);
  final _ReaderPageState _s;

  @override
  ReaderState? get state => _s._snapshotForBridge();   // 1 个新 getter

  @override
  Future<OpResult> handle(ReaderCommand c) async {
    switch (c.method) {
      case 'nextPage':  _s._turnPublic(1);  return OpResult.ok('已翻到下一页');
      case 'prevPage':  _s._turnPublic(-1); return OpResult.ok('已翻到上一页');
      case 'nextChapter': _s._goPublic(1); ...
      // ...共 ~15 条，每条 1~3 行
    }
  }
}
```

> `_s._snapshotForBridge()` / `_turnPublic` / `_goPublic` 等是**新增的 public 转发方法**（1 行 body 转发到已有 `_snapshot` / `_turn` / `_go`）。**已有方法的实现体一个字不改。**

### 4.2 设置页 `lib/ui/settings_page.dart`（约 ±6 行）

把「AI 助手（实验性）」分组的 3 行替换为 2 行入口（`AssistantChatPage` / `AssistantSettingsPage`），旧 `AiWorkbenchPage` / `AiSettingsPage` 保留不删（可回退）。

### 4.3 启动 `lib/main.dart`（+2 行）

```dart
await Future.wait<void>([
  // ...原有...
  AiConfigStore.instance.load(dir),
  AssistantConfigStore.instance.load(dir),   // ← 新增
  AssistantSessionStore.instance.load(dir),  // ← 新增
]);
```

### 4.4 亮度（可选，原生新增 1 个 channel 分支）

`android/.../MainActivity.kt` 的 `configureFlutterEngine` 里注册 `moyue/assistant`，处理 `setBrightness` 一个 case（5 行）。不注册也行，`assistant_native.dart` 会降级成「应用内遮罩」。**完全新增，不动既有 channel。**

---

## 5. 工具清单（LLM 可调用的函数）

三类意图由 system prompt + 工具集自然区分，Agent 不需要额外分类器：闲聊时模型不调工具；找书时调 `search_books`；控制阅读器时调 `reader_*`。

### 5.1 阅读导航（reader_tools）
`reader_next_page` / `reader_prev_page` / `reader_goto_chapter(index|name)` / `reader_open_toc` / `reader_prev_chapter` / `reader_next_chapter` / `reader_goto_page(page)` / `reader_goto_position(ratio)` / `reader_resume_last` / `reader_book_info`

### 5.2 阅读设置（reader_tools / app 级，未开阅读器也可用）
`reader_set_font_size(size|delta)` / `reader_set_line_height(v|delta)` / `reader_set_page_mode(scroll|slide|cover|none|curl|flip)` / `app_set_theme(light|dark|system)` / `reader_set_font(family)` / `app_set_brightness(percent)`

### 5.3 书签批注（reader_tools）
`reader_add_bookmark` / `reader_remove_bookmark` / `reader_add_note(text)` / `reader_list_notes` / `reader_delete_note(id)`

### 5.4 书架（shelf_tools）
`shelf_search(keyword)` / `shelf_import(pick)` / `shelf_delete(title)` / `shelf_sort(recent|title|author|progress|updated)` / `shelf_set_progress(title,chapter)` / `shelf_history`

### 5.5 进度（reader_tools）
`reader_record_progress` / `reader_resume_last` / `reader_mark_read(title)` / `reader_mark_reading(title)`

### 5.6 搜书下载（search_tools）
`search_books(query, source?)` → 返回书单（UI 渲染卡片，**不直接下**）
`download_book(hitId)` → 用户确认后下载 → 自动 `importLocalFile` 入库
`book_qa(question)`（可选 RAG：对当前书正文片段问答）

> 每个工具返回 `OpResult{ok, message, data}`。`message` 是给用户看的一句话反馈（"已翻到第 12 页 / 共 340 页"），失败给**可读错误**（"阅读器未打开，请先在书架打开一本书"）。

---

## 6. 异常兜底矩阵

| 场景 | 兜底 |
|---|---|
| 网络失败 / LLM 超时 | `LlmFcClient` 30s 连接超时 + 5min 总超时；失败气泡 + 一键重发；不阻塞 UI |
| 镜像失效 | `lib/lit` 已有镜像轮换；Z-lib/Anna 适配器同样「按顺序试，首个通即用」，全失败给「当前镜像均不可用，稍后再试」 |
| 账号异常 / 未登录 | 下载前查登录态，缺登录返回 `OpResult.fail('需要登录 Z-Library 才能下载，请在设置里登录')`，UI 弹登录入口 |
| 配额用尽 | 抓响应体里的 `daily limit` / `quota` 关键词（`LitNet._hintFromHtml` 已有），转成「今日下载额度已用尽」 |
| 存储权限不足 | 写盘 `catch` → 「存储空间不足或无写入权限」 |
| 阅读器操作失败（未开书） | `ReaderBridge.dispatch` 在 `_ops == null` 时直接返回可读错误，不抛异常 |
| 工具参数非法 | `Tool.parse` 校验必填/类型，返回 `OpResult.fail('参数缺失：chapter')`，模型可自我纠正重试 |

---

## 7. 安卓打包 / 嵌入 / 进程管理方案

- **打包**：与现有完全一致，`flutter build apk --release --target-platform android-arm64 -Parm64Only`（必须走 flutter 命令，图标 tree-shaking）。本次新增**纯 Dart 代码，无原生依赖、无 ABI 变化、无体积跳变**（预计 +150~300KB Dart）。
- **嵌入**：无嵌入。所有工具在本进程内。
- **进程管理**：无子进程。下载复用 `lib/lit` 的现有 `HttpClient`（单例连接池），不新开 isolate（下载是 IO-bound，Dart 单线程 + 事件循环足够；`LitNet` 已实测）。
- **如果未来上 Go（方案 D）**：gomobile 产出 `.aar` 放 `android/app/libs/`，`build.gradle` 加 `implementation fileTree(dir:'libs', include:['*.aar'])`；Dart 侧用 `MethodChannel` 调用（**不要 FFI**，FFI 需手写符号绑定且跨 ABI 易错）。多 ABI 各 +8~15MB，届时需 `--split-per-abi`。**当前不启用。**

---

## 8. 落地批次

| 批次 | 内容 | 状态 |
|---|---|---|
| **P0** | 本方案文档 + `lib/assistant/` 目录契约 | ✅ 本次 |
| **P1** | 对话底座（多档案配置 / llm_fc / session 持久化）+ 对话 UI + 设置页 | ✅ 本次 |
| **P2** | ReaderBridge / AppBridge + 全部阅读器/书架/书签/进度工具（~25 个） | ✅ 本次 |
| **P3** | 搜书下载（zlib / annas 适配器 + 书单卡片 + 下载弹窗 + 入库） | ✅ 本次（代码；zlib/annas 需真实登录态联调） |
| **P4** | 阅读内嵌 AI（段落 AI 菜单 / 整章总结答疑） | ✅ 本次（段落菜单 + 底栏「AI」） |
| **P5** | 单测 + 打包验收 | ✅ 41 条新单测；全量 993 通过 / 1 skip（v1.26.0；旧 AI 写作测试段已迁为专家预设测试） |

---

## 8.1 默认接入免费源（用户指定）

首次启动**不需要用户填任何东西**就能聊。依据 `docs/免费源.md`（2026-12-02 逐条绕过
本机网关直连实测），`FreeSources.direct` 预置 4 档档案，首选排第一并设为 active：

| 档案名 | Base URL | Key | 模型 | 实测 |
|---|---|---|---|---|
| **apiaifree（免费）** ← 首选 | `https://api.apiaifree.com/v1` | `free` | `free-ai` | 100/S · 0.9~1.9s |
| Kilo 免费路由 | `https://api.kilo.ai/api/openrouter/v1` | 无 | `kilo-auto/small` | 96/S · 1.2s |
| llm7.io（免费档） | `https://api.llm7.io/v1` | 无 | `codestral-latest` | 57(C) · 0.3~1.9s |
| pollinations | `https://text.pollinations.ai/openai` | 无 | `openai-fast` | 100/S · 3.9s |

**为什么不预置** Kepler/OVH（实测 429 / 45s 超时）、AI Horde（众包排队 30s+）、
OpenRouter（要自己注册拿 key）：这三档放进默认档案只会让用户第一次点发送就失败。
它们列在设置页「还有这些源（需自备 / 受限）」里，用户想用可以一键加成档案，但**不默认选中**。

**不稳定性提示**（用户明确要求「提醒用户建议使用个人的其他 API」）：
- 文案集中在 `FreeSources.instabilityNotice`，含「建议」+「自己的 API」两个要素（有单测守）；
- **设置页顶部常驻，不可关闭**——那里是配置唯一入口，提示消失用户就再没机会知道免费源会挂；
- 对话页顶部同样显示，可点 × 关掉（写进 `prefs.json` 的 `banner_dismissed`），
  但 `ProfileStore.allIsFreeSource` 为 false（用户加了自己的档案）时整体不显示；
- 设置页还提供「一键加回内置免费源」，误删后不用手抄 URL；
- 连通测试的失败分支按状态码给可操作建议（401/403 → 查 key；404 → 地址别带 `/chat/completions`；
  429 → 限流等一会儿或换档案；timeout → 换网络或换源）。

---

## 8.2 实现与文档的差异（以代码为准）

方案演化中做了几处调整，记在这里免得后来人对不上：

| 方案原文 | 实际落地 | 原因 |
|---|---|---|
| `ui/widgets/book_card.dart` + `download_sheet.dart` + `tool_trace_tile.dart` 三个文件 | 合并成 `ui/widgets/assistant_widgets.dart` | 三者互相都要用同一套色板/圆角/确认弹窗，拆开反而互相 import，代码更碎 |
| `ui/embedded/selection_menu.dart` | `ui/embedded/inline_ai_sheet.dart` + 复用阅读页已有的段落长按菜单 | 项目原本就有 `_showParaMenu`（本段听/划线/复制），在里面加一个「AI」按钮即可，不另造选字系统 |
| `native/assistant_native.dart`（亮度 channel） | **未实现** | `moyue/native` 只有 filesDir/分享/选择器，没有亮度；加亮度要动 MainActivity + 调系统 `window.screenBrightness`，属于「侵入旧原生层」。当前用底部 sheet 内嵌，不遮正文，亮度不是必需。留作后续可选 |
| `ReaderOps` 一个接口全包 | 拆成 `ReaderOps`（3 个成员）+ `ReaderHostOps`（10 个原语 + 命令语义） | 命令语义（1 基/0 基、越界、同章判断）能纯 Dart 单测；`reader_page.dart` 里只留转发，几行搞定 |
| 设置类工具依赖阅读器打开 | 阅读器没开也能改字号/行距/翻页模式（落全局设置） | 字号/行距本来就是全局的，强行要求先开书是多余的。只有「换字体」是真的没有后端字段，明确返回不支持 |

---

## 9. 合规声明

本模块的检索与下载能力**仅用于合规书籍检索与个人阅读**。所有检索走公开合法源（LibGen / Gutenberg / Standard Ebooks / arXiv / Sci-Hub 等按各站条款），用户自行对其检索内容与使用行为的合法性负责。模块不含任何破解 DRM、绕过付费墙的实现；Z-Library / Anna's Archive 适配器仅封装各站**公开检索接口**，登录态由用户自备，本 App 不提供、不托管任何账号。
