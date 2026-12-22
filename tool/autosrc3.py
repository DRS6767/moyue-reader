"""给小说站自动配源 v3：用「站点自己的书」当关键词。

v1 拿模板套域名 → 818 站只中 1 个。
v2 读表单去搜 → 好一点，但用「诡秘之主」这种**站点未必收录**的书当关键词，
    搜不到就误判成「这站不能搜」。xiaoxiaoshuo8 就是因为没收诡秘之主被判死的。

v3 把顺序反过来：
  1. 首页 → 挑一条像书页的链接 → 打开 → 拿到这本书的真名（它就是这站有的书）；
  2. 拿这个书名去搜（表单 → 兜底路径），搜到就说明这站能搜；
  3. 再顺着目录、第一章把规则补齐。

这样「能不能搜」和「收不收某本书」解耦：站点只收冷门书也能被认出来。

产出仍然带 `{keygbk}` / `{keyutf8}` 占位符的 searchUrl，交给 App 现填。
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
_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))

FALLBACK = [
    ('/modules/article/search.php?searchkey={keygbk}', 'gbk'),
    ('/modules/article/search.php?searchkey={keyutf8}', 'utf8'),
    ('/search.php?keyword={keyutf8}', 'utf8'),
    ('/search.php?q={keyutf8}', 'utf8'),
    ('/search.php?searchkey={keyutf8}', 'utf8'),
    ('/search.php?key={keyutf8}', 'utf8'),
    ('/s?q={keyutf8}', 'utf8'),
    ('/search?q={keyutf8}', 'utf8'),
    ('/search?keyword={keyutf8}', 'utf8'),
    ('/?s={keyutf8}', 'utf8'),
    ('/search/{keyraw}', 'utf8'),
    ('/so/{keyraw}/1', 'utf8'),
]

TOC_SELECTORS = [
    '#list dd a', '.listmain dd a', 'dl dd a', 'dd a',
    '#chapterlist a', '#chapterList a', '.chapter-list a',
    '.catalog a', '.catalog-grid a', '.book_list a', '.list-chapter a',
    '.dirlist a', '.section-list a', '.mulu a', '.chapters a',
    'ul.chapter a', '#play_0 a', '.read a', '.volume a',
]
CONTENT_SELECTORS = [
    '#content', '#chaptercontent', '#txtContent', '#booktext', '#BookText',
    '#nr1', '#article', '#htmlContent', '.content', '.read-content',
    '.chapter-content', 'article', '.text', '#booktxt', '.showtxt',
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
                head = raw[:2500].decode('latin-1', 'ignore').lower()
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


def q(key, kind):
    if kind == 'gbk':
        return urllib.parse.quote(key.encode('gbk', 'ignore'))
    if kind == 'raw':
        return key
    return urllib.parse.quote(key)


def forms(html, base):
    out = []
    for m in re.finditer(r'<form\b([^>]*)>(.*?)</form>', html, re.S | re.I):
        attrs, inner = m.group(1), m.group(2)
        action = re.search(r'action\s*=\s*["\']([^"\']*)["\']', attrs, re.I)
        method = re.search(r'method\s*=\s*["\']?([a-z]+)', attrs, re.I)
        action = urllib.parse.urljoin(base, unescape(action.group(1))) if action else base
        method = (method.group(1).lower() if method else 'get')
        fields = []
        for f in re.finditer(r'<(input|select)\b([^>]*)>', inner, re.S | re.I):
            tag = f.group(2) or ''
            nm = re.search(r'name\s*=\s*["\']([^"\']+)["\']', tag, re.I)
            if not nm:
                continue
            name = nm.group(1)
            if re.search(r'(search|key|word|wd|q|kw|query|title|name|book|text|'
                         r'sousuo|ss)', name, re.I):
                val = re.search(r'value\s*=\s*["\']([^"\']*)["\']', tag, re.I)
                fields.append((name, unescape(val.group(1)) if val else ''))
        if fields:
            out.append((action, method, fields))
    return out


def looks_novel(html):
    return any(w in html for w in ('小说', '章节', '阅读', '目录', '全文'))


def book_links(html, base):
    """首页/分类页里像「书」的链接：(url, title)。排除章节页。"""
    out, seen = [], set()
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        href, label = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        label = unescape(label).strip()
        if not (3 <= len(label) <= 20):
            continue
        if re.search(r'(第?\s*\d+\s*[章回节話话]|卷|序章|楔子|番外|最新|更新)', label):
            continue
        url = urllib.parse.urljoin(base, href)
        if url in seen or url.rstrip('/') == base.rstrip('/'):
            continue
        if not re.search(r'/\d{2,}(/\d+)?\.?(html|htm)?$|/[a-z]+/\d{2,}', url):
            continue
        seen.add(url)
        out.append((url, label))
    return out


def book_title(html):
    for pat in (r'<h1[^>]*>([^<]{2,40})</h1>',
                r'<h2[^>]*>([^<]{2,40})</h2>',
                r'<meta[^>]+property=["\']og:novel:book_name["\'][^>]+content=["\']([^"\']+)',
                r'<title>([^<\-_|]{2,40})'):
        m = re.search(pat, html, re.I)
        if m:
            t = unescape(re.sub(r'<[^>]+>', '', m.group(1))).strip()
            t = re.split(r'\s*[-_|]\s*', t)[0].strip()
            if 2 <= len(t) <= 40:
                return t
    return ''


def chapter_links(html, base):
    out, seen = [], set()
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        href, label = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        label = unescape(label).strip()
        if not label or len(label) > 70:
            continue
        url = urllib.parse.urljoin(base, href)
        if url in seen:
            continue
        if re.search(r'(第?\s*\d+\s*[章回节話话]|[序楔]子|序章|番外|正文|終章|终章)', label) \
                or re.search(r'\d{3,}\.(html|htm)', href):
            seen.add(url)
            out.append((url, label))
    return out


def pick_toc(html, base):
    best = ('', [])
    for sel in TOC_SELECTORS:
        token = re.escape(sel.split()[0].lstrip('#.'))
        for m in re.finditer(
                r'<(div|dl|ul|section|tbody|ol)[^>]*(?:id|class)=["\'][^"\']*'
                + token + r'[^"\']*["\'][^>]*>(.*?)</\1>', html, re.S | re.I):
            links = chapter_links(m.group(2), base)
            if len(links) > len(best[1]):
                best = (sel, links)
        if len(best[1]) >= 200:
            break
    return best


def text_len(html, sel):
    token = re.escape(sel.lstrip('#.'))
    best = 0
    for m in re.finditer(
            r'<(div|article|section|td)[^>]*(?:id|class)=["\'][^"\']*'
            + token + r'[^"\']*["\'][^>]*>(.*?)</\1>', html, re.S | re.I):
        body = re.sub(r'<script.*?</script>|<style.*?</style>', '', m.group(2),
                      flags=re.S | re.I)
        body = re.sub(r'<[^>]+>', '', body)
        best = max(best, len(re.sub(r'\s+', '', unescape(body))))
    return best


def try_search(root, home, base, title):
    """返回 (searchUrlWithPlaceholder, landed, html) 或 None。"""
    tries = []
    for action, method, fields in forms(home, base):
        if method == 'post':
            payload = {k: title for k, _ in fields}
            tries.append(('POST', action, payload, 'post'))
        else:
            qs = urllib.parse.urlencode({k: title for k, _ in fields})
            sep = '&' if '?' in action else '?'
            tries.append(('GET', action + sep + qs, None, 'form'))
    for tpl, kind in FALLBACK:
        tries.append(('GET', root + tpl.replace('{keygbk}', q(title, 'gbk'))
                      .replace('{keyutf8}', q(title, 'utf8'))
                      .replace('{keyraw}', q(title, 'raw')), None, kind))

    for method, url, data, kind in tries[:16]:
        landed, st, body = fetch(url, data=data, referer=base)
        if not body or st >= 400:
            continue
        # 判定「搜到了」：结果页里出现这本书（或它的前 6 个字）。
        probe = title[:6]
        if probe not in body:
            continue
        return url, kind, landed or url, body
    return None


def probe(host):
    root, home, base = '', '', ''
    for scheme in ('https', 'http'):
        r = f'{scheme}://{host}'
        landed, st, html = fetch(r + '/')
        if html and st < 400 and looks_novel(html):
            root, home, base = r, html, (landed or r + '/')
            break
    if not home:
        return None

    # 1) 从站里挑一本它真有的书
    title, book_page = '', ''
    for url, _label in book_links(home, base)[:10]:
        _l, st, html = fetch(url, referer=base)
        if not html or st >= 400:
            continue
        t = book_title(html)
        if t and len(t) >= 2:
            title, book_page = t, html
            break
    if not title:
        return None

    # 2) 拿这个书名去搜
    hit = try_search(root, home, base, title)
    if hit is None:
        return None
    used, kind, landed, search_html = hit
    # 搜索地址里把关键词替回占位符
    ph = '{keygbk}' if kind == 'gbk' else '{keyutf8}'
    search_ph = used.replace(q(title, kind), ph)

    # 3) 目录：搜索结果页 / 落地书页 / 首页挑的那本
    bodies = [(landed, search_html), (base, book_page)]
    for url, _label in book_links(search_html, landed)[:4]:
        _l, st, html = fetch(url, referer=landed)
        if html and st < 400:
            bodies.append((_l or url, html))
    best = None
    for url, html in bodies:
        sel, links = pick_toc(html, url)
        if len(links) >= 30 and (best is None or len(links) > len(best[1][1])):
            best = (url, (sel, links))
    if best is None:
        return None
    toc_url, (sel, links) = best

    # 4) 第一章正文
    first = links[0][0]
    _l, st, ch = fetch(first, referer=toc_url)
    if not ch:
        return None
    picked, n = '', 0
    for s in CONTENT_SELECTORS:
        v = text_len(ch, s)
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
        'searchUrl': search_ph,
        'ruleSearch': {'bookList': '', 'name': '', 'bookUrl': ''},
        'ruleToc': {'chapterList': sel or 'a', 'chapterName': 'text',
                    'chapterUrl': 'href'},
        'ruleContent': {'content': f'{picked}@html'},
        '_probe': {'sample': title, 'chapters': len(links), 'chars': n,
                   'tocUrl': toc_url},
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
                p = r['_probe']
                print(f'[{done}/{len(hosts)}] OK {futs[f]} 《{p["sample"]}》 '
                      f'{p["chapters"]}章/{p["chars"]}字', flush=True)
            elif done % 40 == 0:
                print(f'[{done}/{len(hosts)}] 命中 {len(out)}', flush=True)
    json.dump(out, io.open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False)
    print('done', len(out), '/', len(hosts))


if __name__ == '__main__':
    main(sys.argv)