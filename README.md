# 耄耋阅读（moyue_reader）

[![License: CC BY-NC 4.0 + No Claude](https://img.shields.io/badge/License-CC%20BY--NC%204.0%20%2B%20No%20Claude-orange.svg)](LICENSE)

一个 Android 阅读器：**小说 + 轻小说文库 + 漫画 + 文献 + 听书**都能看、能听、能导入本地文件。Flutter 实现，支持 Legado 格式书源与 go-novel-dl 站点适配器。

> 当前版本 **v1.35.0+476**：小说 / 漫画 / 文献 / PDF / 听书与 AI 助手一体化；新增 go-novel-dl 的海外书包、一笔阁、微信读书书源，以及沉浸阅读时的实时电量显示。
> 目录结构、集成顺序、测试清单与排错手册见 [`docs/落地方案.md`](docs/落地方案.md)；Kotlin 参考实现在 `docs/samples/`。

## 功能

### 书架

- 网格自适应，真实封面 + 首字占位兜底、阅读进度条
- 长按菜单：书籍详情 / 分享 TXT / 移出书架
- 小说与漫画同架，漫画卡片按「第 N 话」显示进度

### 找书

- **小说 / 漫画分开搜**：顶部切类型，只跑对应类型的源，右边显示该类型有几个源
- 多源并发（6 路），按「书名 + 作者」合并，显示每个结果命中几个来源
- 封面上有 `img` 就拿图片，规则没写 `coverUrl` 时依次试 `data-src` / `src` / `data-original`
- 搜索历史（长按删除单条、一键清空）、输入即时联想（历史 + 书架书名/作者前缀，纯本地零延迟）
- **轻小说文库**（设置 → 轻小说文库）：账号登录、按书名/作者搜索、分类、排行榜、详情、分卷目录；会话 Cookie 由 `PersistCookieJar` 持久化，Dio 拦截器自动携带
- **内置漫画书城**（找书 → 漫画 tab，或设置 → 漫画）：搜索、图源切换、图片代理，详情页直接入现有书架

### 阅读（小说）

- 4 套背景、字号 / 行距 / 页边距可调
- 5 种翻页：上下滚动、左右滑动、左右覆盖、无动画、**仿真卷曲**（`CustomPainter` + `ClipPath`，拖动和点击翻页都带折痕动画）
- 目录抽屉（可勾选章节 / 本卷 / 整本缓存）、上下章、分享当前章、工具栏 3 秒自动隐藏
- **长按段落在段落旁弹出小按钮**：本段听 / 划线 / 复制 / 分享本段朗读音频（贴在按下的位置，点空白即收）
- 朗读时正读的那一句反白、整段左侧加一条竖线，滚动和分页两种模式都会自动跟到那一页
- 点段落可定位，阅读进度按书保存

### 听书（后台朗读 / 对标番茄）

- **`audio_service` 前台服务 + `audio_session` 音频焦点**；发声层可切换，**默认在线语音，不依赖设备 TTS 引擎**
- 在线语音：按 Edge read-aloud 协议（`wss://speech.platform.bing.com/.../edge/v1`，`Sec-MS-GEC` 时间校验和）发 SSML，服务端返回 `audio-24khz-48kbitrate-mono-mp3`，`just_audio` 播放；音色由服务端提供（晓晓 / 云希 等 14 个中文 Neural 音色），**不需要账号、不需要 API key、不需要内置几百 MB 离线模型**
- 每段 MP3 按「音色+语速+音调+文本」哈希落盘缓存（上限 40 MB），重复段落不再联网；暂停/恢复是真实音频级的，不会从段首重播
- 系统语音走 **Android 原生 `TextToSpeech.synthesizeToFile()` 生成 WAV 再播放**（不调 `flutter_tts.speak()`），作为**可选离线方案**，听书面板顶部一键切换；切源后自动从当前段续读
- **MediaStyle 媒体通知**：显示书名、真实章节名、封面，⏮ / ⏸▶ / ⏭ 三键；注册标准 MediaSession，锁屏、控制中心、蓝牙耳机按键都能控
- **边合成边听**：一章切成块（首块只有 2 句，约 1~2 秒就出声，之后每块 10 句），块间是同一个播放器换文件，所以听得出来是连续的；后台继续合成后面的块
- **进度条从第一秒就是整章长度**：没合成的段落按「字数 × 每字毫秒」估时，合成完逐段替换成真实时长；拖动 = 从目标段**开始合成**，不用等整章
- **外部进度条同源**：通知栏 / 锁屏的进度条和界面上的滑块是同一个 seek（系统侧仍带 `bufferedPosition`，界面只显示一条整章进度）
- **预合成下一章**（可关）：本章还剩几段时就开始合成下一章，翻到下一章秒出声
- **离线缓存默认只下正文（TXT）**：目录里可以勾选任意章节 / 本卷 / 整本，下载面板里「同时缓存朗读音频」默认关闭、且只在你用过听书之后才出现；分享整本只分享 TXT，不再提供音频选项
- **缓存是后台行为**：面板不显示「已缓冲」「缓冲中 x/y 句」这类进度，只有整章一条进度；跳着听时后台补块立刻让位给正在等的那一块，只补当前段之后的内容
- **批量合成 / 分享**：整章合成成一个 MP3/WAV 导出分享；书架分享 TXT 会**先把整本下完**再导；阅读页可单独分享某一章
- **文字转语音工具箱**：设置 → 文字转语音，粘贴任意文本，选在线 / 系统、音色、语速、音调，批量合成成 MP3 或 WAV 后直接分享
- **长按正文段落**：从本段听 / 划线 / 复制；划线按段落下标存，换字号字距不会错位，书签页有「划线」分页可以跳回原文
- 后台 / 锁屏持续朗读；**来电自动暂停、通话结束恢复**（用户主动暂停不会被误恢复），拔耳机暂停；上一章 / 下一章通过事件流通知 UI 跟随高亮与翻页，服务本身不碰 Widget
- **倍速** 0.75× ~ 3.0×、**音调**、**音色**列表（中文优先，标签写成「中文 · 大陆 · 离线 · 名称」），设置全部持久化
- **定时关闭**、读完本章自动续下一章、读到最后一章自动停
- 分厂商权限引导（小米 HyperOS / 鸿蒙 / ColorOS / OriginOS / 三星）：通知、电池无限制、自启动、悬浮通知，一键跳对应系统设置页
- **关于「到手就能听」**：v1.4.0 起默认走在线语音，**模拟器 / 精简 ROM 没装任何语音引擎也能直接出声**，唯一前提是联网。切到「系统语音」才依赖 Android `TextToSpeech`（国产 ROM 一般预装讯飞或系统 TTS）；该模式下听书面板有「去开启 / 安装语音引擎」跳系统设置。
- 在线端点由微软提供，随时可能调整校验算法或限制第三方客户端；失败会在面板给出可读提示，可一键切到系统语音。离线且不想联网的场景，请预先切到系统语音并装好中文语音包

### 漫画

- **5 个内置漫画图源**（`lib/manga/`）：`qq` 腾讯动漫 / `kuaikan` 快看 / `1kkk` 极速漫画 / `mangadex` MangaDex 中译 / `komiic` Komiic 繁中；搜索 → 详情 → 章节 → 图片全链路，每图源一个独立解析文件，增删不用动 UI 和阅读器
- 防盗链：**每个图源各自的 UA / Referer / Origin**（MangaDex 不带 Referer），由 `SourceRepo.comicImageHeaders` 从虚拟章节地址分发；支持在漫画书城配置图片代理（`{url}` 占位或 `?url=` 前缀）
- 阅读器与站点无关：只要能给出图片列表就能看；内置图源通过 `manga:` 虚拟章节地址接入，复用原有缓存 / 下载 / 预取 / 进度
- 三种模式：**条漫**（纵向连续）、**单页**、**双页**，双页支持「从右往左翻」（日漫习惯）
- 缩放（双指）、点击翻页、相邻话预取第一张
- **下载**：整本缓存带进度和停止按钮，下载过的章节优先读本地，不重复请求
- 本地漫画：导入 CBZ / ZIP 直接当漫画看，图片落进漫画缓存目录，不需要网络

### 本地导入

- 支持 **TXT / EPUB / CBZ / ZIP**，从系统文件选择器选，或者**用其他应用打开 / 分享到耄耋阅读**
- TXT：UTF-8 优先，失败回退 GBK/GB18030；按「第 N 章 / 序章 / 楔子 / 番外 / Chapter N」切章，没有章节标记时按 6000 字切块
- TXT 的书名/作者会从「《书名》作者：xxx」的文件名里取，文件名没有就从正文开头 600 字里找
- EPUB：走 `container.xml → OPF → spine`，逐章取正文，`cover-image` 当封面
- CBZ/ZIP：按目录分话（单层就是一话），图片按文件名里的数字排序
- 同名本地书重复导入会替换旧的，不会在书架上堆两本

### 书签

- 阅读页一键加书签，记录书 / 章节 / 页码
- 书签页按时间倒序，长按可编辑备注或删除，点一下跳回原位置（小说和漫画都能跳）

### 深色 / 浅色

- 跟随系统 / 浅色 / 深色三档，运行期整体换色板，不用重启
- 阅读页有自己的背景色，不受 App 主题影响

### 书源

- 32 个内置源（12 个默认启用），小说 31 个 + 漫画 1 个，来自 `assets/sources.json`
- 另有 1 个**代码内置漫画图源**（腾讯动漫），在 `main.dart` 里注册，不写进 `sources.json`，解析走 `lib/manga/` 而非通用规则引擎
- **源商店**：6 个公开的 Legado 仓库直链，一键导入轻小说 / 漫画源，每个都写明了「本站能不能直连、规则是不是 JS」
- **书源体检**：单测或全测，4 路并发，状态分「可用 / 能连但无结果 / 失效 / 已关闭」，能一键关掉全部失效源
- 书源管理：分组开关、粘贴 Legado JSON 导入

## 翻页是怎么做的

`lib/ui/paging.dart` 负责把一章切成整页：每次排版「剩余文本」，用
`TextPainter.getPositionForOffset(Offset(0, h))` 取页面底部那一行的行首字符位置作为分页点。
好处是分页与渲染共用同一套排版结果，不会出现「算得下、渲染溢出」的问题。

翻页本身用 `PageView`：章节首尾各插一张「上一章 / 下一章」卡片，滑到卡片上自动加载相邻章节，
所以跨章是连续滑过去的，不是一章一跳。覆盖模式用 `Transform.translate` 只位移已翻过的页，
后面的页保持原位。

`test/paging_test.dart` 会验证每一页单独排版后都不超过页面高度。

## 书源

`assets/sources.json` 由 `tools/convert_sources.py` 从 so-novel 的规则文件转换生成：

```bash
python tools/convert_sources.py
```

转换时做了四件事：按域名去重、剥离 `@js:` 后缀、把 `{searchkey: %s}` 的 POST body 转成 `searchkey={{key}}`、剔除实测不可用的站点。

规则引擎是自建的（`lib/data/rule_engine.dart` + `lib/data/css_matcher.dart`），因为 `package:html` 不支持 `:nth-of-type()` / `:not()` 等选择器，而多数中文站点的目录结构依赖这些。

## 构建

工具链放 D 盘，不写 C 盘：

```bash
export JAVA_HOME=/d/KazumiDev/jdk/jdk-17.0.20.1+1
export PUB_CACHE=/d/KazumiDev/pub-cache
export GRADLE_USER_HOME=/d/NovelApp/.gradle-home
export ANDROID_HOME=/d/android-sdk
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PATH="/d/KazumiDev/flutter/bin:$PATH"

flutter build apk --release
```

`android/local.properties` 里的 `sdk.dir` 指向 `D:/android-sdk`（含 build-tools 36.0.0、platform android-36）。

产物：`build/app/outputs/flutter-apk/app-release.apk`（v1.5.1，含 arm64-v8a / armeabi-v7a / x86_64 三种 ABI），根目录另存一份 `耄耋阅读-v1.5.1.apk` 便于直接安装。`aapt dump badging` 核验为 `versionName='1.5.1' versionCode='7'`。

release 使用 debug keystore 自签，与 debug 包同一签名，可直接覆盖安装。

## 原生侧与构建环境

文件目录、系统分享、文件选择、厂商设置跳转仍走 `MethodChannel` → `MainActivity.kt`（`moyue/native`），但 v1.3.0 起引入了 `audio_service` / `audio_session` / `flutter_tts` / `dio`，v1.4.0 又加了
`just_audio` / `path_provider` / `crypto`（在线语音），因此 **Gradle 需要能拉到 Maven 依赖**：

- `MainActivity` 改为继承 `AudioServiceActivity()`；`AndroidManifest` 声明了前台服务、`MediaButtonReceiver` 与通知 / 蓝牙 / 电池权限
- `.gradle-home/init.d/mirror.gradle` 只向 `buildscript.repositories` 前置注入阿里云镜像，绕开不可达的 `dl.google.com`，且不动 `project.repositories`（避免 `FAIL_ON_PROJECT_REPOS`）
- `pubspec.yaml` 用 `dependency_overrides: path_provider_android: 2.2.16` 锁住依赖，避开 2.3.x 引入 `jni` 后需要 CMake 3.22.1 的问题
- `audio_service` 需要 `platforms;android-35`，SDK 已备在 `D:/android-sdk`

国内网络拉 pub 包用 `PUB_HOSTED_URL=https://pub.flutter-io.cn`。**注意**：若环境里注入了 `HTTP_PROXY` / `HTTPS_PROXY`，`flutter test` 连本地 `flutter_tester` 的 WebSocket 会被代理拦下并报 `Invalid WebSocket upgrade request`，跑测试时要清掉代理变量（见下一节命令）。

## 测试

```bash
# 清掉代理变量，否则 flutter_tester 的本地 WebSocket 握手会失败
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
  NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost \
  flutter test test/wenku_parser_test.dart test/manga_parser_test.dart \
              test/tts_media_item_test.dart test/edge_speech_test.dart

# 漫画图源联网全链路体检（搜索 → 详情 → 章节解密 → 取图）
dart run tool/manga_probe.dart 航海王

# 在线语音体检（音色列表 → WebSocket 合成中文 MP3 → 落盘可试听）
dart run tool/edge_tts_probe.dart
```

- `test/paging_test.dart`：分页不溢出
- `test/importer_test.dart`：TXT / EPUB / CBZ 解析、GBK 回退
- `test/wenku_parser_test.dart`：23 项，文库搜索 / 详情 / 目录 / 正文 / 书架 / GBK 表单编码
- `test/manga_parser_test.dart`：13 项，腾讯动漫搜索 / 详情 / nonce 与 DATA 解码 / 图片代理 / 绑定层
- `test/tts_media_item_test.dart`：4 项，媒体通知标题与副标题兜底
- `test/edge_speech_test.dart`：14 项，SSML 转义 / 语速音调映射 / 音频二进制帧 / Sec-MS-GEC 时间窗 / 长段切分（**54/54 通过**）

## 验证记录

在 Android 13（API 33，x86_64 模拟器，1920×1080）上实测：

| 环节 | 结果 |
| --- | --- |
| 搜索「斗破苍穹」 | 295 本书 / 12 个源全部响应 |
| 搜索「雪中悍刀行」 | 246 本书 / 12 个源全部响应 |
| 详情页 | 991 章目录正确解析 |
| 阅读 | 正文无乱码（GBK/UTF-8 自动嗅探） |
| 整本缓存 | 8 秒缓存 88/991 章 |
| 分享 TXT | 系统分享面板弹出，文件名 `书名 - 章节名.txt` |
| 换源 | 列出 6 个可用来源 |
| 断网搜索 | 明确提示「12 个来源全部失败」 |
| 左右翻页 | 分页 1/11 → 3/11 → 4/11，跨章卡片可滑 |
| 缓存管理 | 按书分组、整本/单章勾选删除 |
| 封面简介 | 通用选择器兜底后能取到真实封面与简介 |
| 分页正确性 | `flutter test test/paging_test.dart` 通过 |
| 导入 TXT | 5 章全部解析，书名/作者正确，上架后能读 |
| 导入 CBZ | 3 话 / 9 页，进阅读器能翻页、切话、切模式 |
| 漫画阅读 | 条漫 / 单页模式切换、页码 2/3、目录跳话正常 |
| 听书面板 | 倍速 8 档、音调滑块、音色列表、定时 4 档都在；无引擎时给出安装指引 |
| 书签 | 加书签 → 设置页显示「1 条」→ 书签页显示章节与相对时间 |
| 深色模式 | 书架 / 找书 / 我的 / 详情全部跟随切换 |
| 书源体检 | 31 个源全测，28/31 出结果，显示「可用 993ms」「能连但无结果」 |
| 导入解析 | `flutter test test/importer_test.dart` 5 项全过 |
| 解析器单测 | wenku 23 + manga 13 + 通知元数据 4 + 在线语音 14 = **54/54 通过** |
| 在线语音实测 | `dart run tool/edge_tts_probe.dart` | 音色 322 个（中文 14）、握手成功、中文句合成 45,504 字节 MP3（`ff f3` 帧头） |
| 漫画图源全链路 | `manga_probe.dart 航海王`：搜索 11 条 / 目录 1198 话 / 章节 58 页 / 首图 1,006,957 字节 JPEG |
| 静态检查 | `dart analyze lib test tool`：0 error / 0 warning，仅 30 条 lint info |
| 媒体通知 | 章节名 + 书名 + 封面 + ⏮⏸⏭；调速 / 换音色后标题不再被刷成空白 |
| ROM 显示 | AOSP / 模拟器正确显示「Android 11」，不再把构建号当 ROM 名 |
| **在线语音实测** | API 30 x86_64 模拟器（**未装任何 TTS 引擎**）装 release 包 → 导入 TXT → 点听书 | 在线音色 14 个；`MediaCodec` 解 `audio/mpeg`、`AudioFlinger OpPlayAudio not muted`、`media_session state=3`；自动换章 2/2、逐句高亮、前台服务 + 通知渠道齐全 |

> 超级岛、鸿蒙控制中心媒体卡、来电焦点恢复仍需**真机验证**；模拟器已证明在线语音全链路能出声，只是没有国产 ROM 控制中心。

## 已知限制

- **多数漫画站仍不可直连**：拷贝漫画、mangabz、manhuagui 在本机 TCP 层被阻断；v1.3.0 起内置腾讯动漫图源（已实测可用），本地 CBZ 导入和自定义源依旧保留
- **wenku8 在本机网络不可达**：`.cc` / `.net` 均超时（`.com` 已于 2026-10 下线）。文库模块代码完备、离线单测全过，但**无法端到端验证**；书城里有「检测线路」按钮。ESJ / 真白萌 / 哔哩轻小说的旧书源规则依赖 `@js:`，本引擎仍不支持，源商店已逐条标注
- 部分站点会在正文里插入广告水印，这类字符级污染无法通用清洗
- 封面图来自第三方站点，加载失败时回退到首字占位
- 书源依赖的站点随时可能改版或关停，失败 3 次的源会自动跳过
- 翻页模式下章标题只在页脚显示，没有像商业阅读器那样在章节首页顶部单独排版
- 字体目前只有系统默认，没有内置字体切换
- 在线语音需要联网，端点由微软提供，可能随时调整 `Sec-MS-GEC` 校验算法或限制第三方客户端；离线场景要预先切到「系统语音」并装好中文语音包
- 系统 TTS 作为回退时，音色取决于手机装了哪些引擎（华为/小米/讯飞一般都有多套）

## 声明

- 书源指向第三方站点，内容与可用性由站点决定；请遵守各站点条款及当地法律法规，请勿用于商业用途。
- 在线语音的 `Sec-MS-GEC` 校验和算法移植自 **rany2/edge-tts（LGPL-3.0）**，协议实现参考
  `mikufoxxx/Wenku8_Flutter` 的 `lib/listening/`（`edge_protocol.dart` 保留了原 SPDX 与版权声明）。
  朗读端点为微软 Edge 的公开服务，本项目不含任何账号、密钥或独家接口。
- 番茄 / 腾讯动漫 / 轻小说文库等名称仅用于说明功能对标，与本项目无关联。

## 许可证

采用 [CC BY-NC 4.0 + NO CLAUDE License](LICENSE)：仅限非商用，需保留署名与许可声明；并保留禁止 Anthropic 及其关联方、Claude 系列产品 / 爬虫 / 训练评测流水线使用的排除条款。属于 source-available，非 OSI 认证开源许可证。

---

## v1.6.0 更新（本次）

### 漫画：从 1 个源扩到 5 个内置源 + 修好「加载不出画面」

`dart run tool/manga_sources_probe.dart` 走的是 App 真实链路（搜索 → 详情 →
虚拟章节地址 → 图片地址 → 按图源请求头下载首图），2026-11-10 实测：

| 图源 id | 名称 | 搜索 | 目录 | 图片 | 首图 |
|---|---|---|---|---|---|
| `qq` | 腾讯动漫 | 26 条 | 1316 话 | 10 张 | 641,892 B JPEG |
| `kuaikan` | 快看漫画 | 1 条 | 1325 话 | 10 张 | 714,855 B JPEG |
| `1kkk` | 极速漫画 | 22 条 | 1304 话 | 10 张 | 184,753 B JPEG |
| `mangadex` | MangaDex 中译 | 7 条 | 196 话 | 26 张 | 5,236,811 B PNG |
| `komiic` | Komiic 繁中 | — | — | — | 本机 TCP 握手被重置，代码完整、失败给中文提示 |

新增的纯 Dart 解析层：
- `nuxt_payload.dart`：把快看 Nuxt 首屏 `window.__NUXT__=(function(a,b,…){…})(…)` 的
  **变量引用 → 实参字典**做只读映射，不引入 JS 引擎/WebView；
- `js_packer.dart`：还原 1kkk `chapterfun.ashx` 的 Dean Edwards packer 脚本，
  取出每话图片路径与**当次有效的 key 签名**（签名会刷新，不能缓存 URL）。

**「只有一个源还看不了」的两个根因已修**：
1. `MangaBinder` 以前把 `sourceUrl` 写死 `https://ac.qq.com`，所有漫画共用一个
   Referer；现在每个图源一个虚拟书源，`ComicPage` 通过 `SourceRepo.comicImageHeaders`
   从 `manga:{源id}:…` 还原该源自己的 UA / Referer / Origin（MangaDex 甚至不带 Referer）。
2. 阅读页每次 `build()` 都新建 `FutureBuilder.future`，造成重复下载与闪空白；
   现在按 URL 缓存 Future，失败时自动清掉以便重试，且内置漫画不再强依赖 `sourceByUrl`。

另外保留 Mihon/Cimoc 式「粘贴 JSON 规则 / 订阅地址导入图源」与逐源体检。

### 文库：乱码修复 + 搜索改为参考项目的查询语义

- WebView 桥接此前用 `Response.text()` 按 UTF-8 解 GBK 页面 → 中文全乱码；
  现改为 `arrayBuffer()` → base64 原始字节 → `WenkuParser.decode()`（严格 UTF-8 →
  GBK → latin1 兜底），登录 / 搜索表单一律 GBK 百分号编码。
- **重要发现**：`mikufoxxx/Wenku8_Flutter` 公开仓库的在线组件全是占位桩——
  `LegacyWenkuRepository.search()`、`WenkuAccount.login()` 均直接抛
  `OnlineComponentUnavailable`（`lib/online_component.dart` 明写「此源码构建未包含在线组件」），
  **没有联网搜索/登录代码可照搬**。本项目能搬的是它 `lib/book_search.dart` 的
  纯 Dart 查询引擎与 `docs/SEARCH.md` 的行为：全角归一化、忽略分隔符、多关键词 AND、
  `#标签` 限定、字段范围。已移植为 `lib/data/book_query.dart`，并把文库搜索升级为
  「全部＝书名+作者并发查询合并去重 / 书名 / 作者 / 书籍 ID」四种范围。

### 朗读：系统引擎真正出声 + 段间无停顿

参考项目不用 `flutter_tts.speak()`，改为 Kotlin 原生 `TextToSpeech.synthesizeToFile()`
生成 WAV 再由播放器播放。本次照此重写：新增 `SystemSpeechPlugin.kt` /
`SpeechLocalePolicy.kt` / `lib/tts/system_speech.dart`，Manifest 补
`TTS_SERVICE` 包可见性声明（Android 11+ 缺这条会导致绑定引擎静默失败，正是
「点系统引擎后朗读没声音」的根因）。`SpeechClipCache(lookAhead: 3)` 在当前段播放时
串行预取后 3 段，`GaplessFilePlayer` 用双播放器提前 `setFilePath()`，段间只剩一次
`play()` 调用，不再有约 3 秒间隙。

### 验证

- `flutter test` **95/95 通过**（新增 `book_query_test.dart`、`manga_multi_source_test.dart`）
- `dart analyze lib test tool` **0 error / 0 warning**（39 条 lint info）
- `dart run tool/manga_sources_probe.dart` 4 个源端到端取回真实图片字节
- release 包：`耄耋阅读-v1.6.0.apk`，`aapt` 核验 `versionName=1.6.0 / versionCode=8`

> 仍需真机验证：国产 ROM 系统 TTS 是否真的出声、来电/耳机焦点恢复、
> 超级岛 / 鸿蒙媒体卡；Komiic 在能访问该站的网络下才可用。

---

## v1.6.1 更新：修掉「切到系统语音后点朗读没声音」

在 AVD 上按真实操作复现（听书面板 → 点「系统语音」→ 点播放），发现界面显示
「正在朗读 · 1/2」、MediaSession 也变成 `state=3`，但 App 进程完全没有合成音频的日志。
定位到三个叠加问题：

1. **状态机死锁（主因）**：`TtsAudioHandler.stop()` 里 `epoch++` 后没有清 `_busy`，
   而旧 `_run()` 的 `finally` 只在 `epoch == _epoch` 时才清它。于是切源后再点播放，
   `play()` 命中 `if (_busy) return` 直接返回——**状态已发布、声音永远不来**。
   现在 `stop()` 统一释放 `_busy`，并加 `test/tts_source_switch_test.dart` 锁死回归（v1.7.0 随旧双播放器管线一起删除，改由 `test/audio_concat_test.dart` 锁新的时间轴/拼接）。
2. **音色串源**：`TtsService.setSource()` 会把在线音色名通过 `applySettings()` 喂给
   系统引擎，原生侧找不到该 Voice 直接拒绝合成（日志
   `The requested voice is not available`）。现在切源时清空旧音色，系统源回到
   `@default` + `setLanguage()`，并只自动挑选**已安装的中文音色**。
3. **切源后要再点一次播放**：`reader_page.dart` 的 `onSource` 以前不像改语速/音色
   那样续读。现在正在朗读时换源会立刻用新引擎从当前段接着读。

另外给 `SystemSpeechPlugin.kt` 加了 `MoyueTTS` 诊断日志（引擎绑定、`setLanguage`
返回值、`synthesizeToFile` 返回码、WAV 字节数），方便真机排错。

**失败不再「静默」**：合成/播放失败时服务会把状态改回暂停（不再假装「正在朗读」），
并把原因常驻显示在听书面板（toast 会消失），附带「去装语音包」/「换系统源」入口。
`showSheet` 的 builder 直接返回传入的 child，父页面 `setState` 不会重建面板，
所以 `ListenPanel` 自己订阅了 `TtsService`；「正在朗读」也从服务的真实播放状态
`TtsService.playing` 派生，而不是打开面板那一刻的 `listening` 快照——否则切源后
会出现「界面显示在读、MediaSession 却是 state=0」的假状态。
AVD 实测日志已确认请求到达原生层：
`MoyueTTS: synthesize request engine=@default voice=@default locale=zh-CN chars=9`
→ `setLanguage result=1 voice=zh-CN-language`，随后 Google TTS 因缺中文语音数据
报 `No local or network voice found, failing dispatch`，界面会明确给出这条原因。

验证：`flutter test` **98/98**；`dart analyze lib test tool` **0 error / 0 warning**；
release 包 `耄耋阅读-v1.6.1.apk`（`versionName=1.6.1 / versionCode=9`）。
本包同时包含 v1.6.0 构建后才做的文库搜索限流微调（`networkWords.take(2)`），
源码与 APK 完全一致。

AVD 覆盖安装后按真实操作跑了一轮（阅读器 → 听书 → 切系统语音 → 点朗读）：

| 场景 | 结果 |
|---|---|
| 在线语音朗读 | 面板「正在朗读」、正文高亮随段落推进，章节自动续到第二章 |
| 在线合成失败（无网络） | 自动变「已暂停」+ 常驻提示「在线音源连接失败，请检查网络或切换到系统语音」+「换系统源」 |
| 切到系统语音再点朗读 | `MoyueTTS: synthesize request engine=@default voice=@default locale=zh-CN` → `setLanguage result=1` → **明确失败码** `TTS_LANGUAGE_UNAVAILABLE`；MediaSession `state=3 → 2` |
| 系统源缺中文包 | 面板「已暂停」+「语音合成失败：没有对应语言的语音模型，已跳过该语言」+「去装语音包」 |

> 关键证据是第三行：切源后点朗读**真的调用到了原生合成**（修复前 `play()` 被 `_busy`
> 吞掉，MethodChannel 一次都不会触发）。AVD 的 Google TTS 没有中文语音数据，所以
> 中文出声仍需在有中文语音包的真机上验证；这里验证的是链路、状态与错误反馈。

---

## v1.7.0 更新：听书变成「一章一首歌」，文库不再串书

### 一、听书：一章 = 一个音频文件，一个播放器

旧实现是「一段一个文件、两个 `AudioPlayer` 轮流播」（预取下一段 + `completed` 切段），
段与段之间存在竞态：预装载的播放器和正在播的播放器可能同时出声，于是出现
**两条声线**；位置靠事件累加，**拖动进度条**和**逐句高亮**都做不准。

现在整章先合成成**一个**文件，再用**一个**播放器播：

- **物理上不可能双声线**：段与段之间没有任何切换动作；
- **位置只有一个来源**：`player.position` → 时间轴查表 `segmentAt(ms)` → 第几句，
  拖动 = `seek`，长按某段 = `seekToSegment`；
- 一章就是一个文件，第二次听直接读缓存，不再联网合成。

关键技术点：

| 点 | 说明 |
|---|---|
| MP3 拼接 | 跳过 `Xing`/`Info`/`LAME`/`VBRI` 信息帧；在线语音实测是 **MPEG-2 Layer III / 24 kHz / 48 kbps CBR，每帧恒 144 字节 = 576 采样 = 24 ms**；MPEG-2 的比特率表与 MPEG-1 不同，用错表会整段错位 |
| WAV 拼接 | 只拼 PCM，重写 44 字节 RIFF/fmt/data 头；采样率或声道数不一致直接报错，而不是拼出怪声 |
| 时间轴 | `SegmentSpan(segment, startMs, durationMs)`，用**累计浮点毫秒**避免逐段四舍五入漂移 |
| 缓存 | `chap_{sha1}.mp3` + 同名 `.json` 清单（命中即秒开）；`seg_{sha1}.mp3` 段级缓存可续传；总量上限 400 MB |
| 语速 | `player.setSpeed()`，**不重新合成**；只有音色/音调（SSML prosody）才重合成 |

踩到的坑（都已修，并在 `test/audio_concat_test.dart` 里锁住）：

1. **`just_audio` 的 `play()` 要到播放结束才 complete**。谁 `await` 它，换章、
   换音色、长按起读就全卡在那一行直到整章读完（表现为「点了没反应」）。
   现在统一 `_startPlayback()` 不等待，并挂 `catchError` 上报失败。
2. **自动换章只能有一个执行者**。后台服务在音频播完时通过 `chapterLoader` 自己接
   下一章（界面销毁、锁屏也照样读），阅读页若同时再 `_go(1)`，两次 `loadChapter`
   会互相 `_halt()`，轻则面板空进度、重则连跳两章。现在阅读页只负责「最后一章要停」。
3. **`stop()` 不再清 `_chapter`/`_track`**。读完最后一章会走到 `stop()`，之前清空后
   面板会出现「标题是第二章、章号第 1 章、进度 00:00」这种自相矛盾的状态。

听书面板重做成歌曲播放器结构：封面 + 章节名 + 状态行、可拖动进度条、±15 秒、
上一章/下一章、倍速、音色、定时关闭（折叠在「更多设置」里）。章节名与章号
读的是**播放器当前状态**，不是打开面板时的入参，所以自动换章后会跟着变。

### 二、文库：搜到 A，点进去必须还是 A

「点进去是另一本书」有四个独立成因，全部修掉：

1. **搜索精确命中时从 HTML 里正则捞 bookId**。站点会把 `so.php` 302 到
   `/book/{id}.htm`，而详情页里也有大量**别的书**的 `/book/N.htm` 链接，
   取第一个匹配就会拿错 id。现在 id **只从 302 的最终地址取**（`fetchPage/postPage`
   把 `finalUrl` 带出来）。
2. **gid 取整页第一个 `/novel/{gid}/{bid}/`**。详情页侧栏「最近更新」里全是别人家的
   链接，于是 gid 认错 → 目录/正文全串到另一本书。现在只认 `bid == 本书 id` 的链接
   （`WenkuRules.groupIdForBook`）。
3. **gid 兜底用了 bid**。站点 URL 里 `/novel/{gid}/{bid}/` 两段不是同一个数，
   兜底应为 `bid ~/ 1000`（对齐参考实现 `bookGroupId`）。`WenkuBinder.toShelf()`
   把 gid 写进每一章的 URL，错了就永久错——这一处也改了，老书架会自动自愈
   （取正文时发现页面书号对不上就用算出的 gid 重试一次）。
4. **未登录时被 302 到 `login.php`，但返回的是 HTTP 200**。以前会把它当结果页解析
   （找不到结果表就退化成「整页取书链接」），拿到的可能是登录页上的推荐位。
   现在按最终地址 / 登录表单直接判「需要登录」；并且新增 `verifyLoggedIn()`
   向站点要真实答案——站点对**游客也会下发** `jieqiUserInfo` Cookie，只看 Cookie 名
   会把游客当成已登录。

另外给「浏览器自己导航 + 读 DOM」这条兜底加了**串行锁**：搜索「全部」会并发 4 个
请求，共用同一个 WebView 时 A 刚跳过去 B 又跳走，A 读到的就是 B 的页面——
这正是「搜到 A 点进去变成 B」的完美制造机。

### 三、验证

真机（AVD）探针采样，一次 4 句的整章：

```
BUILD(0/4) → BUILD(4/4)                      整章合成成一个文件
SEG(0) 22851ms → SEG(1) 25807ms → SEG(2) → SEG(3)   逐句推进，从不重叠
pos=418 dur=19488 playing=true               单一总时长
>>> pause  → pos 冻结在 7509 → resume 从 7509 继续
>>> seekToSegment(2) → pos 18955 → 10171（正是第 3 句起点）
位置回退次数=0
```

- `flutter test` **116/116**，`dart analyze lib test tool` **0 error / 0 warning**；
- AVD 覆盖安装 release 包实跑：听书 → 进度推进 + 第二段高亮 → 自动续到第二章 →
  面板标题/章号同步为第二章 → 读完停在末章末位（`00:07/00:07`、状态「已暂停」）；
- release 包 `耄耋阅读-v1.7.0.apk`（`versionName=1.7.0 / versionCode=10`）。

> 文库部分仍缺一次**登录态**端到端验证：这台 AVD 没有可用账号，站点在未登录时
> 把首页/搜索全部导到登录页，因此只能用离线 HTML 样本 + 单测锁规则
> （`test/wenku_book_identity_test.dart`、`test/wenku_parser_test.dart`）。

## v1.8.0 更新：边合成边听、离线整本、长按段落

这一版的主题是「别让人等」。v1.7.0 把一章合成成一个文件再播，结果是长章节要干等
十几秒才出声；这一版改成**边合成边播**，并且把下载 / 分享 / 划线这些「读的时候顺手
想做」的事补齐。

### 一、听书：首块 2 句就出声

```
章 → 切句（splitForSpeech）→ SpeechPlan（句 → 时长）
                                ├─ 首块：句 0~1（约 1~2 秒合成完）
                                └─ 之后每块 10 句，块间同一个播放器换文件
```

- `lib/tts/chapter_plan.dart`（纯函数）：把一章切成块、给每句一个时长、
  维护累计时间轴。没合成的句子按「字数 × 每字毫秒」估（默认 200ms/字），
  合成完用 `applyReal(句, 真实毫秒)` 逐段替换，**时间轴从第一秒起就是整章长度**
- `lib/tts/synthesizer.dart`：逐句合成，落盘缓存，失败重试
- `lib/tts/chunk_store.dart`：三级缓存 `seg_*`（一句）/ `chk_*`（一块 + json 清单）/
  `chap_*`（整章合并，只给导出用）
- `lib/tts/tts_audio_handler.dart`：`loadChapter` 只等首块，`_fillAhead` 在后台补后面的块，
  `_onChunkCompleted` 播完一块立刻切下一块

实测日志（4 句的章）：

```
TTS|loadChapter epoch=2 start=0 play=true segs=4
TTS|chunk ready start=0 end=2 ms=7488 cached=1      首块 0.34 秒就绪
TTS|playChunk start=0 at=0 epoch=2                  立刻出声
TTS|chunk ready start=2 end=4 ms=10200 cached=2     后台补齐第二块
TTS|chunk completed piece=0 pos=7504
TTS|playChunk start=2 at=2 epoch=2                  块间无缝接续
```

### 二、进度条：界面和系统控制的是同一个东西

- 滑块和通知栏 / 锁屏的进度条都来自同一个 `position` 与 `bufferedPosition`，
  `systemActions` 带 `MediaAction.seek`，所以在通知栏拖和在界面上拖是一回事
- 拖动 = `seek(ms)` → `segmentAt(ms)` → 目标块在内存就 `seek`，不在就
  `loadChapter(startSegment: 段)`，也就是**拖到哪里就从哪里开始合成**
- 面板上有一条细的已缓冲线（`bufferedRatio`），标出「已合成到哪」；
  仍在估算的时间后面会加「（预计）」

### 三、长章节合成失败：不再整章作废

- 每句最多试 3 次（300 / 900 / 1800ms 退避），仍失败就**跳过这一句**，
  而不是让整章失败；跳过的句子在面板上以「缓冲 x/y 句」体现
- 在线并发固定 3，加 0~80ms 随机抖动，避免同一瞬间打满
- 单句超时：在线 45 秒 / 系统 60 秒
- `ChunkStore._serialized()` 用一条静态 Future 链把块构建串起来，
  避免「边听边补块」和「后台下载」同时合成同一块、写同一个文件

### 四、预合成 + 离线整本 + 分享

- **预合成下一章**（设置里可关，面板里也能开关）：本章剩最后几段时开始合成下一章，
  翻过去秒出声；换章时用 `warmEpoch` 作废旧任务
- **下载面板**（`lib/ui/download_sheet.dart`）一个面板管所有入口：
  - 阅读页 → 目录 → 「下载」：整本 / 本卷 / 本章 / 本章到最新
  - 文库详情页 →「下载」：整本；每个卷标题右边也有下载图标
  - 普通书源详情页 →「缓存」：走同一个面板
  - 面板里可以勾「同时合成朗读音频」，进度实时显示，可取消
- **分享**：
  - 书架 →「分享为 TXT（先下载整本）」：先把整本正文下完再导出，不是分享半本缓存
  - 阅读页 →「分享」：分享本章 TXT / 分享本章朗读音频（合成成一个 MP3 或 WAV）/ 分享整本 TXT

### 五、文字转语音工具箱

设置 → 朗读 → 文字转语音（`lib/ui/tts_studio_page.dart`）：粘贴任意文本，选在线 / 系统、
音色、语速 0.5~2.0、音调 0.6~1.8，批量合成后落盘成 MP3（在线，24 kHz / 48 kbps）
或 WAV（系统，PCM），直接调系统分享。长文本会显示进度并可取消。

### 六、长按段落：从本段听 / 划线 / 复制

- 滚动模式：每个段落自带 `onLongPress`
- 分页模式（左右滑动 / 覆盖 / 卷曲）：页面文本按 `\n` 拆段，长按时用与渲染同参数的
  `TextPainter` 反查按到了哪一段（`getPositionForOffset`），所以四种翻页模式都能长按
- 划线按**段落下标**存（`UnderlineMark`），换字号 / 行距 / 页边距不会错位；
  首行缩进不参与划线
- 书签页拆成「书签 / 划线」两个分页，划线可以点回原文（`ReaderPage(focusLine:)`
  用 `Scrollable.ensureVisible` 滚到那一段），也能长按删除或复制

### 七、阅读背景跟随外观

设置 → 外观 →「阅读背景跟随外观」：系统是深色时，即使你选的是纸白 / 牛皮，
正文也自动换成夜间配色；关掉就完全按自己在阅读页选的那套。

### 八、验证

- `flutter test` **138/138**（新增 `chapter_plan_test.dart` 14 例、`offline_progress_test.dart` 8 例），
  `dart analyze lib test tool` **0 error / 0 warning**；
- AVD（1920×1080）debug 包实测：首块 0.34 秒出声、块间无缝、自动换章；长按在滚动与
  翻页模式下都准确命中按下的段落；下载面板跑完 2 章；分享本章 TXT 调起系统分享器；
  文字转语音 34 字 → 3 秒 MP3；缓存页显示并清理朗读音频；
- release 包 `耄耋阅读-v1.8.0.apk`（63 MB，`versionName=1.8.0 / versionCode=11`）。

> 模拟器上没验证到的：真机的媒体通知 / 超级岛、文库书的「下载整本」、系统深色模式下
> 「阅读背景跟随外观」的实际配色。

## v1.9.1：改名「耄耋阅读」、换图标、自有签名

### 一、应用名称

全应用改名为 **耄耋阅读**（图标是一只折耳橘猫趴在翻开的书上，呼应「耄耋」= 老猫）。

- `android/app/src/main/AndroidManifest.xml` 的 `android:label`
- `lib/main.dart` 的 `MaterialApp.title`
- `lib/tts/rom_guard.dart` / `lib/ui/rom_setup_page.dart`：省电设置引导里的
  「应用管理 → 应用名 → …」文案，逐条改成新名字（用户照着找的时候必须对得上）
- `pubspec.yaml` 描述、README、`docs/落地方案.md`
- 包名 `com.moyue.moyue_reader` **保持不变**：改了包名会被当成另一个应用，
  书架、缓存、阅读进度全部丢失。名称和包名本来就是两件事。

### 二、图标

源图 `assets/icon/app_icon_source.png`（2048² 透明 PNG），用 `tool/make_icons.py` 生成：

```
res/mipmap-*/ic_launcher.png           传统方形（48/72/96/144/192）
res/mipmap-*/ic_launcher_round.png     圆形（圆形遮罩裁切，内容缩到 66%）
res/mipmap-*/ic_launcher_foreground.png Android 8+ 自适应前景（108dp 画布，内容 68% ≈ 72dp 安全区）
```

- **背景透明**：`values/ic_launcher_background.xml` 改成 `#00000000`，
  自适应图标不再压底色；`android:roundIcon` 也补上了
- 去掉了 `<monochrome>`：彩色插画当单色蒙版会被压成一整块剪影，
  Android 13 主题图标回退到普通图标反而更清楚
- **加了极淡的暖色描边**（`OUTLINE_COLOR = (206,189,160)`，半径约主体宽的 0.8%）：
  透明背景在 Pixel 等启动器上会被铺成白色圆底，而书页是米白，不加描边时
  书完全融进白底、只剩一个猫头浮在圆里。描边只加在外轮廓，不改原图配色

### 三、签名

之前 release 用的是 **debug 签名**（Flutter 模板默认）。这一版换成自有密钥：

```
android/maodie-release.jks      alias=maodie，RSA 2048，10000 天
android/key.properties          storePassword / keyPassword / keyAlias / storeFile
CN=Maodie Reading, OU=Android, O=Maodie, L=Beijing, ST=Beijing, C=CN
```

`android/app/build.gradle.kts` 读 `key.properties` 配置 `signingConfigs.release`；
文件不存在时回退 debug 签名，保证 clone 下来还能直接构建。
`key.properties` 与 `*.jks` 已加入 `.gitignore`。

> ⚠️ 签名换了，**不能覆盖安装**：`adb install` 会报
> `INSTALL_FAILED_UPDATE_INCOMPATIBLE`，必须先卸载旧版（书架与缓存会清空）。

验证：

```
$ aapt dump badging app-release.apk | head -1
package: name='com.moyue.moyue_reader' versionCode='13' versionName='1.9.1'
application-label:'耄耋阅读'

$ apksigner verify --print-certs app-release.apk
Signer #1 certificate DN: CN=Maodie Reading, OU=Android, O=Maodie, L=Beijing, ST=Beijing, C=CN
Signer #1 certificate SHA-256: ac1ccc8fa21f837cfb4266a02d96c3b148e4068ba795b84f4b7c261f399fa1f3
```

`flutter test` **138/138**，`dart analyze lib test tool` **0 error / 0 warning**；
AVD 实测应用抽屉显示「耄耋阅读」+ 猫头书图标，启动正常。


## v1.10.0：下载只下 TXT、缓存退到后台、朗读位置可见

### 一、下载默认只下正文

- `downloadChapters()` 默认 `audio: false`：正文才是离线看书的必需品
- 「同时缓存朗读音频」只在 `settings.ttsEnabled`（用过一次听书）之后出现，且默认关闭；
  目录里主动勾选缓存的入口用 `alwaysShowAudio: true` 绕过这个门槛——你已经点进来了，选项就该给你
- 分享整本走 `allowAudioToggle: false`：只导出 TXT，几百兆音频不适合走聊天软件
- 音频缓存从「导出整章合并文件」改成 `warmChapterAudio()` 只落块缓存，
  播放时直接命中，不再多存一份 `chap_*`

### 二、目录可勾选章节 / 本卷 / 整本

- 目录面板右上角「选择」进入多选：点行勾选，「全选 / 本卷 / 清空」批量操作，
  底部「缓存所选（N 章）」→ 下载面板
- `DownloadRange.indexes` 支持任意跳选；`OfflineCenter.downloadChapters()` 会去重、排序、
  跳过加载失败的章
- 「本卷」按**卷名**判定：不少书源把「（第一卷）」写进每章标题，早先按 `hasMatch`
  判断会让每章都成独立一卷

### 三、缓存进度不再打扰听书

- 听书面板删掉「已缓冲」细线与「缓冲中 x/y 句」，状态行也不再提示后台合成；
  首块没合成完时仍显示「正在合成第一段音频」，因为那会儿确实还没声音
- `ChunkStore` 的全局串行锁改成**优先级队列**：`priorityNow`（正在等的那一块）/
  `priorityAhead`（后台补块）/ `priorityIdle`（预合成下一章、离线缓存）
- `TtsAudioHandler` 新增 `_fillToken`：拖动进度条 / 长按某段 / 重新播放都会 `++`，
  旧的补块循环看到代号变了立刻退出，正在跑的合成也会被 `cancelled` 中止——
  这就是「跳着听时优先保证听书体验」

### 四、朗读位置一眼可见

- 滚动模式：正在读的段落左侧画一条 accent 竖线（用 `Stack` 负偏移，不改正文宽度，不抖）
- 分页模式：补上**句子级反白**（以前只有滚动模式有），用原始字符区间切分，
  英文段落的词间空格不会被 `trim` 吃掉
- 朗读驱动换章时不再清空 `_activeSegment`，避免高亮闪一下空白

### 五、长按改成段落旁的小按钮

- 从底部弹整张面板改为 `Overlay` 浮层：四个圆形按钮（本段听 / 划线 / 复制 / 分享音频）
  贴在按下的位置，下方放不开自动翻到上方，点空白关闭
- 「分享音频」用「文字转语音」那条独立通道把这一段合成 MP3 再调系统分享，
  不影响正在播的听书进度；合成期间有进度对话框，可取消

### 六、验证

- `flutter test` **140/140**（`offline_progress_test.dart` 新增勾选章节两例），
  `dart analyze lib test tool` **0 error / 0 warning**
- AVD 实测：阅读页长按弹出四个小按钮、从本段听启动朗读并出现竖线与反白、
  分页模式同样高亮并能长按、目录多选「本卷 / 缓存所选」走通、下载面板默认只勾 TXT、
  缓存完成显示「已缓存 1 章」、段落音频合成后调起系统分享器

## v1.11.0：分享与下载合并成一套，已下载的直接发

### 一、一个出口：`shareBook()`

以前「分享」散在书架长按、阅读页分享、详情页各处，每处各自导出；现在只有一条路：

```dart
shareBook(context, item)                      // 整本
shareBook(context, item, indexes: [i])        // 单章
shareBook(context, item, indexes: picks)      // 任意几章
```

- 先查 `AppState.cachedIndexSet(item)`（一次扫目录，几千章也只扫一遍）
- **要分享的章全都在本机 → 直接 `exportTxtChapters()` 拼 TXT 调系统分享**，
  不弹下载面板、不联网
- 有缺章才开下载面板把缺的补齐，下完自动调起分享（面板进来就自动跑，不用再点一次）
- 有下载任务在跑时先提示，不排队、不抢网络

### 二、「章节缓存」改名「下载」，能分享也能删

- 设置页 → 下载（`DownloadPage`，原 `CachePage` 删掉）
- 每本书一行：`已下载 12/42 章 · 大小`，右侧直接有**分享**和**删除**两个按钮
- 展开后每章也有一个分享按钮，单章也能发
- 勾选状态下的底部工具条从「只有删除」变成「分享 N 章 / 删除 N 项」；
  跨书多选分享会提示一次只能发一本
- 已移出书架的书（只剩缓存文件）照样能分享：`exportCached()` 直接按文件路径拼 TXT

### 三、书架长按不再单列「分享」

- 「分享为 TXT（先下载整本）」→「下载 / 分享」，打开同一个面板
- 面板首屏就能看到 `已下载 x/y 章` 和 `分享整本 / 分享本章` 两张卡片，
  下面是「缓存正文（+ 可选音频）」。下载和分享在一处，不用先下再找分享入口
- 只有整本范围的面板才显示分享卡片；本卷 / 本章 / 本章到最新这些子集不显示，
  避免「只下了 5 章却出现分享整本」

### 四、详情页分享统一

- 普通书源详情页顶栏补了分享按钮，和下载按钮并列，走同一个 `shareBook()`
- 轻小说文库详情页的下载按钮改成 `showBookIo()`（同一个面板），
  下载整本/整卷的入口不变

### 五、顺带修的

- 本地导入的书 `hasCached()` 直接返回 true（正文本来就在设备上），
  分享时不再假装「未下载」去跑一遍全本
- `downloadChapters(exportIndexes:)`：分享单章不会再导出一整本
- `exportTxt()` 改成 `exportTxtChapters()` 的包装，行为不变但只剩一份实现

### 六、本机实测踩到的坑

- `cachedFile()` 一开始复用了 `hasCached()`。本地导入的书 `hasCached()` 恒为 true
  （正文本来就在设备上），于是 `cachedFile()` 返回了一个**不存在的路径**，
  导出时读文件失败被静默跳过，分享出去的是只有 52 字节抬头的空 TXT。
  现在 `cachedFile()` 单独判断文件是否真实存在，本地书改走 `TxtPart.text`
  直接把内存里的正文交给导出，也不再往缓存里多抄一份

### 七、验证

- `flutter test` **140/140**，`dart analyze lib test tool` **0 error / 0 warning**
- AVD 实测：
  - 书架长按 → 「下载 / 分享」面板显示 `已下载 8/8 章`，点「分享整本」**不弹下载进度**，
    直接调起系统分享器；导出的 `测试长夜.txt` 24330 字节（修 bug 前是 52 字节）
  - 下载页：整组分享导出的 TXT 288 字节，三章按顺序拼好；单选「第 2 章」分享
    只导出 101 字节（只有这一章）；删除后统计从 `3 章 · 232 B` 变成 `2 章 · 161 B`
  - 章节行的分享图标改成 40×40 热区（原来 27dp，实机上容易点不中）

## v1.12.0：听书重做入口与续播，下载只补缺章

### 一、听书入口拆开：按钮只开面板，播放归面板

- 阅读页底部「听书」按钮**只负责打开听书面板**，不再兼做播放/停止。
  以前点一下是「停止」，停完再进就从本章开头重播——现在停止后随时回来
  **从上次那一句接着听**（`resumeLast()`，会话的章节和句号都不清）
- 面板上的大圆键：
  - 有本章音轨 → 暂停 / 继续（图标在三角形 ⟷ 两条竖线之间正确切换）
  - 没有音轨（或会话停在别的章）→ 开始听本章
- 听书面板**全局只允许一个**（`_listenSheetOpen` 守卫），连点不会再叠一层
- 面板 ✕ 只收起，不停播；面板里的 ■ 才是彻底停止（停完可续）

### 二、默认系统语音 + 卡顿提示

- 默认语音来源改成**系统语音**（离线、不卡）；在线语音变成可选项。
  老配置一次性迁移到新默认（`settingsVersion`），之后用户再怎么选都原样保留
- 在线语音连续卡顿（前台那块合成超过 2.2 秒）后，面板提示
  「想听得更顺，可以换成完全离线的系统语音」，一键切换

### 三、跳段即出声：抢占后台合成

- 用户点「从本段听」/拖进度条 = `priorityNow`，`ChunkStore` 立刻把正在跑的
  后台补块/离线缓存**作废**（抢占代号 + synthesizer 120ms 轮询），
  锁马上交出来给前台块——不再傻等一整块旧合成跑完
- 跳转块只切 2 段先出声，剩下的播到之前再补；拖动即 `++_fillToken`，
  旧的补块循环看到代号变化立刻退出
- 播放按钮图标恒为三角形的根因：`TtsSegmentStarted` 事件到达时 `_playing`
  还没置真，服务端据此不再刷面板。现在 `_playChunk` 先立状态再发事件，
  服务的 250ms 心跳也改为以 handler 真实播放状态为准

### 四、下载：只补缺、不下断、认得全

- 分享/下载都**跳过已下载的章**（`hasCached` 秒过，进度显示「已下载，跳过」），
  补充文件不重复下载
- 每章最多重试 3 次（0.5s/1s 退避），一章失败不打断整本下载；
  音频缓存失败不算章节失败（正文在就行，想听再合成）
- `writeCached()` 写盘后校验并返回成败，失败的章计入跳过——
  以前写失败被静默吞掉，「下完一本」却识别不出已下载章节
- `cachedIndexSet()` 只认非空文件，和导出用同一把尺子

### 五、边听边读：翻页跟页、滚动跟滚

- 分页改用**原文字符偏移**把「正在读的那一句」直接映射到页码
  （`paginateSlices`）。以前拿段落前 10 个字去页文本里找，段落一跨页
  两头都找不到，页面停在原地；卷曲模式没有 PageController，现在也跟得上
- 滚动模式保持舒适区跟随（句在视野中间就不滚，避免正文一直抖）
- **默认阅读模式改成「左右滑动」**（老配置一次性迁移，可随时改回上下滚动）

### 六、验证

- `flutter test` **145/145**（新增设置迁移 4 例、分页偏移 1 例），
  `dart analyze lib test tool` **0 error / 0 warning**
- AVD 实测（在线语音出声、系统语音引擎无中文按预期报错并给「去装语音包」入口）：
  - 点「听书」只弹面板不自动播（状态「点播放开始朗读」），面板全局只有一层
  - 播放后按钮从 ▶ 变成 ‖，状态「正在朗读」，句子反白跟随；暂停变回 ▶
  - 面板 ■ 停止 → 关面板 → 再点听书 → 面板停在**第 9/42 句**，
    点播放从第 9 句继续（修前会从第 1 句重头）
  - 默认语音=系统（面板「系统语音（推荐）」选中）、默认翻页=左右（页码 1/2）

## v1.13.0：全局听书悬浮条，退出阅读页继续播、进度不再丢

### 一、听书悬浮小组件（对标番茄小说）

- 听书会话存在时，**任何页面右上角都有一张悬浮小卡**（挂在
  `MaterialApp.builder` 层，压在所有路由之上）：封面位、书名、章节名、
  底部细进度条、播放/暂停圆键、右上角 ×
- **暂停只停声音**（会话还在），**× 才彻底退出**（停止并收起，下次开始
  朗读自动回来）；卡片可拖动，松手自动停靠到最近的左右边
- 点卡片 → 进入**这本书的听书页面**：阅读页落到正在读的那一章，
  听书面板自动弹出，边听边读高亮接着跟

### 二、退出阅读页不再暂停（严重 bug）

- `dispose()` 里那句 `tts.stop()` 是根因——读着书按返回就停。
  现在退出阅读页（甚至去看别的书）**朗读继续播**，前台服务会话独立于界面
- `chapterLoader` 不再随页面销毁被解绑：**界面不在时后台照样自动接下一章**，
  通知栏/蓝牙耳机的上一章/下一章按钮在任何界面都能用
- 「下一章」永远相对**正在播的会话**算章号（`tts.activeChapterIndex + delta`），
  不再跟着阅读页翻到的章走

### 三、书架/详情进书回到上次在看的章和页（严重 bug）

- 书架点书以前不带 `startIndex`，永远从第 0 章开。现在小说/漫画都带上
  `item.chapterIndex`，并恢复保存的页码/滚动位置
- 文库详情「开始阅读」、普通详情「开始阅读」同样接上进度（新书才从头）
- 位置恢复加了护栏：只有回到「上次在看的那一章」才套用旧页码，
  跳别的章不再翻到驴唇不对马嘴的那一页

### 四、听书会话按书隔离 + 睡眠定时搬家

- `TtsChapterData` 带上 `bookId`：**别的书的朗读事件不再把当前正文翻走**、
  不再抢走换章回调（打开书 B 不影响正在听的书 A 后台续读）
- 睡眠定时器从阅读页挪进 `TtsService`：退出阅读页、切到别的界面后
  **定时照样生效**；到点全局提示「定时结束，已停止朗读」
- 读完最后一章由后台服务自己收尾（`TtsStopped(reason:)`），
  不再依赖阅读页回调；合成失败/没有下一章等提示改为**全局 toast**，
  界面不在也能看到
- 听书面板的播放键先核对 `bookId`，别的书的会话不会再被误暂停；
  定时分钟数显示实时值

### 五、验证

- `flutter test` **145/145**，`dart analyze lib test tool` **0 error / 0 warning**
- AVD 实测（在线语音出声）：
  - 书架进度「第三章 石阶」点进去直落第三章 1/3 页；跳到别的章退出再进，
    书架与阅读页都跟着更新（修前永远第 0 章）
  - 听书中退出阅读页 → `media_session` 仍为 **state=3 播放中**，
    书架页右上角悬浮条常驻（书名/章名/暂停键/进度线）
  - 点悬浮条 → 进入听书页面：阅读页落在正在读的章、面板自动弹出、
    高亮跟随到当前句（01:24 第 20/52 句）
  - 悬浮条 × → 播放停止（state=0）、卡片收起；面板点播放从停止处续播
    （第 27 句 → 28 句），卡片自动回来

## v1.14.0：悬浮条 × 语义修正 + 音频缓存自动清理 + 深色胶囊新样式

### 一、悬浮小组件：× 语义修正 + 新样式

- **× 只收起小组件，不再停掉听书后台**（修前 `×` 会调 `tts.stop()`，
  连带把后台朗读也停了）——现在 × 关了只是隐藏控件，声音继续播
- **× 修好了关不掉的 bug**（修前 `_visible` 未受 `_dismissed` 门控，
  播放中点 × 卡片依然显示）——现在收起后立即隐藏
- TtsStopped（面板停止、睡眠定时到、读完最后一章）→ **悬浮条自动收起**
- 下次开始朗读（播放上升沿 / 自动接下一章）→ **悬浮条自动回来**
- **样式重做**（对标截图）：深色胶囊底 + 左侧圆形书封 +
  中间环形进度 + 播放/暂停键 + 右侧 ×，紧凑无文字
- 点悬浮条进阅读页改用 `pushAndRemoveUntil` **回根再推**，
  反复点击不再叠出多层阅读页

### 二、音频缓存自动清理（三重策略）

- **听过即清**：听完一章（`TtsChapterFinished`）自动删除该章的
  块文件（`chk_*`）+ 时间轴清单（`chk_*.json`）+ 段落文件（`seg_*`）
- **2 天过期**：缓存文件超过 2 天自动删除，每次装载新章时检查
  （节流 5 分钟，不会每次切章都跑）
- **500MB 上限**：总量超限时按最久未使用（LRU）裁剪到 75%（375MB）
- 下载页「清理音频」弹窗补充自动清理策略说明

### 三、验证

- `flutter test` **154/154**（新增 9 个缓存清理测试），
  `dart analyze lib test tool` **0 error / 0 warning**
- APK `aapt` 核验：`versionName=1.14.0, versionCode=18`

## v1.15.0：本地书翻页卡死根治 + 全局卡死排查

### 一、分页引擎 O(N²) → O(N)（本地书卡死主因）

- **根因**：旧 `paginateSlices` 每切一页都对「剩余全文」做一次完整
  `TextPainter.layout`，N 字 P 页总代价 O(N·P) ≈ O(N²)。
  一章 10 万字 → 数秒冻结；导入的书若整本未被正确切章 → 直接卡死
- **修复**：全文只排一次版 O(N)，之后用 `getOffsetForCaret` /
  `getPositionForOffset` 坐标定位页边界 O(1)/页，总代价 O(N)
- 旧算法 `guard < 4000` 超限静默丢正文的 bug 一并消除（guard 提升到 10000）

### 二、导入切章加保险（本地书特有）

- TXT 按正则切章后，**单章超 3 万字强制二次切块**（尽量在段落边界断开）
- 此前只要正则匹配到 ≥2 个标题就按标题切，章节体长度无上限——
  「序章」+「尾声」两处匹配就可能把整本书切成一章

### 三、听书引擎死循环防御

- `_readyEnd` / `_bufferedMs` / `_fillAhead` 三处 `_pieces` 链式推进加
  `end <= start` 防御——坏缓存清单（`AudioChunk.fromJson` 对缺失字段默认取 0）
  可能产生零长度块导致无限循环
- `AudioChunk.fromJson` 增加 `end > start` 校验，坏清单直接丢弃

### 四、杂项修复

- `ChunkStore.trim()` 全套同步 IO（`listSync`/`deleteSync`/`lengthSync`）改异步，
  不再阻塞 UI 线程
- `settings_page` 7 处 `.then((_) => setState(...))` 加 `mounted` 保护

### 五、验证

- `flutter test` **154/154**，`dart analyze lib test tool` **0 error / 0 warning**

## v1.16.0：详情按钮 + 封面加载修复 + 悬浮窗旋转书封

### 一、阅读页右上角「详情」按钮

- 顶栏在分享按钮旁新增 **详情** 图标（📖），点击跳转书籍详情页
- 详情页可查看简介、目录、换源等

### 二、书架 / 找书封面加载修复

- **搜索封面污染修复**：搜索链路 `resolveUrl(src.url, cover)` 在 cover 为空时
  返回书源首页 URL（HTML），下载后解码失败 → 显示占位文字。
  现在空值直接返回 `''`，与详情页的 `absUrl` 防护一致
- **失败负缓存修复**：封面下载失败不再缓存 `null`（旧代码一次网络失败 →
  本 session 永久占位），下次进来自动重试
- **兜底选择器扩充**：搜索封面提取新增 `data-lazy-src` / `data-echo` / `data-url`
  等懒加载属性

### 三、悬浮小组件：封面替代耳机 + 播放旋转

- 左侧图标从固定耳机图标改为 **书籍封面缩略图**（用项目 `Cover` widget，
  自带网络抓取/Referer/缓存/占位符）
- **播放时封面像唱片一样旋转**（8 秒/圈），暂停/停止时停住
- 占位符从耳机改为书名首字

### 四、验证

- `flutter test` **154/154**，`dart analyze lib test tool` **0 error / 0 warning**



## v1.17.0：滑动书页不打断播放 + 「原进度 / 从本页听」胶囊

### 一、根因：手动翻页会重新合成整章，把正在播的音频打断

- `reader_page._load()` 里原有 `if (_listening && !restore && !fromSpeech) _speakCurrentChapter();`，
  手动换章或章边界滑动时会重新 `speakAll()` → `handler.loadChapter()`，**当前播放被顶掉**。
- 修复：删掉这条路径。手动换章只加载正文，**绝不重新触发朗读**；
  自动换章仍由 handler 自己发 `TtsSegmentStarted` 驱动 `fromSpeech: true` 同步。

### 二、脱离跟页状态机（纯 Dart，可单测）

- 新增 `lib/ui/listen_detach.dart`：`ListenDetach` + `firstLineAtOffset`。
  只认「本书会话活着」（`mine && !stopped && (playing || building || hasSession)`）；
  用户手动翻页 `onUserPaging()` 只置 `detached`，**完全不碰朗读服务**——播放照常继续。
- 脱离期间：`TtsSegmentStarted` 不再把正文拽回朗读句、不自动换章，
  朗读高亮也不再显示（避免冻住的高亮误导）。
- 点胶囊、长按「从这里读」等**显式认领朗读位置**的动作、以及停止/失败事件，
  都 `reset()` 恢复自动跟页。
- 用户手势与程序翻页严格区分：`ScrollUpdateNotification.dragDetails != null` 才认定手动；
  自动跟页的 `animateToPage` / `ensureVisible` 不会误触发；
  `CurlPageView` 走自定义手势，在 `onChanged` 里显式标记。

### 三、底部胶囊交互

- 脱离后底部浮出深色胶囊：**原进度** / **从本页听**。
  - 「原进度」：同章直接跳回朗读句；跨章则 `fromSpeech: true` 加载后再定位，
    用 `_pendingFollowSpeech` 等正文分页算完，且失败/无目录分支都会清标志。
  - 「从本页听」：用 `_currentPageFirstLine()` 取当前页第一段（滚动模式用视口坐标，
    分页模式用 `_pageParasOf`，失败回退 `firstLineAtOffset`）；
    同章 `seekToSegment()` 拖进度不重合成，跨章 `startFromSegment()`。
- 新增 `TtsService` 精准监听：只在「脱离中会话存活状态翻转」时重建胶囊，
  播放心跳（250ms 一次）不会放大成整页重建。

### 四、验证

- `flutter test` **167/167**（新增 `test/listen_detach_test.dart` 13 例），
  `dart analyze lib test tool` **0 error / 0 warning**


## 安装包体积：按 ABI 分包（v1.17.0 附）

### 体积构成（原 universal 包 66.7 MB）

| 内容 | 体积 | 说明 |
| --- | --- | --- |
| `lib/*/libflutter.so` ×3 | 31.9 MB | Flutter 引擎，每个 ABI 一份 |
| `lib/*/libapp.so` ×3 | 30.2 MB | Dart AOT 快照，每个 ABI 一份 |
| `classes.dex` / `res` / `assets` | ~1.5 MB | 业务资源（`assets/sources.json` 仅 43 KB） |

`lib/` 占 **98%**：universal 包把 `armeabi-v7a` / `arm64-v8a` / `x86_64` 三套原生库
全塞进一个 APK，但一台设备只会用到其中一套。

### 方案：`--split-per-abi`

```bash
flutter build apk --release --split-per-abi
```

| 归档文件 | 大小 | 适用设备 | versionCode |
| --- | --- | --- | --- |
| `耄耋阅读-v1.17.0-arm64.apk` | **22.2 MB** | 绝大多数现代真机（推荐） | 2021 |
| `耄耋阅读-v1.17.0-x86_64.apk` | 23.5 MB | x86_64 模拟器 / AVD | 4021 |
| `耄耋阅读-v1.17.0-armv7.apk` | 20.8 MB | 老 32 位机 | 1021 |
| `耄耋阅读-v1.17.0-universal.apk` | 66.7 MB | 全 ABI 回退包 | 21 |

默认交付名 `耄耋阅读-v1.17.0.apk` 已指向 arm64 分包，**66.7 MB → 22.2 MB（-67%）**。

- Flutter 会自动把 split 包的 `versionCode` 改成 `abiVersion × 1000 + 21`，
  所以从旧的 universal 包（21）覆盖安装属于升级，可正常安装；
  但**从高分版回退到低分版需先卸载**（例如 x86_64 → arm64）。
- 不建议用 `useLegacyPackaging` 压缩 `.so`：APK 能再小一半，但系统会解压一份到
  `/data`，装完反而更占空间、首次启动更慢，且失去直接 mmap 的优势。
- 未启用 R8 `minifyEnabled` / Dart `--obfuscate`：dex 与符号表合计收益不足 1 MB，
  却会提高插件反射和崩溃栈排查风险。


## v1.17.1：文字转语音工具箱「在线语音不显示」修复

### 根因：工具箱的音色列表被听书的语音来源绑死

工具箱原来直接读 `tts.voices`，而这份列表由 `TtsAudioHandler.voices()` 按
`_source`（**听书当前**的来源）加载。于是：

- 从设置页直接进工具箱、还没点过听书时，`tts.voices` 是空的，要等一次
  联网拉列表（最长 10s 连接 + 15s 超时）期间一直显示「在线音色暂时拉不下来」；
- 听书切到系统语音、设备又没装中文语音包时，`tts.voices` 是空的系统音色列表，
  此时在工具箱里点「在线语音」**并不会重新拉列表**，看起来就是在线语音没显示；
- 反过来也会串：听书是在线语音时，工具箱切到「系统语音」仍显示一堆在线音色。

### 修复

- `TtsAudioHandler.voicesFor(SpeechSource)` / `TtsService.voicesFor(...)`：
  按**指定来源**列音色，`voices()` 保留为 `voicesFor(_source)` 供听书面板用；
  工具箱不再写回全局 `tts.voices`，因此在这里切源不会影响正在听的书。
- `tts_studio_page.dart` 维护自己这份 `_voices`：
  进页面默认值仍跟听书同步（源 / 音色 / 语速 / 音调），之后可独立切换；
  切源就重新拉对应音色，并校验当前音色是否属于该来源，不属于就换成本列表第一个。
- **在线音色先用内置 `kEdgeVoices`（6 个中文音色）铺上**，不联网也能立刻看到、
  立刻合成；服务端完整列表拉到后再替换，拉不到就继续用内置的。
  加载中间在右侧显示「正在读取…」，不再误报「拉不下来」。
- 顺带修好工具箱的**语速滑块空转**：导出的是文件、没有播放器，之前 `rate`
  固定 1.0 写进 SSML。现在 `generateSpeech` 一路透传 `rate` 到 SSML；
  缓存键只在 `rate != 1.0` 时追加一段，听书链路（rate 恒 1.0）旧缓存不受影响。
  系统语音不支持变速，该滑块会置灰并标注原因。
- 阅读页「分享本段朗读音频」也改为按来源取音色，并透传语速。

### 验证

- 新增 `test/tts_export_rate_test.dart` 6 例（变速缓存键隔离、SSML 倍率、内置音色兜底）；
  `flutter test` **173/173**，`dart analyze lib test tool` **0 error / 0 warning**。


## v1.17.2：文字转语音工具箱「试听」

### 一、两处试听入口

| 位置 | 行为 |
| --- | --- |
| 参数区「试听当前设置」卡片 | 只取输入框**开头一句**合成，用来对比音色 / 语速 / 音调；输入框为空时用内置例句，不贴文字也能试 |
| 合成结果卡片上的播放键 | 直接播放刚合成好的**完整音频文件**，不重新合成 |

两路共用本页**同一个独立 `AudioPlayer`**，不会同时出声；再点同一个按钮是停止，点另一个则先停再切过去。
播放中显示进度条和时间（`StreamBuilder` 局部刷新，不整页重建）。

### 二、为什么不碰听书

- 播放器是工具箱自己 new 的，**绝不复用 `TtsAudioHandler._player`**；
- 合成走 `tts.generateSpeech()` 这条独立导出链路，不改听书的章节 / 进度 / 音色 / 语速设置；
- 试听开始时若听书正在播，先 `tts.pause()`，结束 / 停止 / 退出页面后 `tts.resume()` 还回去；
  若用户在试听期间自己从通知栏停了听书，就不会又把它拉起来；
- 两条合成链路都往同一个 `seg_` 缓存目录写，所以互斥：试听合成中禁用「合成音频」，反之点合成会先停试听。

### 三、状态与边界

- 用 `_previewEpoch` 自增作废异步结果：快速切换音色 / 连续点按钮时，旧合成的返回值不会覆盖新状态，
  取消产生的临时文件直接删掉；
- `just_audio` 的 `play()` 要到播完才 complete，所以收尾靠 `processingStateStream`（completed / idle），
  与手动 `stop()` 幂等；
- **参数变化会作废旧音频**：换音色 / 拖语速 / 拖音调时清掉上一份合成结果并停止试听，
  避免「试听是新音色，分享出去却是旧文件」；
- 试听临时文件用完即删，短句缓存仍走 `seg_*` 复用，反复试听同一句几乎不出网。

### 四、顺带修复：导出文件永久堆积

`generateSpeechFile` 按 `tts_<时间戳>.mp3` 命名，而 `ChunkStore.trim()` 只认
`chk_` / `seg_` / `chap_` 三个前缀——每合成一次就永久多留一个文件。
现在把 `tts_` 一并纳入 2 天 TTL / 500MB LRU 清理。

### 五、验证

- 新增 `lib/tts/preview_sample.dart`（纯函数 `previewSample`）+ `test/tts_preview_sample_test.dart` 9 例：
  空输入兜底、句末断句、无标点硬截、按 runes 截断不切坏 emoji/生僻字、自定义上限等；
- `flutter test` **182/182**，`dart analyze lib test tool` **0 error / 0 warning**。


## v1.17.3：语速 / 音调范围整体放大

### 一、原来的问题不只是「滑块范围小」

这组数字散落在五处，只改一处就会出现「拖得动，却被下一层夹回去」的假调节：

| 位置 | 原来 | 现在 |
| --- | --- | --- |
| 文字转语音语速滑块 | 0.5 ~ 2.0×，12 档 | **0.5 ~ 4.0×**，35 档（步长 0.1×） |
| 文字转语音音调滑块 | 0.6 ~ 1.8，12 档 | **0.2 ~ 2.2**，40 档（步长 0.05） |
| 听书面板倍速快捷档 | 8 档，最高 3.0× | **13 档**（含 3.5× / 4×），横向可滚 |
| `TtsService` / `TtsAudioHandler` clamp | rate 3.0 / pitch 2.0 上限 | 与 UI 一致 |
| Edge SSML `prosody` | rate `-50%~+200%`，pitch **`-8~+16Hz`** | rate `-50%~+300%`，pitch **约 `-48~+72Hz`** |

最要命的是最后一行：原来就算把音调拖到底，SSML 也只偏移十几 Hz，听感上跟没调一样。
现在两端都放大约 4~5 倍，低沉 / 尖细都明显。

### 二、统一常量 `lib/tts/speech_params.dart`

`SpeechRange` 集中 `minRate/maxRate/minPitch/maxPitch`、滑块 divisions、听书快捷档和
`clampRate/clampPitch`。UI、Service、Handler 全部引用同一处，不再各写一份魔法数字。

- **听书倍速**仍走 `player.setSpeed`（不重合成）；just_audio 直接把 speed 交给
  Media3 `PlaybackParameters`，没有 2× 上限，4× 能生效（音质会变差属正常）。
- **导出 / 试听倍速**写进 SSML rate，最高 `+300%`（4×）。
- 系统 WAV 没有播放器、**也不支持变调**：工具箱的语速/音调滑块在系统语音下置灰并标注；
  听书面板的倍速档对系统语音仍可用（那是播放器倍速，与音源无关）。
- 音调继续用 `+NHz` 而不是相对百分比：Hz 是既有链路验证过的单位，
  换成百分比会让没做真机验证的在线合成有被服务端拒收的风险。

### 三、放大后必须配套的防抖

40 档滑块意味着拖动会连发几十次回调，而每次回调原本都要做两件重活：

- `TtsAudioHandler.setPitch()` 会 `loadChapter()` **重合成整章**（音调进了 SSML）；
  现在数值立即生效、重载防抖 260ms 到手停再做一次；切音色会取消挂着的防抖重载
  （那次重载本来就会用最新 `_pitch`）。
- `app.save()` 是整份 `state.json` 全量序列化写盘，且 `notifyListeners()`；
  现在改内存立即生效、落盘防抖 400ms，退出阅读页时若还有 pending 会先补写。
- 滑块回调只 `setSheet(() {})` 刷面板，不再 `setState` 重建整页正文。

### 四、缓存一致性

音调最终以**映射后的 Hz** 写进 SSML，`SegmentSynthesizer.cacheKey` 现在在
`pitch != 1.0` 时记实际 Hz（`ph=<hz>`）：以后再调映射，旧的变调音频会自动作废，
不会拿到「参数变了、声音还是老样子」的缓存；`pitch == 1.0` 的听书默认缓存键完全不变。

### 五、验证

- 新增 `test/speech_params_test.dart` 6 例，其中两例逐档遍历滑块，
  断言每一档传到 SSML 的百分比 / Hz 都**严格递增**（专门防「UI 放宽但被 clamp 削平」）；
- 更新 `test/edge_speech_test.dart`（新映射与边界）+ `test/tts_export_rate_test.dart`（变调缓存键）；
- `flutter test` **190/190**，`dart analyze lib test tool` **0 error / 0 warning**。

> 未做真机验证：Edge 服务端对 `+300%` 极速与 `+72Hz` 高音调的接受度、
> 以及设备上 4× 播放的音质，需要装到手机后实际听一下。
