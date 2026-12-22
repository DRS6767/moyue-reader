# -*- coding: utf-8 -*-
"""路线 A/B/C：友链扩散 + 兄弟域变体 + 现有书源包差集，产出候选域名到 tool/mined_raw.json。"""
import io
import json
import os
import re
import urllib.parse
from collections import Counter

import net_get as N

ROOT = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.dirname(ROOT)

SEEDS = [
    'http://www.xiaoxiaoshuo8.com/',
    'https://www.byesky.net/',
    'https://m.kxdsw.com/',
    'http://www.xbiqukun.com/',
]

HREF_RE = re.compile(r'<a\b[^>]*href\s*=\s*["\']([^"\']+)["\']', re.I)
TLDS = ['.com', '.net', '.cc', '.info', '.la', '.me', '.xyz']
MULTI_TLD = ('.com.cn', '.com.cc', '.co', '.cn')


def host_of(u):
    p = urllib.parse.urlparse(u if '://' in u else 'http://' + u)
    return (p.hostname or '').lower()


def seed_base(h):
    """取注册主域 sld.tld，用于判断「外站」。"""
    parts = h.split('.')
    if len(parts) >= 3 and parts[-2] in ('com', 'net', 'org', 'co', 'gov', 'edu') and len(parts[-1]) == 2:
        return '.'.join(parts[-3:])
    if len(parts) >= 2:
        return '.'.join(parts[-2:])
    return h


def route_a():
    """抓种子站页面（首页 + 若干内页），抽外站域名。"""
    stat = Counter()          # 外站域名 -> 出现次数
    detail = {}               # host -> {'from':set,'count':int}
    for seed in SEEDS:
        try:
            home = N.get(seed, timeout=12)
        except Exception as e:
            print(f'[A] seed fail {seed}: {e}')
            continue
        sbase = seed_base(host_of(seed))
        pages = [home]
        # 从首页挑 3 个内页（书页/分类页）再抓一层
        inner = []
        for m in HREF_RE.finditer(home):
            u = urllib.parse.urljoin(seed, m.group(1))
            if host_of(u) and host_of(u).endswith(sbase) and u not in inner:
                inner.append(u)
            if len(inner) >= 60:
                break
        # 兼顾内外链：多抓几页能看到更多友链
        picked = []
        for u in inner:
            if re.search(r'(/x?\d|/book|/html|/read|/list|/sort|/quanben|/top)', u, re.I):
                picked.append(u)
            if len(picked) >= 4:
                break
        for u in picked:
            try:
                pages.append(N.get(u, timeout=12))
            except Exception:
                pass
        seen_on_site = 0
        for pg in pages:
            for m in HREF_RE.finditer(pg):
                u = urllib.parse.urljoin(seed, m.group(1))
                h = host_of(u)
                if not h or '.' not in h:
                    continue
                if h.endswith(sbase):    # 本站（含 m./wap. 子域）
                    continue
                if len(h) > 60:
                    continue
                stat[h] += 1
                d = detail.setdefault(h, {'from': set(), 'count': 0})
                d['from'].add(host_of(seed))
                d['count'] += 1
                seen_on_site += 1
        print(f'[A] {seed} 抽出外站链接 {len(stat)} 个累计')
    return detail


def route_b(live_hosts):
    """已知站点的兄弟域变体。"""
    out = {}
    for h in live_hosts:
        h = host_of(h)
        if not h:
            continue
        base = seed_base(h)
        sld = base.rsplit('.', 1)[0]
        cur_tld = '.' + base.rsplit('.', 1)[1] if '.' in base else ''
        variants = set()
        # 换 TLD
        for t in TLDS:
            if t != cur_tld:
                variants.add(sld + t)
        # 前缀
        variants.add('m.' + base)
        variants.add('www.' + base)
        variants.add('wap.' + base)
        # 数字后缀
        for i in range(1, 6):
            variants.add(sld + str(i) + (cur_tld or '.com'))
        for v in variants:
            out.setdefault(v, {'from': {'routeB:' + h}, 'count': 0})
            out[v]['count'] += 1
    return out


def route_c(live_hosts):
    """现有书源包里还没进 live 的域名（从 host_inventory.json 取，过滤掉明显垃圾）。"""
    inv = json.load(io.open(os.path.join(ROOT, 'host_inventory.json'), encoding='utf-8'))
    NOISE = re.compile(r'(qidian|qq\.com|sina|sfacg|linovel|tadu|ciweimao|'
                       r'google|baidu|qq\.com|weibo|zhihu|bilibili|'
                       r'github|gitee|jianshu|csdn|apple|microsoft|'
                       r'\.gov|\.edu|w3\.org|schema\.org|'
                       r'akamai|cloudflare|gstatic|googleapis)', re.I)
    out = {}
    for h, meta in inv.items():
        if NOISE.search(h):
            continue
        if meta['count'] < 1:
            continue
        # 只保留像域名、有常见小说站 TLD 的
        tld = h.rsplit('.', 1)[-1]
        if tld not in ('com', 'net', 'org', 'cc', 'info', 'la', 'me', 'xyz',
                       'top', 'tv', 'co', 'io', 'vip', 'club', 'site', 'cn',
                       'us', 'biz', 'ws', 'in', 'icu', 'buzz', 'wang', 'shop'):
            continue
        out[h] = {'from': set(meta['files']), 'count': meta['count']}
    return out


def main():
    live = json.load(io.open(os.path.join(PROJ, 'assets', 'sources_live.json'),
                             encoding='utf-8'))
    live_hosts = set()
    for s in live:
        h = host_of(s.get('bookSourceUrl', ''))
        if h:
            live_hosts.add(h)
    live_base = {seed_base(h) for h in live_hosts}

    a = route_a()
    print(f'[A] 友链外站域名: {len(a)}')
    b = route_b(live_hosts)
    print(f'[B] 变体域名: {len(b)}')
    c = route_c(live_hosts)
    print(f'[C] 书源包差集域名: {len(c)}')

    merged = {}
    for tag, d in (('A', a), ('B', b), ('C', c)):
        for h, meta in d.items():
            if h in live_hosts or seed_base(h) in live_base:
                continue
            node = merged.setdefault(h, {'routes': set(), 'from': set(), 'count': 0})
            node['routes'].add(tag)
            node['from'] |= set(meta.get('from', []))
            node['count'] += meta.get('count', 0) or 1

    out = {h: {'routes': sorted(m['routes']), 'from': sorted(m['from']),
               'count': m['count']} for h, m in merged.items()}
    json.dump(out, io.open(os.path.join(ROOT, 'mined_raw.json'), 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('=' * 50)
    print(f'A={len(a)} B={len(b)} C={len(c)}  去重合并后候选: {len(out)}')
    from collections import Counter as C2
    rc = C2()
    for m in out.values():
        rc['+'.join(m['routes'])] += 1
    print('按路线组合分布:', dict(rc))
    print('已写出 tool/mined_raw.json')


if __name__ == '__main__':
    main()
