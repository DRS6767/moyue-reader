"""给没有任何书源规则的小说站自动配源（v2：表单驱动）。

v1 只会「拿模板往域名上套」，818 个域名只命中 1 个 —— 因为绝大多数站的
搜索入口既不是杰奇系也不是 WordPress，模板猜不到。v2 换思路：

  1. 抓首页，把页面上**真实存在的** `<form>` 找出来，读出 action / method /
     input 的 name，拼出站方自己要用的那个搜索地址（GET 拼 query，POST 发
     form body）；
  2. 表单拼不出来时，再拿常见路径补一遍（很多站首页没摆搜索框，但
     /search.php 是活的）；
  3. 搜索结果页里挑出「像书的链接」，逐个打开，谁有 ≥20 章目录就是它；
  4. 第一章抓正文，挑字符最多的容器当正文规则；
  5. 产出标准 BookSource，交给 App 自己的引擎再验一遍（test/source_verify）。

用法：
    python tool/autosrc2.py 输入.json 输出.json [关键词]
输入可以是 {host: source} 或 [host, ...]。
"""
import io
import json
import re
import sys
import threading
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from html import unescape

import urllib.request

UA = ('Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36')
KEY = '诡秘之主'

# 本机的 http_proxy 对站外一律 502，探测必须直连。
_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))

# 表单拼不出来时的兜底路径。顺序按「中文小说站出现频率」排。
FALLBACK = [
    '/modules/article/search.php?searchkey={gbk}',
    '/modules/article/search.php?searchkey={utf8}',
    '/search.php?keyword={utf8}',
    '/search.php?q={utf8}',
    '/search.php?searchkey={utf8}',
    '/search.php?key={utf8}',
    '/s?q={utf8}',
    '/search?q={utf8}',
    '/search?keyword={utf8}',
    '/?s={utf8}',
    '/?keyword={utf8}',
    '/search/{raw}',
    '/so/{raw}/1',
]

TOC_SELECTORS = [
    '#list dd a', '.listmain dd a', 'dl dd a', 'dd a',
    '#chapterlist a', '#chapterList a', '.chapter-list a',
    '.catalog a', '.book_list a', '.list-chapter a', '.dirlist a',
    '.section-list a', '.mulu a', '.chapters a', 'ul.chapter a',
    '#play_0 a', '.read a',
]
CONTENT_SELECTORS = [
    '#content', '#chaptercontent', '#txtContent', '#booktext', '#BookText',
    '#nr1', '#article', '#htmlContent', '.content', '.read-content',
    '.chapter-content', 'article', '.text', '#booktxt',
]


def fetch(url, timeout=9, data=None, referer=None):
    headers = {
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
    }
    if referer:
        headers['Referer'] = referer
    body = None
    if data is not None:
        body = urllib.parse.urlencode(data).encode()
        headers['Content-Type'] = 'application/x-www-form-urlencoded'
    req = urllib.request.Request(url, data=body, headers=headers)
    try:
        with _OPENER.open(req, timeout=timeout) as r:
            raw = r.read(1_500_000)
            ct = r.headers.get('Content-Type', '')
            enc = 'gbk' if ('gbk' in ct.lower() or 'gb2312' in ct.lower()) else 'utf-8'
            if enc == 'utf-8':
                head = raw[:2000].decode('latin-1', 'ignore').lower()
                m = re.search(r'charset=["\']?([\w-]+)', head)
                if m and 'gb' in m.group(1).lower():
                    enc = 'gbk'
            try:
                text = raw.decode(enc, 'ignore')
            except Exception:
                text = raw.decode('utf-8', 'ignore')
            return r.geturl(), r.status, text
    except Exception:
        return None, 0, ''


def enc(kind):
    if kind == 'gbk':
        return urllib.parse.quote(KEY.encode('gbk', 'ignore'))
    if kind == 'raw':
        return KEY
    return urllib.parse.quote(KEY)


def forms(html, base):
    """从首页读出真实搜索表单：[(action, method, {name: value})]。"""
    out = []
    for m in re.finditer(r'<form\b([^>]*)>(.*?)</form>', html, re.S | re.I):
        attrs, inner = m.group(1), m.group(2)
        action = re.search(r'action\s*=\s*["\']([^"\']*)["\']', attrs, re.I)
        method = re.search(r'method\s*=\s*["\']?([a-z]+)', attrs, re.I)
        action = urllib.parse.urljoin(base, unescape(action.group(1))) if action else base
        method = (method.group(1).lower() if method else 'get')
        fields = {}
        for f in re.finditer(
                r'<input\b([^>]*)>|<select\b([^>]*)>', inner, re.S | re.I):
            tag = f.group(1) or f.group(2) or ''
            nm = re.search(r'name\s*=\s*["\']([^"\']+)["\']', tag, re.I)
            if not nm:
                continue
            name = nm.group(1)
            if re.search(r'(search|key|word|wd|q|kw|query|title|name|book|text)', name,
                         re.I):
                val = re.search(r'value\s*=\s*["\']([^"\']*)["\']', tag, re.I)
                fields[name] = unescape(val.group(1)) if val else ''
        if fields:
            out.append((action, method, fields))
    return out


def looks_novel(html):
    return any(w in html for w in ('小说', '章节', '阅读', '目录'))


def chapter_links(html, base):
    out = []
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        href, label = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        label = unescape(label).strip()
        if not label or len(label) > 70:
            continue
        if re.search(r'(第?\s*\d+\s*[章回节話话]|[序楔]子|序章|番外|正文)', label) \
                or re.search(r'\d{2,}\.(html|htm)', href):
            out.append((href, label))
    return out


def pick_toc(html, base):
    """返回 (selector, links)：挑章节链接最多的那个已知容器。"""
    best = ('', [])
    for sel in TOC_SELECTORS:
        token = re.escape(sel.split()[0].lstrip('#.'))
        m = re.search(
            r'<(div|dl|ul|section|tbody)[^>]*(?:id|class)=["\'][^"\']*' + token
            + r'[^"\']*["\'][^>]*>(.*?)</\1>', html, re.S | re.I)
        if not m:
            continue
        links = chapter_links(m.group(2), base)
        if len(links) > len(best[1]):
            best = (sel, links)
    return best


def text_of(html, sel):
    token = re.escape(sel.lstrip('#.'))
    m = re.search(
        r'<(div|article|section|td)[^>]*(?:id|class)=["\'][^"\']*' + token
        + r'[^"\']*["\'][^>]*>(.*?)</\1>', html, re.S | re.I)
    if not m:
        return 0
    body = re.sub(r'<script.*?</script>|<style.*?</style>', '', m.group(2),
                  flags=re.S | re.I)
    body = re.sub(r'<[^>]+>', '', body)
    return len(re.sub(r'\s+', '', unescape(body)))


def book_candidates(html, base):
    """搜索结果页里像「一本书」的链接：文字短、地址像书页。"""
    out, seen = [], set()
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        href, label = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        label = unescape(label).strip()
        if not label or len(label) > 30:
            continue
        url = urllib.parse.urljoin(base, href)
        if url in seen:
            continue
        if not re.search(r'/(book|info|xs|novel|txt|b|read|du)/?\d+', url) \
                and not re.search(r'\d{3,}\.?(html|htm)?$', url):
            continue
        seen.add(url)
        out.append((url, label))
    return out[:12]


def probe(host):
    for scheme in ('https', 'http'):
        root = f'{scheme}://{host}'
        landed, st, home = fetch(root + '/')
        if home and st < 400 and looks_novel(home):
            break
    else:
        return None
    base = landed or root + '/'

    # ---- 试搜索：先表单，后兜底路径 ----
    tries = []
    for action, method, fields in forms(home, base):
        if method == 'post':
            payload = dict(fields)
            for k in payload:
                payload[k] = KEY
            tries.append(('POST', action, payload))
        else:
            q = {k: KEY for k in fields}
            tries.append(('GET', action + ('&' if '?' in action else '?')
                          + urllib.parse.urlencode(q), None))
    for tpl in FALLBACK:
        u = root + tpl.replace('{gbk}', enc('gbk')).replace('{utf8}', enc('utf8')) \
            .replace('{raw}', enc('raw'))
        tries.append(('GET', u, None))

    hit = None
    for method, url, data in tries[:14]:
        landed2, st2, body = fetch(url, data=data, referer=base)
        if not body or st2 >= 400:
            continue
        if KEY not in body:
            continue
        hit = (landed2 or url, body)
        break
    if not hit:
        return None
    used, search_html = hit

    # ---- 找目录 ----
    bodies = [(used, search_html)]
    for cand, _label in book_candidates(search_html, used)[:4]:
        l3, s3, b3 = fetch(cand, referer=used)
        if b3 and s3 < 400:
            bodies.append((l3 or cand, b3))
    best = None
    for url, html in bodies:
        sel, links = pick_toc(html, url)
        if len(links) >= 30 and (best is None or len(links) > len(best[1][1])):
            best = (url, (sel, links))
    if best is None:
        return None
    toc_url, (sel, links) = best

    # ---- 第一章正文 ----
    first = urllib.parse.urljoin(toc_url, unescape(links[0][0]))
    l4, s4, ch = fetch(first, referer=toc_url)
    if not ch:
        return None
    picked, n = '', 0
    for s in CONTENT_SELECTORS:
        v = text_of(ch, s)
        if v > n:
            picked, n = s, v
    if n < 400:
        return None

    name = host.lstrip('www.')
    return {
        'bookSourceName': f'{name} · 自动配源',
        'bookSourceUrl': root,
        'bookSourceGroup': '实网自动配源 · 可搜可扒',
        'bookSourceType': 0,
        'enabled': True,
        'searchUrl': used,
        'ruleSearch': {'bookList': '', 'name': '', 'bookUrl': ''},
        'ruleToc': {'chapterList': sel or 'a', 'chapterName': 'text',
                    'chapterUrl': 'href'},
        'ruleContent': {'content': f'{picked}@html'},
        '_probe': {'chapters': len(links), 'chars': n, 'tocUrl': toc_url,
                   'first': links[0][1]},
    }


def main(argv):
    raw = json.load(io.open(argv[1], encoding='utf-8'))
    hosts = sorted(raw.keys()) if isinstance(raw, dict) else sorted(raw)
    out, lock = [], threading.Lock()
    done = 0
    with ThreadPoolExecutor(max_workers=40) as ex:
        futs = {ex.submit(probe, h): h for h in hosts}
        for f in as_completed(futs):
            done += 1
            try:
                r = f.result()
            except Exception:
                r = None
            if r:
                with lock:
                    out.append(r)
                print(f'[{done}/{len(hosts)}] OK {futs[f]} '
                      f'{r["_probe"]["chapters"]}章/{r["_probe"]["chars"]}字 '
                      f'搜索={r["searchUrl"][:70]}', flush=True)
            elif done % 50 == 0:
                print(f'[{done}/{len(hosts)}] 命中 {len(out)}', flush=True)
    json.dump(out, io.open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False)
    print('done', len(out), '/', len(hosts))


if __name__ == '__main__':
    main(sys.argv)