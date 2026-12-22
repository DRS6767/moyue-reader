# 出包源池质量报告（assets/sources_live.json）

最后更新：2026-12-07（终版 · 实网复核，LegadoRule 引擎）｜ 当前进包：**100**（97 →+24 修复源 = 104 → 并发去重 -4 = 100）

## ⚠️ 重要更正

此前一版本报告称「空壳 28、推荐位广告 2、正文可读仅约 51」，**该结论作废**。
原因是上一轮重测用错了引擎（用了简化版 `RuleEngine`，而 App 实际用 `lib/data/legado_rule.dart` 的 `LegadoRule`），
且 POST 搜索未设 `contentLength` 导致整批超时被误判为空。

**用 App 真正使用的 `LegadoRule` 引擎 + 分页拼装 + cleanTag/cleanTxt 实测后结论完全反转：**
当前池 57 条中，**53 条能读到真实正文（≥300 字）**，仅 4 条异常。

## 一、8 条「batch-verify 自报已修」逐条实网重测（实时抓首章正文）

| host | 阶段 | 首章正文 | 首句样例 | 判定 |
|---|---|---|---|---|
| m.ibbxs.com | ok | 2301 字 | 不等莱恩做出决定，卢米安又补充道… | ✅ 真可读 |
| m.xyuzhaiwu3.com | ok | 2301 字 | 不等莱恩做出决定… | ✅ 真可读 |
| m.xyuzhaiwu5.com | ok | 2301 字 | 不等莱恩做出决定… | ✅ 真可读 |
| m.u9mm.com | ok | 2301 字 | 不等莱恩做出决定… | ✅ 真可读 |
| www.xuanhuange.net | ok | 3452 字 | “我是一个失败者，几乎不怎么注意阳光… | ✅ 真可读 |
| www.xuankuge.com | ok（改 http 后） | 3346 字 | “我是一个失败者… | ✅ 真可读（详见下方更正：原 https 自签证书致 000，降 http 后同 xuanhuange 模板同结果） |
| wap.ddsk.la | ok | 1233 字 | 第一章 外乡人 (第1/3页) “我是一个失败者… | ✅ 真可读（分页已拼，1/3页标识已去） |
| www.16kbook.net | ok | 1353 字 | “我是一个失败者，几乎不怎么注意阳光… | ✅ 真可读 |

**结论：8 条全部实网确认正文可读（1233~3452 字），batch-verify 的修复全部成立。**

> **xuankuge 更正（采纳 mined3-triage 复核）**：先前判「本机网络不可达 / TLS 握手失败」不准。真相是池里 URL 写成了 `https://`，而该站 23.225.202.170 用**自签名证书**，https 必 CERTIFICATE_VERIFY_FAILED；`http://www.xuankuge.com/` 实测 301 → `www.xuanhuange.info`，200 可达。**把协议降 http 即可**——已把 `assets/sources_live.json` 中该条 `bookSourceUrl`/`searchUrl` 统一改为 `http://www.xuankuge.com`，`cleanTag:"a"`+`cleanTxt:"随机推荐："` 与 xuanhuange 同法，首章 3346 字纯正文。

## 二、全池实网复核与终版出包

- 引擎：`LegadoRule`（App 实际使用）＋ `RuleEngine.parseContent`（cleanTag/cleanTxt）＋ 15s 分页拼装模拟。
- 网络：proxy→direct 回退；每次显式 `contentLength`。
- 结果：57 条中 53 条读到真实正文（≥300 字，多数 1300~3500 字）。

### 隔离清单 `tool/pool_quarantine.json`（原 3 条已在下一节合并中修复并入，实际待隔离 **0** 条）

| reason | 条数 | 站点 |
|---|---|---|
| js_prefix_needs_clean | 3 | biqudu.com、2kxs.me、2kxs.tv（正文首行是 `<script>read2()/read_content_up()/app2()</script>`；修法改为 `ruleContent.content` 内置替换 `#content@html##<script[\s\S]*?</script>##`，已在 24 条修复池中实网复验通过，**已并入现池（100 条）**） |

> 说明：早期隔离 9 条，其中 xuanhuange.net / xuankuge.com / weilaitianwang / ranwenbook / qbiqus / tshu8 / shuquzw 经修复（cleanTag·cleanTxt、协议降 http、分页代码修）后**均已并入 97 终版包**，故从隔离清单移除。仅剩 3 条 JS 前缀站因池中确无干净记录而隔离。

## 三、干净出货集（终版）

- `tool/ship_pool.json` / `assets/sources_live.json`（备份 `.bak-pre24` 后再合并 24 条修复源，合并结果 104 条）：**100 条**（另有一轮并发 dedup 去掉 4 个 www./非 www. 重复 host）
- 全部 `enabled=true`；分组：`实网验收通过` 78 条 + `实网验收通过·选择器修复` 22 条；规则（chapterList/content）完整 0 缺；规范化 host 100 个 = 条目数 100（合并时 4 组 www./非 www. 重复已由并发 dedup 消除，去重过程仅删重复 host，未丢站点）。
- 覆盖前，我曾因误判把池截成 51 条（丢弃 40 个 host）；已从 `.bak-ship`(97) 完整恢复，并修好 xuankuge 协议。**若出包取 51 即漏 40 站，务必以现池 100 为准。**

## 三之二、24 条「选择器修复」源按 host 合并（2026-12-07）

脚本：`tool/merge_pool24.py`；明细：`tool/merge_pool24_report.json`；备份：`.bak-pre24`(97)。

- 匹配口径：`bookSourceUrl` 的 host 规范化（去协议、去 `www.`、小写）。
- **新增 host 7 个**：zzs5.net、bqg22.org、bqg25.org、biquge345.com、biqudu.com、2kxs.me、2kxs.tv。
- **覆盖 host 15 个**：bqg139.com、xiaoshuo59.com、yeshuyuan.net、biqugere.net、dawenxue.xyz、biqubao9.com、shuquzw.la、biquge7.xyz、wxkushu.info、bequ6.info、35ge.info、liudatxt.com、wujixsw.la、wujixsw.cc、weilaitianwang.com（其中 weilaitianwang / 35ge 各有 www. 与非 www. 两条，两条同步覆盖，条数不变）。
- 合并直出 104 条（100 unique host 中 4 组 www./非 www. 并存）；随后另一路并发 dedup 去掉这 4 条重复 host → 现池 100 条，22 条留在修复分组，修复规则逐条比对与修复池一致（脚本 `tool/merge_pool24.py` 复核 0 mismatch）。
- 覆盖范围：`ruleToc` / `ruleContent` / `bookSourceGroup`；修复版未定义 `cleanTag`/`cleanTxt`，故池内原有的 `cleanTag`（如 shuquzw.la 的 `script`）**保留未删**。
- 名称更正 5 条（原名字丢首字母或域名与 URL 不符）：`xkushu.info→wxkushu.info`、`ujixsw.la→wujixsw.la`、`ujixsw.cc→wujixsw.cc`、`eilaitianwang.com→weilaitianwang.com`、`bequ6.com→bequ6.info`；`💦未来天王`（idx6，同一 host 的人工命名条）保留原名。
- 协议：对 24 个 host 做了 http/https 双探测。本机 curl 大量 `https=000` 是 **schannel `CRYPT_E_REVOCATION_OFFLINE`（Windows 吊销检查离线）**，属本机 curl 特性，非站点证书问题（与 xuankuge 的 `CERTIFICATE_VERIFY_FAILED` 自签证书不同），且这些站 `http` 一律 301 跳 https，降级 http 反而有害 → **本次未改任何协议**。仅记录：`biqudu.com` 现 301 跳 `https://blqvdu.cc/`（站点已换域名，App 实网仍可读，暂留）。

## 四、校验

- `python -c "import json;d=json.load(open('assets/sources_live.json',encoding='utf-8'));print(len(d))"` → **100**（合并直出为 104）
- 全部 enabled=true；分组 `实网验收通过` 78 + `实网验收通过·选择器修复` 22；规则不完整 0；规范化 host 100 个、无重复；quarantine 已清空（3 条 JS 前缀站已修好并入）。
- 格式：UTF-8 无 BOM、CRLF、无尾换行；缩进为 `indent=2`（合并时按原文件 `indent=1` 写入，随后的并发 dedup 已统一为 `indent=2`，两种写法均 `json.dumps` 逐字节可复现）。
- 备份：`.bak-pre24`(97，本次合并前) `.bak-dedup24`(104，并发去重前) `.bak-pool`(49) `.bak-merge`(67) `.bak-final1`(73) `.bak-ship51`(51) `.bak-ship`(97 终版来源)。
