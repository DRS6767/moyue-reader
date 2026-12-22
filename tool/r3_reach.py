# -*- coding: utf-8 -*-
"""路线B扩容 + 路线C(http重试) + 路线E(友链扩散) 的统一可达性实测。
DNS 预筛（快）→ HTTP 实测（http 优先，再 https）→ 判小说站。
结果各自落盘，增量可恢复。"""
import io, json, os, re, socket, sys, threading, time, urllib.parse, urllib.request
import gzip
from concurrent.futures import ThreadPoolExecutor, as_completed

ROOT = os.path.dirname(os.path.abspath(__file__))
OP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36')
NOVEL_WORDS = ('小说', '章节', '目录', '最新章节', '全文阅读', '无弹窗', '阅读网', '笔趣阁')
TITLE_RE = re.compile(r'<title[^>]*>(.*?)</title>', re.S | re.I)
HREF_RE = re.compile(r'<a\b[^>]*href\s*=\s*["\']([^"\']+)["\']', re.I)
TLDS = ['.xyz', '.la', '.info', '.me', '.net', '.com', '.cc', '.top', '.vip', '.co', '.tv']

def host_of(u):
    try:
        return (urllib.parse.urlparse(u if '://' in u else 'http://' + u).hostname or '').lower()
    except Exception:
        return ''

def sld_parts(h):
    p = h.split('.')
    while len(p) > 2 and p[0] in ('www', 'm', 'wap', 'mm', 'api', 'www2', 'ww', '3g'):
        p = p[1:]
    return p

def dns_ok(h):
    try:
        socket.gethostbyname(h); return True
    except Exception:
        return False

def fetch(url, timeout=8):
    req = urllib.request.Request(url, headers={
        'User-Agent': UA, 'Accept': 'text/html,application/xhtml+xml,*/*',
        'Accept-Language': 'zh-CN,zh;q=0.9'})
    with OP.open(req, timeout=timeout) as r:
        raw = r.read(700_000); code = r.status; final = r.geturl()
        ce = (r.headers.get('Content-Encoding') or '').lower()
        if 'gzip' in ce:
            try: raw = gzip.decompress(raw)
            except Exception: pass
        enc = 'utf-8'; head = raw[:2048].lower()
        if b'charset=gb' in head or b'charset="gb' in head: enc = 'gbk'
        try: txt = raw.decode(enc)
        except Exception: txt = raw.decode('utf-8', 'ignore')
        return code, final, txt

def judge(host):
    """返回 (result, scheme) —— result含title/looks_novel/len。http优先再https。"""
    last = None
    for sch in ('http', 'https'):
        try:
            code, final, txt = fetch(f'{sch}://{host}/')
        except Exception as e:
            last = None; continue
        if not txt: continue
        m = TITLE_RE.search(txt)
        title = re.sub(r'<[^>]+>', '', m.group(1)).strip()[:70] if m else ''
        hits = sum(1 for w in NOVEL_WORDS if w in txt)
        novel = bool(code == 200 and len(txt) > 3000 and hits >= 2)
        res = {'url': final or f'{sch}://{host}/', 'scheme': sch, 'status': code,
               'len': len(txt), 'hits': hits, 'title': title, 'novel': novel}
        if novel:
            return res
        last = res
        # 若 http 已经拿到 200 且长度够但只是 hit 不足，继续试 https 意义不大，但仍保留
        if code == 200 and len(txt) > 3000:
            return res
    return last

def run(hosts, workers_dns=100, workers_http=28, outpath=None, tag=''):
    hosts = sorted(set(h.lower() for h in hosts if h and '.' in h and len(h) < 60))
    print(f'[{tag}] 候选 {len(hosts)}，DNS 预筛...', flush=True)
    t0 = time.time()
    alive = []
    with ThreadPoolExecutor(max_workers=workers_dns) as ex:
        futs = {ex.submit(dns_ok, h): h for h in hosts}
        for i, f in enumerate(as_completed(futs)):
            try:
                if f.result(): alive.append(futs[f])
            except Exception: pass
    print(f'[{tag}] DNS 通过 {len(alive)}/{len(hosts)} {time.time()-t0:.0f}s，HTTP 实测...', flush=True)

    live, allres, lock = {}, {}, threading.Lock()
    done = 0
    def tick():
        if outpath:
            with lock:
                snap = dict(allres)
            json.dump(snap, io.open(outpath, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    with ThreadPoolExecutor(max_workers=workers_http) as ex:
        futs = {ex.submit(judge, h): h for h in alive}
        for f in as_completed(futs):
            done += 1; h = futs[f]
            try: r = f.result()
            except Exception: r = None
            if r:
                with lock:
                    allres[h] = r
                    if r['novel']:
                        live[h] = {'title': r['title'], 'scheme': r['scheme'], 'len': r['len']}
                        print(f'  [NOVEL] {h} {r["scheme"]} {r["len"]} 《{r["title"][:26]}》', flush=True)
            if done % 200 == 0:
                tick(); print(f'  [{tag}] {done}/{len(alive)} 命中 {len(live)} {time.time()-t0:.0f}s', flush=True)
    tick()
    print(f'[{tag}] 完成：可达 {len(allres)}，小说站 {len(live)}，用时 {time.time()-t0:.0f}s', flush=True)
    return live, allres

def build_variants():
    live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live_merged.json'), encoding='utf-8'))
    livek = set(h.lower() for h in live)
    sib = {}
    for h in live:
        p = sld_parts(h)
        if len(p) < 2: continue
        sib.setdefault(p[-2], set()).add(h)
    variants = set()
    seeds = 0
    for sldname, hs in sib.items():
        if not (1 <= len(hs) <= 3): continue
        seeds += 1
        h0 = sorted(hs)[0]; p = sld_parts(h0)
        if len(p) < 2: continue
        sldname = p[-2]; curtld = '.' + p[-1]
        for i in range(1, 13):
            variants.add(f'{sldname}{i}{curtld}')
        for t in TLDS:
            if t != curtld:
                variants.add(f'{sldname}{t}')
    variants = {v for v in variants if v not in livek}
    print(f'[B] 种子SLD {seeds}，变体(去live) {len(variants)}', flush=True)
    return sorted(variants)

def main():
    which = sys.argv[1] if len(sys.argv) > 1 else 'all'
    all_live = {}
    if which in ('all', 'B'):
        vb = build_variants()
        liv, res = run(vb, outpath=os.path.join(ROOT, '_r3_B.json'), tag='B')
        json.dump(liv, io.open(os.path.join(ROOT, '_r3_B_live.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        all_live.update(liv)
    if which in ('all', 'C'):
        live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live_merged.json'), encoding='utf-8'))
        pool = json.load(io.open(os.path.join(ROOT, 'mine_pool.json'), encoding='utf-8'))
        livek = set(h.lower() for h in live)
        unhit = [h for h in pool if h.lower() not in livek]
        liv, res = run(unhit, outpath=os.path.join(ROOT, '_r3_C.json'), tag='C')
        json.dump(liv, io.open(os.path.join(ROOT, '_r3_C_live.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        all_live.update(liv)
    if which in ('all', 'E'):
        live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live_merged.json'), encoding='utf-8'))
        picks = sorted(live.keys())[:30]
        livek = set(h.lower() for h in live)
        poolk = set(h.lower() for h in json.load(io.open(os.path.join(ROOT, 'mine_pool.json'), encoding='utf-8')))
        found = set()
        for h in picks:
            base = live[h].get('url') or f'http://{h}/'
            try: html = fetch(base)[2]
            except Exception: continue
            if not html: continue
            for m in HREF_RE.finditer(html):
                u = urllib.parse.urljoin(base, m.group(1))
                hh = host_of(u)
                if not hh or '.' not in hh or len(hh) > 60: continue
                if hh in livek: continue
                if hh.split('.')[-1] in ('css','js','jpg','png','gif','zip','apk','ico','svg','woff','ttf'): continue
                found.add(hh)
        print(f'[E] 30站友链去重外站 {len(found)}', flush=True)
        liv, res = run(found, outpath=os.path.join(ROOT, '_r3_E.json'), tag='E')
        json.dump(liv, io.open(os.path.join(ROOT, '_r3_E_live.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        all_live.update(liv)
    json.dump(all_live, io.open(os.path.join(ROOT, '_r3_all_live.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'[ALL] 本次共命中小说站 {len(all_live)}', flush=True)

if __name__ == '__main__':
    main()
