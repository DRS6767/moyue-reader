# 书旗小说 APK 接口逆向报告

- 样本：%USERPROFILE%/Downloads/书旗小说.apk.1（73,618,222 bytes）
- 包名：`com.shuqi.browser`，BuildConfig.VERSION_NAME=`1.2.5`，VERSION_CODE=`135`
- 解析：jadx 1.5.6（JDK17，`--no-res` 全量源码）+ dex 字符串扫描 + 在线签名实测（2026-12-15）

## 1. 域名与响应包壳

| 用途 | Base URL |
|---|---|
| aggregate 主网关（书籍/目录/正文/搜索/榜单） | `https://ocean.shuqireader.com` / `https://ocean.sqreader.com` |
| stars 社区/书评发布 | `https://stars.shuqireader.com` / `https://stars.sqreader.com` |
| H5 书城/搜索 | `http://bookstore.shuqiread.com/route.php?sq_pg_param=...`（defsch=搜索，bsdt 等） |
| Web 渲染/书评 H5 | `https://render-web.shuqireader.com/render/page/aliwx-pages/sq-personal-book-comment-list` |

原生请求走 OkHttp，POST `application/x-www-form-urlencoded`。响应包壳：
`{"status":200,"message":"success","data":{...}}`；旧接口用 `state` 代替 `status`（`{"state":200,"message":"...","data":{...}}`）。
成功判定为 200；错误如 10003（页面/数据未配置）、10001（缺失参数）、400、301（missing param）。

## 2. 签名与公共参数（重点）

### 2.1 老网关签名（ocean.* 默认，已实测通过）
源码：`com.shuqi.controller.network.utils.CommonSignUtils`
1. 业务参数 + 公共参数 加 `sqSv=1.0`、`key=sq_app_gateway`；
2. 按 key 字典序排序（TreeMap）；
3. 不参与签名：`sign,key,_public,_reqid,_beta,_,X-NEBULAXMLHTTPREQUEST,callbackUrl`；
4. 每项拼 `k=URLEncoder.encode(v,"UTF-8")&`，value 为空时拼 `k=&`；
5. 末尾追加 `skey=467694bd8912441cae8498b3c7e4282c`；
6. UTF-8 MD5，32 位小写 hex 即 `sign`。

~~~python
import hashlib, urllib.parse
NO_SIGN = {"sign","key","_public","_reqid","_beta","_","X-NEBULAXMLHTTPREQUEST","callbackUrl"}
def sign_old(params: dict) -> dict:
    p = dict(params); p["sqSv"]="1.0"; p["key"]="sq_app_gateway"
    s = ""
    for k in sorted(p):
        if k in NO_SIGN: continue
        v = p.get(k) or ""
        s += k + "=" + urllib.parse.quote_plus(str(v)) + "&"
    s += "skey=467694bd8912441cae8498b3c7e4282c"
    p["sign"] = hashlib.md5(s.encode("utf-8")).hexdigest()
    return p
~~~
（`URLEncoder.encode` 等价 `quote_plus`；实测只带业务参数 + sqSv/key/sign 即通过网关校验。）

### 2.2 新版网关签名（stars.*）
源码 `com.shuqi.common.o`，通过 `NetworkInitTask` 注册到 `stars`、`stars.test/pre.shuqireader.com`。
- 头：`x-sq-s-key: 23011413`、`x-sq-sv: 1.0`、`Authorization: Bearer <session>`、`x-sq-nonce`、`x-sq-timestamp`、`EagleEye-TraceID`、`x-sq-api-encrypt`、`x-sq-req-platform`、`x-sq-public`、`x-sq-res-encrypt`、`x-sq-cen`、`x-sq-req-encrypt-param`
- 签名原文：参数按 key 排序，key/value 各自 URL 编码（+→%20，*→%2A，~ 保留）拼 `k=v&...`，再拼 `x-sq-public + x-sq-cen + x-sq-res-encrypt + EagleEye-TraceID`；`x-sq-signature = SecurityGuard.signRequest(INPUT=signStr, appKey="23011413", requestType=1)`（libsgmain.so，脚本难复现）。

### 2.3 公共参数
源码 `com.shuqi.common.e.r()/g0()/O()/v()`、`com.shuqi.common.n`。`NetworkInitTask` 把 `e.O()` 注入每个 `RequestParams`。
- `_public` 为 URL 编码后的 query string，包含 `soft_id,user_id,userId,ver,subVer,appVer,theme,platform,placeid,fr,sdk,cpu,pkg_cpu,wh,msv,enc,vc,mod,manufacturer,brand,net_type,net_type_str,first_placeid,aak,utype,net,net_env,permissionType,personalized,contentRecom,scene_code,rom,session,utdid,sn,sqUniqDeviceId,oaid,first_oaid,first_sn,umidtoken,yunid,otdd` 等。
- 自动加 `isTeenMode=0/1`；URL 加 `_reqid=<10位随机>`；头 `EagleEye-TraceID`、`x-sq-public`、`x-sq-req-encrypt-param`、`x-sq-api-encrypt`（0 明文）、`x-sq-req-platform`。
- `placeid` 默认 1011（assets/config/config.ini）；`apv` 来自版本信息。

## 3. 搜索

### 3.1 搜索结果 native_v3
- POST `https://ocean.shuqireader.com/sqan/render/render/search/native_v3`（旧 `native_v2`）
- 来源 `y.d1()/y.c1()`；调用 `c50.m.H0(tabId,"综合")`、`com.shuqi.search2.result.b`
- 参数：`page=searchResultV3`（v2: searchResultV2；帖子 PostSearch；短剧 DramaSearch）、`page_name=综合|帖子|看剧`、`query=<关键字>`（必填）、`showTypes=post,drama,aiSearch|book|null`、`pagination={"page":1,"pageSize":20}`、`showPost=1/0`
- 实测响应（匿名 total=0；服务端要求设备/公共参数或会话）：
~~~json
{"data":{"props":{"pagination":{"total":0,"pageSize":20,"page":1},"utParams":{"goldRid":"","ridType":"a","rid":"","intention":"","sid":""},"userDemandSubTitle":"已经帮助608346位书友找到书"}},"message":"success","status":200}
~~~
- 缺 page 时：`{"message":"MissingServletRequestParameterException: Required String parameter 'page' is not present","status":400}`
- 响应：`data.moduleInfos[]`（`template,moduleId,moduleName,templateItems,titlebar,books,tags,dramaList`）、`data.props.pagination`、`data.props.utParams`；书籍卡片解析为 `SearchBookV2`（`getBook().getBookId()` 等）。

### 3.2 搜索联想（实测可用）
- POST `https://ocean.shuqireader.com/sqan/render/render/search/findSuggest`（`y.e1()`，`com.shuqi.search2.suggest.f`）
- 参数：`query`（必填）
- 实测 `query=诡` 返回：
~~~json
{"data":{"suggests":[{"showName":"诡秘之主","kind":"book"},{"showName":"诡异修仙世界","kind":"book"},{"showName":"诡异游戏开局觉醒bug级天赋","kind":"book"}]},"message":"success","status":200}
~~~
字段 `showName`、`kind`（book/author/tag/category）、`relatedBookName`、`relatedBid`（实测为空）。

### 3.3 搜索/发现配置
- POST `/sqan/render/render/search/page`，参数 `page=discoveryPage`（搜索热榜）、`page=search_rank` 等
- 实测 discoveryPage：`{"data":{"props":{"pagination":{"page":1,"pageSize":10000,"total":0},"maxModuleId":24}},"status":200}`
- 同族：`/sqan/render/render/search/change`、`changeInfos`。
- Web 兜底：`http://bookstore.shuqiread.com/route.php?sq_pg_param=defsch#!/keyword/<encoded>`。

## 4. 书籍详情

### 4.1 旧详情接口（BookBriefInfo）
- POST `https://ocean.shuqireader.com/api/bcspub/andapi/book/info`（`y.I1()`，调用 `w80.q`、`com.shuqi.comment.g0`）
- 参数：`book_id`、`timestamp`（毫秒）、`linkMiguServer=1`、`com.shuqi.common.e.v()` 公共参数整表、旧签名
- 实测缺公共参数时：`{"state":10001,"message":"缺失参数","data":{}}`
- data→`com.shuqi.reader.BookBriefInfo`：`bookId,bookName,authorId,authorName,authorIcon,desc,imgUrl,classId,className,topClass,state,shelfStatus,chapterNum,wordCount,realTimeWordCount,lastInsTime,payMode,price,finalPrice,extraDiscount,hide,coverIsOpen,readIsOpen,listIsOpen,buyIsOpen,isBuy,isMonthlyBook,isReward,isSupportMonthTicket,isSupportRecommendTicket,isSupportVipCoupon,monthTicketNum,monthTicketRank,recommendTicketNum,recommendTicketRank,rewardNum,rewardRank,numClick,weekClick,collectStatus,relationBookId,relationAudiobookId,relationTopclass,shareCoverUrl,shortContUrlPrefix,formats,disType,readFeatureOpt,serverTime`

### 4.2 新版批量基础信息（含评分/封面）
- POST `/sqapi/bff/api/v1/books/baseInfo`（e0.d 映射，网关前缀 /sqan，即 `/sqan/sqapi/bff/api/v1/books/baseInfo`；`qs.c`）
- 参数：`bookIds=<逗号分隔>`、`fastFishIds`（可空）、`showCornerTag=1`、`source=postSelectBook` + 公共参数/旧签名
- 响应 `data.books[]`（Books）：`bookId,sourceBookId,bookName,authorName,score,coverUrlList,bookStatus,bookFrom` 等。

## 5. 目录（章节列表）
- POST `https://ocean.shuqireader.com/api/bcspub/andapi/book/chapterlist/`（注意末尾 /；`y.n()`，`BookCatalogRequestHelper`）
- 参数：`book_id`、`timestamp`、`reqEncryptType=-1`、`resEncryptType=-1`、`placeid`（1011）、`apv`、可选 `getNum`（>0 拉取指定数量；单章元数据 getNum=1）、`chapterId`、`anyUpTime`、`chapterNum`、`extInfo`（增量更新，reqFrom=1 时从本地缓存带入） + `e.O()` 公共参数 + 旧签名
- 实测缺公共参数：`{"state":301,"message":"missing param","data":{...}}`
- state=200 时 data 字段（`ShuqiCatalogParser`）：
`bookName,authorName,imgUrl,intro,state,hide,coverIsOpen,readIsOpen,wordCount,realTimeWordCount,updateType,anyUpTime,lastInsTime,chapterDelTime,payMode,isBuy,isFreeLimit,isSupportRecommendTicket,isSupportMonthTicket,contentUrl,freeContUrlPrefix,chargeContUrlPrefix,shortContUrlPrefix,chapterList[]`
- `payMode`：0 免费 / 1 整本计费 / 3 千字计费；`chapterList[]` 对应 `BookCataLogBean`（`cid,oid,name,payMode,payState,status` 等）；离线正文地址 = freeContUrlPrefix + contUrlSuffix。

## 6. 正文（阅读）
### 6.1 正文接口
- POST `https://ocean.shuqireader.com/sqan/sqapi/bff/api/v1/reader/chapterinfo`（`y.m1()`，`BookCatalogManager.getSingleChapterDataSync`）
- 参数：`book_id`、`offset=0`、`chapterId`（非空且非 null/-1）+ 公共参数 + 旧签名
- 响应 data→`SingleChapterData`：`bookStatus`（1 在架/2 隐藏可读/3 隐藏不可读/4 下架）、`freeContUrlPrefix,chargeContUrlPrefix,shortContUrlPrefix,isFreeLimit`、`chapter`（`SingleChapterInfo`：`chapterId,name,ordid,content,authorWords,contUrlSuffix,shortContUrlSuffix,payMode,payStatus,chapterPrice,oriPrice,status,isBuy,isFreeRead,vipPriorityRead,chapterLockDesc`）
- 正文解密（`ChapterContentJsonParser.decryptChapterContent`）：先 ROT13（`com.aliwx.android.utils.y.a`），再 Base64 解码（`g50.b.a(str,0)`），UTF-8 输出。`ChapterContentJsonParser` 中 `ChapterContent` 字段同样处理。
~~~python
import base64, codecs
def decrypt_chapter_content(s: str) -> str:
    return base64.b64decode(codecs.decode(s, "rot_13")).decode("utf-8")
~~~
### 6.2 其它路径
- `/sqan/sqapi/bff/api/v1/reader/titlepage`（y.v()）：书名页配置/模板（CDN render-resource.11222.cn/recover/titlepage/2/）
- `/api/bcspub/andapi/book/infoshort`（y.g2()）
- `/api/bcspub/andapi/book/freedownurl`、`/api/bcspub/andapi/chapter/downurl`：离线下载（登录后）

## 7. 评分与书评
### 7.1 评分
1. `/sqapi/bff/api/v1/books/baseInfo` 返回 `Books.score`
2. 书评资源 `SQRBookCommentInfo`：`bookScore,scoreUserNum,score,isCanScore,isHasScore,categoryTabs[]`
3. 榜单分 `/sqan/sqapi/bff/api/v2/golden/rank/score`（y.x()，ul.c）

### 7.2 书评资源（头部+评分+作者说）
源码 `com.shuqi.comment.q0` → `Action<SQRBookCommentInfo>("BookCommentInfo")` + `Request`（配置驱动，非硬编码 URL）。
参数：`{"book_id":id,"bookIds":[id],"bookName":...,"authorId":...,"authorName":...,"source":"bookComment"}`
响应 `SQRBookCommentInfo`：`bookId,bookName,authorId,authorName,score,bookScore,scoreUserNum,isCanScore,isHasScore,commentList(AuthorCommentInfo),categoryTabs,dramaInfo,commentToastText,mustHasContent,hasCommentTask,isAuthor,topClass,formats`

### 7.3 书评/章评列表
- 书评列表：`/interact/comment/book/list`（BookCommentDetailActivity.w4 → CommentContainer.setRequestParam）
- 章评列表：`/interact/comment/chapter/list`
- 同族：`/interact/comment/book/replies`、`/book/reply`、`/interact/comment/chapter/pub`、`/chapter/replies`、`/chapter/reply`、`/chapter/like`、`/chapter/unlike`、`/interact/comment/author/chapter/reply`、`/sqan/feedback/book/info/report`
- 评论参数由 `CommentContainer.O0` / Query 组装（authorId,bookId,bookName,chapterId,paragraphId,page,pageSize,sortType 等）；`CommentPageInfo` 含 bookId,bookName,authorId,author,from,score。

### 7.4 发布书评/回复（stars 新签名）
- 发布书评：POST `https://stars.shuqireader.com/sqan/interact/comment/book/pub`（y.t()，f0.e()）；参数 `userId,authorId,authorName,book_id,bookName,content,score(整数),platform`；encodeParams(true)+responseEncryption(true)
- 回复：POST `https://stars.shuqireader.com/sqan/interact/comment/book/reply`（y.B()）、`/sqan/interact/comment/chapter/reply`（y.J()）；参数 userId,authorName,book_id,bookName,mid,rootMid,rootUid,content...
- 旧回复（aggregate 旧签名）：POST `/api/jcomment/novel/i.php?do=rp_reply`，参数 do=rp_reply,appid=10000,sq_uid,app_time,rootMid,rootUid,text,source,repliedMid,repliedUid,authorId,platform；取评论 `?do=sp_get`。
- stars 为 SecurityGuard 签名（2.2），纯脚本发布需登录态+签名，阅读类接入可先不接。

### 7.5 书评点赞/点踩
- POST `https://ocean.shuqireader.com/api/bcspub/andapi/ugc/bookpraise`（y.h2()，WriterBookActionRequester）
- 参数：`book_id,user_id,timestamp,praise=1/2,disPraise=1/2` + e.v()（去掉 user_id）+ 旧签名；参数经 HM9/M9 加密（reqEncryptParam 等），只读接入不必接。

## 8. 其它只读接口
| 路径 | 来源 | 说明 |
|---|---|---|
| /sqan/render/render/page/bookstore | y.D() | 书城首页模板（page=页面 key） |
| /sqan/render/render/page/category | y.o() | 分类页模板 |
| /sqan/sqapi/bff/api/v2/bookrank/details | y.z() | 榜单详情 |
| /sqan/sqapi/bff/api/v2/categoryAndTag/detail | y.G() | 分类/标签详情 |
| /sqan/sqapi/bff/api/v2/categoryAndTag/operationTagDetail | y.I0() | 运营标签 |
| /sqan/sqapi//bff/api/v2/recommend/seedbook | y.H() | 推荐种子书 |
| /sqan/sqapi//bff/api/v1/story/detail | y.n1() | 短篇故事 |
| /api/bcspub/andapi/book/checkup | y.M() | 书籍检查 |
| /api/bcspub/andapi/recom/dpsbookv2/ | y.L0() | 书籍推荐 |
| /sqan/favour/rank/list | y.c0() | 收藏榜 |
| /api/andapi/api/vote/voteinfo | y.W0() | 月票/推荐票信息 |
| /api/jbookmark/andapi/collect | y.P() | 书架收藏（需登录） |

## 9. 接入建议
1. 搜索：用 `findSuggest` 做补全（实测可用）；完整 `native_v3` 需完整公共参数/设备信息（匿名 total=0）；兜底 H5 defsch。
2. 详情：`/api/bcspub/andapi/book/info`（旧签名 + e.O() 公共参数）得 BookBriefInfo；评分/封面用 `/sqapi/bff/api/v1/books/baseInfo?bookIds=` 补。
3. 目录：`/api/bcspub/andapi/book/chapterlist/`（book_id,timestamp,reqEncryptType=-1,resEncryptType=-1,placeid,apv + 公共参数 + 旧签名），取 `data.chapterList`。
4. 正文：`/sqan/sqapi/bff/api/v1/reader/chapterinfo`（book_id,offset=0,chapterId + 公共参数 + 旧签名），取 `data.chapter.content`；密文 ROT13→Base64→UTF-8。
5. 签名只需 2.1 的约 10 行 Python；固定串 `sqSv=1.0`、`key=sq_app_gateway`、`skey=467694bd8912441cae8498b3c7e4282c`。所有业务+公共参数一起排序签名，`_public` 不参与签名但需提交。
6. 公共参数至少补：`soft_id/ver/subVer/appVer/platform/placeid/utdid/sn/manufacturer/brand/net_type/rom/session/personalized/contentRecom` 等；实测缺时详情 10001、目录 301。

## 10. 关键源码索引
| 类 | 作用 |
|---|---|
| com.shuqi.common.y | 接口路径常量（d1 native_v3, e1 findSuggest, I1 book/info, n chapterlist, m1 reader/chapterinfo, h2 bookpraise, t/B/J stars 评论发布/回复, x rank/score） |
| com.shuqi.controller.network.utils.CommonSignUtils | 旧网关 MD5 签名（skey 固定串） |
| com.shuqi.common.o | stars 新网关 SecurityGuard 签名 |
| com.shuqi.common.e / n | 公共参数 _public、请求头、拦截器注册 |
| BookCatalogRequestHelper + ShuqiCatalogParser | 目录请求/解析 |
| BookCatalogManager.getSingleChapterDataSync | 正文 chapterinfo 请求 |
| ChapterContentJsonParser | 正文解密（ROT13 + Base64） |
| c50.m / search2.result.b / SearchResultContainer2 | 搜索页请求参数 |
| search2.suggest.f | 搜索联想 |
| w80.q / qs.c / BookBriefInfo | 详情与批量 baseInfo |
| com.shuqi.comment.q0 / f0 / BookCommentDetailActivity | 书评资源/发布/列表 |
| WriterBookActionRequester | bookpraise、infoshort |
