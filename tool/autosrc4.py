"""小说站自动配源 v4：从「目录页」反推书名，再验搜索。

前三版的路都走不通，原因一样：拿一本**站点未必收录**的书当关键词。
  v1 模板套域名            → 818 站只中 1 个
  v2 读表单搜「诡秘之主」   → 站上没这本，判定「不能搜」
  v3 从首页挑书再搜         → 首页挂的是「最新章节」，标题取成了章节名

v4 的顺序：
  1. 首页 → 找一条像章节页的链接 → 上抛一级拿它的目录页；
  2. 目录页上章数 ≥30 就是真目录 → 书名从 `#info h1` / `h1` / `title` 取；
  3. **用这个书名去搜**（表单 / 常见路径 / GBK 与 UTF-8 两种编码）；
     搜到 → 这站能搜；搜不到 → 也记下来，走「给目录页地址」的扒书路径；
  4. 第一章抓正文，挑字符最多的容器当正文规则。

产出：
  · `search` 非空的源 = 能搜；
  · `search` 为空的源 = 只能扒（scrape_book 给 toc_url），单独成组。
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
    '/search/{raw}',
    '/so/{raw}/1',
]

TOC_SELECTORS = [
    '#list dd a', '.listmain dd a', 'dl dd a', 'dd a',
    '#chapterlist a', '#chapterList a', '.chapter-list a',
    '.catalog a', '.catalog-grid a', '.book_list a', '.list-chapter a',
    '.dirlist a', '.section-list a', '.mulu a', '.chapters a',
    'ul.chapter a', '#play_0 a', '.read a', '.volume a', '.listmain a',
]
CONTENT_SELECTORS = [
    '#content', '#chaptercontent', '#txtContent', '#booktext', '#BookText',
    '#nr1', '#article', '#htmlContent', '.content', '.read-content',
    '.chapter-content', 'article', '.text', '#booktxt', '.showtxt',
    '#chapterContent', '.yd_text2', '#TXT',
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
            # gzip / deflate：不自己解就会拿到一堆二进制，looks_novel 全 false
            # （yeudusk / 95dushu 首页就是这样被判死的）。
            ce = (r.headers.get('Content-Encoding') or '').lower()
            if 'gzip' in ce:
                import gzip
                try:
                    raw = gzip.decompress(raw)
                except Exception:
                    pass
            elif 'deflate' in ce:
                try:
                    import zlib
                    raw = zlib.decompress(raw, -zlib.MAX_WBITS)
                except Exception:
                    pass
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
                         r'sousuo|ss|keyword)', name, re.I):
                val = re.search(r'value\s*=\s*["\']([^"\']*)["\']', tag, re.I)
                fields.append((name, unescape(val.group(1)) if val else ''))
        if fields:
            out.append((action, method, fields))
    return out


def looks_novel(html):
    return any(w in html for w in ('小说', '章节', '阅读', '目录', '全文'))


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
        if len(best[1]) >= 300:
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


def book_name(html):
    """从目录页取书名。别用 <title>（常是站名+分卷）。"""
    for pat in (r'<div[^>]+id=["\']info["\'][^>]*>.*?<h1[^>]*>([^<]{2,40})</h1>',
                r'<h1[^>]*>([^<]{2,40})</h1>',
                r'<meta[^>]+property=["\']og:novel:book_name["\'][^>]+'
                r'content=["\']([^"\']{2,40})',
                r'<div[^>]+class=["\'][^"\']*(?:bookname|book-name|title)'
                r'[^"\']*["\'][^>]*>.*?<h1[^>]*>([^<]{2,40})</h1>'):
        m = re.search(pat, html, re.S | re.I)
        if m:
            t = unescape(re.sub(r'<[^>]+>', '', m.group(1))).strip()
            t = re.sub(r'\s+', ' ', t)
            if 2 <= len(t) <= 40 and not re.search(r'[章节]\s*\d', t):
                return t
    return ''


def catalog_of(url, html, base):
    """在 html 里找一个真目录；找不到就顺着「目录」链接、再试上一级。"""
    sel, links = pick_toc(html, base)
    if len(links) >= 30:
        return base, sel, links, html

    # 章节页上常挂一个「目录 / 回目录 / 章节目录」的链接 —— 跟着它走，
    # 比按 URL 猜上一级可靠（kxdsw 的目录是 `/xs303618.html`，不是父目录）。
    #   链接文字里常夹控制字符（kxdsw 的「目录」实际是 `目\x07录`），所以先
    #   把非汉字去掉再比，别用带 \s* 的正则硬套。
    toc_words = {'目录', '回目录', '章节目录', '查看目录', '全部章节', '章节列表'}
    for m in re.finditer(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>(.*?)</a>',
                         html, re.S | re.I):
        raw = unescape(re.sub(r'<[^>]+>', '', m.group(2)))
        if re.sub(r'[^\u4e00-\u9fff]', '', raw) not in toc_words:
            continue
        cand = urllib.parse.urljoin(base, unescape(m.group(1)))
        landed, st, body = fetch(cand, referer=base)
        if body and st < 400:
            sel2, links2 = pick_toc(body, landed or cand)
            if len(links2) >= 30:
                return (landed or cand), sel2, links2, body
    # 上抛一级：/0_13/157336.html → /0_13/
    # 判据看 **path 段数**，别看整串斜杠数 —— `https://` 自带两个斜杠，
    # 拿总量比永远相等，一级也抛不出去（v4 第一版就是这样全灭的）。
    u = urllib.parse.urlsplit(url)
    segs = [x for x in u.path.split('/') if x]
    if len(segs) >= 2:
        parent = '/'.join(segs[:-1])
        guess = urllib.parse.urlunsplit(
            (u.scheme, u.netloc, f'/{parent}/', '', ''))
        landed, st, body = fetch(guess, referer=base)
        if body and st < 400:
            sel2, links2 = pick_toc(body, landed or guess)
            if len(links2) >= 30:
                return (landed or guess), sel2, links2, body
    return '', '', [], ''


RESULT_SELECTORS = [
    '#list dd a', '.listmain dd a', 'dl dd a', 'dd a',
    '.result-list a', '.result-item a', '.search-list a', '.book-list a',
    '.novelslist a', '.hot_sale a', '.bookbox a', '.book-item a',
    '.module-item a', '.item a', 'li a', 'tr a', 'a'
]


def _links_under(html, sel):
    """按极简 CSS（只支持 `tag` / `.cls` / `#id` 单层 + 末尾 a）取链接。"""
    parts = sel.split()
    tag = parts[0]
    if tag.startswith('.'):
        pat = r'<[a-z]+[^>]*class=["\'][^"\']*' + re.escape(tag[1:]) + r'[^"\']*["\']'
    elif tag.startswith('#'):
        pat = r'<[a-z]+[^>]*id=["\']' + re.escape(tag[1:]) + r'["\']'
    else:
        pat = r'<' + re.escape(tag) + r'[^>]*'
    out = []
    # 取**全部**匹配块，不是只看第一个：`li a` 这种选择器每个 <li> 只框住
    # 一条链接，只取首个就等于只认第一条结果。
    for m in re.finditer(pat + r'[^>]*>(.*?)</(?:'
                         + re.escape(tag.lstrip('.#'))
                         + r'|div|dl|ul|tbody|ol)>', html, re.S | re.I):
        block = m.group(1)
        for a in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>(.*?)</a>',
                             block, re.S | re.I):
            label = unescape(re.sub(r'<[^>]+>', '', a.group(2))).strip()
            if 1 <= len(label) <= 40:
                out.append((a.group(1), label))
    return out


def guess_booklist(html, base, title):
    """从搜索结果页反推 bookList 选择器：谁的条目里框住了这本书，就是它。"""
    want = re.sub(r'\s+', '', title)[:6]
    if not want:
        return ''
    # 判据：这个选择器框住的链接里**有没有**这本书（要扫全部条目 —— kxdsw 的
    # 命中在 251 条里的第 146 条，只看前 60 条永远找不到）。
    # 多条选择器都命中时取**链接最少**的那个：条目越少，混进来的导航/推荐越少，
    # 搜索结果列表的纯度越高。
    best, best_n = '', 10 ** 9
    for sel in RESULT_SELECTORS:
        links = _links_under(html, sel)
        if not links:
            continue
        if not any(want in re.sub(r'\s+', '', lab) for _h, lab in links[:400]):
            continue
        if len(links) < best_n:
            best, best_n = sel, len(links)
    return best


def try_search(root, home, base, title):
    tries = []
    for action, method, fields in forms(home, base):
        if method == 'post':
            tries.append(('POST', action, {k: title for k, _ in fields}, 'post'))
        else:
            qs = urllib.parse.urlencode({k: title for k, _ in fields})
            tries.append(('GET', action + ('&' if '?' in action else '?') + qs,
                          None, 'form'))
    for tpl in FALLBACK:
        tries.append(('GET', root + tpl.replace('{gbk}', q(title, 'gbk'))
                      .replace('{utf8}', q(title, 'utf8'))
                      .replace('{raw}', q(title, 'raw')), None, 'tpl'))

    probe = title[:5]
    for method, url, data, kind in tries[:16]:
        landed, st, body = fetch(url, data=data, referer=base)
        if not body or st >= 400:
            continue
        if probe in body:
            return url, kind, landed or url, body
    return None


def probe(host):
    root = home = base = ''
    for scheme in ('https', 'http'):
        r = f'{scheme}://{host}'
        landed, st, html = fetch(r + '/')
        if html and st < 400 and looks_novel(html):
            root, home, base = r, html, (landed or r + '/')
            break
    if not home:
        return None
    # 很多站的裸域会跳到另一个域名（liudatxt.com → txtshuku.info、
    # yuedsk.com → yeudusk.com）。基准域必须跟着**落地页**改，否则首页上
    # 的每条链接都被 `startswith(root)` 判成站外，一条候选都取不到。
    if base:
        u = urllib.parse.urlsplit(base)
        if u.netloc:
            root = f'{u.scheme}://{u.netloc}'

    # 从首页挑候选：章节页 / 目录页 / 书页
    cands, seen = [], set()
    for m in re.finditer(r'<a[^>]+href=["\']([^"\'#]+)["\'][^>]*>', home, re.I):
        url = urllib.parse.urljoin(base, unescape(m.group(1)))
        if not url.startswith(root) or url in seen:
            continue
        if re.search(r'\.(css|js|jpg|png|gif|zip|apk)(\?|$)', url, re.I):
            continue
        seen.add(url)
        # 明显不是书/章节的入口先剔掉，别浪费请求槽位。
        if re.search(r'(sort|rank|topall|top/|/full|/news|user|register|getpass|'
                     r'pay|author|login|/cart|/search|javascript)', url, re.I):
            continue
        # 带数字尾巴的都算候选：
        #   /0_13/157336.html   /xs303618.html   /book/160947/
        #   /html/510/510881/   /xs/303618/1317491.html
        if re.search(r'/\d+(\.html?)?/?$|[./]\d{3,}', url):
            cands.insert(0, url)
        if len(cands) >= 20:
            break


    # 多探几个候选，取**章数最多的**那个目录：只取第一个命中的常常只是
    # 分卷目录（byesky 的 466 章 vs 全书 1536 章就是这么丢的）。
    toc_url, sel, links, toc_html = '', '', [], ''
    for url in cands[:8]:
        _l, st, html = fetch(url, referer=base)
        if not html or st >= 400:
            continue
        got = catalog_of(url, html, _l or url)
        if got[0] and len(got[2]) > len(links):
            toc_url, sel, links, toc_html = got
        # 已经拿到几百章，基本就是全书目录了，别再花请求
        if len(links) >= 800:
            break
    if not toc_url:
        return None

    title = book_name(toc_html)
    hit = try_search(root, home, base, title) if title else None

    search_ph, group = '', '实网自动配源 · 只能按目录页扒'
    rule_search = {'bookList': '', 'name': '', 'bookUrl': ''}
    if hit is not None:
        used, kind, landed, res_html = hit
        # 占位符必须是 App 认识的那两个：{{keyGBK}} / {{key}}。
        ph = '{{keyGBK}}' if kind == 'gbk' else '{{key}}'
        search_ph = used.replace(q(title, kind), ph)
        group = '实网自动配源 · 可搜可扒'
        # 结果列表的条目规则必须一起生成：App 的搜索没有 JS，`bookList` 空着
        # 就只能靠「命中即跳转」的落地页兜底 —— 而多数站的搜索结果是一页
        # 列表，落地页不是书页，于是明明能搜也永远返回 0 本。
        listSel = guess_booklist(res_html, landed, title)
        if listSel:
            rule_search = {'bookList': listSel, 'name': 'text',
                           'bookUrl': 'href'}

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
        'bookSourceGroup': group,
        'bookSourceType': 0,
        'enabled': True,
        'searchUrl': search_ph,
        'ruleSearch': rule_search,
        'ruleToc': {'chapterList': sel or 'a', 'chapterName': 'text',
                    'chapterUrl': 'href'},
        'ruleContent': {'content': f'{picked}@html'},
        '_probe': {'sample': title, 'chapters': len(links), 'chars': n,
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
                flag = '可搜' if p['searchable'] else '只扒'
                print(f'[{done}/{len(hosts)}] OK {futs[f]} 《{p["sample"]}》 '
                      f'{p["chapters"]}章/{p["chars"]}字 {flag}', flush=True)
            elif done % 40 == 0:
                print(f'[{done}/{len(hosts)}] 命中 {len(out)}', flush=True)
    json.dump(out, io.open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False)
    n = sum(1 for x in out if x['_probe']['searchable'])
    print(f'done {len(out)}/{len(hosts)}，其中可搜 {n}')


if __name__ == '__main__':
    main(sys.argv)