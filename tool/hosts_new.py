# -*- coding: utf-8 -*-
"""把公开合集里、书源包还没有的域名摊平成一张清单。

为什么要先去重：三个合集中转来转去都是同一批镜像站（biquge/bequ6/
xbiqukun 系），不去重跑一遍等于把同一站扫几十次，白烧请求。

去重判据用「bare host」：`www.` 和无 `www.` 视为同一个站 —— 上一轮就是因为
两条并存，同一个站被验了两次，还各占一个候选名额。
"""
import io
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
UP = os.path.dirname(ROOT)
PACK = ['assets/sources_pack.json', 'assets/sources_live.json',
        'assets/sources_extra.json', 'assets/sources.json']
CAND = ['src_b778', 'src_s2a1', 'src_x2']


def host(u):
    m = re.match(r'^https?://([^/+]+)', (u or '').strip().split('#')[0])
    return m.group(1).lower() if m else ''


def bare(h):
    return h.replace('www.', '')


def load(p):
    try:
        d = json.load(io.open(p, encoding='utf-8'))
        return d if isinstance(d, list) else []
    except Exception:
        return []


def main():
    known = set()
    for a in PACK:
        for x in load(os.path.join(UP, a)):
            h = host(x.get('bookSourceUrl'))
            if h:
                known.add(bare(h))
    print('已知域名', len(known), flush=True)

    seen = {}
    for n in CAND:
        p = 'D:/tmp/%s.json' % n
        v = load(p)
        print(n, len(v), flush=True)
        for x in v:
            h = host(x.get('bookSourceUrl'))
            if not h or bare(h) in known:
                continue
            # 同一域名留规则最长的那条：越完整越可能带着真实的 searchUrl
            score = sum(len(str(x.get(k) or '')) for k in
                        ('searchUrl', 'ruleSearch', 'ruleToc', 'ruleContent'))
            if h not in seen or score > seen[h][0]:
                seen[h] = (score, x)

    # 只留「有搜索入口」或「有目录页可扒」的：两条都没有的站，连试都不用试
    out = {}
    drop_nosu = 0
    for h, (_s, x) in seen.items():
        su = x.get('searchUrl') or ''
        rt = x.get('ruleToc') or {}
        if not su and not rt.get('chapterList'):
            drop_nosu += 1
            continue
        out[h] = x
    print('新域名 %d（剔掉无入口 %d）' % (len(out), drop_nosu), flush=True)
    json.dump(out, io.open(os.path.join(ROOT, 'hosts_new.json'), 'w',
                           encoding='utf-8'), ensure_ascii=False, indent=1)
    print('写出 hosts_new.json')


if __name__ == '__main__':
    main()