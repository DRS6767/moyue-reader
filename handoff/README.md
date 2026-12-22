# 耄耋阅读 · 功能集成交接包

> 本文件是给**另一个 AI / 另一个项目的开发者**看的入口。
> 目标：把这个 App 的全部功能，按需移植进一个已有的 Flutter 项目。

---

## 0. 给接手方的元指令（先读这段）

你拿到的是一份**移植说明书 + 源码快照**，不是一份可以整体复制粘贴的代码。

- 这个项目是一个**独立完整的 App**（自带 `main()`、全局单例、底部三 Tab、自有主题）。
  直接把它复制进另一个项目会撞：全局单例名、`MaterialApp`、导航栈、主题系统、Android 包名与 Manifest。
- 正确姿势是**按模块拆走**：每个模块的「纯 Dart 业务层」基本可以整文件复制，
  「页面层」需要按你项目的设计规范重画壳子，「平台层」需要合并 Manifest / Kotlin / 依赖。
- 每个模块都标了**复用度**，先看 [02-功能清单.md](02-功能清单.md) 决定拿哪些，
  再看 [04-集成指南.md](04-集成指南.md) 按阶段做。
- **不要相信任何"看起来自洽"的重写**。这个项目里有几十条踩坑记录（[05-已知坑与不变量.md](05-已知坑与不变量.md)），
  每一条都是线上实际坏过之后修出来的。重写时踩中任意一条，功能就是"跑得起来但坏得很隐蔽"。

---

## 1. 项目一句话

**「耄耋阅读」** —— 一个 Android 优先的 Flutter 小说 / 漫画 / 轻小说阅读器，核心能力是
**书源规则引擎（兼容 Legado 语法）+ 自研本地排版阅读器 + 在线 TTS 听书（整章音频 + 时间轴跟读）**，
外带漫画 5 图源、轻小说文库（wenku8）抓取、离线下载与音频导出。

| 项 | 值 |
| --- | --- |
| 应用名 | 耄耋阅读（曾用名「墨阅」） |
| 包名 / applicationId | `com.moyue.moyue_reader` |
| 当前版本 | `1.23.14+71`（`pubspec.yaml`；设置页显示值来自 `lib/core/version.dart` 的 `kAppVersion`） |
| Flutter / Dart | 3.47.5 / 3.13.4（`sdk: ^3.13.4`） |
| 代码规模 | `lib/` 124 个 dart 文件，**51 761 行**；`test/` 67 个文件，**679 个用例**（`flutter test` 执行 678 项 + 1 项按需跳过） |
| 原生代码 | Kotlin 1 259 行（`android/app/src/main/kotlin/com/moyue/moyue_reader/`） |
| 平台 | 只做了 Android（iOS 未验证，见 04 章的「iOS 缺口」） |
| 静态检查 | `flutter analyze lib test`：**0 error / 0 warning**（仅存量 info） |

---

## 2. 包内文件与阅读顺序

| 顺序 | 文件 | 内容 | 什么时候读 |
| --- | --- | --- | --- |
| 0 | `00-贴给AI的提示词.md` | **可直接复制粘贴的 prompt**（含硬性约束与三个场景简版） | 你要把包转给另一个 AI 时 |
| 1 | `README.md`（本文件） | 全局认知、复用度总表、目录职责 | **必读** |
| 2 | `02-功能清单.md` | 全部功能点 × 源码位置 × 复用度 × 依赖 | **必读**，用来决定拿哪些 |
| 3 | `01-架构总览.md` | 分层、启动顺序、五条数据流、持久化布局 | 动手前读 |
| 4 | `04-集成指南.md` | 分阶段移植步骤、Manifest/依赖、验收标准、最小子集 | **动手时照做** |
| 5 | `03-模块接口参考.md` | 每个类的公开 API 签名、数据结构、调用示例 | 写代码时查 |
| 6 | `05-已知坑与不变量.md` | 60+ 条踩坑记录（现象 / 根因 / 规则） | 出问题必查，重构前必读 |
| 7 | `06-测试与验证.md` | 单测覆盖点、探针工具、构建命令、冒烟清单 | 交付前照做 |
| 8 | `07-书源导入与体检.md` | Legado/异次元规则语法、批量导入链路、体检判定、已知限制 | 动书源/图源时**必读** |
| — | `MANIFEST.txt` | 全量文件清单（路径 / 行数 / 职责一句话） | 找文件时查 |
| — | `源码快照-v1.22.0.zip` | 可运行的完整源码 + 本套文档（2.4 MB） | 要读实现细节时解压 |

> 如果上下文有限：**只读 README + 02 + 04 就能开始动手**，剩下的是查漏补缺。

---

## 3. 三个必须先知道的架构决策

这三点决定了整个项目的形状，不认同它们就没法照着搬。

### 3.1 全局单例，没有依赖注入

`lib/main.dart` 里用 `late final` 声明了 6 个全局对象，任何地方 `import '../main.dart'` 直接用：

```dart
late final AppState app;        // 书架 / 设置 / 书签 / 划线 / 缓存索引（ChangeNotifier）
late final SourceRepo sources;  // 小说书源：搜索、详情、目录、正文、漫画页
late final TtsService tts;      // 听书门面（ChangeNotifier，内部包 TtsAudioHandler 前台服务）
late final OfflineCenter offline; // 批量下载正文 / 批量合成音频 / 导出
late final WenkuRepository wenku; // 轻小说文库
late final MangaRepository manga; // 漫画图源
```

**集成时你必须把它换掉**：改成你项目的注入方式（Provider / GetIt / Riverpod / 构造函数传参都行），
或者保留一个 `AppServices` 容器类把它收进去。**不要**留着 6 个裸全局变量进别人的项目。

### 3.2 服务层绝不碰 Widget

最硬的约束：`TtsAudioHandler`（音频前台服务）与 UI 之间**只通过 `Stream<TtsEvent>` 通信**。

```
ReaderPage ──call──▶ TtsService ──call──▶ TtsAudioHandler ──▶ just_audio
    ▲                                          │
    └──────── Stream<TtsEvent> ◀───────────────┘
```

章节数据反向走一个回调 `TtsChapterLoader`（`Future<TtsChapterData?> Function(int delta)`），
由阅读页在挂载时注入，服务要用「下一章」时回调它取数据。
这条约束的意义：听书能在阅读页被销毁（用户退出阅读）后继续跑，且没有任何 BuildContext 泄漏。

### 3.3 段级播放：一个语段一个文件

TTS 不是「一句一个文件」也不是「一章一个文件」，是**语段级**：

1. 章节正文 → `speechRanges()` 切成**语段**，每段 100~180 字多句合并
   （下限后遇句末切、硬上限挑最后断点、收尾引号并入）；
2. 语段 → 合成 MP3/WAV 落 `seg_*`，并发 3（在线）/ 1（系统，必须串行）；
3. 预取窗口 12 段 + 向后预热 48 段，段失败跳过不掐链；
4. 同一个 `AudioPlayer` 逐段换文件（`setFilePath(initialPosition:)` 一次到位），
   completed 事件推进到下一段；时间轴 `position = plan.startOf(seg) + player.position`。

为什么不用「一章一个文件」：那是旧的块模式，首块 2 句、之后每块 6 句拼接，
块追不上播放就结构性卡顿，已废弃。现在的判据是**一个语段要能播 15~50 秒**——
一句一段会让每 1~3 秒重开一次 WebSocket，预取开多大都追不上。

整章单文件（`chap_*`）现在只用于**导出/分享**，播放链路不读它。

改音调要重新合成（音调写进 SSML `prosody`），所以做了 260ms 防抖；改语速用
`player.setSpeed()`，不重合成。

> 播放链路会**混用中英音色**（见 §5 语言自适应），拼接时若某段采样率不符，
> 只跳过该段并记进 `mismatched`，不再整章抛错。

---

## 4. 模块复用度总表

复用度定义：
- **A = 可直接复制**：纯 Dart / 无 UI 依赖 / 无全局副作用，改 import 即可用。
- **B = 需改造后复制**：逻辑可复用，但要换掉全局单例引用、主题、导航。
- **C = 只能参考重写**：与 App 壳/平台强绑定，照着重画。

| 模块 | 目录 | 复用度 | 说明 |
| --- | --- | --- | --- |
| 网络与编码 | `lib/data/net.dart` | **A** | UTF-8/GBK 自动嗅探，零依赖（`http` + `fast_gbk`） |
| 书源规则引擎 | `lib/data/rule_engine.dart` + `css_matcher.dart` | **A** | Legado 规则子集：`@text`/`@href`/`||`/`&&`/`@css:`，纯函数 |
| 数据模型 | `lib/data/models.dart` | **A** | 7 个模型 + JSON 序列化，无依赖 |
| 书源仓库 | `lib/data/source_repo.dart` | **B** | 只依赖 Net/RuleEngine/models + 两个漫画钩子 |
| 文本排版分页 | `lib/ui/paging.dart` | **A** | O(N) 分页，只依赖 Flutter 的 `TextPainter` |
| 翻页手势 | `lib/ui/reader/curl_page_view.dart` | **A** | 仿真卷曲，自绘，只依赖 Flutter |
| 朗读分段 | `lib/tts/chapter_plan.dart`、`split.dart`、`speech_params.dart`、`preview_sample.dart` | **A** | 纯 Dart，有单测 |
| 朗读语言判定 | `lib/tts/speech_lang.dart` | **A** | 纯 Dart，`detectSpeechLang` / `splitByLang`，中英日韩判定，有 23 条单测 |
| 音频拼接 | `lib/tts/audio_concat.dart` | **A** | MP3 按帧拼 + WAV 重写头，纯 Dart（`dart:typed_data`） |
| 在线语音协议 | `lib/tts/edge_speech.dart` + `edge_protocol.dart` | **A** | Edge read-aloud WebSocket，含 GEC 校验和；音色表 14 条（中 6 / 英 4 / 日 2 / 韩 2，四语种均男女各一） |
| 合成器 | `lib/tts/synthesizer.dart` | **A** | 分段合成 + 按句选音色 + 缓存键 |
| 音频缓存管理 | `lib/tts/chunk_store.dart` | **A** | TTL/LRU/优先级队列 |
| 朗读事件契约 | `lib/tts/tts_events.dart` | **A** | `TtsEvent` 家族 + `TtsChapterData` |
| 朗读服务 | `lib/tts/tts_audio_handler.dart` | **B** | 核心资产，但依赖 `audio_service` 基类 + 前台服务注册 |
| 朗读门面 | `lib/tts/tts_service.dart` | **B** | `ChangeNotifier`，需要换成你的状态管理 |
| 系统 TTS 桥 | `lib/tts/system_speech.dart` + Kotlin `SystemSpeechPlugin.kt` | **C** | 需要连原生一起搬，否则只能走在线语音 |
| 阅读页 | `lib/ui/reader_page.dart`（3 068 行） | **C** | 功能最全但耦合主题/单例，建议按结构重画 |
| 听书面板 | `lib/ui/listen_panel.dart` | **B** | 纯 UI + 回调，可复制后改主题 |
| 听书悬浮条 | `lib/ui/listen_floating.dart` | **B** | 需挂到 `MaterialApp.builder` 的 Stack |
| 文字转语音工具箱 | `lib/ui/tts_studio_page.dart` | **B** | 含试听（独立 AudioPlayer） |
| 书架 / 找书 / 详情 | `lib/ui/shelf_page.dart`、`search_page.dart`、`detail_page.dart` | **C** | 与三 Tab 壳、书架数据强绑定 |
| 下载 / 导出 | `lib/data/offline.dart` + `ui/download_page.dart` | **B** | 逻辑层可复用，UI 可重画 |
| 本地导入 | `lib/data/importer.dart`（TXT/EPUB/CBZ/ZIP） | **A** | 纯解析，只有 `PickedFile` 一个本地类型 |
| 漫画 | `lib/manga/*` + `ui/manga/*` | **B** | 图源抽象 + 5 内置源，需接你的阅读页 |
| 文库 | `lib/wenku/*` + `ui/wenku/*` | **B** | 含 WebView 过 Cloudflare 通道，需保留常驻 WebView |
| 主题系统 | `lib/core/theme.dart` | **C** | 自有 `AppColors` 静态可变量，与项目主题冲突时要替换 |
| 原生桥 | `lib/core/native.dart` + Kotlin `MainActivity.kt` | **B** | 文件选择、分享、设备信息，可合并到你的插件 |

---

## 5. 目录职责一览

```
lib/
├─ main.dart                 App 装配：6 个全局单例 + MaterialApp + 全局悬浮条
├─ core/
│  ├─ bus.dart               全局事件总线（目前只有 rootNavKey / rootMessengerKey / toast 通道）
│  ├─ native.dart            MethodChannel('moyue/native')：filesDir / shareFile / pickFile / takeIncoming
│  ├─ theme.dart             AppColors（可切换明暗的静态色）+ AppTheme.build()
│  └─ tts.dart               re-export：SpeechSource
├─ data/
│  ├─ models.dart            BookSource / Book / Chapter / ShelfItem / Bookmark / UnderlineMark ...
│  ├─ net.dart               HTTP + UTF-8/GBK 解码
│  ├─ css_matcher.dart       迷你 CSS 选择器引擎（书源规则用）
│  ├─ rule_engine.dart       Legado 规则求值（@css: / @text / @href / || / && / 正则）
│  ├─ source_repo.dart       书源注册表 + 搜索/详情/目录/正文/漫画页
│  ├─ chapter_source.dart    按「书架条目 + 章号」取正文行（缓存优先 → 网络 → 本地）
│  ├─ app_state.dart         持久化中心：state.json、章节缓存、漫画缓存、本地书
│  ├─ offline.dart           批量下载 / 合成音频 / 导出 TXT
│  ├─ importer.dart          TXT / EPUB / CBZ / ZIP 解析
│  └─ book_query.dart        书架本地搜索语法（tag: / 字段:）
├─ tts/                      听书全链路（见 3.3）
├─ ui/
│  ├─ shell.dart             底部三 Tab：书架 / 找书 / 我的
│  ├─ shelf_page.dart        书架（列表/网格、分组、本地搜索）
│  ├─ search_page.dart       找书（书源搜索聚合）
│  ├─ detail_page.dart       书籍详情 + 加入书架 + 选章阅读/下载
│  ├─ reader_page.dart       阅读器（滚动/滑动/覆盖/无动画/仿真卷曲 五种）
│  ├─ reader/curl_page_view.dart  仿真卷曲实现
│  ├─ paging.dart            O(N) 文本分页
│  ├─ listen_panel.dart      听书控制面板（音色/语速/音调/定时/倍速）
│  ├─ listen_floating.dart   全局悬浮胶囊（封面旋转 + 环形进度 + ×）
│  ├─ listen_detach.dart     「脱离跟页」状态机（纯 Dart）
│  ├─ tts_studio_page.dart   文字转语音工具箱（合成 + 试听 + 分享）
│  ├─ download_page.dart     下载管理（正文/音频体积、清理）
│  ├─ download_sheet.dart    下载选项弹层
│  ├─ bookmarks_page.dart    书签 + 划线
│  ├─ settings_page.dart     设置总入口
│  ├─ source_store_page.dart 书源商店（导入 JSON / 内置源管理）
│  ├─ health_page.dart       书源健康检查
│  ├─ rom_setup_page.dart    国产 ROM 保活引导
│  ├─ comic_page.dart        漫画阅读器（4 种模式）
│  ├─ widgets.dart           Cover / Pressable 等通用件
│  ├─ manga/                 漫画搜索 / 详情
│  └─ wenku/                 文库首页 / 详情 / 登录（表单 + WebView）
├─ manga/                    漫画图源抽象 + 5 内置源 + 规则源 + JS 表达式求值
└─ wenku/                    文库会话 / 解析 / GBK / WebView 桥接
```

---

## 6. 交付物与验证现状

| 项 | 状态 |
| --- | --- |
| `flutter analyze lib` | 0 error / 0 warning / 142 info（存量风格提示） |
| `flutter test` | **678 通过 + 1 按需跳过**（`test/` 67 个文件） |
| Release 构建 | `flutter build apk --release --split-per-abi` 成功（v1.23.14+71） |
| 分包体积 | arm64 **35.13 MB**（vc 2066）/ armv7 **33.51 MB**（vc 1066）/ x86_64 **36.50 MB**（vc 4066） |
| 真机验证 | 部分（听书/文库登录/系统 TTS 有机型相关风险，见 06 章第 18 节验收清单） |

---

## 7. 一句话选型建议

- 只想要**看书 + 书源**：拿 `data/` 全部 + `ui/paging.dart` + `reader/curl_page_view.dart`，
  阅读页自己重画（约 1 500 行工作量），TTS/漫画/文库全不要。
- 只想要**听书**：拿 `tts/` 全部 + Kotlin `SystemSpeechPlugin.kt`，配一个最小的
  `TtsChapterLoader` 供章节数据，UI 只需一个播放条。
- 想要**全都要**：按 [04-集成指南.md](04-集成指南.md) 的 6 个阶段做，别一次性搬。
