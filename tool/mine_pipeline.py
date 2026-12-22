# -*- coding: utf-8 -*-
"""把 new_hosts_live.json 里的域名批量喂给 autosrc5.probe 自动配源，
输出 tool/mined_sources.json（{host: 源对象}，对齐 pack_candidates.json 供验收）。
"""
import io
import json
import os
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

import autosrc5 as A

ROOT = os.path.dirname(os.path.abspath(__file__))


def main():
    live = json.load(io.open(os.path.join(ROOT, 'new_hosts_live.json'),
                             encoding='utf-8'))
    # 可选：命令行传一个数字限制只测前 N 个（按 len 降序，优先大站）
    hosts = sorted(live.keys(), key=lambda h: -live[h]['len'])
    limit = int(sys.argv[1]) if len(sys.argv) > 1 else len(hosts)
    hosts = hosts[:limit]
    print(f'自动配源候选: {len(hosts)}')

    out, lock = {}, threading.Lock()
    done = nok = 0
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=30) as ex:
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
                    print(f'[{done}/{len(hosts)}] OK {h} '
                          f'《{p.get("sample","")}》{p.get("chapters",0)}章 '
                          f'{"可搜" if p.get("searchable") else "只扒"}', flush=True)
            if done % 50 == 0:
                print(f'  ...{done}/{len(hosts)} 成功 {nok} {time.time()-t0:.0f}s',
                      flush=True)

    json.dump(out, io.open(os.path.join(ROOT, 'mined_sources.json'), 'w',
                           encoding='utf-8'), ensure_ascii=False, indent=1)
    nsearch = sum(1 for s in out.values()
                  if '可搜' in s.get('bookSourceGroup', ''))
    print('=' * 55)
    print(f'自动配源成功 {nok}/{len(hosts)}，其中可搜可扒 {nsearch}')
    print(f'用时 {time.time()-t0:.0f}s → tool/mined_sources.json')


if __name__ == '__main__':
    main()
