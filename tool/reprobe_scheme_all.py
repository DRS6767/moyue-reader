# -*- coding: utf-8 -*-
"""对**全部** 746 条候选源做 HTTP/HTTPS 双协议可达性体检。

上一轮只在「出过错」的 417 条里试过，就已经捞出 62 个只开 HTTP 的活站。
剩下 329 条「搜到了但没命中 / 目录空」的源里，同样可能有一批是协议不对
而不是站不在 —— 它们的 searchUrl 可能是 https，而站只认 http。

这一步只做**协议层体检**，不跑规则（规则由 dart 侧验收脚本跑）：
  1. 对每条源，取它的 host，分别试 http://host/ 与 https://host/
  2. 取能通的那个协议，把源的 `bookSourceUrl` 与 `searchUrl` 前缀都校正过去
  3. 输出 `tool/scheme_fixed_candidates.json`，直接喂给验收脚本

为什么要校正 searchUrl 而不只是 bookSourceUrl：搜索是入口，入口协议错了
后面全都走不到。
"""
import json
import re
import ssl
import urllib.error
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

NOVEL_HINTS = ('小说', '章节', '目录', '最新章节', '阅读')


def try_scheme(scheme, host):
    try:
        req = urllib.request.Request('%s://%s/' % (scheme, host), headers={
            'User-Agent': UA,
            'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            'Accept-Encoding': 'identity',
            'Connection': 'close',
        })
        with OP.open(req, timeout=8) as r:
            raw = r.read(300_000)
            if r.status != 200 or len(raw) < 1500:
                return None
            txt = raw.decode('utf-8', 'ignore')
            head = txt[:3000].lower()
            if 'charset=gb' in head:
                txt = raw.decode('gbk', 'ignore')
            hits = sum(1 for k in NOVEL_HINTS if k in txt)
            return {'status': r.status, 'len': len(raw), 'hits': hits}
    except Exception:
        return None


def probe(item):
    host, src = item
    if not host:
        return None
    got = {}
    for sch in ('https', 'http'):
        r = try_scheme(sch, host)
        if r:
            got[sch] = r
    if not got:
        return None
    # 优先 https；只开 http 的站用 http
    use = 'https' if 'https' in got else 'http'
    return {
        'host': host,
        'scheme': use,
        'only_http': use == 'http',
        'hits': got[use]['hits'],
        'len': got[use]['len'],
        'src': src,
        'orig_scheme': 'https' if (src.get('bookSourceUrl') or '').lower().startswith('https://') else 'http',
    }


def rewrite(src, host, scheme):
    """把 bookSourceUrl / searchUrl 的协议前缀改成实测可通的那个。"""
    s = json.loads(json.dumps(src))

    def fix(u):
        if not u:
            return u
        m = re.match(r'(?i)^(https?)://', u)
        if not m:
            return u
        # 只换协议，host 与路径原样（有的站 http 与 https 是同一套路径）
        return scheme + '://' + u[m.end():]

    s['bookSourceUrl'] = fix(s.get('bookSourceUrl') or '')
    s['searchUrl'] = fix(s.get('searchUrl') or '')
    return s


def main():
    cand = json.load(open('tool/pack_candidates.json', encoding='utf-8'))
    # 已经在上一轮 reprobe 里校正过的不必重来
    try:
        done = json.load(open('tool/reprobe_scheme.json', encoding='utf-8'))
        done_hosts = {r['host'] for r in done if r.get('alive')}
    except Exception:
        done_hosts = set()

    items = [(h, s) for h, s in cand.items() if h not in done_hosts]
    print('双协议体检 %d 条（跳过已校正 %d）' % (len(items), len(done_hosts)))

    results = []
    with ThreadPoolExecutor(max_workers=24) as ex:
        for i, r in enumerate(ex.map(probe, items)):
            if r:
                results.append(r)
            if (i + 1) % 100 == 0:
                print('  ... %d/%d' % (i + 1, len(items)))

    alive = [r for r in results if r['hits'] >= 1]
    only_http = [r for r in alive if r['only_http']]
    scheme_changed = [r for r in alive if r['scheme'] != r['orig_scheme']]

    print('\n有响应 %d / %d' % (len(results), len(items)))
    print('  像小说站（命中 >=1 个词）: %d' % len(alive))
    print('  只开 HTTP: %d' % len(only_http))
    print('  需要改协议: %d' % len(scheme_changed))

    out = {}
    for r in alive:
        out[r['host']] = rewrite(r['src'], r['host'], r['scheme'])
    with open('tool/scheme_fixed_candidates.json', 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False)
    print('  写入 tool/scheme_fixed_candidates.json（%d 条）' % len(out))

    with open('tool/scheme_probe.json', 'w', encoding='utf-8') as f:
        json.dump(results, f, ensure_ascii=False, indent=1)

    print('\n只开 HTTP 的站（前 25）:')
    for r in only_http[:25]:
        print('  %-34s hits=%d len=%d' % (r['host'], r['hits'], r['len']))


main()