# -*- coding: utf-8 -*-
"""反推 ruleSearch.bookList，从搜索结果页的**整体结构**反推，不是从单条链接。

`guess_booklist`（autosrc4）只看写死的 RESULT_SELECTORS，命中就把那个**模板串**
写回去 —— 和 chapterList 同一个病：lewen 的结果块是 `.br-b-1`、qvdudu 是
`.sortlist`、xinxs 是 `.sortvisit`，都不在词表里；于是 bookList 空着，App 没有
JS，只能靠「命中即跳转」兜底，而结果页是一整页列表 → 永远 0 本。

做法：
  1. 扫全页，挑出「像书目」的链接（href 带数字、文本 2~40 字）；
  2. 沿祖先链统计，取覆盖书目链接最多的那个具名容器；
  3. 必须确认目标书名那条链接就在这个容器里 —— 否则宁可不动。
"""
import json
import os
import re
import sys
import urllib.parse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed

import net_get as N
import toc_probe

BOOK_HREF = re.compile(
    r'/\d{2,}(?:\.html?)?/?$'      # /book/123/  /123.html
    r'|/book/?\d|/books/\d|/txt\d+|/xs\d+|/\d+_\d+/'
    r'|[./]\d{3,}'
)
NOISE = re.compile(r'\.(css|js|jpg|png|gif|zip|apk|ico)(\?|$)', re.I)


def book_links(html):
    """整页里「像一本书」的链接。"""
    out = []
    for pos, href, text, anc in toc_probe.scan(html):
        if not href or href.startswith(('#', 'javascript', 'mailto')):
            continue
        if NOISE.search(href):
            continue
        t = text.strip()
        if not (1 <= len(t) <= 40):
            continue
        if not BOOK_HREF.search(urllib.parse.urlparse(href).path or href):
            continue
        out.append((pos, href, t, anc))
    return out


def best_container(links, title):
    """覆盖书目链接最多的具名容器；要求目标书名在其中。"""
    if len(links) < 1:
        return '', 0
    want = re.sub(r'\s+', '', title)
    score = Counter()
    for _pos, _h, t, anc in links:
        for depth, (_tag, s) in enumerate(reversed(anc)):
            if not s:
                continue
            score[(s, depth)] += 1
    ranked = sorted(score.items(), key=lambda kv: (-kv[1], kv[0][1]))
    for (sel, _d), n in ranked:
        # 这个容器里必须真有那本书
        inside = any(
            sel in [s for _t, s in anc] and
            (want in re.sub(r'\s+', '', t) or
             (len(re.sub(r'\s+', '', t)) >= 4 and
              re.sub(r'\s+', '', t) in want))
            for _p, _h, t, anc in links
        )
        if inside and n >= 1:
            return sel, n
    return '', 0


def infer(html, title):
    links = book_links(html)
    if not links:
        return None
    sel, n = best_container(links, title)
    if not sel:
        return None
    return sel + ' a', n, len(links)


def fix_one(src):
    su = src.get('searchUrl') or ''
    probe = src.get('_probe') or {}
    title = probe.get('sample') or ''
    if not su or not title:
        return None
    if '{{keyGBK}}' in su:
        raw = urllib.parse.quote(title.encode('gbk', 'ignore'))
        url = su.replace('{{keyGBK}}', raw)
    elif '{{key}}' in su:
        url = su.replace('{{key}}', urllib.parse.quote(title))
    else:
        return None
    try:
        h = N.get(url)
    except Exception:
        return None
    got = infer(h, title)
    if not got:
        return None
    sel, n, total = got
    out = dict(src)
    rs = dict(src.get('ruleSearch') or {})
    rs['bookList'] = sel
    rs.setdefault('name', 'text')
    rs.setdefault('bookUrl', 'href')
    out['ruleSearch'] = rs
    p = dict(probe)
    p['blFix'] = {'old': (src.get('ruleSearch') or {}).get('bookList') or '',
                  'new': sel, 'in': n, 'total': total}
    out['_probe'] = p
    return out


def main(argv):
    raw = json.load(open(argv[1], encoding='utf-8'))
    items = (list(raw.items()) if isinstance(raw, dict)
             else [(x['bookSourceUrl'], x) for x in raw])
    out = [s for _k, s in items]
    fixed = 0
    with ThreadPoolExecutor(max_workers=10) as ex:
        futs = {ex.submit(fix_one, s): i for i, (_k, s) in enumerate(items)}
        for f in as_completed(futs):
            i = futs[f]
            k, s = items[i]
            try:
                r = f.result()
            except Exception as e:
                print('ERR', k, repr(e)[:70], flush=True)
                r = None
            if r:
                out[i] = r
                fixed += 1
                p = r['_probe']['blFix']
                print('BL  %-22s %-14s → %-18s 命中%d/共%d'
                      % (k, p['old'] or '-', p['new'], p['in'], p['total']),
                      flush=True)
    print('修了 %d / %d' % (fixed, len(items)))
    if isinstance(raw, dict):
        json.dump({k: v for (k, _s), v in zip(items, out)},
                  open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False,
                  indent=1)
    else:
        json.dump(out, open(argv[2], 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main(sys.argv)