# -*- coding: utf-8 -*-
"""从首页反推真实搜索入口。

上一轮实测暴露出的关键事实：
  100 条「首页能打开、像小说站」的源里，拿包里原有的 searchUrl 去搜，
  81 条直接 404 / 403 —— 首页活着，搜索入口的路径却已经变了。
  这不是站死了，是**搜索地址过期**。

所以不能再拿旧 searchUrl 硬打。要从首页自己找：
  1. 首页的 <form> —— action + 参数名；
  2. 首页里像搜索框的 <input> —— 有些站不用 form，用 JS 提交；
  3. 常见路径逐条试（/search.php / /search/ / /s.php / /?s= ...）。

判据：这个 URL 带上关键词后，页面里**真的出现这本书**（不是回首页）。
只判「有响应」会把首页误认成搜索结果页。
"""
import json
import re
import ssl
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36')

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE
OP = urllib.request.build_opener(
    urllib.request.ProxyHandler({}),
    urllib.request.HTTPSHandler(context=CTX),
)

# 试金石：盗版镜像站收录率最高的几本
KEY = '宿命之环'

FORM = re.compile(r'<form[^>]*>', re.I)
INPUT = re.compile(r'<input[^>]*>', re.I)
ATTR = re.compile(r'([\w:-]+)\s*=\s*["\']([^"\']*)["\']')

# 常见搜索路径。{k} 会被替换成关键词（UTF-8 编码）。
COMMON = [
    '/search.php?keyword={k}',
    '/search.php?searchkey={k}',
    '/search.php?q={k}',
    '/search.php?key={k}',
    '/search/?keyword={k}',
    '/search/?q={k}',
    '/search/?searchkey={k}',
    '/search/{k}',
    '/s.php?q={k}',
    '/s.php?keyword={k}',
    '/s?q={k}',
    '/?s={k}',
    '/?keyword={k}',
    '/index.php?keyword={k}',
    '/modules/article/search.php?searchkey={k}',
    '/modules/article/search.php?searchkey={gbk}',
    '/e/search/index.php?keyboard={k}',
]


def fetch(url, timeout=9):
    try:
        req = urllib.request.Request(url, headers={
            'User-Agent': UA,
            'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            'Accept-Encoding': 'identity',
            'Connection': 'close',
        })
        with OP.open(req, timeout=timeout) as r:
            raw = r.read(500_000)
            txt = raw.decode('utf-8', 'ignore')
            if 'charset=gb' in txt[:3000].lower():
                txt = raw.decode('gbk', 'ignore')
            return r.status, len(raw), txt, r.geturl()
    except urllib.error.HTTPError as e:
        return e.code, 0, '', url
    except Exception:
        return 0, 0, '', url


def attrs(tag):
    return {k.lower(): v for k, v in ATTR.findall(tag)}


def search_forms(base):
    """首页里的搜索表单 → [(action_url, param_name, method)]"""
    st, n, html, final = fetch(base + '/')
    if st != 200 or n < 1500:
        return [], html
    out = []
    for fm in FORM.finditer(html):
        tag = fm.group(0)
        a = attrs(tag)
        action = (a.get('action') or '').strip()
        # form 往后 1200 字符内找 input
        chunk = html[fm.start():fm.start() + 1200]
        names = []
        for im in INPUT.finditer(chunk):
            ia = attrs(im.group(0))
            if (ia.get('type') or 'text').lower() in ('text', 'search'):
                nm = (ia.get('name') or '').strip()
                if nm:
                    names.append(nm)
        if not names:
            continue
        # 只要看起来是搜索的 form：action 含 search/s.php，或 input 名叫 q/keyword/searchkey
        blob = (action + ' ' + ' '.join(names)).lower()
        if not re.search(r'search|s\.php|keyword|searchkey|\bq\b|\bkey\b|\bs\b', blob):
            continue
        url = urllib.parse.urljoin(final, action) if action else final
        out.append((url, names[0], (a.get('method') or 'get').lower()))
    return out, html


def looks_like_result(html, key):
    """结果页判据：页面里出现关键词，且有 >=3 个像书页的链接。"""
    if key not in html:
        return False
    links = re.findall(r'href="[^"]*?/(?:book|novel|xiaoshuo|txt|info)/', html, re.I)
    return len(links) >= 3


def probe_one(item):
    host, src = item
    scheme = 'https'
    base = '%s://%s' % (scheme, host)
    # 首页用哪个协议能通就定哪个
    st, n, _, _ = fetch(base + '/')
    if st != 200 or n < 1500:
        base = 'http://%s' % host
        st, n, _, _ = fetch(base + '/')
        if st != 200 or n < 1500:
            return {'host': host, 'found': False, 'why': 'home-dead'}

    forms, html = search_forms(base)
    k = urllib.parse.quote(KEY)

    # ① 先用首页表单
    for url, pname, method in forms:
        if method == 'post':
            # POST 表单这里只用 GET 试一次（同一个 url 加参数）
            cand = '%s?%s=%s' % (url, pname, k)
        else:
            cand = '%s%s%s=%s' % (url, '&' if '?' in url else '?', pname, k)
        st2, n2, h2, fin2 = fetch(cand)
        if st2 == 200 and looks_like_result(h2, KEY):
            return {'host': host, 'found': True, 'url': cand,
                    'param': pname, 'via': 'form', 'len': n2}

    # ② 再用常见路径
    for pat in COMMON:
        path = pat.replace('{k}', k)
        cand = base + path
        st2, n2, h2, fin2 = fetch(cand)
        if st2 == 200 and looks_like_result(h2, KEY):
            return {'host': host, 'found': True, 'url': cand,
                    'param': 'common', 'via': path, 'len': n2}

    return {'host': host, 'found': False, 'why': 'no-entry',
            'forms': len(forms)}


def main():
    try:
        cand = json.load(open('tool/scheme_fixed_candidates.json', encoding='utf-8'))
    except Exception:
        cand = json.load(open('tool/reprobe_candidates.json', encoding='utf-8'))
    items = list(cand.items())
    print('反推搜索入口 %d 条' % len(items))

    out = []
    with ThreadPoolExecutor(max_workers=16) as ex:
        for i, r in enumerate(ex.map(probe_one, items)):
            out.append(r)
            if (i + 1) % 20 == 0:
                print('  ... %d/%d 已找到 %d' %
                      (i + 1, len(items), sum(1 for x in out if x.get('found'))))

    found = [r for r in out if r.get('found')]
    print('\n找到搜索入口 %d / %d' % (len(found), len(out)))

    # 把入口写回源
    res = {}
    for r in found:
        s = json.loads(json.dumps(cand[r['host']]))
        s['searchUrl'] = r['url']
        res[r['host']] = s
    with open('tool/search_entry_candidates.json', 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False)
    with open('tool/search_entry_probe.json', 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)

    print('\n找到的站（前 30）：')
    for r in found[:30]:
        print('  %-32s via=%-8s %s' % (r['host'], r.get('via'), r['url'][:70]))


main()