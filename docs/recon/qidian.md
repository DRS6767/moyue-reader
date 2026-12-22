# 起点读书 APK 逆向 · 接口与签名侦察报告

> 任务 t1 / 样本 `%USERPROFILE%/Downloads/起点读书.apk.1`（起点读书 QDReader，包路径前缀 `com.qidian.QDReader`）
> 解包与脚本目录：`E:/work/_recon_qidian/`（raw/ 为解包产物）
> 日期：2026-12-15

## 0. 一句话结论

- **接口清单已提取完整**：557 条 Retrofit 接口（`api_full.json`），覆盖详情、目录、正文、评分（粉丝值）、书评/段评、搜索首页/别名/上报；**真实关键词搜索接口 `/argus/api/v2/booksearch/searchbooks` 仅存在于残留字符串常量表，参数名无法静态确认**。
- **签名被加固壳保护，静态不可还原**：核心类 `com.qidian.QDReader.component.util.FockUtil`（`addRetrofitH` / `getH` 公共头与签名）位于 `classes10.dex` 的 `shellsuperv/vmppro->init(I)` 壳 stub 中，方法体被抽取/nop 化（该类 132 条 `<clinit>` 指令几乎全是 `Lshellsuperv/vmppro;->init(I)V`）。签名算法只能靠动态（Frida hook / 抓包）获取。
- **无签名直连被拒**：`GET https://druidv6.if.qidian.com/argus/api/v3/bookdetail/get?bookId=1010868264&isOutBook=0` → HTTP 402，`{"Result":-3,"Message":"签名错误"}`。

## 1. 解包与工具

- 无 jadx / apktool / blutter；用 Python + `androguard 4.1.4` 静态解析 DEX。
- `raw/` 内容：`classes.dex … classes10.dex`、`lib/arm64-v8a/libapp.so`、`libflutter.so`、`assets/flutter_assets/AssetManifest.json` 等。
- 辅助脚本（均在 `E:/work/_recon_qidian/`）：
  - `dexscan.py` → `all_strings.txt`（320,428 条）、`all_classes.txt`（63,156 类）
  - `annscan.py` / `export_api.py` → `api_full.json`（557 条 Retrofit 接口：dex/cls/method/desc/http/path/form/params）
  - `dumpclass.py`（按类打印 Dalvik 指令，第 2 参数按方法名子串过滤）
  - `dumpints.py` / `dumpfock.py` / `dumpfock2.py`（拦截器与 FockUtil 导出，输出 `ints_out.txt` / `fock_out.txt`）
  - `sigfind.py`（按 const-string 命中打印方法）、`findcall.py`（按 invoke 找调用方）、`findsub.py`（找子类）

## 2. 域名

| 域名 | 用途 |
|---|---|
| `druidv6.if.qidian.com` | 主 API 网关（详情/正文/评论等） |
| `bravev6.if.qidian.com` | 备用网关 |
| `3g.if.qidian.com` / `4g.if.qidian.com` | 旧网关 |
| `druid.if.qidian.com` | 备用 |
| `acs.qidian.com` | 鉴权/统计相关 |
| `www.qidian.com` | 官网（实测 HTTP 202，返回反爬 probe.js） |

Base URL 在 `AsyncMainQDHttpTask.initQDHttp` 中通过 `Li7/search;->judian()Ljava/lang/String;`（`getApiBaseHost()`）设置到 `QDRetrofitClient.setBaseUrl`。

## 3. 网络层结构

- `Lcom/qidian/QDReader/framework/network/retrofit/search;`：抽象基类（`getBaseUrl/getMBuilder/getHandleInterceptors`，抽象 `handleBuilder(OkHttpClient.Builder)`）。
- `Lcom/qidian/QDReader/framework/network/retrofit/QDRetrofitClient;`：唯一子类，单例。`createService(Class, String baseUrl)` 用 `Retrofit.Builder().baseUrl(...).build()`；对外 `getApi(Class)` / `getApi(Class, String)`。
- `handleBuilder` 配置：connect/read/write 超时 20000ms；Cache 50MB（52428800）；CookieJar `Ld8/search;`（`getCookieFactory()`）；自定义 SSL SocketFactory + TrustManager（`handleBuilder$lambda-0` 恒返回 true）+ HostnameVerifier `retrofit/cihai`；Dispatcher 来自 `Ldf/cihai;`；eventListenerFactory / dns 可被 WolfEye 开关切换。
- 拦截器链（按注册顺序）：
  1. `com.qidian.QDReader.framework.network.logger.search`（日志）
  2. `com.qidian.QDReader.framework.network.retrofit.judian(Cache)`
  3. `com.qidian.QDReader.framework.network.common.cihai(monitor)`
  4. `getHandleInterceptors()` 注入的 7 个（见下）
  5. 可选 `a8.judian` + `a8.i`（网络缓存，受 `getEnableNetworkCache()` 控制）
- 7 个注入拦截器（`AsyncMainQDHttpTask.initQDHttp` classes4.dex）：
  1. `com.qidian.QDReader.component.retrofit.e` → `FockUtil.addRetrofitH(Request)`（**公共头/签名入口**）
  2. `com.qidian.QDReader.component.retrofit.QDRequestAddKnobsInterceptor`（按 URL 查 knobs 配置）
  3. `com.qidian.QDReader.component.retrofit.c`（登录态：解析 `Set-Cookie: cmfuToken=...`、`login-failed` 头、401 处理，调用 `QDUserManager`）
  4. `com.qidian.QDReader.framework.network.retrofit.c`（通用回调 `La8/g;`）
  5. `com.qidian.QDReader.component.retrofit.f`（时间偏差检查：读 `tstamp` 头，`sentRequestAtMillis` 与当前时间对比，超时 Toast/日志 `OKR_TimeError`）
  6. `com.qidian.QDReader.component.retrofit.search`（`QDTimeCheckoutInterceptor`：异常兜底包装响应）
  7. `com.qidian.QDReader.component.retrofit.UnknownHostInterceptor`（HTTPDNS 兜底）

## 4. 已确认接口（来自 `api_full.json`，Retrofit 注解 + 方法签名）

### 4.1 书籍详情
- `GET /argus/api/v3/bookdetail/get`，参数 `bookId`、`isOutBook`
  - `Lra/d; F0(String bookId, int isOutBook)`（另有挂起版 `X0`、`K0(J,I)`）
- 推荐/同好：`GET /argus/api/v1/bookdetail/getSameRecommendMore?bookId=`（字符串模板）

### 4.2 搜索
- `GET /argus/api/v1/booksearch/getsearchpage?site=&type=` → `Lra/i0; judian(int site, int type)` → `ServerResponse<SearchHomePageBean>`（**搜索首页配置，非关键词搜索**）
- `GET /argus/api/v1/searchalias/get?key=` → `Lra/i0; search(String key)` → `SearchBookAliasBean`（别名/联想）
- `POST /argus/api/v1/booksearch/report` → `Lra/g; search(Field keyword, bookName, authorOrRole)`（搜索上报）
- **真实关键词搜索**：`/argus/api/v2/booksearch/searchbooks`（及 v1 `booksearch/searchbooks`、`autocomplete`、`getbooksearchconf`、`hotWords`）仅见于 `classes10.dex` 字符串池，无注解/代码引用 → **参数名待动态确认**（推测 `keyword`/`query`、`page`、`pageSize`、`site`）。

### 4.3 目录与正文
- `GET /argus/api/v2/chapterlist/getsimple?bookId=&showrelate=` → `Lra/d; L(J,J)`（目录）
- `GET /argus/api/v4/bookcontent/getkey?bookId=&ui=` → `Lra/d; v0(J,I)`（正文加密 key）
- `POST /argus/newapi/v1/bookcontent/getcontentbatch` → `Lra/d; o(J b, String c, int f, String useImei)`（批量正文）
- 模板存在：`GET /argus/api/v2/bookcontent/safegetcontent?bookId=&chapterId=&fineLayout=`、`/argus/api/v2/bookcontent/getvipcontent`、`/argus/api/v4/bookcontent/getvipcontent`、`/argus/api/v2/bookLastPage/get?bookId=`、`/argus/api/v3/chapterlist/chapterlistfc?bookId=&timeStamp=`
- `Lcom/qidian/QDReader/component/util/FockUtil` 还有 `shuffleText` / `restoreShufflingText`（正文防爬乱序/还原），同样被壳保护。

### 4.4 评分 / 粉丝值
- `GET /argus/api/v2/bookdetail/getrankfansvalue?bookId=&pg=&pz=` → `Lra/d; L0(J,I,I)`
- `GET /argus/api/v1/bookdetail/getmonthfansvalue?bookId=&pg=&pz=` → `Lra/d; W(J,I,I)`
- 模板：`argus/api/v1/bookdetail/getmonthfansvalue?bookId=%1$s&pg=%2$s&pz=%3$s`

### 4.5 书评 / 段评
- `GET /argus/api/v1/common/plus/comment/commentlist?appId=&targetId=&sort=&pg=&pz=&useCursor=&cursor=&sourceId=` → `Lra/s; b(I,J,I,I,I,I,String,J)`
- `GET /argus/api/v2/chapterreview/getparagraphscomments?bookId=&chapterId=&paragraphId=&pg=&pz=&type=&anchorId=&from=` → `Lra/j; h(J,J,J,I,I,I,J,I)`
- `GET /argus/api/v2/chapterreview/getparagraphscommentsreview?bookId=&chapterId=&paragraphId=&pg=&pz=&rootReviewId=&type=` → `Lra/j; A(J,J,J,I,I,J,I)`
- `GET /argus/api/v1/chapterreview/getparagraphscommentspre?bookId=&chapterId=&paragraphIds=&pageSize=` → `Lra/cihai; search(J,J,String,I)`
- 发布/详情：`POST /argus/api/v2/chapterreview/addcomment`、`POST /argus/api/v2/common/comment/publish`、`POST /argus/api/v1/common/comment/publish`、`GET /argus/api/v1/common/comment/commentdetail`、`GET /argus/api/v1/interaction/getfront?bookId=&chapterId=`

### 4.6 其他
- `GET /argus/api/v1/booklist/getBookListDetail?bookListId=%1$d&size=%2$d&page=%3$d&selectedBookId=%4$d`
- `GET /argus/api/v1/author/getauthorbooks?authorId=%1$d`
- 完整 557 条见 `E:/work/_recon_qidian/api_full.json`（字段：`dex/cls/method/desc/http/path/form/params`）。

## 5. 签名与公共参数

- 签名/公共头入口：`FockUtil.addRetrofitH(Request)`（拦截器 1）与 `FockUtil.getH(String, String, RequestBody)`（POST 场景，`initQDHttp$lambda-1` 里还有 `checkKnobsUrl` 后回调）。
- **静态不可得**：`FockUtil` 仅存在于 `classes10.dex`，其 `<clinit>` 被替换为大量 `Lshellsuperv/vmppro;->init(I)V`，`addRetrofitH`/`getH` 等方法 `nins 0`（无 code）。判定为 VMP/抽取壳保护（`shellsuperv`），签名核心在运行时解密。
- 其他签名相关字符串（classes.dex / 3 / 4 / 6 / 7 / 8）：
  - `qid`、`sign`、`nonce`、`timestamp`、`token`、`access_token`、`imei`、`qimei`、`qimei36`、`oaid`、`androidId`、`deviceId`、`User-Agent`、`Referer`、`Cookie`、`Authorization`
  - `cishu-sign` / `cishu-sign-version`、`encryptSign`、`calcOauthSignNative`、`addNoSignHeader`/`addNoSignHeaders`、`getPostSign`/`getPostSignLarge`/`getPostSignSmall`/`getPostSignOrigin`
  - `fillArgumentForRequest generateSign cost =`（`Lpo/e;` classes8.dex）属于 RDelivery 第三方书源 SDK（`rdelivery` + appKey 拼串后 `Lw/c;->search(String)` 签名），**与起点自家 API 签名无关**，勿混用。
  - 响应时间偏差检查读请求头 `tstamp`（见拦截器 f）。

## 6. 实测（curl）

```bash
curl -s -i 'https://druidv6.if.qidian.com/argus/api/v3/bookdetail/get?bookId=1010868264&isOutBook=0'
# HTTP 402
# {"Result":-3,"Message":"签名错误"}

curl -s -i 'https://www.qidian.com/'
# HTTP 202，返回反爬 probe.js
```

结论：未带签名/公共参数时网关直接返回 402 签名错误，接口无法裸调。

## 7. 可落地接入建议（给 NovelApp）

1. **搜索**：先按 `/argus/api/v2/booksearch/searchbooks` 走抓包确认参数（keyword/page/pageSize/site），或退而用 `/argus/api/v1/searchalias/get?key=` + `getsearchpage` 组合；若动态签名暂不可得，建议 NovelApp 侧先走**官网/Web 端公开搜索**（www.qidian.com 有反爬，需 UA/Referer）或使用其它可直连书源，不要直接裸调 druidv6。
2. **详情**：`GET /argus/api/v3/bookdetail/get?bookId=&isOutBook=0`，需签名头（qid/sign/nonce/timestamp 等）。
3. **目录/正文**：`chapterlist/getsimple` → `bookcontent/getkey` → `getcontentbatch`（正文还涉及 `FockUtil.shuffleText/restoreShufflingText` 乱序还原，需动态抓取 key/算法）。
4. **评分**：`bookdetail/getrankfansvalue`、`getmonthfansvalue`（bookId/pg/pz）。
5. **书评**：`common/plus/comment/commentlist`（appId/targetId/sort/pg/pz/useCursor/cursor/sourceId）；段评用 `chapterreview/getparagraphscomments*`。
6. **要跑通签名**：需动态方案（Frida hook `FockUtil.addRetrofitH` / `getH` 或拦截 OkHttp `Request.headers`），静态壳内算法无法从 DEX 提取；或在已 root 设备抓包拿完整请求头后复放。

## 8. 待确认/未完成

- `/argus/api/v2/booksearch/searchbooks` 的精确参数与响应结构（静态无引用，需抓包）。
- `FockUtil.addRetrofitH/getH` 生成的具体 header 名与签名算法（壳保护，需 Frida/抓包）。
- 响应字段结构：APK 内 Bean 类未逐一导出（本次只导出接口注解层），可后续用 `dumpclass.py` 对 `ServerResponse`/各 Bean 补充。
