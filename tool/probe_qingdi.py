"""qingdixs.com（原 qb5.la 全本小说网改名）真实结构摸底。

目的：拿到「搜索入口 / 目录容器 / 正文容器」三处的真实选择器，
用来判断 Go 适配器能否映射成我们的 CSS 规则。
"""
import re

import net_get as N
import toc_probe

BASE = 'https://www.qingdixs.com'
BOOK = BASE + '/book_10908/'


def show(label, html, n=300):
    txt = re.sub(r'\s+', ' ', html)
    print(f'  {label}: {len(html)} bytes | {txt[:n]}')


print('=== 书页')
book = N.get(BOOK, timeout=15, limit=500000)
show('head', book)
sel, nlink, nchap, top = toc_probe.pick(book)
print('  目录容器 ->', sel, '| 链接', nlink, '| 章节', nchap, '| top', top[:3])

print('\n=== 搜索（试 UTF-8 与 GBK）')
for enc, q in (
    ('utf8', '诡秘'),
    ('gbk', '诡秘'),
):
    try:
        if enc == 'gbk':
            from urllib.parse import quote
            qq = quote(q.encode('gbk'))
        else:
            from urllib.parse import quote
            qq = quote(q)
        u = f'{BASE}/modules/article/search.php?searchtype=all&searchkey={qq}&sbt=%E6%90%9C%E7%B4%A2'
        h = N.get(u, timeout=15, limit=500000)
        print(f'  {enc}: {len(h)} bytes')
        links = [x for x in toc_probe.scan(h) if x[1]]
        print('   links', len(links), [x[1][:40] for x in links[:4]])
    except Exception as e:
        print(f'  {enc} ERR', type(e).__name__, str(e)[:40])