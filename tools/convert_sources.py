# -*- coding: utf-8 -*-
"""
把 freeok/so-novel 的书源规则转换成 Legado(阅读) 兼容书源 JSON。
so-novel 规则格式: search/book/toc/chapter 四段 CSS 选择器。
输出: assets/sources.json
"""
import json, os, re, sys
from urllib.parse import urlparse

SRC = r"D:\Temp\so-novel\bundle\rules"
OUT = r"D:\NovelApp\assets\sources.json"

# 主源(默认启用) / 实验源(默认关闭) 的文件划分
FILES = {
    "main.json": ("core", True),
    "no-search.json": ("no-search", False),
    "rate-limit.json": ("rate-limit", False),
    "cloudflare.json": ("cloudflare", False),
    "proxy-required.json": ("proxy", False),
}


def strip_js(rule):
    """去掉 @js: 之后的脚本部分，保留前面的 CSS 选择器。纯 @js 规则返回 None。"""
    if not isinstance(rule, str):
        return ""
    r = rule.strip()
    if not r:
        return ""
    if r.startswith("@js:"):
        return ""
    i = r.find("@js:")
    if i >= 0:
        r = r[:i].strip()
    return r


def parse_post_data(data):
    """ '{searchkey: %s, searchtype: all}' -> 'searchkey={{key}}&searchtype=all' """
    if not data:
        return None
    body = data.strip()
    if body.startswith("{") and body.endswith("}"):
        body = body[1:-1]
    parts = []
    for seg in body.split(","):
        seg = seg.strip()
        if not seg or ":" not in seg:
            continue
        k, v = seg.split(":", 1)
        k = k.strip().strip("'\"")
        v = v.strip().strip("'\"")
        v = v.replace("%s", "{{key}}")
        parts.append(f"{k}={v}")
    return "&".join(parts) if parts else None


def build_search_url(base, search):
    raw = strip_js(search.get("url") or "")
    if not raw:
        return ""
    if raw.startswith("http"):
        u = raw
    else:
        u = base.rstrip("/") + "/" + raw.lstrip("/")
    method = (search.get("method") or "get").lower()
    if method == "post":
        body = parse_post_data(search.get("data"))
        opt = {"method": "POST"}
        if body:
            opt["body"] = body
        if search.get("cookies"):
            ck = strip_js(search["cookies"])
            if ck:
                opt["headers"] = {"Cookie": ck}
        return u + "," + json.dumps(opt, ensure_ascii=False)
    # GET: 把 %s 换成 {{key}}
    u = u.replace("%s", "{{key}}")
    if "{{key}}" not in u:
        # 有些源用 data 传参但 method=get，退化为 query
        body = parse_post_data(search.get("data"))
        if body:
            u += ("&" if "?" in u else "?") + body
    return u


def conv(src, group, enabled):
    base = (src.get("url") or "").rstrip("/")
    host = urlparse(base).netloc or base
    search = src.get("search") or {}
    book = src.get("book") or {}
    toc = src.get("toc") or {}
    chapter = src.get("chapter") or {}

    rule_search = {}
    if search:
        bl = strip_js(search.get("result"))
        if bl:
            rule_search["bookList"] = bl
            bn = strip_js(search.get("bookName"))
            if bn:
                rule_search["name"] = bn + "@text"
                rule_search["bookUrl"] = bn + "@href"
            au = strip_js(search.get("author"))
            if au:
                rule_search["author"] = au + "@text"
            cv = strip_js(search.get("cover"))
            if cv:
                rule_search["coverUrl"] = cv + "@src"
            it = strip_js(search.get("intro"))
            if it:
                rule_search["intro"] = it + "@text"
            cat = strip_js(search.get("category"))
            if cat:
                rule_search["kind"] = cat + "@text"
            st = strip_js(search.get("status"))
            if st:
                rule_search["status"] = st + "@text"
            wc = strip_js(search.get("wordCount"))
            if wc:
                rule_search["wordCount"] = wc + "@text"
            lc = strip_js(search.get("latestChapter"))
            if lc:
                rule_search["lastChapter"] = lc + "@text"
            ut = strip_js(search.get("lastUpdateTime"))
            if ut:
                rule_search["updateTime"] = ut + "@text"

    rule_info = {}
    for sk, dk in [("name", "name"), ("author", "author"), ("intro", "intro"),
                   ("cover", "coverUrl"), ("category", "kind"), ("status", "status"),
                   ("wordCount", "wordCount"), ("latestChapter", "lastChapter"),
                   ("lastUpdateTime", "updateTime")]:
        v = strip_js(book.get(sk))
        if v:
            rule_info[dk] = v + ("@html" if sk == "intro" else "@text")

    rule_toc = {}
    item = strip_js(toc.get("item")) or strip_js(toc.get("list"))
    if item:
        rule_toc["chapterList"] = item
        rule_toc["chapterName"] = "text"
        rule_toc["chapterUrl"] = "href"
        if toc.get("isDesc"):
            rule_toc["isDesc"] = True

    rule_content = {}
    ct = strip_js(chapter.get("content"))
    if ct:
        rule_content["content"] = ct + "@html"
    tt = strip_js(chapter.get("title"))
    if tt:
        rule_content["title"] = tt + "@text"

    src_obj = {
        "bookSourceName": src.get("name") or host,
        "bookSourceUrl": base,
        "bookSourceGroup": group,
        "bookSourceType": 0,
        "bookSourceComment": (src.get("comment") or "")[:200],
        "enabled": enabled,
        "searchUrl": build_search_url(base, search) if search else "",
        "ruleSearch": rule_search,
        "ruleBookInfo": rule_info,
        "ruleToc": rule_toc,
        "ruleContent": rule_content,
        # so-novel 专有：正文净化参数，我们的引擎会用
        "cleanTxt": chapter.get("filterTxt") or "",
        "cleanTag": chapter.get("filterTag") or "",
        "paragraphTag": chapter.get("paragraphTag") or "",
        "paragraphTagClosed": bool(chapter.get("paragraphTagClosed", False)),
        "tocUrl": (toc.get("url") or "").strip(),
        "tocIdPattern": (book.get("url") or "").strip(),
        "tocNextPage": strip_js(toc.get("nextPage")),
        "contentNextPage": strip_js(chapter.get("nextPage")),
    }
    return src_obj


# 实测不可用的源，默认关闭（保留规则，用户可手动开启）
DISABLED_HOSTS = {"www.52bqg.com"}


def main():
    all_sources = []
    seen_host = {}
    stats = []
    for fn, (group, enabled) in FILES.items():
        p = os.path.join(SRC, fn)
        if not os.path.exists(p):
            print(f"跳过(不存在): {p}")
            continue
        data = json.load(open(p, encoding="utf-8"))
        for s in data:
            obj = conv(s, group, enabled)
            host = urlparse(obj["bookSourceUrl"]).netloc.lower()
            # 同域名只保留第一条（去重）
            if host in seen_host:
                stats.append((obj["bookSourceName"], "DUPLICATE->" + seen_host[host]))
                continue
            if host in DISABLED_HOSTS:
                obj["enabled"] = False
                obj["bookSourceComment"] = "[实测502] " + obj["bookSourceComment"]
            seen_host[host] = obj["bookSourceName"]
            all_sources.append(obj)

    # 可用性基础校验：搜得到、有目录、有正文
    usable = []
    for s in all_sources:
        ok = bool(s["searchUrl"]) and bool(s["ruleToc"].get("chapterList")) and bool(s["ruleContent"].get("content"))
        s["usable"] = ok
        usable.append(s)
        if not ok:
            s["enabled"] = False

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    json.dump(usable, open(OUT, "w", encoding="utf-8"), ensure_ascii=False, indent=1)

    print(f"输出 {len(usable)} 个源 -> {OUT}")
    print(f"默认启用: {sum(1 for s in usable if s['enabled'])}")
    print(f"结构不完整(已禁用): {sum(1 for s in usable if not s['usable'])}")
    for n, r in stats:
        print(f"  重复跳过 {n}: {r}")
    print()
    for s in usable:
        flag = "ON " if s["enabled"] else "off"
        print(f"  [{flag}] {s['bookSourceName']:<14} {s['bookSourceUrl']:<28} {s['bookSourceGroup']}")


if __name__ == "__main__":
    main()
