# AGENTS.md — 耄耋阅读（moyue_reader）项目接手入口

> 给接手本项目的 AI agent / 开发者。先看这份，再按「去哪查」深入。
> 本项目是**本地个人学习研究**，不对外发布。

## 1. 项目一句话

Android 阅读器：**小说 + 轻小说文库 + 漫画**通看、能听、能导入本地文件。Flutter 单工程，全局单例，无依赖注入，无自建路由。

| 项 | 值 |
|---|---|
| 路径 | `D:\NovelApp` |
| 应用名 / 包名 | 耄耋阅读（曾用名「墨阅」）/ `com.writer.assistant`（历史遗留，**不要改**，改了丢书架） |
| 当前版本 | **v1.26.38+207**（`pubspec.yaml` 的 `version:` + `lib/core/version.dart` 的 `kAppVersion` + `android/local.properties` 的 `flutter.versionName/Code` 三处，改版本要一起改） |
| Flutter / Dart | 3.47.5 / 3.13.4 |
| 平台 | 仅 Android（iOS 未验证） |
| 测试基线 | `flutter test` **1436 通过 / 1 skip**；`flutter analyze lib` **0 error / 0 warning** |
| release 签名 | `android/maodie-release.jks`（alias `maodie`，口令在 `android/key.properties`）——**必须长期保留**，丢失就再也无法覆盖升级 |

## 2. 硬约束（违反会直接坏东西）

1. **全放 D 盘，C 盘零写入**（只从 C 盘只读复制过 `platforms/android-35` 到 D 盘 SDK）。
2. **不另建路由系统**；新页面一律 `MaterialPageRoute`，复用现有页面结构。
3. **最小侵入**：不覆盖无关业务代码、不照搬整个第三方仓库。
4. `dependency_overrides: path_provider_android: 2.2.16` **必须保留**（2.3.x 引入 jni，需要 CMake 3.22.1）。
5. **包名 / MethodChannel / 缓存目录 / 通知渠道 ID 全部保持 `moyue` 前缀**。改包名会丢用户书架与缓存。用户可见改名只改 4 处：`AndroidManifest` 的 `android:label`、`MaterialApp.title`、`rom_guard.dart`、`rom_setup_page.dart`。
6. 设计令牌唯一源 `lib/core/ios27.dart`：禁写死颜色 / 圆角 / `Icons.*`，走 `AppColors` / `T` / `Ios27Radii` / `IosIcons`。圆角只能经 `Ios27Radii.shape()`（n=5 squircle）。可用技能 `claude-ui-design` 做界面评审与微调（见第 6 节）。

## 3. 构建 / 测试前必做

```bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=127.0.0.1,localhost
flutter test                              # 1399 项 / 1 skip
dart analyze lib
flutter build apk --release --split-per-abi   # 三 ABI，34.2 / 35.8 / 37.2 MB
```

- **不清代理**：本地 `flutter_tester` 的 WebSocket 被代理拦截，报 `Invalid WebSocket upgrade request`。
- Gradle 用户目录实际是 `D:\KazumiDev\.gradle`（不是 `.gradle-home`，后者只有未启用的镜像 init.d）。`PUB_HOSTED_URL=https://pub.flutter-io.cn`。
- 核验 APK 版本用 ASCII 路径 `build/app/outputs/flutter-apk/app-release.apk`（老 `aapt.exe` 打不开中文路径）。
- `--split-per-abi` 的 versionCode = abiVersion×1000+N；高分回退低分需先卸载。别用 `useLegacyPackaging` 压 `.so`。
- Windows 跑 JS 相关测试须 `preloadQuickJs()` 载 `test/quickjs_c_bridge.dll`。

## 4. 当前进度与未完成事项

### 已落地
- v1.26.44：**扒书从第一章开始 + 过程可看可收起**（用户：「为什么他只会扒最新一章」「显示正在扒取网页，可以直接点进去」「工作内容默认收起」）。
  - **① 只扒到最新章节的根因**：AI 给的常常是书的**详情页**，页面上那十来条链接全是「最新章节」（还倒序）。新增 `findTocEntryLink`（详情页里「查看完整目录 / 章节目录 / 全部章节」那个链接才是钥匙）+ `normalizeTocOrder`（按章号识别整体倒序并翻转，`chapterOrdinal` 认阿拉伯 / 全角 / 中文数字 / `3~标题`）+ **分卷目录展开**（目录页只列「第一卷 / 第二卷」时逐个抓卷页合并，`isVolumeTitle` 判据收得很紧）。
  - **①b 给的是「随便一章」时先回目录**（`readChapterPage`）：搜索结果/排行榜点进去的常是第 237 章，章节页上「上一章 / 下一章」会被 `readToc` 当成目录 → 做出从第 237 章开始的残缺书且不报错。判据「有上一章/下一章」或「标题是章名 + 有目录入口」，命中后顺「返回目录 / 开始阅读」回去（最多 2 跳）；**跳完仍是章节页就拒绝抓**，宁可报错也不做残缺书。
  - **② 工具进度流**：`AgentEventType.toolProgress` + `ToolArgs.onProgress` + `RunnerTool.progress`。扒书每章上报「正在扒取第 12/809 章 · https://…」，**只送界面、不进模型上下文**（进度给人看，塞给模型只烧 token）。地址在卡片里可点，用 `InAppWebPage` 在 App 内打开。
  - **③ 工具卡片改折叠**：`ToolTraceTile` 从 StatelessWidget 改成可展开卡片 —— 收起态只有一行（状态图标 + 动作名 + 摘要，摘要优先取 `data` 里的硬数字：`809 章 · 512 万字`），点击展开完整返回（可选中复制），`AnimatedSize` + `AnimatedRotation` 过渡。
  - **④ 联网来源折叠**：`WebSourceStrip` 默认只露 3 条，超出收成「还有 N 个来源」。
  - **⑤ 正文质检**（`assistant/search/article_quality.dart`）：把「像不像正文」拆成六个可算的统计量（超短行占比 / 导航词 / 标点密度 / 平均段长 / 重复段 / 广告残留），0~100 分。`dry_run` 给出机器结论而不是「看着像」；全量抓完统计可疑章；**多数章判为不像正文时拒绝入库**（做出来的会是错书）。
  - **⑥ 熔断时的假数字**：`okCount` 原先是 `total - failed`，熔断后**从没抓过的章也被算成成功**（800 章抓 100 章报「788 章成功」）。改数「手里真有正文的章」，并把 `failed`（试过但失败）与 `unreached`（根本没去抓）分开报。
  - **⑦ 自适应降速**：连续失败 3 / 6 / 9 次时请求间隔 300 / 900 / 2000ms（正常站 gap=0 保持 5 并发不降速）。熔断只有「停止」一档太粗 —— 站方多半只是嫌你太快，放慢往往就过去了。
- v1.26.43：**扒书三处静默失败补齐**（正文分页 / 目录分页 / 增量更新）。三种都不报错，用户读到后面才发现，是「假成功」里最贵的一类。
  - **① 正文分页拼接**（`assistant/search/page_pager.dart` 的 `findContentNextPage` + `article_extractor.dart` 的 `combinePages`）：盗版站常把一章拆成 `12345.html` / `12345_2.html` / `12345_3.html`，只抓第一页会得到**半章正文且无任何报错**。判据是「同模板（path 去掉数字与 `_-.` 后一致）+ 页码严格 +1」两条同时成立，外加文字过滤 `[章回节話话篇集卷]` —— 光看「下一页」这三个字不够，大量站用它指**下一章**。跨页重发的接缝段去重，但只与**上一段**比（全局去重会丢正文，小说里「他笑了」重复出现是正常的）。
  - **② 目录分页抓全**（`findTocPages` + `scrape_tools._harvestToc`）：真站把 1000 章切成 `index_1..40.html`，只读首页就做成「63 章的书」。识别 `page-links`（`<a>` 纯数字 / `<select><option>`，要求出现连续两个页码才认，防章节名恰好是数字）与 `next-link` 两种形态；页码组的**模板基准取页码自己最小的那个**，不拿首页硬套（首页 URL 里常常没有页码，`/Novel/1/` → `/Novel/1/index_2.html` 本就不同模板）。
  - **③ 增量续抓**（`readChapterCache`）：写入格式是 `章名\n\n正文\n\n`，用 `\n章名\n\n` 当锚点切回「章名→正文」。同一本书（同 `toc_url`）再跑一次，已抓好的章直接复用、只发新章的请求，800 章的更新从几分钟压到几秒。校验从严：任一章锚点找不到或正文 <100 字就整本丢弃、全量重抓——错位一章等于把 A 章正文塞进 B 章。
  - 缓存文件名带 host（`书名@host.txt`）：同一本书在不同站的章节完全不同，共用缓存会串书。
  - **④ 熔断**：连续 12 章抓不到就收手（正常站不会连错 12 次，多半是限流/封 UA），别把 800 章全打一遍、每章等 15 秒超时。单章失败重试一次、重试前等 700ms。
  - **⑤ 短目录提示**：目录 <120 章且无分页链接时，明确说「这页可能只渲染了一部分（滚动加载），抓不全」——不要让用户以为作者断更。
  - 真实站负向验证（SF `Novel/730611/MainIndex/`）：目录 63 章、分页 `none`（正确，它是 JS 懒加载）；第一章「下一页」判定为 `null`（正确，整章一页），正文 11018 字 / 240 段不增不减。
- v1.26.42：**AI 自己上网找书 / 扒书 / 造书源**（用户：「不是在我给的那堆源里找」「没有下载按钮就直接一章一章扒下来，自己做一本书，删掉广告自我识别正文」）。
  - **① 新工具 `web_fetch`（常驻，不受「联网搜索」开关管）**：抓任意页面 → 返回标题、净化正文（去 script/style，超预算时头 55% + 尾 45% 都留）、页内链接（绝对化去重）、**表单（action + 字段名）**。表单是写 `searchUrl` 的捷径：搜索页那个 GET form 的 `action` 与空值字段名直接就是 `站点/search?keyword={{key}}`。实现在 `assistant/search/page_reader.dart`（纯函数 `digestHtml`）。
  - **② 新工具 `source_add`**：把 Legado 书源 JSON（文本或地址）写进库，默认启用。AI 自己给陌生站写好规则后落库就走它；覆盖同址源（改规则再 add 一次即可）。
  - **③ 新工具 `source_subscribe`**：`list / add / sync / remove / recommend` 五种动作，管理上游书源包（几百上千条那种）。`add` 会立刻拉一次并落库；`enable` 默认 false（大包全开会拖慢搜索）。
  - **④ 新工具 `source_test`**：拿一条已导入的源试跑一次搜索，返回命中书名与详情页地址。这是造源的验收环节——规则不试，落库就是死源。
  - **⑤ 新工具 `scrape_book`：整站扒书**（用户那句「一章一章阅读扒下来」就是这个）。给目录页地址即可：自动认章节（`toc_reader.dart`：先按「第X章/序章/番外」强特征筛，命中 <3 条退回同路径前缀）→ 逐章抓（5 并发、单章 15s）→ 每章走 `article_extractor.dart` 识别正文容器（文本密度 × 链接密度 × class 语义打分）→ **剃广告**（只在短行上匹配「本章未完 / 请记住本站 / 最新网址 / 站名水印」，长句里出现站名不误杀；整段重复只留一次）→ 按目录顺序拼 TXT → `importLocalFile` 入库。`dry_run=true` 先抓 3 章验货，验过再全量。
  - **⑥ `search_novels` 加 `include_disabled`**：连库里没启用的源一起搜（用户只开了十来个，库里躺着几百个）。只影响本轮，不改任何开关；`SourceRepo.search` 与 `WebNovelService.search` 各自透传。
  - **⑦ 书架两个新工具**：`reading_stats`（本数 / 读完 / 在读 / 未翻 / 总章节 / 类型分布 / 最近在读）、`chapter_locate`（按章号或章名关键词在目录里定位，只读已缓存目录）。
  - **⑧ 系统提示词 3.12 / 3.13**：把「web_fetch 看结构 → scrape_book 直接扒 / source_add 造源 → source_test 试跑 → fetch_novel」这条链路写成明确动作序列，并禁止「找不到」一句话收工。
- v1.26.41：**真字重 + 简繁双向字形开关 + 听书一点就念 + 搜书链路实测**。
  - **① 字重 P0：三档真字重**（用户旧分析里的头号问题）。华为这套字只发 Thin/Light/Regular/Medium/Bold/Black 六档，**没有 SemiBold**。声明 `400 Regular / 500 Medium / 600 Medium / 700 Bold`：w600 精确命中 Medium，w500 也落到 Medium（Skia 对 ≥500 的请求先向上取最近），w700 才用 Bold。如果只声明 400/500/700，w600 会取「较重的最近一档」= Bold，17 号标题会粗成大标题。以前 `pubspec` 只有 400 一档，六处 w500/w600/w700 全是 Android 合成假粗体（笔画黏连、字重层级糊）。
  - **② 字体子集扩到 12206 码点**：合并「原来 7859（GB2312 + 应用用字）」+ OpenCC TS/ST 两表全部字形（新增 4347 个繁体字）。不收这部分，繁体模式下就是成片豆腐块。三档各 3.3MB，APK 31.8 → 35.7MB。顺带删掉 `HarmonyOS_Sans_SC_Light.ttf`（8.3MB、git 追踪、pubspec 从未声明 —— 纯死重）。
  - **③ 繁简语义反转（用户要求）**：从「正文繁转简（默认关，关了繁体书就显繁体）」改成**选目标字形**：默认简体，繁体书进来直接转简；设置里开关改名「繁体显示」，打开后简体书转繁。判定收敛到 `core/text_variant.dart` 一处：先跑一次 T2S 当探针 —— 有命中说明原文在繁体侧（已经是目标字形，原样返回），没命中才走 S2T。
  - **④ 简→繁词表（新增）**：`core/s2t.dart` + `s2t_data.dart`，来源 OpenCC ST 表（Apache-2.0），生成脚本 `tool/gen_s2t.py`。**不是把 4.9 万条整表搬进来**：单字表取首候选（4012 条），词组表只收「单字直译会错」的例外（9823 条）——「头发」单字译成「头發」、靠词组纠正成「頭髮」；「皇后」靠锁定条目挡住「皇後」。产物 223KB，与整表输出一致。
  - **⑤ 转换引擎抽公共层**：`core/han_map.dart` 一份算法（单遍扫描 + 词组最长匹配 + 锁定项优先 + 码点下标），`T2S`/`S2T` 各持一个实例。`t2s.dart` 从 212 行缩成 30 行薄包装，对外 API（`convert/ready/warmUp/size`）一位没变，原有 18 条测试全绿。
  - **⑥ 听书一点就念**（用户要求）：`_openListen()` 打开面板后直接开念，不用再点播放键。**不打断当前会话**：正在听本章（`_sessionMine && (playing || building)`）时只开面板；否则（没播 / 播的是别的书）自动切到本章。
  - **⑦ 搜书链路实测**：拿「恶役少爷怎么可能会是圣女」打全部 8 个文献源 —— Libgen 0 条、Standard Ebooks 0 条、arXiv 0 条、GitHub 0 条、Gutenberg 25 秒超时、**Crossref 返回 20 条纯噪音**（按「怎么可能」这种片段匹配学术论文）。结论：文献源对中文网文无效。书实际在 **SF 轻小说**（`book.sfacg.com/Novel/730611/`，809 章，VIP）。SF 的 App API 能拉正文与目录（`sf_app_api.dart`，带 `SFSecurity` 签名），但**按书名搜索的接口没打通**（`GET /novels?title=…` 等 7 个参数名全部被忽略，返回的是最新更新列表）。要走这条路得先找到真正的搜索端点，或改走 SF 网页搜索的 XHR。

- v1.26.40：**AI 聊聊按 DeepSeek 平板端重做 + PDF 阅读两个真 bug + GitHub 书源**（用户四轮反馈合并收口）。
  - **① 平板左侧常驻会话栏（可收起）**：`AssistantChatPage.build` 在 `Layout.isTablet` 时改 `Row` —— 左 `_SideRail`（288 宽，标题 / 新建 / 会话列表 / 导入导出）+ 右对话区。收起用 `AnimatedContainer` 宽度 288→0，**子项套 `OverflowBox` 锁宽 + `ClipRect`**：不加这一层，宽度动画过程中 `Text` 会被压成一列竖排字（挤变形），加了就是干净的「推出去」。顶栏返回键右侧加 `sidebar_left` 切换键（只在平板出）。手机不进这条分支，历史会话仍走原来的底部弹层。`_HistorySheet` 的列表主体抽成 `_SessionList`（弹层与侧栏共用），删除后「补一条可用会话」的约束用 `onDeleted` 回调统一。
  - **② 会话列表按日期分组**：`今天 / 昨天 / 2026年10月`（对齐 DeepSeek）。**不写「3 天内 / 一周内」**——用户找历史记的是「十月份那次」，不是「四十天前」，年月更接近人的记忆方式。`updatedAt` 是毫秒 int，不是 DateTime（踩过一次）。
  - **③ 侧栏分界线**：底色与聊天区**同色**，只用一条 1px 线（照 DeepSeek 核过：它两侧都是纯黑，靠细线划分，不是拼色）。线色用 `inkFaint @40%` 而不是 `line`——`line` 在 `#F2F2F7` 上只有 5% 对比，几乎看不见；宽度也必须 1px，0.5 在低 dpr 下会被抗锯齿摊成一层雾（真机上等于没有分界线）。
  - **④ 输入区圆角套娃（用户「外面包住对话组件的 r 角太丑」）**：旧版三层圆角各说各话——外层 `xl`(38) + 里面整宽胶囊(pill 999) + 输入框 `lg`(26)，且胶囊两端离外壳只剩 10dp，圆弧几乎咬在一起。现按 DeepSeek 重排：**只有一层 26**（`lg`，Apple 卡片档，squircle），里面不再套任何圆角容器（裸 `TextField` + 一排小胶囊）。`_modelBar` 从 `Expanded` 整宽改成内容宽度（`maxWidth: 196`）；输入框必须显式 `filled: false`——全局 `inputDecorationTheme` 是 `filled: true` + 灰底，不关就又套一层灰胶囊。
  - **⑤ 发送 / 停止键偏左（真 bug）**：动作条里 `Flexible(child: _modelBar())` 的 flex 默认 1，会和后面的 `Spacer`(flex 1) **平分**剩余宽度，发送键被推到整行中点。去掉 `Flexible`，胶囊按自身宽度排，`Spacer` 独占剩余 → 钉在最右。
  - **⑥ 空态标识换应用图标**：原来是「`accentSoft` 圆角方块 + 书本描边图标」，任何 AI 应用都能用。现用 `assets/icon/app_mark.png`（猫头 + 书，512 透明底）。源稿 `app_icon_source.png` 是 2048 + 黑底，**不进包体**：用 PIL 做黑底软阈值转透明 + 裁边 + 缩到 512（220KB），只在 pubspec 声明成品那一张。
  - **⑦ PDF 放大后上下黑边挡住内容（真 bug）**：`InteractiveViewer` 没设 `boundaryMargin`，默认 `EdgeInsets.zero` —— 放大到 2x 时内容已是视口两倍，但可平移范围钉死在零边界，超出部分既看不全也拖不动，上下被 letterbox 裁住。改成 `EdgeInsets.all(double.infinity)`；`constrained` 仍为默认 true，1x 时照旧 contain 居中。
  - **⑧ PDF 阅读了却不进书架（真 bug）**：`lit_detail_page._read()` 的 **PDF 分支直接进翻页器**，`EPUB/TXT` 分支却有 `if (item == null) await _addToShelf()` —— PDF 这条漏了一句，读完书架里没有这本书。补上后：先入库（`_addToShelf` 落的是稳定副本），再读 `_readablePath()` 返回的那份。
  - **⑨ GitHub 书源（第八个文献源）**：`lib/lit/github_source.dart`。它补的是前面七家都没有的一类——**作者自己放在代码托管上的书稿 / 开源手册 / 公版书扫描件**，raw 链接免票据直下。实现是两次请求：`/search/repositories`（`sort=stars`）+ 对排名靠前的 4 个仓库拉 `/contents/`，**根目录没有书文件的仓库直接丢弃**（不给用户点进去是 README 的空壳）。限流当正常分支：403/429 直接抛「接口限流」由 `channel` 记为该源本轮失败，不重试（重试只会把额度烧得更快），其余七家结果照常出。排在 `allSources` **最后**：不挤占经典书目，也不拖慢首屏。
  - **⑩ `text/plain` 闸门漏洞**：`LitNet` 的类型白名单把 `text/plain` 当错误页拦（防 Libgen 镜像回纯文本页），但 GitHub raw 的 `.txt` 书**就是** `text/plain`。给 `download` 加 `allowPlainText` 开关，只有 `hit.source == github` 时放开；放开时仍拦 `text/html` / `application/json`（那才是一眼可辨的伪装页）。
  - **测试**：新增 `test/github_source_test.dart` 13 条（地址拼装 / 仓库解析退化 / 目录里哪些算书 / raw 与 blob 链接 / 接入 allSources 与 `sourcesFor`）；`assistant_paper_tools_test` 由七源改八源并补 `GitHub` 断言；`lit_sources_extra_test` 的源数量 7 → 8。全量 **1488 通过 / 1 skip**；`flutter analyze lib test` 0 error。
  - **没动的一项**：字体字重（见 `iOS27风格与Bug分析.md` P0）——`pubspec` 只声明 Regular 400，但 9 个字阶里 6 个用 w500/w600/w700，Android 上是**合成假粗体**（笔画糊成一团）。补字重要引入 Medium/SemiBold/Bold 三个文件并改全站字形，影响包体与观感，单开一轮做。
- v1.26.39：**v1.26.38 平板改造的对齐尾巴 + 「先判设备」契约修正**（不新增功能，收口既有判据）。
  - **① 头部控件与内容列对不齐（找书页）**：v1.26.38 把 `PageChrome` 的 header 改成恒整屏宽（修「返回键跑到中间」），但找书页 header 里有**内容型控件**（搜索框 / 分栏条 / 源选择）——它们横贯平板整屏，下方结果网格却被 `contentMaxWidth` 收到 1000 居中，大平板上左缘差到 140dp，一眼两页拼起来。`lit_page` 当时补了 `TabletFrame`，找书页漏了。现把搜索框 + 分段行收进 `TabletFrame(maxWidth: contentMaxWidthForSize(...))`，标题行仍整屏宽（返回键贴左）。
  - **② 漫画书城此前完全没有平板适配**：无论从「找书→漫画」还是设置页 push 进来，整页拉满屏，网格列数按 1208 宽算出一堆邮票封面。`build` 现在先算 `cap = contentMaxWidthForSize(size, dense: true)`，搜索条与结果区各套一层 `TabletFrame(maxWidth: cap)`；列数改用 `gridColumnsForGaps(contentW)` 按**内容列宽**（不是屏宽）反推，计入列间隙，最后一列不再被裁半个。
  - **③ `contentMaxWidthFor` 只按宽度判平板的契约 bug**：它按 `screenWidth >= 600` 判，手机横屏 844×390 会被算出一个 1000 的上限（当前 cap>屏宽时等于没生效，但契约上违反「只有识别到平板才触发」）。新增入口 `Layout.contentMaxWidthForSize(Size)`：**先 `isTabletSize`（短边 ≥600）再按宽度给宽**。旧 `contentMaxWidthFor(width)` 保留给纯算术单测。找书 / 漫画书城 / 探索页全部改用新入口。
  - **④ 文献详情底部按钮行拉成长条**：`LitActionBar` 的主按钮（开始阅读）是 `Expanded` 整宽，平板变成一条 500dp 长条 + 三颗散落图标。现整行套 `TabletFrame(maxWidth: listMaxWidth)`，与上方正文列一致（手机不变）。
  - **⑤ 探索页平板定宽**：`_WindowGrid` 用 `LayoutBuilder` 自适应（手机 3 列 / 平板 6 列）本身没问题，但整页 content 没有上限，大平板把 6 列封面拉宽、标题横贯。补 `contentMaxWidth`（dense 口径）+ header 套 `TabletFrame`；网格读 `LayoutBuilder` 的实际盒宽，无需再改。
  - **⑥ `TabletFrame.maxWidth` 改可空**：传 `null` = 明确不收窄。省得每处写 `cap == null ? child : TabletFrame(...)` 分叉 —— 直接把可空的上限丢进去。
  - **测试**：`test/layout_test.dart` 新增 4 条（手机横屏不设上限 / 手机竖屏不设 / 平板竖横与旧重载一致 / tablet:false 不设）；`test/tablet_layout_test.dart` 新增 1 条（maxWidth=null 铺满）+ 3 条源码约束（找书页控件套 TabletFrame 且不再用只传宽度的旧重载 / 漫画书城用 `gridColumnsForGaps` / 文献详情走 TabletFrame）。全量 **1478 通过 / 1 skip**；`flutter analyze lib test` 0 error（仅测试里的 info 级 lint）。
  - **真机盲区**：平板 240dp 按钮在 8 寸小板上是否偏窄（沿用 v1.26.38）；找书页 `TabletFrame` 在折叠屏展开中途切换时是否会短暂错位（本机无折叠屏）。
- v1.26.38：**AI 文献库能力 + 平板端全页适配**（用户两条相邻反馈，一起收口）。
  - **① 文献库没有搜索历史**：新增 `SearchScope.lit`（`lib/ui/search_history.dart`），`lit_page._search` 在**发起时**记（不等结果 —— 八个源全空转的输入也是有效输入），空态先摆 `SearchHistoryBoard(scope: lit)` 再摆 `EmptyHint`。四栏（找书 / 书城 / 文库 / 文献）互不串味，各封顶 20 条。
  - **② AI 只会「看到书名就搜网文」**：根因在 `agent.dart` 的 `_systemPrompt()` —— 它只写了「三条路」（网文 / 电子书 / 快装），既没写漫画也没写文献库，还留着「拿不准就先 `search_novels`」。改成**四条路**并写明**互斥**（串着试会让论文在几百个网文站里白转十几分钟），只在「用户只给了一个书名」时才按 `search_novels → search_books → search_papers` 顺序试。
  - **③ AI 手上没有文献工具**：新增 `lib/assistant/tools/paper_tools.dart` —— `search_papers`（跑满 `LitRepo` 七个源，含 `search_books` 刻意跳过的 Crossref / Sci-Hub；支持 `source:` 限定单源；命中即 `BookSearchService.register`，卡片能直接点详情 / 重试下载）+ `download_paper`（`LitRepo.download` → 与文献详情页同一条入库口径：EPUB/TXT 走 `importLocalFile(sourceUrl:'lit')`、版式文档走 `addLitEntry`，靠 `lit://` 去重）。**没有**复用 `download_book`：那条路落的是「本地导入」，同一条论文会多出一条书架记录。
  - **④ 「付费小说抓不到」不是缺功能，是缺说明**：`WebNovelService.downloadBook` 早就内建 `_fillGaps`（每章断点续传，缺章去另外 60 个源按「章号优先、标题兜底」补），`_looksLikePlaceholder` 又会把「请先登录 / 订阅 / VIP / 已下架」判为失败不入库。补的是提示词 `3.01`：先抓、再如实汇报「共 N 章 / M 章跨源补上 / K 章实在没有」，**禁止**抓之前就断言抓不到。顺手修掉提示词里引用了**从未实现过**的 `fetch_manga`（模型会去调一个不存在的工具），改成「漫画没有整部下载工具，给候选卡片让用户自己看」。
  - **⑤ 平板全页适配（用户七条，合成一套判据）**：新增 `lib/ui/ios27/tablet.dart` 三个积木 —— `NavBack`（点击区 44×44 / 图标 18 / 行左边距 6 → **图标中心恒定 28dp**，全站唯一返回键）、`TabletFrame`（定宽居中，**先判 `Layout.isTablet`**，手机横屏 844×390 短边 390 不算平板）、`TabletActionRow`（手机上平分整宽，平板每颗封 240 居中）。21 处各自的返回键实现统一换掉。
  - **⑥ 返回键「跑到屏幕中间」的真因**：`PageChrome` 原来把 `contentMaxWidth` 同时作用在**内容与 header** 上，1200 宽屏、内容 720 时 header 也被收窄，返回键落在 x=240。改成 **header 恒整屏宽、只有内容列居中**；需要跟内容列对齐的子元素（文献库的搜索框与源条）由页面自己套 `TabletFrame`。漫画详情页同一病症（`_header` 的 `12 + side`）一并修掉。
  - **⑦ 平板上按钮被拉长**：书详情「加入书架 / 开始阅读」、漫画详情两颗、下载页批量操作条、AI 搜索胶囊全部改走 `TabletActionRow`。手机端观感不变（仍是平分整宽）。
  - **⑧ 留白补信息**：书详情与漫画详情在平板上多一条信息条（阅读进度 / 可用书源 / 字数 / 最近更新 / 来源；漫画是共几话 / 图源 / 读到第几话 / 状态 / 最新），手机端**整块不渲染**（`Layout.isTablet` 早退，否则会把目录挤出屏幕）。
  - **⑨ 「和 AI 聊聊」按大厂布局改**（参考 DeepSeek / ChatGPT 这一代）：对话列 760→820 居中、用户气泡从**实心 accent** 改成 `accentSoft` 浅底 + 正文色（一屏十几轮后深色气泡非常压眼）、输入区从「贴边底栏 + 上边框」改成**悬浮圆角卡片**、平板列表两侧多让 12dp。手机端同步变化（用户要求「手机端也跟着改」）。
  - **⑩ 探索页推荐权重**：`explore_loader` 原先把番茄 / 七猫整个**排除**在随机池外，结果全落到两千多个中小源上（用户原话「那些小书源可能推荐一些不太好的内容」）。改成**分层抽取**：第一梯队（番茄 / 七猫，按 bookSourceUrl 认，`isBigSource`）各收一桶、轮流合并保住 `kBigShare = 14` 条；第二梯队随机中小源补满剩余位置，且**优先收有作者的书**（小站采集页常常只有书名），没作者的当备胎。两段按比例**交错**排进池子 —— 不分段排的话，仓库按 `turn` 滑窗口取 24 本时滑到后半截整页就只剩杂鱼。
  - **测试**：新增 `test/assistant_paper_tools_test.dart` 13 条（工具形态 / 七源描述 / DOI 用法 / 下载走 lit 口径 / 提示词与工具表对得上 / 不许再出现 `fetch_manga`）、`test/search_history_scope_test.dart` 补 4 条（lit 栏独立 / 只落 lit / 封顶去重 / 页面源码接入）、`test/tablet_layout_test.dart` 补 13 条（NavBack 常量与渲染位置 / TabletFrame 平板生效手机不动 / TabletActionRow 手机平分平板 240 / PageChrome header 整屏宽 / 源码约束）、`test/explore_loader_test.dart` 补 4 条改 1 条（番茄七猫参与且保住份额 / 两段交错 / 没作者当备胎 / `isBigSource` 大小写）。全量 **1470 通过 / 1 skip**；`dart analyze lib test` **0 error**。
  - **真机盲区**：平板 240dp 按钮在 8 寸小板上是否偏窄；番茄 / 七猫一轮 4 个关键词 = 8 次专用接口请求，弱网下探索页首屏是否明显变慢；`NavBack` 换成 `IosPressable` 后长按是否会误触（原 IconButton 无长按语义）。
- v1.26.37：**音量键翻页 / 翻页模式图片预取 / 文库线路探测超时与缓存 / 正文繁转简**（借鉴 GitHub `sui1559/Copycopy` 的三条，第四条是它踩坑后的修正版）。
  - **① 音量键翻页**：老做法在 Flutter 侧监听 `HardwareKeyboard`，但部分 ROM（MIUI/EMUI）把音量键当系统音量**先消费掉**，Dart 根本收不到。改到原生 `MainActivity.dispatchKeyEvent` 拦：它在系统音量服务**之前**执行。三个必须做对的点 ——（a）`action == ACTION_DOWN && repeatCount == 0` 才上报，长按会连发 DOWN，不去重按住不放能翻几十页；（b）DOWN 与 UP **都** `return true`，只吞 DOWN 会在松手时被系统补一次音量调节；（c）只在 `volumeKeyEnabled` 为 true 时拦。原生只上报方向（`+1` = 音量减 = 下一页 / `-1` = 音量加 = 上一页），翻几页、什么方向、当前是不是阅读页全在 Dart 判。新开独立通道 `moyue/volume`（与 `moyue/native` 的「请求-响应」语义不同，这条是原生**主动推**）。可见性做在三处：`didPushNext` 交回音量键（被目录/详情盖住时按音量该是调音量）、`didPopNext` 收回、漫画页 `_openDetail` push 前 `active: false`。
  - **② 翻页模式图片预取**：`PageView` 没有 `ListView` 的 `scrollCacheExtent`，`PageView.builder` 默认也不开 `allowImplicitScrolling`，连紧邻页都不预建 —— 每翻一页现场 `_fetchImage`，表现为「翻过去白一下」。新增 `_prefetchPages(from, n: 3)`，起点必须是**本屏最后一张**（`i * perPage + (perPage - 1)`）：若从本屏第一张算，双页会浪费一个名额在已有的图上，下一屏仍少一张。`onPageChanged` 与 `_afterLoad` 各补一次（后者管「刚打开就往后翻」）。
  - **③ 文库线路探测**：先论证过**不能并行** —— 站在 Cloudflare 后必须走 `WenkuBridge` 常驻 WebView，而 WebView 导航只有一把钥匙（`_navGate`），跨源 `fetch()` 又被 CORS 挡。所以只能优化「串行多久」：单候选硬超时 7s（最坏从 128s 压到 28s）+ 结果 10 分钟 TTL（重复点「检测线路」零成本）+ `_probing` 重入保护（两次并发探测会互相改 `baseUrl`，两边都读到对方页面、两边都判失败）。
  - **④ 正文繁转简**（`lib/core/t2s.dart` + `lib/core/t2s_data.dart`）：词表取自 OpenCC（Apache-2.0）`TSCharacters.txt` + `TSPhrases.txt`，3227 单字 + 520 词组。**关键是没照抄 Copycopy**：它 `map['著'] = '着'` 且无词组表，于是「著名」被转成「着名」。OpenCC 的 TS 单字表里 `著` **零条目**（一对多字刻意下沉到词组层），但那只解决「不误转」，不解决「睡著」要变「睡着」。本项目的做法是：`著→着` 放进单字表，再把 `著名/著作/原著/显著/土著…` 21 个词**锁定为原文**（词表里 `键:键` 形式，值等于原文即「不转换」）。同理 `乾坤/乾隆` 锁定挡单字表的 `乾→干`，`藉` 的一对多（借口→借 / 慰藉→慰藉）也靠这一层。引擎是**单遍扫描 + 词组最长匹配优先 + 单字兜底**，全部按**码点**匹配（扩展 B 区 66 个生僻异体占两个 UTF-16 单元，用 `codeUnitAt` 当 key 会整批失配 —— 这是生成脚本第一版的真实 bug，被测试抓出来）。
  - **测试**：新增 `test/t2s_test.dart` 18 条（著名/著作 不变 / 睡著→睡着 / 乾隆·乾坤 不被 乾:干 误伤 / 藉 一对多 / 臺檯颱 / 妳牠祂 / 整句中英数字混排 / 简体串 `identical` 短路 / 扩展 B 区代理对两种宽度变化 / 幂等）、`test/key_paging_test.dart` 11 条（`keyScrollTarget` 方向与 6% 重叠与首尾钳制 / `prefetchIndices` 双页起点与不越章）、`test/wenku_probe_test.dart` 8 条（`looksLoginable` 三种判据 / 关闭公告页不误判 / 大小写敏感 / 超时与 TTL 常量）。全量 **1436 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - **性能**：繁体章 4000 字 3.7ms；简体章（绝大多数）0.43ms 且 `identical` 直接返回；词表解析 23ms 是一次性开销，已用 `addPostFrameCallback` 挪到首帧之后。
  - **产物**：APK 30.1MB（31,522,778 B）/ sha256 `d5c6ad857026718841e8025c0fade6c140881e2056f9f80deb7ac8a938894125` / badging `1.26.37 / 206` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.37.apk`。
  - **真机盲区**：音量键在 MIUI/EMUI 上是否真能被 `dispatchKeyEvent` 拦到（本机无这些 ROM）；`volumeKeyEnabled` 与前台服务共存是否互相干扰；预取 3 张在弱网下是否挤占当前页带宽。
- v1.26.36：**v1.26.35 的四处自测缺陷**（平板封面被拉成竖条 / 列数忽略列间隙裁尾列 / 标题行大字号溢出 / 找书页历史分了不该分的两栏）。
  - **① 平板上 3 列封面被拉成瘦长竖条**：v1.26.35 把 `crossAxisCount` 写死 3，平板内容区 720~1000 宽时每格到 325；而格高由 `childAspectRatio 0.58` 跟格宽**等比**（≈ 格宽 / 0.58）——「格子变大」实际是「封面被拉成一条竖条」（格宽 325 → 格高 560）。新增 `Layout.bookGridColumnsFor(contentWidth)`：**取「让格宽不超过 `bookCellMaxWidth`(180) 的最小列数」**，从 3 起逐列试到 8。手机 328 → 3 列 101 宽（正是用户要的样子）；600 屏 → 4 列 133；768 → 4 列 163；1024 → 6 列 151。列数单调、一次只加一列，不会「3 直接跳 6」。第一版是按阈值分段放宽，实测会跳档，所以改成了试算循环。`_bookCard` 里的 `_searchCardAspect` 保持 0.58 不变 —— 格宽被 180 顶住后，格高也自然被顶住。
  - **② `gridColumnsFor` 忽略列间隙，8 列时裁掉最后一列**：老实现 `(content / minCell).floor()` **完全不计 `(cols-1)*gap`** 的开销，列数越多低估越狠（8 列 × 12 = 84dp 误差），正好把每格压到 `minCell` 之下，最后一列被 `ClipRect` 裁掉半个。新增 `Layout.gridColumnsForGaps`，按 `(content + gap) / (minCell + gap)` 求解，误差为 0；漫画分段的 `_mangaColumns()` 改用它。`gridColumnsFor` 原样保留（别的调用点行为不变）。
  - **③ 纯 `floor()` 会把手机 3 列压成 2 列（本次自己踩的坑）**：328 宽 / minCell 104 / gap 12 的精确解是 2.93，`floor` 得 2 —— 但老行为是 3 列 101 宽、视觉完全能看，退成 2 列是**真回归**。所以 `gridColumnsForGaps` 加了 `tolerance = 0.05`：`per = minCell * 0.95 + gap`，328 回到 3 列，而真正的容量不足（868 要 8 列）仍会被挡成 7 列。这条容差有注释与测试双重锁定，别随手删。
  - **④ 标题行大字号溢出**：「找书」标题 + `AI` 胶囊 + 「文献库」胶囊三个固定宽元素挤在 `Row` 里，1.3~1.5 倍系统字号下 release 直接裁掉右半 —— 用户看到的按钮少一截。标题与「文献库」各自包 `Flexible` + `maxLines: 1` + `TextOverflow.ellipsis`，挤压时先省略文字而不是切按钮。
  - **⑤ 找书页两个分段的历史不该分开**：v1.26.35 在找书页的漫画分段写了 `scope: SearchScope.comic`，与「漫画书城」共了一份历史。用户说的「找书 / 漫画书城 / 轻小说文库各自独立」是**三个页面**，不是找书页内部的两个**分段** —— 在漫画分段搜过的词，切回小说分段发现历史空了，只会觉得记录被吞。整页统一 `SearchScope.novel`（三处调用点全部改常量），并加一条**读源码**的断言 `contains('app.addHistory(key, scope: SearchScope.novel)')` + `RegExp(r'scope:\s*_kind\s*==')` 不匹配，钉死「不许按分段分叉」。
  - **测试**：`test/layout_test.dart` 新增「找书结果网格列数（v1.26.36）」10 条（手机一律 3 列 / 手机封面落在 3:4 合理区间 / 平板 `cols > 3` 且格宽 `<= 180` 且 `>= 98` / 列数递增相邻档差 ≤2 / 每格不窄于 `bookCellMinWidth*0.95` / 非法宽度回落 3 / 漫画 dense 口径不裁列 / 间隙感知对照 `gridColumnsFor(868)==8` vs `gridColumnsForGaps(868)<8 && 格宽>=104` / 手机 328·358·382·406 仍 3 列、288 允许 2 列）+ `test/search_history_scope_test.dart` 补 2 条（找书页只写 `novel` 的源码断言）。全量 **1399 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - **产物**：APK 30.1MB（31,522,778 B）/ sha256 `275704db49612ce760610272fc2b0335fab4138b76734eaa235497514a882ece` / badging `1.26.36 / 205` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.36.apk`。
  - **真机盲区**：平板 4~6 列的实际疏密（尤其 5 列这种奇数档）、101dp 宽格子里 20 字以上书名单行省略的观感。
- v1.26.35：**六条用户点名需求**（设置页顺序与实验性标签 / 找书页 AI 入口 / 空态 AI 提示 / 结果三列网格 / 平板排版 / 三处独立搜索历史）。
  - **① 设置页「关于」移到最后**：`lib/ui/settings_page.dart` 的 `_sections` 顺序改为「书源 → 轻小说文库 → 漫画 → 文献 → 本地 → 朗读 → 外观 → AI 助手 → 关于」。顺序表抽成 `SettingsPage.kTitlesInOrder`（静态、可测），并用一条读源码的测试把「书写顺序 == 顺序表」钉死 —— 只测常量表抓不到「表对了页写错了」。
  - **② AI 助手分组加「实验性」小字**：`SettingsSection` 新增 `badge` 字段 → `IosGroup.headerBadge` → `IosSectionHeader.badge`，渲染成标题右侧的低饱和药丸小字（`surfaceAlt` 底 + `inkFaint` 字，不用 accent 抢标题位）。平板双窗格左栏宽只有 272dp，塞同行会挤掉标题，所以左栏的小字挂在第二行、字号收一级。
  - **③ 找书页加 AI 对话入口**：标题行在「文献库」左侧加一个 `AI` 胶囊按钮（图标复用 `IosIcons.cleaning_services_outlined` = Cupertino sparkles，与设置页同一图标）。`AssistantChatPage` 新增可选 `initialPrompt`，只预填输入框**不自动发送**（自动发等于替用户按发送键）。
  - **④ 搜不到时的 AI 提示与入口**：小说空态与漫画空态各加一颗 `GhostButton('搜不到？让 AI 帮找')`，点进去预填「帮我找一本书：<关键词>」/「帮我找一部漫画：<关键词>」。漫画只在 `_mangaSearched && _keyword.isNotEmpty` 时出现 —— 刚进页面就弹会让人以为搜索坏了。
  - **⑤ 找书结果改 3 列 × n 行网格**：`SliverList` + `BookRow` 换成 `SliverGrid` + 新 `_bookCard`（封面 3:4 + 书名 + 作者/来源数），`crossAxisCount` 写死 3（用户点名），`childAspectRatio 0.58` 保证手机格宽 101 时封面 134 + 两行字正好。点卡片仍按 `book-cover:<id>` 与详情页配对飞行。
  - **⑥ 找书页平板排版**：新增 `Layout.contentMaxWidthFor(screenWidth, dense:)` —— 手机返回 `null`（满宽），600–840 给 720 / 网格 900，840+ 给 1000 / 网格 1120。取代原来「小说写死 720、漫画 null」的分段各一套，平板上两个分段宽度终于一致。`Layout.contentTypeMaxWidth` / `contentTypeDenseMaxWidth` 两个常量保证「网格上限 ≥ 列表上限」，切分段不横向抖动。
  - **⑦ 三处独立搜索历史**：`AppState` 新增 `searchHistoryByScope`（`novel` / `comic` / `wenku`，各自 20 条封顶），`addHistory/removeHistory/clearHistory` 都加 `scope` 参数；顶层 `history` 保留并**始终镜像 `novel`**（AI 桥 `list_history` 还在读它，语义不变）。旧档只有顶层 `history` 时加载归入 `novel` —— 用户原历史不会凭空消失。抽公共组件 `lib/ui/search_history.dart`（`SearchHistoryBoard` + `SearchScope`），三处共用一套观感与行为（点词即搜、长按删单条、「清空」）。
  - 测试：新增 `test/search_history_scope_test.dart` 11 条（三范围隔离 / 删一处不串 / 各自 20 封顶 / 落盘读回 / 旧档归并 / 顶层镜像 / 脏数据不炸）+ `test/settings_order_test.dart` 10 条（关于在末位 / AI 紧随其上 / 无重复 / 源码书写顺序一致 / badge 默认为空）+ `test/layout_test.dart` 新增「内容区定宽」5 条。全量 **1387 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 产物：APK 30.1MB / sha256 `3bae550e41908f091c7649ba890664e3c724f35111118bedd4d266c080e25f1e` / badging `1.26.35 / 204` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.35.apk`。
- v1.26.34：**搜索流取消 + 三处内存缓存加帽**（资源泄漏清理）。
  - **① 搜索页切模式 / 清空不取消搜索流**：`onChanged` 里只清了 `_groups/_keyword`，`_sub`（`WebNovelService.search` 的 `StreamSubscription`）还在跑，旧模式的结果继续往列表灌；用户切到漫画再切回小说，看到的是上一轮的残留。新增 `_cancelRun()`（`_sub?.cancel()` + `_slowTimer?.cancel()` + 两处置 null），在「小说/漫画」分段切换与 `GlasmioSearchBar.onClear` 两处调用，两处同时补齐 `_searching/_slow/_failed/_note` 复位。清空输入框不再等旧流自己结束。
  - **② 漫画搜索 `await` 无法取消 → 轮次号丢弃**：`_searchManga` 是 `await manga.searchAll`，切图源/切模式没法中断协程。新增 `int _mangaGen`，入口 `final gen = ++_mangaGen`；三处 `setState`（成功 / `MangaException` / 兜底 catch）前统一 `if (!mounted || gen != _mangaGen) return;`；`_slowTimer` 先 `cancel` 再排，回调内校验 `gen == _mangaGen` —— 过期的「搜索中／慢」状态不会盖掉新一轮。
  - **③ `MangaRepository._detailCache` 无界**：每本 `MangaDetail` 带整本目录（有的站几千话），翻几十本就不还。加 `static const int maxDetailCache = 48`，写入后 `while (length > maxDetailCache) remove(keys.first)`（插入序 FIFO）。
  - **④ `WebNovelService._index` 内存侧无界**：`_indexFor` 每词一份 `_KeywordIndex`（几千条源地址），只增不减。超 `_maxKeywords * 2`（=60）时按 `at` 丢最旧，**跳过当前 kw**（正在用的那份不能被自己裁掉）。
  - **⑤ `WebNovelService._registry` 无界**：搜索结果登记表随会话无限增长。加 `static const int maxRegistry = 2000`，`register` 先 `remove` 再插（重新登记挪到队尾刷新新鲜度），`while (length > maxRegistry) remove(keys.first)` —— 保证「刚搜到、马上点进去」不会命中「搜索结果已过期」。
  - 顺带排查确认无问题未动：`PendingChapterImages`（上限 8）、`book_query._normCache`（上限 8192）、`CurlController`/`FlipController`（只存 State 弱引用）、`Cover`/`CoverFlowGate` 票据；所有 async 后 `Navigator.of(context)` 均已 `mounted` 保护。
  - 测试：`test/web_novel_test.dart` 新增「registry 超上限按插入序淘汰但保留刚登记那条」。全量 **1362 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 产物：APK 30.0MB / sha256 `ec500d943c1ce73f25d5293ede8b8f89e5b1f626cf057178a579ab7b172c14d0` / badging `1.26.34 / 203` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.34.apk`。
- v1.26.33：**搜书输入框跨页收键盘 + Dock 折射/模糊各加强 10%**（两条用户点名）。
  - **① 搜书输入框焦点跨页残留（用户：「当用户去其他功能了就关掉，不要一直在前台闪导致其他功能老是弹出手机输入键盘」）**。四个 tab 是常驻 `PageView`（KeepAlive），`SearchPage` 的 `FocusNode` 一直活着：点开输入框后切去书架/探索/设置，焦点仍在隐藏的输入框上，系统软键盘被反复拉起盖住别的页。改三处统一 `unfocus`：ⓐ Shell 新增全局 `searchPageActive`（`ValueNotifier<bool>`，`_go` 与 `onPageChanged` 都写），搜索页监听它、切走即收键盘；ⓑ 搜索页混入 `RouteAware`，`didPushNext`（从搜索页 push 详情/文献库/漫画书城）时收键盘；ⓒ 混入 `WidgetsBindingObserver`，App 退后台时收键盘。只收键盘、不清输入内容。
  - **② Dock 折射与模糊各 +10%（用户：「dock栏折射度和水滴的折射值强一点强十分之一，浅色深色模式下模糊度高一点点点加多十分之一就行，现在dock栏的可读性有点差」）**。`glass_dock.dart`：容器 `GlassBlur(4)→(4.4)`、`refractionHeight/Amount 24→26.4`；水滴 `bandFor 10→11`、`amountFor -14→-15.4`、`depthFor 0.167→0.1837`、`chromaticFor 0.5→0.55`；页面层 `pageBandFor 4→4.4`、`pageAmountFor -8→-8.8`、`pageDepthFor 0.04→0.044`。模糊提高后图标/标签与背景对比更稳，可读性根因解决；折射加强让玻璃边更厚。`ios_dock_test` 的旧数值断言同步更新（含 sliver 由 9.79 变 9.65，仍 > 边带）。
  - 测试：全量 **1361 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 产物：APK 30.0MB / sha256 `05d90a8f9ab515395ffcf0bcc3e24b1a1749c8ad42f7d5054fd9f22b6d687731` / badging `1.26.33 / 202` / 仅 arm64-v8a / 签名未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.33.apk`。
- v1.26.32：**搜索相关性排序统一 + 任务面板定时扫除死角**。
  - **① 小说搜索（`WebNovelService.search`）排序口径对齐文献**：新增公开静态 `sortHitsByRelevance`（可单测），档位改为「书名全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120」+ 命中长度 + 有作者 +24。补上原来缺的**前缀档**（以前「三体全集」只能靠长度加分勉强排上去，遇到更长的无关书名反被压下）；「书名是关键词子串」不再要求长度 ≥ 3（用户多打副标题时 2 字书名才是正主）。**排序改稳定**——`List.sort` 不稳定，同分条目每次顺序会乱跳。
  - **② 漫画搜索（`MangaRepository.searchAll`）同样升级**：抽出公开静态 `rankBriefsByRelevance`，取代原 3/2/1/0 粗打分 + 不稳定 `List.sort`。同时修一个真丢结果的 bug：原来「书名是关键词片段」（用户多打卷号/副标题，如搜「进击的巨人 最终季」而书名只叫「进击的巨人」）被当推荐位**直接丢弃**，现在命中并给 360 档。
  - **③ 任务面板（`DownloadTasksPage`）「已完成」永久挂着的死角**：原 `initState` 只排一次扫除；若打开面板时没有已结束任务，定时器跑完就不再排；此后某个**正在跑**的任务才 finish —— 这次 notify 只 setState，没人排扫除，那条「已完成」就一直挂着。改 `_onBoard` 每次表变动调用幂等的 `_ensureSweep()`，只要有已结束任务就保证有定时器在跑。
  - 测试：新增 `test/novel_manga_rank_test.dart` 10 条（小说 6 + 漫画 4，锁死口径与稳定性、空词不崩）。全量 **1361 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 产物：APK 30.0MB / sha256 `a68cd4ac807f02f61bef2ab77dc2f94ffc692c854fb3f58d25e605a868d078f6` / badging `1.26.32 / 201` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.32.apk`。
- v1.26.31：**五处用户点名修复**（阅读页插图不显示 / AI 找书无排序 / 「关于」页文案臃肿 / AI 收到的书重启后点不开 / 后台任务不可停）。
  - **① 阅读页正文插图不显示（点开大图却能看）**：`_load()` 里先 `setState(_loading = false)` 再 `await` 取图补图 → 首帧已按 `_chapterFigures = []` 把每个 `image://` 行画成「［插图缺失］」并**落进 `_paraCache`**；后续补图只改 `_lines/_chapterFigures`，段落缓存仍是旧版，永远停在缺失态。改为「取图 / 补图 / 量比例全部排在 `_loading = false` 之前」；缺失文案换成可点重试「［插图缺失，点此处重试］」→ `_recoverWenkuFigures(force: true)`，成功后清 `_paraCache` + `_paraSig` 并 `_contentRev++`。
  - **② AI 找书（`search_books`）结果无排序**：原样按「lit 源 → zlib → anna」拼接顺序返回。新增纯静态 `BookSearchService.rankByRelevance`（书名全等 1000 > 前缀 760 > 包含 620 > 反包含 360 > 沾边 120，再叠命中长度、有作者 +24、有年份 +8，同分保持原序稳定排序）。
  - **③ 「关于」页与全应用提示文案臃肿**：六个分组（这是什么 / 界面与技术 / 书源与规则 / 责任边界 / 致谢 / 反馈）全压成要点式，删散文；顺手把应用名从「墨阅」纠正为「耄耋阅读」，副标题改「本地阅读 · 离线可读」。
  - **④ AI 收到的书（网文/漫画卡）重启或换会话后点不开**：卡片原来只靠 `WebNovelService._registry` 反查，重启即空 → 一律弹「搜索结果已过期」。`NovelCardView` 现自带 `sourceUrl/bookUrl/intro/lastChapter`（随会话 JSON 落盘），`_openNovelCard` / `_fetchNovelByKey` 反查失败即用卡片字段重建 `WebNovelHit` 并 `register`；漫画卡补 `url`。
  - **⑤ 后台任务不可停 + 看板残留**：`TaskBoard.sweep()` 按 `startedAt` 判超期（刚跑完 2 分钟的长任务立刻被当超期清掉）→ 新增 `finishedAt` 从此起算；`copyWith` 的 `error ?? this.error` 无法清空错误 → 改哨兵 `const Object _sentinel`；`download_tasks_page` 加定时 `_sweepTimer` 避免「已完成」永久挂着；`AI 抓整本`（`抓取`）接停止键（`cancelFetch` + worker 逐章检查 + 保留断点续传并抛「已停止」，两处调用方不当失败）。
  - 测试：新增 `book_search_rank_test` 5 条；`task_board_test` +3（共 11）；`web_novel_test` +2。全量 **1351 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - 产物：APK 30.0MB / sha256 `042b1227890b9632beb8cf5d833dc6fe6c0ff2941fd335a89c1cfa9204d8910a` / badging `1.26.31 / 200` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.31.apk`。
- v1.26.30：**详情页三路分流 / 插图补取与整页宽 / 后台任务看板**（六件事，全是用户点名）。
  - **① 详情页误报「书源已被删除」**：`DetailPage._load()` 按「正文在哪」三路分流 —— 本机书（`isLocal`：`local`/`lit`）走新增的 `AppState.readLocalChapters(bookKey)`（读 `meta.json` 的 `chapters`；缺失/坏掉按磁盘 `<n>.txt` **真实序号**兜底）；文库书走 `_loadWenku()`（`wenku.detail` + `wenku.toc`，顺带纠正算错的 gid）；都不命中才报书源已删。EPUB / 文献阅读页不再说「书源被删」。
  - **② 轻小说读不出插图**：根因是「有标记、没文件」—— `_attachImages` 取图全失败时曾把图片行整段删掉，连「该有图」的判据都没了。改为 `return lines` 保留标记；阅读页新增 `_recoverWenkuFigures(index)`（有标记没文件 → 回站点 `chapterLines` 重取 → `writeCached` → 刷新，`_figureRecoverTried` 保证一次阅读只试一次）；`_fetchImage` 重试一次。
  - **③ 滚到插图滑不动**：`Image.file(fit: fitWidth)` 解码前高度为 0 → ListView extent 突跳 → 手势被吃。改为 `ui.instantiateImageCodec(bytes, targetWidth: 32)` 只解 32px 小图问宽高比（不占 imageCache），`SizedBox(pageW, pageW/aspect)` 先占高；`OverflowBox` 顶到整页宽；`BoxFit.contain`；**不加任何 `onVerticalDrag*`**。
  - **④ 任务看板**：新建 `lib/data/task_board.dart`（进程级单例，`begin/update/finish` + `keepFinished=10s` + `sweep`）、`lib/ui/download_tasks_page.dart`。四条链路登记：下载小说 / 合成音频 / 全源扫描 / AI 抓整本。入口：下载页 AppBar 沙漏 + 红点（`runningCount>0`）、设置页「下载任务」行（`N 个在跑`/`空闲`）。停止键按类型分派（扫描 → `stopScan(reason:'user')`，其余 → `offline.cancel()`）。
  - **⑤ 下载清单按 mtime 倒序**：`listCache` / `listComicCache` / `lit.listFiles` 全改按文件 `stat().modified` 倒序（组级取组内最大 mtime，刚补一章自动浮顶），同 mtime 再按名字稳定排序；`stat` 与取大小同批完成。
  - **⑥ 探索页去掉 mangadex 中译**：`_loadManga` 源过滤 `s.id != 'mangadex'`（它没封面、白占一个源名额），`RecommendRepository.init` 恢复旧缓存时同样跳过；`MangaRepository.detail` 源缺失不再 `?? active`，改抛 `notFound` +「图源『X』已经不在了」。
  - 测试：`task_board_test` 8 条 + `v12630_regressions_test` 8 条。全量 **1342 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- v1.26.28：**运行态按会话隔离（A 会话在跑，B 会话别被牵连）**。
  - **问题**：`AgentRunner` 是单例，`busy` / `running` 是**全进程**的；但界面上每个对话页都挂着同一个运行器，`_send()` 又只看全局 `runner.busy` 决定走「中途引导」。于是 A 会话在后台跑时，用户在 B 会话（新对话 / 别的历史）打字发送：① 这句话被 `steer()` 写进 **A 的当前轮分支**（`steer` 用 `runner.sessionId` = A 的 id），在 B 里发的消息跑进 A 的对话；② B 的输入框此时也显示成**停止键**（`_running` 取全局 `r.running`），一点就把 **A 的任务误停**。同 v1.26.4「结果跑到另一个历史记录」的病根（全局态无会话归属），方向相反：那次是「输出串出去」，这次是「输入串出去 + 误停」。
  - **改法**：`AgentRunner` 新增两个按会话判定的谓词 —— `runsFor(viewerSessionId)`（这一轮是不是在替查看者跑）与 `busyForOther(viewerSessionId)`（运行器被别的会话占着）。`_onRunner` 里 `_running = r.runsFor(_store.current?.id)`，让本页的输入框 / 提示语反映的是「**本会话**在不在跑」；`_send()` 分三路：`busyForOther` → 明确提示「另一个对话正在执行，先在那边停止或等它结束再发」（单例跑不了两轮，不能静默改道）；`runsFor(自己)` → 才走 `steer` 中途引导；否则正常 `start`。`_stopRun()` 也加会话守卫，只停本会话那一轮。
  - 测试：`agent_runner_test` 加「runsFor / busyForOther」4 条（空闲 / A 跑时 A vs B / running=false 残留 id / 无归属保守判否）。全量 **1321 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- v1.26.27：**章节插图 / 漫画图片补上「是不是真图」的校验**（v1.26.25 封面坏字节的同款病，换了个入口）。
  - **问题**：`writeChapterImages` / `writeCachedImages` 拿到网络字节直接落盘，从不校验是不是图。图床挂掉时大量站点回 **HTTP 200 + HTML**（404 页/风控页/Cloudflare 质询页/「图片已删除」提示页），全部被按 `.png` 存下；`readChapterImages` 只按后缀挑文件，于是阅读页把 HTML 当插图渲染成破图，而且每次重下都命中盘上那份垃圾（`hasCached` 认它是已下载），**永不自愈**。漫画同理（`files/comic/` 下按 `0`、`1` 命名，更是靠后缀/序号直接当页）。
  - **改法**（复用 `lib/data/cover_store.dart` 的 `looksLikeImage`）挡在三层：① 写入前过滤非图片字节（全垃圾则不建目录、返回失败，下次可重试）；② 读取时自愈 —— 读到不像图的老脏文件当场删掉并跳过（只读文件头 16 字节判魔数，大图不整份读）；③ 文库插图 `WenkuRepository._fetchImage` 的「≥100 字节」判据补上魔数校验（`<100` 挡不住几百字节的 CF 质询页），漫画 `comic_page._loadImage` 取回后同判。
  - 正文图过滤后**紧密重新编号**：阅读页按下标取图（`files[idx]`），留洞会越界；正常链路（文库 `_attachImages`、刺猬猫图片章）上游已剔除废图，压缩等于原样。
  - 测试：`mixed_image_chapter_test` 加「图片字节校验」4 条（全 HTML 写失败 / 夹一张 HTML / 老脏文件自愈删除 / 漫画过滤），并把既有假字节改成带 PNG 魔数；`image_cache_stat_test` 同步。全量 **1317 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
  - **另（同一版）修「全源扫描任务卡串到无关对话」**：`WebNovelService` 是全局单例，扫描状态没有归属，`_NovelScanTile` 在每个对话页都渲染 —— 一个对话跑完的扫描，切到别的书/别的项目对话那条「已结束」卡还挂着。新增 `_bgSessionId`（发起扫描的会话）：`search(..., sessionId:)` → `AssistantAgent.sessionId` → 工具 `ToolArgs.sessionId` 全链路带上；进度卡只在该会话显示（`scanBelongsTo`），`novel_scan_status` 工具也只汇报本会话的扫描。无归属的老状态谨慎判否。测试 `novel_scan_scope_test` 3 条。
- v1.26.26：**AI 历史会话面板补「删除」入口**。
  - **问题**：历史会话面板只有「选 / 新对话 / 导入 / 导出」，**没有删一条的入口** —— 会话越攒越多，删不掉（`SessionStore.deleteSession` 早就有，只是 UI 从没接上）。设置页还写着「可在对话页右上角『历史』里删」，与实际不符。
  - **改法**：`_HistorySheet` 从无状态改 `StatefulWidget`，每行末尾加删除键（`IosIcons.delete_outline_rounded`），点后弹单确认（红色「删除」）；同时支持左滑（`Dismissible`，`endToStart`，红底白图标）删除。两条路径共用 `_askDelete`，都先确认再 `deleteSession`。
  - **边界**：删的是「当前会话」时面板**不 pop、留在原地**继续操作；`_openHistory` 关面板后若 `_store.current == null`（把当前会话删了）就 `_newChat()` 补一条 —— 否则整页只剩空输入框，消息无处落。列表改用 `_store.sessions` 实时取值（`widget.sessions` 是打开面板时的旧快照，删完会留「幽灵行」）。
  - 测试：`assistant_session_isolation_test` 加「deleteSession 的当前指针」3 条（删当前→current 变 null 且不连坐、删非当前→current 不动、全删光不抛再补一条）。全量 **1310 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- v1.26.25：**转向非 AI 模块 + 三处界面/体验反馈**。
  - **封面坏字节污染（真 bug）**：`CoverStore` 拿到网络字节就落盘并被 `pin` 钉住，但从不校验是不是图。不少书源的封面地址实际回 404 页 / 风控页（HTTP 200 + text/html），这坨 HTML 被按 sha1 存成「封面」且永不淘汰 —— `Cover.errorBuilder` 只画占位，表面看不出，但那本书从此**再也取不到封面**（`load()` 走磁盘命中把 HTML 又交回来，重启也一样）。新增 `looksLikeImage()`（JPEG/PNG/GIF/WebP/BMP/AVIF 魔数）挡在三条入口：网络取回、磁盘命中（读到脏文件当场删）、写盘（二层兜底）。旧版本已存下的脏文件读取时自愈删除，下次重抓。`CoverStore.netFetch` 提成可注入入口供测试与「AI 抓书落本地封面」复用。
  - **AI 抓的书 = 手动下载的书**：`WebNovelService.downloadBook` 以前「拼整本 TXT → `importLocalFile`（sourceUrl='local'）」，落成纯本地书 —— 进不了详情页（`sourceByUrl('local')` 查不到源），抓时拿到的封面也丢了。改为「按书源书入库」：Book 带真实 `sourceUrl/bookUrl/coverUrl`，章节表用源站目录，正文逐章写进**章节缓存**（阅读器缓存优先，离线可读），封面字节校验后落 `files/local/covers/<id>.img`（`file://` 优先级最高，不被换 CDN 弄丢）。点进去能读、右上角能进详情页、书架有封面。
  - **探索页（原「推荐」）**：顶栏大字改「探索」；小说改为「随机挑 7 家书源 + 随机关键词搜，只留带封面的」（`lib/recommend/explore_loader.dart`），不再钉死番茄榜单；漫画改为「全部图源洗牌各搜一个词 + 腾讯榜单兜底，只留带封面的」，不再固定腾讯/快看/包子几个种子。
  - **AI 聊天顶栏**：删掉和右侧功能键挤在一行的「AI 助手」大字（含「实验性」徽标），只留功能键；写作专家是否启用改由该键高亮表达。
  - **设置页**：顶栏大字「我的」→「设置」。
  - 测试：新增 `explore_loader_test`（5）；`cover_store_test` 加「坏字节不污染缓存」4 条（含旧文件自愈）。全量 **1307 通过 / 1 skip**；`flutter analyze lib test` **0 error / 0 warning**。
- v1.26.24：**把「静默收场」的三个坑补上**。
  - 摘要那 2–5 秒界面全静：新增 `AgentEvent.compacting` / `AgentRunner.compacting`，气泡里显示「正在整理上下文…」。以前用户只会看到内容停住不动，反复点发送。
  - 用满 `_maxRounds=6` 静默收场：界面上「正在思考」突然消失，用户以为 App 挂了。现在报「连续调了 6 次工具还没收敛，说『继续』我就接着做」。
  - 会话在后台那一轮跑到一半被删：`appendToBranch` 原来返回 void，写不进也照跑 —— 白烧 token 给一个不存在的地方。改成返回 `ChatMessage?`，`agent` 收到 null 立刻收工，`steer` 收到 null 不记账（否则收尾会以为「有话没答」，再起一轮去答一句不存在的历史）。
  - 测试：`assistant_session_isolation_test` 10（+2）。全量 **1298 通过 / 1 skip**。
- v1.26.23：**又一轮 bug 扫（六个，都是静默出错那种）**。
  - 附件读 GBK 文本是一屏「锟斤拷」：`AttachmentReader._decodeText` 只按 UTF-8 宽松解，不抛错、全是替换字符。改成「UTF-8 严解 → GBK → 宽松」三级（`decodeBytes`，复用已有的 `fast_gbk`）。
  - 一轮里模型同时调两次同名工具（「读第 1 章和第 2 章」）时，`AgentRunner` 只按名字找未完成项 → 第二个结果盖到第一个上，界面上那一行永远停在「执行中」。改为先按 `callId` 认。
  - 运行中带附件发消息：`_send` 的 steer 分支只清了 `_input`，没清 `_attachment` —— chip 留着，下一条又发一遍同样的正文。
  - `_resolveBook` 用 `contains('')` 兜底：书名全是标点时 key 为空串，`contains('')` 恒真，**静默返回书架第一本**，模型拿别的书的正文答题。加空 key 判否。
  - `find_in_book` 多词搜的「共 N 处」用 `terms.first` 的计数：搜「萧炎 药老」会把只出现萧炎的 80 处全算进「共 N 处」。改成取各词最小值。
  - `_buildMessages` 的条数窗口在摘要游标推起来之后还在砍尾巴（摘要白压）；同时摘要失败时没有兜底预算。改为：`covered > 0` 时不按条砍，另加 `ContextCompactor.fitBudget` 硬预算（保留最近 8 条，切完挪过孤儿 tool）。
  - 测试：`context_compact_test` 21（+3 硬预算）、`attachment_test` 11（+1 GBK）。全量 **1296 通过 / 1 skip**。
- v1.26.22：**把 v1.26.21 里的六个真 bug 修掉**（都是「用着用着才炸」的那类）。
  - `ArtifactStore.update` 只传 `rename` 不带 content 时，`content ?? ''` 会拿空串覆盖 —— **整章正文被抹成 0 字节**。现在 content 为 null 就读回原文。
  - 写产物改成「同目录 `.tmp` → rename」原子写；启动读盘时顺手清掉上次被杀留下的 `.tmp`。
  - `save` 文档写着「同名加序号」但代码从来没加：列表里会出现两个「第1章.md」，`update_artifact` 按名字找直接歧义。现在真加「(2)」「(3)」，改名撞名也加。
  - `ContextCompactor.fingerprint` 原本用 `Object.hash`：Dart 的字符串 hash 由**进程级随机种子**决定，而指纹要落盘 —— 每次冷启动都对不上，摘要永远被判「历史变了」重压一遍。改自写 FNV-1a（`stableHash`，测试钉死 `abc → 440920331`）。
  - `ContextSummaryStore.load()` 把 `_loaded = true` 放在 await 之前：第二个会话拿到空表后 `_persist()` 会把**别的会话的摘要整条写没**。改成 Future 闸门（`ArtifactStore.load` 同样处理，两个页面同帧打开时文件会被列两遍）。
  - `contextMessages` 硬切窗口可能落在「assistant(tool_calls) → tool 结果」中间，请求以孤儿 tool 开头 → 网关 400 且报错看不懂。新增 `ContextCompactor.dropOrphanTools`。
  - `AgentRunner.stop()`：`_sub.cancel()` 之后 Dart 不再回调 `onDone`，`_launch` 卡在 `await done.future` 上永不返回 —— 按一次停止漏一帧。现在 `_done` 存字段，stop 时主动 complete。
  - 测试：`artifact_update_test` 14、`context_compact_test` 21。全量 **1292 通过 / 1 skip**。
- v1.26.21：**自动上下文压缩 + 产物原地改 + 预热认插电**。
  - 自动压缩（`lib/assistant/core/context_compactor.dart`）：`clipHistory` 只会截断，砍掉的往往是「用户第 3 轮说过的设定」，到第 20 轮模型就跑偏。现在估算超 24k token 时把最早一段（连同上一次摘要）压成四段式摘要（目标 / 已定事实 / 已完成 / 待办），游标往前推、摘要存 `assistant/summaries.json`。摘要塞进 **system 消息**（DeepSeek 要求 system 在最前，夹中间直接 400）；摘要失败就跳过本轮压缩，退回截断；游标带指纹，分支切换 / 重新生成改短历史就作废重来。一轮最多压两段（串三次摘要用户会以为卡死）。删会话 / 清空历史同时丢摘要。
  - `update_artifact` + `list_artifacts`：以前只有 `create_artifact`，让 AI「把刚才那章改一下」只能再存一份，改三次就是三个「第1章(2).md」。现在按 id / 完整名 / 片段找（`ArtifactStore.match`，三级匹配、命中多个就报歧义不瞎猜），`update` 保 id 不动、`append` 接文末、改名时删旧文件、8MB 上限拒写。产物页超过 8 个才出现搜索框。
  - 预热认插电：原生通道加 `batteryState`（`ACTION_BATTERY_CHANGED` 粘性广播，`registerReceiver(null, …)` 不用注册监听）。插着电则时间窗放开（用户原话「插着电其实什么时候都可以补」），拔电回落深夜窗口。顺手补了 v1.26.19 的漏洞：窗口外 `_arm()` 直接 return，之后没人叫醒它 —— 22:50 打开 App 的人整夜都不会预热；现在 `_scheduleWake` 每 5 分钟回来看一眼。
  - 测试：`context_compact_test` 15（token 估算、切点三重边界、转写截断、摘要落盘）、`artifact_update_test` 10（三级匹配、替换保 id、追加、改名删旧、超限拒写、落盘重读）、`index_warmer_test` +4（插电放宽、下一窗口、轮询间隔）。全量 **1285 通过 / 1 skip**。
- v1.26.20：**停止键真的停 + 半截内容不丢 + 历史压缩**。
  - `LlmFcClient.abort()`：`HttpClient.close(force: true)` 掐断在飞的流，抛 `LlmAborted`（和普通异常分开 —— 一个要报错，一个要保留半截正文）。以前只置「已取消」标志，HTTP 流照样吐字，用户按了停止还得等十几秒才安静，那段时间 token 白烧。
  - `AssistantAgent.abort()`；`_runImpl` 新增 `on LlmAborted` 分支：把已生成的正文/思维链落盘成一条 assistant（`partialReply`：空内容返回 null，绝不写空消息；不带 toolCalls，带了会和 tool 结果配不上对 → 网关 400）。`AgentRunner.stop()` 先 abort，实时文本延迟 400ms 再清 —— 否则用户会看到「内容消失一下又从历史里冒出来」。
  - `AssistantAgent.clipHistory`：发请求前把**更早的**长文本压短（最近 8 条原样，更早的 tool 结果留 900 字、助手正文留 1600 字，并写明「要看细节就再调一次工具」）。不改原消息（`ChatMessage.withContent` 复制），`toolCalls` / `toolCallId` 必须带过去。真问题的量级：一轮 `read_book_text` 12k 字，三五轮就顶穿 64k 上下文。
  - 测试：`llm_abort_test` 4（真起 `HttpServer` 慢流验证中断、前半段已收到、正常流不受影响）、`history_clip_test` 12（压缩边界、不污染原消息、partialReply 空/半截/思维链）。全量 **1256 通过 / 1 skip**。
- v1.26.19：**夜间索引预热 + 书内搜索 + 产物分享**。
  - 夜间预热（`lib/assistant/search/index_warmer.dart`）：23:00–07:00、App 在前台、连续 90 秒无触摸时，按最近搜索顺序把没扫完的关键词接着补。每个关键词 4 分钟预算，每处理一个源问一次 `stop` —— 退后台 / 天亮 / 关开关当场收工。开关存 `assistant/index_warm.json`，**不进 `ReaderSettings`**：那份设置是全字段手写构造（改一个字段要同步四处拷贝），漏一处就会把用户的字号/语音/外观重置回默认值，一个布尔值不值得冒这个险。设置页 AI 助手 → 「夜间索引预热」卡片：开关 + 还剩几个词 + 「现在补一轮」。
  - `WebNovelService` 把原 `_runBackground` 抽成 `_scanRest(kw, limit, {visible, budget, stop})`：`visible: false` 时不碰界面那组 `_bg*` 状态（用户正搜别的书时进度条不会被预热顶掉）。配套 `warmKeyword` / `backlogKeywords` / `worthWarming`（静态纯函数，可直接测）。
  - `find_in_book`（只读）：按关键词在书里搜位置，返回命中章节 + 前后 40 字片段。本地书扫全部章节；在线书**只扫已下载章节**（不联网，几千个请求会打爆源站）。6 秒预算 / 默认 600 章 / 最多 30 处；多词空格分隔 = 同时包含。
  - 系统提示词 3.05：跨章查找（「这个人物前面出现过吗」）先用 `find_in_book` 定位，再用 `read_book_text` 读那一章，禁止从第 1 章硬读；搜不全要如实说只下载了 N 章。
  - AI 产物预览加「复制全文 / 分享文件」（`Native.shareFile`，按扩展名给 mime）——产物是真文件，分享是用户把 AI 写的东西带走的唯一出口。
  - 测试：`index_warmer_test` +9、`book_read_search_test` +13。全量 **1240 通过 / 1 skip**。
- v1.26.18：**AI 产物 + 附件导入 + 只读读书**。
  - 语音输入的麦位换成「圆圈里一个加号」：`Native.pickFile()` → `AttachmentReader` 读成纯文本（TXT/MD/CSV/JSON/HTML/EPUB/DOCX；**PDF 明确不支持**，中文 PDF 子集字体抽出来是乱码，宁可不给），作为 `【附件：name】` 拼在用户这句话后面一起发。输入框上方有 chip 可取消；超长截到 30k 字并标明。
  - 用户气泡超过 240 字折叠（点开看全文）—— 带附件的消息动辄几万字，不折叠会把对话顶穿。
  - 标题旁加「实验性」小标；顶栏新增「AI 产物」入口（`ArtifactsPage`）。
  - `ArtifactStore`（`<files>/assistant/artifacts/` + `index.json`）+ `create_artifact` 工具：模型可以把成品存成 .md/.txt/.csv，kind = chat / writing / note；产物页可按「全部 / 文件 / 写作章节」过滤，点开预览（可选中文本），长按删除。
  - `read_book_text`（只读）：按书名 + 章节号/章节名取正文，本地书走 `app.readLocalChapter`、远端书走 `readCached → sources.loadContent`，默认取 12k 字、可用 `offset` 续读。**没有写入工具**，系统提示里明确「书只能看不能改，要改写就另存一份产物」。
  - 测试：`attachment_test` +10（TXT/截断/HTML 去标签/PDF 拒收/空文件/文件名清洗）、`artifact` 命名边界。全量 **1218 通过 / 1 skip**。
- v1.26.17：**抓取断点续传 + 跨源补章 + 书名降级 + 书源健康度**。
  - 断点续传：每抓成一章就落 `novel_fetch/.work/<key>/c_0007.txt`，重进同一本书先扫已抓的、只补缺的；入库成功后清工作目录。
  - 跨源补章：本源缺的章（付费墙/需登录/下架）→ 拿同名书（`NovelQuery.sameTitle`，短书名不靠互含）去别的源，按「章号优先、标题主干兜底」（`NovelQuery.sameChapter`）对齐后补正文，最多试 6 个源。
  - 书名降级：`NovelQuery.variants()` 去书名号 → 去副标题 → 去「全文阅读/完本/精校版」→ 去标点；`search_novels` 整串无结果时最多再试两个变体。
  - 书源健康度：每个源记 ok/fail/累计耗时（`source_stats.json`，3 秒节流落盘），`SourceRepo.scoreFrom` 算出 -40~+36 的分，搜索排序「权重 ×100 + 健康分」——死源与慢源自然沉底。
  - 测试：`novel_query_test` +13、`source_health_test` +7。
- v1.26.16：**AI 任务脱离页面存活**。
  - 新增 `AgentRunner` 单例：自己订阅 agent 事件流、自己写会话、维护「跑哪个会话 / 流到哪 / 有哪些工具在跑」。聊天页只是观察者 —— 退出对话不再取消任务，要停只能按停止键。
  - 发送键在运行中变成「圆形 + 方块」停止键；点击 `AgentRunner.stop()`（`AssistantAgent.cancel()` 置位，当前 HTTP 结果丢弃、后续工具不再执行）。
  - 连续会话：运行中继续发消息 = 中途引导。话写进**当前轮分支**（不新开一轮），下一轮模型就能看到；`onRoundStart(messages)` 用「这一轮真正发出去的消息」判断插话是否已被带入，没带入就在收尾后自动续一轮，既不漏答也不重复答。
  - 语音输入入口删除（麦克风按钮、频谱、录音方法、`_SpectrumPainter` 全清）。
- v1.26.15：**空会话推荐问句改成每天一组**（`ChatSuggestions`：进页面才检查、当天只生成一次、用内置免费源、失败留兜底），点击只填入输入框并把光标放末尾，不直接发送；系统提示加「工具可用即用」（不拿版权/付费墙当挡箭牌、不劝退）。
- v1.26.14：**撤掉「封面离屏就不加载」**（v1.26.13 的做法被用户当场否掉：「不要在其他书远离屏幕了就关掉他封面的加载，一直在内存中」）。
  - 为什么撤：离屏停掉取图，滑回来就得重走「读盘/联网 → 解码」，而且内存里字节被淘汰后是**新的 `Uint8List` 实例** → `Image.memory` 的 imageCache key 变了 → 重新解码。用户要的是「一直留着」，掐掉加载正好相反。
  - `CoverFlowGate` 删除 `setVisibleRange` / `inWindow` / `windowRev`，`_pump()` 不再按位置过滤；书架页删除 `_updateCoverWindow()` 与三处调用。**保留**滚动期 `setScrolling(true)` 暂停取图（停稳 80ms 续上）与「一次一张、按书架位置排队」。
  - `CoverStore._remember` 淘汰改为**先淘汰没钉住的**（搜索/推荐扫过的临时封面），书架封面（`pin` 过）最后才动；全被钉住时仍按最旧淘汰一次 —— 内存上限是硬线。
  - 表单类 sheet 新增 `tint` 入口（`showIosSheet` / `showSheet`）：Z-Library 登录用 `AppColors.surface` 98.5% 不透明底色。设置页背后是密集文字，玻璃默认只挡六成，模糊后的字影照样透上来，看着就是「两个东西重合」。模糊层一行没删，只把 tint 调实。
  - 测试：`cover_flow_gate_test` 换掉 6 条窗口测试，新增 3 条「离屏照样出图 / 混排仍按位置先后 / 离屏卡住也不堵死」。全量 **1176 通过 / 1 skip**。
  - 产物：APK 31,260,634 B / sha256 `e2cca6ec659b6b336691107c29827ea87b75628c7b273acd82ec259c433abfa1` / `libapp.so` 14,353,288 B / sha256 `57b20f7d1795aacaf58d2bb02beeeaec3074d7d0477336102e97230a0dd19f39` / badging `1.26.14 / 184` / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.14.apk`。
- v1.26.13：**书架封面按「可视窗口」加载**（**v1.26.14 已撤销**，留档说明当时为什么这么想）。`Sliver` 默认在视口上下各多留 250dp（`cacheExtent`），那些已经滑出屏幕但还活着的格子以前照样 `peek` / `readAsBytes` / 联网 / 排队出图。
  - `CoverFlowGate` 新增可视窗口（`setVisibleRange(from,to)` + `windowRev`）：`_pump()` 只放行窗口内的票，窗口外的票**留在队列里等着**（不 `abandon`，滑回来即刻接着出图，不重新发请求）；`order < 0`（置顶续读卡）永远算可见。
  - `Cover._kick()` 在窗口外**直接返回**，不 peek、不读盘、不联网；窗口滑回来时由 `windowRev` 唤醒并重新领票。
  - 书架页 `_updateCoverWindow()`：`scroll.pixels / 行高` 估算首末行，**上下各留 3 行余量** —— 算歪了最多多加载十几张，漏掉正在看的那一行则是满屏灰（不可接受）。滚动中每帧算、停稳 80ms 再算、首帧 postFrame 算，`dispose` 时 `setVisibleRange(-1,-1)` 恢复不限（其它页面照常加载）。
  - 测试：`cover_flow_gate_test` +6 条（窗口外不放行 / 滑进窗口自动放行且不必重新 request / 负数下标恒可见 / 恢复不限 / 窗口只在真变化时通知）。
  - 产物：APK 31,260,634 B / sha256 `23a4a767998b4feed278439015eedad4f348bb300af998551950c37d072157fe` / `libapp.so` 14,353,288 B / sha256 `8f5b749ea5007d0f830959c2e1ee7c341c54de4598f24dddb038d197ec481f70` / badging `1.26.13 / 183` / 仅 arm64-v8a / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.13.apk`。
- v1.26.12：**全源搜索改两段式 + 思维链可折叠 + 回答标注模型与生成时间 + Z-Library 登录改内置镜像选择**。
  - **两段式搜索**（`web_novel_service.dart` 重写 `search`）：2460 个源在 20 秒 / 6 并发下最多只能跑 40~80 个，旧实现到点 `sub.cancel()` 把队列全掐了，排在后面的源永远轮不到 —— 这是「搜不到冷门书」的真因，不是权限问题。
    - 第一段：只跑权重最高的 60 个源（20s 必返回），模型立刻能回话；第二段：`_startBackground()` 用 10 并发把剩余源扫完（上限 10 分钟），命中即 `notifyListeners()`（节流 2s / 30 源一次，否则 2460 次重建整页）。
    - **索引**（`<files>/assistant/novel_index.json`）：按关键词存 `{at, scanned[], hits[]}`。`scanned` 是断点续扫的依据（下次搜同一个词从上次停的地方接着扫），`hits` 让常见书下一次近乎秒出；只保留最近 30 个关键词（每个装着几千个源地址，全留着会长到几 MB）。
    - 新增 `novel_scan_status` 工具 + 聊天页 `_NovelScanTile` 进度条（「已扫 1200/2460 · 新增 5 条」，可点开挑一本直接抓整本）。
    - `SourceRepo.search` 新增 `skipUrls`（第二段用它跳过已扫过的源）。
  - **思维链**：`streamChat` 识别三种字段（`reasoning_content` / `reasoning` / `thinking`），走 `onReasoning` → `AgentEvent.reasoning` → 独立缓冲区。**只进 `toStorageJson`，绝不进 `toJson`** —— 回填给模型多数网关直接 400。界面 `_ThinkingPanel` 默认展开、正文一开始输出自动收起、点标题随时展开；用户手动点过之后不再自动折叠。
  - **回答元信息**：`ChatMessage` 新增 `at` / `model`（消息自身的时间戳，不是会话 `updatedAt` —— 同一轮里工具消息会不断刷新它）。操作条下方单独一行：`模型名 · 11月26日 22:35 · 12.4 秒 · 1.2k tokens`；服务端不回报 token 就只跳过那一段，不估算。
  - **Z-Library 登录**：以前是裸 `showModalBottomSheet(backgroundColor: Colors.transparent)`，弹窗内容直接浮在设置页文字上（两层字叠一起，截图为证）。改用标准 `showSheet`（玻璃背板 + 暗色遮罩 + 抓手），表单包 `SingleChildScrollView` 防键盘顶出。域名从「必填输入框」改成**一排内置镜像 chip**（`ZlibEapi.fallbackHosts` 扩到 12 个）+「自动（逐个试）」+「自定义」，已保存的自定义域名自动进自定义模式。
  - 测试：`llm_reasoning_test` 5 条（reasoning 不进请求体 / 空值不落盘 / 往返不丢 / 旧会话不炸）+ `novel_index_test` 4 条（`hitFromJson` 往返后 key 必须一致 —— 变了就会「搜得到但下不了」）。
  - 产物：APK 31,260,634 B / sha256 `918ebf5a1d3cfcde5afc1581573c9d2b81a3220dd03c527800bdce2e604b92c8` / `libapp.so` 14,353,288 B / sha256 `e4627a8cbd2001e9f9a4a1aa1497f338ba53a72817b015663ad0055546dfacd0` / badging `1.26.12 / 182`。
- v1.26.11：**AI 终于能搜 / 下中文网络小说（全本），并补齐导出、模型列表、消息菜单、EPUB 阅读**。这是用户报的一批问题里最核心的一组。
  - **新增「第三种书」检索与整本抓取**（`lib/assistant/search/web_novel_service.dart`，新）：AI 以前只认识文献源与 Z-Library/Anna's，`search_books` 打的是 LibGen/Gutenberg/arXiv —— **中文网文一本都搜不到**，模型只能答「没找到」，用户看到的就是「只能在线阅读」。
    - `search_novels` 工具：把关键词同时打到**本机启用的全部书源**（2460 个），并发限流 + 单轮 20s 预算，按「书名+作者」去重、按相似度排序，返回带 `key` 的候选。
    - `fetch_novel` 工具：详情页 → 目录 → **逐章并发抓正文（5 路）** → 拼 UTF-8 TXT → 走既有 `importLocalFile` 管线入库。抓完是**离线可读的本地书**，源站以后挂了也能读。
    - **「还没跑完多少源」不能拿 `landed` 去减**：每个源无论有没有命中都会上报一次事件，`landed` 只统计「有命中的源」。冷门书在几百个源里全空时，用 `landed` 算会把 pending 说成几百 —— 界面看起来像卡死。现在单独记 `reported`。
    - **章节标题必须过导入管线的正则**：sfacg 那种 `1~前世今生`、`☆ 序` 认不出来，整本书会被切成「第 N 部分」。`importer.dart` 新增 `looksLikeChapterTitle()` + 正则补 `数字~标题` 分支（**不认 `.`**，否则「3.5米」这种正文行会变成章节），拼 TXT 时认不出的标题补 `第 N 章` 前缀。
  - **EPUB 打不开、报「书源已被删除」**（真 bug）：`Book.isLocal` 只认 `sourceUrl == 'local'`，而文献库把 EPUB 导成 `'lit'` → 阅读器当远端书去查书源，查不到就抛这句。判据改成「正文在哪」：`local` 或 `lit` 都算本地。`_dropLocalDuplicates` 同步收紧，仍只删 `local://`，不误删文献原件。
  - **格式转换器**（`lib/data/book_convert.dart` + `convert_tools.dart`，新）：`convert_book` 把书架上任何一本书导出成 **EPUB3**（mimetype 不压缩且首位、container.xml、opf、nav、每章一个 XHTML）或 TXT。**用 `archive` 手写，没引第三方 epub 库**。EPUB 的每个 XML 部件都有单测用 `xml` 包解析一遍 —— 转出来打不开是最难查的失败。MOBI/AZW3/PDF 明确不支持（硬转出来是坏文件）。
  - **配置页可直接拉取模型列表**（`LlmFcClient.fetchModels`）：`GET {base}/models`，兼容 `data[].id` / `data[]` 字符串 / `models[].name` 三种形状；地址里带 `/chat/completions` 也能换对。空列表 = 该网关没实现 `/models`，退回手填，不当成错误。
  - **回答下方标注耗时与 token**：`ChatMessage` 增加 `elapsedMs/promptTokens/completionTokens`（只进 `toStorageJson`，**不进请求体**）。`usage` 在流里可能出现于 `choices` 为空的那个 chunk，所以必须在判断 `choices` 之前取。**服务端不回报就不显示 token**，绝不按字数估算 —— 假数字会被当成真账单。
  - **长按自己的提问 → 悬浮菜单**（复制 / 修改 / 追问）：用 `showMenu` 定位在手指处。修改 = 原话放回输入框（**不删历史**：删了就没法对照原来问的是什么）。
  - **应用内浏览器**（`lib/assistant/ui/web_view_page.dart`，新）：联网搜索的结果条以前**点不动**（纯文字），现在点一下进 `InAppWebPage`（`MaterialPageRoute`，不新增命名路由）。**不复用常驻的 `GoWebChannel`** —— 那是给 Z-Library/Anna's 抓取用的单例，塞用户浏览会污染 Cookie 与 JS 通道。只放行 http(s)，`intent://` 之类在导航回调里直接拦。
  - 测试：`web_novel_test` 8 条（标题识别、`3.5米` 不误判、补前缀、key 唯一）+ `book_convert_test` 12 条（mimetype 首位且 STORE、container 路径、opf itemref 数、XML 全部可解析、转义、文件名）+ `model_list_test` 11 条（地址拼接 5 条含带 `/chat/completions`、三种响应形状、去重排序）。
  - 产物：APK 31,195,094 B / sha256 `58f8b98ec7b8e180f4573a7e88492de8bb2de28f605d7556624e8e23a800ddc2` / `libapp.so` 14,287,752 B / sha256 `79c2ae242586606fb6c94eef63e38efe3c8ff2b853a0cbdc0ced3c20021affd8` / badging `1.26.11 / 181` / 仅 arm64-v8a / targetSdk 36 / 签名 `ac1ccc8f…fa1f3` 未变；产物 `D:/NovelApp/耄耋阅读-Glasmio-arm64-v1.26.11.apk`。
  - **实网验证过的路线**（`tool/epub_probe.dart` 产物经外部 `zipfile` 复核：mimetype `compress_type=0`、XML 全部可解析）：`xiaoxiaoshuo8.com` 的整本 TXT（5.94 MB / 324 万字 / 780 章，GBK）与其逐章页都能取；`sfacg` 只能拿到免费章（第 30 章起付费，仅 92/688 章）。
- v1.26.10：**文献链路五处「错了不报错、只是结果变错」的修复 + 「有 OA 只给落地页」的完整闭环**。
  - **DOI 落盘指纹改为 sha1 前 12 位**（`lib/lit/lit_fingerprint.dart` 新建）：旧算法把 id 去掉标点截 12 位，`10.1038/nature12373` 与 `…374`、`10.1016/j.cell.2020.01.001` 与 `…002` 去标点后前 12 位**完全相同**（全是 `101038nature` / `101016jcell2`）→ 后下的静默覆盖先下的，且没有任何报错。Libgen / Anna 的 md5 是定长 32 位十六进制，**仍然直接取前 12 位**（不走 sha1），否则已经下载过的旧文件会全部认不出来。`book_search_service._fp` 与 `LitRepo._pathFor` 必须同算法，已统一。
  - **Anna's Archive 下载链接提取改为打分制**：真实路径形态是 `/slow_download/<md5>/<n>` 与 `/fast_download/<md5>/<n>`，`/slow_download/` 里**没有** `/download/` 子串，旧正则一条都匹配不到 → 下载 100% 失败。现在 `/fast_download|/slow_download|/dl/|/download/|get.php` 记 100 分、`/fd/` 80 分、裸后缀 40 分（相关推荐的 `.pdf` 压不过真端点），分最高者胜。
  - **界面「还在等谁」与真实调度收敛**（`LitRepo.sourcesFor`）：Unpaywall 是查询器不是检索器，查询里没 DOI 时**不会**被调起。旧界面拿 `allSources` 当 pending 列表，于是不带 DOI 的检索会永久挂着「⏳ 还在等：Unpaywall」，看起来像卡死。
  - **空态文案与实际调度对齐**（`lit_progress.dart`）：原来写「搜 DOI 会直接走 Sci-Hub」，实际早就改成 Unpaywall 优先。
  - **「有 OA 但无 PDF 直链」与「查无 OA」分开说**：PMC / 机构库是常态——有合法全文，但要进页面再点一次下载。以前一律报「没有开放获取版本」，是错话。现在 `UnpaywallSource.probeLanding` 返回 `directUrl: null` + 落地页命中，`LitNetException` 新增 `landingUrl` 字段专带这个地址（**不塞进文案**：文案会改写，链接不行），详情页横幅出「打开原文页」按钮，底部主键也从「下载并打开」改成「打开原文页」。
  - **原生新增 `openUrl`**（`MainActivity.kt` + `Native.openUrl`）：只收 http(s)，其它 scheme 在原生侧就拒（防 `intent://` 借道拉起任意组件）；没有浏览器时 `Native` 返回 false，界面退化为「地址已复制到剪贴板」。没有为这一件事再拉一个插件。
  - 测试：`test/lit_fingerprint_test.dart` 14 条（指纹不撞车含旧算法输出留作反例 / md5 保持前 12 位 / 1000 条抽样无碰撞 / `sourcesFor` 5 条 / 下载链接打分 5 条）+ `test/lit_landing_test.dart` 7 条（`isLandingOnly` 5 条含 Libgen 反例 / `landingUrl` 不落文案 2 条）。**Libgen 的 `directUrl == null` 是「还没换票据」，Unpaywall 的是「只有页面」——两者 null 长一样、含义相反，判定必须按源，否则会把 Libgen 的正常条目锁死成不能下载。**
- v1.26.9：**Unpaywall 合法 OA 全文源（排在 Sci-Hub 前）+ Anna's Archive 镜像表与 DDoS-Guard 浏览器通道 + Z-Library 自定义域名登录**。
  - **Unpaywall**（`lib/lit/unpaywall_source.dart`）：`GET api.unpaywall.org/v2/{doi}?email=`，免 key、免登录，实测境内 200。`allSources` 里插在 `scihub` **之前** —— 同一篇 DOI 先拿出版社自己放出来的合法 OA（CC / 机构库 / PMC），没有才退灰色渠道。**只认 `url_for_pdf`，不认 `url`**：`url` 常常是 PMC 文章页，拿去下载只会得到一张 HTML。Crossref 的下载链也从「直接 Sci-Hub」改成两步：Unpaywall → 无 OA 才 Sci-Hub。
  - **Anna's Archive**（`lib/assistant/search/anna_source.dart`）：镜像表 2026-12 实测只剩 `annas-archive.gl` 会回 302，`.org` / `.se` / `.li` 全部 000（已被注册商下线 / 不再解析 / 永久删除），`.gd` / `.pk` 保留作候选。`.gl` 那 302 跟进去是 **DDoS-Guard JS 挑战页（403，902 字节）**，`HttpClient` 永远过不去 —— 所以加了「纯 HTTP 先试，判成拦截页就升级到常驻 WebView（`GoWebChannel`）让真实浏览器解质询」两级通道。`isBlockedPage()` 只看特征词**不看长度**：空页 / 502 也短，只看长度会把「镜像挂了」误报成「被质询」。详情页下载同样走这条通道（`AnnaSource.fetchDetailHtml`），否则会出现「搜索能出结果、点下载必然 403」。
  - **Z-Library 登录**（`lib/assistant/ui/settings_page.dart`）：`ZlibEapi.login`（`POST /eapi/user/login`）与 `ZlibAccount.saveSession` 早在 v1.26.6 就有，缺的是「域名不可换」——内置 `fallbackHosts` 五个域名在本环境实测全部 000，用户永远登不上。现在登录弹窗多了「域名」输入框（可留空逐个试），已登录状态还能点「换域名」重登。失败文案把「账号密码错」和「域名连不上」分开说，因为两者用户能做的事完全不同。
- v1.26.8：**轻小说文库章节插图全链路（含 EPUB 插图）+ EPUB 解析健壮性重写**。
  - **文库插图根因**：`WenkuParser.parseChapter` 一直在收集 `content.images`，但正文清洗时 `anyTag` 把 `<img>` 连同位置一起剥掉，`WenkuRepository.chapterLines` 又只返回 `content.text` —— 图既没进正文也没落盘。现在解析阶段就地把每个 `<img>` 换成哨兵行 `\u0002img<N>\u0002`（避开正文），文字清洗完再翻译成 `image://img:<N>`，位置就是原文章节里的位置。`WenkuRules.chapterImg` 同时放宽成「整标签匹配 + 单双引号 + `data-src`」—— 原来只认双引号且只匹配到 `src`，`<img … />` 的 `/>` 会留在正文里变成一行 `/>`。
  - **取图与落盘**：`WenkuRepository._attachImages` 用 `WenkuSession.rawGet`（**先走 WebView 桥接**再退 Dio，因为文库在 Cloudflare 后面，直连图床拿 403 挑战页）逐张取字节 → `PendingChapterImages.put('wk<bid>_<cid>', pages)` → 正文改写成 `image://wk<bid>_<cid>:<序号>`。单张失败只删那一行占位，不影响整章；全部失败则抹掉所有图片行（比留「插图缺失」更少困惑）。
  - **`AppState.writeCached` 支持混排章**：旧版写死 `lines.length == 1 && isImageLine(lines.first)`，文字夹图的章节图永远不落盘。现在遍历所有 `image://` 行、按章键 `PendingChapterImages.take`（同一章只 take 一次）、按正文出现顺序编号落盘，与 `readChapterImages`「按文件名数字排序」严格对齐。
  - **图片后缀按字节判断**（`AppState.imageExtOf`）：文库 / EPUB 的插图多为 JPEG，以前一律存 `.png`，字节与后缀不符会让导出/分享按后缀给的 MIME 出错。现在嗅探 PNG/JPEG/GIF/WEBP；`readChapterImages` 收全部图片后缀；同序号换格式重下会清掉旧后缀文件，不留重复页。
  - **阅读页**：`hasImageLine(_lines)` 分支强制走滚动模式（左右翻页按字符切片会静默丢图），`_chapterFigure` 内联渲染 + 点开 `InteractiveViewer` 大图；`_figureFile` 用 `imageLineIndex` 统一解 `epub:0` / `wk1_2:0` / 纯数字三种标记。
  - **EPUB 打不开**：`_parseEpub` 全量重写 —— 路径反斜杠转正斜杠、OPF 三路兜底（container.xml 宽松正则 → 扫 `.opf` → 扫 xml 含 `<package`）、manifest 属性正则容忍单双引号与任意顺序、spine 全空退化成 manifest 里所有 html、EPUB2 封面 `<meta name="cover">` 兜底、`blockish` 扩到 `p/div/br/h1-h6/li/tr/section/article/blockquote/figcaption`。插图同理生成 `image://epub:<N>` 占位行、字节收进 `ImportedBook.chapterFigures`，导入后逐章 `writeChapterImages`。
  - 测试：`test/mixed_image_chapter_test.dart` 7 条（混排落盘 / 纯图片章回归 / 取图失败判失败 / 重复写不弄丢图 / 同章多图只 take 一次 / JPEG 后缀 / 换格式不留重复页）、`test/wenku_parser_test.dart` +4 条（插图位置、多图编号与单引号 data-src、data: 跳过、空行收敛）、`test/importer_test.dart` +1 条（真 EPUB 插图位置 + 字节）。样本 `test/fixtures/测试插图.epub` 由 `tool/make_epub_fixture.dart` 生成（属性单引号 + `..` 相对路径 + 包内绝对路径三种坑都塞进去了）。
- v1.26.7：**AI 助手四项借鉴（消息分支 / 语音输入与频谱 / KaTeX+Mermaid 渲染 / 会话 ZIP 导入导出）+ 阅读页插图渲染**。
  - 分支按「轮」切：`AssistantSession.turns`（`SessionTurn` + `TurnBranch`），重新生成给同一轮加分支而不是切片消息 —— 单切一条消息会让 `tool_call_id` 与结果对不上。`messages` 仍是扁平只读 getter（agent 组上下文、测试零改动）；旧数据按 `role == 'user'` 迁移。`SessionStore.appendToBranch` 固定落点，`Agent.run(reuseTurn: true)` 复用该轮提问。
  - 公式用 `flutter_math_fork`（纯 Dart 实现 KaTeX 规则，零字体零网络），拒绝打包 KaTeX 本体（60 个字体 1.2 MB + JS 引擎）。Mermaid 用官方 `mermaid.min.js` 11.4.1 打进 `assets/mermaid/`，首次使用时连同薄壳 HTML 复制到缓存目录，只读 WebView `file://` 加载（不联网），JS 经 `mermaidBridge` 回传真实高度，8 秒超时或失败退化成可复制源码。
  - 语音输入 `speech_to_text` 7.5.0（`onSoundLevelChange` → 24 柱 `_SpectrumPainter`）；朗读复用既有 `moyue/tts` 通道，不碰 audio_service 前台服务（念 AI 回答不打断正在听的书）。
  - 会话 ZIP：`moyue_ai_sessions_YYYYMMDD_HHmm.zip` = `manifest.json` + `sessions/<id>.json`，导入接受数组形态，id 冲突换新 id。
- v1.26.6：**AI 助手可联网搜索（免费源）+ 对话框模型切换上拉框 + 联网开关 + Z-Library EAPI 直连下载 + 书源管理工具**。
  - 联网搜索：`lib/assistant/search/web_search.dart`（**免费 Bing HTML 抓取**，`cn.bing.com` → `www.bing.com` 兜底，境内直连 200；DuckDuckGo / Wikipedia API 实测连不上故不采用；解析 `li.b_algo` → `h2 a` + `.b_caption p`，`bing.com/ck/a?...&u=a1<base64url>` 跳转已解包）。工具 `web_search`（`lib/assistant/tools/web_tools.dart`）**只在联网开关打开时进 `_tools`**，开关关着模型看不到该工具。开关状态落 `assistant/prefs.json` 的 `web_search`（`AssistantPrefs.webSearchEnabled` / `setWebSearch`），`AssistantAgent({webSearchEnabled})` 决定是否注入 `WebTools`。
  - 对话页：输入框上方新增 `_modelBar()` 胶囊条（档案名 + `expand_more`，联网开启时追加「联网」小标签）；点开 `_ModelSheet` 上拉框（`showSheet`），内含「联网搜索」整行开关 + 「切换模型」可滑动列表（`ConstrainedBox(maxHeight: 屏高*0.5)` + `ListView`，当前档案打勾）；**内部草稿 state，点行只高亮不关闭，关闭时统一回传**（一次改完模型+联网）。搜索结果以 `WebSourceStrip` 展示来源。
  - Z-Library：`zlib_account.dart`（登录态 `assistant/zlib.json`，密码不落盘）+ `zlib_eapi.dart`（协议严格对齐 `heartleo/zlib`：`POST /eapi/user/login`、`POST /eapi/book/search` **必须带 `source: android` 头**、`GET /eapi/book/{id}/{hash}/file` 取 `file.downloadLink`；凭证走 `remix-userid`/`remix_userkey` 请求头 + Cookie；书籍引用 `id:hash`）。`zlib_source.dart` 改为 **EAPI 优先 + HTML 兜底**；`book_search_service.dart` 对 `hit.id` 含 `':'` 走 `_downloadZlibEapi` 直链下载（搜索免登录、下载强制登录，未登录给精确菜单路径提示）。设置页新增「Z-Library 账号」卡（`_zlibCard` + `_ZlibLoginSheet`）。
  - 书源管理：`source_tools.dart` 两个工具 —— `source_list`（`keyword` / `only_enabled` / `limit`，默认含**未启用**书源）→ `AppBridge.listSources`；`source_toggle`（`destructive`）→ `AppBridge.setSourceEnabled`（改 `BookSource.enabled` + `sources.persist()`）。UI 侧工具返回 ok 后不直接展示成功，渲染「要 X 书源「Y」吗？」确认条，用户点了才真正执行。
  - 单测 `test/assistant_web_source_test.dart` 15 条（Bing 解析 4 + EAPI 解析 7 + 工具注册 1 + 联网开关注入 2 + 命名唯一 1），不联网。
- v1.26.5：**顶部消息栏去底色**（`SystemBars.barFor` 一律 `statusBarColor: transparent`，删掉 v1.26.3 自绘的 `ColoredBox` 黑/白实心条；`SystemBarStrip` 只保留「按页面底色下发图标明暗」的职责，`build` 返回空盒子）。图标按页面实际底色**反相**：浅页 → 黑色文字图标，深页 → 白色文字图标；阅读页顶栏同步去掉实心纸张色，改成 `ProgressiveBlurBand` 模糊带 + `theme.fg` 文字（`reader_page._topBar` 用 `top + 48 + PageChrome.frostSupport` 的高度，避免模糊被硬切）。`main()` 显式 `SystemChrome.setEnabledSystemUIMode(edgeToEdge)`，让 API 35 以下也把内容铺到系统栏下。**书架封面改为「一张一张、按顺序」出图**：`CoverFlowGate` 从「限并发 2 + 谁先回来谁先出」改成排队制（`CoverTicket(order, seq)` + `maxActive = 1`），`Cover` 新增 `order`（列表下标 = 视觉顺序），内存命中也不再直接 setState —— 修「一下子全部加载出来」。防堵死：队首没就绪 900ms 后允许后继超车；出图中 1200ms 没首帧则强行放行。
- v1.26.4：AI 助手**会话隔离**（一轮对话绑定 sessionId，`SessionStore.append(sessionId:)` 按 id 写、找不到 id 返回 null 不改道；`Agent.run(text, sessionId:)`；UI 临时态/下载条按归属会话过滤；`newSession` 加 id 去重）——修「进行中切到另一个历史会话，结果出现在另一个历史记录里」。**书卡点进详情页**（`BookHitView.hit` 随会话持久化 → `LitDetailPage(hit:)`，与正常搜书同一个详情页，可入书架/阅读/下载）。
- v1.26.3：顶部消息栏按「页面实际底色」反相（亮页黑底白图标 / 暗页白底黑图标；阅读页跟随当前纸张底色，不跟系统暗黑）—— 新增 `SystemBars` + `pageTopColor` + 自绘 `SystemBarStrip`（兜 Android 15+ edge-to-edge），阅读页 `RouteAware` 处理被盖住/返回条色交接。
- v1.26.2：AI 找书白屏修复（`BookHitView.size` String/int 类型冲突 + 逐条 try/catch + 弹窗用 dialog 自身 context）；启动白屏兜底（`_initStep` 逐项不阻塞 + `TtsService.createSafe` 保证 tts 不空 + startup-errors.log）；滑动流畅性优先（重接 `CoverFlowGate`：滚动期不取图 + 解码并发 2 + 停稳 80ms 唤醒；玻璃模糊一行未动）。
- v1.26.1：冷启动文献批量入库（200 本 save 从 3799ms → 28ms）+ `hasLitEntry` 索引化，顺手清零 analyze warning。
- v1.26.0：AI 写作并入 AI 助手（10 套专家提示词）；修对话输入栏遮挡与搜书白屏弹窗；书架封面链路重写（固定低档 + 冷启动预热，删 649 行闸门 / 升档 / 预热队列）。
- v1.25.1：条漫连读图片按屏宽档位解码（翻页 / 双页保留原图供 4× 放大）。
- v1.25.0：新增 **AI 对话助手（C 端）**，全新 `lib/assistant/` 目录，旧业务零改动。
  - 对话底座：多档案 OpenAI 兼容配置（`files/assistant/profiles.json`）、流式 SSE、Function Calling、会话历史落盘。
  - **默认接 4 档公益免费源**（首选 apiaifree），设置页常驻「免费源不稳定，建议换成自己的 API」提示；依据 `docs/免费源.md`。
  - 全量控制阅读器（22 个工具：翻页/换章/跳章/跳页/跳位置/目录/字号/行距/翻页模式/书签/批注/进度）。
  - 书架 8 个 + 搜书下载 2 个（搜到只给书单卡片，用户点下载才下，下完走原 `importLocalFile` 入库）。
  - 阅读内嵌：段落长按菜单「AI」（概括/翻译/解析/写批注，可存成批注）+ 底栏「AI」（整章总结/就本章提问）。
  - 集成只碰 3 处：`reader_page.dart`（新增转发类 + attach/detach + 2 个入口）、`settings_page.dart`（+14 行入口）、`main.dart`（+3 行初始化）。
  - 方案与选型见 `docs/AI助手-方案与架构.md`；目录契约见 `lib/assistant/README.md`。
- v1.23.26：按 `claude-ui-design` 标准做了一处微调（详情页简介区去 `Divider` 换留白），未改架构。
- v1.23.25：修掉刺猬猫付费章两个真凶——网页登录态判据写反（`J_LoginForm` 两种状态都渲染，不能当判据；正确判据是页头 `login-info`）、匿名 Cookie 短路浏览器通道。
- v1.23.24：打通图片化付费章全链路（取图 → 中转站 → 缓存落盘 → 正文只留 `image://` → 阅读器渲染 PNG）。
- v1.23.20：菠萝包（sfacg）地址契约修复（章节地址必须是网页形态 `https://m.sfacg.com/c/<id>/`）。

### 未完成 / 待验收
- **刺猬猫付费章端到端验收仍缺一个有效网页登录态**。代码链路已通（解密正确、取图参数契约已验证），但手头 Cookie 已过期（`/user/userinfo` 回 `reader_id: ""`）。需真人在设备上走「设置 → 刺猬猫登录 → 顶部『打开网页登录』」过极验，再重下第七十三章《我家还蛮大的》。
  - App 密码登录接口活着但凭据实测全回 `210001`；网页 `/signup/doLoginBox` 要滑块，程序化走不通，只能 WebView。
- **真机项一直无设备验证**：媒体通知 / 系统 TTS 出声 / 来电焦点恢复 / 中文输入法交互。

## 5. 最容易踩的坑（动手前扫一遍）

动任何一处前，先查 `handoff/05-已知坑与不变量.md`（159 KB，60+ 条现象/根因/规则）。这里只列最高频的：

- **图片段落两类标记并存**：纯图片章 `image://<章号>`（刺猬猫，整章一行）；混排章 `image://<章键>:<序号>`（文库 `wk<bid>_<cid>`、EPUB `epub`）。落盘目录同一套 `files/chapters/img/<bookKey>_<index>/`，编号按正文出现顺序，`PendingChapterImages` 的键必须是**章键**不是序号（用序号当键会让不同章的 `:0` 互相顶掉，下载并发时必错）。混排章在阅读页必须走滚动模式，翻页按字符切片会静默丢图。
- **刺猬猫三条互相掐死的短路**：① `_ciweimaoContent` 不能见 App 的 `.fatal` 就 `rethrow`，网页图片链路才是唯一出路；② `cwmImageViaDart` Cookie 空时必须返回 `unsupported` 而非 `notLoggedIn`，否则浏览器通道永不执行；③ `reader_page._loadImages` 必须用 `readChapterImages`（`files/chapters/img/`），不是漫画的 `readCachedImages`。
- **刺猬猫登录态判据**：只看页头 `class="login-info"`——匿名 = `signup/login`+`signup/register` 链接，登录 = 昵称/书架/退出。`id="J_LoginForm"` 绝不能用（隐藏弹窗，恒存在）。「登录」二字页脚/帮助里到处都有，不能按关键词判。
- **刺猬猫取图参数**：必须完整带 `area_width=871&font=undefined&font_size=14`；少任一项返回 283B/800×30 占位图。按 PNG 高度 ≥400 判正文（提示条 871×79/105）。
- **`PageChrome` 必须包 `Material(type: transparency)`**：否则无 Material 祖先时 `Text` 回落到红字等宽 48px + 黄下划线的错误样式。二级页压栈必须传 `background`（默认透明，转场时旧页字会从缝隙透上来）。
- **分页绝不用 `getOffsetForCaret`**：只用 `computeLineMetrics()` 的 baseline ± ascent/descent，一页只收整行。章首标题只从首页扣（`firstPageInset`），画在 `GestureDetector` 外面，绝不拼进正文串。
- **TTS**：一语段 100~180 字，切分唯一源 `lib/tts/split.dart:speechRanges()`；系统 TTS **必须串行**（SerialTaskQueue）；`purgeListened` 只删 `chk_` 永不删 `seg_`；语速 `setSpeed()` 不重合成，音色/音调才重合成。
- **两套 `@` 语义相反**：`rule_engine.dart` = @属性，`legado_rule` = @逐层下钻。
- **主题切换**：每个读 `AppColors` 的 `build` 必须带 `ThemeScope.watch(context)`（`IndexedStack(children: const [...])` 会被规范化成同一实例而不 rebuild，导致一半新一半旧）。
- **平板断点用短边** 600/840（`width>=600` 会把手机横屏 844×390 误判）；唯一源 `lib/core/layout.dart`。
- **书架状态**：`state.json` 不存章节表（存 `files/toc/<bookKey>.json`）；进度判断用 `totalChapters` 不用 `chapters.isEmpty`；新入口必须 `app.ensureToc(item)`。
- **文献下载四道闸门**：content-type 是 html/json/plain 直接失败；先写 `.part` 校验过才 rename；0 字节/<512 字节硬失败；`probe()` 只读 header + `drain()`（否则 OOM）。断点续传必须带 `If-Range`。
- **Dock 玻璃**：折射参数必须乘 `pressProgress`；选择器不挂 `ImageFilter.shader`（纹理原点由引擎裁剪决定，Dart 拿不到），改为抓图 + `Paint..shader`；光晕不许 `clipRect(Rect.fromCircle())`（会把圆光晕裁成方白框）。

## 6. 去哪查（按问题选文件）

| 文件 | 内容 | 什么时候读 |
|---|---|---|
| `.workbuddy/memory/MEMORY.md` | **最新**长期笔记：架构决策 + 每条坑的结论 + 当前状态 | 每次接手先读 |
| `.workbuddy/memory/YYYY-MM-DD.md` | 按日工作日志（append-only），最近几天含刺猬猫/玻璃 Dock 排查全过程 | 想知道某个决定为什么这么做 |
| `handoff/README.md` | 功能集成交接包的索引（**版本号已过时，以此文为准**） | 要移植模块到别的项目 |
| `handoff/05-已知坑与不变量.md` | 159 KB / 60+ 条现象-根因-规则 | 出问题必查、重构前必读 |
| `handoff/01~04, 06~10` | 架构总览 / 功能清单 / 接口参考 / 集成指南 / 测试验证 / 书源导入 / 番茄解析 / 玻璃 Dock 移植 | 按标题选读 |
| `docs/site-adapters-and-architecture.md` | go 源适配器与站点架构（45 KB） | 动书源网络层 |
| `docs/lit-cn-access.md` | 文献六源访问细节 | 动文献检索/下载 |
| `README.md` | 功能全景（面向用户） | 想快速了解能力 |

**设计技能**：`claude-ui-design`（已装三处：`D:\NovelApp\.workbuddy\skills\`、`%USERPROFILE%\.dsh\skills\`、`%USERPROFILE%\.workbuddy\skills\`，内容 MD5 一致）。做 UI 评审 / 视觉层级微调 / 圆角检查时读它的 `SKILL.md`。铁律：**只做微调，禁止整体重构**。

## 7. 交付纪律

- 改用户文件前留备份或先写临时文件再原子替换。
- 只改指定模块，保留无关文件。
- 真的跑过才写结论；没跑的步骤标「未执行」并给下一条可复现命令。
- 改动完成后跑 `flutter test` + `dart analyze lib`，涉及主题页再加 `flutter test test/ios27_theme_test.dart`。
- 每次 substantive 改动追加到 `.workbuddy/memory/YYYY-MM-DD.md`（append-only，别覆盖）。
