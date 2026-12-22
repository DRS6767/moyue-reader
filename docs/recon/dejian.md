# 得间免费小说（掌阅 iReader 白牌）逆向报告

> 样本：`%USERPROFILE%/Downloads/得间免费小说.apk.1`（117,523,395 字节，10 个 dex）
> 包名：`com.chaozh.iReader.dj`　版本名：7.10.0（versionCode 25300056）
> 逆向日期：2026-12-15　工具：jadx 1.5.6 + Node（fetch + node:crypto）实测
> 结论一句话：**搜索、详情、目录、评分字段、书评（详情内嵌）都可直接接入**；签名私钥已从 `libUiControl.so` 完整提取并实测通过。**正文是 AES-128-CTR 加密 EPUB，需 native 解密**。

---

## 1. 基础信息

| 项 | 值 |
|---|---|
| 包名 | `com.chaozh.iReader.dj` |
| APP_ID_FORMAL | `zy4248ba` |
| PLATFORM_ID / p4 | `501656` |
| 默认渠道 CUSTOMER_ID / p2 | `124298` |
| 版本号 p3 / p25 | `25300056`（7.10.0） |
| 主域名 | `https://dj.palmestore.com`（书城 `https://api-dj.palmestore.com`） |
| 图片域名 | `https://book.img.zhangyue01.com` / `http://img.zhangyue.com` |
| 结构 | 主 APK + assets 内 8 个动态插件（djsearch / djbookdetail / djbookstore / djcommon / djdialogue / djconfig / djad / dj_component_ui） |

---

## 2. 签名机制（核心）

### 2.1 算法

源码位置：`com/zhangyue/iReader/JNI/runtime/Security.java:14-19`、`account/j.java:101-104`、`tools/Util.java:1819-1845`、`JNI/util/JNISecurity.java`。

```text
map.put("timestamp", String.valueOf(System.currentTimeMillis()))   // 毫秒
signStr = 取 map 中 key、value 均非空的项 → 按 key 字典序排序 → "k1=v1&k2=v2&..."（原值，不做 URL 编码）
sign    = Base64( RSA-SHA1( signStr.getBytes(UTF-8) ) )             // SHA1WithRSA 私钥签名，标准 Base64
```

- 签名串原型：`Security.hash(Util.getSortedParamStr(map))` → `BASE64.encode(JNISecurity.hash2(2, Signature("SHA1WithRSA"), KeyFactory("RSA"), bytes))`。
- 请求 URL 中参数值要 `encodeURIComponent`（签名用编码前的原值）。
- `usr` 必须非空；实测任意 16 位 hex（如 `a1b2c3d4e5f60718`）即可，App 内为 `Account.getUserName()`。
- 签名只在客户端做，服务端只认 `sign`，不校验设备参数（搜索接口不带设备参数也能过）。

### 2.2 签名私钥（从 `libUiControl.so` 提取）

libUiControl.so 内含 4 个 PKCS8 DER、RSA-1024 私钥（外层 `30 82 ...`）。ARM64 版本（4,886,576 字节）中：

| key | 起始偏移 | blob 长度 | 用途 |
|---|---|---|---|
| key_0 | 3829548 | 635 | 签错（53001） |
| **key_1** | **3830183** | **633** | **有效签名私钥（实测通过）** |
| key_2 | 3830816 | 633 | 签错（53001） |
| key_3 | 3831449 | 634 | 签错（53001） |

- `armeabi-v7a` 版本同样有这 4 把钥匙（偏移约 2995940 / 2996575 / 2997208 / 2997841）。
- 已导出：`%USERPROFILE%/AppData/Local/Temp/dejian/key_0.der` ~ `key_3.der`，**有效的是 `key_1.der`**。
- 用法：`crypto.createPrivateKey({key: fs.readFileSync('key_1.der'), format:'der', type:'pkcs8'})`。

### 2.3 公共参数（`URL.appendURLParam` 追加）

- 搜索插件追问 `&pluginName=pluginweb_djsearch&pluginVersion=920.0`（`SearchServices.PLUGIN_NAME/PLUGIN_VERSION`）。
- 设备参数（实测一组可用值，**搜索接口可省**，详情/目录/正文带上更稳）：

```text
pc=10&p5=0&p7=abcdef0123456789&p9=1&p12=1&p16=Mi14&p21=wifi&p22=13
&p25=25300056&p26=33&p28=00000000-0000-0000-0000-000000000000
&p29=zy4248ba&p30=861234567890123&p31=31&p33=com.chaozh.iReader.dj
&p34=Xiaomi&firm=Xiaomi
```

### 2.4 错误码

| 响应 | 含义 |
|---|---|
| `{"code":0,"msg":"Success"}`（部分接口 msg 为 success） | 成功 |
| `{"code":10029,"msg":"参数错误"}` | 缺参数 / usr 为空 / 无签名 |
| `{"code":53001,"msg":"签名错误"}` | 私钥不对 |
| `{"title":"无效请求","value":"无效请求"}` | 正文 cmd 接口未签名直连时返回的占位内容 |

### 2.5 可直接复用的签名函数（Node ESM）

```js
import crypto from 'node:crypto';
import fs from 'node:fs';
const KEY = crypto.createPrivateKey({
  key: fs.readFileSync('%USERPROFILE%/AppData/Local/Temp/dejian/key_1.der'),
  format: 'der', type: 'pkcs8',
});
const sorted = m => Object.keys(m)
  .filter(k => k && m[k] !== undefined && m[k] !== null && String(m[k]).length > 0)
  .sort().map(k => k + '=' + m[k]).join('&');
export function signedQuery(map) {
  const m2 = { ...map, timestamp: String(Date.now()) };
  m2.sign = crypto.sign('sha1', Buffer.from(sorted(m2), 'utf8'), KEY).toString('base64');
  return Object.keys(m2).map(k => k + '=' + encodeURIComponent(String(m2[k]))).join('&');
}
// 示例
const usr = 'a1b2c3d4e5f60718';
const baseMap = { usr, p2: '124298', p3: '25300056', p4: '501656' };
```

---

## 3. 搜索接口（实测通过）

### 3.1 搜书

```text
GET https://dj.palmestore.com/zybk/api/search/freeapp/book
    ?<signed map>&type=book,listen&pageSize=20&p33=com.chaozh.iReader.dj&currentPage=1
     &pluginName=pluginweb_djsearch&pluginVersion=920.0
signed map = { usr, p2, p3, p4, word:"剑来", timestamp, sign }
```

- 源码：搜索插件 `SearchServices.java:170-191 getSearchUrlV17`。
- 实测：HTTP 200，长度 6723，`code:0`（保存 `search_剑来.json`）。

响应结构（`body.book.datas[]`，共 4 条）：

| 字段 | 示例值 | 说明 |
|---|---|---|
| `data_type` | 0 | 数据类型 |
| `fullUrl` | `https://dj.palmestore.com/zybook3/u/p/gotoRead.php?key=17B13256174&...&bookId=13256174&encStr=...` | 跳转链接 |
| `data_info.bookId` | 13256174 | 书籍 ID（后续详情/目录/正文用 bid） |
| `data_info.bookName` | 《剑来》 | 带书名号 |
| `data_info.bookAuthor` | 烽火戏诸侯 | 作者 |
| `data_info.bookRating` | 9.5 | 评分（十/十分制） |
| `data_info.completeState` | N / Y | N=连载 |
| `data_info.bookType` | 1 | 书籍类型（1=小说，字典未知） |
| `data_info.picUrl` | `https://book.img.zhangyue01.com/...` | 封面 |
| `data_info.tagList` | `["无敌流","连载中","1.5万人在读"]` | 标签 |
| `data_info.bookDescription` | 大千世界，无奇不有。… | 简介 |

- 无结果推荐：`/zybk/api/search/noResultData?pageSize=&currentPage=`。
- 搜索默认/热搜：`/zybook3/u/p/api.php?Act=searchIndexPage&needAgent=1`。

### 3.2 搜索联想

```text
GET https://dj.palmestore.com/zybk/api/search/freeapp/suggest?word=<urlencoded>
```

### 3.3 正文搜索

```text
GET https://dj.palmestore.com/zybk/api/search/freeapp/content?<signed {usr,keyWord,timestamp,sign}>
    &pageSize=15&p33=com.chaozh.iReader.dj&page=1&version=2
```

### 3.4 其它

| 接口 | 说明 |
|---|---|
| `/zybk/api/search/chettingbook?word=...&type=book,listen&pageSize=...&p33=...&currentPage=...` | 对话搜书（需签名） |
| `/zybook3/u/p/api.php?Act=getOneKeyDown&bid=<id>&pk=CLI_SEARCH` | 一键下载指令 |

---

## 4. 详情接口（实测通过）

```text
GET https://dj.palmestore.com/zybk/api/detail/index
    ?bid=13256174&source=detail&<signed {usr,p2,p3,p4,bid}>&<dev>
```

- 源码：主 `Entrance/e.java:353-368`、`read/ui/Fetcher/i.java:102-112`、详情插件 `b/b.java:456-482`。
- 实测：code 0，长度 13083，保存 `detail.json`。

响应 `body` 顶层：`bookInfo, chaperInfo, iconInfo, vipZoneInfo, commentList, commentSwitch, userGroup, sharePreferential, disclaimer, usrRecCard, buttonInfo, preview, navigation, authorList, vipBuyBookInfo, svip, redPacket, videoInfo`。

### 4.1 书籍字段（bookInfo）

常用字段：`bookId, bookName, author, desc, wordCount, wordNum, picUrl, headPic, completeState, feeUnit, isbn, bookType, categorys, subCategory, tagInfo, authorId, authorAvatar, publisher, lastChapterTime, chapterBegin, alias_name, voteNum, priceInfo, attribute`。

实测值：`bookName:"剑来"`、`author:"烽火戏诸侯"`、`feeUnit:20`、`completeState:"N"`、`voteNum:0`。

### 4.2 评分（bookInfo.attribute）

实测：

```json
{"weekDownPv":"","weekDownPvDesc":"在读","likeNum":"","likeNumDesc":"点赞",
 "star":9.5,"starStyle":10,"popularity":"372","popularityDesc":"人气","popularityNum":372,
 "readNum":"1.5","readNumDesc":"万人","scoreMark":"超过97%的同类书",
 "heat":372,"rankId":"130001","rankTag":"剑道榜top50","tagId":"56",
 "fansNum":"0","fansNumDesc":"粉丝"}
```

- `attribute.star`：评分（9.5）。`star` 为空时用 0；`starStyle`：样式/满分标记（10）。
- `bookInfo.voteNum`：评分人数（实测 0 → 平台级基础分）。
- `scoreMark`：同类书排名百分比文案。`rankId/rankTag`：榜单。
- 详情内嵌评论条目 `CardCircleBean.vote`（0~5）：单条书评打分。

### 4.3 书评（详情内嵌 commentList）

`commentSwitch`：1 表示展示评论；`commentList.circleInfo`（话题数/回复数等）+ `commentList.list`（实测 3 条）。

条目字段（`CardCircleBean.java`）：

```json
{"id":24714001,"liked":false,"name":"j224928813","likeNum":75,"replyNum":5,
 "isAdmin":false,"vote":5,"usr":"j224928813","nick":"御尘笑","isVip":false,
 "level":1,"title":[],"isV":false,"vType":"","source":"comment",
 "ts":"2025年5月29日","content":"…（含 <br>）","isQuality":true}
```

- `content` 含 HTML `<br>`，接入前做 HTML 净化/换行处理。
- `ts` 是本地化字符串（不是时间戳）。
- 完整书评列表：见第 7 节（H5，无独立 JSON）。

### 4.4 最新章节（chaperInfo）

```json
{"chapterName":"第52章 也曾少年思无邪","chapterNum":1279,"orgStatus":"连载中"}
```

---

## 5. 目录接口（实测通过）

### 5.1 分页目录

```text
GET https://dj.palmestore.com/zybk/api/detail/chapter
    ?bid=13256174&page=1&size=50&<signed {usr,p2,p3,p4}>&<dev>
```

- 源码：详情插件 `ui/fragment/BookChapterMenuFragment.java:573-576`。
- 实测：code 0，长度 17380，保存 `chapter.json`。

```json
{"code":0,"body":{
  "page":{"currentPage":1,"pageSize":50,"totalPage":26,"totalRecord":1279},
  "list":[{
    "id":1,"price":0,"chapterName":"第一章 惊蛰","wordCount":3038,
    "feeUnit":20,"tag":"","headPic":"","updateTime":"2026-11-14",
    "encStr":"8cf0TXDwP934LoUeZttPwK%2F1Pal…%3D","lock":false
  }]
}}
```

字段：`id` 章节序号、`chapterName` 章节名、`wordCount` 字数、`price` 价格、`feeUnit` 计费单位、`tag`、`updateTime`、`lock`（是否锁定）、`encStr`（正文取用密钥串，**已 URL 编码一次**）。

### 5.2 免费解锁状态

```text
GET https://dj.palmestore.com/zybk/api/detail/ChapterList?bid=13256174&style=free&pluginVersion=0&<signed baseMap>&<dev>
→ {"code":0,"body":{"unlockAll":true,"unlockArr":[]},"msg":"success"}
```

- 源码：`URL.java:532` + `BookBrowserFragment.java:1774/13806`。
- 作用：查哪些章节免费（`unlockArr`）；实测该书 `unlockAll:true`（整本免费）。

### 5.3 相关补充接口

| 接口 | 说明 |
|---|---|
| `/zybk/api/detail/book?bid=<bid>` | 相关推荐书 |
| `/zybk/api/detail/tagInfo?` | 标签 |
| `/zybk/api/book/info?` | 书籍信息 |
| `/zybook/u/p/api.php?Act=getChapterListVersion&dt=xml` | 目录版本 |
| `/zybook3/u/p/api.php?Act=clientAssetChapters` | 章节资产 |

---

## 6. 正文接口（实测到“加密 EPUB”为止）

### 6.1 取章节命令

```text
GET https://dj.palmestore.com/webintf/api/cmd
    ?dk=<encStr>&pk=client_clgChap_order&pca=bkChapters.list
     &source=catalog&source_detail=vip_detailpagecatalog_mobao
    &<signed {usr,p2,p3,p4,dk}>&<dev>
```

- `dk` 传目录条目里的 `encStr`（**原值或解码后都行**）。
- 源码：`BookChapterMenuFragment.java:544-552`、`bookshelf/manager/x.java:972-975`。
- 实测：code 0，长度 1561（保存 `cmd1.json`）：

```json
{"code":0,"msg":"","body":{"Action":"download","Data":{
  "Charging":{"FeeType":0,"Price":0,"MemberBookFlag":0,"UserMemberFlag":false,
    "OrderUrl":"https://dj.palmestore.com/zytc/public/index.php?ca=Order.Create&..."},
  "DownloadInfo":{"ChapterId":1,"FileId":"13256174","Type":"2","Version":"2",
    "FeeUnit":"20","FileName":"《剑来-2》.epub","OrderId":"S…",
    "DownloadUrl":"https://dj.palmestore.com/dj_download/out/book/single?downInfo=…&epubVer=2&pk=client_clgChap_order",
    "Ebk3DownloadUrl":"（同上）"},
  "bookCatalog":{"type":0,"bookId":13256174,"downloadType":1,"isEpubSerialize":1,"bookType":"1","relBookId":"13256173"}
}}}
```

- 不签名直连（`?dk=...&usr=...`）→ `{"title":"无效请求","value":"无效请求"}`；`Act=readButton` 缺参 → `参数错误!`。

### 6.2 下载文件

`GET DownloadUrl` → HTTP 200，`application/octet-stream`，实测 7,927 字节（保存 `ch1_download.bin`）。

其实体是 **加密 EPUB**（zip：`mimetype=application/epub+zip`），7 个条目：
`META-INF/zhangyue-expansion.xml`、`META-INF/container.xml`、`META-INF/encryption.xml`（明文）、`OEBPS/Text/1_7.xhtml`、`OEBPS/content.opf`、`OEBPS/toc.ncx`、`mimetype`。除 mimetype/encryption.xml 外均为密文。

`META-INF/encryption.xml` 要点：
- `EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-ctr"`（正文/opf/ncx 等全部 AES-128-CTR）
- KEY：`Algorithm="RSA" Version="3.0"`，`Proprietary=ZhangYue.Inc`，CipherValue 为空（密钥由客户端本地提供/派生）
- T_KEY：`Algorithm="DES" Version="3.0"`，`Proprietary=ZhangYue`，CipherValue2 为密文

**正文解密结论**：服务端只下发加密 EPUB，解密由客户端完成（native 库 `libUiControl.so` 及 App 内 EBK3 解析逻辑，如 `com.zhangyue.iReader.core.ebk3.*`、`JNI/parser/*`）。未提取解密密钥/算法，NovelApp 若要纯文本正文需二次逆向该解密环节；搜索/详情/目录只做元数据则不受影响。

### 6.3 其它正文相关 URL

- 旧下载：`BOOK_CHAP_DOWNLOAD_URL_TMP = https://dj.palmestore.com/r/download?type=2&pr=0&price=0&feeUnit=20&isCloud=1`
- `URL_READ_SECRET = /zybook3/u/p/api.php?Act=readButton`
- `URL_BOOK_ONLINE_UPDATE`（Act=checkBookUpdateOnline）、`URL_VOICE_READ_EBK3`（Act=getOnlineReader）
- `/zyapi/bookstore/book/ireaderAndTingBookUpdate`（章节更新）
- 阅读时间上报：`/dj_reading/out/readingTime/report`

---

## 7. 评分与书评

### 7.1 读

| 数据 | 来源 | 字段 |
|---|---|---|
| 书籍评分 | 搜索接口 `data_info.bookRating`；详情 `bookInfo.attribute.star` | 9.5（十分制） |
| 评分人数 | 详情 `bookInfo.voteNum` | 字符串/数字（实测 0） |
| 评分说明 | `attribute.scoreMark`（超过97%的同类书）、`starStyle`、`rankTag` | |
| 书评（3 条） | 详情 `body.commentList.list[]`（CardCircleBean） | id/usr/nick/vote/ts/content/likeNum/replyNum/isQuality… |
| 书评统计 | 详情 `body.commentList.circleInfo`（circleId/topicNum/replyNum/totalNum/fansNum/url） | |
| 评论开关 | `body.commentSwitch` | 1 展示 |
| 完整书评列表 | H5 页面（见下） | 不是 JSON |

**完整书评列表**：`URL_BOOK_BBS = https://dj.palmestore.com/zybook3/u/p/api.php?Act=bookCommentLists&bid=<bid>`，客户端用 `Entrance.d.c(...)` 打开 ActivityWeb（`BookBrowserFragment.java:3495` 追加 `&cid=<circleId>&pk=client_readMenu`；`ActivityCartoon.java:1117` 用 `pk=client_Cartoon`）。
实测该地址返回 29 字节 `{"title":"测试","value":"测试数据"}`（占位数据，非 JSON 书评；真正内容由 WebView 内脚本渲染）。**结论：独立书评 JSON 接口未找到，NovelApp 用详情内嵌 3 条或自建评论展示。**

其它评论/笔记接口（源码常量，未逐一实测）：

| 接口 | 说明 |
|---|---|
| `/zycl/api/topic/commentAdd` | 发表书评+评分（POST） |
| `/zycl/api/topic/commentPermission?bid=&usr=&timestamp=&sign=` | 评论权限（GET） |
| `/zycl/api/topic/like` | 书评点赞 |
| `/zycl/api/chapter/commentList?` / `commentIndex?` / `commentAdd?` / `likeIndex?` | 章评列表/数/发表/点赞 |
| `/webintf/api/bookListComments`、`/webintf/api/replySpecialList` | 书单评论 |
| `/zysns/app/app.php?ca=Topic.Detail&...` | 话题详情 |

### 7.2 写（源码参数，未实测提交）

`POST https://dj.palmestore.com/zycl/api/topic/commentAdd`

```text
参数（表单）：bid, usr, timestamp, sign, content, vote=<0~5 float>,
              tags, unMarkTags, id, taskId, pos, pk=17b<bid>
```

- 源码：详情插件 `d/e/d.java:797-855 requestCommentScore`（`post(false, c.d.c.e, sb)`，`c.d.c.e = /zycl/api/topic/commentAdd`）。
- 章评提交：`/zycl/api/chapter/commentAdd`，参数 bid, usr, timestamp, sign, content, vote, id, taskId, pos, pk=17b<bid>（`d/e/d.java:750-794`）。
- 权限检查：`GET /zycl/api/topic/commentPermission?bid=<bid>&usr=<usr>&timestamp=&sign=`（`b/b.java:500-514`）。
- 备注：提交接口未实际调用（避免往线上写数据）；字段以源码为准。

---

## 8. NovelApp 接入建议

| 能力 | 是否可直接接入 | 接口 |
|---|---|---|
| 搜索 | ✅ 实测通过 | `/zybk/api/search/freeapp/book`（签名 + usr/p2/p3/p4/word） |
| 搜索联想 | ✅ 无需签名 | `/zybk/api/search/freeapp/suggest?word=` |
| 书籍详情 | ✅ 实测通过 | `/zybk/api/detail/index`（签名 + bid） |
| 评分/人数 | ✅ 字段已确认 | `bookInfo.attribute.star`、`bookInfo.voteNum`、`scoreMark`、`bookRating` |
| 书评 | ⚠️ 仅内嵌 3 条 | 详情 `commentList.list`；完整列表是 H5 |
| 目录 | ✅ 实测通过 | `/zybk/api/detail/chapter?bid=&page=&size=` |
| 免费状态 | ✅ 实测通过 | `/zybk/api/detail/ChapterList?bid=&style=free&pluginVersion=0` |
| 正文 | ❌ 需解密 | `/webintf/api/cmd?dk=<encStr>&pk=client_clgChap_order&pca=bkChapters.list` → 下载加密 EPUB（AES-128-CTR，native 解密） |

接入要点：
1. **私钥**随包内置（`key_1.der`，只 633 字节）；签名纯 CPU 计算，无需 native/APK 运行。
2. **最小参数集**（搜索）：`usr, p2=124298, p3=25300056, p4=501656, word` + `timestamp/sign`；query 追加 `type=book,listen&pageSize=20&p33=com.chaozh.iReader.dj&currentPage=1&pluginName=pluginweb_djsearch&pluginVersion=920.0`。设备 dev 参数搜索可省。
3. **详情/目录**带 dev 参数组（见 §2.3）已验证可用。
4. `usr` 用固定 16 位 hex 即可（如 `a1b2c3d4e5f60718`），必须非空。
5. 正文若要接入：下一步逆向 `libUiControl.so` 的 EBK3/EPUB 解密流程（源码线索 `com/zhangyue/iReader/core/ebk3/EBK3Download.java`、`EBK3ChapDownloadKey.java`、`JNI/parser/EBK3ChapterItem.java`、`JNI/core.java`）。
6. 评分写操作需登录态 usr（真实账号），游客 usr 只能读。

---

## 9. 附件（临时工作目录，可后续清理）

`%USERPROFILE%/AppData/Local/Temp/dejian/`：

| 文件 | 说明 |
|---|---|
| `key_1.der` | 有效签名私钥（PKCS8 DER，RSA-1024） |
| `key_0.der` / `key_2.der` / `key_3.der` | 其余无效私钥 |
| `_dj.mjs` / `_dj2.mjs` / `_dj3.mjs` | 搜索/详情/目录/正文 实测脚本（含 `signedQuery`） |
| `search_剑来.json` | 搜索响应样本（4 条） |
| `detail.json` | 详情响应样本（13256174） |
| `chapter.json` | 目录响应样本（50 条/1279 章） |
| `ChapterList.json` | 免费解锁状态 |
| `cmd1.json` | 正文命令响应（Action=download） |
| `ch1_download.bin` | 加密 EPUB 样本（7927B） |
| `main_src/`、`plug_assets_pluginweb*/` | jadx 反编译源码 |

未完成项：
- 正文解密密钥/算法（需继续逆 `libUiControl.so` EBK3 解密）
- 完整书评独立 JSON 接口（H5 内部可能另有请求，未抓到）
- 评分 POST 提交（未实际写数据，仅源码参数）
