# -*- coding: utf-8 -*-
"""并发探测书源连通性：发一次真实搜索请求，看是否返回内容。"""
import json, re, ssl, time, threading, urllib.request, urllib.parse, urllib.error
from concurrent.futures import ThreadPoolExecutor

SRC = r"D:\NovelApp\assets\sources.json"
KEY = "斗破"
UA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"

ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE


def decode(raw, headers):
    ct = (headers.get("Content-Type") or "").lower()
    m = re.search(r"charset=([\w-]+)", ct)
    enc = m.group(1) if m else None
    if not enc:
        head = raw[:2048].decode("latin1", "ignore").lower()
        m2 = re.search(r'charset=["\']?([\w-]+)', head)
        enc = m2.group(1) if m2 else "utf-8"
    if enc.lower() in ("gb2312", "gbk"):
        enc = "gb18030"
    try:
        return raw.decode(enc, "ignore")
    except LookupError:
        return raw.decode("utf-8", "ignore")


def probe(src):
    name = src["bookSourceName"]
    su = src.get("searchUrl") or ""
    if not su:
        return (name, "NO-SEARCH", 0, 0, "")
    method, body, headers_extra = "GET", None, {}
    if "," in su and su.split(",", 1)[1].strip().startswith("{"):
        u, opt = su.split(",", 1)
        try:
            o = json.loads(opt)
            method = o.get("method", "GET").upper()
            body = o.get("body")
            headers_extra = o.get("headers") or {}
        except Exception:
            u = su
    else:
        u = su
    u = u.replace("{{key}}", urllib.parse.quote(KEY))
    if method == "POST" and body:
        body = body.replace("{{key}}", urllib.parse.quote(KEY)).encode()
    else:
        body = None

    req = urllib.request.Request(u, data=body if method == "POST" else None, method=method)
    req.add_header("User-Agent", UA)
    req.add_header("Accept", "text/html,application/xhtml+xml,*/*")
    req.add_header("Accept-Language", "zh-CN,zh;q=0.9")
    if method == "POST":
        req.add_header("Content-Type", "application/x-www-form-urlencoded")
    for k, v in headers_extra.items():
        req.add_header(k, v)

    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=15, context=ctx) as r:
            raw = r.read()
            cost = int((time.time() - t0) * 1000)
            html = decode(raw, r.headers)
            status = r.status
    except urllib.error.HTTPError as e:
        return (name, f"HTTP {e.code}", int((time.time() - t0) * 1000), 0, "")
    except Exception as e:
        return (name, type(e).__name__, int((time.time() - t0) * 1000), 0, "")

    low = html.lower()
    hint = ""
    if "cloudflare" in low or "attention required" in low or "cf-error" in low:
        hint = "CF拦截"
    elif "验证码" in html or "captcha" in low:
        hint = "验证码"
    has_kw = KEY in html
    return (name, f"OK {status}" + ("/" + hint if hint else ""), cost, len(html), ("命中关键词" if has_kw else "无关键词"))


srcs = json.load(open(SRC, encoding="utf-8"))
targets = [s for s in srcs if s.get("enabled")]
print(f"探测 {len(targets)} 个默认启用源，关键词「{KEY}」\n")
with ThreadPoolExecutor(max_workers=8) as ex:
    results = list(ex.map(probe, targets))

ok = 0
for name, st, cost, size, extra in results:
    good = st.startswith("OK") and size > 500
    ok += 1 if good else 0
    print(f"{'✓' if good else '✗'} {name:<14} {st:<18} {cost:>6}ms  {size:>7}B  {extra}")
print(f"\n可用: {ok}/{len(results)}")
