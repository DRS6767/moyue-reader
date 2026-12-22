# -*- coding: utf-8 -*-
"""实测可达性：对候选域名并发探测 http/https 首页，判据 200 + len>3000 + 含小说词。
输出 tool/new_hosts_live.json（只留像小说站的），并打印统计。
"""
import io
import json
import os
import re
import socket
import ssl
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed

ROOT = os.path.dirname(os.path.abspath(__file__))
OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36')
NOVEL_WORDS = ('小说', '章节', '目录', '最新章节', '全文阅读', '无弹窗', '阅读网')
TITLE_RE = re.compile(r'<title[^>]*>(.*?)</title>', re.S | re.I)


def fetch(url, timeout=10):
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
    })
    with OP.open(req, timeout=timeout) as r:
        raw = r.read(600_000)
        code = r.status
        final = r.geturl()
        ce = (r.headers.get('Content-Encoding') or '').lower()
        if 'gzip' in ce:
            import gzip
            try: raw = gzip.decompress(raw)
            except Exception: pass
        enc = 'utf-8'
        head = raw[:2048].lower()
        if b'charset=gb' in head or b'charset="gb' in head:
            enc = 'gbk'
        try:
            txt = raw.decode(enc)
        except Exception:
            txt = raw.decode('utf-8', 'ignore')
        return code, final, txt


def probe(host):
    result = {'url': '', 'status': 0, 'len': 0, 'looks_novel': False, 'title': ''}
    for scheme in ('https', 'http'):
        url = f'{scheme}://{host}/'
        try:
            code, final, txt = fetch(url)
        except (socket.timeout, ssl.SSLError, urllib.error.URLError,
                ConnectionError, OSError):
            continue
        except Exception:
            continue
        if code and txt:
            title = ''
            m = TITLE_RE.search(txt)
            if m:
                title = re.sub(r'<[^>]+>', '', m.group(1)).strip()[:60]
            hits = sum(1 for w in NOVEL_WORDS if w in txt)
            result = {
                'url': final or url,
                'status': code,
                'len': len(txt),
                'looks_novel': bool(code == 200 and len(txt) > 3000 and hits >= 2),
                'title': title,
            }
            if code == 200 and len(txt) > 3000:
                break  # 拿到正常首页就不再试下一个 scheme
    return host, result


def main():
    raw = json.load(io.open(os.path.join(ROOT, 'mined_raw.json'), encoding='utf-8'))
    hosts = set(raw.keys())
    # 加入路线 D
    dpath = os.path.join(ROOT, 'route_d.json')
    if os.path.exists(dpath):
        hosts |= set(json.load(io.open(dpath, encoding='utf-8')))
    hosts = sorted(h for h in hosts if h and '.' in h)
    print(f'待测域名: {len(hosts)}')

    live, tested, err = {}, 0, 0
    lock = threading.Lock()
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=28) as ex:
        futs = {ex.submit(probe, h): h for h in hosts}
        for f in as_completed(futs):
            tested += 1
            try:
                host, res = f.result()
            except Exception:
                err += 1
                continue
            if res['looks_novel']:
                with lock:
                    live[host] = res
                    print(f'  [NOVEL] {host} {res["status"]} {res["len"]} '
                          f'《{res["title"][:24]}》', flush=True)
            if tested % 200 == 0:
                print(f'  ...{tested}/{len(hosts)}  命中小说站 {len(live)}  '
                      f'{time.time()-t0:.0f}s', flush=True)

    json.dump(live, io.open(os.path.join(ROOT, 'new_hosts_live.json'), 'w',
                            encoding='utf-8'), ensure_ascii=False, indent=1)
    print('=' * 55)
    print(f'实测 {tested} 个（异常 {err}），像小说站 {len(live)} 个')
    print(f'用时 {time.time()-t0:.0f}s，写出 tool/new_hosts_live.json')


if __name__ == '__main__':
    main()
