# -*- coding: utf-8 -*-
"""小说站自动配源 v5：首页 → 真目录（真容器）→ 书名 → 验搜索 → 反推 bookList。

和 v4 的差别只有一处，但那是根：v4 的 `pick_toc` 拿 TOC_SELECTORS 的首段当
关键词去页面上找块，找到了却把**模板串**写进规则（`#list dd a`）。页面上没有
`#list`，App 拿去选就是 0 章。v5 一律走 `toc_probe`，选择器是从 HTML 反推的
真容器，并且必须**第二本书页也复验**才认。

流程：
  1. 首页 → 挑几条像书页的链接；
  2. 每页反推目录容器；章数 <30 的丢掉；
  3. 章数最多的那页当「本品」；书名从 #info h1 / h1 取；
  4. 拿书名去搜（表单 + 常见路径，GBK / UTF-8 都试）；
  5. 搜到了 → 反推 bookList（真容器），这站可搜可扒；
     搜不到 → 只记目录页地址，这站只能扒；
  6. 第一章抓正文，挑字符最多的容器当正文规则。
"""
import io
import json
import os
import re
import sys
import threading
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from html import unescape

import net_get as N
import toc_probe

ROOT = os.path.dirname(os.path.abspath(__file__))

FALLBACK = [
    '/modules/article/search.php?searchkey={gbk}',
    '/modules/article/search.php?searchkey={utf8}',
    '/search.php?keyword={utf8}',
    '/search.php?q={utf8}',
    '/search.php?searchkey={utf8}',
    '/search.php?key={utf8}',
    '/search.php?keyword={gbk}',
    '/search.php?searchkey={gbk}',
    '/?s={utf8}',
    '/search/{utf8}',
    '/s?q={utf8}',
]
CONTENT_SELECTORS = [
    '#content', '#chaptercontent', '#txtContent', '#booktext', '#BookText',
    '#nr1', '#article', '#htmlContent', '.content', '.read-content',
    '.chapter-content', 'article', '.text', '#booktxt', '.showtxt',
    '#chapterContent', '.yd_text2', '#TXT', '#chapterContent',
]
# 明显不是书页的入口
NOISE_URL = re.compile(
    r'(sort|rank|topall|top/|/full|/news|user|register|getpass|pay|author|'
    r'login|/cart|/search|javascript|\.(css|js|jpg|png|gif|zip|apk))', re.I)
BOOKISH = re.compile(r'/\d+(\.html?)?/?$|[./]\d{3,}|/\d+_\d+|/book/?\d|/xs\d+')
TITLE_TAG = re.compile(r'<title[^>]*>(.*?)</title>', re.S | re.I)


def q(key, kind):
    if kind == 'gbk':
        return urllib.parse.quote(key.encode('gbk', 'ignore'))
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
            if re.search(r'(search|key|word|wd|q|kw|query|title|name|book|text|'
                         r'sousuo|ss)', nm.group(1), re.I):
                fields.append(nm.group(1))
        if fields:
            out.append((action, method, fields))
    return out


def looks_novel(html):
    return any(w in html for w in ('小说', '章节', '阅读', '目录', '全文'))


def book_name(html):
    for pat in (
        r'<div[^>]+id=["\']info["\'][^>]*>.*?<h1[^>]*>([^<]{2,40})</h1>',
        r'<h1[^>]*>([^<]{2,40})</h1>',
        r'<meta[^>]+property=["\']og:novel:book_name["\'][^>]+'
        r'content=["\']([^"\']{2,40})',
        r'<div[^>]+class=["\'][^"\']*(?:bookname|book-name|title)'
        r'[^"\']*["\'][^>]*>.*?<h1[^>]*>([^<]{2,40})</h1>',
    ):
        m = re.search(pat, html, re.S | re.I)
        if not m:
            continue
        t = unescape(re.sub(r'<[^>]+>', '', m.group(1))).strip()
        t = re.sub(r'\s+', ' ', t)
        if 2 <= len(t) <= 40 and not re.search(r'[章节]\s*\d', t):
            return t
    return ''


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


def _hit_in_links(html, title):
    """书名有没有真的出现在某条链接的文字里。

    不能只判 `title in body` —— 搜索页会把关键词回显在搜索框里（`value="书名"`），
    结果是空页也会「通过」，于是错误的编码/错误的接口被当成可用入口写进规则。
    """
    want = re.sub(r'\s+', '', title)
    if not want:
        return False
    for _p, href, text, _a in toc_probe.scan(html):
        if not href:
            continue
        t = re.sub(r'\s+', '', text)
        if not t:
            continue
        if want in t or (len(t) >= 4 and t in want and len(t) >= len(want) - 4):
            return True
    return False


def try_search(home, base, root, title):
    """拿书名去搜。返回 (url, kind, 落地页, 结果页) 或 None。

    **UTF-8 全场优先**，GBK 只当兜底。本站实测（zzxx / njxhds / ranwen /
    sypvm）四个站用 `?s=` + UTF-8 搜中文书名全都命中；同一个接口换成 GBK
    也「不报错」，回一页列表，但里面没有这本书。先试 GBK 就会把
    `?s={{keyGBK}}` 写死，之后搜试金石一律 0 本 —— 那不是站不能搜，是入口
    给错了编码。
    """
    tries = []
    for action, method, fields in forms(home, base):
        if method == 'post':
            tries.append(('POST', action, {k: title for k in fields}, 'post'))
        else:
            qs = urllib.parse.urlencode({k: title for k in fields})
            tries.append(('GET', action + ('&' if '?' in action else '?') + qs,
                          None, 'form'))
    # 每个模板只保留它自己带的那个编码；先排 UTF-8 的，再排 GBK 的。
    for kind in ('utf8', 'gbk'):
        for tpl in FALLBACK:
            if '{' + kind + '}' not in tpl:
                continue
            u = root + tpl.replace('{' + kind + '}', q(title, kind))
            tries.append(('GET', u, None, kind))

    for method, url, data, kind in tries[:30]:
        try:
            body = N.get(url, data=data)
        except Exception:
            continue
        if not body:
            continue
        if _hit_in_links(body, title):
            return url, kind, url, body
    return None


def guess_booklist(html, title):
    """从结果页反推 bookList：覆盖书目链接最多的具名容器。"""
    links = [(p, h, t, a) for p, h, t, a in toc_probe.scan(html)
             if h and 1 <= len(t.strip()) <= 40
             and not t.strip().startswith(('下一页', '上一页', '尾页', '首页'))
             and BOOKISH.search(urllib.parse.urlparse(h).path or h)]
    if not links:
        return ''
    want = re.sub(r'\s+', '', title)
    score = {}
    for _p, _h, t, anc in links:
        for depth, (_tag, s) in enumerate(reversed(anc)):
            if not s:
                continue
            score[(s, depth)] = score.get((s, depth), 0) + 1
    ranked = sorted(score.items(), key=lambda kv: (-kv[1], kv[0][1]))
    for (sel, _d), n in ranked:
        hit = any(
            sel in [s for _t, s in anc] and
            (want in re.sub(r'\s+', '', t) or
             (len(re.sub(r'\s+', '', t)) >= 4 and re.sub(r'\s+', '', t) in want))
            for _p, _h, t, anc in links
        )
        if hit and 1 <= n <= 200:
            return sel + ' a'
    return ''


def probe(host):
    root = home = base = ''
    for scheme in ('https', 'http'):
        r = f'{scheme}://{host}'
        try:
            html = N.get(r + '/')
        except Exception:
            html = ''
        if html and looks_novel(html):
            root, home, base = r, html, r + '/'
            break
    if not home:
        return None

    # 首页挑候选书页
    cands, seen = [], set()
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>', home, re.I):
        u = urllib.parse.urljoin(base, unescape(m.group(1)))
        if not u.startswith(root) or u in seen or NOISE_URL.search(u):
            continue
        if not BOOKISH.search(urllib.parse.urlparse(u).path):
            continue
        seen.add(u)
        cands.insert(0, u)
        if len(cands) >= 20:
            break
    if not cands:
        return None

    # 多探几页，取章数最多的
    toc_url = sel = ''
    nchap = 0
    toc_html = ''
    queue = list(cands[:8])
    tried = set()
    # 分类页（/fenlei/1/1/）挖进去还有一层书页，光看首页挑不出来。
    # 探到「有目录」就收；探不到就当它是分类页，从里面再挑一轮书页。
    while queue and len(tried) < 24:
        u = queue.pop(0)
        if u in tried:
            continue
        tried.add(u)
        try:
            html = N.get(u)
        except Exception:
            continue
        if not html:
            continue
        s, _nl, nc, _top = toc_probe.pick(html)
        if s and nc > nchap:
            toc_url, sel, nchap, toc_html = u, s, nc, html
            if nchap >= 800:
                break
        if nc < 30:
            # 不是目录页：把这一页里的书页链接塞进队列
            added = 0
            for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>',
                                 html, re.I):
                v = urllib.parse.urljoin(u, unescape(m.group(1)))
                if v in tried or v in queue or not v.startswith(root):
                    continue
                if NOISE_URL.search(v):
                    continue
                if not BOOKISH.search(urllib.parse.urlparse(v).path):
                    continue
                queue.append(v)
                added += 1
                if added >= 6:
                    break
    if not toc_url or nchap < 30:
        return None

    # 选择器必须是「容器 a」，不能只剩容器名：App 取的是链接（chapterUrl=href），
    # 只给 `.chapters` 会选到容器本身，href 为空，目录长度 0。
    if not re.search(r'\ba$|\*/?\s*a$', sel.strip()):
        sel = sel.strip() + ' a'

    title = book_name(toc_html)
    if title:
        # 「夜无疆 最新章节更新列表」这类是从 <title> 扒来的，剃掉尾巴才是书名
        title = re.split(r'\s*(?:最新章节|全文阅读|无弹窗|免费阅读|'
                         r'最新章节列表|最新章节更新列表)\s*', title)[0].strip()
    hit = try_search(home, base, root, title) if title else None

    search_ph, group = '', '实网自动配源 · 只能扒'
    rule_search = {'bookList': '', 'name': '', 'bookUrl': ''}
    if hit:
        used, kind, landed, res_html = hit
        # try_search 拼 URL 时用的是 `{gbk}` / `{utf8}` 两个占位符；写进规则要
        # 换成 App 认识的那两个（{{keyGBK}} / {{key}}）。上一版直接 replace 了
        # 编码后的关键词，却没处理占位符本身，搜出来的 searchUrl 里留着
        # `{utf8}` —— App 发出去就是一串花括号。
        ph = '{{keyGBK}}' if kind == 'gbk' else '{{key}}'
        search_ph = used.replace('{gbk}', ph).replace('{utf8}', ph)
        search_ph = search_ph.replace(q(title, kind), ph)
        group = '实网自动配源 · 可搜可扒'
        bl = guess_booklist(res_html, title)
        if bl:
            rule_search = {'bookList': bl, 'name': 'text', 'bookUrl': 'href'}

    # 第一章正文
    links = toc_probe.scan(toc_html)
    chaps = [x for x in links if x[1] and toc_probe.CHAP.search(x[2])]
    if not chaps:
        return None
    first = urllib.parse.urljoin(toc_url, chaps[0][1])
    try:
        ch = N.get(first)
    except Exception:
        return None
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
        'bookSourceGroup': group,
        'bookSourceType': 0,
        'enabled': True,
        'searchUrl': search_ph,
        'ruleSearch': rule_search,
        'ruleToc': {'chapterList': sel or 'a', 'chapterName': 'text',
                    'chapterUrl': 'href'},
        'ruleContent': {'content': f'{picked}@html'},
        '_probe': {'sample': title, 'chapters': nchap, 'chars': n,
                   'tocUrl': toc_url, 'searchable': bool(search_ph)},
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
                      f'{p["chapters"]}章/{p["chars"]}字 '
                      f'{"可搜" if p["searchable"] else "只扒"}', flush=True)
            elif done % 40 == 0:
                print(f'[{done}/{len(hosts)}] 命中 {len(out)}', flush=True)
    json.dump(out, io.open(argv[2], 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    n = sum(1 for x in out if x['_probe']['searchable'])
    print(f'done {len(out)}/{len(hosts)}，其中可搜 {n}')


if __name__ == '__main__':
    main(sys.argv)