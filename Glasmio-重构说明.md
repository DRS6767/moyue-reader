# 耄耋阅读 · Glasmio 重构说明（v1.23.60 / versionCode 117）

## 1. 结论：APK 嫁接路线为什么停掉

原方案是「demo（Glasmio sample）当壳 + 耄耋阅读当内核」做 apktool 级嫁接。实际拆包核对后不可行：

- demo 是 Kotlin + Jetpack Compose 原生应用，`MainActivity : ComponentActivity` + `setContent`，UI 全在 dex 里。
- 耄耋是 Flutter 应用，`classes.dex` 只有 1.9 MB（Flutter 嵌入与插件），业务逻辑和全部界面在 `lib/arm64-v8a/libapp.so`（11.9 MB）。
- 资源 ID、Manifest、so 可以合并，但 Compose 的 `@Composable` 和 Dart 的 Widget 树之间不存在可修的「桥」。强行拼包的结果只能是白屏或启动闪退。
- Glasmio 仓库只有源码，没有现成 demo APK；sample 构建还依赖不随包分发的 SF 字体。
- 耄耋原包未加固（单 dex、无壳 so），所以也没有脱壳步骤可做。

因此改为**源码级 1:1 替换**：保留耄耋阅读自己的 Flutter 工程与业务，把 UI 层按 Glasmio 的组件几何、材质、动效重做。最终产出可安装 APK。

## 2. 本版视觉落地

- 底部导航：已按你的要求回退为**原版液态玻璃 Dock**（4 页签：书架 / 找书 / 漫画 / 我的，62dp 高、水滴折射选择器，不做 Glasmio 3+搜索布局）。
- 页签切换：fade-through（300ms，旧页淡出、新页淡入），保留页面状态。
- 头部：大标题 34dp；右上角 44dp 圆形玻璃动作钮 / 34dp 玻璃胶囊动作钮。
- 搜索：48dp 控件，静息系统灰胶囊、聚焦渐变为玻璃，17dp Medium 输入字。
- 分段控件：灰色轨道 + 白色胶囊选中块，真正胶囊（`StadiumBorder`）。
- 按钮：主按钮 50dp、次按钮 40dp，内容宽度自适应；文字与图标强制水平 / 垂直居中，父级拉宽时也不会靠左。
- 卡片：空态卡 26dp 圆角白卡、64dp 图标块、20dp 标题、15dp 正文。
- 分组列表：20dp 灰色 Section 标题、26dp 圆角白卡、52dp 行高、蓝色图标块。
- 弹层：白底、34dp 圆角、elevation 8、15dp 菜单字、最小宽 238dp。
- 底部导航悬浮：Dock 不再预先占位，内容可以滚到 Dock 下方；页面 `bottomInset` 只保证最后一行停在 Dock 上方（v1.23.29 起）。

## 2.1 v1.23.27 本轮改动

- **高级材质总开关**：设置 → 外观新增「高级材质」，默认关闭。关闭时所有 `GlassSurface` 只保留 sigma 6 的单趟高斯模糊，不跑折射 shader、不画高光/内阴影；Dock 选择器改为半透明胶囊，不再挖洞采样。开启后才恢复折射、色散、轮廓光和 Dock 水滴。切换通过 `GlassQuality.revision` 全局即时重绘，并写入 `ReaderSettings.advancedGlass`。
- **播放/暂停实心图标**：听书面板主按钮、听书悬浮条改用 `CupertinoIcons.play_arrow_solid` / `pause_solid`，不再用细线 Material 图标。
- **开关统一**：漫画页、下载面板、听书面板、素材库、阅读页、源商店共 7 处 Material `Switch` 全部换成「我的」页同款 `GlassToggle`。
- **听书面板可滚动**：面板外层改为 `ConstrainedBox(maxHeight: 0.78 屏高)` + 可滚动 `SingleChildScrollView`，底部音色、音调、倍速、定时等选项可以上下滑动点到；对应 `showSheet(..., draggable: false)`，避免下拉手势和滚动抢事件。
- **七猫免费小说书源**：新增 `lib/data/qimao_client.dart`。搜索/详情/目录/正文走七猫 App 公开接口，请求头与 query 按 v3 下载器规则做 MD5 签名；正文 `base64(IV + AES-128-CBC)` 解密。已实测搜索、详情、2210 章目录、首章正文全链路可用。
- **详情页更多信息**：`Book` 新增 `rating` / `heat` / `tags` 字段；番茄搜索与详情映射评分、在读人数、标签、更新时间；详情页头部显示评分胶囊、热度、最多 6 个标签、最近更新时间和格式化字数。通用 Legado 源也支持 `score` / `readCount` / `tags` 规则键（没写这些键的源仍只显示原有字段，评分不是 Legado 标准字段）。七猫的详情接口 `score` 常为 null，因此评分沿用搜索接口返回的 `score`，详情补标签、字数、状态、更新时间。

## 2.2 v1.23.28 本轮改动

- **Dock 不再压住页面底部**：Shell 底部内容留白从 `78dp` 提到 `96dp + safeBottom`，Dock 外层仍是 `8dp + safeBottom`；「我的」页最后一张卡可以完整滚到 Dock 上方。验证时发现根 `Scaffold` 的 `backgroundColor: Colors.transparent` 会让 Android 黑色窗口背景透出来，形成「黑底 + 白卡 + 黑标题」的假暗色；本轮把根 Scaffold 改为实色 `AppColors.bg`，主题混色一并修掉。
- **应用名改为「耄耋阅读」**：`AndroidManifest.xml` 的 launcher label 从「写作助手」改为「耄耋阅读」；应用内标题与 TTS 通知渠道同步。
- **GitHub/社区书源批量加入源商店**：新增 XIU2 精品（22 条）、破冰（128 条）、shidahuilang（939 条）三个默认订阅；三舞313（1554 条 / 7MB）与全量（3907 条 / 20MB）作为可选订阅默认关闭，避免首次启动拉取过大。当时订阅更新沿用原有「新增源默认不启用」；v1.23.32 起改为「实测通过地址首次默认开启」，见 2.6。
- **更多漫画源**：新增「拷贝漫画」和「动漫之家」两个原生图源，接入现有搜索/详情/目录/图片/缓存/下载链路，入口在漫画书城的图源切换菜单。Cimoc 的 `sourceBaseUrl.json` 是 Java 类映射而不是规则 JSON，不能直接导入；本项目仍走原生 parser + 自定义规则两套。
- **验证**：`flutter analyze --no-pub lib` 0 error；`flutter test --no-pub` 762 通过 / 1 skip；x86_64 与 arm64 release 均构建通过；x86_64 release 已在 `thx64` 模拟器安装，确认 Dock 留白、主题实色底、图源菜单 7 项与源商店 5 个新订阅。

## 2.3 v1.23.29 本轮改动（顶部/Dock/封面圆角）

- **顶部组件去玻璃**：`GlasmioHeaderAction` 44dp 圆钮、`GlasmioCapsuleAction` 34dp 胶囊、`GlasmioSearchBar` 聚焦态全部改成实色 `AppColors.surface`，不再走 `IosGlass` 的实时折射/高光；圆钮只留 10dp 极轻投影，按压反馈保留。
- **Dock 真正悬浮**：Shell 内容区不再预扣 `96 + safeBottom`，只保留 `safeBottom`，内容可以滚到 Dock 下方；`PageChrome.bottomInsetOf` 仍留 `safeBottom + 64`，保证列表最后一行停在 Dock 上方而不是被永久遮死。
- **历史阅读封面 R 角对齐书架**：`Cover` 增加可选 `radius`；新增常量 `_shelfCoverRadius = 16.1`（书架格子 `Cover` 以 72dp 短边算出的 AppleSquircle 半径），书架格、文献封面、`_ContinueCard` 52×72 封面统一使用该半径，去掉历史卡外层更小的 `Ios27Radii.sm` 裁切。
- **顶部渐进模糊替换原磨砂带**：删掉 `PageChrome._frost()` 的「固定 sigma 10 的 BackdropFilter + AppColors.bg 四段蒙色」。新实现是 `ProgressiveBlurBand`：内置 `ImageFilter.blur` 先做高斯，新增 `shaders/glass_progressive_blur.frag` 作为 alpha 渐隐蒙版，按 Glasmio 的 `0.42 / 1.0` 区间从顶部全强度连续收到 0；只改 alpha、不叠 tint，因此从透明到模糊没有可见边界。模糊带下延 `frostSupport = 34dp`，让半径在标题栏下方收尾。设备不支持 shader filter 或素材加载失败时退化为透明，不挡内容。
- **验证**：`flutter analyze --no-pub lib` 0 error；`flutter test --no-pub` 762 通过 / 1 skip；x86_64 release 在 `thx64` 模拟器上确认顶部动作钮/搜索框已实色、Dock 悬浮覆盖「文献库」卡、上滑后顶部内容渐进模糊无网格纹/无截断线。arm64 release（1.23.29+86）已构建并校验 `arm64-v8a` / label「耄耋阅读」。

## 2.4 v1.23.30 本轮改动（分类胶囊 / 漫画提示 / 源商店）

- **分类胶囊去玻璃**：`IosPill` 不再走 `IosGlass`，改为实色 `StadiumBorder`。选中态纯 `AppColors.accent` + 白字，未选中 `AppColors.surface` + 0.5dp 细边；保留 `IosPressable` 按压，去掉折射高光、内阴影和那层厚玻璃感。影响「小说 / 轻小说 / 漫画 / 文献 / 排序」这一排。
- **漫画搜索错误卡删提示**：删掉 `manga_search_page.dart` 里「如果一直连不上，可以在右上角设置图片代理，或切换其它图源。」这段会被 Dock 挡住的说明文字，只保留错误标题与可选 `_errorDetail`。
- **新增 3 个 GitHub 精选源包**：源商店新增 `MTV 精选 48 源`、`MiniSync 活跃 40 源` 默认启用；`墨记 68 源 / 20 漫画` 因包更大默认关闭，用户可在源商店打开。三个 URL 都走 `fastly.jsdelivr.net`，避免 GitHub 直连失败。
- **订阅 JSON 兼容包装**：`SourceRepo` 新增 `_legadoItems`，同时接受裸数组、单个书源对象、`{sources:[...]}` 和 `{data:[...]}`；`importFromJson` 与订阅拉取共用。墨记包正是 `{version, sources}` 形制。
- **源包实测**：用项目 `BookSource.fromJson` 解析下载文件：MTV `48/48` 通过，MiniSync `40/40` 通过，墨记 `83` 条中 `68` 条有效（其中 20 条漫画源）、15 条缺字段被跳过。纯下载器仓库（so-novel、lightnovel-crawler、CiweimaoDownloader 等）是独立 CLI/Web 工具，不是 Legado 书源 JSON，不能直接塞进阅读器；本项目已经原生移植了 `go-novel-dl` 的站点适配。
- **验证**：`flutter analyze` 改动文件 0 error；`flutter test` 762 通过 / 1 skip；arm64 release（1.23.30+87）构建通过，`arm64-v8a` / label「耄耋阅读」。本轮模拟器启动失败（qemu 在 boot properties 后退出），分类胶囊的最终实机截图未补；改动为纯 widget 样式替换，已有测试覆盖页面构建。



## 2.5 v1.23.31 本轮改动（听书进度条 / 稳定源默认）

- **听书进度条能拖了**：原因是 `onChangeEnd` 里 `seekTo` 是「现场合成目标句」的异步操作，旧实现一松手就清 `_dragging`，TTS 位置还没到目标，界面立刻按旧位置重画，滑块就弹回最左。现在松手后先记 `_pendingSeekMs` 顶住 UI，只有 TTS 的 `position` 真正落到目标 ±1.5 秒才撤；不再因为 `activeSegment` 提前变化就撤 pending（那正是旧 pending 版本仍会弹回的原因），12 秒兜底。滑块拇指半径 6→8、点击热区 14→18，暂停态也更容易抓住。
- **稳定源默认开关按实测重排**：内置精选 5 个规则源（香书/梦书/鸟书/笔尖/笔趣阁 info）全部通过搜索→目录→正文体检，默认开；扩展源保留 6 个实测稳定项（快眼、梦想家、梧桐、殓师、过期杂志、包子漫画），其余默认关。`SourceRepo.kHealthVersion` 从 5 升到 6，老用户的 `user_sources.json` 会按新默认重算一次。v1.23.32 再把三舞313 抽样跑通的 4 条并入扩展源，默认开（见 2.6）。
- **原生源实测**：番茄、七猫搜索→详情→目录→正文全链路通过，代码内置、默认开；起点/QQ阅读/刺猬猫/SF/飞卢/17K/23QB 逐个跑真实网络，只有起点/飞卢/17K 能出目录，正文长度 11/59/93 字，属于试读或反爬占位，不能算稳定，默认关；笔趣阁5/ESJZone/LNovel 正文 42/50/0 字，也默认关。
- **漫画源实测**：腾讯动漫、快看、看漫画（1kkk）、MangaDex 全链路通过；Komiic 的 TLS 握手被重置，拷贝漫画 API 超时，动漫之家 SSL 不通，本轮网络下不可用；v1.23.35 已把这三家从图源表删除。包子漫画规则源搜索/目录/图片数通过，默认开。
- **GitHub 漫画阅读器调研结论**：Mihon / Kotatsu / Komikku / Neko / Yokai / Tachidesk 的书源是 Kotlin 扩展，Cimoc 是 Java 原生类，MangaReader 是 JS 模块，Venera 是 JS 脚本；它们都不能直接转成 Legado JSON。`kuiti/manga-source-index` 汇总了 256 个中文域名，但只给名称/域名/生态，不给可直接导入的规则文件。因此本轮没有硬塞不能跑的源，只把本项目已有的 Legado JSON 生态和原生适配器测稳、按结果下发默认开关。
- **验证**：`flutter analyze` 改动文件 0 error；`flutter test` 762 通过 / 1 skip；arm64 release（1.23.31+88）构建通过，`arm64-v8a` / label「耄耋阅读」，28,345,757 bytes，SHA-256 `692753410EA0B3EE85EBBE485243A3937B55116295A92F0AA72292A70436E3FF`。模拟器仍不可用，滑块修复未补真机录屏；逻辑已由现有 TTS/播放进度测试覆盖。

## 2.6 v1.23.32 本轮改动（Dock 选择器 / 源商店实测默认）

- **Dock 选择器黑边**：浅色模式的选择器改成不透明纯白胶囊，深色保持低透白；删掉 `_SelectorChromePainter` 的黑色外投影和黑色内阴影，非高级材质分支也去掉黑色 `BoxShadow`。边缘不再被黑影压出一圈黑边。
- **切换动效**：`_select` 不再只 `animateToValue`，改为 `press()` → `snapTo()` → 180ms 后 `release()`；整条 Dock 会先按压缩放、选择器同步拉宽/压扁，再回弹。`didUpdateWidget` 只 `snapTo`，避免父级重建重复触发按压。`DampedDrag.snapTo` 在同一目标已在飞行时不再重启动画，避免低帧率下动画被反复重置。
- **订阅源实测**：14 个默认订阅包全部下载并解析；除三舞313（1554 条）/全量（3907 条）两个超大包外，其余 12 个包的可搜索源逐条跑「搜索 → 目录 → 正文/图片」，轻小说 5 个单源包 + 再漫画共 7 条，XIU2 22、MTV 48、MiniSync 40、破冰 128、shidahuilang 86、墨记 68 条。结果：MTV 12 条 ok、MiniSync 2 条 ok、破冰 1 条 ok，其余包 0 条 ok；轻小说 6 个包全 dead/empty，墨记 0 ok（6 weak）。三舞313 另抽前 150 条跑出 4 条 ok（xs5200 / xuanhuange / pfwx / xtangsanshu），全量抽样未跑完；两个超大包仍保持默认关闭。
- **订阅默认开启**：新增 `kHealthySubscriptionSources`，把实测通过的 MTV 8 条（笔趣阁42/48/44/72/158、言情小说4、丁丁小说3/5）和 MiniSync 2 条（乐库小说2、九五小说1）列进去；订阅新增这些地址时直接 `enabled=true`。三舞313 抽样 ok 的 4 条直接并入 `assets/sources_extra.json` 默认开，不为了 4 条源导入 1554 条。老用户已导入的地址由 `SourceRepo.kSubDefaultsVersion=1` 补开一次，之后手动关闭不再覆盖。
- **验证**：`flutter analyze` 改动文件 0 error；`flutter test` 763 通过 / 1 skip；arm64 release（1.23.32+89）构建通过，`arm64-v8a`，28,347,473 bytes，SHA-256 `6AC197B0449151C52F67C9CD4C65D9098547A89C8C42114A78B507EF693870E6`。模拟器仍不可用，Dock 浅色白胶囊/按压动效未补真机截图，已由 `ios_dock_test` 位置与层序用例覆盖。

## 2.7 v1.23.33 本轮改动（多订阅并行 + 后台保活）

- **并行下载**：`SourceRepo.syncSources` 从串行改成固定 4 路工作池，14 个订阅同时最多 4 个在拉；每完成一份更新进度，个别仓库失败不拖累其它仓库。单订阅超时从 40s 放宽到 90s，给 20MB 全量包留时间。
- **后台保活**：新增 `SourceSyncService`（Android `dataSync` 前台服务）和 `Native.startSourceSync/updateSourceSync/stopSourceSync`。开始同步时挂通知栏进度，切后台/锁屏由前台服务保进程；同步结束或异常在 `finally` 里停服务。Manifest 已声明 `FOREGROUND_SERVICE_DATA_SYNC` 与 `foregroundServiceType="dataSync"`。
- **UI**：源商店同步卡片显示「默认 4 个并行下载」；说明里明确「切后台会挂通知栏继续跑，系统强行杀进程仍会中断」。
- **验证**：`flutter test` 763 通过 / 1 skip；Android `compileReleaseKotlin` 通过；arm64 release（1.23.33+90）构建通过，28,347,573 bytes，SHA-256 `C3C44C30E2738B059C5C55EB7B1FD9E50044383AFF349C9C450EDA034B75CC5C`。真机/模拟器仍不可用，前台服务只做了编译验证，未做锁屏实测。

## 2.8 v1.23.34 漫画扩展源实测

- **扩展包体检**：`full.json` 里 94 条 `bookSourceType=2` 的漫画源逐条跑「搜索 → 详情 → 目录 → 图片」，结果 `ok=0 / dead=58 / empty=26 / login=7 / weak=3`。这批源大多站点已关、域名被墙或规则过期，不能直接拿来当默认源。
- **包子漫画**：扩展源里唯一能跑通的 `◯ 包子漫画`（`cn.bzmanga.com`）做成内置规则源。实测搜索 8 条、目录 152 话、首话 45 张图；目录里「第34卷」这类整卷条目常只有一张广告图，已过滤纯卷条目，首话落到最近正篇。
- **动漫屋**：新增 `dm5.com` 原生源，复用 dm5 系的 `chapterfun.ashx` + `JsPacker` 取图。实测搜索 22 条、目录 1 话、取图 28 张；搜索无结果时会过滤站点塞的 6 本推荐。
- **死源清理**：删除 `komiic_comic_source.dart` / `copymanga_comic_source.dart` / `dmzj_comic_source.dart`，注册表、菜单、图片请求头分发一起移除；老书架里这几家的书不能再打开，属于预期。
- **结果**：删掉在当前网络全链路走不通的 Komiic / 拷贝漫画 / 动漫之家，图源表只留 6 个实测可用：腾讯动漫、包子漫画、快看漫画、极速漫画、动漫屋、MangaDex。重跑 6 个全部 `搜索 → 目录 → 取图 → 图片字节` 通过，坏源不再占菜单。
- **验证**：新增 `dm5_comic_source.dart`、`baozimh_comic_source.dart`；`manga_multi_source_test.dart` 增加搜索/目录/请求头用例，35 项相关测试通过；6 源探针全部通过。

## 2.9 v1.23.36 全量死源清理

- **书源体检**：`assets/sources.json` 跑 28 个可搜索源，`ok=4 / login=1 / weak=2 / empty=4 / dead=17`；`assets/sources_extra.json` 跑 32 个，`ok=9 / login=4 / weak=1 / empty=9 / dead=9`。
- **资产裁剪**：精选源只保留 `ok / login / weak`，32 → 7 条（4 开）；扩展源 37 → 34 条（10 开），其中常规扩展只留 ok/login/weak + 包子漫画，另外 19 条 `go-novel-dl` 原生适配源保留（它们走独立 API，不用通用体检的 dead 结论）。v1.23.37 又把大包两轮实测通过的 25 条并回来，见 2.10。
- **死源黑名单**：把 14 个订阅包的体检结果汇总成 `assets/dead_sources.json`，共 **261 个 dead URL**（已剔除 go 原生适配源）。`SourceRepo.init()` 加载后统一过滤内置资产、老用户 `custom` 源和订阅导入；`applySourceUpdate` 新增 `blockedUrls`，上游再把死源下发也进不来。
- **订阅清单**：删掉整包 0 条可用的 6 个轻小说单源、XIU2、shidahuilang、墨记共 9 个默认订阅；老用户 `source_subs.json` 里的这 9 个地址启动时清掉。保留破冰、三舞、全量、MTV、MiniSync 五个仍能出书的仓库。
- **漫画**：只留 6 个全链路实测可用源，死源文件已删。
- **验证**：`source_assets_test` 增加「黑名单不与出厂源重叠」；`source_sync_test` 增加「已知死源不导入」；`go_novel_sources_test` 校验 23 条 `goSite` 源仍在表内。全量 `flutter test --no-pub` 768 通过 / 1 skip / 0 fail。老用户升级后，本地已导入的 dead 源会在下一次启动被过滤，不再出现。

## 2.10 v1.23.37 大订阅包可用源回流

- **全量体检**：对两个大包逐条跑「搜索 → 目录 → 正文」。全量 3907 条（可搜 3187：小说 3024 / 漫画 163），三舞313 1554 条（可搜 1377）。
- **结果**：全量 `ok=57 / login=68 / weak=105 / empty=1208 / dead=1792`；三舞 `ok=29 / login=26 / weak=44 / empty=503 / dead=775`。按站点去重后全量 31 个站、三舞 23 个站，两包都通 22 个站。
- **复核**：对一轮 ok 的 40 个地址再跑一轮，37 条仍通（29 个站），掉线的是 `xs5200.com`、`pfwx.com`、`botaodz.com` 三个变体。只收两轮都通的。
- **回流**：与出厂资产按站点比对，25 个站是资产里没有的，每站取书最多、正文最长的一条并进 `assets/sources_extra.json` 并默认开启；已有 4 个站（梧桐中文、全本5200、唐三中文、玄幻阁）不重复加。
- **结果**：扩展源 34 → 59 条，默认开 10 → 35 条；死源黑名单仍 261 条，与新增源零重叠。
- **工具**：新增 `tool/merge_big_sources.dart`，按 host 去重 + 只收二轮 ok，可复跑。
- **验证**：`flutter test --no-pub` 768 通过 / 1 skip；包内资产核对 7 / 59 / 261。大包里剩下 97% 以上是 empty/dead，没有回收价值。

## 2.11 v1.23.38 搜索先出书、再出搜索

- **问题**：以前输入框下面只放本地历史 / 书架命中，新书在没进过书架之前根本不会出现；点「搜索」后，番茄对模糊词返回的一堆同人（如搜「诡秘」返回「灰雾：余火重燃」「邪神懵了」）又会靠 1000 的源权重占住前排，用户得把全名打全才看到目标书。
- **在线联想**：输入停顿 450ms 后，向权重最高的 8 个源发一轮搜索；只收书名或作者里真的含关键词的结果，按相关性排序后最多显示 6 本，点书名直接进详情。搜索动作排在书后面，不再抢第一行。
- **排序细化**：同为书名前缀时按「补全字数」排（「斗破」→「斗破苍穹」压过「斗破苍穹之无上之境」，哪怕后者来自番茄）；书名包含时按关键词出现的位置排；细分量控制在 0.9 档以内，不会跨过「精确 > 前缀 > 包含」的大档。
- **本地联想**：书名精确 > 书名前缀 > 书名包含 > 作者命中，同档补全短的在前；以前是历史顺序原样堆，现在书架上那本会自己浮上来。
- **取消即停**：`SourceRepo.search` 新增 `maxSources`，并在订阅取消后不再给排队中的源发新请求，打字快不会堆出几十个并发。
- **验证**：新增 6 项排序 / 联想用例；全量 `flutter test --no-pub` 774 通过 / 1 skip / 0 fail。在线联想只查前 8 个源，正式搜索仍然是 35 个启用源全跑。

## 2.12 v1.23.39 推荐页 / 漫画搜索 / 下载折叠

- **Dock 改序**：底部四页签改为「书架 / 推荐 / 找书 / 我的」，原来的「漫画」页签移除；漫画书城入口保留在「找书 → 漫画」的胶囊，并在推荐页漫画区右上角加了「漫画书城」。
- **漫画搜索真正可用**：`找书` 切到漫画后不再走 `sources.enabledOf(comic)`（资产里只有包子 1 个规则源），改为 `MangaRepository.searchAll` 并搜内置 6 源（腾讯 / 包子 / 快看 / 极速 / 动漫屋 / MangaDex）；图源胶囊的「全部图源」是默认项，点具体源就只搜该源。结果按书名相关性过滤，丢掉站点塞的「推荐位」，同源同名去重、跨源同名保留，方便一个源付费/缺话时换另一个。
- **跨源详情修复**：`MangaRepository.detail` / `pageUrls` 以前一律用 `active`（默认腾讯），从快看/包子点进去会拿错源；现在按 `brief.sourceId` 取详情和图片，详情缓存键也带 sourceId，避免不同站点的纯数字 id 撞车。
- **《血姬与骑士》实测**：腾讯 27 条命中，455 话，首话「预告」10 图；快看 1 条，453 话，首话「预告」34 图；包子 2 条，443 话，目录顺序很乱（新话在前、中间断段、标题有的带「第 N 话」有的只写数字），已改成按标题数字升序排，首话回到「预告」34 图；极速/动漫屋各 22 条只有「姬奶奶与骑士」这类近似，MangaDex 只有拼音，三者不算中文命中。
- **推荐页**：新增 `lib/ui/recommend_page.dart`，分「小说 / 漫画」两块。小说取番茄新书榜两个分类（都市日常、东方仙侠），每榜 6 本、补详情页可读书名/作者/分类；漫画取腾讯移动榜单 4 本，再用快看「血姬与骑士 / 怦然心动」、包子「进击的巨人 / 葬送的芙莉莲」、腾讯「一人之下 / 斗破苍穹 / 元尊」按书名精确命中补足。
- **3 天一轮**：`RecommendRepository` TTL 72h，缓存 `files/recommend.json`；过期时先把旧批次显示出来，再后台换新并通知页面。换批时把旧封面 URL 记到 `lastRetired`，页面消费后调 `Cover.evict` 清内存字节缓存，进页面时也会补清一次。番茄榜单没有评分字段，卡片的热度位显示「x.x 万在读」，新书榜则为「新书榜第 N 名」，不伪造评分。
- **2×2 滑动（v1.23.39 旧版，已被 2.13 取代）**：每块是 2×2 视窗，左滑一次只前进一格并保留上一页右列：第 0 页 `1 2 / 3 4`，第 1 页 `2 5 / 4 6`。公式抽成 `recommendWindowPages` / `recommendWindowIndices`，新增 4 项单测覆盖奇数尾页。
- **下载默认收起**：删掉 `DownloadPage._load()` 里「章节 ≤ 8 就自动展开」的逻辑，进「我的 → 下载」时所有书/漫画分组默认折叠，要看得手动点。
- **验证**：`flutter analyze --no-pub lib` 0 error；全量 `flutter test --no-pub` **778 通过 / 1 skip / 0 fail**（含新增 4 项 2×2 用例）；`tool/manga_title_probe.dart 血姬与骑士 all` 返回腾讯 / 包子 / 快看 3 条；`tool/manga_title_probe.dart 血姬与骑士 baozimh` 首话回到「预告」34 图。

## 2.13 v1.23.40 推荐页 2×2 去重、间距对齐

- **改法**：旧方案每翻一页保留上一页右列，会出现同一本书跨页重复。现改为每页固定 4 个唯一项，按列优先排：第 0 页 `1 3 / 2 4`，第 1 页 `5 7 / 6 8`，之后同理；公式 `base = page * 4`，索引 `[base, base + 2, base + 1, base + 3]`。
- **尾页**：项数不足 4 时按同一顺序截断，例如 10 项第 2 页只剩 `9 10`；总页数 `(n + 3) ~/ 4`。
- **间距**：原来卡片页之间贴在一起。`_WindowGrid` 每页加 12dp 右 gutter，卡片宽度按 `(可用宽 - 24) / 2` 计算，页间距与两列卡间距同为 12dp，和下方 12dp 行间距一致。
- **测试**：`test/recommend_window_test.dart` 改为 5 项用例，覆盖两页映射、n=5/6/7/8/9/10/12 连续翻页每项只出现一次、尾页截断、总页数。
- **验证**：`flutter analyze --no-pub lib` 0 error；全量 `flutter test --no-pub` **779 通过 / 1 skip / 0 fail**。

## 2.14 v1.23.41 推荐页各 16 本 + 分区手动刷新

- **各 16 本**：小说、漫画都固定 16 本，正好 4 页 2×2。仓库层统一 `sectionSize = 16` 截断，旧缓存 12 本也会在启动时自动补到 16。
- **小说来源**：番茄新书榜从 2 个分类扩到 3 个（`1_1_261` / `1_1_1140` / `1_1_1141`），每榜取 10 个候选、按 id 去重，边拿详情边凑，够 16 就停，避免多打详情请求。
- **漫画来源**：先放快看「血姬与骑士 / 怦然心动」、包子「进击的巨人 / 葬送的芙莉莲」4 本跨站热门，再放腾讯「一人之下 / 斗破苍穹 / 元尊」3 本种子，最后用腾讯热榜补齐。腾讯榜单新增桌面版 `Rank/comicRank/type/top` 的封面网格解析（30+ 条），前 16 条开详情页补全被截断的 10 字书名。
- **手动刷新**：小说、漫画标题行各加一个「刷新」胶囊按钮，各自只重拉自己那一块，另一块保持不动；刷新中按钮显示小转圈并禁用，失败时保留旧内容并弹 SnackBar。
- **实测**：真实网络跑 `refreshNovels` / `refreshManga`，小说 16 本、漫画 16 本（快看 2 + 包子 2 + 腾讯 12），封面全部有值。
- **测试**：新增 `test/recommend_repo_test.dart` 2 项（16 本截断、只亮对应分区转圈）；全量 **781 通过 / 1 skip / 0 fail**。

## 2.15 v1.23.42 推荐刷新真正换批 + AI 助手改实验标签

- **问题**：v1.23.41 的刷新只是重新拉同一份榜单，池子只有 16 本，点完还是那 16 本。
- **换批逻辑**：仓库改成「候选池 + turn 轮转」：优先跳过当前这 16 本，再从池子里按 turn 挪起点取 16 本；池子不够时才允许复用。每次刷新 API 都返回不同一批，不是原样重排。
- **小说池**：番茄新书榜从 3 个分类扩到 4 个（`1_1_261` / `1_1_1140` / `1_1_1141` / `1_1_257`），每榜 10 个候选，池子约 32 本；第一页 16 本和第二页 16 本完全不重叠。
- **漫画池**：腾讯榜单从只抓 `top` 扩成 `top / male / female / new` 四个榜单一起抓，池子 80+ 本；快看 / 包子 / 腾讯种子只排在池子前面，刷新时会被跳过，不会每批都固定出现。
- **按需补详情**：腾讯榜单标题被截到 10 字，改成「仓库先选出 16 本，再只为这 16 本开详情补全书名」，不再为整个榜单打详情，刷新时间可控。
- **AI 助手标签**：`我的` 分组标题与 AI 设置页大标题都改成「AI 助手（实验性）」。
- **实测**：真实网络连续刷两批，小说 16→16、交集 0；漫画 16→16、交集 0，两批书名完全不重复。
- **测试**：新增「连续刷新换掉整批 16 本」用例；全量 **782 通过 / 1 skip / 0 fail**。

## 2.16 v1.23.43 Dock 液态玻璃滑块修复

- **浅色纯白块**：根因是 `_SelectorChromePainter` 在浅色下直接填了不透明 `Colors.white`，整个选中胶囊把底下的图标盖住，看起来就是一块实心白。v1.23.44 进一步降到静息 5% / 按住 3% 透白，并且只有横向拖动时才用 `_HoleClipper` 挖洞、才让 `DockLensPainter.progress` 跟随按压；点击切换 `progress=0`，不挖洞、不画折射，避免弹簧还没到位时旧格露白。
- **参考项目对照**：`Kyant0/AndroidLiquidGlass` 的 `LiquidBottomTabs` 选择器静息是 10% 黑（浅色）/ 10% 白（深色），靠背后模糊和折射提供质感；按用户要求把浅色的黑换成白，但保留低透明度，不做实心填充。容器浅色 40% `#FAFAFA`、深色 40% `#121212`，blur 8dp。
- **深色黑边**：不再保留任何黑色内阴影/外投影，新增 `_SelectorHaloPainter`，在胶囊边缘画一圈白色模糊描边（浅色 12%、深色 20%），边缘从黑变白柔光。
- **非高级材质**：同样改成低透白 + 白色柔光边，不再是纯白胶囊。
- **测试**：Dock 专项 22 项通过；全量 **782 通过 / 1 skip / 0 fail**；`flutter analyze --no-pub lib` 0 error。

## 2.17 v1.23.44 平板双页 / 推荐 24 本 / 书架导入 / 性能

- **Dock 浅色白块收尾**：见 2.16，静息 5% 透白 + 白色 12% 柔光描边；点击不挖洞，只有横向拖动才走水膜折射。
- **平板 / 折叠屏双页**：`ReaderSettings.twoPage` 为 `null` 时跟随设备，短边 ≥600dp 默认左右双页；排版面板新增「页宽：双页 / 单页」。`readerTwoPageEnabled(tablet, pageMode, twoPage)` 统一判定，上下滚动和手机始终单页。双页时每页按半屏宽重新分页，`_pageIndex` 取偶数左页，翻页步长 2，页脚显示 `3-4/5`；`CurlPageView` 索引按 `_pageIndex ~/ 2`。
- **听书面板下拉关闭**：`IosGrabber` 从 4dp 装饰条改成 24dp 透明命中区，自己接管竖直拖动；累计下滑 >44dp 或速度 >260 时 `Navigator.maybePop()`，不再只能点遮罩。
- **推荐页 24 本 / 单列步进**：`sectionSize=24`，番茄候选池 `perBoard=12 / limit=48`。`_ColumnPager` 每列固定 2 本，手机 `columns=2`、平板 `columns=6`，`viewportFraction=1/columns` + `padEnds:false`，一屏正好露出 columns 列，手滑一次只前进 1 列；24 本 = 12 列，页脚 `1 / 12`。
- **书架导入**：空书架给「导入本地书 / 开始找书」两个按钮；非空时 `SliverGrid` 末尾常驻 `_ImportCell`（米色书封 + 白色圆形加号 + 「导入本地书」+ `PDF · EPUB · TXT · CBZ`），删掉参考图里的「畅享免费听书」。
- **续读卡宽度**：新增 `_kindBarContentWidth(counts)`，按 4 个分类胶囊 + 排序胶囊的 `TextPainter` 实际宽度 + `IosPill` 30dp 内边距 + 间距 + 分隔线算总宽；`_ContinueCard` 套 `Align(centerLeft) + ConstrainedBox(maxWidth: ...)`，平板与上方 5 个胶囊同宽。
- **性能**：`GlassQuality.background` 在 `AppLifecycleState != resumed` 时挂起玻璃：`GlassSurface` 跳过滤镜/投影/高光，`IosGlass` 跳过 `BackdropFilter`，`ProgressiveBlurBand` 直接留空，降低最近任务缩略图的每帧合成成本。`ProgressiveBlurBand` 去掉 `FragmentProgram`/运行时 shader，改成 `ShaderMask + ImageFilter.blur`，同时删除 `shaders/glass_progressive_blur.frag` 与 pubspec 注册，减少启动编译与页面切换时的 Impeller 报错。
- **冗余清理**：删临时 `_dock_tap_tmp_test.dart`、`app_state.dart` / `pdf_bridge.dart` 多余 `dart:typed_data`、`glasmio_nav_bar.dart` 未使用 import；`AppState.updateSettings` 重建 `ReaderSettings` 时保留 `jsRulesEnabled` / `advancedGlass` / `twoPage`，不再被重置。
- **验证**：`flutter analyze --no-pub lib` 0 error（154 条既有 info/warning）；`flutter test --no-pub` **789 通过 / 1 skip / 0 fail**；x86_64 诊断包与 arm64 release 均构建通过，arm64 包 `versionCode=101`、`arm64-v8a`、28,413,986 bytes，SHA-256 `FA2E7276C77D352985022DA4EB03913DBA6A7056497147F3EAB9691069185806`，证书 SHA-256 与 v1.23.43 一致。

## 2.18 v1.23.45 书架更新体系 / 筛选 / 封面性能

- **更新检查**：新增 `lib/shelf/shelf_sync.dart`，`ShelfSync.runOnce()` 3 并发、20 分钟节流，先 `loadBookInfo` 比 `lastChapter`，变了才 `loadToc`；目录更长即判「有新章」。`main()` 在 `runApp` 后 4 秒触发一次，跳过 `lit` / `local` / 无书源的书。"新" 写在 `ShelfItem.freshAt`，读到最新一章（`AppState.touch`）才清零，右上角红「新」一直挂到读完。
- **状态角标 / 未读数**：`ShelfRunStatus{ongoing,finished,stalled}`，书源 status 含「完」→ 完结；更新日期 ≥30 天 → 断更；否则连载。封面上新增红色「新」、左下「连载 / 完结 / 断更」、封面下第二行「N 章未读」，`unreadChapters = total - chapterIndex - 1`。
- **排序菜单**：右上「＋」换成 `swap_vert`，弹出「按更新排序 / 按阅读排序 · 导入小说 · 列表模式」，默认按阅读顺序；`ShelfSort` 末尾追加 `updated`（index 4，落盘契约不变），`shelfListMode` 持久化。
- **筛选面板**：原「排序」胶囊改「筛选 N」，面板按参考图四组（作品状态 / 更新状态 5 档 / 作品字数 8 档 / 加入书架时间 3 档）+ 重置 + 「确定(N)本」；`ShelfFilter` 单选，老数据没有 `addedAt` 时时间筛选**宁可多显示**。
- **平板专属**：宽 ≥720dp 时续读卡与右侧「书架速览」并排（固定 112dp 高，不用 `IntrinsicHeight`——续读卡的 `Cover` 走 `LayoutBuilder`，量 intrinsic 会断言失败），速览卡显示在读 / 已完结 / 待读章数 + 「检查更新」+ 最近更新书名；手机不显示。
- **手机推荐 3 列**：`_WindowGrid` 的 `columns` 手机 2 → 3（平板保持 6），页脚与 `_ColumnPager` 的 `viewportFraction` 随列数，一屏 3 横 × 2 列、一次滑一列、24 本 = 12 列。
- **封面性能（本轮重点）**：
  - 原来 `Image.memory(bytes)` 按原图解码，一张 600×800 封面是 1.9MB 位图，一百本直接冲爆 Flutter 默认 100MB 的 `imageCache`，滚动时反复解码 + 驱逐 → 掉帧。现在 `Cover` 用 `LayoutBuilder` 取格子实际宽度，`cacheWidth: coverDecodeWidth(w, dpr)` 按档位（96…640）下采样，手机书架格子落 320 档（≈0.55MB，肉眼无损），同档共用一份解码结果。
  - 新增 `lib/data/cover_store.dart`：内存 LRU（300 张 / 40MB）+ 磁盘缓存（`files/covers`，64MB，按 mtime 削到 80%）+ 下载并发 4 + 失败不缓存；`peek()` 同步命中，滚回一屏不再闪占位字。**修掉原 `_cache.length > 150 → clear()`**：书超 150 本后每加一张新封面就清空整表、全部重下。
  - 书架网格只给前 12 格 `EnterIn` 入场动画，滚回来不再重播（每格一个 saveLayer）；`ShelfSort.updated` 的时间戳改为排序前算一次，不再在比较器里反复解析日期。
- **Sheet 下拉（真机）**：那 30dp 抓手在真机上**收不到指针事件**（同 sheet 里的按钮点击正常、单测也能命中，`GestureDetector` / `Listener` 三版都一样）。抓手改回纯视觉，`showIosSheet` 用 `_SheetDrag` 在整张 sheet 上接管竖直拖动：往下 60dp 或快速下甩即 pop，松手回弹，拖时用 `ValueNotifier + Transform` 只位移不重建子树。
- **验证**：`flutter analyze --no-pub lib` 0 error；`flutter test --no-pub` **825 通过 / 1 skip / 0 fail**（新增 `test/cover_store_test.dart` 10 项、`test/shelf_status_test.dart` 24 项）；x86_64 诊断包与 arm64 release 均构建通过，arm64 包 `versionCode=102`、`arm64-v8a`、28,413,990 bytes，SHA-256 `FDDC0D4EAD1677AEC5DBEECAC5AC9EEB3D5009065D1D9EE867195E4DFB2FC986`，证书 SHA-256 `ac1ccc8f…` 与上一版一致。

## 2.19 v1.23.48 渐进模糊（高斯 + alpha 渐隐）/ 漫画详情入口 / 平板横屏 6 列

- **顶部渐进模糊**：内置高斯模糊 + shader alpha 渐隐，替换掉原来的「固定 sigma + 蒙色带」。`ImageFilter.blur(sigma = maxRadius × 0.5)` 负责模糊，`glass_progressive_blur.frag` 按 Glasmio 的 0.42 / 1.0 区间把 alpha 从顶部满强度连续收到 0（只动 alpha、不叠 tint），`BackdropFilter` 再以 srcOver 叠回原画面。模糊带向下延伸 34dp（`PageChrome.frostSupport`），所以带底 alpha≈0 时和清晰内容无缝衔接，没有「透明突然变模糊」的边界；也不用自写多 tap 采样，所以没有采样不足的网格纹 / 重影。曾试过的可变半径两趟采样 shader 已删除。
- **漫画阅读右上角「详情」**：`comic_page.dart` 顶栏在下载按钮左边新增 `IosIcons.info_outline_rounded`，`_openDetail()` 从当前章节的 `manga:{源id}:{漫画id}:{话id}` 反解 `sourceId` / `comicId`（老书架没有前缀时按书源根地址反查内置图源，comicId 再从 `bookUrl` 末段兜底），拼 `MangaBrief` 打开 `MangaDetailPage`；返回后重新取一次书架条目，详情页拉到的新章节能立刻生效。
- **平板书架横屏 6 列**：新增 `shelfGridDelegate(Size)`。宽 ≥ 720 且宽 > 高时用 `SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 6)`，宽高比按「封面 3:4 + 85dp 文字区」反算，卡片不会被压扁；其余（手机、平板竖屏）仍走 `maxCrossAxisExtent: 120` 自适应（竖屏 800 宽时正好也是 6 列，手机 393 宽 3 列）。新增 `test/shelf_columns_test.dart` 4 项。

验证：`flutter analyze` 无 error（129 条 info + 2 条既有 warning）；`flutter test --no-pub` **829 通过 / 1 skip**；模拟器实测「我的」页滚动时标题下的内容确实被模糊、并向下渐隐。
## 2.20 v1.23.50 顶部渐进模糊按 Glasmio 重写 / Dock 按规格书重做

### 顶部渐进模糊（`lib/ui/ios27/progressive_blur.dart` + `shaders/glass_progressive_blur.frag`）

照 `NEORUAA/Glasmio` 的 `ProgressiveBackdropBlur.kt` 逐条搬：**逐像素可变半径**，不是「固定 sigma + 蒙色」。

- `fraction = clamp((y - 0.42) / 0.58)`，`radius = 10dp × (1 - fraction)`，半径不足 1px 的地方直接透出原像素 —— 带底和下面的清晰内容是同一条线，所以没有交界；
- 高斯用**成对采样**（两 texel 合成一个权重、采样点落在 `i + weightH/weight`，权重复用递推），20 轮循环就能还原 27px 半径的高斯，不会像等权 8 tap 那样出网格纹；
- 横向 / 纵向两趟，用 `ImageFilter.compose(outer: 纵向, inner: 横向)` 串起来，等价于原实现的 `createChainEffect(vertical, horizontal)`；
- 纵向那趟带 `fadeLowRadius`（`radius < 1.5px` 时 alpha 收 0），半径趋零处不留半透明的一层糊；
- 带子只铺到**标题栏底边**（`PageChrome.frostSupport = 0`），标题/搜索/分类条压在这条带上，不再往内容区多伸 —— 多伸一像素就会糊掉第一行封面；
- 滚动时半径降到 3dp（采样数按半径平方涨，27px → 8px 省九成纹理读取），停手 140ms 回收满强度。

### Dock（`lib/ui/glass/glass_dock.dart` 整份重写）

按《液态玻璃 Dock 复刻规格书》的四层结构：

1. **容器 64dp**：`GlassSurface(live, forceHighlight)`，`GlassVibrancy(1.5) + GlassBlur(4) + lens(24,24)`，40% 表面色，上亮下暗的双峰轮廓光（`backFill 0.4`，角度 -45°）；按下整体放大 `1 + 16dp/宽`；
2. **图标层**：贴在玻璃上、位于滑块之下 —— 滑块折射的就是这一层；
3. **滑块 56dp**：`lens(10dp×press, 14dp×press)` + `depthEffect 0.08×press` + 色散 + 内阴影 `8dp×press` + 高光强度 = press；表面色静息 10% 黑 → 按住 3%；
4. **手势层**：独立置顶，命中不被玻璃吞。

旧的「抓图标层 → 着色器采样 → 挖洞」整套删掉（`DockLensPainter` / `_HoleClipper` / 抓图重试全部移除）：滑块的 backdrop 就是屏幕上真实像素、不透明，折射结果天然盖住原地那份图标，不需要挖洞也不会重影。

**注意**：折射 / 色散 / vibrancy 只在「设置 → 高级材质」开启时跑（默认关，省电档给的是磨砂 + 轮廓光）。GLES 设备上 `ImageFilter.shader` 的管线可能链接失败（模拟器上就是这样），真机 Vulkan 正常。

几何常量收在 `DockGlass`（`barHeight 64` / `innerHeight 56` / `pad 4` / `growFor` / `fill`），`Ios27Radii.dock` 同步改成 32。

## 2.21 v1.23.51 模糊带按 `progressiveBlurBackdrop` 补齐 / 水滴放大改居中

### 顶部渐进模糊：补上「原项目的另一半」

上一版只搬了 shader，漏了 scaffold 那一侧的两个参数，所以看着还是「不像」：

- **带高 = `headerHeight + 34dp`**（`frostSupport` 回到 34）。原项目 `GlasmioNavigationScaffold` 第 583 行就是这个高度，34dp 是给半径收尾用的：半径在带高 42% 处开始衰减、到带底正好归零，最下面几像素只是极轻的一层雾。
- **整条带的 alpha = 页面滚动进度**（`progressiveBlurBackdrop(..., alpha = topBarBlurProgress)`）。进度 = `scrollPixels / 56dp`（原项目 `EnterBreakpoint`）：页面在顶部时 0，模糊带根本不建滤镜；滚过 56dp 到 1。`PageChrome` 用 `NotificationListener<ScrollNotification>`（depth 0）收进度，写进 `ProgressiveBlurBand.alpha`，shader 里乘到输出上（`uniform float uAlpha`，索引 4）。
- **滚动时不再改半径**。上一版在滚动把 10dp 降到 3dp，每次起停都要重建 `ImageFilter` + 重开离屏，观感就是「一滑就闪、一直在卡」。现在半径是常量，只有 alpha 变，且量化成 1/32 档进缓存键，滚动全程最多换 32 次滤镜对象。

### 水滴：放大不再走 shader 的 `depthEffect`

实机上「放大的是胶囊上面的封面、图标贴在胶囊底边」，根因有两层：

1. `depthEffect` 的实现是 `halfSize + centered × (1 - depth)`，其中 `halfSize = uSize × 0.5` —— 它把**滤镜纹理**的中心当成形状中心。滑块外面套了 `Align` / `Transform.translate`，纹理被撑成整条 dock，中心跑到 dock 中线上，放大于是从别处取样。
2. 省电档的兜底滤镜写死 `sigma 6`：滑块只声明折射、没有 `GlassBlur`，一按下就把底下的图标糊成一块蓝雾。

改法：

- 滑块整块改成 `Positioned(left/top/width/height)` 直接算矩形（不再有 `Align` / `Transform` 包着），滤镜纹理就是胶囊本身；位置 / 拉伸 / 按下放大（`×grow`，绕 dock 中心）全部在这一层算完；
- `depthEffect` 归零，**放大改成在胶囊里画一份放大 1.22× 的图标**（`_lensIcon`，`Center` + `Transform.scale`，原点就是胶囊中心，几何上不可能偏）；静息时不建这块子树；
- `GlassSurface._buildSimpleFilter(sigma)` 按 `effects` 里的 `GlassBlur` 取 sigma，没有就不建层 —— 水滴按下只剩「表面色 + 居中放大的图标」，不再有糊块。

### 单测

- `test/frost_band_test.dart`：滚动 → `alpha > 0.9`；回到顶部 → `alpha < 0.05`。
- `test/tablet_layout_test.dart`：磨砂带改量 `ProgressiveBlurBand` 的尺寸（页面在顶部时本来就不建 ClipRect）。
- `test/ios_dock_test.dart`：选择器改按 `Positioned` 校验中心；层序仍然「图标在下、水滴在上」。
- `test/glass_shader_test.dart` 的「内部放大」像素断言本身不稳（同一条用例连跑三次会挂一次，偶数宽度像素中心不落在几何中心），与本轮改动无关。


## 2.22 v1.23.52 回退成 v1.23.29 的 Dock 与顶部渐进模糊

目标：把底部 Dock 和顶部模糊带拉回 v1.23.29 那一版的形态（`1.23.49`～`1.23.51` 把 Dock 改成规格书的 4 页签 + 搜索布局、模糊带改成随滚动变半径 + 整条 alpha，观感跑偏了）。v1.23.29 的源码快照没有留档（`.design-backup` 里最早只到 11-26，`handoff` 的源码包只到 1.23.0），所以是**从 APK 反推 + 旧组件底本**重建的。

### Dock：换回 v1.23.27/1.23.29 的 62dp 胶囊 + 水滴

- 底本是 `.design-backup\20261127-glasmio-components\glass_dock.dart`（43KB，与 v1.23.29 只差 v1.23.27 的「高级材质开关」一处）。
- 几何抽成 `DockGlass` 常量类：`barHeight 62 / innerHeight 54 / pad 4 / growPx 16`，`grow = 1 + growPx / width × press`；选择器表面色 10%（深色白 / 浅色黑），按住降到 3%，轮廓光 45° 1dp `BlendMode.plus`。
- 水滴仍是 `DockLensPainter`：`glass_water.frag` + `RepaintBoundary` 抓图 `toImage` + `_HoleClipper` 挖洞，`_captureSig` 去重、最多重试 8 次。
- **高级材质关闭时**（`GlassQuality.advanced == false`，默认）：选择器退化成半透明胶囊，不挖洞、不跑水膜、不挂 `GlassGlow`；`GlassQuality.revision` 变化时重建。
- `shell.dart` 的 Dock 左右边距 12 → 16（v1.23.29 口径），仍居中且受 `Layout.dockMaxWidth` 限制。

### 顶部渐进模糊：固定 sigma 10dp + 竖向 alpha 渐隐

口径回到 v1.23.29：`frostRadius = 10`、`frostSupport = 34`、带高 = 状态栏 + 标题栏 + 34dp、`bottomInset = padding.bottom + 72`；`PageChrome` 回到无状态的 `StatelessWidget`，不再订阅滚动进度。

这一版 Impeller 的两个硬约束（实测得出，别再踩）：

1. `ImageFilter.compose(outer: shader, inner: ImageFilter.blur)` 在 GL/GLES 上整条带**画不出来**（内容照旧清晰，日志无链接错误）。
2. 反过来 `compose(outer: blur, inner: shader)` 只剩 alpha 渐隐、**内容一点不糊**。

所以模糊只能在 shader 里自己做：`glass_progressive_blur.frag` 改成**两趟可分离高斯**（每趟单向 28 对、跨步 2px、按实际权重归一），Dart 侧 `compose(outer: 纵向, inner: 横向)`。纵向那趟再乘 `fade = 1 - smoothstep(0,1, clamp((y/带高 − 0.42)/0.58))`，与 v1.23.29 的 0.42 → 1.0 完全同构。

坐标空间（从 APK 里取回的 v1.23.29 shader 也印证了这一点）：`ImageFilter.shader` 用在 `BackdropFilter` 上时，**`uSize` 是整块 backdrop 的物理尺寸（≈整屏）**，不是带高；`FlutterFragCoord()` 在这一版 Impeller 上**已经是左上角原点**，不要再翻 y —— 翻了会让 `y/带高` 饱和到 4 以上、`fade` 恒 0、整条带消失。带高由 Dart 侧 `setFloat(4, height × dpr)` 单独传。

缓存键 = `(shader 就绪 ? 1e9 : 0) + sigma × 1000 + height`：**必须带就绪位**，否则首帧兜底的引擎高斯会被永久复用，着色器永远上不了场。`!ready` 时退回 `ImageFilter.blur(sigma: sigma)`，不至于裸奔。

### 单测

- `test/frost_band_test.dart`：带高 = 状态栏 + 标题 + 34、`sigma = 10`、滚动后尺寸不变（不再校验 alpha 进度）。
- `test/ios_dock_test.dart`：62 / 54 / 4、`DockGlass.growPx`、选择器按 `Transform.translate` 校验、`GlassSurface` 由 2 个改 1 个。
- `test/dock_tablet_test.dart`：`left: 16`、宽 `390 − 32`、高 62、手机格宽 87.5。
- 全量 `flutter test --no-pub`：820 passed / 1 skipped。

## 2.23 v1.23.53 水滴改成真折射整张背景（+ 浅色内阴影改白）

两条要求：① 浅色模式下贴内侧那道全黑内阴影改成白的；② 水滴里必须同时看到**图标、Dock 玻璃本体、底下页面内容**一起被折射，而且从水滴里看 Dock 本体要显得小一圈。

### 内阴影改白

`_SelectorChromePainter` 第 ③ 步的内阴影颜色由 `Colors.black` 改为 `(dark ? Colors.black : Colors.white)`，其余（alpha = `press`、虚化 `8 × press × 0.55`）不动。

### 水滴：抓图 → `BackdropFilter` 直接折射背景

抓图方案（`RepaintBoundary.toImage` + `glass_water.frag` + `_HoleClipper` 挖洞）有个结构性死结：**采样源只有图标层**，Dock 玻璃本体和页面内容根本不在那张图里，所以无论怎么调 `uDepth`/`uAmount` 都做不出「dock 也被折射」。逐像素对拍也证实了这点：按住时图标包围盒恒为 65×103，与静息一致。

因此换成引擎每帧注入的 backdrop：

- 新增 `shaders/glass_drop.frag`，`BackdropFilter(filter: ImageFilter.shader(drop))` 采样**已经合成好的那一帧**（页面内容 + Dock 玻璃 + 图标本来就是同一张画），水滴里三者必然一起折。
- uniform：`uSize(0,1) / uOrigin(2,3) / uLens(4,5) / uRadius(6) / uBand(7) / uAmount(8) / uDepth(9) / uChromatic(10)`；形状、边带、色散算法与 `glass_water.frag` 同构（`sdRoundedRect` / `circleMap` / 7 通道色散）。
- `uOrigin` = Dock 左上角的屏幕坐标（逻辑）× dpr，`uLens` = 缩放后的水滴矩形，都在 `_selectorLayer` 里按帧写。
- **边带位移取反**：`amountFor()` 原本是给抓图版定的「向内找采样点（水膜外扩）」，折射整张 backdrop 后必须向外采样，Dock 的上下边缘才会被吸进来、在水滴里显得小一圈；中心仍按 `uDepth = 0.167` 放大 1.2×。
- 静息（`press ≤ 0.02`）不折射，`uBand/uAmount/uDepth/uChromatic` 全 0，省一次离屏。
- 关闭「高级材质」/ shader 未就绪 / `ImageFilter.isShaderFilterSupported == false` 时，退回 v1.23.27 口径的半透明胶囊。

两个坑（都在本轮踩实）：

1. **`uOrigin` 取位置不能用 `LayoutBuilder` 的 `context.findRenderObject()`**：它 `localToGlobal` 恒为 `(0,0)`，rect 会算到屏幕左上角，整块水滴透明（表现为「按压毫无变化」）。也**不能**只在 `LayoutBuilder` 里查一次 —— 它的 builder 只在约束变化时跑，那时 `GlobalKey` 还没挂上。正确做法是给 Dock 根挂 `GlobalKey`，在 `_selectorLayer` 那一帧里查。
2. 逐像素探针确认：`FlutterFragCoord()` 是**屏幕物理像素**、`uSize` 是**整屏**（≈1080×2340），与顶部模糊带一致。

### 单测

- `flutter analyze --no-pub lib`：0 error（156 条既有 info/warning）。
- 全量 `flutter test --no-pub`：819 passed / 1 skipped；唯一红的是 `test/glass_shader_test.dart` 的「内部放大（uDepth）」用例 —— 本身边界抖动（偶发 0/1 交替），单跑该文件 4/4 通过，与本轮改动无关。

## 2.24 v1.23.54 听书面板拉手能拖了

现象：听书面板顶端那根「拉条」（`IosGrabber`，44×4.5dp 纯视觉胶囊）往下拉毫无反应，面板纹丝不动。

根因不在抓手，而在面板根本没挂拖拽逻辑：`reader_page.dart` 的 `_openListenSheet` 调 `showSheet` 时传了 `draggable: false`，而 `showIosSheet` 里 `!widget.enabled` 直接 `return widget.child` —— 于是整张 sheet 没有 `GestureDetector`，那根 30dp 的抓手只是块画上去的灰条。全项目只有听书这一处传了 `false`，其它面板不受影响。

修法：该处改 `draggable: true`（附注释说明），面板重新由 `_SheetDrag` 整张接管下拉 —— `onVerticalDragUpdate` 累加上限 220、跟手 `Transform.translate(offset: (0, dy × 0.4))`、松手 `dy > 60 || (dy > 18 && v > 600)` 关闭。

分工不变，避免误触：向上拖交给面板内的 `SingleChildScrollView`（`_SheetDrag` 只跟向下）；列表区域即使往下拖也仍由滚动视图吃掉手势（实测面板中部 1400→1900 下拉不关闭），**只有抓手段才是关闭入口**，符合 iOS sheet 习惯。

验收（模拟器 x64 debug）：从抓手 `(540,1120)` 下拉到 `(540,1650)`、2.5s，过程帧可见面板整体下移跟手，松手后面板关闭；面板中部同向拖拽不关闭；`更多设置` 展开后列表上滑正常、面板不误关。

## 2.25 v1.23.55 水滴折射加强

问题：换成 `BackdropFilter` 折射整张背景后，观感比 v1.23.51/1.23.52 的抓图版弱 —— 采样源从「只有图标的一张图」变成「整帧」以后，同一套位移量摊到整帧上，边缘弯折被稀释了。

四个都按倍数提（都乘 `pressProgress`，静息仍为 0）：

| 参数 | v1.23.53/54 | v1.23.55 | 作用 |
| --- | --- | --- | --- |
| `bandFor` | 10dp | **16dp** | 折射边带更宽，Dock 上下边和正文都进得来 |
| `amountFor` | -14dp | **-28dp** | 边缘位移翻倍（折射 backdrop 时取正 = 向外采样），Dock 本体被吸得更小 |
| `depthFor` | 0.167 | **0.22** | 水滴内部放大 1.20× → **1.28×** |
| `chromaticFor` | `p` | **`1.4p`**（上限 1） | 色散更明显，边缘彩虹更厚 |

只有 `DockLensPainter` 这几个常量变了，`glass_drop.frag` 的算法与 uniform 一个没动（`bandFor/amountFor/depthFor/chromaticFor` 直接映射到 `uBand(7)/uAmount(8)/uDepth(9)/uChromatic(10)`），所以老参数随时可以调回去。

验收（模拟器 x64 debug，按住抓帧）：书架按 `书架` 格，水滴内图标明显放大、水滴边缘把 Dock 上沿和页面内容一起吸进来；`我的` 页按住时列表行被拉进边带；`找书/推荐` 相邻图标不受影响、无重影。

## 2.26 v1.23.56 点选切换走「按压态水膜」

问题：点 Dock 换页签时，只看到胶囊从一格平移过去，完全没有按住时才有的水膜（折射 / 色散 / 16dp 外扩）—— 用户原话「不是简单的左右移动」。

根因在 `glass_motion.dart` 的 `DampedDrag.animateToValue`：旧实现 `press()` 之后立刻 `_finishReleaseDelayed()`，下一帧就把 press 弹簧拉回 0。`pressProgress` 只存在一帧，而水膜是 `drawsAt(press)` 才画的，所以点击路径永远看不到水膜。拖动切换之所以有效果，是因为 `updateValue` 期间 press 恒为 1。

改法：

| 点 | 内容 |
| --- | --- |
| `animateToValue` | 不再立刻回弹，改调 `_releaseWhenSettled()`：监听 `_value`，`isAnimating == false` 才 `_releaseNow()` |
| 兜底 | 叠一个 360ms 硬上限 `Timer`。弹簧 tolerance 在低帧率下可能迟迟不收敛，没有它 Dock 会一直肿着 |
| 生命周期 | `dispose()` 里 `_settleTimer?.cancel()`；`_settleListening` 防重复挂监听 |
| 切换弹簧 | `_spring(1, 1000)` → `_spring(1, 260)`，行程约 260ms，比原来「一帧到位」有液态感 |

另外把静息态的 `BackdropFilter` 整条去掉（`_selectorLayer` 里 `refractive` 为 false 时直接返回胶囊本体，不再「uniform 填 0 硬跑一遍滤镜」）：静息没有折射可看，滤镜留着只会在切换页签后于 Dock 上残留一格模糊团，去掉后零残影、也省一次离屏。

单测 `test/dock_travel_test.dart`（新增 2 项，16ms 步进 pump）：移动途中 `pressProgress > 0.5` 且 `value` 未到位；到位后 `pressProgress < 0.2`；点当前项立刻回弹、不移动。

验收（模拟器 x64 debug，为抓途中帧把弹簧临时放慢到 `_spring(1, 40)` 拍完再改回 260）：从「书架」点「找书」，途中帧可见奶白半透明水膜整个压在「推荐 / 找书」之间一起移动，页签图标透过水膜可见；到位后水膜收缩成正常选中胶囊，无残影。`.health/v156-switch-drop.png` 是途中帧，`.health/v156-switch-settled.png` 是到位帧。

## 2.27 v1.23.57 去掉水滴边缘彩色 / 书架掉帧 / 书源搜索

### ① 水滴边缘不再有彩色（用户：边缘变成彩色是错的）

v1.23.56 之前 `glass_drop.frag` 里叠了两层上色：7 通道色散（`spread`，按局部亮度梯度把 R/G/B 各自错开）+ 贴边彩虹环（`rimTint` 沿圆周铺色相）。白色 Dock 上它们表现为图标和玻璃边缘一圈彩边。

整段删除：`uChromatic` uniform 一并删掉（着色器只剩 0..9 十个 float），`glass_dock.dart` 里 `setFloat(10, chromaticFor(p))` 跟着去掉。现在是**单次采样**：`fragColor = tap(smpl)`，颜色只跟着被折射的像素走，折射（内部放大 1.28× + 边带把 Dock 边吸进来）原样保留。顺带每像素少 4 次邻域采样 + 6 次色散采样。

### ② 书架滑动掉帧：顶部渐进模糊带 112 次取样/像素

`glass_progressive_blur.frag` 原来是单向 28 对 × 跨步 2px，两趟 = **每像素 112 次纹理取样**。这条带是整幅宽 × 约 150dp 高，滚动时每帧都要重跑：1080×420 像素 × 112 ≈ 5000 万次/帧，手机上就是「书架只有一本书、往下滑照样一顿」。

改成 14 对 × 跨步 4px：覆盖半径还是 ±56px（sigma≈27.5px 的 2σ），取样 112 → **56**。肉眼看不出台阶（跨步只有 0.15σ）。

另外 `glass_surface.dart` 加了一条早退：折射高度 0、无内部放大、饱和度为 1 时，那趟 lens 着色器就是「原样采样」，直接不建 —— Dock 容器和只有 `GlassBlur` 的弹层都受益，整条玻璃少跑一趟全幅纹理读。

### ③ 书源页加搜索

「我的 → 书源管理」右上角放大镜：点开变成搜索框（自动聚焦），可搜**名字 / 域名 / 当前镜像 / 分组名 / 备注**，标题下实时显示「「xx」匹配 N 个书源」，✕ 一键清空关闭。顺手修了镜像源那一行域名被 Material 默认 16-20 号黑字撑大的问题（`DropdownButton` 补 `style`，跟行内 11.5 号灰字一致）。

验收（模拟器 x64 debug）：按住 `找书` 格，水滴只放大不染色，图标/文字干净无彩边（`.health/v157-drop-nocolor.png`）；书源页输入 `qq` → 「匹配 2 个书源」QQ阅读(go) + 腾讯动漫（`.health/v157-source-search.png`）。

## 2.28 v1.23.58 仿真翻页串页 / 字数筛选 / 封面解码节流 / 「从本页听」去玻璃

### ① 仿真卷曲：下一页的字透到上一页上（用户：翻页过程中上一页里显示下一页内容）

根因不是裁剪，是**页面没有底色**。`reader_page.dart` 的 `_pageCard` 只在 `mode == 2`（左右覆盖）时套 `ColoredBox(theme.bg)`，仿真卷曲（`mode == 4`）直接返回 `body` —— 也就是当前页除了文字全是透明的。卷曲模式的两页是**叠着**的（目标页在下、当前页在上），于是下一页的字从当前页的所有空白处透上来，看着就是「下一页浮在上一页之上」。

修法：`mode == 4` 同样套 `ColoredBox(theme.bg)`（`SizedBox.expand` 撑满），每页自带不透明纸底。另一处：`_CurlPainter` 画的纸背渐变原来是 `alpha 0.96 / 0.88`，折痕那条带子里仍会透出下一页的字，改成**完全不透明**——纸背是纸，不是玻璃。

验收（模拟器 x64 debug，`pageMode = 4`）：慢速拖动中途抓帧，折痕右侧的下一页文字像素 R=25~27（与当前页同为满黑），当前页区域内无任何下一页字形残留（`C:\Temp\v158_curl_mid.png`）；把 `_kSkipPainter` 临时置 true 做过 A/B，确认串页来自页面底色而不是 painter。

### ② 字数筛选不生效（用户：字数筛选能统计已下载章节，或从书源拉）

两个原因：

1. `shelfWordWan` 只认带「字」的字符串。书源原样给的 `150724`（纯字符数）被判成「不知道字数」，于是任何字数档位都筛不出这本书。现在 `150724` / `150724字` / `15.07万字` / `15万` 四种都收，`话 / 集 / 卷 / 章` 仍然直接判 null（漫画按话算，不能当字数）。
2. 书源压根没写字数规则时没有兜底。新增 `AppState.downloadedWordWan()`：扫 `files/chapters/<bookKey>_*.txt` 的字节数 ÷ 3 估中文字数；`ensureWordCounts()` 在书架首帧后异步补齐并 notify，`ShelfFilter.hit(..., fallbackWan:)` 两处都取不到才判「不知道」。下载 / 清缓存会 `forgetWordCount()` 让它重算。

验收：书架那本 `wordCount = 150724` 的书 —— 选「20万以下」→ 确定(1)本，选「200万以上」→ 确定(0)本。

### ③ 书架下滑卡：封面解码一帧挤 6 张

模糊带不是唯一原因。滑到新一屏时 6 个 `Image.memory` 会在同一帧里一起建 codec、一起上传纹理。新增 `CoverDecodeGate`（`lib/ui/widgets.dart`）：同时「开始解」的封面最多 2 张，首帧出来就把名额让给排队中的下一张，其余继续显示占位字（布局不跳）。名额归还点覆盖首帧 / 失败 / 换 url / dispose 四条路径，不会漏光。顺带 `filterQuality` 由默认 medium 降到 low（封面小块图看不出差别，滚动采样成本低一半）。

### ④ 「原进度 / 从本页听」去掉玻璃

阅读页底部那颗胶囊原来是 `IosGlass(strong: true)`，正文上面浮一层模糊玻璃。改成和书架分类胶囊同一套语言：`AppColors.surface` 实色 + `StadiumBorder` 0.5 细边 + `Ios27Shadow.forSurface`，两段之间一条 0.5 分隔线，图标 16、文字 13/w500、`AppColors.inkSoft`。

## 2.29 v1.23.59 AI 助手挪到最下 / 键盘挡输入框 / 平板双窗格设置页

### ① 「我的」页把 AI 助手整组挪到最下面

实验性功能不该占第一屏。`settings_page.dart` 的 `build()` 里原来把 `_group('AI 助手（实验性）')` 放在 `children` 最前，现在整块挪到「关于」之后，成为列表最后一段。同时把 9 个 `_group(...)` 抽成 `SettingsSection(title, icon, children)` 列表（`_sections()`），手机端仍是 `ListView` 逐段铺（顺序：书源 / 轻小说文库 / 漫画 / 文献 / 本地 / 朗读 / 外观 / 关于 / AI 助手），平板端同一份数据直接喂给双窗格 —— 一套数据两种排布，不会出现两端条目不一致。

### ② AI 写作的输入框被键盘挡住

`AiWorkbenchPage` 是 `MaterialPageRoute` 压上来的独立页，本身只返回 `PageChrome`、**没有 Scaffold**，所以 `resizeToAvoidBottomInset` 那套系统避让根本不存在；`_composer()` 的底部内边距只有 `PageChrome.bottomInsetOf(context) + 8`（= 状态栏 + 72dp Dock 位），键盘一弹就把整条输入框盖住。

修法：底部内边距改成吃键盘高度 ——

```dart
final kb = MediaQuery.viewInsetsOf(context).bottom;
final bottom = kb > 0 ? kb + 8 : PageChrome.bottomInsetOf(context) + 8;
```

键盘在的时候 Dock 本来就看不见，那 72dp 不再额外让；同时在 `kb > 0` 时 post-frame 跑一次 `_scrollToEnd()`，把最后一条消息顶到可见位置。

验收（模拟器 1080×2340，`show_ime_with_hard_keyboard=1`）：点输入框，键盘弹出后输入条整体坐在键盘上沿之上，光标可见、发送钮完整，空态提示同步上移（`C:\Temp\a2.png`）。

### ③ 平板端：设置页改成「左分类 + 右详情」双窗格

用户给的是 Android 原生方案（`SlidingPaneLayout` / Compose `ListDetailPaneScaffold`），本项目是 Flutter，做等价实现，落在 `settings_page.dart` 新增的 `SettingsTwoPane`：

- 触发条件：`Layout.isTabletLandscape(context)` —— 短边 ≥600（对上「双窗格最小宽度 600dp」）且宽 > 高。**只认平板横屏**：平板竖屏（800×1280 这类）扣掉左栏右栏只剩 550 左右，反而更难读；手机（含手机横屏 844×390）一律走单列。
- 左窗格：分类列表，Material 3 `NavigationDrawerItem` 观感 —— 选中项 `AppColors.accentSoft` 药丸 + accent 文字/图标，未选中透明 + `inkSoft`。v1.23.60 按用户「选项大一点、字大一点」调成行高 58 / 字号 16 / 图标 22 / 间距 10、圆角 `Ios27Radii.lg`，栏宽 272；列表底部钉一行 `耄耋阅读 vX` 压住空白（9 项撑不满一屏，底下会像没加载完）。
- 右窗格：只画选中分组的 `IosGroup`，标题行左边常驻一个 `format_list_bulleted` 开关（Material 3 就在这个位置），点它收起/展开左窗格；右窗格内容限宽 720dp 居中，别让「标题 → 值」横跨 1600px。
- 分隔条：10dp 热区 + 0.5dp 竖线，`onHorizontalDragUpdate` 把左窗格宽度实时钳在 0~280dp（默认 272dp）；松手按半程吸附（≥136dp 展开、否则收起），双击也可切换。收起后左边缘留 16dp 手势区，横向拖能再拉出来。
- 选中状态只有 `_index` 一份，点分类即时换右窗格；`PageChrome` 顶部大标题「我的」保留，此时 `contentMaxWidth` 传 null 让两栏自己分配宽度。

验收（模拟器 `wm size 1600x2560` + `wm density 240` ≈ 1067dp 宽）：默认展开 272dp 左栏 + 右栏「书源」四项；点「朗读」→ 高亮跟过去、右栏换成朗读 5 项（`C:\Temp\t11.png`）；拖分隔条到左边 → 收起，右栏占满、标题左侧出现开关（`C:\Temp\t13.png`）；点开关 → 重新展开（`C:\Temp\t12.png`）。恢复 `wm size/density reset` 后手机端仍是单列长列表（`C:\Temp\p1.png`）。

## 2.30 v1.23.60 双窗格只在平板横屏 / 左栏加粗 / 项目交接文档

### ① 触发条件收紧为「平板横屏」

v1.23.59 用的是 `width >= 600dp`，结果平板竖屏（比如 800×1280）也被切成双栏：扣掉 272dp 左栏，右栏只剩 528，一行「标题 + 值」直接换行，比原来的单列更难读。改成 `Layout.isTabletLandscape(context)` —— 短边 ≥600 且 宽 > 高：

- 平板横屏（1180×820、1600×2560 转 90°）→ 双窗格；
- 平板竖屏 → 单列长列表（和手机一致）；
- 手机（360×780，含手机横屏 844×390 短边 390）→ 单列。

判据放进了 `lib/core/layout.dart` 的 `isTabletLandscape`，页面里不写硬编码（这个文件的注释本来就规定页面不许自己比宽度）。

### ② 左栏选项加大 + 底部不再空

用户原话「选项大一点，字大一点，下面太空了」。左栏从行高 44 / 字 13.5 / 图标 18 调到**行高 58 / 字 16 / 图标 22 / 间距 10**，强调色保持不变（选中 `accentSoft` 药丸 + accent 字），栏宽 248 → 272（「AI 助手（实验性）」不被截断）。右栏的二级页面布局**未动**（用户明确：只是左栏选项，不是二级页面的布局）。

空白问题：9 个分类撑不满一屏，底下 300 多 dp 空白看着像没加载完。左栏改成 `Column[Expanded(ListView), 底部版本行]`，底部钉一条 0.5dp 分隔线 + `耄耋阅读 vX`（`kAppVersion`），既压住空白又顺手给个版本锚点。

验收（模拟器 `wm size 1600x2560` + `density 240`，横屏）：左栏 9 项行高 58、16 号字，底部版本行落在屏幕下沿；平板竖屏为单列分组列表（`C:\Temp\v160p.png`、`C:\Temp\v160l.png`）。

### ③ 项目交接文档

新增 `D:\NovelApp\项目交接-AI接手说明.md`：环境与构建命令、代码地图、编码约定、存储路径、发布 SOP、模拟器调试手法、已知坑清单、平板适配现状、用户口径、当前待办。换 AI 接手先读它，再读本说明的 §2.28~§2.30。

## 2.31 v1.23.61 Dock 改成 demo 的四页签（书架 / 探索 / 搜索 / 设置）+ demo 图标

用户原话「这个 demo 只有 3 个选项，你更换他们的顺序，书架 探索 搜索 设置，加一个搜索」「dock 图标用 demo 的图标，不用你接手这个项目的图标」。demo 指的是 `LiquidDockDemo`（Wenku8Reader 的液态玻璃底栏复刻），它的三页签是「探索 / 书架 / 设置」、图标是 Material 的 `book / explore / settings`（选中 filled、未选中 outlined）；项目里则是「书架 / 推荐 / 找书 / 我的」+ Cupertino 细线 `IosIcons`。本轮只换 dock 的配置与图标，**液态玻璃渲染实现（折射 / 水膜 / 阻尼拖拽）一行没动**。

### ① 四页签顺序与页面映射不变

`lib/ui/shell.dart` 的 `GlassDock.items` 换成 书架 / 探索 / 搜索 / 设置。内容区 `_GlasmioTabStack` 仍是 `ShelfPage / RecommendPage / SearchPage / SettingsPage`，所以只是把「推荐 / 找书 / 我的」三个页签的**名字**对齐 demo 的「探索 / 搜索 / 设置」，索引与页面不动：`switchToTab?.call(2)` 依旧指向 `SearchPage`（搜索页），没有越界风险。

### ② 图标改用 Material Icons，支持 filled / outlined 双份

`GlassDockItem` 新增可选 `selectedIcon`：选中时用实心、未选中用线框，与 demo 的 `TabDest(selectedIcon, unselectedIcon)` 一一对应；不传则退回原 `icon`，旧调用方（含 `dock_tablet_test.dart`、`ios_dock_test.dart`）零改动。四组图标：

| 页签 | 未选中 | 选中 |
| --- | --- | --- |
| 书架 | `Icons.book_outlined` | `Icons.book` |
| 探索 | `Icons.explore_outlined` | `Icons.explore` |
| 搜索 | `Icons.search_outlined` | `Icons.search` |
| 设置 | `Icons.settings_outlined` | `Icons.settings` |

`shell.dart` 随之删掉 `import 'ios27/icons.dart'`。图标色仍是选中蓝（`_accentLight/#0088FF`、`_accentDark/#0091FF`），与 demo 一致；28dp 尺寸沿用项目 Dock 规格，没改成 demo 的 24dp。

### ③ 验收

`flutter analyze --no-pub lib` 0 error；`flutter test --no-pub test/dock_tablet_test.dart test/ios_dock_test.dart test/dock_travel_test.dart` 18 passed；debug x64 装 API 30 模拟器截图 `C:\Temp\dock_4tab.png`，底部四格依次显示「书架（实心蓝）/ 探索 / 搜索 / 设置」，选中格水膜与透明胶囊正常。

## 2.32 v1.23.62 Dock 全量重写：照 demo 的六层玻璃链，删掉抓图挖洞近似版

用户口径「不要接手文档那一套，纯纯用你成功复刻的那个 demo，所有效果都要」。v1.23.61 只是把页签和图标换成 demo 的，渲染实现仍是项目老版（62dp、容器只 blur8、抓图挖洞、省电降级、色散删掉）；本轮把 `glass_dock.dart` 整个重写，逐层对齐 demo 的 `MiuixLiquidBottomBar.kt`（复刻指南 §5 参数表 / §6 渲染层级）。**项目是 Flutter、demo 是 Compose，Kotlin 源码塞不进来，所以用 Flutter 等价实现同一条效果链**，不是复制文件。

### ① 尺寸回到 demo 的 64/56

`DockGlass.barHeight 62→64`、`innerHeight 54→56`，`pad=4`、`growPx=16` 不变。两个 dock 测试里钉死的 62/54 同步改成 64/56。

### ② 外胶囊：补上 vibrancy + blur4 + lens24 + 投影 + 45° 倾角高光

老版容器只挂 `GlassBlur(8)`、无折射、无投影。现在 `_containerLayer` 用 `GlassSurface(live:true, forceAdvanced:true, forceHighlight:true)`，`effects=[GlassVibrancy(1.5), GlassBlur(4)]`、`refractionHeight=24 / refractionAmount=24`、surface `40%`、`GlassHighlight(angle=-45, alpha=0.75, backFill=0.4)`、`shadowColor=Black(dark?0.2:0.1) blur=10`。`forceAdvanced/forceHighlight` 让 Dock 不受全局「高级材质」省电档影响——demo 里 Dock 永远走完整材质。

### ③ 滑块：删抓图挖洞，改真实 backdrop 折射 + 7 通道色散

老版有两套并存的水膜：抓图版（`DockLensPainter` + `_HoleClipper` 挖洞，解决透明底抓图重影）和真实 backdrop 版（`glass_drop.frag`）。本轮**整段删掉抓图链路**（`_capture`/`_icons`/`_water`/`_HoleClipper`/`_scheduleCapture` 等），滑块只用 `BackdropFilter(imageFilter: shader(glass_drop))`——引擎每帧注入「页面 + 图标 + 玻璃本体」已合成的真实像素，一滴水该折射什么就有什么，不需要挖洞。

`shaders/glass_drop.frag` 的 `uChromatic` 加回来（此前用户要求去边缘彩色而删掉），按 demo 的 `chromaticAberration=0.5f` 用 7 通道色散，只在边带位移处展开、中心无色散，不会有整块彩边。滑块参数全部按 demo 表：`band=10dp*press`、`amount=14dp*press`、`depth=0.22*press`、`chromatic=0.5`；表面色 `fill()` 静息 10% → 按住 3%；内阴影 `8dp*press Black0.15`；90° 双峰高光 `alpha=press`。

### ④ 第二层透明强调色 Tab + 触点高光 + 跟手弹簧

- 新增 `dock-accent-layer`：`Opacity(0)` 的强调色图标层，按下放大 1.2×，作为滑块第二模糊源（demo 的 `alpha(0f)` 层 + `CombinedBackdrop`）。
- 可见图标层按下整层放大 1.2×（demo `LocalFloatingBottomBarTabScale`）；选中 filled + accent、未选中 outlined + normal 0.88。
- 触点高光 `GlassGlow`：1.5× 短边半径、smoothstep 圆形光斑 + 整块 plus 提亮，跟随手指。
- `DampedDrag` 的弹簧组（位移 1/1000、按压 1/1000、scaleX 0.6/250、scaleY 0.7/250、吸附 0.5/300）本就与 demo 一致，未改；橡皮筋 `4dp*sign*EaseOut`、速度形变 `scaleX/=1-v*0.75`、`scaleY*=1-v*0.25` 保留。

### ⑤ 降级与已知差异

- 无 sensors 依赖：demo 的 `rememberTiltBrightHighlight` 跟重力转方向，这里用 demo 无传感器分支的固定光向（外胶囊 -45°、滑块 90°）。
- 着色器未就绪 / 引擎不支持 shader filter 时退化为半透明胶囊 + 描边，不崩。
- 验收：analyze 0 error；`ios_dock_test` + `dock_tablet_test` 16 passed；debug x64 装 API30 模拟器截图 `C:\Temp\dock_new2.png`（静息四格）与 `C:\Temp\dock_press.png`（按住滑块膨胀、图标放大 1.2×、胶囊变宽），无 FATAL。因页面底色近纯白，折射/色散在截图里不明显——demo 同样要彩色背景才看得出。

## 2.33 v1.23.63 Dock 光学换回 v1.23.26：实时 backdrop 修掉「水滴看不见底下内容」

用户口径「dock 栏用 1.23.26 的代码，折射/散射/高光/模糊用 1.23.26 的；只有形状、排版、图标、大小是你刚做的；那个版本水滴里看不到底下内容被折射，试着改进」。本轮不是调参，是把 `glass_dock.dart` 再次整文件重写：**保留当前版的 64/56 几何、grow16、四页签 filled/outlined 图标、按下图标 1.2× 和 shell 里的位置；渲染口径全部换回 v1.23.26，并把采样源从抓图改成实时 backdrop**。

### ① v1.23.26 的渲染口径（逐项回退）

- 外胶囊：`GlassSurface` 只挂 `GlassBlur(8)` + 40% 表面色 + 45° 1dp `plus` 轮廓光 + `GlassGlow` 手指高光（放在容器内、随胶囊裁剪）。删掉 v1.23.62 的 vibrancy1.5 / lens24 / 90° 双峰倾角高光 / 10dp 投影 / 透明强调色层。
- 水滴：`DockLensPainter` 恢复 v1.23.26 的公开静态参数——`band=10p`、`|amount|=14p`、`depth=0.167p`（1.2×）、`chromatic=p`（7 通道，不是 0.5）；玻璃本体恢复 6dp 投影、10%→3% 表面色、黑内阴影、45° 1dp plus 轮廓光。删掉 90° shader 高光。
- 图标/排版/尺寸不动：`DockGlass 64/56/4/grow16`、`GlassDockItem.selectedIcon`、按下 `tabScale=1+0.2p`、`switchToTab` 映射全部沿用 1.23.62。

### ② 改进：水滴里能看见底下页面被折射

v1.23.26 的水滴采样源是 `RepaintBoundary.toImage()` 抓出的**图标层**，图里没有页面和 Dock 玻璃，所以折不出底下内容。本轮把采样源换成 `BackdropFilter + ImageFilter.shader(glass_drop)` 每帧注入的真实画面：页面 + Dock 玻璃 + 图标已合成的那一帧。唯一相对 v1.23.26 的偏移是**位移取反**（`-14p` → `+14p`）：抓图版向内找采样点，实时 backdrop 必须向外采样才能把水滴外的页面/胶囊边缘拽进来。其余光学参数与 7 通道散射算法原样保留。

因采样源不透明且盖住原地图标，v1.23.26 的 `_HoleClipper` 挖洞链路不再需要，未恢复。

### ③ 验收

- `flutter analyze --no-pub lib`：0 error。
- `flutter test --no-pub test/ios_dock_test.dart test/dock_tablet_test.dart`：17 passed（新增 1 条钉死 10/14/0.167/色散=p/位移向外）。
- debug x64 装 API 30 模拟器：探索页彩色漫画封面贴近 Dock，`C:\Temp\dock_explore3.png` 静息态、`C:\Temp\dock_press_v12326.png` 按住态。按住帧里水滴明显放大、整条胶囊变宽，**水滴内能看到底下彩色封面被放大/弯折**，没有多一层图标，无 FATAL。

## 2.34 v1.23.64 浅色按住态水滴表面色：3% 黑 → 3% 白

用户口径「浅色按住黑 3% 变成白 3%」。只动 `DockGlass.fill` 一处：静息仍是浅色 10% 黑 / 深色 10% 白不动，按住终点按主题分叉——深色压到 `黑 3%`（变实），浅色提亮到 `白 3%`（变透亮）。

原因是浅色页面底色本来就亮，按住再叠 3% 黑会让水滴发灰，与同一层 45° 白色轮廓光方向相反；改成提白后，表面色、轮廓光、手指高光三者同向叠加，按住态看起来是「玻璃变厚变亮」而不是「盖了一层灰」。

改动点：

- `DockGlass.fill`：`pressed = dark ? 黑3% : 白3%`，再 `Color.lerp(base, pressed, p)`。
- 测试 `ios_dock_test`「滑块表面色」同步：浅色按住 `r=1`、深色按住 `r=0`，alpha 仍 0.03。
- 内阴影与外投影仍为深浅色共用一套（黑 `press` / 黑 `0.18p`），本轮未拆。

验收：`flutter analyze lib` 0 error；`ios_dock_test + dock_tablet_test` 17 passed。

## 2.35 v1.23.65 折射回归 1.23.26 原值 + 虹边改成整圈 + 高光挪到水滴之上

用户口径「折射效果用 1.23.26 的数值，类似于（参考图）这种效果」。参考图是深色 dock 上的一颗大水泡：水滴明显溢出胶囊上下、图标在水滴里放大、**整圈边缘都有一道彩虹**、水滴底部能看到胶囊下缘被卷进去的暗弧。

### ① 位移回到 1.23.26 的 `-14p`（向内）

`DockLensPainter.amountFor` 从 `+14p` 改回 `-14p`。之前为了「让水滴外的内容被拽进来」取过反，但参考图里水滴底部那条暗弧正是 **Dock 下缘被向内采样卷进水滴**，说明向内才是对的；向外采样反而会把水滴外的页面抹进来、边缘发糊。采样源仍是实时 backdrop（`BackdropFilter`），所以向内采样照样能看到底下内容，只是方向与 1.23.26 一致。

### ② 彩虹从「只有四个 45° 角」改成「整圈边缘」

`glass_drop.frag` 的色散强度原来是 `uChromatic * (c.x*c.y)/(hsz.x*hsz.y)`（照搬 `glass_water.frag`）。这个公式沿水平/垂直中线**恒为 0**，水滴的正上、正下、正左、正右四条边永远不出彩虹，只有四个斜角有——和参考图「整圈一道虹边」差得远。

改成跟折射边带同源：

```glsl
float band = clamp(1.0 - (-sd) / uBand, 0.0, 1.0);   // 0 中心 → 1 贴边
float rainbow = uChromatic * band * 0.55;            // 贴边最强、向内线性归零
vec2 dispersed = uAmount * rainbow * gdir;           // 沿 SDF 梯度（边缘法线）铺开
```

7 次采样的通道权重（红 `1/3.5+1/3.5+1/7`、绿 `1/7+1/3.5+1/3.5`、蓝 `1/3+1/3+1/7`）与 `glass_water.frag` 完全一致，只换了强度分布。`0.55` 是虹边宽度系数（`|uAmount| × 0.55 ≈ 7.7dp`）。

### ③ 手指高光从容器里挪到水滴之上

水滴是 `BackdropFilter`，会采到它下方所有已绘制的内容。`GlassGlow` 原来画在容器层（水滴下方），按压瞬间那团 `白 8% + 径向 15%` 会被水滴放大成一块灰白亮斑（截图里像污渍）。现在 `GlassGlow` 单独成层、插在水滴与手势层之间（仍按 `barHeight/2` 裁圆），不再被采样。

### ④ 验收

- `flutter analyze --no-pub lib`：0 error；`ios_dock_test + dock_tablet_test`：17 passed（"光学参数"那条同步改成 `amountFor(1) == -14`、标题改为"位移向内"）。
- debug x64 装 API 30 模拟器，系统切深色（`cmd uimode night yes`），按住拖动抓帧：`C:\Temp\p67.png`（原图）→ `C:\Temp\p67_zoom.png`（4× 放大）。可见水滴溢出胶囊上下、图标放大、"书架"二字被边缘弯折拉出重影、上缘与左下缘有绿/紫虹边；灰白亮斑消失。

## 2.36 v1.23.66 Dock 整份回到 v1.23.26，只改图标与水滴采样源（+ 果冻加大 1/3）

用户口径：「直接缓存 1.23.26 的 dock 栏吧，只换图标和做水滴看到下面内容的折射」，随后追加「水滴的果冻效果加大 1/3」。

这一版不再做「1.23.26 光学 + 当前形状」的混搭，而是**以 `.design-backup/20261126-224058/glass_dock.dart` 整份为基准**：

- 几何 64/56/4、grow 16、全圆角；
- `DampedDrag`（`pressedScale` 除外，见下）+ `panelOffset` 4dp 鼓包 + `snapTo` 吸附；
- 容器 `GlassSurface` blur8 + 40% 表面色 + 45° 1dp 轮廓光 + 手指 `GlassGlow`；
- 水滴光学 `band 10p / depth 0.167p / chromatic p`，7 通道采样点与权重逐字照搬；
- `_SelectorChromePainter` 的 6dp 投影 / 10% 表面色 / 黑内阴影 / 45° plus 轮廓光。

### ① 图标：`selectedIcon`

`GlassDockItem` 加可选 `selectedIcon`，选中用 filled（`Icons.book/explore/search/settings`），未选中用 outlined。图标仍按 1.23.26 放在原位不缩放，放大交给水滴折射。

### ② 水滴采样源：换成实时 backdrop，并修掉一个从 v1.23.62 起就存在的空转

1.23.26 的采样源是 `RepaintBoundary.toImage()` 抓的**图标层**——透明底、只有图标，所以无论怎么调参数水滴里都看不到页面内容。改成 `BackdropFilter` + `ImageFilter.shader`，采样引擎每帧注入的已合成画面（页面 + 容器玻璃 + 图标）。

**这一版查出一个真 bug：`glass_drop.frag` 的 `uSize`（槽位 0,1）从 v1.23.62 起就没被 Dart 侧赋过值**，恒为 0。`tap()` 里 `uv = p / max(uSize, 1.0)` 于是等于 `p`，clamp 之后恒为 `(1,1)` —— 所有采样都落在纹理右下角一个像素上。也就是说 **v1.23.62～v1.23.65 四个版本的「折射」从未真正生效过**，水滴里看到的只是 chrome 表面色 + 底下原图标。现在补上 `screenPx = MediaQuery.size * dpr`，并在 shader 里用 `DROP_PROBE` 探针确认过 `sd < 0`（形状判定通过、`FlutterFragCoord` 与 `uOrigin` 同在屏幕物理坐标系）。

配套删掉整套抓图与挖洞（`_icons` / `_capture` / `_scheduleCapture` / `_liveSig` / `_retryLater` / `_iconKey` / `_HoleClipper`）：backdrop 是不透明实心像素，`BackdropFilter` 直接替换覆盖区域，不需要挖。

`GlassGlow` 从容器层挪到水滴之上：留在原位会被 backdrop 采样并放大，按压瞬间水滴里出现一团灰白亮斑。

### ③ 位移取反：`-14p` → `+14p`

1.23.26 的 `-14`（向内）只对透明底抓图成立——向内采样把图标笔画往边缘吸，中心没笔画的地方透明，底下真图标透出来补位。

换成不透明 backdrop 后，向内采样会把**容器底色**吸到水滴中心，实测水滴里一片白、图标被挤到左右边缘。所以取反为向外。位移量仍是 14dp。

### ④ 色散回到 1.23.26 的角乘积

`glass_drop.frag` 的强度从 §2.35 的 `uChromatic * band * 0.55` 改回 `uChromatic * (c.x*c.y)/(hsz.x*hsz.y)`，与 `glass_water.frag` 一致：四角出虹边，直边不出。要整圈虹边就把这一行换回 band 版。

### ⑤ 果冻加大 1/3

`pressedScale` 从 `78/56`（1.393）改为 `85.3333/56`（1.524）——按**膨胀幅度**放大：超出高度 `22dp × 4/3 = 29.33dp`，加回 56。甩动形变的 clamp 同比例 `0.2 → 0.26667`。

### 验证

analyze 0 error；`ios_dock + dock_tablet` 17 passed（光学参数那条同步改成 `+14`、标题改「位移向外」）。debug x64 装 API 30 模拟器：

- 书架页按住：水滴明显溢出胶囊上下，图标放大，罗盘被边缘弯折；
- 切到推荐页（dock 后面压着彩色漫画封面）按住：**水滴内部能看到封面颜色被折进来**，上下溢出部分同样折出封面，虹边在四角。

## 2.37 v1.23.67 开关去掉玻璃效果

用户口径：「所有按钮开关，就是打开关闭的开关的玻璃效果删掉，只留下最简单的按钮开关」。

`lib/ui/glass/glass_components.dart` 的 `GlassToggle` 原来把钮做成一颗 40×24 的玻璃珠：`GlassSurface` 带 `GlassVibrancy` + `GlassBlur(8×(1-progress))` + `refractionHeight 5p` + `refractionAmount 10p` + `chromatic` + `GlassHighlight` + `GlassInnerShadow` + 外投影，外加按 `scaleX/scaleY/velocity` 拉伸的果冻形变。

现在：

- 钮换成 `Container`：纯白、`borderRadius = 12`、一条 `black 12% / blur 2 / offset (0,1)` 的极轻投影，仅此一层；
- 删掉 `Transform.scale` 与 `progress / v / vx / vy` 四个变量 —— 钮不再拉伸、不再随按压变形；
- 轨道不变：`#787878 @20%`（深色 `#787880 @36%`）与系统绿（浅 `#34C759` / 深 `#30D158`）按 `fraction` 插值；
- 交互不变：`DampedDrag` 仍负责跟手位移、松手吸附、点击切换（`_didDrag` 区分「拖过」与「点一下」）。

10 处调用（设置页 2、阅读器、听书面板 2、漫画页、下载面板、素材页、源商店 2）都是同一个组件，改一处即全部生效。`theme.dart` 里的 `switchTheme` 是 Material `Switch` 的样式，项目内没有用 `Switch(`，不涉及。

## 2.38 v1.23.68 水滴补全五项光学 / 果冻收 3/20

用户口径：拿液态玻璃的五项指标（Refraction / Chromatic dispersion / Specular highlight / Caustics / Lensing）逐一对照 v1.23.26，结论是**一项都看不到**；另要求果冻效果减小 3/20。

对照实测，v1.23.67 确实只有「一块描了白边的半透明胶囊」：

| 项 | v1.23.67 的实际状态 | 为什么看不到 |
| --- | --- | --- |
| Refraction | `bandFor = 10p`、`drawsAt = p > 0.02` | **静息完全没挂 shader**，只有按住那一下才有，且 10dp 边带铺在大片模糊背景上肉眼分辨不出 |
| Chromatic dispersion | `(c.x*c.y)/(hsz.x*hsz.y)` | 这个式子是给方玻璃片写的。96×56、圆角 28 的胶囊上 `x=±hx` 只出现在 `y=0` 的端点，`c.y=0` 直接把强度归零，**全形状恒小于 0.45** |
| Specular highlight | 只有 1dp 轮廓光 | 没有镜面高光层 |
| Caustics | 无 | 从未实现 |
| Lensing | `depthFor = 0.167p` | 静息为 0，按满才 1.2× 且持续时间不到 200ms |

### ① 静息给完整基线：水滴本身就是透镜

`DockLensPainter` 去掉了 `p > 0.02` 的门槛，四条曲线都改成「静息基线 → 按满」的线性插值：

| 参数 | 静息 | 按满 | v1.23.26 |
| --- | --- | --- | --- |
| `bandFor` | 10dp | 14dp | 10dp |
| `amountFor` | 12dp（向外） | 18dp | -14dp（向内） |
| `depthFor` | 0.10 → 1.11× | 0.167 → 1.2× | 0.167p |
| `chromaticFor` | 0.7 | 1.0 | `p` |
| `drawsAt` | 恒 true | — | `p > 0.02` |

静息敢挂折射，前提是 §2.36 把采样源换成了实时 backdrop：图标只存在一份，折射不会和底下真图标叠出重影。这是抓图时代做不到、换成 backdrop 之后才解锁的能力。

### ② 色散分布：角乘积 → `band`

```glsl
// 旧
float intensity = uChromatic * ((c.x * c.y) / (hsz.x * hsz.y));
vec2 dispersed = disp * intensity;
// 新
float intensity = uChromatic * band;
vec2 dispersed = gdir * (uAmount * 0.35 * intensity);
```

`band` 是「贴边程度」（贴边 = 1，向内 10dp 递减到 0），沿整圈边缘铺开，越贴边越强。7 个采样点（±1、±2/3、±1/3、0）与权重仍然逐字照 `glass_water.frag`，只换强度分布。

### ③ Caustics：着色器里的聚焦亮环

```glsl
float ring = smoothstep(0.22, 0.52, band) * (1.0 - smoothstep(0.74, 0.98, band));
outc.rgb += outc.rgb * ring * 0.26 + vec3(ring * 0.05);
```

`band` 中段（约离边 8~16px）一条亮环，两端 smoothstep 收干净。颜色取被折射后的像素本身，所以亮环永远跟着底下内容走，不是一层死白。静息就在，按住随 `band` 变厚一起变宽。

### ④ Specular highlight：顶面高光 + 底面焦散

`_SelectorChromePainter` 新增两笔，都在 `clipPath` 内、`BlendMode.plus`：

- 顶部 `0~58%` 高度白色渐变（`0.10 + 0.12p`，30% 处衰减到 30%，末端归零）——镜面高光；
- 底部 `70~100%` 高度白色渐变（`0.09 + 0.11p`）——玻璃杯底那圈亮边。

加上原有 45° 1dp 轮廓光，一上一下把「体积」撑起来。没有这两笔时，静息的水滴就是一块描了白边的塑料片。

### ⑤ 果冻减小 3/20

`pressedScale` `85.3333/56`（1.524）→ `80.9333/56`（1.446）：超出高度 `29.33dp × (1 - 3/20) = 24.93dp`，加回 56。甩动形变 clamp 同步 `0.26667 → 0.25667`。

### 验证

analyze 0 error；`ios_dock` 11 passed（光学参数那条改成「按满 14 / 18 / 0.167 / 1.0，静息有完整基线」）。x64 release 装 API 30 模拟器，探索页（dock 后压彩色漫画封面）：

- 静息：胶囊边缘一圈可见的折弯，左上粉红、右上蓝青的色散分离，边缘内侧一条亮环，顶部一道白色高光，图标在水滴里比外面大约 11%；
- 按住：胶囊上下溢出容器，边缘折弯明显加强，内部略过曝（表面色 3% + 高光叠加所致，属按压瞬态）。

中途试过 `band 12 / amount 18`：边缘被拉进来的一圈糊成实白、内容被挤到中间，于是回落到 10/12。

## 2.39 v1.23.69 整份回到 1.23.26

用户口径：「删掉所有的 dock 栏代码按照 1.23.26 做；图标改成最新版本的；只是水滴对下面的折射效果同时作用于下面的内容」。

即 §2.38 加的全部东西撤掉，v1.23.26 是唯一基准，只留两件事：**最新版图标**和**水滴折射作用于下面的真实内容**。

### 参数逐项回退

| 项 | v1.23.68 | v1.23.69（= v1.23.26） |
| --- | --- | --- |
| `bandFor` | `10 + 4p` | `10 * p` |
| `amountFor` | `12 + 6p` | `14 * p`（向外，见下） |
| `depthFor` | `0.10 + 0.067p` | `0.167 * p` |
| `chromaticFor` | `0.7 + 0.3p` | `p <= 0.02 ? 0 : p` |
| `drawsAt` | 恒 true | `p > 0.02` |

静息回到「一格都不画」：低过阈值就不建滤镜链，水滴只剩表面色 + 轮廓光，零开销。

### shader / painter 回退

- `glass_drop.frag` 的色散强度回到 `uChromatic * (c.x*c.y)/(hsz.x*hsz.y)`，`dispersed = disp * intensity`；
- 删掉 caustics 亮环（`ring` + `outc.rgb += ...`）；
- `_SelectorChromePainter` 删掉顶部 specular 渐变与底部 caustics 渐变，回到四笔：投影 / 表面色 / 内阴影 / 轮廓光。

### 容器模糊：本来就是 1.23.26

`_containerLayer` 与 `.design-backup/20261126-224058/glass_dock.dart:777` 逐项一致，未动：

```dart
GlassSurface(
  radius: _barHeight / 2,              // 32
  effects: const [GlassBlur(8)],       // 固定 sigma 8
  refractionHeight: 0,
  refractionAmount: 0,
  surfaceColor: dark ? #121212@40% : #FAFAFA@40%,
  fallbackColor: #121212@0x59 / #FAFAFA@0x59,
  highlight: GlassHighlight(color: white@0.18 / white@0.5, width: 0.5),
)
```

`refractionHeight = 0` 且 `depthEffect = 0`，`GlassSurface` 内部 `lensIdentity = true` 会跳过折射着色器，只跑 blur —— 与原版同一个分支。

### §2.39 回到抓图方案 + 双层折射（v1.23.71）

用户要的是 1.23.20 安装包那颗水滴：**图标本身被折**。实时 backdrop 版本做不到——它采样整帧不透明画面，位移只能取反成 +14 向外，图标变成「从外面被拽长」。所以整份退回抓图链路，只加一层页面折射。

**光学与结构（与 1.23.20 逐项一致）**

```dart
bandFor(p) = 10 * p
amountFor(p) = -14 * p        // 向内：笔画被吸向滴心
depthFor(p) = 0.167 * p       // 1/(1-0.167) = 1.2×
chromaticFor(p) = p <= 0.02 ? 0 : p
drawsAt(p) = p > 0.02
```

采样链：`RepaintBoundary.toImage` → `glass_water.frag`（`Paint..shader`，局部坐标）→ 画进 `_HoleClipper` 挖出的胶囊洞。

**双层折射**

| 层 | 采样源 | 作用 |
| --- | --- | --- |
| 图标水膜 | 图标层抓图（透明底） | 图标放大 1.2×、边缘向内折、四角色散 |
| 页面层 | `BackdropFilter` + `glass_drop.frag` | 底下的页面内容被同一套数学折弯 |

页面层垫在图标水膜**下面**（水膜是透明底的，需要一层有像素的底）。为了让页面层真能看到内容，**容器玻璃也在水滴位置挖了同一个洞**——不挖的话只采到一团均匀的磨砂，看不出折射。

`glass_drop.frag` 的 uniform：`uSize / uOrigin / uLens / uRadius / uBand / uAmount / uDepth / uChromatic`，全部按 dpr 折算成**物理像素**（`ImageFilter.shader` 下 `FlutterFragCoord()` 是物理坐标）。

**v 轴翻转**

`glass_water.frag` 原版只在 `IMPELLER_TARGET_OPENGLES` 下 `uv.y = 1 - uv.y`。当前 Android 后端走不到这个宏，结果水滴里的图标整块上下颠倒（文字倒挂、图标跑到文字下面）。改成不翻转：Impeller 上传 `ui.Image` 后 `(0,0)` 已是左上角。

**水滴本体 ×1.1**

`DockGlass.lensScale = 1.1`：宽度 `tabWidth × 1.1`、高度 `56 → 61.6`、圆角 `30.8`，左移 5% 保持格子中心不变。挖洞与折射矩形同步用 `lensHeight / lensRadius`。

**果冻**：`80.9333/56`，甩动形变 clamp `0.25667`。

### §2.40 页面横滑 + 阅读页去底部留白

- `ShellPage` 的 `_GlasmioTabStack`（fade-through）换成 `PageView` + `_KeepAlivePage`，四页常驻不丢状态。
- `PageController` 每帧把连续位置写进 `ValueNotifier<double> _pagePos`；`GlassDock.pageProgress` 监听它，`_drag.followValue(v)` 1:1 跟随，不跑弹簧（弹簧永远慢半拍）。
- dock 点选 → `_page.animateToPage(340ms, easeOutCubic)`；页面滑到整页 → `onPageChanged` 同步 `_index`。
- 阅读页 `_pagedContent` 的底部留白 `pad.bottom + 76` → `22`：安全区 + 胶囊预留会把正文区压矮，长段落被切走、最后一行画不出来。页脚同步去掉 `pad.bottom`，贴在正文下面。

### §2.41 水滴内可见 dock 玻璃 + 果冻 +1/5 + 书架滚动不再卡（v1.23.73）

**水滴里要能看到 dock 栏本身。**

页面折射层是 `BackdropFilter`，采样的是它**下面**已经合成好的画面。容器胶囊只要不挖洞，采样源就是「dock 玻璃 + 图标 + 透过去的页面」，水滴里看到的就是被透镜弯过的 dock 栏——磨砂、表面色、轮廓都还在，只是弯了一下。

挖洞那版把 dock 在水滴位置整块掏空，水滴里只剩页面原图，dock 栏像被打穿一个洞。所以：

| 层 | 是否挖洞 | 说明 |
| --- | --- | --- |
| ① 容器玻璃 | **不挖** | `_containerLayer` 原样，`Transform.scale(grow)` 包一层就完 |
| ② 图标层 | 挖 | `_HoleClipper(holeFor(...))`，判据 `_icons != null && drawsAt(press)`；洞里由水膜把折射后的图标画回来，否则会叠出两层图标 |
| ③ 水滴 | — | `BackdropFilter(glass_drop.frag)` + `CustomPaint(DockLensPainter)` |

`drawsAt(p) = p > 0.02`：静息水膜一格不画，图标由真实图标层提供（像素级清晰），洞也必须为空，两者互斥。

**果冻 +1/5**：`pressedScale 77.1933/56 → 81.4333/56`（超出高度 21.19dp × 1.2 = 25.43dp），甩动形变 clamp `0.21817 → 0.2618`。

**书架滚动卡顿**（`lib/ui/widgets.dart`、`lib/ui/shelf_page.dart`）

滑过一屏新书时十几本封面同时进入视野，就是十几次「读盘 + 建 codec + 传纹理」，结果全挤在一两帧里落地。两层闸门：

| 闸门 | 位置 | 作用 |
| --- | --- | --- |
| `CoverDecodeGate` | `widgets.dart` | 全局最多 2 个封面同时解码，其余排队；`_slot` 幂等归还（首帧/失败/换 url/dispose） |
| `CoverScrollGate` | `widgets.dart` + `shelf_page.dart` | 滚动中一张都不「取」；`ScrollStart/Update` 置位，`ScrollEnd` 或 160ms 无事件清位。已在内存/已解码的封面照旧同步出图，只挡「取」不挡「画」 |

只由书架置位，其他页面不受影响。

### §2.42 dock 缩小 1/20 + 页面层折射单独调参 + 封面预取（v1.23.74）

**整条 dock ×0.95**（`DockGlass` / `_GlassDockState` 同一组数）

| 项 | 原值 | 现值 |
| --- | --- | --- |
| `barHeight` | 64 | 60.8 |
| `innerHeight` | 56 | 53.2 |
| `pad` | 4 | 3.8 |
| `growPx` | 16 | 15.2 |
| 图标 / 字号 | 28 / 12 | 26.6 / 11.4 |
| `lensHeight` | `innerHeight × 1.1` | **写死 61.6** |

`lensHeight` 不再跟着 `innerHeight` 算：用户要求水滴大小与折射不变，所以它保持绝对尺寸 61.6，比 container 高 0.8dp，上下各溢出 0.4 —— 静息看不出，按住时更像一颗独立的液体。

**页面层折射单独一档**

图标层仍用 v1.23.20 原值（`band 10 / amount -14 / depth 0.167`），那套是为「透明底图标抓图」调的。页面层的源是不透明整帧（dock 玻璃 + 图标 + 页面合成），同一组数只够揉一下边缘。页面层改为：

```dart
pageBandFor(p)   = 14 * p     // 边带 14dp
pageAmountFor(p) = -18 * p    // 向内卷 18dp
pageDepthFor(p)  = 0.20 * p   // 1/(1-0.20) = 1.25×
```

按住时水滴里能同时读出三样：图标、dock 栏的边缘、背后的内容。

**容器模糊就是 1.23.20 的**（核对结论，未改）

```dart
GlassSurface(
  effects: [GlassBlur(8)],          // → ImageFilter.blur(sigma 8, tileMode clamp)
  surfaceColor: #FAFAFA@40% (深色 #121212@40%),
  highlight: white@0.5 / 0.5dp,
  refractionHeight: 0, refractionAmount: 0,
)
```

与 `.design-backup/20261126-224058/glass_dock.dart:765` 逐字一致；关高级材质时走 `_buildSimpleFilter(8)`，sigma 同样是 8。实测栏内像素梯度 8.13 → 2.5（页面 → 栏内），模糊确实在工作。

**封面预取**（`shelf_page.dart`）

一行被建出来时，把**后面三行**的封面串行备好：字节进 `CoverStore`、解码结果进 `imageCache`。滚到那里时 `peek()` 命中 + imageCache 命中，滚动期零取图零解码。

- 串行（`await` 一张再做下一张）：并发预取只是把突发往后挪一帧，还是会堆在同一帧落地。
- 解码宽度在**入队时**算好，必须与 `Cover` 的 `cacheWidth` 逐位相等，否则 imageCache 的 key 对不上，白解一遍。
- 列表模式下按 44dp 算（`_ShelfListCell` 的封面宽度），不按网格宽度。
- `_warmed` 去重，同一本只排一次；失败不重试（滚到那里 `Cover` 自己会取）。

### §2.43 仿真翻页（3D 翻转）+ 每次点击都放 dock 动画（v1.23.76）

**新增翻页方式「仿真翻页」**（`lib/ui/reader/flip_page_view.dart`，约 260 行）

照菠萝包轻小说的 `_Animated`：整页当一张卡片，绕装订边做 0→180° 的 3D 翻转。不是卷曲——没有 Bezier、没有着色器，纯 `Matrix4` + 两层 Widget。

| 项 | 值 |
| --- | --- |
| 旋转角 | `p * pi` |
| 透视 | `Matrix4.identity()..setEntry(3, 2, 0.0015)`，缺了它只是压扁 |
| 旋转 | `rotateY(-angle)`（负号才是「翻出来」，写正会翻进屏幕） |
| 缩放 | `1 - 0.06 * sin(p*pi)`，中途最小、两端回 1 |
| 阴影 | `sin(angle) * 0.30`，`IgnorePointer` 包住否则吃点击 |
| 背面 | `angle > pi/2` 起显示目标页，`scaleByDouble(-1,1,1,1)` 镜像 |
| 装订边 | 下一页 `centerLeft`，上一页 `centerRight` |

与参考文档的一处**故意偏离**：`base` 一律用**目标页**。文档写「翻上一页时 base = 当前页」，但绕右边转 180° 后纸面映射到 `[W, 2W]`（画面外），最后一帧露出的就是 base —— 用当前页会先闪一下旧页再跳到新页。改成一率用目标页，收尾无缝。

接入点：`reader_page.dart` 的页面层，`pageMode == 5` 走 `FlipPageView`；`_turn` / `_gotoPage` 与卷曲模式同一条分支（没有 `PageController` 挂在树上）；`_modeLabels` 末尾加 `'仿真翻页'`。

**点击已选中的格子也放动画**

原来 `_select(i)` 在 `i == selected` 时直接 `return`，点当前这一格什么反馈都没有。改成照样 `_drag.animateToValue(i)`：内部是 `press()` → 位移动画 → 停稳后 `release()`，目标值不变时位移为 0，等于原地鼓一下再落回去。

**水滴放大后的最大面积 +1/20**

`pressedScale 81.4333/56 → 83.4442/56`。面积 ∝ scale²，所以线性 ×`sqrt(21/20)` = 1.02470；甩动形变 clamp 同步 `0.2618 → 0.2683`。

### §2.44 书架滑动体验 + 一批真 bug（v1.23.79）

**书架滚动期不再做任何封面工作**

`_warmLoop` 在滚动期间整条停住（判据 `CoverScrollGate.busy`），屏幕上的封面正在解码时也停（判据 `CoverDecodeGate.active > 0`，闸门只有 2 个名额，预取不能占）。预取的收益是「滚到那里时已经好了」，但解码 + 传纹理和滚动抢的是同一批 CPU/GPU，而滚动期连可见封面都被闸门挡着不取图 —— 那时候还在后台解码是纯亏。滚停 160ms 后由 `_wakeWarm()` 把流水线重新拉起来，队列不会因为「停在这一屏不动」而永远不跑。

**占位块不再画投影**

`Cover` 的占位原来挂 `Ios27Shadow.forSurface`（3% 黑 / blur 4），一屏十几个占位就是十几个 squircle 路径 + MaskFilter 模糊，而这颗影子肉眼看不见。去掉；宽度已知时也不再套 `LayoutBuilder`。

**解码闸门名额计数（真 bug）**

`_CoverState._slot` 原来是 bool。换 url 时旧请求还在路上、新请求又拿一个名额，bool 只能记一次 —— 多出来的那次永远还不回去，攒几次闸门被漏光，之后**整个应用的封面都停在占位字**（只有重启能救）。改成 `int _slots` 计数。

**视图变了要回顶部**

分类 / 排序 / 搜索词 / 筛选 / 列表模式任一变化，`_viewKey` 变化就 `jumpTo(0)`。原来从 200 本滑到底再搜「三体」，3 条结果会被夹到列表底部，屏幕上只剩半张卡片，看着像搜不到。

**启动后连写二十次 state.json**

`applyShelfCheck` 每本书都 `notifyListeners() + await save()`，而 `save()` 自己还会 notify 一次：一次书架检查 = 二三十次全量序列化 + 写盘 + 双倍重建。改成 `saveSoon()`（260ms 合并）。启动后那几秒正好是用户第一次滑书架。

**字数兜底：一次 list 而不是 N 次**

`ensureWordCounts` 原来对每本书各 `dir.list()` 一遍章节缓存目录。改成列一次目录收 `bookKey → [File]`，只给真正缺字数的书 `length()`。

**其他四处**

| 位置 | 问题 |
| --- | --- |
| `ai_tasks.distillStyle` | `try/finally` 里直接 `return client.complete(...)`，`finally` 的 `dispose()` 在请求回来前就跑了，重试那次拿不到结果 → 改 `await` |
| `pdf_page._ensure` | `await _cache.read()` 之后还读 `MediaQuery`，快速退出 PDF 页会撞「deactivated widget」→ 宽度提前取 |
| `reader_page._openToc` | `ListView` 的 `controller` 写在 build 里，勾选模式每点一下都重建 → 跳回当前章、旧 controller 从不 dispose → 提成字段，开目录时重置 |
| `main.dart` | `Future.delayed().then((_) { return ShelfSync.runOnce(); })`，`void` 回调里返回的 Future 被丢掉，异常无人处理 → `async` + `try` |

### §2.45 阅读时不再重建书架 + 段落缓存（v1.23.80）

**一次翻页 = 一次全界面重建**

`AppState.touch()`（记录阅读位置）结尾是 `saveSoon()`，而 `saveSoon()` 第一行就是
`notifyListeners()`。书架页在 `PageView` 里是 keepAlive 的，`ShelfPage` 的整棵树
又包在 `ListenableBuilder(listenable: app)` 里 —— 于是**每翻一页**，看不见的书架
都要重排一遍全部书、重算四个分类的计数、重建一屏 20 个格子（每个格子里的
`Cover` 也要重建）。仿真翻页那种逐帧动画里，这份开销压在动画帧上。

改法：`touch(notify: false)` 只更新内存 + 防抖落盘，不叫醒界面。阅读中所有进度
回写（翻页、卷曲/仿真翻页、TTS 跟读、漫画滚动）都走静默；离开阅读页时
`dispose` 里的那次 `_persistNow()` 仍然带通知，书架那时才刷新，进度不会丢。

**段落 widget 缓存**

上下滚动模式下整章段落塞在一个 `ListView(children: [...])` 里，每次 `setState`
都把几十上百个 `Padding` + `Text.rich`（连 `TextStyle.copyWith`、`TextSpan`）重新
构造一遍。而真正的变化只有两段：「刚读过的那段」和「正在读的那段」—— 朗读每推进
一句就 `setState` 一次，整章重建就压在每句间隙里。

现在按「排版签名 + 是否正在朗读」缓存段落 widget（`_paraCache`），命中时返回
**同一个实例**，`updateChild` 里 `child.widget == newWidget` 直接短路，连 build 都
不进。签名由主题 / 字号 / 行距 / 边距 / 划线集合 identity / 朗读开关 / 分段表长度
组成，任何一项变了整份作废；换章时连同 `_paraKeys` 一起清。

**书架换视图不再白解封面**

- 排序 / 筛选 / 搜索 / 列表模式一变，预取队列与 `_warmed` 整队清空。原来换到只有
  3 条结果的搜索结果，后台还在为旧视图的下三行解码。
- 格子加稳定 key（`shelf:<bookId>`）+ `findChildIndexCallback`：换一批结果时
  element 跟着书走，不会「同一格复用给另一本书 → `didUpdateWidget` 换 url →
  清字节 → 重新排队取图」。
- 预取的列数与解码宽度每帧算一次（原来每个格子各算一次，一屏 20 次
  `MediaQuery` 查找 + 除法）。

**顺手修的 7 处 `setState` 竞态**

`await` 之后没判 `mounted` 就 `setState`（页面在这段时间被 pop 掉就抛
「setState() called after dispose()」）：文献页查文件、设置页四个开关、TTS 试听
删临时文件、漫画图源导入的两条路径。

**测试口径修正**：`业务代码里不再有 Material Icons 引用` 这条规则豁免
`lib/ui/shell.dart` —— dock 的四个图标是按 1.23.20 官方包原样保留的 Material
线框/实心对，是产品口径，不是漏改。

### §2.46 翻页动画不再重建正文 + 一批热路径（v1.23.81）

**翻页动画：每帧重建两页正文 → 只换裁剪路径**

卷曲和 3D 翻转都是「每帧 `setState`，用进度算裁剪/矩阵」。但渲染层原来是
`widget.itemBuilder(context, i)` 直接在 `build` 里调 —— 也就是说：

- 卷曲：每帧建两页（当前页 + 目标页）；
- 翻转：每帧建三次（目标页垫底、当前页、90° 之后那张镜像的目标页）。

一页 800 字的 `Text.rich`（几十个 `TextSpan`、缩进、划线下划线）建一次是
几个毫秒，60fps 下这就是翻页动画掉帧的主因 —— 而**页内容在一次手势里根本
不会变**，变的只有 `ClipPath` 的折痕和 `Matrix4`。

两个组件各加了一份 `Map<int, Widget> _pageCache`：按页索引缓存已建好的
widget，动画期间命中即返回**同一个实例**，`updateChild` 里
`child.widget == newWidget` 直接短路。父级重建（换页、改字号、朗读推进、
切主题）时 `didUpdateWidget` 清空缓存，不会拿旧排版顶上去。测试
`test/page_cache_test.dart` 把两件事都钉住了：8 帧动画里页只建 ≤2 次；
父级重建后必须重建。

**滚动模式：每 900ms 重建一次书架（v1.23.80 漏掉的一条）**

`_onScroll` 的防抖是 `Timer(900ms, _persistNow)`，而 `_persistNow()` 默认
`notify: true` —— 上下滚动阅读时，手一停 900ms 就把看不见的书架整页重建
一次。v1.23.80 只改了翻页/卷曲/漫画那几条路径，这一条漏了。现在同样静默，
离开阅读页时 `dispose` 里那次仍带通知。

**分页缓存键漏了正文内容**

`_buildPages` 的缓存键是「章号 + 尺寸 + 字号 + 字体 + textScaler + 章名」。
同一章被重新载入时（点重试、换源重下、朗读驱动再拉一次）章号没变，键也
没变 → 新正文已在 `_lines` 里，屏幕上却还是上一份 `_pages`。加 `_contentRev`
（每次加载正文 +1）进键。

**章名高度：每次 build 跑一次 TextPainter**

`_titleBlockHeight` 在缓存键比对之前就被调用，而它要 `TextPainter.layout`
一次长章名。翻一页一次、切一次栏一次。按「宽度 + 字号 + 行高 + 字体 +
textScaler + 章名」缓存结果。

**书架的过滤/排序：每次重建几百个正则**

`parseShelfDate`（排序比较器、筛选、每格角标都要调）原来在函数体里
`RegExp(...)` 现建两条，`shelfWordWan` 又两条。一次书架重建 = 几百次正则
编译。四条都提成顶层 `final`。同时 `arrangeShelf` 里的查询归一化
（`trim().toLowerCase()`）原来写在 `shelfHit` 里、每本书算一遍，改成整批算一次。

**预取队列封顶**

`_warmAhead` 每建一行就往后塞三行。快速甩过五十本时队列能排进一百多张，
手停下之后流水线还在按顺序解码**已经划过去**的位置 —— 用户看不见，却持续
占着 CPU / IO。现在队列封顶 `cols × 6`（约六行），超出的从队首丢。

**顶部模糊：一次加载失败 = 全应用永久降级**

`ProgressiveBlurBand` 的 `FragmentProgram` 是静态的，加载失败时
`_program` 留在 null、`_loading` 却是个已完成的 Future —— 之后每个页面的
模糊带都会 `await` 那个已完成的 Future、拿到 null、静默退回引擎高斯，
**重启才能恢复**。现在失败时把 `_loading` 清掉（下一个带子重新发起加载），
本实例再补两次 400ms / 800ms 的重试。

### §2.47 下载进度不再把浮层重建上万次 + 时长校准接通（v1.23.82）

**离线下载：每合成一句就重建一次浮层**

缓存音频的来源是 `handler.warmChapterAudio`，它**逐句**合成、逐句回调
`onProgress(done, total)`。回调接到 `OfflineCenter._emit` 上又直接
`notifyListeners()` —— 而订阅者是下载浮层（`_onProgress` → `setState({})`）。
一本七百章的书、每章二三十句，就是**上万次整浮层重建**：进度条、开关、
格式选择、说明文字全部重排一遍。用户看到的现象是「后台在下音频，面板
明显发滞」。

改法：`_emit` 只更新 `_progress`，通知走 `shouldNotifyProgress()`
（`lib/data/offline.dart`，纯函数、可单测）：

- 同一阶段内的细粒度进度按 **100ms** 合并（进度条看不出这点差别）；
- 阶段切换、`finished`、`error` **立刻发**，界面不会停在「下载正文」上
  等下一次心跳；
- 每次新任务把 `_lastNotifyAt / _lastPhase` 归零，第一条进度必发。

`test/offline_notify_test.dart` 钉住四条边界：首次必发、100ms 内合并、
满 100ms 放行、阶段切换与完成不受节流影响。

**取消之后立刻再点下载：两个循环同时写同一本缓存**

`cancel()` 会把 `_running` 立刻置 false（好让界面马上解锁），可下载循环
还在处理手上这一章（多半卡在联网或某句合成上）。这期间再点「下载」，
新任务看到 `_running == false` 就开跑 —— 两个循环并发写同一个
`<bookKey>_<index>.txt`，后写的覆盖先写的，同一章还会被重复联网。

现在 `OfflineCenter` 多一个 `_draining`：任务一开始就把自己的收尾 Future
挂上去，`downloadChapters` 入口先 `while (_draining != null) await _draining`
等上一轮彻底退出。`running → false` 仍然即时（界面手感不变），
只是「真正开始干活」要等干净的独占。`finally` 里比对 `identical` 再清，
不会把后来者的 Future 一起抹掉；`emit(1, '准备中')` 也挪进了 `try`，
避免通知回调抛异常时收尾 Future 永远不完成（那样之后所有下载都会卡在等）。

**章节时长估算永远按 200ms/字**

`TtsAudioHandler._msPerChar` 的注释写着「上一章学到的每字多少毫秒」，
`SpeechPlan.calibratedMsPerChar()` 也早就写好并带了单测 —— 但**没有任何
调用点**（`grep calibratedMsPerChar` 只命中测试），字段因此从未被赋值。
于是每一章的时间轴都按默认 200ms/字 估：实际 1 倍速读音约 250~280ms/字，
面板一打开总时长就偏短，播着播着又不听地往上修。

`loadChapter` 里补上：装载新章前先用手上这一章的真实样本校准
`_msPerChar = prevPlan.calibratedMsPerChar()`（真实字数 < 40 时原样返回，
不会因为一句问候话就跑偏），再按这个值建新章的计划。跨章语速基本一致，
进度条与「总时长」从第一帧就更接近实际。字段有了赋值，
`prefer_final_fields` 那条静态提示也一并消失。

**顺手的三处小修**

- 设置页 `_onAppChanged` 里直接 `_calcCache()`：它要扫整个缓存目录
  （上千个文件）+ 漫画目录 + 文献目录，一次几十到上百毫秒；而 `app`
  每次 `saveSoon` 都会通知一次 —— 勾选、排序、改设置连着几下就是连着
  几次全目录扫描。合并到 400ms 后只扫一次（`_calcTimer`，`dispose` 里取消）。
- 下载页 `_load()` 之后不清理 `_selected`：删掉一组、或在别处清了缓存，
  残留路径仍留在集合里 —— 「已选 N」虚高、全选永远判不成「已全选」、
  删除确认框把已经不存在文件也算进条数。现在按当前实际路径
  `retainWhere` 一遍。
- 详情页 `_startReading` 里的 `app.find(_book)!`：刚加进书架又立刻找不到
  （书架被并发清空/覆盖）时直接崩在点击里，改成取到 null 就返回。

另外修了 `tool/cwm_target_check.dart` 的编译错误：`CwmApi.login` 早就不收
`verifyCode`，探针还按旧签名传，`flutter analyze` 因此挂着 1 个 error。

### §2.48 书源失败不再整个会话拉黑 + 同一章只取一次（v1.23.83）

**连续失败 3 次的源 = 永久消失到重启**

`SourceRepo.search` 的并发池会把「失败 3 次以上」的源过滤掉（`_failCount`），
而 `_failCount` 只有成功时才减一、`resetFailures()` 全项目**没有任何调用点**。
后果很具体：地铁里搜一次，几个超时的源被打到 3 次；出站之后不管是重新搜、
换关键词还是开输入联想，这几个源都还在黑名单里，界面上只是「少了几家、
搜不到那本书」，只有重启应用才恢复。同一份计数还让「书源体检」自相矛盾 ——
体检那条路走的是 `searchOne`，不碰 `_failCount`，于是能出现「体检说可用、
搜索里没有它」。

现在：

- 失败时同时记 `_failAt`，判定抽成纯函数
  `SourceRepo.pauseAfterFailures(...)`（`failLimit = 3`、`failCooldown = 90s`）；
- `_pausing(url)` 冷却一过就把计数清零，源自动回到搜索池；
- 只有计数没有时间戳（旧版本升级上来的内存态）直接放行 —— 宁可多打一次；
- `checkHealth` 测通（`ok` / `empty`）时顺手 `_clearFail`，体检结论与搜索一致；
- `resetFailures()` 连 `_failAt` 一起清。

顺带把 `SourceSearchResult.empty` 的那句 `note` 接上界面：以前
`r.source == null` 直接 `return`，note 被丢掉，用户看到的是「没有找到『X』，
换个关键词」—— 而实际上**一个源都没发请求**（全在冷却里）。现在空态优先显示
这句原因（「N 个书源刚连续失败，正在冷却（约 1 分钟自动重试）」）。
`test/source_fail_cooldown_test.dart` 钉住 5 条：不到 3 次不暂停、刚失败要暂停、
冷却到点复活、无时间戳放行、冷却窗口可调。

**同一章被并发取两遍、写两遍**

阅读页有两条路会同时要同一章：`_prefetch(下一章)` 与用户真翻过去之后的
`_load(next)`。两条路各自 `readCached` → 都没命中 → 各自联网 → 各自
`writeCached`：白跑一遍网络，两次全量 `writeAsString` 撞在同一个 `.txt` 上。
离线下载与阅读同时进行时同理。

`chapter_source.dart` 加了单飞表 `_inflightChapters`：键是 **`book.id` + 章号**
（不能用 `AppState.localKeyOf` —— 它对非本地书恒为空串，会把 A 书第 3 章的
Promise 发给 B 书），完成/失败都从表里摘掉（`identical` 比对，别把后来者
挤掉）。并发的第二个调用方拿的是同一个 Future，连异常也是同一个。

**章节缓存改成原子写**

`writeCached` 原来是直接 `writeAsString` 到最终路径。哪怕只有极端情况
（进程被杀、两个写撞车），留下的都是「长度非 0 的半章」—— `hasCached` 认为
已下载、不会重下，于是这一章永久残缺。现在先写 `.tmp` 再 `rename`
（目录扫描按 `<bookKey>_<index>.txt` 精确取号，`.tmp` 会被跳过），和
`state.json`、封面缓存同一套写法。

**滚动落盘的定时器不再每帧重建**

`reader_page._onScroll` 原来每次滚动回调都 `cancel()` + `new Timer(900ms)`，
120Hz 下等于每秒上百次定时器创建销毁。改成「已有在等的那一次就不重排」：
`_persistNow` 在触发时才读当前位置，所以持续滚动里每 900ms 落一次、停下后
最多 900ms 也就落了，语义不变。

## 2.49 v1.23.84：长列表与连读的每帧算术收敛

这一轮不带新功能，全是「滑起来 / 打开来更跟手」的那类开销：把几处**每帧 /
每项都重新算一遍**的东西改成算一次、缓存起来，或者把串行的磁盘往返改成并发。

**条漫连读：定位当前张数从「每帧全量扫」改成「算一次 + 二分」**

`comic_page._firstVisibleIndex()` 在滚动回调里**每帧**都要回答「视口最上面
是第几张」。原来的实现从第 0 张开始逐张累加高度，一话几十张、连读十几话
就是上千次除法；更糟的是每遇到一张还没量到宽高比的图，就要调一次
`_avgAspect` —— 那是**遍历整张宽高比表**（最多一百多项）求均值，于是复杂度
是「张数 × 宽高比数」，120Hz 下每秒能到几十万次浮点运算 + 反复遍历。

改成算一张「每张图底边 y 坐标」的表（`stripBottoms`），只保留一张缓存，
签名（流长度、头章、屏宽、宽高比变化计数）不变就直接复用、变了才重建
O(张数)；定位改二分（`visibleLeafIndex`），稳定帧几乎零成本。两个函数都是
纯函数，抽在 `manga/strip_layout.dart` 里，`test/strip_layout_test.dart`
新增 8 条用例，其中一条**逐点对比旧线性算法**（负偏移到末尾、含换话分隔），
保证抽表 + 二分与旧实现结果一字不差。

顺带把 `_avgAspect` 本身也做了记忆：占位块每次 build 都要它，原来又是一次
全表遍历，现在只在宽高比表写入（`_avgAspectRev` 计数）时才重算。

**书架：`findChildIndexCallback` 的线性反查改成按帧建表**

`sliver` 的 `findChildIndexCallback` 每建一个格子 Flutter 就调一次
`_indexOfKey`，原来是一次 O(N) 的 `_cellKeyOf` 线性比较 —— 几百本书就是
O(N²)。现在按「本帧 items 列表实例」缓存一张 `key → 下标` 表（`identical`
判定，items 每帧新建、identity 一变就重建），回调变成 O(1) 哈希查找。
排序 / 筛选 / 搜索切换时那一下明显更轻。

**下载管理页：目录 stat 从「逐个 await」改成「收集后分批并发」**

`listCache()` / `listComicCache()` / `LitRepo.listFiles()` 原来对每个缓存
文件 `await f.length()`：一本书七百章就是七百次串行磁盘往返，下载页一打开
就转圈；漫画是「每话每张图」再叠一层。现在先一遍 `list()` 收齐文件，
再按每批 64 个并发取长度（单文件失败按 0 处理，不影响清单）。墙钟时间从
「上千次串行 stat」压到「一批里」，清单一打开就能出。

**离线下载「补缺」：开跑前一次扫目录代替逐章 exists+length**

`downloadChapters` 循环里每章调一次 `hasCached`（先 `exists` 再 `length`，
两次磁盘往返）。挑的章够多（≥32）时先 `cachedIndexSet` 扫一遍拿全量已下载
章号，集合查找替代逐章 stat；挑得少（分享某一章）时仍走 `hasCached` ——
那种情况扫整本反而更贵。语义完全不变：已下载的仍跳过、没下的仍补。

**两处小泄漏**

书签页「编辑备注」每次打开都 new 一个 `TextEditingController` 却不释放，
改完手动 `dispose()`。

## 2.50 v1.23.85：文献下载卡死与三处长目录构建

用户报「文献阅读有时候下载了转半天不出结果」。查下来不是一个 bug，是三层叠在
一起：**真的会卡死十分钟**、**卡住时界面完全看不出在动**、**进度永远是 0**。

**① 下载停滞：10 分钟超时 → 25 秒停滞即放弃**

`LitNet._fetch` 读响应体用的是 `res.timeout(timeout)`，而 `timeout` 默认
**10 分钟**。`Stream.timeout` 管的是**两个事件之间的间隔**——CDN 发完响应头
就不再吐数据（Libgen 的 booksdl 深夜很常见）时，这一行不是「10 分钟下完」，
而是「**干等 10 分钟什么都不发生**」；外层还配了 `retries: 2`，最坏半小时都
停在「下载中…」。

现在 `download()` 多一个 `stallTimeout`（默认 25 秒），`_fetch` 的流循环改用它：
25 秒没有一个 chunk 就抛 `_Incomplete`，走既有的续传重试。关键是**已落盘的
字节留在 `.part` 里**，下一次从断点续——不是白等，也不是从头再来。测试
`test/lit_download_test.dart` 新增「发完头不吐数据」用例：600ms 停滞阈值下
必须 4 秒内抛错、且 `.part` 里 512 字节还在。

**② 进度永远是 0：服务端不给 Content-Length 时改报字节数**

`LitRepo.download` 原来 `total <= 0` 就回调 `null`，底部进度条于是是一条
**不确定动画**——它转，但用户不知道是真在动还是卡死。现在回调扩成
`(progress, received, total)`，界面固定显示「已下载 3.4 MB（对方未告知总长）」
或「1.2 MB / 8.0 MB · 15%」。`LitActionBar` 新增 `gotBytes / totalBytes /
phase` 三个入参，`_statusLine` 负责拼这行小字。

**③ 换票据/探格式那几秒没有任何反馈**

Libgen 要先 `ads.php` 换票据、Crossref 要先问 Sci-Hub、古登堡要先探 epub/txt
在不在——这几步一个字节都没下，`onProgress` 一次都不触发，界面像按了没反应。
`LitRepo.download` 新增 `onStatus`，在「正在获取下载地址…」「正在下载…」处
各报一次，`_phase` 落到进度条下面。EPUB/TXT 的「加入书架」要整本解析目录
（大 EPUB 几秒），同样补了「正在解析文献…」的 busy 态。

**顺带三处长列表一次性构建**

- `manga/manga_detail_page.dart`：目录原为 `ListView(children: [...全章节])`，
  几百话一次性建 widget；改 `CustomScrollView` + `SliverList.builder`。
- `wenku/wenku_detail_page.dart`：同上，且目录按卷分组；抽出轻量 `_TocRow`
  值对象，sliver 只建可见那几十行。
- `ui/detail_page.dart`：章节 `onTap` 原来 `_indexOf(visible[i])` 每次点击做
  一遍 `indexWhere`（2000 章 = 2000 次字符串比较），直接用
  `_desc ? _chapters.length - 1 - i : i` 换算，并删掉 `_indexOf`。
- `ui/shelf_page.dart` 平板「书架速览」：`shelfRunStatusOf` 两遍遍历 +
  `shelfUpdatedAtMs` 每本算两次（各含 `DateTime.now()` 和正则解析），改一次
  遍历、固定 `now`、每本只算一次。
- `ui/settings_page.dart` 缓存统计：`_calcCache` 里逐文件 `await e.length()`
  是上千次串行 stat，改分批 64 并发。

静态分析 0 error / 0 warning；857 测试通过（1 skip）。arm64 包 versionName
1.23.85 / versionCode 142。

## 2.51 v1.23.86：书架反查从 O(N) 到 O(1)，下载页长分组懒建

这一轮没有新功能，全是「数据一多就卡」的老账。核心是一件事：**书架反查不该
在 build 里做线性扫描**。

**① `shelfItemForKey` / `find` / `contains` 三处线性扫描 → 惰性索引表**

下载管理页每张分组卡片、每一帧都调 `shelfItemForKey(bookKey)`，原来是：

```dart
for (final it in shelf) {
  if (_stableHash(it.book.id) == bookKey) return it;
}
```

一屏二十张卡就是二十趟全表，每本还要现算一次 FNV 哈希。书架几百本时，这
二十趟 × 几百次哈希全发生在同一帧里。`find(book)`（详情页 / 文库页）和
`contains(book)`（详情页判断是否已入架）是同样的形状，只是比的是原始 id。

现在 `AppState` 里有一张惰性的 `bookKey → ShelfItem` 表（`_keyIndexOrBuild`），
三个入口共用它，O(1)。索引在**任何书架变更**时置空，下次读到才重建：

- `save()` / `saveSoon()` / `_saveSoonQuiet()` 三个落盘出口统一调
  `_invalidateShelfIndex()`；
- `ensureToc()` 里那条不经过落盘、直接 `notifyListeners()` 的路径也补了一次。

这里特意没挂在 `notifyListeners()` 上：静默进度回写（`touch(notify: false)`）
根本不会发通知，挂在通知上就会留下一份**永不失效的旧引用**。回归测试
`test/shelf_index_test.dart` 正是钉这一点——加书能查到、删书立刻查不到、
`touch(notify:false)` 改完进度后索引给出的是**新**条目。

**② 下载页展开分组：几千章不再一次性建行**

`_groupCard` 展开时原来是 `for (var i = 0; i < g.chapters.length; i++) _chapterRow`，
一本书把几千章全下过的话，展开的瞬间就是几千个 widget 一起建（与 v1.23.85
修的三种长目录同源）。现在章数 > 12 改用 `ListView.builder` + 固定高度
380dp 的内部滚动，只建视口附近那几行；≤ 12 章仍平铺，保证小分组高度精确、
不出现多余空白。

同时把每帧新建的临时列表都去掉了：`_groupCard` 里
`g.chapters.map((c) => c.path).toList()` 只是为了数选中数，改成一次 for 计数；
全选判定的 `_allPaths.length`（每帧展开一整张新列表）改成只数总数的
`_allPathCount`。

**③ 书签页按原始 id 反查**

书签/划线存的是 `Book.id`（不是哈希），原先在 `_itemOf` 里线性扫书架。新增
`shelfItemForId(bookId)` 复用另一张 `Book.id → ShelfItem` 惰性表，同样随书架
变更失效。

静态分析 0 error / 0 warning；全量 859 测试通过（1 skip，另有 1 条软光栅
`glass_shader_test` 偶发，单跑必过 —— 与改动无关，属既有环境波动）。
arm64 包 versionName 1.23.86 / versionCode 143。

## 2.52 v1.23.87：启动检查不再重建二三十遍书架，统计口径对齐

**① `applyShelfCheck` / `markShelfChecked` 明明写着「走防抖」，实际每次都通知**

这两个方法的注释一直在说「一次检查会连着回写二三十本，`save()` 每本书都
`notifyListeners()`，启动后那几秒正好是用户第一次滑书架，二十次写盘就是
二十次卡顿」。可它们调的是 `saveSoon()` —— 防抖只合并了**写盘**，通知是
**立刻**发的。于是冷启动检查期间，书架页（keepAlive 在 PageView 里）被
重建二三十遍、排序也跑二三十遍，正压在用户第一次滑动的那一刻。

现在两者改走 `_saveSoonQuiet()`（只落盘不通知），整轮检查由 `ShelfSync.runOnce`
收尾时调一次新加的 `flushShelfCheckNotices()`。语义没变：界面在这一轮里看到
的是「上一次」的连载状态与检查时间，检查完一次性刷到最新。失败路径同理——
`checkedAt` 变了但界面看不出差别，没必要为它重建。

**② 设置页：每次 `app` 通知都立刻 `setState` 重建整页**

设置页常驻 `IndexedStack`。原来 `_onAppChanged` 里第一句就是 `setState(() {})`，
而 `app` 在阅读时每 900ms 有一次静默进度、勾选排序连着几下也各通知一次 ——
每次都是整页重建（书架行、书签行、缓存数字全重算）。现在**整页重建也并进
那 400ms 防抖**里，和缓存统计共用同一把定时器，连续操作只重建一次。

**③ 设置页「下载」一行的数字和下载管理页对不上**

`_calcCache` 只数了章节 `.txt` + 漫画 + 文献，漏了两块实际占用：
图片章的整页 PNG（`chapters/img/<key>_<i>/`，一章一目录）与朗读音频。
新增 `AppState.chapterImageCacheStat()`（先收齐 PNG 再分批 64 并发 stat，
和 `listCache` 同一套写法）并进统计。另外它原来在 `cacheDir == null` 时
直接 `return` —— 只下过漫画/文献、从没下过小说的新用户，「下载」永远显示
0 项；现在改成跳过这一段、其余照常统计，并包了 `try/finally`，
任何一块失败都不会把 `_calcBusy` 卡死。

**④ 下载管理页 `_load()` 四趟目录 IO 串行 → 并发**

`listCache` / `listComicCache` / `listFiles` / `audioCacheBytes` 互不依赖，
原来是四个 `await` 排队，四趟都是目录遍历，加起来就是进页面转圈的大头。
改 `Future.wait` 并发，墙钟时间取最慢那一趟。

静态分析 0 error / 0 warning；全量 861 测试通过（1 skip；`glass_shader_test`
并行偶发、单跑必过，既有环境波动）。新增 `test/image_cache_stat_test.dart`
2 条。arm64 包 versionName 1.23.87 / versionCode 144。

## 2.53 v1.23.88：书架滑动封面解码真正过闸（三个漏洞）

用户报「书架还是滑动的时候加载封面很卡，掉帧」。§2.42 的预取、§2.44 的
`CoverScrollGate` / `CoverDecodeGate` 两层闸门都在，问题出在**闸门本身有洞**
—— 有三条解码路径根本没走闸门，或者走了也被轮询的空窗漏过去。

先说清楚一个**排查后排除**的怀疑：`_warmLoop` 里
`precacheImage(ResizeImage(MemoryImage(bytes), width: w))` 与 `Cover.build` 里
`Image.memory(..., cacheWidth: coverDecodeWidth(w, dpr))` 是不是同一个 imageCache
key？答案是**是**。`Image.memory` 内部就是
`ResizeImage.resizeIfNeeded(cacheWidth, null, MemoryImage(bytes))` →
`ResizeImage(provider, width: w, height: null)`，`policy` / `allowUpscaling` 都取
默认值，与预取端逐字段相等；`_shelfCellWidth()` 也与 `SliverGridDelegateWithMax
CrossAxisExtent` 的真实列宽（含横屏 6 列分支）逐位一致。所以预取并没有白做。
真正的毛病在下面三处。

**① `peek()` 命中快路径完全绕过解码闸门（主因）**

`_CoverState._kick()` 命中 `CoverStore.peek()` 时一直是「拿到字节 → `setState`
出图」就完事，没占 `CoverDecodeGate` 名额。可事实是：**`peek()` 只保证压缩字节
在内存里，不解码**——真正的解码发生在 `Image.memory` 挂上、`_ImageState` 拉流时，
而这一路跟闸门毫无关系。于是滚回一屏、`peek()` 十几张全部命中时，十几次解码在
一两帧里一起落地，`CoverDecodeGate` 形同虚设，掉帧照旧。

现在快路径也必须先 `tryAcquire()` 一个名额：抢到才同步出图（名额在首帧
`frameBuilder` 里归还，和原来 `_load` 的归还口径一致），抢不到就走 `_load` 排队，
绝不把突发解码摊回滚动帧上。新增的 `CoverDecodeGate.tryAcquire()` 是非阻塞版，
满了返回 false、不入队。

**② 预取 `precacheImage` 不占名额，且用 40ms 轮询等 `active == 0`**

`_warmLoop` 原来等到 `CoverDecodeGate.active == 0` 就裸调 `precacheImage` ——
但 `precacheImage` 本身就是一次完整解码，却不碰闸门；再加上 `_waitFor` 是
40ms 轮询，「看到 0 → 真正开始 decode」之间隔着一整个 poll 间隔，随时可能滚上来
一张可见封面，两边撞在同一个 2 名额闸门上，`_active` 甚至会被顶到 3。

现在：`_waitFor` 改**事件驱动**（监听 `CoverScrollGate.busy` 与新增的
`CoverDecodeGate.activeNotifier`，状态一变立刻醒来，窗口缩到微任务级；保留一条
60ms periodic 兜底 + 20s 超时）；`precacheImage` 前后用 `_acquireSlot()` 抢/还
一个名额。顺带把名额只包住**解码**、不包住 `CoverStore.load()` 的读盘 / 联网——
网络可能几百毫秒到几秒，占着两个名额之一会把屏幕上的封面全堵死；预取改成「先把
字节流水线备好（不占名额），再抢名额解码」。

**③ 删掉「屏幕在解码就整条让位」的硬闸，改由名额本身保证互斥**

原来 `_warmLoop` 有一条 `if (active > 0) 等 active == 0`：它会把预取（连字节读取）
一起卡住，滚停后要一张张等可见封面全解完才动。既然 ② 已经让解码必须抢名额，
这条硬闸就多余了，而且拖慢字节预取。删掉，预取在有余额时与可见封面**共享**名额
（各占其一），没有余额就等——语义更准，且不再空等。

**④ 每个书架格子套 `RepaintBoundary`**

封面向各自格子 `setState` 时，若没有重绘边界，`RenderSliverGrid` 的
`_needsPaint` 会让整个 sliver 区域（一屏十几格）重新 record 进一个新 layer 再
raster。滚动时封面陆续落地，这一层把成本从「每来一张刷一片」降到「每来一张刷
一格」。网格与列表两种模式都加了（key 仍在最外层，`findChildIndexCallback` 照常
按 `shelf:<bookId>` 搬 element）。

静态分析 0 error / 0 warning；全量 862 通过（1 skip；`glass_shader_test` 并行
偶发、单跑必过，既有环境波动，与本轮无关）。`test/cover_gate_test.dart` 新增 2 条
（`tryAcquire` 满了返回 false 且不占名额；`activeNotifier` 与占用数同步）。
arm64 包 versionName 1.23.88 / versionCode 145。

## 2.54 v1.23.89：详情页每帧现算收敛 + 漫画批量缓存进度节流

继续按「不改功能、只找每帧白做」的路子。这一轮扫完阅读页 / 漫画页 / 搜索页
后，确认它们的关键路径都已经有缓存（阅读页段落 widget 按签名缓存并短路
`updateChild`、漫画页底边坐标表按签名缓存、搜索联想有防抖、下载对话框的
进度通知本来就走 `shouldNotifyProgress` 节流），真正的漏洞集中在**详情页**。

**① `_plainIntro` 每次 build 都把整段简介重解析一遍**

`_header()` 里 `_plainIntro(_book.intro)` 是每次 build 都调的，而它内部有
8 个 `replaceAll` + 一次 `split/map/where/join`，且**每个 `RegExp` 都在函数体
里现建**（每次 build 重编译）。实测 1200 字的简介一次约 **106µs**——比想象中
贵得多（同规模列表复制才 30µs）。详情页开着时，展开简介、切正倒序、下载进度
每一下 `setState` 都白跑一遍。

现在：4 个正则提成顶层 `final`（只编译一次），解析结果按输入串 identity 缓存
（简介在页面生命周期内不变，换书 / 换源才会变）。命中缓存后一次 build 省掉
100µs 量级的纯 CPU。

**② `_chapters.reversed.toList()` 每次 build 复制整表**

倒序目录原本每帧 `_chapters.reversed.toList()`，3000 章一次约 30µs（3000 个
元素 + 新 List 分配）。`_chapters` 只在 `_load()` / `_switchSource()` 里整体换
新实例，所以按 identity 记忆化。单看不大，但和 ① 同属「每帧白做」，一并清掉。

**③ `_header()` 的 `RegExp(r'[,，]')` 每次 build 现编译**

标签分隔用的正则，提取成顶层 `_kTagSep`。

**④ 漫画「缓存整本」每下完一话就整页 setState**

`_cacheAll` 的漫画分支 `setState(() => _cacheDone = _cacheDone + 1)` 是每话一次：
几百话的书 = 几百次整页重建（连目录 `SliverList` 一起重排）。小说这条路走的是
下载对话框，那边 `OfflineCenter._emit` 本来就有 `shouldNotifyProgress` 节流；
漫画这条路漏了，现在补上同样的口径——进度更新压到最多 10Hz（计数用独立的
`finished` 累计，节流只决定「何时刷屏」，不会漏数），收尾再强制一次。

静态分析 0 error / 0 warning；全量 862 通过（1 skip；`glass_shader_test` 并行
偶发、单跑必过，既有环境波动）。arm64 包 versionName 1.23.89 / versionCode 146。

## 2.55 v1.23.90：state.json 编码搬进后台 isolate + 漫画封面进入动画

**① 落盘序列化搬离 UI 线程（`lib/data/app_state.dart`）**

`_writeNow()` 里 `jsonEncode(map)` 是同步的，直接跑在 UI 线程。实测 400 本带
简介的书架 `state.json` 有 **455 KB**，单次 `jsonEncode` **5.23ms**，占一帧
（16.7ms）的 31%——阅读时每 900ms 一次的静默进度回写、加书 / 改排序，都会在
主线程上啃掉三分之一帧预算。map 构造（`e.toJson()`）留在主线程只要 1.3ms，
真正贵的是字符串化。

改为新增 `_encodeState()`：map 照旧在主线程建，`jsonEncode` 交给
`Isolate.run(() => jsonEncode(map))` 在后台核上跑，UI 线程只 await 一个 Future。
`Isolate.run` 会 fork 并传递闭包，`Map<String, Object?>` 可跨 isolate，安全。
测试环境 / 受限平台 / fork 失败时 `catch` 回退同线程编码，行为与旧版一致。

**② 漫画封面「进入详情页」补上 Hero 进场动画（`lib/ui/manga/manga_detail_page.dart`）**

现象：详情页 → 搜索页退出时封面飞得回去，点进去却没有进场动画、封面直接
出现在左上角。两侧 `Hero(tag: 'manga-cover:<id>')` 一直配对正确，问题在
**详情页首帧没有 Hero**：`_loading == true` 时 build 出来的是整页
`Center(child: CircularProgressIndicator())`。而 `HeroController` 只在 push 后
第一帧收集两边 tag（那一帧把新 route 以 offstage 摆出来量尺寸），此时详情页
还在等网络，`toHeroes` 里找不到这个 tag → manifest 为 null → 不起飞；退出时
详情页早已加载完、Hero 在树里，双向才凑得齐，所以只有退出有动画。

改法不是「另做一份动画」，而是让首帧就按 `brief` 把**骨架**摆出来（封面
Hero 直接落在最终位置 104×146，标题 / 图源取自 brief），数据回来只是原位换
字、Hero 不重挂。于是 Hero 机制自动双向倒放 = 用户要的「搜索页封面划到详情
页空位」。顺带把首屏从「转圈等」变成「骨架秒出」，观感更好。加载中两个按钮
置灰（`onTap: null`）。

新增 `test/manga_hero_entry_test.dart`：断言详情页 `pumpWidget` 后**第一帧**
就带 `manga-cover:424242` 的 Hero、且没有 `CircularProgressIndicator`——这条
测试在旧实现上必挂。

静态分析 0 error / 0 warning；全量 865 通过（1 skip；`glass_shader_test` 并行
偶发、单跑 4 项全过）。arm64 包 versionName 1.23.90 / versionCode 147。

## 2.56 v1.23.91：书架日期解析缓存 + 整数运算，排序与角标提速 20~68 倍

书架每次重建、切换排序、开筛选面板、每格挂角标，都在反复解析同一个日期
字符串（`Book.updateTime`）。这三个基准跑出了真实成本（400 本书）：

```
arrangeShelf(updated)                  14261 µs/次
每格 shelfRunStatusOf + shelfUpdatedAtMs 18579 µs/屏
arrangeShelf(recent)                     615 µs/次
arrangeShelf(带查询)                     278 µs/次
```

**① 日期字符串 → 解析结果加缓存（`_ShelfDateSpec` + `_dateSpecCache`）**

`parseShelfDate` 每次都跑两条 `RegExp.firstMatch`，而同一本书的日期字符串
在整个页面生命周期里一个字都不变。改成先解析成「中间态」：绝对日期
（`2026-11-28`）存 `DateTime`、与 `now` 无关，可原样复用；相对时间
（`3天前` / `昨天`）只存「往前推多少」的 `Duration`，真正的时间每次用当前
`now` 现算。缓存键是原始字符串，上限 4096 条（超了整表清空，这点量级不值得
维护 LRU），解析失败也缓存一个哨兵避免反复重试。

**② `now.subtract(dur)` 是隐藏的时区开销，改用整数运算**

第一版只做缓存，`arrangeShelf(updated)` 从 14.3ms 降到 7.1ms 就降不动了。
继续拆才发现瓶颈根本不在正则：**本地时区的 `DateTime.subtract` 每次要查一次
原生时区偏移，Windows 上实测约 24µs/次**，`3天前` / `昨天` 这类相对时间在
书架上是常客，四百本光这一步就要十几毫秒。新增 `_shelfDateMs()` 直接返回
`millisecondsSinceEpoch`，相对时间用 `now.millisecondsSinceEpoch - rel.inMs`
在整数上减，全程不构造新的 `DateTime`；`shelfRunStatusOf` 的天数差、
`ShelfFilter.hit` 的 staleDays 也一并改成毫秒整数除法。`parseShelfDate` 保留
为兼容包装（单测仍在用），内部转调 `_shelfDateMs`。

**③ 排序比较器不再取 `book.id`，改按位置下标**

`Book.id` 是 `'$sourceUrl|$bookUrl'` 的 getter，每次取号都要拼一次字符串；
原排序用 `Map<String,int>` 拿它当字典键，比较器被调 O(n log n) 次，400 本一次
排序上万次字符串插值。改成 `List<int>.generate` 位置下标排序：既是数组下标
（零成本），也天然给了 `recent`/`updated`/`progress` 需要的稳定兜底
（`a - b` 保留原序）。`title`/`author` 的并列兜底仍用 `book.id`——那两条要的是
「换输入顺序结果一致」的内容稳定，只在真并列时取一次，不在热路径上。

**结果（400 本，均取稳定值）**：

| 场景 | 改前 | 改后 | 提速 |
| --- | --- | --- | --- |
| `arrangeShelf(updated)` | 14261 µs | 727 µs | 19.6× |
| 一屏角标 `shelfRunStatusOf`+`shelfUpdatedAtMs` | 18579 µs | 274 µs | 67.8× |
| `arrangeShelf(recent)` | 615 µs | 321 µs | 1.9× |
| `arrangeShelf(带查询)` | 278 µs | ~197 µs | 1.4× |

新增 `test/shelf_status_test.dart` 的「日期解析缓存」组 5 条：重点钉住
「同一相对字符串换了 `now` 必须跟着变」（缓存绝不能把算出来的绝对时间也缓存
进去，否则页面开着过一夜「昨天」还停在昨天）、绝对日期重复解析稳定、解析失败
被缓存仍返回 null、长串夹日期仍能取到、按更新排序同屏共享一个 `now` 不串味。

静态分析 0 issue；`shelf_status_test` 30 条 + `shelf_view_test` 17 条全过；
全量 869 通过（1 skip；`glass_shader_test` 那条软光栅波动项与本轮无关）。
arm64 包 versionName 1.23.91 / versionCode 148。

## 2.57 v1.23.92：换章不再整章切两遍句；书架筛选不再逐本白算字数兜底

**① 换章时不再无条件重建「句子索引」，并把整章切两遍合并成一遍（`lib/ui/reader_page.dart`）**

`_rebuildSegIndex` 建的是「段落 → 朗读句起始下标」表（`_segStarts`），给听书
高亮用。它原来在**每次换章**都无条件跑，而且为了判「章名要不要当朗读首段」
先把整章每行 `splitForSpeech` 一遍，再为算累加又切一遍——整章切两次句。
实测一章 40~60 行（约 2.4k~3.7k 字）切两遍要 **1.0~1.4ms**，300 行的长章
**7.5ms**，超大导入章（把整本当一章）能到 **80ms+**，全压在换章那一帧。

两处改：

- **判标题不再切整章**：新增 `spokenTitlePrepended`（`lib/tts/split.dart`），
  判据与 `withSpokenTitle` 逐字对齐，但只看首行、不切句。省掉第一遍整章扫描。
  单遍化后 60 行章 1.38ms→0.66ms、1000 行章 24.8ms→11.7ms（约 **省 50%**）。
- **普通阅读根本不建这张表**：`_paragraph` 里 `!_speaking` 直接短路，非听书
  状态从不读 `_segStarts`。`_load` 里改成只有 `fromSpeech || _speaking` 才建；
  开播入口（`_onListenToggle` / `_startFromParagraph` / 恢复会话）都先走
  `_ensureSegIndex()` 补齐。于是**普通换章这一笔开销直接归零**，听书换章也只付
  单遍。

> 踩坑记一笔：一开始直接写 `_titlePrefixed = !firstLineIsTitle(...)`，回归测试
> 用例「标题为空」暴露出它把空标题误判成「要插标题」——`withSpokenTitle` 对空
> 标题其实原样返回，于是 `_segStarts` 会整体偏移一位、高亮全错。所以判据必须
> 用与 `withSpokenTitle` 同源的 `spokenTitlePrepended`（带 `isSpeakable`/空判），
> 不能用 `!firstLineIsTitle`。新增 `test/reader_seg_index_test.dart` 9 条，逐例
> 对比「新判据 ≡ 旧判据（withSpokenTitle 长度差）」，含空标题、纯装饰行、
> 英文标题、contains 命中、空正文等边界。

**② 书架筛选不再逐本求值「字数兜底」（`lib/shelf/shelf_view.dart`）**

`arrangeShelf` 原来把 `fallbackWan: fallbackWan?.call(it)` 写在实参里——**无
条件逐本求值**。而页面永远传了一个 `(it) => app.wordFallbackWan(it.book)`，它
内部是 `_wordFallbackWan[b.id]`，`b.id` 又是 `'$sourceUrl|$bookUrl'` 的拼串
getter。没开「字数筛选」时这些全是白做：实测 400 本一屏 **129µs**（关掉回调
只要 34µs），其中 `book.id` 拼串占 56µs。改成：没有筛选条件时整条 `filter.hit`
都不跑；有筛选但没开字数档时，`fallbackWan` 传 `null` 不求值。改后无字数筛选
时回落到 34µs 基线。

**验证**：静态分析 `reader_page` / `split` 0 issue；全量 **879 通过（1 skip）**。
arm64 包 versionName 1.23.92 / versionCode 149。

## 2.58 v1.23.93：小说封面进入/退出 Hero 动画打通（探索推荐 + 搜书列表）

**起因**：漫画那条线（v1.23.90）已经做到「搜索页点封面 → 详情页封面飞进来」，
用户要求同样一套放大/缩小飞行覆盖到**小说**：探索推荐页的小说 12 本、漫画
12 本，以及搜书页的小说列表 → 详情页。三处封面尺寸都不同（推荐页
`cellW × cellW×1.32`、`BookRow` 62×86、详情页 92×128、漫画详情页 104×146），
正好靠 Hero 自带的 Rect 插值做「放大进入 / 缩小退回」，不用手写 Tween。

**① `DetailPage` 首帧不再整页转圈，封面 Hero 首帧落在最终位置（`lib/ui/detail_page.dart`）**

与 v1.23.90 修漫画详情页同因：`HeroController` 只在 push 后**第一帧**收集两次
路由的 tag（那一帧把 toRoute 以 offstage 摆出来量尺寸）。原来 `_loading` 时
build 出的是 `Center(CircularProgressIndicator)` —— 整棵树里没有 Hero，详情侧
找不到 `book-cover:<id>`，manifest 为 null，进场方向永远配不上对，只有退出有
动画。改成首帧就按 `widget.book` 摆骨架（封面包一层 `Hero` 直接落在 92×128），
作者/来源位置先用 `_SkelLine` 灰线占位、目录段用 `_TocSkeleton` 12 行等高占位；
数据回来只把文字换成真值、目录换成真表，Hero 不重挂。

- tag 用 `widget.book.id` 而**不是** `_book.id`：加载完 `_book` 会换成
  `loadBookInfo` 的新实例，tag 跟着变会「飞行途中换票」，配对失效。
- 新增可选参数 `coverHeroTag`（见 ②③ 的同 tag 冲突说明）。

**② `BookRow` 封面 Hero 改为可选（`lib/ui/widgets.dart`）**

`BookRow` 同时被搜书列表和书架复用。只有搜书列表点进去是 `DetailPage`、需要
配对飞行；书架点进去走阅读器或另一套详情，硬挂同 tag 会有重复风险。所以加可选
`heroTag`（`Object?`），为 null 时不挂 Hero；搜书列表两处调用（输入联想
`_suggestions`、正文结果 `_body`）都传 `book-cover:${book.id}`，封面从
62×86 放大飞到详情页 92×128。

**③ 探索推荐页小说 + 漫画卡片包 Hero，并处理「首页同 tag 冲突」（`lib/ui/recommend_page.dart`）**

发现一个必须绕开的坑：首页是 `PageView`（保持四页常驻），**探索页与搜索页在
同一棵 home 子树里同时挂着**。若两边都用裸 tag `book-cover:<id>`，同一本书同时
出现在推荐和搜索结果里，HeroController 会在 home 子树里发现两个同 tag Hero →
直接 assert 崩。解法：推荐页用带前缀的 tag（`recommend:book-cover:<id>` /
`recommend:manga-cover:<id>`），并把这个 tag 通过 `coverHeroTag` 传给详情页，
两页照单接收即可正常配对；搜索页 / 书架沿用默认裸 tag，home 子树内天然唯一。

另外只把**封面图**包进 Hero、评分角标留在外层——否则那颗小黑药丸会跟着放大
飞过去、落到详情页又突然消失。

`MangaDetailPage` 同样新增 `coverHeroTag`（默认 `manga-cover:<id>`），保证推荐页
漫画卡片点进去也能配对（原先 tag 写死，推荐页传前缀 tag 会配不上）。

**验证**：`test/book_cover_hero_entry_test.dart` 4 条——详情页首帧带默认 tag 的
Hero 且无整页转圈、接受自定义 tag、`BookRow` 按 `heroTag` 决定挂不挂、真实
`Navigator.push` 走一遍飞行不 assert。全量 **883 通过（1 skip）**。arm64 包
versionName 1.23.93 / versionCode 150。

## 2.59 v1.23.94：书架筛选与文本归一化两处热路径提速

**起因**：接着上一轮的性能体检往下量。v1.23.91 已经把书架日期解析改成整数运算，
但这次把 `arrangeShelf` 的四个筛选维度逐个计时，发现 `addedDays` 那一支是**漏网
之鱼**（还是 `DateTime` 版本）；同时搜索联想在每敲一个字时都会把整个书架归一化
一遍，`normalizeBookText` 还是三步各扫一遍的老写法。两处都在用户能直接感知的
路径上（筛选面板每点一下、搜索框每敲一下）。

**① `ShelfFilter.hit` 的 `addedDays` 分支改毫秒整数相减（`lib/shelf/shelf_view.dart`）**

v1.23.91 修 `staleDays` 时只改了一半，`addedDays` 仍是：

```dart
final d = DateTime.fromMillisecondsSinceEpoch(it.addedAt);
if (at.difference(d).inDays < addedDays!) return false;
```

`fromMillisecondsSinceEpoch` 要建一个**带本地时区信息**的 `DateTime`，
`difference().inDays` 再走一次本地时区换算 —— 在 Windows/Dart VM 上单次
**32µs**，400 本一次 **12.8ms**。而筛选面板里改**任一**维度都会重算一遍
`countOf(draft)`，等于每点一下卡十几毫秒。改成：

```dart
final days = (at.millisecondsSinceEpoch - it.addedAt) ~/ 86400000;
```

400 本一次 **4.4µs**（≈2900×）。两边语义一致：`Duration.inDays` 与整数 `~/`
都是向零截断，`addedAt == 0` 的老数据仍走 `it.addedAt > 0` 前置判断保留。

**② `normalizeBookText` 三遍扫描融合成单遍 + 小缓存（`lib/data/book_query.dart`）**

旧实现三步各扫一遍整串：`_width()`（`String.fromCharCodes` + runes 展开）→
`toLowerCase()` → `replaceAll(正则, '')`（正则回溯机）。单串 **2.67µs**；
`relevanceOf` 每本书要归一化书名 + 作者**两次**，`rankBooks` 的去重键又两次，
搜索框每敲一个字就对整个书架（几百本）跑一遍 —— 400 本约 **2.1ms/次**，
连续输入就是连续卡。

现在合并成**单次 runes 遍历**：同一个 rune 上依次判「全角转半角（−0xFEE0）、
全角空格（0x3000 → 0x20）、分隔符丢弃、ASCII 大转小（+0x20）」，直接写进
`StringBuffer`。分隔符判定从正则换成手写 `switch`（`_isBookSpacing`）—— 正则
回溯机的启动成本比逐个 rune 比较还贵，实测慢 3×。

- 单串真算 **2.67µs → 0.41µs（6.5×）**；`relevanceOf × 400` **2.11ms → 0.46ms**。
- 叠加一层容量 8192 的缓存（超限整体清空，不做 LRU）：同一串在「书名|作者」
  拼接、排序打分的多轮比较里会被反复归一化，命中即返回（**75ns/次**）。
- 语义要求与旧实现**逐字等价**，所以 `test/book_query_test.dart` 里直接保留
  了一份旧实现当 oracle 做对拍（全角字母/数字/标点、全角空格、`\s` 全家桶、
  `·・_—–`、中英逗号句号冒号、各种括号书名号、大小写、纯分隔符、空串）。
  不做对拍就会是「某些书突然搜不到」这种静默退化 —— 不报错、只是丢结果。
- 顺手删掉因此失效的 `BookSearch._spacing` 正则；`BookSearch._width` 保留
  （`terms` / `networkWords` 还在用，它只做全角转半角、不删分隔符）。

**③ 基准脚本同步升级（`tool/shelf_arrange_bench.dart`）**

把这两项并进去当长期回归哨兵，并修了脚本自身的两个测量缺陷：

- 原预热只跑 5 次，JIT 没编译透，先测的项报 291µs、后测的同样参数只有 37µs，
  数据没法跨版本比。改成每类 200 次预热。
- 单轮计时会被 GC 打断，改成正反两轮取小值。
- `addedDays` 一项的判据写成「必须和『无筛选』同量级（几十 µs），跑出四位数
  就说明有人写回了 DateTime 版本」。

一项一次性的临时基准（`tool/probe*.dart`）已清理。

**验证**：`test/book_query_test.dart` +9 条（含 38 串新旧实现对拍）、
`test/shelf_status_test.dart` +4 条（恰好 N 天命中 / N-1 天筛掉、61 天 23 小时
不凑整、`addedAt == 0` 无条件保留、未来时间不出现负数入选）。这两个文件共
**45 通过**；全量 **892 通过（1 skip）**。arm64 包
versionName 1.23.94 / versionCode 151。

## 2.60 v1.23.95：封面飞行落地不再闪、占位块不再先出单字

**起因**（用户三条反馈，其实是同一个组件的两个毛病）：
「推荐那里的小说封面移动到详情页那里还要闪一下重新加载」「搜索的小说封面也是，
移动到详情页稳定闪一下」「所有加载小说封面都是先加载那个单字的封面再加载封面图，
有封面就不要加载带字体的封面再加载图片封面了」。

**① 换封面地址时不再清空已解出的图（`lib/ui/widgets.dart`）**

这是「闪一下」的主因。详情页 `_load()` 里的 `loadBookInfo` 会**用书源规则重新
解析封面地址** —— 拿到的那张与列表里预览的往往不是同一个 URL（换个 CDN、
补上尺寸/裁剪参数、规则命中另一张封面）。而 `_CoverState.didUpdateWidget`
原来一发现 `url` 变了就：

```dart
_bytes = null;   // ← 已经解出来、正在显示的那张图被扔掉
_kick();         // ← 走异步重新取 + 重新解码
```

时间线上正好落在 Hero 飞行结束、详情页接管的这一帧：飞行载体（见 ③）里那张
图被清空 → 退回占位块 → 下一帧才出图。用户看到的就是「落地的瞬间闪一下」。

改成**保留旧字节继续画**，新字节到位时再替换（`Image.memory` 的
`gaplessPlayback: true` 本来就会在「新旧 bytes」之间保留上一帧，所以是
旧图 → 新图，中间不空）。同时把「新地址取不到字节」也从「清空退回占位块」
改成「保住旧图」：规则解析出的 CDN 404 / 防盗链时，旧封面是唯一还能显示的东西，
那比「刚才飞行时还有封面、进来变成灰块」好得多。

配套还修了一处会漏名额的隐患：`CoverStore.peek` 解析出的字节若**与当前
`_bytes` 是同一个对象**，`Image.memory` 的 provider 相等性会让 `_ImageState`
判「图没变」而不重新走流，`frameBuilder` 因此不会再触发 —— 那个解码名额就永远
还不回去，攒几次闸门漏光，全应用封面都停在占位块（要重启才好）。现在
`_syncPeek` 先比一次 `identical`，相同就不占名额。

**② 有封面地址时占位块不再写书名首字**

原来占位块固定画 `title.characters.first`，于是每张封面都是「先出个单字、再被
图盖住」—— 就是用户说的「先加载那个单字的封面再加载封面图」。那个字从来没提供
信息（书名就在它旁边，图也就差一两帧）。现在分两态：

- **有 url**（图在路上 / 解码中 / 挂了但地址还在）：只画底色 `surfaceAlt`。
- **无 url**（老数据没封面、抓取失败）：才写字。这时它是这条书唯一的视觉标识。

**③ 顺带确认 Hero 飞行载体为什么用的是详情页那一侧**

`Hero` 的默认 `_defaultHeroFlightShuttleBuilder` 取的是 **`toHero.child`**
（目标路由的子树），也就是说飞行全程画的是详情页里那个 `Cover`，不是列表里那个。
这解释了另外两件事：一是「列表的字节缓存明明命中，落地还是要重新解码」——
两侧 `Cover` 的解码档位不同（列表 62dp → 192 档、详情页 92dp → 288 档，
`coverDecodeWidth` 按显示宽度取档），本来就必须各自解一遍；二是「位置对得上、
只有图片内容闪」—— 因为飞的是同一个 widget，闪的只能是它的字节状态。
①的修法正好对着这一点：不清字节，载体就不空。

**验证**：新增 `test/cover_placeholder_test.dart` 6 条——有地址不写单字、
无地址才写单字、空标题用 `·` 兜底、内存命中首帧直接是 Image（不闪占位块）、
换到取不到字节的新地址仍继续画旧图、换到另一张有效图中间不断图。
全量 **898 通过（1 skip）**。arm64 包
versionName 1.23.95 / versionCode 152。

测试里踩到两个坑，都写进注释了：① `testWidgets` 的顺序体跑在 fake-async 时区，
真实文件 IO 的 Future 在那里永不完成，`await` 直接挂死（必须 `tester.runAsync`）；
② `CoverDecodeGate.release()` 在队列非空时是「名额转手」、`active` 不减，
`while (active > 0)` 清名额会无限循环（第一次挂死 4 分钟），得加上限。

## 2.61 v1.23.96：Hero 飞行的那次解码挪到点击帧

**承接 §2.60**：上一版解决了「落地闪占位块」，但飞行本身仍要**真解一张图**。
`Hero` 默认飞行载体取 `toHero.child`（详情页那侧），详情页封面按 92dp（漫画
104dp）取档、列表按 62dp 取档，`imageCache` 的 key 带 `cacheWidth` —— 两侧不
共用。于是一趟飞行里必有一次真实解码，占着两枚解码名额中的一枚、吃动画帧预算，
落地那一下最容易看出顿。

**做法**：`lib/ui/widgets.dart` 新增 `prefetchHeroCover(context, url, targetWidth)`，
在**点击瞬间**（手指还没抬、路由还没推）用 `CoverStore.peek` 拿到现成字节，按目标
档位 `precacheImage(ResizeImage(MemoryImage(bytes), width: px), context)`。飞行开始
时缓存已命中，整段动画零解码。三个边界都直接放弃，不让预解变成新负担：

- 字节不在内存里：不去下载，详情页走自己的正常取图流程；
- 空 url / `file://` 本地封面：没有可预解的字节；
- 解码名额满（两个都在解可见封面）：立刻返回，**绝不抢可见封面的名额**。

详情页尺寸抽成 `kBookDetailCoverWidth(92)` / `kMangaDetailCoverWidth(104)`，
详情页布局与预解共用同一组常量；只改一边的话档位对不上，预解就白做。
五个入口都接上了：探索推荐页小说/漫画、搜书输入联想的小说行、搜书正文结果行、
搜索页漫画卡、漫画书城卡。

**验证**：新增 `test/cover_hero_prefetch_test.dart` 5 条——目标档位进 `imageCache`
且名额不漏、预的确实是 288 档而不是列表的 192 档、内存无字节时不下载不占名额、
空 url 与本地文件跳过、名额满时放弃预解。全量 **903 通过（1 skip）**。
arm64 包 versionName 1.23.96 / versionCode 153。

## 2.62 v1.23.97：飞行载体改用裸 MemoryImage + Dock 收小留白

**承接 §2.61**：预解把解码挪到了点击帧，但「飞到了又闪一下」还在。用户描述把方向
指准了——**动画已经落位之后才闪**，不是飞行途中。查 `heroes.dart` 的
`_defaultHeroFlightShuttleBuilder`，它 `return ... child: toHero.child`：整段飞行画的
是**详情页那一个 `Cover`**。于是真正的原因不在解码时机，在 `imageCache` 的 key：

- 列表 `Cover` 62dp × dpr3 = 186 → `coverDecodeWidth` 取到 **192 档**；
- 详情页 92dp × dpr3 = 276 → **288 档**；
- `Image.memory(cacheWidth:)` 会被包成 `ResizeImage`，key 是
  `ResizeImageKey(providerKey, policy, width, height, allowUpscaling)` —— 两个 key
  不同名，**同一份字节就是两个 imageCache 条目**，必须各解一遍。

所以 `endFlight()` 让详情页 `Cover` 从占位恢复构建的那一帧，288 档的纹理还没上屏，
观感就是「停在那里之后又亮一次」。

**做法一：飞行全程只画裸 `MemoryImage`。** `lib/ui/widgets.dart` 新增
`heroFlightCover(context, animation, flightDirection, fromHeroContext, toHeroContext)`，
作为 `heroFlightBuilder` 挂到两侧的 `Hero` 上（`Hero` 的优先级是
`toHero.flightShuttleBuilder ?? fromHero.flightShuttleBuilder ?? 控制器默认`，挂详情页
那侧就够，两侧同挂无害）。它从 `toHeroContext.widget as Hero` 取出
`ClipRRect → Cover` 的子树，用 `CoverStore.peek(url)` 的同一份字节对象建
`Image.memory(bytes, fit: BoxFit.cover)` —— **不带 `cacheWidth`**，于是 provider 就是裸
`MemoryImage`，与列表侧 `_CoverState` 走「内存命中」时用的是同一个 provider
对象，两侧共用**一个** imageCache 条目。飞行结束详情页 `Cover` 恢复构建时，这个条目
已经解好，落地那帧直接出图。原 `ClipRRect` 的圆角照搬；没有 `ClipRRect` 走
`ClipPath(Ios27Radii.clipper(...))`。字节不在内存 / 子树不是 `Cover` → 原样返回
`hero.child`，不制造新的解码。

**做法二：`Cover` 永不退回灰块。** `_CoverState` 加 `Uint8List? _pendingBytes` ——
内存里已有字节、但这一帧没抢到解码名额（或正处于滚动挂起）时记下来，`build` 里
`_bytes == null` 先画这张过渡图，而不是占位块。

**做法三：预解不再过解码闸门。** §2.61 的 `prefetchHeroCover` 原先 `tryAcquire` /
`release`，但 `precacheImage` 本身走 `ImageCache` 正常路径、不经过 `CoverDecodeGate`。
一旦因为名额满就跳过预解，正好撞上「落地现解」——现在照常预解，只是不占名额、也不还
名额。`test/cover_hero_prefetch_test.dart` 里原先那条「名额满了就放弃预解」因此改写为
「名额被占满时也照常预解，`CoverDecodeGate.active` 保持 2」。

**Dock 尺寸 ×14/15 与底部留白。** 用户要求「Dock 栏跟上面的水滴缩小原来的
1/15」——`DockGlass` 与 `_GlassDockState` 里两份同值私有常量全部同比缩放：
`barHeight 63.84 → 59.584`、`innerHeight 55.86 → 52.136`、`pad 3.992 → 3.726`、
`growPx 15.96 → 14.896`、`lensScale 1.1 → 1.02667`、`lensHeight 61.6 → 57.493`；
`lensHeight < barHeight`（水滴不出栏）与 `lensHeight > innerHeight`（水滴盖过内层）
两条观感约束仍成立。`PageChrome.bottomInsetOf` 随之从 72 收到 70。

接着用户又提「Dock 栏不用完全贴到底部，留一点空间」：`lib/ui/shell.dart` 的
`Positioned(bottom: 8 + safeBottom)` 改为 **16**，`bottomInsetOf` 从 70 回到 **78**
（= 16 + 59.58 + 约 2dp），最后一行内容仍停在 Dock 上方一点点。两处注释里的推导文字
同步改写。

**验证**：新增 `test/hero_flight_cover_test.dart` 4 条——①飞行载体的 provider 是裸
`MemoryImage`（无 `ResizeImage` 包装）且 `fit == BoxFit.cover`；②内存无字节时
`same(hero.child)` 原样返回；③`Hero → ClipRRect → Cover` 也能拆出且 `ClipRRect` 仍在；
④名额满时 `Cover` 画过渡图（`find.byType(Image)` 有、书名文字没有）。
`test/ios_dock_test.dart` 14 条、`test/dock_tablet_test.dart` 11 条全部按 ×14/15 同比
（后者硬编码的 `63.84` 改为读 `DockGlass.barHeight`）。全量 **907 通过（1 skip）**。
arm64 包 versionName 1.23.97 / versionCode 154。

## 2.63 v1.23.98：Dock 全面对齐 demo（大小 / 形变 / 位置）

**触发**：用户给了 `LiquidDockDemo.apk` 与 `液态玻璃Dock栏完美复刻指南.md`，原话是
「我现在的包的 dock 大小和数据太难看了，把原来的这个 demo 的 dock 大小形变位置
当作范本，我的 dock 栏按照这个来」。所以本轮不再自己调数值，**一切以 demo 为唯一
基准**，包括之前几轮反复微调出来那一套（59.584 / 52.136 / 1.02667 / 78÷56 之外的
自选值）全部作废。

**真正的病根不是数值，是宽度的来源。** 我先去读 demo 源码而不是先看截图：
`MiuixLiquidBottomBar` 的外观是 `Modifier.width(IntrinsicSize.Min)`，每个 Tab 是
`Modifier.widthIn(min = 76.dp)` —— 整条胶囊的宽度由**内容撑开**，不是撑满父容器：
4 格 × 76 + `padding(4)` × 2 = **312dp**。而我方 `shell.dart` 一直是
`Positioned(left: 16, right: 16)`，宽度 = 屏宽 − 32，在 1080 宽的机器上接近满宽。
量了 demo 截图 `liquiddock_api30.png`（1920×1080）：胶囊上下边 y≈936 / y≈1064 →
128px = 64dp@2x；左右 x≈738..1200 → 462px ≈ 231dp（3 格 × 76 + 8 = 236，吻合）。
也就是说 demo 的 Dock 只占屏宽 **约 24%**，我方当时近 100%。这一条不改，光调
64/56 那几个数字观感不会有任何变化。

**① 宽度改内容定宽。** `lib/core/layout.dart` 新增 `dockTabMinWidth = 76` 与
`dockWidthFor(available, {tabs = 4}) => min(available, tabs × 76 + 8)`；
`dockMaxWidth = 400` 保留作上限语义。`shell.dart` 改为 `Positioned(left: 12,
right: 12)` + `Center` + `ConstrainedBox(maxWidth: Layout.dockWidthFor(屏宽 − 24,
tabs: 4))` —— 12/12 是给「小于 312dp 的窄屏」留的兜底，正常手机上 `maxWidth`
先撞到 312，胶囊由 `Center` 居中。

**② 几何 / 图标 / 字号回 demo。** `DockGlass` 整类重写成 demo 原值，不再等比缩放：
`barHeight 59.584 → 64`、`innerHeight 52.136 → 56`、`pad 3.726 → 4`、
`growPx 14.896 → 16`、`pressedScale` 改回 `78f/56f = 1.392857`、`lensScale
1.02667 → 1`（demo 滑块与格子等宽）、`lensHeight = innerHeight`。`_GlassDockState`
里那份同值私有常量全部改成引用 `DockGlass.*`，以后只有一处可改。图标
`27.93 → 24`（demo `Icon(size = 24.dp)`）、图标与文字间距 `2 → 1`、字号
`11.97 → 11`、行高 `1.1 → 1`。

**③ 容器与滑块的光学照抄 §5 参数表。** 容器 `GlassSurface` 四项：
`radius = barHeight/2`、`effects = [GlassVibrancy(), GlassBlur(4)]`（原来只有
`GlassBlur(8)` —— demo 是 blur 4dp 叠 saturation 1.5，磨砂更薄、颜色更透）、
`refractionHeight / Amount = 24 / 24`（原来两项都是 0，所以 demo 胶囊本身也有一圈
透镜边，我方没有）、高光 `white 0.12 / alpha 0.75 / angle −45° / backFill 0.4 /
width 0.5`、投影 `black alpha = dark ? 0.2 : 0.1` / `blur 10` / `offset zero`。
滑块四笔：表面色 `DockGlass.fill`（10% ↔ 3% 按 p 线性过渡，深色压黑 / 浅色提白）、
`innerShadow(radius = 8×p, black 0.15, alpha = p)`、轮廓光 `white 0.12×p` +
`strokeWidth 1` + `plus`、外投影去掉（demo 滑块没有独立投影）。
`chromaticFor` 改回 demo 的**定值** 0.5（`p <= 0.02` 归零），`pageBandFor`
`5p → 4p`、`pageAmountFor −10p → −8p`、`pageDepthFor 0.06p → 0.04p`。
`depthEffect = 0.167` 的来历是 `lerp(1, 1.2, press)` → `1/(1−0.167) = 1.2005`，
所以图标层内部放大这一位**不能动**。`chromaticAberration` 是定值也不会泛彩虹：
`dispersedCoord = d · grad · intensity`，`d ∝ refractionAmount × progress`，静息
`d = 0` 时色散整项归零。

**④ 弹簧与形变。** 甩动 clamp 回 demo 的 `scaleX /= 1 − clamp(v × 0.75, ±0.2)`、
`scaleY *= 1 − clamp(v × 0.25, ±0.2)`（原 ±0.2182 / ±0.26667）；`snapTo` /
`animateToValue` 的弹簧刚度从 `_spring(1, 260)` 回到 demo 的 `_spring(1, 1000)`
（切换更快、更「脆」）；橡皮筋复位 `ratio 0.5 → 1`（demo `spring(1, 300, 0.5)`
的 ratio 位）。触点高光：半径 `1.5 → 1.2 × minDimension`、径向光斑
`0.15 → 0.12 × p`、整块提亮 `0.08 → 0.06 × p`，`smoothstep(radius, radius×0.5,
dist)`。

**⑤ 底部位置。** `shell.dart` 的 `bottom` 从 `16 + safeBottom` 收到
`12 + safeBottom`，左右同 demo 的 `padding(start = 12, end = 12)`；
`PageChrome.bottomInsetOf` 定在 `padding.bottom + 78`（= 12 下边距 + 64 栏高 +
2dp），最后一行内容停在 Dock 上方 2dp。

**顺手修掉一个真 bug：`glass_highlight.frag` 的 NaN。** 全量跑时「沿 45° 方向有
亮边」这条用例偶发红，报 `Expected: a value greater than <255>, Actual: <255>`
—— 左下角本该是 0、却和右下一样是 255。连着取样 25 次，左下 alpha 在 0 / 255
之间整块跳。根因在 `gradSdRoundedRect` 的分支：

```glsl
return sign(coord) * normalize(max(cornerCoord, 0.0));   // ← 缺 1e-6
```

矩形**正中央那一行** `cornerCoord` 恰好是 `(x, 0)`，`x <= 0` 时
`max(..., 0)` 是零向量，`normalize` 出 NaN，穿到 `pow(max(front, back), falloff)`
之后各后端取值不一（Skia 上表现为整块 alpha 在 0 / 1 之间跳）。`glass_realtime.frag`
同一个函数一直有 `+ vec2(1e-6)` 保护，这个漏了。补上后 40 次取样全部
`LB=0 RB=255`。真机上的症状是「胶囊高光边缘偶发整块消失或整块发白」，比测试里
看起来严重得多。

**测试**。`test/ios_dock_test.dart` 几何用例改判「与 demo 完全一致」
（64 / 56 / 4 / 16 / lensScale 1 / lensHeight == innerHeight / pressedScale
== 78÷56）；水滴最大化用例 `dropH == 78`、`overflow == 7`、`sliver ≈ 5.67`
（`barEdge = 32/(1−0.04)`）；光学用例 `1/(1−0.167)` 用 `closeTo(1.2, 1e-3)`
（精确值 1.20048，不是 1.2）。`test/dock_tablet_test.dart` 复刻 shell 的新结构，
用例改判「内容定宽」：`4×76+8 = 312`、手机 `left ≈ 39`、小屏 320 → 296、
平板 312 / left 356 / right 668、横屏居中、每格 `closeTo(76, 1e-9)`。
`test/layout_test.dart` 的「Dock 定宽」组重写（默认 312、可用宽不足收紧 296/240、
格数 3/5）。`test/glass_glow_test.dart` 的 `0.08 × p` 改 `0.06 × p`。
`test/glass_shader_test.dart` 的「内部放大」用例改判**色带边界位置**而不是单像素
颜色（单点永远贴着带边，浮点一抖就翻带 —— 这才是它历史偶发红的真原因）：
三色带边界在 40 / 80，放 0.25 后「绿→蓝」边界从 ~40 外移到 `60 − 20/0.75 ≈ 33.3`，
断言 `closeTo(60 − 20/0.75, 1.5)` + `lessThan(base − 4)`；中心点不再逐位比较，
改 5×5 块均值差 < 40（正中心落在纹素边界上，双线性会算出 0 / 18 这种半格混色）。

**验证**：`flutter analyze --no-pub lib` 0 error / 0 warning / 143 info；
`flutter test` **909 通过 / 1 skip / 0 fail**（`glass_shader_test` 连跑 8 次全绿）。

## 2.64 v1.23.99：Dock 底距回 demo 8dp、果冻 +1/4、封面一步到位

用户这一轮提了三件事，逐条对应。

**① Dock 底距跟 demo 一模一样。** 上一版把 demo 的 `padding(bottom = 8.dp)` 又
叠了 4dp「呼吸感」变成 12dp —— 用户要求「距离最底部的边缘的数值要跟 demo 一样」，
所以 `shell.dart` 的 `bottom` 从 `12 + safeBottom` 回到 **`8 + safeBottom`**，
`PageChrome.bottomInsetOf` 从 78 收到 **74**（= 8 + 64 + 2dp，最后一行内容仍停在
Dock 上方 2dp）。

**② 果冻效果再夸张 1/4。** `pressedScale` 是倍率，用户要的是**整倍率** ×1.25：

```dart
static const double pressedScale = 78 / 56 * 1.25;  // = 1.741071
```

（中途曾按「只放大超出 1 的那部分」做成 1.491071，用户纠正为「pressedScale
变成 1.741 改手感」，已按整倍率落地。）

水滴放到最大 56 × 1.741071 = **97.5dp**，栏高 64dp，上下各溢出 **16.75dp**
（原 7dp）。溢出变大后「看得见栏边与页面交界」这条约束更宽松 —— 真页面缝从
5.67dp 涨到 15.42dp，而页面层边带 `pageBandFor(1) = 4dp` 不变，仍远小于它。

**③ 封面一步到位，不闪首字。** 拆成三层解决，缺一层都还会闪：

- **区分「加载中」与「真没有」。** `_CoverState` 新增 `_missed`，只在整个
  取字节链路（内存 → 磁盘 → 网络）走完仍为空、或本地文件读不到时置位。
  占位块画首字的条件从 `hasUrl == false` 收紧成 `!hasUrl || _missed`：
  **加载中只画底色**，确认取不到才写字。以前只要「有地址但还没到手」就画
  首字，于是每张封面都是「白底单字 → 被图盖住」——正是用户说的那一闪。
  成功后一并清 `_missed`（换地址重试成功的场合）。

- **打开应用就预热。** 新增 `lib/data/cover_warm.dart`，`main` 在首帧后 900ms
  起一次：按书架顺序、窗口并发 3，把前 60 本的封面字节提前取进 `CoverStore`
  内存（已在内存的跳过）。只取字节不解码 —— 解码档位取决于格子实际像素，
  只有书架自己算得准，在这里硬猜会解出用不上的 imageCache 条目。
  同时顺带回源补最多 8 本「地址已失效」的书（`coverUrl` 为空、或字节怎么都
  取不到）：走 `sources.loadBookInfo` 重新拿封面地址，用现成的
  `app.updateBookMeta` 回写落盘，下次启动就正常了。本地书与文献跳过。

- **预取流水线拆成两段。** 原来 `_warmLoop` 在滚动期**整条停住**（连字节都不
  取），代价是「甩一下停住 → 屏幕上是白块 → 才开始下载+解码」。现在拆成
  ①取字节（读盘/联网，和滚动不争 GPU，滚动期照跑，结果堆进 `_warmDecode`）、
  ②解码（建 codec + 传纹理，才是吃帧的那一段，仍等滚停 + `CoverDecodeGate`）。
  停手那一刻 `peek()` 已有东西，只剩最后一步解码。预取范围也从 3 行扩到
  **6 行** —— 3 行只够盖住稳速下滚，甩快一点就漏到「现取现解」。
  `_warmDecode` 同样封顶 `cols × 6`，换视图时与 `_warmQueue` 一起清。

**顺手把一条历史偶发红修稳定。** `glass_shader_test` 的「沿 45° 方向有亮边」
在上一版改了 NaN 之后仍会偶发失败（约 1/6）。实测发现是**软件光栅整块污染**：
背光象限均值从 109 跳到 165（四角全亮），迎光 210 不动。单点判据更糟 —— 贴着
圆角的 SDF 边界偶尔读到 255。改法和理由：

- 渲染 5 次取「健康」的那一帧，健康判据是左上角（全背光、离圆角 1px）< 40；
- 判据从「绝对差 > 60」改成**比值 `lit / shadow > 1.15`**：健康时 1.93、被污染
  时 1.27，而「迎光更亮」这个相对关系在两种情况下都成立 —— 高光的定义本来
  就是朝向光源一侧更亮，用比值描述才不依赖增益。

14 连跑全绿。

**验证**：`flutter analyze --no-pub lib` 0 error / 0 warning / 145 info（新增
2 条 info 是 `cover_warm.dart` 的既有风格项）；`flutter test` **910 通过 /
1 skip / 0 fail**。

## 2.65 v1.23.100：Dock 容器补上真正的折射、全部折射受高级材质约束

用户两句话：「dock栏也有折射效果，跟水滴的折射效果相同，在白色模糊的基础下加
一层折射，不是简单模糊，那个折射就是水滴对图标 dock栏 底下内容的那个折射效果」；
「所有折射只在开启高级材质后开启」。

**根因不是缺参数，是坐标系算错了。** Dock 容器从 v1.23.98 起就写着
`refractionHeight: 24, refractionAmount: 24`（就是 demo 的 `lens(24.dp, 24.dp)`），
但 `glass_realtime.frag` 把 `ImageFilter.shader` 下**引擎注入的 `uSize` 当成玻璃
自身尺寸** —— 那个值是输入纹理尺寸，而 `BackdropFilter` 的输入是**一整帧背景**，
所以它是整屏。于是：

```
centeredCoord = coord − 屏幕中心
sd（圆角矩形 SDF）恒为正  →  if (sd >= 0) 直接 sampleAt(coord) return
```

**整块玻璃永远走 pass-through**，一行都没折。用户看到的「只有一层白色模糊」就是
这个 —— 参数在、效果没跑。`glass_drop.frag` 早就按「纹理绝对坐标」的约定在写
（`uOrigin` 用屏幕物理像素），只有 `glass_realtime.frag` 这一路没跟上。

**修法：把玻璃矩形也传进去，SDF 相对玻璃算、采样坐标仍是纹理绝对坐标。**

- `glass_realtime.frag`：新增 `uOrigin`（槽位 11,12）、`uLens`（13,14），
  都是物理像素。`uLens <= 0` 时**退回旧行为**（整块纹理就是玻璃），没接入
  矩形的调用点渲染结果与本改动之前逐像素一致。
- `centeredCoord = coord − uOrigin − halfSize`；内部放大那一步的采样坐标要
  加回玻璃中心（`uOrigin + halfSize`），不能只用 `halfSize`，否则一开
  `depthEffect` 整块内容会偏移到半个屏幕外。
- `glass_surface.dart` 新增 `_glassRect()`：用 `localToGlobal` 取左上角、再把
  `size.bottomRight` 也换到全局，**两个角一比**得到屏幕上的实际矩形 ——
  Dock 按下时整条走 `Transform.scale`，布局尺寸不含缩放，只有这么算才跟得上。
  取不到 render box（首帧 / 测试无布局）返回 null，传 0 退回旧行为，不画错也不崩。
  矩形进了滤镜缓存签名，缩放一变就重建链。

**所有折射只在「高级材质」开启后生效。** 容器那层本来就被
`GlassSurface._buildFilter()` 的 `if (!GlassQuality.advanced && !forceAdvanced)`
挡住（退回纯高斯），漏的是选择器：

- `_refractionOn => GlassQuality.advanced`，选择器的 `glass_water`（图标）与
  `glass_drop`（页面）两层都按它判；
- **图标挖洞必须同一个判据** —— 挖洞是为水膜让位的，省电档不画水膜，挖了洞
  没人补回来，那一格会直接空掉。这是这次连带的隐患，一起封死；
- `GlassDock` 监听 `GlassQuality.revision`，开关一拨立刻重绘，不用等下次按下。

关掉高级材质时 Dock 的语义回到 demo 的 `refractionHeight <= 0` 分支：只留表面色
/ 轮廓光 / 内阴影 + 4dp 高斯，不折任何内容。

**验证**：新增 3 条着色器用例，其中一条直接锁死这个 bug —— 400×400 的「屏幕」
里放一块 200×80 的玻璃，断言「玻璃边缘的边带被折弯（灰度差 > 3）」、
「玻璃矩形外逐像素不变（差 == 0）」、「中心不被搬动」；另一条锁「`uLens = 0`
时保持旧行为」；第三条把 0..14 槽位全填一遍真渲染，防 `setFloat` 下标错位
（越界在 release 直接崩、编译期不报）。**反向验证过**：把 shader 改回
`hasRect = false`（即旧行为），新用例立刻红在「边带必须被折弯」上、实测差值
正好 `0`，确认它抓得住。

`flutter analyze --no-pub lib` 0 error / 0 warning；全量 `flutter test` 结果见 §4。

## 2.66 v1.23.100（第二轮）：折射跟着放大、果冻回 1.23.99 再 +10%

用户三条，都是对上一轮实机观感的纠正：

**①「dock栏本身存在折射，放大的话折射跟着放大」。**
容器那 24dp 的透镜边带原来是**固定值**：Dock 按下整条被 `Transform.scale`
放大到 1.02×，玻璃变大而边带还是 24dp，边带相对整块玻璃变薄，观感从「一整块
厚玻璃」退成「薄薄一层膜」。

改法是让边带与缩放同比例：

- `GlassSurface` 新增 `lensScale`（`ValueListenable<double>`）。用
  `ValueListenableBuilder` 包住整棵子树 —— 容器那棵树是**缓存着建**的
  （每帧重建会连带重建一堆 Paint），必须靠这个通知让它自己重算滤镜链。
- `_buildFilter()` 里半径 / 折射高度 / 折射位移一律先乘缩放比再乘 dpr：
  `r = radius × s × dpr`、`height = refractionHeight × s × dpr`、
  `amount = -refractionAmount × s × dpr`。缩放比进滤镜缓存签名。
- Dock 侧在 `_onTick`（动画 tick，不是 build —— 在 build 里改值会让子树同帧
  被标脏）写 `_lensScale.value = growFor(...)`。`ValueNotifier` 值相等不通知，
  静息与匀速拖动期间一次都不会重建。
- 没有外部驱动时退回渲染树反推（`localToGlobal` 两个角求缩放比），
  取宽高较小的那个，脏值钳到 `1..3`。

**②③「水滴大小跟放大缩小动画改回 1.23.99 样式，最大的大小改回 1.23.99」+
「加大形变效果，在 1.23.99 的基础上变为原来的 1.1 倍」。**

口径统一到「形变量只作用在超出 1 的那部分」：

```dart
static const double pressedScale = 1 + (78 / 56 - 1) * 1.25 * 1.1;  // = 1.540179
```

| 版本 | 形变量 | 倍率 | 水滴最大 | 上下各溢出 |
| --- | --- | --- | --- | --- |
| demo | +0.392857 | 1.392857 | 78dp | 7dp |
| 1.23.99 | ×1.25 | 1.491071 | 83.5dp | 9.75dp |
| v1.23.100（本轮） | ×1.25 再 ×1.1 | 1.540179 | 86.25dp | 11.125dp |
| ~~上一轮已作废~~ | ~~整倍率 ×1.25~~ | ~~1.741071~~ | ~~97.5dp~~ | ~~16.75dp~~ |

**「果冻速度变快了」不是弹簧变了，是幅度变了。** 弹簧参数（`_spring(0.6, 250)`
/ `_spring(0.7, 250)`）从 v1.23.98 起一字未动；上一轮把幅度从 Δ0.491 抬到
Δ0.741，同一个弹簧追更大的距离，速度自然快 1.5 倍。幅度回到 Δ0.540 后，
比 1.23.99 只快 10%，观感就回来了。

**顺手修稳定一条历史偶发红。** `glass_shader_test` 的「内部放大」与「实时背景
着色器可编译」两条，根因是**软件光栅下片元着色器的 uniform 偶尔不生效**
（探针实测约 1/5 帧整帧等于上一帧、`identical=true`；新建实例只渲染一次时稳定
正确）。新增 `_renderChanged(before/after/changed/tries)` 通用重试：多渲染几次，
取「差异确实出现」的那一组。五条着色器用例统一走它，10 连跑 + 5 轮全量全绿。

**验证**：`flutter analyze --no-pub lib` 0 error / 0 warning；全量见 §4。

## 2.67 v1.24.0：封面「只取一次图、一直留在书架」+ 详情页落地不再换图闪

用户三条（从 v1.23.100 交付后连着说，最后一条定调）：

> 「小说封面进入，小说详情页封面还是闪，动画到达位置了就到达位置了」
> 「书架真的太卡了，封面老是重新加载，去到别的页面，返回书架，重新加载封面就卡，渲染一次封面就够了，不要重复加载」
> 「书架每一次滑动都是从书源实时抓图片的吗，还是保存在缓存里面」（→ 答：三层缓存）
> 「**只取一次图，一直保存在书架里面，不要每次打开都重新取图**」

排查结论：书架封面本来就走三层缓存（`CoverStore` 字节内存 LRU + `files/covers/`
磁盘 + Flutter `imageCache` 位图），**不是每次滑动都抓图**。但有四个口子在偷偷
破坏「只取一次」，逐个堵掉：

**① 详情页 `_load` 用书源重新解析的封面地址覆盖书架地址（最气人的一个）。**
`loadBookInfo` 按书源规则解析出的 `coverUrl` 与书架里当初抓到的**往往不是同一个
字符串**（换 CDN、补 `?w=..` 尺寸参数）。`updateBookMeta(info)` 一覆盖，返回书架
时整屏 `Cover` 的 url 全变 → 每格 `didUpdateWidget` 重新取字节 + 重新解码 → 卡。
改：`AppState.updateBookMeta` **已有封面就守着不被覆盖**，只有原本没有才补新地址；
且元信息一字未变时直接 `return`，不再白 `save()`（`save` 会 `notifyListeners`，
书架整页重建）。

**② 冷启动第一点就闪。** 书架 `_open()` 跳详情页时**没调 `prefetchHeroCover`**
（搜索页 / 推荐页都调了），最常走的入口反而漏了。补上；并给 `CoverStore` 加一条
纯磁盘直读 `diskPeek`（读到顺手进内存，**绝不联网**），`prefetchHeroCover` 内存
没命中时回落到它 —— 冷启动内存是空的，但磁盘上早钉住了，读出来即可预解。

**③ 详情页自己也在换图。** `_load` 完成 `_book = info` 后，`Cover` 的 url 变成
书源解析的新地址，Hero 落地那帧去解一个全新 key。改：`_load` 里**已有封面就沿用
列表飞进来的那张**（`display = keepCover.isNotEmpty ? _book : info`），配合同一层
imageCache 的落地那帧零解码 —— 「动画到达位置了就到达位置了」。

**④ 磁盘 LRU 淘汰 + 每次启动回源。** 磁盘上限 64MB，书架封面和搜索/推荐临时
封面一视同仁按 mtime 淘汰，书一多就把书架老封面挤掉；`cover_warm` 的「回源补地址」
用 `peek()`（只看内存）判断，冷启动内存必空 → 对最多 8 本**真的联网**抓详情。
改：

- `CoverStore` 新增 **`pin`（钉住）**：书架在 build 里把当前全量封面地址交给它，
  钉住的磁盘文件**永不参与 LRU 淘汰**（`_prune` 用一次算好的 `pinnedNames` 跳过）。
  增量 diff，key 集合没变就是一次 Set 比较。
- 新增 `hasDisk` / `diskPeek`（纯本地，几微秒）；`cover_warm` 回源判断改成
  **内存命中 || 磁盘已有 → 直接跳过**，不再为已有图的书联网。
- 磁盘预算 64MB → **160MB**（钉住的封面无上限，够 1000+ 本书架）。

净效果：书架封面**落盘一次就一直在**，滑动 / 切页 / 冷启动都不再重新抓图；
详情页封面对齐「飞进来那张」，落地不再换图、不再闪。

**验证**：`flutter analyze` 6 个改动文件 0 error / 0 warning（仅 3 条既有文档注释
info）；`cover_store_test` 新增 `pin` / `hasDisk` / `diskPeek` 4 条用例，
`cover_store + cover_hero_prefetch + hero_flight_cover + book_cover_hero_entry +
cover_placeholder` 共 34 passed；全量见 §4。

## 2.68 v1.24.1：书架滑动跟手 —— 滚动期玻璃降级 + 去掉每格布局回调 + squircle 路径记忆化

用户：「**继续优化书架滑动卡的问题，老是加载书籍，一加载就卡，划不动不跟手**」。

v1.24.0 把「重复取图」堵干净了，但滑动本身还是卡。分开测了三层，发现瓶颈不在
数据层，而在**每帧都要重跑的东西**上：

**① 光栅化：顶部渐进模糊带 + Dock 折射，GPU 吃满（最大头）。**
`PageChrome` 顶部那条 `ProgressiveBlurBand` 是整幅宽 × 约 150dp，两趟可分离高斯、
每像素 56 次纹理取样（1080×420 ≈ **每帧 2500 万次采样**），再加 Dock 的
`BackdropFilter` + 折射着色器。滑动时内容每帧都变，模糊带每帧都得重算 —— 这才是
「划不动、不跟手」的直接原因。`RepaintBoundary` 帮不上：它只能把「重画一格」变便宜，
挡不住这条带。

`GlassQuality` 本来就有 `background` 降级路径（切最近任务时挂起滤镜），消费方 3 处
（`glass_surface.dart` / `components.dart` / `progressive_blur.dart`）。v1.24.1 复用
同一条路径加**第二档 `scrolling`**：

```dart
static bool background = false;
static bool scrolling = false;
static final ValueNotifier<int> revision = ValueNotifier<int>(0);
static bool get suspended => background || scrolling;
static void setScrolling(bool value) { if (scrolling == value) return; scrolling = value; revision.value++; }
```

四处判据由 `GlassQuality.background` 改成 `GlassQuality.suspended`：`GlassSurface._build`、
`IosGlass.wantBlur`、`ProgressiveBlurBand.build`（挂不挂 `BackdropFilter`）、Dock 的
`_refractionOn => GlassQuality.advanced && !GlassQuality.scrolling`。

书架 `_onShelfScroll` 三个分支接线：`ScrollStart/Update` → `setScrolling(true)`；
`ScrollEnd` → `false`；外加 160ms 空闲定时器兜底（甩完不触发 End 也不会一直降级）。
`dispose()` 里复位。**注意**：这里没有让书架去订阅 `revision` 重建 —— 每次滚动开始/结束
重建整条 sliver 是「为省性能反而引入性能问题」。改成 `ProgressiveBlurBand` 自己订阅、
只重建自己那条带（`_onQuality(){ if (mounted) setState(() {}); }`）。

**② 布局：每格封面一个 `LayoutBuilder`。**
`Cover` 原来靠 `LayoutBuilder` 现量格子宽度来算 `cacheWidth` 档位。一屏 20 格 = 20 个
布局回调，且挂了 `LayoutBuilder` 的节点**不参与 layout 缓存**、每帧都要重新走一遍。
书架本来就知道格子宽度（`_shelfCellWidth()` 用与 `SliverGridDelegateWithMaxCrossAxisExtent`
完全一致的公式算，v1.24.1 提成字段 `_warmCellW`），直接传下来：

```dart
// widgets.dart
Widget _cellWidthOrAuto(Widget Function(double w, double dpr) build) {
  final cw = widget.cellWidth;
  if (cw != null && cw.isFinite && cw > 0) return build(cw, MediaQuery.devicePixelRatioOf(context));
  return LayoutBuilder(builder: (context, box) { ... });   // 没给才退回现量
}
```

`Cover` 新增可选 `cellWidth`；书架三个调用点全传死值 —— 网格 `_warmCellW`、
列表 `_ShelfListCell` 44、`_ContinueCard` 52。其余页面（详情页 / 搜索 / 推荐）不传，
行为完全不变。

**③ 绘制：squircle 边框每帧重建 Path。**
`AppleSquircleBorder._path()` 每次新建 `Path`，4 段角弧 × 13 点、每点 2 次 `math.pow`
（约 52 次三角函数 + 52 次 pow）。`ShapeBorderClipper` 不缓存，书架一屏 20 格封面
滚动时**每帧**都要重算一遍。加一张最多 32 条的路径记忆表：

```dart
final key = _PathKey(rect, r, topOnly);
final hit = _pathCache[key];
if (hit != null) return hit;
if (_pathCache.length > 32) _pathCache.clear();
```

`_PathKey` 是值类型（`rect / radius / topOnly` 的 `==` + `Object.hash`）。书架格子
尺寸固定、R 角固定 ⇒ 同一条路径被复用，滚动期零 `pow`。

**排除的两个假热点**：`LinearProgressIndicator` 在 `value != null`（确定态）时是纯
`CustomPaint`，无 `AnimatedBuilder`、无常驻控制器；`IosGlass` 只用于
`glasmio_nav_bar.dart`，书架与 `PageChrome` 都不用。

**验证**：`flutter analyze` 0 error（改动文件仅既有注释 info）；新增
`test/scroll_glass_suspend_test.dart` 8 条（三档档位语义 / 滚动期不挂 `BackdropFilter`
且滚停恢复 / 切后台同样挂起 / squircle 同 rect 返回**同一 Path 实例** / 半径或尺寸
不同则不同实例且都落在 rect 内 / `topOnly` 是另一条路径）；全量 925 通过 / 1 skip /
0 fail。

## 2.69 v1.24.2：书架「回来看要顿一下」—— 排序结果缓存 + 格子 key 修挂位

用户：「**继续优化**」（承接「书架滑动卡 / 划不动不跟手」）。

v1.24.1 治的是**滚动中**的帧成本；这一轮治的是**回到书架那一下**的抖动，以及
一个一直没生效的 element 复用机制。

**① 每次 `AppState` 通知都重排几百本（最贵的一项）。**
书架页在 `PageView` 里是 keepAlive 的（`_KeepAlivePage` + `AutomaticKeepAlive`），
而 `AppState` 的通知很密 —— 阅读页回写进度走 `saveSoon()`，260ms 合并一次，
每来一次就 `notifyListeners()` → 书架 `ListenableBuilder` 重建 → `arrangeShelf`
把几百本重排一遍：排序比较器 O(n log n) 次调用，`ShelfSort.updated` 还要在比较
器外先把每本的 `updateTime` 解析成毫秒。书单其实**一个字都没变**。

改：把上一次的排序结果和「当时那批 `ShelfItem` 的元素引用快照」一起留住，
命中条件两段：

```dart
final cond = '${_kind.name}|${sort.name}|$_query|${_filter.status}|'
    '${_filter.staleDays}|${_filter.wordBucket}|${_filter.addedDays}';
if (cached != null && cond == _condKey && _sameItems(all, _snapshot)) return cached;
```

`_sameItems` 逐位 `identical` —— 纯指针比较，400 本约 400 次，比任何哈希都便宜
且**不会撞**。`ShelfItem` 不可变，任何改动都是 `copyWith` 造新对象，所以
「全部 identical」严格等价于「书单没动过」。条件那一档单独比，是因为换分类 /
排序 / 搜索词 / 任一筛选都不改书单，但结果必须重算。

**② `findChildIndexCallback` 一直是死的（真实缺陷，不是优化）。**
`SliverChildBuilderDelegate` 读的是 `child.key`，而网格分支当时的写法是：

```dart
RepaintBoundary(                      // ← 这一层 key == null，delegate 读的就是它
  child: _ShelfCell(key: ValueKey(_cellKeyOf(it)), ...),   // ← 稳定 key 埋在里面
)
```

于是 `findChildIndexCallback` / `findIndexByKey` **一次都没被调用过**，排序 /
筛选 / 搜索换一批结果时 Flutter 只能按位置复用 element → 第 1 格的 `_CoverState`
被复用去画第 2 本书 → `didUpdateWidget` 换 url → 重新取图。这正是「一加载就卡」
里的一块。改：key 提到最外层 `_ShelfCell` 上，并且**删掉那层手写的
`RepaintBoundary`** —— delegate 的 `addRepaintBoundaries` 默认就是 `true`，每个
子项外面本来就有，再套一层等于每格两个边界（多一个 RenderObject + 一次图层分割）。

已用测试**反向验证**这条判据有效（`test/shelf_arrange_cache_test.dart`）：同一份
40 格数据、第二次把顺序整个倒过来，key 在外层时回调被调用 **40 次**，key 被内层
包住时回调 **0 次**。

**③ 预热扫描从「每格一遍」降到「每行一遍」。**
网格里 `_warmAhead(items, i)` 原来每建一格就往后扫 6 行 —— 一屏二十格就是二十遍
同样的循环 + 二十遍 `Set` 探测，只有每行第一格那次真的会往队列里加东西。改成
`if (cols <= 0 || i % cols == 0)`。

**④ 滚动时那些「还没字节」的占位块不再挂 `LayoutBuilder`。**
`Cover` 的出图路径在 v1.24.1 已经能用 `cellWidth` 免掉 `LayoutBuilder`，但
**占位块那条分支还留着**：封面没取到字节的那几帧仍然挂一层 `LayoutBuilder` 现量
宽度。书架滚动时一屏二十个占位块就是二十次布局回调，而且用了它的节点不参与
layout 缓存。改：`cellWidth` 有效时占位块直接用该宽度。

**⑤ `pin`（封面钉住）不再每帧扫全量封面地址。**
`CoverStore.pin` 本身做了增量 diff（集合没变就是一次 Set 比较），但调用方每次都
先把几百个 `book.coverUrl` 取出来过一遍 —— 每条通知一次，纯白做。改成与 ①
同一套快照判据，书单没动就整个跳过。

**验证**：`flutter analyze lib` 0 error（144 条全是既有 info）；新增
`test/shelf_arrange_cache_test.dart` 8 条 —— 快照判据 5 条（同批对象命中 /
同位置换实例必须失效 / 加删书必须失效 / 空书架 / 内容相同但非同一批对象宁可变）、
`arrangeShelf` 语义 1 条（进度回写后「最近阅读」浮到最前）、key 挂位 2 条
（外层 40 次回调 vs 内层 0 次回调）；全量 933 通过 / 1 skip / 0 fail。

## 2.70 v1.24.3：书架「看不见的时候别白建」—— 整页渲染缓存

用户：「**继续优化**」（承接书架卡顿）。

v1.24.2 让 `arrangeShelf` 不再为每条通知重排；这一轮再往里一层：**每次通知
仍然会把整棵页面 widget 树重建一遍**。书架在 `PageView` 里 keepAlive，阅读页
回写进度 260ms 一次 —— 每次都在书架根本看不见的时候，把标题行、分类条 5 颗
胶囊、可见的二十来个格子全新建一次，纯白做 + 堆垃圾。用户感知到的就是
「在别的页待一会儿回来，书架要顿一下」。

**做法：把上一次 build 出来的那棵 `PageChrome` 整个留住，下一帧先比「渲染
指纹」，一字不差就直接返回同一个 widget 实例。**

```dart
final cached = _pageCache;
if (cached != null &&
    key == _pageCacheKey &&                        // 分类/排序/搜索/筛选/列表模式/_checking
    themeRev == _pageCacheTheme &&                 // 换肤
    mq.devicePixelRatio == _pageCacheDpr &&        // 几何
    mq.size == _pageCacheSize &&
    mq.padding == _pageCachePad &&
    mq.textScaler == _pageCacheScaler &&
    _sameItems(app.shelf, _pageCacheFor)) {        // 书单逐位 identical
  return cached;
}
```

Flutter 的 `updateChild` 遇到 `child.widget == newWidget`（**同一对象**）会直接
复用整棵子树，一个 build 都不跑。已用临时探针反向验证：连推 10 次通知、builder
永远返回同一实例，子组件 build 次数纹丝不动；把实例换成另一个（同内容、不同
对象）才 +1。

**为什么指纹必须放在 `ListenableBuilder` 的 builder 里，不是外层 `build`**：
外层 `build` 只在「widget 被替换 / 主题依赖变化」时跑；`AppState` 的通知只重跑
builder。缓存判据若放外层，通知路径上根本走不到，等于没做。

**指纹为什么必须这么全**：任何一项漏掉都会拿旧树显示错数据 ——
* `key` 串覆盖分类 / 排序 / 搜索词 / 四项筛选 / 列表模式 / `_checking`
  （平板速览卡的「检查中…」）；`_kind` 在 build 里可能被自动改（空分类回落），
  所以它**必须在比较之前就定下来**，否则「自动换分类」那帧会命中旧缓存；
* `_sameItems` 逐位 `identical`（与 `_arrangeCached` 同一套：`ShelfItem` 不可变，
  全 identical ≡ 书单没动过）；
* `ThemeScope.peek()`：换肤必须重画（用 peek 而非 watch —— 外层 `build` 里已经
  `watch` 过一次，这里再 watch 只是白注册一个依赖）；
* `MediaQuery` 的 size / padding / dpr / textScaler：转屏、分屏、系统字号都会变，
  网格列数直接依赖 width。

**故意不放进指纹的**：`GlassQuality.revision`。顶部模糊带 `ProgressiveBlurBand`
自己订阅它、变了自会重建；把它塞进整页指纹只会让「每次滚动开始 / 结束」都把整页
缓存打穿，得不偿失。

**验证**：`flutter analyze lib` 0 error（144 条既有 info）；新增
`test/shelf_page_cache_test.dart` 4 条 —— ① 连推 6 次「无变化」通知后 `PageChrome`
仍是**同一实例**（零重建）；② 某本 `copyWith` 后必须换新实例；③ 切分类必须换；
④ 转屏必须换。第 ① 条已**反向验证**：把缓存判据临时短路成 `false` 后它立刻红
（`Expected: true / Actual: false`），恢复后转绿——证明这条用例真有判别力、
不是永远绿的空壳。全量 **937 通过 / 1 skip / 0 fail**。

## 2.71 v1.24.4：书架进度条「零控制器」—— 干掉一屏二十几个闲置 Ticker

用户：「**继续优化**」（还是书架跟手）。

前两轮治的是「通知来了别重算」（v1.24.2 排序缓存）、「通知来了别重建成树」（v1.24.3 整页渲染
缓存）。这一轮往更细处看：书架上**每条进度条本身**都是一份隐藏开销。

`LinearProgressIndicator` 在 `_LinearProgressIndicatorState.initState` 里**无条件**建一个
`AnimationController(duration: …, vsync: this)`，并借 `SingleTickerProviderStateMixin`
向 `SchedulerBinding` 注册一个 `Ticker`（Flutter SDK `material/progress_indicator.dart:558-563`）。
确定态（`value != null`）只是在 `_updateControllerAnimatingStatus()` 里把它 `stop()`，
`_buildIndicator` 也**不包 `AnimatedBuilder`** —— 但控制器对象、Ticker、`vsync` 的注册/释放
一样不少，而且 `dispose` 还得把 Ticker 注销掉。

书架网格一屏 20+ 格，每格封面底部一条进度条，再加「继续阅读」卡那条 —— **一屏就是二十几个
闲置动画控制器和 Ticker**。它们跟着单元格滚动反复 `initState` / `dispose`，纯粹白烧；书架的比例
永远来自已解析数据（`chapterIndex / totalChapters`），根本没有不确定态，用不上动画控制器。

> **推翻 1.24.1 的一句误判**：当时 memory 里记过「`LinearProgressIndicator` 确定态是纯
> `CustomPaint`（无动画控制器）」——读 SDK 源码后发现不成立：`initState` 里
> `AnimationController` 是**无条件**创建的，确定态只是随后 `stop()`。这句结论已作废。

**做法：换成零 State 的 `_FlatProgress`（`lib/ui/shelf_page.dart`）—— 两个 `ColoredBox` +
一个 `FractionallySizedBox`，无 State、无 `AnimationController`、无 Ticker、无布局回调。**

```dart
class _FlatProgress extends StatelessWidget {
  final double value;
  final double height;
  final Color background;
  final Color color;
  const _FlatProgress({required this.value, required this.height,
      required this.background, required this.color});

  @override
  Widget build(BuildContext context) {
    final v = value.isNaN ? 0.0 : value.clamp(0.0, 1.0).toDouble();
    return SizedBox(
      height: height,
      width: double.infinity,
      child: ColoredBox(
        color: background,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: v,
            heightFactor: 1,
            child: ColoredBox(color: color),
          ),
        ),
      ),
    );
  }
}
```

两个调用点（网格格 `minHeight 2.5`、续读卡 `minHeight 4`）换成
`_FlatProgress(value: …, height: …, background: …, color: AppColors.accent)`，**外观一字不动**
（原来那层 `ClipRRect` 照旧在外层，圆角不变）。

**验证**：`flutter analyze --no-pub lib` 0 error（144 条既有 info，与基线一致）；`grep` 确认
`lib/ui/shelf_page.dart` 已无 `LinearProgressIndicator`；新增
`test/shelf_progress_bar_test.dart` 3 条 —— ① 书架渲染后 `LinearProgressIndicator` **findsNothing**
且 `_FlatProgress` `findsWidgets`；② 每条条高为 2.5（格子）或 4（续读卡）、宽度 > 0；
③ 每条 `value` 落在书单真实比例集合内、且丙书 30/40 必须渲染成 0.75。第 ① 条已**反向验证**：
把 `_FlatProgress.build` 临时短路成 `return LinearProgressIndicator(…)` 后它立刻红
（`line 95` 报 `findsNothing` 失败、另两条仍绿），恢复后转绿。全量 **940 通过 / 1 skip / 0 fail**。

## 2.72 v1.24.5：`Pressable` 弹簧控制器「按下才建」—— 又一个无条件的 Ticker

用户：「**继续优化**」（还是书架跟手）。

v1.24.4 刚拔掉书架每格一条进度条的闲置 `AnimationController`，顺着同一根线索往上一层看，
发现**更大的一笔**：书架每一格外面都包了一层 `Pressable`，而
`_IosPressableState` 是 `SingleTickerProviderStateMixin`：

```dart
late final AnimationController _scale = AnimationController.unbounded(
  vsync: this, value: 1.0,
);
```

`AnimationController` 在**构造时**就会 `vsync.createTicker(_tick)` —— 这一行 `late final`
（State 字段初始化，`initState` 之前就跑）**无条件建了一个 `Ticker`**，build 里又常驻一个
`AnimatedBuilder` 监听它。可真正会被按下的格子永远是极少数，其余全部白建、滚走再白销毁。

`Pressable` 全仓用了 **122 处**，书架一屏 20+ 格、每格 1 个；列表模式每行 1 个；`_ShelfAside`、
续读卡、导入行、格子上方的胶囊也各带一个。滚动时格子被回收、新格子 `initState` → 又是一批白建
+ 白销毁。这和 v1.24.4 同一个病，而且**所有格子都有**（不是只有「有进度」的书才有进度条），数量级更大。

**做法（`lib/ui/ios27/components.dart`）：控制器改成 `AnimationController? _scale`，按下才建。**

```dart
AnimationController? _scale;

AnimationController _ensure() =>
    _scale ??= AnimationController.unbounded(vsync: this, value: 1.0);

void _to(double target) {
  final c = _scale;
  if (c == null) {
    if (target == 1.0) return;      // 没按过就松手 / 取消：直接不建
    final created = _ensure();
    setState(() {});                 // 下一次 build 才把 AnimatedBuilder 挂上
    created.animateWith(SpringSimulation(Ios27Motion.spring, created.value, target, created.velocity));
    return;
  }
  if (!c.isAnimating && c.value == target) return;
  c.animateWith(SpringSimulation(Ios27Motion.spring, c.value, target, c.velocity));
}

@override
Widget build(BuildContext context) {
  ...
  final scale = _scale;
  return GestureDetector(
    ...
    child: scale == null
        ? widget.child                                   // 没按过：直出，少一层 widget + 一个监听
        : AnimatedBuilder(animation: scale, builder: ..., child: widget.child),
  );
}
```

只有「第一次按下」那一帧才 `setState` 挂上 `AnimatedBuilder`（从 `value == 1.0` 起跑弹簧到
`pressedScale`，视觉上从原尺寸开始压，与原先一致）；此后再按/松走既有分支，不再建。

**为什么不干脆删掉按压动画**：这是 Apple 那条「按下即反馈」的手感，书架/列表/胶囊都在用，
122 处共享；删了观感倒退。懒建只省「永远不会被按的格子」，被按的那一刻成本和以前一样。

**验证**：`flutter analyze --no-pub lib` 0 error（144 条既有 info）；新增
`test/pressable_controller_test.dart` 3 条 —— ① 24 个 `Pressable` 只 build 不按，`IosPressable`
内 `AnimatedBuilder` **findsNothing**；② `startGesture` 按下某一格 → 恰好 `findsOneWidget`，
且 `Transform.scale` 的 `entry(0,0) < 1.0`（真在缩），松手 `pumpAndSettle` 后回到 `1.0`；
③ `onTap` 照旧触发 1 次。第 ① 条已**反向验证**：把 build 里的 `final scale = _scale;` 临时改成
`_scale ?? _ensure()`（回到无条件建），第 ①、② 条立刻红；恢复后 3 条全绿。全量
**943 通过 / 1 skip / 0 fail**。


## 2.73 v1.24.6：撤销「滚动期 / 切后台挂起玻璃」+ 书架 delegate 去掉 AutomaticKeepAlive

用户：「**继续优化**」。这一版先做一处**行为纠正**，再做一处纯性能。

### 一、撤销 v1.24.1 的玻璃挂起（用户判定为误判）

用户原话：

> 「书架滑动的时候组件后面的模糊怎么删了，加回去，包括dock栏和上面组件后面的模糊，还有就是dock栏的模糊再退到后台的时候关闭了，加回去，书架滑动卡的问题不是模糊特效导致的，是书架图片加载逻辑导致卡的，你删特效就很割裂我叫你继续优化不是删特效的」

v1.24.1 曾引入 `GlassQuality` 三档（`advanced` / `background` / `scrolling`，`suspended = background || scrolling`），
在**滚动期**与**切后台**时把顶部渐进模糊带、Dock 折射、`IosGlass` 的 `wantBlur`、`GlassSurface._build`
四处判据统一拨到「挂起」——理由是「滚动是光栅化瓶颈，两趟高斯 + 折射每帧采样太贵」。

**这个归因错了**：书架卡顿的实际来源是**封面图片加载链路**（取字节 / 解码 / 预热流水线），不是模糊。
挂起玻璃不但没治到根，还让滚动时组件后面突然没了模糊、退到后台 Dock 变纯色，观感非常割裂。

**做法：整档删除挂起机制，模糊在所有状态下都保留。**

- `lib/ui/glass/glass_surface.dart`：`GlassQuality` 瘦身，只留 `advanced` / `revision` / `setAdvanced`；
  `_build` 的 `final filter = _buildFilter();` 无条件（不再 `suspended ? null : ...`）；
  `hasShadow` / `needOverlay` 去掉 `suspended` 项。
- `lib/ui/ios27/progressive_blur.dart`：`build` 首判据回到 `if (!widget.enabled || !h.isFinite || h <= 0)`；
  `initState` 仍订阅 `GlassQuality.revision`（换肤重绘要），但不再因滚动 / 后台挂起。
- `lib/ui/ios27/components.dart`：`IosGlass` 的 `final wantBlur = blur;`（去掉 `&& !GlassQuality.suspended`）。
- `lib/ui/glass/glass_dock.dart`：`bool get _refractionOn => GlassQuality.advanced;`（滚动期不再关折射）。
- `lib/ui/shelf_page.dart`：`_onShelfScroll` 里三个分支的 `GlassQuality.setScrolling(...)` 全删
  （`CoverScrollGate.busy` 那套「滚动期挡取图」保留，那是图片链路的事，与模糊无关）；`dispose` 删掉
  `GlassQuality.setScrolling(false)`，并移除变成未使用的 `import 'glass/glass_surface.dart';`。
- `lib/main.dart`：删掉整个 `didChangeAppLifecycleState` 里的 `GlassQuality.setBackground(...)`（用户要求退到后台也保留 Dock 模糊）。

净效果：滚动、切后台、最近任务，玻璃模糊一律照常，不再有任何「为了性能把特效摘掉」的分支。

### 二、书架 delegate 去掉 `AutomaticKeepAlive`

`SliverChildBuilderDelegate.build()` 的包装顺序（`flutter/lib/src/widgets/scroll_delegate.dart:544-576`）：

```dart
child = builder(context, index);
if (addRepaintBoundaries) child = RepaintBoundary(child: child);
if (addSemanticIndexes)  child = IndexedSemantics(index: ..., child: child);
if (addAutomaticKeepAlives) child = AutomaticKeepAlive(child: _SelectionKeepAlive(child: child));
return KeyedSubtree(key: key, child: child);
```

`addAutomaticKeepAlives` 默认 **true**，于是**每建一格**就多套两个 `StatefulWidget`
（`AutomaticKeepAlive` + `_SelectionKeepAlive`）外加一个 `NotificationListener<KeepAliveNotification>` ——
而这一步正落在「新格子滚进视口」的热路径上。全仓只有 `shell.dart:248` 的页面壳混用
`AutomaticKeepAliveClientMixin`，书架格子全是 `StatelessWidget`，**这层 keepalive 纯白建**。

三处关闭：

```dart
// 列表分支 SliverChildBuilderDelegate
addAutomaticKeepAlives: false,
// 网格分支 SliverGrid.builder 的 delegate
addAutomaticKeepAlives: false,
// _kindBar 的横向 ListView（走 SliverChildListDelegate，默认同样 true）
addAutomaticKeepAlives: false,
```

`addRepaintBoundaries` 保持默认 true（每格仍有一层 `RepaintBoundary`，封面陆续落地时只刷一格）。视觉零变化。

**验证**：`flutter analyze --no-pub lib` 0 error（167 条既有 info/warning）。
`test/scroll_glass_suspend_test.dart` **整体重写**（旧 8 条建在被删 API 上）：删掉「GlassQuality 三档」3 条与「滚动期 / 切后台挂起」2 条，**保留** squircle 路径缓存 3 条，新增 3 条正向用例 ——
① `GlassQuality` 只保 `advanced`、`setAdvanced` 值变才涨 `revision`；
② `ProgressiveBlurBand` 拖动前后 `BackdropFilter` **一直都在**；
③ `GlassSurface`（`GlassBlur(20)`）在 `advanced=false` 省电档与 `advanced=true` 高级档都挂 `BackdropFilter`。
第 ②③ 条已**反向验证**：把 `ProgressiveBlurBand.build` 的 `filter = _buildFilter(dpr)` 与
`GlassSurface._build` 的 `filter = _buildFilter()` 短接成 null，两条立刻红；还原后全绿。
`test/shelf_keepalive_test.dart` 2 条 —— ① 书架 `find.byType(AutomaticKeepAlive)` 与 `_SelectionKeepAlive` **findsNothing**；
② 仍能找到书格文字 + `CustomScrollView` 内仍有 `RepaintBoundary`（证明只关 keepalive、没关 repaint 边界）。
反向验证：删掉 3 处 `addAutomaticKeepAlives: false` → 第 ① 条红。
全量 **944 通过 / 1 skip / 0 fail**。


## 2.74 v1.24.7：书架滑动「不瞎优化」—— 真凶是 `CoverStore` 的条数淘汰

用户：「**继续优化，不要瞎优化，你去看看GitHub上面的阅读器项目，看看他们的优点，怎么做到书架滑动不卡**」，并投喂了一份对菠萝包 SF 原包 `libapp.so` 的静态取证 + Flutter 官方图片管线最佳实践文档。

### 一、先审计，再动手（不瞎优化）

先按 Flutter 官方「四根支柱」逐条对照自家实现，结论是**大部分早就做到了**：

| 支柱 | 本项目现状 | 判定 |
| --- | --- | --- |
| 懒构建 + 固定网格 | `SliverChildBuilderDelegate` / `SliverGrid.builder`，`findChildIndexCallback` 走 `_indexOfKey`，`addAutomaticKeepAlives: false`（v1.24.6） | ✓ 已具备 |
| 占位不 reflow + 淡入 | `Cover.placeholderOf` 固定尺寸占位、`gaplessPlayback`、`EnterIn` 淡入 | ✓ 已具备 |
| 按显示尺寸解码 | `coverDecodeWidth(logicalWidth, dpr)` 档位 + `Image.memory(cacheWidth:)` | ✓ 已具备 |
| 三级缓存 | `CoverStore` 内存 LRU → 磁盘 → 网络（并发 4） | ✓ 已具备 |
| 预取 + 并发闸门 | `_warmAhead` / `_warmLoop` 两段式 + `CoverDecodeGate(2)` + `CoverScrollGate` | ✓ 已具备 |

然后用**探针 + A/B 实测**排除了三个「看着像瓶颈其实不是」的候选：

- **`cacheExtent` 不是**：默认 250 已最优。调小（120 / 0）反而更差（max 冲到 517~566ms，预取变少、解码全挤进滚动期）；调大（800 / 1600）p50/p95 全线上涨。**保持默认 250，不动。**
- **`_warmAhead` 不是**：关掉后 p95 无变化（测试书无封面 URL 时走占位块；换真实 `file://` 800×1000 大图重测仍无差异）。
- **`_ShelfCell.build` 不是**：把 build 内容退化成纯 `Text`，p95 只从 28ms → 19ms、max 几乎不变；而「滚动期砍格子内容」会让白封面更明显（用户最反感）。**不做。**

### 二、探针抓到的真凶：`CoverStore` 按「条数」淘汰

`_remember()` 原来的淘汰判据是 `_mem.length > memMax || _memBytes > memMaxBytes`，其中 `memMax = 300`。

- 一张压缩封面几十~两百 KB，300 条往往只用掉 40MB 预算的**零头**就开始往外挤；
- 而书架动辄几百本 —— 一旦某本封面的字节被挤出内存，用户滑回来只能**重新读盘**；
- 重读盘得到的是**一个新的 `Uint8List` 实例**；`Image.memory` 内部 `MemoryImage` 的 `==`/`hashCode` 是按**字节对象身份**算的 —— 实例一换 key 就变，**哪怕那张解码图还躺在 imageCache 里也命中不了**，只能重新解码。

用户看到的「老是加载书籍、一加载就卡」，很大一块就是这个。探针在改前/改后各跑一次（同一脚本，320 张封面）：

```
# 改前（memMax=300 硬线）
PROBE memMax=300 peek(urls[0]) after fill = MISS(被挤出内存)
PROBE identical(first, reread) = false (false => 重读盘换了实例)
PROBE provider== : false (false => imageCache key 变了)

# 改后（仅按字节淘汰）
PROBE memMax=1000 peek(urls[0]) after fill = HIT
PROBE identical(first, reread) = true
PROBE provider== : true
```

**做法：保留字节上限、去掉条数上限。**

- `lib/data/cover_store.dart`：`memMax` 300 → **1000** 且**不再是硬线**（只作诊断参考值）；`_remember()` 淘汰判据改为只看字节：

  ```dart
  while (_mem.length > 1 && _memBytes > memMaxBytes) {
    final k = _mem.keys.first;
    final v = _mem.remove(k);
    if (v != null) _memBytes -= v.length;
  }
  ```

  `memMaxBytes` 保持 `40 << 20`（40MB 可稳装近千张压缩封面），`_mem.length > 1` 保证单张超大字节也能留下。
- `lib/main.dart`：`main()` 开头显式给全局 `imageCache` 设上限 —— `maximumSize = 1000` / `maximumSizeBytes = 128 << 20`（Flutter 默认 100MB 只装得下约 120 张书架封面，书多的书架滚一遍前面解码好的就被挤掉）。这一步只是「多留住已解码的图」，根治靠上面 `CoverStore` 的稳定字节实例。
- `lib/ui/shelf_page.dart`：`_FreshBadge` 去掉 `BoxShadow`。那颗 6px 影子在封面上几乎看不见，但它是一次 **mask blur 离屏**（saveLayer + 高斯），每格「有新章节」每帧重绘都跑一遍，一屏十几格叠十几个离屏 —— 与「占位块不画投影」同一笔账。红底白字保留，视觉标识不变。

**验证**：`flutter analyze --no-pub lib test` 0 error（167 条既有 info/warning）。新增 `test/cover_store_mem_test.dart` 3 条 ——
① 320 张封面全部留在内存（不因条数被挤）；
② 同一 url 两次 `load` 返回**同一个字节实例**（imageCache key 稳定）；
③ 字节上限仍生效（超 `memMaxBytes` 淘汰最久未用）。
反向验证：把 `_remember()` 判据改回 `_mem.length > 300 || ...` → 第 ① 条立刻红；还原后全绿。
全量 **947 通过 / 1 skip / 0 fail**。


## 2.75 v1.24.8：书架滑动「大检查」—— 真凶是 `_pendingBytes` 过渡帧按原图全尺寸解码

用户：「**你去看看GitHub上面的高星成熟阅读器项目，看看他们的优点，书架滑动还是很卡，大检查**」。

v1.24.7 修的是 `CoverStore` 的条数淘汰（字节被挤出 → 重读盘换新实例 → imageCache key 变 → 重解码），方向没错但**不是这次仍卡的全部原因**。本轮做一次全链路大检查，并用探针把每个候选**逐条证伪或证实**。

### 一、先看 GitHub 高星阅读器怎么做（用户明确要求）

- **Legado / 阅读（gedoor，47.3k★）**：`CoverImageView.onMeasure` 里硬写 `height = width * 7 / 5`（固定 5:7 宽高比），封面加载一律 `Glide ... .centerCrop().placeholder(默认封面).error(默认封面)`，并且**不设 crossfade**；请求绑定 `Fragment` + `Lifecycle`，离屏自动取消。全局 `LegadoGlideModule` 里 `MemorySizeCalculator` + 自定义 `AsyncRecycleBitmapPool` + 1GB 磁盘缓存。
- **Mihon / Tachiyomi（kotlin，Coil3）**：`AsyncImage` 明确 `size(显示尺寸)` 解码、`crossfade(false)`、`memoryCacheKey(book.id)`；社区共识（Coil 官方 + 多篇实战）也是「**列表里显式 size 是最大优化项；crossfade 在列表里是性能杀手；按显示尺寸解码而非原图**」。
- **Koodo Reader**：同思路，封面按卡片尺寸采样。

把这些拆成一句话，就是四条硬规矩：**① 每个格子尺寸固定（不 reflow）；② 按显示尺寸解码，绝不按原图；③ 列表里不做逐帧混合/过渡；④ 离屏即取消**。对照本项目，①③④早就满足（固定 `shelfGridDelegate`、`gaplessPlayback` 无 crossfade、`CoverScrollGate` 挡取图），**唯一可能违反第 ② 条的就是过渡帧那条路径** —— 于是重点查它。

### 二、真凶：`Cover._CoverState` 的 `_pendingBytes` 过渡分支

`lib/ui/widgets.dart` 里「内存有字节、但这一帧没抢到解码名额 / 正在滚动」时，走的是一张**过渡图**：

```dart
final pending = _pendingBytes;
if (pending != null) {
  return ClipPath(clipper: Ios27Radii.clipper(r),
    child: SizedBox(width: widget.width, height: widget.height,
      child: Image.memory(pending,          // ← 没有 cacheWidth
          fit: BoxFit.cover, filterQuality: FilterQuality.low, gaplessPlayback: true)));
}
```

`Image.memory` 不带 `cacheWidth` ⇒ **按原图原生分辨率解码**（`PaintingBinding.instantiateImageCodecWithSize` 拿到的 `getTargetSize == null`）。而这个分支的触发条件恰是「名额没抢到」——`CoverDecodeGate.maxActive = 2`，**滚动时 2 个名额必然被在解的封面占满，这条分支几乎是滚动期的默认路径**。

后果有两层，都是滚动的直接杀手：

1. **一边滚一边每格按原图全尺寸解码** —— 封面原图常见 400~800px 宽，一屏十几格，滚动帧里塞十几张全尺寸解码；
2. 全尺寸位图还会被塞进 `imageCache`（`maximumSizeBytes = 128MB`），**挤掉**刚按格宽解好的小图，下一屏又得重解 —— 反复抖动。

并且它和随后的正式帧**key 不一致**（全尺寸 vs `ResizeImage(格宽)`），同一张图被解**两遍**。

### 三、探针取证（改前 / 改后，同一脚本）

**A. 单元级**：占满两个解码名额（模拟滚动）后挂一张 `Cover`，拦 `instantiateImageCodecWithSize`：

```
# 改前
PROBE【名额占满 / pending 分支】解码调用=[FULL]              ← 全尺寸
# 改后
PROBE【名额占满 / pending 分支】解码调用=[RESIZED(96)]        ← 按格宽

# 同一张图「过渡帧 + 正式帧」共解几次
# 改前：PROBE 全部解码调用=[FULL, RESIZED(96)]     ← 解 2 次
# 改后：PROBE 全部解码调用=[RESIZED(96)]           ← 解 1 次
```

**B. 场景级**：真实 `ShelfPage`（120 本、60 张封面预热进内存）滚动 12 步：

```
# 改前：PROBE 滚动12步：全尺寸=3   按格宽=0
# 改后：PROBE 滚动12步：全尺寸=0   按格宽=3
```

### 四、做法：过渡帧补上 `cacheWidth`，与正式分支同档

```dart
child: _cellWidthOrAuto(
  (w, dpr) => Image.memory(
    pending,
    fit: BoxFit.cover,
    cacheWidth: coverDecodeWidth(w, dpr),   // ← 新增：与正式分支同一个 ResizeImage key
    filterQuality: FilterQuality.low,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => placeholder,
  ),
),
```

- `coverDecodeWidth` 是纯函数，过渡帧和正式帧对同一格宽算出**同一个 `ResizeImage` key**（`bytes` 与 `pending` 是同一个 `Uint8List` 实例，取自 `peek`）——正式帧落地时直接**命中**过渡帧解好的那张，连第二遍解码都省了。
- `cellWidth` 已知时（书架网格）走 `_cellWidthOrAuto` 的直接分支，不挂 `LayoutBuilder`；未知时（详情页 `cellWidth = null`）退回 `LayoutBuilder` 现量，行为与正式分支完全一致。
- **观感零变化**：它本来就只画过渡一帧，尺寸、圆角、`BoxFit.cover` 全不变，只是解码档位从「原图」变成「格子档」。

### 五、逐条排除的其余嫌疑（不瞎优化）

| 候选 | 结论 | 依据 |
| --- | --- | --- |
| `Ios27Radii.clipper(r)` 每次 new `ShapeBorderClipper` | **不是** | `ShapeBorderClipper.shouldReclip` 比 `AppleSquircleBorder ==`（值相等），形状相同返回 false，`_RenderCustomClip` 不 `_markNeedsClip`，路径走 `_PathKey` 静态缓存（32 条，命中率≈100%）。**不动。** |
| `heroFlightCover` 也画无 `cacheWidth` 的 `Image.memory` | **不改** | 那是**有意设计**：整段飞行只解一次、两侧共用同一 `imageCache` 条目，本身省解码；只在点按进详情页的 200ms 里发生，无滚动。 |
| `_warmAhead` 预取窗口 `cols*6` | 已足够 | v1.24.7 已实测关掉无差异，且串行不突发。 |
| 顶部 `BackdropFilter` 模糊带 | **不是**（用户已判定） | 用户明确「卡是图片加载逻辑，不是模糊，删了很割裂」。保留。 |

### 六、验证

- `flutter analyze --no-pub lib test` **0 error**。
- 新增 `test/cover_pending_decode_test.dart` 2 条：
  ① 名额占满时过渡分支**不得出现 `FULL`（全尺寸）解码**，必须 `RESIZED`；
  ② 过渡帧与正式帧共用同一 `ResizeImage` key，**同一张图只解一次**。
- **反向验证**：把 `cacheWidth` 临时去掉 → ① 报 `Actual: ['FULL']`、② 报 `Expected: 1 / Actual: 2`，两条同时红；还原后全绿。
- 全量 **949 通过 / 1 skip / 0 fail**（基线 947 + 本轮新增 2）。


## 2.76 v1.24.9：封面「滚动期降质量、停手再上高清」

用户：「**降低封面质量，减关闭封面重新加载的次数，等用户不滑动了再加载完整封面可以吗**」。这是 Legado/Mihon 那套成熟做法的核心（列表里低尺寸解码、稳定后上高清），照做。

### 一、两档解码宽度

`lib/data/cover_store.dart` 新增 `coverScrollDecodeWidth(logicalWidth, dpr)`：比 `coverDecodeWidth` **低一档**（192→160、240→192、288→240、320→288…），最低档不越界。档位表 `kCoverDecodeSteps` 不变，所以同一张封面的两个尺寸都落在既有档位网格上、各自命中 imageCache。

### 二、`Cover` 的「草稿档 → 正式档」

- 新增 `_atFull`（是否已升到正式档）、`_promoting`（升档防重入）。
- `_tier(w,dpr)`：`_atFull` 为真 → `coverDecodeWidth`（清晰）；否则 → `coverScrollDecodeWidth`（草稿档）。**两条画图路径（过渡帧 + 正式帧）都走它**，`ResizeImage` key 逐位一致。
- `initState`：`_atFull = !CoverScrollGate.busy.value` —— 非滚动场景（详情页 / 推荐页）一上来就是正式档，**行为与以前完全一样**；书架正在滚动时先草稿档。
- 订阅 `CoverScrollGate.busy`：一变就 `setState` 重画；**停手（busy→false）时 `_promote()`**：走 `CoverDecodeGate.acquire()` 抢名额（最多 2 张并发）→ `precacheImage(ResizeImage(bytes, width: 正式档))` → `_atFull = true`。一屏十几张因此是**分帧逐渐变清晰**，不会在停手那一帧一起解码炸帧。
- 关键取舍：用 `_atFull` 而非「是否正在滚」做档位判据。若一看没滚就直接返回正式档，停手那一帧十几张会同时按正式档解码——正是要避免的突发。只有升档完成才用正式档。
- 已升过的封面 `_atFull` 保持为真，**往回滚时仍是高清、不会降档**（避免「越滑越糊」）。滚停后新进入视野的封面在滚动中用草稿档，停手才升。

### 三、预取流水线对齐

`lib/ui/shelf_page.dart` `_warmLoop` 的第二段（解码）本来就在「滚停后」执行，解的 `w` 取自 `_warmCoverPx = coverDecodeWidth`（正式档），与可见封面 `_promote()` 抢**同一个正式档 key**，先到解、后到命中，不重复解。滚动中可见封面自己解草稿档，两边互不占用；滚动中预取不预解「用不上的高清图」，内存/CPU 都省一半。

### 四、减少「重新加载」次数

- v1.24.7（字节缓存只按字节淘汰）+ v1.24.8（过渡帧按档位解码）+ 本轮（草稿档与正式档各自稳定命中）合起来：一张封面从「滚动期草稿档解一次」到「停手升正式档解一次」共两次，此后两个档位都在 imageCache 里，滚回来**不再解**。
- 用户提到的「关闭封面重新加载」：无新增 evict 路径（本轮未改动 `CoverStore` 淘汰策略、`cover_warm` 回源逻辑，它们已带 `hasDisk` 防重复联网）。

### 五、验证

- `flutter analyze --no-pub lib test` 0 error。
- 新增 `test/cover_draft_tier_test.dart` 2 条：
  ① 档位纯函数：草稿档恰好低一档、最低档不越界（逐档遍历）；
  ② 滚动期（`CoverScrollGate.busy=true`）挂 `Cover` → 只解草稿档；停手 → 自动升到正式档（拦 `instantiateImageCodecWithSize` 读目标宽）。
- **反向验证**（两条独立做）：把 `_tier` 改成恒返正式档 → 滚动期变 `[320]`、①测试红；把停手升档删掉 → 停手后 `[]` 不解码、②红。还原后全绿。
- 全量 **951 通过 / 1 skip / 0 fail**（949 + 2）。

## 2.77 v1.25.0：AI 对话助手（C 端）—— 全新 `lib/assistant/`，旧业务零重构

用户需求（原话节选）：「**AI 助手功能本来是写作的，现在不要写作，改成这个……严禁重构、大面积改动原有书架、本地阅读器、文件打开、阅读设置核心逻辑！所有新增代码必须解耦，独立文件夹存放，最小侵入旧业务；原有所有功能只对外暴露可调用接口，不改动内部实现。**」

这一版不碰任何既有性能链路（不涉及封面/分页/玻璃），是**纯新增**。

### 一、选型：为什么不用 MCP / Go / JS 运行时

| 路线 | 代价 | 结论 |
| --- | --- | --- |
| MCP server（Dart 侧当 client，server 独立进程） | Android 无稳定 supervisor，子进程被低内存杀掉后无法自愈；工具要拿「当前章/当前页/滚动偏移」必须跨进程同步 | ✗ |
| Go 二进制（gomobile + FFI） | 每 ABI +8~15MB，要 CGO/NDK，构建链从 `flutter build apk` 变成三段 | ✗ |
| CLI 可执行文件放 assets | Android 上 assets 无 exec 权限 + SELinux `execve` 拒绝 | ✗ |
| JS MCP（`flutter_js` / QuickJS） | 无 Node 内建模块（`child_process`/`net`/`fs`），官方 MCP SDK 跑不起来 | ✗ |
| **Dart 原生 Function Calling** | 协议就是 HTTP + JSON，`dart:io HttpClient` 直发 | ✓ |

MCP 兼容口留着：工具 Schema 用标准 JSON Schema（与 MCP `inputSchema` 同构），将来接 MCP server 只需 `McpToolAdapter implements Tool`，Agent 与 UI 一行不改。

### 二、结构（严格单向依赖）

```
ui/ ──▶ core/ ──▶ tools/ ──▶ bridge/ ──▶ (旧) AppState / ReaderPage / lib/lit
                 ▲
        config/ ─┘
```

`bridge/` 是**唯一**允许 import 旧代码的层。`ui/`、`core/`、`tools/` 只依赖 `bridge/`。旧代码只 import `assistant/bridge/reader_bridge.dart`（阅读页）和 `assistant/assistant.dart`（设置页入口）。

### 三、阅读器接法（关键设计）

阅读器的当前章/页码/分页结果/滚动偏移全在 `_ReaderPageState` 私有字段里，跨进程拿不到 —— 这是选 Dart 原生 FC 的**根本原因**，也决定了接法：

把「命令语义」和「状态访问」拆开：

- `bridge/reader_ops.dart` 的 `ReaderHostOps`：**纯 Dart**，负责「AI 说第 3 章」→ 0 基索引、「第 99 页」→ 越界拦截、「本来就在这章」→ 不重复加载、「翻到末页再翻」→ 进下一章。全部可单测（新增 22 条）。
- `reader_page.dart` 末尾的 `_ReaderOpsImpl extends ReaderHostOps`：只实现 10 个原语（`snapshot` / `hasChapters` / `chapterCount` / `currentChapter` / `currentPage` / `currentPageCount` / `chapterNameAt` / `findChapterByName` / `jumpToChapter` / `jumpToPage` / `turnPage` / `openTocPanel` / `bookmarkHere` / `noteHere` / `persistNow` / `applyFontSize` / `applyLineHeight` / `applyPageMode`），每个都是一两层调用：

| 原语 | 转发到 |
| --- | --- |
| `jumpToChapter` | `_markDetached()` + `_scroll.jumpTo(0)` + `_load(index)` |
| `jumpToPage` | `_markDetached()` + `_gotoPage(page)` |
| `turnPage` | `_turn(dir)` |
| `openTocPanel` | `_openToc()` |
| `bookmarkHere` | `_addBookmark()` |
| `noteHere` | `app.toggleBookmark(Bookmark(note: …))` / `updateBookmarkNote` |
| `persistNow` | `_persistNow(notify: false)` |
| `applyFontSize/LineHeight/PageMode` | `app.updateSettings(...)` + `_assistantRelayout()` |

`_assistantRelayout()` 是新增的 3 行方法（`_pagesKey = ''` + `_pendingControllerReset = true` + `setState`），等价于「排版」面板里 `apply()` 做的那两件事 —— 那个 `apply` 是 sheet 内的闭包，ops 拿不到，所以单独提一个。

**没有任何已有方法体被修改**。`attach` 在 `initState` 末尾一行、`detach` 在 `dispose` 首行。

### 四、可逆性与兜底

- 设置类工具（字号/行距/翻页模式）**阅读器没打开也能用**：直接写全局 `app.settings`，下次开书生效；阅读器开着就走 ops 立即重排。两条路都不失败。
- 「换字体」明确返回不支持（`ReaderSettings` 无 `family` 字段），不假装成功 —— 加字段要改 `app_state.dart` 的序列化，属侵入。
- 阅读器没打开时调翻页 → `OpResult.fail('阅读器没有打开。请先在书架里点开一本书…')`，模型会原样转告。
- 工具执行异常全部捕获成 `OpResult.fail`，不会把异常抛到 Agent 循环外。

### 五、免费源默认接入

见 `docs/AI助手-方案与架构.md` §8.1。要点：4 档预置（apiaifree 首选），设置页常驻不可关的「建议换成你自己的 API」提示，对话页可关并支持一键加回。

### 六、验证

- `flutter analyze --no-pub lib` → **0 error / 0 warning**（`lib/assistant/` 内零告警）。
- 新增 `test/assistant_test.dart` 41 条全绿；全量 `flutter test` → **992 通过 / 1 skip**。
- `flutter build apk --release --target-platform android-arm64 -Parm64Only` → 26.9MB（与上版持平，未引入任何二进制依赖）。

---

## 2.78 v1.25.1：条漫连读图片按屏宽档位解码（翻页 / 双页保留原图）

- **数据定位，不瞎优化**：条漫连读（`comicMode == 0`）的图片是 `fitWidth` 撑满屏宽、**没有缩放手势**，但 `_fileImage` / `_buildImage` 用裸 `Image.memory/file` 无 `cacheWidth` ⇒ 按原图全尺寸解码。源码注释自己写着「条漫一页常见 1200×1800，解成 RGBA 约 8MB，36 张能吃掉几百 MB」。这正是「翻漫画卡一下」的同构问题（v1.24.8 在书架封面修过一次）。
- **修法**：新增 `lib/ui/manga/comic_picture.dart`（图片构造统一入口）+ `strip_layout.dart` 的 `comicStripDecodeWidth()` 纯函数（档位 720/960/1080/1200/1440/1920/2560，向上取、只缩不糊）。`_strip()` 每帧算一次屏宽档位、一屏几十张共用，经 `decodeWidth` 传进 `Image`；`_pageImage()`（翻页 / 双页，有 `_Zoomable` 4× 缩放）不传，保持原图清晰度 —— **不动任何视觉特效**。
- **探针**：拦 `instantiateImageCodecWithSize` —— 改前条漫 `[FULL]`，改后 `[RESIZED(96)]`；翻页分支保持 `[FULL]`（预期）。反向验证：删掉 `cacheWidth` → 两条用例立刻红，恢复转绿。
- **验证**：`flutter analyze --no-pub lib test` 0 error / 0 warning；全量 **997 通过 / 1 skip**（992 + 5）；`flutter build apk --release --target-platform android-arm64 -Parm64Only` → 26.9MB（28,221,916 B），APK sha256 `8d1bb671fdbc22a03f0b86cfa93a5ff41f6be4af625338962b03c292e7960fec`，`libapp.so` 12,452,744 B / sha256 `2385fb2a817d133b41a97a609dccd81b7a2893404796d319560447a77453f353`；badging `1.25.1+169` / 仅 `arm64-v8a`，签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.25.1.apk`。

---

## 2.79 v1.26.0：AI 写作并入助手 + 书架封面链路重写（删 672 行屎山）

- **用户反馈四连**：① 对话栏又被输入框遮住；② 找到书后直接白屏、被什么东西挡着；③ 原来的 AI 写作不要了，功能提示词集成到 AI 助手；④ 书架每次重进应用就重新加载书籍、还是卡、太慢，直接封面降质量就行，删掉屎山代码。
- **①② UI**：聊天页 `_composer()` 补 `viewInsets`/安全区避让（工作台页早修过、这页抄漏了）；下载 / 删除确认从 Material 原生 `AlertDialog`（在玻璃页面里是一块不透明白板）换成 `showIosDialog` 玻璃弹窗 + 明确 `AppColors.ink/inkSoft/accent/danger`。
- **③ 写作并入**：删 `lib/ai/` 6 文件 + `lib/ui/ai_workbench_page/ai_settings_page/material_page/diff_review_page.dart` + 设置页整段入口 + `main.dart` 两行 load；10 套提示词（角色/情节/大纲/正文/审校 + 风格蒸馏/续写/简介/拆解/起名）迁到 `lib/assistant/config/writing_presets.dart`，对话页顶部「写作专家」图标选中后 `AssistantAgent(presetId:)` 把 system 段追加进去，工具仍全部可用。
- **④ 封面链路重写（核心）**：旧实现四层互相牵制——滚动闸门（滚时干脆不取图）+ 解码闸门（同时只解 2 张）+ 草稿档→正式档二次解码 + 一屏六行预热队列，几百行。`CoverStore.warmFromDisk()` 在 runApp 前批量读回磁盘字节（并发 4、去重、跳过 file://），首帧 `peek()` 全命中；`Cover` 精简成「同步 peek + 固定低档 `cacheWidth` 一次解码」，档位上限 640→288（书架格 320→288，像素少 19%）；`shelf_page.dart` 删 `_onShelfScroll`/`_warmAhead`/`_warmLoop`/`_waitFor`/`_acquireSlot`。**玻璃模糊一行未动**（用户此前明确要求保留）。
- **代码量**：`shelf_page.dart` 2565→2292、`widgets.dart` 1020→621，合计删 672 行。
- **验证**：`flutter analyze lib test` 0 error；全量 **993 通过 / 1 skip**（删除 3 个钉旧闸门/草稿档的测试文件、新增 6 条）；APK 28,156,376 B，sha256 `b387c795f713a74ecba1986424d4e6a8962b225991556c603abe0807c404bd5f`，`libapp.so` 12,387,208 B / sha256 `4a968f7c7f1eb2ed0f5fd80fa852e9b6703c042b271129e128bf13aabc33a78d`；badging `1.26.0+170` / 仅 `arm64-v8a`，签名 `CN=Maodie Reading`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.0.apk`。

---

## 2.80 v1.26.1：冷启动文献批量入库（写盘 3799ms → 28ms）

- **先量化再动手**：写基准测 `syncLitShelf()` 两处可疑成本。`hasLitEntry` 200 次查询 / 500 库仅 13ms（排除）；但 **200 次 `save()` = 3799ms，批量 1 次 save = 28ms（135×）** —— 真凶是逐本 `addLitEntry → addToShelf → save()`，每本一次完整 state.json Isolate 编码 + 原子写 + 全库 toc 遍历，且串行 await 在 `app.init()` 的 `Future.wait` 里拖住首帧。
- **修法**：`AppState` 新增顶层 `typedef LitEntrySpec` + `addLitEntriesBatch()`（搬文件逐本做、`shelf.insert` 攒内存、最后**只 save 一次**）+ `litPathSet()`（O(1) 路径集，替代 `hasLitEntry` 全表线性扫）；`syncLitShelf()` 改走批量。单本导入 `lit_detail_page.addLitEntry()` 保持原样，行为不变。
- **反向验证**：测试用 `addListener` 数通知次数（== save 次数），20 本应只通知 1 次；临时改回逐本 save → 立刻红（Expected 1 / Actual 21），恢复转绿。证明测试真能判别这次修复。
- **顺手清零**：修掉 5 条历史 analyze warning（comic_strip_decode 未用 import + 可空写法、dock_tablet / ios_dock 未用 import、shelf_view 未用参数），`flutter analyze lib test` 现在完全 0 error / 0 warning。
- **验证**：全量 **996 通过 / 1 skip**（993 + 3）；APK 28,156,376 B，sha256 `b25629439a663513c7ed6a0cc63e0cae9a8cbb3d3d61126bfeaefd337fe9be6e`，`libapp.so` 12,387,208 B / sha256 `2e6ae78e32cb705c557d6b814bc989355720257c73d338df7b0474b8f39957f9`；badging `1.26.1+171` / 仅 `arm64-v8a`，签名 `CN=Maodie Reading`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.1.apk`。

---

## 2.81 v1.26.2：AI 找书白屏修复 + 启动兜底 + 滑动流畅性优先（封面闸门重接）

这版一次解决三件事，主次按用户原话排序：**「先解决我白屏的问题」** > **「滑动流畅性 > 加载图片速度，动画游戏级最高」**。

### 一、AI 找书白屏（根因 + 修复）

- **现象**：「普通找书没有问题，AI 找到书了就白屏」。普通搜书走 `SearchPage` 自己的渲染路径，不碰 AI 会话模型；只有 AI 助手把工具结果（`search_books`）回填进 `_renderMessages` 时才炸。
- **根因（类型冲突）**：`BookHitView.fromJson` 里 `size: (j['size'] as num?)?.toInt() ?? 0`。但上游 `LitHit.size` **本来就是人类可读字符串**（`"1 MB"` / `"未知"`）。`String as num?` 直接抛 `type 'String' is not a subtype of type 'num?' in type cast`；异常从 `_renderMessages` 一路冒泡到 `build` → 整页白屏。
- **修复**：
  1. `BookHitView.size` 由 `int` 改为 `String`，`fromJson` 容错三种来源：`num`（字节数，换算 MB/KB）、`String`（直接透传）、缺失（`大小未知`）；`sizeText` 直接返回 `size`。
  2. `_renderMessages` 每条 `switch (m.role)` 包 `try/catch`：某一条消息/书卡数据坏了只跳过这一条，绝不连累整页。
  3. 顺手修 `showIosDialog` 的 context 坑：`confirmDownload`/`confirmDestructive` 的按钮原来用**外层** `context` 调 `Navigator.pop`，当调用页就在 root navigator 上时会把**整页** pop 掉（另一种「点一下整页白」）。`showIosDialog` 新增 `actionsBuilder(BuildContext dialogContext)`，按钮改用 dialog 自己的 context，pop 只关弹窗。
- **反向验证**：`test/book_hit_view_test.dart` 5 条（size 字符串 / 数字 / 缺失 / 异常类型 bool+list / key-title 缺失）。把 `fromJson` 临时改回 `as num?` → 精确复现真机那条 `type 'String' is not a subtype of type 'num?'`（3 条红），恢复转绿。

### 二、启动白屏兜底（覆盖安装后偶发白屏）

- **根因**：`main()` 的 `Future.wait` 里任一项（含 AI 档案 / 会话持久化读到旧数据）抛异常，`main` 直接中断 → `runApp` 没执行 → 整机白屏。
- **修复**：新增 `_initStep(label, fn)`，逐项 try/catch，单项失败只记 `startupErrors` 不阻塞其余项；`Future.wait` 全部包成 `_initStep`（SourceCookies/sources/appState/coverStore/cache/imageCache/comicCache/localBooks/wenkuSession/sfApp/cwm/aiProfiles/aiSessions/aiPrefs），`fanqie`/`manga`/`recommend` 同样包住。启动期被吞掉的错误在 `runApp` 前落盘到 `files/startup-errors.log`，日后真出问题能查根因，而不是只见一片白。
- **TTS 不可留空**：`listen_floating` 在 widget 树里直接读 `tts`（`Listenable.merge([tts, ...])`），`late final` 一旦从未赋值，首次访问抛 `LateInitializationError`——这本身就是一处白屏。因此**恢复在 runApp 前初始化** `tts`，但用新加的 `TtsService.createSafe()`（`AudioService.init` 失败时降级为本地 `TtsAudioHandler()`，通知栏/锁屏控制失效但 App 照常启动），`restore(...)` 也包进 `_initStep`。**保证 `tts` 一定被赋值**。

### 三、滑动流畅性优先（重接封面闸门，动画一行未动）

- **背景**：v1.26.0 为「加载更快」把封面闸门**全删**（边滑边加载）。用户随后明确翻转方向：「滑动流畅性 > 加载图片速度，动画游戏级最高」「一本一本顺序加载没关系，重要的是不能卡，一下子全出来也不好看」。v1.26.0 的后果是滚动时一屏十几格各自发 IO + setState + 建 codec + 传纹理，全挤在一两帧落地 —— 连续掉帧。
- **做法**：新增 `lib/ui/cover_flow_gate.dart`，只做两件事（刻意简单，不复活 v1.24.x 的六层闸门屎山）：
  1. **滚动闸门**：`scrolling` bool，滚动期 `Cover` 只读内存命中（同步、零 IO、零 setState），没命中就画占位，停稳 80ms 后统一唤醒加载。
  2. **解码并发上限 2**：停稳后一屏十几张一起醒来时，最多两张同时建 codec，其余 `acquire()` 排队 FIFO，首帧落地/失败即 `release()` 转手 —— 压掉「同一帧传十几张纹理」的尖峰。
- **接线**：`widgets.dart` 的 `_CoverState` 订阅 `CoverFlowGate.scrolling`（停稳唤醒 `_kick`）、`_kick` 里 `!shouldFetch` 直接 return（滚动中留到停稳）、`_load` 落地前 `await acquire()` 错峰（`frameBuilder` 首帧 / `errorBuilder` 失败都还名额）；`shelf_page.dart` 用 `NotificationListener` 把 `ScrollStart/Update` 喂给闸门 + 80ms 空闲 Timer 复位，`dispose` 复位防卡死全局。
- **视觉零改动**：模糊 / 圆角 / 淡入 / Hero 飞行 / Dock 弹簧全部保留，一行未删（长期硬约束）。
- **测试 + 反向验证**：`test/cover_flow_gate_test.dart` 5 条纯决策（滚动 shouldFetch、只在翻转时通知、并发上限 2 第 3 张排队、release 幂等、两闸独立）；新增 `test/cover_flow_wire_test.dart` 2 条行为级（滚动中新建 `Cover` **不取图**（`CoverStore.peek` 不命中）只画占位、停稳后自动唤醒出图；首帧落地后不泄漏解码名额）。反向验证：临时删 `_kick` 里的 `!shouldFetch` 判断 → 滚动中立刻取图，第一条行为测试转红，恢复转绿。

### 四、验证与产物

- `flutter analyze --no-pub lib test`：0 error / 0 warning（156 条既有 info）。
- 全量测试：**1008 通过 / 1 skip / 0 fail**（1006 + `book_hit_view_test` 5 + `cover_flow_gate_test` 5 + `cover_flow_wire_test` 2，减去被合并/重排的旧条目后净值）。
- APK 28,156,376 B（26.9MB），sha256 `1158c5f54342a1b210766e1ded9f4ad20e2a7c439eeec5da584a6893f384d82b`；`libapp.so` 12,387,208 B / sha256 `fd1112bd5b687d50fb5a26acd2eac3ef0bbe7a8ccaa086db9ccbb3ecbcb369dd`（与 v1.26.1 的 `2e6ae78e…` 不同，确认新代码进包）；badging `1.26.2+172` / 仅 `arm64-v8a`；签名 `CN=Maodie Reading` 不变 `ac1ccc8fa21f837cfb4266a02d96c3b148e4068ba795b84f4b7c261f399fa1f3`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.2.apk`。

---

## 2.82 v1.26.3：顶部消息栏按「页面实际底色」反相（亮页黑栏 / 暗页白栏）

**用户口径（原话）**：
> - 页面浅色 → 消息栏（顶部）：黑底 + 白色文字图标
> - 页面深色 → 消息栏：白底 + 黑色文字图标
> 阅读正文区域同步遵守这套：亮页黑栏、暗页白栏，跟着阅读器当前阅读底色动态切换，**不是跟着系统暗黑模式**！

### 一、为什么不能只改 `SystemChrome`

- 旧 `_applySystemBars()` 用 `AppColors.isDark` 决定图标明暗、`statusBarColor: Colors.transparent`（透明）—— 即「跟随系统暗黑 + 让页面透上来」。用户要的是**按页面实际底色反相**，且明确「不是跟系统暗黑」。
- 更关键：**targetSdk 36（Android 15/16）强制 edge-to-edge**，系统直接忽略 `statusBarColor`（只当提示色），只透出后面的页面内容。光设 overlay style 在新机上根本画不出「黑底/白底」。所以必须**自绘一条状态栏底色条**兜底。

### 二、做法（三层）

1. **统一规则 `SystemBars`（`lib/core/theme.dart`）**：
   - `barFor({darkPage})` → 深页给白底 + 黑图标、浅页给黑底 + 白图标（`statusBarColor` / `statusBarIconBrightness` / `statusBarBrightness` 一起设）。
   - `stripColor({darkPage})` → 自绘条同色（黑/白）。
   - `isDarkColor(Color)` → 用 `computeLuminance() < 0.5` 判深浅（相对亮度，不是比色值；阅读四套纸张里浅两档亮度 >0.8、深两档 <0.1，判据稳）。
   - `forApp` / `apply`：全局按 `AppColors.bg` 算并下发。
2. **全局信号 `pageTopColor`（`ValueNotifier<Color?>`）**：默认 `null` = 用 `AppColors.bg`（绝大多数页）；阅读页把它设成**当前纸张主题 `_RTheme.bg`**，于是顶部条跟「阅读器当前底色」而不是系统暗黑。离页/被盖住时复位。
3. **自绘条 `SystemBarStrip`（`lib/ui/ios27/system_bar_strip.dart`）**：挂在 `MaterialApp.builder` 的 Stack 最上层，`Positioned` 只占状态栏高度、`IgnorePointer` 不拦手势；订阅 `pageTopColor` + `themeSignal`，画一条黑/白 `ColoredBox`，翻转时才 `SystemBars.apply`（不每帧重设）。

### 三、阅读页接线（关键）

- `reader_page.build`：`darkPage = SystemBars.isDarkColor(theme.bg)`；`pageTopColor` 用**帧后** callback 上报（build 里直接改 notifier 会「build 期间 markNeedsBuild」报错）；`SystemBars.apply` 只在深浅翻转时才调（`_lastDarkPage` 去重）。删掉原来的 `AnnotatedRegion` + 固定索引判 `dark`（索引判据对「跟随外观自动切夜读」不成立，按亮度才准）。
- **被盖住的问题**：阅读页 push `DetailPage` 时自身不 dispose，`pageTopColor` 会停在纸张底色 → 浅色详情页顶着白/黑条。接入全局 `appRouteObserver`（`RouteObserver`，挂 `MaterialApp.navigatorObservers`）：`_ReaderPageState with RouteAware`，`didPushNext` → `pageTopColor=null`、`didPopNext` → 恢复纸张底色，`dispose` → `null` + `unsubscribe`；订阅放 `didChangeDependencies`（`ModalRoute.of` 不能在 initState 读）。

### 四、验证与产物

- 反向验证：`SystemBarStrip` 条色临时固定黑色 → 「深页→白条」「浅→深翻转」2 条立刻红，恢复转绿。
- `flutter analyze --no-pub lib test`：0 error / 0 warning。
- 全量测试：**1018 通过 / 1 skip / 0 fail**（+ `test/system_bars_test.dart` 10 条：规则 5 + 信号 2 + 端到端 3）。
- APK 28,156,376 B；sha256 / libapp.so 见 §4 行；badging `1.26.3+173` / 仅 `arm64-v8a`；签名不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.3.apk`。

---

## 2.111 v1.26.38：AI 摸到文献库 / 平板端全页适配

两条相邻的用户反馈：「文献库没有搜索历史，AI 只会搜网文、付费的抓不到」与「所有页面适配平板端，
按钮别拉长，返回键统一左上角，和 AI 聊聊参考大厂布局」。前者是能力缺口，后者是**同一条判据散成
二十几处**，所以合成一版收口。

### 一、文献库那一路（能力缺口）

- **搜索历史**：`SearchScope.lit` + 在**发起时**记录（不等结果）。八个源全空转的输入也是有效
  输入 —— 用户下次还要再搜那几个字，和找书 / 书城 / 文库同一个口径。
- **AI 只会搜网文**：根因不在工具，在提示词。`_systemPrompt()` 只写了「三条路」，漫画与文献库
  根本没出现，还留着「拿不准就先 `search_novels`」。现在写**四条路 + 互斥**：说「找本小说」就
  别去搜文献库，说「找篇论文」就别去搜网文站（串着试 = 论文在几百个网文站里白转十几分钟）。
- **新增 `search_papers` / `download_paper`**（`lib/assistant/tools/paper_tools.dart`）：
  - 检索跑满 `LitRepo` 七个源，含 `search_books` 刻意跳过的 Crossref（元数据）与 Sci-Hub
    （按 DOI 取全文）。DOI 查询是这两个源的唯一入口，所以工具描述里单独写了一段。
  - 命中即 `BookSearchService.register(hit)` —— 卡片能点进文献详情页，重试下载也不用重搜。
  - 下载**不复用** `download_book`：那条路落「本地导入」，本工具走文献页口径
    （EPUB/TXT → `importLocalFile(sourceUrl:'lit')`，版式文档 → `addLitEntry`），靠 `lit://` 去重。
- **「付费小说抓不到」是说明问题不是功能问题**：`downloadBook` 早就内建 `_fillGaps`（逐章断点
  续传 + 缺章去 60 个源按「章号优先、标题兜底」补），`_looksLikePlaceholder` 又会把「请先登录 /
  订阅 / VIP / 已下架」判失败不入库。提示词 `3.01` 现在明确：**先抓**，再汇报「共 N 章 / M 章跨源
  补上 / K 章实在没有」；禁止抓之前就断言抓不到。顺手删掉提示词里引用**从未实现**的 `fetch_manga`
  （模型会去调一个不存在的工具，然后对用户道歉）。

### 二、平板适配（三个积木 + 一条架构修正）

- `lib/ui/ios27/tablet.dart`：
  - `NavBack`：点击区 44×44、图标 18、行左边距 6 → **图标中心恒定 28dp**。21 处各自的返回键
    （`IconButton` / `GestureDetector` / `GlasmioHeaderAction`）全部换掉，原先在 25 / 30 / 32dp
    之间来回跳。
  - `TabletFrame`：定宽居中，**先判 `Layout.isTablet`**（短边 ≥600）。手机横屏 844×390 的短边只有
    390，不该被收窄 —— 这是「只有识别到平板才适配」的落地。
  - `TabletActionRow`：手机上平分整宽（拇指横向可达范围就是整屏），平板上每颗封 240 居中。
- **`PageChrome` 的架构错位**：`contentMaxWidth` 原来同时作用在内容与 header 上。1200 宽屏、
  内容 720 时 header 也被收窄，返回键落在 x=240 —— 这就是用户说的「有些跑到屏幕中间」。
  改成 **header 恒整屏宽、只有内容列居中**；需要跟内容列对齐的子元素（文献库的搜索框与源条）
  自己套 `TabletFrame`。漫画详情页同一病症（`_header` 的 `12 + side`）一并修掉。
- **留白补信息**：书详情与漫画详情在平板上各多一条信息条（阅读进度 / 可用书源 / 字数 /
  最近更新 / 来源；漫画是共几话 / 图源 / 读到第几话 / 状态 / 最新）。手机端整块不渲染 ——
  手机横屏只有 390 高，多一块就把目录挤出屏幕。
- 其余页面：下载 / 下载任务 / 书签 / 源商店 / 配音 / 书源体检 / 文献库 / 文库 / 文库详情 /
  登录页全部补上定宽或让边；书架与推荐本来就有列数策略，未动。

### 三、AI 聊聊按大厂布局重排

- 对话列 760 → 820（这一代大厂都在 800 上下），平板两侧再多让 12dp。
- 用户气泡：**实心 accent** → `accentSoft` 浅底 + 正文色。深色实心气泡在一屏十几轮之后很压眼，
  长问题时整块深色盖住半屏。文字色一并从写死 `Colors.white` 改成 `AppColors.ink`（不然白字浅底）。
- 输入区：贴边底栏 + 上边框 → **悬浮圆角卡片**（`Ios27Radii.xl` + 细边）。手机端观感差别最大：
  表单感没了，输入框像是浮在对话之上而不是把对话截断。
- 返回键换 `NavBack`。手机端同步生效（用户要求「手机端也跟着改」）。

### 四、探索页推荐权重

`exploreNovels` 原先把番茄 / 七猫整个**排除**在随机池外（理由是「专用接口，成批调用代价高」），
结果样本全是两千多个中小源 —— 用户原话「那些小书源可能推荐一些不太好的内容」。改成分层：

1. 第一梯队（`isBigSource` 按 bookSourceUrl 认 fanqie / qimao）各收一桶、**轮流合并**保住
   `kBigShare = 14` 条（共用一个桶的话，先跑完的那家会把 14 个位置全占掉）。
2. 第二梯队随机 7 个中小源补满剩余位置，**优先收有作者的书**（采集站残页常常只有书名），
   没作者的当备胎。
3. 两段按比例**交错**排进池子。不分段排的话，仓库按 `turn` 滑窗口取 24 本时，窗口滑到后半截
   整页就只剩杂鱼。

### 五、验证

- 新增 `test/assistant_paper_tools_test.dart` 13 条、`test/tablet_layout_test.dart` 补 13 条、
  `test/search_history_scope_test.dart` 补 4 条、`test/explore_loader_test.dart` 补 4 条。
  全量 **1470 通过 / 1 skip**；`dart analyze lib test` **0 error**。
- 其中 `test/tablet_layout_test.dart` 原来有一条「标题栏一起被收窄」，本版**反向改成**
  「标题栏铺满整屏」—— 那条旧断言正是这次要修的 bug，注释里也写清了改判据的理由。

---

## 2.112 v1.26.39：平板对齐尾巴 / 「先判设备」契约

v1.26.38 把 `PageChrome` 的 header 改成**恒整屏宽**（修「返回键跑到中间」），却没同步处理
header 里的**内容型控件**。本版收这个尾巴，不新增功能。

### 一、头部控件 vs 内容列对不齐（找书页）

`PageChrome` 现在只有 `content` 被 `contentMaxWidth` 收窄，header 整屏宽。找书页 header 里
有搜索框 / 小说-漫画分栏 / 源选择 —— 它们跟着 header 横贯平板整屏，而下方结果网格收到 1000
居中，大平板上左缘差到 140dp。`lit_page` 当时给搜索栏补了 `TabletFrame`，找书页漏了。

现在：标题行（找书 / AI / 文献库）仍整屏宽，**搜索框 + 分段行**整体套
`TabletFrame(maxWidth: contentMaxWidthForSize(...))`，与结果列同左缘。

### 二、漫画书城此前完全没适配平板

不论从「找书 → 漫画」还是设置页 push，整页都拉满屏：网格列数按 1208 宽算出一排邮票封面。
`build` 先算 `cap = contentMaxWidthForSize(size, dense: true)`，搜索条与结果区各套
`TabletFrame(maxWidth: cap)`；列数改用 `gridColumnsForGaps(contentW)` 按**内容列宽**（不是
屏宽）反推并计入间隙，最后一列不再被 `ClipRect` 裁半个。

### 三、`contentMaxWidthFor` 只按宽度判平板的契约 bug

它按 `screenWidth >= 600` 判平板 —— 手机横屏 844×390 会算出 1000 的上限。当前 cap>屏宽时
等于没生效，看不出问题，但契约上违反「只有识别到平板才触发适配」。新增
`Layout.contentMaxWidthForSize(Size)`：**先 `isTabletSize`（短边 ≥600）再按宽度给宽**，页面
一律用它；旧 `contentMaxWidthFor(width)` 留给纯算术单测。

### 四、文献详情底部按钮 / 探索页

- `LitActionBar` 主按钮 `Expanded` 整宽，平板成一条 500dp 长条 + 三颗散落图标 → 整行套
  `TabletFrame(listMaxWidth)`。
- 探索页 content 无上限，大平板把 6 列拉宽、标题横贯 → 补 `contentMaxWidth`（dense 口径）
  + header 套 `TabletFrame`。
- `TabletFrame.maxWidth` 改**可空**：传 `null` = 明确不收窄，省掉每处 `cap == null ? 小孩 : 壳`。

### 五、测试

`layout_test` +4（手机横屏不设上限 / 竖屏不设 / 平板竖横与旧重载一致 / tablet:false 不设）；
`tablet_layout_test` +1（maxWidth=null 铺满）+3 源码约束（找书控件套 TabletFrame 且禁旧重载 /
漫画书城用 `gridColumnsForGaps` / 文献详情走 TabletFrame）。全量 **1478 通过 / 1 skip**，
`flutter analyze lib test` 0 error。

---

## 2.112 v1.26.40：AI 聊聊按 DeepSeek 平板端重做 / PDF 两个真 bug / GitHub 书源

来源：用户连发四条反馈（「看看 bug、像不像 iOS 27」「这个历史会话是可以被收起的」
「外面包住对话组件的 r 角太丑」「PDF 放大上下黑边 / 阅读了没进书架 / 给 agent 更多工具」），
合并成一轮收口。这一轮**没有新页面**，改的全是既有形状与既有缺陷。

### 一、平板左侧常驻会话栏

`AssistantChatPage.build` 在 `Layout.isTablet` 时分成两栏：

```
Row(
  AnimatedContainer(width: _railOpen ? 288 : 0)   // 会话栏
    └ ClipRect > OverflowBox(锁 288) > _SideRail
  Expanded(_chatArea(showRailToggle: true))       // 对话区
)
```

**`OverflowBox` 那层不能省。** 宽度做 288→0 的动画时，`Row` 会给子项一个收窄的紧约束，
里面的 `Text` 会跟着逐帧重排，最后压成一列竖排字——看起来像「内容被挤扁」而不是「面板被推走」。
锁死 288 排版、外层 `ClipRect` 裁掉越界部分，才有「推出去」的观感。

侧栏必须有 `Material` 祖先：它是 `Row` 的直接子项，隔壁 `PageChrome` 自带的 `Material`
覆盖不到这一侧，缺了会抛 `No Material widget found`（`IconButton` / `TextButton` 都要它）。

手机不进这条分支，历史会话仍走原来的 `showSheet` 弹层。两层壳共用同一个
`_SessionList`，差别只在 `shrinkWrap`（弹层按内容收缩、侧栏占满剩余高度）和
「选中后做什么」（弹层 `pop(id)` 关面板，侧栏留在原地）。

### 二、会话按日期分组

`今天 / 昨天 / 2026年10月`。**刻意不写「3 天内 / 一周内」**：用户找历史时记的是
「十月份那次」，不是「四十天前」，年月比相对区间更接近人的记忆方式。

行 widget 先展平成一个列表（分组标题 + 行交替）再交给 `ListView.builder`——分组本身
不占会话索引，也不值得为它引入 `sliver` 的 `sticky header`。

踩坑：`AssistantSession.updatedAt` 是**毫秒 int**，不是 `DateTime`。

### 三、侧栏分界线与输入区圆角

**分界线**：两侧**同色**，只用一条 1px 线。这是照 DeepSeek 核对的——它左右都是纯黑，
靠细线划分，不是两块灰度拼色（拼色在深色模式下会在接缝留一道像素级亮边）。
两个参数都不能省：

- 颜色用 `inkFaint @40%` 而不是 `line`：`line`（#E6E6E6）在 `#F2F2F7` 上只有 5% 对比，
  肉眼几乎看不见；
- 宽度 1px 而不是 0.5：0.5 在低 dpr / 灰度抗锯齿下会被摊成一层雾，真机上等于没有线。

**输入区圆角**：旧版是三层套娃 —— 外层 `xl`(38) → 里面整宽胶囊(pill 999) → 输入框 `lg`(26)。
三层各说各话，而且胶囊两端离外壳只剩 10dp，圆弧几乎咬在一起（用户原话「外面包住对话组件的
r 角太丑」）。现在只有一层 26（`lg`，Apple 卡片档，squircle），里面**不再套任何圆角容器**：
裸 `TextField` 在上，一排小胶囊在下，和 DeepSeek 一致。

两个细节：

1. `_modelBar` 从 `Expanded` 整宽改成内容宽度（`maxWidth: 196`）——整宽胶囊在外层圆角里
   两端顶到边，看着像「塞不进去的长条」；
2. 输入框必须显式 `filled: false`——全局 `inputDecorationTheme` 是 `filled: true` + 灰底
   （给设置页那类表单用的），不关就会又铺一层灰胶囊，套娃原地复活。

### 四、发送键偏左（真 bug）

动作条原来是：

```dart
Flexible(child: _modelBar()),   // flex 默认 1
const SizedBox(width: 6),
_attachButton(),
const Spacer(),                 // flex 1
_sendButton(),
```

`Flexible` 的 flex 默认是 1，它和后面的 `Spacer` **平分**剩余宽度 —— 发送键被推到整行
中点偏左，右边空出一大截。去掉 `Flexible` 后胶囊按自身宽度排，`Spacer` 独占剩余空间。

### 五、空态标识换应用图标

原来是「`accentSoft` 圆角方块 + 书本描边图标」——任何 AI 应用都能用，和产品没关系。
现在用 `assets/icon/app_mark.png`（猫头 + 书）。

源稿 `app_icon_source.png` 是 2048×2048 + **纯黑底**，两个问题：黑底放在浅色界面上是个黑方块；
1.6MB 进包体不划算。处理：PIL 做黑底软阈值（亮度 18~58 线性过渡）转透明 → 裁内容边 →
补正方形留 4% 边 → 缩到 512，成品 220KB。**只声明成品那一张**，源稿不进 assets。

### 六、PDF 两个真 bug

**① 放大后上下黑边挡住内容**：`InteractiveViewer` 没设 `boundaryMargin`，默认
`EdgeInsets.zero`。放大到 2x 时内容已是视口两倍，但可平移范围被钉死在零边界内 ——
超出视口的部分既看不全也拖不动，上下被 letterbox 直接裁住。改成
`EdgeInsets.all(double.infinity)`；`constrained` 保持默认 true，1x 时仍按 contain 居中。

**② 阅读了却不进书架**：`lit_detail_page._read()` 里，EPUB/TXT 分支有
`if (item == null) await _addToShelf()`，**PDF 分支直接进翻页器**，漏了这一句。
顺序不能反：`_readablePath()` / `_shelfItem()` 都依赖架上条目，而 `_addToShelf` 落的
才是稳定副本（cache 里那份随时会被清）。

### 七、GitHub 书源（第八个文献源）

`lib/lit/github_source.dart`。补的是前面七家都没有的一类：**作者自己放在代码托管上的
书稿 / 开源手册 / 公版书扫描件**，raw 链接免票据直下。

和别家不一样：**两次请求**。

1. `/search/repositories?q=…&sort=stars` 搜仓库（1 次）；
2. 对排名靠前的 4 个仓库拉 `/repos/{full_name}/contents/`（每个 1 次），从目录里挑
   pdf / epub / txt / mobi / azw3 / djvu / cbz / cbr。

**根目录没有书文件的仓库直接丢弃**——只把「真能下到东西」的条目摆出来，不给用户一堆
点进去是 README 的空壳。`.md` 不收：README、文档、目录页都是 md，收进来会让结果被说明文件占满。

**限流当正常分支**：未认证时 search 10 次/分钟、core 60 次/小时。403/429 **不重试**
（重试只会把额度烧得更快），直接抛「接口限流」由 `channel` 记为该源本轮失败，其余七家
结果照常出。展开上限 4 个仓库也来自这笔账：5 次请求/检索 → 一小时约 12 轮，再放宽会让
用户搜七八次就彻底没额度。

排在 `allSources` **最后**：不挤占经典书目，也不拖慢首屏。

### 八、`text/plain` 闸门漏洞

`LitNet` 的类型白名单把 `text/plain` 当错误页拦（防 Libgen 镜像回 200 + 纯文本页），
但 GitHub raw 的 `.txt` 书**就是** `text/plain`。给 `download` 加 `allowPlainText` 开关，
只有 `hit.source == github` 时放开；放开时仍拦 `text/html` / `application/json`——
那才是一眼可辨的伪装页。

### 九、验证

- 新增 `test/github_source_test.dart` 13 条：地址拼装（中文百分号编码、`ref` 挂 query）/
  仓库解析退化（非 JSON、缺 `items`、`full_name` 无 owner）/ 目录里哪些算书（README 与子目录
  都跳过）/ raw 与 blob 链接 / 接入 `allSources` 与 `sourcesFor`。
- `test/assistant_paper_tools_test.dart` 七源 → 八源，补 `GitHub` 断言。
- `test/lit_sources_extra_test.dart` 源数量 7 → 8。
- 全量 **1488 通过 / 1 skip**；`flutter analyze lib test` 0 error。
  （`glass_shader_test` 在全量并发下偶发失败，单独跑必过——着色器编译抢资源，与本轮无关。）

### 十、没动的一项

**字体字重**。`pubspec.yaml` 只声明了 Regular 400，但 `Ios27Type` 的 9 个字阶里有 6 个用
w500/w600/w700 → Android 上是**合成假粗体**，笔画糊成一团（截图里大标题最明显）。
补字重要引入 Medium/SemiBold/Bold 三个文件、改全站字形、还要重新子集化控包体，
影响面比这一轮所有改动加起来都大，单开一轮做。详见 `iOS27风格与Bug分析.md`。

---

## 2.110 v1.26.37：音量键翻页 / 翻页预取 / 线路探测超时缓存 / 正文繁转简

来源：分析 GitHub `sui1559/Copycopy`（Kotlin 版阅读器，42 个文件 / 11,099 行主代码）后，
按「值得抄 / 要改造 / 不建议 / 我们更强」四层筛出的三条落地，第四条是改造项。

### 一、音量键翻页：必须在原生 `dispatchKeyEvent` 拦

Flutter 侧监听 `HardwareKeyboard` 在部分 ROM 上**收不到音量键** —— 系统先把它当「调音量」消费掉了。
`MainActivity` 覆写 `dispatchKeyEvent`，它在系统音量服务之前执行：

```kotlin
override fun dispatchKeyEvent(event: KeyEvent): Boolean {
    if (volumeKeyEnabled) {
        val dir = when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN -> 1
            KeyEvent.KEYCODE_VOLUME_UP -> -1
            else -> 0
        }
        if (dir != 0) {
            // repeatCount > 0 是长按连发：只认第一次，否则按住不放会翻几十页。
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                volumeChannel?.invokeMethod("volumeKey", dir)
            }
            // DOWN 与 UP 都吞掉，否则松手时系统会补一次音量调节。
            return true
        }
    }
    return super.dispatchKeyEvent(event)
}
```

**只上报不决策**：原生只给方向，翻几页 / 什么方向 / 当前是不是阅读页全在 Dart 判。
方向约定 `+1` = 音量减 = 下一页、`-1` = 音量加 = 上一页（主流阅读器约定）。
新开独立通道 `moyue/volume`：与 `moyue/native` 的「Dart 主动调、原生 result.success」不同，
这条是**原生主动推**，两者语义不同必须分开，否则 `setMethodCallHandler` 会互相覆盖。

可见性三处（少一处就是「在详情页按音量，翻背后看不见的书」）：

| 时机 | 动作 |
| --- | --- |
| `initState` | `_syncVolumeKeys(active: true)` |
| `didPushNext`（被目录/详情盖住） | `active: false` —— 这时按音量该是调音量 |
| `didPopNext` | `active: true` |
| `dispose` | `active: false` + `_volumeCaptured = false` |

`_syncVolumeKeys` 里 `_volumeCaptured == want` 就跳过，避免每帧跨平台调用。

### 二、翻页模式预取：起点必须是「本屏最后一张」

`PageView` 没有 `ListView` 的 `scrollCacheExtent`；`PageView.builder` 默认也不开
`allowImplicitScrolling`，连紧邻页都不预建 —— 每翻一页现场 `_fetchImage`，表现为「翻过去白一下」。

```dart
void _prefetchPages(int from, {int n = 3}) {
  for (final i in prefetchIndices(from: from, total: urls.length, n: n)) {
    unawaited(_fetchImage(urls[i], _headersFor(urls[i], chapterUrl: cu)));
  }
}

// 单页：i * perPage；双页：i * perPage + (perPage - 1)
```

起点写错成「本屏第一张」时，双页会浪费一个名额在本屏已有的图上，下一屏仍少一张。
`onPageChanged` 与 `_afterLoad` 各补一次（后者管「刚打开就往后翻」）。

### 三、文库线路探测：不能并行，只能缩短串行

站点在 Cloudflare 后必须走 `WenkuBridge` 常驻 WebView（Dio 过不了质询），
而 WebView 导航只有一把钥匙（`_navGate`）—— A 刚跳过去 B 又跳走，A 读到的就是 B 的页面；
跨源 `fetch()` 又被 CORS 挡。所以并发竞速在这条链路上**物理上不成立**。

只能优化串行时长：

```dart
static const Duration probeTimeout = Duration(seconds: 7);   // 单候选硬超时
static const Duration probeTtl = Duration(minutes: 10);      // 结果保鲜期
bool _probing = false;                                        // 重入保护
```

7s 的依据：`/login.php` 是几百字节的表单页，国内镜像正常 1~2 秒回；超过 7 秒多半被墙或被 CF 拦。
四个候选全挂从 128s 压到 28s。`_probing` 不是省钱而是**正确性**：两次并发探测会互相改
`baseUrl`，结果是两边都读到对方的页面、两边都判失败。

### 四、正文繁转简：Copycopy 的 `著` 是反面教材

Copycopy 的实现是 `map['著'] = '着'` 且**没有词组表**，于是「著名」被转成「着名」。
实测它整个 `ChineseConverter.kt` 里 `著` 只出现一次，`著名/著作/著者` 全无。

本项目的做法（`lib/core/t2s.dart` + `t2s_data.dart`，词表来自 OpenCC Apache-2.0）：

- 单字表 3227 条、词组表 520 条（其中 **162 条是「锁定」**：`键:键` 形式，值等于原文即不转换）。
- `著→着` 进单字表（解决「睡著→睡着」），`著名/著作/原著/显著/土著…` 21 词锁定为原文（解决误转）。
- `乾坤/乾隆` 锁定，挡住单字表的 `乾→干`；`藉` 的一对多同理由词组层分流（`藉口→借口` / `慰藉→慰藉`）。
- 引擎：单遍扫描，**词组最长匹配优先、单字兜底**，全部按**码点**匹配。

```dart
static String convert(String text) {
  // 粗筛：全文扫有没有任何可转换码点，没有就 return 同一个对象
  // 主循环：先试 maxPhrase..2 的窗口查词组，落空再查单字
  // 只命中锁定条目（内容没变）也 return 原对象 —— 调用方可用 identical 判「没变」
}
```

**为什么单字表一对多字要留在词组层**：OpenCC 的 `TSCharacters.txt` 里 `著` 零条目
（`grep -c "^著"` = 0），`台` 也是 `臺/檯/颱` 三个字各自映射而 `台` 本身无条目。
把多音字硬塞进单字表，就必须给每个词配一条白名单兜底 —— 那正是 Copycopy 缺的那一层。

**生成脚本的两个真 bug**（都被测试抓出来）：

1. 第一版把 `k == v` 的条目全过滤掉，结果 `乾坤:乾坤` 这类**锁定条目**也没了 →
   「乾隆」变成「干隆」。锁定条目的语义是「不转换」，必须保留。
2. 第一版用 `k.length != 1` 判单字，扩展 B 区字（`𧶧` 等 66 个）在 UTF-16 里占**两个**
   code unit 被整批漏掉。改用 `k.runes.length`，引擎侧同步改成按码点匹配。

**性能**（`tool/gen_t2s.dart` 生成，产物已入库）：繁体章 4000 字 3.7ms；简体章（绝大多数）
0.43ms 且 `identical` 直接返回；词表解析 23ms 是一次性开销，已挪到 `addPostFrameCallback`。

### 五、验证与产物

- 新增 `test/t2s_test.dart` 18 条 / `test/key_paging_test.dart` 11 条 / `test/wenku_probe_test.dart` 8 条，
  全量 **1436 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- APK 30.1MB（31,522,778 B）；sha256 `d5c6ad857026718841e8025c0fade6c140881e2056f9f80deb7ac8a938894125`；
  badging `1.26.37 / 206` / 仅 `arm64-v8a`；签名 `ac1ccc8f…fa1f3` 不变。
- 产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.37.apk`。

---

## 2.109 v1.26.36：找书列数随平板宽度自适应 / 列间隙修正 / 标题行不溢出 / 历史统一一栏

本版没有新需求，全是 v1.26.35 交付后自测出来的缺陷。

- **① 平板上 3 列封面被拉成瘦长竖条**。`crossAxisCount` 写死 3 是手机上的正确值，但平板内容区 720~1000 宽时每格到 325；格高由 `childAspectRatio 0.58` 与格宽**等比**（≈ 格宽 / 0.58）推出 —— **「格子变大」实际是「封面被拉成一条竖条」**（格宽 325 / 格高 560，看着像挂历）。固定列 + 固定比例的组合注定在变宽下失效：比例管的是「高/宽」，宽一变高就等比放大，封面永远是那个形状、只是整体拉长。
  新增 `Layout.bookGridColumnsFor(contentWidth)`，语义是**「取让格宽不超过 `bookCellMaxWidth`(180) 的最小列数」**：
  ```dart
  static int bookGridColumnsFor(double contentWidth, {double gap = 12, double maxCell = bookCellMaxWidth}) {
    if (contentWidth <= 0 || gap < 0 || maxCell <= 0) return bookCellColumnsPhone;
    for (var c = bookCellColumnsPhone; c <= 8; c++) {
      final cell = (contentWidth - (c - 1) * gap) / c;
      if (cell <= maxCell) return c;
    }
    return 8;
  }
  ```
  手机 328 → 3 列 101 宽（用户点名的样子）；600 屏 → 4 列 133；768 → 4 列 163；1024 → 6 列 151。列数**单调增长、一次只加一列**。第一版按阈值分段放宽（手机 3、600+ 给 5、840+ 给 7），实测会「3 直接跳 5」，同屏封面数量突变、观感像换了页面，改成试算循环后解决。`_searchCardAspect` 保持 0.58 —— 格宽被 180 顶住之后格高也自然被顶住，比例不必跟着动。
- **② `gridColumnsFor` 忽略列间隙，8 列时把最后一列裁掉半个**。老实现 `(content / minCell).floor()` **完全不计 `(cols-1)*gap`** 的开销，列数越多低估越狠：8 列 × 12 = 84dp 误差，正好把每格压到 `minCell` 之下，`ClipRect` 就切掉了最后一列的一半。
  ```dart
  // 计入列间隙后误差为 0
  static int gridColumnsForGaps(double contentWidth, {required double minCell, double gap = 12,
      int min = 2, int max = 8, double tolerance = 0.05}) {
    if (contentWidth <= 0 || minCell <= 0) return min;
    final per = minCell * (1 - tolerance) + gap;
    final c = ((contentWidth + gap) / per).floor();
    return c.clamp(min, max);
  }
  ```
  漫画分段的 `_mangaColumns()` 改为调用它。老 `gridColumnsFor` 原样保留（其它调用点行为不动）。
- **③ 纯 `floor()` 会把手机 3 列压成 2 列（改 ② 时自己踩出来的）**。328 宽 / minCell 104 / gap 12 的精确解是 2.93 → `floor` 得 2；但老行为是 3 列 101 宽、视觉上一直能看，退成 2 列是**真回归**（封面从 138 宽变成 156 宽，看着更「胖」，用户会觉得排版变了）。所以 ② 里那个 `tolerance = 0.05` 不是凑数：`per = 104*0.95+12`，328 回到 3 列，而真正的容量不足（868 宽要 8 列）仍被挡成 7 列。测试把「手机 328/358/382/406 都是 3 列」和「288（320 屏）允许 2 列」两条并列写死 —— 320 极窄屏 3 列只有 84 宽，连封面都看不清，2 列 138 才是对的。
- **④ 标题行大字号溢出**。「找书」标题 + `AI` 胶囊 + 「文献库」胶囊是 `Row` 里三个**固定宽**元素，1.3~1.5 倍系统字号下 release 直接裁掉右侧 —— 用户看到的是按钮少一截（debug 不裁，所以只有真机才显）。标题与「文献库」各自包 `Flexible` + `maxLines: 1` + `TextOverflow.ellipsis`：挤压时**先省略文字**，不切按钮。`Row` 里带固定宽元素又怕大字号，`Flexible` + 省略是唯一正解。
- **⑤ 找书页两个分段的历史不该分开**。v1.26.35 在找书页的漫画分段写了 `scope: SearchScope.comic`，与「漫画书城」共了一份历史。用户原话的「找书 / 漫画书城 / 轻小说文库各自独立」指的是**三个页面**，不是找书页内部的两个**分段** —— 在漫画分段搜过的词，切回小说分段发现历史空了，只会觉得记录被吞。整页统一 `SearchScope.novel`（`_search` / `_idle` / `_match` 三处调用点全部写成常量），并加一条**读源码**的断言把「不许按分段分叉」钉死：
  ```dart
  expect(src, contains('app.addHistory(key, scope: SearchScope.novel)'));
  expect(RegExp(r'scope:\s*_kind\s*=='), isNot(matches(src)));
  ```
- **测试**：`test/layout_test.dart` 新增「找书结果网格列数（v1.26.36）」10 条、`test/search_history_scope_test.dart` 补 2 条。全量 **1399 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 其中一条断言是改代码过程中「反证」出来的：`gridColumnsFor(868, minCell: 104)` 返回 8、`gridColumnsForGaps(868, …)` 返回 < 8 且格宽 ≥ 104 —— 把「忽略间隙会裁列」这件事直接写成可复现的对照，而不是注释里的一句话。
- **产物**：APK 30.1MB（31,522,778 B）/ sha256 `275704db49612ce760610272fc2b0335fab4138b76734eaa235497514a882ece` / badging `1.26.36 / 205` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.36.apk`。
- **真机盲区**：平板 4~6 列的实际疏密（5 列这种奇数档最容易显空）、101dp 宽格子里 20 字以上书名单行省略的观感 —— 后者是手机上必然的取舍，要两行得把 aspect 降到约 0.52。

---

## 2.108 v1.26.35：设置页顺序 + 找书页 AI 入口 / 三列网格 / 平板排版 / 三处独立历史

六条都是用户点名的需求，一起做。

- **① 「关于」移到设置页最后（用户：「设置页 把关于放到在最下面」）**。`_sections` 的顺序改为「书源 → 轻小说文库 → 漫画 → 文献 → 本地 → 朗读 → 外观 → AI 助手 → 关于」。「关于」是偶尔点一次的信息项，夹在中间会把日常设置项切碎。顺序表提成 `SettingsPage.kTitlesInOrder`：
  ```dart
  static const List<String> kTitlesInOrder = <String>[
    '书源', '轻小说文库', '漫画', '文献', '本地', '朗读', '外观', 'AI 助手', '关于',
  ];
  ```
  只测这张表不够 —— 有人改了 `_sections` 的书写顺序、没动表，测试还是绿的。所以 `settings_order_test` 里另有一条读源码的断言，按 `SettingsSection(\n 'xxx'` 的**出现次序**与原表逐项比对。
- **② AI 助手分组加「实验性」小字（用户：「设置页AI助手的大项的文字添加小字 实验性」）**。三层传递：`SettingsSection.badge` → `IosGroup.headerBadge` → `IosSectionHeader.badge`。渲染成标题右侧的低饱和药丸（`AppColors.surfaceAlt` 底 + `inkFaint` 字 + 11 号），刻意不用 accent —— 它是提示不是卖点，抢走标题的视觉位反而显得这块更重要。
  平板上另有处理：双窗格左栏只有 272dp，「AI 助手」+ 药丸同行必然把标题挤成省略号，所以 `_tile` 里小字挂在**第二行**、字号收到 10.5。行高 58dp 仍放得下（16 号约 19 + 10.5 号约 13 = 32）。
- **③ 找书页加 AI 对话入口（用户：「找书那里添加一个AI按钮，AI对话的入口」）**。标题行在「文献库」左侧加 `GlasmioCapsuleAction(label: 'AI', icon: IosIcons.cleaning_services_outlined)` —— 那个图标本身就是 Cupertino 的 `sparkles`，与设置页「AI 助手」同源，一眼认得出是一回事。
  `AssistantChatPage` 新增可选 `initialPrompt`：**只预填输入框，不自动发送**。写进 `initState` 直接改 controller（此时还没上屏，不必等帧；等帧会让用户先看到空框再跳出文字）。
- **④ 搜不到时的 AI 提示与入口（用户：「找书页搜索中添加个提示，提示用户搜不到书试试用AI搜索，添加入口」）**。小说空态与漫画空态各挂一颗 `GhostButton('搜不到？让 AI 帮找')`，预填「帮我找一本书：<关键词>」/「帮我找一部漫画：<关键词>」。
  漫画那边加了条件 `_mangaSearched && _keyword.isNotEmpty`：**真搜过了**才给这个按钮。刚进页面就弹会让人以为「搜索坏了，得去问 AI」。
- **⑤ 结果改 3 列 × n 行（用户：「找书页搜到的书的排列变成3横×n竖」）**。`SliverList` + `BookRow` 换成 `SliverGrid` + 新 `_bookCard`：
  ```dart
  static const int kSearchGridColumns = 3;
  static const double _searchCardAspect = 0.58;
  ```
  列数写死 3（用户点名的值）。`0.58` 是从格宽反推的：手机 (360−32−24)/3 ≈ 101 宽 → 174 高 = 封面 134（3:4）+ 书名 20 + 作者 18。用比例不用固定宽，平板格宽变大时字与封面的间隙不会变形。卡片里「N 源」并到作者行右端，不额外占一行高度。点进详情仍是 `book-cover:<id>` 配对飞行。
- **⑥ 平板排版（用户：「搜书页面排版适配平板，内容全是中间不太好」）**。原来小说走 `Layout.listMaxWidth`(720)、漫画走 `null`（铺满），平板上两个分段一个挤中间一条、一个拉到两端，同一个页面像两个应用。新增：
  ```dart
  static double? contentMaxWidthFor(double screenWidth, {bool dense = false, bool tablet = true}) {
    if (!tablet || screenWidth < mediumShortSide) return null;   // 手机满宽
    if (screenWidth < expandedShortSide) return dense ? 900 : listMaxWidth;
    return dense ? contentTypeDenseMaxWidth : contentTypeMaxWidth;
  }
  ```
  `contentTypeDenseMaxWidth = 1120` / `contentTypeMaxWidth = 1000`。`dense` 的语义是「内容是网格」——格子等分，横向宽一点不会出现「一行两端隔半个屏」的扫读断点。测试里补了一条「网格上限必须 ≥ 列表上限」，防止以后有人把两个常量改成倒序、切分段时横向抖动。
- **⑦ 三处独立搜索历史（用户：「漫画书城和轻小说文库搜索框下面添加历史搜索记录，跟找书那个一模一样，但是搜书，漫画书城，轻小说文库，历史记录各自独立」）**。
  - `AppState` 新增 `Map<String, List<String>> searchHistoryByScope`，三个作用域 `novel` / `comic` / `wenku`，各自 20 条封顶；`addHistory` / `removeHistory` / `clearHistory` 全部加 `scope` 参数（默认 `novel`，既有调用点不受影响）。
  - 顶层 `history` **保留并始终镜像 `novel`**：AI 桥的 `list_history` 还在读它，改语义会牵出一串。
  - 加载时如果只有旧档的顶层 `history`，整份归入 `novel` —— 用户原来的历史不会凭空消失（它本来就是在「找书」产生的）。
  - 抽 `lib/ui/search_history.dart`：`SearchHistoryBoard`（标题 + 清空 + 词胶囊 + 长按删单条 + 底部说明）+ `SearchScope` 常量。三处共用一份实现 —— 复制三遍必然下次只改一处。
  - 接入点：找书页 `_idle`（按当前分段选 scope）、漫画书城 `_body`（`!_searched` 且历史非空时铺历史）、轻小说文库 `_body`（新增 `_hasSearched` 才分得清「刚进来」与「搜了没结果」）。
- **测试**：新增 `test/search_history_scope_test.dart`（11 条）、`test/settings_order_test.dart`（10 条）、`test/layout_test.dart` 补「内容区定宽」组（5 条）。全量 **1387 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**（187 条 info 为历史遗留，不计入基线）。
- **产物**：APK 30.1MB / sha256 `3bae550e41908f091c7649ba890664e3c724f35111118bedd4d266c080e25f1e` / badging `1.26.35 / 204` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.35.apk`。
- **真机盲区**：三列网格里长书名（如 20 字以上）在 101dp 宽的格子里只能显示一行省略号 —— 手机上这是必然的取舍，若要两行得把 `childAspectRatio` 降到约 0.52 并接受格高变化；平板上格宽大、不会截断。AI 入口的实际可用性取决于用户是否配了模型。

---

## 2.107 v1.26.34：搜索流取消 + 三处内存缓存加帽

这一版没有新增功能，专查「跑久了不还资源」的窟窿。四处，两处是行为 bug、三处是内存无界。

- **① 搜索页切模式 / 清空不取消搜索流（`lib/ui/search_page.dart`）**。小说搜索是 `WebNovelService.search()` 返回的 `Stream`，`_sub` 一直挂着；用户在「小说 / 漫画」分段里切走、或点清空，代码只清了 `_groups` / `_keyword`，**没动 `_sub`**。后果两层：旧模式的命中继续往列表灌（切回小说看到的是上一轮残留），慢速定时器还在跑（明明已经清空，却 2.5 秒后弹出「还在搜…」）。新增 `_cancelRun()`：
  ```dart
  void _cancelRun() {
    _sub?.cancel();
    _sub = null;
    _slowTimer?.cancel();
    _slowTimer = null;
  }
  ```
  调用点在两处，同时把 `_searching / _slow / _failed / _note` 一并复位 —— 分段切换时（紧跟 `_stopLive(clear: true)`）和 `GlasmioSearchBar.onClear` 里。
- **② 漫画搜索 `await` 无法取消 → 用轮次号丢弃（同文件）**。`_searchManga` 是 `await manga.searchAll(key)`，协程没法 `cancel`；切图源、切模式、改关键词时旧请求照旧回来 `setState`。引入 `int _mangaGen`：
  ```dart
  Future<void> _searchManga(String key) async {
    final gen = ++_mangaGen;
    setState(() { /* 进入 searching */ });
    _slowTimer?.cancel();
    _slowTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && gen == _mangaGen && _searching) setState(() => _slow = true);
    });
    try {
      final list = src == null ? await manga.searchAll(key) : await src.search(key);
      if (!mounted || gen != _mangaGen) return;   // 过期结果，丢弃
      setState(() { /* 写结果 */ });
    } on MangaException catch (e) { if (!mounted || gen != _mangaGen) return; /* … */ }
    catch (e) { if (!mounted || gen != _mangaGen) return; /* … */ }
  }
  ```
  三处 `setState`（成功 / `MangaException` / 兜底 catch）全部先过轮次校验 —— 否则上一轮的失败提示会盖掉正在跑的新一轮。
- **③ `MangaRepository._detailCache` 无界（`lib/manga/manga_repository.dart`）**。缓存的单位不是「一本的简介」，而是 `MangaDetail`——带着**整本目录**，热门站一本几千话。翻几十本不还，内存只涨。加 `static const int maxDetailCache = 48`，写入后按插入序 FIFO 淘汰：
  ```dart
  _detailCache[key] = d;
  while (_detailCache.length > maxDetailCache) {
    _detailCache.remove(_detailCache.keys.first);
  }
  ```
- **④ `WebNovelService._index` 内存侧无界（`lib/assistant/search/web_novel_service.dart`）**。`_indexFor(kw)` 每个关键词一份 `_KeywordIndex`（几千条源地址 + 时间戳），原来只增不减。现在是超 `_maxKeywords * 2`（=60）时按 `at` 丢最旧，**跳过当前 kw**——正在用的那份不能被自己裁掉：
  ```dart
  if (_index.length > _maxKeywords * 2) {
    final keys = _index.keys.toList()
      ..sort((a, b) => _index[b]!.at.compareTo(_index[a]!.at));
    for (final k in keys.skip(_maxKeywords * 2)) {
      if (k != kw) _index.remove(k);
    }
  }
  ```
- **⑤ `WebNovelService._registry` 无界**。搜索结果登记表（供「AI 卡片点开」反查）随会话增长。加 `static const int maxRegistry = 2000`，`register` 先 `remove` 再插（重新登记挪到队尾 = 刷新新鲜度），再裁队首：
  ```dart
  static const int maxRegistry = 2000;
  void register(WebNovelHit hit) {
    _registry.remove(hit.key);
    _registry[hit.key] = hit;
    while (_registry.length > maxRegistry) {
      _registry.remove(_registry.keys.first);
    }
  }
  ```
  这里刻意用「插入序 + 重插」而不是「超过就删不在索引里的」：UI 从卡片重建的临时命中并不在 `_index` 里，那种写法会把**刚登记的那条**一起清掉，表现成「刚搜到、一点就说过期」。
- **排查过、确认不需要改的**：`PendingChapterImages`（已有上限 8）、`book_query._normCache`（上限 8192）、`normalizeBookText` 的缓存策略、`CurlController` / `FlipController`（只存 `State` 弱引用，没有要 `dispose` 的资源）、`Cover` / `CoverFlowGate` 票据、以及全部 async 后 `Navigator.of(context)` 调用点（都已有 `mounted` 保护）。
- **测试**：`test/web_novel_test.dart` 新增一条，锁死「registry 超上限按插入序淘汰，但刚登记那条一定留着」：
  ```dart
  test('registry 超过上限时按插入顺序淘汰，但一定保留刚登记的那条', () { … });
  ```
  全量 **1362 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- **产物**：APK 30.0MB / sha256 `ec500d943c1ce73f25d5293ede8b8f89e5b1f626cf057178a579ab7b172c14d0` / badging `1.26.34 / 203` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.34.apk`。

---

## 2.106 v1.26.33：搜书输入框跨页收键盘 + Dock 折射/模糊各加强 10%

- **① 搜书输入框焦点跨页残留（用户：「搜书的输入框，当用户去其他功能了就关掉，不要一直在前台闪导致其他功能老是弹出手机输入键盘」）**。四个 tab 是常驻 `PageView`（`_KeepAlivePage` 包着，滑走不销毁），`SearchPage` 的 `FocusNode` 因此一直活着：用户点开输入框后切去书架 / 探索 / 设置，那个**隐藏的输入框仍持有焦点**，系统软键盘于是被反复拉起、盖住别的页面。改法是在三种「离开搜索页」的时机统一 `unfocus` 收键盘：
  1. **切 tab**：`bus.dart` 新增全局 `searchPageActive`（`ValueNotifier<bool>`），Shell 的 `_go()` 与 PageView 的 `onPageChanged` 都按「是否落到搜索 tab（下标 2）」写它；搜索页 `addListener(_onActiveChanged)`，变 false 就 `_focus.unfocus()`。
  2. **push 新页面**：搜索页混入 `RouteAware`，`didChangeDependencies` 里向 `appRouteObserver` 订阅，`didPushNext()` 时收键盘（从搜索页进详情 / 文献库 / 漫画书城 / 漫画详情）。
  3. **App 退后台**：混入 `WidgetsBindingObserver`，`paused` / `inactive` 时收键盘（部分 ROM 不主动收）。`dispose` 里也补一次 `unfocus`，防「返回后输入法盖住别的页」。**只收键盘、不清输入内容** —— 切回来还想接着看原来的词。
- **② Dock 折射与模糊各 +10%（用户：「dock栏折射度和水滴的折射值强一点强十分之一，浅色深色模式下模糊度高一点点点加多十分之一就行，现在dock栏的可读性有点差」）**。`lib/ui/glass/glass_dock.dart` 全部光学参数等比 +10%：
  - 容器 `GlassSurface`：`GlassBlur(4) → 4.4`、`refractionHeight/Amount 24 → 26.4`（demo 的 `lens(24.dp)` 整体 ×1.1）。
  - 图标水膜（`DockLensPainter`）：`bandFor 10p → 11p`、`amountFor -14p → -15.4p`、`depthFor 0.167p → 0.1837p`（内部放大 1.2 → ~1.225）、`chromaticFor 0.5 → 0.55`。
  - 页面层：`pageBandFor 4p → 4.4p`、`pageAmountFor -8p → -8.8p`、`pageDepthFor 0.04p → 0.044p`。仍满足「边带 < 交界缝隙」约束（放大后交界线落 33.47dp，边缘余 9.65dp > 边带 4.4dp）。
  - **可读性根因**：Dock 背后内容模糊不足时，深色图标/标签压在杂乱背景上对比不稳；把 sigma 从 4 提到 4.4、背景更糊，图标与文字的对比随之稳定。折射 +10% 让玻璃边更「厚」，与水滴折射一起变强。
  - `test/ios_dock_test.dart` 同步更新钉死的旧值断言：`bandFor/chromaticFor/amountFor/depthFor` 与 `refractionHeight 24→26.4`、sliver `9.79→9.65`（仍 `greaterThan(pageBandFor(1))`）。
- **测试**：全量 **1361 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- **产物**：APK 30.0MB / sha256 `05d90a8f9ab515395ffcf0bcc3e24b1a1749c8ad42f7d5054fd9f22b6d687731` / badging `1.26.33 / 202` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.33.apk`。

---

## 2.105 v1.26.32：小说/漫画搜索相关性排序统一 + 任务面板定时扫除死角

- **① 小说搜索排序口径对齐文献（`WebNovelService.search`）**。原来只有一档粗评分：`_score` 用「全等 +1000 / 包含 +600+长度 / 反包含 +300 / 有作者 +20」，再 `out.sort((a,b)=>_score(b).compareTo(_score(a)))`。两个真问题：
  1. **缺「前缀」档**。「三体」搜出来，「三体全集」（前缀）只能靠 `contains` 的长度加分勉强靠前 —— 遇到书名更长的无关条目就被压到后面，而前缀命中几乎一定是正主。
  2. **`List.sort` 不稳定**。同分条目在每个源回来顺序略有差异时，相对次序每次都会变 —— 同一本书这次第一、下次第七，用户会以为搜索结果在随机洗牌。
  改法：抽出公开静态 `sortHitsByRelevance(List<WebNovelHit>, String)`（纯函数、可单测），档位与文献搜索统一为「全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120」+ 命中长度 `(len*5).clamp(0,180)` + 有作者 +24；排序用 `(score, index)` 双键，**同分严格保持到达顺序**。同时「书名是关键词的子串」不再要求 `t.length >= 3` —— 用户搜「三体 黑暗森林」时书名只有「三体」两个字才是正主，旧条件把它踢到最后一档。
- **② 漫画搜索同样升级（`MangaRepository.searchAll`）**。原来是 3/2/1/0 粗打分 + `ranked.sort((x,y)=>y.$1.compareTo(x.$1))`（不稳定）。抽成公开静态 `rankBriefsByRelevance(List<MangaBrief>, String)` 对齐同一口径，稳定排序。**顺带修一个真丢结果的 bug**：`searchAll` 里 `if (score > 0) ranked.add(...)` 会把「书名是关键词的片段」当推荐位**直接丢掉** —— 用户搜「进击的巨人 最终季」而书名只叫「进击的巨人」时，唯一正确的那本被扔了。现在保留并给 360 档（`kwNorm.contains(t) && t.length >= 2`）。
- **③ 任务面板「已完成」永久挂着的死角（`DownloadTasksPage`）**。v1.26.31 加了 `_sweepTimer`，但只在 `initState` 排一次：若打开面板时**没有**已结束任务，定时器跑完就不再排；此后某个正在跑的任务才 finish —— 这一次 notify 只触发 `setState`，没人给它排扫除，那条「已完成」就一直挂在列表里（正是要修的现象的死角）。改 `_onBoard` 每次表变动都调幂等的 `_ensureSweep()`：只要存在已结束任务且没有定时器在跑，就排一轮。
- **测试**：新增 `test/novel_manga_rank_test.dart` 10 条（小说 6：全等/前缀/包含/反包含/沾边排序、前缀压过更长包含、子串前档、同分稳定、有作者优先、空词不崩；漫画 4：五档排序、片段不当推荐位丢、同分稳定、空词空表不崩）。全量 **1361 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- **产物**：APK 30.0MB / sha256 `a68cd4ac807f02f61bef2ab77dc2f94ffc692c854fb3f58d25e605a868d078f6` / badging `1.26.32 / 201` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.32.apk`。

---

## 2.104 v1.26.31：五处用户点名修复（插图不显示 / 找书排序 / 文案精简 / AI 卡点不开 / 任务可停）

- **① 阅读页正文插图不显示，点开大图却能看（用户点名：「插图能点进去，但是阅读的书页不加载」）**。这是一处**首帧早于补图的错帧**：`_load()` 里先 `setState(_loading = false)` 再 `await` 取图/补图，界面已按 `_chapterFigures = []` 渲染完毕，每个 `image://` 行被画成「［插图缺失］」并**落进 `_paraCache` 段落缓存**；之后 `_recoverWenkuFigures` 的 setState 只改了 `_lines/_chapterFigures`，段落缓存仍是旧版 → 永远停在缺失态（点开大图走的是另一条 `_openFigure`，所以能看到）。修法：把「取图 / 补图 / 量比例」全部排在 `_loading = false` 之前；`_recoverWenkuFigures` 新增 `force` 参数（用户点「［插图缺失，点此处重试］」时能再试，原来 `_figureRecoverTried` 一次就永久放弃），成功后补 `_contentRev++` / `_paraSig = ''` / `_paraCache.clear()`；`_chapterFigure` 加二次查表兜底，`final fig = file;` 提为非空局部变量（闭包捕获会让 `file` 的类型提升失效）。
- **② AI 找书结果无排序（用户点名：「ai找书相关性高的排前面ai来排序」）**。`BookSearchService.search` 原样按「lit 源 → zlib → anna」拼接顺序返回，与查询无关。新增纯静态 `rankByRelevance`：书名全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120，再叠「命中长度」、有作者 +24、有年份 +8；**同分保持原顺序**（稳定排序，`_ScoredHit` 带 `order` 字段）。
- **③ 「关于」页与全应用提示文案臃肿（用户点名：「像大厂做的，废话不要这么多」）**。六个分组（这是什么 / 界面与技术 / 书源与规则 / 责任边界 / 致谢 / 反馈）全部压成要点式、删掉散文；「不托管 · 不运营」合并，致谢合成一句。顺手把应用名从「墨阅」纠正为「耄耋阅读」，副标题「本地阅读 · 不联网也能读」改「本地阅读 · 离线可读」。
- **④ AI 收到的书（网文/漫画卡）重启或换会话后点不开（用户点名：「AI收到的书不能直接点开」）**。卡片原来只靠 `WebNovelService._registry` 内存登记表反查 `hitByKey`，重启/换会话即空 → 一律弹「搜索结果已过期」。修法：`NovelCardView` 新增 `sourceUrl / bookUrl / intro / lastChapter` 四个字段（随会话 JSON 落盘），`_openNovelCard` / `_fetchNovelByKey` 反查失败时就用卡片字段重建 `WebNovelHit(...)` 并 `WebNovelService.instance.register(hit)`；漫画卡补灌 `bookUrl`（`j['url']`）。
- **⑤ 后台任务看板两处真缺陷 + 「AI 抓整本」可停（接 v1.26.30）**。`TaskBoard.sweep()` 按 `startedAt` 判超期是错的——跑 2 分钟才完成的任务，`startedAt` 早就在 2 分钟前，一 finish 就被当超期清掉，与「让用户看到刚完成」直接矛盾 → 新增 `finishedAt` 字段并从此起算。`copyWith` 的 `error: error ?? this.error` 无法清空错误（重新 begin 一个失败过的任务仍挂旧错误）→ 改用哨兵 `const Object _sentinel`，`error = _sentinel` 表示「没传」、`null` 表示「清空」。`download_tasks_page` 加 `Timer _sweepTimer`（按 `keepFinished` 节奏扫，面板开着时「已完成」不会永久挂着）。`AI 抓整本`（`kind == '抓取'`）接停止键：`WebNovelService.cancelFetch(taskId)` + `_fetchCancelled` 集合 + worker 逐章检查，收尾保留断点续传并抛「已停止…」，两处调用方（`chat_page` / `search_tools`）按前缀分流不当失败。
- **测试**：新增 `test/book_search_rank_test.dart` 5 条（整串命中排最前 / 书名是查询词子串 / 同分保持原顺序 / 信息完整度参与 / 空查询与空列表不崩）；`test/task_board_test.dart` +3（共 11：重新 begin 清旧错误 / finish 记 finishedAt / sweep 不误删跑得久刚完成的）；`test/web_novel_test.dart` +2（`toJson` 含 `sourceUrl`+`bookUrl` / `register` 后 `hitByKey` 查得到）。全量 **1351 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- **产物**：APK 30.0MB / sha256 `042b1227890b9632beb8cf5d833dc6fe6c0ff2941fd335a89c1cfa9204d8910a` / badging `1.26.31 / 200` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.31.apk`。

---

## 2.103 v1.26.30：详情页三路分流 / 插图补取与整页宽 / 任务看板

- **① 详情页报「书源已被删除」误伤本机书与文库书（用户点名）**。`DetailPage._load()` 原来只有一条路：`sources.sourceByUrl(_book.sourceUrl)`，取不到就抛「书源已被删除」。但「正文在哪」其实有三种：
  1. **本机书**（`isLocal`：`local` / `lit`）—— 正文在 `files/local/<key>/<i>.txt`，目录表在 `meta.json`；
  2. **文库书**（`WenkuBinder.isWenku`）—— 有远端章节地址，走 `wenku.detail(bid)` + `wenku.toc(info)`；
  3. **书源书** —— 才是原来的规则引擎那条。
  改法：`_load()` 先按上面顺序分流（`_loadLocal()` / `_loadWenku()`），三条都不命中才报书源已删。新增 `AppState.readLocalChapters(bookKey)`：读 `meta.json` 的 `chapters` 数组还原章名；文件缺失/坏掉时按磁盘上真实存在的 `<n>.txt` 序号兜底（**按真实序号，不是 0..n-1 硬编号**，中间缺章不会错位）。文献阅读页 EPub 一样走这条，不再说「书源被删」。
- **② 轻小说阅读页加载不出插图（用户点名，参考 Wenku8_Flutter）**。根因是「有标记、没文件」：文库 `_attachImages` 在取图全失败时把图片行**整段删掉**，于是缓存里只剩正文、图永远没机会落盘，而且连「该有图」的判据都没了。改三处：
  1. `WenkuRepository._attachImages` 全失败时 `return lines`（保留 `image://wk…:序号` 标记），阅读页据此知道「这里本该有图」；
  2. 阅读页新增 `_recoverWenkuFigures(index)`：仅文库书、且本页「有标记没文件」时，回站点 `wenku.chapterLines` 重取 → `app.writeCached` → `readChapterImages` → 刷新本页（`_figureRecoverTried` 保证一次阅读只试一次，避免反复打站点）；
  3. `_fetchImage` 重试一次（`rawGet` 偶发空包 / 短包时补一次），仍然失败才放弃。
- **③ 滚到插图位置滑不动（用户点名）**。`Image.file(fit: fitWidth)` 在图片**解码前**拿不到尺寸 → 该帧高度为 0 → `ListView` 的 extent 突然从 0 跳到几千 → 手指拖到一半被吃掉、回弹。改法：按 `ui.instantiateImageCodec(bytes, targetWidth: 32)` **只解 32px 小图**问宽高比（不占 imageCache、不产生整图内存峰值），拿到后 `SizedBox(width: pageW, height: pageW / aspect)` 先把高度占住；外层 `OverflowBox(minWidth/maxWidth: pageW)` 顶到页面左右边缘（正文列有 `marginX` 缩进，插图要整页宽就得撑出去），`BoxFit.contain` 保比例；**不加任何 `onVerticalDrag*`**，把纵向手势全交回滚动。
- **④ 后台任务看板（用户点名「所有后台任务都要有停止按钮」「设置-下载加下载任务按钮」）**。新建 `lib/data/task_board.dart`：进程级单例 `TaskBoard`，业务层 `begin/update/finish` 写文案与数字，面板只读；`id` 稳定则视为更新（`startedAt` 恒定不跳），结束保留 `keepFinished = 10s` 再 `sweep()`。四条链路全部登记：下载小说 / 合成音频（`offline.downloadChapters`）、全源扫描（`WebNovelService._scanRest`）、AI 抓整本（`downloadBook`）。新建 `lib/ui/download_tasks_page.dart`：卡片 = kind 药丸 + 标题 + 停止键/完成图标 + 详情/错误两行 + 进度条；停止键按类型分派（扫描 → `stopScan(reason:'user')`，其余 → `offline.cancel()`）。入口两处：下载页 AppBar 沙漏图标（`runningCount > 0` 时右上角 7×7 红点）、设置页「下载」下方「下载任务」行（右侧 `N 个在跑` / `空闲`）。
- **⑤ 下载清单按「最近下载」倒序（用户点名）**。`listCache` / `listComicCache` / `lit.listFiles` 原来按书名排，完全看不出新旧。全改成按**文件 mtime 倒序**：组级时间取组内最大 `stat().modified` —— 刚补过一章这本书就自动浮顶，不用另存「什么时候下的」元数据（文件时间本身就是事实）。`stat()` 与取大小同一批完成，不多一轮 IO。同 mtime 再按书名/标题，保证顺序稳定。
- **⑥ 探索页 mangadex 中译不展示（用户点名「这个源没有封面」）**。`_loadManga` 源过滤加 `s.id != 'mangadex'`——它以前虽被 `add()` 的「空封面」挡掉，但仍占洗牌后一个源名额，轮询到它就是整个源白跑一趟还挤掉一个真有封面的。`RecommendRepository.init()` 恢复旧缓存时同样跳过 mangadex，别撑到下一轮刷新才消失。`MangaRepository.detail` 源缺失时不再 `?? active`（以前拿别的站解析器报「站点可能改版」），改抛 `notFound` + 「这本书的图源『X』已经不在了 / 换一个来源或重新搜索一次」。
- **测试**：`test/task_board_test.dart` 8 条（begin 可查 / 同 id 只更新且 startedAt 不变 / update 对未登记与已结束静默忽略 / finish 记 error / ratio 三态 / 排序 / runningCount 不算已结束）；`test/v12630_regressions_test.dart` 8 条（`readLocalChapters` 有/坏/缺/目录不存在四态、`listCache`/`listComicCache` mtime 倒序、`manga.detail` 源缺失报 notFound、`recommend.init` 丢 mangadex）。全量 **1342 通过 / 1 skip**；`flutter analyze lib test` 0 error / 0 warning。

---

## 2.102 v1.26.28：运行态按会话隔离（别的对话在跑，别牵连本对话）

- **问题**：`AgentRunner` 是单例，它的 `busy` / `running` 是**全进程**唯一的；但界面上每个对话页挂的是同一个运行器，而 `_send()` 只拿全局 `runner.busy` 判断要不要走「中途引导」。于是——**A 会话在后台跑着（用户刚退出这一页去看 B），用户在 B 会话里打字发送**：
  1. 这句话被 `steer()` 写进 **A 的当前轮分支**（`steer` 内部用的是 `runner.sessionId`，即 A 的 id）。B 里说的话，落进了 A 的对话历史。
  2. B 的输入框此刻也显示成**停止键**（`_running` 取的是全局 `r.running`），用户以为在操作 B，一点就把 **A 正在跑的任务停掉**。
  这是 v1.26.4 那个「结果跑到另一个历史记录」的同一种病（全局态没有会话归属），只是方向相反：那次是「输出串出去」，这次是「输入串出去 + 误停」。
- **改法**：状态仍在单例里，但**判定按会话**。
  1. `AgentRunner` 新增两个谓词：`runsFor(viewerSessionId)`（这一轮是不是在替查看者这个会话跑 = `running && sessionId == viewer`）、`busyForOther(viewerSessionId)`（运行器被**别的**会话占着）。
  2. `_onRunner()` 里 `_running = r.runsFor(_store.current?.id)` —— 让本页输入框 / 提示语反映的是「**本会话**在不在跑」，而不是全局。别的会话在后台跑时，本页看起来是空闲的（显示发送键、不提示「正在执行」）。
  3. `_send()` 三路分流：`busyForOther` → 明确提示「另一个对话正在执行，先在那边停止或等它结束再发」（单例一次只能跑一轮，`start` 会直接 `return`，不能静默把话改道）；`runsFor(自己)` → 才走 `steer` 中途引导；否则正常 `start`。
  4. `_stopRun()` 加会话守卫：只停本会话那一轮，点不到别的会话的任务。
- 测试：`test/agent_runner_test.dart` 加「runsFor / busyForOther」4 条 —— 空闲两个都否、A 跑时 A 是 `runsFor`/B 是 `busyForOther`、`running=false` 残留旧 id 不算在跑、无归属时保守判否。全量 **1321 通过 / 1 skip**；`flutter analyze lib test` 0 error / 0 warning。

---

## 2.101 v1.26.27：章节插图 / 漫画图片补「是不是真图」校验

- **问题**：v1.26.25 修的是封面被 HTML 污染的坑，但同一类入口还有两个没堵 —— 章节正文插图（`AppState.writeChapterImages` / `_storeImageLines`）与漫画图（`AppState.writeCachedImages`）。它们拿到网络字节直接写盘，**从不校验是不是图片**。图床挂掉或触发风控时，大量站点回 **HTTP 200 + HTML**：404 页、Cloudflare 质询页、「图片已删除」提示、登录跳转页……全都被按 `.png`/序号存下来。`readChapterImages` 只按后缀（`.png/.jpg/.webp/.gif`）挑文件，于是阅读页把这坨 HTML 当插图渲染成**破图**；更糟的是每次重下都命中盘上那份垃圾（`hasCached` 认「已下载」），**重启也不自愈**。
- **改法**（复用 `cover_store.dart` 的 `looksLikeImage` 魔数判断，三层设防）：
  1. **写入前过滤**：`writeChapterImages` / `writeCachedImages` 只收 `looksLikeImage` 认得的真图；全是垃圾则不建目录、返回失败（留给下次重试，别留空壳让人误以为已下载）。
  2. **读取时自愈**：`readChapterImages` / `readCachedImages` 读到不像图的老脏文件**当场删掉并跳过**。只读文件头 16 字节判魔数（`File.open` + `read(16)`），大图不整份读进内存。
  3. **上游两道也补**：文库 `WenkuRepository._fetchImage` 原来只判「≥100 字节」，挡不住几百字节的 CF 质询页 —— 补 `looksLikeImage`；漫画 `comic_page._loadImage` 取回后同判（否则这张「图」解码失败画破图还占一格缓存）。
- **正文图过滤后紧密重新编号**：阅读页按下标取图（`reader_page._figureFile` 用 `files[idx]`），文件名留洞会越界/错位。而正常链路里上游（文库 `_attachImages`、刺猬猫图片章）已经在**取图阶段**把废图剔掉，交给 `writeChapterImages` 的本就是「全是真图」的密集列表 —— 压缩等于原样，只是兜住 `importLocalFile` 等边角路径。
- 测试：`test/mixed_image_chapter_test.dart` 加「图片字节校验」4 条（全 HTML → 写失败且磁盘一张不留 / 混排章夹一张 HTML → 真图照存、编号密集 / 老脏文件读取自愈删除 / 漫画过滤非图片字节），并把既有假字节（`List<int>.filled`）改成带 PNG 魔数；`test/image_cache_stat_test.dart` 同步。全量 **1317 通过 / 1 skip**；`flutter analyze lib test` 0 error / 0 warning。
- **另（同一版）修「全源扫描任务卡串到无关对话」（用户点名）**：`WebNovelService` 是全局单例，扫描状态（`_bgKeyword` / `scanHits` …）没有归属，而 `_NovelScanTile` 在**每个**对话页都渲染 —— 一个对话里跑完的扫描，切到别的书、别的项目对话，那条「全源扫描已结束」的卡还挂着。改法：给扫描记一个发起会话 `_bgSessionId`，沿 `search(..., sessionId:)` → `AssistantAgent.sessionId` → `ToolArgs.sessionId` 全链路带上；进度卡用 `scanBelongsTo(当前会话)` 过滤，只在该会话显示；`novel_scan_status` 工具也只在「本会话发起的扫描」时才汇报（否则回「这个对话里没有后台扫描任务」）。无归属的老状态谨慎判否。测试 `test/novel_scan_scope_test.dart` 3 条。

---

## 2.100 v1.26.26：AI 历史会话面板补「删除」

- **问题（用户点名）**：AI 对话页右上角「历史会话」面板，只有「选一条 / 新对话 / 导入 / 导出」四个动作，**没有删掉一条会话的入口**。会话越攒越多、永远删不掉。`SessionStore.deleteSession()` 其实早就实现（连摘要一起删、落盘文件也删），只是没有任何 UI 调用它；设置页的说明文字还写着「可在对话页右上角『历史』里删」，与实际不符。
- **改法**：`_HistorySheet` 由无状态改为 `StatefulWidget`，两条删除路径，都先弹确认再删：
  1. **每行末尾删除键**（`IosIcons.delete_outline_rounded`），点击 → `_askDelete` 单确认对话框（红色「删除」）→ `deleteSession`。
  2. **左滑删除**（`Dismissible`，`endToStart`，红底白图标），`confirmDismiss` 里走同一个 `_askDelete`，取消则弹回。
  两条路径共用 `_askDelete`，行为一致。
- **两个边界**：
  - 删的是**当前会话**时，面板不 pop、留在原地继续操作（用户可以接着看别的、接着删）。关面板后 `_openHistory` 检查 `_store.current == null`，是就 `_newChat()` 补一条 —— 否则整页只剩空输入框，下一条消息无处落。
  - 列表改用 `_store.sessions` **实时取值**，不再用 `widget.sessions`（那是打开面板那一刻的快照）。用快照会在删掉一行后留下「删不掉的幽灵行」。
- 测试：`test/assistant_session_isolation_test.dart` 加「deleteSession 的当前指针」3 条 —— 删当前会话后 `current` 变 null 且不连坐别的、删非当前会话 `current` 不动、把会话全删光不抛且能再补一条。全量 **1310 通过 / 1 skip**；`flutter analyze lib test` 0 error / 0 warning。

---

## 2.99 v1.26.25：转出 AI 助手，修封面坏字节 + 探索页随机化

- **封面坏字节污染（真 bug，影响每本书）**：`CoverStore` 拿到网络字节直接落盘，还被 `pin` 钉死永不淘汰，但从不校验是不是真图。大量书源的封面地址实际回 404 页 / 风控页（HTTP 200 + `text/html`），于是这坨 HTML 被按 url 的 sha1 存成「封面」。`Cover.errorBuilder` 只画个占位字，UI 上看不出毛病，但那本书从此**再也取不到封面**：`load()` 走磁盘命中，把 HTML 又原样交回来，重启、换网、换设备都一样 —— 一张坏字节 = 一本书永久没封面。
  修法：新增 `looksLikeImage()`（JPEG / PNG / GIF / WebP / BMP / AVIF 魔数）挡在三条入口 —— 网络取回（不像图直接丢，不进内存不落盘）、磁盘命中（读到脏文件当场删，返回 null 让上层重抓）、写盘（二层兜底）。旧版本已存的脏文件读取时自愈。`CoverStore.netFetch` 提成可注入入口，供测试与「AI 抓书落本地封面」复用。
- **AI 抓的书和手动下载的书不是一回事（用户点名）**：`WebNovelService.downloadBook` 以前把整本拼成 TXT 走 `importLocalFile`，落成 `sourceUrl='local'` 的纯本地书。后果：① 进不了详情页（详情页 `sourceByUrl(book.sourceUrl)` 拉目录，`local` 查不到源就报「书源已被删除」）；② 抓的时候明明拿到了封面地址，却全丢了 —— 书架上一张图没有。
  改成「按书源书入库」，和详情页「加入书架」同一条路：Book 带真实 `sourceUrl / bookUrl / coverUrl`，章节表用源站目录；正文逐章写进**章节缓存**（阅读器缓存优先，离线照读）；封面字节校验后落 `files/local/covers/<book.id 短哈希>.img`（`file://` 优先级最高，不被源站换 CDN 弄丢）。重下一次同一本时用 `touch` 补最新章节表，不会因 `addToShelf` 早退留下空目录。
- **探索页（原「推荐」）随机化（用户点名）**：顶栏大字改「探索」。小说不再钉死番茄新书榜 —— 新建 `lib/recommend/explore_loader.dart`，从所有可用书源里随机挑 7 家、用随机关键词搜，**只留带封面的**（没有封面直接丢，不摆占位图）；漫画不再固定腾讯/快看/包子几个种子 —— 全部图源洗牌各搜一个词，腾讯榜单只作兜底，同样只留带封面的。
- **AI 聊天顶栏**：删掉和右侧功能键挤在一行的「AI 助手」大字（连同「实验性」徽标），只留功能键 —— 那个字和图标重叠了。写作专家是否启用改由该键的高亮表达。
- **设置页**：顶栏大字「我的」→「设置」。
- 测试：新增 `test/explore_loader_test.dart`（5 条：只留带封面 / 番茄七猫不参与 / 去重 / 空源不抛 / 漫画多源取图）；`test/cover_store_test.dart` 加「坏字节不污染缓存」4 条（含旧文件自愈）。全量 **1307 通过 / 1 skip**；`flutter analyze lib test` 0 error / 0 warning。

---

## 2.98 v1.26.24：补三处「静默收场」

- **摘要没有界面反馈**：压缩走一次完整请求，2–5 秒里屏幕上什么都不动。用户会以为卡死、反复点发送（点一次就多花一次钱）。新增 `AgentEventType.compacting` + `AgentRunner.compacting`，气泡行显示「正在整理上下文…」；条件也放宽了 —— 摘要期间哪怕已有上一轮正文，也要显示，因为那几秒模型确实一句话都没在吐。
- **轮次上限静默收场**：`_maxRounds = 6` 用满后直接 `done`，界面上「正在思考」凭空消失。现在给一条错误事件说明「连续调了 6 次工具没收敛，说『继续』我就接着做」——比假装成功好。
- **会话被删还继续烧 token**：`appendToBranch` 返回 void，`agent` 无法知道写没写进去。改成返回 `ChatMessage?`：null 表示目标会话已不存在（或位置非法且连兜底 append 也失败）。`agent` 收到 null 立刻收工；`steer` 收到 null 不写 `_pendingSteers` —— 否则收尾逻辑会以为「有话没被答」，再起一轮去答一句不存在于任何会话的提问。
- 测试：`assistant_session_isolation_test` 10（+2：活会话返回原消息、删后返回 null 且不串到当前会话）。全量 **1298 通过 / 1 skip**。

## 2.97 v1.26.23：再扫一轮 bug（六个）

- **GBK 附件全是乱码**：`_decodeText` 只 `utf8.decode(allowMalformed: true)` —— 不报错，只把每个 GBK 汉字换成 `\uFFFD`。国内书站导出的 TXT 大多是 GBK，于是「导入一本书让 AI 读」直接废掉，而 UI 上看不出任何异常。改成三级：UTF-8 严解（无替换字符才收）→ `fast_gbk` → 宽松 UTF-8。
- **同名工具结果错配**：`AgentRunner` 原来 `indexWhere(t.name == call.name && t.result == null)`。模型完全可能一轮里调两次 `read_book_text`（读第 1 章、第 2 章）——第二个结果盖到第一个上，第一个永远停在「执行中」，用户看到的进度条在骗人。先按 `callId` 找，找不到再退回名字。
- **steer 分支漏清附件**：运行中继续发（`runner.busy`）只 `_input.clear()`，`_attachment` 留着。下一条消息会把同一份文件再拼一遍，模型收到两份一样的正文。
- **书名空 key 静默命中第一本**：`_resolveBook` 用 `_norm()` 去标点，用户给个「《》」就变成空串，而 `''.contains` 不成立但 `name.contains('')` 恒真 —— 返回书架第一本，模型拿**别的书的正文**去答。补 `key.isEmpty` 判否。
- **多词搜索的「共 N 处」虚高**：`find_in_book` 只用 `terms.first` 计数，搜「萧炎 药老」会把只含萧炎的章节也算进去。取各词出现次数的最小值（AND 语义下唯一自洽的口径）。
- **摘要与条数窗口互相打架**：`covered > 0` 之后仍按 `contextMessages` 砍尾巴，刚压进去的内容又被切掉；摘要失败时则完全没有兜底。改为「有游标不按条砍」+ `fitBudget` 硬预算（保留最近 8 条、切完挪过孤儿 tool、压到 8 条仍超就认了，因为更狠的切法只会让回答更离谱）。
- 测试：`context_compact_test` 21、`attachment_test` 11。全量 **1296 通过 / 1 skip**。

## 2.96 v1.26.22：修 v1.26.21 的六个 bug

- **只改名会把正文抹掉**：`update()` 里 `content ?? ''` 拼出的空串直接落盘。一个只带 `rename` 的调用等于把整章清空 —— 而且「已更新」还回得很正常。改成 content 为 null 时读回原文。
- **原子写**：`writeAsBytes` 覆盖原文件，写到一半被杀就留下截断的稿子（比没改更糟）。改「同目录 `.tmp` → `rename`」，读盘时清残留 `.tmp`。
- **同名没有真的加序号**：注释说加了，代码没加（路径带 id 前缀，写不冲突，所以一直没暴露）。后果是列表里两个「第1章.md」、`match` 直接歧义。现在补上 `(2)`/`(3)`，改名撞名也补。
- **指纹不能落盘**：`Object.hash` 的字符串 hash 由进程随机种子决定，冷启动必然变 → 摘要每次都被判「历史变了」重压。改自写 FNV-1a，测试钉死常量。
- **摘要并发读盘会互相覆盖**：`_loaded = true` 在 await 之前，第二个调用拿到空表，`_persist()` 把别的会话摘要写没。改 Future 闸门。`ArtifactStore.load` 同样问题（两个页面同帧打开会把文件列两遍）。
- **窗口切出孤儿 tool**：`contextMessages` 硬切可能落在「assistant(tool_calls) → tool 结果」中间，请求第一条是孤儿 tool → 400。新增 `dropOrphanTools`。
- **停止后漏一帧**：`_sub.cancel()` 之后不再有 `onDone`，`_launch` 卡在 `await done.future`。`_done` 提成字段，stop 时 complete。
- 测试：`artifact_update_test` 14、`context_compact_test` 21。全量 **1292 通过 / 1 skip**。

## 2.95 v1.26.21：自动上下文压缩 / 产物原地改 / 预热认插电

- `ContextCompactor` + `ContextSummaryStore`（`lib/assistant/core/context_compactor.dart`）：估算历史超 24k token 就把最早一段压成四段式摘要（用户目标 / 已定事实 / 已完成 / 待办），只带「摘要 + 游标之后的原文」。**为什么不能只截断**：`clipHistory` 砍掉的往往是「用户第 3 轮说过的设定」——细节丢了模型还能再查一次工具，设定丢了它就开始跑偏，而且不会报错。
  - 摘要塞进 system 消息的尾巴。DeepSeek 要求 system 必须在最前，单独造一条 system 夹在历史中间会 400。
  - 滚动更新：每次把「旧摘要 + 新一段」一起喂给模型，游标前进，存 `assistant/summaries.json`，下次启动不用重新付摘要的钱。
  - 游标带**指纹**（被覆盖的最后一条消息的 hash）：分支切换 / 重新生成会把历史改短，指纹对不上就作废重来，绝不让旧摘要骑在新历史上。
  - 切点三道边界，缺一条就 400：不能把 `tool` 结果和它的 `assistant(tool_calls)` 拆到两边、chunk 不能以带 `tool_calls` 的 assistant 结尾、一次最多读 18000 字。摘要失败返回 null，这一轮直接放弃压缩（退回截断），压缩不值得挡住用户的问题。一轮最多压两段。
- `update_artifact` / `list_artifacts`：`ArtifactStore.match` 三级匹配（id → 完整名 → 片段，命中多个返回全部由工具报歧义）；`update` 保 id、支持 `append`、改名时删旧文件、单文件 8MB 上限（`ArtifactTooLarge`，拒写不动原文）。
- `IndexWarmer` 认插电：`Native.batteryState()` → 原生 `ACTION_BATTERY_CHANGED` 粘性广播（`registerReceiver(null, …)`，不用注册监听也就不会泄漏）。插电时 `allowedAt` 放开时间窗，拔电回落深夜窗口。同时修了 v1.26.19 的漏洞：窗口外 `_arm()` 直接返回，之后没人叫醒它 —— 现在 `_scheduleWake` 每 5 分钟（或下一个窗口开始）回来重判一次。
- 测试：`context_compact_test` 15、`artifact_update_test` 10、`index_warmer_test` +4。全量 **1285 通过 / 1 skip**。

## 2.94 v1.26.20：停止键真的停 / 半截内容不丢 / 历史压缩

- `LlmFcClient.abort()`：`HttpClient.close(force: true)` 直接掐断在飞的流，抛 `LlmAborted`。以前「停止」只置一个标志 —— 不再执行工具、不再续轮，但 HTTP 流照样吐字：token 白烧、流量白走，用户按了停止还得等十几秒才真的安静。`LlmAborted` 与普通异常分开，是因为两者该做的事相反：一个要把错误告诉用户，一个要把已经吐出来的半截正文留住。
- `AssistantAgent.abort()` + `_runImpl` 的 `on LlmAborted` 分支：把已生成的正文 / 思维链落盘成一条 assistant（`partialReply`）。空内容返回 null（绝不写空消息 —— 下一轮发过去模型会以为自己说了句没说出口的话）；不带 toolCalls（停止就是工具一个都不跑，带 tool_calls 却不给对应 tool 结果，网关直接 400）。
- `AgentRunner.stop()`：先 abort，实时文本延迟 400ms 再清 —— 立刻清会让用户先看到内容消失、过一会儿又从历史里冒出来一次闪动。
- `AssistantAgent.clipHistory`：发请求前把**更早的**长文本压短。最近 8 条原样（那通常是「这一问 + 刚拿到的工具结果」），更早的 tool 结果留 900 字、助手正文留 1600 字，尾巴上写明「要看细节就再调一次工具，不要凭这半截猜」。不改原消息（`withContent` 复制），`toolCalls` / `toolCallId` 必须带过去。量级说明：一轮 `read_book_text` 就是 12000 字，中文约 1 字 1 token，读到第 4 章就顶穿 64k 上下文。
- 测试：`llm_abort_test` 4 条（真起 `HttpServer` 挂住不结束，验证中断、前半段已收到、正常流不受影响、abort 幂等）、`history_clip_test` 12 条。全量 **1256 通过 / 1 skip**。
- APK 31,326,166 B / sha256 `950931a1f14ec05823eb2419852b70e6976f034db5995be16cd797678ae145a2` / `libapp.so` 14,418,824 B / sha256 `52a9b784e315b896c22556d1068153efbd57084e33d8c3e8d1a8430fd783aed8` / badging `1.26.20 / 190` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 不变。

## 2.93 v1.26.19：夜间索引预热 / 书内搜索 / 产物分享

- `IndexWarmer`（`lib/assistant/search/index_warmer.dart`）：三个条件同时满足才跑 —— 23:00–07:00、App 在前台、连续 90 秒没有触摸事件（`GestureBinding.pointerRouter` 全局监听，不侵入任何页面）。跑起来按最近搜索顺序补 `backlogKeywords`，每个关键词 4 分钟预算，每处理一个源问一次 `stop()`，退后台 / 天亮 / 关开关当场收工。
  - 开关存 `assistant/index_warm.json`，**不进 `ReaderSettings`**：那份设置是全字段手写构造，加一个字段要同步四处拷贝，漏一处就把用户的字号/语音/外观重置回默认值。
  - 设置页 AI 助手 → 「夜间索引预热」：开关 + 还剩几个关键词 + 「现在补一轮」（`runNow` 跳过窗口与空闲判定）。
- `WebNovelService._runBackground` 抽成 `_scanRest(kw, limit, {visible, budget, stop})`：`visible: false` 时不动 `_bg*` 界面状态 —— 否则用户正搜 A 书时夜间预热去补 B 书，进度条会被顶掉。配套 `warmKeyword` / `backlogKeywords` / `worthWarming`（静态纯函数：扫过一部分、没扫满、14 天内）。
- `find_in_book`（只读）：按关键词在书里搜位置，返回命中章节 + 前后 40 字片段。本地书扫全部章节；在线书**只扫已下载章节**（不联网 —— 几千个请求会打爆源站）。6 秒预算 / 默认 600 章 / 最多 30 处；多词空格分隔 = 同时包含。
- 系统提示词 3.05：跨章查找先 `find_in_book` 定位再 `read_book_text` 精读，禁止从第 1 章硬读；在线书搜不全要如实说「只下载了 N 章」。
- AI 产物预览加「复制全文 / 分享文件」（`Native.shareFile`，按扩展名给 mime）——产物是真文件，分享是用户把 AI 写的东西带走的唯一出口。
- 测试：`index_warmer_test` +9、`book_read_search_test` +13；全量 **1240 通过 / 1 skip**。
- APK 31,326,170 B / sha256 `4a7783a8dee897ac952543ec7db1fc1584b7235473083b6418a9f59fed0345ba` / `libapp.so` 14,418,824 B / sha256 `c013930d7c0b09291226e1cea61dd37986e4dc95c6bbfa9c84c21370d51c8ef2` / badging `1.26.19 / 189` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 不变。

## 2.92 v1.26.18：AI 产物 / 附件导入 / 只读读书

- 麦位换「圆圈加号」：`AttachmentReader` 支持 TXT/MD/CSV/JSON/HTML/EPUB/DOCX，PDF 明确拒收（子集字体抽出来是乱码）；附件正文拼成 `【附件：name】` 跟用户这句话一起发，超长截 30k 字。用户气泡超 240 字折叠。
- `ArtifactStore` + `create_artifact`：模型把成品落成 .md/.txt/.csv，`ArtifactsPage` 可按「全部 / 文件 / 写作章节」过滤、预览、删除；标题旁标「实验性」。
- `read_book_text` 只读：本地书 `app.readLocalChapter`、远端 `readCached → sources.loadContent`，支持 `offset` 续读；**无写入工具**，提示词里写死「书只能看不能改」。

## 2.91 v1.26.17：断点续传 / 跨源补章 / 书名降级 / 书源健康度

- 每章落盘 `c_0007.txt`，重进接着补；入库后清工作目录。
- 缺章 → 同名书跨源按「章号优先、标题主干兜底」补（`NovelQuery`）。
- 书名降级 `variants()`：去书名号 / 副标题 / 电商尾缀 / 标点。
- `source_stats.json` 记 ok/fail/耗时，`scoreFrom` -40~+36，排序用「权重 ×100 + 健康分」。

## 2.90 v1.26.16：任务脱离页面 + 停止键 + 中途引导

- `AgentRunner` 单例接管 run/写会话/实时态；页面 dispose 只摘监听。
- 运行中发送键 = 圆形方块停止键（`AssistantAgent.cancel()`）。
- 插话写进当前轮分支；`onRoundStart(messages)` 判断是否已带给模型，没带则收尾后自动续一轮。
- 删除语音输入（按钮 / 频谱 / 录音方法）。

## 2.89 v1.26.15：推荐问句每天一组 + 工具可用即用

- `ChatSuggestions`：进页面才检查、当天只生成一次、内置免费源、失败兜底；点击只填入输入框。
- 系统提示第 9 条：工具在手就用，不拿版权 / 付费墙劝退。

## 2.88 v1.26.14：撤掉「封面离屏不加载」（v1.26.13 的做法被否）

- **用户口径**：「不要在其他书远离屏幕了就关掉他封面的加载，一直在内存中，随地预防用户上下滑动造成的反复加载封面而卡顿；直到用户去其他功能了再恢复原逻辑」。
- **为什么撤**：离屏停掉取图，滑回来就要重走「读盘/联网 → 解码」。更糟的是内存字节被淘汰后会产生**新的 `Uint8List` 实例**，`Image.memory`(MemoryImage) 的 imageCache key 按对象身份算，key 一变就命中不到已解码的图 —— 这正是用户说的「反复加载封面而卡顿」。他要的是「一直留着」，掐加载恰好相反。
- **改动**：`CoverFlowGate` 删除 `setVisibleRange` / `inWindow` / `windowRev`，`_pump()` 不再按位置过滤；`Cover` 删掉 `windowRev` 监听与 `_onWindow`，`_kick()` 不再判窗口；书架页删掉 `_updateCoverWindow()` 与「滚动中/停稳/首帧/dispose」四处调用。**保留**滚动期 `setScrolling(true)` 暂停取图（停稳 80ms 续上）、`maxActive = 1`、按 `order` 排队。
- **内存更护书架**：`CoverStore._remember` 淘汰时先找未 `pin` 的（搜索 / 推荐扫过的临时封面），书架封面最后才动；全被钉住时仍按最旧淘汰 —— 40MB 是硬上限，不无限涨。
- **Z-Library 登录窗叠字**：`showIosSheet` / `showSheet` 新增 `tint` 入口，该弹窗用 `AppColors.surface.withValues(alpha: 0.985)`。设置页背后是密集标题与参数，玻璃默认只挡 ~64%，模糊后的字影仍会透上来，观感就是「两段内容重合」。模糊层一行未删，只把 tint 调实。镜像仍是一排内置 chip（12 个）+「自动」+「自定义」后才出输入框。
- **测试**：`cover_flow_gate_test` 用 3 条新用例替换 6 条窗口用例（离屏照样出图 / 混排仍按位置先后 / 离屏卡住也不堵死）。全量 **1176 通过 / 1 skip**，`flutter analyze lib test` 0 error / 0 warning。
- APK 31,260,634 B；sha256 `e2cca6ec659b6b336691107c29827ea87b75628c7b273acd82ec259c433abfa1`；`libapp.so` 14,353,288 B / sha256 `57b20f7d1795aacaf58d2bb02beeeaec3074d7d0477336102e97230a0dd19f39`；badging `1.26.14 / 184`；签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.14.apk`。

---

## 2.87 v1.26.13：书架封面按可视窗口加载（**已被 v1.26.14 撤销**）

- **触发**：「在书架的时候，其他书远离屏幕了就关掉他封面的加载……预防上下滑动造成的反复加载封面而卡顿，直到去其他功能了再恢复原逻辑」。
- **真因不是没缓存**。`CoverStore` 早就是内存 LRU（40MB 字节）+ 磁盘 + `pin` 钉住书架封面。真正在浪费的是 `Sliver` 的 `cacheExtent`（默认 250dp）：**滚出一两屏的格子还活着，停稳后照样 peek / 读盘 / 联网 / 排队解码**。几百本来回滑几次 = 几千次「取字节 → 解码 → 塞 imageCache → 被挤掉」，绝大多数用户根本看不见。
- **可视窗口**：`CoverFlowGate.setVisibleRange(from,to)` + `windowRev`。`_pump()` 只放行窗口内的票；窗口外的票留在队列（不 `abandon`，滑回来立刻接着出图，不重发请求）。`Cover._kick()` 在窗口外直接 return，不 peek、不读盘、不联网。`order < 0` 的置顶续读卡永远算可见。
- **窗口估算**：`scroll.pixels / 行高`，上下各留 3 行余量。刻意的取舍 —— 算歪最多多加载十几张，漏掉正在看的那一行是满屏灰。滚动中每帧算（判等，静默）、停稳 80ms 再算、首帧 postFrame 算；`dispose` 恢复 `-1,-1`。
- **不 evict 已解好的位图**：滚回来重新解码反而更卡；交给 `imageCache` 自己 LRU，这里只掐「还没加载的」。

### 四、验证与产物

- `flutter analyze lib` 0 error / 0 warning；全量 **1179 通过 / 1 skip / 0 fail**（`cover_flow_gate_test` +6）。
- APK 31,260,634 B；sha256 `23a4a767998b4feed278439015eedad4f348bb300af998551950c37d072157fe`；`libapp.so` 14,353,288 B / sha256 `8f5b749ea5007d0f830959c2e1ee7c341c54de4598f24dddb038d197ec481f70`；badging `1.26.13 / 183`；签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.13.apk`。
- **待真机验收**：快速上下滑的手感、低内存机型上的实际收益、平板 6 列时行高估算准不准。

---

## 2.86 v1.26.12：全源搜索两段式 + 思维链 + 回答元信息 + Z-Library 镜像选择

- **触发**：「两段式（推荐）」「加类似 workbuddy 的思维链，可展开可收起」「回答下面加信息：模型 + 时间」「Z-Library 登录弹窗和后面文字重合，别让用户填镜像，内置很多个让他选」。
- **两段式**：2460 源 / 6 并发 / 20 秒，旧实现到点 `sub.cancel()` 全掐，后排源永远轮不到 —— 这才是「冷门书搜不到」的真因（不是权限）。第一段跑权重前 60 个源、20 秒必返回；第二段后台 10 并发扫剩余（上限 10 分钟），命中即 notify（节流 2s / 30 源）。
- **索引** `<files>/assistant/novel_index.json`：`{at, scanned[], hits[]}`。`scanned` 支撑断点续扫，`hits` 让常见书下次秒出；只留最近 30 个关键词（每个装着几千个源地址）。新增 `novel_scan_status` 工具 + 进度条，`SourceRepo.search` 加 `skipUrls`。
- **思维链**：认 `reasoning_content` / `reasoning` / `thinking` 三种字段，走独立事件与缓冲区。**只进 `toStorageJson`，不进 `toJson`** —— 回填给模型多数网关 400。默认展开、正文开始时自动收起、用户点过就不再折叠。
- **元信息**：`ChatMessage` 加 `at` / `model`，时间取消息自身（会话 `updatedAt` 会被工具消息不断刷新）。`模型名 · 11月26日 22:35 · 12.4 秒 · 1.2k tokens`，无 token 回报就跳过。
- **Z-Library 登录**：裸 `showModalBottomSheet(transparent)` 导致弹窗内容浮在设置页文字上（两层字重叠）。改标准 `showSheet`（玻璃背板 + 遮罩 + 抓手）+ 表单可滚动。域名从必填输入改成 12 个内置镜像 chip +「自动」+「自定义」。

### 四、验证与产物

- 全量 **1173 通过 / 1 skip / 0 fail**（`llm_reasoning_test` 5 + `novel_index_test` 4）。
- APK 31,260,634 B；sha256 `918ebf5a1d3cfcde5afc1581573c9d2b81a3220dd03c527800bdce2e604b92c8`；`libapp.so` 14,353,288 B / sha256 `e4627a8cbd2001e9f9a4a1aa1497f338ba53a72817b015663ad0055546dfacd0`；badging `1.26.12 / 182`。
- **待真机验收**：后台扫描在息屏 / 切后台会被系统挂起（isolate 限制），2460 源跑满 10 分钟的耗电与流量。

---

## 2.85 v1.26.11：AI 能搜/下中文网络小说（全本）+ 导出 EPUB + 模型列表 + 消息菜单 + 应用内浏览器

- **触发**：用户报「2460 个书源用不上」「搜单字不搜书名」「要像爬虫一样爬一整本」「加个格式转换器」「点网址要能进」「回答下面标时间和 token」。
- **先验证再动手**：实网确认 `xiaoxiaoshuo8.com` 整本可取（5.94 MB / 324 万字 / 780 章 / GBK），`sfacg` 仅免费章（92/688）。路线确认后才改代码 —— 不然做完才发现源站拿不到，白干。
- **新增「第三种书」**（`web_novel_service.dart`）：`search_novels` 打本机全部书源，`fetch_novel` 逐章并发抓取 → 拼 TXT → `importLocalFile` 入库。AI 以前只认识文献源与 Z-Library/Anna's，中文网文一本都搜不到。
- **三个静默错误**：① `pending` 拿 `landed` 减 → 冷门书谎报「还有几百源没跑完」；② sfacg 的 `1~前世今生` 不被导入正则识别 → 整本变「第 N 部分」；③ `isLocal` 只认 `'local'`，EPUB 走 `'lit'` → 阅读器报「书源已被删除」（**这是 EPUB 打不开的真因**）。
- **格式转换**（`book_convert.dart`）：手写 EPUB3（mimetype 首位且 STORE / container / opf / nav / 分章 XHTML），外部 `zipfile` 复核通过。不引第三方 epub 库，也不支持 MOBI/AZW3/PDF。
- **模型列表**：`GET {base}/models`，三种响应形状兼容；空列表 = 未实现，不算错误。
- **耗时/token**：只进 `toStorageJson`，不进请求体；`usage` 在 `choices` 为空的那个 chunk 里，取值顺序错了就永远拿不到。不回报就不显示，不估算。
- **交互**：长按提问出悬浮菜单（复制/修改/追问）；搜索结果的网址点进去是应用内浏览器（只放行 http(s)，不复用 `GoWebChannel` —— 那是抓取用的常驻单例，混用会串 Cookie 与 JS 通道）。

### 四、验证与产物

- `flutter analyze lib` 0 error / 0 warning；全量 **1164 通过 / 1 skip / 0 fail**（新增 `web_novel_test` 8 + `book_convert_test` 12 + `model_list_test` 11）。
- APK 31,195,094 B；sha256 `58f8b98ec7b8e180f4573a7e88492de8bb2de28f605d7556624e8e23a800ddc2`；`libapp.so` 14,287,752 B / sha256 `79c2ae242586606fb6c94eef63e38efe3c8ff2b853a0cbdc0ced3c20021affd8`；badging `1.26.11 / 181` / 仅 `arm64-v8a` / targetSdk 36；签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.11.apk`。
- **待真机验收**：全本抓取耗时（几百章）、应用内浏览器、长按菜单位置、导出的 EPUB 在第三方阅读器里的表现。

---

## 2.84 v1.26.10：文献链路五处静默错误 + 「有 OA 只给落地页」闭环

- **触发**：用户口径「继续优化」。不做泛重构，只修「自己刚引入的、错了也不报错只是结果变错」的缺陷。
- **① DOI 落盘指纹系统性碰撞**（`lib/lit/lit_fingerprint.dart`，新）：旧算法把 id 去标点截 12 位 → `10.1038/nature12373` 与 `…374` 都是 `101038nature`，`10.1016/j.cell.2020.01.001` 与 `…002` 都是 `101016jcell2`，后下的**静默覆盖**先下的（用户看到「下载成功」，打开的却是另一篇论文）。现改为 sha1 前 12 位；**Libgen / Anna 的 32 位 md5 仍取前 12 位**（换算法等于让已下载文件全部变「没下过」）。`book_search_service._fp` 与 `LitRepo._pathFor` 必须同算法，已统一。
- **② Anna's 下载链接一条都提取不到**：真实路径 `/slow_download/<md5>/<n>` 里**没有** `/download/` 子串，旧正则全落空 → 下载 100% 失败。改打分制：真端点 100 分 / `/fd/` 80 分 / 裸后缀 40 分，页面「相关推荐」的 `.pdf` 压不过真端点。
- **③ 无 DOI 时永久显示「⏳ 还在等：Unpaywall」**：它是查询器不是检索器，没 DOI 根本不发请求，界面却拿 `allSources` 当 pending。新增 `LitRepo.sourcesFor()` 收敛判据，界面只问它要。
- **④ 空态文案说「直接走 Sci-Hub」**：v1.26.9 早就改成 Unpaywall 优先，文案没跟上。
- **⑤ 「有 OA 无直链」被报成「没有开放获取版本」**：PMC / 机构库是常态（有全文、要进页面再点一次）。`probeLanding` 返回 `directUrl: null` + 落地页；`LitNetException.landingUrl` 独立字段（**链接给按钮不给文案**，文案会改写）；详情页横幅出「打开原文页」、底部主键改说「打开原文页」并禁用下载/分享/加书架。
- **判定必须按 source**：`directUrl == null` 在 Unpaywall 是「只有页面」，在 Libgen 是「还没换票据」，两个 null 含义相反。界面自己按 null 判会把 Libgen 正常条目锁死。判定收在 `UnpaywallSource.isLandingOnly`，`test/lit_landing_test.dart` 有 Libgen 反例。
- **原生新增 `openUrl`**：只收 http(s)（其它 scheme 原生侧拒，防 `intent://` 借道），无浏览器时退化为「地址已复制」。没为这件事再拉插件。

### 四、验证与产物

- `flutter analyze lib` 0 error / 0 warning；全量 **1127 通过 / 1 skip / 0 fail**（新增 `lit_fingerprint_test` 14 + `lit_landing_test` 7）。
- APK 31,129,562 B；sha256 `8bbec833edfca1728fbf9787fe940cd521ca2270a23e13a1ac65209a9cac22df`；`libapp.so` 14,222,216 B / sha256 `4028ca93c085d63127c7507694f58db58b0f7a3b39915acdc962363e304fe718`；badging `1.26.10 / 180` / 仅 `arm64-v8a` / targetSdk 36；签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.10.apk`。
- **未验证**：`pmc.ncbi.nlm.nih.gov` 本环境 000，「PMC 落地页能否推出 PDF 直链」这条猜想没落地；`landingUrl` 只当展示入口，不假装能转直链。

---

## 2.83 v1.26.9：Unpaywall 合法 OA 源 + Anna's Archive DDoS-Guard 通道 + Z-Library 可换域名

- **触发**：用户要求「heartleo/zlib 不是要登录 zlibry 账号吗，如果用户要调用，你要做用户登录的接口」，并点名 `yashimosh/biblio-mcp` / `vernikr/biblio-mcp` / `jmrplens/libgen-mcp` 三个仓库试一下。
- **三个上游仓库的结论**：都是**本地 stdio 进程**（Node / Go），Flutter 里起不来；只能移植它们真正调用的 HTTP 接口。而它们的镜像表在境内实测全灭 —— 照搬镜像表是负收益。真正缺失且可移植的只有 **Unpaywall**。
- **Unpaywall（新源，`lib/lit/unpaywall_source.dart`）**：`GET api.unpaywall.org/v2/{doi}?email=`，免 key 免登录，2026-12 实测境内 200。`allSources` 插在 Sci-Hub **之前** —— 同一篇 DOI 先拿出版社自己的合法 OA（CC / 机构库 / PMC），没有才退灰色渠道。这是对原链路的实质纠正：以前 Crossref 命中直接跳 Sci-Hub，等于对每篇有 OA 的论文都绕了一次付费墙。**只认 `url_for_pdf`**：`url` 常是 PMC 文章页，拿去下载只得一张 HTML。`lookup()` 永不抛异常（返回 null），因为它是「下载前的加分项」，不该让整次下载失败。
- **Anna's Archive（重写 `lib/assistant/search/anna_source.dart`）**：镜像实测只剩 `annas-archive.gl` 回 302（`.org` 注册商下线 / `.se` 不再解析 / `.li` 永久删除，全 000）。`.gl` 那 302 跟进去是 **DDoS-Guard JS 挑战页**（403、`<title>DDoS-Guard</title>`、902 B + `check.ddos-guard.net/check.js`），`HttpClient` 不执行 JS 永远过不去 → 加两级通道：纯 HTTP 先试（快），判成拦截页就升级到常驻 WebView（复用 `GoWebChannel`）让真实浏览器解质询。`isBlockedPage()` **只看特征词不看长度**：空页 / 502 也短，只看长度会把「镜像挂了」误报成「被质询」。详情页下载同走该通道，否则「搜索有结果、点下载必然 403」。
- **Z-Library 登录**：登录链路 v1.26.6 已完整（`POST /eapi/user/login` → remix 凭证 → `ZlibAccount`），缺的是**域名不可换** —— 内置 5 个域名本环境实测全部 000。登录弹窗加「域名」输入框（可留空逐个试），已登录多一个「换域名」；失败文案把「账号密码错」与「域名连不上」分开说。

### 四、验证与产物

- 新增 `test/unpaywall_anna_test.dart` 21 条（DOI 提取 5 / OA 解析 11 / Anna 镜像与拦截页 5）；`allSources` 增源连带改 `lit_sources_extra_test`（6→7 源 + 钉住「Unpaywall 在 Sci-Hub 前」）与 `lit_stream_test`（顺序测试改为从 `allSources` 取键，以后再加源不用改）。
- `flutter analyze lib`：0 error / 0 warning。全量：**1106 通过 / 1 skip / 0 fail**。
- **实网冒烟**（`dart run tool/unpaywall_probe.dart`）：2/2 条 DOI 拿到真 PDF —— `10.1038/nature12373` → arXiv `%PDF-`（HTTP 206），`10.1371/journal.pmed.0020124` → PLOS `%PDF-`（HTTP 200，255,629 B）。这一步暴露了一个单测抓不到的缺陷：真实 `/v2/{doi}` 的 `z_authors` 只有 `raw_author_name`、**没有 `given`/`family`**，原来的作者拼接逻辑让详情页作者永远为空 —— 已修并补两条回归。
- APK 31,129,558 B；sha256 `fc18c1058f24835a03563cba675baa3ebe3f024a0250ad07e4f598fcb941e9e5`；`libapp.so` 14,222,216 B / sha256 `86a93c5042b0fde1df00d6b35e549fb017ffa14947470f0b0d02d59ca497312d`；badging `1.26.9 / 179` / 仅 `arm64-v8a` / targetSdk 36；签名 `ac1ccc8f…fa1f3` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.9.apk`。

---

## 3. 变更文件清单

| 文件 | 变更 |
| --- | --- |
| `lib/data/app_state.dart` | v1.26.1 新增 `LitEntrySpec` / `addLitEntriesBatch()` / `litPathSet()`，`syncLitShelf()` 与 `hasLitEntry()` 改走批量 + 索引，冷启动文献写盘 135× 提速。 |
| `test/cold_start_batch_test.dart` | v1.26.1 新增 3 条（批量只 save 1 次 / 重复跳过 / 索引口径一致），含反向验证。 |
| `test/comic_strip_decode_test.dart` / `test/dock_tablet_test.dart` / `test/ios_dock_test.dart` / `test/shelf_view_test.dart` | v1.26.1 清掉 5 条历史 analyze warning，全量 analyze 归零。 |
| `lib/data/cover_store.dart` / `lib/ui/widgets.dart` / `lib/ui/shelf_page.dart` / `lib/main.dart` | v1.26.0 封面链路重写：档位上限 640→288、冷启动 `warmFromDisk()`、`Cover` 精简为一次解码、删滚动闸门 + 双闸门 + 预热队列（合计 -672 行）；玻璃模糊不动。 |
| `lib/assistant/config/writing_presets.dart` / `lib/assistant/core/agent.dart` / `lib/assistant/ui/chat_page.dart` | v1.26.0 旧 AI 写作 10 套提示词迁入助手，做「写作专家」模式（`presetId` → system 段），同时修输入栏键盘遮挡。 |
| `lib/assistant/ui/widgets/assistant_widgets.dart` | v1.26.0 下载 / 删除确认从 Material AlertDialog 换成 `showIosDialog`，修「找到书后白屏」。 | v1.26.2 **AI 找书白屏根因修复**：`BookHitView.size` 由 `int` 改 `String`（上游 `LitHit.size` 本就是 `"1 MB"` 这类文本，旧代码 `(j['size'] as num?)` 遇字符串抛 TypeError → 整页白），`fromJson` 容错 num/String/缺失；`confirmDownload`/`confirmDestructive` 改用 `actionsBuilder` 拿 dialog context pop。
| `test/cover_startup_warm_test.dart` / `test/writing_presets_test.dart` | v1.26.0 新增 6 条（冷启动预热 2 + 单档位 1 + 写作预设 3）；删 3 个钉旧闸门 / 草稿档行为的测试文件。 |
| `lib/ui/manga/comic_picture.dart` / `lib/ui/manga/strip_layout.dart` | v1.25.1 新增图片构造统一入口（bytes/file 二选一，带 `decodeWidth`）与条漫解码宽度档位纯函数 `comicStripDecodeWidth()`；翻页模式传 null 保留原图。 |
| `lib/ui/comic_page.dart` | v1.25.1 `import comic_picture.dart`；`_fileImage`/`_netImage`/`_buildImage` 加可选 `int? decodeWidth` 并改走 `comicPicture()`；`_strip()` 每帧算一次屏宽档位传给两个调用点；`_pageImage()` 不传（保持 4× 放大清晰度）。 |
| `test/comic_strip_decode_test.dart` | v1.25.1 新增 5 条：档位纯函数 2 条 + 探针 3 条（条漫有档位不 FULL / 翻页无档位保 FULL / 本地文件带 ResizeImage），含反向验证。 |
| `lib/core/version.dart` / `pubspec.yaml` / `android/local.properties` | v1.25.1 版本三处同步：1.25.0+168 → **1.25.1+169**。 |
| `lib/core/layout.dart` | 尺寸自适应纯函数：`LayoutClass` 三档（短边 600 / 840）、v1.23.98 新增 `dockTabMinWidth = 76` 与 `dockWidthFor(available, {tabs})`（demo 的内容定宽 `tabs × 76 + 8`，默认 4 格 = 312dp），Dock 宽度不再取屏宽；`dockMaxWidth = 400`、`readingMaxWidth = 660`、`listMaxWidth = 720`、`gridColumnsFor`；v1.23.60 新增 `isTabletLandscape`（短边 ≥600 且宽 > 高），设置页双窗格改用它判定。 |
| `lib/ui/glass/glasmio_nav_bar.dart` | 本轮新增的 Glasmio 3 页签 + 搜索圆钮导航；已保留文件但不再接入，底部 Dock 回退为原版。 |
| `lib/ui/shell.dart` | Dock 为原 `GlassDock` 4 页签，保留 `_GlasmioTabStack` fade-through；v1.23.61 页签改为 demo 的「书架 / 探索 / 搜索 / 设置」，图标换 Material Icons 的 filled/outlined 双份（`book / explore / search / settings`），删掉 `IosIcons` import，内容区页面映射不变；v1.23.39 页签曾为「书架 / 推荐 / 找书 / 我的」，内容区 `ShelfPage / RecommendPage / SearchPage / SettingsPage`；内容区只留 `safeBottom`，Dock 悬浮覆盖内容；根 Scaffold 实色底。v1.23.97 Dock `Positioned` 的 `bottom` 由 `8 + safeBottom` 改为 `16 + safeBottom`——不再完全贴底。v1.23.98 宽度改内容定宽：`Positioned(left: 12, right: 12)` + `Center` + `ConstrainedBox(maxWidth: Layout.dockWidthFor(屏宽 − 24, tabs: 4))`，`bottom` 收为 `12 + safeBottom`，与 demo 的 `padding(12, 12, bottom 8) + navigationBarsPadding()` 对齐。v1.23.99 按用户「距最底边的数值要跟 demo 一样」把 `bottom` 再收到 **`8 + safeBottom`**（去掉叠的 4dp 呼吸感）。 |
| `lib/ui/ios27/components.dart` | `showIosSheet` / `_SheetDrag` / `IosGrabber`：sheet 整张接管下拉（累加上限 220、跟手 0.4、松手 60 或 18+600 关闭）；v1.23.54 确认听书面板 `draggable: false` 时这里直接 `return child`，抓手因此完全无响应。新增 `GlasmioHeaderAction`、`GlasmioCapsuleAction`、`GlasmioSearchBar`；顶部动作钮与搜索框聚焦态去玻璃改实色 surface；`IosPill` 改实色 `StadiumBorder`；`IosGlass` 增加 `circle` / `pill`；修复 `IosSegmented` 白色选中胶囊不显示；Section 标题 20dp。 v1.24.5 `IosPressable` 弹簧控制器改**按下才建**：原 `late final AnimationController.unbounded(vsync: this)` 在 State 字段初始化时就无条件建 `Ticker`（`AnimationController` 构造即 `vsync.createTicker`）并常驻 `AnimatedBuilder`；`Pressable` 全仓 122 处、书架一屏 20+ 格每格一个，滚动回收/重建白烧。改为 `AnimationController? _scale` + `_ensure()` 懒建，`_to(1.0)` 前没按过直接 return 不建，build 里 `_scale == null` 时直出 child 不挂 `AnimatedBuilder`；`dispose` 改 `_scale?.dispose()`。v1.24.1 `IosGlass` 的 `wantBlur` 判据由 `GlassQuality.background` 改为 `GlassQuality.suspended`（滚动期一并挂起；`IosGlass` 只用于 `glasmio_nav_bar.dart`，书架与 `PageChrome` 不受影响）。v1.24.6 **撤销**上述 `IosGlass` 挂起：`wantBlur` 回到 `final wantBlur = blur;`（不再随滚动 / 切后台去掉实时模糊，用户判定 v1.24.1 挂起是误判）。 | v1.26.2 **`showIosDialog` 修 pop 整页**：新增参数 `actionsBuilder(BuildContext dialogContext)`，`pageBuilder` 改用 `dialogContext` 构造按钮 —— 旧 `actions` 里 `Navigator.of(context).pop()` 用的是调用方 context，调用页在 root navigator 上时会把整页 pop 掉（另一起「点一下整页白」）。
| `lib/ui/ios27/page_chrome.dart` | 原固定 sigma + 蒙色磨砂带改为 `ProgressiveBlurBand`；模糊带下延 34dp 作为支撑区；v1.23.52 回到 `StatelessWidget`，去掉滚动进度订阅，`frostRadius = 10` / `frostSupport = 34` / `bottomInsetOf = padding.bottom + 72`。v1.23.97 Dock ×14/15 后随栏高收到 70，同版又因底部留白 8→16 回到 78（= 16 + 59.58 + 约 2dp）。v1.23.98 Dock 回 demo 的 64dp 高 + 12dp 下边距，仍为 78（= 12 + 64 + 2dp）。v1.23.99 下边距回 demo 的 8dp，收到 **74**（= 8 + 64 + 2dp）。 |
| `lib/ui/ios27/progressive_blur.dart` | v1.23.57 着色器取样 28 对/跨步2 → 14 对/跨步4（112 → 56 次/像素，覆盖半径不变）。顶部渐进模糊组件；v1.23.52 改为两趟着色器高斯 + 竖向 alpha 渐隐（`compose(outer: 纵向, inner: 横向)`），`setFloat(4, 带高 × dpr)`，缓存键带「shader 就绪」位，未就绪退回引擎高斯。v1.24.1 挂不挂 `BackdropFilter` 的判据由 `GlassQuality.background` 改为 `GlassQuality.suspended`；并在 `initState` 订阅 `GlassQuality.revision`（`_onQuality(){ if (mounted) setState(() {}); }`）、`dispose` 移除 —— **只重建自己这条带**，不让书架整条 sliver 跟着重建。v1.24.6 **撤销挂起**：挂不挂 `BackdropFilter` 的判据回到 `if (!widget.enabled || !h.isFinite || h <= 0)`（不再看 `GlassQuality.suspended`），滚动 / 切后台都保留模糊；`revision` 订阅仍保留（换肤重绘要）。 |
| `shaders/glass_drop.frag` | v1.23.66 **补上一直没赋值的 `uSize`（槽位 0,1）**——它从 v1.23.62 起恒为 0，`tap()` 的 `uv = p / max(uSize,1.0)` 等于 `p`，clamp 后恒为 `(1,1)`，所以四个版本的折射采样全落在纹理右下角一个像素上、从未真正生效；现在 Dart 侧传 `MediaQuery.size * dpr`。`DROP_PROBE` 改成红/绿分档探针，用来确认 `sd < 0` 与坐标系一致。色散强度回到 v1.23.26 的 `(c.x*c.y)/(hsz.x*hsz.y)`。v1.23.65 色散强度从「四角乘积」`(c.x*c.y)/(hsz.x*hsz.y)` 改为「边带线性」`uChromatic * band * 0.55`，虹边因此绕满整圈（原来只有四个 45° 角有），铺开方向用 SDF 梯度 `gdir`；7 通道权重不变。v1.23.57 删掉 7 通道色散与贴边彩虹环（`uChromatic` uniform 一并移除），改为单次采样，边缘不再发彩色。v1.23.53 新增：水滴折射整张 backdrop（`BackdropFilter` + `ImageFilter.shader`）。`uSize / uOrigin / uLens / uRadius / uBand / uAmount / uDepth / uChromatic`，算法与 `glass_water.frag` 同构；`uOrigin` 用屏幕物理像素。 |
| `shaders/glass_progressive_blur.frag` | v1.23.52 重写：两趟可分离高斯（28 对 / 跨步 2px）+ `fade = 1 - smoothstep(y/带高 0.42→1.0)`；uniform `uSize / uSigma(2) / uVertical(3) / uBand(4)`，**不翻 y**（Impeller 已是左上原点，`uSize` 是整块 backdrop 尺寸）。 |
| `lib/core/ios27.dart` | `Ios27Radii.shape(pill)` 返回 `StadiumBorder`，全项目胶囊化。v1.24.1 `AppleSquircleBorder._path` **路径记忆化**：新增 `_PathKey` 值类型（`rect / radius / topOnly` 的 `==` + `Object.hash`）与最多 32 条的静态 `_pathCache`，`_path(rect)` 先查表、未命中才走 `_buildPath`（原实现每帧新建 Path + 52 次三角 + 52 次 `math.pow`，`ShapeBorderClipper` 不缓存，书架一屏 20 格滚动时每帧都要重算）。 |
| `lib/core/theme.dart` | 新增 `popupMenuTheme`（白底 / 34dp 圆角 / elevation 8 / 15dp 字）。 | v1.26.3 新增 `SystemBars`（`barFor`/`stripColor`/`isDarkColor`/`forApp`/`apply`，按 `computeLuminance()<0.5` 判深浅，亮页黑栏白图标、暗页白栏黑图标）+ 全局信号 `pageTopColor`。
| `lib/assistant/**`（新增 24 个 .dart + 1 个 README） | **AI 对话助手全部代码**。`assistant.dart` 唯一 barrel；`config/`（profile / profile_store / free_sources / ui_prefs）；`core/`（llm_fc 流式+tool_calls 聚合 / agent FC 主循环 / session + session_store / quick_ask 一次性速问）；`bridge/`（reader_bridge 命令与注册表 / reader_ops 命令语义 / app_bridge 薄包装 AppState）；`tools/`（tool 抽象 + 22 阅读器 + 8 书架 + 2 搜书）；`search/`（book_search_service 聚合 + zlib/anna 适配器）；`ui/`（chat_page / settings_page / widgets/assistant_widgets / embedded/inline_ai_sheet）。详见 §2.77。 |
| `lib/ui/reader_page.dart` | v1.25.0 **只新增、不修改**：末尾加 `_ReaderOpsImpl extends ReaderHostOps`（转发类）；`initState` 加 `ReaderBridge.instance.attach(_assistantOps)`、`dispose` 首行加 `detach`；字段区加 `late final _ReaderOpsImpl _assistantOps`；`_rebuildUnderlines()` 后加 `_assistantRelayout()`（3 行，等价于排版面板 `apply()` 的清缓存+重建控制器）；段落长按菜单加「AI」项（`_openParaAi`）、底栏加「AI」项（`_openChapterAi`）；`_paraMenuW` 292→320（5 项）。**`_load`/`_go`/`_turn`/`_gotoPage`/`_openToc`/`_addBookmark`/`_persistNow` 一行未改。** | v1.26.3 顶部条按**当前纸张底色亮度**反相（`SystemBars.isDarkColor(theme.bg)`）：删掉旧 `AnnotatedRegion` + 固定索引判 dark，改 `pageTopColor` 帧后上报 + `SystemBars.apply`（`_lastDarkPage` 去重）；`_ReaderPageState with RouteAware` 接入 `appRouteObserver`（`didPushNext` 交回全局、`didPopNext` 恢复纸张底色、`dispose` 复位），订阅放 `didChangeDependencies`。
| `lib/ui/settings_page.dart` | v1.25.0 新增 `SettingsSection('AI 对话助手')` 两行入口（`AssistantChatPage` / `AssistantSettingsPage`，后者 value 显示当前档案名）；原「AI 助手（实验性）」分组改名「AI 写作（实验性）」并保留全部三行（可回退）。 |
| `lib/main.dart` | v1.25.0 `Future.wait` 里加 3 行：`ProfileStore.instance.load(dir)` / `SessionStore.instance.load(dir)` / `AssistantPrefs.instance.load(dir)`，全部落 `files/assistant/`，删目录即彻底回退。 | v1.26.2 **启动白屏兜底 + TTS 不空**：① 新增 `_initStep(label, fn)` 逐项 try/catch，`Future.wait` 里 SourceCookies/sources/appState/coverStore/cache/imageCache/comicCache/localBooks/wenkuSession/sfApp/cwm/aiProfiles/aiSessions/aiPrefs 全部包住，`fanqie`/`manga`/`recommend` 同样 —— 任一项失败只记 `startupErrors` 不阻塞 runApp（覆盖安装后偶发白屏根因是某项抛异常中断 `main`）；② 启动期被吞错误落盘 `files/startup-errors.log`；③ `tts` 恢复在 runApp 前初始化但走 `TtsService.createSafe()` + `_initStep('ttsRestore', ...)`，**保证 `late final tts` 一定被赋值**（否则 `listen_floating` 的 `Listenable.merge([tts, ...])` 首访抛 `LateInitializationError`，本身又一处白屏）。 v1.26.3 `_applySystemBars` 改调 `SystemBars.forApp`；`MaterialApp` 加 `navigatorObservers: [appRouteObserver]`；builder 的 Stack 最上层加 `const SystemBarStrip()`。
| `lib/core/version.dart` / `pubspec.yaml` / `android/local.properties` | v1.25.0 版本三处同步：1.24.9+167 → **1.25.0+168**。 |
| `test/assistant_test.dart` | v1.25.0 新增 41 条：免费源表（数量/首选/URL 合法性/名字唯一/提示文案必须含「建议」与「API」）、工具名唯一性与 OpenAI 命名规范、schema 合法性与 required 字段存在、`toOpenAiSpec` 结构、需求点名的 29 个工具都在、删除类标 destructive、`ToolArgs` 宽容取值、**22 条阅读器命令语义**（1基↔0基/越界/末页翻页/第一章回翻/比例换算/字号行距夹取/中英翻页模式/缺参数不执行/未知命令不抛）、会话档案模型、内嵌 AI 预设。 |
| `docs/AI助手-方案与架构.md` / `docs/免费源.md` / `lib/assistant/README.md` | v1.25.0 新增三份文档：选型对比（MCP/CLI/Go/JS MCP 逐条代价）、目录树与依赖方向、4 个集成点位、「实现与文档的差异」对照表（合并的 widgets 文件 / 未做亮度 channel / 拆了 HostOps 的原因）、免费源实测数据（含受限源为什么不预置）、目录契约与可回退承诺。 |
| `lib/data/cover_store.dart` | 封面字节缓存（内存 LRU 300 张 / 40MB → 磁盘 → 网络限并发 4）。v1.24.0：新增 `pin(urls)` 钉住书架封面（磁盘 LRU 淘汰时用一次算好的 `pinnedNames` 跳过，书架封面落盘一次永不重取）＋ `hasDisk(url)`（磁盘是否已有，给 cover_warm 回源判断）＋ `diskPeek(url)`（纯磁盘直读、绝不联网，给 prefetchHeroCover 冷启动预解），`evictAll` 一并清 `_pinned`；磁盘预算 `diskMax 64MB → 160MB`（钉住的封面不计淘汰预算）。v1.24.7 **条数上限不再是硬淘汰线**：`memMax` 300 → 1000（只作诊断参考值），`_remember()` 淘汰判据由 `_mem.length > memMax || _memBytes > memMaxBytes` 改为仅 `_mem.length > 1 && _memBytes > memMaxBytes`（只认字节）。根因见 §2.74：条数硬淘汰 → 字节被挤出内存 → 重读盘换新 `Uint8List` 实例 → `MemoryImage` key 变 → imageCache 命中不了 → 重解码。 |
| `lib/ui/widgets.dart` | `PrimaryButton` / `GhostButton` 改 50/40dp 胶囊；`Cover` 新增可选 `radius`，书架与历史卡共用同一 R 角；v1.23.39 新增 `Cover.evict` / `evictAll` 清封面字节缓存；v1.23.58 新增 `CoverDecodeGate`（同时解码 ≤2 张）；v1.23.88 `peek()` 命中快路径改为必须 `tryAcquire()` 占解码名额（原来绕闸同帧解码是书架掉帧主因），`CoverDecodeGate` 新增非阻塞 `tryAcquire()` 与可监听的 `activeNotifier`；v1.23.93 `BookRow` 新增可选 `heroTag`，非空时封面包 `Hero`（只服务搜书列表→详情页，书架不传）。v1.23.95 **修「封面飞行落地闪一下」**：`didUpdateWidget` 换 url 时不再清 `_bytes`（详情页 `loadBookInfo` 会用书源规则换成另一个封面地址，清空就正好闪在 Hero 落地那一帧），新地址取不到字节也保住旧图；`_syncPeek` 加 `identical(hit, _bytes)` 判等，避免 provider 未变、`frameBuilder` 不触发导致解码名额永远还不回去；占位块改两态 —— **有 url 只画底色、无 url 才写书名首字**（原来每张封面都先闪一个单字）。v1.23.96 新增 `prefetchHeroCover` / `kBookDetailCoverWidth` / `kMangaDetailCoverWidth`：点击封面时按目标档位预解一张（`CoverStore.peek` 命中 + `precacheImage` + 解码名额），把 Hero 飞行帧里的那次解码挪到点击帧；内存无字节 / 空 url / 名额满都直接放弃。v1.23.97 **修「飞到了又闪一下」**：新增 `heroFlightCover`，让 Hero 飞行全程画**裸 `MemoryImage`**（不带 `cacheWidth`），与列表侧内存命中时共用同一个 provider ⇒ 同一份字节只占一个 `imageCache` 条目，落地那帧详情页的 288 档已经在缓存里；`_CoverState` 加 `_pendingBytes`，内存有字节但没抢到名额/正在滚动时画过渡图而非灰块；`prefetchHeroCover` 摘出解码闸门（`precacheImage` 本就不经过 `CoverDecodeGate`），名额满也照常预解。v1.23.99 **加载中不再画书名首字**：`_CoverState` 新增 `_missed`，只在整个取字节链路（内存→磁盘→网络）走完仍为空、或本地文件读不到时置位；占位块画首字条件由 `hasUrl == false` 收紧为 `!hasUrl || _missed`，成功出图后一并清掉。v1.24.0 `prefetchHeroCover` 内存没命中时回落到 `CoverStore.diskPeek`（纯磁盘、绝不联网）——冷启动第一点封面也能在点击帧预解，不再等落地现解。v1.24.1 新增可选 `cellWidth`：给了宽度就直接按该宽度算 `cacheWidth` 档位出图、**不挂 `LayoutBuilder`**（滚动期省掉每格一次布局回调，节点也能参与 layout 缓存）；`_cellWidthOrAuto` 分派，没给时行为完全不变。书架网格（`_warmCellW`）/ 列表格（44）/ 继续阅读卡（52）三个调用点全部传死值。v1.24.2 **占位块分支也用上 `cellWidth`**：v1.24.1 只让「已出图」那条路径免掉 `LayoutBuilder`，「还没字节」时仍然挂一层现量宽度 —— 而那正是滚动时最常见的那几帧（一屏二十个空占位 = 二十次布局回调，且用了它的节点不参与 layout 缓存）。现在 `cellWidth` 有效时占位块直接按该宽度排版，只有调用方没给宽度才退回 `LayoutBuilder`。v1.24.8 **修「滚动期全尺寸解码」**：`_pendingBytes` 过渡分支原为裸 `Image.memory(pending)`（无 `cacheWidth`）⇒ 按**原图原生分辨率**解码；而该分支触发条件恰是「滚动期没抢到 `CoverDecodeGate` 的 2 个名额」，等于一边滚一边每格全尺寸解码 + 往 imageCache 塞全尺寸位图。改为 `_cellWidthOrAuto((w,dpr)=>Image.memory(pending, cacheWidth: coverDecodeWidth(w,dpr), ...))`：① 解码档位与正式分支一致，不再按原图；② `coverDecodeWidth` 是纯函数、`pending` 与 `_bytes` 同一 `Uint8List` 实例，过渡帧与正式帧算出**同一个 `ResizeImage` key**，正式帧直接命中过渡帧解好的那张（同一张图由解 2 次降到 1 次）。观感零变化（只画一帧过渡）。 | v1.26.2 **封面接闸门**：`_CoverState` 订阅 `CoverFlowGate.scrolling`（停稳 `_onFlowGate` 唤醒 `_kick`）、`_kick()` 里 `!CoverFlowGate.shouldFetch` 直接 return（滚动中不取图，留到停稳）、`_load()` 落地前 `await CoverFlowGate.acquire()` 错峰（最多 2 张同帧建 codec），`frameBuilder` 首帧 / `errorBuilder` 失败都 `_releaseSlot()` 还名额；新增字段 `_slotTaken`。
| `lib/ui/shelf_page.dart` | 大标题「书架」，右上角去玻璃实色加号；`_shelfCoverRadius = 16.1` 统一书架格、文献封面与「继续阅读」52×72 封面；历史卡外层 ClipRRect 移除；v1.23.88 预取 `precacheImage` 走解码闸门、`_waitFor` 改事件驱动、删「屏幕在解码就整条让位」硬闸、每格套 `RepaintBoundary`。v1.23.99 预取流水线拆成两段：**取字节**（读盘/联网，滚动期照跑，结果进 `_warmDecode`）与**解码**（建 codec + 传纹理，仍等滚停 + 闸门）；预取范围 3 行→6 行，`_warmDecode` 与 `_warmQueue` 同样封顶 `cols × 6`、换视图时一起清。原来滚动期整条停住，「甩一下停住 → 屏幕白块 → 才开始下载解码」就是这么来的。v1.24.0 build 里 `CoverStore.instance.pin(全量书架封面)` 钉住每本书的磁盘字节不被淘汰（增量 diff）；`_open()` 跳详情页前补 `prefetchHeroCover`（此前漏了，最常走的入口反而没有）。v1.24.1 三件套治滑动：① `_onShelfScroll` 三个分支接 `GlassQuality.setScrolling`（Start/Update → true，End → false，另加 160ms 空闲定时器兜底），`dispose` 复位 —— 滚动期挂起顶部模糊带与 Dock 折射；② 新增字段 `_warmCellW`，网格格子把宽度传给 `Cover.cellWidth`，每格不再挂 `LayoutBuilder`；`_ShelfListCell` 传 44、`_ContinueCard` 传 52；③ 新增 import `glass/glass_surface.dart`。v1.24.2 四件治「回书架顿一下」：① `_arrangeCached` 缓存排序/筛选结果 —— 命中条件是「视图条件指纹相同 **且** 书单快照逐位 `identical`」（`_sameItems`；`ShelfItem` 不可变，全 identical ≡ 书单没动过），400 本约 400 次指针比较，比哈希便宜且不会撞，`arrangeShelf` 不再为每条通知重排几百本；② **修 `findChildIndexCallback` 一直失效** —— 网格分支原来把稳定 key 挂在 `_ShelfCell` 上、外面又套了一层裸 `RepaintBoundary`，delegate 读 `child.key` 拿到的是 null，回调一次都没发过（element 只能按位置复用 → 封面复用到别的书上 → 每格重取图）；现在 key 提最外层、并删掉那层手写 `RepaintBoundary`（delegate 默认 `addRepaintBoundaries: true`，本来就有一层）；列表分支同样处理；③ `_warmAhead` 从「每格一遍」降到「每行一遍」（`i % cols == 0`），一屏二十格原来做二十遍同样的循环 + Set 探测；④ `pin` 改用同一套快照判据，书单没动就整个跳过（原来每条通知都要取出几百个 `coverUrl` 过一遍）。v1.24.3 **整页渲染缓存**：`build` 的 `ListenableBuilder` builder 先比「渲染指纹」（视图条件串 + 书单逐位 `identical` + `ThemeScope.peek()` + MediaQuery size/padding/dpr/textScaler + `_checking`），命中就直接返回上一帧整棵 `PageChrome` 的**同一实例**，`updateChild` 见同一对象即整棵子树零 build —— 阅读页 260ms 一次的进度回写不再把书架整页重建成一遍。返回 `_pageCache = PageChrome(...)`；`GlassQuality.revision` 不进指纹（模糊带自身订阅）。v1.24.4 **进度条零控制器**：新增 `_FlatProgress`（两个 `ColoredBox` + `FractionallySizedBox`，StatelessWidget），替换网格格（`height: 2.5`）与续读卡（`height: 4`）两处 `LinearProgressIndicator` —— 后者每个实例都在 `initState` 无条件建 `AnimationController` + 注册 `Ticker`（确定态仅 `stop()`），一屏 20+ 格即 20+ 闲置控制器；书架比例永为确定值，用不上。`value` 内置 NaN / 越界 clamp，外观与外层 `ClipRRect` 不变。v1.24.6 **两件事**：① **撤销滚动期玻璃挂起** —— `_onShelfScroll` 三个分支的 `GlassQuality.setScrolling(...)` 全删（`CoverScrollGate.busy` 那套滚动期挡取图保留，属图片链路），`dispose` 删 `GlassQuality.setScrolling(false)`，连带移除未用的 `import 'glass/glass_surface.dart'`；② **书架 delegate 去 `AutomaticKeepAlive`** —— 列表分支 `SliverChildBuilderDelegate` 与网格分支 `SliverGrid.builder` 的 delegate 各加 `addAutomaticKeepAlives: false`（`_kindBar` 横向 `ListView` 另加一处），每格少套 `AutomaticKeepAlive`+`_SelectionKeepAlive` 两个 `StatefulWidget` 与一个 `NotificationListener`；`addRepaintBoundaries` 保持默认 true。v1.24.7 `_FreshBadge` 去掉 `BoxShadow`（6px 软影在封面上几乎看不见，但它是每帧一次 mask blur 离屏 —— saveLayer + 高斯，一屏十几格「有新」即十几个离屏叠着，与「占位块不画投影」同一笔账）；红底白字标识不变。 | v1.26.2 **滑动流畅性优先**：新增 `_scrollIdle` Timer + `_onShelfScroll`（`NotificationListener` 收 `ScrollStart/Update` → `CoverFlowGate.setScrolling(true)`，80ms 空闲后复位 false），`dispose` 复位防卡死全局闸门；v1.26.0 删掉的滚动通知监听重新接回（这次只喂封面闸门，不动玻璃）。
| `lib/ui/search_page.dart` | 标题「找书」+ 34dp「文献库」胶囊；`GlasmioSearchBar`；小说/漫画 152dp 分段控件；v1.23.38 输入停顿后先出前 8 个源的在线书名候选，本地联想改按前缀 / 补全长度排序；v1.23.39 漫画模式改走 `manga.searchAll`，图源选「全部图源」或内置 6 源之一，结果用封面网格展示。v1.23.93 小说结果（输入联想 + 正文分组）的 `BookRow` 传 `heroTag: book-cover:<id>`，封面 62×86 放大飞进详情页 92×128。v1.23.96 三处小说/漫画点击入口（输入联想、正文结果、漫画卡）push 前调 `prefetchHeroCover` 预解详情页档位。v1.23.97 三处入口的 `Hero` 都挂 `flightShuttleBuilder: heroFlightCover`。 |
| `lib/ui/recommend_page.dart` | v1.23.39 新增：小说 / 漫画两块 2×2 视窗，左滑一次前进一格；v1.23.40 改为每页 4 个唯一项（`1 3 / 2 4` → `5 7 / 6 8`），每页 12dp 右 gutter；v1.23.41 两块各固定 16 本，标题行各加「刷新」胶囊，只重拉自己那一块。v1.23.93 卡片封面包 `Hero`（推荐页用带 `recommend:` 前缀的 tag，避开与搜索页在首页 PageView 里的同 tag 冲突），并把该 tag 经 `coverHeroTag` 传给详情页配对；评分角标留在 Hero 外。v1.23.96 `onTap` 里按小说/漫画分别预解详情页档位。v1.23.97 卡片 `Hero` 挂 `flightShuttleBuilder: heroFlightCover`。 |
| `lib/ui/manga/manga_search_page.dart` | 整页重做头部：大标题、胶囊搜索 + 68×48 搜索按钮、图源胶囊；删除错误卡里会被 Dock 挡住的「图片代理」提示；菜单最小宽 238dp。v1.23.96 结果卡点击时预解详情页封面档位（漫画 104dp）。v1.23.97 卡片 `Hero` 挂 `flightShuttleBuilder: heroFlightCover`。 |
| `lib/ui/settings_page.dart` | v1.23.57「书源」页右上角加搜索（名字/域名/镜像/分组/备注），`DropdownButton` 补 `style` 修镜像源域名被默认大字号撑开。恢复 Glasmio 大标题「我的」，列表从标题下开始；外观组新增「高级材质」开关；v1.23.42 AI 分组改「AI 助手（实验性）」。 v1.23.59：9 个 `_group` 抽成 `SettingsSection` 列表，AI 助手组挪到「关于」之后；新增 `SettingsTwoPane`（双窗格：左分类 / 右详情、分隔条拖 0~280dp + 半程吸附、右内容限宽 720dp）；v1.23.60 触发条件收紧为**平板横屏**，左栏行高 58 / 字 16、底部钉版本行。 |
| `lib/ui/ai_settings_page.dart` | AI 助手配置页；v1.23.42 大标题改「AI 助手（实验性）」。 |
| `lib/ui/glass/glass_surface.dart` | 新增 `GlassQuality` 全局档位；关闭时退化 sigma 6 模糊，开启才走折射/高光；监听 revision 即时重绘。v1.23.100 第二轮新增 `lensScale`（`ValueListenable<double>`）：玻璃被 `Transform.scale` 放大时，半径 / 折射高度 / 折射位移跟着同比例变厚（`× s × dpr`），否则玻璃变大而 24dp 边带不变、观感退成薄膜。用 `ValueListenableBuilder` 驱动重算（容器树是缓存着建的，不能每帧重建），缩放比进滤镜缓存签名；未传时退回渲染树反推（两个角求缩放比、取宽高较小者、钳到 1~3）。v1.23.100 新增 `_glassRect()`：用 `localToGlobal(Offset.zero)` + `localToGlobal(size.bottomRight)` 换出**屏幕上的**实际矩形（`size` 不含祖先 `Transform` 的缩放，只取左上角会漏掉 Dock 按下时的整条放大），按 dpr 转像素写进 `glass_realtime.frag` 的 `uOrigin(11,12)/uLens(13,14)`；取不到 render box 时传 0、shader 退回「整块纹理就是玻璃」的旧行为。矩形进滤镜缓存签名，缩放一变就重建链。v1.24.1 `GlassQuality` 加**第二档 `scrolling`**：`static bool scrolling = false` + `static bool get suspended => background || scrolling` + `setScrolling(bool)`（值不变直接 return，变了才 `revision.value++`），复用原有降级路径 —— 滚动期挂起折射/高光/模糊，滚停恢复。`GlassSurface._build` 的判据由 `GlassQuality.background` 改为 `GlassQuality.suspended`。v1.24.6 **整档撤销**：`GlassQuality` 删掉 `background`/`scrolling`/`suspended`/`setBackground`/`setScrolling`，只留 `advanced`/`revision`/`setAdvanced`；`_build` 的 `final filter = _buildFilter();` 无条件、`hasShadow`/`needOverlay` 去 `suspended` 项 —— 模糊在所有状态保留。 |
| `lib/ui/glass/glass_components.dart` | v1.23.67 `GlassToggle` 去掉全部玻璃效果：钮从 `GlassSurface`（vibrancy + blur + 折射 + 色散 + 高光 + 内阴影 + 外投影）换成纯白 `Container` + 12% 黑 2px 投影，删掉按压缩放的 `Transform.scale` 与 `progress/v/vx/vy`；轨道与拖动/点击逻辑不变，10 处调用全部生效。 |
| `lib/ui/glass/glass_dock.dart` | v1.23.66 **整份回到 v1.23.26**：以 `.design-backup/20261126-224058/glass_dock.dart` 为基准重写，几何/动效/容器/光学/chrome 全照搬；只改两处——`GlassDockItem` 加 `selectedIcon`（选中 filled）；采样源换实时 `BackdropFilter` 并删掉整套抓图挖洞（`_icons`/`_capture`/`_scheduleCapture`/`_liveSig`/`_retryLater`/`__iconKey`/`_HoleClipper`）。`amountFor` 由 `-14p` 取反为 `+14p`（不透明 backdrop 下向内采会吸到容器底色、水滴变白）；`pressedScale` `78/56` → `85.3333/56`（果冻膨胀幅度 +1/3），甩动 clamp `0.2 → 0.26667`。v1.23.65 折射回到 1.23.26 原值 `amountFor = -14p`（向内，胶囊下缘因此被卷进水滴）；`GlassGlow` 从容器层拆出为 `_glowLayer()`，插在水滴之上、手势层之下，避免被水滴的 backdrop 采样放大成灰白亮斑。v1.23.64 `DockGlass.fill` 按住终点按主题分叉：深色 `黑3%`、浅色 `白3%`（原来两色都压黑 3%，浅色水滴会发灰）。v1.23.63 **再次整文件重写**：渲染口径换回 v1.23.26（容器 blur8+40%表面+45°轮廓光+`GlassGlow`；水滴 `band=10p/amount=14p 向外/depth=0.167p/chromatic=p` 7 通道 + 6dp 投影 + 45°轮廓光 + 黑内阴影），采样源改实时 `BackdropFilter` 以看见底下内容被折射；删掉 v1.23.62 的 vibrancy/lens24/双峰倾角高光/透明强调色层。形状/排版/图标/尺寸/位置保持 1.23.62（64/56/4/grow16、filled/outlined、1.2×图标）。v1.23.62 **整文件重写**：照 demo 六层链——容器 vibrancy1.5+blur4+lens24+40%surface+45°高光0.75+10dp投影；可见图标层按下放大1.2×；新增 `dock-accent-layer` 透明强调色第二模糊源；滑块改纯真实 backdrop 折射（`band=10p/amount=14p/depth=0.22p/chromatic=0.5`）+ 90°高光 + 8dp 内阴影；`DockGlass` 尺寸 62/54→64/56。抓图/挖洞链路（`DockLensPainter`/`_HoleClipper`/`_capture`/`_icons`/`_water`）全删。v1.23.61 `GlassDockItem` 新增可选 `selectedIcon`，`_tabIcon` 选中时画实心图标、未选中画线框（对齐 demo 的 filled/outlined 双份），不传则退回原 `icon` 保持旧调用兼容；渲染实现未动。v1.23.56 `_selectorLayer` 在静息（`refractive == false`）时不再挂 `BackdropFilter`，只画胶囊本体 —— 修「切换页签后 Dock 左侧留一团模糊残影」。v1.23.55 水滴折射加强：`bandFor` 10→16dp、`amountFor` 14→28dp、`depthFor` 0.167→0.22（1.28×）、`chromaticFor` 1→1.4×；着色器算法未动。v1.23.52 换回 v1.23.27/1.23.29 版：62dp 胶囊 / 54dp 内层 / 4dp 内边距、`DockGlass.growPx = 16`、`DockLensPainter` 抓图挖洞水滴；高级材质关闭时选择器退化为半透明胶囊（不挖洞、不跑水膜、不挂 GlassGlow）。v1.23.53 水滴改 `BackdropFilter + ImageFilter.shader` 折射整张背景（新增 `_drop` / `_dockKey` / `_globalOrigin`，`_selectorLayer` 按帧写 uniform），浅色内阴影改白；原抓图链路（`_capture` / `_HoleClipper` / `DockLensPainter`）保留但已不接入。v1.23.97 全部几何常量同比 ×14/15（缩原来的 1/15）：`barHeight 63.84→59.584`、`innerHeight 55.86→52.136`、`pad 3.992→3.726`、`growPx 15.96→14.896`、`lensScale 1.1→1.02667`、`lensHeight 61.6→57.493`（`lensRadius = lensHeight / 2` 自动跟随），`_GlassDockState` 里那份同值私有常量一并对齐；`lensHeight < barHeight`（水滴不出栏）与 `lensHeight > innerHeight`（水滴盖过内层）两条观感约束仍成立。v1.23.98 **全面对齐 demo，等比缩放作废**：`DockGlass` 整类重写为 demo 原值 —— `barHeight 59.584→64`、`innerHeight 52.136→56`、`pad 3.726→4`、`growPx 14.896→16`、`pressedScale→78/56 = 1.392857`、`lensScale 1.02667→1`、`lensHeight = innerHeight`；`_GlassDockState` 里的同值私有常量全部改引用 `DockGlass.*`。图标 `27.93→24`、图标与文字间距 `2→1`、字号 `11.97→11`、行高 `1.1→1`。容器改 demo 四项：`effects = [GlassVibrancy(), GlassBlur(4)]`（原只有 `GlassBlur(8)`）、`refractionHeight/Amount = 24/24`（原 0/0，胶囊本体也有一圈透镜边）、高光 `white 0.12 / alpha 0.75 / −45° / backFill 0.4 / width 0.5`、投影 `black dark?0.2:0.1 / blur 10 / offset zero`。滑块改三笔：`DockGlass.fill`（10%↔3% 按 p 过渡）、`innerShadow(radius 8×p, black 0.15, alpha p)`、轮廓光 `white 0.12×p / strokeWidth 1 / plus`，去外投影。光学 `chromaticFor` 回 demo 定值 0.5（`p<=0.02` 归零）、`pageBandFor 5p→4p`、`pageAmountFor −10p→−8p`、`pageDepthFor 0.06p→0.04p`。甩动 clamp 回 `±0.2 / ±0.2`，弹簧 `_spring(1, 260)→(1, 1000)`，橡皮筋复位 `ratio 0.5→1`。v1.23.99 果冻再夸张 1/4：`pressedScale` 由 `78/56` 改 **`78/56 × 1.25 = 1.741071`**（用户纠正为「整倍率 ×1.25」，中途的 `1 + (78/56−1)×1.25 = 1.491071` 作废），水滴最大 56×1.741 = 97.5dp、上下各溢出 16.75dp，页面缝 5.67→15.42dp 仍远大于 `pageBandFor(1) = 4dp`。v1.23.100 第二轮：果冻口径回「形变量只作用在超出 1 的部分」，`pressedScale = 1 + (78/56 − 1) × 1.25 × 1.1 = 1.540179`（水滴 86.25dp / 上下各溢出 11.125dp）；新增 `_lensScale`（`ValueNotifier<double>`）在 `_onTick` 里写当前 `growFor`，喂给容器 `GlassSurface.lensScale`，让折射边带跟着按压放大一起变厚（值相等不通知，静息零重建）。折射全部受「高级材质」约束：新增 `_refractionOn => GlassQuality.advanced`，选择器的 `glass_water`（图标）与 `glass_drop`（页面）两层、以及**图标挖洞**都按它判（挖洞是为水膜让位的，省电档不画水膜却挖洞会让那一格直接空掉）；`initState`/`dispose` 挂`GlassQuality.revision` 监听，开关一拨立刻重绘。v1.24.1 `_refractionOn` 再加一个条件：`GlassQuality.advanced && !GlassQuality.scrolling` —— 书架滚动期 Dock 的水膜折射一并挂起（这是滚动卡的第二大头），滚停立即恢复。v1.24.6 **撤销该条件**：`bool get _refractionOn => GlassQuality.advanced;`（滚动期 Dock 的模糊 / 折射照常保留，用户判定滚动卡根因是封面图片加载，不是这里）。 |
| `shaders/glass_realtime.frag` | v1.23.100 **修「写了折射参数却从不生效」**：`ImageFilter.shader` 下引擎注入的 `uSize` 是**输入纹理**尺寸，而 `BackdropFilter` 的输入是整帧背景 —— 等于整屏。早期实现拿它当玻璃尺寸，`centeredCoord = coord − 屏幕中心`、圆角矩形 SDF 恒为正，`if (sd >= 0)` 直接原样返回，**整块玻璃永远 pass-through**。新增 `uOrigin(11,12) / uLens(13,14)`（物理像素），SDF 相对玻璃算、采样坐标仍是纹理绝对坐标（内部放大那步要加回 `uOrigin + halfSize`，只用 `halfSize` 会让内容偏到半个屏外）；`uLens <= 0` 退回旧行为，未接入矩形的调用点逐像素不变。 |
| `shaders/glass_highlight.frag` | v1.23.98 **修 NaN**：`gradSdRoundedRect` 的 `normalize(max(cornerCoord, 0.0))` 补 `+ vec2(1e-6)`。矩形正中央那一行 `cornerCoord` 为 `(x, 0)`，`x <= 0` 时零向量归一化出 NaN，穿到 `pow()` 后各后端取值不一（Skia 上整块 alpha 在 0 / 1 之间跳），真机症状是胶囊高光边缘偶发整块消失或整块发白。`glass_realtime.frag` 同一函数一直有此保护，这里漏了。 |
| `lib/ui/glass/glass_motion.dart` | v1.23.98 全部回 demo：触点光斑半径 `1.5 → 1.2 × minDimension`、径向 `0.15 → 0.12 × p`、整块提亮 `0.08 → 0.06 × p`；`snapTo` / `animateToValue` 弹簧刚度 `_spring(1, 260)` → demo 的 `_spring(1, 1000)`。v1.23.56 `animateToValue` 全程保持按住态（`_releaseWhenSettled` 等值动画停稳 + 360ms `Timer` 兜底），切换弹簧 `_spring(1, 1000)` → `_spring(1, 260)`；`dispose` 里取消兜底定时器 —— 修「点选切换只是胶囊平移、没有按压水膜」。`snapTo` 同目标已在飞行时不重启动画，避免点击切换的 180ms release 把位置弹簧重置。 |
| `lib/data/qimao_client.dart` | 新增七猫书源客户端与 `QimaoRepository`（签名 + AES 正文解密）。 |
| `lib/data/fanqie_client.dart` | 搜索/详情补评分、热度、标签、更新时间映射；v1.23.39 新增 `ranking()` 抓新书榜（`book_list` 取 id/封面/字数，再开书籍页取可读书名、作者、分类），热度读不到时显示「新书榜第 N 名」；v1.23.41 扩到 3 个分类、按 id 去重、凑满 16 本即停；v1.23.42 扩到 4 个分类、池子 32 本。 |
| `lib/data/source_repo.dart` | 七猫钩子与通用源字段映射；4 路并行 + 90s 超时；v1.23.36 加载 `dead_sources.json`，过滤资产 / 老用户自定义 / 订阅导入，并给 `applySourceUpdate` 传 `blockedUrls`；v1.23.38 `relevanceOf` 细分前缀补全与包含位置，新增 `rankBooks` / `rankSuggestions`，`search` 支持 `maxSources` 且取消后停发新请求。 |
| `assets/dead_sources.json` | v1.23.36 新增，261 个历史体检 dead URL（剔除 go 原生适配源），启动统一拦截。 |
| `lib/core/native.dart` | 新增 `startSourceSync` / `updateSourceSync` / `stopSourceSync` MethodChannel 封装。 |
| `android/.../SourceSyncService.kt` | 新增 `dataSync` 前台服务，负责通知栏进度与后台保活；不实际下载，下载在 Dart 侧并行跑。 |
| `android/.../MainActivity.kt` | 新增三个书源同步 MethodChannel 分支，起停前台服务。 |
| `android/.../AndroidManifest.xml` | 声明 `FOREGROUND_SERVICE_DATA_SYNC` 与 `.SourceSyncService` 的 `dataSync` 类型。 |
| `lib/ui/detail_page.dart` | 详情页评分胶囊、热度、标签、最近更新、字数格式化；v1.23.89 `_plainIntro` 正则提顶层 + 结果按输入缓存、倒序目录 `reversed.toList()` 记忆化、标签正则提顶层、漫画批量缓存进度按 100ms 节流（原来每话一次整页 setState）。v1.23.93 封面套 `Hero(book-cover:<widget.book.id>)`（tag 用 `widget.book` 而非会变的 `_book`），新增 `coverHeroTag` 支持调用方传自定义 tag；加载中不再整页转圈，改为按 `widget.book` 摆骨架（封面 Hero 首帧落在 92×128、作者/来源用 `_SkelLine` 灰线、目录用 `_TocSkeleton`），修「点进小说详情页没有封面进入动画」——Hero 配对在 push 后第一帧，转圈帧里没有 Hero 就永远配不上。v1.23.96 封面宽度改用 `kBookDetailCoverWidth`，与列表侧预解共用同一常量。v1.23.97 封面 `Hero` 挂 `flightShuttleBuilder: heroFlightCover`。v1.24.0 `_load` 已有封面就沿用列表飞进来的那张地址（`display = keepCover.isNotEmpty ? _book : info`），不拿书源重新解析的地址去换图——Hero 落地那帧零解码、不闪。 |
| `lib/ui/manga/manga_detail_page.dart` | 漫画详情页：封面 `Hero(manga-cover:<id>)`、元信息、章节目录 `CustomScrollView` + `SliverList.builder` 懒建；v1.23.90 加载中不再整页转圈，改为按 `brief` 摆骨架（封面 Hero 首帧即落在最终位置 104×146），修「点进详情页没有封面进入动画」——Hero 配对发生在 push 后第一帧，转圈帧里没有 Hero 就永远配不上；数据回来原位换字，Hero 不重挂，进场动画即退出的倒放。v1.23.93 新增可选 `coverHeroTag`（默认 `manga-cover:<id>`），让探索推荐页漫画卡片用带前缀的 tag 也能配对。v1.23.96 封面宽度改用 `kMangaDetailCoverWidth`，与漫画列表侧预解共用同一常量。v1.23.97 封面 `Hero` 挂 `flightShuttleBuilder: heroFlightCover`。 |
| `lib/ui/listen_panel.dart` | 面板限高可滚动；主播放/暂停键实心；开关换 GlassToggle。 |
| `lib/ui/listen_floating.dart` | 悬浮条播放/暂停键实心。 |
| `lib/ui/material_page.dart` / `lib/ui/download_sheet.dart` / `lib/ui/comic_page.dart` / `lib/ui/reader_page.dart` / `lib/ui/source_store_page.dart` | 所有 Material `Switch` 统一为 `GlassToggle`；源商店同步卡片显示并行数与后台说明。 |
| `lib/ui/reader_page.dart` | v1.23.54 `_openListenSheet` 的 `showSheet` 由 `draggable: false` 改为 `true` —— 听书面板原先整张没有拖拽处理，顶端抓手拉不动。v1.23.92 `_rebuildSegIndex` 由「每次换章无条件跑 + 整章切两遍句」改为「`firstLineIsTitle` 同源的 `spokenTitlePrepended` 判标题不切整章 + 单遍累加」，且**普通阅读换章不再建表**（`_paragraph` 非听书短路用不到 `_segStarts`），只在 `fromSpeech || _speaking` 及开播入口 `_ensureSegIndex()` 时建。 |
| `test/ios27_theme_test.dart` | 按钮形状断言由 `AppleSquircleBorder` 改为 `StadiumBorder`。 |
| `test/cover_pending_decode_test.dart` | v1.24.8 新增 2 条（钉住 `_pendingBytes` 过渡分支不得全尺寸解码）：① 占满 2 个解码名额（模拟滚动）后挂 `Cover`，拦 `instantiateImageCodecWithSize`，断言**不出现 `FULL`（getTargetSize==null）**、必须 `RESIZED`；② 过渡帧与正式帧共用同一 `ResizeImage` key，**同一张图只 decode 一次**（第二次挂同 url 同格宽不再产生新 codec 调用）。**已反向验证**：临时去掉 `cacheWidth` → ① 报 `Actual: ['FULL']`、② 报 `Expected: 1 / Actual: 2`，两条同时红。 |
| `lib/ui/cover_flow_gate.dart`（新增） | **v1.26.2 封面流畅性闸门**：唯一职责两件 —— ① `scrolling`（滚动期 Cover 只读内存命中、不取图）；② 解码并发上限 `maxActive=2`（`tryAcquire` 非阻塞拒/`acquire` FIFO 排队/`release` 名额转手）。刻意简单，不复活 v1.24.x 六层闸门。 |
| `lib/tts/tts_service.dart` | **v1.26.2 新增 `createSafe()`**：`AudioService.init` 抛异常时降级为本地 `TtsAudioHandler()`（通知栏/锁屏控制失效但 App 照常启动），保证启动期 `tts` 一定拿到实例、不抛 `LateInitializationError`。 |
| `test/book_hit_view_test.dart`（新增） | **v1.26.2** 5 条：`BookHitView.fromJson` 的 `size` 兼容字符串（`"1 MB"`）/ 数字（字节换算）/ 缺失（`大小未知`）/ 异常类型（bool、list 不崩）/ key-title 缺失返回 null。反向验证：改回 `as num?` 精确复现 `type 'String' is not a subtype of type 'num?'`。 |
| `test/cover_flow_gate_test.dart`（新增） | **v1.26.2** 5 条纯决策：滚动 `shouldFetch`、只在翻转时通知、并发上限 2 第 3 张排队、`release` 幂等、滚动闸门与解码闸门独立。 |
| `test/cover_flow_wire_test.dart`（新增） | **v1.26.2** 2 条行为级：滚动中新建 `Cover` 不取图（`CoverStore.peek` 不命中）只画占位、停稳 80ms 后自动唤醒出图；首帧落地后不泄漏解码名额。反向验证：删 `_kick` 的 `!shouldFetch` 判断即红。 |

| `lib/ui/ios27/system_bar_strip.dart`（新增） | **v1.26.3 自绘状态栏底色条** `SystemBarStrip`：订阅 `pageTopColor` + `themeSignal`，在状态栏区域画黑/白 `ColoredBox`（兜 Android 15+ edge-to-edge 吃掉 `statusBarColor`），深浅翻转时才下发系统栏图标亮度。放在 `MaterialApp.builder` 的 Stack 最上层、`IgnorePointer` 不拦手势。 |
| `lib/core/bus.dart` | **v1.26.3 新增 `appRouteObserver`（`RouteObserver<ModalRoute<void>>`）**：挂 `MaterialApp.navigatorObservers`，供阅读页感知「被盖住 / 又回来」以交接顶部条色。 |
| `test/system_bars_test.dart`（新增） | **v1.26.3** 10 条：`SystemBars.barFor` 深浅两档、`stripColor` 与 `barFor` 同色、阅读四套纸张明暗判定、`isDarkColor` 用相对亮度；`pageTopColor` 默认可复位；`SystemBarStrip` 端到端 3 条（浅→黑条 / 深→白条 / 浅→深翻转）。反向验证：条色固定黑 → 后 2 条红。 |
| `test/cover_store_mem_test.dart` | v1.24.7 新增 3 条（钉住 `CoverStore` 只按字节淘汰）：① 320 张封面（远超旧 `memMax=300`）字节远低于上限 → 全部留在内存、`peek` 不 MISS；② 同一 url 两次 `load` 返回**同一个字节实例**（`identical` 为真，`Image.memory` 的 `MemoryImage` key 才稳定）；③ 总字节超 `memMaxBytes` 时仍淘汰最久未用（字节上限本身有效）。**已反向验证**：把 `_remember()` 判据改回 `_mem.length > 300 || …` → 第 ① 条立刻红。 |
| `lib/data/source_sync.dart` | 订阅清单；v1.23.36 删除 9 个整包 0 可用的默认订阅，新增 `kDeadSubscriptionUrls` 与 `applySourceUpdate(blockedUrls:)`。 |
| `lib/data/source_repo.dart` | 订阅拉取超时从 20s 放宽到 40s，适配 20MB 全量书源；新增 `_legadoItems` 兼容 `{sources:[...]}` / `{data:[...]}` 包装，导入与订阅共用；v1.23.32 老用户升级按 `kSubDefaultsVersion` 补开一次实测通过的订阅源。 |
| `lib/manga/sources/baozimh_comic_source.dart` | 「包子漫画」规则源（`cn.bzmanga.com`，过滤纯卷广告条目）；v1.23.39 目录按标题数字升序排，解决「最新话在前 + 中间断段」导致首话落到第 417/440 话的问题。 |
| `lib/manga/sources/dm5_comic_source.dart` | 「动漫屋」原生图源（dm5 `chapterfun.ashx` + JsPacker 取图）。 |
| `lib/manga/manga_repository.dart` | 图源表只留 6 个实测可用源：腾讯 / 包子 / 快看 / 极速 / 动漫屋 / MangaDex；死源 Komiic / 拷贝 / 动漫之家已删除；v1.23.39 新增 `searchAll`（6 源并发、书名过滤、同源去重），`detail` / `pageUrls` 按 `brief.sourceId` 取源，详情缓存键带 sourceId。 |
| `lib/main.dart` | v1.23.39 初始化全局 `recommend`（注入 `fanqie.ranking` 与 `manga`），`init` 只读缓存，`runApp` 后后台 `ensureFresh`。v1.24.1 加 `didChangeAppLifecycleState` 切后台降级玻璃（`GlassQuality.setBackground`）；v1.24.6 **删除该回调**，退到后台 / 最近任务也保留 Dock 与顶部模糊。v1.24.7 `main()` 开头显式给全局 `imageCache` 设上限 `maximumSize = 1000` / `maximumSizeBytes = 128 << 20`（Flutter 默认 100MB 只装得下约 120 张书架封面，书多滚一遍已解码的就被挤掉 → 滑回来重解）；这只是「多留住已解码图」，根治靠 `CoverStore` 的稳定字节实例。 |
| `lib/recommend/recommend_repo.dart` | v1.23.39 新增：`RecommendCard` 小说/漫画二选一，72h TTL，`files/recommend.json` 缓存，换批记录旧封面 URL，后台刷新通知 UI；v1.23.41 `sectionSize=16` 截断、旧缓存不足 16 自动补、新增 `refreshNovels` / `refreshManga` 分区刷新与各自 loading；v1.23.42 改成候选池 + turn 轮转，刷新优先避开当前 16 本，漫画只为选中的 16 本补详情。 |
| `lib/ui/download_page.dart` | v1.23.39 删除「章节 ≤ 8 自动展开」，下载分组默认全部折叠。 |
| `lib/manga/manga_source.dart` | v1.23.39 接口新增 `ranking()` 默认空实现。 |
| `lib/manga/sources/qq_comic_source.dart` | v1.23.39 新增 `parseRanking` / `ranking()`，从 `m.ac.qq.com` 移动榜单取封面、书名、更新话数；v1.23.41 新增 `parseRankingGrid` 解析桌面热榜 30+ 条，前 16 条开详情补全被截到 10 字的书名；v1.23.42 抓 `top/male/female/new` 四个榜单凑 80+ 候选，`enrich()` 只补仓库选中的 16 本。 |
| `test/recommend_repo_test.dart` | v1.23.41 新增 2 项：刷新后只留 16 本、分区刷新只亮对应转圈。 |
| `lib/data/cover_warm.dart` | v1.23.99 新增（启动期封面预热）：`runApp` 后 900ms 起一次，按书架顺序、窗口并发 3 把前 60 本的封面字节取进 `CoverStore` 内存（已在内存的跳过），只取字节不解码（解码档位归书架按格子实际像素算）；顺带回源补最多 8 本「`coverUrl` 为空或字节取不到」的书，走 `sources.loadBookInfo` 拿新地址 + `app.updateBookMeta` 回写落盘。本地书（`local`）与文献（`lit`）跳过。v1.24.0 回源判断加 `hasDisk`：内存命中**或磁盘已有**就跳过，冷启动不再为已有图的书联网重抓（用户「不要每次打开都重新取图」）。 |
| `test/ios_dock_test.dart` / `test/dock_tablet_test.dart` / `test/layout_test.dart` / `test/glass_shader_test.dart` / `test/glass_glow_test.dart` | v1.23.98 全部按 demo 重判：`ios_dock_test` 几何用例断言 `barHeight==64 / innerHeight==56 / pad==4 / growPx==16 / lensScale==1 / lensHeight==innerHeight / pressedScale==78÷56`，水滴最大化 `dropH==78`、`overflow==7`、`sliver≈5.67`，光学用例 `1/(1−0.167)` 用 `closeTo(1.2, 1e-3)`（精确值 1.20048）；`dock_tablet_test` 复刻 shell 新结构并改判内容定宽（`4×76+8 == 312`、手机 `left≈39`、小屏 320→296、平板 312/356/668、横屏居中、每格 `closeTo(76, 1e-9)`）；`layout_test` 的 Dock 定宽组重写（默认 312、可用宽不足收紧 296/240、tabs 3/5）；`glass_glow_test` 的 `0.08×p` 改 `0.06×p`；v1.23.99 `ios_dock_test` 的果冻用例改判 `78/56×1.25 = 1.741071`（`dropH 97.5` / `overflow 16.75` / `sliver 15.42`，用户纠正为整倍率），`dock_tablet_test` 的宿主 `bottom` 12→8；`glass_shader_test` 的「内部放大」改判**色带边界位置**（三色带边界 40/80，放 0.25 后「绿→蓝」边界移到 `60−20/0.75≈33.3`，断言 `closeTo(…,1.5)` + `lessThan(base−4)`；中心点改 5×5 块均值差 <40，不再逐位比），修掉该用例历史偶发红。v1.23.99 `glass_shader_test` 的高光用例再改稳定：渲染 5 次取「左上角全背光 < 40」的健康帧（软件光栅约 1/6 概率整块污染），判据从绝对差改**比值 `lit / shadow > 1.15`**（健康 1.93 / 污染 1.27）—— 高光的定义是朝向光源一侧更亮，比值才不依赖增益。14 连跑全绿。`cover_placeholder_test` 拆成两条：加载中只有底色、真失败才写字。v1.23.100 `glass_shader_test` 新增三条锁坐标系：①「玻璃只占纹理一小块」—— 400×400 的屏幕里放 200×80 的玻璃，断言玻璃边缘边带被折弯（横向灰阶渐变上灰度差 > 3）、玻璃矩形外逐像素不变（差 == 0）、中心不被搬动；②「`uLens = 0` 时保持旧行为」；③把 0..14 槽位全填一遍真渲染，防 `setFloat` 下标错位（越界在 release 直接崩、编译期不报）。①已反向验证：把 shader 改回 `hasRect = false` 立刻红在「边带必须被折弯」、实测差值正好 `0`。 |
| `test/recommend_window_test.dart` | v1.23.39 新增 2×2 分页 / 尾页用例；v1.23.40 改为 5 项：两页映射、n=5…12 无重复、尾页截断、总页数。 |
| `android/app/build.gradle.kts` | 增加可选 `-Px64Only`，仅用于模拟器打 x86_64 自测包，不影响 arm64 交付包。 |
| `lib/ui/reader/curl_page_view.dart` | v1.23.58：纸背渐变改全不透明（原 0.96/0.88 会透出下一页文字）。 |
| `lib/ui/reader_page.dart` | v1.23.58：`_pageCard` 在 `mode == 4`（仿真卷曲）也套 `ColoredBox(theme.bg)` —— 卷曲是两页叠加，缺底色就会串页；`_detachPill` 由 `IosGlass` 改实色胶囊（`AppColors.surface` + 0.5 细边 + 双段分隔线）。 |
| `lib/ui/widgets.dart` | v1.23.58：新增 `CoverDecodeGate`（同时解码 ≤2 张），`_CoverState` 四路径归还名额；封面 `filterQuality` 降为 low。 |
| `lib/shelf/shelf_view.dart` | v1.23.58：`shelfWordWan` 兼容纯字符数（`150724`）与无「字」的「万」写法；`ShelfFilter.hit` / `arrangeShelf` 新增 `fallbackWan` 参数。v1.23.91：日期解析加 `_ShelfDateSpec` 缓存（绝对日期与 `now` 无关直接复用、相对时间只缓存偏移）+ 新增 `_shelfDateMs` 全程整数运算（避开 `DateTime.subtract` 每次约 24µs 的本地时区查询）；排序改位置下标、比较器不再取 `Book.id` 拼接串；`arrangeShelf(updated)` 14.3ms→0.73ms、角标统计 18.6ms→0.27ms。v1.23.94：`ShelfFilter.hit` 的 `addedDays` 分支（v1.23.91 的漏网之鱼）由 `DateTime.fromMillisecondsSinceEpoch` + `difference().inDays` 改成毫秒整数相减，400 本 12.8ms→4.4µs（≈2900×）；语义都是向零截断，`addedAt == 0` 的老数据仍保留。 |
| `lib/data/book_query.dart` | v1.23.94：`normalizeBookText` 由三遍扫描（`_width` + `toLowerCase` + 正则 `replaceAll`）融合成单遍 runes 遍历 + 手写 `_isBookSpacing` switch，并加容量 8192 的缓存；单串 2.67µs→0.41µs，缓存命中 75ns，`relevanceOf × 400` 2.11ms→0.46ms。删除因此失效的 `BookSearch._spacing` 正则。`test/book_query_test.dart` 保留旧实现当 oracle 做 38 串逐字对拍。 |
| `lib/data/app_state.dart` | v1.23.58：新增 `downloadedWordWan()` / `ensureWordCounts()` / `forgetWordCount()`，按章节缓存字节数估字数；v1.23.90 `_writeNow()` 的 `jsonEncode` 搬进后台 isolate（新增 `_encodeState()`，`Isolate.run` + 失败回退同线程），455 KB / 5.2ms 的同步编码不再压在 UI 线程上。v1.24.0 `updateBookMeta` 守住已有封面不被书源重新解析的地址覆盖（返回书架不再整屏重取图），且元信息一字未变时直接 return 不再白 `save()`/`notifyListeners()`。 |
| `lib/ui/shelf_page.dart` | v1.23.58：`arrangeShelf` 传入 `fallbackWan`；首帧后异步跑一次 `ensureWordCounts()`。 |
| `lib/ui/ai_workbench_page.dart` | v1.23.59：`_composer()` 底部内边距改吃 `MediaQuery.viewInsetsOf(context).bottom`（键盘弹起时不再让 72dp Dock 位），并在 `kb > 0` 时 post-frame `_scrollToEnd()` —— 修「AI 输入框被键盘挡住」。 |
| `lib/tts/split.dart` | v1.23.92 新增 `spokenTitlePrepended(lines, title)`：判「听书会不会把章名当朗读首段」，判据与 `withSpokenTitle` 完全一致但只看首行、不切整章句——阅读页换章不再为判这一位先切一遍全章。 |

字体：`assets/fonts/HarmonyOS_Sans_SC_Regular.ttf` 已子集化（1.9 MB，GB2312 6763 字 + 应用实际字符，缺字走系统回退）；`Light` 字重已从 `pubspec.yaml` 移除。

备份：`D:\NovelApp\.design-backup\20261127-glasmio-components\`、`D:\NovelApp\.design-backup\20261127-font-subset\`。

## 4. 验收
- Release（v1.26.37）：`com.writer.assistant`，versionName `1.26.37`，versionCode `206`，仅 `arm64-v8a`，30.1MB（31,522,778 B）；SHA-256 `D5C6AD857026718841E8025C0FADE6C140881E2056F9F80DEB7AC8A938894125`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.37.apk`。含：音量键翻页（原生 `dispatchKeyEvent` 拦，`repeatCount==0` 去重、DOWN/UP 双吞、三处可见性交回）；翻页模式图片预取（`PageView` 无 `scrollCacheExtent`，起点用本屏最后一张）；文库线路探测 7s 单候选超时 + 10 分钟 TTL + 重入保护（WebView 单导航锁决定了只能串行）；正文繁转简（OpenCC 词表 3227 单字 + 520 词组，`著` 多音分流靠词组锁定层，修掉 Copycopy「著名→着名」）。
- Release（v1.26.36）：`com.writer.assistant`，versionName `1.26.36`，versionCode `205`，仅 `arm64-v8a`，30.1MB（31,522,778 B）；SHA-256 `275704DB49612CE760610272FC2B0335FAB4138B76734EAA235497514A882ECE`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.36.apk`。含：找书结果列数改为 `Layout.bookGridColumnsFor`（取「格宽 ≤ 180 的最小列数」，手机 3 / 1024 屏 6，修平板封面被拉成竖条）；新增 `Layout.gridColumnsForGaps` 计入列间隙（`(content+gap)/(minCell+gap)`，误差 0）+ 5% 容差，修 8 列时尾列被裁、同时保住手机 3 列；标题行与「文献库」各包 `Flexible` + 省略号，修大字号溢出；找书页历史统一 `SearchScope.novel`（不再按小说/漫画分段分叉），加源码级断言钉死。
- Release（v1.26.35）：`com.writer.assistant`，versionName `1.26.35`，versionCode `204`，仅 `arm64-v8a`，30.1MB；SHA-256 `3BAE550E41908F091C7649BA890664E3C724F35111118BEDD4D266C080E25F1E`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.35.apk`。含：设置页「关于」移至末位、AI 助手分组加「实验性」小字（`SettingsSection.badge` → `IosGroup.headerBadge` → `IosSectionHeader.badge`）；找书页标题行加 AI 胶囊入口、空态加「搜不到？让 AI 帮找」（预填问题不自动发）；结果改 3 列网格（`_bookCard`，aspect 0.58）；`Layout.contentMaxWidthFor` 统一平板内容宽度（720/900 → 1000/1120）；`AppState.searchHistoryByScope` 三处独立历史 + 公共组件 `SearchHistoryBoard`。
- Release（v1.26.34）：`com.writer.assistant`，versionName `1.26.34`，versionCode `203`，仅 `arm64-v8a`，30.0MB；SHA-256 `EC500D943C1CE73F25D5293EDE8B8F89E5B1F626CF057178A579AB7B172C14D0`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.34.apk`。含：搜索页切「小说/漫画」与清空输入框时取消 `_sub` 流（`_cancelRun`）并把 `_searching/_slow/_failed/_note` 复位；漫画搜索用 `_mangaGen` 轮次号丢弃过期 `await` 结果；`MangaRepository.maxDetailCache = 48`、`WebNovelService._index` 按 `at` 裁到 60、`maxRegistry = 2000` 插入序 FIFO 且保最新。
- Release（v1.26.33）：`com.writer.assistant`，versionName `1.26.33`，versionCode `202`，仅 `arm64-v8a`，30.0MB；SHA-256 `05D90A8F9AB515395FFCF0BCC3E24B1A1749C8AD42F7D5054FD9F22B6D687731`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.33.apk`。含：搜书输入框跨页/跨路由/退后台统一收键盘（全局 `searchPageActive` + `RouteAware` + `WidgetsBindingObserver`）；Dock 折射与模糊参数各 +10%（容器 blur 4→4.4 / lens 24→26.4，水膜 11/-15.4/0.1837/色散 0.55，页面层 4.4/-8.8/0.044）。
- Release（v1.26.32）：`com.writer.assistant`，versionName `1.26.32`，versionCode `201`，仅 `arm64-v8a`，30.0MB；SHA-256 `A68CD4AC807F02F61BEF2AB77DC2F94FFC692C854FB3F58D25E605A868D078F6`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.32.apk`。含：`WebNovelService.sortHitsByRelevance`（小说搜索补前缀档 + 稳定排序 + 子串档放宽）、`MangaRepository.rankBriefsByRelevance`（漫画同口径，修「书名是关键词片段被当推荐位丢弃」）、`DownloadTasksPage._ensureSweep`（修「跑着的任务完成那一刻无人排扫除、已完成永久挂着」）。
- Release（v1.26.31）：`com.writer.assistant`，versionName `1.26.31`，versionCode `200`，仅 `arm64-v8a`，30.0MB；SHA-256 `042B1227890B9632BEB8CF5D833DC6FE6C0FF2941FD335A89C1CFA9204D8910A`；签名 `CN=Maodie Reading` 不变。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.31.apk`。含：阅读页插图错帧修复（取图排到 `_loading = false` 前，修「点开大图能看、正文不显示」，缺失可点重试 `force`）；`BookSearchService.rankByRelevance` 找书相关性排序；「关于」页文案要点化 + 应用名纠正「耄耋阅读」；`NovelCardView` 自带书目字段（`sourceUrl/bookUrl/intro/lastChapter`），AI 卡片重启/换会话后仍可点开；`TaskBoard.finishedAt` + 哨兵 `error` + 面板定时扫除 + 「AI 抓整本」可停。
- Release（v1.26.30）：`com.writer.assistant`，versionName `1.26.30`，versionCode `199`，仅 `arm64-v8a`，31,457,242 bytes；SHA-256 `383A8D5B6728EEA82E058DD3AB15D064C241761F03DC6CEFF7244C827EA1DDD0`；签名 `CN=Maodie Reading` 不变；`libapp.so` 14,549,896 bytes。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.30.apk`。含：详情页三路分流（本机 `readLocalChapters` / 文库 `wenku.detail+toc` / 书源规则，不再误报「书源已被删除」）；轻小说插图补取（保留 `image://` 标记 + 阅读页回站点重取 + `_fetchImage` 重试）；插图整页宽与预算宽高比（`instantiateImageCodec(targetWidth:32)` 先占高，修「滚到插图滑不动」）；后台任务看板（`TaskBoard` + `DownloadTasksPage`，四条链路登记 + 停止键）；下载清单按 mtime 倒序；探索页去 mangadex 中译 + `manga.detail` 源缺失报 notFound。
- Release（v1.26.9）：`com.writer.assistant`，versionName `1.26.9`，versionCode `179`，仅 `arm64-v8a`，31,129,558 bytes；SHA-256 `FC18C1058F24835A03563CBA675BAA3EBE3F024A0250AD07E4F598FCB941E9E5`；签名 `CN=Maodie Reading` 不变；`libapp.so` 14,222,216 bytes，SHA-256 `86A93C5042B0FDE1DF00D6B35E549FB017FFA14947470F0B0D02D59CA497312D`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.9.apk`。含：Unpaywall 合法 OA 全文源（排在 Sci-Hub 前，只认 `url_for_pdf`）+ Anna's Archive 镜像表修正（只剩 `.gl`）与 DDoS-Guard 浏览器通道 + Z-Library 登录可自定义域名。
- Release（v1.26.3）：`com.writer.assistant`，versionName `1.26.3`，versionCode `173`，仅 `arm64-v8a`，28,156,380 bytes；SHA-256 `B498640C458C573BE48234287923C5D96A374818814A2BCFC200021780091939`；签名 `CN=Maodie Reading` 不变；`libapp.so` 12,387,208 bytes，SHA-256 `C6B2A2D77F38B3B4C6A31F89994EDCA84FE9CE99D67F0C23D1FB400AAA1883AB`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.3.apk`。含：顶部消息栏按「页面实际底色」反相（亮页黑底白图标 / 暗页白底黑图标；阅读正文区跟随当前纸张底色，不跟系统暗黑）；新 `SystemBars` 统一规则 + `pageTopColor` 信号 + `SystemBarStrip` 自绘条（兜 Android 15+ edge-to-edge）；阅读页 `RouteAware` 处理被盖住/返回的条色交接。
- Release（v1.26.2）：`com.writer.assistant`，versionName `1.26.2`，versionCode `172`，仅 `arm64-v8a`，28,156,376 bytes；SHA-256 `1158C5F54342A1B210766E1DED9F4AD20E2A7C439EEEC5DA584A6893F384D82B`；签名 `CN=Maodie Reading` 不变；`libapp.so` 12,387,208 bytes，SHA-256 `FD1112BD5B687D50FB5A26ACD2EAC3EF0BBE7A8CCAA086DB9CCBB3ECBCB369DD`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.2.apk`。含：AI 找书白屏修复（`BookHitView.size` String/int 类型冲突 + 逐条 try/catch + 弹窗用 dialog 自己的 context）、启动白屏兜底（`_initStep` 逐项不阻塞 + `TtsService.createSafe` 保证 tts 不空 + startup-errors.log 落盘）、滑动流畅性优先（重接 `CoverFlowGate`：滚动期不取图 + 解码并发上限 2 + 停稳 80ms 唤醒；玻璃模糊一行未动）。
- Release（v1.26.1）：`com.writer.assistant`，versionName `1.26.1`，versionCode `171`，仅 `arm64-v8a`，28,156,376 bytes；SHA-256 `B25629439A663513C7ED6A0CC63E0CAE9A8CBB3D3D61126BFEAEFD337FE9BE6E`；签名 `CN=Maodie Reading` 不变；`libapp.so` 12,387,208 bytes，SHA-256 `2E6AE78E32CB705C557D6B814BC989355720257C73D338DF7B0474B8F39957F9`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.1.apk`。含：冷启动文献批量入库（写盘 135× 提速）、analyze warning 清零。
- Release（v1.26.0）：`com.writer.assistant`，versionName `1.26.0`，versionCode `170`，仅 `arm64-v8a`，28,156,376 bytes；SHA-256 `B387C795F713A74ECBA1986424D4E6A8962B225991556C603ABE0807C404BD5F`；签名 `CN=Maodie Reading` 不变；`libapp.so` 12,387,208 bytes，SHA-256 `4A968F7C7F1EB2ED0F5FD80FA852E9B6703C042B271129E128BF13AABC33A78D`。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.0.apk`。含：AI 写作并入助手（10 套专家提示词）、对话栏遮挡与白屏修复、书架封面链路重写（冷启动预热 + 固定低档 + 删 672 行）。
- Release（v1.25.1）：`com.writer.assistant`，versionName `1.25.1`，versionCode `169`，仅 `arm64-v8a`，28,221,916 bytes；SHA-256 `8D1BB671FDBC22A03F0B86CFA93A5FF41F6BE4AF625338962B03C292E7960FEC`；签名 `CN=Maodie Reading` 不变；`libapp.so` 12,452,744 bytes，SHA-256 `2385FB2A817D133B41A97A609DCCD81B7A2893404796D319560447A77453F353`（与 1.25.0 不同，确认新代码进包）。产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.25.1.apk`。含：条漫连读按屏宽档位解码、翻页 / 双页保留原图供 4× 放大。

- `flutter analyze --no-pub lib`：0 error（仅既有 info/warning）。
- `flutter test --no-pub`：**951 通过 / 1 skip / 0 fail**（v1.24.0 `cover_store_test` 新增 `pin`/`hasDisk`/`diskPeek` 4 条；v1.24.1 新增 `test/scroll_glass_suspend_test.dart` 8 条 —— 档位语义、滚动期不挂 `BackdropFilter`、squircle 路径记忆化；v1.24.2 新增 `test/shelf_arrange_cache_test.dart` 8 条 —— 书单快照判据、`arrangeShelf` 语义、格子 key 挂位正反向；v1.24.3 新增 `test/shelf_page_cache_test.dart` 4 条 —— 整页缓存命中零重建、书单变更 / 切分类 / 转屏必须失效；v1.24.4 新增 `test/shelf_progress_bar_test.dart` 3 条 —— 书架不再出现 `LinearProgressIndicator`、条高不变、每格 value 等于书本身比例；v1.24.5 新增 `test/pressable_controller_test.dart` 3 条 —— 不按零 `AnimatedBuilder`、按下才建 1 个且真缩放、松手回 1.0、onTap 不受影响；**v1.24.6 `scroll_glass_suspend_test.dart` 重写为 7 条 —— 只保 `advanced` 一档、拖动前后 `BackdropFilter` 都在、省电档/高级档都挂 `BackdropFilter`、squircle 3 条保留**，并新增 `test/shelf_keepalive_test.dart` 2 条 —— 书架无 `AutomaticKeepAlive`/`_SelectionKeepAlive`、`RepaintBoundary` 仍在；**v1.24.7 新增 `test/cover_store_mem_test.dart` 3 条 —— 320 张不按条数淘汰、同一 url 两次 load 返回同一字节实例、超字节上限仍淘汰最久未用（反向验证改回条数判据第 ① 条即红）**）。
- 七猫探针：`dart run tool/qimao_probe.dart` 实测搜索 10 本、详情字段、2210 章目录、首章正文 198 段解密成功。
- 漫画探针：`dart run tool/manga_title_probe.dart 血姬与骑士 all` 返回腾讯 `648136`（455 话）、包子（443 话，首话「预告」34 图）、快看 `6943`（453 话）；极速/动漫屋只有近似书名，MangaDex 只有拼音。
- Release：`com.writer.assistant`，versionName `1.23.43`，versionCode `100`，minSdk 24，targetSdk 36，仅 `arm64-v8a`，28,415,753 bytes；SHA-256 `1742F2C80ED378ED72E011E176EE1FDF48293084BD96EAAB15B5DF8D998133DF`。包内资产已核对：`sources.json` 7 条（4 开）、`sources_extra.json` 59 条（35 开）、`dead_sources.json` 261 条。
- Release（v1.23.53）：`com.writer.assistant`，versionName `1.23.53`，versionCode `110`，仅 `arm64-v8a`，28,423,912 bytes；SHA-256 `35CD09F9B6F6494357464754524E5A29B37EE9D3A7D0AAA6218B9398196BC9FD`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.53.apk`。
- Release（v1.23.54）：`com.writer.assistant`，versionName `1.23.54`，versionCode `111`，仅 `arm64-v8a`，28,423,912 bytes；SHA-256 `AC08E55E0C1116FA2726A3C6B4A519A56F92C1BA947D50568F7490359A64B418`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 与 1.23.53 哈希不同（已确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.54.apk`。
- Release（v1.23.55）：`com.writer.assistant`，versionName `1.23.55`，versionCode `112`，仅 `arm64-v8a`，28,423,912 bytes；SHA-256 `128ED0B5D5E67BD9A30C8EA8A3AD7FFF748C7EE5716B129F098B87D1630792E6`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.55.apk`。
- Release（v1.23.56）：`com.writer.assistant`，versionName `1.23.56`，versionCode `113`，仅 `arm64-v8a`，28,425,420 bytes；SHA-256 `B210A02DE87EB81F7601055B4812D3EBB6A7DA06B9EA96815D628CED2EC532BD`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 11,993,992 bytes，SHA-256 `E4DD8DE1…F7E7F3A79C`（与 1.23.54/55 均不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.56.apk`。含点选切换的按压态水膜 + 静息不挂滤镜。
- Release（v1.23.57）：`com.writer.assistant`，versionName `1.23.57`，versionCode `114`，仅 `arm64-v8a`，28,422,352 bytes；SHA-256 `BE1B8F51CECC99DC5FF172A04AB0D0AB6C14721501EC7218FD27C1BF0DE24145`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.57.apk`。含：水滴去掉边缘彩色、顶部模糊带取样减半、玻璃去冗余 lens 趟、书源搜索。
- Release（v1.23.58）：`com.writer.assistant`，versionName `1.23.58`，versionCode `115`，仅 `arm64-v8a`，28,487,888 bytes；SHA-256 `2B465393DEAEAC3BF193A4B51F236B1CBC0A55B54DECFF75F7511B225EEA4380`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.58.apk`。含：仿真卷曲页底色（修串页）、纸背不透明、字数筛选（纯数字解析 + 已下载章节兜底）、封面解码闸门、听书胶囊去玻璃。
- Release（v1.23.59）：`com.writer.assistant`，versionName `1.23.59`，versionCode `116`，仅 `arm64-v8a`，28,487,884 bytes；SHA-256 `571FA4CC71D70D59F40F04A83F567358C855FEA50F576AA0CC5D55BE1C1A7B0C`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.59.apk`。含：AI 助手下移、AI 输入框键盘避让、平板双窗格设置页。
- Release（v1.23.60）：`com.writer.assistant`，versionName `1.23.60`，versionCode `117`，仅 `arm64-v8a`，28,487,884 bytes；SHA-256 `ED0B6E4EB67DDFCA2F3073CA45F3BE2B51FDAE0D2724BA37D8216EFA012811B2`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,059,528 bytes、CRC32 与 1.23.59 不同（确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.60.apk`。含：双窗格只在平板横屏启用、左栏行高 58/字 16、左栏底部版本行、项目交接文档。
- Release（v1.23.85）：`com.writer.assistant`，versionName `1.23.85`，versionCode `142`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `F8C28E5810FEF6788787A2AD231F1B469D99CFC25CBCB510BB8B5AE322DA6418`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `1C4D81D3…1A57E844`（与 1.23.84 的 `546FC8EF…756C3620` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.85.apk`。含：文献下载停滞检测（25s 不再干等 10 分钟）、进度显示已下载字节与阶段、长目录懒建。
- Release（v1.23.86）：`com.writer.assistant`，versionName `1.23.86`，versionCode `143`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `8CA6F17CCB82E16A5946A6EB8233A93B13DF37BFA9EF66DCE4AE6A0D1D55104F`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `EB7D8023…E85655`（与 1.23.85 的 `1C4D81D3…1A57E844` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.86.apk`。含：书架反查 `shelfItemForKey` / `find` / `contains` 三处 O(N) 线性扫描改惰性索引表（O(1)）、下载页长分组（>12 章）展开改懒建、书签页按 `Book.id` 反查走索引。
- Release（v1.23.87）：`com.writer.assistant`，versionName `1.23.87`，versionCode `144`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `E30F1B32950ECEA3DFEEAA2869D5DFBC534E34DD5EDF82F697AF7056FFAA273F`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `E1305FE0…F69FD3BA`（与 1.23.86 的 `EB7D8023…E85655` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.87.apk`。含：启动书架检查由「每本立刻 notify」改整轮静默+收尾一次通知（书架不再被重建二三十遍）、设置页整页重建并进 400ms 防抖、设置页缓存统计补算图片章 PNG 且漏算/卡死修掉、下载管理页四趟目录 IO 串行改并发。
- Release（v1.23.88）：`com.writer.assistant`，versionName `1.23.88`，versionCode `145`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `82CEB50AA6A1B7E5D30CB916169DAA40901026A66A84D393D6ED8D17A81886F4`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `DC7E47A5…09BE2220CA4`（与 1.23.87 的 `E1305FE0…F69FD3BA` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.88.apk`。含：封面 `peek()` 快路径补占解码名额（原来十几张绕过闸门同帧解码是掉帧主因）、预取 `precacheImage` 走闸门且等待由 40ms 轮询改事件驱动（`activeNotifier`）、删掉「屏幕在解码就整条让位」的硬闸改由名额互斥、每个书架格子套 `RepaintBoundary`（一屏多格封面陆续落地时只刷一格）。
- Release（v1.23.89）：`com.writer.assistant`，versionName `1.23.89`，versionCode `146`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `8A779F2051DBEF081E1E50C25E07610A68778AA4EB8ABD246F8F79A67C090FA7`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `0BA9CD47…B9526263`（与 1.23.88 的 `DC7E47A5…09BE2220CA4` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.89.apk`。含：详情页简介解析（`_plainIntro` 8 个正则提顶层 + 结果缓存，1200 字一次省下约 106µs）、倒序目录 `reversed.toList()` 记忆化、标签正则提顶层、漫画整本缓存进度由「每话一次整页 setState」改 100ms 节流。
- Release（v1.23.90）：`com.writer.assistant`，versionName `1.23.90`，versionCode `147`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `e64678a9ebe3385afb3d4ac382e84f364f64d8e1ba4f85294fec49c3661c521a`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `b347f281…50b760db`（与 1.23.89 的 `0BA9CD47…B9526263` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.90.apk`。含：`state.json` 的 `jsonEncode` 搬进后台 isolate（455 KB / 5.2ms 不再占一帧 31%）、漫画详情页首帧按 brief 摆骨架让封面 Hero 进场动画生效（原来 push 第一帧整页转圈、Hero 不在树里配不上对）。
- Release（v1.23.91）：`com.writer.assistant`，versionName `1.23.91`，versionCode `148`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `b595b725a0f9da188c4e434341d9d7f61745d404b5c3cc7de28a045b60acd961`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `3a9adc5d…422103d`（与 1.23.90 的 `b347f281…50b760db` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.91.apk`。含：书架日期解析缓存（`_ShelfDateSpec`）+ `_shelfDateMs` 整数运算（避开 `DateTime.subtract` 每次约 24µs 的本地时区查询）+ 排序改位置下标不再取 `Book.id` 拼接串 —— `arrangeShelf(updated)` 14.3ms→0.73ms（19.6×）、角标统计 18.6ms→0.27ms（67.8×）。
- Release（v1.23.92）：`com.writer.assistant`，versionName `1.23.92`，versionCode `149`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `914ba535f5f6c2a94d61e88ac9d310cb8b1a2b2c5e324cf1a5b09f39190f9819`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `9971cedd…2973afc8e`（与 1.23.91 的 `3a9adc5d…422103d` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.92.apk`。含：换章不再整章切两遍句（`spokenTitlePrepended` 判标题不切整章 + 单遍累加；普通阅读根本不再建 `_segStarts`，听书才建）—— 听书换章省约 50%、普通换章该开销归零；书架 `arrangeShelf` 无字数筛选时不再逐本求值 `fallbackWan`（省约 100µs/屏）。
- Release（v1.23.93）：`com.writer.assistant`，versionName `1.23.93`，versionCode `150`，仅 `arm64-v8a`，28,554,860 bytes；SHA-256 `46892899e3320644a23775bd145df8fd4fa48ff40b84a2ff12377cc4275af88c`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,125,064 bytes，SHA-256 `9b476786fa517554140840a31b6334aaaff6a978369f10e1128ff414fac2269c`（与 1.23.92 的 `9971cedd…2973afc8e` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.93.apk`。含：小说封面进入/退出 Hero 动画全面打通——`DetailPage` 首帧按 `widget.book` 摆骨架（封面 Hero 首帧落在 92×128，不再整页转圈导致 push 第一帧配不上对）、`BookRow` 可选 `heroTag`（搜书列表 62×86 → 详情 92×128 放大飞行）、探索推荐页小说 + 漫画卡片包 Hero（带 `recommend:` 前缀避开首页 PageView 同 tag 冲突），尺寸差异由 Hero 自带 Rect 插值做放大/缩小。
- Release（v1.23.94）：`com.writer.assistant`，versionName `1.23.94`，versionCode `151`，仅 `arm64-v8a`，28,620,396 bytes；SHA-256 `691a728e34624bb5f6904cb8ab406af599e8e394fdea24aa5b0656885610e2c5`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `3963d6625e6a7de4e8b99dcf8558fcd78a36bc33e488522f402fdd507de912d5`（与 1.23.93 的 `9b476786…26f9c` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.94.apk`。含：`ShelfFilter.hit` 的 `addedDays` 分支（v1.23.91 漏网之鱼）改毫秒整数相减，400 本 12.8ms→4.4µs（≈2900×，筛选面板每点一下不再卡）；`normalizeBookText` 三遍扫描融合成单遍 runes + 手写分隔符 switch + 8192 缓存，单串 2.67µs→0.41µs（6.5×），`relevanceOf × 400` 2.11ms→0.46ms（搜索框每敲一个字省下的时间）。
- Release（v1.23.95）：`com.writer.assistant`，versionName `1.23.95`，versionCode `152`，仅 `arm64-v8a`，28,620,396 bytes；SHA-256 `948ed8e826ce6219fb3ed3e4d131773bf9c37191be76f849cf090cdfe745a476`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `51eefc84d319bd82fddebf1c934f328297a512381a23412a17bc03b3df3e0315`（与 1.23.94 的 `3963d662…12d5` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.95.apk`。含：封面飞行落地不再闪——`Cover.didUpdateWidget` 换 url 时不再清 `_bytes`（详情页 `loadBookInfo` 会用书源规则换成另一个封面地址，清空正好闪在 Hero 落地那一帧），新地址取不到字节也保住旧图；占位块改两态，有 url 只画底色、无 url 才写书名首字（修「所有封面都先闪一个单字」）。
- Release（v1.23.96）：`com.writer.assistant`，versionName `1.23.96`，versionCode `153`，仅 `arm64-v8a`，28,620,396 bytes；SHA-256 `ca20587ad649585a16066c23a49d497898ef04bbfd60b54d3167ba06192ef3d0`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `6c2ea387a06eb34a55f3267bfc0d6cea8d987a60102bf4e1e67137154672c98a`（与 1.23.95 的 `51eefc84…3e0315` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.96.apk`。含：Hero 飞行帧里的那次封面解码挪到点击帧——`prefetchHeroCover` 用列表里现成的字节按详情页档位（小说 92dp→288、漫画 104dp→320）预解，`imageCache` key 对齐，飞行全程零解码；内存无字节 / 空 url / 名额满都直接放弃，不抢可见封面的名额。

- Release（v1.24.9）：`com.writer.assistant`，versionName `1.24.9`，versionCode `167`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `a894c25c081e3127444f8585a4561cf7f9b933e7b613c57918aaf9ee117fa1c5`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `a4a9be62bbd830b9b970dfed3deea7eb5ff893e2f5b0d1cc6ce2a8448f7f93b9`（与 1.24.8 的 `e70a4d7d…` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.24.9.apk`（应用内 `lib/core/version.dart` = `1.24.9`）。含：**封面「滚动期降质量、停手再上高清」** —— 新增 `coverScrollDecodeWidth`（比正式档低一档）；`Cover` 两档切换 （`_tier`/`_atFull`/`_promote`），滚动中草稿档、停手后经 `CoverDecodeGate` 分帧升到正式档；已升档的封面往回滚不降档。探针实测：滚动期解 288（草稿档）、停手解 320（正式档）；新增 `test/cover_draft_tier_test.dart` 2 条并双向反向验证。
- Release（v1.24.8）：`com.writer.assistant`，versionName `1.24.8`，versionCode `166`，仅 `arm64-v8a`，27,959,768 bytes；SHA-256 `a5b88c03fa513c4b2d9d6ed2dcded2065cf8cb7fb6fd558c7eceddb5383af217`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `e70a4d7df3316c4b55dfb6cf554ce7b8fd5c9bfcc9788e3ba4c1bdc3ebf7eff1`（与 1.24.7 的 `ff0c61d8…3633fb` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.24.8.apk`（应用内 `lib/core/version.dart` = `1.24.8`）。含：**书架滑动「大检查」真凶** —— `Cover._pendingBytes` 过渡帧用裸 `Image.memory`（无 `cacheWidth`）按**原图全尺寸**解码；而它的触发条件正是「滚动期没抢到 2 个解码名额」，等于一边滚一边每格全尺寸解码、还把全尺寸位图塞进 imageCache。补上 `cacheWidth: coverDecodeWidth(w,dpr)` 后：探针实测滚动 12 步全尺寸解码 3→0、并按格宽解 0→3；同一张图「过渡帧+正式帧」由解 2 次降到 1 次（同 `ResizeImage` key 命中）。新增 `test/cover_pending_decode_test.dart` 2 条并反向验证。同一轮还对照了 Legado(47.3k★)/Mihon/Coil 的列表图片管线（固定宽高比 + 显式 size 解码 + 无 crossfade + 离屏取消），本项目其余三项早已满足；`Ios27Radii.clipper` 经查 `shouldReclip` 靠值相等判定不会每帧 rebuild，按「不瞎优化」不动。
- Release（v1.24.7）：`com.writer.assistant`，versionName `1.24.7`，versionCode `165`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `24b0a92cadc069833f7b560fec783039f3e540edac0b0516d0641ae4e3835c24`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `ff0c61d82b62f94321a5d12d6b2b48d2d7fd088a1ea7c40d2c40c349ed3633fb`（与 1.24.6 的 `c3ea7642…6adb` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.7.apk`（应用内 `lib/core/version.dart` = `1.24.7`）。含：**「不瞎优化」审计后只落一处真修复** —— `CoverStore` 内存淘汰由「条数 300 硬线」改为**只按字节上限**（`memMax` 300→1000 仅诊断），根治「重读盘换新 `Uint8List` 实例 → `MemoryImage` key 变 → imageCache 命中不了 → 重解码」；配套全局 `imageCache` 上限抬到 `1000 张 / 128MB`（`main.dart`）；`_FreshBadge` 去 `BoxShadow`（每帧 mask blur 离屏）。审计排除了 `cacheExtent` / `_warmAhead` / `_ShelfCell.build` 三个假热点（均按实测数据不动）。
- Release（v1.24.6）：`com.writer.assistant`，versionName `1.24.6`，versionCode `164`，仅 `arm64-v8a`，27,959,768 bytes；SHA-256 `561c323b218d31a488d2587eb91379a9933d48cfe4eb89f7f1027ebd963ca35d`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `c3ea76423318bc475c3f3d2e0648bacb15e7b25ce07a4ff502b4fab5e0746adb`（与 1.24.5 的 `d49bf305…1646a5` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.6.apk`（应用内 `lib/core/version.dart` = `1.24.6`）。含：**撤销 v1.24.1 的「滚动期 / 切后台挂起玻璃」**（用户判定误判：卡是封面加载逻辑不是模糊，删特效割裂）—— `GlassQuality` 只留 `advanced`/`revision`/`setAdvanced`，`GlassSurface`/`ProgressiveBlurBand`/`IosGlass`/`Dock` 四处判据还原为无条件下模糊，`main.dart` 删 `didChangeAppLifecycleState` 的 `setBackground`（退后台也保留 Dock 模糊），`shelf_page` 的 `_onShelfScroll`/`dispose` 不再动 `GlassQuality`；**书架 delegate 三处去 `AutomaticKeepAlive`**（列表 / 网格 / `_kindBar` 横向 `ListView`），每格少两个 `StatefulWidget` + 一个 `NotificationListener`，`RepaintBoundary` 保留。
- Release（v1.24.5）：`com.writer.assistant`，versionName `1.24.5`，versionCode `163`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `fa5d909358cb58a5f17bf280ec5f431ba9adf421d88e68c42cfb45619344dda5`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `d49bf30564f774279a6044ca4d153631b27a21f5079a223b32ef7baf501646a5`（与 1.24.4 的 `5aac1222…e58b11` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.24.5.apk`（应用内 `lib/core/version.dart` = `1.24.5`）。含：**`Pressable` 弹簧控制器按下才建** —— `_IosPressableState` 原来 `late final AnimationController.unbounded(vsync: this)` 在字段初始化即无条件建 `Ticker` + 常驻 `AnimatedBuilder`，`Pressable` 全仓 122 处、书架一屏 20+ 格每格一个；改为 `AnimationController? _scale` 懒建，没按过时 build 直出 child、不挂 `AnimatedBuilder`，`_to(1.0)` 前不建。按压手感与松手回弹不变。
- Release（v1.24.4）：`com.writer.assistant`，versionName `1.24.4`，versionCode `162`，仅 `arm64-v8a`，27,959,768 bytes；SHA-256 `2e6ecc675cf8107ac0963687ac6b61ebb707ad5f9936e9e67dd88d9df5eeecc0`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `5aac1222678d34151a7707ecf323d1b0ce60141bfc225ba5ad52308353e58b11`（与 1.24.3 的 `00915fbd…28246b` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.24.4.apk`（应用内 `lib/core/version.dart` = `1.24.4`）。含：**书架进度条零控制器** —— 新增 `_FlatProgress`（两个 `ColoredBox` + `FractionallySizedBox`，无 State），替换网格格（`height 2.5`）与续读卡（`height 4`）两处 `LinearProgressIndicator`；后者每个实例都在 `initState` 无条件建 `AnimationController` + 注册 `Ticker`（确定态仅 `stop()`，`_buildIndicator` 也不包 `AnimatedBuilder`），一屏 20+ 格即 20+ 闲置控制器，滚动时随单元格反复建/销毁。外观与外层 `ClipRRect` 不变。
- Release（v1.24.3）：`com.writer.assistant`，versionName `1.24.3`，versionCode `161`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `a3b2a754f07604c873166e101c9eaafbed288c60a18abc12078a0b8a12427a23`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `00915fbdc0bd6a89a8c9438b12765c9ac0f4aaf27db58d5714bc6365ef28246b`（与 1.24.2 的 `da24b4ea…49d2ae` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.3.apk`（应用内 `lib/core/version.dart` = `1.24.3`）。含：**书架整页渲染缓存** —— 把上一次 build 出的整棵 `PageChrome` 留住，下一帧比「渲染指纹」（视图条件串 + 书单逐位 `identical` + 主题 revision + MediaQuery 尺寸/内边距/DPR/文字缩放 + `_checking`），一字不差就直接返回**同一个 widget 实例**，`updateChild` 见同一对象即整棵子树零 build。阅读页 260ms 一次、书架看不见时的进度回写通知不再把整页重建成一遍。`GlassQuality.revision` 故意不进指纹（模糊带自身订阅）。

- Release（v1.23.99）：`com.writer.assistant`，versionName `1.23.99`，versionCode `156`，仅 `arm64-v8a`，28,620,476 bytes；SHA-256 `2dbd06e4713c7efe5ab3e6968cad8547672214c710eb1d42547e6abec41182f0`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `0d0924b5beec4ddffc40a00b729960adf264ef880e18a9349daeb12b5bfd926b`（与 1.23.98 的 `3c923c49…e214f5` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.23.99.apk`。含：① Dock 底距回 demo 的 8dp（`bottomInsetOf` 78→74）；② 果冻膨胀量再放大 1/4（`pressedScale 1.392857 → 1.741071`，整倍率 ×1.25，水滴最大 78→97.5dp、上下各溢出 16.75dp）；③ 封面一步到位 —— 加载中只画底色、确认取不到才写书名首字（`_missed`），启动后 900ms 预热前 60 本封面字节并回源补最多 8 本失效地址（新增 `lib/data/cover_warm.dart`），书架预取拆成「滚动期取字节 / 停稳后解码」两段且范围 3 行→6 行。
- Release（v1.23.100）：`com.writer.assistant`，versionName `1.23.100`，versionCode `157`，仅 `arm64-v8a`，27,959,776 bytes；SHA-256 `6b6adb6b254a5a1f01fb2c19c1fc2666576af1fd46f965df64777eaac0e77bb3`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `364147eaad6d7b5ca743027a31dbb3c9436c8f5ba6de03f92920ec3548204ad4`（与前两版均不同，确认新代码进包；包内 `assets/flutter_assets/shaders/glass_realtime.frag` 32,088 B）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.23.100.apk`。含：① Dock 容器折射修坐标系（`uOrigin/uLens`，此前写死的 `refractionHeight = 24` 全程 pass-through，只有白色模糊）；② 折射跟着按压缩放一起变厚（`lensScale`）；③ 所有折射只在「高级材质」开启后生效（选择器两层 + 图标挖洞）；④ 果冻口径回「形变量只作用在超出 1 的部分」，1.23.99 的形变量再 ×1.1 = `1.540179`（水滴 86.25dp / 上下各溢出 11.125dp）。
- Release（v1.24.0）：`com.writer.assistant`，versionName `1.24.0`，versionCode `158`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `0140ecfcf7593f90499aba7da737cfdf83bb6414d1e59438b47cadd78c058dff`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `ee2342d1ec25a7583c6c57b76e16cce04be1d5aec3ab9f8b13cd0f413af3def7`（与 1.23.100 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.0.apk`。含：书架封面「只取一次图、一直留在书架」——`CoverStore.pin` 钉住书架封面不被磁盘 LRU 淘汰、`hasDisk` 让 cover_warm 冷启动不再为已有图的书联网重抓、`diskPeek` 让 prefetchHeroCover 冷启动预解、磁盘预算 64→160MB；详情页 `updateBookMeta` 守住已有封面不被书源重新解析的地址覆盖（返回书架不再整屏重取图），详情页 `_load` 沿用飞进来的封面地址（落地不换图不闪），书架 `_open` 补上 `prefetchHeroCover`。
- Release（v1.24.1）：`com.writer.assistant`，versionName `1.24.1`，versionCode `159`，仅 `arm64-v8a`，27,959,772 bytes；SHA-256 `5e8ba09a9ef88df9a8eb29ab2cdbba06e93144f740e867540b229b77a0255875`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `9c54491b5fb4e320c2913390349b487ff26da766d635eed0618d31d067d3ba32`（与 1.24.0 的 `ee2342d1…f3def7` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.1.apk`（应用内 `lib/core/version.dart` = `1.24.1`）。含：书架滑动跟手三件套 —— ① 滚动期玻璃降级（新增 `GlassQuality.scrolling` 第二档，`suspended` 一并挂起顶部渐进模糊带与 Dock 折射，滚停恢复）；② `Cover.cellWidth` 让每格不再挂 `LayoutBuilder`（滚动期省掉一屏 20 次布局回调，节点可参与 layout 缓存）；③ `AppleSquircleBorder._path` 路径记忆化（同 rect 同半径返回同一 Path，滚动期零 `math.pow`）。
- Release（v1.24.2）：`com.writer.assistant`，versionName `1.24.2`，versionCode `160`，仅 `arm64-v8a`，27,959,768 bytes；SHA-256 `edbc44c5ce511bb7d3513de7e03f6a26da8d89ae28f4f35c58a39e520a5ddc8e`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `da24b4eab9a81897c44c635794556ac5c0ba0ecfc1a8f4c9aa9b353f0249d2ae`（与 1.24.1 的 `9c54491b…d3ba32` 不同，确认新代码进包）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.24.2.apk`（应用内 `lib/core/version.dart` = `1.24.2`）。含：① `_arrangeCached` 缓存书架排序/筛选结果（视图条件指纹 + 书单逐位 `identical` 快照，`ShelfItem` 不可变 ⇒ 全 identical ≡ 没动过），阅读页 260ms 一次的通知不再让书架重排几百本；② **修 `findChildIndexCallback` 一直失效**（网格格子把稳定 key 挂在里层、外面套裸 `RepaintBoundary`，delegate 读 `child.key` 拿到 null → 回调一次没发过 → element 按位置复用 → 封面复用到别的书上、每格重取图），key 提最外层并删掉重复的 `RepaintBoundary`；③ `_warmAhead` 从每格一遍降到每行一遍；④ `Cover` 占位块分支也用 `cellWidth` 免掉 `LayoutBuilder`；⑤ `pin` 复用同一套快照判据，书单没动就跳过。
- Release（v1.23.98）：`com.writer.assistant`，versionName `1.23.98`，versionCode `155`，仅 `arm64-v8a`，28,620,476 bytes；SHA-256 `74c8c57133b370b380a052079998505db6441da0faba04b07a58fccbce22a378`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `3c923c4993f033c2e75d6f0cda4083bd377662b92f68e501607218461ae214f5`（与 1.23.97 的 `93d02771…1a636` 不同，确认新代码进包，其中 `shaders/glass_highlight.frag` 已重编）。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.98.apk`。含：Dock 宽度改为 demo 的内容定宽（4×76+8=312dp，只占屏宽约 24%，不再拉满屏宽−32）、几何/图标/字号/容器与滑块光学全部回 demo 原值、甩动形变 clamp 回 0.2/0.2、`glass_highlight.frag` 修 NaN（高光整块偶发消失或发白）。
- Release（v1.23.97）：`com.writer.assistant`，versionName `1.23.97`，versionCode `154`，仅 `arm64-v8a`，28,620,396 bytes；SHA-256 `34a66268f60356de2c339575dbf4d46a3e89d68c552ab658c773b65702f4ab06`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`；`libapp.so` 12,190,600 bytes，SHA-256 `93d027718475be205bd812cf42cf01a91ef9984eb23dcd909c4cbb212ac1d636`（与 1.23.96 的 `6c2ea387…672c98a` 不同，确认新代码进包）。产物 `D://NovelApp//耄耋阅读-Glasmio-arm64-v1.23.97.apk`。含：① Hero 飞行载体改画裸 `MemoryImage`（不带 `cacheWidth`），两侧共用同一个 `imageCache` 条目，落地那帧不再现解 288 档，修「动画到了又闪一下」；② `Cover` 在内存有字节但没抢到解码名额时画过渡图，永不退回灰块；③ Dock 全部几何 ×14/15，Dock 底边留白 8→16dp，`bottomInsetOf` 72→70→78 跟随栏高。
- Release（v1.23.61）：`com.writer.assistant`，versionName `1.23.61`，versionCode `118`，仅 `arm64-v8a`，28,487,884 bytes；SHA-256 `2881B2F79E7D333BCBE193774A96E77A55E08B8CBFBC07EE201D416A02C5F264`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.61.apk`。含：Dock 四页签改为书架 / 探索 / 搜索 / 设置，图标换 demo 的 Material filled/outlined 双份。
- Release（v1.23.65）：`com.writer.assistant`，versionName `1.23.65`，versionCode `122`，仅 `arm64-v8a`，28,489,380 bytes；SHA-256 `DA352CFE290B1F4E5E982B2D3042A45BE44B1295EC1858F6F13A1F006BF9251F`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.65.apk`。含：折射位移回到 1.23.26 的 `-14p` 向内、色散改成整圈虹边、手指高光挪到水滴之上（去掉灰白亮斑）。
- Release（v1.23.64）：`com.writer.assistant`，versionName `1.23.64`，versionCode `121`，仅 `arm64-v8a`，28,489,348 bytes；SHA-256 `D405A775CE93CF91AD0D725A6C3FE3373A98646754E5B80B61F9AEE77E9290CB`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.64.apk`。含：浅色按住态水滴表面色 3% 黑 → 3% 白（`DockGlass.fill` 按主题分叉），其余沿用 1.23.63。
- Release（v1.23.63）：`com.writer.assistant`，versionName `1.23.63`，versionCode `120`，仅 `arm64-v8a`，28,489,348 bytes；SHA-256 `BE1956907772601ACD7DD41E04BC2AF56A148B50F4D247D481497B5004A75958`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.63.apk`。含：Dock 光学换回 v1.23.26（blur8 + 45° 轮廓光 + GlassGlow / 10-14-0.167-p 七通道水膜），采样源改实时 backdrop，水滴里能看到底下内容被折射；形状、排版、图标、尺寸、位置保持 1.23.62。
- Release（v1.23.62）：`com.writer.assistant`，versionName `1.23.62`，versionCode `119`，仅 `arm64-v8a`，28,489,348 bytes；SHA-256 `E0B482596463BE257C4FADB360BCA64CE80D23B7FE7FCC7EE3CECBE182100708`；签名 SHA-256 不变 `ac1ccc8f…fa1f3`。产物 `D:\NovelApp\耄耋阅读-Glasmio-arm64-v1.23.62.apk`。含：Dock 按 demo 六层玻璃链全量重写（64/56、容器 lens24、滑块真实 backdrop 折射 + 7 通道色散、双层玻璃、倾角双峰高光），删掉抓图挖洞近似版。
- 签名：`CN=Maodie Reading`，SHA-256 `ac1ccc8fa21f837cfb4266a02d96c3b148e4068ba795b84f4b7c261f399fa1f3`。
- 本轮订阅体检：MTV 12 ok、MiniSync 2 ok、破冰 1 ok，三舞313 抽样 150 条 4 ok，其余包 0 ok；轻小说 6 个单源包全 dead/empty，墨记 0 ok。订阅默认打开列表只放实测通过地址（去重后 10 条），另把三舞抽样 4 条并入扩展源默认开；全量 3907 抽样未跑完，两个超大包默认关闭。

## 5. 打包命令

### Windows cmd

```bat
cd /d D:\NovelApp
set JAVA_HOME=D:\KazumiDev\jdk\jdk-17.0.20.1+1
set GRADLE_USER_HOME=D:\KazumiDev\gradle-home
set PUB_CACHE=D:\KazumiDev\pub-cache
set PATH=D:\KazumiDev\flutter\bin;%PATH%

flutter test --no-pub
cd android
gradlew.bat assembleRelease -I D:\KazumiDev\glasmio-offline.gradle -Ptarget-platform=android-arm64 -Parm64Only
```

### Git Bash

```bash
cd /d/NovelApp
export JAVA_HOME=/d/KazumiDev/jdk/jdk-17.0.20.1+1
export GRADLE_USER_HOME=/d/KazumiDev/gradle-home
export PUB_CACHE=/d/KazumiDev/pub-cache
export PATH=/d/KazumiDev/flutter/bin:$PATH

flutter test --no-pub
cd android
./gradlew assembleRelease -I /d/KazumiDev/glasmio-offline.gradle -Ptarget-platform=android-arm64 -Parm64Only
```

产物：`D:\NovelApp\build\app\outputs\flutter-apk\app-release.apk`（Gradle 已在构建内完成签名）。

### 手动校验

```bat
"%LOCALAPPDATA%\Android\Sdk\build-tools\36.0.0\apksigner.bat" verify --print-certs app-release.apk
"%LOCALAPPDATA%\Android\Sdk\build-tools\36.0.0\aapt2.exe" dump badging app-release.apk
```

要三 ABI 包时去掉 `-Parm64Only`，并把 `-Ptarget-platform` 改成 `android-arm,android-arm64,android-x64`。

## 6. 关键坑点

1. `android/app/build.gradle.kts` 的 `abiFilters` 只在 `-Parm64Only` 时清空重设；不加参数会沿用默认 ABI，包体会变大。
2. `flutter build apk` 走默认 Gradle 渠道容易卡在依赖下载；本机用 `gradlew assembleRelease -I glasmio-offline.gradle`，init 脚本强制 AGP 9.1.0 / Kotlin 2.2.21 并走阿里云镜像。
3. `android/build.gradle.kts` 的 `allprojects` 首位必须保留 jitpack，否则 Glasmio 相关依赖解析失败。
4. Release 签名依赖 `android/key.properties`；若被改名成 `key.properties.maodie.bak` 会退回 debug 签名，升级安装时签名冲突。
5. `IosGlass` 同时用 `BackdropFilter` 与 `RepaintBoundary` 时，父层如果裁剪会把模糊采样截断，表现为胶囊边缘发黑；导航条不要放进 `ClipRRect`。
6. `IosSegmented` 的选中块必须用 `Positioned.fill` 撑满，直接放进非定位 `Stack` 会得到 0 尺寸，表现为「只有灰底没有白胶囊」。
7. 自绘 `StadiumBorder` 不能靠 `ShapeDecoration.side` 传边线，边线要写进 `StadiumBorder(side: ...)`。
8. 悬浮导航会压住列表最后一行；页面根节点必须预留 `78 + safeBottom`，不要只给 `Scaffold` 加 `bottomNavigationBar`。
9. 字体子集化后缺字会回退系统字体，字形会混排；新增文案后要重跑子集脚本。
10. 模拟器调试若临时加 `EnableImpeller=false`，发版前必须删掉；本版已移除。
11. `BackdropFilter` 的水滴**静息时也不要挂着**：只把 uniform 填 0 让它「原样采样」，切换页签之后 Dock 上会留下一格没被重跑滤镜的模糊残影。判据用 `DockLensPainter.drawsAt(press)`，false 就直接返回胶囊本体。
12. 想抓「点选切换的途中帧」只能把切换弹簧临时放慢（`_spring(1, 40)`）再 `adb exec-out screencap` 连拍 —— 生产值 260ms 的行程，`input tap` + 截图的 ~0.35s 延迟永远落在动画之后。拍完记得改回 260。

## 7. 闪退排查表

| 现象 | 优先排查 | 处理 |
| --- | --- | --- |
| 启动即退，logcat 有 `ClassNotFoundException` | 包名 / MainActivity 路径 | 确认 `com.writer.assistant/.MainActivity` 与 Manifest 一致 |
| 启动白屏 3 秒以上 | `libapp.so` 与 ABI 不匹配 | `aapt2 dump badging` 确认 `native-code` 含目标 ABI |
| 首帧渲染后黑屏 | Impeller 与模拟器 GPU 不兼容 | 真机验证；模拟器可临时关 Impeller，但不要带进正式包 |
| 点击页签闪退 | 路由索引越界 | `_go()` 的 0/2/3 映射与 `_GlasmioTabStack` 子页数量必须一致 |
| 搜索页白屏 | `GlasmioSearchBar` 控制器被提前 dispose | 控制器跟随页面 State 生命周期 |
| 列表滚动到底被遮挡 | 少加底部留白 | 根节点补 `78 + MediaQuery.padding.bottom` |
| 弹层圆角变直角 | `popupMenuTheme` 未生效 | 确认 `AppTheme.build()` 已挂到 `MaterialApp.theme` |
| 按钮文字被截断 | 固定宽度小于内容 | 用内容宽度 + `minimumSize`，不要写死 `SizedBox.width` |
| 安装报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE` | 签名不一致 | 卸载旧包，或统一用 `key.properties` 的 Maodie 签名 |
| 真机动画卡顿 | 大面积 `BackdropFilter` | 只给悬浮条 / 弹层开模糊，列表卡片用半透明纯色 |

## 8. 回滚

```bat
xcopy /E /I /Y D:\NovelApp\.design-backup\20261127-glasmio-components\* D:\NovelApp\lib\
xcopy /E /I /Y D:\NovelApp\.design-backup\20261127-font-subset\* D:\NovelApp\
```

回滚后重跑 `flutter pub get` 与 `flutter test --no-pub`。

---

## 2.113 v1.26.41：真字重 / 简繁双向字形 / 听书一点就念

来源：上一轮结尾留下的 P0（`iOS27风格与Bug分析.md` 第一条「六处字重是合成假粗体」），
加用户这一轮的四条要求：听书默认开念、繁体显示开关、搜书实测、先清遗留。

### 一、字重：为什么是 400 / 500 / 600 / 700 四条，却只有三个文件
华为只发 Thin / Light / Regular / Medium / Bold / Black 六档，**没有 SemiBold**。
现在的声明是：

```
400 Regular.ttf
500 Medium.ttf
600 Medium.ttf   ← 同一个文件，两个 weight
700 Bold.ttf
```

Skia 的字重匹配规则是「请求 ≥ 500 时先向上找最近的」。所以：
- w500（`button`）→ 命中 500 的 Medium；
- w600（`headline / section / label`）→ 精确命中登记的 600（同样是 Medium）；
- w700（`largeTitle / title`）→ Bold。

如果只登记 400/500/700，w600 会退到 Bold —— 17 号标题和大标题一样粗，层级就塌了。
Medium 在中文里本来就是「半粗」，正好是 iOS headline 的语义。

### 二、字体子集必须带上繁体字形
字符集从 7859（GB2312 + 应用用字）扩到 12206 = 并上 OpenCC TS/ST 两表的全部字形。
这一步不能省：繁体显示开关一开，正文里立刻出现「臺灣」「裏」「髮」这类字，
不在子集里就是豆腐块。三档各 3.3MB，APK 31.8 → 35.7MB，换掉的是成片缺字。

顺手删了 `assets/fonts/HarmonyOS_Sans_SC_Light.ttf`：8.3MB、git 一直在追踪、
pubspec 从没声明过 —— 纯死重。

### 三、繁简：从「一个开关」改成「一个方向」
旧模型：`t2sEnabled`（默认 false）。关着的时候繁体书原样显繁体 —— 用户要先找到开关才有简体。
新模型：**目标字形**，默认简体。方向判定收敛到 `core/text_variant.dart`：

```dart
final simplified = T2S.convert(raw);
if (!traditional) return simplified;          // 默认：繁→简
if (!identical(simplified, raw)) return raw;  // 原文在繁体侧，已是目标，原样
return S2T.convert(raw);                      // 简体原文 → 繁
```

用 T2S 当探针最便宜：它命中说明原文至少含繁体字，没命中才说明这是简体原文。
纯简体章只多付一次线性扫（5000 字约 0.6ms）。

`_applyT2S` / `_onT2SToggled` / `_t2sActive` 一并改名 `_applyVariant` / `_onVariantToggled` /
`_variantActive`，语义跟着走。

### 四、简→繁词表：整表 4.9 万条是错的
`STPhrases.txt` 有 49286 条，全搬进客户端是 700KB 常量，而且绝大多数是冗余：
「一偿宿愿:一償宿願」这种单字直译就能得到同样结果。真正需要的是**例外** ——
单字首候选会译错、必须靠词组纠正的那 9823 条（「头发」→ 單字「头發」/ 词组「頭髮」，
「皇后」锁定成「皇后」而不是「皇後」）。

产物 = 4012 条单字（取首候选）+ 9823 条例外词组，223KB，语料输出与整表一致。
生成脚本 `tool/gen_s2t.py` 里 `baseline(key) != want` 这一行就是筛选条件。

引擎抽到 `core/han_map.dart`，`T2S` / `S2T` 各持一个实例；`t2s.dart` 从 212 行缩到 30 行，
对外 API 没动，原有 18 条测试全绿。

### 五、听书：点「听书」就是要听，不该再点一次播放
`_openListen()` 打开面板后直接调 `_onListenToggle()`，但**不打断当前会话**：
`_sessionMine && (playing || building)` 时只开面板（用户可能只是想看进度/换章），
其余情况（没在播、或播的是别的书）自动切到本章开念。

### 六、搜书实测：文献源对中文网文无效
「恶役少爷怎么可能会是圣女」打 8 个源的真实结果：

| 源 | 结果 |
|---|---|
| Libgen | 0 条（2.6s） |
| Gutenberg | 25s 超时 |
| Standard Ebooks / arXiv / GitHub | 0 条 |
| Crossref | 20 条**纯噪音**（拿「怎么可能」去匹配学术论文） |

书实际在 **SF 轻小说**（`book.sfacg.com/Novel/730611/`，809 章，VIP，作者漢唐歸來）。
SF 的 App API 能拉目录与正文（`sf_app_api.dart` 带 `SFSecurity` 签名），
但**按书名搜索没打通**：`/novels?title=` / `?novelName=` / `?keyword=` 等 7 个参数名
全部被忽略，一律返回最新更新列表。要补这条链路，得先找到真正的搜索端点
（或抓 SF 网页搜索的 XHR）。

---

## 2.114 v1.26.42：让 AI 自己上网找书、扒书、造书源

来源：用户三轮补充 ——「不是在我给的那堆源里找」「没有下载按钮就直接一章一章阅读扒下来，
自己做一本书，删掉那些广告自我识别正文」「给 AI 更多工具和权限」。

这一版没有新增任何**书源**，加的是**能力**：以前 AI 只能在我预置的几百个源里检索，
源里没有就答「找不到」；现在它能看页面、写规则、把任意站点的书扒成本地整本。

### 一、`web_fetch`：先让它能看见网页

书源规则是「搜索地址 + 四条 CSS 规则」。要凭空给一个陌生站写规则，得先看见 HTML：
搜索结果列表长什么样、书名在哪个 `<a>` 里、站内搜索走哪个 form、翻页参数叫什么。

`assistant/search/page_reader.dart` 把页面压成三样东西：

* `text` —— 去 `script/style/nav/header/footer` 后的正文，块级元素之间补换行。
  超预算时**头 55% + 尾 45%** 各留一段：搜索表单和翻页常压在页面最下面，
  只截头会让 AI 看不见最关键的那块。
* `links` —— 绝对化、去重、带文字的链接（纯图标链接丢弃，它对模型没有信息量）。
* `forms` —— `action` / `method` / 字段名（含空值字段）。

第三样是这版最值钱的部分：**搜索页那个 GET 表单，直接就是 `searchUrl` 的模板**。
`/search?keyword=` + 空值字段 `keyword` → 规则里写 `/search?keyword={{key}}`。

这个工具**常驻**，不受「联网搜索」开关管。理由：它的主用途不是聊天答疑，是找书链路的地基；
而 `web_search`（把关键词发给搜索引擎）仍然只在用户显式打开联网时注册。

### 二、`scrape_book`：没有下载按钮，就一页页读下来

用户的原话就是需求文档。这条链路刻意**不碰书源规则**：

1. **认章节**（`toc_reader.dart`）：中文网文的章节名有极强模式（「第 12 章」「第一百三十回」
   「序章」「番外」）。命中 ≥3 条就只留这些，导航 / 排行 / 推荐位自然掉光；命中不够
   （英文站、或目录名是「1」「2」）退回「同一路径前缀下的一串链接」——目录页的章节链接
   通常同目录。跨站链接一律不收（广告、友情链接）。
2. **识正文**（`article_extractor.dart`）：Readability 的简化版。给候选容器打分
   `文本长度 ×(1−链接密度) ×(1+class 语义分) + 段落数×30`，取最高分。目录页与推荐位
   几乎全是链接，链接密度就把它们排掉了；`content/article/chapter/read/正文` 加分，
   `comment/footer/nav/sidebar/recommend` 减分。
3. **剃广告**：只在**短行**（≤45 字）上匹配「本章未完 / 请点击下一页 / 请记住本站 /
   最新网址 / 一秒记住 / 站名水印」。长句里出现「笔趣阁」是人物在吐槽，不能删——
   这是误杀率最高的一处，用行长把它隔开。另外整段逐字重复（有些站把段落发两遍）只留一次，
   短行重复 >3 次整类丢弃（导航 / 水印）。
4. **入库**：按目录顺序拼 `书名 / 作者 / 第N章 / 正文`，写进
   `filesDir/assistant/scrape/<书名>.txt`，走 `importLocalFile` 落成一本普通本地书 ——
   离线可读，不依赖源站还在不在。

`dry_run=true` 只抓前 3 章并把正文开头和**选中的容器**（`div#content` 这种）返回。
验过再全量：800 章跑几分钟，第 1 章就抽错的话后面 799 章全是废的。

失败兜底写得很直：一章都没抽到 → 「这站可能是 JS 渲染或拦了抓取，换个站」；
抽到不足四成 → 「可能目录分页/反爬，先 dry_run 定位」。**不编书**。

### 三、`source_add` / `source_subscribe` / `source_test`：把源变成可复用资产

`scrape_book` 是一次性的：这本书扒完就完了。要让它成为**可复用的源**，需要能写规则、
落库、试跑：

* `source_add`：Legado 书源 JSON（文本或 URL）→ 落库，默认启用。同址覆盖，所以
  「先写搜索规则试通、再补目录正文规则」是 add 两次，不是两条源。
* `source_subscribe`：上游一个 JSON 包住几百上千条源时走这条（`list/add/sync/remove/recommend`）。
  `add` 立刻拉一次；`enable` 默认 **false** —— 上千条源全开会把之后每次搜索都拖成龟速。
* `source_test`：已导入的源试跑一次搜索，返回命中书名 + 详情页地址。**这是验收环节**：
  规则不试，落库就是一堆搜不出东西的死源。试跑不改开关。

配套：`search_novels` 加 `include_disabled` —— 用户只开了十来个源，库里躺着几百个。
这个参数让 AI 在「肯定有这书」时广撒网，只影响本轮，不改用户任何设置。

### 四、两个书架工具

* `reading_stats`：本数 / 读完 / 在读 / 没翻过 / 总章节 / 类型分布 / 最近在读 5 本。
  用户问「我读了多少」时不用一条条数 `shelf_search`。
* `chapter_locate`：按章号（「第 512 章」「512」）或章名关键词在目录里定位。
  只读已缓存目录（`ensureToc` 不联网）；没缓存就如实说「先点开一次这本书」。

### 五、提示词

`agent.dart` 新增 3.12 / 3.13 两条，把链路写成动作序列：
`web_fetch` 看结构 → `scrape_book` 直接扒（或 `source_add` 造源 → `source_test` 试跑）→
`fetch_novel` 整本。并明确「一站不行就换一站再试，不要只回一句找不到就收工」。

### 六、真机路上验过一次

拿 SF 轻小说的《恶役少爷怎么可能会是圣女？》（`book.sfacg.com/Novel/730611/`）跑了
一遍真实链路：

* 目录页 `MainIndex/` → 认出 **63 章**（页面只渲染这么多，其余靠翻页；
  这种就是该传 `chapter_selector` 的信号），第一条是「序章~撞大运的倒霉蛋」；
* 抓第一章 → 正文容器选中 `div.container`，**11018 字 / 240 段**；
* 抽出来的开头是作者的作前说明，接着就是正文，导航、书评入口、推荐位、
  页脚一个字都没混进来，`请记住本站 / 本章未完 / SF轻小说 / www.` 这类残留全部为 0。

顺带发现并修掉一个真问题：SF 这种站章节名写 `3~术魂契合度`（没有「第X章」），
旧逻辑会走「同前缀兜底」，而目录页里同时挂着整站的新书推荐 —— 结果是把别的书
当章节收进来。现在两条改：章节名正则加「序号+分隔符+标题」分支；同前缀兜底
**命中不过半一律返回空**，宁可让 AI 去要一个选择器，也不拿整站链接凑数。
这两条都有回归测试（`test/toc_reader_test.dart` 11 条）。

---

## 2.115 v1.26.43：三种「不报错的失败」

上一版把「扒书」这条路打通了，但通的是**顺利情况**。这一版补的是三种
**不报错、只出错**的场景——它们都不会让工具返回失败，只会让用户读到后面才发现不对。

### 一、一章被拆成三页：读到一半剧情断了

盗版站为了多刷广告，常把一章切成 `12345_1.html` / `12345_2.html` / `12345_3.html`。
上一版只抓第一页：正文长度正常、段落数正常、`ok=true`，**看不出任何异常**。
用户读到页尾，发现这一章莫名断在半句话上。

判据不能只看链接文字。有大量站点用「下一页」表示**下一章**（真正的分页按钮反而叫
「下一頁»」）。所以两条硬条件：

1. **同模板**：path 去掉数字与 `_ - .` 后必须完全一致（`/1/12345_2.html` 与
   `/1/12345_3.html` 都是 `html`）；
2. **页码严格 +1**：从 query 的 `page/p/pn` 或 path 最后一组数字取页码，必须恰好
   比当前大一。跳号（`_2` → `_5`）一律拒绝——那不是翻页，是跳章。

再加文字过滤：出现 `章回节話话篇集卷` 任何一个字就不拼。

拼接时的跨页重复段只跟**上一段**比。有的站会在第 2 页开头把第 1 页的末段重发一遍，
这种接缝要丢掉；但小说里「他笑了」相隔很远出现两次是正常的，做全局去重会真丢正文。

### 二、目录分页：63 章的书

真实站把 1000 多章切成 `index_1.html` … `index_40.html`。只读第一页，做出来的就是
「63 章的书」——用户读到最后以为作者断更了。

识别两种形态：

* `page-links`：`<a>` 文本是纯数字，或 `<select><option>`（很多盗版站为省流量用下拉跳页）。
  要求**出现过连续两个页码**才认——单本只有一个「2」数字链接的，多半是章名叫「第2章」
  被截成了「2」。
* `next-link`：只有一条「下一页」。顺着走，最多 60 跳，URL 去重防死循环。

有一处判据写反过一次：页码组的「同模板」基准原本取首页，但首页 URL 里常常没有页码
（`/Novel/1/` → `/Novel/1/index_2.html`，模板根本不同），导致识别永远失败。
改成**取页码自己里最小的那个当基准**，让 `index_2/3/…/40` 互相印证。

### 三、增量：连载书每更三章就要重扒 800 章

写入格式本来就是 `章名\n\n正文\n\n`，所以用 `\n章名\n\n` 当锚点就能切回
「章名 → 正文」。同一本书再跑一次：

* 已抓好的章直接复用正文，**不发请求**；
* 只对目录里新增的章发请求；
* 整本重新拼、重新导入（`importLocalFile` 里有 `_dropLocalDuplicates`，同名会覆盖，
  不会多出一本书）。

800 章的更新从几分钟、几百次请求压到几秒。校验从严：任一章锚点找不到、或切出来的
正文不足 100 字，整本缓存直接丢弃、全量重抓——**错位一章的代价是把 A 章正文塞进
B 章位置**，读者看的是错乱剧情。慢一点总比做出一本错书强。

缓存文件名带上 host（`书名@host.txt`）：同一本书在不同站的章节划分完全不同，
共用一个缓存会把 A 站的正文当成 B 站的已有章。

### 四、熔断，与「短目录」的实话

连续 12 章抓不到就停止派发新任务。正常站点不会连错 12 次，这多半是限流或封 UA；
继续打只是把剩下几百章每章等 15 秒超时，用户的电和流量全白烧。单章失败重试一次，
重试前等 700ms（连续失败时立刻重试只会把封禁拖长）。

目录 <120 章且没有任何分页链接时，返回里明说「这一页可能只渲染了一部分（滚动加载），
抓不全」。SF 就是这种：`MainIndex/` 只给 63 章，其余靠 JS 加载——**这不是我们能自动
解决的**，但至少不该让用户以为全书就这么长。

### 五、真实站负向验证

SF（`book.sfacg.com/Novel/730611/MainIndex/`）跑了一遍：

* 目录 63 章、分页判定 `none` —— 正确，它页面里确实没有分页链接；
* 第一章「下一页」判定 `null` —— 正确，SF 一章一页；正文 11018 字 / 240 段，
  与上一版完全一致，说明新增的翻页逻辑没有误拼。

正向的分页站现在连不上（这类站换域名太频繁），所以那部分靠 30 条单测守：
`test/page_pager_test.dart` 里每条判据都有反例。

---

## 2.116 v1.26.44：从第一章开始扒，并把过程收起来

来源：用户两条 ——「为什么他只会扒最新一章的正文，不会利用那个网页点回去从
前几卷开始扒」「只明显展示 AI 工作时的状态，工作内容默认收起，可以展开查看；
显示正在扒取网页 http…，用户可以直接点进去」。

一条是数据层的真 bug，一条是界面的形态问题。

### 一、为什么「只扒到最新一章」

用户给的那个地址是**书的详情页**，不是目录页。详情页上挂着十来条链接，
全部是「最新章节」，而且**倒序**（第 809 章在最上面）。上一版照单全收：

* 目录只有 10 章 —— 且是全书最后 10 章；
* 顺序是倒的 —— 做出来的书从结尾开始读；
* 用户以为自己在读开头，读到一半发现剧情对不上。

三处一起补：

**① 找真目录**（`findTocEntryLink`）。详情页里那个「查看完整目录 / 章节目录 /
全部章节」的链接才是钥匙。判据要求链接文字**基本就是**目录词（长度 ≤14、
整条匹配），避免把正文里「这本书的目录很有意思」这种句子当入口。

**② 认出倒序并翻正**（`normalizeTocOrder`）。判据是「相邻比较里递减压倒性
占优」（desc > asc×3 且 desc 超过 60%）。不用全量排序：番外、序章、楔子没有
序号，按序号排会把它们扔到全书最前面；而**整体翻转不改变任何两章的相对
关系**，只把方向正过来。序号解析认阿拉伯、全角、中文数字（`一百零五` → 105）
和 SF 那种 `3~术魂契合度`。

**③ 分卷目录展开**。出版向的老站目录分两层：目录页只列「第一卷 / 第二卷」，
章节在各自卷页里。光看首页认出来的是几个卷名，照它扒一章正文都抽不到。
`isVolumeTitle` 命中过半时逐个抓卷页合并；卷页里若还有卷名就跳过（不做多层
递归，否则会顺着链接抓成整个站）。

**④ 给的是「随便一章」时先回目录**（`readChapterPage`）。这是最常见的给错
方式：搜索结果点进去是第 237 章、排行榜点进去是番外。章节页上「上一章 /
下一章」成对出现，`readToc` 会欢天喜地地把它们当成目录 —— 做出来的书从第
237 章开始、只有两三章，**而且不报错**。

判据分两种：主判据是「有上一章/下一章（章，不是页）」，副判据是「标题是
章名 **且** 有目录入口」（覆盖导航做成图标、文字里没写「上一章」的站）。
命中后顺「返回目录 / 目录 / 开始阅读」回去，最多跳两次。

**跳完还是章节页就拒绝抓**。这句是刻意写死的：拿章节页将就着做，用户读到
一半才发现不对，比直接报错糟得多。报错文案直接告诉他去哪儿找目录页。

### 二、界面：过程不喧哗，需要时能下钻

上一版的工具调用是 `result.message` 整段铺在气泡流里。抓一本 800 章的书会
留下七八行小字，把回答挤到看不见；而且每条都长，扫一眼全是细节，反而看不到
「它现在在干什么」。

改成分层：

```
[✓] 扒取整本书  809 章 · 512.3 万字              ⌄
```

* **收起态只有一行**：状态图标 + 动作名 + 一句摘要。摘要优先取结构化 `data`
  里的硬数字（`chapters` / `chars`），比 message 首行准，也短。
* 点这一行才展开完整返回，`SelectableText` 可复制。`AnimatedSize` +
  `AnimatedRotation` 过渡，不是硬跳。
* **运行中显示中间进度**：「正在扒取第 12/809 章 · https://…」，地址**可点**，
  用 `InAppWebPage` 在 App 内打开 —— 用户能亲眼确认它在扒哪一页，也不用复制
  出去切浏览器（回来常常找不到刚才读到哪）。

进度走新的事件通道：`AgentEventType.toolProgress` → `RunnerTool.progress`。
**刻意不进模型上下文**：进度是给人看的，塞给模型只白烧 token。节流 250ms，
5 个 worker 并发时不至于把文字刷成一片模糊。

联网来源同理：15 条结果全铺开会把答案挤到半屏之外，现在默认露 3 条，
超出收成「还有 12 个来源」。

### 三、正文质检：把「像不像正文」变成能算的事

以前 `dry_run` 返回 700 字预览，让 AI「看着像就抓全书」。这不可靠 —— 导航区
和书评区也可能是一大段通顺中文；而且全量 800 章没有人会逐章看。

`article_quality.dart` 拆成六个统计量，不看语义、不依赖站点：

| 指标 | 正文 | 抽错时 |
|---|---|---|
| 超短行（≤5 字）占比 | 低 | 高（「上一章」「目录」各占一行） |
| 导航词短行 | ~0 | 成片 |
| 标点密度 | 每百字 4~12 | 极低 |
| 平均段长 | 20~60 | 个位数 |
| 重复段占比 | ~0 | 高（水印模板重发）|
| 广告残留 | 0 | 有 |

真站验证：SF 第一章 **100/100**（11018 字 / 240 段），同一套判据喂导航条
**0/100**。全量抓完统计可疑章，**多数章判为不像正文时直接拒绝入库** ——
宁可不做，也别做出一本错书。

### 四、顺带修掉一个会撒谎的数字

`okCount = total - failed`。熔断发生在第 100 章时，剩下 700 章既不在 `failed`
也不在结果里，却被算成成功 —— 报「788 章成功」，用户翻开一半往后全是空的。

改成数「手里真有正文的章」，并把两种缺失分开说：`failed`（试过但失败）与
`unreached`（根本没去抓）。这不是估算能糊过去的地方，数字只能数。

### 五、熔断之前先降速

只有「全速」和「停止」两档太粗。站方连续拒你几次，多半只是嫌你太快；
直接熔断等于把抓了一半的书丢下。现在按连续失败次数分三档放慢（300 / 900 /
2000ms，把请求串成一条），正常站 gap=0 保持 5 并发不降速。
