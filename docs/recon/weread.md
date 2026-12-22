# 微信读书 APK 接口勘查报告（t5）

> 分析对象：`%USERPROFILE%/Downloads/微信读书.apk.1`（136,587,848 字节）
> 反编译产物：`E:/weread_jadx/sources`（jadx 1.5.x，7 个 dex；assets/*.hbc 为 React Native Hermes bundle，未作主要依据）
> 方法：静态反编译分析（Retrofit 接口定义 + 拦截器 + 调用点）。**未在真实设备/网络上抓包实测**，所有结论均为源码证据，标注了置信度。
> 约束：本报告只写文档，不改 NovelApp 的 lib/ 代码。

## 0. 结论速览（给接入方的 TL;DR）

| 能力 | 首选接口 | 是否需要登录 | 备注 |
|---|---|---|---|
| 搜索 | `GET https://i.weread.qq.com/store/search` | 游客 vid 即可（推荐带 accessToken+vid） | 15 个 Query 参数，核心为 keyword/count/maxIdx，其余有默认值 |
| 标题精确搜索 | `POST https://i.weread.qq.com/store/titlesearch` | 同上 | JSON body `{"keywords":["..."]}` |
| 书籍详情/评分 | `GET https://i.weread.qq.com/book/info?bookId=` | 游客 vid 即可 | 评分字段在返回的 BookPromote（含 newRating/newRatingDetail/deepVRating 等） |
| 批量详情 | `POST https://i.weread.qq.com/book/infos` | 同上 | body `{"bookIds":[...],"teenmode":0}` |
| 目录 | `POST https://i.weread.qq.com/book/chapterInfos` | 带 accessToken 更稳 | body 为 bookIds/synckeys 等数组 |
| 书评列表 | `GET https://i.weread.qq.com/review/list` | 部分列表游客可看（标 `listType`/`listMode`） | `listType` 枚举见 §3；`synckey` 游标翻页 |
| 评分筛选书评 | `GET https://i.weread.qq.com/book/podcasts` | 游客可试 | `listType=100000/500000/999999` 分别对应 1 星/5 星/最近 |
| 正文/书源 | `GET https://i.weread.qq.com/book/chapterdownload` 或 `/book/download` | **强依赖登录+付费参数** | 返回加密字节流，需 `libencrypt.so` 的 AES 密钥派生解密，静态还原成本高 |
| 阅读进度上报 | `POST https://i.weread.qq.com/book/read` | 是 | 带 timestamp/random/signature，签名 token 来自 `GET /config?token=1` |

**认证体系一句话**：这个版本的 App API（`i.weread.qq.com`）不是旧开源版 `wr_skey` 签名体系；普通接口靠请求头/查询参数里的 **`vid` + `accessToken`**，登录/登出类接口外挂一层 **SHA-256 防重放签名**，游客登录的签名则走 native 库 `libencrypt.so`。

---

## 1. 域名与网络栈

| 项 | 值 | 来源 |
|---|---|---|
| App Retrofit API base | `https://i.weread.qq.com` | `com/tencent/weread/feature/Official.java: url()` |
| 微服务域名 | `weread.qq.com` | `Official.microServiceURL()` |
| AE 服务域名 | `ae.weixin.qq.com` | `Official.aeServiceURL()` |
| 线上 key/配置地址 | `https://i.weread.qq.com/config?token=1` | `BaseReportService.java:146-148` |
| 测试环境域名 | `wo4.weread.qq.com` | `OverFreqInterceptor.java:41` |
| 其他 | cdn/res/oss/gap.weread.qq.com | dex/资源字符串 |
| HTTP 栈 | OkHttp + Retrofit + Fastjson（`WRKotlinService`） | `com/tencent/weread/network/WRKotlinService.java` |

### 1.1 公共请求头（`WRRequestInterceptor`，所有请求注入）

`com/tencent/weread/network/WRRequestInterceptor.java` 固定添加：

| Header | 值 / 说明 |
|---|---|
| `osver` | 手机系统版本（Build.VERSION.RELEASE 一类） |
| `appver` | `AppConfig.appVersion.appVersionCode`（如 9.x.x.x） |
| `basever` | `PackageManager.versionName.versionCode` |
| `channelId` | 渠道号 |
| `User-Agent` | `WeRead/<AppConfig.appVersion> WRBrand/<BrandUtil.getBrandName()> <System.getProperty("http.agent","Android WeRead")>` |
| `baseapi` | Build.VERSION.SDK_INT |

> 还有 `APP_VERSION = AppConfig.appVersion + "." + appVersionCode` 用于日志/上报。

### 1.2 登录态注入（`LoginStateInterceptor`）

`com/tencent/weread/network/interceptor/LoginStateInterceptor.java`：

- 常量：`HEADER_ACCESS_TOKEN = "accessToken"`，`HEADER_VID = "vid"`。
- `isCheckLoginState = true` 且已登录：请求头加
  ```
  accessToken: <LoginInfo.accessToken>
  vid: <LoginInfo.vid>
  ```
- `isCheckLoginState = false`：把 `vid` 作为 **URL 查询参数**追加（`addEncodedQueryParameter("vid", vid)`），便于游客态/缓存键。
- 若标记需要登录但 `loginInfo == null`，抛 `"no login account"`。
- `addLoginStateHeader(Map)` 把 vid、accessToken 两个 key 放进 map（用于不适合放 header 的请求体/表单）。

**登录态模型 `LoginInfo`**（`com/tencent/weread/account/domain/LoginInfo.java`）字段：
`accessToken, config, isFirstLogin, isGuestLogin, openId, refreshToken, user, userAgreement, vid, wxAccessToken`。
→ 接入 NovelApp 至少持久化 `vid` 与 `accessToken`（游客登录也会返回这两个）。

### 1.3 其他拦截器

- `VerifyAccountInterceptor`：可追加 `wr_ticket`、`wr_randstr` 头（验证码/风控场景，非全量）。
- `OfflineInterceptor`：可加 `offline: 1`。
- 全量 Java 源码 + dex 字符串 + native 库中检索 `wr_rs/wr_skey/wr_vid/wr_fp/wr_uid`：**未发现**（仅在 WebView 登录 URL/JS bridge 里出现 `skey`）。结论：App API 不走旧版 `wr_skey` 签名，改走 vid+accessToken。

---

## 2. 认证与签名

### 2.1 账号/游客登录

接口定义：`com/tencent/weread/account/model/WRLoginService.java`（Retrofit）。

| 方法/路径 | 请求 | 关键字段 |
|---|---|---|
| `POST /login` | JSON | `code, deviceId, trackId, timestamp(long ms), random(int 0..999), signature, vid?, accessToken?, isLogin..., deviceName, deviceType` |
| `POST /guestLogin` | JSON | `deviceId, newDeviceId, timestamp(int 秒!), random(int), signature, pf, ...` |
| `POST /login`（refreshToken 流程） | JSON | `refreshToken, deviceId, timestamp, random, signature` |
| `POST /device/logout` | JSON | `deviceId, timestamp, random, signature` |
| `POST /user/signature`（BaseAccountService） | JSON | `deviceId, timestamp, random, signature` |

**普通 `/login` 防重放签名**（`AntiReplayAction.DefaultImpls.getAntiReplaySignature`，`LoginService` 调用）：

```
signature = lower_hex( SHA256( String.valueOf(timestamp) + token + random ) )
```
- `token = deviceId`（登录/登出时）
- `timestamp = System.currentTimeMillis()`（毫秒）
- `random = SecureRandom.nextInt(1000)`（0..999）
- 拼接顺序：**timestamp 十进制字符串 + token + random 十进制字符串**，最后 `Hex.encodeHex` 小写 hex。例如 `ts=1700000000000`、`token="dev"`、`random=7` → SHA256(`"1700000000000dev7"`)。
- 登录调用（`LoginService.getLoginInfoObservable`）：`WRLoginService.login` 传入 `code, deviceId, "", timestamp, random, signature, ..., deviceName, deviceType, 960`。

**游客登录**（`LoginService.guest(boolean z10)`）：
- `tsSec = (int)(System.currentTimeMillis() / 1000)`（**秒**，不是毫秒）
- `rand = SecureRandom.nextInt(Integer.MAX_VALUE)`
- 新设备：`signature = EncryptUtils.i([token="", String.valueOf(rand), String.valueOf(tsSec), newDeviceId])`
- 老设备：`signature = EncryptUtils.i([token="", String.valueOf(rand), String.valueOf(tsSec), oldDeviceId])`，body 同时带 oldDeviceId + newDeviceId
- 请求字段：`guestLogin(deviceId, newDeviceId, timestamp=tsSec, random=rand, signature, ...)`

> ⚠️ `weread.encrypt.EncryptUtils.i(String[])` 是 **native 方法**，加载 `libencrypt.so`（`NativeSafeLoader.safeLoadLibrary(..., "encrypt")`）。实现位于 `libencrypt.so` 导出符号 `Java_weread_encrypt_EncryptUtils_nativeGetSignatures` → C++ `weread::GenSignature(std::vector<std::string>)`。该 .so 还引用 `SHA256_*`、`SHA224_*`、`std::sort`/插入排序符号 → 推断内部会**排序输入串**后再做 SHA256/SHA224（具体盐值/最终 hex 需反汇编 .so 确认）。不能把它当普通 SHA256 复现；接入方若走游客登录，需要逆向 libencrypt.so 或用真机 frida hook `nativeGetSignatures`。

### 2.2 阅读进度上报签名（`/book/read`、`/book/batchUploadProgress`）

- `BaseReportService.java:102-148`：`POST /book/read`、`POST /book/uploadProgress`、`POST /book/batchUploadProgress`、`GET /book/getProgress`、`POST /logReport`、`GET /config?token=1`。
- `GET /config?token=1` 返回 `EncryptParam{timestamp: long, token: String}`；客户端把返回 token 存入 `ReportService.READ_TROUBLE` 并记录 `timestamp` 与本地时间差。
- 上报时：`signature = SHA256( String.valueOf(serviceTimestamp) + READ_TROUBLE + random )`（`ReportService$updateProgress$2`、`ReportService$resendOfflineReadingInfos$2` 调用 `getAntiReplaySignature(READ_TROUBLE, serviceTimestamp, nextInt)`），`random = nextInt(1000)`。
- 这是“免费阅读/时长上报”，与抓取书源无关，但说明风控签名模式。

### 2.3 正文解密（`libencrypt.so` 的 AES 部分）

- `weread.encrypt.EncryptUtils` 静态块加载 `libencrypt.so`，JNI 符号：
  - `nativeGetSignatures(String[])` → 游客签名
  - `nativeCheckSignature(int sdkInt)` → 签名校验
  - `nativeDecryptKey(byte[] vid, byte[] bookId, byte[] chapterUid)` → 旧方案章节密钥
  - `nativeDecryptHeaderKey(long, byte[])` / `nativeDecryptData(byte[],int,int,byte[],int)` / `nativeDecryptByte(byte,byte[],int)` / `nativeEncryptData` / `nativeKeyBoardKey()`
- Java 封装：
  - `EncryptUtils.h(vid, bookId, chapterUid)`：旧章节密钥（`Reader.getSalt(bookId, chapterUid)`、`GilbertVernamOutputStream`）。
  - `EncryptUtils.d(vid, encryptKey)`：新方案，`ChapterResp` 读取下载文件时用文件头里的加密 key 解出真实密钥。
  - `GilbertVernamInputStream` 用 `EncryptUtils.b/e` 字节流加解密；`GilbertVernamOutputStream` 用 `EncryptUtils.h`。
- `.so` 导出 C++ 符号含 `AES_cbc_encrypt`、`AES_set_decrypt_key`、`AESEncrypt/Decrypt`、`AESDecrypt_CBC128_PKCS7_KeyIV`、`SHA256/SHA224` → 正文为 **AES-CBC/PKCS7 + 自定义 key 派生**。

  **纯 HTTP 层拿不到明文正文**，接入 NovelApp 若只做搜索/详情/评分/书评可完全绕过；做“书源正文”需移植/调用 libencrypt.so 的 ARM64 实现（或改走 Web 端接口）。

### 2.4 Web/JSBridge 说明

`assets/WeReadApi.js` 为 WebView JS Bridge：`getAppInfo` 返回 version/appName/vid/skey。旧网页端的 `skey` 只在这个 WebView 体系里用，App 原生 API 不使用。

---

## 3. 搜索接口

### 3.1 综合搜索：`GET /store/search`

定义：`com/tencent/weread/storeSearch/model/BaseStoreSearchService.java:18-20`

```
GET https://i.weread.qq.com/store/search
  ?keyword=<必填，非空>
  &author=<可空字符串，做作者过滤时传>
  &authorVids=<可空字符串>
  &categoryId=<可空字符串，分类ID>
  &count=<Integer，每页条数，默认20>
  &maxIdx=<Integer，翻页起始偏移>
  &type=<Integer，搜索类型>
  &v=<Integer，接口版本，固定2>
  &outer=<int，0=OFF / 1=ON>
  &fromBookId=<字符串，可空>
  &scope=<int>
  &scene=<int>
  &filterType=<int，默认0=FilterType.NONE>
  &filterField=<字符串，可空>
  &queryUid=<字符串，上次响应回填>
  &isQueryWord=<int，0/1>
```

调用封装 `StoreSearchService.loadSearchBooks(...)` 内部固定值：
- `v = 2`（`SEARCH_API_VERSION`）
- `count = 20`（`LOAD_ITEM_COUNT`，首页可用 20）
- `outer = SearchOuterBook.ON.ordinal() (1) / OFF (0)`
- `filterType = FilterType.NONE.value (0)` 默认；`FilterType` 枚举：`NONE(0), CategoryId(1), Publisher(2), CopyRight(3), Author(4)`
- `queryUid`：把上一次响应中的 `queryUid` 回填（用于搜索推荐/联想一致性）
- `isQueryWord = isQueryWord ? 1 : 0`
- `scene`、`scope` 来自 `SearchParams`（`scope` 初始 = 书籍详情返回的 `detail.getScope()`）；`SearchFragment.SearchFrom` 枚举：`SEARCH_FROM_UNKNOWN, BOOK_STORE, DISCOVER, BOOK_SHELF, BOOK_DETAIL, WRITE_REVIEW, FINISH_READING_PAGE, BOOK_INVENTORY, QUERY_DICTIONARY, CHAT_STORY, READING, ARTICLE_BOOK, FAKE_BOOK_SHELF, STORY, CHAT, SUBSCRIBE, REVIEW_DETAIL`。接入时这颗 scene 不确定就传 0，实测调整。

**最小可用请求示例**（待实测确认服务端是否接受缺省参数）：
```
GET /store/search?keyword=三体&author=&authorVids=&categoryId=&count=20&maxIdx=0&type=0&v=2&outer=0&fromBookId=&scope=0&scene=0&filterType=0&filterField=&queryUid=&isQueryWord=0
Header: vid: <VID>; accessToken: <TOKEN>（游客可只带 vid 查询参数）
```

响应：`SearchBookList extends GlobalListInfo<SearchBookInfo>`
- `SearchBookList`：`data: List<SearchBookInfo>`, `parts: List<String>`, `queryUid: String`, `sid: String`, `updated`（继承自 `GlobalListInfo`）
- `SearchBookInfo extends StoreBookInfo` 字段：`bookContentInfo, isInShelf, mpContentInfo, scheme, scope, tag, tagName, url, wBookId, bookInfo: SearchBook, keyword, seq=-1, subscribeCount=-1, titleMatch=true`
  - 常量：`SCOPE_DEFAULT=0, SCOPE_LECTURE=1, SCOPE_BOOK_CONTENT=12, SCOPE_ALBUM_PROMOTE=14, SCOPE_AI_WIKI=100, UNDEFINED=-1`
  - getter：`getBookContentInfo/getKeyword/getMpContentInfo/getScheme/getScope/getSeq/getSubscribeCount/getTag/getTagName/getTitleMatch/getUrl/getwBookId`
- `StoreBookInfo` 字段：`bestMark, bookInfo(SuggestBook), commentCount, hints, lectureInfo, likeCount, listenCount, readingCount, riseCount, searchIdx, subscribeSeq, type`
- `SuggestBook extends Book`：`book: Book, lectureInfo, marketType, newRatingDetail: RatingDetail, reason, searchCount, translator`
- 核心书籍对象 `com/tencent/weread/model/domain/Book.java`（92 字段，moai Domain）常用 getter：
  `getBookId, getTitle, getAuthor, getCover, getIntro, getCategory, getPublisher, getCpName, getSource, getNewRating(int), getNewRatingCount(long), getRatingCount(int), getRatingTitle(String), getStar(int), getTotalWords(long), getFinished, getBookStatus, getVersion, getUpdateTime, getMaxFreeChapter, getPrice, getPayType, getSoldout, getFormat, getType, getIsbn, getPublishTime, getPublishPrice, getOriginalPrice, getCentPrice, getLanguage, getLastChapterIdx, getLastChapterCreateTime`
  （`inStoreBookId` 不在 Book，而在 `BookPromote`）

### 3.2 标题搜索：`POST /store/titlesearch`

```
POST https://i.weread.qq.com/store/titlesearch
Content-Type: application/json
{"keywords": ["三体", "三体2"]}
→ SearchBookList（同上）
```
用于“书名精确匹配/批量补全”，响应结构同 §3.1。

### 3.3 其他搜索入口

| 路径 | 用途 | 来源 |
|---|---|---|
| `GET /book/search?bookId=&keyword=&mode=&chapterUid=&posBegin=&posEnd=&v=&count=` | 书内全文搜索 → `ContentSearchResultList` | `BaseBookService` |
| `POST /book/locate` | 书内定位 | `BaseBookService` |
| `GET /sdk/search/qualitative?q=` | SDK 搜索（dex 字符串） | 待确认调用方 |
| `GET /cloudbooksearch/preheat` | 搜索预热 | dex 字符串 |
| `POST /topic/search` | 话题搜索 → `SuggestTopic` | `review/topic/model/BaseTopicReviewListService` |

---

## 4. 书籍详情 / 目录 / 评分

### 4.1 单本详情：`GET /book/info`

`com/tencent/weread/book/BaseBookService.java:100-111`

```
GET /book/info?bookId=<BOOK_ID>&teenmode=0
GET /book/info?bookId=<BOOK_ID>&myzy=0&source=<SOURCE>&teenmode=0
→ BookPromote
```

### 4.2 批量详情：`POST /book/infos`

```
POST /book/infos
{"bookIds": ["<BOOK_ID1>", "<BOOK_ID2>"], "teenmode": 0}
→ BookInfoList
```

### 4.3 目录：`POST /book/chapterInfos`

`com/tencent/weread/book/BaseChapterService.java`，4 个重载：
1. `(bookIds, synckeys, teenmode, updateTimes?, maxfreeIdx?)`
2. `(bookIds, synckeys, paidCount, price, maxfreeIdx, teenmode)`
3. `GetChapterInfosWithPaidCount(bookIds, synckeys, paidCount, maxfreeIdx, teenmode)`
4. `GetChapterInfosWithPrice(bookIds, synckeys, price, maxfreeIdx, teenmode)`

```
POST /book/chapterInfos
{"bookIds":["<BOOK_ID>"], "synckeys":[0], "teenmode":0, "maxfreeIdx":[0], "updateTimes":[0]}
→ ChapterInfoList { data: List<ChapterList>, isChapterPaidChanged, updated }
```
`ChapterList`：`getBook(), getBookId(), getChapterUpdateTime(), getChapters(): List<Chapter>, getPaid(), getPrice(): List<ChapterPrice>, getSoldout()`。

其他章节/详情相关：
- `GET /book/footer?bookId=` → `BookFoot`（底部信息）
- `POST /book/lastchapteridx` → 最近阅读章节
- `GET /book/underlines?bookId=&chapterUid=&synckey=` → `BookUnderline` 划线
- `POST /book/notfound {"title","author"}` → 缺书订阅
- `GET /reader/tips`、`GET /reader/report`、`POST /book/readreviews`（划线同步）

### 4.4 评分字段（不存在单独 /rating 接口，全部在 Book/BookPromote 内）

dex/java 中**没有独立 `/rating` 或 `/score` 路径**；评分在 `GET /book/info` 和搜索结果的 `Book`/`SuggestBook` 里：

- `Book`：`newRating: int`（新评分制，0–100 量级）、`newRatingCount: long`、`ratingCount: int`、`ratingTitle: String`、`star: int`
- `BookPromote` 额外字段：`deepVRating: Integer`、`newRatingDetail: RatingDetail`、`showDeepVRatingLabel: Integer`、`deepVRatingLabel` 相关；`BookPromote` 还含 `subscribeCount=-1, subscribeSeq=-1, bookplateId, bookplateText, categories, copyrightInfo, coverBoxInfo, cpid, finishReadingTime, hideFriendMark, hideReview, inStoreBookId, isStartReading, journalInfo, limitShareChat, markedStatus, paperBook, promote, rankList, showPdf2Epub, skuInfo, tags, totalReadingTime, translatorSeg`。
- `RatingDetail`（`com/tencent/weread/model/customize/RatingDetail.java`）字段：`good: long, fair: long, poor: long, recent: long, myRating: String="", title: String=""`（内部分布：推荐/一般/不行/最近；并有内部枚举 `Level`）。

**接入映射建议**：
- NovelApp 展示评分：`newRating`（或 `star`）× 换算；评分人数取 `newRatingCount`/`ratingCount`；详细分布取 `newRatingDetail.good/fair/poor/recent`。
- 写评分/书评：`POST /review/add` 的 `AddReviewWithStar` 带 `star` 字段（见 §5.4），或 `AddReviewForAlbum`。

---

## 5. 书评（评论）接口

### 5.1 `GET /review/list`（核心列表，多态响应）

定义：`com/tencent/weread/review/book/model/BaseBookReviewListService.java:44-75`

| 重载 | Query 参数 | 返回 |
|---|---|---|
| Top 热门 | `listType=3, bookId, synckey(long), count, listMode=3` | `TopBookReviewList` |
| Friends 好友 | `listType=4, bookId, synckey, listMode=3` | `FriendsBookReviewList` |
| WonderfulChapter 章节精选 | `listType=8, bookId, chapterUid, synckey, listMode=3` | `WonderfulBookChapterReviewList` |
| Newest 最新 | `bookId, listType=8, synckey, type=4, count` | `NewestBookReviewList` |

`ReviewListType` 枚举（`com/tencent/weread/review/model/ReviewListType.java`，`listType, reviewListAttr`）：
`BOOK(2,1), BOOK_TOP(3,16), BOOK_FRIEND(4,8), BOOK_READING(5,1), USER(6,2), TIMELINE_FRIEND(7,4), BOOK_WONDERFUL(8,32), TIMELINE_BOOK(10,128), USER_NOTE(11,256), LECTURE(14,4096), LECTURE_TOP(15,8192), TOPIC(101,512)`。
常量：`BookReviewListService.BOOK_WONDERFUL_REVIEW_COUNT=100, FRIEND_RATING_REVIEW_COUNT=20, NEWEST_BOOK_REVIEW_COUNT=5`。

响应基类 `ReviewList extends IncrementalDataList<ReviewItem>`：
- `ReviewList`：`data: List<ReviewItem>, atUsers, columns, hasNewReviews, refUsers, updated`
- `IncrementalDataList`：`hasMore, isClearAll, listInfoId, removed, synckey(long), syncver(long), totalCount`
- `ReviewItem`（`com/tencent/weread/kvDomain/customize/ReviewItem.java`）字段：`reviewId, review(ReviewContent), comments: List<? extends Comment>, commentsCount, commentsForList, hotComments, likes, likesCount, likesForList, friendLikesCount, groupAddedReviewCount, chapterShareCount, readCount, refCount, refList, refReview, originalReview, refContentsForList, repostBy, repostCount, rewardList, rewardMotto, rewardUsers, listenCount, isCanReward, bookFinderSuccessCount, tinyStoryInfo, reviewLectureExtra`
- `domain.Review`（`com/tencent/weread/model/domain/Review.java`）getter：`getReviewId, getBookId, getBook(), getAuthor(), getContent, getAbs, getStar(int), getScore(int), getRange, getChapterUid(String), getChapterTitle, getChapterIdx, getCreateTime(Date), getCommentsCount, getLikesCount, getDislikeCount, getReadCount, getNoteCount, getPictures, getTitle, getType, getFinishReading, getIsPrivate, getAttr`
- `ReviewContent` 字段：`album, groupInfo, link, magazine, medals, refMpInfo, rnInfo, topics, track`

**翻页**：首次 `synckey=0`，响应里带回 `synckey`（long）与 `hasMore`，下次把 `synckey` 带上即可。

### 5.2 单条书评与评论

`com/tencent/weread/review/model/BaseSingleReviewService.java`：
- `GET /review/single?reviewId=<ID>&bookReviewCount=<N>` → `RichDataReviewItem`（在 ReviewItem 基础上含 `htmlContent, atUsers, bookReviewCount, columns, refUsers, synckey`）
- `GET /review/commentloadmore?reviewId=&booklistId=&commentId=&maxIdx=&count=&isExpandAll=` → `CommentLoadMoreResult{comments:List<CommentContent>, commentsCount, commentsHasMore, hotComments, parent, topComments}`
- `GET /review/relatedReviews?reviewId=&count=` → 相关书评
- `GET /review/relatedbooklist?reviewId=` → 相关书单

### 5.3 书评筛选（评分维度）

`com/tencent/weread/book/detail/model/BaseBookDetailService.java`：
```
GET /book/podcasts?bookId=<BOOK_ID>&synckey=<long>&count=120&listType=<int>&reviewListType=<int>
→ BookLightReadList { bookId, listType=-1, reviews: List<BookLightReadData>, reviewsHas1Star, reviewsHas5Star, reviewsHasMore, reviewsHasRecent, synckey(long) }
```
`BookDetailService` 常量：
- `LIST_TYPE_REVIEW = 2`
- `LIST_TYPE_REVIEW_FIVE_STAR = 500000`
- `LIST_TYPE_REVIEW_ONE_STAR = 100000`
- `LIST_TYPE_REVIEW_RECENT = 999999`
转换：`toCGIListType(i)`：100000/500000/999999 → 2，其余原值；`toCGIReviewListType(i)`：100000→2，500000→1，999999→3，其它→0。`syncRatingReviewFilterList(bookId, i10)` 调 `syncBookLightReads(bookId, i10, 120)`。
`RatingFilterType` 枚举（`com/tencent/weread/reader/container/view/RatingFilterType.java`）：`ALL("全部",0), ONE_STAR("不行",1), FIVE_STAR("推荐",5), RECENT("最近",-1)`，`toReviewListType()` 映射到上述常量。
`BookLightReadData`：`authorOpus(Book), bookInventory, booklist, paperBookUrl, review(ReviewItem), similar: List<StoreBookInfo>`。

另：`GET /book/chapterReview?bookId=&chapterUid=&synckey=&getShareCount=` → `ChapterReviewNetworkResponse`（章节书评）。

### 5.4 写操作（NovelApp 若只读可忽略）

`POST /review/add`（多个变体）：
- `AddReviewWithStar`：`bookId, content, range, translateMode, abstract, type, bookVersion, atUserVids, star, isPrivate, friendship, htmlContent, topicRanges, title, notVisibleToFriends, onlyVisibleOneBook, pictures`
- `AddNormalReview`：`content, pictures, type, notShareToFriend, link, topics, bookId, isPrivate, friendship, notVisibleToFriends`
- `AddReview`、`AddGroupReview`、`AddMpReview`、`AddAudioReview`、`AddReviewForAlbum`（带 `albumId, trackId, star`）等

其他：`POST /review/comment`、`/review/commentlike`、`/review/delComment`、`/review/delete`、`/review/edit`、`/review/useredit`、`/review/repost`、`/review/accuse`、`/review/like`、`/review/dislike`。

---

## 6. 书源 / 正文

### 6.1 下载接口

`com/tencent/weread/book/BaseBookDownloadService.java`（Retrofit `@Streaming`，返回 `Observable<Response<ResponseBody>>`）：

```
GET /book/download?bookId=<BOOK_ID>
GET /book/chapterdownload
  ?bookId=<BOOK_ID>
  &chapters=<CHAPTER_UIDS>      // 逗号分隔/数组
  &pf=<PF> &pfkey=<PFKEY> &zoneId=<ZONE_ID>
  &bookVersion=<int>            // 书籍版本号
  &bookType=<String>            // JSON/EPUB/PDF/TXT（ReaderStorage.BookType）
  &quote=<String>
  &release=<int>
  &stopAutoPayWhenBNE=<int>
  &preload=<int>
  &preview=<int>
  &offline=<int>
  &giftPayingCard=<int>
  &enVersion=<String>
  &modernVersion=<String>
  &teenmode=<int>
```

- `pf` / `pfkey` / `zoneId` 的来源在 Java 层未找到（`pfkey` 仅出现在 Midas 支付 SDK），**属于付费/登录强相关参数**，需动态抓包确认。
- `BookDownloadService.requestStream` 被 jadx 标 `Method not decompiled`，调用链需真机验证。
- 解析：JSON 版走 `untarJSON`；EPUB/TXT 走 `unzipUploadBookResponse`。
- 章节文件格式（`ChapterResp`）：自定义二进制头（`MAGIC_NUMBER` / `NEW_MAGIC_NUMBER`）+ chapterUids 列表 + 加密 key 块（NEW 版用 `EncryptUtils.d(vid, encryptedKey)` 解出密钥）+ 正文压缩块。正文解密依赖 `libencrypt.so`（见 §2.3）。

### 6.2 阅读进度（可选）

`GET /book/getProgress?bookId=`、`POST /book/read`（字段极多，含 `chapterUid, chapterIdx, chapterOffset, chapterProgress, readingTime, summary, timestamp, random, signature, ...`）、`POST /book/uploadProgress`、`POST /book/batchUploadProgress`、`POST /book/markstatus`。

### 6.3 书源接入判定

- **搜索/详情/目录/评分/书评**：纯 JSON over HTTPS，只要拿到游客/登录态的 `vid + accessToken` 即可接入，适合 NovelApp 首选。
- **正文书源**：被 `pf/pfkey` 付费参数 + AES 原生解密双重保护，静态逆向成本高；不建议在 NovelApp 首个版本把它作为唯一书源，可作为后续专项（移植 libencrypt.so 或 hook）。

---

## 7. 给 NovelApp 的接入模板（按能力）

### 7.1 通用请求头

```http
Host: i.weread.qq.com
User-Agent: WeRead/<APPVER> WRBrand/<BRAND> Dalvik/2.1.0 (Linux; U; Android <OSVER>; <MODEL> Build/<BUILD>)
osver: <OSVER>
appver: <APPVER>
basever: <BASEVER>
channelId: <CHANNEL>
baseapi: <SDK_INT>
vid: <VID>
accessToken: <ACCESS_TOKEN>     # 游客可尝试省略；普通读接口带 vid 即可
```

### 7.2 搜索（TS 伪代码）

```ts
const q = new URLSearchParams({
  keyword, author: '', authorVids: '', categoryId: '',
  count: '20', maxIdx: String(offset), type: '0', v: '2', outer: '0',
  fromBookId: '', scope: '0', scene: '0', filterType: '0', filterField: '',
  queryUid: lastQueryUid ?? '', isQueryWord: '0',
});
const r = await fetch('https://i.weread.qq.com/store/search?' + q, { headers });
const { data, queryUid, hasMore } = await r.json();
```

### 7.3 详情 + 评分

```ts
const info = await fetch('https://i.weread.qq.com/book/info?bookId=' + bookId + '&teenmode=0', { headers }).then(r => r.json());
// info.newRating / info.newRatingCount / info.newRatingDetail.{good,fair,poor,recent} / info.deepVRating
```

### 7.4 书评列表

```ts
// 热门（Top）
GET /review/list?listType=3&bookId=<BOOK_ID>&synckey=0&count=20&listMode=3
// 最新
GET /review/list?bookId=<BOOK_ID>&listType=8&synckey=0&type=4&count=5
// 评分筛选
GET /book/podcasts?bookId=<BOOK_ID>&synckey=0&count=120&listType=500000&reviewListType=1
// 下一页：带响应中的 synckey
```

### 7.5 签名（仅登录/上报需要）

```python
import hashlib, time, random
def anti_replay(token: str, ts_ms: int, rand: int) -> str:
    return hashlib.sha256(f"{ts_ms}{token}{rand}".encode()).hexdigest()
# /login: token=deviceId, ts_ms=毫秒, rand=0..999
# 游客签名不能这样算：走 libencrypt.so 的 nativeGetSignatures([token="", str(rand), str(ts_sec), deviceId])
```

### 7.6 登录获取 vid/accessToken（需真机配合）

- 微信内授权 / 手机号验证码 / 游客三者都会返回 `LoginInfo`。
- 游客路径 `POST /guestLogin` 需要 native 签名；若 NovelApp 自己实现登录**不现实**，建议：
  1. 由用户在 WebView 或官方 App 登录后导出 `vid/accessToken` 注入 NovelApp 配置（用户态）；
  2. 或逆向 libencrypt.so 的 `GenSignature` 后在 Node/Go 侧复刻（后续专项）。

---

## 8. 证据索引（反编译源码路径）

| 主题 | 文件 |
|---|---|
| 域名 | `com/tencent/weread/feature/Official.java` |
| 公共头 | `com/tencent/weread/network/WRRequestInterceptor.java` |
| 登录态 | `com/tencent/weread/network/interceptor/LoginStateInterceptor.java` |
| 防重放 | `com/tencent/weread/util/action/AntiReplayAction.java` |
| 登录 | `com/tencent/weread/account/model/LoginService.java`、`WRLoginService.java`、`LoginInfo.java` |
| 游客/native 签名 | `weread/encrypt/EncryptUtils.java`、`lib/arm64-v8a/libencrypt.so` |
| 搜索 | `com/tencent/weread/storeSearch/model/BaseStoreSearchService.java`、`StoreSearchService.java`、`com/tencent/weread/storeSearch/fragment/SearchParams.java` |
| 搜索模型 | `SearchBookList.java`、`SearchBookInfo.java`、`StoreBookInfo.java`、`SuggestBook.java`、`model/domain/Book.java` |
| 详情 | `com/tencent/weread/book/BaseBookService.java`、`BaseChapterService.java`、`BookInfoList.java`、`ChapterInfoList.java` |
| 评分 | `BookPromote.java`、`RatingDetail.java`、`BookDetailService.java`、`RatingFilterType.java`、`BookLightReadList.java`、`BookLightReadData.java` |
| 书评 | `com/tencent/weread/review/book/model/BaseBookReviewListService.java`、`review/model/BaseSingleReviewService.java`、`ReviewListType.java`、`ReviewItem.java`、`domain/Review.java` |
| 正文下载 | `com/tencent/weread/book/BaseBookDownloadService.java`、`com/tencent/weread/reader/storage/ChapterResp.java`、`com/tencent/weread/reader/Reader.java` |
| 进度签名 | `com/tencent/weread/book/BaseReportService.java`、`ReportService.java` |

## 9. 未确认 / 待实测项

1. 无网络实测：`/store/search` 的 `type`、`scene`、`scope` 合法枚举值及各默认值，建议抓包一次正常搜索确认。
2. `/store/search` 游客（仅 vid）能否直接返回结果，或必须带 accessToken — 待实测。
3. `/review/list` 各 `listType` 在游客态下的可见性（Book_FRIEND 显然需要登录；BOOK_TOP/BOOK_WONDERFUL 游客应可见）。
4. `libencrypt.so` 的 `GenSignature` 具体算法（排序规则、SHA256/SHA224 选择、盐值、编码）需反汇编/动态 hook 验证。
5. `/book/chapterdownload` 的 `pf/pfkey/zoneId` 生成逻辑与 Midas 支付/登录态关系。
6. 评分字段 `newRating` 的数值范围（0–100 还是 0–10）需一次真实响应校准。
