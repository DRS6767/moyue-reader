# -*- coding: utf-8 -*-
"""对 new_hosts_live3.json 里的新站自动配源，产出 mined_sources3.json（{host: 源对象}）。
复用 autosrc5.probe；字段对齐 mined_sources2.json。增量落盘。"""
import io, json, os, sys, threading, time
from concurrent.futures import ThreadPoolExecutor, as_completed
import autosrc5 as A
ROOT = os.path.dirname(os.path.abspath(__file__))

def main():
    live = json.load(io.open(os.path.join(ROOT,'new_hosts_live3.json'), encoding='utf-8'))
    hosts = sorted(live.keys(), key=lambda h: -live[h].get('len',0))
    outpath = os.path.join(ROOT,'mined_sources3.json')
    out, lock = {}, threading.Lock()
    done = nok = 0; t0 = time.time()
    def dump():
        json.dump(out, io.open(outpath,'w',encoding='utf-8'), ensure_ascii=False, indent=1)
    with ThreadPoolExecutor(max_workers=48) as ex:
        futs = {ex.submit(A.probe, h): h for h in hosts}
        for f in as_completed(futs):
            done += 1; h = futs[f]
            try: r = f.result()
            except Exception: r = None
            if r:
                p = r.pop('_probe', {})
                r['bookSourceComment'] = (
                    f"深挖3自动配源：样例《{p.get('sample','')}》 "
                    f"{p.get('chapters',0)}章 / 首章{p.get('chars',0)}字；"
                    f"目录 {p.get('tocUrl','')}；"
                    f"{'可搜可扒' if p.get('searchable') else '仅可扒'}。")
                with lock:
                    out[h] = r; nok += 1
                print(f'[{done}/{len(hosts)}] OK {h} 《{p.get("sample","")}》'
                      f'{p.get("chapters",0)}章 {"可搜" if p.get("searchable") else "只扒"}', flush=True)
            if done % 25 == 0:
                with lock: dump()
                print(f'  ...{done}/{len(hosts)} 成功 {nok} {time.time()-t0:.0f}s', flush=True)
    dump()
    nsearch = sum(1 for s in out.values() if '可搜' in s.get('bookSourceGroup',''))
    print('='*55)
    print(f'自动配源成功 {nok}/{len(hosts)}，其中可搜可扒 {nsearch}，用时 {time.time()-t0:.0f}s → mined_sources3.json')

if __name__ == '__main__':
    main()
