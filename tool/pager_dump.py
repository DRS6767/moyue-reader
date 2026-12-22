# -*- coding: utf-8 -*-
"""抓 8 个 host 的搜索页/书页/第一章 HTML 存证，供分页排查。

用法: python tool/pager_dump.py [host ...]
输出 tool/fixdump/<host>_search.html / _book.html / <host>.html
"""
import gzip
import json
import os
import re
import sys
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, 'fixdump')
OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = ('Mozilla/5.0 (Linux; Android 13; SM-G991B) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Mobile Safari/537.36')

HOSTS = ['www.biqu5200.com', 'www.xiguaks.com', 'm.qudushu.com', 'm.wsskw.com',
         'www.fushubook.com', 'www.biqusk.com', 'www.biquw.com',
         'www.xs5200.com', 'www.yunxs.info', 'www.weilaitianwang.com']

KEY = '宿命之环'


def fetch(url, data=None, referer=None, timeout=15, enc_hint=None):
    hdr = {
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
    }
    if referer:
        hdr['Referer'] = referer
    if data is not None:
        hdr['Content-Type'] = 'application/x-www-form-urlencoded'
    req = urllib.request.Request(url, data=data, headers=hdr)
    with OP.open(req, timeout=timeout) as r:
        raw = r.read(2_000_000)
        code = r.status
        final = r.geturl()
        ce = (r.headers.get('Content-Encoding') or '').lower()
        if 'gzip' in ce:
            try:
                raw = gzip.decompress(raw)
            except Exception:
                pass
    head = raw[:2048].lower()
    enc = enc_hint or 'utf-8'
    if b'charset=gb' in head or b'charset="gb' in head:
        enc = 'gbk'
    try:
        txt = raw.decode(enc)
    except Exception:
        txt = raw.decode('utf-8', 'ignore')
    return code, final, txt


def parse_search_url(s):
    """返回 (url, body_bytes, method)。"""
    u = s.replace('{{key}}', urllib.parse.quote(KEY))
    u = u.replace('{{page}}', '1')
    if ',' in u and '{\n' in u or '"body"' in u:
        # POST JSON 描述: /path,{ "body": "...", "method": "POST" }
        m = re.match(r'^([^,]+),\s*(\{.*\})$', u, re.S)
        if m:
            base, js = m.group(1), m.group(2)
            try:
                cfg = json.loads(js)
            except Exception:
                return u, None, 'GET'
            body = cfg.get('body', '').replace('{{key}}', urllib.parse.quote(KEY))
            return base, body.encode('utf-8'), cfg.get('method', 'POST').upper()
    return u, None, 'GET'


def absu(base, href):
    return urllib.parse.urljoin(base, href)


def find_book_link(html, base):
    """搜索页里找指向书页的链接：优先含 KEY 文本的 a。"""
    cands = []
    for m in re.finditer(r'<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>', html, re.S):
        href, txt = m.group(1), re.sub(r'<[^>]+>', '', m.group(2))
        txt = txt.strip()
        if not txt:
            continue
        score = 0
        if KEY in txt:
            score += 5
        if re.search(r'/(book|info|txt|novel|xs)/?\d', href) or re.search(r'\d+/$', href):
            score += 2
        if href.startswith('javascript'):
            score -= 9
        if score > 0:
            cands.append((score, absu(base, href), txt))
    cands.sort(reverse=True)
    return cands


def find_first_chapter(html, base):
    """目录页取第一章链接。"""
    out = []
    for m in re.finditer(r'<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>', html, re.S):
        href, txt = m.group(1), re.sub(r'<[^>]+>', '', m.group(2)).strip()
        if re.search(r'第\s*[0-9一二三四五六七八九十百零〇]+\s*[章回节]', txt):
            out.append((absu(base, href), txt))
    return out[:5], out[-3:]


def dump_host(host, src):
    print('=' * 70)
    print(host)
    row = {'host': host}
    su = src.get('searchUrl') or ''
    if not su:
        print('  no searchUrl')
        return row
    url, body, method = parse_search_url(su)
    try:
        code, final, html = fetch(url, data=body, referer=src.get('bookSourceUrl') + '/')
    except Exception as e:
        print('  search FAIL', type(e).__name__, e)
        row['search_err'] = repr(e)
        return row
    print(f'  search {method} {url} -> {code} {final} len={len(html)}')
    open(os.path.join(OUT, host + '_search.html'), 'w', encoding='utf-8').write(html)
    cands = find_book_link(html, final)
    if not cands:
        print('  no book link; sample of page text:', re.sub(r'<[^>]+>', ' ', html)[:300].replace('\n', ' '))
        return row
    print('  top book links:', [(c[0], c[1], c[2][:30]) for c in cands[:4]])
    book_url = cands[0][1]
    try:
        code, bfinal, bhtml = fetch(book_url, referer=final)
    except Exception as e:
        print('  book FAIL', e)
        return row
    print(f'  book {book_url} -> {code} {bfinal} len={len(bhtml)}')
    open(os.path.join(OUT, host + '_book.html'), 'w', encoding='utf-8').write(bhtml)
    firsts, lasts = find_first_chapter(bhtml, bfinal)
    print('  first chapters:', [(u, t[:24]) for u, t in firsts])
    if not firsts:
        print('  no chapter link')
        return row
    churl = firsts[0][0]
    try:
        code, cfinal, chtml = fetch(churl, referer=bfinal)
    except Exception as e:
        print('  chapter FAIL', e)
        return row
    print(f'  ch1 {churl} -> {code} {cfinal} len={len(chtml)}')
    open(os.path.join(OUT, host + '.html'), 'w', encoding='utf-8').write(chtml)
    row.update(book=book_url, ch1=churl, ch_final=cfinal, clen=len(chtml))
    # 分页特征
    for pat in ['第(1/3)页', '下一页', '下一頁', '_2.html', 'page=2', 'page=2']:
        n = chtml.count(pat)
        if n:
            print(f'    hit {pat!r} x{n}')
    return row


def main():
    os.makedirs(OUT, exist_ok=True)
    srcs = json.load(open(os.path.join(ROOT, 'batch1_candidates.json'), encoding='utf-8'))
    targets = sys.argv[1:] or HOSTS
    rows = []
    for h in targets:
        s = srcs.get(h)
        if not s:
            print(h, 'MISSING')
            continue
        try:
            rows.append(dump_host(h, s))
        except Exception as e:
            print(h, 'EXC', type(e).__name__, e)
    print('\n--- summary ---')
    for r in rows:
        print(r)


if __name__ == '__main__':
    main()