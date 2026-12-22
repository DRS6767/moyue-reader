# QQ阅读 APK 逆向侦察报告（t4）

> 样本：`%USERPROFILE%/Downloads/QQ阅读.apk.1`（153,319,252 字节，15 个 classes*.dex）
> 逆向日期：2026-12-15
> 工具：blutter（Dart 3.4.4 / snapshot 8c2c49f721dcffe684c7a25a49f32e2a，android arm64 product compressed-pointers）反汇编 `lib/arm64-v8a/libapp.so`；工具链产物在 `E:/work/qqread_blutter2/`（asm/ 181 包、pp.txt、objs.txt、blutter_frida.js）
> 结论一句话：**域名、网关拼接规则、搜索/详情/评分/书评接口路径、请求参数与响应字段名已从 Dart 反汇编确认；公共请求头与签名由 native 的 MethodChannel `getHttpHeaders` 生成，Dart 侧没有签名算法，静态尚未拿到签名实现与示例；文本正文/目录接口未在 Dart 层出现，疑似 native 阅读 SDK 负责。**

---

## 0. 对 NovelApp 接入的可用性判断

| 能力 | 路径是否确认 | 参数是否确认 | 签名/请求头 | 当前可接入度 |
|---|---|---|---|---|
| 搜索（书籍） | 是 | 基本确认（key/searchType/searchFrom/pagestamp） | 依赖 native getHttpHeaders | 路径可用，需拿到公共头才能直连；客户端内复用则走 App 网络栈 |
| 详情 | 是 | bid/sex=1/qmk(+userId 存疑) | 同上 | 同上 |
| 评分读取/提交 | 是 | bid / bid+score | 同上 | 同上 |
| 书评列表/回复/详情 | 是 | bid + 固定 tab/book/ctype/pagestamp 等 | 同上 | 同上 |
| 目录/正文 | **否**（文本正文/目录未在 ServerUrl） | — | — | 需要 native hook/抓包补证 |

> 直连风险提示：无签名头请求大概率被网关拒绝（同类书源 App 均如此），但本轮未实测（未拿到样例请求头）。

---

## 1. 样本结构与反编译产物

- APK 为 Flutter + 原生混合应用，含 15 个 `classes*.dex`、`lib/arm64-v8a/libapp.so`（约 56MB，Dart AOT）、`libflutter.so`，以及加固相关 `assets/libjiagu.so`。
- 工作目录：
  - `E:/work/qqread_recon/`：`lib/arm64-v8a/libapp.so`、`libflutter.so`、`AndroidManifest.xml`（binary XML）、`assets/`（含 `pageconfig.txt`、`plugin.db` 等）、`dex/classes*.dex`、`libapp_ascii_strings.txt`（187,487 条 ASCII 字符串）、`sig/`（native 签名相关 so）。
  - `E:/work/qqread_blutter2/asm/`：blutter 生成的 181 个包反汇编；关键包 `qr_network`、`qr_config`、`qr_business_search`、`qr_business_bookdetail`、`qr_business_reader_page`、`qr_business_community`、`qr_business_reader_chapter`。
- 说明：本机未找到`jadx`可执行，DEX 未反编译；以下结论均来自 Dart 反汇编（`E:/work/qqread_blutter2/asm/**`）。blutter 日志中的 `processCallLeafRuntime Analysis error` 不影响已产出的反汇编结果。

---

## 2. 域名与环境映射

### 2.1 发布环境主机（`qr_config/src/flavor_config.dart`，release 分支约行 469-620）

以下常量由 `"https://" + host + "/"` 构造：

| FlavorConfig 常量 | 主机 | 构造后的基础 URL |
|---|---|---|
| HOST_COMMON_TGW / DOMAINNAME_COMMON | `commontgw.reader.qq.com` | `https://commontgw.reader.qq.com/` |
| HOST_IOS_TGW / DOMAINNAME_IOS_TGW | `iostgw.reader.qq.com` | `https://iostgw.reader.qq.com/` |
| HOST_ANDROID_TGW / DOMAINNAME_ANDROID_TGW | `androidtgw.reader.qq.com` | `https://androidtgw.reader.qq.com/` |
| HOST_H5_PAGE | `yuedu.reader.qq.com` | `https://yuedu.reader.qq.com/` |
| HOST_NEWFEED_IPV6 | `select.reader.qq.com` | `https://select.reader.qq.com/` |
| HOST_INNER_H5 | `ih5.reader.qq.com` | `https://ih5.reader.qq.com/` |
| HOST_NEWZXSEARCH | `newzxsearch.reader.qq.com` | `https://newzxsearch.reader.qq.com/` |
| HOST_NEWZXAUTOCMP | `newzxautocmp.reader.qq.com` | `https://newzxautocmp.reader.qq.com/` |
| HOST_BOOKDETAIL / DOMAINNAME_HOST_BOOKDETAIL | `detailadr.reader.qq.com` | `https://detailadr.reader.qq.com/` |
| DOMAINNAME_HOST_COMIC | `cartoon.reader.qq.com` | `https://cartoon.reader.qq.com/` |
| DOMAINNAME_HOST_BOOKSHELF | `bookshelf.reader.qq.com` | `https://bookshelf.reader.qq.com/` |
| DOMAINNAME_HOST_BOOKCOMMON | `bookcommon.reader.qq.com` | `https://bookcommon.reader.qq.com/` |

- 另有封面域名 `bookcover.reader.qq.com`（来自 libapp 字符串）。
- 测试环境前缀：`pt` / `sim`（如 `ptcommontgw`、`ptdetailadr`），只用于非 release。
- `HOST_NEWZXSEARCH` / `HOST_NEWZXAUTOCMP` 为搜索联想/热词域；主搜索走 `androidtgw`。

### 2.2 协议前缀拼接（`qr_network/src/server_url.dart`）

- `ANDROID_TGW_PROTOCOL_URL()`：加载静态字段 `0x1378`（`FlavorConfig.DOMAINNAME_ANDROID_TGW`），拼 `"v" + URL_VERSION + "/"`。
  → `https://androidtgw.reader.qq.com/v{URL_VERSION}/`
- `IOS_TGW_PROTOCOL_URL()`：字段 `0x1374`（`FlavorConfig.DOMAINNAME_IOS_TGW`）+ `"v" + URL_VERSION + "/"`。
- `COMMON_PROTOCOL_URL()`：`ServerUrl.DOMAINNAME_COMMON` + `"v" + URL_VERSION + "/"`（与 `qr_reader_end_page_request.dart:50,2876` 的 `InitLateStaticField(0x1a9c)` 对应）。
  → 按发布域名推断 `https://commontgw.reader.qq.com/v{URL_VERSION}/`。
- `URL_VERSION`：静态字段 `0x1a94` 的 late 初始值未在反汇编中解出，报告中统一记作 `{URL_VERSION}`。
- `DOMAINNAME_COMMON`：字段 `0x1a90`（`https://commontgw.reader.qq.com/`）；部分接口直接用 `DOMAINNAME_COMMON + 路径`，**不带 `v{N}` 前缀**（见下）。

---

## 3. 搜索接口（qr_network / qr_business_search）

### 3.1 统一搜索（主接口）

- 定义：`ServerUrl::search`，`E:/work/qqread_blutter2/asm/qr_network/src/server_url.dart:15102`（地址 `0x1206d48`）。
- 基础 URL：`SEARCH = ANDROID_TGW_PROTOCOL_URL + "search"`
  → `https://androidtgw.reader.qq.com/v{URL_VERSION}/search`
- 拼接参数（4 个入参依次对应 key、searchType、searchFrom、pagestamp）：

```
GET {SEARCH}?key={key}&needDirect=0&searchType={searchType}&searchFrom={searchFrom}&needRelate=1&action=search&pagestamp={pagestamp}
```

- 调用方：`qr_business_search/src/search_result/reslut_page/book/qr_search_result_book_view_model.dart:745` 调 `asyncGetSearchTxt`（书籍结果页），`asyncGetSearch` 为统一搜索入口。
- `qr_business_search/src/request/qr_search_request.dart` 方法表（行号为方法起始）：
  - `asyncGetRecommend`、`asyncGetBottomWords`、`asyncGetSearchRecommendChange`
  - `asyncGetSearchTxt` (342)
  - `asyncGetSearchComic` (545)
  - `asyncGetSearchPlaylet` (747)
  - `asyncGetSearchAudio` (966)
  - `asyncGetSearchKolRecBook` (1169)
  - `asyncGetSearchFullText` (1351)
  - `asyncGetSearchUser` (1555)
  - `asyncGetSearchCommunity` (1665)
  - `asyncGetSearch` (1752)
  - `asyncGetAiDetailPage` (1844)
  - `asyncGetAiDetailBooks` (2299)

### 3.2 其他搜索路径（URL 常量）

分别由 `DOMAINNAME_COMMON`（`https://commontgw.reader.qq.com/`）或 `ANDROID_TGW_PROTOCOL_URL` 拼接；下表未特别注明即前缀为 `DOMAINNAME_COMMON`：

| 常量/方法 | 路径 | 备注 |
|---|---|---|
| SEARCH_TXT | `common/result/search_txt` | `searchTxtBookUrl = SEARCH_TXT + "?" + 参数` |
| SEARCH_AUDIO | `common/result/search_audio` | |
| SEARCH_COMIC | `common/result/search_comic` | |
| SEARCH_PLAYLET | `common/result/search_playlet` | |
| SEARCH_RECOMMEND | `common/search/hot` | 热搜 |
| SEARCH_RECOMMEND_CHANGE | `common/search/change` | 换一批 |
| SEARCH_CUMMUNITY | `search/getComment` | 社区/书评搜索（拼写原样） |
| SEARCH_KOL_BOOK_REC | `search/recBooks` | |
| SEARCH_AI | `ai/search` | |
| `search/getHotComment` | | 热评 |
| `search/topic` | `?key=` | 话题搜索 |
| `search/book` | `?key=&start=&n=10&bType=` | 分页 n=10 |
| `community/search/queryUser` | | 用户搜索 |
| `fullSearch/searchAllBooks` | `?...`（searchFullTextUrl） | 全文搜书 |
| `fullSearch/searchOneBookV2` | `?...`（searchOneBookFullTextUrl） | 单书全文 |
| `fullSearch/searchAllBookTitle` | `?key=`（getBookSearch） | 书名搜索 |
| `common/result/search_role` | `?key=&start=&n=&needDirect=1&searchFrom=`（roleDirectPage） | 角色搜索 |
| `fullSearch/searchAllBookTitle` | 见 getBookSearch | |

> 注：搜索类 URL 的具体 HTTP 方法（GET/POST）、完整 query 组装和额外 header 在 Dart 侧被 `ZebraBuilder`/dio 封装，反汇编未逐条展开；主搜索 `search` 的 URL 模板已完整提取。

### 3.3 搜索响应字段（JSON keys）

- 搜索页模型 `qr_business_search/src/qr_search_page_model.dart` 中出现的 key：
  `aiRefresh`, `bottomWord`, `bottomWords`, `code`, `curIndex`, `data`, `isForceWriteFile`, `loopTime`, `origin`, `params`, `search`, `searchBottomWord`, `searchFrom`, `searchHistoryModel`, `searchType`, `search_bookshelf`, `stat_params`, `truncateDouble`
- 卡片基类 `qrs_base_card_model.dart`：
  `cardtype`, `exact`, `id`, `index`, `isneed_highlight`, `qurl`, `relatedid`, `remotelog_7_0_2`, `stat_params`
- 单书卡片 `qrs_single_book_card_model.dart`：
  `allwords`, `author`, `authorId`, `bid`, `bookScore`, `bookTagList`, `book_score`, `bottomLine`, `categoryName`, `cornermark`, `cover`, `discount`, `excludeSub`, `favor_num`, `favoritecount`, `info`, `intro`, `isLimitFree`, `isNeedHighLight`, `isShowSellWords`, `isfree`, `isvip`, `leftBottomLabel`, `ordercount`, `outer`, `price`, `qurl`, `read_num`, `readpercent`, `recommend`, `relateUrls`, `rent`, `score`, `searchKey`, `sellWords`, `title`, `top_list`, `totalWords`, `unit`, `updatetime`

---

## 4. 详情接口（qr_business_bookdetail / server_url）

### 4.1 主详情

- `ServerUrl::bookDetailUrl`：`server_url.dart:12990-13030`
  - 基础域：`LoadStaticField(0x1390) = FlavorConfig.DOMAINNAME_HOST_BOOKDETAIL` = `https://detailadr.reader.qq.com/`
  - 模板：`book/queryDetailPage?bid={bid}&sex=1&qmk={qmk}`
  - 完整：`https://detailadr.reader.qq.com/book/queryDetailPage?bid={bid}&sex=1&qmk={qmk}`
- 调用：`qr_business_bookdetail/src/request/qr_bd_request.dart:10-163` `asyncGetBookDetail` 调用 `bookDetailUrl(bid, qmk)`，随后又拼字面量 `"?userId=" + userId`。**由于模板已含 `?`，成品 URL 可能是 `...&qmk=...?userId=...` 的异常形式或代码中另有拼接约定，需要真机抓包复核**（见未解事项）。
- 相关方法（`qr_bd_request.dart`）：`asyncGetBookDetail`、`asyncGetBookFriendRead`、`asyncGetOutsideBookDetail`、`asyncSubscribeOutsideBook`、`getUserFansCount`、`queryRoleRecBooks`。

### 4.2 其他详情/扩展接口

| 方法/常量 | 拼接规则 |
|---|---|
| `outsideBookDetailUrl` | `COMMON_PROTOCOL_URL + siteOutBookDetail?bid=&type=&origin=` |
| `book/queryRoleRecBooks` | `?bid=&roleId=` |
| `getBookLevel` | `DOMAINNAME_COMMON + book/bookCheckLevel?bid=&type=` |
| 详情域名 | `detailadr.reader.qq.com` |
| 卡通/漫画详情 | `cartoon.reader.qq.com/`、`/comic/detail`（libapp 字符串） |

### 4.3 详情响应字段

- 详情信息卡 `qr_business_bookdetail/src/card/info/qr_bd_info_card_model.dart` key：
  `author`, `authorId`, `authorInfos`, `authorName`, `coverUrl`, `categoryname`, `catid`, `desc`, `intro`, `detailmsg`, `discount`, `feeType`, `free`, `isVip`, `payed`, `score`, `scoreInfo`, `scoretext`, `totalwords`, `title`, `publishPrice`, `publisher`, `publishtime`, `isbn`, `finished`, `bookCornerMark`, `copyrightinfo`, `downloadinfo`, `vipTxt`, `equityTxt`, `bookprice` 等。
- 其他业务字符串：`adBookSeeXChapter`、`adFreeCount`、`aliasKey`、`aliasRecText`、`authoSign`、`authoricon`、`book` 等（推断同属详情 model，未逐一对应）。

---

## 5. 评分接口

| 用途 | URL（完整） | 方法 |
|---|---|---|
| 读评分 | `ANDROID_TGW_PROTOCOL_URL + nativepage/score/get?bid={bid}` | `ServerUrl::getBookScore` |
| 提交评分 | `ANDROID_TGW_PROTOCOL_URL + nativepage/score/update?bid={bid}&score={score}` | `ServerUrl::sendBookScore` |

- 即：`https://androidtgw.reader.qq.com/v{URL_VERSION}/nativepage/score/get?bid={bid}`、`https://androidtgw.reader.qq.com/v{URL_VERSION}/nativepage/score/update?bid={bid}&score={score}`
- 调用点：`qr_business_reader_chapter/src/request/qr_reader_chapter_end_request.dart` 引用 `ServerUrl::sendBookScore` 等；评分模型在详情/章末页面。
- 响应字段：详情及书评条目中 `score`、`scoreInfo`、`scoretext`（评分文本），libapp 字符串有 `maxBookScoreUrl`、`BookCommentSendScoreSuccess`。

---

## 6. 书评/评论接口（qr_business_reader_page / qr_business_bookdetail / qr_business_community）

### 6.1 书评列表（主）

- 位置：`qr_business_reader_page/src/end_page/request/qr_reader_end_page_request.dart:2876-2960`（地址 `0x1d1e7d4`）。
- URL：

```
GET {COMMON_PROTOCOL_URL}comment/bookcomments?tab=1&book=1&ctype=0&pagestamp=0&bid={bid}
```

- 展开：`https://commontgw.reader.qq.com/v{URL_VERSION}/comment/bookcomments?tab=1&book=1&ctype=0&pagestamp=0&bid={bid}`
- 固定参数：`tab=1`、`book=1`、`ctype=0`、`pagestamp=0`（分页参数 pagestamp 初始 0）；`bid` 拼接。
- 相关字符串：`comment/bookcomments`、`[BookEndPage] sign status request url:` 等日志表明该请求位于章末/书末页面流程（QQ阅读书评入口在书末页）。

### 6.2 书评详情/回复/发布

| 用途 | 方法 | URL 拼接 |
|---|---|---|
| 评论详情 | `ServerUrl::ugcDetailUrl` | `DOMAINNAME_COMMON + community/ugc/detail?ugcId=&ugcType=&needBook=` |
| 回复列表 | `ServerUrl::bookCommentReplyUrl` | `DOMAINNAME_COMMON + community/bookcomment/replistByIndex?ctype=&index=&next=&from=&bid=&commentid=&gid=` |
| 发书评 | `ServerUrl::bookCommentCreate` | `DOMAINNAME_COMMON + community/bookcomment/create` |
| 章节楼中楼回复 | `communityCreateBookCommentMsgReplyUrl` | `ANDROID_TGW_PROTOCOL_URL + nativepage/comment/addreply?` |
| 章末评论/章评 | `CHAPTER_END_CHAPTER` | `v{URL_VERSION}/chapterParaComment/queryChapter?authortalk=&sort=&cursor=&next=&chapterUuid=&chapterid=&bid=&ctype=&index=` |
| 章末想法 | `CHAPTER_END_IDEA` | `v{URL_VERSION}/paraComment/getChapterOver/note?uuid=&bid=&cid=` |
| 章评回复详情 | `chapterCommentReplyUrl` | `v{URL_VERSION}/chapterParaComment/queryChapterReplyDetail?ctype=0&cursor=&sort=&next=20&chapterUuid=&chapterid=&bid=&rid=&loadmore=` |
| 角色/社区回复提交 | `qr_community_detail_request.dart` | 方法 `requestDetailData`(10)、`requestReplyData`(181)、`deletePost`(515)、`submitReply`(817)、`deleteReply`(1287)、`topReply`(1611)，参数含 `ugcId`/`ugcType`/`commentId`/`topicId`/`replyId`/`replyType`/`replyUid`/`content`/`imgurls`/`desyncNotebook` |

### 6.3 书评条目响应字段

- 列表模型 `qr_business_bookdetail/src/card/comment/book_comment_list_model.dart` 与条目 `qr_bd_comment_item_model.dart` 中出现的 key：
  `admin`, `agree`, `agreeCount`, `agreestatus`, `authorComment`, `authortag`, `better`, `bid`, `bookCommentTop`, `bookName`, `bookRatio`, `centerAuthorId`, `chapterid`, `childNum`, `commentId`/`commentid`, `commentType`, `content`, `createtime`, `ctype`, `disagree`, `distribute`, `fansLevelNo`/`fanslevel`, `focusNum`, `hidden`, `imgurls`, `isManito`, `isThumbUp`, `isauthor`, `istopuser`, `lastreplytime`, `nickname`, `note`, `platform`, `replyCount`/`replycount`, `score`, `scoreInfo`, `source`, `status`, `time`, `title`, `top`, `topicId`, `uid`, `user`, `userlevel`, `uuid`, `vipStatus`, `visitNum`, `voteid` 等。

---

## 7. 目录/正文/漫画（未完全解出）

- `ServerUrl` 中没有文本章节正文/目录的 URL 常量；`qr_business_reader_chapter` 包只包含章末评论/想法/打分/推荐票/月票等请求（`qr_reader_chapter_end_request.dart` 引用 `sendBookScore`、`chapterEndChapter`、`chapterEndIdea`、`delParaCommentUrl`、`bookCommentDeleteReplyUrl`）。
- 推测：QQ阅读的章节正文、目录由 native 阅读引擎/SDK 获取与解密（`assets/libjiagu.so` 加固，加上 native `QRReaderChapterChannel.getEpubChapterContent` 通道名出现在 libapp 字符串），Dart 层只消费结果。**未拿到正文接口与加密方式。**
- 已确认的漫画目录/阅读接口（`server_url.dart`）：
  - `getComicContentsData` / `comicCatalogue`：`v7_6_6/nativepage/cartoon/dir?comicId=&lastUpdateTime=&lastCount=&wd=`
  - `getComicReadProgress`：`v808/book/getBook?...`（从 service.dart 调用 `comicReadProgressService(bookId, chapterId)`，并带 `resType=3` 等参数）
  - `AUDIO_PURCHASE_CATALOGUE_URL`：`v7_6_6/audio/index`
- 其他 libapp 路径字符串（可能为 Flutter 路由，不是 API 路径）：`/bookComment/detail`（@0x12ad88）、`/search`（@0x12cbcd）、`/bookDetail`（@0x38b178）、`/bookDetailCatalog`（@0x21647c）、`/search/postwithbookname`（@0x17558b）、`/book_comment_edit`（@0x10b789）、`/chapter/comment`（@0x2deda7）、`/comic/detail`（@0x20ff9f）、`/comic/contents`（@0x11e705）、`/bookcity/comic`（@0xfbd2c）、`/reader/full_text_search`（@0x35472e）、`/book/read/exitTtsGuide`（@0xf8575）等。

---

## 8. 请求头、登录态与签名机制

### 8.1 Dart 侧：头由 native 注入

- `E:/work/qqread_blutter2/asm/qr_network/src/net/qr_dio.dart:3393`：`QRDio extends DioMixin`
  - 构造使用 `BaseOptions() + IOHttpClientAdapter()`；
  - 拦截器：`logInterceptors`、`ResponseInterceptors`；
  - `headers` 初始为空 Map，随后在构造中（行 3559 附近）调用：
    `Flutter MethodChannel.invokeMethod('getHttpHeaders')`，返回 JSON 字符串，`jsonDecode` 后合并进 headers。
- `qr_network/src/api.dart` `HttpManager.initConfig` 调 MethodChannel：
  - `'getBuildConfig'`（行 124 附近）
  - `'isDebugMode'`（行 190 附近）
- `urlInterceptors.dart` 也调用 `'isDebugMode'`。
- 结论：**公共请求头（含 QUA/用户 cookie/设备 GUID/签名头等）以及请求签名完全由 Android native 侧生成，Dart 层没有任何独立签名算法代码。** 具体头名称与值未获取。
- 已知与 native 通信的通道名（libapp 字符串）：`com.qqreader.flutter/excute_qurl_channel`、`com.qqreader.flutter/readerNote`、`com.qqreader.flutter/readerpage_bottom_ad`；`getHttpHeaders` 为 method 名，其 channel 名未定位。

### 8.2 native 侧线索（未完成反编译）

- 已抽出签名相关 so 到 `E:/work/qqread_recon/sig/`：
  - `libMMANDKSignature.so`（9680 B，ELF aarch64，stripped）
  - `libnativekey.so`（4800 B，ELF aarch64，stripped）
  - `libd-lib.so`（9904 B）
  - `libfg.so`（9992 B，NDK r21e 编译）
- `strings -a libMMANDKSignature.so` 未输出可读字符串（stripped/混淆）；未做反汇编。
- DEX 已解到 `E:/work/qqread_recon/dex/classes*.dex`（15 个）；`classes11.dex` 含字符串 `getHttpHeaders`（offset 3071729），快速检查未在该 dex 找到同名方法定义，判断是字面量/引用。未做 Java 层静态反编译。
- 另有 `assets/libjiagu.so` 加固。

---

## 9. 登录需求推断（无真机抓包，属推测，按接口标注）

| 接口 | 是否需要登录 | 依据/说明 |
|---|---|---|
| `search` / 搜索结果 / 热搜 / 联想 | 推断不需要 | 搜索页在未登录状态可浏览；但依赖 native 下发的设备/QUA 头 |
| `book/queryDetailPage` | 推断不需要 | 传 userId（可为空），匿名可看详情 |
| `getBookScore`（读评分） | 推断不需要 | 公开评分展示 |
| `sendBookScore`（提交评分） | **需要** | 写操作，绑定 QQ 阅读账号，依赖登录 cookie |
| `comment/bookcomments`（书评列表） | 推断不需要 | 公开书评展示 |
| `ugcDetailUrl` / `bookCommentReplyUrl`（详情/回复列表） | 推断不需要 | 公开读接口（若评论含权限字段可能部分隐藏） |
| `bookCommentCreate` / `nativepage/comment/addreply` / 章评回复 / `community/bookcomment/create` | **需要** | 发评/回复/点赞均为账号写操作 |
| 章末评论 `chapterParaComment/queryChapter` | 推断不需要 | 公开章节评论列表 |
| 漫画目录 `v7_6_6/nativepage/cartoon/dir` | 推断不需要 | 公开目录 |

- 总体：**读接口（搜索/详情/评分/书评列表）可匿名尝试；写接口必须登录态（cookie）**。由于所有请求头由 native 注入，匿名直连也需要伪造/补齐 native 头才可能通过网关，需真机抓包验证。

---

## 10. 未解事项（下游需补证）

1. **`URL_VERSION` 具体数值**：静态字段 `0x1a94` late 初始化未解出（占位 `{URL_VERSION}`）；影响所有 `v{N}` 前缀接口（search、score、comment/bookcomments、章评）。
2. **签名/公共请求头**：`getHttpHeaders` 的 channel 名、返回头清单与示例、签名算法（native so/DEX）均未拿到；直连前必须解决（Frida hook `getHttpHeaders` 或抓包）。
3. **`qmk` 含义与取值**：`book/queryDetailPage` 的必带参数；推测为设备/来源标记或加密 key，来源未定位。
4. **`userId` 拼接异常**：`asyncGetBookDetail` 在已带 `?` 的 URL 后再次拼 `"?userId="`，成品 URL 的实际形式需抓包确认。
5. **文本目录/正文接口与加密**：Dart 层无对应 URL，疑似 native 阅读 SDK；正文是否加密、EPUB 解密方式未分析。
6. **接口 HTTP 方法与完整 query 组装**：`ZebraBuilder`/`dio` 封装未逐条展开；搜索请求是 GET 还是 POST 需实抓确认。
7. **实际连通性**：未用有效头测试任何端点，无法给出 HTTP 状态码或响应样例。
8. **APK 包名/版本号**：AndroidManifest 为 binary XML，未解析出 `package`/`versionName`/`versionCode`；样本文件修改时间 2026-12-04。
9. **书评列表完整分页参数**：`comment/bookcomments` 当前模板固定 `tab=1&book=1&ctype=0&pagestamp=0&bid=`，是否还有隐藏分页/排序参数需运行确认。

---

## 11. 关键文件路径索引（供复核）

- `E:/work/qqread_blutter2/asm/qr_config/src/flavor_config.dart`：release 域名映射（约 469-620 行）
- `E:/work/qqread_blutter2/asm/qr_network/src/server_url.dart`：所有 URL 方法（15102 `search`；12990-13030 `bookDetailUrl`；各类 `SEARCH_*`、`getBookScore`、`sendBookScore`、`comment/bookcomments` 不在本文件而在 reader_end_page）
- `E:/work/qqread_blutter2/asm/qr_business_search/src/request/qr_search_request.dart`：搜索请求方法表
- `E:/work/qqread_blutter2/asm/qr_business_bookdetail/src/request/qr_bd_request.dart:10-163`：详情请求
- `E:/work/qqread_blutter2/asm/qr_business_bookdetail/src/card/comment/book_comment_list_model.dart`、`qr_bd_comment_item_model.dart`：书评条目字段
- `E:/work/qqread_blutter2/asm/qr_business_reader_page/src/end_page/request/qr_reader_end_page_request.dart:2876-2960`：书评列表 URL
- `E:/work/qqread_blutter2/asm/qr_business_reader_chapter/src/request/qr_reader_chapter_end_request.dart`：章末评分/评论请求
- `E:/work/qqread_blutter2/asm/qr_business_community/src/detail/manager/qr_community_detail_request.dart`：评论回复/删除/置顶
- `E:/work/qqread_blutter2/asm/qr_network/src/net/qr_dio.dart:3393,3559`：Dio 与 getHttpHeaders 注入
- `E:/work/qqread_blutter2/asm/qr_network/src/api.dart`：getBuildConfig / isDebugMode
- `E:/work/qqread_recon/libapp_ascii_strings.txt`：libapp 明文字符串
- `E:/work/qqread_recon/sig/`：签名 native 库；`E:/work/qqread_recon/dex/`：15 个 dex

---

## 12. 给 NovelApp 的接入建议

- **可先按“接口契约”接入，但底层请求需经代理/桥接**：由于签名与公共头在 native，纯 HTTP 直连前需要先通过 Frida/抓包拿到 `getHttpHeaders` 的真实样例（或找到 channel 名 hook 后 dump），再复刻请求。
- **优先落地读接口**：搜索 `/v{N}/search`、详情 `book/queryDetailPage`、评分 `nativepage/score/get`、书评 `comment/bookcomments`；这四个覆盖任务要求的搜索/详情/评分/书评。
- **评分提交与发评**必须带登录态，适合后续账号体系接入，一期可只展示不提交。
- **正文/目录**另行抓包定位（可能与阅读引擎协议 `/book/getBook` 相关，且可能加密）。
- 所有 `{URL_VERSION}` 建议做成配置项，抓包确认后一次填入。
