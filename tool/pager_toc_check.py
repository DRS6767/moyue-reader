# -*- coding: utf-8 -*-
"""目录选择器体检：对每个 host 的书页 dump，试若干候选容器，看章数/首章像不像。

用法: python tool/pager_toc_check.py
"""
import json
import os
import re

from bs4 import BeautifulSoup

ROOT = os.path.dirname(os.path.abspath(__file__))
DUMP = os.path.join(ROOT, 'fixdump')

# host -> (书页 dump, 候选 chapterList 列表)
CANDS = {
    'www.biqu5200.com': ('www.biqu5200.com_book', [
        'class.book_list book_list2@class.col-md-3@a',
        'class.book_list book_list2@class.col-md-3',
        'class.book_list.1@class.col-md-3@a',
    ]),
    'm.wsskw.com': ('m.wsskw.com_book', [
        'class.chapter.1@li@a',
        'class.chapter.1@ul@li@a',
        'class.chapter!1@li@a',
    ]),
    'm.qudushu.com': ('qudushu_book', [
        'class.list_xm.1@ul@li@a',
        'class.list_xm!1@ul@li@a',
        '[class="list_xm"]:nth-of-type(2) ul li a',
    ]),
    'www.fushubook.com': ('www.fushubook.com_book', [
        'id.newlist@a',
    ]),
    'www.biqusk.com': ('www.biqusk.com_book', ['id.list@tag.dd@tag.a']),
    'www.biquw.com': ('biquw_book', ['class.book_list@li']),
    'www.xs5200.com': ('www.xs5200.com_book', ['id.list@tag.dd']),
    'www.yunxs.info': ('yunxs_book', ['.list_box li a', '.list_box li']),
    'www.weilaitianwang.com': ('wltw_book', ['id.list@dd']),
    'www.xiguaks.com': ('www.xiguaks.com_book', ['a[href*=/segment/]']),
}

ORD = re.compile(r'第\s*[0-9一二三四五六七八九十百千零〇两]+\s*[章回节]')


def css_of(seg):
    s = seg.strip()
    if s.startswith('class.'):
        return ''.join('.' + x for x in s[6:].split())
    if s.startswith('id.'):
        return '#' + s[3:].split()[0]
    if s.startswith('tag.'):
        return s[4:].split()[0]
    return s


def evaluate(rule, soup):
    segs = [x for x in re.split(r'@', rule) if x.strip()]
    nodes = [soup]
    for i, seg in enumerate(segs):
        s = seg.strip()
        low = s.lower()
        if low in ('text', 'textnodes', 'html', 'all', 'ownhtml', 'href', 'src'):
            break
        idx = None
        m = re.search(r'(?:\.|!)(-?\d+)$', s)
        if m:
            idx = int(m.group(1))
            s = s[:m.start()]
        sel = css_of(s)
        nxt = []
        for n in nodes:
            try:
                nxt.extend(n.select(sel))
            except Exception:
                pass
        if idx is not None:
            i2 = idx if idx >= 0 else len(nxt) + idx
            nxt = [nxt[i2]] if 0 <= i2 < len(nxt) else []
        nodes = nxt
        if not nodes:
            return []
    return nodes


def main():
    for host, (dump, rules) in CANDS.items():
        f = os.path.join(DUMP, dump + '.html')
        if not os.path.exists(f):
            print(host, 'MISSING', dump)
            continue
        soup = BeautifulSoup(open(f, encoding='utf-8', errors='ignore').read(), 'lxml')
        print('=' * 22, host)
        for rule in rules:
            els = evaluate(rule, soup)
            names = []
            for e in els[:3]:
                a = e if e.name == 'a' else e.find('a')
                names.append((a.get_text(strip=True)[:16] if a else e.get_text(strip=True)[:16]))
            ords = sum(1 for e in els if ORD.search(e.get_text()))
            print(f'  {rule:44s} -> {len(els):5d} 首3={names} 带章号={ords}')


if __name__ == '__main__':
    main()