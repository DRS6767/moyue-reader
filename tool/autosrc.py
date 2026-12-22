"""给「没有书源规则」的小说站自动配一条源。

背景：公开 Legado 合集里 800 多个新站，真正能用的只有 26 条 —— 多数是
漫画源、只有发现页（没有 searchUrl）、或者规则里塞了 `@js`。这些站本身
未必不能用，只是没人给它们写过纯 CSS 规则。

所以这里反过来做：拿域名自己试
  1. 首页活着、看起来是中文小说站；
  2. 逐个试常见搜索入口（杰奇系 GBK / WordPress ?s= / /search.php?q= …）；
  3. 命中后从书页里挑「章节链接最多的那个选择器」当目录规则，
     再抓第一章正文，挑「文字最多的那个容器」当正文规则；
  4. 产出标准 BookSource JSON，交给 App 的引擎再验一遍。

用法：
    python tool/autosrc.py tool/candidates.json tool/auto_sources.json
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
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36')
KEY = '诡秘之主'
# 试的顺序按「国内小说站出现频率」排，命中就停。
TEMPLATES = [
    ('/modules/article/search.php?searchkey=%s', 'gbk'),
    ('/modules/article/search.php?searchkey=%s', 'utf8'),
    ('/search.php?keyword=%s', 'utf8'),
    ('/search.php?q=%s', 'utf8'),
    ('/search.php?searchkey=%s', 'utf8'),
    ('/s?q=%s', 'utf8'),
    ('/search?q=%s', 'utf8'),
    ('/search?keyword=%s', 'utf8'),
    ('/?s=%s', 'utf8'),
    ('/search/{}', 'raw'),
]
TOC_SELECTORS = [
    '#list dd a', '.listmain dd a', '#chapterlist a', '.chapter-list a',
    '.catalog a', '.book_list a', '#play_0 a', 'dl dd a', '#chapterList a',
    '.list-chapter a', '.dirlist a', 'dd a',
]
CONTENT_SELECTORS = [
    '#content', '#chaptercontent', '#txtContent', '#booktext', '.content',
    '.read-content', '#article', 'article', '#nr1', '#BookText',
]


# 本机的 http_proxy 对站外一律 502，探测必须直连，否则每条源都假死。
_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def fetch(url, timeout=8, referer=None):
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,*/*',
        **({'Referer': referer} if referer else {}),
    })
    try:
        with _OPENER.open(req, timeout=timeout) as r:
            raw = r.read(1_600_000)
            enc = 'utf-8'
            ct = r.headers.get('Content-Type', '')
            if 'gbk' in ct.lower() or 'gb2312' in ct.lower():
                enc = 'gbk'
            else:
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


def enc_key(kind):
    if kind == 'gbk':
        return urllib.parse.quote(KEY.encode('gbk', 'ignore'))
    if kind == 'raw':
        return KEY
    return urllib.parse.quote(KEY)


def looks_novel_site(html):
    return any(w in html for w in ('小说', '章节', '章节列表', '阅读'))


def chapter_links(html, base):
    """粗筛「章节链接」：文字里带 章/回/节/话，或 URL 里带数字。"""
    out = []
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        href, label = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        label = unescape(label).strip()
        if not label or len(label) > 60:
            continue
        if re.search(r'(第?\s*\d+\s*[章回节話话]|[序楔]子|序章|番外|最新章节)', label) \
                or re.search(r'\d{2,}\.html', href):
            out.append((href, label))
    return out


def pick_toc(html, base):
    """返回 (selector, [(href,label)]) —— 挑章节链接最多的那个容器。"""
    best = ('', [])
    for sel in TOC_SELECTORS:
        # 极简版：只按 id/class 粗匹配容器，统计容器内的 <a>
        m = re.search(
            r'<(?:div|dl|ul|section)[^>]*(?:id|class)=["\'][^"\']*'
            + re.escape(sel.split()[0].lstrip('#.'))
            + r'[^"\']*["\'][^>]*>(.*?)</(?:div|dl|ul|section)>',
            html, re.S | re.I)
        if not m:
            continue
        links = chapter_links(m.group(1), base)
        if len(links) > len(best[1]):
            best = (sel, links)
    if len(best[1]) < 20:
        links = chapter_links(html, base)
        if len(links) > len(best[1]):
            best = ('', links)
    return best


def text_len(html, sel):
    m = re.search(
        r'<[^>]+(?:id|class)=["\'][^"\']*' + re.escape(sel.lstrip('#.'))
        + r'[^"\']*["\'][^>]*>(.*?)</(?:div|article|section|p|td)>',
        html, re.S | re.I)
    if not m:
        return 0
    body = re.sub(r'<script.*?</script>', '', m.group(1), flags=re.S | re.I)
    body = re.sub(r'<[^>]+>', '', body)
    return len(re.sub(r'\s+', '', unescape(body)))


def probe_host(host):
    scheme = 'https'
    home, code, html = fetch(f'{scheme}://{host}/')
    if not html or code >= 400:
        scheme = 'http'
        home, code, html = fetch(f'http://{host}/')
    if not html or code >= 400 or not looks_novel_site(html):
        return None

    base_root = f'{scheme}://{host}'
    # --- 搜索 ---
    book_html = ''
    used = ''
    for tpl, kind in TEMPLATES:
        u = base_root + (tpl.format(enc_key(kind)) if '{}' in tpl
                         else tpl % enc_key(kind))
        landed, st, body = fetch(u)
        if not body or st >= 400:
            continue
        if KEY not in body and KEY not in landed:
            continue
        book_html, used = body, u
        break
    if not book_html:
        return None

    # --- 目录 ---
    toc_url = used
    m = re.search(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>\s*(?:查看完整目录|完整目录|章节目录|目录|全部章节)',
                  book_html)
    if m:
        cand = urllib.parse.urljoin(used, unescape(m.group(1)))
        _, st, body = fetch(cand, referer=used)
        if body and st < 400 and len(chapter_links(body, cand)) >= 20:
            toc_url, book_html = cand, body
    sel, links = pick_toc(book_html, toc_url)
    if len(links) < 20:
        return None

    # --- 正文 ---
    first = urllib.parse.urljoin(toc_url, unescape(links[0][0]))
    _, st, ch = fetch(first, referer=toc_url)
    if not ch:
        return None
    best, best_len = '', 0
    for sel in CONTENT_SELECTORS:
        n = text_len(ch, sel)
        if n > best_len:
            best, best_len = sel, n
    if best_len < 300:
        return None

    name = host.lstrip('www.')
    return {
        'bookSourceName': f'{name} · 自动配源',
        'bookSourceUrl': base_root,
        'bookSourceGroup': '实网自动配源 · 可搜可扒',
        'bookSourceType': 0,
        'enabled': True,
        'searchUrl': used,
        'ruleSearch': {'bookList': '', 'name': '', 'bookUrl': ''},
        'ruleToc': {'chapterList': sel or 'a', 'chapterName': 'text',
                    'chapterUrl': 'href'},
        'ruleContent': {'content': f'{best}@html'},
        '_probe': {'chapters': len(links), 'chars': best_len, 'tocUrl': toc_url},
    }


def main(argv):
    hosts = sorted(json.load(io.open(argv[1], encoding='utf-8')).keys())
    out, lock = [], threading.Lock()
    done = 0
    with ThreadPoolExecutor(max_workers=32) as ex:
        futs = {ex.submit(probe_host, h): h for h in hosts}
        for f in as_completed(futs):
            done += 1
            r = f.result()
            if r:
                with lock:
                    out.append(r)
                print(f'[{done}/{len(hosts)}] OK {futs[f]}  '
                      f'{r["_probe"]["chapters"]} 章 / {r["_probe"]["chars"]} 字',
                      flush=True)
            elif done % 25 == 0:
                print(f'[{done}/{len(hosts)}] 命中 {len(out)}', flush=True)
    json.dump(out, io.open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False)
    print('done', len(out), '/', len(hosts))


if __name__ == '__main__':
    main(sys.argv)
