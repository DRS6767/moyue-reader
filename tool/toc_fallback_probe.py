#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
目录兜底选择器实网探针（对应 lib/assistant/search/toc_reader.dart 的
kTocFallbackSelectors + selectorFallbackToc）。

背景：实网验收里一批书源报 toc-empty（规则抓不到目录）。本脚本对
tool/verify_batch2.jsonl 中 stage=='toc-empty' 的站点，直连（ProxyHandler({})，
绕过系统代理）抓到它们**真实的目录页 HTML**，逐个跑那 12 个兜底选择器，并按
Dart 里**同一套合理性判据**（章数≥3、不像导航、短倒序预览块才拒）判定「兜底
会不会采用」。soupsieve 的 CSS 语义与 Dart 的 querySelectorAll 基本一致。

设计取舍：探针复刻的是「候选质量」这一层，用的是 soupsieve 而非 Dart —— 目的
是在真实页面结构上确认「这组选择器能不能选中目录」，而不是复跑整个引擎。所以
判定函数照着 toc_sanity.dart / toc_reader.dart 的判据手写对齐，并在末尾如实
标注命中的选择器与章文本占比。

用法： python tool/toc_fallback_probe.py
证据： 命中的页面原文保存在 .probe/toc_fallback_probe/ 下（可 gitignore）。
"""
import os
import re
import sys
import json
import time
import urllib.parse
import urllib.request
import ssl
from urllib.error import URLError, HTTPError

try:
    from bs4 import BeautifulSoup
except Exception as e:  # pragma: no cover
    print("需要 bs4：", e)
    sys.exit(2)

# ---- 与 Dart kTocFallbackSelectors 完全一致（顺序也一致，先试先得）----
FALLBACK_SELECTORS = [
    "#list dd a",
    "#list a",
    ".listmain dd a",
    ".chapter-list a",
    ".catalog-list li a",
    ".zjlist dd a",
    "dl dd a",
    ".book-list a",
    ".directory a",
    "#chapterlist a",
    ".mulu a",
    ".volume-wrap a",
]

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

OUT_DIR = os.path.join(".probe", "toc_fallback_probe")
os.makedirs(OUT_DIR, exist_ok=True)

# ---- 目标：从 verify_batch2.jsonl 的 toc-empty 里挑的 biquge/番茄系站 ----
# 每个是 (host标签, 首页, 已知可达的书籍页/目录页)。已知页能极大提速、去歧义。
# 站点常年跳域名（yetianlian.cc→xyetianlian.com、dingdiansk/bbqsk→bbqsk.info），
# 故给出跳转后的真实可达页；xxsy 那条实测是**侧栏推荐块**（假阳性），
# 正好用来验证兜底的「章链接占比」闸能把它挡掉（应判「未命中」）。
SEEDS = [
    ("www.xxsy.net",       "https://www.xxsy.net",                       "https://www.xxsy.net/book/37310384803694208"),
    ("www.yetianlian.cc",  "http://www.yetianlian.cc",                   "http://www.xyetianlian.com/yt103488/"),
    ("wap.dingdiansk.com", "http://wap.dingdiansk.com",                  "http://wap.bbqsk.info/259_259303/all.html"),
    ("www.bbqsk.net",      "http://www.bbqsk.net",                       None),
]

CHAP = re.compile(r"第\s*[0-9零一二三四五六七八九十百千万两]+\s*[章回节卷话篇集]|"
                  r"^\s*(序章|序言|楔子|前言|引子|尾声|终章|后记|番外|外传|间章)|"
                  r"^\s*[0-9]{1,5}\s*[~～\-—–.、:：]\s*\S")
NAV = re.compile(r"^\s*(上一页|下一页|上一頁|下一頁|首页|首頁|尾页|末页|尾頁|末頁|"
                 r"目录|章节目录|章節目錄|返回目录|返回书页|返回書頁|书架|書架|"
                 r"登录|登錄|注册|註冊|排行|排行榜|搜索|搜尋|更多|展开|展開|"
                 r"上一章|下一章|上一节|下一节|上一節|下一節)\s*$")
FIRST = re.compile(r"^\s*(序章|序言|序幕|楔子|引子|前言|引言|卷首|"
                   r"第\s*[0０]\s*[章回节話话]|第\s*[1１一]\s*[章回节話话]|"
                   r"0{0,3}1\s*[~～\-—–.、:：]|Chapter\s*0*1\b)", re.I)


def _fetch_urllib(url, timeout=12):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    req = urllib.request.Request(url, headers={
        "User-Agent": UA,
        "Accept": "text/html,application/xhtml+xml,*/*",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Connection": "close",
    })
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=ctx),
    )
    with opener.open(req, timeout=timeout) as r:
        raw = r.read()
        if r.headers.get("Content-Encoding") == "gzip":
            import gzip
            raw = gzip.decompress(raw)
        for enc in ("utf-8", "gb18030", "latin-1"):
            try:
                return r.geturl(), raw.decode(enc)
            except UnicodeDecodeError:
                continue
        return r.geturl(), raw.decode("utf-8", "ignore")


def _fetch_curl(url):
    """urllib 被 WAF 掐连接时改用 curl（不同 TLS 指纹，常能过）。"""
    import subprocess
    p = subprocess.run(
        ["curl", "-s", "-L", "--max-time", "14", "-A", UA,
         "-H", "Accept: text/html,application/xhtml+xml,*/*",
         "-H", "Accept-Language: zh-CN,zh;q=0.9", url],
        capture_output=True,
    )
    raw = p.stdout
    if not raw:
        raise URLError("curl 返回空")
    for enc in ("utf-8", "gb18030", "latin-1"):
        try:
            return url, raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return url, raw.decode("utf-8", "ignore")


def fetch(url, timeout=12):
    try:
        return _fetch_urllib(url, timeout)
    except (URLError, HTTPError, ConnectionResetError, ConnectionRefusedError, Exception):
        return _fetch_curl(url)


def host(u):
    return urllib.parse.urlparse(u).netloc


def ordinal(t):
    m = re.search(r"第\s*([0-9]{1,5})\s*[章回节话]", t)
    if m:
        return int(m.group(1))
    m = re.search(r"([0-9]{1,5})\s*[~～\-—–.、:：]", t)
    if m:
        return int(m.group(1))
    return None


def looks_descending(titles):
    """粗复刻 _looksDescending：≥20 条、首条不像开头、末条像开头、序号一路递减。"""
    if len(titles) < 20:
        return False
    if FIRST.search(titles[0] or ""):
        return False
    ords = [o for o in (ordinal(t) for t in titles) if o is not None]
    if len(ords) < 20:
        return False
    last_is_first = 1 <= ords[-1] <= 3 or bool(FIRST.search(titles[-1] or ""))
    if ords[0] < 20 or not last_is_first:
        return False
    pairs = down = 0
    for i in range(1, len(ords)):
        if ords[i] == ords[i - 1]:
            continue
        pairs += 1
        if ords[i] < ords[i - 1]:
            down += 1
    return pairs >= 10 and down * 10 >= pairs * 6


def short_descending_preview(titles):
    """复刻 judgeTocTitles 的 blocking：短块里第 1 条是末章、后面还有第 1 章。"""
    if len(titles) >= 30:
        return False
    ords = [o for o in (ordinal(t) for t in titles) if o is not None]
    if len(ords) < 2:
        return False
    if FIRST.search(titles[0] or ""):
        return False
    first = ords[0]
    later_min = min(ords[1:])
    return first - later_min >= 5


def sane(titles):
    """复刻 fallbackTitlesLookSane。"""
    if len(titles) < 3:
        return False
    nav = sum(1 for t in titles if NAV.search(t))
    if nav * 2 >= len(titles):
        return False
    if short_descending_preview(titles):
        return False
    return True


def sel_candidates(soup, base, sel):
    """一个选择器在页面上能选中多少「同站、去重」的链接，及其标题。"""
    try:
        nodes = soup.select(sel)
    except Exception:
        return {}
    seen = {}
    for n in nodes:
        if not n.get("href"):
            continue
        href = n["href"].strip()
        if not href or href.startswith("javascript") or href.startswith("#"):
            continue
        full = urllib.parse.urljoin(base, href)
        if host(full) != host(base):
            continue
        if full in seen:
            continue
        seen[full] = n.get_text(strip=True)
    return seen


def chapter_like_url(url):
    """复刻 _chapterLikeUrl：章节路径或纯数字 html。"""
    p = urllib.parse.urlparse(url).path.lower()
    if not p:
        return False
    if "/chapter" in p or "/read" in p or "/nchapter" in p:
        return True
    return bool(re.search(r"/\d+\.html?$", p))


def sane_with_urls(pairs):
    """复刻 selectorFallbackToc 的完整校验：章链接占比≥半 + fallbackTitlesLookSane。"""
    if len(pairs) < 3:
        return False
    chapter_like = sum(1 for u, t in pairs if CHAP.search(t) or chapter_like_url(u))
    if chapter_like * 2 < len(pairs):
        return False
    return sane([t for _u, t in pairs])


def evaluate(page_url, page_html, tag):
    """在一页上跑全部兜底选择器，按 Dart 判据挑出第一个会被采用的。"""
    soup = BeautifulSoup(page_html, "html.parser")
    print(f"  页面[{tag}] {page_url}  len={len(page_html)}  a={len(soup.find_all('a', href=True))}")
    adopted = None
    for sel in FALLBACK_SELECTORS:
        cand = sel_candidates(soup, page_url, sel)
        if len(cand) < 3:
            continue
        pairs = list(cand.items())
        titles = [t for _u, t in pairs]
        chap_ratio = sum(1 for t in titles if CHAP.search(t)) / len(titles)
        nav_ratio = sum(1 for t in titles if NAV.search(t)) / len(titles)
        ok = sane_with_urls(pairs)
        mark = "✓采用" if ok and adopted is None else ("·" if not ok else "（已被前面的选择器抢先）")
        print(f"     {sel:18s} 链接={len(cand):4d} 章名占比={chap_ratio:.2f} 导航占比={nav_ratio:.2f} {mark}")
        if ok and adopted is None:
            adopted = (sel, len(cand), titles[:3])
    return adopted


def probe(host_label, homepage, known):
    print("=" * 74)
    print(f"站点：{host_label}")
    pages = []
    # 1) 已知可达页优先（book 或 toc 均可）
    urls = []
    if known:
        urls.append(known)
    urls.append(homepage)
    fetched = {}
    for u in urls:
        try:
            final, html = fetch(u)
            fetched[u] = (final, html)
            pages.append((final, html))
        except (URLError, HTTPError, ConnectionResetError, Exception) as e:
            print(f"  ✗ 抓取失败 {u}: {repr(e)[:60]}")
    if not pages:
        return None

    # 2) 从已知 book 页找「目录/章节/全部」入口再抓一层，提高摸到真目录页的概率
    for final, html in list(pages):
        s = BeautifulSoup(html, "html.parser")
        for a in s.find_all("a", href=True):
            t = a.get_text(strip=True)
            if any(k in t for k in ("目录", "章节", "全部", "查看全部")):
                c = urllib.parse.urljoin(final, a["href"])
                if host(c) == host(final) and c not in fetched:
                    try:
                        f2, h2 = fetch(c)
                        pages.append((f2, h2))
                        fetched[c] = (f2, h2)
                    except Exception:
                        pass
                break

    best = None
    for final, html in pages:
        adopted = evaluate(final, html, "page")
        if adopted and (best is None or adopted[1] > best[1]):
            best = adopted
            # 落证据
            safe = re.sub(r"[^a-zA-Z0-9_.-]", "_", host_label)
            with open(os.path.join(OUT_DIR, f"{safe}.html"), "w", encoding="utf-8") as fh:
                fh.write(html)

    if best:
        print(f"  → 兜底可命中：{best[0]}（{best[1]} 条）例：{[t[:20] for t in best[2]]}")
        return True
    print("  → 兜底未命中（没有选择器能选出 ≥3 条合格同站章节链接）")
    return False


def main():
    ok = 0
    hit = []
    for label, home, known in SEEDS:
        try:
            r = probe(label, home, known)
        except Exception as e:
            print(f"站点 {label} 异常：{repr(e)[:80]}")
            r = None
        if r:
            ok += 1
            hit.append(label)
        time.sleep(0.8)
    print("=" * 74)
    print(f"命中 {ok}/{len(SEEDS)} 个站点：{hit}")
    # 同时输出机器可读摘要，便于验收归档
    with open(os.path.join(OUT_DIR, "summary.json"), "w", encoding="utf-8") as fh:
        json.dump({"hit": hit, "total": len(SEEDS)}, fh, ensure_ascii=False, indent=2)
    return 0 if ok > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
