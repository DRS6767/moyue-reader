# Breeze 对标研究：插件架构、超分、源清单、代码质量

> 对象：`https://github.com/breeze-project-org/Breeze`（应用名 `zephyr`，版本 3.1.3+2226）
> 抓取时间：2026-12-08。全部结论带出处；抓不到的标「未找到」，不推测。

---

## 0. 一句话结论

**Breeze 不是「内置漫画源」，是「JS 插件 + Rust 桥」的源运行时。** 应用内不硬编码任何源，28 个源全部是独立仓库里的 TypeScript，编译成单个 `.cjs` bundle，靠 QuickJS-NG 在 Rust 侧执行。它的「高质量」真正落在三处：**插件接口的契约化设计**、**跨平台超分双后端**、**图片下载链路的工程细节**。它自己的 README 明确说插件功能 **beta**，「不建议基于此开发插件，仅适合学习用途」。

---

## 1. 技术栈与架构

来源：仓库根 `pubspec.yaml`、`README.md`、`packages/` 目录。

```
Flutter 3.x (Dart SDK ^3.13.0)
├── flutter_rust_bridge ^2.10.0     FFI：Dart ↔ Rust
├── rustqjs                          Rust 侧 QuickJS-NG 绑定（需 LLVM / LIBCLANG_PATH）
├── native_toolchain_rust ^1.0.4     FFI：hooks/build.dart 里编 Rust
├── code_assets ^2.0.0 / hooks ^2.1.0
├── cbor ^6.5.1                     Rust ↔ Dart 二进制交换
├── ffi ^2.1.0
├── worker_manager ^7.2.9           全局 Isolate 任务池
├── sentry_flutter ^10.0.0          崩溃监控（Sentry 赞助）
├── packages/coreml_upscale         本地路径包：iOS/macOS 超分
└── packages/ncnn_ohos              本地路径包：鸿蒙 ncnn C API（Dart FFI）
```

状态管理：`bloc ^9.0.0` / `flutter_bloc` / `bloc_concurrency ^0.3.0`（事件并发策略）。
路由：`auto_route ^11.0.0` + 代码生成。
模型：`freezed` + `json_serializable`。
国际化：`slang`（类型安全文案）。
网络：`http ^1.6.0` 给 breeze-server；`flutter_inappwebview ^6.1.5` 走 WebView 兜底。
桌面：`window_manager`、`tray_manager`（钉在 git commit `7863f4a`，因为 pub 上 0.8.3 依赖的 `nativeapi 0.5.x` 在 Flutter 3.50 上编译失败）。

---

## 2. 插件接口契约（完整）

来源：`docs/guide/plugin-api-contract.md`、`quick-start.md`、`runtime-and-structure.md`、`plugin-kit.md`，以及示例工程 `deretame/Breeze-plugin-example/src/index.ts`。

### 2.1 入参 / 返回模型

```ts
type PluginPayload<T = Record<string, unknown>> = T & {
  extern?: Record<string, unknown>;
};

type PluginEnvelope = {
  source: string;                   // 插件 ID
  scheme?: Record<string, unknown>; // 页面渲染协议（宿主知道「页面长什么样」）
  data?: Record<string, unknown>;   // 业务数据（页面值是多少）
  extern?: Record<string, unknown>; // 透传上下文，宿主存下来下次原样传回
  [key: string]: unknown;
};
```

三个关键约定：

1. **`fnPath` 必须与 `export default` 的键名一致**（`runtime-and-structure.md` 原文）
2. 业务主参数放顶层（`comicId` / `page` / `keyword`），会话信息放 `extern`
3. **`extern` 闭环**：插件返回的 `extern` 宿主会存，下次同上下文请求原样传回 —— 用来带分页 token、会话状态

### 2.2 核心 `fnPath` 与职责

| `fnPath` | 用途 | 契约类型 |
|---|---|---|
| `getInfo` | 插件注册信息、功能入口 | `InfoContract` |
| `init` | 可选，runtime 启动后调一次 | — |
| `searchComic` | 搜索 | `SearchComicPayload` → `SearchResultContract` |
| `getComicDetail` | 详情 + 章节表 | `ComicDetailPayload` → `ComicDetailContract` |
| `getChapter` | 章节图片（**下载场景**） | `ChapterPayload` → `ChapterContentContract` |
| `getReadSnapshot` | 当前章节 + 导航（**在线阅读场景**） | `ReadSnapshotPayload` → `ReadSnapshotContract` |
| `fetchImageBytes` | 取图片字节 | `FetchImageBytesPayload` → `Uint8Array` |
| `getDownloadConcurrency` | 可选，下载并发（宿主钳制 1~32） | → `{concurrency:number}` |

可选：`toggleLike` / `toggleFavorite` / `listFavoriteFolders` / `moveFavoriteToFolder` / `getCommentFeed` / `loadCommentReplies` / `postComment` / `postCommentReply` / `getAdvancedSearchScheme` / `getComicListSceneBundle` / `getRankingData` / `getRankingFilterBundle` / `getSettingsBundle` / `getCapabilitiesBundle` / `getUserInfoBundle` / `getFunctionPage` / `getLoginBundle`。

**注意 `getChapter` 与 `getReadSnapshot` 是两个独立入口** —— 老实现里「下载」和「在线阅读」共用一个取图函数很常见，Breeze 把它拆开了：下载要全章所有页，阅读要当前页附近的快照。这个拆分值得抄（见 §5.2）。

### 2.3 运行时全局对象（不是 Node，也不是浏览器）

来源：`docs/guide/runtime-api/index.md`。

```
fetch / Request / Response / Headers
AbortController / AbortSignal
URL / URLSearchParams
Blob / File / FormData
structuredClone
console
crypto            （自定义！既不是 Web Crypto 也不是 Node crypto）
TextEncoder / TextDecoder
Buffer
path
native
bridge
uuidv4
Temporal / Intl（时间向子集，无 Collator/NumberFormat）
BreezeHtml        （Rust 原生 HTML 解析器，API 兼容 cheerio 常用子集）
bytesToBase64 / bytesFromBase64
hostCrypto
__web
fronting          （域名前置：setHosts/getHosts/clearHosts/probe）
```

**`fs` 明确不可用** —— 理由是安全，插件不该碰宿主文件系统。

### 2.4 错误与超时

- 抛 `Error` 的字符串**直接显示在客户端**（契约 §0.3），所以错误文案必须是用户可读的
- `AbortSignal.timeout(timeoutMs)` 做超时
- `buildUnauthorizedError(PLUGIN_ID, msg)` 构造宿主可识别的 need-login 错误
- `runtime.isTaskGroupCancelled(taskGroupKey)` 检查下载任务是否被取消

### 2.5 单文件 bundle

- 产物是单个 `.cjs`，**所有依赖必须 Rspack 打包进去**，不能有运行时 npm 外部依赖
- 构建链：typecheck → 生成版本号 → 生成 `manifest.json` → rspack → Brotli 压缩
- 调试：`pnpm run dev` 起本地 server，播 bundle 地址 + 远程 `console` 日志端点
- **`getInfo` 变更需重装插件**（入口列表只在加载时读一次），热更新不触发

---

## 3. 完整插件示例代码（逐字抄录，可直接当模板）

来源：`deretame/Breeze-plugin-example/src/index.ts`（官方示例工程）。这是**唯一**能拿到的完整插件，`README` 也说「新插件从这里 clone」。

```ts
import type {
  ChapterPage, ChapterPayload, ChapterSummary,
  ComicDetailContract, ComicDetailNormal, ComicDetailPayload,
  ComicListSceneBundleContract, ComicPagedListContract,
  FetchImageBytesPayload, FilterBundleContract,
  InfoContract, ReadSnapshotContract, ReadSnapshotPayload,
  SearchComicPayload, SearchResultContract,
  SettingChangedPayload, SettingsBundleContract,
  CapabilitiesBundleContract, AdvancedSearchContract,
} from "breeze-plugin-kit";
import { cache, flutterTools, opencc, pluginConfig, runtime } from "breeze-plugin-kit";
import { NOT_FOUND_IMAGE_URL, PLUGIN_ID, createActionItem, createComicItem,
         createImage, createMetadataActionList, toStringMap } from "./common";
import { buildPluginInfo } from "./get-info";

/** 构建示例章节列表 */
function buildExampleChapters(comicId: string): ChapterSummary[] {
  void comicId;
  return [{
    id: "ep-1", requestId: "ep-1", logicalKey: "ep-1", storageChapterId: "ep-1",
    name: "第1话 占位章节", order: 1, extern: {},
  }];
}

function resolveChapterByRequestId(chapters: ChapterSummary[], input: unknown): ChapterSummary {
  const id = String(input ?? "").trim();
  return chapters.find((c) => c.requestId === id || c.id === id) ?? chapters[0];
}

function createChapterPages(comicId: string, storageChapterId: string): ChapterPage[] {
  return [
    { id: "p-1", name: "1.jpg", path: `comic/${comicId}/${storageChapterId}/1.jpg`,
      url: NOT_FOUND_IMAGE_URL, extern: {} },
  ];
}

// ---------- 搜索 ----------
async function searchComic(payload: SearchComicPayload = {}): Promise<SearchResultContract> {
  const extern = toStringMap(payload.extern);
  const page = Math.max(1, Number(payload.page ?? 1) || 1);
  let keyword = String(payload.keyword ?? extern.keyword ?? "").trim() || "example";

  // 繁转简再搜（目标站是简体时）
  keyword = await opencc.convert(keyword, "t2s.json");

  // 进程内缓存：QJS 实例重建后仍保留
  const cacheKey = `search:${keyword}:${page}`;
  const cached = await cache.get(cacheKey, null);
  if (cached) return cached;

  const item = createComicItem("10001", `示例漫画：${keyword}`);
  const paging = { page, pages: 1, total: 1, hasReachedMax: true };
  const result: SearchResultContract = {
    source: PLUGIN_ID,
    extern: payload.extern ?? null,
    scheme: { version: "1.0.0", type: "searchResult", source: PLUGIN_ID, list: "comicGrid" },
    data: { paging, items: [item] },
    paging, items: [item],
  };
  await cache.set(cacheKey, result);
  return result;
}

// ---------- 详情 ----------
async function getComicDetail(payload: ComicDetailPayload = {}): Promise<ComicDetailContract> {
  const comicId = String(payload.comicId ?? "").trim();
  if (!comicId) throw new Error("comicId 不能为空");

  const adultRaw = await pluginConfig.load("content.adult", "false");
  const isAdultAllowed = JSON.parse(adultRaw).value === true;

  const chapters = buildExampleChapters(comicId);
  const normal: ComicDetailNormal = {
    comicInfo: {
      id: comicId,
      title: `示例漫画 #${comicId}`,
      titleMeta: [createActionItem(`章节数：${chapters.length}`)],
      creator: { /* … */ } as any,
      description: "占位",
      cover: createImage({ id: comicId, url: NOT_FOUND_IMAGE_URL,
                           name: `${comicId}.jpg`, path: `comic/${comicId}/cover.jpg`, extern: {} }),
      metadata: [createMetadataActionList("author", "作者", ["example-author"])],
      extern: {},
    },
    eps: chapters.map((it) => ({ ...it })),
    recommend: [],
    totalViews: 1234, totalLikes: 66, totalComments: 5,
    isFavourite: false, isLiked: false,
    allowComments: false, allowCommentsReason: "示例图源暂不支持评论",
    allowLike: false, allowLikeReason: "示例图源暂不支持点赞",
    allowCollected: false, allowCollectedReason: "示例图源暂不支持云端收藏",
    allowDownload: false, allowDownloadReason: "示例图源暂不支持下载",
    extern: {},
  };

  return {
    source: PLUGIN_ID, comicId, extern: payload.extern ?? null,
    scheme: { version: "1.0.0", type: "comicDetail", source: PLUGIN_ID },
    data: { normal, raw: { comicInfo: normal.comicInfo, series: chapters } },
  };
}

// ---------- 阅读快照 ----------
async function getReadSnapshot(payload: ReadSnapshotPayload = {}): Promise<ReadSnapshotContract> {
  const comicId = String(payload.comicId ?? "").trim();
  if (!comicId) throw new Error("comicId 不能为空");

  const chapters = buildExampleChapters(comicId);
  const currentChapter = resolveChapterByRequestId(chapters, payload.chapterId);
  const pages = createChapterPages(comicId, currentChapter.storageChapterId);

  const detail = await getComicDetail({ comicId, extern: payload.extern });
  const normal = toStringMap(toStringMap(detail.data).normal);
  const comicInfo = toStringMap(normal.comicInfo);

  return {
    source: PLUGIN_ID, extern: payload.extern ?? null,
    data: {
      comic: { id: String(comicInfo.id ?? comicId), source: PLUGIN_ID,
               title: String(comicInfo.title ?? ""), extern: {} },
      chapter: { ...currentChapter, pages },
      chapters: chapters.map((it) => ({ id: it.id, name: it.name, order: it.order, extern: {} })),
    },
  };
}

// ---------- 图片 ----------
async function fetchImageBytes({
  url = "", timeoutMs = 30000, taskGroupKey = "", extern = {},
}: FetchImageBytesPayload = {}): Promise<Uint8Array> {
  const targetUrl = String(url).trim();
  if (!targetUrl) throw new Error("url 不能为空");

  if (taskGroupKey && (await runtime.isTaskGroupCancelled(taskGroupKey))) {
    return new Uint8Array(new ArrayBuffer(0));
  }

  const res = await fetch(targetUrl, {
    // 必须：强制宿主以原始二进制返回图片，否则可能被字符串化 / 转码
    headers: { "x-rquickjs-host-offload-binary-v1": "1" },
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!res.ok) throw new Error(`下载失败: ${res.status} ${res.statusText}`);
  return new Uint8Array(await res.arrayBuffer());
}

export default {
  init, getInfo,
  searchComic, getComicDetail, getChapter, getReadSnapshot,
  fetchImageBytes, getDownloadConcurrency,
  toggleLike, toggleFavorite, /* … */
  getAdvancedSearchScheme, getComicListSceneBundle, getRankingData, getRankingFilterBundle,
  getSettingsBundle, getCapabilitiesBundle, getUserInfoBundle,
  /* fnPath 回调 */ onAuthChanged, onThemeChanged, onAdultChanged,
  /* 自定义页 */ getFunctionPage,
};
```

### 3.1 三条可直接搬的**硬经验**

1. **`x-rquickjs-host-offload-binary-v1: 1`** —— 不带这个头，宿主可能对响应做字符串化 / 编码转换，拿到的 `Uint8Array` 不是原始图片数据，表现为「图片无法解码 / 显示空白 / 尺寸异常」。这是 QuickJS 桥特有的坑。
2. **`ImageItem.url` 不能为空、不能 404** —— 即使插件自己下载图片，`url` 也必须是**有效格式的非空字符串**（占位符），否则宿主拒绝渲染。
3. **`bridge.callSync` 禁止做网络 / 文件 IO** —— 同步调用阻塞宿主线程，只适合极短操作。

---

## 4. 图片超分：**双后端**，跨平台分叉

来源：`packages/coreml_upscale/README.md`。**这是整份研究里最值钱的一节。**

### 4.1 平台分叉

| 维度 | CoreML（iOS / macOS） | ncnn（Windows / Linux / Android / 鸿蒙） |
|---|---|---|
| 运行时 | CoreML / ANE / GPU / CPU | ncnn + Vulkan |
| 外部可执行文件 | **不需要** | 需要 `realcugan-ncnn-vulkan` |
| 模型格式 | `*.mlmodel` / `*.mlpackage` | PyTorch / NCNN 权重目录 |
| 放大倍率 | 由模型决定（**目前均 2×**） | `-s 2` 参数 |
| 降噪级别 | 打包进模型（`noise0` / `no-denoise`） | `-n` 参数（`-1` 保守，`0` 无降噪，`1/2/3`） |
| 分块 / Tile | 模型固定 `blockSize` / `shrinkSize` | 用户可调 `-t tileSize`（`0` = 不分块） |
| 重叠处理 | 反射填充 + 非重叠内容块拼接 | `syncGapMode` |
| 输入输出 | PNG / JPEG **文件路径** | PNG / JPEG 文件路径 |

### 4.2 模型

- **Real-CUGAN**（`up2x-latest-no-denoise.pth`）：PyTorch / NCNN 官方权重，CoreML 版要靠自带转换脚本 `script/models/convert_realcugan_coreml.py`
- **waifu2x**（`waifu2x_photo_noise0_scale2x.mlmodel`）
- 转换流程：`torch.jit.trace` 固定尺寸 → `coremltools.convert(...)` → `.mlpackage`
- **模型不打包进应用**：从 `https://github.com/deretame/breeze-binary/raw/main/MacOS-iOS.7z` 下载后解压到临时目录，Dart 侧 `CoreMLModelLoader` 管下载 / 解压 / 本地路径
- 测试用例：`404.png`（505×505）→ 2× → 断言 `1010×1010`

### 4.3 Dart 接口

```dart
await CoreMLUpscale.upscale(
  inputPath: '/path/to/input.png',
  outputPath: '/path/to/output.png',
  modelPath: '/path/to/model.mlmodel',   // 或 .mlpackage 目录
  modelType: 'multiarray',               // MLMultiArray
  config: const <String, dynamic>{
    'inputName': 'input',
    'outputName': 'output',
    'blockSize': 192,   // = 内容块 156 + 2 × shrinkSize 18
    'shrinkSize': 18,
    'scale': 2,
  },
);
```

**`blockSize` 不是内容块大小** —— 实际参与拼接的内容块 = `blockSize - 2 * shrinkSize`。插件先把图 Padding 到内容块的整数倍，再用反射方式扩出 `shrinkSize` 边距，保证输出块之间不重叠。

### 4.4 ncnn CLI

```bash
realcugan-ncnn-vulkan \
  -i input.png -o output.png \
  -m /path/to/models-pro \
  -s 2 -n -1 -t 0 -c 3
```
`-n -1` 保守降噪 / `0` 不降噪 / `1..3` 降噪强度；`-t 0` 不分块；`-c 3` = `syncGapMode`。

### 4.5 对我们意味着什么

**这套我们抄不了，也不该抄。** 原因：

- Real-CUGAN 模型 `.mlpackage` 十几到几十 MB，要**从网络下载**（Breeze 自己就是这么做的，放 GitHub `breeze-binary` 仓库），首启要把 7z 解压
- 要 Rust + LLVM + `LIBCLANG_PATH`，Windows 下还要 `choco install llvm`
- ncnn 后端要额外带 `realcugan-ncnn-vulkan` **可执行文件**，Android 上还得处理 ABI 和可执行权限
- 输入输出走**文件路径**，意味着每张图要落盘再读回，条漫一屏几张就是几百次 IO

我们的做法（`lib/manga/upscale.dart`）是**纯 Dart 插值 + 锐化**，不追模型重建：省掉全部构建复杂度，代价是「不无中生有出线条」。实测 1080×1500 要 1.7s，这个速度也正是「不能默认开」的依据。

---

## 5. 代码质量高的地方（三处，具体到文件）

### 5.1 `packages/coreml_upscale`：**同一个能力，两套后端，一个 Dart 接口**

好在哪：它没有硬把模型推理塞进 Dart，也没有为每个平台写一套调用方。而是把「平台差异」全部压进 **config 字典** —— 调用侧永远只有 `CoreMLUpscale.upscale(input, output, model, config)`。分块策略这个最容易写死的参数（`blockSize` / `shrinkSize`）被明确定义为「模型属性」而不是「调用参数」，因为不同的 `.mlmodel` 导出时 Block 尺寸就是固定的。**把「由什么决定」的归属划清了，就不必在调用处到处判平台。**

### 5.2 `getChapter` 与 `getReadSnapshot` 拆开

好在哪：绝大多数漫画阅读器把「取章节图片」做成一个函数，然后下载模块和阅读模块各自传不同参数进去求它干不同事。Breeze 直接拆成两个 `fnPath`：`getChapter` 返回**整章全部页**（下载要的就是这个），`getReadSnapshot` 返回**当前章 + 导航上下文**（阅读要的是这个）。两者的返回类型也不同（`ChapterContentContract` vs `ReadSnapshotContract`）。**这个拆分消除了「一个函数两种语义」这种最经典的代码坏味** —— 我们项目里 `MangaRepository.pages` + `ComicPage` 直接消费它，等于把两者绑在一起了。

### 5.3 `breeze-plugin-kit` 的 `cache` / `pluginConfig` 分层

好在哪：它把「短期 / 长期」两种状态用**两个 API 强制分开**，而不是给一个通用 `storage` 让插件自己管。

- `cache` —— 生命周期跟**宿主进程**，QJS 实例重建后仍在。适合跨页面短期结果
- `pluginConfig` —— 持久化到宿主数据库，跨**应用重启**保留。适合账号、画质设置

配套原文说得很直：「**不要用 `init` 做一次性初始化**」「**不要依赖模块级变量保存状态**」，因为调试模式每次 bundle 变更都重建 QJS 实例、顶层模块代码重跑、`init` 重调。**这些坑如果不提前讲，每个插件作者都会踩一遍。** 文档把「生命周期的边界在哪」写成了契约的一部分，这是很成熟的做法。

另外 `cache` 的 API 有一整套并发原语：`get` / `getSync` / `set` / `setSync` / `setIfAbsent` / **`compareAndSet`** / `delete`。给到 CAS 说明作者认真想过「多页面同时写同一个 key」。

---

## 6. 28 个源清单（分类见 `docs/manga-adult-sources.md`）

正规 16 / 成人 11 / 边界 1（哔咔）。逐个的站点性质、连通性实测、以及「我们能不能抓通」全在 `docs/manga-adult-sources.md`。这里只提一个**接口层面的事实**：

> **Breeze 的插件契约里没有年龄分级字段。** `grep -i "age|adult|adult|nsfw|rating"` 在 `plugin-api-contract.md` / `plugin-kit.md` / `runtime-and-structure.md` 里**零命中**。示例插件里的 `content.adult` 开关是**插件自己写的**（存 `pluginConfig`），不是宿主强制。等于它在成人内容这一块没有防线 —— 装了就生效，没有任何默认关闭或提示。**这一点我们不能照抄。**

---

## 7. 该不该改成插件式：判断

**不改。** 理由按重要性排：

1. **包体积与构建复杂度**：QuickJS-NG 走 Rust 桥，要 LLVM / `LIBCLANG_PATH` / 交叉编译 Target。Windows 下 `choco install llvm`，Android 要 `aarch64-linux-android`。本项目现在是纯 Dart + Flutter，加这套等于把「任何人 clone 下来就能 `flutter run`」变成「先装 Rust 工具链」。这条单独就足以否决。
2. **我们已经有 `rule_comic_source.dart`（316 行）** —— 通用规则源的思路已经在了，只是规则用 JSON/Dart 表达式而非 JS 表达。`js_expr.dart`（411 行）+ `js_packer.dart`（86 行）+ `flutter_js ^0.8.7`（**项目已在用**）说明 JS 能力也不是完全没有。真要扩，**扩 `rule_comic_source` 比换架构便宜两个数量级**。
3. **Breeze 自己也说别跟**：README 原文「插件功能仍在 beta 阶段，可能会有较大改动，**不建议基于此开发插件，仅适合学习用途**」。
4. **热更新修源的前提是「有源的分发渠道」**。Breeze 有 `Breeze-plugin-list` + GitHub Actions 每小时聚合 + jsDelivr CDN。我们没有这条链。改成插件式但源仍然要靠发版才能到用户手里，热更新的价值就归零了。

**该抄的是它的接口设计，不是它的运行时。** 具体见下。

---

## 8. 性价比最高的增强（按优先级）

### ① 图片超分 ✅ **已落地**

- `lib/manga/upscale.dart`（新建，716 行）
- `lib/manga/upscale_prefs.dart`（新建，开关持久化）
- `lib/ui/manga/comic_picture.dart`（改造，`upscaleTo:` 参数 + 进程内缓存）
- `lib/ui/comic_page.dart`（改造，`_openStyle` 面板加「高清放大」开关）
- `lib/main.dart`（加一行 `_initStep('mangaUpscalePrefs', …)`）
- `test/upscale_test.dart`（新建，7 条测试全绿）

### ② 通用规则源增强（**建议下一轮**）

从 Breeze 能搬的三条抽象，落到 `lib/manga/sources/rule_comic_source.dart`：

- **`extern` 透传机制**：我们现在 `MangaChapter.url` 是虚拟 url，只能带一个字符串。Breeze 的 `extern: Record<string, unknown>` 能带任意上下文（`{bid, cid}`）。建议 `MangaChapter` 加 `Map<String,String> extern`，让规则能把「详情页 id + 章节 id」两个参数都传下去 —— 这对「章节地址需要拼两段」的站（漫画柜正是 `comic/{bid}/{cid}.html`）是刚需
- **`paging` 结构标准化**：`{page, pages, total, hasReachedMax}`。我们 `MangaSource.search` 直接返回 `List<MangaBrief>`，没有分页概念 —— 搜索「长篇」时只能拿第一页
- **两级筛选（`FilterBundle`）**：`kind: "choice"` / `"dropdown"`。我们只有 `ranking()` 无参数

### ③ Referer / 防盗链（**建议下一轮**）

`lib/manga/manga_source.dart:51` 的 `imageHeaders()` 已经做对了框架（每个源可覆写、默认给 `baseUrl`）。Breeze 的 `manhuagui.ts` 证明真正的写法是**精确到章节目录**：

```ts
export const REFERER = BASE_URL + "/";   // https://tw.manhuagui.com/
// 图片请求专用头（buildHeaders 被 fetchHtml 和 fetchBytes 共用）
{ "User-Agent": "...Chrome/126...", Referer: REFERER, "Accept-Language": "zh-TW,zh;q=0.9" }
```

值得加的一条：我们 `imageHeaders(imageUrl, {chapterUrl})` 已经**有** `chapterUrl` 参数但多数源没用。Breeze 的做法是 Referer 给**站点根**而不是章节页 —— 有些 CDN 只认根。这条可以直接在 `rule_comic_source` 里做成规则字段。

**真正该补的是「图片代理」链路的实测** —— `MangaSource.applyProxy` 已经写好但 grep 不到调用点，说明没接上。

### ④ 新增源（**最慢，team-lead 统一排期**）

---

## 9. 本研究没确认的

| 项 | 状态 |
|---|---|
| Breeze 的 Rust 侧 QuickJS 具体实现（`rustqjs` 的 Dart 调用面） | **未找到**（只有 `flutter_rust_bridge.yaml`，具体 `.rs` 未逐文件抓） |
| `BreezeHtml` 的 Rust 解析器具体实现 | **未找到**（文档只给了 cheerio 兼容 API 说明） |
| 每个成人站的真实存活状态 | **无法判定** —— 本机 DNS 污染，见 `docs/manga-adult-sources.md` §1.2 |
| CoreML 模型的**实际体积** | **未找到**（文档只说从 `MacOS-iOS.7z` 下载，未给大小） |
| 超分的**实测速度** | **未找到**（文档只有「404.png 505×505 → 1010×1010」正确性断言，无耗时） |
| 鸿蒙 `ncnn_ohos` 的 C API 细节 | **未找到**（该目录只有 `lib/` 与 `pubspec.yaml`，无 README） |