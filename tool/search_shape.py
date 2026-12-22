# -*- coding: utf-8 -*-
"""看搜索结果页的条目结构，判断 bookList 该选哪一层。

`#main a`（182 条）/ `.br-b-1 a`（130 条）这种「整页所有书名链接」是过宽的：
用户搜「宿命之环」会拿到一页推荐书。真正的搜索结果条目是**同一层的兄弟节点**，
数量通常 1~50，每条里只有 1 个书名链接。
"""
import re
import sys

import net_get as N
import toc_probe


def dump(url, title):
    h = N.get(url)
    print('=' * 70)
    print(url, 'len', len(h))
    links = toc_probe.scan(h)
    want = re.sub(r'\s+', '', title)

    # 目标书名那条
    hits = [(p, hr, t, anc) for p, hr, t, anc in links
            if hr and want and want in re.sub(r'\s+', '', t)]
    print('目标书名链接 %d 条' % len(hits))
    if not hits:
        print('  (站上没有这本)')
        return
    pos, href, text, anc = hits[0]
    print('  第一条: %s | %s' % (href, text[:30]))
    print('  祖先链（由近及远）:')
    for i, (tag, s) in enumerate(reversed(anc)):
        print('    %2d %-6s %s' % (i, tag, s))

    # 每条祖先层：装了多少个 a、多少个像书目的 a
    print('  各层统计:')
    from collections import Counter
    booky = Counter()
    alllnk = Counter()
    for _p, hr, t, a2 in links:
        if not hr:
            continue
        for _d, (_tg, s) in enumerate(reversed(a2)):
            if not s:
                continue
            alllnk[s] += 1
            if 1 <= len(t.strip()) <= 40 and re.search(r'[/\d]', hr):
                booky[s] += 1
    for i, (_tg, s) in enumerate(reversed(anc)):
        if not s:
            continue
        print('    %2d %-22s a=%-5d 书目样=%d' % (i, s, alllnk.get(s, 0), booky.get(s, 0)))


if __name__ == '__main__':
    dump(sys.argv[1], sys.argv[2])