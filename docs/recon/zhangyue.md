# 掌阅 APK 接口逆向报告（zhangyue / 掌阅）

> 任务 t3（source-recon-20261215 / zhangyue）。样本：%USERPROFILE%/Downloads/掌阅.apk.1（73,231,819 bytes）。只做静态逆向与接口整理，未改 lib。

## 1. 样本与域名

- 包名：com.chaozh.iReaderFree；versionName 8.8.2，versionCode 80820；minSdk 21，targetSdk 30；Application com.zhangyue.iReader.app.IreaderApplication；7 个 dex。
- 主域（com/zhangyue/iReader/app/URL.java）：
  - URL_BASE_PHP = https://ah2.zhangyue.com（API 主域）；URL_BASE_R = https://ah2.zhangyue.com
  - URL_CHAP_BASE = https://cpt.zhangyue.com（章节目录域）
  - URL_MSG_BASE = https://msg.zhangyue.com；URL_BASE_PUSH = https://push.zhangyue.com
  - URL_UC_BASE = URL_UC_HTTPS_BASE = https://uc.ireader.com
  - URL_BASE_PHP_WEB_ROOT = https://webboot.zhangyue.com；URL_SYS_BASE = https://sys.zhangyue.com
  - URL_BASE_CLOUD = https://icloud.zhangyue.com；URL_BASE_DESK = https://desk.zhangyue.com；URL_LOG_BASE = https://log.ireader.com；AIGC = https://aigc-api.zhangyue.com
- 关键插件（assets 内置 APK，已解包到 E:/work/re_zhangyue/plugins/ 并反编译）：
  - pluginweb_search.apk（pluginVersion=192）→ jadx_search/sources，搜索功能
  - pluginwebdiff_bookdetail.apk（pluginVersion=256）→ jadx_detail/sources，详情/书评/评分提交
  - pluginweb_bookbrowser.apk（目录/阅读 UI，未完整反编译）；pluginwebdiff_common/bookstore 等其它内置插件

## 2. 通用网络封装与签名

主 APK：com/zhangyue/iReader/plugin/PluginRely.java（约 5k 行）
- getUrlString(boolean, String, IPluginHttpListener, IPluginHttpCacheListener, Object...) 约 :1982
- getUrlString(int, String, ...) 约 :4792（日志 REQUEST_URL）
- postUrlString(boolean, String, listener, cache, String body, Object...) 约 :2966
- addSignParam(Map) 约 :782；addUserSignParam(Map) 约 :847
- appendURLParam(str) → URL.appendURLParam(str)；encryptCbc 约 :1130

### 2.1 账号/设备附加参数（URL.appendURLParam）
- 只对 isIreaderHost 域名生效，其它域名原样返回。
- 若 URL 已含 &p2= 或 &p3=：缺少 usr 时用 k0.j(str) 重排补参，否则原样；否则追加 & 或 ? 后接 Account.getInstance().j() + & + Device.h()。
- Account.j() 拼：
  - 已登录（Account.v()：zysid 与私钥/令牌均非空）：zysid=<b>&usr=<userName>&rgt=<rgt>&p1=<p1>
  - 未登录但 zyeid 非空：zyeid=<zyeid>&usr=<userName>&rgt=<rgt>&p1=<p1>
  - 否则：usr=<userName>&rgt=<rgt>&p1=<p1>
- Device.h() = DeviceInfor.getURL(ctx) 设备参数：pc=10&p2=<walle渠道>&p3=<APP_UPDATE_VERSION>&p4=<Device.c(501603)>&p5=<LCD>&p7=<deviceId>&p9=<f53873t>&p16=urlEncode(model)&p21=<网络/APN类型>&p22=urlEncode(Android版本)&p25=<versionCode>&p28=<F>&p29=<zye5b814>&p31=<androidId>&p33=com.chaozh.iReaderFree&p34=<Build.BRAND> + walle 渠道 map。
- URL.appendUrlSign(str)：登录时追加 zysid=<Account.q()>&zysign=urlEncode(Account.R(str))；未登录追加空 zysid=&zysign=。
- URL.getSignAllParamsUrl(str,map)：拼 map 与 appendURLParam → Uri.parse 收集非空 query 到 map → com.zhangyue.iReader.account.d.a(map) → appendURLParam(str + Util.getUrledParamStr(map))。

### 2.2 签名（重要）
- com/zhangyue/iReader/account/d.java:
  - a(Map)：map.put(timestamp, String.valueOf(System.currentTimeMillis()))；map.put(sign, Security.hash(Util.getSortedParamStr(map)))
  - b(Map)：同上；若有登录令牌 Account.getInstance().q() 非空，则用 Account.R(sorted)，否则 Security.hash(sorted)
- Util.getSortedParamStr(Map)（tools/Util.java:1947）：按 key 排序，跳过空 key/空 value，以 k=v 用 & 拼接。
- Security.hash(String)（JNI/runtime/Security.java）：BASE64.encode(JNISecurity.hash(Signature.getInstance(SHA1WithRSA), KeyFactory.getInstance(RSA), str.getBytes(utf-8)))；加载 libUiControl.so。
- 逆向 libUiControl.so（arm64-v8a）字符串确认：java/security/spec/PKCS8EncodedKeySpec、java/security/KeyFactory、java/security/Signature、generatePrivate、initSign 等符号；即 native 侧用 PKCS8 私钥初始化 RSA SHA1WithRSA 做私钥签名（非简单 MD5/HMAC），输出再 BASE64。
- 结论：sign = RSA-SHA1(privateKey, 排序后的参数串（不含 sign）+ &timestamp=... ) 的 Base64；未登录用内置签名 key（Security.hash），登录后改用账号令牌相关私钥（Account.R）。无内置私钥/令牌无法本地重算任意请求 sign；NovelApp 接入要么复用 App 内置 key（需进一步导出/调用 libUiControl.so 的 native 逻辑），要么接无签名公开接口或复用官方客户端抓到的参数。报告不提供绕过；接入前先用官方 App 抓包验证哪些接口允许无 sign。

### 2.3 统一响应与插件包装
- 详情/搜索统一返回 {code,msg,body}；code==0 成功；详情插件 code 404 取 body.url，50007/其它走 NetworkException。
- 详情插件 NetworkProvider（bookDetail/model/network/b.java）给 URL 追加 pluginVersion=256（缺少时），并对 /webintf/api/brief 追加 key，非空 pk/pos/a0 时补对应参数。
- 搜索插件 NetworkProvider 追加 pluginName=pluginweb_search&pluginVersion=192。
## 3. 搜索接口

代码：jadx_search/sources/com/zhangyue/iReader/common/webservices/query/NewSearchServices.java、SearchServices.java、ServerUriConfig.java。

### 3.1 综合搜索（主搜索）
- GET https://ah2.zhangyue.com/zybook3/u/p/api.php
- Query：
  - Act=searchMultipleV4（旧版 searchMultipleV3）
  - keyword=<Uri.encode(keyword)>
  - type=<type>（book / listen / album / 其它；旧版 type 可加 ,tag）
  - pageSize=<pageSize>、currentPage=<page>
  - optMgz=1&version=2&src=<src>&collectevaluate=1&hl=1&ret_hit=1
  - 若 type 不含 listen 则 listen_mix=1（book 且 !isAll 时 0）
  - 额外 extra 参数
  - pluginName=pluginweb_search&pluginVersion=192
  - 再经 URL.appendURLParam 追加账号/设备参数
- 调用点：NewSearcherQuery.java:540；SearcherQuery.java:539。

### 3.2 内容搜索（type 含 content）
- GET /zybc/search/content?usr=<userName>&keyWord=<keyword>&sign=<sign>&timestamp=<ms>&pageSize=15&page=1&version=2&pluginName=pluginweb_search&pluginVersion=192
- 签名：map={usr,keyWord} → search.util.t.a(map)（:945：versionCode>720 走 PluginRely.addSignParam(map)，否则反射 AccountHandler.addSignParam）→ s.a(map,"") 按 map 顺序 k=URLEncoder.encode(v) 用 & 拼接（跳过空 key/value）。
- 注意：搜索内容接口末尾没有 hl/ret_hit；参数由 SearchServices 拼接。

### 3.3 书单搜索
- GET /zybk/api/search/booklist?&keyword=<Uri.encode>&timestamp=<ms>&sign=<sign>&size=<pageSize>&page=<page>&detail_book=1&hl=1&ret_hit=1&pluginName=pluginweb_search&pluginVersion=192
- map2={usr,keyWord,timestamp} → t.a(map2) 补 sign → s.a(map2,"")（sign 值是整个 map 的 URL-encoded 串，含 usr/keyWord/timestamp/sign）。注意 base 自带 ? 再拼 &keyword=。

### 3.4 联想 / 推荐 / 相似 / 反馈
- 搜索联想：GET /zybook3/u/p/api.php?Act=getSuggestionWithType&word=<Uri.encode>&vid=820003&fid=41&newStyle=2&hl=1 + pluginName/pluginVersion
- 搜索默认推荐：/zybc/search/new/recommend（旧 /zybc/search/recommend）
- 热搜/热书：/zybk/api/recommend/fav
- 相似书：/zybk/api/recommend/book?bookId=<id>&sign=<sign>&timestamp=<ms>&type=<ting或空>&usr=<user>（map={usr,bookId}+t.a + m.a 序列化）
- 一键下载命令：/zybook3/u/p/api.php?Act=getOneKeyDown&bid=<id>&pk=CLI_SEARCH
- 搜索反馈/添加书源：/zybc/search/feedback（NewSearchServices.getAddBookSourceUrl 约 :194）
- 搜索插件跳详情探测：/zybk/api/detail/index?bid=<id>&pluginVersion=124&style=1

### 3.5 搜索结果字段（上架书映射）
- 解析入口 NewSearchServices.getSearchResult（约 :418）：
  - body.ab_show_style
  - type=all：body.all{datas[],page,filter}
  - type=bookList：body 直接是 ResultBookListData
  - 其它：body.book || body.listen || body.album，每个为 {datas/items?,page,count...}
- 单条上架书 json2OnShelfBook（约 :1342），优先取内层 data_info（缺省用外层），字段：
  - bookId, bookName, bookAuthor, picUrl, bookDescription, completeState / fileName, word_count, isVip(1=vip), isFree(1=免费), bookRating(double → score 评分), displayBookName, publish_tag, listenBookId, is_ai, book_sub_type, bookType(2=漫画), publisher, publish_date, weekBookUv, click_rate, popularity
  - 数组：show_cat_1[], leading_charactor[], authorInfoList[], leafCategoryName[]（→ categories）, tag[], recommend[]（无结果推荐）
  - 高亮：highlight{bookAuthor,bookName,displayBookName,bookDescription,leading_charactor,leafCategoryName,translator_name,publish_v1}
  - 外层/其它：data_source, full_url, ab_show_style, icon, icon_url, all_cate_id, chapterCount, listenerCount, isbn 等
- 接入 NovelApp 搜索建议：bookId、bookName、bookAuthor、picUrl、bookDescription、completeState、word_count、bookRating / score、popularity、leafCategoryName、tag。

## 4. 详情接口

代码：jadx_detail/sources/com/zhangyue/iReader/bookDetail/。

### 4.1 路由与 URL 常量（bookDetail/model/network/c.java）
- 新主详情：GET /bookstore/newDetail/index?（c.G）
- 新版补充：GET /bookstore/newDetail/indexv2?（c.H）
- 旧/隐藏详情：GET /zybk/api/detail/index?（c.y）
- 其它：
  - /webintf/api/brief（c.a）；/webintf/api/like（c.b，点赞/评分相关）；/webintf/api/bookList（c.c）
  - /webintf/api/comment（c.d）；/webintf/api/favBooks（c.e）；/webintf/api/cmd（c.f）；/webintf/api/button（c.g）
  - /webintf/api/commentPermission（c.i，?bid=<bid>）；/webintf/api/commentAdd（c.j，POST）
  - /webintf/api/chapter（c.m）；/webintf/api/cartAdd；/webintf/api/remindAdd
  - /zybook3/app/app.php?ca=Yousheng_Index.CommentSubmit（c.k，听书评论提交）
  - /zysns/app/app.php?ca=Topic.SaveSelfPublish（c.l，自出版评论）；Topic.Save（c.q）；Topic.Edit（c.r）
  - /zybk/api/detail/book?（c.z）；/zybk/api/detail/chapter?（c.A）；/zybk/api/detail/activity?（c.B）
  - /zybk/api/message/index?act=setFocusState/getFocusState（c.D/E）
  - /zyapi/live/room/modifyPreview?（c.F）；/bookstore/newDetail/is_show_pop（c.J）
  - /bookstore/read/comment_switch?（主 APK 另有此常量）
- 插件 fetcher（bookDetail/fetcher/b.java）：
  - getBookDetail → c.y + bid=<bid>&bid3=<bid3>&rpId=<rpId>&style=3
  - getBookDetailMain → c.G，含 bid=<bid>&bid3=<bid3>&rpId=<rpId>&style=3&pluginVersion=256
  - getBookDataRequestUrl：当 h.c 为真时追加签名 map={usr:PluginRely.getUserName(), bid:this.d.f} → x.addSignParam(map) 后追加 &sign=<...>&timestamp=<...>
  - 关注/取消关注：/zyuc/api/user/follow?，map={usr, action, username} + PluginRely.addSignParam(map)
  - 评论权限：/webintf/api/commentPermission?bid=<bid>

### 4.2 详情响应结构
BookDetailBean.java：外层 {code,msg,body}；body 含：bookInfo, chaperInfo（章节目录信息，源码拼写如此）, commentSwitch（1 才展示评论）, commentList, iconInfo, vipZoneInfo, freeList, svipZoneInfo, vipBuyBookInfo, sharePreferential, redPacket, invite, usrRecCard, karryInfo, gift, video, focus, businessInfo, activities, disclaimer。

body.bookInfo 字段（parseBookInfo 约 :518-718）：
- bookId, bookName, magazineId, feeUnit, lastChapterTime, publisher, completeState, circleId, picUrl, headPic, chapterUrl, secondChapter, responsibleEditor, wordCount, isbn, bookType, book_cate, icon, forbid_tts(0=支持), limitInfo[], voteNum, priceInfo{priceType,delPrice,activePrice,tag,discount}, author, desc, reDesc, fromSource
- authorList[{id,circleid,name,type,url}], tagInfo[{name,url}], putAwayDate
- listenBookInfo{id,content,listener,url}, cartoonBookInfo, breakPayInfo
- recommend{desc,recommendCliUrl,type,url,imgUrl,writerDesc,writerHead}
- 评分：attribute.star（double 评分）、attribute.starStyle；评分人数 voteNum；另有 attribute{weekDownPv,weekDownPvDesc,likeNum,likeNumDesc,fansNum,fansNumDesc,popularity,popularityDesc}
- achievement{title,id}

### 4.3 书评（详情内嵌 + 独立评论）
- body.commentList（parse :831-892）：
  - {circleInfo{topicNum,replyNum,totalNum,totalNumInt,fansNum,circleId,url}, interest_circle_info{circle_id,circle_url,circle_name,circle_icon,fans_nums,topic_id,topic_url,topic_context,ext.imgList[]}, list:[CardCircleBean]}
  - CardCircleBean（bookDetail/model/bean/holderbean/CardCircleBean.java :109-132）：id, name, likeNum, replyNum, vote(float 评分/点赞), usr, nick, level, vType, source, ts, content, avatar, avatarFrame, spaceUrl, url, sUrl, userVipStatus
  - 这是详情页内嵌书评圈列表，非分页评论接口；分页/更多评论走独立接口：/webintf/api/comment（c.d）、/webintf/api/bookListComments（URL_COMMENT_LIST）、/webintf/api/replySpecialList（URL_COMMENT_DETAIL）、/zybook3/u/p/api.php?Act=bookCommentLists&bid=<bid>（URL_BOOK_BBS）。
- 发布/评分提交（详情插件 ui/presenter/b.java）：
  - POST https://ah2.zhangyue.com/webintf/api/commentAdd
  - form body：bid=<bid>&content=<content>&vote=<float 评分>&[tags=<tags>&unMarkTags=<...>]&[id=<commentId>]&pos=<dl1700|dl1800|dl2000>&pk=17b<bid>
  - vote 为浮点评分（界面 5 星）；pos 由 fromType 映射：0→dl1700，1→dl1800，2→dl2000；pk=17b+bid。
  - 听书/自出版评论分别走 Yousheng_Index.CommentSubmit、Topic.SaveSelfPublish。
- 点赞/有用：/webintf/api/like（c.b）。
## 5. 书源 / 章节 / 正文

主 APK 常量与调用：
- 目录（URL_CHAP_LIST_NEW，URL.java:365）：
  GET https://cpt.zhangyue.com/zybook/u/p/api.php?Act=getChapterListVersion&dt=xml&bid=<bookId>&sid=<起始序号，首包1>&vs=<本地目录版本，初0>
  若 mNewChapCount>0 再追加 &timestamp=<ms>；整体 URL.appendURLParam(str)（自动追加账号/设备参数及签名）。
  调用点：vc/f.java:333、vc/j.java:479、oc/b.java:223。
  XML 结构（vc/f.java SAX 解析）：
  - 根级 vs 目录版本 int；totalRecord 总章数；pvs 内容版本；bs 其它版本字段
  - 每条 cp：cn 章节名、id 章节 ID（写入时 setIndex(Integer.parseInt-1)）、cs 删除标记（1=删除）、cv 编辑版本（解析置 0）、wc 字数
  - 解析为 EBK3ChapterItem；用于书源目录拉取。
- 目录/章节资产：
  - GET /zybc/book/asset?：map {timestamp:<ms>, bid:<bookId>, usr:<userName>} → com.zhangyue.iReader.account.d.a(map) 生成 sign → appendURLParam(URL_CHAP_ASSET + Util.getUrledParamStr(map))（BookBrowserPresenter.java:3005-3030；ReadModule/ShortStory/l0.java:606；Tts/utils/n.java:425）。
  - GET /zybc/book/hotmap?：map {bid:<bookId>} → d.a(map) 加 timestamp/sign → appendURLParam；响应 {code:"0", body:[int ...]}（coolcontent/c.java:60-95）。
  - GET /bookstore/chapter/content?bid=<bid>&cid=<cid>&usr=<user> → PluginRely.addSignParam(map) 加 timestamp/sign，再 appendURLParam；响应 TouFangDetailBean {code,msg,body:{book_name,complete_state,chapter_name,author,chapter_url}}（mi/y.java:228-250，投放/试读章节详情，非完整正文）。
  - 阅读正文主路径：GET /webintf/api/cmd?dk=<encStr>&usr=<user>（URL_READ_BOOK，URL.java:603；pf/u.java:989、BookShelfFragment.java:3755），其中 dk=<readSecretKey.encStr> 来自详情/资产接口返回的加密串；pk=client_clgChap_order&pca=bkChapters.list 等变体用于 AI 大纲（AIBookOutLineFragment.java:117）。正文实际内容是否加密/如何解密尚未完整验证。
  - 其它章节/阅读常量：URL_CHAPTER_MAP=/zybc/book/hotmap?、URL_CHAPTER_UPDATE=/zyapi/bookstore/book/ireaderAndTingBookUpdate、URL_BOOK_PURCHASE=/zybc/bookshelf/buy、URL_CHAPTER_ASSET_INFO=Act=clientAssetChapters、URL_RELATION=Act=getRelationBookId。
- 书籍信息/书源辅助接口（主 APK URL.java 常量）：
  - /zybk/api/book/info?（:660）
  - /zybook3/u/p/book.php?key=17B（:515）；/zybook3/u/p/book.php?pk=CLIENT_BOOK_DETAIL&key=17B（:510）
  - /zyapi/bookstore/getBookDetail?、/zybk/api/detail/info?、/zybk/api/book/detail?、/zybk/api/book/init?、/zybk/api/book/similar?、/zybk/api/book/encstr?、/zybk/api/book/attribute?、/zybk/api/book/freetime、/zybk/api/book/guide?、/webintf/api/getInnerBookList、/zybk/api/book/read、/bookstore/newDetail/index?、/bookstore/newDetail/indexv2?、/bookstore/read/comment_switch?、/bookstore/chapter/content?（dex 字符串）
  - 搜索热词/关键词：/zybk/api/search/words（URL_GET_SEARCH_KEYS，URL.java:661；ui/presenter/r.java:414）经 PluginRely.appendURLParam
  - 书单：https://uc.ireader.com/cmnt/booklist/client/client_booklist_info_v2 等 /cmnt/booklist/client/*；账号 https://uc.ireader.com/user/*（slogin、scomm/user_info 等）；云 https://icloud.zhangyue.com/cloud/*。

## 6. 接入 NovelApp 的可行路径与限制

1. 搜索：首选 Act=searchMultipleV4（公开搜索，账号/设备参数由 appendURLParam 带齐，插件只需 pluginName/pluginVersion）；返回字段已覆盖书名/作者/封面/简介/评分/分类/标签/字数/连载状态。签名接口（content/booklist/相似书）需对 map+t.a 生成 sign，非登录态用内置 RSA key，登录态用账号令牌私钥。
2. 详情/评分：/bookstore/newDetail/index? 或 /zybk/api/detail/index? 返回 bookInfo.attribute.star（评分）、voteNum（评分人数）、desc、authorList 等；详情插件需要 pluginVersion=256。
3. 书评：详情内嵌 commentList.list[]（CardCircleBean：nick/content/vote/ts/likeNum/replyNum），分页评论走 /webintf/api/comment 或 Act=bookCommentLists&bid=；提交评分/评论走 POST /webintf/api/commentAdd（vote + bid + content + pos + pk=17b<bid>）。
4. 书源/章节：目录走 cpt.zhangyue.com/zybook/u/p/api.php?Act=getChapterListVersion&dt=xml&bid=...&sid=1&vs=0（XML cp/cn/id...）；章节正文/资产依赖 /zybc/book/asset?、/webintf/api/cmd?dk=；正文加密/解密链路未完全静态确认。
5. 关键风险：sign 是 RSA-SHA1 私钥签名（native libUiControl.so，PKCS8 生成私钥 + initSign），不是普通 MD5；NovelApp 若不携带官方签名/账号令牌，可能被服务端拒绝（需实际联网验证）。内置私钥/签名生成逻辑位于 native 库，接入前需进一步导出或改用官方客户端抓包复用参数。

## 7. 证据文件
- 解包/反编译目录：E:/work/re_zhangyue/apk（解包 APK）、E:/work/re_zhangyue/jadx_out/sources（主 APK，25177 java）、E:/work/re_zhangyue/jadx_search/sources（搜索插件）、E:/work/re_zhangyue/jadx_detail/sources（详情插件）
- 关键源码：com/zhangyue/iReader/app/URL.java、com/zhangyue/iReader/plugin/PluginRely.java、com/zhangyue/iReader/account/d.java、com/zhangyue/iReader/tools/Util.java、JNI/runtime/Security.java、JNI/util/JNISecurity.java、mi/y.java、vc/f.java、vc/j.java、oc/b.java、com/zhangyue/iReader/coolcontent/c.java、com/zhangyue/ReadComponent/ReadModule/ui/BookBrowserPresenter.java
- 插件源码：com/zhangyue/iReader/common/webservices/query/NewSearchServices.java、SearchServices.java、ServerUriConfig.java；com/zhangyue/iReader/bookDetail/model/network/{b,c}.java、bookDetail/fetcher/b.java、bookDetail/model/bean/holderbean/manager/BookDetailBean.java、bookDetail/model/bean/holderbean/CardCircleBean.java、bookDetail/ui/presenter/{b,e}.java
- native：E:/work/re_zhangyue/apk/lib/arm64-v8a/libUiControl.so（PKCS8/RSA/SHA1WithRSA/initSign 字符串）
- 未完全项标注：(a) 独立评论列表 /webintf/api/comment 的完整参数与响应未逐字段读取；(b) 正文加密链路未完整验证；(c) 未做联网实测签名是否强制。以上不影响主搜索/详情/评分/书评字段接入。
