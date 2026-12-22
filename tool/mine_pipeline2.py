# -*- coding: utf-8 -*-
"""mine_pipeline2: 把新站（new_hosts_live.json 里 looks_novel 且尚未进任何书源包的域名）
批量喂给 autosrc5.probe 自动配源，增量写出 tool/mined_sources2.json（{host: 源对象}）。

用法:
  python mine_pipeline2.py [limit]
limit 缺省=全部（按 len 降序优先大站）。增量落盘，中断不丢已成功结果。
"""
import io
import json
import os
import re
import sys
import threading
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed

import autosrc5 as A

ROOT = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.dirname(ROOT)


def host_of(u):
    try:
        return (urllib.parse.urlparse(u if '://' in u else 'http://' + u).hostname or '').lower()
    except Exception:
        return ''


def load_pack_hosts():
    s = set()
    pc = json.load(io.open(os.path.join(ROOT, 'pack_candidates.json'), encoding='utf-8'))
    for v in (pc.values() if isinstance(pc, dict) else pc):
        if isinstance(v, dict) and v.get('bookSourceUrl'):
            s.add(host_of(v['bookSourceUrl']))
    return s


def main():
    live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live.json'), encoding='utf-8'))
    pack = load_pack_hosts()
    hosts = [h for h, v in live.items()
             if v.get('looks_novel') and h not in pack]
    hosts.sort(key=lambda h: -live[h].get('len', 0))
    limit = int(sys.argv[1]) if len(sys.argv) > 1 else len(hosts)
    hosts = hosts[:limit]
    print(f'自动配源候选 {len(hosts)}（已排除 pack 已收录）', flush=True)

    out, lock = {}, threading.Lock()
    done = nok = 0
    t0 = time.time()
    outpath = os.path.join(ROOT, 'mined_sources2.json')

    def dump():
        json.dump(out, io.open(outpath, 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)

    with ThreadPoolExecutor(max_workers=48) as ex:
        futs = {ex.submit(A.probe, h): h for h in hosts}
        for f in as_completed(futs):
            done += 1
            h = futs[f]
            try:
                r = f.result()
            except Exception:
                r = None
            if r:
                p = r.pop('_probe', {})
                r['bookSourceComment'] = (
                    f"深挖自动配源：样例《{p.get('sample','')}》 "
                    f"{p.get('chapters',0)}章 / 首章{p.get('chars',0)}字；"
                    f"目录 {p.get('tocUrl','')}；"
                    f"{'可搜可扒' if p.get('searchable') else '仅可扒'}。")
                with lock:
                    out[h] = r
                    nok += 1
                print(f'[{done}/{len(hosts)}] OK {h} 《{p.get("sample","")}》'
                      f'{p.get("chapters",0)}章 '
                      f'{"可搜" if p.get("searchable") else "只扒"}', flush=True)
            if done % 25 == 0:
                with lock:
                    dump()
                print(f'  ...{done}/{len(hosts)} 成功 {nok} {time.time()-t0:.0f}s', flush=True)
    dump()
    nsearch = sum(1 for s in out.values() if '可搜' in s.get('bookSourceGroup', ''))
    print('=' * 55)
    print(f'自动配源成功 {nok}/{len(hosts)}，其中可搜可扒 {nsearch}，'
          f'用时 {time.time()-t0:.0f}s → tool/mined_sources2.json')


if __name__ == '__main__':
    main()
