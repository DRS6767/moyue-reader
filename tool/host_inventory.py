# -*- coding: utf-8 -*-
"""清点 tool/*.json + assets/*.json 里出现过的全部 host，与 sources_live.json 做差集。

输出 tool/host_inventory.json：{新域名: {files:[...], count:N}}
并打印统计表。
"""
import io
import json
import os
import re
import urllib.parse

ROOT = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.dirname(ROOT)

# 从任意字符串里抽 http(s)://host 或裸域名
URL_RE = re.compile(r'https?://([A-Za-z0-9\.\-]+\.[A-Za-z]{2,})', re.I)
BARE_RE = re.compile(r'\b([a-z0-9](?:[a-z0-9\-]{0,61}[a-z0-9])?'
                     r'(?:\.[a-z0-9](?:[a-z0-9\-]{0,61}[a-z0-9])?)+'
                     r'\.[a-z]{2,12})\b', re.I)
# 合法 TLD 白名单（够覆盖小说站常见后缀）
TLD = set("""com net org cc info la me xyz top tv co io vip club site online cn us
biz ws in pro app fun shop store wang ren link live today life world space host press
kim gq tk ml ga cf pw icu buzz best click download stream win bid loan review date
faith racing party science men work one art wiki dev page news blog plus city zone run
sale fit trade email support social video network services solutions tools company
center systems digital agency media studio design group team global market express""".split())


def norm_host(h):
    h = h.strip().lower().rstrip('.')
    if h.startswith('www.'):
        pass  # 保留 www 前缀，与 sources_live 的写法对齐（差集时两边都试）
    return h


def hosts_from_text(txt):
    out = set()
    for m in URL_RE.finditer(txt):
        out.add(m.group(1).lower())
    for m in BARE_RE.finditer(txt):
        h = m.group(1).lower()
        tld = h.rsplit('.', 1)[-1]
        if tld in TLD and not re.search(r'(\.(css|js|jpg|png|gif|json|html?)$)', h):
            out.add(h)
    return out


def walk_hosts(obj, acc):
    """递归遍历 json 结构，抽所有字符串里的 host，并记录 bookSourceUrl 里的 author 键。"""
    if isinstance(obj, dict):
        for k, v in obj.items():
            # key 本身也可能是 host（hosts_*.json 的 key 就是域名）
            if isinstance(k, str):
                for h in hosts_from_text(k):
                    acc.setdefault(h, 0)
            walk_hosts(v, acc)
    elif isinstance(obj, list):
        for v in obj:
            walk_hosts(v, acc)
    elif isinstance(obj, str):
        for h in hosts_from_text(obj):
            acc.setdefault(h, 0)


def main():
    live = json.load(io.open(os.path.join(PROJ, 'assets', 'sources_live.json'),
                             encoding='utf-8'))
    live_hosts = set()
    for s in live:
        u = s.get('bookSourceUrl', '')
        p = urllib.parse.urlparse(u if '://' in u else 'http://' + u)
        if p.hostname:
            live_hosts.add(p.hostname.lower())
    # 差集比较：把 www. 前缀差异归一化
    def base(h):
        return h[4:] if h.startswith('www.') else h
    live_base = {base(h) for h in live_hosts}

    files = []
    for d in (ROOT, os.path.join(PROJ, 'assets')):
        for fn in sorted(os.listdir(d)):
            if fn.endswith('.json'):
                files.append(os.path.join(d, fn))

    inv = {}  # host -> {files:set, count:int}
    per_file = {}
    for fp in files:
        try:
            data = json.load(io.open(fp, encoding='utf-8'))
        except Exception as e:
            print(f'  [skip] {os.path.basename(fp)}: {e}')
            continue
        acc = {}
        walk_hosts(data, acc)
        per_file[os.path.basename(fp)] = len(acc)
        for h in acc:
            node = inv.setdefault(h, {'files': set(), 'count': 0})
            node['files'].add(os.path.basename(fp))
            node['count'] += 1

    # 差集：不在 live 里的
    new = {}
    for h, meta in inv.items():
        if h in live_hosts or base(h) in live_base:
            continue
        # 过滤掉明显的非站点（纯 tld 白名单误抽等）
        if '.' not in h or len(h) > 60:
            continue
        new[h] = {'files': sorted(meta['files']), 'count': meta['count']}

    out_path = os.path.join(ROOT, 'host_inventory.json')
    json.dump(new, io.open(out_path, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)

    print('=' * 60)
    print(f'扫描文件数: {len(files)}')
    print(f'全部独立 host: {len(inv)}')
    print(f'sources_live 覆盖 host: {len(live_hosts)}')
    print(f'未被 live 覆盖的新 host: {len(new)}')
    print('=' * 60)
    print('各文件抽到的 host 数：')
    for fn, n in sorted(per_file.items(), key=lambda kv: -kv[1]):
        print(f'  {n:6d}  {fn}')
    print('=' * 60)
    print('新 host 中出现在最多文件里的 top 30：')
    for h, meta in sorted(new.items(), key=lambda kv: -kv[1]['count'])[:30]:
        print(f'  {meta["count"]:3d}文件  {h}')
    print(f'\n已写出: {out_path}')


if __name__ == '__main__':
    main()
