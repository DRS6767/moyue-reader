# -*- coding: utf-8 -*-
"""对「Dart 侧报错」的源做 HTTP/HTTPS 双协议重探。

已实测确认的根因：一批老站（siluwu / kenshuwx / 6lg / ppxsw …）**只开 HTTP，
443 端口直接 ConnectionRefused**。Dart 的 http.Client 拿 https 打过去就是
`Connection closed before full header`，验收脚本于是判「站点已死」——
真站却被误杀。这是找源命中率低最大的一处漏。

这里对每条源分别打 http:// 与 https://，取能通的那个，并把结论写回一个
可被下游使用的 json。
"""
import json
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

NOVEL_HINTS = ('小说', '章节', '目录', '最新章节', '阅读', '书')


def try_url(url):
    try:
        req = urllib.request.Request(url, headers={
            'User-Agent': UA,
            'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            'Accept-Encoding': 'identity',
            'Connection': 'close',
        })
        with OP.open(req, timeout=10) as r:
            raw = r.read(400_000)
            txt = raw.decode('utf-8', 'ignore')
            if 'charset=gb' in txt[:2000].lower() or 'charset="gb' in txt[:2000].lower():
                txt = raw.decode('gbk', 'ignore')
            return r.status, len(raw), txt
    except urllib.error.HTTPError as e:
        return e.code, 0, ''
    except Exception:
        return 0, 0, ''


def probe(row):
    host = row.get('host') or ''
    if not host:
        return None
    # 只用裸域试，不要带原来那条可能已经不对的路径
    got = {}
    for scheme in ('http', 'https'):
        st, n, txt = try_url('%s://%s/' % (scheme, host))
        if st == 200 and n > 2000:
            got[scheme] = (st, n, txt)
    if not got:
        return {'host': host, 'alive': False}

    # 优先 https（更安全），否则 http
    scheme = 'https' if 'https' in got else 'http'
    st, n, txt = got[scheme]
    looks = sum(1 for k in NOVEL_HINTS if k in txt)
    return {
        'host': host,
        'alive': True,
        'scheme': scheme,
        'only_http': 'http' in got and 'https' not in got,
        'status': st,
        'len': n,
        'novel_hits': looks,
        'looks_novel': looks >= 2,
    }


def main():
    rows = []
    with open('tool/verify_pack.jsonl', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            r = json.loads(line)
            # 只重探「出过错」的：stage=search / depth-error / toc-empty
            if r.get('stage') in ('search', 'depth-error'):
                rows.append(r)

    print('待双协议重探 %d 条' % len(rows))
    out = []
    with ThreadPoolExecutor(max_workers=24) as ex:
        for i, res in enumerate(ex.map(probe, rows)):
            if res is None:
                continue
            out.append(res)
            if (i + 1) % 50 == 0:
                print('  ... %d/%d' % (i + 1, len(rows)))

    alive = [r for r in out if r['alive']]
    only_http = [r for r in alive if r['only_http']]
    novel = [r for r in alive if r['looks_novel']]
    print('\n活着 %d / 死 %d' % (len(alive), len(out) - len(alive)))
    print('  其中**只开 HTTP**（Dart 用 https 必失败）: %d' % len(only_http))
    print('  像小说站: %d' % len(novel))

    with open('tool/reprobe_scheme.json', 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=1)

    print('\n只开 HTTP 的站（前 30）:')
    for r in only_http[:30]:
        print('  %-34s %d' % (r['host'], r['len']))


main()