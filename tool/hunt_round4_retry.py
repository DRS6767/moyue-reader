# -*- coding: utf-8 -*-
"""第 4 轮补测：只重跑首轮「因工具自身限制」被误判的源。

重跑对象：
  1. POST 搜索的源（首轮没解析 legado 的 `/x.php,{...}` 写法）
  2. 分页预算 12 秒用完的「不可达(budget)」——放宽到 25 秒
  3. 详情页/首章取不到的——放宽到 25 秒
结果并入 tool/hunt_round4.json / hunt_round4_rejected.json。
"""
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hunt_round4_probe as P

ROOT = P.ROOT
BUDGET2 = 25.0


def work(item):
    host, src = item
    try:
        ok, ev, reason = P.verify(host, src, time.time() + BUDGET2)
    except Exception as e:
        ok, ev, reason = False, {'host': host}, '异常:%s' % str(e)[:60]
    return host, ok, ev, reason


def main():
    cands = P.load_all_candidates()
    passed = json.load(open(os.path.join(ROOT, 'tool', 'hunt_round4.json'), encoding='utf-8'))
    rej = json.load(open(os.path.join(ROOT, 'tool', 'hunt_round4_rejected.json'), encoding='utf-8'))

    targets = []
    for h, v in rej.items():
        r = v.get('reason', '')
        su = (cands.get(h) or {}).get('searchUrl') or ''
        if ',{' in su or 'budget' in r or '详情页不可达' in r or '首章' in r:
            if h not in passed:
                targets.append((h, cands[h]))
    print('补测 %d 条' % len(targets), flush=True)

    fixed = 0
    with ThreadPoolExecutor(max_workers=6) as ex:
        for host, ok, ev, reason in ex.map(work, targets):
            if ok:
                src = dict(cands[host])
                src['_evidence'] = ev
                src['_evidence']['note'] = (ev.get('note', '') + ' | retry').strip(' |')
                passed[host] = src
                rej.pop(host, None)
                fixed += 1
            else:
                rej[host] = {'bookSourceUrl': cands[host].get('bookSourceUrl'),
                             'reason': reason, 'note': ev.get('note', ''),
                             'toc_count': ev.get('toc_count', 0),
                             'first_chapter_chars': ev.get('first_chapter_chars', 0)}
    json.dump(passed, open(os.path.join(ROOT, 'tool', 'hunt_round4.json'), 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    json.dump(rej, open(os.path.join(ROOT, 'tool', 'hunt_round4_rejected.json'), 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('补测救回 %d 条，累计通过 %d / 判废 %d' % (fixed, len(passed), len(rej)))


main()
