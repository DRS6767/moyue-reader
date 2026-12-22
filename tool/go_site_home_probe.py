"""快速探测 23 个 go 源主域名是否可达（只做首页 GET，不判定解析能力）。

用法：
  python tool/go_site_home_probe.py

结果写到 tool/go_site_home_probe.json，供 Dart 实网探针筛选用。
"""

import concurrent.futures
import json
import re
import ssl
import time
import urllib.request
from pathlib import Path

BASES = {
    'sfacg': 'https://m.sfacg.com',
    'biquge5': 'https://www.biquge5.com',
    'biquge345': 'https://www.xbiquge345.com',
    'aaatxt': 'https://www.aaatxt.com',
    'alicesw': 'https://www.alicesw1.homes',
    'alphapolis': 'https://www.alphapolis.co.jp',
    'buguxs': 'https://www.buguxs.com',
    'ciweimao': 'https://www.ciweimao.com',
    'ciyuanji': 'https://m.ciyuanji.com',
    'esjzone': 'https://www.esjzone.one',
    'faloo': 'https://b.faloo.com',
    'ixdzs8': 'https://www.ixdzs8.com',
    'kadokado': 'https://api.kadokado.com.tw',
    'linovel': 'https://www.linovel.net',
    'lnovel': 'https://lnovel.org',
    'ltxswu': 'http://m.ltxswu.me',
    'n17k': 'https://www.17k.com',
    'n23qb': 'https://www.23qb.com',
    'n8novel': 'https://www.8novel.com',
    'qidian': 'https://m.qidian.com',
    'qqreader': 'https://book.qq.com',
    'ruochu': 'https://www.ruochu.com',
    'wenku8': 'https://www.wenku8.net',
}

UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36')

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE


def probe(item):
    key, url = item
    t0 = time.time()
    rec = {'key': key, 'url': url, 'status': 0, 'bytes': 0,
           'ms': 0, 'title': '', 'final': '', 'error': ''}
    try:
        req = urllib.request.Request(url, headers={
            'User-Agent': UA,
            'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9',
        })
        with urllib.request.urlopen(req, timeout=18, context=CTX) as r:
            raw = r.read(400000)
            rec['status'] = r.status
            rec['final'] = r.url
            enc = 'utf-8'
            ct = r.headers.get('Content-Type', '')
            if 'gbk' in ct.lower() or 'gb2312' in ct.lower():
                enc = 'gbk'
            try:
                text = raw.decode(enc, errors='replace')
            except Exception:
                text = raw.decode('utf-8', errors='replace')
            if enc == 'utf-8' and 'charset=gbk' in text[:2000].lower():
                text = raw.decode('gbk', errors='replace')
            m = re.search(r'<title[^>]*>(.*?)</title>', text, re.S | re.I)
            if m:
                rec['title'] = re.sub(r'\s+', ' ', m.group(1)).strip()[:100]
            rec['bytes'] = len(raw)
    except Exception as e:
        rec['error'] = '%s: %s' % (type(e).__name__, str(e)[:140])
    rec['ms'] = int((time.time() - t0) * 1000)
    return rec


def main():
    out = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        for rec in ex.map(probe, BASES.items()):
            out.append(rec)
            flag = 'OK ' if rec['status'] == 200 and rec['bytes'] > 500 else 'BAD'
            print('%s %-11s %4d %8dB %6dms %s | %s' % (
                flag, rec['key'], rec['status'], rec['bytes'], rec['ms'],
                rec['title'][:38], rec['error'][:70]))
    path = Path(__file__).with_name('go_site_home_probe.json')
    path.write_text(json.dumps(out, ensure_ascii=False, indent=2), encoding='utf-8')
    print('\nwritten:', path)


if __name__ == '__main__':
    main()
