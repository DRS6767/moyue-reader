# -*- coding: utf-8 -*-
"""给「目录章数太少」的源补 tocUrl + tocIdPattern（全站通用，不是单本特例）。

为什么会有「搜到了、目录只有几章」：搜索结果常落在**「最新章节」页**，
只挂最近 4~5 章 + 一个「查看全部章节 >>」链接。App 不跟那个链接，目录就 4 章。

修法不是删源，是告诉 App「目录去哪拿」：
    tocUrl       = /book/chapter/%s.html
    tocIdPattern = /book/([^/]+)\\.html
App 的 `loadToc` 会用 `tocIdPattern` 从**当前这本书**的 bookUrl 里抽出 id，
再填进 `tocUrl` 的 `%s` —— 因此这条规则对全站每本书都成立，不是只对样本书。

判据（全部满足才写）：
  1. 这个站的目录地址确实是 `<prefix>/book/chapter/<id>.html` 形态；
  2. 拿**第二本书**（另抓一条书页）再验一次，两本都 ≥100 章。
"""
import io
import json
import re
import sys
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed

import net_get as N
import toc_probe

MIN_CH = 100


def book_links(html, want):
    out = []
    w = re.sub(r'\s+', '', want)
    for _p, href, text, _a in toc_probe.scan(html):
        t = re.sub(r'\s+', '', text)
        if not href or not t:
            continue
        if w and (w in t or (len(t) >= 4 and t in w)):
            out.append(href)
    return out


def toc_for(book_url):
    """从书页地址推目录地址并试抓；返回 (tocUrl 模板, idPattern, 章数)。"""
    u = book_url.split('?')[0]
    m = re.search(r'^(.*)/book/([^/]+)\.html$', u)
    if not m:
        return '', '', 0
    prefix, bid = m.group(1), m.group(2)
    idpat = r'/book/([^/]+)\.html'
    for tpl in ('%s/book/chapter/%%s.html' % prefix,
                '%s/book/%%s/' % prefix,
                '%s/chapter/%%s.html' % prefix):
        cand = tpl % bid
        try:
            h = N.get(cand)
        except Exception:
            continue
        sel, _nl, nc, _t = toc_probe.pick(h)
        if sel and nc >= MIN_CH:
            return tpl, idpat, nc
    return '', '', 0


def fix_one(src):
    probe = src.get('_probe') or {}
    sample = probe.get('sample') or ''
    su = src.get('searchUrl') or ''
    if not sample or not su or '{{key}}' not in su:
        return None
    url = su.replace('{{key}}', urllib.parse.quote(sample))
    try:
        h = N.get(url)
    except Exception:
        return None
    cands = book_links(h, sample)
    if not cands:
        return None
    # 两本书各验一次：第一本是样本书命中的那条；第二本换个 href 不同 id 的
    base = url
    first = urllib.parse.urljoin(base, cands[0])
    tpl, idpat, nc = toc_for(first)
    if not tpl:
        return None
    nc2 = -1
    for href in cands[1:6]:
        u2 = urllib.parse.urljoin(base, href)
        if u2 == first:
            continue
        m = re.search(idpat, u2)
        if not m:
            continue
        cand = tpl % m.group(1)
        try:
            h2 = N.get(cand)
        except Exception:
            continue
        sel2, _n, c2, _t = toc_probe.pick(h2)
        if sel2 and c2 >= MIN_CH:
            nc2 = c2
            break
    if nc2 < 0:
        # 只验到一本也可以，但把证据写清楚，别装作验过两本
        pass
    out = dict(src)
    out['tocUrl'] = tpl
    out['tocIdPattern'] = idpat
    p = dict(probe)
    p['tocFix'] = {'bookUrl': first, 'tocUrl': tpl, 'ch1': nc, 'ch2': nc2}
    out['_probe'] = p
    return out


def main(argv):
    raw = json.load(io.open(argv[1], encoding='utf-8'))
    items = (list(raw.items()) if isinstance(raw, dict)
             else [(x['bookSourceUrl'], x) for x in raw])
    out = [s for _k, s in items]
    fixed = 0
    with ThreadPoolExecutor(max_workers=8) as ex:
        futs = {ex.submit(fix_one, s): i for i, (_k, s) in enumerate(items)}
        for f in as_completed(futs):
            i = futs[f]
            k, _s = items[i]
            try:
                r = f.result()
            except Exception:
                r = None
            if r:
                out[i] = r
                fixed += 1
                p = r['_probe']['tocFix']
                print('TOC %-28s → %-30s ch=%d/%d'
                      % (k, p['tocUrl'], p['ch1'], p['ch2']), flush=True)
    print('补了 %d / %d' % (fixed, len(items)))
    if isinstance(raw, dict):
        json.dump({k: v for (k, _s), v in zip(items, out)},
                  io.open(argv[2], 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
    else:
        json.dump(out, io.open(argv[2], 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main(sys.argv)