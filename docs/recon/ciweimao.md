# 刺猬猫阅读 APK 逆向侦察报告（t7）

> 样本：`%USERPROFILE%/Downloads/刺猬猫阅读.apk.1`（重复路径只取一份）
> 版本：versionName **2.9.367** / versionCode **290367**，targetSdk 33
> 包名：`com.kuangxiangciweimao.novel`
> 整体结论：**主机与网关路径、部分接口路径、请求参数名和响应字段名已确认；API 响应为统一密文（需解密/签名），搜索/详情/目录/正文/书评/评分接口的具体路径与签名算法尚未完成实证，当前不能直接接入 NovelApp。**

## 1. 样本与加固状态

- APK 的 `application` 被替换为 `com.SecShell.SecShell.AW`（SecShell 加固），native 库 `lib/arm64-v8a/libSecShell.so` 等存在；壳代码中 `APPNAME="com.kuangxiangciweimao.novel.App"`、`ACFNAME="androidx.core.app.CoreComponentFactory"` 指向真实 Application `com.kuangxiangciweimao.novel.App`。
- `classes.dex` 文件头 `file_size=60289100`，但改包前壳的 DEX map 仅映射到约 2.15 MB，jadx 只反编译出 706 个壳/第三方类（416 个 Java）；**原始 APK 的类描述符（`Lcom/kuangxiangciweimao/novel/...`）、字段与字符串池以明文散落在 classes.dex 尾部约 58 MB 区间**，但完整 DEX 结构（class_defs/method code）未还原，故尚未拿到 Java 代码级签名实现。
- 已确认存在的业务组件（字符串池）：`activity/search/SearchActivity`、`SearchResultActivity`、`SearchBookFrag`、`SearchBLActivity`、`activity/bookcity/...`、`activity/bookshelf/reader/...`、`activity/rank/...`、`task/task/search/GetSearchBlistTask`、`GetTagRankBookTask`、`GetIconDetailTask`、`task/task/bookcity/GetBookListTask`、`GetRankBookListTask(推断)`、`task/task/bookshelf/GetActivityTask`、`AddBookMarkTask` 等。
- 内置本地 SQLite schema（`assets/db_1.sql`~`db_18.sql`）：`book_info(book_id,is_read,book_info)`、`chapter_info(book_id,chapter_id,chapter_info)`、`book_mark`、`read_history` 等，离线缓存按 book_id/chapter_id 落库，可作为 NovelApp 缓存字段设计参考。
- 图片/静态资源域名：`e2.kuangxiangit.com`（封面、分类推荐图），`assets/meta_ciwei.txt`（base64、尾部截断的配置 JSON）含分类配置 `category_id/category_index/category_name/category_type` 及图片路径 `/novel/img_index_recommend/category/...`。

## 2. 已确认的主机与可达性（实测 2026-12-15）

| 主机 | 用途/实测 |
|---|---|
| `https://app1.hbooker.com/` | 业务 API 网关。实测 `GET /bookcity/get_index_list` → HTTP 200，响应 108 字节 Base64 文本 |
| `https://app.hbooker.com/` | 同一 API 网关；同路径返回与 app1 完全一致的 108 字节响应 |
| `https://app1.happybooker.cn/` | 同源镜像；同路径响应一致 |
| `https://www.ciweimao.com/` | 官网；同路径 HTTP 404（HTML），不是 API 网关 |
| `https://datareportapi.hbooker.com/` | 埋点上报（字符串：`/data/huanleshuke`），与业务接口无关 |
| `http://datareportapi.hbooker.com` | 明文 HTTP 上报域名（旧协议遗留） |
| `https://author.ciweimao.com/` | 作者后台（`/activity/add_notice`、`/activity/show_notice_1..3`、`/activity/signup_protocol` 等） |
| `https://www.ciweimao.com/reader/author` | 网页作者页/协议链接 |
| `http://www.ciweimao.com/setting/download/common` | 分享落地页 |
| `https://app1.hbooker.com/setting/recharge_ciweimao` | 充值说明页（`question_android_url` / `question_ios_url`） |

### 实测示例（可复现）

```bash
curl -s -m 8 -D - "https://app1.hbooker.com/bookcity/get_index_list"
```

实测响应（三个业务主机的响应内容一致）：

```text
HTTP/1.1 200 (响应体 108 字节，形似 Base64)
c1SR02T7X+xmq37zfs0U8NAj73eedAs3tnXMQKDNUPlI2vcaNRXpKA3JktMoffp3EYPCsvCjzeCJUynjDISbNP4D5HjaCp6tMrOsBBfQzVI=
```

- 该字符串长度为 108，Base64 解码后 80 字节；**不是明文 JSON**。说明新版网关对响应做了统一加密包装。
- 在原 APK 字符串池中发现常量名：`API_AES_KEY_HEX`、`API_AES_NONCE_SIZE`、`API_SIGN_SECRET`、`API_KEY`（位于全局常量字符串区，尚未定位其所属类，可能来自业务 API 封装或内嵌 SDK）；**尚未拿到 key/secret 字面量、nonce 长度实际取值和签名拼接规则**。
- 目前只验证了无参 GET；是否还需 `app_id/client_id/sign/token` 查询参数与请求头（UA/Referer/app_version）尚未实证。

## 3. 已确认的接口路径（源自原始 DEX 字符串池）

### 3.1 书城/榜单/推荐（公开可读候选）

| 路径 | 用途（按命名） | 已知参数 |
|---|---|---|
| `bookcity/get_index_list` | 首页/书城聚合（轮播、推荐、分类） | 无参也返回密文；参数未确认 |
| `bookcity/get_category_book_list` | 分类下书籍列表 | `category_id`（推测） |
| `bookcity/get_book_lists` | 书单/书籍列表 | `category_id`/`book_list_id`（推测） |
| `bookcity/get_category_recommend` | 分类推荐 | 未确认 |
| `bookcity/get_comic_recommend` | 漫画推荐 | 未确认 |
| `bookcity/get_discount_list` | 折扣列表 | 未确认 |
| `bookcity/get_publicity_list` | 推广位/公告列表 | 未确认 |
| `bookcity/get_rank_book_list` | 榜单书籍列表 | 榜单类型参数未确认 |
| `bookcity/get_vip_list` | VIP 书籍列表 | 未确认 |
| `book/booklist_detail` | 书单详情 | `booklist_id`（字符串池有） |
| `bbs/bbs_detail` | 社区（BBS）帖子详情 | `bbs_id`（字符串池有） |

### 3.2 章节/音频/阅读

| 路径 | 用途 | 备注 |
|---|---|---|
| `chapter/get_cpt_audio` | 章节音频/听书 | 需 `chapter_id`（字符串池有） |
| `chapter/get_cpt_dub_audio` | 章节配音音频 | 同上 |
| `reader/get_vip_rule` | VIP 规则 | 公开 |
| `reader/get_recharge_tips?account=...` | 充值提示 | 字符串中直接带 `?account=` |
| `setting/reading_preference` | 阅读偏好设置 | 需登录（推测） |
| `record/listen` | 听书进度上报 | 需登录（推测） |

### 3.3 用户/登录/其它

| 路径 | 用途 |
|---|---|
| `user/get_simple_userinfo` | 简单用户信息 |
| `user/set_user_face` | 设置头像 |
| `signup/geetest_first_register` | 注册首次极验 |
| `signup/geetest_second_validate` | 注册二次极验校验 |
| `pages/payment/payment?waresid=` | 支付页（webview） |

### 3.4 只找到路径片段、未拼出完整接口名的线索

- 字符串池中字母序散落：`book`、`/book`、`/account`、`bookdetail/`、`bookmark/`、`books/`、`booksnew/`、`rank/`、`reader/`、`shelfs/`、`/wallet`、`/recharge`、`/tts`、`/my/task`、`/token_record`、`/novelCiwei/picture/upload`、`/novelCiwei/picture/adv/`。
- **搜索、书籍详情、目录（章节列表）、正文内容、评分、书评** 的完整请求路径未在字符串池中直接匹配到 `search_book/get_book_info/get_cpt_list/...` 这类明文 path。它们可能通过 task 类中的通用请求封装 + 参数 key（见下节）拼接，或经加密/签名层处理；**尚未实证**。

## 4. 已确认的请求参数名（字符串池）

以下均为原始 DEX 中的查询参数/键路径字面量（按字母序，去重）：

- 账号/设备/版本类：`account`、`api_server`、`app`、`app_version`、`app_id`（独立出现多次）、`apiVersion`、`api_version`、`app_version`、`client_secret`、`client_type=android`、`client_type=android&lang=`、`device_token`、`lang`、`login_token`、`os=android`、`uuid`、`debug`、`_batch_value=`、`vno`、`&t=`、`&pt=`、`&pipl=`、`&rl=00000&`、`&static_servers=`、`&zip=gzip`。
- 业务类：`book_description`、`book_name`、`book_tags`、`title=`、`type=`、`chapter_id`、`book_id`（独立字段名）、`booklist_id`、`bbs_id`、`comment_id`、`review_id`、`author_id`、`feed_content`、`voice`、`width`、`button_type`、`bussinessType=jy`、`challenge`。
- 登录/鉴权常见参数名：`login_token`、`device_token`、`client_secret`、`client_type`。
- **尚未确认** `sign` 的拼接方式及取哪些字段（字符串池里 `sign` 相关主要是第三方 SDK 和资源名，业务签名代码未还原）。

## 5. 已确认的响应/模型字段名（字符串池，用于解析映射）

- 书籍：`book_id`、`book_name`、`book_info`、`book_info_list`、`book_list`、`book_list_id`、`book_type`、`book_status`、`book_src`、`book_count`、`book_num`、`book_total_word_count`、`book_tag_info`、`book_tag_list`、`book_hot_tag_list`、`book_total_yp`、`book_total_hlb`、`book_fans_value`、`book_fans_lv_list`、`book_mark`、`book_of_shelf`、`book_read_time`。
- 作者：`author_id`、`author_name`、`author_avatar`、`author_detail`、`author_display_name`、`author_level`、`author_say`。
- 分类/标签：`category_list`、`category_id/category_name/category_type`（meta_ciwei 内有）、`book_tag_list`、`tag_detail` 相关。
- 章节/目录：`chapter_id`、`chapter_id_list`、`chapter_index`、`chapter_name`、`chapter_title`、`chapter_list`、`chapter_info`、`chapter_infos`、`chapter_status`、`chapter_uptime`、`chapter_amount`、`chapter_permission_list`、`chapter_read_infos`、`chapter_num`、`chapter_command`、`chapter_error`、`division_list`、`division_chapter_num`。
- 评分/书评/评论：`score_info`、`score_config`、`review_id`、`review_info`、`review_list`、`review_content`、`review_amount`、`review_comment_list`、`review_comment_reply_list`、`comment_id`、`comment_info`、`comment_content`、`comment_amount`、`comment_num`、`comment_msg_unread_num`、`hot_score`、`book_review`、`book_comment`、`is_book_review_admin`、`finished_pre_review_calls`、`finished_post_review_calls`。
- 榜单/推荐/书单：`rank_list`、`rank_config`（类 `activity/frame/rank/data/RankConfig`）、`carousel_list`、`card_list`、`cover_list`、`booklist_detail`、`booklist_books`、`booklist_comment`、`booklist_listname`。
- 社区：`bbs_id`、`bbs_title`、`bbs_content`、`bbs_images`、`bbs_list`、`bbs_comment_list`、`bbs_comment_reply_list`、`bbs_info`、`bbs_type`、`bbs_urls`。
- 其它：`device_token`、`client_token`、`token_record`、`save_time`、`update_time`、`result`/`code`（通用响应包装字段未实证具体值）。

## 6. 典型响应示例

目前**只拿到密文响应**，无法给出明文 JSON 示例：

```
GET https://app1.hbooker.com/bookcity/get_index_list
200
body: c1SR02T7X+xmq37zfs0U8NAj73eedAs3tnXMQKDNUPlI2vcaNRXpKA3JktMoffp3EYPCsvCjzeCJUynjDISbNP4D5HjaCp6tMrOsBBfQzVI=
```

待解密/带签名请求成功后补明文示例（当前未完成，不能伪造）。

## 7. 需登录判断

- 公开候选（首页、分类列表、榜单、详情、目录、正文）按产品语义应可匿名读，**但实测均被统一加密包装，未验证匿名调用是否放行**。
- 书评/发评、书架、阅读记录、充值、BBS 发帖、头像设置按接口语义**需要登录**；`login_token`、`device_token` 参数已确认存在。`user/set_user_face`、`setting/reading_preference`、`record/listen`、`signup/*` 明确属于账号态接口。

## 8. 对 NovelApp 的接入与「书名+作者」匹配评估

### 8.1 直接复用正版 API 的可行性

- **主机/路由可信**：`app*.hbooker.com` 三个入口确实解析到同一业务网关，路径存在（`/bookcity/get_index_list` 返回 200）。
- **当前阻塞点**：
  1. 响应是统一加密文本（AES/其它分组密码的 Base64 包装可能性大），无 key/解密实现拿不到明文；
  2. 搜索/详情/目录/正文/评分/书评的精确路径未从字符串池直接恢复；
  3. 签名算法（`API_SIGN_SECRET`、`sign` 字段）未还原，无法判断是否必须带签才能返回业务数据。
- **结论**：在补齐全链路（还原 dex/抓包）前，**不建议** NovelApp 直接对接该 API 作为稳定书源；可先做「接口探测草稿」但不能上线为唯一依赖。

### 8.2 书名+作者匹配正版详情/评分/书评

- **正向**：应用内存在完整 `book_name`、`author_name`、`book_id`、`score_info`、`review_list`、`review_amount` 数据模型，说明服务端具备按书名/作者检索并返回详情、评分、书评的能力；如果能调通搜索/详情接口，则「书名+作者精确匹配 → book_id → 详情/评分/书评」链路成立。
- **风险/限制**：
  - 目前没有可用的明文搜索接口，无法验证是否能仅凭 `book_name+author_name` 匿名检索；
  - 搜索接口可能限制关键词长度/需要签名/风控；同书多版本、别名、作者笔名会导致误配；
  - 书评原文和评分可能依赖登录态，且部分书评接口需 `is_book_review_admin` 权限区分；
  - 需要限流缓存（按书名+作者缓存 book_id 映射），并在 NovelApp 侧做本地相似度回退（去掉标点/换全半角/作者同名合并）。
- **结论**：**可行但未实证**；实现前必须先解决明文响应和搜索路由两个前置条件。若走 Web 站（`www.ciweimao.com`）HTML 搜索作为替代通道，尚未实测页面结构，风险与 APP 接口不同。

## 9. 下一步（下游接手优先级）

1. **还原业务 DEX**：持明文字符串池/类描述符，但缺类定义表；可尝试从 `classes.dex` 尾部 58MB 定位原始各 `dex` 分区（已扫描到多组递增 u32 字符串索引表，例如偏移 `0x1587044` 处 36661 条指向 `0x2cf8e2..0x37d569` 的索引；另有 `0x22d044` 等），或直接用 Android 模拟器（AVD `thapi`）运行并用 frida dump 已加载 dex（需先起设备/装 APK）。
2. **抓包**：起模拟器 + mitmproxy/Charles，走搜索/详情/目录/正文页面，记录完整 URL、Query、Header、请求体、响应体与解密前后关系。
3. **查响应加密**：在业务 DEX 中搜索 `API_AES_KEY_HEX`/`API_SIGN_SECRET` 的赋值与使用处，确认 AES key/IV/nonce、Base64 与签名入参；目前只确认这些常量名存在于全局字符串池，未定位所属类。
4. 验证匿名访问：分别请求 `bookcity/get_index_list`、候选 `book/get_info?book_id=`、`chapter/get_cpt_list?book_id=`、`chapter/get_cpt_info?chapter_id=`、`search/*`，带/不带 `login_token` 对比。

## 10. 本次产出与证据位置

- 工作目录：`E:/work/_ciweimao_re/`
  - `unzip/`：APK 解压件（Manifest、resources、assets、classes.dex）
  - `out/`：jadx 1.5.7 反编译（仅壳+第三方）
  - `dex_ascii_strings.txt`：整份 classes.dex 的 ASCII 字符串池（438,766 runs）
  - `nonres.txt` / `ep.txt` / `cluster.txt`：剔除资源名后的代码字符串、候选路径、簇上下文
  - `meta_ciwei_decoded.txt`：assets/meta_ciwei.txt base64 解码文本（截断 JSON）
- 本报告仅写入 `D:/NovelApp/docs/recon/ciweimao.md`，未改动 `lib/` 任何代码。
