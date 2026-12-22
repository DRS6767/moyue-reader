# -*- coding: utf-8 -*-
"""路线F：笔趣阁式搜索入口探测。
对「可达但首页不像小说站」的未命中域名，用常见书名打三种搜索入口：
  /?s={key}  /s?q={key}  /search.php?keyword={key}（utf8 + gbk 都试）
若结果页出现成片的书籍链接结构 → 判为小说站（首页没识别出来的漏网站）。
"""
import io, json, os, re, sys, time, urllib.parse, gzip, urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
import r3_reach as R

ROOT = os.path.dirname(os.path.abspath(__file__))
BOOKISH = re.compile(r'/\d+(\.html?)?/?$|[./]\d{3,}|/\d+_\d+|/book/?\d|/xs\d+|/read/\d', re.I)
KEYS = ['斗破苍穹', '完美世界', '凡人修仙传', '遮天']
FORMS = ['/?s={k}', '/s?q={k}', '/search.php?keyword={k}', '/search.php?q={k}', '/search/{k}']
RESULTS = os.path.join(ROOT, '_r3_F.json')

def enc(key, kind):
    if kind == 'gbk':
        return urllib.parse.quote(key.encode('gbk', 'ignore'))
    return urllib.parse.quote(key)

def scan_links(html):
    out = []
    for m in re.finditer(r'<a\b[^>]*href\s*=\s*["\']([^"\']+)["\'][^>]*>(.*?)</a>', html, re.S | re.I):
        href = m.group(1)
        text = re.sub(r'<[^>]+>', '', m.group(2)).replace('&nbsp;', ' ').strip()
        out.append((href, text))
    return out

NOVEL_WORDS = ('小说', '章节', '目录', '最新章节', '全文阅读', '无弹窗', '阅读网', '笔趣阁', '作者')

def looks_like_results(html, key):
    """结果页必须：含小说词 + 成片书籍链接 + 关键词真的出现在某条书籍链接文字里。
    只靠 BOOKISH 数字路径会误判色情站/导航站，必须加小说词与 keyhit 双闸。"""
    links = scan_links(html)
    bookish = [(h, t) for h, t in links
               if h and 2 <= len(t) <= 40
               and BOOKISH.search(urllib.parse.urlparse(h).path or h)]
    keyhit = any(key in t for _h, t in bookish)
    novelhits = sum(1 for w in NOVEL_WORDS if w in html)
    ok = (len(bookish) >= 3 and keyhit and novelhits >= 2)
    return ok, len(bookish), keyhit

def probe(host):
    # 首页先确认起得来
    try:
        code, final, home = R.fetch(f'http://{host}/', timeout=8)
    except Exception:
        try: code, final, home = R.fetch(f'https://{host}/', timeout=8)
        except Exception: code, final, home = 0, '', ''
    if not home or code != 200:
        return host, None
    scheme = 'https' if (final or '').startswith('https') else 'http'
    root = f'{scheme}://{host}'
    for key in KEYS[:2]:
        for tpl in FORMS:
            for kind in ('utf8', 'gbk'):
                u = root + tpl.replace('{k}', enc(key, kind))
                try:
                    c2, f2, body = R.fetch(u, timeout=8)
                except Exception:
                    continue
                if not body or len(body) < 500:
                    continue
                ok, nb, kh = looks_like_results(body, key)
                if ok:
                    t = R.TITLE_RE.search(body)
                    title = re.sub(r'<[^>]+>', '', t.group(1)).strip()[:70] if t else ''
                    return host, {'scheme': scheme, 'searchHit': tpl, 'key': key,
                                  'bookLinks': nb, 'keyhit': kh,
                                  'title': title or (host + ' (搜索入口命中)'),
                                  'url': u}
    return host, None

def main():
    # 候选：池内未命中 & 在 C/B 实测里 200 可达但非 novel；不足再补 pool 未命中
    live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live_merged.json'), encoding='utf-8'))
    pool = json.load(io.open(os.path.join(ROOT, 'mine_pool.json'), encoding='utf-8'))
    livek = set(h.lower() for h in live)
    cand = []
    for fn in ('_r3_C.json', '_r3_B.json', '_r3_E.json'):
        p = os.path.join(ROOT, fn)
        if os.path.exists(p):
            d = json.load(io.open(p, encoding='utf-8'))
            for h, r in d.items():
                if r and r.get('status') == 200 and not r.get('novel') and h.lower() not in livek:
                    cand.append(h)
    cand = sorted(set(cand))
    print(f'[F] 200可达但非novel候选 {len(cand)}', flush=True)
    cand = cand[:200]
    live_out, lock = {}, {}
    t0 = time.time(); done = 0
    with ThreadPoolExecutor(max_workers=28) as ex:
        futs = {ex.submit(probe, h): h for h in cand}
        for f in as_completed(futs):
            done += 1
            try: h, r = f.result()
            except Exception: r = None
            if r:
                live_out[h] = {'title': r['title'], 'scheme': r['scheme'], 'len': 0}
                print(f'  [F-HIT] {h} {r["searchHit"]} {r["key"]} links={r["bookLinks"]} 《{r["title"][:24]}》', flush=True)
            if done % 20 == 0:
                print(f'  [F] {done}/{len(cand)} 命中 {len(live_out)} {time.time()-t0:.0f}s', flush=True)
    json.dump(live_out, io.open(os.path.join(ROOT, '_r3_F_live.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'[F] 完成：探测 {len(cand)}，搜索入口命中 {len(live_out)}，用时 {time.time()-t0:.0f}s', flush=True)

if __name__ == '__main__':
    main()
