"""统计公开书源合集里、我们现有书源包里没有的新域名。

用法：python tool/harvest_hosts.py
读 D:/tmp/src_*.json（公开合集下载件），输出 D:/tmp/new_hosts.json。
"""
import json, io, os, re, collections, sys

CAND = ['src_b778', 'src_s2a1', 'src_x2']
ASSETS = ['assets/sources_pack.json', 'assets/sources_live.json',
          'assets/sources_extra.json', 'assets/sources.json']


def host(u):
    m = re.match(r'^https?://([^/+]+)', (u or '').strip().split('#')[0])
    return m.group(1).lower() if m else ''


def load(p):
    try:
        d = json.load(io.open(p, encoding='utf-8'))
        return d if isinstance(d, list) else []
    except Exception as e:
        print('skip', p, e)
        return []


pack = []
for a in ASSETS:
    pack += load(a)
known = {host(x.get('bookSourceUrl')) for x in pack}
known_bare = {h.replace('www.', '') for h in known}
print('known hosts', len(known))

best = {}   # host -> 源条目（优先取规则完整的那条）
per = collections.Counter()
for name in CAND:
    v = load('D:/tmp/%s.json' % name)
    if not v:
        continue
    print(name, len(v))
    for x in v:
        h = host(x.get('bookSourceUrl'))
        if not h:
            continue
        if h in known or h.replace('www.', '') in known_bare:
            continue
        per[name] += 1
        # 同一域名多条时挑「搜索 + 目录 + 正文」都写得最长的那条
        score = 0
        for k in ('searchUrl', 'ruleSearch', 'ruleToc', 'ruleContent'):
            v = x.get(k)
            if isinstance(v, dict):
                score += sum(len(str(val or '')) for val in v.values())
            else:
                score += len(str(v or ''))
        if h not in best or score > best[h][0]:
            best[h] = (score, x)

print('new hosts', len(best), per)
json.dump({h: v[1] for h, v in best.items()},
          io.open('D:/tmp/new_sources.json', 'w', encoding='utf-8'),
          ensure_ascii=False)
print('sample', sorted(best)[:15])
