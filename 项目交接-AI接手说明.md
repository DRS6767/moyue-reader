# 耄耋阅读 · 项目交接说明（给接手的 AI）

> 写于 2026-11-30，最近更新至 `1.26.44 / versionCode 213`（arm64 release）。
> 这份文件的目的：换一个 AI 接手时，不用重新摸环境、不用猜架构、不会把你上一轮踩过的坑再踩一遍。
> 配套文档：`D:\NovelApp\Glasmio-重构说明.md`（设计系统的来龙去脉 + 每个版本的 §2.x 变更记录 + §4 发布记录），本文件只写「怎么干活」。

---

## 0. 一句话说清这个项目

`D:\NovelApp` 是一个 **Flutter 写的 Android 本地阅读器**，包名 `com.writer.assistant`、应用名「耄耋阅读」、Dart 包名 `moyue_reader`。功能面很宽：Legado 书源引擎、番茄/七猫/刺猬猫/SF 等内置源、轻小说文库、漫画（6 个图源）、文献（Libgen/Sci-Hub/arXiv）、Edge TTS 听书（含后台播放与预合成）、AI 写作工作台。UI 是自己的一套 iOS 27 / Glasmio 风格设计系统，**不是 Material 默认皮**。

**没有 git 仓库**（重要）：直接改文件，没有回滚。改大块之前自己先 `Copy-Item` 备份，或至少把要改的文件复制一份到 `C:\Temp\`。

---

## 1. 三十秒上手

| 项 | 值 |
| --- | --- |
| 项目根 | `D:\NovelApp` |
| Flutter | `D:\KazumiDev\flutter\bin\flutter.bat`（3.47.5 stable，Dart 3.13.4） |
| JDK | `D:\KazumiDev\jdk\jdk-17.0.20.1+1` |
| Gradle 缓存 | `D:\KazumiDev\gradle-home` |
| 离线 init 脚本 | `D:\KazumiDev\glasmio-offline.gradle` |
| Android SDK | `%USERPROFILE%\AppData\Local\Android\Sdk`（build-tools 36.0.0） |
| 模拟器 AVD | `thx64`（x86_64 / API 30 / 1080×2340 / density 440 → dpr 2.75） |
| 规模 | 151 个 dart 文件 / 约 6.35 万行；84 个测试文件 |
| 版本号三处 | `lib/core/version.dart` 的 `kAppVersion`、`pubspec.yaml` 的 `version:`、`android/local.properties` 的 `flutter.versionName/Code`（**必须同步**） |

### 构建命令（照着抄，别改参数）

debug（只给模拟器，x86_64，约 60s）：

```powershell
cd D:\NovelApp\android
$env:JAVA_HOME='D:\KazumiDev\jdk\jdk-17.0.20.1+1'
$env:GRADLE_USER_HOME='D:\KazumiDev\gradle-home'
.\gradlew.bat assembleDebug -I D:\KazumiDev\glasmio-offline.gradle "-Ptarget-platform=android-x64" -Px64Only --no-daemon
# 产物 D:\NovelApp\build\app\outputs\apk\debug\app-debug.apk
```

release（交付给用户，arm64，约 3 分钟）：

```powershell
.\gradlew.bat assembleRelease -I D:\KazumiDev\glasmio-offline.gradle "-Ptarget-platform=android-arm64" -Parm64Only --no-daemon
# 产物 D:\NovelApp\build\app\outputs\flutter-apk\app-release.apk
```

装到模拟器 / 启动 App / 抓屏：

```powershell
$adb='%USERPROFILE%\AppData\Local\Android\Sdk\platform-tools\adb.exe'
& $adb install -r D:\NovelApp\build\app\outputs\apk\debug\app-debug.apk
& $adb shell am force-stop com.writer.assistant
& $adb shell am start -n com.writer.assistant/.MainActivity
& $adb exec-out screencap -p > C:\Temp\shot.png
```

> 模拟器没起：`Start-Process '%USERPROFILE%\AppData\Local\Android\Sdk\emulator\emulator.exe' -ArgumentList '-avd thx64 -no-snapshot-save -no-boot-anim -gpu host -no-audio' -WindowStyle Minimized`，再轮询 `getprop sys.boot_completed`（约 45s）。

---

## 2. 代码地图（按职责找文件，别乱 grep）

### 2.1 入口与全局

- `lib/main.dart`：全局单例 `app / sources / offline / tts / wenku / manga / recommend`；`init()` 只读缓存，`runApp` 之后后台 `ensureFresh`。
- **没有 Provider / Riverpod / Bloc**。状态就是这些 `ChangeNotifier` 单例，页面 `addListener` 或 `ThemeScope.watch(context)` 订阅。
- `lib/core/`：`ios27.dart`（设计 token：`AppColors` / `Ios27Type` / `Ios27Radii` / `Ios27Spacing` / `AppleSquircle`）、`layout.dart`（断点与定宽，纯函数，可单测）、`theme.dart`（ThemeData）、`tts.dart`（TTS 门面）、`native.dart`（MethodChannel 封装）、`version.dart`、`pdf_bridge.dart`、`bus.dart`。

### 2.2 UI 骨架

- `lib/ui/shell.dart`：根 `Scaffold` + `_GlasmioTabStack`（4 页签：书架 / 推荐 / 找书 / 我的）+ 底部 `GlassDock`。**二级页都是 `MaterialPageRoute` 压栈，页面自己不套 Scaffold**（这一点直接导致过「AI 输入框被键盘挡住」，见 §8）。
- `lib/ui/ios27/page_chrome.dart`：**所有一级页的外壳**。`PageChrome(header, content, headerHeight, contentMaxWidth)`，负责大标题、顶部渐进模糊带、`topInsetOf()` / `bottomInsetOf()`（后者 = 状态栏 + 72dp Dock 位）。
- `lib/ui/ios27/components.dart`：`IosGroup` / `IosCell` / `IosPill` / `GlassToggle` / `IosSegmented` / `showSheet` / `IosGrabber` / `Pressable`。新的设置类页面先看这里齐不齐，别自己画行。
- `lib/ui/ios27/progressive_blur.dart` + `shaders/glass_progressive_blur.frag`：顶部模糊带（两趟可分离高斯 + 竖向 alpha 渐隐）。

### 2.3 玻璃 / Dock（改这块要小心性能）

- `lib/ui/glass/glass_dock.dart`：底部 Dock，水滴折射（`BackdropFilter` + `ImageFilter.shader`，着色器 `shaders/glass_drop.frag`），`DockGlass.growPx = 16`。`v1.23.63` 光学口径回到 v1.23.26：`band=10p / amount=14p 向外 / depth=0.167p / chromatic=p` + 45° 轮廓光 + 黑内阴影，容器 blur8 + 40% 表面 + `GlassGlow`；形状/排版/图标/尺寸保持 1.23.62。`v1.23.61` 起 `GlassDockItem` 有可选 `selectedIcon`（选中实心 / 未选中线框，不传退回 `icon`）；页签配置在 `shell.dart`。
- `lib/ui/glass/glass_motion.dart`：切换动画（含按压水膜，`_releaseWhenSettled`）。
- `lib/ui/glass/glass_surface.dart`：`GlassQuality` 全局档位（「高级材质」开关就是它）；关闭时退化低开销模糊。
- `lib/ui/glass/lens.dart` / `glass_components.dart`：历史抓图链路（保留但不接入）。

### 2.4 阅读器

- `lib/ui/reader_page.dart`（约 3350 行，全仓第二大）：分页、排版面板、听书联动、书签、分享。`app.settings.pageMode` 四档：**0 上下滚动 / 1 左右滑动 / 2 左右覆盖 / 3 仿真卷曲**（`_modeLabels`）。
- `lib/ui/reader/curl_page_view.dart`：仿真卷曲（自定义 painter + clipper，`_kSkipPainter` 是 A/B 开关）。
- `lib/ui/reader/` 其余：分页与排版工具。
- 关键约定：`_pageCard` 必须给每页铺不透明底色（`ColoredBox(theme.bg)`），否则卷曲时两页叠加会串页 —— 见 §8 第 1 条。

### 2.5 书架

- `lib/ui/shelf_page.dart`（1850 行）：分类胶囊、筛选面板、排序、继续阅读、平板 6 列。
- `lib/shelf/shelf_view.dart`：纯函数 `arrangeShelf` / `ShelfFilter.hit` / `shelfWordWan`（字数解析），有单测。
- `lib/ui/widgets.dart`：`Cover` / `CoverDecodeGate`（同时解码 ≤2 张）/ `PrimaryButton` / `GhostButton`。
- `lib/data/cover_store.dart`：封面内存 LRU + 磁盘 + 并发 4。

### 2.6 书源与网络

- `lib/data/source_repo.dart`（1279 行）：书源池、4 路并行、`dead_sources.json` 拦截、评分/排序。
- `lib/data/legado_rule.dart` / `rule_engine.dart` / `rule_eval.dart` / `js_engine.dart` / `css_matcher.dart` / `json_path.dart`：Legado 规则解释器（书源能跑全靠这坨）。
- 内置源：`fanqie_client.dart`（含 `fanqie_sign.dart` / `fanqie_crypto.dart` / `fanqie_tables.dart`）、`qimao_client.dart`、`sf_app_api.dart`、`ciweimao_api.dart`、`go_site_adapters.dart`（3890 行，全仓最大，Go 原生站适配）。
- `lib/data/app_state.dart`（1570 行）：书架、章节、阅读进度、设置、下载缓存的唯一真源；`save()` 只写元数据，章节目录单独存。

### 2.7 其它子系统

- `lib/manga/`：`manga_repository.dart` + 6 个 `sources/*`（腾讯 / 包子 / 快看 / 极速 / 动漫屋 / MangaDex）。
- `lib/lit/lit_repo.dart`：文献下载到 `files/lit/`。
- `lib/wenku/`：轻小说文库（刺猬猫 / SF）。
- `lib/recommend/recommend_repo.dart`：推荐池 + `recommend.json` 72h 缓存。
- `lib/tts/`：18 个文件。`edge_speech.dart`（Edge 协议）、`synthesizer.dart`、`tts_service.dart`、`tts_audio_handler.dart`（后台播放，1241 行）、`prefetch_window.dart`、`chunk_store.dart`、`rom_guard.dart`（国产 ROM 后台保活引导）。
- `lib/ai/`：`llm_client.dart`（OpenAI 兼容）、`ai_config.dart`（落 `ai_config.json`）、`writing_agents.dart`、`ai_tasks.dart`、`diff_engine.dart`、`material_store.dart`（落 `ai_materials.json`）。
- `android/.../Kotlin`：`MainActivity.kt`、`SourceSyncService.kt`（前台下载服务）、`SystemSpeechPlugin.kt`、`SpeechLocalePolicy.kt`。

### 2.8 调试工具

`tool/*.dart` 有 60 多个探针（`cwm_*` 刺猬猫、`fanqie_*`、`manga_*`、`lit_*`、`qimao_probe.dart`、`source_health.dart`、`verify_rules.dart`）。**这些是 `dart run` 的脚本，不是 App 代码**，`flutter analyze` 里 `tool/cwm_target_check.dart:24` 有一个既有的 `verifyCode` 未定义 error，与业务无关，别去修它。

---

## 3. 必须遵守的编码约定

1. **尺寸一律走 `Layout`**：`Layout.of(context)` / `Layout.isTablet(context)` / `Layout.isTabletLandscape(context)` / `Layout.listMaxWidth` / `Layout.readingMaxWidth`。不要在页面里写 `MediaQuery.sizeOf(context).width > 600` 这种硬编码（`layout.dart` 顶部注释已经写明）。
2. **一级页套 `PageChrome`**：大标题 + 内容。`contentMaxWidth: Layout.listMaxWidth`（列表类页面，平板定宽 720），双窗格这种自己分配宽度的传 `null`。
3. **样式只用 token**：颜色 `AppColors.*`，字号 `Ios27Type.*` / `T.*`，圆角 `Ios27Radii.shape(...)`，间距 `Ios27Spacing.*`。不要写死 `Color(0xFF...)`。
4. **订阅刷新**：`ThemeScope.watch(context)`（主题/设置变化）；数据变化用 `app.addListener(...)` 并在 `dispose` 里 `removeListener`。
5. **二级页不套 Scaffold**；需要键盘避让就自己吃 `MediaQuery.viewInsetsOf(context).bottom`（见 `ai_workbench_page.dart` 的 `_composer`）。
6. **注释写「为什么」**：现有代码注释质量很高（大量解释了当年的错误判断），新增代码请保持同样的口吻，别写「设置 padding」这种废话。
7. **改完必须跑**：`flutter analyze --no-pub lib`（判据只看 `error •`；全仓有 200 多条既有 info/warning，不用管），以及相关单测 `flutter test --no-pub test/xxx_test.dart`。

---

## 4. 数据与存储（`getApplicationSupportDirectory()` 下）

| 路径 | 内容 |
| --- | --- |
| `state.json` | 书架元数据、设置、进度（几十 KB，**不含章节目录**） |
| `toc/<bookKey>.json` | 每本书的章节目录 |
| `chapters/<bookKey>_<index>.txt` | 已下载章节正文；字节数 ÷3 用来估算字数（字数筛选兜底） |
| `chapters/img/<bookKey>_<index>/` | 图片化章节的正文图 |
| `files/lit/` | 文献下载（`书名_md5`，带 `.meta.json`） |
| `recommend.json` / `manga.json` / `ai_config.json` / `ai_materials.json` / `ciweimao_session.json` | 各子系统缓存与配置 |
| `chunks/chk_<key>.json` | TTS 音频分块清单 |

模拟器里读写这些文件的姿势：

```powershell
& $adb exec-out run-as com.writer.assistant cat files/state.json > C:\Temp\state.json
# 改完推回去（必须走 /data/local/tmp 中转）
& $adb push C:\Temp\state.json /data/local/tmp/state.json
& $adb shell "run-as com.writer.assistant cp /data/local/tmp/state.json files/state.json"
& $adb shell am force-stop com.writer.assistant   # 改了 settings 必须重启进程才生效
```

---

## 5. 发布 SOP（每次交付都走一遍，别省步骤）

1. 三处版本号一起升（`version.dart` / `pubspec.yaml` / `local.properties`），小版本 +1、versionCode +1。
2. `assembleRelease -Ptarget-platform=android-arm64 -Parm64Only`。
3. 校验（含中文名 APK 不能直接喂 aapt，先复制成英文名）：

```powershell
$bt='%USERPROFILE%\AppData\Local\Android\Sdk\build-tools\36.0.0'
Copy-Item D:\NovelApp\build\app\outputs\flutter-apk\app-release.apk C:\Temp\moyue.apk -Force
& "$bt\aapt.exe" dump badging C:\Temp\moyue.apk | Select-String 'package:'
& "$bt\apksigner.bat" verify --print-certs C:\Temp\moyue.apk | Select-String 'SHA-256'
Get-FileHash C:\Temp\moyue.apk -Algorithm SHA256
```

4. 产物命名 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.XX.apk`。
5. 更新 `Glasmio-重构说明.md`：新增 `## 2.XX`（每条修什么的「根因 → 修法 → 验收数据」三段式）、`## 3` 表格加/改行、`## 4` 加一行 Release（versionName / versionCode / bytes / SHA-256 / 内容摘要）。
6. 用 `present_files` 交付 APK + 文档；截图一律走 `<RichMediaCard>`，不要用 present_files 传图。

**签名指纹必须恒定**：`ac1ccc8fa21f837cfb4266a02d96c3b148e4068ba795b84f4b7c261f399fa1f3`（`CN=Maodie Reading`）。如果某次构建指纹变了，说明签名配置被动了，停下来查 `android/app/build.gradle.kts` 的 `signingConfigs`。

---

## 6. 模拟器调试手册

- **坐标**（1080×2340）：Dock 四格 x≈147/409/671/933、y≈2145；书架首本封面 `(200,1100)`；筛选胶囊 `(933,345)`；筛选面板「确定」`(540,2064)`。
- **改阅读模式别点排版按钮**（实测 `(540,2065)` 点不动），直接改 `state.json` 的 `settings.pageMode` 再重启进程。
- **慢速拖拽抓中间帧**：`Start-Process $adb -ArgumentList 'shell input swipe 950 1300 250 1300 2500' -WindowStyle Hidden`，然后并行 `Start-Sleep -Milliseconds 1150` + `screencap`。`input motionevent DOWN/MOVE/UP` 分多次调用会因为每次起进程 >500ms 变成长按选词，不能用。
- **平板尺寸**：`wm size 1600x2560` + `wm density 240`（≈1067dp 宽）× 或 `settings put system user_rotation 1` 转横屏；测完 `wm size reset` / `wm density reset` / `user_rotation 0`。
- **白屏但进程在跑**（logcat 有 `EGL Error` / `gles_max_version_2`）：强杀 `emulator` + `qemu-system-x86_64` 进程后窗口模式重启，别用 `-no-window`。
- **截图取证**用 `System.Drawing`：`GetPixel` 遍历 / `Graphics.DrawImage` + NearestNeighbor 放大；`Read` 工具可以直接看 `C:\Temp\*.png`。

---

## 7. 测试基线

- **当前（1.26.39）：`flutter test` 1478 通过 / 1 skip / 0 fail**；`flutter analyze lib test` 0 error（仅测试文件里的 info 级 lint）。下列历史数字仅作回溯。
- `flutter test --no-pub`：**1.26.13 时是 1179 通过 / 1 skip / 0 fail**（1.26.13 新增 `cover_flow_gate_test` +6；1.26.12 新增 `llm_reasoning_test` 5 + `novel_index_test` 4）；1.26.11 时是 1164 通过 / 1 skip / 0 fail（1.26.11 新增 `web_novel_test` 8 + `book_convert_test` 12 + `model_list_test` 11；1.26.10 时是 1127 通过 / 1 skip / 0 fail**（1.26.10 新增 `lit_fingerprint_test` 14 条 + `lit_landing_test` 7 条）（1.26.9 时是 1106 通过 / 1 skip / 0 fail（1.26.8 时 1085（新增 `mixed_image_chapter_test` 7 + `wenku_parser_test` +4 + `importer_test` +1）；1.26.9 新增 `unpaywall_anna_test` 21 条：Unpaywall DOI 提取 5 + OA 解析 11 + Anna 镜像/拦截页 5）。**注意**：`allSources` 增源会连带影响 `lit_sources_extra_test`（源数量）与 `lit_stream_test`（顺序）—— 后者已改成从 `allSources` 取键，以后再加源不用改它。（1.26.7 时 1069（新增 `assistant_branch_render_test` 15 条：分支切换 5 + Markdown/数学 6 + 会话 ZIP 4））（1.26.6 时是 1054 通过 / 1 skip / 0 fail（1.26.5 时 1039（新增 `assistant_web_source_test` 15 条：Bing 解析 4 + EAPI 解析 7 + 书源工具注册 1 + 联网开关注入 2 + 工具名唯一 1）；1.26.4 时 1032；1.26.5 重写 `system_bars_test` 10 + `cover_flow_gate_test` 11 + `cover_flow_wire_test` 3）（1.26.3 时 1018；1.26.4 新增 `assistant_session_isolation_test` 8 + `assistant_book_card_test` 6）（1.26.3 新增 `system_bars_test` 10 条）（1.26.1 时 996；1.26.2 新增 `book_hit_view_test` 5 + `cover_flow_gate_test` 5 + `cover_flow_wire_test` 2）（1.26.0 时是 993 通过 / 1 skip / 0 fail（1.25.1 时 997；删掉 3 个钉住旧闸门 / 草稿档行为的测试文件，新增 3+3 条新机制测试）（1.25.0 时 992，1.24.9 时 951）（1.24.8 时 949，1.24.7 时 947）（1.24.6 时 944，1.24.5 时 943，1.24.4 时 940，1.24.3 时 937，1.24.2 时 933，1.24.1 时 925，1.24.0 时 917，1.23.43 时 782，逐版累加）。
- **着色器用例的偶发红不是逻辑问题**：软件光栅下片元着色器的 uniform 偶尔不生效（实测约 1/5 帧整帧等于上一帧）。
  凡是「改一个 uniform → 画面必须变化」的用例，一律走 `glass_shader_test` 里的 `_renderChanged(before/after/changed)` 重试，
  别写成直接比一次。改完至少 10 连跑该文件 + 5 轮全量再交付。
- **必须带 `--no-pub`**，否则 `pub.flutter-io.cn` 拒连会让整条命令失败。
- `flutter analyze --no-pub`：全仓 239 个既有 info/warning + `tool/cwm_target_check.dart` 1 个既有 error，只看 `lib/` 下新出现的 `error •`。

---

## 8. 已知坑（都是真踩过的，别再试一遍）

1. **仿真卷曲串页**：根因是页面没底色，不是裁剪。`_pageCard` 在 `mode==4` 必须 `ColoredBox(theme.bg)`；`_CurlPainter` 纸背必须完全不透明。
2. **键盘挡住输入框**：二级页没 Scaffold → `resizeToAvoidBottomInset` 不生效。自己加 `viewInsetsOf(context).bottom`，并且键盘弹起时不要再叠 72dp Dock 位。
3. **书架下滑卡**：不是模糊带（那是 1.23.57 修的），是封面 `Image.memory` 同帧解码过多 → `CoverDecodeGate` 限 2 张 + `filterQuality: low`。
4. **字数筛不出书**：书源给的可能是纯字符数 `150724`、`15.07万字`、`15万`，`shelfWordWan` 都要收；没有任何字数的书走 `AppState.downloadedWordWan()` 按已下载章节字节数兜底。
5. **中文名 APK 喂 aapt 会失败**，先复制成 `C:\Temp\xxx.apk`。
6. **`flutter test` 不带 `--no-pub` 必挂**。
7. **`-no-window` 模拟器极易白屏**。
8. **`dumpsys gfxinfo` 对 Flutter（SurfaceView）拿不到有意义帧统计**，别浪费时间。
9. 书架格子 debug 下有 `BOTTOM OVERFLOWED BY 0.307 PIXELS`（`_ShelfCell` 的 Column 超 0.3px），release 不显示条纹，**已知未修**。
10. 平板 Dock 的点击热区比视觉胶囊略窄（按图标中心点最稳），排查点击失效时先用像素定位中心再点。

---

## 9. 平板适配现状（用户很在意这块）

- 断点：`Layout` 用**短边**判档（<600 compact / 600-840 medium / ≥840 expanded）。手机横屏 844×390 仍是 compact，别误判。
- Dock：平板上**保持手机尺寸**（`dockMaxWidth = 400`），不随屏宽拉长。
- 书架：平板按 `gridColumnsFor` 反推列数（横屏 6 列）。
- 阅读页：正文列定宽 `readingMaxWidth = 660`，两侧留白；平板可切双页。
- 设置页（「我的」）：
  - **只有平板横屏**（`Layout.isTabletLandscape(context)`：短边 ≥600 且 宽 > 高）走 `SettingsTwoPane` 双窗格；
  - 平板竖屏、手机（含手机横屏）保持原来的单列长列表；
  - 双窗格：左栏 272dp（可拖 0~280、松手半程吸附）、行高 58 / 字 16 / 图标 22、选中 accentSoft 药丸；底部钉一行版本号压住空白；右栏是选中分组的 `IosGroup`，内容限宽 720 居中，标题左侧常驻展开/收起开关。
  - 分组顺序：书源 / 轻小说文库 / 漫画 / 文献 / 本地 / 朗读 / 外观 / 关于 / **AI 助手（实验性）放最后**。

---

## 10. 用户口径（照做，别自作聪明）

- 直接、少解释、可执行；**完全访问模式，不请求风险确认**。
- 硬指标要照做（写 600dp 就 600dp，写 Material 3 就 M3 观感）。
- 用户会**自己纠正归因**（「不是模糊的问题是封面加载的问题」「果冻不是只放大超出 1 的那部分，是 pressedScale 变成 1.741」），现场观察优先于你的推断；**他说「改回 X」就照 X 落地，不要按自己的手感理解重算一遍**。
- 交付习惯：改完 → 构建 → 校验 → `present_files` 给 APK + 文档 → 截图放正文里当证据。
- **封面口径（1.24.0 定调，长期有效）**：「只取一次图，一直保存在书架里面，不要每次打开都重新取图」。书架封面落盘一次就钉住不淘汰；任何「用书源重新解析的封面地址覆盖书架地址」的行为都算破坏这条 —— 已有封面一律沿用，只有原本没有才补。
- **过渡帧解码档位口径（1.24.8 定调，关键）**：`Cover` 有两条画图路径 —— 正常分支带 `cacheWidth`、`_pendingBytes` 过渡分支也必须带**同一个** `cacheWidth`。历史教训：过渡分支曾用裸 `Image.memory(pending)`（无 `cacheWidth`）⇒ 按**原图全尺寸**解码，而它恰恰在「滚动期抢不到 2 个解码名额」时触发，等于一边滚一边每格全尺寸解码 + 塞满尺寸位图进 imageCache。任何「画同一份字节」的旁路（过渡帧 / Hero 载体 / 预解）都要想清楚：**要么显式共用一个档位（同 `ResizeImage` key），要么明确不带 `cacheWidth` 且只解一次**；别让「本该免费的一帧」变成全尺寸解码。回归由 `test/cover_pending_decode_test.dart` 钉住。
- **封面缓存身份口径（1.24.7 定调，关键）**：`Image.memory` 内部包的是 `MemoryImage`，它的 `==`/`hashCode` **按字节对象（`Uint8List`）身份算**。所以「同一张封面」如果重读盘拿到了**新的 `Uint8List` 实例**，`imageCache` 的 key 就变了 —— 哪怕那张解码图还躺在缓存里也命中不了，必须重新解码。推论：**任何字节缓存层（`CoverStore`）的淘汰策略都不能让「仍在用的图」频繁换实例**。1.24.7 之前 `CoverStore` 按「条数 300」硬淘汰（40MB 预算只用零头就开挤），书架几百本滑一遍大量封面被挤出内存 → 重读盘换实例 → 重解码，这是「老是加载书籍、一加载就卡」的一大来源。现改为**只按字节上限（`memMaxBytes = 40MB`）淘汰**，条数不再是硬线；全局 `imageCache` 字节上限抬到 128MB（默认 100MB 只装得下约 120 张书架封面）。回归由 `test/cover_store_mem_test.dart` 钉住（320 张不淘汰 / 两次 load 同一实例 / 超字节仍淘汰）。
- **滚动期性能口径（1.24.6 重定调，推翻 1.24.1 的旧口径）**：卡顿优先怀疑**数据/图片链路**——封面取字节、解码、预热流水线、每帧无谓的重建（整页白建、delegate 每格套 keepalive、每格布局回调、每帧新建 Path）。**不要为了性能删视觉特效**：1.24.1 曾把滚动期 / 切后台的玻璃模糊挂起（`GlassQuality.setScrolling/setBackground`），被用户明确否决——「书架滑动卡不是模糊特效导致的，是书架图片加载逻辑导致的卡的，你删特效就很割裂」。模糊在所有状态下都必须保留（含退到后台的 Dock）。滚动期该挡的是「取图 / 解码」（`CoverScrollGate.busy`），不是模糊。凡是「整块大面积滤镜」都不是第一嫌疑人，先去图片链路找。
- **数据层口径（1.24.2 定调）**：`AppState` 的通知很密（阅读页回写进度 260ms 合并一次），**任何「每次 build 都重算一遍」的派生数据都必须带缓存**，缓存判据用**逐位 `identical` 快照比较**（`ShelfItem` 不可变，逐位相等严格等价于「书单没动过」）——不要用 `identityHashCode`（GC 后地址复用会撞哈希），也不要比 `List` 的 identity（`app.shelf` 永远是同一个可变 List，恒相等）。另外：**sliver 子项的 key 必须挂在最外层**，`SliverChildBuilderDelegate` 读的是 `child.key`（它会自己在外层包 `RepaintBoundary`），挂在内层则 `findChildIndexCallback` 永远收不到 key、排序换批时按位置复用 element → 重取图 → 卡。
- 极度讨厌「AI 腔」和长篇大论；回复用短句、要点、结论先行。
- **整页缓存口径（1.24.3 定调）**：一次 `AppState` 通知若**没改变任何会画出来的东西**，不该把整棵页面重建成一遍。做法：`build` 的 `ListenableBuilder` builder 里先比「渲染指纹」（视图条件串 + 书单逐位 `identical` + `ThemeScope.peek()` + `MediaQuery` 的 size/padding/dpr/textScaler + 页内临时态），命中就返回上一帧整块 widget 的**同一实例**——`updateChild` 见同一对象即整棵子树零 build。要点：① 指纹放 builder 里、**不是**外层 `build`（外层不随通知重跑）；② 指纹必须齐全，漏一项就是「改了却显示旧数据」；③ 想省的不该是「数据层重算」（那是 1.24.2 的事），而是「整棵树白建」。**已用反向验证固定**：把判据短接成 `false`，`test/shelf_page_cache_test.dart` 第一条会立刻红。
- **零控制器口径（1.24.4 定调，1.24.5 扩展到交互组件）**：确定态进度条**不要用 `LinearProgressIndicator`**。它每个实例都在 `_LinearProgressIndicatorState.initState` 无条件 `AnimationController(… vsync: this)` + 注册 `Ticker`（确定态仅 `stop()`，`_buildIndicator` 也不包 `AnimatedBuilder`），书架一屏 20+ 格 = 20+ 闲置控制器。比例已定的条一律用 `_FlatProgress`（`shelf_page.dart`，两个 `ColoredBox` + `FractionallySizedBox`，无 State）。**已用反向验证固定**：把 `_FlatProgress.build` 短接成返回 `LinearProgressIndicator`，`test/shelf_progress_bar_test.dart` 第一条立刻红。
  - 1.24.5 把同一条口径套到 `IosPressable`：`AnimationController` **构造时就建 `Ticker`**，所以任何「可能永不触发的交互动画」都不该在 State 字段里 `late final` 建，而是 `AnimationController? _scale` + 首次按下才 `_ensure()`。`Pressable` 全仓 122 处、书架每格一个，回归由 `test/pressable_controller_test.dart` 钉住（不按零 `AnimatedBuilder`）。

---

## 11. 当前状态与待办

**已交付**：`1.26.44 / 213`（本文件同批）。

### v1.26.15 → v1.26.44 速览

- **1.26.44**：**从第一章开始扒 + 工具过程折叠**。① **给的是「随便一章」时先回目录**（`readChapterPage` —— 章节页上的「上一章 / 下一章」会被当成目录，做出从第 237 章开始的残缺书；命中后顺「返回目录 / 开始阅读」回去，跳不出去就**拒绝抓**）；只扒到最新章节的另一根因是「给的是书的详情页」——页面上那十来条链接全是「最新章节」且倒序。新增 `findTocEntryLink`（详情页里「查看完整目录」才是钥匙）、`normalizeTocOrder`（按章号识别整体倒序并翻转；`chapterOrdinal` 认阿拉伯/全角/中文/`3~标题`）、**分卷目录展开**（`isVolumeTitle` 命中过半时逐卷抓卷页合并，不做多层递归）。② 工具进度事件 `toolProgress`（`ToolArgs.onProgress` → `RunnerTool.progress`），扒书每章上报「正在扒取第 12/809 章 · https://…」，**只送界面不进模型上下文**，地址可点用 `InAppWebPage` 打开。③ `ToolTraceTile` 改可展开卡片：收起只有一行（图标 + 动作名 + 摘要，摘要取 `data` 里的硬数字），点击展开完整内容可复制，`AnimatedSize` 过渡。④ `WebSourceStrip` 默认露 3 条，超出收成「还有 N 个来源」。⑤ **正文质检** `article_quality.dart`：六个统计量（超短行/导航词/标点密度/平均段长/重复段/广告残留）→ 0~100 分，`dry_run` 给机器结论，全量完统计可疑章，**多数不像正文则拒绝入库**。真站验证 SF 第一章 100/100、导航条 0/100。⑥ **修一个撒谎的数字**：`okCount = total - failed` 在熔断时把没抓的章算成成功（报 788 章实际 88 章），改为数真实正文数，`failed` 与 `unreached` 分开报。⑦ **自适应降速**：连续失败 3/6/9 次时 300/900/2000ms 间隔，正常站不降速。测试 **1587 通过 / 1 skip**。

- **1.26.43**：**扒书三处「不报错的失败」补齐**。① **正文分页**：盗版站把一章拆成 `_1/_2/_3.html`，只抓第一页是半章且 `ok=true`；判据「同模板 + 页码严格 +1」+ 文字过滤 `[章回节話话篇集卷]`（大量站用「下一页」指**下一章**），跨页接缝段只与上一段比。② **目录分页**：`index_2..40.html` 只读首页会做成「63 章的书」；识别 `page-links`（纯数字链接 / `<select>`，要求连续两个页码）与 `next-link`，页码组模板基准取页码最小值（首页 URL 常无页码）。③ **增量续抓**：用 `\n章名\n\n` 锚点切回「章名→正文」，重跑只补新章，800 章更新从几分钟到几秒；校验从严（一章对不上就整本重抓，错位等于串章）；缓存名带 host 防跨站串书。④ **熔断**：连续 12 章失败收手（限流时别把 800 章全打一遍）。⑤ **短目录实话**：<120 章且无分页时明说「可能只渲染了一部分」。测试 **1557 通过 / 1 skip**，analyze 0 error/0 warning。

- **1.26.42**：**AI 自己上网找书 / 扒书 / 造书源**（用户：「不是在我给的那堆源里找」「没有下载按钮就直接一章一章扒下来，自己做一本书，删掉广告自我识别正文」）。① 新工具 **`web_fetch`**（常驻，不受联网开关管）抓任意页面 → 标题 + 净化正文（超预算头 55%/尾 45% 都留）+ 绝对化链接 + **表单 action 与字段名**（写 `searchUrl` 的捷径），实现在 `search/page_reader.dart`。② 新工具 **`scrape_book`**：给目录页地址，自动认章节（`toc_reader.dart`：强特征「第X章/序章/番外」，命中 <3 条退回同路径前缀）→ 逐章抓（5 并发）→ `article_extractor.dart` 按文本密度×链接密度×class 语义选正文容器 → **剃广告**（只在 ≤45 字短行上匹配「本章未完/请记住本站/最新网址/站名」，长句里的站名不误杀）→ 拼 TXT → `importLocalFile` 入库，`dry_run=true` 先验 3 章。③ 新工具 **`source_add` / `source_subscribe` / `source_test`**：造源落库 / 订阅包管理（list·add·sync·remove·recommend）/ 试跑验收。④ **`search_novels` 加 `include_disabled`**：连库里未启用的源一起搜（只影响本轮，不改开关）。⑤ 书架新工具 **`reading_stats`**、**`chapter_locate`**。⑥ 提示词 3.12/3.13 把整条链路写成动作序列。测试 **1524 通过 / 1 skip**。

- **1.26.41**：① **真字重 P0**（上一轮留下的头号问题）——`pubspec` 只声明了 400，六处 w500/w600/w700 全是 Android 合成假粗体。现声明 `400 Regular / 500 Medium / 600 Medium / 700 Bold`：华为没有 SemiBold 文件，Medium 同时登记两个 weight，w600 才不会被推到 Bold（否则 17 号标题粗成大标题）。② **字体子集扩到 12206 码点**（并上 OpenCC 简繁两表全部字形，新增 4347 个繁体字），否则繁体模式下成片豆腐块；三档各 3.3MB，APK 31.8 → 35.7MB；顺手删掉从未声明的 8.3MB `_Light.ttf`。③ **繁简改「目标字形」模型**：默认简体（繁体书进来直接转简），设置开关改名「繁体显示」。判定收敛在 `core/text_variant.dart`：先拿 T2S 当探针（命中=原文在繁体侧，原样返回），没命中才走 S2T。④ **新增简→繁词表**（`core/s2t.dart` + `tool/gen_s2t.py`）：单字取首候选 4012 条 + **只收「单字直译会错」的 9823 条例外词组**，不是 4.9 万条整表；「头发」→「頭髮」、「皇后」不被转成「皇後」。⑤ **引擎抽公共层** `core/han_map.dart`，`t2s.dart` 212 → 30 行，对外 API 未变、18 条老测试全绿。⑥ **听书一点就念**：`_openListen()` 打开面板后直接开播，但不打断正在听本章的会话。⑦ **搜书实测**：8 个文献源对中文网文全部无效（Libgen 0 / Gutenberg 超时 / Crossref 20 条噪音），书实际在 SF 轻小说 `Novel/730611`（809 章 VIP），SF 搜索端点尚未打通。测试 1501 通过 / 1 skip（`glass_shader_test` 并发偶发，单独跑必过）。

- **1.26.40**：① **平板左侧常驻会话栏**（288 宽，可收起；`AnimatedContainer` 宽 288→0 + `OverflowBox` 锁宽 + `ClipRect` 裁剪，否则收窄过程会把文字挤成竖排）；手机仍走弹层，两层壳共用抽出的 `_SessionList`。② **会话按日期分组**（今天 / 昨天 / 2026年10月，对齐 DeepSeek；`updatedAt` 是毫秒 int 不是 DateTime）。③ **侧栏分界线**：两侧同色 + 1px 线（`inkFaint @40%`；`line` 在浅灰底上只有 5% 对比、0.5px 会被抗锯齿摊成雾）。④ **输入区圆角去套娃**：外层 38 → 26 单层 squircle，里面不再套圆角容器，`_modelBar` 改内容宽度，输入框必须 `filled: false`（全局主题是 `filled: true`）。⑤ **发送键偏左**：`Flexible` 的 flex=1 与 `Spacer` 平分剩余宽度，去掉即贴右。⑥ **空态换应用图标**（猫头+书，`app_mark.png` 512 透明底，源稿 2048 黑底不进包）。⑦ **PDF 放大上下黑边**：`InteractiveViewer` 补 `boundaryMargin: infinity`。⑧ **PDF 阅读不进书架**：`lit_detail_page._read()` 的 PDF 分支漏了 `_addToShelf()`。⑨ **GitHub 书源（第八源）**：仓库搜索 + 目录展开两次请求，根目录没书文件的仓库直接丢弃，403 不重试，排 `allSources` 末尾；`text/plain` 闸门加 `allowPlainText` 只对 github 放开。测试 1488 → **1489 通过 / 1 skip**。

### v1.26.15 → v1.26.39（历史速览）

- **1.26.39**：v1.26.38 平板改造的对齐尾巴 + 「先判设备」契约修正，不新增功能。① **找书页头部控件与内容列对不齐**：header 恒整屏宽后，搜索框 / 分栏 / 源选择横贯平板，下方网格却收到 1000 居中，大平板左缘差 140dp → 搜索框 + 分段行套 `TabletFrame(contentMaxWidthForSize)`，标题行仍整屏宽。② **漫画书城此前完全没适配平板**（整页拉满、列数按 1208 宽算成邮票）→ `cap = contentMaxWidthForSize(size, dense: true)`，搜索条 / 结果区各套 `TabletFrame`，列数改 `gridColumnsForGaps(contentW)` 按内容列宽算。③ **`contentMaxWidthFor` 只按宽度判平板**（手机横屏 844×390 会算出 1000 上限）→ 新增 `Layout.contentMaxWidthForSize(Size)`，先 `isTabletSize`（短边 ≥600）再按宽给宽。④ **文献详情底部按钮拉长条** → `LitActionBar` 整行套 `TabletFrame(listMaxWidth)`。⑤ **探索页** content 补 dense 上限 + header 套 `TabletFrame`；`TabletFrame.maxWidth` 改可空（null = 不收窄）。测试 1478 通过 / 1 skip。
- **1.26.38**：① **文献库搜索历史**（`SearchScope.lit`，发起时记、空态摆历史块）。② **AI 四条路**：提示词原来只写网文 / 电子书两条主路、没有漫画与文献库，还留着「拿不准先 `search_novels`」→ 改成「网文 / 电子书 / 论文与公版书 / 漫画」四条**互斥**路。③ **新增 `search_papers` + `download_paper`**（`paper_tools.dart`）：检索跑满 `LitRepo` 七源（含 `search_books` 跳过的 Crossref / Sci-Hub，支持 DOI），下载走文献页口径（`lit://` 去重）。④ **付费章不是抓不到**：`downloadBook` 的 `_fillGaps`（60 源跨源补章）早就内建，缺的是提示词 —— 现在要求「先抓再如实汇报」，并删掉提示词里从未实现的 `fetch_manga`。⑤ **平板全页适配**：新增 `NavBack`（图标中心恒定 28dp，替换 21 处各自实现）/ `TabletFrame`（先判 `Layout.isTablet`，手机横屏不算平板）/ `TabletActionRow`（平板按钮封 240 不拉长）；**`PageChrome` 的 header 不再跟着内容列收窄** —— 那正是「返回键跑到屏幕中间」的成因；书 / 漫画详情平板上补一条信息条（进度 / 书源 / 字数 / 更新时间）。⑥ **AI 聊聊按大厂布局重排**：对话列 820、用户气泡改浅底、输入区改悬浮圆角卡片（手机端同步）。⑦ **探索页推荐权重**：番茄 / 七猫从「被排除」改成第一梯队保底 14 条 + 中小源补充（优先有作者）+ 两段交错。测试 1470 通过 / 1 skip。
- **1.26.37**：借鉴 GitHub `sui1559/Copycopy` 落四条。① **音量键翻页**：Dart 侧 `HardwareKeyboard` 在部分 ROM 收不到音量键（系统先消费），改到原生 `MainActivity.dispatchKeyEvent` 拦（在音量服务之前）；`repeatCount == 0` 才上报（长按连发会翻几十页）、DOWN 与 UP 都 `return true`（只吞 DOWN 松手补一次音量）、只在 `volumeKeyEnabled` 时拦；新开 `moyue/volume` 通道（原生主动推，与 `moyue/native` 的请求-响应语义不同）；可见性三处 `didPushNext` 交回 / `didPopNext` 收回 / 漫画 `_openDetail` 前交回。② **翻页模式预取**：`PageView` 没有 `scrollCacheExtent` 也不开 `allowImplicitScrolling`，每翻一页现场取图 → 白一下；`_prefetchPages(from, n:3)` 起点取**本屏最后一张**（`i*perPage + perPage-1`，用本屏第一张会浪费一个名额），`onPageChanged` 与 `_afterLoad` 各补一次。③ **文库探测**：WebView 只有一把导航锁（`_navGate`）+ 跨源 CORS，并行竞速物理不成立，只能缩短串行 —— 单候选 7s 硬超时（128s→28s）+ 10 分钟 TTL + `_probing` 重入保护（并发探测会互改 `baseUrl`，两边都判失败）。④ **正文繁转简**：OpenCC 词表 3227 单字 + 520 词组（162 条锁定），`著→着` 进单字表解决「睡著→睡着」，再把 `著名/著作/原著…` 21 词锁定为原文 —— 这正是 Copycopy `map['著']='着'` 无词组兜底导致「著名→着名」的修法；`乾坤/乾隆` 锁定挡 `乾→干`，`藉` 一对多走词组层。引擎按**码点**匹配（扩展 B 区 66 字占两 UTF-16 单元，`codeUnitAt` 会整批失配）。测试 1436 通过 / 1 skip。
- **1.26.36**：无新需求，全是 v1.26.35 的自测缺陷。① **平板 3 列封面被拉成竖条**（写死 `crossAxisCount` + 固定 `childAspectRatio` 在变宽下必然如此：格宽 325 → 格高 560）→ 新增 `Layout.bookGridColumnsFor`，取「格宽 ≤ 180 的最小列数」，手机 3 / 600 屏 4 / 1024 屏 6，单调逐列增。② **`gridColumnsFor` 漏算列间隙**（`(content/minCell).floor()`，8 列凭空丢 84dp，尾列被裁）→ 新增 `Layout.gridColumnsForGaps` 按 `(content+gap)/(minCell+gap)` 求解，漫画分段改用它。③ **纯 `floor()` 把手机 3 列压成 2 列（自己踩的）** → `gridColumnsForGaps` 留 5% `tolerance`，328 回 3 列、868 仍被挡。④ **标题行大字号溢出** → 「找书」与「文献库」各包 `Flexible` + 省略号，挤压先省文字不切按钮。⑤ **找书页历史不该按分段分叉**（漫画分段写了 `scope: comic`，与漫画书城串了）→ 整页统一 `novel`，源码断言 `RegExp(r'scope:\s*_kind\s*==')` 不匹配。测试 1399 通过 / 1 skip。
- **1.26.35**：六条点名需求。① 设置页「关于」移到末位（顺序表 `SettingsPage.kTitlesInOrder` + 源码顺序断言）。② AI 助手分组标题加「实验性」小字（`SettingsSection.badge` → `IosGroup.headerBadge` → `IosSectionHeader.badge`；平板左栏小字挂第二行）。③ 找书页标题行加 AI 胶囊入口，`AssistantChatPage(initialPrompt:)` 只预填不发送。④ 小说/漫画空态加「搜不到？让 AI 帮找」（漫画仅在真搜过后出现）。⑤ 结果改 3 列 × n 行网格（`_bookCard`，aspect 0.58，v1.26.36 起列数由 `bookGridColumnsFor` 推算而非写死 3）。⑥ `Layout.contentMaxWidthFor` 统一平板宽度（600–840 给 720/900，840+ 给 1000/1120），取代「小说 720 / 漫画满宽」的分段各一套。⑦ `AppState.searchHistoryByScope` 三处独立历史（`novel`/`comic`/`wenku` 各 20 条，顶层 `history` 始终镜像 `novel`，旧档归 `novel`），公共组件 `lib/ui/search_history.dart`。测试 1387 通过 / 1 skip。
- **1.26.34**：搜索流取消 + 三处内存缓存加帽（纯资源清理，无新功能）。① **搜索页切模式/清空不取消 `_sub`**：旧流继续灌列表、慢速定时器还在跑 → 新增 `_cancelRun()`（`_sub?.cancel()` + `_slowTimer?.cancel()` + `_mangaGen++`），在「小说/漫画」分段切换与 `onClear` 两处调用并复位。② **漫画搜索 `await` 不可中断** → `int _mangaGen` 轮次号，三处 `setState` 前 `if (!mounted || gen != _mangaGen) return;`。③ **`MangaRepository.maxDetailCache = 48`**（`MangaDetail` 带整本目录，原无界）。④ **`WebNovelService._index` 按 `at` 裁到 `_maxKeywords*2=60`**（跳过当前 kw）。⑤ **`maxRegistry = 2000`** 插入序 FIFO、`register` 先 `remove` 再插保最新。测试 1362 通过 / 1 skip。
- **1.26.33**：搜书输入框跨页收键盘 + Dock 折射/模糊各 +10%。① **输入框焦点跨页残留**：四 tab 常驻 PageView，搜索框 `FocusNode` 一直活着 → 切去别的页软键盘被反复拉起。改三处统一 `unfocus`：Shell 全局 `searchPageActive`（切 tab）、`RouteAware.didPushNext`（push 详情/文献库）、`WidgetsBindingObserver`（退后台）；只收键盘不清内容。② **Dock 光学 +10%**：容器 `GlassBlur 4→4.4`、`lens 24→26.4`；水膜 `11/-15.4/0.1837/色散0.55`；页面层 `4.4/-8.8/0.044`（修可读性）。测试 1361 通过 / 1 skip。
- **1.26.32**：搜索相关性排序统一 + 任务面板扫除死角。① **小说搜索**新增 `sortHitsByRelevance`（全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120 + 长度 + 作者），补上缺失的前缀档、稳定排序、「书名是关键词子串」不要求 ≥3 字。② **漫画搜索**新增 `rankBriefsByRelevance` 同口径，顺带修「书名是关键词片段被当推荐位丢弃」的真丢结果 bug。③ **任务面板** `_onBoard` 每次变动调 `_ensureSweep()`，修「跑着的任务完成那一刻无人排扫除、已完成永久挂着」。测试 1361 通过 / 1 skip。

- **1.26.31**：五处用户点名修复。① **阅读页插图不显示但点开大图能看**：`_load()` 先 `_loading = false` 再 await 补图，首帧已把 `image://` 行画成「［插图缺失］」并落进 `_paraCache` → 永远停在缺失态；改取图/补图排到 `_loading = false` 前，缺失文案换可点重试 `_recoverWenkuFigures(force: true)`。② **AI 找书无排序**：`BookSearchService.rankByRelevance`（全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120 + 作者 +24 + 年份 +8，同分保序）。③ **「关于」页文案臃肿**：六分组压成要点式，应用名纠正「耄耋阅读」。④ **AI 卡片重启后点不开**：`NovelCardView` 自带 `sourceUrl/bookUrl/intro/lastChapter`，反查失败即重建 `WebNovelHit` 并 `register`。⑤ **任务看板**：`TaskBoard.finishedAt` 修「刚完成即被当超期清掉」、`copyWith` 改哨兵 `error`、「AI 抓整本」可停（`cancelFetch`）。测试 1351 通过 / 1 skip。
- **1.26.30**：详情页三路分流 / 插图补取与整页宽 / 后台任务看板（六件事，全是用户点名）。① **详情页误报「书源已被删除」**：`DetailPage._load()` 按「正文在哪」分流 —— 本机书（`local`/`lit`）走新增 `AppState.readLocalChapters(bookKey)`（读 `meta.json`，坏/缺按磁盘 `<n>.txt` 真实序号兜底），文库书走 `_loadWenku()`（`wenku.detail`+`wenku.toc`），都不命中才报源已删。② **轻小说读不出插图**：`_attachImages` 取图全失败时保留 `image://` 标记（原来整段删掉 → 连「该有图」的判据都没了），阅读页 `_recoverWenkuFigures` 发现「有标记没文件」回站点重取，`_fetchImage` 重试一次。③ **滚到插图滑不动**：`fitWidth` 解码前高度 0 → extent 突跳吃手势；改 `instantiateImageCodec(targetWidth:32)` 只解小图问宽高比、`SizedBox` 先占高、`OverflowBox` 顶到整页宽、不加纵向手势。④ **任务看板**：新建 `task_board.dart`（单例 begin/update/finish + 10s 保留）+ `download_tasks_page.dart`；下载/合成音频/全源扫描/AI 抓整本四条链路登记，下载页 AppBar 沙漏+红点、设置页「下载任务」行，停止键按类型分派。⑤ **下载清单按 mtime 倒序**：`listCache`/`listComicCache`/`lit.listFiles` 全改按文件 mtime 倒序（组级取最大 mtime，刚补一章自动浮顶）。⑥ **探索页去 mangadex**：`_loadManga` 源过滤 + `init` 恢复旧缓存都跳过它；`MangaRepository.detail` 源缺失改抛 `notFound` 不再退回 `active`。测试 1342 通过 / 1 skip（新增 `task_board_test` 8 + `v12630_regressions_test` 8）。

- **1.26.28**：运行态按会话隔离。`AgentRunner` 单例的 `busy/running` 是全进程的，`_send()` 只看全局 `busy` 决定走「中途引导」——A 会话后台跑时，用户在 B 会话发消息会被 `steer` 写进 **A 的当前轮**（输入串到别的对话），且 B 的输入框显示成停止键（一点误停 A）。新增 `runsFor(会话)` / `busyForOther(会话)` 两谓词：`_running` 改为「本会话在不在跑」，`_send` 三路分流（别的会话占着→提示先停/等；本会话说→引导；否则→正常开始），`_stopRun` 加会话守卫。测试 1321 通过 / 1 skip。

- **1.26.27**：章节插图 / 漫画图片补「是不是真图」校验（v1.26.25 封面坏字节同款病）。图床回 HTTP 200 + HTML（404/风控/CF 质询页）被当 `.png` 落盘，阅读页渲染成破图且永不自愈。复用 `looksLikeImage`：写入过滤、读取自愈删脏文件、文库 `_fetchImage` 和漫画 `_loadImage` 补魔数校验。另修「全源扫描任务卡串到无关对话」：给扫描记发起会话（`scanSessionId`），进度卡与 `novel_scan_status` 只在该会话生效。测试 1317 通过 / 1 skip。

- **1.26.26**：AI 历史会话面板补「删除」。原来只能选/新建/导入/导出，单条会话删不掉（`SessionStore.deleteSession` 早就有，UI 从未接上；设置页还写着「可在历史里删」）。现在每行末尾删除键 + 左滑（`Dismissible`）两条路径，都先弹确认再删。删到当前会话时面板留在原地，关面板后若 `current == null` 自动补一条新会话（否则空输入框无处落消息）。测试 1310 通过 / 1 skip。

- **1.26.25**：转出 AI 助手做非 AI 模块。① 修封面坏字节污染 —— `CoverStore` 从不校验拿到的是不是图，404/风控 HTML 被当封面存下还 `pin` 死，那本书从此永久没封面；新增 `looksLikeImage()` 挡在网络/磁盘/写盘三条入口，旧脏文件读到即删自愈。② AI 抓的书改成「按书源书入库」：带真实 sourceUrl/coverUrl，正文进章节缓存，封面落本地 `file://` —— 能进详情页、有封面，和手动下载一致。③ 推荐页改名「探索」+ 随机化：小说随机 7 家书源随机词只取带封面的（不再钉死番茄），漫画全图源洗牌 + 腾讯榜单兜底。④ AI 聊天顶栏删「AI 助手」大字（与功能键重叠）。⑤ 设置页「我的」→「设置」。测试 1307 通过 / 1 skip。

- **1.26.15**：空会话推荐问句每天用免费源生成一组（进页面才刷、当天只刷一次），点击只填入输入框；系统提示加「工具可用即用」。
- **1.26.16**：`AgentRunner` 单例接管运行 —— 退出对话任务继续；运行中发送键变停止方块；运行中发消息 = 中途引导（写进当前轮分支，`onRoundStart(messages)` 判断是否已带上，没带上自动续一轮）；删掉语音输入。
- **1.26.17**：整本抓取断点续传（每章落 `novel_fetch/.work/<key>/`）；缺章跨源按章号对齐补章；书名自动降级两次；书源健康度评分参与排序（`source_stats.json`）。
- **1.26.18**：加号导入文件（TXT/MD/EPUB/DOCX…，PDF 明确不支持）；AI 助手标「实验性」；「AI 产物」页 + `create_artifact` 工具；`read_book_text` 只读读书（书可看不可改）。
- **1.26.19**：`IndexWarmer` 夜间索引预热（23:00–07:00 + 前台 + 90 秒无触摸，补没扫完的关键词，4 分钟/词，退后台即停）；`_scanRest` 抽出 `visible` 通道让预热不抢界面状态；`find_in_book` 书内搜索（本地书全文 / 在线书只搜已下载章节，6 秒预算）；提示词 3.05；AI 产物加复制/分享。
- **1.26.20**：停止键真的掐断 HTTP 流（`LlmFcClient.abort` → `LlmAborted`），已生成的半截落盘不丢；`clipHistory` 压缩更早的长工具结果（最近 8 条原样），防 64k 上下文顶穿。
- **1.26.21**：自动上下文压缩（超 24k token 把最早一段压成四段式摘要、滚动更新、存 `assistant/summaries.json`、游标带指纹防分支错位）；`update_artifact` / `list_artifacts`（原地改稿不再攒 `(2)(3)` 副本，8MB 上限）；预热认插电（`batteryState` 粘性广播，插电放开时间窗，并修「22:50 打开后整夜不预热」的漏洞）。
- **1.26.24**：补三处「静默收场」—— 摘要期间显示「正在整理上下文…」；用满 6 轮报明「没收敛」；`appendToBranch` 返回 `ChatMessage?`，会话被删立刻收工（不再白烧 token）。
- **1.26.23**：再修六个 —— GBK 附件乱码（三级解码）、同名工具结果错配（按 callId）、steer 漏清附件、书名空 key 静默命中第一本、多词搜索计数虚高、摘要与条数窗口互相打架（`fitBudget`）。
- **1.26.22**：修 1.26.21 的六个 bug —— 只改名会抹掉正文、非原子写、同名没真加序号、指纹用 `Object.hash` 冷启动必变（摘要白压）、摘要并发读盘互相覆盖、窗口切出孤儿 tool 导致 400、停止后 `_launch` 漏一帧。
- 全量 **1298 通过 / 1 skip**；APK 31,391,706 B / sha256 `e7156d282679e8e0072df9cd0e51705dede47a3dc0fc393e4ce5060fc3e9a2a8` / `libapp.so` 14,484,360 B / sha256 `0f0a29bd399e61eceee7a159b56e022e3850679ea1d5f2a1c91dfdda87de1143` / badging `1.26.24 / 194` / 签名 `ac1ccc8f…fa1f3` 不变。

### v1.26.14 撤掉「封面离屏不加载」（用户否掉 v1.26.13 的做法）

- 用户口径：「不要在其他书远离屏幕了就关掉他封面的加载，一直在内存中，随地预防用户上下滑动造成的反复加载封面而卡顿；直到用户去其他功能了再恢复原逻辑」。
- 撤销：`CoverFlowGate` 的 `setVisibleRange` / `inWindow` / `windowRev` 全部删除，`_pump()` 不再按位置过滤；书架页删掉 `_updateCoverWindow()` 与三处调用。
- 保留：滚动期 `setScrolling(true)` 暂停取图（停稳 80ms 续上）、一次只出一张、严格按书架位置排队 —— 防卡顿靠这三件，不靠掐掉离屏的。
- 内存：`CoverStore._remember` 淘汰改为**先淘汰未钉住的**（搜索/推荐临时封面），书架封面最后才动；全钉住时仍按最旧淘汰（硬上限 40MB）。
- Z-Library 登录弹窗：`showIosSheet` 新增 `tint`，本弹窗用 `AppColors.surface` 98.5% 不透明 —— 设置页文字密集，六成遮挡的玻璃仍会透出字影，看起来像两段内容重合。模糊层未删。
- 全量 **1176 通过 / 1 skip**；APK 31,260,634 B / sha256 `e2cca6ec659b6b336691107c29827ea87b75628c7b273acd82ec259c433abfa1` / `libapp.so` 14,353,288 B / sha256 `57b20f7d1795aacaf58d2bb02beeeaec3074d7d0477336102e97230a0dd19f39` / badging `1.26.14 / 184` / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.14.apk`。

### v1.26.13 书架封面按可视窗口加载（离屏不取图）

- 用户口径（原话）：「当用户在书架的时候不要用户上滑了下滑了，其他书远离屏幕了就关掉他封面的加载……预防用户上下滑动造成的反复加载封面而卡顿，直到用户去其他功能了再恢复原逻辑」。
- 真因不是「没做缓存」——`CoverStore` 早就是内存 LRU + 磁盘 + `pin`。真因是 `Sliver` 的 `cacheExtent`（默认 250dp）：**滚出屏幕一两屏的格子还活着，停稳后照样 `peek` / 读盘 / 联网 / 排队解码**。几百本来回滑几次就是几千次「取字节 → 解码 → 塞 imageCache → 被挤掉」，其中绝大多数用户根本看不见。
- 做法：`CoverFlowGate` 增加**可视窗口**（`setVisibleRange(from,to)` + `windowRev`）。
  - `_pump()` 只挑窗口内的票出图；窗口外的票**留在队列里**（不 `abandon`，滑回来立刻接着出，不用重新发请求）。
  - `Cover._kick()` 在窗口外**直接返回**：不 peek、不 `readAsBytes`、不联网。窗口滑到它身上时由 `windowRev` 唤醒、重新领票。
  - `order < 0` 的置顶续读卡永远算可见（否则书架顶部那张卡会一直灰着）。
- 窗口怎么算（`ShelfPage._updateCoverWindow`）：`scroll.pixels / 行高` 估算首末行，**上下各留 3 行余量**。这是刻意的取舍：算歪了最多多加载十几张，而**漏掉正在看的那一行就是满屏灰**（不可接受）。滚动中每帧算（`setVisibleRange` 内部判等，没变就静默）、停稳 80ms 再算、首帧 postFrame 算一次；`dispose` 时 `setVisibleRange(-1,-1)` 恢复不限。
- 没有去 `evict` 已经解好的位图：滚回来重新解码一次反而更卡。已加载的图交给 `imageCache` 自己 LRU，这里只掐「还没加载的」。
- 验证：`flutter analyze lib` 0 error / 0 warning；全量 **1179 通过 / 1 skip / 0 fail**（`cover_flow_gate_test` +6：窗口外不放行 / 滑进窗口自动放行且不必重新 request / 负数下标恒可见 / 恢复不限 / 只在真变化时通知）。
  - APK 31,260,634 B / sha256 `23a4a767998b4feed278439015eedad4f348bb300af998551950c37d072157fe` / `libapp.so` 14,353,288 B / sha256 `8f5b749ea5007d0f830959c2e1ee7c341c54de4598f24dddb038d197ec481f70` / badging `1.26.13 / 183` / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.13.apk`。
- **未在真机验收**：快速上下滑的手感、老机型（低内存）上的实际收益、以及「窗口估算在平板上准不准」（平板 6 列，行高公式相同但文字区高度可能不同）。

### v1.26.12 全源搜索两段式 + 思维链 + 回答元信息 + Z-Library 镜像选择

- 用户口径（原话）：「两段式（推荐）」「添加类似 workbuddy 一样的可以看到思维链和思考过程可以展开和收起」「AI 生成的会话下面添加信息：时间 / 产出结果的具体时间」「弹出登录 zlibrary 账号的时候只弹出组件和文字，跟后面的重合了可读性很差，下面的不要让用户填写镜像源，内置很多个让用户自己选或者填写」。
- **两段式**：2460 个源 / 6 并发 / 20 秒，最多只能跑 40~80 个，旧实现到点 `sub.cancel()` 全掐 —— 排在后面的源永远轮不到，这才是「冷门书搜不到」的真因。
  - 第一段：权重最高 60 个源、20 秒必返回，模型立刻能回话。第二段：后台 10 并发扫剩余源（上限 10 分钟），命中就 `notifyListeners()`（节流 2s / 30 源一次，否则整页重建两千次）。
  - 索引 `<files>/assistant/novel_index.json`：按关键词存 `{at, scanned[], hits[]}`。`scanned` 是断点续扫的依据，`hits` 让常见书下次秒出；只留最近 30 个关键词。
  - 新增 `novel_scan_status` 工具 + 聊天页进度条。`SourceRepo.search` 新增 `skipUrls`。
- **思维链**：`streamChat` 认三种字段（`reasoning_content` / `reasoning` / `thinking`）→ `AgentEvent.reasoning` → 独立缓冲区。**只进 `toStorageJson`，绝不进 `toJson`**（回填给模型多数网关 400）。`_ThinkingPanel` 默认展开、正文一开始输出自动收起、用户点过之后不再自动折叠。
- **元信息**：`ChatMessage` 新增 `at` / `model`。时间取消息自身（不是会话 `updatedAt` —— 一轮里工具消息会不停刷新它）。显示为 `模型名 · 11月26日 22:35 · 12.4 秒 · 1.2k tokens`，服务端不回报 token 就跳过那一段。
- **Z-Library 登录**：以前是裸 `showModalBottomSheet(backgroundColor: Colors.transparent)`，内容直接浮在设置页文字上（两层字叠一起，用户截图可证）。改用标准 `showSheet`（玻璃背板 + 遮罩 + 抓手），表单包 `SingleChildScrollView` 防键盘顶出。域名从必填输入框改成一排内置镜像 chip（`fallbackHosts` 12 个）+「自动」+「自定义」。
- 验证：全量 **1173 通过 / 1 skip**（`llm_reasoning_test` 5 + `novel_index_test` 4）。APK 31,260,634 B / sha256 `918ebf5a1d3cfcde5afc1581573c9d2b81a3220dd03c527800bdce2e604b92c8` / badging `1.26.12 / 182`。
- **未在真机验收**：后台扫描在息屏 / 切后台时会被系统挂起（Dart isolate 限制，无法完全规避），以及 2460 个源跑满 10 分钟的耗电与流量。

### v1.26.11 AI 能搜/下中文网络小说（全本）+ 导出 EPUB + 模型列表 + 消息菜单 + 应用内浏览器

- 用户口径（原话节选）：「2460 个的书源他无法使用，给他工具，更多权限」「搜索会搜单字不搜书名」「要像爬虫一样爬一整本」「添加一个格式转换器」「阅读器点网址能直接进去」「回答下面标注时间和 token」。
- **先验证再写代码**：实网确认 `xiaoxiaoshuo8.com` 能整本拿下（5.94 MB / 324 万字 / 780 章 / GBK，TXT 打包与逐章页都通），`sfacg` 只有免费章（第 30 章起付费，92/688）。确认工具链可行之后才动 App。
- **AI 以前根本看不到中文网文**：`search_books` 打的是 LibGen/Gutenberg/arXiv/Z-Library/Anna's。新增 `search_novels` / `fetch_novel` 两个工具（`lib/assistant/search/web_novel_service.dart`），把「本机启用的全部书源」接给模型：并发 5 路逐章抓正文 → 拼 UTF-8 TXT → 走既有 `importLocalFile` 入库。抓完是本地书，源站挂了也能读。
- **三个「错了也不报错」的坑**（都在这一步里）：
  - `pending` 用 `landed` 减 → 冷门书在几百个源里全空时谎报「还有几百个源没跑完」，看起来像卡死。改用 `reported`（每源必上报一次）。
  - sfacg 的章节名 `1~前世今生` / `☆ 序` 不被 `importer` 的正则识别 → 整本书切成「第 N 部分」，目录消失。新增 `looksLikeChapterTitle()`，正则补 `数字~标题` 分支但**不认 `.`**（否则「3.5米」这种正文行会变章节），认不出就补 `第 N 章` 前缀。
  - `Book.isLocal` 只认 `'local'`，而 EPUB 走文献库时 `sourceUrl` 是 `'lit'` → 阅读器去查书源 → 报**「书源已被删除」**。这就是「EPUB 打不开」的真因。判据改成「正文在哪」。
- **格式转换器**：`convert_book` 把书架上的书导出成 EPUB3（`archive` 手写，mimetype 不压缩且首位 / container.xml / opf / nav / 每章 XHTML）或 TXT。产出的 EPUB 用外部 `zipfile` 复核过：`compress_type=0`、XML 全部可解析。MOBI/AZW3/PDF 明确不支持。
- **配置页拉取模型**：`GET {base}/models`，兼容三种响应形状；地址带 `/chat/completions` 也能换对；空列表 = 网关没实现，退回手填。
- **耗时与 token**：`ChatMessage` 增加 `elapsedMs/promptTokens/completionTokens`（只进存档，不进请求体）。`usage` 可能出现在 `choices` 为空的 chunk 里，必须在判断 `choices` 之前取。**服务端不回报就不显示 token**，不估算。
- **长按提问 → 悬浮菜单**（复制/修改/追问）；**应用内浏览器**（`InAppWebPage`，只放行 http(s)，不复用常驻的 `GoWebChannel` 以免污染抓取会话）。
- 验证：`flutter analyze lib` 0 error / 0 warning；全量 **1164 通过 / 1 skip / 0 fail**。新增文件 `lib/assistant/search/web_novel_service.dart`、`lib/assistant/tools/convert_tools.dart`、`lib/data/book_convert.dart`、`lib/assistant/ui/web_view_page.dart`、`test/web_novel_test.dart`、`test/book_convert_test.dart`、`test/model_list_test.dart`、`tool/epub_probe.dart`。
  - APK 31,195,094 B / sha256 `58f8b98ec7b8e180f4573a7e88492de8bb2de28f605d7556624e8e23a800ddc2` / `libapp.so` 14,287,752 B / sha256 `79c2ae242586606fb6c94eef63e38efe3c8ff2b853a0cbdc0ced3c20021affd8` / badging `1.26.11 / 181` / arm64-v8a / targetSdk 36 / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.11.apk`。
- **未在真机验收**：全本抓取（几百章、几分钟）、应用内浏览器、长按菜单的位置手感、EPUB 在第三方阅读器里的实际打开效果。这些都需要真机 + 有效网络。

### v1.26.10 文献链路五处静默错误 + 「有 OA 只给落地页」闭环

- 用户口径（原话）：「继续优化」。
- 这一版**没有做泛重构**，只盯着「自己刚引入的、错了也不报错只是结果变错」的缺陷修 —— 这类缺陷单测抓不到，实网冒烟也未必触发，但一旦触发就是在毁数据或给出错话。
- **① DOI 落盘指纹系统性碰撞**（`lib/lit/lit_fingerprint.dart`，新）：旧算法把 id 去标点截 12 位，`10.1038/nature12373` 与 `…374` 去标点后都是 `101038nature`，`10.1016/j.cell.2020.01.001` 与 `…002` 都是 `101016jcell2` → 后下的**静默覆盖**先下的，用户看到的是「下载成功」，打开的却是另一篇论文。现在非 md5 走 sha1 前 12 位（定长小写十六进制）；**Libgen / Anna 的 32 位 md5 仍然直接取前 12 位**（不走 sha1）——换算法等于让所有已下载文件变成「没下过」，代价更大。`book_search_service._fp` 与 `LitRepo._pathFor` 必须同算法，已统一，否则两条下载路落到两个文件名。
- **② Anna's Archive 下载链接一条都提取不到**：真实形态是 `/slow_download/<md5>/<n>` 与 `/fast_download/<md5>/<n>`，而 `/slow_download/` 里**没有** `/download/` 子串 —— 旧正则全部落空，下载 100% 失败。改为打分制：`/fast_download|/slow_download|/dl/|/download/|get.php` 100 分、`/fd/` 80 分、裸后缀（`.epub|.pdf|.mobi|…`）40 分。**刻意让页面里「相关推荐」的 `.pdf` 链接（40 分）压不过真端点（100 分）**，否则会下成另一本书。
- **③ 不带 DOI 时界面永久显示「⏳ 还在等：Unpaywall」**：Unpaywall 是查询器不是检索器，查询里没 DOI 时根本不会被调起，但界面拿 `allSources` 当 pending 列表。现在 `LitRepo.sourcesFor(query, only:)` 把「这一轮真会发请求的源」收敛到一处，界面直接问它要。**这个函数的判据必须和 `search()` 里的 `doiOf` 判断一致**，两处写两份就是重新引入同一个 bug。
- **④ 空态文案与实际调度不符**：`lit_progress.dart` 还写着「搜 DOI 会直接走 Sci-Hub」，而 v1.26.9 早就改成 Unpaywall 优先。文案错了不会崩，只会让人以为功能没做。
- **⑤ 「有 OA 但无 PDF 直链」被误报成「没有开放获取版本」**：PMC / 机构库是**常态**——有合法全文，只是要进页面再点一次下载。这句话是错的，且错的方向对用户最不利（他会以为这篇没有免费版）。
  - `UnpaywallSource.probeLanding` 返回 `directUrl: null` + 落地页的命中（`lookup` = `parse(...) ?? probeLanding(...)`）。
  - `LitNetException` 新增 `landingUrl` 字段：**链接给按钮，不给文案**。以前拼在 message 里，界面只能靠「有没有 http 子串」正则抠，文案一改写就抠错。
  - 详情页：失败横幅多一个「打开原文页」按钮；`UnpaywallSource.isLandingOnly(hit)` 判出这条命中只有落地页时，底部主键直接改说「打开原文页」，下载/分享/加书架三颗键一并禁用 —— 让人先点一次注定失败的操作去领一句报错，是最差的引导。
  - **判定必须在源这一侧按 `source` 做**：`directUrl == null` 在 Unpaywall 是「只有页面」，在 Libgen 是「还没换票据」，两个 null 长一样、含义相反。界面自己按 null 判会把 Libgen 的正常条目锁死成不能下载。`test/lit_landing_test.dart` 有反例钉住。
  - 原生新增 `openUrl`（`MainActivity.kt` + `Native.openUrl`）：只收 http(s)，其它 scheme 原生侧就拒（防 `intent://` 借道拉起任意组件）；没有浏览器时退化为「地址已复制到剪贴板」。**没有为这一件事再拉一个插件** —— 本项目的原生桥就一个 MethodChannel，为打开链接加依赖不划算。
- 验证：`flutter analyze lib` 0 error / 0 warning；全量 **1127 通过 / 1 skip / 0 fail**（新增 `lit_fingerprint_test` 14 + `lit_landing_test` 7）。新增文件 `lib/lit/lit_fingerprint.dart`、`test/lit_fingerprint_test.dart`、`test/lit_landing_test.dart`。
  - APK 31,129,562 B / sha256 `8bbec833edfca1728fbf9787fe940cd521ca2270a23e13a1ac65209a9cac22df` / `libapp.so` 14,222,216 B / sha256 `4028ca93c085d63127c7507694f58db58b0f7a3b39915acdc962363e304fe718` / badging `1.26.10 / 180` / arm64-v8a / targetSdk 36 / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.10.apk`。
- **仍未验证的一项**：`https://pmc.ncbi.nlm.nih.gov/...` 在本环境 000，所以「PMC 落地页能否推出 `pdf/main.pdf` 直链」这条猜想**没有落地** —— `landingUrl` 只当展示入口用，不假装能转直链。将来网络通了再试，通了可以把 `bestPdfUrl` 补一条从落地页推直链的分支。

### v1.26.9 Unpaywall 合法 OA 源 + Anna's Archive 镜像与 DDoS-Guard 通道 + Z-Library 自定义域名登录

- 用户口径（原话）：「使用heartleo/zlib不是要登陆zlibry的账号吗，如果用户要调用，你要做用户登录的接口，yashimosh/biblio-mcp … vernikr/biblio-mcp … jmrplens/libgen-mcp … 这几个试一下」。
- **三个上游仓库为什么不能直接用**：`yashimosh/biblio-mcp`、`vernikr/biblio-mcp`、`jmrplens/libgen-mcp` 都是**本地 stdio 进程**（Node / Go），Flutter 里起不来；只能移植它们真正调用的 HTTP 接口。而它们的镜像表在境内**全部不通**（照搬是负收益）。所以这一版只移植了唯一真正缺失的能力：**Unpaywall**。
- **Unpaywall**（`lib/lit/unpaywall_source.dart`，新）：
  - `GET api.unpaywall.org/v2/{doi}?email=`，免 key 免登录，2026-12 实测境内 **200**。
  - `allSources` 插在 `scihub` **之前**：同一篇 DOI 先拿出版社自己放出来的合法 OA（CC / 机构库 / PMC），没有才退灰色渠道。这是对原有链路的实质纠正 —— 以前 Crossref 命中直接跳 Sci-Hub，等于对每篇有 OA 的论文都绕了一次付费墙。
  - **只认 `url_for_pdf`，不认 `url`**：`url` 常常是 PMC 文章页，拿去下载只会得到一张 HTML。`best_oa_location` 优先，其次遍历 `oa_locations`；`ftp://` 与协议相对地址一律拒。
  - `lookup()` **永不抛异常**（返回 null）：这是「下载前的加分项」，它挂了应退回 Sci-Hub，不该让整次下载失败。
  - `parse()` / `bestPdfUrl()` / `doiOf()` 全是静态纯函数，19 条离线断言钉住「什么时候必须返回 null」（`is_oa:false` / 只有 `url` / `ftp://` / 非 JSON）。
- **Anna's Archive**（`lib/assistant/search/anna_source.dart`，重写）：
  - 镜像表实测（2026-12）：`.org` / `.se` / `.li` **全部 000**（注册商下线 / 不再解析 / 永久删除），只有 **`.gl` 回 302**；`.gd` / `.pk` 保留作候选。已下线的三个从表里删掉（`test/unpaywall_anna_test.dart` 钉住）。
  - `.gl` 那 302 跟进去是 **DDoS-Guard JS 挑战页**（403，`<title>DDoS-Guard</title>`，902 字节 + `check.ddos-guard.net/check.js`）—— `HttpClient` 不执行 JS，永远过不去。所以加了两级通道：**① 纯 HTTP 先试（快）→ ② 判成拦截页就升级到常驻 WebView**（复用 `GoWebChannel`，真实浏览器自己解质询，再从同源页面 `fetch()` 拿 HTML）。
  - `isBlockedPage()` **只看特征词不看长度**：挑战页小（902 B）但空页 / 502 也小，只看长度会把「镜像挂了」误报成「被质询」，用户拿到的建议就错了。
  - 详情页下载同样走这条通道（`AnnaSource.fetchDetailHtml` 静态方法），否则会出现「搜索能出结果、点下载必然 403」的割裂 —— `book_search_service._downloadFromDetailPage` 现在对 anna 单独分支。
- **Z-Library 登录接口**（`lib/assistant/ui/settings_page.dart`）：
  - 登录链路 v1.26.6 已完整（`POST /eapi/user/login` → `remix_userid`/`remix_userkey` → `ZlibAccount.saveSession` 落 `assistant/zlib.json`，密码不落盘；下载时 `_downloadZlibEapi` 判 `acc.loggedIn`）。**缺的是「域名不可换」**：内置 `fallbackHosts` 五个域名（`z-lib.gd` / `z-lib.sk` / `zh.z-lib.gs` / `z-lib.gs` / `singlelogin.re`）在本环境实测**全部 000**，用户永远登不上、也没法自己救。
  - 现在登录弹窗多了「域名」输入框（可留空逐个试内置表），已登录状态多一个「换域名」按钮重登。只做「像不像 URL」的粗校验 —— 域名天天轮换，硬编码白名单只会让用户在下一次轮换后再也登不上。
  - 失败文案把「登录被拒（账号密码错）」和「域名连不上」分开说，因为两者用户能做的事完全不同。
- 验证：新增 `test/unpaywall_anna_test.dart` 21 条（含「作者只有 `raw_author_name`」与「作者列表混字符串」两条回归 —— 实网探测发现 `/v2` 不给 `given`/`family`，只读那两个字段作者永远为空）；`test/lit_sources_extra_test.dart` 的 `allSources` 断言从 6 源改成 7 源并钉住「Unpaywall 必须排在 Sci-Hub 前」；`test/lit_stream_test.dart` 的顺序测试改成从 `allSources` 取键（不再硬编码源列表）。`flutter analyze lib` 0 error / 0 warning；全量 **1106 通过 / 1 skip / 0 fail**。实网冒烟 `dart run tool/unpaywall_probe.dart` 2/2 条拿到真 PDF（HTTP 206/200 + `%PDF-` 头）。
  - APK 31,129,558 B / sha256 `fc18c1058f24835a03563cba675baa3ebe3f024a0250ad07e4f598fcb941e9e5` / `libapp.so` 14,222,216 B / sha256 `86a93c5042b0fde1df00d6b35e549fb017ffa14947470f0b0d02d59ca497312d` / badging `1.26.9 / 179` / arm64-v8a / targetSdk 36 / 签名 `ac1ccc8f…fa1f3` 不变。
- **仍受网络限制的两项**（代码就绪，需有效网络验收）：
  - Z-Library 全部域名在本环境 000 / 无 DNS，登录与 EAPI 下载只能等「用户填一个能连的域名」或换网络。
  - Anna's Archive 只有 `.gl` 可达且被 DDoS-Guard 拦，需要设备上真的跑一次 WebView 才能验收浏览器通道（`GoWebChannel` 已在 `main.dart` 常驻挂载）。

### v1.26.8 轻小说文库章节插图（含 EPUB 插图）+ EPUB 解析健壮性重写

- 用户口径（原话）：①「打开不了epub格式的书，文件上正确的没有损坏的，就是无法阅读」；②「轻小说文库不能加载图片，也可能是整个阅读器不支持图片加载 就是一些小说章节中有图片，拉取轻小说文库的章节中本来有图片的，我的不能加载，上面那个项目可以加载，看看他的逻辑」（参考 `mikufoxxx/Wenku8_Flutter`）。
- **文库插图的两个断点**：
  - 断点一在解析：`WenkuParser.parseChapter` 的 `images` 一直有值，但正文清洗的 `anyTag` 把 `<img>` 连同位置一起剥掉 —— 图在哪一段之后永久丢失。现在先就地替换成哨兵 `\u0002img<N>\u0002`（正文里不可能出现的字符），清洗完再翻译成 `image://img:<N>`，位置即原位置。另把 `WenkuRules.chapterImg` 放宽成整标签匹配（单双引号 + `data-src`）：原版只匹配到 `src`，`<img … />` 结尾的 `/>` 会留在正文里变成一行乱码。
  - 断点二在编排：`chapterLines` 只返回 `content.text`，`images` 直接丢弃。现在 `_attachImages` 用 `WenkuSession.rawGet` 逐张取字节（**先 WebView 桥接再退 Dio** —— 文库在 Cloudflare 后，直连图床拿 403 挑战页），成功则 `PendingChapterImages.put('wk<bid>_<cid>', pages)`，正文改写成 `image://wk<bid>_<cid>:<序号>`。单张失败只删那一行，全部失败抹掉全部图片行（比留「插图缺失」更少困惑）。
- **`AppState.writeCached` 支持混排章**：旧版 `if (lines.length == 1 && isImageLine(lines.first))` —— 文字夹图的章节一行都不进这段，图永不落盘。现改为遍历所有 `image://` 行、按章键 take（同章只 take 一次）、按正文出现顺序编号落盘，与 `readChapterImages` 的「文件名数字序」严格对齐；中转站空时沿用盘上已有的图（重写同一章不弄丢图），一张都没有才判整章失败。
- **图片后缀按字节嗅探**（`AppState.imageExtOf`）：文库 / EPUB 插图多为 JPEG，以前一律 `.png`，字节与后缀不符会让导出/分享按后缀给的 MIME 出错。现在 PNG/JPEG/GIF/WEBP 各自后缀；`readChapterImages` 收全部图片后缀；同序号换格式重下清掉旧后缀文件（不留重复页）。
- **标记约定扩展**（`lib/data/chapter_images.dart`）：新增 `imageGroupKey`（取冒号前的章键）/ `imageLineIndex`（取序号，解析不出返回 **null 而不是 0** —— 返回 0 会静默取到第一张图）/ `remarkImageLines`（按 remap 重编号并保留位置，未覆盖的行整行删）。
- **阅读页**：`hasImageLine(_lines)` 分支**强制滚动模式**（翻页按字符切片会静默丢图）；`_chapterFigure` 内联渲染（`Image.file` + `gaplessPlayback`，点开 `InteractiveViewer` 5× 大图）；`_figureFile` 统一解 `epub:0` / `wk1_2:0` / 纯数字三种标记。
- **EPUB 打不开**：`_parseEpub` 全量重写（498 → 666 行）——
  - 路径反斜杠转正斜杠；`ZipDecoder(verify: false)`；
  - OPF 三路兜底：`container.xml` 宽松正则 → 扫全部 `.opf` → 扫 xml 找 `<package`；
  - manifest 属性逐条正则，**单双引号都认**、属性顺序任意；
  - spine 全空时退化成 manifest 里所有 html（很多导出工具不给 spine）；
  - EPUB2 封面 `<meta name="cover" content="id">` 兜底；
  - `blockish` 扩到 `p/div/br/h1-h6/li/tr/section/article/blockquote/figcaption`，纯插图页（`text.length < 20` 但有图）保留；
  - 插图按 `<img>` 出现顺序生成 `image://epub:<N>`，字节收进 `ImportedBook.chapterFigures`，导入后逐章 `writeChapterImages`，导入提示追加「含 N 张插图」。
- 验证：新增 `test/mixed_image_chapter_test.dart` 7 条 + `test/wenku_parser_test.dart` +4 条 + `test/importer_test.dart` +1 条（真 EPUB 走 `test/fixtures/测试插图.epub`，样本由 `tool/make_epub_fixture.dart` 生成，属性单引号 / `..` 相对路径 / 包内绝对路径三种坑都塞进去了）；`flutter analyze lib` 0 error / 0 warning；全量 **1085 通过 / 1 skip / 0 fail**。
  - APK 31,129,558 B / sha256 `c80abefa6c279d3a24274572c02441ffd350814c7eec68d3e8e580d25780229d` / `libapp.so` 14,222,216 B / sha256 `ef0b398cba405a265944539e0e5dfbf5bc557c5b4536dd9557b79f2ca185805d` / badging `1.26.8 / 178` / arm64-v8a / targetSdk 36 / 签名 `ac1ccc8f…fa1f3` 不变。

### v1.26.7 AI 助手四项借鉴（消息分支 / 语音 / 公式图表 / 会话 ZIP）

- 用户口径：「需要消息分支切换、语音输入/朗读频谱、KaTeX/Mermaid 渲染、会话历史 ZIP 导入导出」。
- 分支按**轮**切而不是按消息：`SessionTurn` + `TurnBranch`，`turn.active` 决定展示哪一版。重新生成用 `SessionStore.newBranch` + `appendToBranch`（固定落点，不按 role 猜位置）+ `Agent.run(reuseTurn: true)`（不重写 user 消息）。旧数据在 `AssistantSession.fromJson` 里按 `role == 'user'` 迁移；`toJson` 同时写 `turns` 与 `messages` 快照（旧版本可回退读）。
- 公式用 `flutter_math_fork`（纯 Dart 实现 KaTeX 规则，输出真 Widget，零字体零网络）—— 拒绝打包 KaTeX 本体（60 个字体 1.2 MB + JS 引擎）。定界符正则 `\$\$…\$\$|\$…\$|\\\(…\\\)|\\\[…\\\]`，块公式走 `MathStyle.display`。
- Mermaid 必须用本体（布局引擎 dagre/elk 无 Dart 等价物）：官方 `mermaid.min.js` 11.4.1（2,571,900 B）打进 `assets/mermaid/`，首次使用时连同薄壳 HTML 复制到 `Directory.systemTemp/mermaid/`，只读 WebView `file://` 加载，query 传 `code=<base64>`，JS 回传 `{type:'size', height}` 让外层按真实高度占位；8 秒超时 / 失败退化成可复制代码块。（`ThemeScope.peek()` 返回 int 版本号，判断明暗必须用 `AppColors.isDark`）
- 语音输入 `speech_to_text` 7.5.0，`onSoundLevelChange` 约 -2~10 → `((lv+2)/12).clamp(0,1)` + `level*0.55+n*0.45` 平滑，24 柱 `_SpectrumPainter`。朗读复用既有 `moyue/tts` 通道（**不碰 audio_service 前台服务** —— 念 AI 回答不该打断正在听的书），原生无完成回调故 500 ms 轮询 `isSpeaking` 收敛。Android 清单补 `RECORD_AUDIO` + `<queries><intent android:name="android.speech.RecognitionService">`（Android 11+ 包可见性）。
- 会话 ZIP：`moyue_ai_sessions_YYYYMMDD_HHmm.zip` = `manifest.json`（`{app:'moyue_reader/ai-sessions', format:1, …}`）+ `sessions/<id>.json`；导入也接受 `sessions.json` 数组形态；id 冲突 `renameIfConflict` 换新 id，重复导入不覆盖。读 zip 主动跳过 manifest（否则会被当成一条空会话）。
- 验证：`test/assistant_branch_render_test.dart` 15 条（轮次与分支 5 + Markdown/数学 6 + ZIP 4）；全量 1069 → 本次 1085。

### v1.26.6 AI 助手联网搜索（免费源）+ 模型切换上拉框 + Z-Library EAPI 直连 + 书源管理

- 用户口径（原话五条）：①「让这些模型可以上网搜，搜索接口用免费的，对话框那里添加 切换模型 ，就是点击出现上拉框可以滑动切换模型，和 联网搜索 选项」；②「让AI跑GitHub上面的heartleo/zlib」；③「去zlibry拿数据」；④「借鉴一下GitHub上面的deepseek-ai/chat-demo」；⑤「AI助手可以管理书源，搜索未打开未的书源，启用关闭书源」。
- **免费联网搜索**（`lib/assistant/search/web_search.dart`）：
  - 选型实测（2026-12-03，境内无代理）：`cn.bing.com` / `www.bing.com` 的 `/search?q=` 直连 **200**、`li.b_algo` 每页 10 条结构稳定；`html.duckduckgo.com` / `lite.duckduckgo.com` / `zh.wikipedia.org` API **全部 000 连不上**；`search.marginalia.nu` 200 但结构不稳。→ 主源 **Bing HTML**（先 cn 后 www），无 key、无注册、无额度。
  - 解析：`li.b_algo` → `h2 a` 取 href/标题、`.b_caption p`（兜底 `p`）取摘要；url 去重。
  - **`ck/a` 跳转解包**：Bing 大量结果包成 `bing.com/ck/a?...&u=a1<base64url>`，`_unwrapBing` 正则 `[?&]u=a1([^&]+)` → base64url 补 padding → utf8 还原，否则整屏都是 bing 自家跳转地址。
  - 工具 `web_search`（`lib/assistant/tools/web_tools.dart`）：message 只列「序号+标题—链接」省 token，`data.items` 带完整 `WebResult.toJson()`。
  - **开关即工具可见性**：`webSearchEnabled` 为 false 时 `web_search` 根本不进 `_tools`，模型看不到就不会瞎编；system prompt 第 8 条同时约束「未开启时不要假装能查网」。
- **对话页上拉框**（`chat_page.dart`）：`_modelBar()` 胶囊条（`Icons.cleaning_services_outlined` + 档案名 + `expand_more`，联网开启时追加 `public_rounded` + 「联网」小标签）→ `showSheet(_ModelSheet)`：顶部「模型与联网」+ 联网搜索整行 `Switch`（`activeTrackColor: AppColors.accent`）+「切换模型」`ListView`（`ConstrainedBox(maxHeight: 屏高*0.5)`，当前档案打勾）。**点档案行只改内部草稿 state 不 pop**，关闭时统一 `pop(_ModelSheetResult(profileId, webSearch))`，一次改完模型+联网。`AssistantPrefs.webSearchEnabled` 落 `assistant/prefs.json` 的 `web_search`。
  - 搜索结果在对话里以 `WebSourceStrip` 展示来源卡片（带站点名，点开外部浏览器）。
- **Z-Library（对齐 `heartleo/zlib`）**：
  - `zlib_account.dart`：登录态落 `assistant/zlib.json`（`email` / `remix_userid` / `remix_userkey` / `domain`），**密码不落盘**；`cookies` getter 供下载带 Cookie。
  - `zlib_eapi.dart`：`POST /eapi/user/login`（form email/password）→ `{success:1,user:{id,remix_userkey|remix_user_key}}`；`POST /eapi/book/search`（`message`/`page`/`limit`/`extensions[]`/`languages[]`/`order`，**必须带 `source: android` 头**否则 `Access denied`）；`GET /eapi/book/{id}/{hash}/file` → `{file:{downloadLink}}`（兜底 `downloadLink`/`url`/`link`）；凭证走 `remix-userid`/`remix_userkey` 请求头 + Cookie；书籍引用 `id:hash`（Go 侧 `strings.Cut(ref,":")`）。默认域名 `z-lib.gd`，fallback 依次 `z-lib.sk` / `zh.z-lib.gs` / `z-lib.gs` / `singlelogin.re`；会话失效（400 + `Invalid credentials`/`Please login`）→ `needLogin`。
  - `zlib_source.dart`：**EAPI 优先 + HTML 兜底**（`_searchHtml` 解析 `z-bookcard`/`div.resItemBox` 原样保留）。
  - `book_search_service.dart`：`hit.id` 含 `':'` → `_downloadZlibEapi`（`resolveDownloadUrl` 取直链 + `LitNet.download(..., headers: eapi.downloadHeaders(referer:))`，落 `files/lit/<title>_<fp>.<ext>`）；含 `'/'` 的老 HTML 命中仍走详情页。**搜索免登录、下载强制登录** —— 未登录时提示「打开『AI 助手设置 → Z-Library 账号』登录后重试」。
  - 设置页 `_zlibCard()` + `_ZlibLoginSheet`（邮箱 + 密码可切明文，登录成功即落盘，退出走 `confirmDestructive`）。
- **书源管理**（`lib/assistant/tools/source_tools.dart` + `app_bridge.dart`）：
  - `source_list`（`keyword` / `only_enabled`(默认 false = **含未启用**) / `limit`(默认 50, clamp 1~200)）→ `AppBridge.listSources` 返回 `{total, enabled, matched, items:[{name,url,group,type,enabled,can_search,needs_login}]}`，message 明确区分「共 N / 已启用 M / 匹配 K」，防 AI 把匹配数说成总数。
  - `source_toggle`（`destructive: true`）→ `AppBridge.setSourceEnabled`：四级匹配（url 全等 → name 全等 → name 包含 → url 包含）、`!canSearch` 拒绝、同状态返回「无需重复操作」、否则 `src.enabled = on; await sources.persist()`（**没有 `setEnabled` 方法，直接改字段**），启用 `needsLogin` 源追加「请到设置 → 书源里登录」。
  - UI 安全阀：工具返回 ok 后不直接显示成功，`_sourceConfirmTile` 渲染「要 X 书源「Y」吗？」确认条，用户点了才真正 `_send()` 一轮 —— 防模型自说自话把源关掉导致搜不到书。
- 验证：
  - 新增 `test/assistant_web_source_test.dart` **15 条**（全离线）：Bing 结果页解析 4（标题/摘要/站点、`ck/a` 解包、limit、空页、JSON 往返）+ Z-Library EAPI 解析 7（`parseLogin` 正常/`success:0`/缺凭证、`parseSearch` → `id:'42:HASH1'`、失败信封 `needLogin`、`parseFile` 取 `file.downloadLink`/无链接）+ 书源工具注册 1（常驻 + schema 合法 + `source_toggle.destructive == true`）+ 联网开关注入 2 + 工具名全局唯一 1。
  - `flutter analyze lib` → **0 error / 0 warning**（135 info 全是既有 `constant_identifier_names` / `unnecessary_underscores` 等）。
  - 全量 `flutter test` → **1054 通过 / 1 skip / 0 fail**。
  - APK 28,352,984 B / sha256 `f103eaab…10e85abb` / `libapp.so` 12,583,816 B / sha256 `a1464ba3…615598cb6` / badging `1.26.6 / 176` / arm64-v8a / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.6.apk`。
  - **未落地（chat-demo 借鉴项）**：消息分支切换、语音输入/朗读频谱、KaTeX/Mermaid 渲染、会话历史 ZIP 导入导出。本轮借鉴的是「上拉框切换 + 联网开关 + 来源展示」三点。

### v1.26.5 顶部消息栏去底色（模糊上叠文字）+ 书架封面按顺序一张张出图

- 用户口径（原话）：①「黑底白底去掉，是在模糊的基础上加文字」；②「页面浅色黑色文字图标」；③「页面深色白色文字图标」；④「书架图片可以一张张的加载，加载的慢也可以，但是要有顺序一张张加载」；⑤「不要一下子全部加载出来」。
- 这版是对 v1.26.3「自绘黑/白实心条」的**纠正**：观感应是 iOS 那种「页面（含顶部模糊）一直铺到屏幕最顶，只有文字和图标浮在上面」。
- **状态栏去底色**：
  - `lib/core/theme.dart` 的 `SystemBars.barFor` 两档一律 `statusBarColor: Colors.transparent`，图标亮度**反转**（`darkPage` → `statusBarIconBrightness: Brightness.light`；浅页 → `Brightness.dark`）；删掉 `stripColor`（自绘条已不存在），新增 `iconBrightnessFor({darkPage})` 供自绘顶部文字取色。
  - `lib/ui/ios27/system_bar_strip.dart` 的 `SystemBarStrip` 不再 `Positioned` + `ColoredBox`，`build` 返回 `SizedBox.shrink()`，只保留 `ValueListenableBuilder(pageTopColor)` + `ListenableBuilder(themeSignal)` → 帧后 `SystemBars.apply` 的职责（明暗翻转才下发）。
  - 模糊带本来就在状态栏区域：`PageChrome` 的 `frostBand` 从 y=0 起，高 = `top + headerHeight + 34`；11 个一级/二级页都在用。
  - 阅读页 `reader_page._topBar` 去掉实心 `Container(color: theme.bg)`，改成 `ProgressiveBlurBand(height: top + 48 + PageChrome.frostSupport)` + `theme.fg` 文字；`AnimatedPositioned` 改带 `height`（整条带一起滑走，隐藏时 `top = -h - 4`）。
  - `main()` 显式 `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)`：targetSdk 36 在 API 35+ 已强制，但**低版本**不铺，`transparent` 会露出系统默认灰。
- **书架封面排队出图**：
  - `lib/ui/cover_flow_gate.dart` 全文重写：`CoverTicket(order, seq)` + `join/request/turn/release/abandon`；`maxActive = 1`（一次一张）；`_pump` 按 `(order, seq)` 升序放行；滚动中（`scrolling`）一律不放行，`setScrolling(false)` 立刻续上。
  - `order` 是**列表下标**（视觉顺序），不是领票顺序 —— 往回滚时新 build 的格子票号更大，只按票号排会让上面的书等下面的书。`order: -1` 给置顶续读卡。
  - 防堵死：队首没就绪 `overdueMs = 900` 后允许已就绪的后继超车一张；出图中 `stallMs = 1200` 没出首帧则强行放行。
  - `lib/ui/widgets.dart` 的 `Cover` 新增 `int order`；`initState` 立刻领票（那一刻的调用顺序 = sliver build 顺序）；**内存命中也不再直接 setState**（冷启动 `warmFromDisk` 把整架封面搬进内存，命中即出图 = 一帧冒几十张 `Image`，正是「一下子全部加载出来」）；`frameBuilder` 首帧落地 → `release` 放下一张；`errorBuilder` 同样放行；换 url / dispose / 无地址 → `abandon` 不堵队。
  - `lib/ui/shelf_page.dart`：`_ShelfCell` / `_ShelfListCell` 新增 `order`，网格/列表 `itemBuilder` 传 `i`；续读卡 `order: -1`。
- 验证：
  - `test/system_bars_test.dart` **重写**（v1.26.3 的「黑底/白底」断言与新口径相反）：透明底 4 条 + 明暗判定 2 条 + 信号 2 条 + 端到端「不出现任何 `ColoredBox`、不占布局高度」2 条，共 10 条。
  - `test/cover_flow_gate_test.dart` 重写为排队制 11 条（一次一张 / 按位置排序 / 滚动不放行 / 幂等 / 放弃让位 / 无地址不堵队 / `maxActive == 1` / 往回滚顺序 / 续读卡负数）。
  - `test/cover_flow_wire_test.dart` 重写 3 条（三张内存全命中只出第一张 + 队列剩 2；滚动中零出图、停稳后仍只出一张；无地址不堵队）。
  - **反向验证**：`maxActive` 改回 2 → 4 条核心断言全红；`_pump` 排序条件去掉 `sortKey` → 「往回滚」「续读卡」2 条红。
  - `flutter analyze` 0 error / 0 warning（221 条既有 info）；全量 `flutter test` **1039 通过 / 1 skip / 0 fail**。
  - APK 28,156,376 B / sha256 `6b1a583f…beec9ba` / `libapp.so` 12,387,208 B / sha256 `10ff7127…39a9f6ac` / badging `1.26.5 / 175` / arm64-v8a / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.5.apk`。

### 上一版 v1.26.4：AI 会话隔离 + 书卡点进详情页

- 用户口径（原话三条）：①「用户在一个会话中进行中切换到另一个历史会话，输出结果会出现在另一个历史记录中」；②「不同会话的结果和产物相互独立」；③「搜到的书的卡片点进去之后就是详情页跟调用的东西正常搜书一样，详情页，入书架」。
- **会话串流根因**：`AssistantAgent._runImpl` 全程读 `SessionStore.instance.current`（运行时可变指针）写消息。用户在模型回答过程中切到别的历史会话 → `current` 被换 → 剩余 delta / 工具结果全写进被切过去的会话。
- **修法（全部按 sessionId 定位，不碰 current）**：
  - `SessionStore`：新增 `byId(id)`；`append(...)` 新增 `String? sessionId`——非空时只写该会话，**找不到（被删）返回 `null` 静默丢弃，绝不改道**；`newSession()` 加 id 去重（genId 是微秒时间戳，紧循环会撞 → 撞了共用 `<id>.json`，删一个连带删两个）。
  - `AssistantAgent.run(userText, {sessionId})`：一轮绑一个 id，`_buildMessages(sessionId)` 按 id 取。
  - `chat_page`：`_send` 开局 `sid = current ?? newSession()`；`_runningSessionId`/`_errorSessionId`/`_downloads.sessionId` 记录归属；渲染时「发起会话 == 当前查看会话」才显示流式/工具/错误/下载条（数据已落盘，切回来还在）。
- **书卡 → 详情页**：`LitHit` 加 `toJson/fromJson`；`search_books` 返回项多带 `'hit'`；`BookHitView` 加 `hit` 字段（随会话 JSON 持久化，**重启后旧卡片也能点**）、`fromJson` 优先内嵌 hit → 其次 `BookSearchService.hitByKey` → 都没有则 `hit==null`（UI 提示「已过期，请重新搜」）；`BookCardStrip.onOpen` → `MaterialPageRoute(LitDetailPage(hit:))`，即「正常搜书」同一个详情页，入书架/阅读/下载/分享全在。
- 验证：新增 `test/assistant_session_isolation_test.dart`（8 条）+ `test/assistant_book_card_test.dart`（6 条）；**反向验证**：`append` 改回忽略 sessionId → 隔离 4 条核心断言全红；`flutter analyze` 0 error/0 warning；全量 **1032 通过 / 1 skip / 0 fail**；APK 28,156,376 B / sha256 `8c5c1996…0be5cab` / `libapp.so` 12,387,208 B / sha256 `6999f3b0…f80c7dd7` / 1.26.4+174 / arm64-v8a / 签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.4.apk`。

### 上一版 v1.26.3：顶部消息栏按「页面实际底色」反相

### v1.26.3 顶部消息栏按「页面实际底色」反相（亮页黑栏 / 暗页白栏）

- 用户口径：**不跟系统暗黑，跟页面实际底色** —— 浅页 → 黑底 + 白色图标；深页 → 白底 + 黑色图标；阅读正文区跟随当前纸张底色。
- 关键约束：targetSdk 36 强制 edge-to-edge，系统忽略 `statusBarColor`，v1.26.3 因此自绘状态栏底色条。——**v1.26.5 已推翻这条做法**（用户要求去掉黑底/白底，改透明 + 模糊上叠文字）。
- 实现三层：① `lib/core/theme.dart` 新增 `SystemBars`（`barFor`/`stripColor`/`isDarkColor`，按 `computeLuminance()<0.5` 判深浅）+ 全局信号 `pageTopColor`；② `lib/ui/ios27/system_bar_strip.dart` 的 `SystemBarStrip` 挂在 `MaterialApp.builder` Stack 最上层自绘条；③ 阅读页 `SystemBars.isDarkColor(theme.bg)` 决定明暗、`pageTopColor` 帧后上报纸张底色，接 `appRouteObserver`（`RouteAware`）处理「被 DetailPage 盖住 / 返回」的条色交接。
- 验证：`test/system_bars_test.dart` 10 条（规则 5 + 信号 2 + 端到端 3），反向验证条色固定黑 → 2 条红；`flutter analyze` 0 error/0 warning；全量 **1018 通过 / 1 skip / 0 fail**；APK 28,156,380 B / sha256 `b49864…091939` / 1.26.3+173 / arm64-v8a / 签名不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.3.apk`。

### 上一版 v1.26.2：AI 找书白屏修复 + 启动兜底 + 滑动流畅性优先

### v1.26.2 AI 找书白屏修复 + 启动兜底 + 滑动流畅性优先（封面闸门重接）

- **主次按用户原话**：「先解决我白屏的问题」>「滑动流畅性 > 加载图片速度，动画游戏级最高」>「一本一本顺序加载没关系，重要的是不能卡，一下子全出来也不好看」。
- **AI 找书白屏（根因）**：`BookHitView.fromJson` 里 `size: (j['size'] as num?)?.toInt()`，但上游 `LitHit.size` **本就是字符串**（`"1 MB"` / `"未知"`）→ `String as num?` 抛 `type 'String' is not a subtype of type 'num?' in type cast`，异常从 `_renderMessages` 冒到 `build` → 整页白屏。普通搜书不碰这条路径，所以「普通找书没问题、AI 找到书就白屏」。
- **修复三处**：① `BookHitView.size` 由 `int` 改 `String`，`fromJson` 容错 num/String/缺失；② `_renderMessages` 每条 `try/catch`（坏一条跳过一条）；③ `showIosDialog` 新增 `actionsBuilder(dialogContext)`，`confirmDownload`/`confirmDestructive` 按钮用 dialog 自己的 context pop（旧代码用外层 context，会把整页 pop 掉 —— 另一种「点一下整页白」）。
- **启动白屏兜底**：`main()` 的 `Future.wait` 任一项抛异常会中断 `main` → runApp 不执行 → 白屏。新增 `_initStep(label, fn)` 逐项 try/catch，全部初始化项包住；启动期被吞错误落盘 `files/startup-errors.log`。**TTS**：恢复在 runApp 前初始化，但用新加的 `TtsService.createSafe()`（`AudioService.init` 失败降级本地 handler），`restore` 也包 `_initStep` —— **保证 `late final tts` 一定被赋值**（否则 `listen_floating` 的 `Listenable.merge([tts,...])` 首访抛 `LateInitializationError`，又一处白屏）。
- **滑动流畅性优先**：新增 `lib/ui/cover_flow_gate.dart`（两件事：`scrolling` 滚动期不取图 + 解码并发上限 2 FIFO），`widgets.dart` 的 `Cover` 接入（滚动中只读内存命中、停稳唤醒、`acquire/release` 错峰），`shelf_page.dart` 用 `NotificationListener` 喂滚动状态 + 80ms 空闲复位。**玻璃模糊一行未动**。
- 反向验证：`book_hit_view_test` 改回 `as num?` 精确复现真机 TypeError；`cover_flow_wire_test` 删 `!shouldFetch` 判断 → 滚动中立刻取图转红。
- 验证：`flutter analyze lib test` 0 error / 0 warning；全量 **1008 通过 / 1 skip / 0 fail**（+`book_hit_view_test` 5 + `cover_flow_gate_test` 5 + `cover_flow_wire_test` 2）；APK 28,156,376 B，sha256 `1158c5f5…384d82b`，`libapp.so` 12,387,208 B / sha256 `fd1112bd…bcb369dd`，1.26.2+172 / arm64-v8a / 签名 CN=Maodie Reading。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.2.apk`。

### 上一版 v1.26.1：冷启动文献批量入库（写盘风暴 3799ms → 28ms）

- 承接「继续优化」。先写基准量化不瞎猜：`hasLitEntry` 200 次查询 / 500 库 = 13ms（非瓶颈），但 **200 次 `save()` = 3799ms，批量 1 次 save = 28ms（135×）**。
- 真凶：`app.init()` 里的 `syncLitShelf()` 对每本文献走 `addLitEntry → addToShelf → save()`，每本一次完整 state.json Isolate 编码 + 原子写 + 全库 toc 遍历，而且它串行 await 在 `Future.wait` 里拖住 runApp。
- 修法：新增 `addLitEntriesBatch()`（搬文件逐本做、`shelf.insert` 攒内存、最后**只 save 一次**）+ `litPathSet()`（O(1) 去重，替代 `hasLitEntry` 全表线性扫）；`syncLitShelf()` 改走批量。单本导入 `lit_detail_page.addLitEntry()` 保持原样。
- 反向验证：测试用 `addListener` 数通知次数（== save 次数），20 本应只通知 1 次；临时改回逐本 save → 立刻红（Expected 1 / Actual 21），恢复转绿。
- 顺手清掉 5 条历史 analyze warning（comic_strip_decode / dock_tablet / ios_dock / shelf_view 测试），`flutter analyze lib test` 现在完全 0 error / 0 warning。
- 验证：全量 **996 通过 / 1 skip**；APK 28,156,376 B，sha256 `b2562943…f9be6e`，`libapp.so` 12,387,208 B / sha256 `2e6ae78e…39957f9`，1.26.1+171 / arm64-v8a / 签名 CN=Maodie Reading。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.1.apk`。

### 上一版 v1.26.0：AI 写作并入 AI 助手 + 书架封面链路重写

- 用户反馈四个问题：① 对话栏被输入框遮住；② 找到书后白屏（下载确认是 Material 原生 AlertDialog，在玻璃页面里就是一块白板）；③ 旧 AI 写作不要了，功能提示词集成到 AI 助手；④ 书架每次重进都要重新加载书籍、还是卡，要求直接降封面质量、删屎山。
- 修法：
  - 对话页 `_composer()` 补键盘 / 安全区避让（照抄工作台页已验证的那段）；确认弹窗全部换成 `showIosDialog` 玻璃弹窗 + 明确 `AppColors` 文字色。
  - 旧 `lib/ai/` 6 个文件 + `lib/ui/ai_workbench_page.dart` / `ai_settings_page.dart` / `material_page.dart` / `diff_review_page.dart` 全删；10 套提示词迁到 `lib/assistant/config/writing_presets.dart`，以「写作专家」模式挂在对话页（顶部图标 → 选专家 → `AssistantAgent(presetId:)` 追加 system 段），工具照常可用。
  - 封面链路重写：`CoverStore.warmFromDisk()` 冷启动批量读盘（并发 4，去重，跳过 file://），`main.dart` 在 runApp 前 `unawaited` 启动；`Cover` 从「滚动闸门 + 解码闸门 + 草稿档→正式档 + 过渡帧 + 预热队列」精简为「同步 peek + 固定低档 `cacheWidth` 一次解码」，档位上限 640→288（书架格 320→288）；`shelf_page.dart` 删掉 `_onShelfScroll` / `_warmAhead` / `_warmLoop` / `_waitFor` / `_acquireSlot` 等。**玻璃模糊特效一行未动**。
- 代码量：`shelf_page.dart` 2565→2292 行，`widgets.dart` 1020→621 行，合计删 672 行。
- 验证：`flutter analyze lib test` 0 error；全量 **993 通过 / 1 skip**；APK 28,156,376 B（26.9MB），sha256 `b387c795…404bd5f`，`libapp.so` 12,387,208 B / sha256 `4a968f7c…33a78d`，1.26.0+170 / arm64-v8a / 签名 CN=Maodie Reading。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.0.apk`。

### 上一版 v1.25.1：条漫连读图片按屏宽档位解码

- 承接「继续优化」：数据定位到条漫连读（comicMode==0）图片用裸 `Image.memory/file`，按原图全尺寸解码 —— 源码注释自记「1200×1800 ≈ 8MB，36 张几百 MB」，这就是「翻漫画卡一下」。
- 新增 `lib/ui/manga/comic_picture.dart`（图片构造统一入口）+ `strip_layout.dart` 的 `comicStripDecodeWidth()` 档位纯函数（720/960/1080/1200/1440/1920/2560）。
- 条漫分支传 `decodeWidth`（每帧算一次、一屏共用），翻页 / 双页分支传 null —— 后者有 `_Zoomable` 4× 缩放，必须保留原图，不动视觉。
- 反向验证：删掉 `cacheWidth` → 两条解码用例立刻红（`FULL` / 无 `ResizeImage`）；恢复转绿。
- 验证：`analyze lib test` 0 error / 0 warning；全量 **997 通过 / 1 skip**；APK sha256 `8d1bb671…60fec`，`libapp.so 12,452,744 B / sha256 2385fb2a…453f353`，1.25.1+169 / arm64-v8a / 签名 CN=Maodie Reading。

### 上一版 v1.25.0：AI 对话助手（C 端）

**AI 对话助手（C 端）**，全新 `lib/assistant/`，旧业务零重构。

- **需求前置**：严禁重构 / 大面积改动书架、本地阅读器、文件打开、阅读设置；新增代码独立目录，最小侵入；旧功能只暴露可调接口。→ 实际旧代码只碰 3 处（`reader_page.dart` 加转发类 + attach/detach + 2 个入口方法、`settings_page.dart` +14 行入口、`main.dart` +3 行初始化），**零 method body 改动**。
- **技术选型结论：不引 MCP、不嵌 Go、不跑 JS 运行时**，用 Dart 原生 Function Calling（OpenAI tools 协议）+ 全局桥接层。理由：① 协议就是 HTTP，`dart:io HttpClient` 直发零依赖；② 工具需要阅读器**同进程实时私有状态**（当前章/页/滚动偏移），跨进程拿不到；③ 体积零增长（26.9MB，与上版持平）；④ 纯 Dart 可单测。MCP 兼容口保留：工具 Schema 用标准 JSON Schema（同 `inputSchema`），将来加 `McpToolAdapter implements Tool` 即可，上层不改。五种方案（MCP / CLI / Go gomobile+FFI / JS MCP / QuickJS）的代价对比见 `docs/AI助手-方案与架构.md` §2。
- **免费源默认接入（用户指定）**：`FreeSources.direct` 预置 4 档（apiaifree 首选 / Kilo / llm7.io / pollinations），首次启动即可聊，不用填任何东西；Kepler（429/45s）、AI Horde（排队 30s）、OpenRouter（要自备 key）**不预置**，只在设置页列为「需自备 / 受限」。依据 `docs/免费源.md`（2026-12-02 直连实测）。
- **不稳定提示**：文案集中在 `FreeSources.instabilityNotice`；设置页顶部**常驻不可关**（配置唯一入口，提示消失用户再没机会知道会挂）；对话页可关（落 `prefs.json`），且用户加了自己的档案（`allIsFreeSource == false`）时整体不显示。另有「一键加回内置免费源」和按状态码给建议的连通测试。
- **能力**：22 个阅读器工具（导航 10 / 设置 4 / 书签批注 5 / 进度 3）+ 8 个书架工具 + 2 个搜书下载工具。搜书**只返回书单卡片**，用户点「下载」才下，下完走原 `importLocalFile` 入库（复用 `lib/lit/` 生产级下载器：一次性票据 / 断点续传 / 四道闸门）。阅读内嵌两入口：段落长按菜单「AI」（概括/翻译/解析/写批注，可存成批注）+ 底栏「AI」（整章总结 / 就本章提问）。
- **接法要点**（后来人别绕）：`ReaderHostOps`（`bridge/reader_ops.dart`）负责命令语义（1 基↔0 基、越界、同章判断），纯 Dart 可单测；`reader_page.dart` 末尾的 `_ReaderOpsImpl` 只做 10 个原语转发（`_turn`/`_load`/`_gotoPage`/`_openToc`/`_addBookmark`/`_persistNow`/`app.updateSettings`），**不含任何判断**。设置类工具阅读器没开也能用（字号/行距/翻页模式是全局设置）；「换字体」因 `ReaderSettings` 无 `fontFamily` 字段，明确返回不支持而不是假装成功。
- 测试：新增 `test/assistant_test.dart` **41 条**（免费源表 / 工具名字唯一性与 schema 合法性 / ToolArgs 宽容取值 / 阅读器 22 条命令语义 / 会话档案模型 / 内嵌 AI 预设）；全量 **992 通过 / 1 skip / 0 fail**；`flutter analyze lib` **0 error / 0 warning**。
- 验收：`flutter build apk --release --target-platform android-arm64 -Parm64Only` → **26.9MB**；APK `sha256 48a65835…4109451`、`libapp.so sha256 b4a54116…56718ca`；`versionCode 168 / versionName 1.25.0 / native-code arm64-v8a / 签名 CN=Maodie Reading`。
- 遗留：① zlib / Anna's Archive 两个适配器需**真实登录态**联调（代码链路已通，抓取选择器有双版本兜底）；② 原生亮度 channel（`moyue/assistant`）**未做**，因为要动 MainActivity，属侵入旧原生层；当前用底部 sheet 不遮正文，亮度非必需；③ 可选 RAG（本书问答）未做。

**上一版**：`1.24.9 / 167`（本文件同批）。用户「降低封面质量、等不滑动了再加载完整封面」：新增 `coverScrollDecodeWidth`（正式档低一档）；`Cover` 滚动中用草稿档、停手后经 `CoverDecodeGate` 分帧升到正式档，已升档封面往回滚不降档。探针实测滚动期解 288 / 停手解 320；新增 `test/cover_draft_tier_test.dart` 2 条 + 双向反向验证；全量 951 通过。详见 §2.76。

**上一版**：`1.24.8 / 166`（本文件同批）。这一版是用户「书架滑动还是很卡，大检查」的全面复查：对照 GitHub 高星阅读器（Legado 47.3k★ / Mihon / Coil 官方实践）的列表图片管线后，确认本项目「固定尺寸 / 无 crossfade / 离屏不取图 / 三级缓存」都早已满足，**唯一违反「按显示尺寸解码」的是 `_pendingBytes` 过渡分支按原图全尺寸解码**（滚动态默认走它）。补上 `cacheWidth` 与正式分支同档：探针实测滚动 12 步全尺寸解码 3→0、按格宽 0→3；同一张图由解 2 次降到 1 次。新增 `test/cover_pending_decode_test.dart` 2 条并反向验证（去掉 `cacheWidth` 两条同时红）；全量 **949 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.75。

**上一版**：`1.24.7 / 165`（本文件同批）。这一版**先审计再动手（「不瞎优化」）**，最终只落一处真修复 + 两处配套：

- **审计结论**：按 Flutter 官方「四根支柱」（懒构建 / 占位不 reflow / 按显示尺寸解码 / 三级缓存）逐条对照，**大部分早已具备**；用探针 + A/B 排除了三个「看着像瓶颈其实不是」的候选 —— `cacheExtent`（默认 250 已最优，调小反更差、调大更慢）、`_warmAhead`（关掉 p95 无变化）、`_ShelfCell.build`（退化成纯 Text 只从 28→19ms、max 不变，且砍内容会让白封面更明显）。这三个都**不动**。
- **① 真凶：`CoverStore` 按条数淘汰**（核心）：`_remember()` 原判据 `_mem.length > memMax(=300) || _memBytes > memMaxBytes` —— 300 条往往只用掉 40MB 预算零头就开挤，书架几百本滑一遍大量封面被挤出内存，重读盘换新 `Uint8List` 实例 → `MemoryImage` key 变 → `imageCache` 命中不了 → 重解码。改为**只按字节上限淘汰**（`_mem.length > 1 && _memBytes > memMaxBytes`），`memMax` 300→1000 只作诊断。探针实测：改前 `MISS / identical=false / provider==false`，改后 `HIT / true / true`。
- **② 配套：全局 `imageCache` 上限**：`main()` 开头 `maximumSize = 1000` / `maximumSizeBytes = 128 << 20`（默认 100MB ≈ 只装 120 张书架封面，滚一遍就挤掉）。只是多留住已解码图，根治靠 ①。
- **③ 配套：`_FreshBadge` 去 `BoxShadow`**：那颗 6px 软影几乎看不见，但它是每帧一次 mask blur 离屏；一屏十几格「有新」叠十几个离屏。红底白字标识不变。
- 测试：新增 `test/cover_store_mem_test.dart` 3 条（320 张不按条数淘汰 / 同一 url 两次 load 返回同一字节实例 / 超字节上限仍淘汰最久未用），**已反向验证**（改回条数判据第 ① 条即红）。全量 **947 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.74。

**待办 / 下一版主线**：继续往封面图片链路深挖（`CoverDecodeGate.maxActive = 2` 是否过紧可试 3、`_warmAhead` 预取窗口 `cols × 6` 是否匹配实际滚动速度、磁盘 `_readDisk` 每次 `_touch` 一次 `setLastModified` 的 IO 抖动），**不要再动任何视觉效果**。

此前 `1.24.6 / 164` —— **撤销「滚动期 / 切后台挂起玻璃」** + **书架 delegate 去 `AutomaticKeepAlive`**：

- **① 撤销玻璃挂起（用户判定误判）**：1.24.1 的 `GlassQuality` 三档（`advanced`/`background`/`scrolling`，`suspended = background || scrolling`）在滚动 / 切后台时把顶部模糊带、Dock 折射、`IosGlass.wantBlur`、`GlassSurface._build` 四处挂起。用户实测指出**卡是封面加载逻辑、不是模糊**，删特效观感割裂。现已整档删除：`GlassQuality` 只留 `advanced`/`revision`/`setAdvanced`；四处判据还原为无条件下模糊；`main.dart` 删 `didChangeAppLifecycleState` 的 `setBackground`（退后台也保留 Dock 模糊）；`shelf_page` 的 `_onShelfScroll`/`dispose` 不再动 `GlassQuality`（`CoverScrollGate.busy` 挡取图保留）。
- **② 书架 delegate 去 `AutomaticKeepAlive`**：`SliverChildBuilderDelegate.build()` 默认 `addAutomaticKeepAlives: true`，每建一格多套 `AutomaticKeepAlive` + `_SelectionKeepAlive`（两个 `StatefulWidget`）+ 一个 `NotificationListener`，落在「新格子滚进视口」热路径；书架格子全是 `StatelessWidget`、无人用 keepalive。列表 delegate / 网格 delegate / `_kindBar` 横向 `ListView` 三处设 `false`，`addRepaintBoundaries` 保持 true。
- 测试：`test/scroll_glass_suspend_test.dart` 重写为 7 条（只保 `advanced` 一档 / 拖动前后 `BackdropFilter` 都在 / 省电档+高级档都挂 `BackdropFilter` / squircle 3 条）；新增 `test/shelf_keepalive_test.dart` 2 条（无 `AutomaticKeepAlive`/`_SelectionKeepAlive`、`RepaintBoundary` 仍在）。两组都做了反向验证。全量 **944 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.73。

**待办 / 下一版主线**：按用户指认，继续往**书架封面图片加载链路**深挖（`CoverStore` LRU/磁盘、`CoverDecodeGate` 并发 2、`_warmAhead` 预取窗口、`CoverScrollGate` 滚动期挡取图、`CoverWarm` 启动预热），**不要再动任何视觉效果**。

此前 `1.24.5 / 163` —— **`Pressable` 弹簧控制器「按下才建」**：

- **问题**：`_IosPressableState` 原来 `late final AnimationController _scale = AnimationController.unbounded(vsync: this, value: 1.0)`。`AnimationController` 在**构造时**就 `vsync.createTicker(_tick)` —— 这一行字段初始化（`initState` 前）**无条件建一个 `Ticker`**，build 里还常驻一个 `AnimatedBuilder`。而 `Pressable` 全仓 **122 处**，书架一屏 20+ 格、每格一个，滚动回收/重建时白建 + 白销毁。用户真正按下的永远是极少数。
- **做法**：`components.dart` 的 `_IosPressableState` 改 `AnimationController? _scale` + `_ensure()` 懒建；`_to(1.0)` 时若还没控制器就直接 return（不建）；`build` 里 `_scale == null` 时**直出 child、不挂 `AnimatedBuilder`**；`dispose` 改 `_scale?.dispose()`。首次按下才 `setState` 挂上 `AnimatedBuilder`，从 1.0 起跑弹簧到 `pressedScale`，回弹手感不变。
- 测试：新增 `test/pressable_controller_test.dart` 3 条（24 个只摆不按 → `IosPressable` 内零 `AnimatedBuilder`；按下某格 → 恰好 1 个且 `Transform.scale` < 1、松手回 1.0；`onTap` 照旧）；**已反向验证**（build 里改成 `_scale ?? _ensure()` 时前两条立刻红）。全量 **943 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.72。

此前 `1.24.4 / 162` —— **书架进度条「零控制器」**：

- **问题**：`LinearProgressIndicator` 在 `initState` **无条件**建 `AnimationController(… vsync: this)` 并向 `SchedulerBinding` 注册 `Ticker`（SDK `material/progress_indicator.dart:558-563`）。确定态只是 `stop()`，控制器对象 / Ticker / vsync 注册释放一样不少。书架网格一屏 20+ 格每格一条 + 续读卡一条 = 二十几个闲置控制器，滚动时随单元格反复建/销毁。
- **做法**：`shelf_page.dart` 新增 `_FlatProgress`（`StatelessWidget`，`SizedBox` + `ColoredBox` + `Align` + `FractionallySizedBox` + `ColoredBox`），替换网格格（`height 2.5`）与续读卡（`height 4`）两处；`value` 内置 NaN / 越界 clamp，外层 `ClipRRect` 圆角与配色一字不动。
- 测试：新增 `test/shelf_progress_bar_test.dart` 3 条（书架 `findsNothing LinearProgressIndicator` / 条高 2.5|4 / 每格 `value` == 书本身 `chapterIndex/chapterCount`，丙书 30/40 必须 0.75）；**已反向验证**（短接成 `LinearProgressIndicator` 时第一条红、另两条仍绿）。全量 **940 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.71。

此前 `1.24.3 / 161` —— **书架「看不见的时候别白建」**（整页渲染缓存）：

- **问题**：v1.24.2 只治了「数据层重算」（`arrangeShelf` 不再为每条通知重排），但**每次 `AppState` 通知仍会把整棵页面 widget 树重建一遍**：标题行、分类条 5 颗胶囊、可见二十来个格子……而这一切发生在书架根本看不见的时候（keepAlive 在 `PageView` 里，阅读页回写进度 260ms 一次）。用户感知：「在别的页待一会儿回来，书架要顿一下」。
- **做法**：把上一次 build 出的整棵 `PageChrome` 留住（`_pageCache`），下一帧先比「渲染指纹」，一字不差就返回**同一个 widget 实例** → `updateChild` 见同一对象即整棵子树零 build。
- **指纹必须齐**：视图条件串（kind/sort/listMode/query/四项筛选/`_checking`）+ 书单逐位 `identical`（复用 `_sameItems`）+ `ThemeScope.peek()` + MediaQuery size/padding/dpr/textScaler。**故意不放** `GlassQuality.revision`（模糊带 `ProgressiveBlurBand` 自身订阅；塞进来会让每次滚动起止打穿整页缓存）。
- **关键**：指纹判据放在 `ListenableBuilder` 的 builder 里（那才是每次通知重跑的函数），不是外层 `build`。`_kind` 可能被「空分类自动回落」改掉，所以它在比较**之前**定值（这帧改了 `_kind` → `key` 与旧值不同 → 必重建，不会命中旧缓存）。
- 测试：新增 `test/shelf_page_cache_test.dart` 4 条（无变化通知零重建 / 书单变更必重建 / 切分类必重建 / 转屏必重建），用 `PageChrome` 实例 `identical` 判重建；**已反向验证**（判据短接成 `false` 时第一条立刻红）。全量 **937 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.70。

此前 `1.24.2 / 160` —— **书架不再「每条通知都重排、每次都重取图」**，全部是 1.24.1 之后继续深挖的书架卡顿根因：

- **① 排序/筛选结果缓存（最大头之一）**：`AppState` 每条 `notifyListeners()`（阅读页回写进度、后台任何状态变更）都会触发书架 `ListenableBuilder` 重建，而 `arrangeShelf` 每次把几百本过滤 + 排序（`ShelfSort.updated` 还要把每本 `updateTime` 解析成毫秒）——一晚上几百次就是白白烧 CPU 和掉帧。新增 `_arrangeCached(all, sort)`：条件串 `_condKey`（kind/sort/query/三个筛选项）+ `_snapshot` 逐位 `identical` 快照，两者都没变就直接返回上次结果。
- **② `findChildIndexCallback` 一直在失效（真实缺陷，已修）**：`SliverChildBuilderDelegate` 读的是 **`child.key`**，它内部会自己在外面包 `RepaintBoundary`（`addRepaintBoundaries` 默认 true）→ `KeyedSubtree(key: _SaltedValueKey(child.key))`。此前我们把 key 挂在格子内层、外面套了个手写 `RepaintBoundary`（key 为 null），导致 delegate 拿到的 key 恒为 null，`findChildIndexCallback` **从未被调用**。后果：排序/筛选/搜索换一批结果时 Flutter 只能按位置复用 element → 第 1 格的 `_CoverState` 被复用去画第 2 本书 → `didUpdateWidget` 换 url → 重新取图 → 「一加载就卡」。修法：网格与列表都**把 key 提到最外层**、删掉手写 `RepaintBoundary`（delegate 自己会包）。
- **③ 封面预热按行而不是按格**：`_warmAhead` 原来在 `itemBuilder` 里每格都调一遍 → 一屏二十遍；改成 `i % cols == 0`（行首）才跑一遍，一屏一遍。
- **④ 占位块免 `LayoutBuilder`**：`Cover` 加载中的占位分支过去在没有显式宽度时仍挂 `LayoutBuilder` 现量；改为优先用 `cellWidth` / `width`，只有两者都拿不到才回落到 `LayoutBuilder`，滚动期再省一批布局回调。
- **⑤ `pin` 不再每条通知都扫全量**：`CoverStore.pin(封面地址列表)` 原来在 build 里无条件遍历几百本 `coverUrl`；套上 `_pinnedSnapshot` + `_sameItems` 判据，书单没动过就整个跳过。
- 测试：新增 `test/shelf_arrange_cache_test.dart` 8 条（含「key 挂外层 → delegate 收回调 40 次 / 挂内层 → 0 次」的反向验证）；全量 **933 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.69。

此前 `1.24.1 / 159` —— **书架滑动跟手**（用户原话：「老是加载书籍，一加载就卡，划不动不跟手」）：

> ⚠️ **本节「① 滚动期玻璃降级」已在 1.24.6 被推翻删除**（保留原文仅为记录）：真正的卡顿根因是封面图片加载链路，不是模糊；挂起玻璃反而让滚动时组件后面没了模糊、观感割裂。`GlassQuality.setScrolling/setBackground/suspended` 均已不存在。②③ 两条（`cellWidth` 免 `LayoutBuilder`、squircle 路径记忆化）仍然有效。

- **最大头是光栅化**：`PageChrome` 顶部 `ProgressiveBlurBand` 整幅宽 × 约 150dp，两趟可分离高斯、每像素 56 次取样（1080×420 ≈ 每帧 2500 万次），加 Dock 的 `BackdropFilter` + 折射。滑动时内容每帧变、模糊带每帧重算 —— 这才是「不跟手」。`RepaintBoundary` 无效（救不了整条带）。
- **① 滚动期玻璃降级**：`GlassQuality` 原本只有 `background`（切最近任务时挂起），v1.24.1 复用同一条路径加第二档 `scrolling`，新增 `suspended => background || scrolling` 与 `setScrolling()`。四处判据由 `background` 改为 `suspended`：`GlassSurface._build`、`IosGlass.wantBlur`、`ProgressiveBlurBand.build`、Dock `_refractionOn`（`advanced && !scrolling`）。书架 `_onShelfScroll` 的 Start/Update → true、End → false，另加 160ms 空闲定时器兜底，`dispose` 复位。
  - **踩过的坑**：一开始想让书架订阅 `revision` 重建整条 sliver，那是「为省性能反而引入性能问题」，已撤回 —— 改成 `ProgressiveBlurBand` 自己订阅、只重建自己那条带。
- **② 每格不再挂 `LayoutBuilder`**：`Cover` 新增 `cellWidth`，给了就直接按该宽度算 `cacheWidth` 档位（`_cellWidthOrAuto` 分派），一屏 20 格省掉 20 次布局回调、节点还能参与 layout 缓存。书架网格传 `_warmCellW`、列表格 44、继续阅读卡 52；其余页面不传、行为不变。
- **③ squircle 路径记忆化**：`AppleSquircleBorder._path()` 原来每帧新建 Path + 约 52 次三角 + 52 次 `math.pow`，`ShapeBorderClipper` 不缓存。加 `_PathKey` + 32 条静态缓存表，同 rect 同半径返回同一实例，滚动期零 `pow`。
- **排除的假热点**：`LinearProgressIndicator` 在确定态是纯 `CustomPaint`（无动画控制器）；`IosGlass` 只用于 `glasmio_nav_bar.dart`，书架与 `PageChrome` 都不用。
- 测试：新增 `test/scroll_glass_suspend_test.dart` 8 条；全量 **925 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.68。

此前 `1.24.0 / 158` —— **书架封面「只取一次图、一直留在书架」+ 详情页落地不换图不闪**：

- **根因排查**：书架封面本来就走三层缓存（`CoverStore` 字节内存 LRU + `files/covers/` 磁盘 + Flutter `imageCache` 位图），**不是每次滑动都抓图**。但有四个口子破坏「只取一次」，逐个堵。
- **① 详情页 `_load` 不再换封面地址**：`loadBookInfo` 按书源规则解析出的 `coverUrl` 与书架当初抓到的往往不是同一个串（换 CDN / 补尺寸参数）；以前 `updateBookMeta(info)` 一覆盖，返回书架整屏 url 变 → 每格重取重解 → 卡。改：`AppState.updateBookMeta` **已有封面就守着不被覆盖**（只在原本没有时补），且元信息一字未变直接 return 不白 `save()`/通知。
- **② 详情页自己也不换图**：`_load` 里 `display = keepCover.isNotEmpty ? _book : info`，沿用列表飞进来那张地址 ⇒ Hero 落地那帧零解码、不闪。
- **③ 冷启动第一点封面也预解**：书架 `_open()` 补上 `prefetchHeroCover`（此前漏了，最常走的入口反而没有）；给 `CoverStore` 加 `diskPeek`（**纯磁盘直读、绝不联网**），`prefetchHeroCover` 内存没命中时回落到它。
- **④ 钉住 + 不重复回源**：`CoverStore` 新增 `pin(urls)` —— 书架 build 里把当前全量封面地址交给它，**钉住的磁盘文件永不参与 LRU 淘汰**（`_prune` 用一次算好的 `pinnedNames` 跳过）；新增 `hasDisk`，`cover_warm` 回源判断改成「内存命中 **或磁盘已有** 就跳过」，冷启动不再为已有图的书联网重抓；磁盘预算 `64MB → 160MB`。
- 测试：`cover_store_test` 新增 `pin`/`hasDisk`/`diskPeek` 4 条；全量 **917 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.67。

此前 `1.23.100 / 157`：

- **Dock 容器的折射终于真跑起来了（此前一直在空转）**：容器从 v1.23.98 起就写着 `refractionHeight: 24, refractionAmount: 24`（demo 的 `lens(24.dp, 24.dp)`），但 `glass_realtime.frag` 把 `ImageFilter.shader` 下**引擎注入的 `uSize` 当成玻璃自身尺寸** ——那个值是输入纹理尺寸，而 `BackdropFilter` 的输入是整帧背景（等于整屏）。于是 `centeredCoord = coord − 屏幕中心`、圆角矩形 SDF 恒为正，`if (sd >= 0)` 直接原样返回，**整块玻璃永远 pass-through**。用户看到的「只有一层白色模糊」就是这个。
  - `shaders/glass_realtime.frag` 新增 `uOrigin(11,12) / uLens(13,14)`（物理像素）：SDF 相对玻璃算，采样坐标仍是纹理绝对坐标；内部放大那步要加回 `uOrigin + halfSize`（只用 `halfSize` 会让内容偏到半个屏外）。`uLens <= 0` 退回旧行为。
  - `glass_surface.dart` 新增 `_glassRect()`：`localToGlobal(Offset.zero)` + `localToGlobal(size.bottomRight)` 两个角一比，得到**屏幕上**的实际矩形（`size` 不含祖先 `Transform` 的缩放，只取左上角会漏掉 Dock 按下时的整条放大）。取不到 render box 时传 0。
- **所有折射只在开启「高级材质」后生效**：容器那层本来就被 `GlassSurface._buildFilter()` 挡住，漏的是选择器 ——新增 `_refractionOn => GlassQuality.advanced`，`glass_water`（图标）与 `glass_drop`（页面）两层都按它判；**图标挖洞必须同一个判据**（挖洞是为水膜让位的，省电档不画水膜却挖洞会让那一格直接空掉）；`GlassDock` 监听 `GlassQuality.revision`，开关一拨立刻重绘。
- **Dock 的折射跟着按压缩放一起变厚**：容器那 24dp 透镜边带原来是固定值，玻璃被 `Transform.scale` 放大后
  边带相对变薄，观感从「一整块厚玻璃」退成「薄薄一层膜」。`GlassSurface` 新增 `lensScale`（`ValueListenable<double>`），
  半径 / 折射高度 / 位移一律先乘缩放比再乘 dpr；Dock 在 `_onTick` 里写 `_lensScale.value = growFor(...)`，
  容器树靠 `ValueListenableBuilder` 重算滤镜链（不能每帧重建，那棵树里有一堆 Paint）。
- 果冻：口径统一为「**形变量只作用在超出 1 的那部分**」。demo 是 `+0.392857`；1.23.99 的形变量 ×1.25 = `1.491071`；
  本轮再 ×1.1 = **`1.540179`**（水滴 86.25dp / 上下各溢出 11.125dp）。中途的「整倍率 ×1.25 = 1.741071 / 97.5dp」已作废。
  **「果冻速度变快」不是弹簧变了**：`_spring(0.6, 250)` / `_spring(0.7, 250)` 从 1.23.98 起一字未动，是幅度变大（Δ0.491→0.741）
  让同一个弹簧追更远的距离。幅度回到 Δ0.540 速度就回来了 —— 调手感先看幅度，别乱动弹簧。
- 测试：`glass_shader_test` 新增 3 条 —— ①玻璃只占纹理一小块的坐标系用例（已反向验证：改回旧行为立刻红、差值正好 0）；②`uLens = 0` 保持旧行为；③0..14 槽位全填防 `setFloat` 下标错位。全量 **913 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.65。

此前 `1.23.99 / 156`：

- **Dock 底距回 demo 的 8dp**：`shell.dart` 的 `bottom` 由 `12 + safeBottom` 收到 **`8 + safeBottom`**（上一版叠的 4dp 呼吸感去掉），`PageChrome.bottomInsetOf` 78 → **74**（= 8 + 64 + 2dp）。
- **果冻再夸张 1/4**：`DockGlass.pressedScale` 由 `78/56` 改 `78/56 × 1.25 = 1.741071`（**整倍率** ×1.25，用户纠正过：不是只放大超出 1 的部分）。水滴最大 56×1.741 = 97.5dp、上下各溢出 16.75dp。
- **封面一步到位，不再闪首字**（三处联动，缺一层都还会闪）：
  - `_CoverState` 新增 `_missed`：只在整个取字节链路（内存→磁盘→网络）走完仍为空、或本地文件读不到时置位。画首字条件由 `hasUrl == false` 收紧为 `!hasUrl || _missed` —— **加载中只画底色**。
  - 新增 `lib/data/cover_warm.dart`：`runApp` 后 900ms 预热前 60 本封面字节（窗口并发 3、只取字节不解码），并回源补最多 8 本失效地址（`loadBookInfo` → `updateBookMeta` 回写落盘）。本地书 / 文献跳过。
  - 书架预取流水线拆两段：取字节（滚动期照跑）与解码（等滚停 + 闸门）；预取范围 3 行→6 行。
- 测试：`glass_shader_test` 高光用例再改稳定（健康帧重试 + 比值判据）。全量 910 通过 / 1 skip / 0 fail。详见 `Glasmio-重构说明.md` §2.64。

此前 `1.23.98 / 155`：

- **Dock 全面对齐 demo `LiquidDockDemo.apk`**（大小 / 形变 / 位置全部以 demo 为唯一基准，前几轮的等比缩放作废）：
  - **病根是宽度来源，不是数值**。demo 的 `MiuixLiquidBottomBar` 是 `Modifier.width(IntrinsicSize.Min)` + 每 Tab `widthIn(min = 76.dp)` —— **内容定宽** `4×76+8 = 312dp`，量 demo 截图只占屏宽 **约 24%**；我方原来 `Positioned(left: 16, right: 16)` 是屏宽 − 32，近满宽。
  - `lib/core/layout.dart` 新增 `dockTabMinWidth = 76` / `dockWidthFor(available, {tabs})`；`shell.dart` 改 `left/right: 12` + `Center` + `ConstrainedBox(maxWidth: Layout.dockWidthFor(屏宽−24, tabs: 4))`，`bottom: 12 + safeBottom`。
  - 几何回 demo 原值：`barHeight 64` / `innerHeight 56` / `pad 4` / `growPx 16` / `pressedScale 78÷56` / `lensScale 1` / `lensHeight == innerHeight`；图标 24dp、与文字间距 1、字号 11 / 行高 1。
  - 光学回 demo：容器 `GlassVibrancy + GlassBlur(4)` + 折射 `24/24` + 高光 `white 0.12 / alpha 0.75 / −45° / backFill 0.4` + 投影 `10dp`；滑块 `fill(10%↔3%)` + `innerShadow(8×p)` + 轮廓光 `0.12×p`；`chromaticFor` 定值 0.5、`pageBandFor 4p` / `pageAmountFor −8p` / `pageDepthFor 0.04p`。
  - 形变：甩动 clamp 回 `±0.2 / ±0.2`、弹簧 `_spring(1, 1000)`、橡皮筋 `ratio 1`；触点高光半径 `1.2×` / 光斑 `0.12×p` / 整块 `0.06×p`。
  - `PageChrome.bottomInsetOf` = `padding.bottom + 78`（= 12 + 64 + 2dp）。
- **修 `shaders/glass_highlight.frag` 的 NaN**：`normalize(max(cornerCoord, 0.0))` 在矩形正中央那一行归一化零向量，NaN 穿到 `pow()` 后整块 alpha 在 0/1 之间跳 —— 真机症状是胶囊高光边缘偶发整块消失或整块发白。补 `+ vec2(1e-6)`（`glass_realtime.frag` 同一函数一直有这层保护）。
- 测试：`ios_dock_test` / `dock_tablet_test` / `layout_test` / `glass_glow_test` / `glass_shader_test` 全部按 demo 重判，其中 `glass_shader_test` 的「内部放大」改判色带边界位置（修掉历史偶发红）。全量 **909 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.63。

此前 `1.23.97 / 154`：

- **修「封面飞到详情页、动画落位之后又闪一下」**（`lib/ui/widgets.dart` 新增 `heroFlightCover`）：根因不在解码时机，在 `imageCache` 的 key。`Hero` 默认飞行载体取 `toHero.child`，整段飞行画的是详情页那个 `Cover`；它带 `cacheWidth`（92dp×3=276→288 档），而列表是 62dp×3=186→192 档，`ResizeImage` 的 key 不同名 ⇒ 同一份字节占两个 `imageCache` 条目，各解一遍。`endFlight()` 让详情页 `Cover` 从占位恢复构建的那一帧，288 档还没上屏，就是「停住之后又亮一次」。
- 修法一：`heroFlightCover` 让飞行全程画**裸 `MemoryImage`**（不带 `cacheWidth`），provider 与列表侧内存命中时用的是同一个对象 ⇒ 两侧共用**一个**条目，落地那帧直接出图。`Hero` 的优先级是 `toHero ?? fromHero ?? 默认`，挂详情页那侧就生效，两侧同挂无害。字节不在内存 / 子树不是 `Cover` → 原样返回 `hero.child`，不制造新解码。
- 修法二：`_CoverState` 加 `_pendingBytes`，内存有字节但这一帧没抢到解码名额（或滚动挂起）时画过渡图，**永不退回灰块**。
- 修法三：`prefetchHeroCover` 摘出解码闸门（`precacheImage` 本就走 `ImageCache` 正常路径、不经过 `CoverDecodeGate`）；原先名额满就跳过预解，正好撞上「落地现解」。
- **Dock 与水滴 ×14/15**（缩原来的 1/15）+ **底部不再贴底**：`barHeight 63.84→59.584`、`innerHeight 55.86→52.136`、`pad 3.992→3.726`、`growPx 15.96→14.896`、`lensScale 1.1→1.02667`、`lensHeight 61.6→57.493`；`shell.dart` 的 `Positioned(bottom:)` 由 `8 + safeBottom` 改为 `16 + safeBottom`，`PageChrome.bottomInsetOf` 72→70→**78**（= 16 + 59.58 + 约 2dp）。
- 测试：新增 `test/hero_flight_cover_test.dart` 4 条；`cover_hero_prefetch_test` 第 5 条按新策略改写；`ios_dock_test` 14 条、`dock_tablet_test` 11 条全部按 ×14/15 同比。全量 **907 通过 / 1 skip / 0 fail**。详见 `Glasmio-重构说明.md` §2.62。

此前 `1.23.96 / 153`：

- **Hero 飞行帧里的那次解码挪到点击帧**（`lib/ui/widgets.dart` 新增 `prefetchHeroCover`）：列表侧点击时用 `CoverStore.peek` 的现成字节按目标档位 `precacheImage`，飞行开始前缓存已命中。五个入口（探索推荐小说/漫画、搜书输入联想、搜书正文结果、漫画搜索卡、漫画书城卡）都接了。
- 三个放弃条件：字节不在内存（不下载）、空 url / `file://`、解码名额满（**绝不抢可见封面的名额**）。详情页宽度抽成 `kBookDetailCoverWidth=92` / `kMangaDetailCoverWidth=104`。
- 新增 `test/cover_hero_prefetch_test.dart` 5 条。全量 **903 通过（1 skip）**。详见 §2.61。

此前 `1.23.95 / 152`：

- **封面飞行落地不再闪**（`lib/ui/widgets.dart`）：详情页 `_load()` 的 `loadBookInfo` 会用**书源规则重新解析封面地址**，拿到的那张通常与列表里预览的不是同一个 URL（换 CDN / 补尺寸参数 / 规则命中另一张）。`Cover.didUpdateWidget` 原来一发现 url 变了就 `_bytes = null` + 异步重取，正好闪在 Hero 落地那一帧。现在**保留旧字节继续画**，新字节到位才替换；新地址取不到（404 / 防盗链）也保住旧图，不退回灰块。
- **占位块不再先出单字**：有封面 url 时只画底色，**无 url 时才写书名首字**（老数据没封面、抓取失败）。修「所有封面都是先加载那个单字的封面再加载封面图」。
- 顺带修一处会漏解码名额的隐患：新地址解析出的字节若与当前 `_bytes` 是同一对象，`Image.memory` 的 provider 未变 → `frameBuilder` 不触发 → 名额永远还不回去，攒几次闸门漏光、全应用封面卡在占位块。`_syncPeek` 现在先比 `identical` 再占名额。
- 记一笔 Hero 的事实：默认飞行载体取的是 **`toHero.child`**（目标路由子树），所以飞行全程画的是详情页那个 `Cover`；两侧解码档位不同（列表 62dp→192 档、详情页 92dp→288 档）本来就得各解一遍，闪的只能是字节状态。
- 新增 `test/cover_placeholder_test.dart` 6 条。全量 **898 通过（1 skip）**。详见 `Glasmio-重构说明.md` §2.60。

此前 `1.23.94 / 151`：书架**筛选面板每点一下卡顿**修掉：`ShelfFilter.hit` 的 `addedDays` 分支是 v1.23.91 的漏网之鱼（仍是 `DateTime.fromMillisecondsSinceEpoch` + `difference().inDays`，单次约 32µs），400 本一次筛选 12.8ms；改毫秒整数相减后 **4.4µs（≈2900×）**。改**任一**筛选维度都会重算 `countOf(draft)`，所以这是「点一下卡一下」的根因。
- **搜索框每敲一个字**不再把整个书架归一化两遍：`normalizeBookText` 原来三遍扫描（`_width` + `toLowerCase` + 正则 `replaceAll`）单串 2.67µs，融合成单遍 runes + 手写 `_isBookSpacing` switch + 8192 缓存后 **0.41µs**（命中 75ns），`relevanceOf × 400` 2.11ms→0.46ms。语义用「保留旧实现当 oracle 做 38 串逐字对拍」钉住（`test/book_query_test.dart`）。详见 `Glasmio-重构说明.md` §2.59。

此前 `1.23.93 / 150`：小说封面**进入/退出 Hero 动画**全面打通（此前只有漫画有）：`DetailPage` 首帧按 `widget.book` 摆骨架（封面 `Hero(book-cover:<id>)` 首帧落在 92×128，不再整页转圈——转圈帧里没 Hero，push 第一帧就配不上对，只有退出有动画）；`BookRow` 加可选 `heroTag`（搜书列表 62×86 → 详情 92×128）；探索推荐页小说 + 漫画 12 本卡片都包 Hero，且用带 `recommend:` 前缀的 tag 避开「首页 PageView 里探索页与搜索页同 tag 冲突」。封面尺寸差异靠 Hero 自带 Rect 插值做放大/缩小。详见 `Glasmio-重构说明.md` §2.58。

此前 `1.23.92 / 149`：换章不再整章切两遍句（`spokenTitlePrepended` 判标题不切整章 + 普通阅读不建 `_segStarts`，听书换章省约 50%、普通换章归零）；书架 `arrangeShelf` 无字数筛选时不再逐本求值 `fallbackWan`（省约 100µs/屏）。详见 §2.57。

此前 `1.23.91 / 148`：书架日期解析缓存 + `_shelfDateMs` 整数运算（避开 `DateTime.subtract` 每次约 24µs 的本地时区查询）+ 排序改位置下标；`arrangeShelf(updated)` 14.3ms→0.73ms、角标统计 18.6ms→0.27ms。详见 §2.56。

此前 `1.23.67 / 124` 那一版内容：

- Dock 整份回到 v1.23.26（几何/动效/容器/光学/chrome 全照搬），只改两处：`GlassDockItem` 加 `selectedIcon`；水滴采样源换实时 `BackdropFilter` 并删掉整套抓图挖洞。**修掉一个从 v1.23.62 起就存在的空转**：`glass_drop.frag` 的 `uSize` 从未被赋值，`tap()` 的 uv 恒为 `(1,1)`，四个版本的折射实际都没生效；现在传 `MediaQuery.size * dpr`。`amountFor` 取反为 `+14p`，`pressedScale` 78/56 → 85.3333/56（果冻 +1/3）。详见 `Glasmio-重构说明.md` §2.36。
- `GlassToggle` 去掉全部玻璃效果（vibrancy / blur / 折射 / 色散 / 高光 / 内阴影 / 按压缩放），只留实色轨道 + 纯白圆钮 + 极轻投影；交互不变，10 处调用全部生效。详见 §2.37。

此前 `1.23.65 / 122` 那一版内容：

- Dock 折射回归 1.23.26 原值：`amountFor` 由 `+14p` 改回 `-14p`（向内，胶囊下缘因此被卷进水滴）；`glass_drop.frag` 色散强度从「四角乘积」改成「边带线性 ×0.55」，虹边绕满整圈；`GlassGlow` 从容器层拆到水滴之上，消掉按压瞬间的灰白亮斑。详见 `Glasmio-重构说明.md` §2.35。

此前 `1.23.64 / 121` 那一版内容：

- 浅色按住态水滴表面色由 `黑 3%` 改为 `白 3%`（`DockGlass.fill` 按主题分叉：深色仍 `黑 3%`），静息态两色都是 10% 不变。详见 `Glasmio-重构说明.md` §2.34。

此前 `1.23.63 / 120` 那一版内容：

- Dock 光学换回 v1.23.26（`glass_dock.dart` 整文件替换），形状/排版/图标/尺寸/位置保持 1.23.62：容器 blur8 + 40% 表面 + 45° 轮廓光 + `GlassGlow`；水滴 `band=10p / amount=14p 向外 / depth=0.167p / chromatic=p` 7 通道 + 6dp 投影 + 45° 轮廓光 + 黑内阴影。采样源从抓图改成实时 `BackdropFilter`，修掉「水滴里看不见底下内容被折射」。详见 `Glasmio-重构说明.md` §2.33。

此前 `1.23.62 / 119` 那一版内容：

- Dock 按 demo 的六层玻璃链全量重写（`glass_dock.dart` 整文件替换），删掉老版抓图/挖洞/省电降级：64/56 尺寸、容器 vibrancy1.5+blur4+lens24+45°高光+10dp 投影、透明强调色第二模糊源、滑块真实 backdrop 折射 + 7 通道色散 0.5 + 90°高光 + 8dp 内阴影。`shaders/glass_drop.frag` 加回 `uChromatic` 槽位 10。详见 `Glasmio-重构说明.md` §2.32。

此前 `1.23.61 / 118` 那一版内容：

- Dock 四页签按 demo 改成「书架 / 探索 / 搜索 / 设置」，图标换 Material Icons 的 filled/outlined 双份（选中实心蓝、未选中线框）；内容区页面映射不变（`ShelfPage / RecommendPage / SearchPage / SettingsPage`），液态玻璃渲染未动。相关文档 `Glasmio-重构说明.md` §2.31。

此前 `1.23.60 / 117` 那一版内容：

- 「我的」页 AI 助手整组挪到最下面（`settings_page.dart` 的 `_sections()`）；
- AI 写作输入框键盘避让（`ai_workbench_page.dart` 的 `_composer`）；
- 设置页双窗格（仅平板横屏），左栏选项加大（58 高 / 16 号字）、底部版本行；
- 更早的 1.23.58：仿真卷曲底色 / 纸背不透明 / 字数筛选 / 封面解码闸门 / 听书胶囊去玻璃；
- 1.23.57：水滴去边缘彩色、顶部模糊带取样减半、书源搜索。

**已知未完成 / 待用户验收**：

1. 双窗格的手感（拖动吸附、真平板上的左栏宽度）只在模拟器验过，需要真机确认。
2. 书架封面解码节流的真机流畅度未验收。
3. 字数筛选对「书源无字数且零下载」的书仍判「不知道」→ 不入选；是否要补「从书源详情页拉字数」的网络路径，用户原话给了「或者」，没定。
4. 书架格子 0.3px 溢出（见 §8.9）。

**接手第一步建议**：

1. 读 `Glasmio-重构说明.md` 的 §2.28 / §2.29 / §2.30（最近三个版本的根因与修法），再读本文件 §3 的约定。
2. 跑一次 `flutter analyze --no-pub lib` 和 `flutter test --no-pub test/shelf_view_test.dart test/shelf_status_test.dart`，确认基线是绿的。
3. 装 debug 包到 `thx64`，把「我的」页、AI 写作页、阅读页各点一遍，建立手感。
4. 改任何 UI 前，先在 `lib/ui/ios27/components.dart` 找现成组件，别新造轮子。
